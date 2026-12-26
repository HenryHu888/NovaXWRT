# 终端设备与无线带宽

在「网络 → 终端设备」按名称、地址、MAC 或接口搜索。展开设备可查看地址来源、频段和链路。点当前策略可选择直连、指定节点、分流规则或继承全局。选择继承即可撤销该设备的覆盖。名称只影响显示。

[桌面列表](../evidence/release/devices-desktop.png) · [手机列表](../evidence/release/devices-phone.png) · [两条 MLO 链路与逐台分流](../evidence/release/links-phone.png) · [验证范围](validation.md)

## 数据边界

- 按 [锁定源码](../scripts/sources.lock) 核对 OpenWrt 25.12 分支 `c98177b`、LuCI `5dac2a41`、ucode `b885dd0f`、rpcd `d99f703e`、odhcpd `5d7be43f` 及 iproute2 6.18 的实际接口。仅接纳 netifd 的 LAN 及 LAN 防火墙区接口。读取 `bridge -j -s fdb show`、`ip -j -s neigh show`，后者失败时降级到只读 ARP 表。读取 dnsmasq 常用租约文件、UCI host、`dhcp.ipv6leases` 的 device、DUID、IAID、寿命和 IA_NA 地址。临时地址和 SLAAC 可由 NDP 显示，无法靠邻居表确认生成方式。
- 最近 30 秒内动态学习的 FDB、REACHABLE 邻居或 AP 关联可提供在线证据。过期、已复用、陈旧、静态绑定、仅租约、仅 MAC 和未关联的 IPv6 租约分别保留来源。IPv6 租约须有同接口、同地址的当前邻居才可附到设备，若 DUID-LL/LLT 提供相反的 MAC 证据则分开。主机名相同、相似地址、随机 MAC、多网卡或相同 DUID 都不触发合并。无流量且所有表均无记录的终端无法发现。
- 无线侧核对 SDK mt_wifi7 415824 的 `cfg80211_vndr_cmm.c` 与 mwctl 的 `mlo.c`。使用 `iwinfo.devices/info/assoclist`，启用 MLO 且存在工具时才读 `mwctl dev IFNAME dump con_sta_mld all`。需要完整的对端 MLD 记录以及同接口范围内可核对的 BSSID 或唯一关联。冲突或截断时分开处理。速率来自 iwinfo，字节数优先取 SDK 每链路计数。没有可比的前次计数时不宣称链路正在传输。策略要求近期在二层或邻居表看到路由侧源 MAC。仅有子链路、歧义 VLAN、主 LAN 之外或只有绑定时禁止新规则。旧子链路规则仍可单独撤销。
- rpcd 通过 `uloop.task` 和延迟回复释放事件循环，防止回调自身 iwinfo 时阻塞。命令固定，接口名白名单，外部命令超时 2 秒，ubus 单次超时 1 秒，最多 16 个 AP。服务端单个并发采集任务，12 秒缓存，计数比较窗口 90 秒。前端每 20 秒检查，隐藏、写入或展开编辑时暂停列表轮询，可手动刷新。无后台扫描服务，既有的无线中继扫描只在用户点击时运行。

## 单设备分流

本固件用的是 PassWall 1 **26.12.13**，全局采用 sing-box 与 IPv4 nft TProxy。设备页可继承、直连、选现有 sing-box 节点、URLTest 或独立 `_shunt`。不代开代理、不创建订阅，不修改全局节点、fw4、HNAT、IPv6 白名单或 MosDNS。无 PassWall 时设备列表和本地备注仍可用。服务关闭、缺少可用节点、节点消失、运行记录缺失、缺补丁或不兼容的配置均会提示。节点可选表示配置符合条件，实际出口可达性仍需验证。

