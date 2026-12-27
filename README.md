# <img src="luci/brand/logo.svg" width="36" alt=""> XWRT

面向 **GL.iNet GL-MT3600BE** 和 **x86_64 UEFI** 的双栈路由固件，基于 ImmortalWrt 25.12。

同一 LAN 内按设备分配公网 IPv6、开放入站端口、指定代理节点，无需划分 VLAN。NAS 可以只开放一个 TCP 端口，手机可以固定出口，只有 IPv4 的终端也能访问白名单内的纯 IPv6 服务。

[下载固件](https://github.com/HenryHu888/XWRT/releases) · [平台配置](configs) · [源码版本](scripts/sources.lock) · [补丁](patches) · [验收脚本](tests/run.sh)

## 安装与首次连接

| 平台 | 镜像 | 用途 |
| --- | --- | --- |
| GL-MT3600BE | `*-sysupgrade.bin` | 仅用于板型、分区布局和升级通道均匹配的系统。原厂直刷未验证 |
| GL-MT3600BE | `*-initramfs-kernel.bin` | 临时内存启动 |
| x86_64 UEFI | `*-efi.img.gz`、`*-efi.qcow2` | 前者解压后写入整盘，**会覆盖原数据**。后者供 UEFI 虚拟机使用 |

**请全新安装。** MT3600BE 升级时取消「保留配置」。地址分配、防火墙和 DNS 规则均有变更，请勿导入旧配置或恢复旧 overlay。

1. 用网线连接 LAN，打开 `https://10.0.0.1` 或 `https://xwrt.lan`。每台设备首启生成自签名证书，浏览器会提示证书未受信任。
2. 进入「系统 → 快速设置」，先设管理密码，再选择 DHCP、PPPoE 或静态 IP。MT3600BE 支持无线中继，默认关闭无线，启用时请选择实际地区。x86 旁路由模式会关闭本机 DHCPv4、DHCPv6 和 RA。
3. 代理默认关闭。联网后可导入 HTTPS 订阅。向导检查节点、透明代理规则、SOCKS5 连通性和两条 DNS 线路，启用失败时尝试恢复原配置。

## 按设备分流

「网络 → [终端设备](packages/luci-app-novax-devices)」汇总 DHCP 租约、ARP/NDP 邻居、网桥转发表和无线关联记录。Wi-Fi 7 MLO 按设备合并，逐链路显示频段、信号和收发计数。新增授权需确认设备在线且 MAC 归属明确。使用随机 MAC 的终端应在此网络保持同一地址。

- **出口选择**　启用 PassWall 后，每台设备可继承全局策略、直连，或指定 sing-box 节点、URLTest 组、分流节点。与手动 ACL 冲突时停止写入。应用后核对双栈 TProxy 和 DNS，失败时尝试回滚。
- **节点切换**　默认 URLTest 每 3 分钟探测一次，切换时保留已有连接。订阅更新后，固定节点只接受唯一精确匹配。节点失效时阻断需要该节点的流量，保留直连例外。
- **重载保护**　独立的 [nftables 规则](files-common/etc/init.d/xwrt-passwall-guard) 在网络启动前生效。代理规则尚未就绪时，暂停转发无法确认直连的公网 TCP/UDP 流量。
- **QUIC**　全新安装默认拒绝需代理的 UDP 443，支持回退的应用可改用 TCP。直连流量不受影响。如需代理 UDP 443，将 PassWall「转发配置 → UDP 转发屏蔽端口」改为「不使用」。

## 原生 IPv6 与局部 FakeIP

主路由通过 DHCPv6-PD 请求 `/60`，netifd 为 LAN 分配 `/64`。odhcpd 通过组播 RA 和 DHCPv6 只发布本地 IPv6 地址（ULA）。[xwrt-ipv6](packages/xwrt-ipv6) 从独立的链路本地地址向获授权的设备单播公网前缀和默认路由。前缀失效时撤销原生公网授权，保留 IPv4 NAT 和 ULA。[firewall4](patches/firewall4/100-ipv4-snat.patch) 只对 IPv4 做源地址转换。

**公网 IPv6 设备仍受全局白名单约束。** 在「终端设备」分配公网 IPv6，在「网络 → IPv6 与 DNS 策略」指定允许访问的目标。白名单先于缓存、强制解析和自定义转发生效。未命中的域名不返回 AAAA 或 HTTPS/SVCB 中的 IPv6 地址提示。

| 域名白名单 | 普通设备 | 已获原生公网 IPv6 的设备 |
| --- | --- | --- |
| 未命中 | 仅真实 A | 仅真实 A |
| 允许 | 优先真实 A，只有 AAAA 时返回 FakeIP | 真实 A 和 AAAA |
| 强制 IPv6 | 返回映射到 AAAA 的 FakeIP | 仅真实 AAAA |

[dnsmasq](patches/dnsmasq/240-client-identity.patch) 用本机识别的 MAC 替换客户端自报值。[MosDNS](patches/mosdns/245-ipv6-policy.patch) 在查询上游前移除该标识。动态授权绑定 MAC 和目标 IPv6，只放行所查域名最终指向的地址，有效期取 CNAME 链与 AAAA 记录中最短的 TTL。静态 IPv6 地址或 CIDR 只放行指定目标。

FakeIP 从 `198.18.0.0/16` 按需分配。[sing-box](patches/sing-box/100-local-fakeip.patch) 将 TCP/UDP 转到原始 AAAA 地址，沿用该设备的出口策略。出口须能访问目标 IPv6。重复查询时，[MosDNS 复用 Netlink 连接](patches/mosdns/246-passwall-fake.patch)，核对内核授权和 PassWall 分类的剩余有效期，限制应答 TTL。

**入站默认关闭。** 在「终端设备」按 TCP、UDP 或两者填写端口并应用。通过邻居发现确认公网地址后，入站和对应回包直连，设备主动发起的连接仍受白名单和分流限制。关闭公网 IPv6 会移除入站授权。即使终端暂留旧地址，路由器也会撤销转发权限，清理相关连接跟踪和[联发科 PPE 表项](patches/29-mt-hnat-ipv6.patch)。

## DNS 线路与缓存

默认接管 LAN 的 TCP/UDP 53，阻断外发 TCP/UDP 853。上游使用 DoH 并校验证书。「IPv6 与 DNS 策略」可查看 PD、定向 RA、FakeIP 和动态授权，并对比 dnsmasq 与 MosDNS 的应答。终端自带的 DoH、VPN 和未经过本机的流量需另行管理。

| 线路 | 上游与选择策略 |
| --- | --- |
| 国内直连 | 缓存未命中时先查 `dns.alidns.com`，连接 `223.5.5.5`。出错或 150 毫秒未收到答复时启用备用上游 `1.12.12.12`，采用先到的有效应答 |
| 代理 | 经本机 SOCKS5 访问 `1.1.1.1` 和 `8.8.8.8`，按实测延迟决定何时并发查询。代理故障时不回退直连 |
| 自定义 | 按精确域名、后缀或关键词选择线路。自定义上游仅接受 HTTPS，域名型地址须指定连接 IP。支持单独覆盖 A 或 AAAA 记录 |

代理关闭时默认直连。启用后，默认解析顺序为自定义规则 → GFWList → 国内域名表 → 代理。ChinaDNS-NG 和 MosDNS 共用校验过的规则副本。内置和更新后的 `chnlist` 都保留具体域名，顶级域名规则仅有 [`.cn` 和 `.中国`](files-common/usr/share/passwall/chnlist-tlds)。例如 `www.itdog.cn` 默认直连，GFWList 中的 `google.cn` 仍走代理。后缀只决定解析线路。

- [MosDNS 缓存](patches/mosdns/242-route-cache.patch) 按解析线路和 IPv6 权限隔离。同组设备复用解析结果，访问授权仍逐个 MAC 核验。合并相同的并发查询，提前刷新热门记录。TTL 扣除 HTTP `Age`，否定应答受 SOA 限制。过期的 AAAA 和否定应答不再返回。
- [DoH 连接池](patches/mosdns/240-doh-transport.patch) 复用 HTTP/2 会话，限制并发握手数。WAN 换址时只关闭绑定旧地址的直连 DoH 连接，保留缓存。[PPPoE](patches/06-ppp-single-dhcpv6.patch) 完成 IPv6CP 协商后，由 `wan6` 维护唯一的 DHCPv6 客户端。
- [PassWall 定时维护](patches/17-passwall-updates.patch) 默认每天 04:00 更新向导订阅，周一 05:20 更新域名、路由、GeoIP 和 GeoSite。规则下载后先校验再替换，域名表校验失败时沿用上次有效副本或固件内置版本。

## 平台适配

### [GL-MT3600BE](configs/mt3600be.config)

- 联发科 MT7987 + MT7993 Wi-Fi 7 SDK，支持分频 WPA2/WPA3 和双频 MLO WPA3。[驱动补丁](patches/01-mt_wifi7-028-set-bss-index-for-each-peer-mld-link.patch) 修正每条 MLO 链路的 BSS 索引。可另开 2.4 GHz WPA2 网络，与主网络共用密码和 LAN。
- 5 GHz 自动模式按地区、可用信道和繁忙度选择 80/160 MHz，保留 DFS 检查。无线中继使用分频模式，共用 5 GHz 时上限为 80 MHz。
- [TurboACC](patches/23-mt-forwarding.patch) 统一控制 HNAT，关闭加速时保留 Wi-Fi 和 WARP 依赖的模块。EQoS 上下行配置上限为 2500 Mbit/s，调整队列不会重启 HNAT。网卡热插拔保留已有 IRQ 和 RPS 设置。
- [风扇温控](packages/luci-app-novax-fanctrl) 按 CPU、无线和网口 PHY 可用读数的最高温度调速，支持低温停转和手动模式。过温、CPU 测温失败或持续堵转时请求满速。机身拨杆可绑定 Wi-Fi、WireGuard 或 PassWall，默认不绑定。

### [x86_64 UEFI](configs/x86_64.config)

- GRUB EFI、1 GiB SquashFS 根分区。[镜像生成脚本](patches/14-efi-preserve-gpt.patch) 修正 EFI 分区类型，保留备份 GPT。导出前检查主备 GPT 校验和，并比对 RAW 与 QCOW2 的磁盘内容。
- 内置 Intel、AMD 微码，支持 NVMe、VirtIO、VMXNET3、QEMU Guest Agent 及常用 Intel、Realtek、Broadcom、Aquantia 网卡。默认启用 irqbalance。

### 通用配置

两平台均采用 BBR + fq，内置 WireGuard、DDNS-Go、frpc、UPnP 和 USB 存储支持。WireGuard 与 UPnP 默认关闭。[`novax-forwarding`](files-common/usr/sbin/novax-forwarding) 可查看 IRQ 分布、网卡队列和丢包计数。在 MT3600BE 上加 `--ppe` 可读取硬件绑定数。

LuCI 使用 Vantage，[首页](luci/overview.js) 汇总网络、负载、连接跟踪和 DNS 状态，切到后台时暂停轮询。[uHTTPd](patches/uhttpd/100-luci-gzip.patch) 为静态资源设置版本化缓存，按需发送预压缩的 JS 和 CSS。

## 构建与验收

Linux 主机需安装 OpenWrt 构建依赖、Python 3 和 qemu-utils。源码检查另需 Node.js。构建脚本只打包当前 Git 提交，每次使用新目录。

```sh
tests/run.sh source
scripts/build.sh mt3600be build/mt
scripts/build.sh x86_64 build/x86
(cd build/mt/output && sha256sum -c SHA256SUMS)
(cd build/x86/output && sha256sum -c SHA256SUMS)
```

[构建校验](scripts/verify.sh) 覆盖配置、动态链接、证书库、规则数据和镜像元数据。镜像内的 `/etc/xwrt_version` 对应输出目录中的 `revision`。设置 `XWRT_CACHE_DIR` 可按平台复用下载与编译缓存。已有 Go 1.24.6 或更高版本时可指定 `GOROOT_BOOTSTRAP`。

远端预装 Podman 和 `localhost/openwrt-builder:ubuntu2404` 后，运行 `XWRT_BUILD_HOST=主机别名 scripts/build-remote.sh all`。缓存位于远端 `~/.cache/xwrt`。

| 验收入口 | 范围 |
| --- | --- |
| `tests/run.sh mt build/mt/output` | ARM64 Linux 隔离运行镜像根文件系统，检查硬件配置、温控、HTTPS、DNS 分流与突发查询 |
| `tests/mt-ipv6.sh build/mt/output/*-sysupgrade.bin` | 独立检查定向 RA、FakeIP TCP/UDP、前缀变更和撤权 |
| `tests/run.sh x86 build/x86/output OVMF` | QEMU 引导 EFI 磁盘，检查终端策略、WAN 恢复与代理。另有 `pppoe` 重拨测试 |
| `tests/run.sh ui 新目录` | 使用 Python Playwright 和 Chromium 检查 LuCI 页面与快速设置 |

`OVMF` 指存放配套 `OVMF_CODE` 和 `OVMF_VARS` 的目录。运行 `tests/run.sh help` 查看其余参数及 `native`、`mosdns`、`sdk`、`feeds` 入口。仅在隔离环境中测试可信镜像，勿在路由器上执行来宾脚本。

本仓库 LuCI 包和 xwrt-ipv6 使用 [GPL-2.0-only](LICENSES/GPL-2.0-only.txt)。Vantage 与 MosDNS 沿用各自的 [GPLv3](LICENSES/GPL-3.0-or-later.txt) 声明。字体、联发科 Wi-Fi 7 SDK 及其他第三方组件保留各自许可。
