# 隐私与联网说明

助手没有项目方遥测或日志上传功能，不读取、收集或同步 Open-Box 的订阅和节点。OpenWrt、Open-Box、浏览器及订阅服务各自的联网行为由其配置决定。[离线预览](README.md#先看界面不改网络)使用示例数据，不做网络探测。

**界面只显示出口地区，接收请求的网站仍能看到来源公网 IP。** 直连、暂停或回退时，网站可能看到本机所在网络的公网 IP。DNS 解析方也可能看到查询的域名。出口查询的响应可能包含 IP，助手只提取地区和测量结果。

## 哪些请求会发出

| 发起方 | 目标与用途 |
| --- | --- |
| [桌面助手](src/Desktop/Network.cs) | VMnet1 就绪后，检查 OpenWrt 的 TCP 53 和两个管理端口，默认 80、3036。暂停或收起窗口后仍会检查。点击后台入口才会用浏览器打开所设网址。 |
| [网站测速](src/Desktop/LineTest.cs) | 主窗口可见时默认每 60 秒检测全部所选网址，**暂停接管时也会测**。默认访问 `https://www.google.com/generate_204`、`https://www.baidu.com/`、`https://github.com/`。使用 GET 或 HEAD，自定义 HTTP 网址会明文发送请求。 |
| [出口检测](src/Desktop/ServiceExits.cs) | 仅在确认接管且开启此项时，查询 `https://ipinfo.io/country`，无法取得地区时尝试 `https://api.ip.sb/geoip`。另用 HTTPS 请求 `api.openai.com`、`chatgpt.com`、`claude.ai`、`grok.com`、`www.perplexity.ai` 和 `x.com` 的 `/cdn-cgi/trace`。 |
| [Windows 监测任务](windows/HostRouter.ps1) | Ping 客机，检查 TCP 53，通过 HTTP 读取 `/host-uplink.txt`，向客机 DNS 查询 `www.baidu.com`。接管时及正常运行期间约每 45 秒按需 Ping `223.5.5.5`、`119.29.29.29`。均失败时依次尝试 HTTPS HEAD 请求 `www.baidu.com` 和 `www.microsoft.com` 首页。 |
| [OpenWrt 上联服务](openwrt/host-uplink) | 桥接链路可用时，通过 HTTPS 检查 `www.baidu.com` 首页，失败再试 `www.microsoft.com` 首页。正常约 30 秒一次，失败约 6 秒重试。**暂停接管或退出助手后仍会运行**。桥接邻居异常时可能重新获取 DHCP 租约。 |
| [更改网段](windows/UpdateLan.ps1) | 用 Ping 等方式检查地址冲突，按需验证新旧地址的 TCP 443、53、80、3036 和客机 DNS 对 `www.baidu.com` 的解析。核对证书指纹后，通过 HTTPS `/ubus` 向客机验证 root 密码并更改 LAN。助手不把密码或会话令牌存入配置、日志或恢复记录。 |

## 如何关闭

- 在「设置 → 常规与后台」关闭出口检测，只会停止通用和六个服务的出口查询。自定义测速列表与后台连通性检查独立运行。
- 在「网站测速」将间隔设为 `0` 可停用桌面定时检测。保存设置后仍会触发一次检测，点击「重新检测」也会请求。收起或最小化后不启动新一轮，已发出的请求可能继续。
- 要停止 Windows 侧探测，先点「暂停接管」并确认恢复直连，再从托盘退出。单独退出会保留计划任务。为避免下次打开重新接管，可关闭「双击助手时自动启动 OpenWrt 并接管网络」。
- Windows 的开关不控制客机。暂停接管后，可在 OpenWrt 中运行 `/etc/init.d/host-uplink stop`，再运行 `/etc/init.d/host-uplink disable` 取消开机启动。该服务停用期间，自动接管无法验证上联。

## 本机文件与公开反馈

- `%LOCALAPPDATA%\OpenWrt-HostRouter` 下的 `machine.json` 含虚拟机路径、网卡标识、地址、MAC 和证书指纹。`Public` 下的 `settings.json` 明文保存偏好及完整网址，`startup.log` 记录启动过程。不要在网址中填写订阅、密钥或登录参数。卸载后这些用户文件仍可能保留。
- `C:\Program Files\OpenWrtHostRouter` 下有机器配置副本、`routing.log`、`state.json`、`uplink.txt`、`lan.txt` 和可能存在的 `lan.transaction.json`。这些文件及备份可能包含网关、接口和 VMware DHCP 配置。恢复完成前请勿删除。
- 客机 `/tmp/host-uplink/state` 经 `/www/host-uplink.txt` 提供桥接地址、网关、状态和运行时间。请将 HTTP、HTTPS 和管理面板限制在仅主机网络。

反馈问题时请提供版本、操作步骤和脱敏错误片段。发布前移除真实地址、用户名、路径、标识符和令牌。不要上传上述文件及备份、完整日志、订阅、二维码、虚拟机文件或未遮挡的实机截图。配图可用离线预览。
