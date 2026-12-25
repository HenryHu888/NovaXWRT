# ImmortalWrt 25.12 Dual-Platform Custom Firmware (GL-MT3600BE & x86_64)

基于 [`chasey-dev/immortalwrt-mt798x-rebase`](https://github.com/chasey-dev/immortalwrt-mt798x-rebase)（`25.12-dev-wifi7` 分支）定制的双平台 ImmortalWrt 25.12 固件工程：

- **GL.iNet GL-MT3600BE**（MT7987A + MT7993 闭源 Wi-Fi 7 SDK + HNAT / WARP 硬件加速）
- **`x86_64` 通用镜像**（EFI `squashfs-combined-efi.img.gz` + `squashfs-combined-efi.qcow2`）

## 核心特性

1. **全套底层补丁与驱动修复**
   - **闭源 Wi-Fi 7 MLO 握手修复（Issue #154）**：`028-set-bss-index-for-each-peer-mld-link.patch`。
   - **`luci-app-eqos-mtk` 2500 Mbps 解锁**：同步解除 `eqos`、`init.d/eqos` 与前端 `eqos.js` 的 1000M 上限至 2500M。
   - **SONiC FullCone NAT（`mufeng05/openwrt-sonic-fullcone`）**：内核 6.12 + `libnftnl` + `nftables` + `iptables` + `firewall4` + `luci-app-firewall` 深度整合；改造 `fw4.uc` 将 `zone.fullcone6` 独立并默认关闭，出厂仅开启 **IPv4 WAN UDP FullCone**，IPv6 走标准 `masquerade`；同步更新 `luci-app-turboacc-mtk` 状态检测。
   - **MT3600BE 专属风扇温控（`dailook/mt3600be-fanctrl`）**：修复重复 `BuildPackage` 及温区越权问题，严禁将绑定 `cpufreq` 的 CPU 温区切换为 `user_space`，完整保留 MT7987A 117°C 硬件降频保护，出厂静音曲线开启。
   - **MT7987A `cpufreq` 默认策略**：为 `mediatek/filogic` 自动启用 `schedutil`。
   - **唯一主题 `luci-theme-vantage` + `luci-app-vantage`**：彻底移除其他 LuCI 主题依赖，仅保留 Vantage 及双中文包。

2. **自研可视化插件 `luci-app-v6dns-policy`（纯客户端 JS + `rpcd` ucode，无 Lua）**
   - **全局开关与状态自测**：策略接管开关、LAN 53 端口劫持、853 DoT 阻断、MosDNS 与 `@ipv6_allow_static` / `@ipv6_allow_dyn` 实时状态、清空缓存按钮及 `127.0.0.1#53` / `#5335` 域名解析与防火墙集合命中自测。
   - **强制 DNS 记录（A / AAAA 覆盖）**：严格按 `qtype 1` / `qtype 28` 隔离生成规则，支持可选屏蔽另一协议栈及自动写入 `@ipv6_allow_static`。
   - **自定义 DNS 转发**：支持自定义上游、强制国内直连 DoH、强制 PassWall 代理解析、可选放行 AAAA 及自动同步 `dnsmasq rebind_domain`。
   - **IPv6 访问与解析白名单**：白名单域名（支持勾选「强制走 IPv6」屏蔽 A 记录以应对纯 ULA RFC 6724 偏好）+ 静态目标 IPv6/CIDR 网段表。出厂所有规则表默认空白。

3. **零泄露 DNS 与双集合 IPv6 防火墙架构**
   - 内网默认管理地址 `10.0.0.1/24`，固定 ULA 前缀 `fd00:3600:be::/48`（`ip6class='local'` + `ra_default='1'` + `wan6.sourcefilter='0'`）配合 WAN6 `masq6='1'` 硬件 NAT66。
   - `dnsmasq-full` 唯一上游指向本地 MosDNS v5（`127.0.0.1#5335`）；非白名单 `qtype 65`（HTTPS/SVCB）与 `qtype 28`（AAAA）在查缓存与上游前直接返回 `RCODE 0` 空应答；获准 AAAA（含缓存命中）以 `/128` 掩码写入 `@ipv6_allow_dyn`。
   - 预置单核 `sing-box` 的 PassWall（出厂关闭，TPROXY + `ipv6_tproxy='0'` + 跳过 53/853 与内网/ULA 网段）；PassWall 未启动时国内 DoH 独立正常解析，境外域名快速返回 `SERVFAIL` 零泄露。
   - 预置 WireGuard `wg0` 接口模板（默认关闭，`mtu='1412'`）与 `lan <-> wg` 双向转发区。

4. **双平台差异化调优**
   - **GL-MT3600BE**：默认开放首启 Wi-Fi（`ImmortalWrt-2.4G` `noscan=0`、`ImmortalWrt-5G` 信道 `149` / `EHT80` / `CN`）、HNAT + WARP 硬件加速、`zram-swap` (`zstd`, `vm.swappiness=20`)、开机关闭 `eth0` EEE、侧面物理开关 `BTN_0` 幂等控制脚本。
   - **`x86_64`**：1024MB rootfs、EFI + QCOW2 双格式、主流有线/万兆/虚拟化驱动 + Intel/AMD 微码 + `irqbalance` + 软件流量卸载与 `packet_steering=2`。

## 目录结构

```text
├── configs/                    # 双平台精简构建配置（mt3600be.config / x86_64.config）
├── packages/
│   └── luci-app-v6dns-policy/  # 自研 IPv6 & DNS 策略管理 LuCI 插件
├── patches/                    # 全部底层、驱动与组件补丁
├── files-common/               # 双平台公共预置配置与调优脚本
├── files-mt3600be/             # GL-MT3600BE 专属预置文件
├── files-x86_64/               # x86_64 专属预置文件
└── scripts/                    # 补丁应用、叠加目录装配与远程容器编译脚本
```

## 编译方式（推荐使用 Ubuntu 24.04 容器隔离宿主机高版本 GCC）

```bash
# 在本地设置远端编译机 SSH 别名与目录（或写入被 .gitignore 忽略的 .env.local）
BUILD_HOST=your-linux-builder \
REMOTE_DIR='$HOME/immortalwrt-dual-build' \
BUILD_JOBS=32 \
./scripts/build-remote.sh mt3600be

# 仅编译 x86_64
BUILD_HOST=your-linux-builder \
REMOTE_DIR='$HOME/immortalwrt-dual-build' \
BUILD_JOBS=32 \
./scripts/build-remote.sh x86_64
```

## 刷机后默认信息

- **管理地址**：`http://10.0.0.1`（默认用户 `root`，无密码）
- **GL-MT3600BE 首启 Wi-Fi**：`ImmortalWrt-2.4G` / `ImmortalWrt-5G`（无密码开放 AP，建议首次登录后立即在无线配置中设置密码）
- **固件校验**：请从 GitHub Releases 下载对应平台的 `sha256sums-*.txt` 核验完整性后再刷入。
