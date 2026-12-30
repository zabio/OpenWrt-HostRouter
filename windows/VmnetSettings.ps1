# VMnet1 only. Dot source from the elevated settings controller.
. "$PSScriptRoot\Machine.ps1"
function Assert-VmnetPrivate24([string]$Network) {
    if ($Network -cnotmatch '\A(?:10\.[0-9]{1,3}|172\.(?:1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]{1,3}\.0\z' -or
        ([ipaddress]$Network).ToString() -cne $Network) {
        throw 'A canonical private IPv4 /24 network address is required.'
    }
}
function Get-VmnetHostNumber([string]$Network) {
    $ip = [ipaddress]($Network -replace '\.0$','.1')
    return [BitConverter]::ToInt32($ip.GetAddressBytes(),0)
}
function Test-VmnetOverlaps([string]$Network,[string]$Address,[int]$Bits) {
    if ($Bits -lt 1 -or $Bits -gt 32) { return $false }
    $a=([ipaddress]$Network).GetAddressBytes()
    $b=([ipaddress]$Address).GetAddressBytes()
    for ($i=0; $i -lt 3 -and $Bits -gt 0; $i++) {
        $shift=[Math]::Max(0,8-$Bits)
        if (($a[$i] -shr $shift) -ne ($b[$i] -shr $shift)) { return $false }
        $Bits-=8
    }
    return $true
}
function Assert-VmnetFree([string]$Network,[int]$Index) {
    if ($Network -eq (Get-RouterMachine).NatNetwork) { throw 'Reserved VMnet8 subnet.' }
    foreach ($item in (Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop)) {
        if ($item.InterfaceIndex -ne $Index -and (Test-VmnetOverlaps $Network $item.IPAddress $item.PrefixLength)) {
            throw 'Subnet conflicts with an existing local address.'
        }
    }
    foreach ($r in (Get-NetRoute -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction Stop)) {
        $p=$r.DestinationPrefix.Split('/')
        if ($r.ifIndex -ne $Index -and [int]$p[1] -ge 8 -and (Test-VmnetOverlaps $Network $p[0] ([int]$p[1]))) {
            throw 'Subnet conflicts with another local or routed network.'
        }
    }
}
function Get-VmnetBlock([string]$Text) {
    $sections=[regex]::Matches($Text,'(?ms)^# Virtual ethernet segment 1[ \t]*\r?\n.*?^# End[ \t]*(?=\r?$)')
    if ($sections.Count -ne 1 -or $sections[0].Length -gt 32768 -or
        [regex]::Matches($sections[0].Value,'(?m)^# Virtual ethernet segment ').Count -ne 1) {
        throw 'Unexpected or duplicate VMware DHCP segment 1.'
    }
    return $sections[0]
}
function Convert-VmnetBlock([string]$Block,[string]$From,[string]$To,[string]$Mac) {
    $base=[regex]::Escape($From.Substring(0,$From.Length-1))
    $macText=[regex]::Escape($Mac.Replace('-',':'))
    $patterns=@(
        "subnet\s+$($base)0\s+netmask\s+255\.255\.255\.0\s*\{",
        "range\s+$($base)128\s+$($base)254\s*;",
        "option\s+broadcast-address\s+$($base)255\s*;",
        "option\s+domain-name-servers\s+$($base)1\s*;",
        'host\s+VMnet1\s*\{',
        "hardware\s+ethernet\s+$macText\s*;",
        "fixed-address\s+$($base)1\s*;"
    )
    foreach ($pattern in $patterns) {
        if ([regex]::Matches($Block,'(?im)^[ \t]*'+$pattern).Count -ne 1) { throw 'VMnet1 DHCP layout or adapter identity changed.' }
    }
    if ([regex]::Matches($Block,$base).Count -ne 6 -or [regex]::Matches($Block,'(?im)^[ \t]*(?:subnet|host|range|fixed-address)\s+').Count -ne 4) {
        throw 'Custom VMnet1 DHCP policy found. Refusing to overwrite it.'
    }
    return $Block.Replace($From.Substring(0,$From.Length-1),$To.Substring(0,$To.Length-1))
}
function Get-VmnetAdapterConfig {
    $id=(Get-RouterMachine).LanGuid
    $nic=@(Get-NetAdapter -ErrorAction Stop | Where-Object InterfaceGuid -eq $id)
    if ($nic.Count -ne 1 -or $nic[0].Status -ne 'Up' -or $nic[0].InterfaceDescription -notmatch '(?i)^VMware.*\bVMnet1(?:\s+#\d+)?$') {
        throw 'Expected VMnet1 host adapter is not available.'
    }
    $cfg=@(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter "SettingID='$id'" -OperationTimeoutSec 6 -ErrorAction Stop)
    if ($cfg.Count -ne 1 -or $cfg[0].InterfaceIndex -ne $nic[0].ifIndex -or !$cfg[0].DHCPEnabled) { throw 'VMnet1 must use VMware DHCP.' }
    return [pscustomobject]@{Index=[int]$nic[0].ifIndex;Mac=[string]$nic[0].MacAddress;Config=$cfg[0]}
}
function Test-VmnetLease([int]$Index,[string]$Network) {
    $addr=@(Get-NetIPAddress -InterfaceIndex $Index -AddressFamily IPv4 -ErrorAction SilentlyContinue)
    return ($addr.Count -eq 1 -and $addr[0].PrefixLength -eq 24 -and $addr[0].PrefixOrigin -eq 'Dhcp' -and
        $addr[0].AddressState -eq 'Preferred' -and $addr[0].IPAddress -eq ($Network -replace '\.0$','.1'))
}
function Get-VmnetSettingsState {
    $ErrorActionPreference='Stop'
    if (![Environment]::Is64BitProcess -or !([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw '64-bit administrator privileges are required.'
    }
    $file=Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'VMware\vmnetdhcp.conf'
    $cfg='SOFTWARE\VMware, Inc.\VMnetLib\VMnetConfig\vmnet1'
    $par='SYSTEM\CurrentControlSet\Services\VMnetDHCP\Parameters'
    $seg="$par\VirtualEthernetSegments\1"
    $root=[Microsoft.Win32.Registry]::LocalMachine
    $one=$null;$two=$null;$stream=$null
    try {
        $one=$root.OpenSubKey($cfg,$true)
        $two=$root.OpenSubKey($seg,$true)
        if (!$one -or !$two -or $one.GetValueKind('IPSubnetAddress') -ne 'String' -or $two.GetValueKind('HostIpAddress') -ne 'DWord' -or
            $two.GetValue('ListenTo') -ne 1) { throw 'Unexpected VMware registry format.' }
        if ((Get-ItemPropertyValue -LiteralPath "HKLM:\$par" -Name ConfFile) -ne $file -or
            (Get-ItemPropertyValue -LiteralPath "HKLM:\$cfg\DHCP" -Name UseDHCP) -ne 1 -or
            (Get-ItemPropertyValue -LiteralPath "HKLM:\$cfg\Adapter" -Name UseAdapter) -ne 1) {
            throw 'VMnet1 or its DHCP server uses a different configuration.'
        }
        $net=$one.GetValue('IPSubnetAddress')
        $number=$two.GetValue('HostIpAddress')
        $item=Get-Item -LiteralPath $file
        if ($item.Length -lt 1 -or $item.Length -gt 1048576 -or $item.IsReadOnly -or
            ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or ($item.Directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected VMware DHCP configuration file.'
        }
        $stream=[IO.File]::Open($file,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::ReadWrite)
        $bytes=New-Object byte[] ([int]$stream.Length)
        if ($stream.Read($bytes,0,$bytes.Length) -ne $bytes.Length) { throw 'Cannot read the entire VMware DHCP file.' }
    } finally {
        if ($stream) { $stream.Dispose() }
        if ($one) { $one.Dispose() }
        if ($two) { $two.Dispose() }
    }
    $service=Get-Service -Name VMnetDHCP
    if (@($service.DependentServices | Where-Object Status -ne Stopped).Count -gt 0 -or $service.StartType -eq 'Disabled') { throw 'VMware DHCP cannot be restarted safely.' }
    $adapter=Get-VmnetAdapterConfig
    $text=[Text.Encoding]::GetEncoding(28591).GetString($bytes)
    $block=Get-VmnetBlock $text
    return [pscustomobject]@{
        File=$file;Text=$text;Block=$block;Network=$net;Number=$number
        NetKey=$cfg;HostKey=$seg;Adapter=$adapter;Service=$service
    }
}
function Get-VmnetPlan {
    param([Parameter(Mandatory=$true)][string]$From,[Parameter(Mandatory=$true)][string]$To)
    $ErrorActionPreference='Stop'
    Assert-VmnetPrivate24 $From
    Assert-VmnetPrivate24 $To
    $p=[pscustomobject]@{Version=1;Changed=($From -ne $To);From=$From;To=$To;OriginalSegment=''}
    if (!$p.Changed) { return $p }
    $s=Get-VmnetSettingsState
    Assert-VmnetFree $To $s.Adapter.Index
    if ($s.Network -ne $From -or $s.Number -ne (Get-VmnetHostNumber $From) -or $s.Service.Status -ne 'Running' -or
        !(Test-VmnetLease $s.Adapter.Index $From)) { throw 'VMnet1 DHCP lease or registry is inconsistent.' }
    $null=Convert-VmnetBlock $s.Block.Value $From $To $s.Adapter.Mac
    $p.OriginalSegment=[Convert]::ToBase64String([Text.Encoding]::GetEncoding(28591).GetBytes($s.Block.Value))
    return $p
}
function Write-VmnetBlock($State,[string]$Block) {
    if ($State.Block.Value -ceq $Block) { return }
    # Keep every other byte, line ending and ACL. Replace only the exact validated block.
    $enc=[Text.Encoding]::GetEncoding(28591)
    $text=$State.Text.Remove($State.Block.Index,$State.Block.Length).Insert($State.Block.Index,$Block)
    $file=$State.File
    $temp=$file+'.'+[guid]::NewGuid().ToString('N')+'.tmp'
    $out=[IO.File]::Open($temp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try {
        try {
            $bytes=$enc.GetBytes($text)
            $out.Write($bytes,0,$bytes.Length)
            $out.Flush($true)
        } finally { $out.Dispose() }
        if (!$State.Text.Equals($enc.GetString([IO.File]::ReadAllBytes($file)),[StringComparison]::Ordinal)) {
            throw 'VMware DHCP file changed during update.'
        }
        $backup=$file+'.'+[guid]::NewGuid().ToString('N')+'.original'
        [IO.File]::Replace($temp,$file,$backup)
        Remove-Item -LiteralPath $backup -ErrorAction SilentlyContinue
    } finally {
        if ([IO.File]::Exists($temp)) { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue }
    }
}
function Set-VmnetLease($Adapter,[string]$Network) {
    # Bind the DHCP call to this WMI instance. Never renew every interface.
    for ($attempt=0; $attempt -lt 2; $attempt++) {
        if (Test-VmnetLease $Adapter.Index $Network) { return }
        try {
            $null=Invoke-CimMethod -InputObject $Adapter.Config -MethodName RenewDHCPLease -OperationTimeoutSec 10 -ErrorAction Stop
        } catch { if ($attempt -eq 1) { throw } }
        for ($i=0;$i -lt 8;$i++) {
            Start-Sleep -Milliseconds 500
            if (Test-VmnetLease $Adapter.Index $Network) { return }
        }
    }
    throw 'Timed out waiting for the VMnet1 .1/24 DHCP lease.'
}
function Invoke-VmnetTransition($Plan,[bool]$Undo) {
    $ErrorActionPreference='Stop'
    if ($Plan.Version -ne 1) { throw 'Unsupported VMnet1 plan version.' }
    $from=[string]$Plan.From;$to=[string]$Plan.To
    Assert-VmnetPrivate24 $from
    Assert-VmnetPrivate24 $to
    if ($from -eq $to) { return }
    $s=Get-VmnetSettingsState
    if (!$Undo) { Assert-VmnetFree $to $s.Adapter.Index }
    $source=[Text.Encoding]::GetEncoding(28591).GetString([Convert]::FromBase64String([string]$Plan.OriginalSegment))
    $next=Convert-VmnetBlock $source $from $to $s.Adapter.Mac
    $oldNumber=Get-VmnetHostNumber $from
    $newNumber=Get-VmnetHostNumber $to
    if ($s.Network -notin @($from,$to) -or $s.Number -notin @($oldNumber,$newNumber) -or
        (!$source.Equals($s.Block.Value,[StringComparison]::Ordinal) -and !$next.Equals($s.Block.Value,[StringComparison]::Ordinal))) {
        throw 'VMnet1 changed since its migration plan was created.'
    }
    $desired=$to;$number=$newNumber;$block=$next
    if ($Undo) { $desired=$from;$number=$oldNumber;$block=$source }
    $service=$s.Service
    $wait=[TimeSpan]::FromSeconds(8)
    if ($service.Status -eq 'StopPending') { $service.WaitForStatus('Stopped',$wait) }
    if ($service.Status -eq 'StartPending') { $service.WaitForStatus('Running',$wait) }
    if ($service.Status -notin @('Running','Stopped')) { throw 'VMware DHCP is in an unexpected state.' }
    $update=($s.Network -ne $desired -or $s.Number -ne $number -or $s.Block.Value -cne $block)
    if (!$update -and $service.Status -eq 'Running' -and (Test-VmnetLease $s.Adapter.Index $desired)) { return }
    $previous=if($Undo){$to}else{$from}
    if (Test-VmnetLease $s.Adapter.Index $previous) {
        $res=Invoke-CimMethod -InputObject $s.Adapter.Config -MethodName ReleaseDHCPLease -OperationTimeoutSec 8 -ErrorAction Stop
        if ($res.ReturnValue -ne 0 -and (Test-VmnetLease $s.Adapter.Index $previous)) { throw 'VMnet1 lease release failed.' }
    }
    if ($update) {
        if ($service.Status -eq 'Running') {
            $service.Stop()
            $service.WaitForStatus('Stopped',$wait)
        }
        Write-VmnetBlock $s $block
        $root=[Microsoft.Win32.Registry]::LocalMachine
        $netKey=$root.OpenSubKey($s.NetKey,$true)
        try { $netKey.SetValue('IPSubnetAddress',$desired,[Microsoft.Win32.RegistryValueKind]::String) } finally { $netKey.Dispose() }
        $hostKey=$root.OpenSubKey($s.HostKey,$true)
        try { $hostKey.SetValue('HostIpAddress',[int]$number,[Microsoft.Win32.RegistryValueKind]::DWord) } finally { $hostKey.Dispose() }
    }
    $service.Refresh()
    if ($service.Status -eq 'Stopped') {
        $service.Start()
        $service.WaitForStatus('Running',$wait)
    }
    Set-VmnetLease $s.Adapter $desired
    $check=Get-VmnetSettingsState
    if ($check.Network -ne $desired -or $check.Number -ne $number -or $check.Block.Value -cne $block -or
        $check.Service.Status -ne 'Running' -or !(Test-VmnetLease $check.Adapter.Index $desired)) {
        throw 'VMnet1 configuration verification failed.'
    }
}
function Set-VmnetPlan {
    param([Parameter(Mandatory=$true)]$Plan)
    Invoke-VmnetTransition $Plan $false
}
function Restore-VmnetPlan {
    param([Parameter(Mandatory=$true)]$Plan)
    Invoke-VmnetTransition $Plan $true
}
