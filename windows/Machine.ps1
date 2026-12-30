# Shared by both the privileged installation checks and the local controller.
# Data files are JSON only. No caller-supplied code or command lines are evaluated.
function Test-RouterPrivateAddress([string]$Address) {
    $ip = $null
    if (![ipaddress]::TryParse($Address,[ref]$ip) -or $ip.ToString() -cne $Address) { return $false }
    $b = $ip.GetAddressBytes()
    return ($b.Length -eq 4 -and ($b[0] -eq 10 -or
        ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) -or ($b[0] -eq 192 -and $b[1] -eq 168)))
}

function Assert-RouterMachine {
    param([Parameter(Mandatory=$true)]$Machine)
    $keys=@('LanGuid','GuestMac','GuestCertificateSha256','Gateway','NatNetwork','VmxPath','VmrunPath')
    if (@($Machine.PSObject.Properties.Name | Where-Object { $_ -notin $keys }).Count) { throw 'Unexpected machine profile fields.' }
    foreach ($key in $keys) {
        $v = $Machine.$key
        if ($v -isnot [string] -or [string]::IsNullOrWhiteSpace($v) -or $v -match '[\x00-\x1f"]') { throw "Invalid field: $key" }
    }
    $id = [guid]::Empty
    if (![guid]::TryParseExact($Machine.LanGuid,'B',[ref]$id) -or $id -eq [guid]::Empty) { throw 'Invalid VMnet1 GUID.' }
    if ($Machine.GuestMac -cnotmatch '^[\dA-F]{2}(-[\dA-F]{2}){5}$' -or
        $Machine.GuestMac -eq '00-00-00-00-00-00' -or ([Convert]::ToInt32($Machine.GuestMac.Substring(0,2),16) -band 1)) {
        throw 'Supply the unicast LAN MAC of the guest.'
    }
    if ($Machine.GuestCertificateSha256 -cnotmatch '^[0-9A-F]{64}$' -or $Machine.GuestCertificateSha256 -match '^([A-F0-9])\1+$') {
        throw 'The SHA-256 certificate fingerprint is missing or invalid.'
    }
    if (!(Test-RouterPrivateAddress $Machine.Gateway) -or !(Test-RouterPrivateAddress $Machine.NatNetwork) -or
        $Machine.NatNetwork -notmatch '\.0$') { throw 'Use private IPv4 addresses, with VMnet8 specified as its network address.' }
    $network=$Machine.Gateway -replace '\.\d+$','.0'
    $last=[int]$Machine.Gateway.Split('.')[3]
    if ($last -lt 2 -or $last -gt 127 -or $network -eq $Machine.NatNetwork -or $network -eq '172.19.0.0') {
        throw 'Reserved or conflicting LAN address.'
    }
    foreach ($key in @('VmxPath','VmrunPath')) {
        $v=$Machine.$key
        if ($v -notmatch '^[a-z]:\\' -or $v.Substring(2).Contains(':') -or
            [IO.Path]::GetFullPath($v) -ne $v) { throw "Expected an absolute local path for $key." }
    }
    if ([IO.Path]::GetFileName($Machine.VmrunPath) -ne 'vmrun.exe' -or
        [IO.Path]::GetExtension($Machine.VmxPath) -ne '.vmx') { throw 'Invalid VMware paths.' }
}

function Get-RouterMachine {
    param([string]$Path=(Join-Path $PSScriptRoot 'machine.json'))
    $fi=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($fi.Length -gt 16384 -or $fi.PSIsContainer -or ($fi.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Invalid local machine file.'
    }
    $obj=[IO.File]::ReadAllText($fi.FullName,[Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
    Assert-RouterMachine -Machine $obj
    return $obj
}

function Get-RouterAdapter {
    param([ValidateSet(1,8)][int]$Number)
    $nic=@(Get-NetAdapter -ErrorAction Stop | Where-Object {
        $_.InterfaceDescription -match "(?i)VMware.*\bVMnet$Number\b" -and !$_.HardwareInterface
    })
    if ($nic.Count -ne 1) { throw "Expected exactly one VMware VMnet$Number host adapter." }
    $addresses=@(Get-NetIPAddress -InterfaceIndex $nic[0].ifIndex -AddressFamily IPv4 -ErrorAction Stop | Where-Object {
        $_.PrefixLength -eq 24 -and $_.AddressState -eq 'Preferred' -and !$_.SkipAsSource -and $_.IPAddress -match '\.1$'
    })
    if ($addresses.Count -ne 1) { throw "VMnet$Number needs a single active host address ending .1/24." }
    return [pscustomobject]@{
        Id=([guid]$nic[0].InterfaceGuid).ToString('B').ToUpperInvariant()
        Network=($addresses[0].IPAddress -replace '\.1$','.0')
        Index=$nic[0].ifIndex
    }
}
