#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding(SupportsShouldProcess=$true)]
param()
$ErrorActionPreference='Stop'
$homeDir='C:\Program Files\OpenWrtHostRouter'
$task='OpenWrt Host Router'
$tag=Join-Path $homeDir 'public-install.v1'
if (!(Test-Path -LiteralPath $tag) -or [IO.File]::ReadAllText($tag) -ne 'OpenWrt-HostRouter public v1') {throw 'Not a public installation. No changes made.'}
if ((Get-Item -LiteralPath $homeDir).Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Unexpected installation path.'}
if (Test-Path -LiteralPath "$homeDir\lan.transaction.json") {throw 'Resolve the pending subnet transaction first.'}
if (Get-Process -Name OpenWrtRouter -ErrorAction SilentlyContinue) {throw 'Exit the desktop assistant from its tray menu first.'}
$registered=Get-ScheduledTask -TaskName $task -TaskPath '\' -ErrorAction SilentlyContinue
if ($registered -and ($registered.Actions.Count -ne 1 -or $registered.Actions[0].Arguments -notlike "*$homeDir\HostRouter.ps1*" -or
    $registered.Principal.UserId -notin @([Security.Principal.WindowsIdentity]::GetCurrent().Name,[Security.Principal.WindowsIdentity]::GetCurrent().User.Value,$env:USERNAME))) {
    throw 'Task owner or action does not match this installation.'
}
if(!$PSCmdlet.ShouldProcess($homeDir,'Restore direct routing, unregister the task and delete installed program files')){return}
if ($registered) {
    if ($registered.State -eq 'Running' -or (Test-Path "$homeDir\state.json") -or !(Test-Path "$homeDir\disabled")) {
        & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "$homeDir\HostRouter.ps1" -Mode Off
        if ($LASTEXITCODE -ne 0) {throw 'Could not pause. Installation retained.'}
    }
    if ((Get-ScheduledTask -TaskPath '\' -TaskName $task).State -eq 'Running') {throw 'Monitor is still running.'}
}
if((Test-Path "$homeDir\state.json") -or (Test-Path "$homeDir\network.ready")){throw 'Network recovery is incomplete. Installation retained.'}
if($registered){Unregister-ScheduledTask -TaskName $task -TaskPath '\' -Confirm:$false}
foreach ($name in @('OpenWrtRouter.exe','USAGE.md','HostRouter.ps1','UpdateLan.ps1','GuestApi.ps1','VmnetSettings.ps1','Machine.ps1','machine.json','disabled','state.json.old','lan.txt','lan.txt.bak','lan.transaction.json.bak','uplink.txt','uplink.txt.old','routing.log','routing.log.old','public-install.v1')){
    $p=Join-Path $homeDir $name
    if(Test-Path -LiteralPath $p -PathType Leaf){Remove-Item -LiteralPath $p -Force}
}
if(!(Get-ChildItem -LiteralPath $homeDir -Force)){[IO.Directory]::Delete($homeDir,$false)}
Write-Output 'Removed the Windows controller. Personal preferences, the source profile and the virtual machine remain local.'
