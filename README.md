# OpenWrt 旁路由助手

**在 Windows 上打开一个程序，启动 VMware 里的 OpenWrt，让这台电脑自动切换网关。** 虚拟机还没就绪时保留原网络，离开工位换到 Wi-Fi 后重新检查。需要直连时，点一下「暂停接管」。

适合想让笔记本单独使用 OpenWrt 分流、又不想改动家中主路由和其他设备的人。项目包含 Windows 桌面程序、网络监测脚本和 OpenWrt 上联状态服务。可搭配 [Open-Box](https://github.com/liandu2024/Open-Box)，也可以只用 OpenWrt 做网关。

[离线体验](#先看界面不改网络) · [部署指南](docs/INSTALL.md) · [使用与排错](docs/USAGE.md) · [工作原理](docs/DESIGN.md) · [隐私说明](PRIVACY.md)

<p align="center"><img src="docs/images/active.png" width="570" alt="离线示例。Windows 已通过 OpenWrt 接管，主路由使用 Wi-Fi，显示不同服务的出口地区和网站响应时间。"></p>

> 所有配图来自离线演示。地址、国旗和耗时均为示例。仓库不含可用的节点、订阅、账号、虚拟机磁盘或个人配置。

## 解决哪些痛点

| 遇到的情况 | 助手如何处理 |
| --- | --- |
| 每次开机都要先开 VMware，再去改 Windows 的网关和 DNS | 识别指定虚拟机是否已运行，按需启动，显示四步进度。验证网关、DNS 与实际选路后才显示接管成功。 |
| 虚拟机关机或外网断开，本机仍指向失效网关 | 监测任务维护临时路由，发现故障时撤销接管，恢复所保存的接口设置。也可以手动暂停。 |
| 从网线切到 Wi-Fi，原来的网关和网卡信息不再适用 | 检查物理网卡、默认路由和客机桥接出口。新网络匹配并稳定后重新接管。 |
| 系统代理和旁路由同时生效，排查流量路径很费劲 | 接管、暂停和回退时都关闭当前用户的 Windows 系统代理。界面显示实际代理状态。 |
| 通用出口显示一个地区，特定服务可能走另一条线路 | 分别检查 OpenAI API、ChatGPT、Claude、Grok、Perplexity 和 X 的出口地区与 HTTPS 响应时间。无法判断时显示“未知”。 |
| 想测自己的常用站点，或换了管理端口 | 可编辑 1–12 个测速网址、顺序、间隔、超时和两个后台链接。实际网段变更另有检查与确认流程。 |

## 先看界面，不改网络

在 Windows x64 上安装 .NET Framework 4.8 后，进入源码根目录，用 Windows PowerShell 5.1 运行以下命令。构建使用系统的 C# 编译器，无需额外下载 NuGet 包。

```powershell
.\Build.ps1 -Preview
```

打开 `build\preview\active.png` 查看演示。`build\OpenWrtRouter.exe` 是正式程序，依赖本机部署。预览入口只渲染示例和运行断言，不启动虚拟机，不测试外网，也不写系统路由。

<details>
<summary>查看启动进度与设置界面</summary>

| 等待启动 | 常规与后台 |
| --- | --- |
| ![启动示例](docs/images/startup.png) | ![后台地址与启动偏好](docs/images/settings.png) |

| 网站测速 | 旁路由网段 |
| --- | --- |
| ![测速列表](docs/images/sites.png) | ![网段变更预览](docs/images/subnet.png) |

</details>

## 在自己的电脑上使用

1. [准备 VMware 和 OpenWrt](docs/OPENWRT.md)。使用 VMnet1 作为管理和本机转发网络，保留 VMnet8，另用桥接网卡独立上网。
2. [生成机器配置并安装 Windows 组件](docs/INSTALL.md)。自己的虚拟机路径、MAC、适配器标识和证书指纹仅存于本机，不能用示例文件代替。
3. 启动助手。查看主窗口里的本机、OpenWrt、物理网关和 DNS。首次使用前先了解[暂停和应急恢复](docs/USAGE.md)。

**使用边界** 目前针对 Windows x64、VMware Workstation、单用户和 IPv4 旁路由。切换中可能暂时走原网关直连，依赖代理的连接会受影响。酒店认证、禁止额外设备的无线网络、网段重叠或固有 VPN 路由都可能导致接管失败。若必须禁止任何直连流量，请勿依赖本项目的回退策略。

## 项目结构

| 目录 | 内容 |
| --- | --- |
| [src/Desktop](src/Desktop/) | WPF 窗口、托盘、启动流程、设置、探测、内嵌资源与离线预览 |
| [windows](windows/) | 机器配置、安装与卸载、计划任务、路由恢复、VMnet1 与 OpenWrt 网段变更 |
| [openwrt](openwrt/) | 上联检测服务、安装和卸载脚本，以及网络、DHCP、防火墙示例 |
| [tests](tests/) | 机器配置校验、模拟切网和离线构建检查 |
| [tools](tools/) | 发布文件白名单、隐私检查、源码 ZIP 打包 |
| [docs](docs/) | 部署步骤、日常使用、架构、测试范围和发布指南 |

## 开发与发布

```powershell
.\tests\Run.ps1
python tools/release.py check
python tools/release.py pack
```

历次功能演进见[开发记录](CHANGELOG.md)。本地测试与实机验证的区别见[验证清单](docs/TESTING.md)。发布前请按[发布指南](docs/PUBLISH.md)复核文件，尤其是截图、历史记录和作者邮箱。图标和其他外部资源的来源见[第三方说明](THIRD_PARTY_NOTICES.md)。

本项目为独立工具，与 VMware、OpenWrt、Open-Box 及所展示的各项服务没有隶属或背书关系。
