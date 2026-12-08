# Run with: Invoke-Pester ./Tests/MarketplaceConsumption.Tests.ps1 -Output Detailed

BeforeAll {
    $RepoRoot = Split-Path $PSScriptRoot -Parent
    . (Join-Path $RepoRoot 'Functions/Common.Functions.ps1')
    . (Join-Path $RepoRoot 'Functions/ResourceInventory.Functions.ps1')

    $script:AccountId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-ai/providers/Microsoft.CognitiveServices/accounts/foundry-1'

    function New-MarketplaceRecord([string]$MeterId, [double]$Quantity, $Tags)
    {
        [PSCustomObject]@{
            tags       = $Tags
            properties = [PSCustomObject]@{
                meterId          = $MeterId
                offerName        = 'Claude in Microsoft Foundry (Anthropic hosted)'
                planName         = 'claude-ccu-anthropic-hosted-plan'
                unitOfMeasure    = 'per 1 ccu'
                consumedQuantity = $Quantity
                usageStart       = '2026-11-21T00:00:00Z'
                usageEnd         = '2026-11-21T23:59:59Z'
                instanceId       = $script:AccountId
            }
        }
    }

    if (-not (Get-Command Invoke-AzRestMethod -ErrorAction SilentlyContinue))
    {
        function Invoke-AzRestMethod { param($Method, $Path, $Uri) }
    }

    $script:UsageTags = [PSCustomObject]@{ deployment = 'claude-sonnet-5'; model = 'claude-sonnet-5'; usage_type = 'input-tokens'; owner = 'team-a' }
}

Describe 'ConvertTo-MarketplaceConsumptionRow' {
    It 'writes a consumption-unit record as a SaaS row named by offer, plan and meter' {
        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1114.6764 $script:UsageTags)

        $Row.MeterCategory | Should -Be 'SaaS'
        $Row.MeterSubCategory | Should -Be 'Claude in Microsoft Foundry (Anthropic hosted)'
        $Row.MeterName | Should -Be 'Claude in Microsoft Foundry (Anthropic hosted) - claude-ccu-anthropic-hosted-plan - claude-consumption-units'
        $Row.MeterId | Should -Be 'claude-consumption-units'
        $Row.Quantity | Should -Be 1114.6764
        $Row.Unit | Should -Be 'per 1 ccu'
        $Row.ResourceId | Should -Be $script:AccountId
    }

    It 'keeps every tag as JSON' {
        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1 $script:UsageTags)

        $Tags = $Row.Tags | ConvertFrom-Json
        $Tags.model | Should -Be 'claude-sonnet-5'
        $Tags.usage_type | Should -Be 'input-tokens'
        $Tags.deployment | Should -Be 'claude-sonnet-5'
        $Tags.owner | Should -Be 'team-a'
    }

    It 'keeps only the model and usage type tags when obfuscating' {
        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1 $script:UsageTags) -Obfuscate

        @(($Row.Tags | ConvertFrom-Json).psobject.Properties.Name) | Should -Be @('model', 'usage_type')
    }

    It 'adds the deployment type of the deployment the tags name' {
        $Skus = @{ ($script:AccountId + '/deployments/claude-sonnet-5').ToLowerInvariant() = 'GlobalStandard' }

        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1 $script:UsageTags) -DeploymentSkus $Skus

        $Row.DeploymentSku | Should -Be 'GlobalStandard'
    }

    It 'leaves the deployment type blank when the deployment is unknown' {
        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1 $script:UsageTags)

        $Row.DeploymentSku | Should -Be ''
    }

    It 'skips the monthly subscription record, which has no meter' {
        ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord '' 1 $null) | Should -BeNullOrEmpty
    }

    It 'writes the same columns as the consumption CSV header' {
        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1 $script:UsageTags)

        ($Row.psobject.Properties.Name -join ',') | Should -Be 'InstanceData,MeterCategory,MeterId,MeterName,MeterRegion,MeterSubCategory,Quantity,Unit,UsageStartTime,UsageEndTime,ResourceId,ResourceLocation,ConsumptionMeter,ReservationId,ReservationOrderId,Tags,DeploymentSku'
    }
}

