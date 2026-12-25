# NovaXWRT 25.12 — High-Performance Dual-Platform Firmware (GL-MT3600BE & x86_64)

**NovaXWRT** 是基于 [`chasey-dev/immortalwrt-mt798x-rebase`](https://github.com/chasey-dev/immortalwrt-mt798x-rebase)（`25.12-dev-wifi7` 分支）深度定制的高性能双平台固件工程，主打 **「开箱即满血完美默认配置、一屏极简配网、零冗余兼容包」**：

- **GL.iNet GL-MT3600BE**：MT7987A 锁定满血 `2.0 GHz` + MT7993 闭源 Wi-Fi 7 SDK（5GHz 满血 `160 MHz` + 2.4GHz 满血 `40 MHz`）+ HNAT / WARP 硬件加速 + 原生纯 JS 静音风扇温控
- **`x86_64` 通用镜像**：1024MB rootfs，同时输出 EFI `novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz` 与 `novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2`

项目地址：**[`https://github.com/HenryHu888/NovaXWRT`](https://github.com/HenryHu888/NovaXWRT)**

## 核心特性

1. **一屏极简开箱配网向导 `luci-app-onboarding`（纯 JS + `rpcd` ucode，双平台内置）**
   - **首启自动进入 + 一键跳过 + 菜单常驻**：首次登录后台自动跳转 `/cgi-bin/luci/admin/onboarding`，右上角可随时「跳过向导」直达 Vantage 仪表盘，侧边栏「系统 → 开箱配网向导」常驻可重开。
   - **三卡片极简布局**：
     - **上网方式**：实时显示 WAN 物理口插线与速率，支持动态 IP (DHCP)、宽带拨号 (PPPoE)、静态 IP，以及平台专属模式（MT3600BE 无线中继 WISP 扫描连接 / `x86_64` 一键旁路由模式）。
     - **Wi-Fi 7 无线设置**（无无线网卡设备自动隐藏）：支持双频合一（`NovaXWRT`）或分频（`NovaXWRT-5G` / `NovaXWRT-2.4G`），设置 ≥8 位密码自动启用 WPA2/WPA3 混合加密，同时保持 160MHz + 40MHz 满血频宽不变。
     - **后台管理密码**：支持勾选「与 Wi-Fi 密码相同」少输一次，后端通过管道安全调用 `passwd` 更新 `root` 密码。

2. **原生纯 JS 静音风扇温控 `luci-app-novax-fanctrl`（GL-MT3600BE 专属，零 Lua 依赖）**
   - 彻底告别旧版 Lua 风扇插件与历史配置迁移包，采用 100% 原生 OpenWrt 25.12 客户端 JS + `rpcd` ucode + shell 守护进程。
   - 同步采集 CPU、MT7993 Wi-Fi 7 与 2.5G PHY 三路温度取最高值调速，**绝不将 CPU 温区切换为 `user_space`**，完整保留 MT7987A 内核 117°C 硬件过热降频保护。
   - 出厂即启用平滑静音曲线（`<52°C` 停转 0%、`55°C` 20%、`65°C` 45%、`76°C+` 100%、`3°C` 迟滞），支持在「系统 → 风扇温控」实时查看三路温度与切换手动固定转速。

3. **自研可视化策略插件 `luci-app-v6dns-policy`（纯 JS + `rpcd` ucode，零 Lua 依赖）**
   - **全局开关与诊断自测**：LAN 53 端口劫持、853 DoT 阻断、MosDNS 与 `@ipv6_allow_static` / `@ipv6_allow_dyn` 实时状态、一键清空缓存及 `127.0.0.1#53` / `#5335` 域名解析与防火墙集合命中自测。
   - **强制 DNS 记录（A / AAAA 覆盖）**、**自定义 DNS 转发**与 **IPv6 访问与解析白名单**（含「强制走 IPv6」屏蔽 A 记录开关），出厂所有规则表保持空白。

4. **满血底层补丁与零泄露网络架构**
   - **闭源 Wi-Fi 7 满血默认**：5GHz 信道 `36` + `EHT160`（160 MHz），2.4GHz `EHT40` + `noscan=1`（40 MHz 满血不回退），内置 Issue #154 MLO 握手修复补丁。
   - **MT7987A CPU 锁定满血 `2.0 GHz`**：`cpufreq` 出厂默认 `performance` (`2000000`) 并在首次启动立即生效。
   - **SONiC FullCone NAT**：内核 6.12 + `libnftnl` + `nftables` + `iptables` + `firewall4` + LuCI 深度整合，出厂默认开启 **IPv4 WAN UDP FullCone**，关闭 IPv6 FullCone（IPv6 走硬件 NAT66）。
   - **`luci-app-eqos-mtk` 2500 Mbps 解锁**：解除全链路 1000M 上限至 2500M。
   - **唯一主题 `luci-theme-vantage` + `luci-app-vantage`**：深浅色自适应现代技术控制台，双中文语言包齐全。
   - **零泄露 DNS & IPv6 防火墙**：内网管理地址 `10.0.0.1/24`，固定 ULA `fd00:3600:be::/48` + WAN6 `masq6='1'` 硬件 NAT66；`dnsmasq-full` 唯一上游指向本地 MosDNS v5（`127.0.0.1#5335`）；预置单核 `sing-box` PassWall（默认关闭）与 WireGuard `wg0` 模板（默认关闭）；`apk` 软件源默认指向国内中科大镜像。

## 目录结构

```text
├── configs/                        # 双平台精简构建配置（mt3600be.config / x86_64.config）
├── packages/
│   ├── luci-app-onboarding/        # 一屏式开箱配网向导（纯 JS + ucode）
│   ├── luci-app-novax-fanctrl/     # 原生静音风扇温控（纯 JS + ucode，MT3600BE）
│   └── luci-app-v6dns-policy/      # IPv6 & DNS 策略管理插件（纯 JS + ucode）
├── patches/                        # 全部底层、驱动与组件补丁
├── files-common/                   # 双平台公共预置配置、Banner 与调优脚本
├── files-mt3600be/                 # GL-MT3600BE 专属预置文件
├── files-x86_64/                   # x86_64 专属预置文件
└── scripts/                        # 补丁应用、叠加目录装配与远程容器编译脚本
```

## 编译方式（Ubuntu 24.04 容器隔离）

```bash
# 在本地设置远端编译机 SSH 别名与目录（或写入被 .gitignore 忽略的 .env.local）
BUILD_HOST=your-linux-builder \
REMOTE_DIR='$HOME/immortalwrt-dual-build' \
BUILD_JOBS=32 \
./scripts/build-remote.sh mt3600be

# 编译 x86_64
BUILD_HOST=your-linux-builder \
REMOTE_DIR='$HOME/immortalwrt-dual-build' \
BUILD_JOBS=32 \
./scripts/build-remote.sh x86_64
```

## 刷机后默认信息（推荐干净刷机 `sysupgrade -n`）

- **固件文件名**：
  - GL-MT3600BE：`novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin`
  - `x86_64`：`novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz` / `.qcow2`
- **默认管理地址**：`http://10.0.0.1`（主机名 `NovaXWRT`，默认用户 `root`，无密码；首次登录自动进入开箱配网向导）
- **GL-MT3600BE 首启 Wi-Fi**：`NovaXWRT-5G`（160 MHz） / `NovaXWRT-2.4G`（40 MHz），无密码开放 AP，可在开箱向导中一键设密或开启双频合一 `NovaXWRT`
- **固件校验**：请从 [GitHub Releases](https://github.com/HenryHu888/NovaXWRT/releases) 下载对应平台的 `sha256sums-*.txt` 核验完整性后再刷入。
