param([Parameter(Mandatory=$true)][string]$From,[Parameter(Mandatory=$true)][string]$Target,[switch]$CheckOnly)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
Set-Location -LiteralPath $PSScriptRoot
. "$PSScriptRoot\Machine.ps1"
$routerMachine=Get-RouterMachine
. "$PSScriptRoot\GuestApi.ps1"
. "$PSScriptRoot\VmnetSettings.ps1"
$profilePath=Join-Path $PSScriptRoot 'lan.txt'
$journal=Join-Path $PSScriptRoot 'lan.transaction.json'
$policy=Join-Path $PSScriptRoot 'HostRouter.ps1'
$disabled=Join-Path $PSScriptRoot 'disabled'
$task='OpenWrt Host Router'
function Write-LanFile([string]$Path,[string]$Text){
 [IO.File]::WriteAllText("$Path.new",$Text,[Text.Encoding]::ASCII)
 if(Test-Path -LiteralPath $Path){[IO.File]::Replace("$Path.new",$Path,"$Path.bak")}
 else{[IO.File]::Move("$Path.new",$Path)}
}
function Get-Prefix([string]$Ip){
 if($Ip -notmatch '^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$' -or [ipaddress]::Parse($Ip).ToString() -ne $Ip){throw 'Invalid address'}
 $n=([ipaddress]$Ip).GetAddressBytes()[3]
 if($n -lt 2 -or $n -gt 127){throw 'Reserved host number'}
 $prefix=($Ip -replace '\.\d+$','.0')
 Assert-VmnetPrivate24 $prefix
 # The /24 containing the Open-Box TUN range (172.19.0.0/30) cannot be the LAN.
 if($prefix -in @($routerMachine.NatNetwork,'172.19.0.0')){throw 'Reserved network'}
 return $prefix
}
function Set-Monitor([string]$mode){
 & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File $policy -Mode $mode
 if($LASTEXITCODE -ne 0){throw 'Controller failed'}
 if($mode -eq 'Off' -and ((Test-Path "$PSScriptRoot\state.json") -or (Get-ScheduledTask -TaskName $task).State -eq 'Running')){throw 'Pause not complete'}
}
function Check-Socket([string]$Ip,[int]$Port){
 $tcp=New-Object Net.Sockets.TcpClient
 try{return $tcp.ConnectAsync($Ip,$Port).Wait(1100) -and $tcp.Connected}catch{return $false}finally{$tcp.Dispose()}
}
function Test-Appliance([string]$Ip){
 if(!(Check-Socket $Ip 443)){return $false}
 $nic=Get-NetAdapter | Where-Object InterfaceGuid -eq $routerMachine.LanGuid | Select-Object -First 1
 if(!$nic){return $false}
 $nbr=Get-NetNeighbor -AddressFamily IPv4 -IPAddress $Ip -InterfaceIndex $nic.ifIndex -ErrorAction SilentlyContinue
 return ($nbr.LinkLayerAddress -eq $routerMachine.GuestMac -and $nbr.State -ne 'Unreachable')
}
function Check-Address([string]$Ip,[string]$Token,[bool]$checkBox){
 if(!(Test-Appliance $Ip)){return $false}
 try{
  if((Get-GuestLan -Ip $Ip -Token $Token) -ne "$Ip/24"){return $false}
  if(!(Check-Socket $Ip 53) -or !(Check-Socket $Ip 80)){return $false}
  if($checkBox -and !(Check-Socket $Ip 3036)){return $false}
  $dns=Resolve-DnsName -Name www.baidu.com -Type A -Server $Ip -QuickTimeout -DnsOnly -NoHostsFile -ErrorAction Stop | Where-Object Type -eq A
  return [bool]$dns
 }catch{return $false}
}
function Wait-Ui([int]$ms){
 $watch=[Diagnostics.Stopwatch]::StartNew()
 while($watch.ElapsedMilliseconds -lt $ms){[Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 120}
}
function Show-ProgressStep([string]$message,[int]$value){
 $script:caption.Text=$message;$script:progress.Value=$value;$script:dialog.Refresh()
 [Windows.Forms.Application]::DoEvents()
}
function Read-LanPassword {
 Add-Type -AssemblyName PresentationFramework
 [xml]$view=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Title="确认网段变更" Width="470" Height="316" WindowStartupLocation="CenterScreen" Topmost="True" ResizeMode="NoResize" Background="#F5F8FC" FontFamily="Microsoft YaHei UI" FontSize="13" Foreground="#172D43">
<StackPanel Margin="24,18">
<TextBlock Text="验证 OpenWrt 身份" FontSize="18" FontWeight="SemiBold"/>
<TextBlock Name="Addresses" Margin="0,10" FontWeight="SemiBold" Foreground="#006F59"/>
<TextBlock Text="请输入这台 OpenWrt 的 root 密码。密码仅用于本次验证，不保存。" TextWrapping="Wrap" Margin="0,2,0,9"/>
<PasswordBox Name="Secret" Height="35" Padding="8,5" BorderBrush="#A0B8CA" MaxLength="256"/>
<TextBlock Text="确认后会短暂直连。请勿关闭虚拟机或断开网络。" Margin="0,10,0,15" FontSize="12" Foreground="#5B7186"/>
<StackPanel Orientation="Horizontal" HorizontalAlignment="Right"><Button Width="75" Height="33" IsCancel="True" Margin="0,0,10,0">取消</Button><Button Name="OK" Width="120" Height="33" Background="#097A64" BorderThickness="0" Foreground="White" IsDefault="True">验证并更改</Button></StackPanel>
</StackPanel></Window>
'@
 $w=[Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader $view))
 $w.FindName('Addresses').Text="$From    →    $Target"
 $inputBox=$w.FindName('Secret')
 $w.FindName('OK').Add_Click({if($inputBox.SecurePassword.Length){$w.DialogResult=$true}})
 $w.Add_ContentRendered({[void]$inputBox.Focus()})
 if($w.ShowDialog() -ne $true){return $null}
 $s=$inputBox.SecurePassword;$inputBox.Clear()
 return $s
}
function Start-LanProgress{
 $script:dialog=New-Object Windows.Forms.Form
 $dialog.Text='旁路由网段设置';$dialog.TopMost=$true;$dialog.StartPosition='CenterScreen'
 $dialog.ClientSize=New-Object Drawing.Size(410,108)
 $dialog.FormBorderStyle='FixedDialog';$dialog.ControlBox=$false
 $script:caption=New-Object Windows.Forms.Label
 $caption.Location=New-Object Drawing.Point(16,15);$caption.Size=New-Object Drawing.Size(380,44)
 $caption.Font=New-Object Drawing.Font('Microsoft YaHei UI',10)
 $script:progress=New-Object Windows.Forms.ProgressBar
 $progress.Location=New-Object Drawing.Point(17,66);$progress.Size=New-Object Drawing.Size(375,14)
 $dialog.Controls.Add($caption);$dialog.Controls.Add($progress)
 $dialog.Show()
}
function Notice([string]$text){
 if($script:dialog){$script:dialog.Hide()}
 [void][Windows.Forms.MessageBox]::Show($text,'旁路由网段设置','OK','Information','Button1','DefaultDesktopOnly')
}
function Get-Plan{
 $source=Get-Prefix $From;$next=Get-Prefix $Target
 if($From -eq $Target){throw 'Address unchanged'}
 $current=if(Test-Path $profilePath){[IO.File]::ReadAllText($profilePath).Trim()}else{$routerMachine.Gateway}
 if($current -ne $From){throw 'Host settings changed'}
 $result=Get-VmnetPlan -From $source -To $next
 if(!(Test-Appliance $From)){throw 'Guest offline'}
 if(!$result.Changed){
  $nic=Get-VmnetAdapterConfig
  if(!(Test-VmnetLease $nic.Index $source)){throw 'VMnet1 lease changed'}
  $ping=New-Object Net.NetworkInformation.Ping
  try{$answer=$ping.Send($Target,850)}finally{$ping.Dispose()}
  $other=Get-NetNeighbor -InterfaceIndex $nic.Index -IPAddress $Target -ErrorAction SilentlyContinue
  if($answer.Status -eq 'Success' -or ($other -and $other.State -notin 'Unreachable','Incomplete' -and $other.LinkLayerAddress -match '[1-9a-f]')){throw 'Host already in use'}
 }
 return $result
}
if($CheckOnly){
 $candidate=Get-Plan
 Initialize-GuestApi
 Write-Output "Host and guest checks passed. New subnet = $($candidate.To)"
 exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$locked=$false;$pending=$false;$success=$false;$attempted=$false;$hostTouched=$false;$outcome=1
$mutex=New-Object Threading.Mutex($false,'Local\OpenWrtHostRouter-NetworkSettings')
$script:dialog=$null
$secret=$null;$sid=$null;$resume=$false;$restoreRequired=$false
$message='';$phase='检查网段和虚拟机'
try{
 try{$locked=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$locked=$true}
 if(!$locked){throw 'Busy'}
 if(Test-Path -LiteralPath $journal){
  $phase='恢复未完成的配置'
  $j=Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json
  if($j.Confirmed){
   Write-LanFile $profilePath $j.Target
  }else{
   if([DateTime]::UtcNow -lt [datetime]::Parse($j.Started).ToUniversalTime().AddSeconds(180)){throw 'Pending transaction'}
   Restore-VmnetPlan -Plan $j.Plan
   Write-LanFile $profilePath $j.From
  }
  if($j.Resume){Set-Monitor 'On'}
  Remove-Item -LiteralPath $journal -ErrorAction Stop
  Notice '已从未完成的配置中恢复。请重新打开助手查看当前网段。'
  exit 2
 }
 $plan=Get-Plan
 $phase='验证 OpenWrt 密码和证书'
 Initialize-GuestApi
 $secret=Read-LanPassword
 if(!$secret){exit 2}
 Start-LanProgress
 Show-ProgressStep '验证 OpenWrt 管理证书和当前 LAN 地址…' 10
 $sid=New-GuestSession -Ip $From -Password $secret
 $secret.Dispose();$secret=$null
 if((Get-GuestLan -Ip $From -Token $sid) -ne "$From/24"){throw 'Guest address changed'}
 $boxAvailable=Check-Socket $From 3036
 $phase='再次核对网络'
 $plan=Get-Plan
 $resume=(!(Test-Path $disabled) -and (Get-ScheduledTask -TaskName $task).State -eq 'Running')
 $record=[pscustomobject]@{Plan=$plan;From=$From;Target=$Target;Confirmed=$false;Resume=$resume;Started=[DateTime]::UtcNow.ToString('o')}
 $phase='暂停接管'
 Show-ProgressStep '保留当前网络设置，暂时切换到直连…' 20
 Write-LanFile $journal ($record|ConvertTo-Json -Depth 8 -Compress)
 $pending=$true
 $restoreRequired=$resume
 if($resume -or (Test-Path "$PSScriptRoot\state.json")){Set-Monitor 'Off'}
 $phase='设置 OpenWrt 的 LAN 地址'
 Show-ProgressStep '请求临时地址，未确认的改动会自动撤销…' 35
 $attempted=$true;$clock=[Diagnostics.Stopwatch]::StartNew()
 Set-GuestLan -Ip $From -Token $sid -Target $Target
 if($plan.Changed){
  $phase='更新 VMnet1 和 DHCP'
  Show-ProgressStep '正在更新 VMware DHCP 和本机地址…' 52
  $hostTouched=$true
  Set-VmnetPlan -Plan $plan
 }
 $phase='核对新的网关、管理端口和 DNS'
 Show-ProgressStep '等待新的网关、管理面板和 DNS 就绪…' 72
 $verified=$false
 while($clock.Elapsed.TotalSeconds -lt 105){
  if(Check-Address $Target $sid $boxAvailable){$verified=$true;break}
  Wait-Ui 1300
 }
 if(!$verified -or $clock.Elapsed.TotalSeconds -ge 118){throw 'Guest validation timeout'}
 $phase='确认新的网段'
 Show-ProgressStep '已验证新地址，正在同步本机网络监测…' 87
 Write-LanFile $profilePath $Target
 try{Confirm-GuestLan -Ip $Target -Token $sid}
 catch{
  # A missing response may mean a committed change. Distinguish it from
  # the guest's timed rollback before reverting the Windows address.
  Show-ProgressStep '正在等待 OpenWrt 确认最终地址，请勿关闭虚拟机…' 90
  while($clock.Elapsed.TotalSeconds -lt 161){Wait-Ui 1000}
  if(!(Check-Address $Target $sid $boxAvailable)){throw 'No confirmation'}
 }
 $success=$true;$record.Confirmed=$true
 Write-LanFile $journal ($record|ConvertTo-Json -Depth 8 -Compress)
 Show-ProgressStep '正在恢复之前的接管状态…' 98
 $outcome=0
}catch{
 $reason=$_.Exception.Message
 $message="$phase 未完成。"
 if($reason -match 'conflict|Reserved|already in use'){$message+='目标地址与现有网络或设备冲突，请换一个地址。'}
 elseif($reason -like '*Guest offline*'){$message+='请启动 OpenWrt 并检查 VMnet1 和 HTTPS 管理服务。'}
 elseif($reason -like '*Pending transaction*'){$message+='上次配置仍在等待自动回退，请在 3 分钟后重试。'}
 elseif($reason -eq 'Busy'){$message+='另一个网段更改正在进行。'}
 elseif($phase -like '验证 OpenWrt*'){$message+='请确认 root 密码、管理证书以及当前 LAN 配置。'}
 elseif(!$attempted){$message+='请检查当前网卡、VMware DHCP、网段和网关设置。'}
 if($attempted -and !$success){
  try{
   Show-ProgressStep '未能验证新网段，正在恢复 VMnet1 和原地址…' 74
   if($hostTouched){Restore-VmnetPlan -Plan $plan}
   Write-LanFile $profilePath $From
   while($clock.Elapsed.TotalSeconds -lt 168){
    if(Test-Appliance $From){break}
    Show-ProgressStep '等待 OpenWrt 自动回退，最长约 3 分钟…' 82
    Wait-Ui 1900
   }
   if(!(Test-Appliance $From)){throw 'Old address not reachable'}
   $message+='已恢复原来的网络配置。'
  }catch{
   $pending=$false;$restoreRequired=$false
   $message+='自动恢复尚未完成。当前保持直连，请保留虚拟机并于 3 分钟后在网段设置中重试以恢复备份。'
  }
 }
}finally{
 if($secret){$secret.Dispose()}
 # rpcd expires the temporary session. No password or token enters the journal.
 $sid=$null
 if($pending){
  try{
   if($restoreRequired){Set-Monitor 'On'}
   if(Test-Path $journal){Remove-Item -LiteralPath $journal}
  }catch{$message+=' 原有接管状态尚未恢复，请检查计划任务和运行日志。'}
 }
 if($script:dialog){$script:dialog.Close();$script:dialog.Dispose();$script:dialog=$null}
 if($locked){$mutex.ReleaseMutex()};$mutex.Dispose()
}
if($message){Notice $message}
exit $outcome
