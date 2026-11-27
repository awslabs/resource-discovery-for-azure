# Requires -Modules Pester
# =============================================================================
# GraphEmptyPropertyName.Tests.ps1
#
# Unit tests for how Invoke-AzGraphQuerySafe (Functions/ResourceInventory.Functions.ps1)
# reads a Resource Graph page that holds a property whose name is empty.
#
# WHY THIS TEST EXISTS
# --------------------
# Azure keeps some user content as it was written. A Logic App HTTP action can
# hold a header with no name, so Resource Graph returns "": "application/json"
# inside that resource's properties. ConvertFrom-Json cannot read an empty
# property name without -AsHashtable, so the whole page failed to parse and the
# whole subscription was recorded as failed, for one resource no collector
# reads. The helper now renames each empty name before it parses the page, so
# every resource is kept, and it logs one warning with the count only.
#
# `az` is mocked to return each page, so no live Azure is used. Run with:
#   Invoke-Pester ./Tests/GraphEmptyPropertyName.Tests.ps1 -Output Detailed
# =============================================================================

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'Functions/Common.Functions.ps1')
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'Functions/ResourceInventory.Functions.ps1')

    # Gives Mock a command to replace on a host with no Azure CLI.
    function az { }

    # A page in the shape `az graph query --output json` writes: a Logic App
    # whose HTTP action sends a header with an empty name, between two
    # ordinary resources.
    $script:LogicAppPage = @'
{
  "count": 3,
  "data": [
    {
      "id": "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-demo/providers/Microsoft.Network/publicIPAddresses/pip-demo-1",
      "name": "pip-demo-1",
      "type": "microsoft.network/publicipaddresses",
      "properties": { "publicIPAllocationMethod": "Static", "ipTags": [] }
    },
    {
      "id": "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-demo/providers/Microsoft.Logic/workflows/la-demo",
      "name": "la-demo",
      "type": "microsoft.logic/workflows",
      "properties": {
        "state": "Enabled",
        "definition": {
          "actions": {
            "HTTP": {
              "type": "Http",
              "inputs": {
                "method": "POST",
                "uri": "https://example.invalid/api",
                "headers": { "": "application/json", "Accept": "*/*" },
                "body": { "note": "a value that holds \"\": stays as written", "": "" }
              }
            }
          }
        }
      }
    },
    {
      "id": "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-demo/providers/Microsoft.Network/publicIPAddresses/pip-demo-2",
      "name": "pip-demo-2",
      "type": "microsoft.network/publicipaddresses",
      "properties": { "publicIPAllocationMethod": "Dynamic", "ipTags": [] }
    }
  ],
  "skip_token": null,
  "total_records": 3
}
'@
}

