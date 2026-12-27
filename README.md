# <img src="luci/brand/logo.svg" width="36" alt=""> XWRT

XWRT 是基于 ImmortalWrt 25.12 的路由器固件，支持 **GL.iNet GL-MT3600BE** 和 **x86_64 UEFI**。

**NAS 只对外开一个端口，手机固定走你选的节点，只有 IPv4 的老电视也能访问白名单里的纯 IPv6 服务。** 三台设备放在同一个局域网里就行，不用划 VLAN，也不用挨个装客户端。

[下载固件](https://github.com/HenryHu888/XWRT/releases) · [安装与首次连接](#安装与首次连接) · [平台配置](configs) · [源码版本](scripts/sources.lock) · [补丁](patches) · [验收脚本](tests/run.sh)

## 我们最得意的 10 个改动

1. **全家连同一个 Wi-Fi，公网 IPv6 可以只给 NAS。** 路由器单独给选中的设备发公网前缀和默认路由。其他设备照用内网 IPv6，就算手填公网地址，路由器也不会帮它转发到外网。
2. **只给 NAS 开 TCP 443，UDP 443 还是关着的。** NAS 可以直接回复外面的请求，自己发起的公网 IPv6 连接仍要过白名单。
3. **关掉公网 IPv6，旧连接也得断。** 哪怕设备还留着旧地址，XWRT 也会撤销转发权限，清掉这台设备的公网 IPv6 连接。在 MT3600BE 上，连芯片里缓存的转发记录也一起清。
4. **老电视连的是 IPv4，服务器收到的是 IPv6。** 白名单里的站点只有 IPv6 时，XWRT 给电视返回一个临时 IPv4 地址（FakeIP），再把 TCP、UDP 流量转到真实的 IPv6 地址。
5. **DNS 缓存可以共用，访问权限各算各的。** 假设域名的别名 30 秒后过期，查到的 IPv6 地址有效 5 分钟。这次就只给查询的设备放行 30 秒。
6. **订阅更新了，手机指定的节点不会被偷偷换掉。** IPv4、原生 IPv6 和 FakeIP 都按这台手机的规则走。找不到唯一匹配的节点，就拦下依赖它的流量，原本该直连的照走。
7. **代理重启时，该走代理的流量不会改走直连。** [独立的防火墙规则](files-common/etc/init.d/xwrt-passwall-guard)比网络先启动。PassWall 还没准备好时，先拦住无法确认可以直连的公网 TCP、UDP 流量。
8. **宽带重拨换了 IP，DNS 缓存照用。** 我们改了 MosDNS，让它只断开还绑着旧 IP 的直连会话。常用域名的解析结果快过期时，还会提前刷新。
9. **Wi-Fi 7 手机同时连两个频段，后台只算一台。** 在 MT3600BE 的设备列表里展开这部手机，2.4 GHz 和 5 GHz 各自的信号、收发量都看得见。
10. **我们在虚拟机里模拟了一家宽带运营商。** 除了反复测[拨号、断线、重连](tests/wan-pppoe-guest.sh)，还会[在直连和代理两边数包](tests/novax-devices-guest.sh)。测试指定节点时，代理入口要收到请求，直连计数必须保持不变。

### [r5 实测](https://github.com/HenryHu888/XWRT/releases/tag/v2026.12.27-r5)

- **MT3600BE 实机**　Mac 连 Wi-Fi，分别用 FakeIP 和原生 IPv6 打开同一个纯 IPv6 站点，两次都返回 HTTP 200，正文一致。撤销公网 IPv6 后，旧连接记录被清除，新建原生 IPv6 连接也被拦住。
- **DNS 查询耗时**　这次实网测试做了 80 次命中缓存的 FakeIP 查询。耗时中位数 **5.44 毫秒**，约 95% 在 **6.06 毫秒** 内完成。
- **x86_64 虚拟机**　固件在 QEMU 里通过了 6 个场景的测试。重启路由器或断网重连后，获授权的设备都能自动恢复公网 IPv6 访问。测试未覆盖实体网卡和吞吐量。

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

进「网络 → [终端设备](packages/luci-app-novax-devices)」，找到要改的设备。新授权时，设备要在线，路由器也要能确认它的 MAC 地址。如果手机启用了随机 MAC，请在这个 Wi-Fi 下使用固定的随机地址。

- **给设备选出口**　启用 PassWall 后，可以跟随全局设置、直连，或指定 sing-box 节点、URLTest 自动测速组、分流节点。如果与手动配置的访问控制规则（ACL）冲突，XWRT 会拒绝这次修改。应用后还会[检查 IPv4、IPv6 透明代理和 DNS](packages/luci-app-novax-devices/root/usr/share/novax-devices/apply.uc)，检查失败会尝试恢复原配置。
- **自动测速或固定节点**　URLTest 默认每 3 分钟测一次，切换时保留已有连接。固定节点则要求[订阅更新后精确匹配](patches/17-passwall-updates.patch)，光名字一样不够，地址、端口、协议、类型和分组也要对得上。
- **让代理转发 QUIC**　全新安装默认拒绝需要代理的 UDP 443，支持回退的应用可以改走 TCP，直连不受影响。想让代理转发 UDP 443，把 PassWall「转发配置 → UDP 转发屏蔽端口」改成「不使用」。

设备列表会核对 DHCP 租约、ARP/NDP 邻居、网桥转发表和无线关联记录。

## 原生 IPv6 与局部 FakeIP

- **哪台设备能拿到公网 IPv6**　在「网络 → 终端设备」里打开「允许公网 IPv6」。外网默认连不进来，需要时再填允许入站的 TCP、UDP 端口。路由器通过邻居发现确认设备的公网地址后才放行。关掉公网 IPv6 也会撤销入站权限。
- **哪些目标能通过 IPv6 访问**　在「网络 → IPv6 与 DNS 策略」里设全局白名单。拿到公网 IPv6 的设备也要遵守。用 FakeIP 时，设备本身可以只有 IPv4，路由器或所选代理出口要能连到目标的 IPv6 地址。

下表中，A 是 IPv4 地址，AAAA 是 IPv6 地址。普通设备指没开公网 IPv6 的设备。

| 域名白名单 | 普通设备 | 已获原生公网 IPv6 的设备 |
| --- | --- | --- |
| 未命中 | 仅真实 A | 仅真实 A |
| 允许 | 优先真实 A，只有 AAAA 时返回 FakeIP | 真实 A 和 AAAA |
| 强制 IPv6 | 返回映射到 AAAA 的 FakeIP | 仅真实 AAAA |

### 路由器在背后做了什么

- **分配地址**　主路由通过 DHCPv6-PD 向运营商请求 `/60`，netifd 给局域网分配 `/64`。odhcpd 给全网发布内网 IPv6 地址（ULA）。[xwrt-ipv6](packages/xwrt-ipv6) 用单独的链路本地地址，向获授权的设备单播路由通告（RA）。运营商收回前缀时，XWRT 撤销公网 IPv6 授权，保留 IPv4 和 ULA。[firewall4 只给 IPv4 做源地址转换](patches/firewall4/100-ipv4-snat.patch)。
- **识别设备**　[dnsmasq](patches/dnsmasq/240-client-identity.patch) 用路由器查到的 MAC 替换客户端自报的值。[MosDNS](patches/mosdns/245-ipv6-policy.patch) 据此判断权限，在查询上游前移除 MAC。白名单检查排在缓存、强制解析和自定义转发之前。未命中时，除了不返回 AAAA，还会去掉 HTTPS/SVCB 记录里的 IPv6 地址提示。
- **按目标放行**　动态规则绑定设备 MAC 和域名最终指向的 IPv6 地址，有效期取整条别名链（CNAME）和 AAAA 记录中最短的 TTL。静态规则只放行指定的 IPv6 地址或网段。
- **转换地址**　FakeIP 从 `198.18.0.0/16` 按需分配。[sing-box](patches/sing-box/100-local-fakeip.patch) 在选线路前把目标换回真实 IPv6 地址。重复查询时，[MosDNS 复用 Netlink 连接](patches/mosdns/246-passwall-fake.patch)，核对内核授权和 PassWall 分流规则还能用多久，再决定 DNS 答复的有效期。
- **清理旧连接**　撤销公网 IPv6 时，先撤转发权限，再清理相关连接跟踪和联发科 PPE 硬件加速表。原驱动接收清理命令的缓冲区只有 32 字节，放不下写全的 IPv6 地址。我们把它[改成了 64 字节](patches/29-mt-hnat-ipv6.patch)。

## DNS 线路与缓存

在「IPv6 与 DNS 策略」里点「测试解析」，可以对比 dnsmasq 和 MosDNS 对同一域名的回答。这里也能看到运营商下发的前缀（PD）、定向 RA、FakeIP 和动态放行记录。

XWRT 默认接管局域网的 TCP/UDP 53，拦截发往外网的 TCP/UDP 853。路由器通过 HTTPS 查询上游 DNS（DoH）并校验证书。设备自己开的 DoH、VPN 和没经过这台路由器的流量需要另行管理。

| 线路 | 上游与选择策略 |
| --- | --- |
| 国内直连 | 缓存未命中时先查 `dns.alidns.com`，连接 `223.5.5.5`。出错或 150 毫秒未收到答复时启用备用上游 `1.12.12.12`，采用先到的有效应答 |
| 代理 | 经本机 SOCKS5 访问 `1.1.1.1` 和 `8.8.8.8`，按实测延迟决定何时并发查询。代理故障时不回退直连 |
| 自定义 | 按精确域名、后缀或关键词选择线路。自定义上游仅接受 HTTPS，域名型地址须指定连接 IP。支持单独覆盖 A 或 AAAA 记录 |

**同样是 `.cn`，为什么两个网站查 DNS 走的线路不同？** 代理关闭时默认直连。开启后，依次查自定义规则、GFWList、国内域名表，都没匹配才交给代理。`www.itdog.cn` 默认直连，`google.cn` 先命中 GFWList，走代理。这里决定的是 DNS 查询走哪条路。

- **域名表**　ChinaDNS-NG 和 MosDNS 共用校验过的规则。内置和更新后的 `chnlist` 都保留具体域名，按顶级域名匹配的规则只留 [`.cn` 和 `.中国`](files-common/usr/share/passwall/chnlist-tlds)。
- **[DNS 缓存](patches/mosdns/242-route-cache.patch)**　解析线路和 IPv6 权限相同的设备可以共用结果，同时查同一个域名时还能合并请求。缓存时间扣除上游已经缓存的时长（HTTP `Age`）。查不到记录时，缓存时间还受 SOA 记录限制，这类答复和 AAAA 记录过期后都不再使用。
- **[宽带重连](patches/mosdns/240-doh-transport.patch)**　直连 DoH 复用 HTTP/2 会话，限制同时进行的握手数。外网换 IP 时只关闭绑定旧地址的直连 DoH 连接。[PPPoE](patches/06-ppp-single-dhcpv6.patch) 完成 IPv6CP 协商后，由 `wan6` 维护唯一的 DHCPv6 客户端。
- **[规则更新](patches/17-passwall-updates.patch)**　PassWall 默认每天 04:00 更新向导订阅，周一 05:20 更新域名、路由、GeoIP 和 GeoSite。规则下载后先校验再替换，域名表校验失败时沿用上次有效副本或固件内置版本。

## 平台适配

### [GL-MT3600BE](configs/mt3600be.config)

- 联发科 MT7987 + MT7993 Wi-Fi 7 SDK，支持分频 WPA2/WPA3 和双频 MLO WPA3。[驱动补丁](patches/01-mt_wifi7-028-set-bss-index-for-each-peer-mld-link.patch) 修正每条 MLO 链路的 BSS 索引。老设备只认 WPA2 时，可以单独给它开一个 2.4 GHz 网络，和主网共用密码和局域网，主网照用 WPA3。
- 5 GHz 自动模式按地区、可用信道和繁忙度选择 80/160 MHz，保留 DFS 检查。无线中继使用分频模式，共用 5 GHz 时上限为 80 MHz。
- [TurboACC](patches/23-mt-forwarding.patch) 统一控制 HNAT，关闭加速时保留 Wi-Fi 和 WARP 依赖的模块。EQoS 上下行配置上限为 2500 Mbit/s，调整队列不会重启 HNAT。网卡热插拔保留已有 IRQ 和 RPS 设置。
- [风扇温控](packages/luci-app-novax-fanctrl) 同时看 CPU、无线芯片和网口 PHY 的温度，哪个最热就按哪个调速，支持低温停转和手动模式。过温、CPU 测温失败或持续堵转时请求满速。机身拨杆可绑定 Wi-Fi、WireGuard 或 PassWall，默认不绑定。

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
