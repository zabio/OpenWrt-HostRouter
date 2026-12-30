#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Preview)
$ErrorActionPreference='Stop'
$old=(Get-Location).Path
try {
    & "$PSScriptRoot\src\Desktop\Build.ps1" -Preview:$Preview
    if (!(Test-Path -LiteralPath "$PSScriptRoot\build\OpenWrtRouter.exe" -PathType Leaf)) { throw 'Desktop executable missing.' }
} finally {
    Set-Location -LiteralPath $old
}
