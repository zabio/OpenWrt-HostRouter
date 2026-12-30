#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
foreach($area in 'windows','src','tests'){
    Get-ChildItem -LiteralPath (Join-Path $root $area) -Filter '*.ps1' -Recurse -File | ForEach-Object {
        $tokens=$null;$issues=$null
        [void][Management.Automation.Language.Parser]::ParseFile($_.FullName,[ref]$tokens,[ref]$issues)
        if($issues){throw "Parse error in $($_.Name): $($issues[0].Message)"}
    }
}
& "$PSScriptRoot\Test-Machine.ps1"
& "$PSScriptRoot\Test-Mobility.ps1"
& "$root\Build.ps1" -Preview
Write-Output 'PASS: offline tests. No live route, VM or installed application was used.'
