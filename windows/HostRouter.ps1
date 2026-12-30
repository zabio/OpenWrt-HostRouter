param([ValidateSet('Monitor','On','Off','Restore','Trial','Inspect','Library')][string]$Mode='Monitor')
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$stateFile=Join-Path $PSScriptRoot 'state.json'
$readyFile=Join-Path $PSScriptRoot 'network.ready'
$offFile=Join-Path $PSScriptRoot 'disabled'
$logFile=Join-Path $PSScriptRoot 'routing.log'
$taskName='OpenWrt Host Router'
$proxyKey='HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
function Set-DirectAccess {
 $current=(Get-ItemProperty -LiteralPath "$proxyKey\Connections").DefaultConnectionSettings
 if($current -and ($current[8] -band 15) -eq 1 -and !(Get-ItemProperty -LiteralPath $proxyKey).ProxyEnable){return}
 # Leave saved server addresses in place, but disable manual, PAC and WPAD use for the current LAN connection.
 if(!('HostRouterInternet' -as [type])){
  Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
public static class HostRouterInternet {
 [StructLayout(LayoutKind.Sequential)] struct Option { public uint id; public long value; }
 [StructLayout(LayoutKind.Sequential)] struct Options {
  public uint size; public IntPtr connection; public uint count, error; public IntPtr items;
 }
 [DllImport("wininet.dll", EntryPoint="InternetSetOptionW", SetLastError=true)]
 static extern bool Set(IntPtr h, int opt, ref Options list, int len);
 [DllImport("wininet.dll", EntryPoint="InternetSetOptionW", SetLastError=true)]
 static extern bool Notify(IntPtr h,int opt,IntPtr data,int len);
 public static void Direct(){
  var item=new Option { id=1, value=1 };
  var list=new Options {size=(uint)Marshal.SizeOf(typeof(Options)), count=1};
  list.items=Marshal.AllocHGlobal(Marshal.SizeOf(item));
  try {
   Marshal.StructureToPtr(item,list.items,false);
   if(!Set(IntPtr.Zero,75,ref list,(int)list.size))throw new Win32Exception(Marshal.GetLastWin32Error());
   Notify(IntPtr.Zero,39,IntPtr.Zero,0);
   Notify(IntPtr.Zero,37,IntPtr.Zero,0);
  } finally {Marshal.FreeHGlobal(list.items);}
 }
}
"@
 }
 [HostRouterInternet]::Direct()
 $props=Get-ItemProperty -LiteralPath $proxyKey
 $cfg=(Get-ItemProperty -LiteralPath "$proxyKey\Connections").DefaultConnectionSettings
 if($props.ProxyEnable -or ($cfg -and ($cfg[8] -band 14))){throw 'Windows proxy could not be disabled.'}
}
function Write-RouterStatus($message) {
 if((Test-Path $logFile) -and (Get-Item $logFile).Length -gt 256KB){Move-Item -LiteralPath $logFile -Destination "$logFile.old" -Force}
 Add-Content -LiteralPath $logFile -Encoding UTF8 -Value ("{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date),$message)
}
function Test-RouterPing([string]$ip){
 $ping=New-Object System.Net.NetworkInformation.Ping
 try {return ($ping.Send($ip,1300).Status -eq 'Success')} catch {return $false} finally {$ping.Dispose()}
}
function Test-RouterReady {
 if(!(Test-RouterPing $gw)){return $false}
 $nbr=Get-NetNeighbor -IPAddress $gw -InterfaceIndex $lan -ErrorAction SilentlyContinue
 if(!$nbr -or $nbr.LinkLayerAddress -ne $routerMachine.GuestMac){return $false}
 $tcp=New-Object System.Net.Sockets.TcpClient
 try {return ($tcp.ConnectAsync($gw,53).Wait(1300) -and $tcp.Connected)}catch{return $false}finally{$tcp.Dispose()}
}
function Test-RouterDns {
 try {
  $answer=Resolve-DnsName -Name www.baidu.com -Server $gw -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop | Where-Object Type -eq 'A'
  return [bool]$answer
 } catch {return $false}
}
function Get-RouterRoute {
 Get-NetRoute -InterfaceIndex $lan -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -NextHop $gw -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Where-Object RouteMetric -eq 4
}
function Update-RouterLease {
 $life=[TimeSpan]::FromSeconds(65)
 $rt=Get-RouterRoute
 if($rt){
   Set-NetRoute -InputObject $rt -ValidLifetime $life -PreferredLifetime $life -ErrorAction Stop
 }else{
   New-NetRoute -DestinationPrefix '0.0.0.0/0' -NextHop $gw -RouteMetric 4 -InterfaceIndex $lan -PolicyStore ActiveStore -ValidLifetime $life -PreferredLifetime $life | Out-Null
 }
}

$uplinkFile=Join-Path $PSScriptRoot 'uplink.txt'
$script:lastUi=''
$script:heartbeat=''
$script:heartbeatAt=[DateTime]::MinValue
function Publish-Link([string]$phase,$link){
 $kind='none';$gateway='-'
 if($link){$kind=$link.Kind;$gateway=$link.Gateway}
 $value="$phase|$kind|$gateway"
 if($script:lastUi -eq $value){return}
 try{
  [IO.File]::WriteAllText("$uplinkFile.new",$value,[Text.Encoding]::ASCII)
  if(Test-Path $uplinkFile){[IO.File]::Replace("$uplinkFile.new",$uplinkFile,"$uplinkFile.old")}else{[IO.File]::Move("$uplinkFile.new",$uplinkFile)}
  $script:lastUi=$value
 }catch{Write-RouterStatus 'Display status update failed.'}
}
function Test-Subnet([string]$a,[string]$b,[int]$length){
 try{
  $one=([ipaddress]$a).GetAddressBytes();$two=([ipaddress]$b).GetAddressBytes()
  if($one.Length -ne 4 -or $two.Length -ne 4 -or $length -le 0 -or $length -gt 32){return $false}
  for($i=0;$i -lt 4 -and $length -gt 0;$i++){
   $shift=[Math]::Max(0,8-$length)
   if(($one[$i] -shr $shift) -ne ($two[$i] -shr $shift)){return $false}
   $length-=8
  }
  return $true
 }catch{return $false}
}
function Test-Collision($address,$prefix){
 foreach($internal in @($hostLan,$natHost)){
  if(Test-Subnet $address $internal ([Math]::Min(24,[int]$prefix))){return $true}
 }
 return $false
}
function Read-Physical {
 $devices=@(Get-NetAdapter -Physical | Where-Object {$_.Status -eq 'Up' -and $_.InterfaceType -in 6,71})
 if(!$devices.Count){return [pscustomobject]@{Links=@();Guards=@();Conflict=$false;Identity=''}}
 $routes=@(Get-NetRoute -PolicyStore ActiveStore -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Where-Object {$_.ifIndex -in $devices.ifIndex -and $_.NextHop -ne '0.0.0.0' -and $_.State -ne 'Dead'})
 $bindings=@(Get-NetAdapterBinding -ComponentID vmware_bridge -ErrorAction SilentlyContinue | Where-Object Enabled)
 $addrs=@(Get-NetIPAddress -AddressFamily IPv4 -PolicyStore ActiveStore -ErrorAction SilentlyContinue | Where-Object {$_.InterfaceIndex -in $devices.ifIndex -and $_.AddressState -eq 'Preferred' -and !$_.SkipAsSource -and $_.IPAddress -notlike '169.254.*'})
 $profiles=@(Get-NetConnectionProfile -ErrorAction SilentlyContinue)
 $dns=@(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue)
 $links=@();$conflict=$false;$guards=@()
 foreach($dev in $devices){
  $id=[int]$dev.ifIndex
  $nic=[string]$dev.InterfaceGuid
  $kind=if($dev.InterfaceType -eq 71){'wifi'}else{'wired'}
  $guards+=[pscustomobject]@{Index=$id;Guid=$nic}
  $ips=@($addrs | Where-Object InterfaceIndex -eq $id)
  foreach($ip in $ips){if(Test-Collision $ip.IPAddress $ip.PrefixLength){$conflict=$true}}
  foreach($route in ($routes | Where-Object ifIndex -eq $id)){
   $gateway=[string]$route.NextHop
   $ip=$ips | Where-Object {Test-Subnet $_.IPAddress $gateway $_.PrefixLength} | Select-Object -First 1
   if(!$ip){continue}
   $metric=[int]$route.RouteMetric+[int]$route.InterfaceMetric
   $bound=$dev.Name -in $bindings.Name
   # The network profile and DHCP DNS are compared only in memory, never logged.
   $profile=($profiles | Where-Object InterfaceIndex -eq $id | ForEach-Object Name) -join ','
   $servers=($dns | Where-Object InterfaceIndex -eq $id | ForEach-Object ServerAddresses) -join ','
   $identity="$nic/$gateway/$($ip.IPAddress)/$($ip.PrefixLength)/$profile/$servers/$bound"
   $links+=[pscustomobject]@{Index=$id;Guid=$nic;Kind=$kind;Gateway=$gateway;Address=$ip.IPAddress;Prefix=[int]$ip.PrefixLength;Metric=$metric;Bound=$bound;Id=$identity}
  }
 }
 $links=@($links | Sort-Object Metric,Index)
 $sig=(@($guards.Guid | Sort-Object) -join ',')+'|'+(@($links.Id) -join '|')
 return [pscustomobject]@{Links=$links;Guards=$guards;Conflict=$conflict;Identity=$sig}
}
function Read-Guest {
 $resp=$null;$reader=$null
 try{
  $req=[Net.HttpWebRequest]::Create("http://$gw/host-uplink.txt")
  $req.Proxy=$null;$req.AllowAutoRedirect=$false;$req.KeepAlive=$false
  $req.Timeout=1600;$req.ReadWriteTimeout=1600
  $req.CachePolicy=New-Object System.Net.Cache.RequestCachePolicy([Net.Cache.RequestCacheLevel]::NoCacheNoStore)
  $resp=$req.GetResponse()
  if([int]$resp.StatusCode -ne 200 -or $resp.ContentLength -le 0 -or $resp.ContentLength -gt 128){return $null}
  $reader=New-Object IO.StreamReader($resp.GetResponseStream())
  $line=$reader.ReadToEnd().Trim()
  if($line -notmatch '^v1 (up|offline|wait) ([0-9.]{7,15}) ([0-9.]{7,15}) ([0-9]{1,12})$'){return $null}
  $status=$Matches[1];$gateway=$Matches[2];$address=$Matches[3];$beat=$Matches[4]
  if($script:heartbeat -ne $beat){$script:heartbeat=$beat;$script:heartbeatAt=[DateTime]::UtcNow}
  if(([DateTime]::UtcNow-$script:heartbeatAt).TotalSeconds -gt 18){return $null}
  return [pscustomobject]@{State=$status;Gateway=$gateway;Address=$address}
 }catch{return $null}finally{if($reader){$reader.Dispose()};if($resp){$resp.Dispose()}}
}
function Select-Uplink($network,$guest){
 $phase='checking';$pick=$network.Links | Select-Object -First 1
 if(!$pick){$phase='offline'}
 elseif($network.Conflict){$phase='conflict'}
 elseif(!($network.Links | Where-Object Bound)){$phase='unbound'}
 elseif(!$guest -or $guest.State -eq 'wait'){$phase='waiting'}
 else{
  $match=$network.Links | Where-Object {$_.Bound -and $_.Gateway -eq $guest.Gateway -and $_.Address -ne $guest.Address -and (Test-Subnet $_.Address $guest.Address $_.Prefix)} | Sort-Object Metric,Index | Select-Object -First 1
  if(!$match){$phase='mismatch'}
  else{
   $pick=$match
   if($guest.State -ne 'up'){$phase='portal'}
  }
 }
 $key=if($phase -eq 'checking'){"$($network.Identity)|$($pick.Guid)|$($guest.Address)"}else{''}
 return [pscustomobject]@{Phase=$phase;Pick=$pick;Key=$key}
}

function Get-GuardSettings($network,$previous){
 $result=@()
 foreach($device in $network.Guards){
  $orig=$null
  if($previous){
   if($previous.Adapters){$orig=$previous.Adapters | Where-Object Guid -eq $device.Guid | Select-Object -First 1}
  }
  if($orig){
   $result+=[pscustomobject]@{Guid=$device.Guid;Forward=$orig.Forward;Ignore6=$orig.Ignore6}
   continue
  }
  $ipv4=Get-NetIPInterface -InterfaceIndex $device.Index -AddressFamily IPv4 -ErrorAction SilentlyContinue
  $ipv6=Get-NetIPInterface -InterfaceIndex $device.Index -AddressFamily IPv6 -ErrorAction SilentlyContinue
  $result+=[pscustomobject]@{Guid=$device.Guid;Forward=[string]$ipv4.Forwarding;Ignore6=[string]$ipv6.IgnoreDefaultRoutes}
 }
 return $result
}
function Write-Snapshot($snapshot){
 $json=$snapshot | ConvertTo-Json -Depth 5 -Compress
 [IO.File]::WriteAllText("$stateFile.new",$json,[Text.Encoding]::ASCII)
 if(Test-Path $stateFile){[IO.File]::Replace("$stateFile.new",$stateFile,"$stateFile.old")}else{[IO.File]::Move("$stateFile.new",$stateFile)}
}
function Protect-Physical($network,$snapshot){
 foreach($dev in $network.Guards){
  $guard=$snapshot.Adapters | Where-Object Guid -eq $dev.Guid | Select-Object -First 1
  if(!$guard){throw 'Physical adapter changed before activation'}
  if($guard.Forward){Set-NetIPInterface -InterfaceIndex $dev.Index -AddressFamily IPv4 -Forwarding Disabled -PolicyStore ActiveStore}
  if($guard.Ignore6){Set-NetIPInterface -InterfaceIndex $dev.Index -AddressFamily IPv6 -IgnoreDefaultRoutes Enabled -PolicyStore ActiveStore}
 }
}
function Restore-HostNetwork {
 if(Test-Path $readyFile){Remove-Item -LiteralPath $readyFile}
 if(!(Test-Path $stateFile)){return}
 $saved=Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json
 if($saved.Version -ne 2 -or !$saved.Adapters){throw 'Unsupported network snapshot. Restore it with its original controller.'}
 if($lan){
  $rt=Get-RouterRoute
  if($rt){$rt | Remove-NetRoute -Confirm:$false}
  $d=Get-DnsClientServerAddress -InterfaceIndex $lan -AddressFamily IPv4 -ErrorAction SilentlyContinue
  if(($d.ServerAddresses -join ',') -eq $gw){$d | Set-DnsClientServerAddress -ResetServerAddresses}
  if(Get-NetIPInterface -InterfaceIndex $lan -AddressFamily IPv4 -ErrorAction SilentlyContinue){
   if($saved.Auto -eq 'Enabled'){Set-NetIPInterface -InterfaceIndex $lan -AddressFamily IPv4 -AutomaticMetric Enabled -PolicyStore ActiveStore}
   else {Set-NetIPInterface -InterfaceIndex $lan -AddressFamily IPv4 -InterfaceMetric $saved.Metric -PolicyStore ActiveStore}
  }
 }
 $old=$saved.Adapters
 $present=@(Get-NetAdapter -Physical)
 foreach($entry in $old){
  $id=($present | Where-Object InterfaceGuid -eq $entry.Guid | Select-Object -First 1).ifIndex
  if(!$id){continue}
  if($entry.Ignore6 -and (Get-NetIPInterface -InterfaceIndex $id -AddressFamily IPv6 -ErrorAction SilentlyContinue)){
   Set-NetIPInterface -InterfaceIndex $id -AddressFamily IPv6 -IgnoreDefaultRoutes $entry.Ignore6 -PolicyStore ActiveStore -ErrorAction Stop
  }
  if($entry.Forward -and (Get-NetIPInterface -InterfaceIndex $id -AddressFamily IPv4 -ErrorAction SilentlyContinue)){
   Set-NetIPInterface -InterfaceIndex $id -AddressFamily IPv4 -Forwarding $entry.Forward -PolicyStore ActiveStore -ErrorAction Stop
  }
 }
 Clear-DnsClientCache
 Set-DirectAccess
 if(!$lan){throw 'Waiting for VMnet1 to restore original settings'}
 Remove-Item -LiteralPath $stateFile
 Write-RouterStatus 'Direct. Restored adapter settings, gateway and DNS. System proxy off.'
}
function Test-Internet {
 if((Test-RouterPing '223.5.5.5') -or (Test-RouterPing '119.29.29.29')){return $true}
 # Guest checks HTTPS independently. On networks that block ICMP also verify
 # that a TLS request from Windows goes through the newly selected route.
 foreach($site in @('https://www.baidu.com/','https://www.microsoft.com/')){
  $resp=$null
  try{
   $request=[Net.HttpWebRequest]::Create($site)
   $request.Proxy=$null;$request.Method='HEAD';$request.Timeout=3200;$request.ReadWriteTimeout=3200
   $request.AllowAutoRedirect=$false;$request.KeepAlive=$false
   $resp=$request.GetResponse()
   if([int]$resp.StatusCode -ge 200 -and [int]$resp.StatusCode -lt 400){return $true}
  }catch{}finally{if($resp){$resp.Dispose()}}
 }
 return $false
}
function Test-SelectedRoute {
 $path=Find-NetRoute -RemoteIPAddress 223.5.5.5 -ErrorAction SilentlyContinue
 return ($gw -in $path.NextHop -and $hostLan -in $path.IPAddress)
}
function Enable-HostRouter($network,$chosen,[bool]$adopt) {
 $v4=Get-NetIPInterface -InterfaceIndex $lan -AddressFamily IPv4
 $d=Get-DnsClientServerAddress -InterfaceIndex $lan -AddressFamily IPv4
 if(!(Get-NetIPAddress -InterfaceIndex $lan -IPAddress $hostLan -ErrorAction SilentlyContinue)){throw 'VMnet1 IP changed'}
 if($adopt){
  $old=Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json
  $snapshot=[pscustomobject]@{Version=2;Auto=$old.Auto;Metric=$old.Metric;Adapters=@(Get-GuardSettings $network $old)}
 }else{
  if($d.ServerAddresses){throw 'Unexpected VMnet1 DNS setting'}
  if(Get-RouterRoute){throw 'Gateway already in use'}
  $snapshot=[pscustomobject]@{Version=2;Auto=$v4.AutomaticMetric.ToString();Metric=$v4.InterfaceMetric;Adapters=@(Get-GuardSettings $network $null)}
 }
 if(Test-Path $offFile){throw 'Paused before activation'}
 Write-Snapshot $snapshot
 Protect-Physical $network $snapshot
 if(!$adopt){
  Set-NetIPInterface -InterfaceIndex $lan -AddressFamily IPv4 -InterfaceMetric 5 -PolicyStore ActiveStore
  Update-RouterLease
  $d | Set-DnsClientServerAddress -ServerAddresses $gw
  Clear-DnsClientCache
  Start-Sleep -Milliseconds 650
 }else{Update-RouterLease}
 if(!(Test-SelectedRoute)){throw 'Windows selected a different gateway'}
 if(!(Test-Internet)){throw 'Upstream validation failed'}
 if(!(Test-RouterDns)){throw 'No DNS response'}
 $again=Select-Uplink (Read-Physical) (Read-Guest)
 if($again.Key -ne $chosen.Key -or (Test-Path $offFile)){throw 'Network changed during validation'}
 Set-DirectAccess
 [IO.File]::WriteAllText($readyFile,[DateTime]::UtcNow.ToString('o'))
 Publish-Link 'active' $chosen.Pick
 Write-RouterStatus ("Active on "+$chosen.Pick.Kind+". Guest gateway, DNS and Internet verified.")
}

# Library mode does not load the deployment profile, read interfaces or start services.
if($Mode -eq 'Library'){return}

. "$PSScriptRoot\Machine.ps1"
$routerMachine=Get-RouterMachine
$lanGuid=$routerMachine.LanGuid
$natHost=($routerMachine.NatNetwork -replace '\.0$','.1')
$lanFile=Join-Path $PSScriptRoot 'lan.txt'
$gw=if(Test-Path -LiteralPath $lanFile){[IO.File]::ReadAllText($lanFile).Trim()}else{$routerMachine.Gateway}
$parsed=[ipaddress]::Parse($gw)
$b=$parsed.GetAddressBytes()
if($b.Length -ne 4 -or $parsed.ToString() -ne $gw -or $b[3] -lt 2 -or $b[3] -gt 127 -or
   !(($b[0] -eq 192 -and $b[1] -eq 168) -or $b[0] -eq 10 -or ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31))){throw 'Invalid VMnet1 configuration'}
