# Offline regression checks. Synthetic examples only, no live route or adapter access.
$ErrorActionPreference='Stop'
$controller=Join-Path (Split-Path -Parent $PSScriptRoot) 'windows\HostRouter.ps1'
. $controller -Mode Library

# Fail if a selector starts calling a system command in a future revision.
function Get-NetAdapter { throw 'Unexpected network adapter read in offline test.' }
function Get-NetIPInterface { throw 'Unexpected live interface read in offline test.' }
function Get-NetRoute { throw 'Unexpected route read in offline test.' }
function Get-RouterMachine { throw 'Offline tests must not use machine.json.' }
function Assert-Mobility([bool]$Condition,[string]$Name) {
    if (!$Condition) { throw "FAIL: $Name" }
    Write-Output "PASS: $Name"
}
function Assert-Choice([string]$Name,[string]$Phase,[string]$Kind) {
    $choice=Select-Uplink $network $appliance
    Assert-Mobility ($choice.Phase -eq $Phase -and (!$Kind -or $choice.Pick.Kind -eq $Kind) -and
        (($choice.Phase -eq 'checking') -eq [bool]$choice.Key)) $Name
}

$wifi=[pscustomobject]@{
    Guid='wireless';Index=2;Kind='wifi';Bound=$true;Metric=40
    Gateway='192.0.2.1';Address='192.0.2.7';Prefix=28
}
$ethernet=[pscustomobject]@{
    Guid='ethernet';Index=1;Kind='wired';Bound=$true;Metric=20
    Gateway='198.51.100.1';Address='198.51.100.7';Prefix=24
}
$network=[pscustomobject]@{Links=@();Conflict=$false;Identity='network-a'}
$appliance=[pscustomobject]@{State='up';Address='192.0.2.8';Gateway='192.0.2.1'}

Assert-Choice 'No physical route' offline ''
$network.Links=@($wifi)
Assert-Choice 'A bridged Wi-Fi hotspot with a /28 prefix' checking wifi
$before=(Select-Uplink $network $appliance).Key
$network.Identity='network-b'
Assert-Mobility ((Select-Uplink $network $appliance).Key -ne $before) 'Profile change with the same gateway'

$network.Links=@($ethernet,$wifi)
Assert-Choice 'Match bridge even when a different route has lower cost' checking wifi
$appliance.Address='192.0.2.23'
Assert-Choice 'Reject a stale lease outside the /28' mismatch ''
$appliance.Address=$wifi.Address
Assert-Choice 'Host and guest cannot share an address' mismatch ''
$appliance.Address='198.51.100.8'
$appliance.Gateway='198.51.100.1'
Assert-Choice 'Returning to Ethernet' checking wired
$appliance.State='offline'
Assert-Choice 'Portal or upstream outage' portal wired
$appliance.State='wait'
Assert-Choice 'Wait for the guest DHCP lease' waiting ''
$appliance=$null
Assert-Choice 'Missing guest status' waiting ''
$ethernet.Bound=$false
$wifi.Bound=$false
Assert-Choice 'No VMware bridge binding' unbound ''
$network.Conflict=$true
Assert-Choice 'Address conflict takes precedence' conflict ''

$hostLan='192.0.2.1'
$natHost='198.51.100.1'
Assert-Mobility (Test-Collision '192.0.2.150' 27) 'Physical subnet within VMnet1'
Assert-Mobility (Test-Collision '198.51.100.22' 24) 'Reserved NAT subnet'
$hostLan='192.168.56.1'
Assert-Mobility (Test-Collision '192.168.57.9' 23) 'Physical supernet spans VMnet1'
Assert-Mobility (!(Test-Collision '203.0.113.9' 24)) 'Non-overlapping subnet'
Assert-Mobility (!(Test-Subnet '192.0.2.1' '192.0.2.17' 28)) 'Compare partial prefix bytes'
Assert-Mobility (!(Test-Subnet 'invalid' '192.0.2.17' 24)) 'Invalid network address'

$old=[pscustomobject]@{Version=2;Adapters=@(
    [pscustomobject]@{Guid='ethernet';Forward='Disabled';Ignore6='Enabled'},
    [pscustomobject]@{Guid='wireless';Forward='Enabled';Ignore6='Disabled'}
)}
$guards=[pscustomobject]@{Guards=@($wifi,$ethernet)}
$restored=@(Get-GuardSettings $guards $old)
Assert-Mobility ($restored.Count -eq 2 -and $restored[0].Forward -eq 'Enabled' -and
    $restored[1].Ignore6 -eq 'Enabled') 'Restore per-adapter original values by identity'
