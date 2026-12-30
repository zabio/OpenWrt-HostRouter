# 验证清单

## 不改网络的检查

从源码根目录运行。使用 Windows x64、Windows PowerShell 5.1、.NET Framework 4.8 和 Python 3.10 或更高版本。Python 检查仅依赖标准库。

```powershell
.\tests\Run.ps1
python tools/release.py check
python tools/release.py pack
python tools/release.py verify dist/OpenWrt-HostRouter-source.zip
```

| 范围 | 检查内容 |
| --- | --- |
| [机器配置](../tests/Test-Machine.ps1) | 在内存生成测试身份，验证字段、地址、路径和占位符拒绝逻辑，编译 HTTPS 客机接口 |
| [迁移与恢复](../tests/Test-Mobility.ps1) | 18 项模拟检查，包括有线和 Wi-Fi 切换、同网关不同网络、热点短前缀、旧租约、网段冲突、认证页和按网卡标识恢复 |
| [桌面程序](../src/Desktop/Preview.cs) | 编译正式程序及独立预览，运行设置往返、网段校验、地区解析、分页、暂停清空和界面断言。离线渲染五张 PNG |
| [发布工具](../tools/release.py) | 比对文件清单、可疑标识、图片结构、文档引用和归档内容。额外文件或异常元数据会阻止打包 |

在 Git Bash 中可以单独检查客机脚本语法。

```sh
for f in openwrt/*.sh openwrt/host-uplink openwrt/host-uplink.init
do
    sh -n "$f" || exit 1
done
```

[持续集成](../.github/workflows/check.yml) 执行离线检查。它不会启动正式程序、部署计划任务、连接 VMware 或修改任何真实网卡。公开版的本地验证范围也限于离线检查和源码包复建。实机安装、联网接管及网段迁移需在目标环境单独验收。

## 实机验收建议

请使用有本地控制台、可回退的测试环境。先记录直连时的路由、DNS 和代理状态，创建虚拟机快照。下表为待执行的验收步骤。

| 操作 | 应检查的现象 |
| --- | --- |
| 在全新环境部署 | 缺少有效配置时拒绝安装。安装后处于暂停状态，旧安装或同名任务不会被覆盖 |
| 客机已关机时打开助手 | 显示进度，只启动指定虚拟机。就绪前保留直连，接管后经 VMnet1 使用 OpenWrt 网关和 DNS |
| 启动中取消，接管后暂停 | 本机回到原网关，Windows 系统代理关闭。助手不强制关机 |
| 断开桥接或关闭客机，再恢复 | 观察直连回退与重新验证。核对路由、DNS、IPv6 默认路由策略和网卡转发状态 |
| 从网线切换至不同子网的 Wi-Fi 再切回 | 核对客机新租约与 Windows 当前物理网关。认证未完成、VMnet1 冲突或桥接受限时应阻止接管 |
| 编辑测速与后台地址 | 切页、重启和恢复默认值均按预期工作。服务拒绝地区查询时不推测国家 |
| 在隔离环境中迁移网段 | 分别验证错误凭据、冲突地址、证书变化、确认超时与成功迁移。检查客机 LAN、宿主机地址和 VMware DHCP 是否一致 |
| 暂停并卸载 | 检查计划任务和临时默认路由已撤销，虚拟机与本地偏好仍在 |

反馈时只写环境版本、复现步骤和脱敏后的状态变化。不要粘贴原始诊断、网络地址或真实截图。
