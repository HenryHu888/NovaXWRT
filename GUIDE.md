# XWRT 安装、配置与构建指南

[返回特性清单](README.md#特性清单) · [下载固件](https://github.com/HenryHu888/XWRT/releases) · [平台配置](configs) · [源码版本](scripts/sources.lock) · [验收脚本](tests/run.sh)

## 安装与首次连接

| 平台 | 镜像 | 用途 |
| --- | --- | --- |
| GL-MT3600BE | `*-sysupgrade.bin` | 仅用于板型、分区布局和升级通道均匹配的系统。原厂直刷未验证 |
| GL-MT3600BE | `*-initramfs-kernel.bin` | 临时内存启动 |
| x86_64 UEFI | `*-efi.img.gz`、`*-efi.qcow2` | 前者解压后写入整盘，**会覆盖原数据**。后者供 UEFI 虚拟机使用 |

**首次安装或跨不兼容版本时请全新安装。** MT3600BE 和 x86_64 均支持从 `v2026.12.29-r2` 至 r8 直接在线升级到 r9。升级前先在设备外保存配置备份。仅当签名清单和设备预检均允许保留配置时，才选择「保留配置」。如果只提供清空选项，请取消升级。

1. 用网线连接 LAN，打开 `https://10.0.0.1` 或 `https://xwrt.lan`。每台设备首启生成自签名证书，浏览器会提示证书未受信任。
2. 进入「系统 → 快速设置」，先设管理密码，再选择 DHCP、PPPoE 或静态 IP。MT3600BE 支持无线中继，默认关闭无线，启用时请选择实际地区。x86 旁路由模式会关闭本机 DHCPv4、DHCPv6 和 RA。
3. 代理默认关闭。联网后可导入 HTTPS 订阅。向导检查节点、透明代理规则、SOCKS5 连通性和两条 DNS 线路，启用失败时尝试恢复原配置。

## MT3600BE 内存与服务

- **升级前检查**　MT3600BE 保留 PassWall 节点协议、WireGuard、QUIC、uTLS 和 32,768 条 DNS 缓存。精简 sing-box 内置的 Tailscale、DERP、ACME 及独立工具 `htop`、`iperf3`、`tcpdump-mini`、`jq`。依赖这些扩展的手写配置或依赖这些工具的脚本需要先调整。x86_64 保留原有选项。
- **无线和存储**　无线关闭时跳过两套无线服务，单独开热点只启动 hostapd，中继按接口需要启动 wpa_supplicant。保持原有进程隔离。没有外接存储和挂载配置时，blockd 等到第一次插盘再启动，拔盘后保留到重启。
- **可选的无线模块延迟加载**　r7 起默认维持原启动顺序。仅供有线管理、具备本地恢复条件的设备试用。设置 `system.@system[0].xwrt_defer_wifi=1` 后，下次启动时需识别到两套完整的原厂无线设备配置且均显式关闭，才会推迟加载无线模块。启用无线时再加载，保留有线 HNAT 和 WARP。配置缺失、首次配置或模块布局不符时正常加载。真实射频和硬件加速仍待实机验证。若启用失败，移除此选项并重启。
- **进程维护**　开启 PassWall 进程守护后由 cron 每分钟巡检，故障恢复保留重启限额。cron 不可用时沿用循环守护。全新安装只在 logd 中保留 128 KiB 日志，可用 `logread` 查看。保配置升级沿用原日志目标。
- **内存压力**　[运行参数](files-mt3600be/usr/libexec/xwrt-go)为 MosDNS、sing-box、FRPC 和 DDNS-Go 设置各自的 Go 垃圾回收参数。每个进程的软目标允许临时超出，已有环境变量优先。
- **最后的缓冲**　默认 96 MiB zstd zram，`vm.swappiness=1`，`vm.page-cluster=0`，不创建闪存交换文件。已有 `system.@system[0].zram_size_mb` 和压缩算法设置优先，容量 0 表示关闭。zram 的标称容量指可存入的原始数据量。实际内存消耗取决于数据与压缩率，持续超载仍可能出现 OOM。

用 `cat /proc/swaps` 查看使用量，用 `grep -E '^(pswpin|pswpout|oom_kill) ' /proc/vmstat` 查看本次启动以来的换页与 OOM 计数。对比结果见[运行时内存测试](PERFORMANCE.md)。

## 按设备分流

进「网络 → [终端设备](packages/luci-app-novax-devices)」，找到要改的设备。新授权时，设备要在线，路由器也要能确认它的 MAC 地址。如果手机启用了随机 MAC，请在这个 Wi-Fi 下使用固定的随机地址。

- **给设备选出口**　启用 PassWall 后，可以跟随全局设置、直连，或指定 sing-box 节点、URLTest 自动测速组、分流节点。如果与手动配置的访问控制规则（ACL）冲突，XWRT 会拒绝这次修改。应用后还会[检查 IPv4、IPv6 透明代理和 DNS](packages/luci-app-novax-devices/root/usr/share/novax-devices/apply.uc)，检查失败会尝试恢复原配置。
- **给设备选代理模式**　从 r8 起，「出口」和「代理模式」可以分别选择。保留原策略选「跟随全局」。选「按规则分流」时使用直连、代理和地域规则，指定分流节点时由它判断其余目标。选「全量代理」时，通常命中直连列表和国内地址段的公网 TCP、UDP 也会交给代理。保留本地网络、路由管理、系统 DNS 及屏蔽规则。选择直连出口时不能叠加代理模式。
- **全量代理的出口**　可沿用全局节点、指定节点或 URLTest 组。选择分流节点时只用它的默认代理出口，默认直连、拒绝、嵌套分流或出口失效时无法新建全量策略。已保存的全量策略在代理停止时会阻止受管流量直连。要解除限制，在该设备点「恢复继承」后点「应用策略」。应用策略会重载 PassWall，连接可能短暂中断。
- **自动测速或固定节点**　URLTest 默认每 3 分钟测一次，切换时保留已有连接。固定节点则要求[订阅更新后精确匹配](patches/17-passwall-updates.patch)，光名字一样不够，地址、端口、协议、类型和分组也要对得上。
- **让代理转发 QUIC**　全新安装默认拒绝需要代理的 UDP 443，支持回退的应用可以改走 TCP，直连不受影响。想让代理转发 UDP 443，把 PassWall「转发配置 → UDP 转发屏蔽端口」改成「不使用」。

设备列表会核对 DHCP 租约、ARP/NDP 邻居、网桥转发表和无线关联记录。

## 原生 IPv6 与局部 FakeIP

- **哪台设备能拿到公网 IPv6**　在「网络 → 终端设备」里打开「允许公网 IPv6」。外网默认连不进来，需要时再填允许入站的 TCP、UDP 端口。路由器通过邻居发现确认设备的公网地址后才放行。关掉公网 IPv6 也会撤销入站权限。
- **默认出站范围**　在「网络 → IPv6 与 DNS 策略」里设全局白名单。只打开「允许公网 IPv6」的设备仍受白名单限制。域名未命中时，系统 DNS 会过滤 AAAA。应用从 tracker、DHT 或 PEX 直接取得的地址不会自动生成放行记录。因此，设备可以同时拥有公网地址、接受指定端口的入站连接，却几乎只用 IPv4 主动下载。
- **让某台设备使用普通双栈出站**　从 r7 起，在「网络 → 终端设备」中选中在线设备，打开「允许公网 IPv6」，再勾选「允许访问白名单外的公网 IPv6」，点击「应用 IPv6」。全新安装和保配置升级均默认不勾选。取消勾选并应用可恢复白名单限制，保留已设入站端口。这次收窄会清理相关出站连接，应用可能需要重连。
- **IPv6 原生直连**　从 r8 起，可独立勾选该项后点「应用 IPv6」。默认关闭，保配置升级不会自动开启。开启后，该设备已获准的公网 IPv6 TCP、UDP 在透明代理接管前直连，对端能看到真实公网 IPv6。它优先于该设备的代理模式。IPv4 和局部 FakeIP 仍由原来的出口及代理模式处理。开关不会增加可访问目标、修改 DNS、增加入站端口或替其他终端授权。
- **NAS 示例**　要让 NAS 使用来自 tracker、DHT 或 PEX 的任意公网 IPv6 对端，同时保留原 IPv4 分流，给这台 NAS 同时勾选「允许公网 IPv6」「允许访问白名单外的公网 IPv6」「IPv6 原生直连」，保留原出口和模式。只需访问白名单目标时，第二项保持关闭。关掉原生直连即可恢复经过 PassWall 的选路。如果只想让 IPv4 全量代理，同时启用原生直连与「全量代理」。无需为主动下载开放入站端口。
- **实际出口与隐私**　打开「允许访问白名单外的公网 IPv6」后，该设备可以从当前 LAN 公网前缀主动访问 `2000::/3` 内的目标，不增加入站权限。未启用原生直连时，PassWall 按设备策略选出口。直连目标能看到设备的公网 IPv6，代理目标仍要求节点支持相应地址族和协议。获取双栈地址后，应用自行选择地址和回退方式。仅有 IPv4 的设备仍可通过局部 FakeIP 访问白名单中的 IPv6 服务。

入站端口跟随已授权设备的 MAC，无需填写地址后缀。邻居缓存被回收时，路由器会重新验证已知地址。重启或更换前缀后，如果设备一直没有发包，首次访问已配置的端口也能触发邻居发现。确认前的请求会被丢弃，必要时请等几秒后重试。设备离线、地址归属冲突或前缀失效时，旧地址不会继续获得入站授权。

使用独立 DoH 且保留默认出站范围时，直接在白名单中填写实际访问的完整主机名，例如 `proxy.example.com`。XWRT 按现有解析线路自动维护这个主机名的公网 IPv6 地址。客户端无需改 DNS 或先向路由器查询。

下表适用于通过 XWRT 解析的设备。A 是 IPv4 地址，AAAA 是 IPv6 地址。普通设备指没开公网 IPv6 的设备。

| 域名白名单 | 普通设备 | 仅允许公网 IPv6 | 同时允许白名单外的公网 IPv6 |
| --- | --- | --- | --- |
| 未命中 | 仅真实 A | 仅真实 A | 真实 A 和 AAAA |
| 允许 | 优先真实 A，只有 AAAA 时返回 FakeIP | 真实 A 和 AAAA | 真实 A 和 AAAA |
| 强制 IPv6 | 返回映射到 AAAA 的 FakeIP | 仅真实 AAAA | 仅真实 AAAA |

表中列出上游存在相应地址时的常规结果。自定义解析仍按配置生效。「强制 IPv6」仅作用于经过 XWRT 的域名解析，不能改变独立 DoH 或应用直接拿到的地址。修改后可在终端刷新 DNS 缓存或等待旧记录过期，再用新的连接测试。

### 路由器在背后做了什么

- **分配地址**　主路由通过 DHCPv6-PD 向运营商请求 `/60`，netifd 给局域网分配 `/64`。odhcpd 给全网发布内网 IPv6 地址（ULA）。[xwrt-ipv6](packages/xwrt-ipv6) 用单独的链路本地地址，向获授权的设备单播路由通告（RA）。运营商收回前缀时，XWRT 撤销公网 IPv6 授权，保留 IPv4 和 ULA。[firewall4 只给 IPv4 做源地址转换](patches/firewall4/100-ipv4-snat.patch)。
- **识别设备**　[dnsmasq](patches/dnsmasq/240-client-identity.patch) 用路由器查到的 MAC 替换客户端自报的值。[MosDNS](patches/mosdns/245-ipv6-policy.patch) 据此判断权限，在查询上游前移除 MAC。白名单检查排在缓存、强制解析和自定义转发之前。对受限设备，未命中时过滤 AAAA。HTTPS/SVCB 中未经授权的 IPv6 地址提示也会被移除，若该提示为必需参数则丢弃对应记录。
- **原生 IPv6 放行**　启用 DNS 管理且有设备获准使用公网 IPv6 时，XWRT 自动查询白名单中填写的主机名，按设备 MAC 和解析出的公网 IPv6 地址放行。TTL 决定何时复查。只要地址不变，连接和重连都可继续使用。PassWall 仍按原有规则选择出口。
- **换址与撤销**　新的有效 AAAA 结果替换原地址。带 SOA 的否定应答会撤销该域名的记录，临时失败时保留上次结果并重试。其他白名单域名仍在用的地址会保留。撤销设备权限或切换公网前缀时清除对应记录。清空缓存后，XWRT 自动重建已配置主机名的放行记录。每台设备最多保留 16384 条域名与地址的对应关系。
- **独立解析的范围**　XWRT 看不到独立 DoH 的应答。在默认白名单模式下，若客户端拿到不同的 CDN 地址，只有 XWRT 已确认的地址可以通过。后缀规则会自动查询所填名称本身，其他子域名需要明确填写，或由设备通过 XWRT 解析。防火墙无法区分共享同一 IP 的不同服务。
- **转换地址**　FakeIP 从 `198.18.0.0/16` 按需分配。[sing-box](patches/sing-box/100-local-fakeip.patch) 在选线路前把目标换回真实 IPv6 地址。重复查询时，[MosDNS 复用 Netlink 连接](patches/mosdns/246-passwall-fake.patch)，核对内核授权和 PassWall 分流规则还能用多久，再决定 DNS 答复的有效期。
- **临时地址**　允许白名单外出站或使用原生直连时，防火墙记录使用过该权限的设备和源地址组合，供撤权或前缀变更时清理。该表上限为 4096 项，新地址无法登记时不能使用原生直连，也不能使用白名单外出站。它不授予入站权限。
- **清理旧连接**　撤销公网 IPv6 时，先撤转发权限，再清理相关连接跟踪和联发科 PPE 硬件加速表。原驱动接收清理命令的缓冲区只有 32 字节，放不下写全的 IPv6 地址。我们把它[改成了 64 字节](patches/29-mt-hnat-ipv6.patch)。

## DNS 线路与缓存

在「IPv6 与 DNS 策略」里点「测试解析」，可以对比 dnsmasq 和 MosDNS 对同一域名的回答。这里也能看到运营商下发的前缀（PD）、定向 RA、FakeIP 和动态放行记录。

XWRT 默认接管局域网的 TCP/UDP 53，拦截发往外网的 TCP/UDP 853。全新刷机和恢复出厂后默认选择 K。首次启动时 PassWall 默认关闭，先使用国内 DoH。启用代理分流且满足下方条件后，K 自动对符合条件的查询使用运营商 DNS。设备自己开的 DoH、VPN 和没经过这台路由器的流量需要另行管理。

| 线路 | 上游与选择策略 |
| --- | --- |
| 国内直连 | K 对符合条件的普通 A 查询先查运营商，出错或等待满 60 毫秒后转国内 DoH。国内 DoH 首选 `dns.alidns.com`，连接 `223.5.5.5`，出错或等待满 150 毫秒后启用 `1.12.12.12` |
| 代理 | 经本机 SOCKS5 访问 `1.1.1.1` 和 `8.8.8.8`，K 采用固定 60 毫秒备用，A 和 I 采用自适应备用。代理故障时不回退直连 |
| 自定义 | 按精确域名、后缀或关键词选择线路。自定义上游仅接受 HTTPS，域名型地址须指定连接 IP。支持单独覆盖 A 或 AAAA 记录 |

**同样是 `.cn`，为什么两个网站查 DNS 走的线路不同？** 代理关闭时默认直连。开启后，依次查自定义规则、GFWList、国内域名表，都没匹配才交给代理。`www.itdog.cn` 默认直连，`google.cn` 先命中 GFWList，走代理。这里决定的是 DNS 查询走哪条路。

- **域名表**　ChinaDNS-NG 和 MosDNS 共用校验过的规则。内置和更新后的 `chnlist` 都保留具体域名，按顶级域名匹配的规则只留 [`.cn` 和 `.中国`](files-common/usr/share/passwall/chnlist-tlds)。
- **[DNS 缓存](patches/mosdns/242-route-cache.patch)**　解析线路和 IPv6 权限相同的设备可以共用结果，同时查同一个域名时还能合并请求。缓存时间扣除上游已经缓存的时长（HTTP `Age`）。查不到记录时，缓存时间还受 SOA 记录限制，这类答复和 AAAA 记录过期后都不再使用。
- **[宽带重连](patches/mosdns/240-doh-transport.patch)**　直连 DoH 复用 HTTP/2 会话，限制同时进行的握手数。外网换 IP 时只关闭绑定旧地址的直连 DoH 连接。[PPPoE](patches/06-ppp-single-dhcpv6.patch) 完成 IPv6CP 协商后，由 `wan6` 维护唯一的 DHCPv6 客户端。
- **[DDNS-Go](patches/33-ddns-go-local-resolver.patch)**　「自定义 DNS 服务器」留空时，DDNS-Go 使用本机 `127.0.0.1`，避免启动时回退到被防火墙拦截的公网 DNS。保留配置升级后同样生效。已填写的 DNS 地址优先，仍受出站规则限制。
- **[规则更新](patches/17-passwall-updates.patch)**　PassWall 默认每天 04:00 更新向导订阅，周一 05:20 更新域名、路由、GeoIP 和 GeoSite。规则下载后先校验再替换，域名表校验失败时沿用上次有效副本或固件内置版本。

### 上游 DNS 策略

进入「网络 → IPv6 与 DNS 策略」，在「局域网策略」里选择上游并保存应用。保留配置升级时沿用已保存的策略。旧配置缺少 `doh_profile` 时使用 K。更改上游时会重建解析缓存与动态 IPv6 授权。

| 选择 | UCI 值 | 国内缓存未命中 | 代理线路 |
| --- | --- | --- | --- |
| [K（默认）](patches/mosdns/247-isp-first.patch) | `isp_first` | 符合条件的 A 记录先查运营商，异常或等待满 60 ms 后转国内 DoH | 先查 Cloudflare，出错或等待满 60 ms 后启用 Google |
| A | `standard` | 国内 DoH | 自适应备用，参数 20 ms |
| I | `adaptive` | 国内 DoH | 自适应备用，参数 45 ms |

**K 的上游顺序**　按下发顺序先用 `wan` 的 IPv4 DNS，均不可用时才用 `wan6` 的 IPv6 DNS。单栈直接使用可用的地址族。每个地址族最多取两个公网 DNS。主 DNS 在 12 毫秒内未答复时，若有同一地址族的备机，向它加发一次查询，主请求继续等待，采用先通过校验的答复。运营商查询总预算为 60 毫秒。无路由时立即切换，单个地址连续 3 次传输失败后暂停 3 秒。无效答复不触发停用。

**K 的隐私取舍**　运营商可见走这条线路的域名。只有本地 DNS 管理、PassWall 代理、国内直连和 GFWList 同时启用时，才发送国内名单中的普通 IN A 查询。排除 GFWList、代理节点、用户代理和阻断名单、显式转发规则、DNSSEC 标志及客户端 EDNS 选项。代理与默认未分类流量继续使用代理 DoH。

PPPoE 在拨号时获取 DNS 地址，保持 `peerdns=0`，不改写系统解析文件。MosDNS 每 15 秒更新一次接口和地址，仅对指定出口、目标、专用标记及本机 root 的 UDP 53 放行。规则中的地址 45 秒过期。没有可用的运营商 DNS 时使用国内 DoH。K 的 AliDNS 支持 IPv4 连接失败时改用 IPv6，保留证书校验。

执行 `wget -qO- http://127.0.0.1:9091/metrics | grep '^mosdns_isp_'` 查看状态。`mosdns_isp_preferred_family` 为 4 或 6 时表示首选地址族，0 表示当前没有可用的运营商 DNS。`mosdns_isp_fallback_total` 包括符合条件但没有可用运营商 DNS、直接走 DoH 的查询。切回全加密可选 A 或 I。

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

## 在线升级

正式版本在「系统 → 在线升级」中检查、下载并校验 GitHub Release 固件，确认后由系统自带的 `sysupgrade` 安装。首次接入需手动安装包含发布公钥和正式版本号的固件。发布者参见 [独立 LuCI 应用与签名发版步骤](packages/luci-app-xwrt-ota/README.md)。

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

## r5 实测

- **MT3600BE 实机**　Mac 连 Wi-Fi，分别用 FakeIP 和原生 IPv6 打开同一个纯 IPv6 站点，两次都返回 HTTP 200，正文一致。撤销公网 IPv6 后，旧连接记录被清除，新建原生 IPv6 连接也被拦住。
- **DNS 查询耗时**　这次实网测试做了 80 次命中缓存的 FakeIP 查询。耗时中位数 **5.44 毫秒**，约 95% 在 **6.06 毫秒** 内完成。
- **x86_64 虚拟机**　固件在 QEMU 里通过了 6 个场景的测试。重启路由器或断网重连后，获授权的设备都能自动恢复公网 IPv6 访问。测试未覆盖实体网卡和吞吐量。

[查看 r5 发布记录](https://github.com/HenryHu888/XWRT/releases/tag/v2026.12.27-r5) · [许可说明](README.md#许可)