Describe 'Invoke-AzGraphQuerySafe: a property whose name is empty' {

    BeforeAll {
        Mock -CommandName Start-Sleep -MockWith { }
    }

    BeforeEach {
        Mock -CommandName Write-Log -MockWith { }
    }

    Context 'A Logic App header with an empty name' {

        BeforeAll {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; $script:LogicAppPage -split "`n" }
        }

        It 'reads the page and keeps every resource' {
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            @($Result.data).Count | Should -Be 3
            @($Result.data.name) | Should -Be @('pip-demo-1', 'la-demo', 'pip-demo-2')
            $Result.total_records | Should -Be 3
        }

        It 'keeps the value under the new name and every other field as written' {
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            $Inputs = $Result.data[1].properties.definition.actions.HTTP.inputs
            $Inputs.headers._rda_emptykey | Should -Be 'application/json'
            $Inputs.headers.Accept | Should -Be '*/*'
            $Inputs.method | Should -Be 'POST'
            $Inputs.body._rda_emptykey | Should -Be '' -Because 'the number starts again in each object'
            $Inputs.body.note | Should -Be 'a value that holds "": stays as written'
            $Result.data[0].properties.publicIPAllocationMethod | Should -Be 'Static'
            $Result.data[2].properties.publicIPAllocationMethod | Should -Be 'Dynamic'
        }

        It 'reads it with -Lowercase too' {
            $Result = Invoke-AzGraphQuerySafe -Query 'resources' -Lowercase
            @($Result.data).Count | Should -Be 3
            $Result.data[1].properties.definition.actions.http.inputs.headers._rda_emptykey | Should -Be 'application/json'
        }

        It 'logs one warning with the count and no name, value or page text' {
            Invoke-AzGraphQuerySafe -Query 'resources' | Out-Null
            Should -Invoke -CommandName Write-Log -Exactly -Times 1
            Should -Invoke -CommandName Write-Log -Exactly -Times 1 -ParameterFilter {
                $Severity -eq 'Warning' -and
                $Message -cmatch '\b2 property name' -and
                $Message -cnotmatch 'la-demo|application/json|example\.invalid|rg-demo|00000000|HTTP|headers'
            }
        }

        It 'calls az once' {
            Invoke-AzGraphQuerySafe -Query 'resources' | Out-Null
            Should -Invoke -CommandName az -Exactly -Times 1
        }
    }

    Context 'A page that already uses the new name' {

        BeforeAll {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"data":[{"properties":{"_rda_emptykey":"theirs","":"empty"}}]}' }
        }

        It 'picks a name the page does not use, so no value is lost' {
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            $Result.data[0].properties._rda_emptykey | Should -Be 'theirs'
            $Result.data[0].properties._rda_emptykey1 | Should -Be 'empty'
        }
    }

    Context 'Empty names at every depth' {

        BeforeAll {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"data":[{"":{"":[{"":1},{ "" : 2 }]}}]}' }
        }

        It 'renames each one' {
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            $Inner = $Result.data[0]._rda_emptykey._rda_emptykey
            @($Inner)[0]._rda_emptykey | Should -Be 1
            @($Inner)[1]._rda_emptykey | Should -Be 2
            Should -Invoke -CommandName Write-Log -Exactly -Times 1 -ParameterFilter { $Message -cmatch '\b4 property name' }
        }
    }

    Context 'More key shapes' {

        BeforeAll {
            # A Logic App definition with a parameter named "" next to an ordinary resource.
            $script:EmptyKeyContent = '{"count":2,"data":[{"id":"/subscriptions/s/resourcegroups/rg/providers/microsoft.logic/workflows/wf","properties":{"definition":{"parameters":{"": {"type":"String"},"Normal":{"type":"Int"}}}},"note":"say \"\": here"},{"id":"/subscriptions/s/resourcegroups/rg/providers/microsoft.network/networksecuritygroups/nsg","properties":{}}]}'
        }

        It 'returns the resource with the empty key renamed to _rda_emptykey' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; $script:EmptyKeyContent }
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            @($Result.data).Count | Should -Be 2
            $Params = $Result.data[0].properties.definition.parameters
            $Params.PSObject.Properties.Name | Should -Be @('_rda_emptykey', 'Normal')
            $Params._rda_emptykey.type | Should -Be 'String'
            $Result.data[0].note | Should -BeExactly 'say "": here' -Because 'a "": inside a string value is not a key'
        }

        It 'does the same with -Lowercase' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; $script:EmptyKeyContent }
            $Result = Invoke-AzGraphQuerySafe -Query 'resources' -Lowercase
            @($Result.data).Count | Should -Be 2
            $Result.data[0].properties.definition.parameters._rda_emptykey.type | Should -BeExactly 'string'
            $Result.data[1].id | Should -MatchExactly 'networksecuritygroups/nsg$'
        }

        It 'keeps both values when a row already has a key named _rda_emptykey' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"_rda_emptykey":"theirs","":"empty","_rda_emptykey1":"also theirs"}]}' }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            @($Row.PSObject.Properties).Count | Should -Be 3 -Because 'no value is dropped'
            $Row._rda_emptykey | Should -BeExactly 'theirs'
            $Row._rda_emptykey1 | Should -BeExactly 'also theirs'
            $Row._rda_emptykey2 | Should -BeExactly 'empty'
        }

        It 'keeps both values when a key differs from the new name only in case' {
            # ConvertFrom-Json refuses two names that differ only in case, so the
            # check for a used name must ignore case.
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"_RDA_EMPTYKEY":"Theirs","":"Empty"}]}' }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            @($Row.PSObject.Properties).Count | Should -Be 2 -Because 'no value is dropped'
            $Row.PSObject.Properties.Name | Should -Be @('_RDA_EMPTYKEY', '_rda_emptykey1')
            $Row._rda_emptykey1 | Should -BeExactly 'Empty'
        }

        It 'keeps both values when that key differs only in case and -Lowercase is used' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"_RDA_EMPTYKEY":"Theirs","":"Empty"}]}' }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources' -Lowercase).data[0]
            @($Row.PSObject.Properties).Count | Should -Be 2 -Because 'no value is dropped'
            $Row._rda_emptykey | Should -BeExactly 'theirs'
            $Row._rda_emptykey1 | Should -BeExactly 'empty'
        }

        It 'keeps both values when the page spells a used name with escapes: <Name>' -ForEach @(
            @{ Name = 'a letter'; Page = '{"count":1,"data":[{"_rda_empty\u006bey":"existing","":"empty"}]}'; Free = '_rda_emptykey1' }
            @{ Name = 'the underscore'; Page = '{"count":1,"data":[{"\u005frda_emptykey":"existing","":"empty"}]}'; Free = '_rda_emptykey1' }
            @{ Name = 'the number'; Page = '{"count":1,"data":[{"_rda_emptykey":"a","_rda_emptykey\u0031":"existing","":"empty"}]}'; Free = '_rda_emptykey2' }
            @{ Name = 'after a value that ends in an escaped backslash'; Page = '{"count":1,"data":[{"p":"a\\","_rda_empty\u006bey":"existing","":"empty"}]}'; Free = '_rda_emptykey1' }
            @{ Name = 'after a key that ends in an escaped backslash'; Page = '{"count":1,"data":[{"C:\\":1,"_rda_empty\u006bey":"existing","":"empty"}]}'; Free = '_rda_emptykey1' }
        ) {
            $script:CurrentPage = $Page
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; $script:CurrentPage }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            @($Row.PSObject.Properties | Where-Object { $_.Value -eq 'existing' }).Count | Should -Be 1 -Because 'no value is dropped'
            $Row.$Free | Should -BeExactly 'empty'
        }

        It 'reads a page that holds a lone surrogate escape next to an empty name' {
            # ConvertFrom-Json reads \ud800 on its own; the scan for used names must too.
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"x":"a\ud800b","":"empty","_rda_empty\u006bey":"existing"}]}' }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            @($Row.PSObject.Properties).Count | Should -Be 3 -Because 'no value is dropped'
            $Row._rda_emptykey1 | Should -BeExactly 'empty'
            $Row._rda_emptykey | Should -BeExactly 'existing'
        }

        It 'keeps both values when one object has two empty names' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"":1,"x":"y","":2}]}' }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            $Row.PSObject.Properties.Name | Should -Be @('_rda_emptykey', 'x', '_rda_emptykey1')
            $Row._rda_emptykey | Should -Be 1
            $Row._rda_emptykey1 | Should -Be 2
            Should -Invoke -CommandName Write-Log -Exactly -Times 1 -ParameterFilter { $Message -cmatch '\b2 property name' }
        }

        It 'gives a tag the same name when another resource before it has empty names' {
            # A Logic App with two empty names comes first on the page; the VM's
            # tag still gets the name it gets when the VM is alone.
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":2,"data":[{"id":"/subscriptions/s/resourcegroups/rg/providers/microsoft.logic/workflows/la","properties":{"definition":{"actions":{"h":{"inputs":{"headers":{"":"a","b":"c"},"body":{"":""}}}}}}},{"id":"/subscriptions/s/resourcegroups/rg/providers/microsoft.compute/virtualmachines/vm","tags":{"":"x","env":"dev"}}]}' }
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            $Result.data[1].tags.PSObject.Properties.Name | Should -Be @('_rda_emptykey', 'env')
            Should -Invoke -CommandName Write-Log -Exactly -Times 1 -ParameterFilter { $Message -cmatch '\b3 property name' }
        }

        It 'starts the number again for an object after an inner object closes' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"a":{"":1,"":2},"":3}]}' }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            $Row.PSObject.Properties.Name | Should -Be @('a', '_rda_emptykey')
            $Row._rda_emptykey | Should -Be 3
            $Row.a.PSObject.Properties.Name | Should -Be @('_rda_emptykey', '_rda_emptykey1')
        }

        It 'reads a page with many used names and many objects in a few seconds' {
            # A value that holds _rda_emptykey0 to _rda_emptykey19999, then 1,000
            # objects with two empty keys each. The free names are found once for
            # the page, so a page like this one takes well under a second.
            $UsedNames = [string]::Join(' ', [string[]](0..19999 | ForEach-Object { '_rda_emptykey' + $_.ToString([System.Globalization.CultureInfo]::InvariantCulture) }))
            $Rows = [string]::Join('', [string[]](0..999 | ForEach-Object { ',{"id":"r' + $_.ToString([System.Globalization.CultureInfo]::InvariantCulture) + '","p":{"":"x","a":1,"":"y"}}' }))
            $Page = '{"data":[{"note":"' + $UsedNames + '"}' + $Rows + ']}'
            $EmptyKeyCount = 0
            $Clock = [System.Diagnostics.Stopwatch]::StartNew()
            $Renamed = Protect-AzGraphEmptyKey -Json $Page -Count ([ref]$EmptyKeyCount)
            $Clock.Stop()
            $EmptyKeyCount | Should -Be 2000
            $Clock.Elapsed.TotalSeconds | Should -BeLessThan 10
            $Row = ($Renamed | ConvertFrom-Json).data[1000]
            $Row.p.PSObject.Properties.Name | Should -Be @('_rda_emptykey', 'a', '_rda_emptykey20000')
        }

        It 'reads a page with many escaped values in a few seconds' {
            # 1,000 objects, each with one empty key and 80 values that hold
            # escapes but no \u: a JSON text kept in a string, and a line break.
            # Only a string holding \u is decoded, so this page takes about as
            # long as one without escapes (decoding every escaped string took
            # about 8 s on the host this was measured on, against under 2 s).
            $Row = '{"id":"r","p":{"":"x"' + [string]::Join('', [string[]](0..39 | ForEach-Object { ',"j' + $_.ToString([System.Globalization.CultureInfo]::InvariantCulture) + '":"{\"a\":\"b1\"}","n' + $_.ToString([System.Globalization.CultureInfo]::InvariantCulture) + '":"line\nline1"' })) + '}}'
            $Page = '{"data":[' + [string]::Join(',', [string[]](0..999 | ForEach-Object { $Row })) + ']}'
            $EmptyKeyCount = 0
            $Clock = [System.Diagnostics.Stopwatch]::StartNew()
            $Renamed = Protect-AzGraphEmptyKey -Json $Page -Count ([ref]$EmptyKeyCount)
            $Clock.Stop()
            $EmptyKeyCount | Should -Be 1000
            $Clock.Elapsed.TotalSeconds | Should -BeLessThan 5
            ($Renamed | ConvertFrom-Json).data[999].p._rda_emptykey | Should -BeExactly 'x'
        }

        It 'logs no warning when the page still cannot be read after the rename' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"data":[{"":1},' }
            { Invoke-AzGraphQuerySafe -Query 'resources' } | Should -Throw
            Should -Invoke -CommandName Write-Log -Exactly -Times 0
        }

        It 'keeps a tag with an empty name, under the new name' {
            # Azure's naming rules give a tag name 1 to 512 characters, so this
            # is not expected; if a page still holds one, a collector that writes
            # tags shows it as _rda_emptykey with its value.
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"id":"/subscriptions/s/resourcegroups/rg/providers/microsoft.compute/virtualmachines/vm","tags":{"":"x","env":"dev"}}]}' }
            $Tags = (Invoke-AzGraphQuerySafe -Query 'resources').data[0].tags
            $Tags.PSObject.Properties.Name | Should -Be @('_rda_emptykey', 'env')
            $Tags._rda_emptykey | Should -BeExactly 'x'
        }

        It 'leaves a page with no empty name unchanged when a value is followed by a key holding ": and \"": <Name>' -ForEach @(
            @{ Name = 'colon first'; Page = '{"count":1,"data":[{"x":"v",":\"":1}]}'; Key = ':"' }
            @{ Name = 'space and colon first'; Page = '{"count":1,"data":[{"x":"v"," :ab\"":1}]}'; Key = ' :ab"' }
        ) {
            $script:CurrentPage = $Page
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; $script:CurrentPage }
            $Row = (Invoke-AzGraphQuerySafe -Query 'resources').data[0]
            $Row.PSObject.Properties.Name | Should -Be @('x', $Key)
            Should -Invoke -CommandName Write-Log -Exactly -Times 0
            $EmptyKeyCount = -1
            Protect-AzGraphEmptyKey -Json $Page -Count ([ref]$EmptyKeyCount) | Should -BeExactly $Page
            $EmptyKeyCount | Should -Be 0
        }

        It 'does not rename a key that ends in an escaped quote' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"count":1,"data":[{"a\"":"x","b":""}]}' }
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            $Result.data[0].PSObject.Properties.Name | Should -Be @('a"', 'b')
            $Result.data[0].b | Should -BeExactly ''
            Should -Invoke -CommandName Write-Log -Exactly -Times 0
        }
    }

    Context 'A page with no empty property name' {

        It 'gives the same objects as ConvertFrom-Json and logs nothing: <Name>' -ForEach @(
            @{ Name = 'empty string values'; Page = '{"data":[{"a":"","b":["",""],"c":{"d":""}}],"count":1}' }
            @{ Name = 'a value holding the text "":'; Page = '{"data":[{"a":",\"\":","b":"{\"\": 1}"}],"count":1}' }
            @{ Name = 'a count page'; Page = '{"data":[{"count_":1001}],"count":1}' }
        ) {
            $script:CurrentPage = $Page
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; $script:CurrentPage }
            $Expected = $Page | ConvertFrom-Json | ConvertTo-Json -Depth 20 -Compress
            $Result = Invoke-AzGraphQuerySafe -Query 'resources'
            ($Result | ConvertTo-Json -Depth 20 -Compress) | Should -BeExactly $Expected
            Should -Invoke -CommandName Write-Log -Exactly -Times 0
        }

        It 'still fails on a page that is not JSON' {
            Mock -CommandName az -MockWith { $global:LASTEXITCODE = 0; '{"data":[{"":' }
            $Thrown = $null
            try { Invoke-AzGraphQuerySafe -Query 'resources' | Out-Null } catch { $Thrown = $_.Exception.Message }
            $Thrown | Should -MatchExactly 'could not be parsed as JSON'
        }
    }
}