1. 规则使用 PassWall 自身的 `acl_rule`，以 `nxdev_加12位MAC` 命名，包含 `novax_owner=devices_v1`、`interface=lan` 和单个源 MAC。直连使用 mode 0 和全端口跳过，独立节点使用 mode 1 与 node，保留 53、853 端口。只影响从主 LAN 进入的 IPv4 新连接，仍遵循 PassWall 自身的前置排除、名单和分流逻辑。IPv4 多地址或地址重新分配不会让下一台设备继承规则。换 MAC 后需要重新确认，同一 MAC 被仿冒或复用时无法区分。IPv6 和系统 DNS 不做逐设备改道。
2. 仅完整匹配自有字段的规则可修改。已编辑的规则归为外部，外部 MAC 重叠、范围、地址集或未知来源可能相交时拦截。原 ACL 开关关闭且已有会被连带启用的规则时也拦截。若首次创建需要开启 ACL，会记录原值。删除最后一条后在没有其他启用规则时恢复原值。
3. [补丁 15](../patches/15-passwall-devices.patch) 叠在 11 后。原生 `app.sh:acl_app` 生成每个 ACL 的 source_list 和端口，`nftables.sh:load_acl` 先按 ACL 子目录遍历，再生成默认规则。自有项限定 `iifname` 与 `ether saddr`，不新建专用 DNS 或 IPv6 规则。全局关闭或目标消失时跳过自有项。订阅更新保留原 ID 或只接收类型、协议、组、地址、端口、备注都一致且唯一的替代项。无匹配时保留失效 ID，便于恢复继承。既有外部规则保留原逻辑。
4. 新 ACL 仅提供 list、progress 的只读 RPC，rename、policy 单独授权。后端不向网页发放通用命令、文件或 UCI 权限，不输出整份节点、密钥或订阅。名称经文本节点显示。操作带原值，服务锁和订阅锁内重新采样、预检配置与未提交变更。临时目录暂存 UCI，文件内容未变才原子替换。按原服务顺序重载 PassWall 并同步 IPv6/DNS 服务，复核全局及目标监听、运行变量、TCP/UDP 规则、DNS 状态和其余自有项。失败时在无并发修改的前提下恢复原文件并重载，冲突时保留外部编辑并明确提示。服务重载可能短暂影响其他现有连接。检查能证明规则及本地服务状态，不能证明远端可达、已有连接已切换或硬件转发路径。

## 无线策略

保留基线 07 的首启禁用、地区和密码校验、SKU 及功率保护。设置时按实际地区的 `dat-defs.json` 和驱动 `common/rt_channel.c` 确认是否具有 36–64 的完整信道组。首次从禁用状态初始化时，合适的分频和 MLO 均可请求 EHT160。SDK 转换器写入 `AutoChannelSelect=3`、`Channel=0`，实际信道、DFS/CAC、雷达避让和最终宽度交给驱动。已启用时只读取 iwinfo 的 info、freqlist 和 survey，核对能力、受限信道和当前信道负载。有至少 1000 ms 样本且扣除本机发射后的忙碌占比达 70%，或底噪达到 −75 dBm 时自动退至 80 MHz。缺实测能力、信道不全、地区受限、共享 5 GHz 中继也会保守回退。无 survey 时不虚构负载，仍由驱动选信道。

既有设置默认保持原信道和带宽。切到自动会请求驱动选信道，手动 80 或 160 MHz 在地区不变时保留固定信道，手动 160 仍须满足能力和可用性条件。「仅应用带宽」只改 5 GHz，未改变信道或宽度时不重载无线。首次建网用 2.4 GHz EHT20 兼顾共存，分频用 WPA2/WPA3，旧终端可启用独立 2.4 GHz WPA2，MLO 保持 WPA3 及强制 PMF。窄带客户端仍按自身能力协商。页面分开显示配置、驱动读数和决策原因。没有定时切换、定时重启、关闭 DFS、放宽监管或热保护的改动。

## 复现及集成

请参阅[隔离网络回归](../tests/README.md)与[浏览器预览](vantage.md#本地复现)。在组装好依赖的测试环境中，`tests/check-novax-devices.py` 检查设备归属，`tests/novax-passwall.py` 验证 PassWall 的规则生成。`tests/novax-devices-qemu.py` 运行四客户端测试，覆盖软重启或正常关机再启动后的持久性、策略撤销和手工规则保留。
