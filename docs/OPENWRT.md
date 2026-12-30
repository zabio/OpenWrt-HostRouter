# 配置 OpenWrt 虚拟机

本指南针对 Windows 上的 VMware Workstation 与 OpenWrt x86_64。目标是让这台 Windows 电脑通过虚拟机上网，家中其他设备仍使用原来的网关。先在 VMware 控制台完成以下配置，验证通过后再按 [项目首页](../README.md) 部署 Windows 助手。

## 1. 创建虚拟机

从 [OpenWrt 官方发行目录](https://downloads.openwrt.org/releases/) 选择稳定版，进入 `targets/x86/64/`。核对下载文件的 SHA-256 后解压。UEFI 选择 `generic-ext4-combined-efi.img.gz`，传统 BIOS 选择 `generic-ext4-combined.img.gz`。可用 [qemu-img](https://www.qemu.org/docs/master/tools/qemu-img.html) 把解压后的完整磁盘镜像转换为新 VMDK。下面假定输入文件已命名为 `openwrt.img`，目标文件尚不存在。

```powershell
qemu-img convert -f raw -O vmdk openwrt.img openwrt.vmdk
```

创建 Linux 64 位虚拟机，选择匹配的固件，挂载已有虚拟磁盘。参考配置为 2 个虚拟 CPU、2 GiB 内存、2 GiB 虚拟磁盘。转换保留源镜像的容量和分区布局。如果磁盘小于目标容量，请先备份，在关机时扩展磁盘，再按分区布局扩展根分区和文件系统。用 `df -h /` 确认客机实际可用空间。

| VMware 网卡 | OpenWrt 设备与接口 | 用途 |
| --- | --- | --- |
| 1 · 仅主机 VMnet1 | `eth0` → `br-lan` → `lan` | Windows 与 OpenWrt 的管理、DNS 和转发链路 |
| 2 · NAT VMnet8 | `eth1` → `wan` | 保留 NAT 地址，不接收默认路由或上游 DNS |
| 3 · 桥接 VMnet0 | `eth2` → `uplink` | 经有线或 Wi-Fi 独立上网，使用 DHCP，路由跃点 10 |

先断开第 3 张虚拟网卡的连接。通过 VMware 控制台设置 root 密码，运行 `ip link show`，按 MAC 地址核对网卡顺序。下方模板和监测脚本均假定桥接设备为 `eth2`。如果顺序不同，先调整虚拟硬件并重新核实。VMnet0 可设为自动桥接，限于上网用的实体网卡，并启用复制物理网络连接状态。

**为什么需要独立桥接出口？** 接管后，Windows 的默认网关指向 OpenWrt。若 OpenWrt 又把默认流量交给 VMware NAT，流量可能经 Windows 再次回到自身。保留 `eth1` 的局部连接，让 `eth2` 承担默认路由，可以避免这个环路。

## 2. 对照模板调整配置

先创建快照或在本机私下备份。下面三个文件是 **UCI 片段**。请按接口名、设备名和防火墙区域名合并已有条目，保留回环、全局设置、系统规则和其他必要配置。整份替换或重复追加可能造成失联。

- [network.example](../openwrt/network.example) 对应 `/etc/config/network`。示例 VMnet1 为 `192.168.56.0/24`，Windows 为 `192.168.56.1`，OpenWrt 为 `192.168.56.2/24`。请以本机 VMware 虚拟网络编辑器中的子网为准。VMnet8 示例为 `192.168.57.0/24`。两个虚拟网段与实际有线、Wi-Fi 网络应互不重叠。检查已有的 `wan6` 等接口，避免 NAT 网卡引入额外默认路由。
- [dhcp.example](../openwrt/dhcp.example) 对应 `/etc/config/dhcp`。在 VMnet1 上保留 VMware DHCP，确认其地址池不包含静态网关地址。关闭 OpenWrt 的 DHCPv4、DHCPv6、RA 与 NDP 代理，保留 DNS 服务。Windows 助手需要通过 LAN 访问 TCP 和 UDP 53。
- [firewall.example](../openwrt/firewall.example) 对应 `/etc/config/firewall`。仅 `lan` 接受管理连接，两个上行接口属于 `wan` 区。允许 LAN 转发至 WAN 并启用地址伪装。请核对已有的端口映射、附加防火墙规则和插件设置，禁止从桥接网络或 NAT 网络访问 SSH、LuCI 和代理面板。

VMnet1 上的其他虚拟机也可能访问管理服务。请将它专用于可信设备。修改完成后，在控制台检查配置并重新启动虚拟机，再连接第 3 张网卡。确认上游已分配地址。

```sh
ip -4 addr show dev br-lan
ip -4 addr show dev eth2
ip -4 route show default
nslookup www.baidu.com 127.0.0.1
```

期望 IPv4 默认路由只有一条，经 `eth2` 发出。若没有默认路由，先检查桥接协议、无线网络认证及网络是否允许虚拟机独立获取租约。

## 3. 安装上联状态服务

确保 OpenWrt 的 uHTTPd 以 `/www` 为站点根目录，允许 VMnet1 上的 HTTP 80 请求读取状态文件。助手的网段变更还需要 HTTPS 443 和 `/ubus`。客机需能通过 `wget` 验证 HTTPS 证书。请先校准时钟并配置可信 CA。

将仓库 `openwrt/` 下的 `install.sh`、`host-uplink`、`host-uplink.init` 以 LF 换行复制到客机同一临时目录，检查脚本后进入该目录执行。

```sh
sh install.sh
/etc/init.d/host-uplink status
```

在 Windows PowerShell 中用自己的地址验证。下面的命令跳过系统代理，只访问虚拟机。

```powershell
curl.exe --noproxy "*" --max-time 5 http://192.168.56.2/host-uplink.txt
Resolve-DnsName www.baidu.com -Server 192.168.56.2 -Type A -DnsOnly
```

状态文件是一行 `v1 up <上游网关> <桥接地址> <心跳秒数>`。间隔几秒再次读取，心跳应递增。`wait` 表示链路或租约尚未就绪，`offline` 表示联网检查未通过。文件含本地地址，请勿公开实际输出。如果浏览器强制跳转 HTTPS，请单独检查上面命令是否收到 HTTP 200，助手不会跟随跳转。

## 4. 记录本机身份信息

在 VMware 控制台内运行以下只读命令。第一行得到 Windows 学习到的 OpenWrt LAN 网桥 MAC。其余命令读取 uHTTPd 的**公开证书**，计算 DER 内容的 SHA-256 指纹。PEM 证书需要客机具备 `openssl` 命令。

```sh
cat /sys/class/net/br-lan/address
crt="$(uci -q get uhttpd.main.cert)"
if [ ! -s "$crt" ]; then
    echo 'Check the uHTTPd certificate path.'
elif grep -q 'BEGIN CERTIFICATE' "$crt"; then
    openssl x509 -in "$crt" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'a-f' 'A-F'
else
    sha256sum "$crt" | awk '{print toupper($1)}'
fi
```

将 MAC 和 64 位十六进制指纹用于 Windows 本地安装。只在自己的电脑保存这些值，不上传证书、私钥、虚拟机文件或真实机器配置。重新生成证书或重建虚拟机后，请从控制台重新核对。

## 5. 可选的 Open-Box

基础网关与 DNS 验证通过后，再按 [Open-Box 上游说明](https://github.com/liandu2024/Open-Box) 自行安装、配置分流并验证 DNS。面板地址以实际安装结果为准，可在助手设置中更改。接管 Windows 流量和启用第三方代理是两个独立步骤。此仓库不分发 Open-Box 程序、订阅、节点或账号信息。

如果面板提示故障转移检测异常、找不到 `config.meta.json`，先在客机中检查所选内核是否已启动、当前配置是否成功生成，以及故障转移分组是否指向可用节点。请按对应版本的上游说明处理，不要用空文件掩盖报错。检查运行日志时只在本机查看，不要把生成的配置复制进源码目录。