$hostLan=($gw -replace '\.\d+$','.1')
# Reserve the /24 containing the Open-Box TUN address range (172.19.0.0/30).
if(($gw -replace '\.\d+$','.0') -in @($routerMachine.NatNetwork,'172.19.0.0')){throw 'Reserved VMnet1 subnet'}

if($Mode -eq 'On'){
 if(Test-Path $offFile){Remove-Item -LiteralPath $offFile}
 Start-ScheduledTask -TaskName $taskName
 exit
}
if($Mode -eq 'Off'){
 New-Item -ItemType File -Path $offFile -Force | Out-Null
 for($i=0;$i -lt 15;$i++){if(!(Test-Path $stateFile) -and (Get-ScheduledTask -TaskName $taskName).State -ne 'Running'){Set-DirectAccess;Publish-Link 'paused' $null;exit};Start-Sleep -Seconds 1}
 Stop-ScheduledTask -TaskName $taskName
 Start-Sleep -Seconds 1
 $Mode='Restore'
}

$lan=(Get-NetAdapter | Where-Object InterfaceGuid -eq $lanGuid | Select-Object -First 1).ifIndex
if($Mode -eq 'Inspect'){
 $n=Read-Physical
 $guest=Read-Guest
 $chosen=Select-Uplink $n $guest
 $n.Links | Format-Table Index,Kind,Gateway,Address,Metric,Bound
 [pscustomobject]@{Phase=$chosen.Phase;Selected=$chosen.Pick.Kind;Guest=$guest.State;Lan=$lan;Reachable=(Test-RouterReady);DNS=(Test-RouterDns);Route=(Test-SelectedRoute);Guards=$n.Guards.Count} | Format-List
 return
}
if($Mode -eq 'Restore'){Restore-HostNetwork;Set-DirectAccess;Publish-Link 'paused' $null;exit}
if($Mode -eq 'Trial'){
 if((Test-Path $stateFile) -or (Test-Path $offFile)){throw 'Trial needs an idle controller'}
 $n=Read-Physical
 $chosen=Select-Uplink $n (Read-Guest)
 if($chosen.Phase -ne 'checking' -or !(Test-RouterReady) -or !(Test-RouterDns)){throw 'Uplink not ready'}
 try{Enable-HostRouter $n $chosen $false;Start-Sleep -Seconds 22}finally{Restore-HostNetwork}
 exit
}
function Test-Adoptable($network,$chosen){
 if(!(Test-Path $stateFile) -or !(Test-Path $readyFile) -or $chosen.Phase -ne 'checking'){return $false}
 if(!(Get-RouterRoute) -or !(Test-SelectedRoute)){return $false}
 $dns=Get-DnsClientServerAddress -InterfaceIndex $lan -AddressFamily IPv4
 if(($dns.ServerAddresses -join ',') -ne $gw){return $false}
 $saved=Get-Content -Raw -LiteralPath $stateFile | ConvertFrom-Json
 if($saved.Version -ne 2 -or !$saved.Adapters){return $false}
 $ids=$saved.Adapters.Guid
 foreach($id in $ids){if($id -notin $network.Guards.Guid){return $false}}
 return $true
}
$activeKey='';$stableKey='';$first=$true;$nextTest=Get-Date
$unhealthy=0;$lastError='';$lastPhase=''
try{
 while(!(Test-Path $offFile)){
  $delay=2
  try{
   if(!$lan){$lan=(Get-NetAdapter | Where-Object InterfaceGuid -eq $lanGuid | Select-Object -First 1).ifIndex}
   $network=Read-Physical
   $guest=$null
   $canProbe=$lan -and $network.Links.Count -gt 0 -and !$network.Conflict
   if($canProbe -and (Test-RouterReady)){$guest=Read-Guest}
   $chosen=Select-Uplink $network $guest
   if($canProbe -and !$guest -and $chosen.Phase -eq 'waiting'){$chosen.Phase='vm'}
   $adopt=$first -and $lan -and (Test-Adoptable $network $chosen)
   $first=$false
   if(!$adopt -and ($activeKey -ne $chosen.Key -or (!$activeKey -and (Test-Path $stateFile)))){
    if(Test-Path $stateFile){Restore-HostNetwork}
    $activeKey=''
   }
   if($chosen.Phase -ne 'checking'){
    if($chosen.Phase -ne $lastPhase){Write-RouterStatus ("Waiting: "+$chosen.Phase)}
    $lastPhase=$chosen.Phase
    Publish-Link $chosen.Phase $chosen.Pick
    $stableKey=''
    $delay=3
   }elseif(!$activeKey){
    if(!$adopt){Publish-Link 'checking' $chosen.Pick}
    if(($adopt -or $stableKey -eq $chosen.Key) -and (Test-RouterDns)){
     if(Test-Path $offFile){break}
     Enable-HostRouter $network $chosen $adopt
     $activeKey=$chosen.Key;$lastPhase='active'
     $nextTest=(Get-Date).AddSeconds(45)
     $unhealthy=0
    }elseif($adopt){Restore-HostNetwork}
    $stableKey=$chosen.Key
   }else{
    if(!(Get-RouterRoute) -or !(Test-SelectedRoute)){throw 'Active default route lost'}
    if((Get-Date) -ge $nextTest){
     $dns=Get-DnsClientServerAddress -InterfaceIndex $lan -AddressFamily IPv4
     if(($dns.ServerAddresses -join ',') -ne $gw){throw 'VMnet1 DNS changed'}
     if((Test-Internet) -and (Test-RouterDns)){
      $unhealthy=0;$nextTest=(Get-Date).AddSeconds(45)
     }else{
      $unhealthy++;if($unhealthy -gt 1){throw 'Upstream validation failed'}
      $nextTest=(Get-Date).AddSeconds(4)
     }
    }
    Update-RouterLease
    $delay=3
   }
   $lastError=''
  }catch{
   $reason=$_.Exception.Message
   if($lastError -ne $reason){Write-RouterStatus ("Fallback at line "+$_.InvocationInfo.ScriptLineNumber+": "+$reason)}
   $lastError=$reason;$first=$false;$activeKey='';$stableKey=''
   Publish-Link 'error' $null
   try{Restore-HostNetwork}catch{Write-RouterStatus 'Restore pending. Retrying.'}
   $lan=$null;$delay=6
  }
  for($j=0;$j -lt $delay -and !(Test-Path $offFile);$j++){Start-Sleep -Seconds 1}
 }
}finally{Restore-HostNetwork;Publish-Link 'paused' $null}