Describe 'Get-MarketplaceConsumptionRows' {
    BeforeEach {
        $script:ResourceIdDictionary = @{}
        Mock Write-Log { }
    }

    It 'reads the usage, the account region and the deployment type, and skips records without a meter' {
        Mock Invoke-AzRestMethod -ParameterFilter { $Path -like '*Microsoft.Consumption/marketplaces*' } {
            [PSCustomObject]@{ StatusCode = 200; Content = (@{ value = @(
                (New-MarketplaceRecord 'claude-consumption-units' 868.081 $script:UsageTags),
                (New-MarketplaceRecord '' 1 $null)) } | ConvertTo-Json -Depth 10) }
        }
        Mock Invoke-AzRestMethod -ParameterFilter { $Path -like '*/deployments?*' } {
            [PSCustomObject]@{ StatusCode = 200; Content = (@{ value = @(@{ name = 'claude-sonnet-5'; sku = @{ name = 'DataZoneStandard' } }) } | ConvertTo-Json -Depth 10) }
        }
        Mock Invoke-AzRestMethod -ParameterFilter { $Path -like '*/accounts/foundry-1?api-version*' } {
            [PSCustomObject]@{ StatusCode = 200; Content = '{"location":"westus3"}' }
        }

        $Rows = Get-MarketplaceConsumptionRows -SubscriptionId '00000000-0000-0000-0000-000000000001' -SubscriptionName 'Test' -Start '2026-11-01' -End '2026-12-01'

        $Rows.Count | Should -Be 1
        $Rows[0].ResourceLocation | Should -Be 'westus3'
        ($Rows[0].InstanceData | ConvertFrom-Json).'Microsoft.Resources'.Location | Should -Be 'westus3'
        $Rows[0].DeploymentSku | Should -Be 'DataZoneStandard'
        $Rows[0].RawResourceId | Should -Be $script:AccountId
    }

    It 'warns and returns no rows when the Marketplace API refuses the call' {
        Mock Invoke-AzRestMethod { [PSCustomObject]@{ StatusCode = 403; Content = '{"error":{"code":"AuthorizationFailed"}}' } }

        $Rows = Get-MarketplaceConsumptionRows -SubscriptionId '00000000-0000-0000-0000-000000000001' -SubscriptionName 'Test' -Start '2026-11-01' -End '2026-12-01'

        $Rows.Count | Should -Be 0
        Should -Invoke Write-Log -ParameterFilter { $Severity -eq 'Warning' }
    }
}

Describe 'Get-MarketplaceUsageKey' {
    It 'matches the bare usage-aggregate row Azure returns for the same Marketplace usage' {
        Get-MarketplaceUsageKey -ResourceId $script:AccountId.ToLowerInvariant() -MeterId 'claude-consumption-units' |
            Should -Be (Get-MarketplaceUsageKey -ResourceId $script:AccountId -MeterId 'claude-consumption-units')
    }
}

Describe 'Export-MarketplaceConsumption' {
    BeforeEach {
        $Global:ConsumptionFileCsv = 'Consumption.csv'
        $script:Exported = [System.Collections.Generic.List[object]]::new()
        Mock Export-Csv { $script:Exported.Add($InputObject) }
    }

    It 'writes the rows in the consumption CSV columns, without the raw resource ID' {
        $Row = ConvertTo-MarketplaceConsumptionRow -Record (New-MarketplaceRecord 'claude-consumption-units' 1 $script:UsageTags)
        $Row | Add-Member -MemberType NoteProperty -Name RawResourceId -Value $script:AccountId

        Export-MarketplaceConsumption -Rows @($Row) | Should -Be 1

        ($script:Exported[0].psobject.Properties.Name -join ',') | Should -Be 'InstanceData,MeterCategory,MeterId,MeterName,MeterRegion,MeterSubCategory,Quantity,Unit,UsageStartTime,UsageEndTime,ResourceId,ResourceLocation,ConsumptionMeter,ReservationId,ReservationOrderId,Tags,DeploymentSku'
    }

    It 'writes nothing when there are no rows' {
        Export-MarketplaceConsumption -Rows @() | Should -Be 0
        Should -Invoke Export-Csv -Times 0
    }
}
