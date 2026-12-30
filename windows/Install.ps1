#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess=$true)]
param([string]$ProfilePath=(Join-Path $env:LOCALAPPDATA 'OpenWrt-HostRouter\machine.json'))
$ErrorActionPreference='Stop'
if (![Environment]::Is64BitProcess) {throw 'Use 64-bit Windows PowerShell.'}
$homeDir='C:\Program Files\OpenWrtHostRouter'
if ([Environment]::GetFolderPath('ProgramFiles') -ne (Split-Path -Parent $homeDir)) {throw 'This build requires the default Program Files location.'}
$taskName='OpenWrt Host Router'
$root=Split-Path -Parent $PSScriptRoot
. "$PSScriptRoot\Machine.ps1"
$machine=Get-RouterMachine -Path $ProfilePath
if (Test-Path -LiteralPath $homeDir) {throw 'An installation already exists. Do not overwrite it. Follow the upgrade notes.'}
if (Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction SilentlyContinue) {throw 'An existing task has this name.'}
$files=@('Machine.ps1','HostRouter.ps1','GuestApi.ps1','VmnetSettings.ps1','UpdateLan.ps1')
$exe=Join-Path $root 'build\OpenWrtRouter.exe'
$usage=Join-Path $root 'docs\USAGE.md'
foreach($file in ($files | ForEach-Object { Join-Path $PSScriptRoot $_ }) + @($exe,$usage,$machine.VmrunPath,$machine.VmxPath)){
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) {throw "Missing prerequisite: $([IO.Path]::GetFileName($file))"}
}
$lan=Get-RouterAdapter 1
$nat=Get-RouterAdapter 8
if ($lan.Id -ne $machine.LanGuid -or $nat.Network -ne $machine.NatNetwork -or
    $lan.Network -ne ($machine.Gateway -replace '\.\d+$','.0')) {throw 'Recreate the local machine profile for the current host.'}
$existing=Get-DnsClientServerAddress -InterfaceIndex $lan.Index -AddressFamily IPv4
if($existing.ServerAddresses){throw 'VMnet1 has custom DNS. Use an isolated /24 with no host DNS override.'}
if(Get-NetRoute -InterfaceIndex $lan.Index -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue){throw 'VMnet1 already has a default route.'}
if(!(Get-NetAdapterBinding -ComponentID vmware_bridge | Where-Object Enabled)) {throw 'No VMware Bridge Protocol binding was found.'}
$account=[Security.Principal.WindowsIdentity]::GetCurrent().Name
if(!$PSCmdlet.ShouldProcess($homeDir,'Install local files and a logon task, initially paused')){return}
$created=$false
$taskCreated=$false
$owned=@($files)+@('machine.json','disabled','public-install.v1','OpenWrtRouter.exe','USAGE.md')
try {
    New-Item -Path $homeDir -ItemType Directory -ErrorAction Stop | Out-Null
    $created=$true
    foreach ($file in $files) { [IO.File]::Copy((Join-Path $PSScriptRoot $file),(Join-Path $homeDir $file),$false) }
    [IO.File]::Copy($exe,(Join-Path $homeDir 'OpenWrtRouter.exe'),$false)
    [IO.File]::Copy($usage,(Join-Path $homeDir 'USAGE.md'),$false)
    [IO.File]::WriteAllText((Join-Path $homeDir 'machine.json'),($machine | ConvertTo-Json),[Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText((Join-Path $homeDir 'disabled'),'paused')
    $psPath=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argsLine='-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy RemoteSigned -File "'+$homeDir+'\HostRouter.ps1" -Mode Monitor'
    $action=New-ScheduledTaskAction -Execute $psPath -Argument $argsLine -WorkingDirectory $homeDir
    $trigger=New-ScheduledTaskTrigger -AtLogOn -User $account
    $principal=New-ScheduledTaskPrincipal -UserId $account -LogonType Interactive -RunLevel Highest
    $opts=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $taskName -TaskPath '\' -Action $action -Trigger $trigger -Settings $opts -Principal $principal -Description 'Monitor the OpenWrt Host-Only gateway for the current interactive user' | Out-Null
    $taskCreated=$true
    [IO.File]::WriteAllText((Join-Path $homeDir 'public-install.v1'),'OpenWrt-HostRouter public v1')
} catch {
    if($taskCreated){Unregister-ScheduledTask -TaskName $taskName -TaskPath '\' -Confirm:$false -ErrorAction SilentlyContinue}
    if($created){
        foreach($leaf in $owned){Remove-Item -LiteralPath (Join-Path $homeDir $leaf) -Force -ErrorAction SilentlyContinue}
        if(!(Get-ChildItem -Force -LiteralPath $homeDir)){[IO.Directory]::Delete($homeDir,$false)}
    }
    throw
}
Write-Output "Installed paused. Launch as a normal user: $homeDir\OpenWrtRouter.exe"
Write-Output 'Opening the assistant can start VMware, change the default route and turn off the Windows system proxy.'
