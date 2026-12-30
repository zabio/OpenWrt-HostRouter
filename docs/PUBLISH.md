# 发布到 GitHub

## 可直接使用的项目资料

**仓库名**　`OpenWrt-HostRouter`

**About 简介**

> Windows 上的 OpenWrt 旁路由助手。按需启动 VMware 虚拟机，验证网关和 DNS 后接管本机网络，支持切网重检、故障回退、分站点出口地区和延迟检测。

**Topics**

`openwrt` · `windows` · `vmware` · `wpf` · `powershell` · `csharp` · `network-monitoring` · `dns` · `open-box`

**首版发布说明建议**

> 出门换了 Wi-Fi，忘了改网关，上不了网。虚拟机还没启动，浏览器已经在等待。明明同一台电脑，几个网站走的出口却不一样。
>
> OpenWrt 旁路由助手把这些问题放在一个窗口里处理。打开后，它按需启动 VMware 里的 OpenWrt，等待桥接和 DNS 就绪，再让这台 Windows 电脑使用旁路由。失败时尝试恢复直连，暂停时保持系统代理关闭。面板可分别显示常用服务的出口地区与响应时间，测速列表、后台地址和网段也可调整。
>
> 首次公开提供 Windows 源码、OpenWrt 上联脚本、配置示例与离线预览。需自备 VMware 和 OpenWrt。Open-Box 为可选组件，未包含任何订阅和节点。当前面向单用户 IPv4 场景，回退时可能直接联网。建议先运行离线预览，再按部署文档搭建测试环境。

## 首次上传

1. 解压刚生成的源码 ZIP，进入包含 `README.md` 的那一层。**只使用这份干净目录**。不要复制工作电脑的旧 Git 历史、安装目录、虚拟机、备份、真实面板截图或诊断输出。
2. 检查 [隐私说明](../PRIVACY.md) 和 [第三方资源](../THIRD_PARTY_NOTICES.md)。当前未为自有代码指定开源许可证。发布者决定授权方式后，可单独添加相应的 `LICENSE`，同时审阅并更新发布清单和声明。
3. 在 GitHub 创建同名空仓库，先设为私有以便复核。GitHub 账户名、提交作者、邮箱和提交时间可能对外可见。需要隐藏个人邮箱时，使用 GitHub 邮箱设置页提供的 noreply 地址，提交前核对 Git 的作者与提交者身份。
4. 在源文件根目录的 PowerShell 中运行以下命令。它们只在本地创建一个新仓库，并按[发布清单](../tools/public-files.txt)暂存文件。

```powershell
python tools/release.py check
if ($LASTEXITCODE) { throw 'Release check failed' }
git init -b main
git config --local user.name (Read-Host 'Public author name')
git config --local user.email (Read-Host 'GitHub noreply email')
git var GIT_AUTHOR_IDENT
git var GIT_COMMITTER_IDENT
git add --pathspec-from-file=tools/public-files.txt
git status --short
git diff --cached --stat
git diff --cached
```

5. 确认提交中没有私人资料，图片仅使用 `docs/images` 内的离线示例。检查无误后再提交，按 GitHub 空仓库页面的指引添加远端并推送。网页上传时也请保留 `.github`、`.gitignore` 和 `.gitattributes`。上传的是源码目录的内容，单独的 ZIP 可作为 Release 附件。
6. 查看仓库首页的图片、文档链接和 Actions 结果，核对作者与邮箱显示，再决定是否公开仓库。运行测试不需要在 GitHub 里配置订阅、令牌或虚拟机凭据。

## 后续版本

- 在可信的源码副本运行[测试与打包](TESTING.md)。发布工具仅接受清单内的路径，忽略根目录的 `.git`、`build` 和 `dist`，不会自动增加新文件。新增材料需要人工审阅。
- 对外发布 `dist/OpenWrt-HostRouter-source.zip` 前，运行 `python tools/release.py verify dist/OpenWrt-HostRouter-source.zip`，再解压到空目录复建。校验基于当前源文件，换行转换也可能导致字节不同。
- 自动检查只识别部分常见格式。它无法判断所有自定义域名、文本上下文、截图中的像素或旧提交是否含有隐私。不要将真实数据写在注释、示例、测试、提交说明、Issue 或 Actions 日志中。若凭据曾经外泄，先撤销或换新，再清理受影响的记录。
