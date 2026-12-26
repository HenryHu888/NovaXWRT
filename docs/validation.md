# NovaXWRT v2026.12.27-r2

[正式发布](https://github.com/HenryHu888/NovaXWRT/releases/tag/v2026.12.27-r2) · [源码](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/NovaXWRT-v2026.12.27-r2-source.tar.gz) · [验证资料](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/NovaXWRT-v2026.12.27-r2-verification.tar.gz) · [附件总表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/sha256sums.txt) · [MT 校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/sha256sums-mt3600be.txt) · [x86 校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/sha256sums-x86_64.txt)

NovaXWRT 25.12-SNAPSHOT `r0-c98177b`，Linux 6.12.118。公开标签和固件内的 `/etc/novaxwrt_version` 对应同一提交 [`29396a544367cda8ff359201a05d2954d6e0dadb`](https://github.com/HenryHu888/NovaXWRT/commit/29396a544367cda8ff359201a05d2954d6e0dadb)。源码包原样保留该快照，其中 `docs/validation.md` 记录上一个公开版本。本版安装和校验信息见本页。上一版与本版的 SDK 显示版本和 MT 升级文件大小相同，刷机前请核对 SHA-256，刷机后核对源版本。

## 镜像选择

| 目标 | 文件 | 用途 |
| --- | --- | --- |
| GL-MT3600BE · sysupgrade | [novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin) | 兼容系统升级，关闭保留配置 |
| GL-MT3600BE · initramfs | [novaxwrt-mediatek-filogic-glinet_gl-mt3600be-initramfs-kernel.bin](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/novaxwrt-mediatek-filogic-glinet_gl-mt3600be-initramfs-kernel.bin) | 支持从内存加载 FIT 的环境临时启动 |
| x86_64 · UEFI 整盘 | [novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz) | 解压后写入整盘，会覆盖目标盘原数据 |
| x86_64 · QCOW2 | [novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2) | 使用 UEFI / OVMF 引导的虚拟机 |

**GL-MT3600BE** 仅限板型 `glinet,gl-mt3600be` 且 UBI 起点 `0x800000`、长度 `0x1d800000` 的匹配布局。请先备份并确认可恢复。有线连接，取消“保留配置”，避免恢复旧的 DNS 端口和代理规则。若系统报告不兼容，请停止。原厂直刷未验证，切勿强制升级或将 initramfs 写入闪存。

## 首次使用

连接 LAN 网线，打开 DHCP 下发的网关，进入「系统 → 快速设置」。管理密码和上网方式可离线设置。GL-MT3600BE 默认关闭无线接入点，按实际使用地区设置无线和密码。无订阅时可直接联网。需要代理时，等 WAN 连通后保留本地 DNS 管理开启，再导入 HTTPS 订阅。

## 相对 [v2026.12.27-r1](https://github.com/HenryHu888/NovaXWRT/releases/tag/v2026.12.27-r1) 的变更

- 修复国内域名被送往境外 DoH 的问题。默认代理开启时，ChinaDNS-NG 将国内名单送往本机 MosDNS 5336，直连国内 DoH。国外及未分类域名走 5337，经本机 SOCKS5 1070 访问境外 DoH。无订阅时保留直连加密解析。
- 解析分支在查缓存之前确定。两条路径的缓存、同名并发合并和预取分开。保留节点域名精确引导和用户指定的转发规则。名单更新时核对摘要，损坏时优先使用已验证副本。
- 启用代理后，代理中断期间未缓存的国外查询安全失败。LAN 和路由器的 TCP、UDP 853 同步受默认策略限制。强制 IPv6 的域名同时限制 A、HTTPS 和 SVCB 记录。
- [分流路径与刷机后核对](https://github.com/HenryHu888/NovaXWRT/blob/5e545d1452e14de1f6e20427f6a461bab32fc5e1/docs/dns-split.md) · [回归方法](https://github.com/HenryHu888/NovaXWRT/blob/5e545d1452e14de1f6e20427f6a461bab32fc5e1/tests/README.md)

## 验证结果

使用上版公开镜像 `94b6122` 对照，在 Orb 的 ARM64 环境运行从 MT 镜像提取的解析器。两版各运行 8 轮。上版把 11 个国内域名发往模拟境外 DNS，修复后 11 个国内、6 个国外和 1 个未分类域名均命中预期路径。缓存隔离、后台预取、CNAME、证书错误、节点引导、代理中断和恢复、名单损坏、订阅与 Geo 更新检查通过。

| 模拟负载 | 上一版 | 修复版 |
| --- | ---: | ---: |
| 国内冷缓存 P50 / P95 / P99 毫秒 | 1.030 / 9.022 / 13.020 | 0.721 / 6.112 / 10.923 |
| 代理冷缓存 P50 / P95 / P99 毫秒 | 1.060 / 7.636 / 11.564 | 1.229 / 8.398 / 12.819 |
| 混合并发 QPS | 2,155 | 2,300 |
| MosDNS 每轮结束的常驻内存中位数 MiB | 26.7 | 41.8 |

每版常规负载共 14,336 次 DNS 和 384 次 HTTPS 请求，无传输失败。故障注入和断网样本另外统计。两版解析路径存在差异，宿主负载也有变化。部分延迟上升，内存开销增加，不能据此推算实际公网提速。

在同版 x86_64 固件上用隔离的 QEMU 网络验证 LAN 和路由器自身。IPv4、IPv6、DNS 重定向、853 管控、代理停启、设备分流、重启和计划任务通过。受测时间窗内，模拟 WAN 未观察到未经授权的 53、853 请求或直接访问两个境外 DoH 地址的流量。修复版四轮 WAN 重连期间 60 次探测中，39 次成功、17 次超时或无可用服务器、4 次传输错误。稳定后另测 20 次均成功。

尚未在 GL-MT3600BE 真机上验证启动、物理 WAN 全时段出口、当地 CDN 调度、无线、HNAT 命中、真实订阅与长期稳定性。浏览器或应用内置 DoH 和 VPN 需单独核对。完整采样和故障窗口见[验证资料](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/NovaXWRT-v2026.12.27-r2-verification.tar.gz)中的 `measurements.md`。

## 如何复核

下载目标平台的两个镜像、软件包清单和对应校验表。在同一目录运行 `shasum -a 256 -c sha256sums-mt3600be.txt` 或 `shasum -a 256 -c sha256sums-x86_64.txt`。Linux 可用 `sha256sum -c`。只下载一份镜像时，核对下表对应行。

| 目标 | 字节数 | SHA-256 |
| --- | ---: | --- |
| GL-MT3600BE · sysupgrade | 56566037 | `9460d4322d15dc280a3fb35d18c3055827d3af4e2bdda1a408fa8348eea75906` |
| GL-MT3600BE · initramfs | 44166172 | `bec31beb0e8d6be889ad4ce5790fac39174d70d95906fc7fe32d791baa4e6896` |
| x86_64 · UEFI 整盘 | 79762137 | `e75a0887f3b2f68f07e02caa50cba8eecf8dcc3a1f545a45a567c2025f7ad382` |
| x86_64 · QCOW2 | 79888384 | `0a43fa9b2fc99000d2b81796277549d89b0f05be3c501188a22c1039deb19848` |

在源码包根目录运行 `shasum -a 256 -c docs/build-inputs.sha256` 可复核 108 个构建输入。[差分补丁](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/NovaXWRT-v2026.12.27-r1-to-v2026.12.27-r2.patch)从上一公开标签生成，验证应用后的 Git 源码树与本次构建一致。[Vantage 包](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r2/Vantage-1f51ddf-packages.tar.gz)保留装配前的通用主题 `1f51ddf`，最终固件另含仓库中的补丁。验证资料附带构建后补充的测试脚本，源码归档和发布标签均对应固件内的提交。
