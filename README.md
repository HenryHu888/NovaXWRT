# NovaXWRT 25.12 — Full-Speed Dual-Platform Custom Firmware (GL-MT3600BE & x86_64)

**NovaXWRT** 是基于 [`chasey-dev/immortalwrt-mt798x-rebase`](https://github.com/chasey-dev/immortalwrt-mt798x-rebase)（`25.12-dev-wifi7` 分支）深度定制的极限满血双平台固件工程，主打 **「开箱满血 Wi-Fi 7 MLO + AU 满功率 + PassWall 订阅即用 + 全栈 -O2 极限调优」**：

- **GL.iNet GL-MT3600BE**：`-O2` 满血内核 + MT7987A 锁定 `2.0 GHz` + MT7993 闭源 Wi-Fi 7 原生双频 **MLO**（`2.4G EHT40 + 5G EHT160` = 3570 Mbps）+ **AU 澳洲满功率解锁**（`wireless-regdb` 36 dBm 零 DFS 等待 + `SKUenable=0` / `BFBACKOFFenable=0`）+ PPE HNAT 极速硬件卸载 + 原生纯 JS 静音风扇温控
- **`x86_64` 通用镜像**：`-O2` 满血内核 + 1024MB rootfs，同时输出 EFI `novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz` 与 `novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2`

项目地址：**[`https://github.com/HenryHu888/NovaXWRT`](https://github.com/HenryHu888/NovaXWRT)**

## 核心特性

1. **射频地区与硬件功率全面拉满（GL-MT3600BE）**
   - 默认国家码切为 **`AU`（澳大利亚）**，并打通 `wireless-regdb`（解锁 2.4G 与 5G 全段 160MHz 至 `36 dBm`、移除 `DFS`/`NO-OUTDOOR`，5G 信道 `36` 开机秒起不退 80MHz）与 MT7993 驱动 DAT（强制 `SKUenable=0`、`PsuSkuEnable=0`、`BFBACKOFFenable=0`、`PERCENTAGEenable=0`、`TxPower=100`），完整保留 EEPROM 出厂校准，释放真实物理满血信号。

2. **满血 Wi-Fi 7 (`802.11be` BE3600) 原生双频 MLO 全特性**
   - 出厂即启用原生双频 **MLO (`ap-mld0`, `MldGroup=1`)**，聚合 2.4G (`EHT40`, `noscan=1`) + 5G (`EHT160`, `ch36`)，默认 SSID **`NovaXWRT`** / 初始 WPA3-SAE 密码 **`12345678`**（`sae` + `sae_pwe=2` H2E + `ieee80211w=2` PMF Required + Issue #154 MLO 握手修复补丁）。
   - 全开 Wi-Fi 7 高阶特性：**MU-MIMO DL/UL**、**MU-OFDMA DL/UL**、**TWT (`TWTSupport=3`)**、**A-MSDU / AutoBA / U-APSD / WMM**、**4K-QAM / LDPC / STBC / SGI** 及 **802.11k / 802.11v** 无缝漫游辅助。

3. **PassWall 1 (`sing-box`) 零配置开箱策略（填 1 个订阅链接直接用）**
   - 预置内置 `sing-box` **`novax_auto`（「自动优选 · 最低延迟」URLTest）** 与大陆白名单 (`chn_whitelist`) + TProxy 硬件加速分流策略，全协议解析对齐 `sing-box` 并自动过滤流量/到期信息垃圾节点，预置完整离线 `chnroute`/`chnlist`/`gfwlist` 规则库。
   - **订阅一键激活**：在开箱向导或 PassWall 订阅页填入订阅拉取成功后，自动将全部有效节点接入 `novax_auto`、自动启用并启动 PassWall、自动同步联动 `MosDNS v5`（`127.0.0.1:1070` SOCKS5 海外 DoH 零泄露解析）。

4. **一屏极简开箱配网向导 `luci-app-onboarding`（纯 JS + `rpcd` ucode，双平台内置）**
   - 首启自动进入 `/cgi-bin/luci/admin/onboarding`、右上角一键跳过、侧边栏「系统 → 开箱配网向导」常驻。
   - 集成 WAN 物理口实时速率与上网方式（DHCP / PPPoE / 静态 IP / WISP 无线中继 / `x86_64` 旁路由）、Wi-Fi 7 MLO 名称/密码与可选旧设备 IoT 兼容开关、**PassWall 订阅一键接入**与 `root` 后台密码设置。

5. **全栈软硬件极限性能优化**
   - 双平台内核开启 **`-O2`** 性能编译优化 + ARMv8 Crypto CE / EIP-197 / x86 AES-NI / ChaCha20-Poly1305 硬件加密。
   - Linux 6.12 真 **`BBR + fq`** Pacing（内置 `kmod-sched` `sch_fq`）、`tcp_fastopen=3`、`tcp_mtu_probing=1`、`tcp_notsent_lowat=16384` 及分平台 Socket/Conntrack 调优。
   - MT3600BE 专属：MT7987A 4 核锁定 `2.0 GHz`、PPE HNAT 绑定阈值下调至 `10`（3 倍速进硬件卸载）、双 2.5G 口 (`eth0`/`eth1`) 关 EEE 并提升 `txqueuelen`、`packet_steering='2'`、`zram-swap` (`zstd`)、原生纯 JS 静音风扇温控 `luci-app-novax-fanctrl`（保留内核 117°C 硬件过热降频保护）。
   - `MosDNS v5` 乐观缓存扩至 `32768` (MT3600BE) / `131072` (x86_64)，`mosdns`/`dnsmasq`/`passwall` 全部提升至 `nofile 65535`；唯一主题 `luci-theme-vantage` + `luci-app-vantage`。

## 编译方式（Ubuntu 24.04 容器隔离）

```bash
BUILD_HOST=your-linux-builder \
REMOTE_DIR='$HOME/immortalwrt-dual-build' \
BUILD_JOBS=32 \
./scripts/build-remote.sh mt3600be

BUILD_HOST=your-linux-builder \
REMOTE_DIR='$HOME/immortalwrt-dual-build' \
BUILD_JOBS=32 \
./scripts/build-remote.sh x86_64
```

## 刷机后默认信息（推荐干净刷机 `sysupgrade -n`）

- **管理地址**：`http://10.0.0.1`（主机名 `NovaXWRT`，默认用户 `root`，无密码；首次登录自动进入开箱配网向导）
- **GL-MT3600BE 首启 Wi-Fi 7 MLO**：SSID **`NovaXWRT`** / 初始密码 **`12345678`**（AU 满功率，2.4G EHT40 + 5G ch36 EHT160 双频并发，建议首次登录后立即在开箱向导中修改密码）
- **固件校验**：请从 [GitHub Releases](https://github.com/HenryHu888/NovaXWRT/releases) 下载对应平台的 `sha256sums-*.txt` 核验完整性后再刷入。
