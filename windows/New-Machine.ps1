#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$VmxPath,
    [Parameter(Mandatory=$true)][string]$GuestMac,
    [Parameter(Mandatory=$true)][string]$GuestCertificateSha256,
    [string]$VmrunPath,
    [string]$Gateway,
    [switch]$Replace
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot\Machine.ps1"
$dir=Join-Path $env:LOCALAPPDATA 'OpenWrt-HostRouter'
$file=Join-Path $dir 'machine.json'
$source=[IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot)).TrimEnd('\')+'\'
if ([IO.Path]::GetFullPath($file).StartsWith($source,[StringComparison]::OrdinalIgnoreCase)) {throw 'Move the repository outside the private application directory.'}
if ((Test-Path -LiteralPath $file) -and !$Replace) {throw 'Local profile already exists. Inspect it first and use -Replace only if intended.'}
if (!$VmrunPath) {
    foreach ($root in @([Environment]::GetFolderPath('ProgramFilesX86'),[Environment]::GetFolderPath('ProgramFiles'))) {
        if (!$root){continue}
        $candidate=Join-Path $root 'VMware\VMware Workstation\vmrun.exe'
        if (Test-Path -LiteralPath $candidate -PathType Leaf){$VmrunPath=$candidate;break}
    }
}
if (!$VmrunPath) {throw 'Supply -VmrunPath pointing to VMware Workstation vmrun.exe.'}
$lan=Get-RouterAdapter 1
$nat=Get-RouterAdapter 8
if (!$Gateway) {$Gateway=$lan.Network -replace '\.0$','.2'}
if (($Gateway -replace '\.\d+$','.0') -ne $lan.Network){throw 'Guest LAN IP does not belong to VMnet1.'}
$obj=[pscustomobject]@{
    LanGuid=$lan.Id
    Gateway=$Gateway
    NatNetwork=$nat.Network
    GuestMac=$GuestMac.Trim().Replace(':','-').ToUpperInvariant()
    GuestCertificateSha256=($GuestCertificateSha256 -replace '[:\s-]','').ToUpperInvariant()
    VmrunPath=(Get-Item -LiteralPath $VmrunPath -ErrorAction Stop).FullName
    VmxPath=(Get-Item -LiteralPath $VmxPath -ErrorAction Stop).FullName
}
Assert-RouterMachine $obj
[void][IO.Directory]::CreateDirectory($dir)
$temp=Join-Path $dir ([guid]::NewGuid().ToString('N')+'.tmp')
try{
    [IO.File]::WriteAllText($temp,($obj | ConvertTo-Json),[Text.UTF8Encoding]::new($false))
    if(Test-Path -LiteralPath $file){[IO.File]::Replace($temp,$file,($file+'.bak'))}
    else{[IO.File]::Move($temp,$file)}
}finally{if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force}}
Write-Output 'Saved private profile outside the repository, in %LOCALAPPDATA%\OpenWrt-HostRouter\machine.json. Never share this file.'
