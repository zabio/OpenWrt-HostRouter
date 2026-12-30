$ErrorActionPreference='Stop'
. "$PSScriptRoot\..\windows\Machine.ps1"
# These fields are generated only in memory. No local VMware or network query.
$profile=[pscustomobject]@{
    LanGuid=[guid]::NewGuid().ToString('B').ToUpperInvariant()
    GuestMac=('02-' + (@(1..5 | ForEach-Object {'{0:X2}' -f $_}) -join '-'))
    GuestCertificateSha256=('AB12' * 16)
    Gateway='192.168.56.2'
    NatNetwork='192.168.57.0'
    VmxPath='C:\Example\vm\test.vmx'
    VmrunPath='C:\Example\VMware\vmrun.exe'
}
Assert-RouterMachine $profile
$cases=@{
    LanGuid='invalid'
    GuestMac='none'
    GuestCertificateSha256=('0'*64)
    Gateway='192.168.56.128'
    NatNetwork='192.168.56.0'
    VmxPath='..\test.vmx'
    VmrunPath='C:\Example\other.exe'
}
foreach ($key in $cases.Keys) {
    $bad=($profile | ConvertTo-Json | ConvertFrom-Json)
    $bad.$key=$cases[$key]
    $rejected=$false
    try{Assert-RouterMachine $bad}catch{$rejected=$true}
    if(!$rejected){throw "Invalid $key accepted."}
}
$reject=$false
try{Get-RouterMachine -Path "$PSScriptRoot\..\windows\machine.example.json" | Out-Null}catch{$reject=$true}
if(!$reject){throw 'The public template must not act as a private profile.'}
# Compile only the certificate-pinning helper, using the test profile instead
# of the installed settings. No RPC calls or guest modifications.
. "$PSScriptRoot\..\windows\GuestApi.ps1"
function Get-RouterMachine {return $profile}
Initialize-GuestApi
if(!('OpenWrtHostRouter.GuestApi' -as [type])){throw 'Missing guest API type.'}
Write-Output 'PASS: profile validation, negative cases, placeholder rejection and guest API compilation.'
