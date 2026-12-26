# NovaXWRT v2026.12.26-r1

## 镜像选择

| 目标 | 文件 | 用途 |
| --- | --- | --- |
| GL-MT3600BE · sysupgrade | [novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/novaxwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin) | 兼容系统升级，关闭保留配置 |
| GL-MT3600BE · initramfs | [novaxwrt-mediatek-filogic-glinet_gl-mt3600be-initramfs-kernel.bin](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/novaxwrt-mediatek-filogic-glinet_gl-mt3600be-initramfs-kernel.bin) | 支持从内存加载 FIT 的环境临时启动 |
| x86_64 · UEFI 整盘 | [novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/novaxwrt-x86-64-generic-squashfs-combined-efi.img.gz) | 解压后写入整盘，会覆盖目标盘原数据 |
| x86_64 · QCOW2 | [novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/novaxwrt-x86-64-generic-squashfs-combined-efi.qcow2) | 使用 UEFI / OVMF 引导的虚拟机 |

**GL-MT3600BE** 仅限板型 `glinet,gl-mt3600be` 且 UBI 起点 `0x800000`、长度 `0x1d800000` 的匹配布局。请先备份并确认可恢复。有线连接，取消“保留配置”。若系统报告不兼容，请停止。原厂直刷未验证，切勿强制升级或将 initramfs 写入闪存。

首次接 LAN 网线打开 DHCP 下发的网关，在“系统 → 快速设置”设置管理密码、上网方式、无线地区和密码。首次无线接入点关闭。可以离线完成基础设置。需要 PassWall 时，联网后再检查网络并导入 HTTPS 订阅。

## 版本对应

- 发布版为 `v2026.12.26-r1`，NovaXWRT 25.12-SNAPSHOT `r0-c98177b`，Linux 6.12.118。
- 四份镜像内的 `/etc/novaxwrt_version` 记录构建标识 `6f4d61eb3821e205d16ac325ea00790318e60857`。测试标识为 `2c27f73c8c14b1a4f95ac65673541ff9898c3d74`。
- 公开 Git 标签指向整理后的源码快照。该快照收录同版测试、使用说明和合成截图，远端构建入口改由环境变量提供 SSH 别名。固件内的构建标识保留原值。此次上传沿用已验证的四份原镜像。
- [构建输入校验表](build-inputs.sha256)覆盖 93 个配置、覆盖文件、补丁、依赖锁定和装配文件。它们和构建版本逐字节相同，执行位已核对。构建机连接脚本、文档、测试和截图不在这份表内。在源码根目录执行 `sha256sum -c docs/build-inputs.sha256` 可核验内容。复现实验见[测试说明](../tests/README.md)。

## 固件 SHA-256

| 目标 | 字节 | SHA-256 |
| --- | ---: | --- |
| GL-MT3600BE · sysupgrade | 50647317 | `6f71404f27d3efcaa4720699563c4000c52fa121214a97bea82dfc6a6c350279` |
| GL-MT3600BE · initramfs | 40440224 | `8838aaa8ea426b9c3f0d7a73b0441a655cb1870698118395ed38102688f63c52` |
| x86_64 · UEFI 整盘 | 72894660 | `de436a958d39f6871bf8c3d0d464d320f3ade0a88e0d4e5edc496678adc212f2` |
| x86_64 · QCOW2 | 73007104 | `0a18d887f417affbde5afe0352e50fe86def4c699fc64291a547e0f8b17d7c4a` |

[全部附件校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/sha256sums.txt) · [MT3600BE 校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/sha256sums-mt3600be.txt) · [x86_64 校验表](https://github.com/HenryHu888/NovaXWRT/releases/download/v2026.12.26-r1/sha256sums-x86_64.txt)

## 验证与边界

两份 MT 固件核对了板型、设备树、五个 FIT 载荷、根文件和 366 个软件包。x86_64 核对了 GPT、EFI 引导、384 个软件包及两种磁盘格式的逻辑内容。三个根中的订阅入口共通过 108 项输入测试，浏览器覆盖 24 组视口和明暗组合、120 组文字与开关布局。

x86_64 QCOW2 在隔离的 QEMU TCG 中运行，客户端、上游和订阅均为合成数据。五组测试合计 104 个阶段、384 个步骤，测试程序退出码均为 0。四客户端场景覆盖单独直连、指定节点、全局默认、独立手工规则、TCP/UDP、IPv6 名单、故障恢复、重启持久性和撤销继承。

| 场景 | 重启方式 | 通过阶段 |
| --- | --- | ---: |
| 无效内容、代理断连、DoH 故障及恢复，四客户端 | 正常关机后同盘启动 | 27 |
| 首次导入成功 | 正常关机后同盘启动 | 16 |
| 冷缓存下 DoH 503 及同源恢复 | 正常关机后同盘启动 | 17 |
| 预热双域缓存后 DoH 503 及恢复，四客户端 | 软重启 | 27 |
| 代理连接失败及恢复 | 软重启 | 17 |

本版尚未实测实体路由器的写入和启动、Wi-Fi 关联、MLO、WISP、温控、CPU 降幅、硬件转发命中和吞吐。实体 x86_64 主板、网卡、断电恢复、真实订阅及公网链路也未测试。

首次读取超时时，LuCI 控制台可能记录一次超时，页面可重试。通过普通入口进入订阅后刷新可能回到基础设置，再点“设置订阅”即可查看已有任务，无需重新导入。
