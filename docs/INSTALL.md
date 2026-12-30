# Windows 安装与卸载

## 部署前检查

- 使用 Windows x64、Windows PowerShell 5.1 和 .NET Framework 4.8。安装目录固定为 `C:\Program Files\OpenWrtHostRouter`。使用有管理员权限的同一个用户完成配置和安装。
- 安装带 `vmrun.exe` 的 VMware Workstation，按[客机配置指南](OPENWRT.md)准备虚拟机并验证管理访问。先确认主机有正常的直接上网路径。
- VMnet1、VMnet8 均使用私有 IPv4 `/24` 网络，Windows 主机地址均以 `.1` 结尾，互不重叠。VMnet1 使用 VMware DHCP，不能在其上预先设置默认网关或自定义 DNS。OpenWrt LAN 地址末位使用 2–127，且避开实际 DHCP 地址池和其他静态地址。
- 先备份 VMnet1、本机接口和路由器配置。安装包不会接管同名的旧目录、计划任务或私人版本。请勿在远程连接是唯一管理途径时试改网段。
- 从可信来源取得源码并先完成审阅。若系统策略阻止运行脚本，请按本机管理要求处理。无需全局降低脚本执行策略。

## 1. 离线构建

在项目根目录运行。预览只使用演示数据。

```powershell
.\Build.ps1 -Preview
```

## 2. 生成私人机器配置

打开 VMware 控制台，按[身份信息说明](OPENWRT.md#4-记录本机身份信息)读取客机 `br-lan` 的 MAC 和 uHTTPd 证书指纹。在普通 Windows PowerShell 中运行下面的命令。通过提示输入自己的值，路径不需要再加引号。

```powershell
$vmx = Read-Host 'OpenWrt .vmx absolute path'
$vmrun = Read-Host 'VMware vmrun.exe absolute path'
$mac = Read-Host 'Guest br-lan MAC'
$pin = Read-Host 'Guest certificate SHA-256'
.\windows\New-Machine.ps1 -VmxPath $vmx -VmrunPath $vmrun -GuestMac $mac -GuestCertificateSha256 $pin
```

脚本从本机检测 VMnet1 标识和 VMnet8 子网，默认以 VMnet1 的 `.2` 为 OpenWrt 网关。若使用其他 IP，在命令末尾加 `-Gateway` 和实际地址。运行前不要把 MAC、指纹或 VMX 文件复制到仓库内。

生成的文件在 `%LOCALAPPDATA%\OpenWrt-HostRouter\machine.json`。请保留在本机。仓库的 [machine.example.json](../windows/machine.example.json) 只说明字段格式，故意使用不能运行的占位符。证书或虚拟机变更后，先暂停并按下方步骤卸载，再核对身份并使用 `-Replace` 重新生成配置。

## 3. 安装本机组件

用同一账户打开 **64 位管理员 Windows PowerShell**，回到项目根目录。先预检，再安装。

```powershell
.\windows\Install.ps1 -WhatIf
.\windows\Install.ps1
```

安装程序将受信任的控制器、机器配置、使用手册和桌面程序放进 Program Files，注册当前用户登录时运行的 `OpenWrt Host Router` 计划任务。任务以高权限执行，初始状态为暂停。安装本身不会启动虚拟机或切换网关。

## 4. 首次启动与验证

回到普通权限的 PowerShell 启动助手。也可以手动为这个 EXE 创建桌面快捷方式。

```powershell
& 'C:\Program Files\OpenWrtHostRouter\OpenWrtRouter.exe'
```

默认打开助手会启动指定虚拟机并请求接管。Windows 需要授权时会弹出 UAC。看到“旁路由已接管”后，检查 Windows 实际路由和 DNS。再点“暂停接管”，确认可以直连且系统代理仍关闭，最后按需要重新启用。

```powershell
Find-NetRoute -RemoteIPAddress 223.5.5.5
Get-DnsClientServerAddress -AddressFamily IPv4
```

输出包含真实网络信息，公开反馈前请删除地址和接口标识。没有安装 Open-Box 时，相关管理卡片可能显示未连接，基础接管仍由 OpenWrt 网关和 DNS 的可用性决定。

## 卸载与升级

1. 有网段变更正在进行时，先完成验证或回退。点击“暂停接管”，再从托盘选择退出。
2. 以安装时的管理员账户在原项目目录运行 `.\windows\Uninstall.ps1 -WhatIf`。确认目标后执行 `.\windows\Uninstall.ps1`。卸载脚本只处理带公开版标记的安装和已知文件。
3. Windows 个人偏好、安装用的原始机器配置和虚拟机仍保留在本机。要移除客机服务，在原始客机脚本目录执行 `sh uninstall.sh`。它不撤销外部代理、UCI 网络或 VMware 网段设置。若想恢复原网段，请在卸载前通过助手改回。
4. 升级时重新构建和安装。如果曾更换网段，请先确认 Windows 和来宾当前使用的网段及 IP，对应更新私人配置。不要把旧版的运行状态文件复制到新安装。
