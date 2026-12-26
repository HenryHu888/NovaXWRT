# NovaXWRT 25.12

面向 GL.iNet GL-MT3600BE 和 x86_64 的双平台固件。GL-MT3600BE 使用联发科闭源 Wi-Fi 7 SDK，支持 HNAT、WARP 和风扇控制。两平台共用 Vantage、LuCI 快速设置、终端管理、PassWall 1、MosDNS 和 IPv6 名单。

[下载固件](https://github.com/HenryHu888/NovaXWRT/releases/latest) · [安装与验证](docs/validation.md) · [终端和无线](docs/novax-devices.md) · [主题](docs/vantage.md) · [回归方法](tests/README.md)

**请先确认平台和分区。** GL-MT3600BE 的 `sysupgrade.bin` 仅用于板型、分区与升级通道匹配的现有系统，备份后取消保留配置。`initramfs-kernel.bin` 只用于临时内存启动。原厂直刷未验证。x86_64 提供 UEFI 整盘 `.img.gz` 和独立 `.qcow2`，写盘会清除目标盘原有数据。

![NovaXWRT 概览，使用离线模拟数据](evidence/release/home-desktop.png)

## 首次设置

1. 用网线连接 LAN，在浏览器打开 DHCP 分配的网关地址。进入「系统 → 快速设置」。
2. 设置管理密码，选择 DHCP、PPPoE 或静态地址。MT3600BE 可使用加密无线中继，x86_64 可作为旁路由。旁路由模式会关闭本机 LAN DHCP 和 RA。
3. MT3600BE 的出厂 AP 关闭。请选择设备实际使用地区并设置无线密码。通常选分频模式，2.4 GHz 和 5 GHz 分别命名，支持 WPA2/WPA3。旧设备兼容项可额外启用 2.4 GHz WPA2，与主无线共用密码和局域网。支持多链路的设备可选 Wi-Fi 7 MLO，此时需要 WPA3、PMF 和兼容终端。频宽受地区、信道和终端能力限制。
4. 保存并应用，按提示重新连接。基础设置可以离线完成。没有订阅时，代理保持关闭，解析走直连。
5. 需要代理时，再到快速设置中选「设置订阅」。手动检查上行与 DNS，通过后可输入 HTTPS 订阅。导入后会验证节点、TProxy、SOCKS 和分流解析。失败可重新检查或稍后处理。已启用的代理由 PassWall 管理。

默认保留 LAN 到 WAN 的 IPv4 转发。IPv6 允许必要的 ICMPv6，其他出站流量按静态及动态名单放行。可在「网络 → IPv6 与 DNS」管理解析、白名单和 DNS 转发。默认关闭双重流卸载，不提供 FullCone。

## 管理界面

[桌面向导](evidence/release/setup-desktop.png) · [手机向导](evidence/release/setup-phone.png) · [终端设备](evidence/release/devices-desktop.png) · [MLO 与分流](evidence/release/links-phone.png) · [DNS](evidence/release/dns-phone.png) · [风扇](evidence/release/fan-phone.png)

图中数据均为离线模拟值。CPU 使用率按相邻采样计算，频率、平均负载和硬件绑定数分列显示。终端页根据邻居表、租约和无线关联汇总设备，保留地址与链路来源。逐台分流适用于身份已确认的主 LAN 设备的 IPv4 新连接。IPv6 名单和系统 DNS 保持独立。

## 构建

以 [ImmortalWrt MT798x rebase](https://github.com/chasey-dev/immortalwrt-mt798x-rebase) 为基础，版本见 [sources.lock](scripts/sources.lock)。[远端构建脚本](scripts/build-remote.sh) 使用 Git HEAD 归档。请在 Git 仓库中执行，并为专用构建机配置已校验主机密钥的 SSH 别名。远端需要 Podman 和预先准备的 `localhost/openwrt-builder:ubuntu2404` 构建镜像，以及对应的工具链依赖。

```sh
export NOVAXWRT_BUILD_HOST=your-build-host
./scripts/build-remote.sh mt3600be
./scripts/build-remote.sh x86_64
```

每次为每个平台创建独立目录，记录配置、清单和 SHA-256。`/etc/novaxwrt_version` 记录构建时的源版本，系统版本另行标识底层发行版。已发布镜像与本仓库的对应关系见[版本说明](docs/validation.md)。

## 目录

| 目录 | 用途 |
| --- | --- |
| `configs/` | 平台构建配置 |
| `files-common/`、`files-mt3600be/`、`files-x86_64/` | 共用及平台专属文件 |
| `packages/` | 首启、风扇、IPv6 和 DNS 的 LuCI 页面与后台 |
| `luci/` | 首页与 LuCI 资源 |
| `patches/`、`scripts/` | SDK、网络服务、LuCI 和构建工具的补丁与装配流程 |
| `tests/`、`evidence/` | 隔离测试、预览与脱敏证据 |
