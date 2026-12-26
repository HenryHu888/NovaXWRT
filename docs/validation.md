# NovaXWRT v2026.12.27-r1

[正式发布](https://github.com/HenryHu888/NovaXWRT/releases/tag/v2026.12.27-r1) · [源码](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/NovaXWRT-v2026.12.27-r1-source.tar.gz) · [验证资料](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/NovaXWRT-v2026.12.27-r1-verification.tar.gz) · [附件总表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/sha256sums.txt) · [MT 校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/sha256sums-mt3600be.txt) · [x86 校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/sha256sums-x86_64.txt)

NovaXWRT 25.12-SNAPSHOT `r0-c98177b`，Linux 6.12.118。公开标签和固件内的 `/etc/novaxwrt_version` 对应同一提交 [`94b6122d83ed77d0b6a7b12879bbcf3f16e24fbb`](https://github.com/HenryHu888/NovaXWRT/commit/94b6122d83ed77d0b6a7b12879bbcf3f16e24fbb)。源码包原样保留该快照，其中 `docs/validation.md` 记录上一个公开版本。本版安装和校验信息见本页。

## 镜像选择

| 目标 | 文件 | 用途 |
| --- | --- | --- |
| GL-MT3600BE · sysupgrade | [novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin) | 兼容系统升级，关闭保留配置 |
| GL-MT3600BE · initramfs | [novaxwrt-mediatek-filogic-glinet_gl-mt3600be-initramfs-kernel.bin](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/novaxwrt-mediatek-filogic-glinet_gl-mt3600be-initramfs-kernel.bin) | 支持从内存加载 FIT 的环境临时启动 |
| x86_64 · UEFI 整盘 | [novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz) | 解压后写入整盘，会覆盖目标盘原数据 |
| x86_64 · QCOW2 | [novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.27-r1/novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2) | 使用 UEFI / OVMF 引导的虚拟机 |

**GL-MT3600BE** 仅限板型 `glinet,gl-mt3600be` 且 UBI 起点 `0x800000`、长度 `0x1d800000` 的匹配布局。请先备份并确认可恢复。有线连接，取消“保留配置”。若系统报告不兼容，请停止。原厂直刷未验证，切勿强制升级或将 initramfs 写入闪存。

## 首次使用

连接 LAN 网线，打开 DHCP 下发的网关，进入「系统 → 快速设置」。管理密码和上网方式可离线设置。GL-MT3600BE 默认关闭无线接入点，按实际使用地区设置无线和密码。无订阅时可直接联网。需要代理时，等 WAN 连通后保留本地 DNS 管理开启，再导入 HTTPS 订阅。

## 相对上一公开版的变更

- 受管 DNS 使用加密上游。启用代理并应用配置后，普通查询经本机 SOCKS 使用 DoH。代理不可用时，新查询可能失败，未配置自动明文回退。节点域名的精确引导和用户指定的转发有独立路径。终端自行使用的 DoH 和 VPN 超出这项验证的范围。
- MosDNS 合并可共享的并发查询，保留不同查询类型与 DNS 标志的缓存边界，修正重启后的剩余有效期。启用并应用 IPv6 域名名单后，允许该域返回上游提供的 AAAA。选择「强制 IPv6」还会屏蔽 A。
- PassWall 26.12.26、sing-box 1.14.11、MosDNS 5.3.4-r19 和 geoview 0.2.9。全新配置启用 PassWall 后，向导新建订阅每日 04:00 更新，四份基础规则和两份地理数据库每周一 05:20 更新，按路由器本地时间执行。保留手动停用和自定义计划，应用级出口由用户决定。
- MT 保留闭源 Wi-Fi 7 SDK，协调 HNAT 与 fw4 的启用条件，按中断控制器识别 IRQ，保留手工设置和温控限制。x86_64 保留网卡多队列和 irqbalance。单设备策略按已确认的主 LAN 源 MAC 作用于 IPv4 新连接，系统 DNS 和 IPv6 名单独立。

## 验证结果

双平台以同一提交在隔离 Linux 环境构建。MT 两份镜像核对了 FIT、设备树、根文件系统和 367 项软件包清单，并在隔离环境运行 ARM64 用户态程序。x86_64 核对 385 项软件包清单、UEFI 磁盘与 QCOW2 逻辑内容。

x86_64 在 QEMU TCG 中使用模拟上游和合成订阅。五组回归共通过 142 个阶段，核对 462 个步骤，覆盖四客户端 TCP/UDP 分流、IPv6 名单、故障回滚、同源恢复、软重启、同盘再启动和撤销策略。四个全新测试域名观察到 8 次代理 DoH 回源，普通域名直连 DoH 和外部明文 53 计数增量均为零。

以下同条件复测对照为上一开发版 `5fdc3f8` 和本版 `94b6122`。数据来自隔离模拟环境，无法据此预测公网或实机速度。

| 独立复测 | 5fdc3f8 | 94b6122 |
| --- | ---: | ---: |
| 同名并发 10,240 次查询的上游请求数 | 20,480 | 1,280 |
| 同名并发 P95 | 14.871 ms | 11.672 ms |
| 同名并发 P99 | 15.843 ms | 12.509 ms |
| 串行代理新域名 P95 | 0.376 ms | 0.379 ms |
| 串行代理新域名 P99 | 0.718 ms | 0.821 ms |
| WAN 重连早期有效应答 | 17/30 | 18/30 |
| 等待重连稳定后有效应答 | 10/10 | 10/10 |

同名并发的回源数减少 93.75%。串行新域名部分延迟上升，WAN 重连早期仍可能超时。未实测 MT 板级刷写和启动、无线、PPE 命中、实体网卡、温控、物理吞吐、真实订阅及公网链路。

## 如何复核

下载目标平台的两个镜像、软件包清单与对应校验表，在同一目录运行 `shasum -a 256 -c sha256sums-mt3600be.txt` 或 `shasum -a 256 -c sha256sums-x86_64.txt`。Linux 也可用 `sha256sum -c`。逐项下载时只比对相应文件的 SHA-256。总表覆盖全部手工上传的附件，总表自身除外。

解压验证资料包后，在其目录运行 `python3 review/verify-results.py`，可校验内部清单并从脱敏记录复算主要指标，与 `review/summary.txt` 比对。该命令离线读取记录，无需启动来宾或连接网络。验证包仅收录可公开的测试材料。

在源码包根目录运行 `shasum -a 256 -c docs/build-inputs.sha256` 可复核 108 个构建输入。差分补丁从上一公开版 `770e0ac` 生成，已验证应用后的源码树与本次发布标签一致。Vantage 包对应装配前的通用主题 `1f51ddf`，最终固件另含仓库中的装配补丁。

| 目标 | 字节数 | SHA-256 |
| --- | ---: | --- |
| GL-MT3600BE · sysupgrade | 56566037 | `aa950fa28156d7a3fb44f85d6dac4ae5428756fe2bcaa5653b13634c76342db8` |
| GL-MT3600BE · initramfs | 44167572 | `bd2cc49d8d9e086f213566e384ddd16b0ed04d6276ecf7cda5a29247018771b5` |
| x86_64 · UEFI 整盘 | 79761348 | `eeeafb316ffebfd56a5c6dd8a1f5540ba53466e8cddce2771a0be6c70fc644d2` |
| x86_64 · QCOW2 | 79888384 | `cac72ecd8996a9aaca1a4457263af6cc3b49483fb58d0e20172c75ad2d282865` |
