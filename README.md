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

需要核对转发状态时可运行 `novax-forwarding`。MT 上另可按需运行 `novax-forwarding --ppe`，一次统计两个 PPE 的当前表项状态。绑定数不代表实际命中次数。请参考[只读核对方法与限制](docs/forwarding.md)。

## 管理界面

[桌面向导](evidence/release/setup-desktop.png) · [手机向导](evidence/release/setup-phone.png) · [终端设备](evidence/release/devices-desktop.png) · [MLO 与分流](evidence/release/links-phone.png) · [DNS](evidence/release/dns-phone.png) · [风扇](evidence/release/fan-phone.png)

图中数据均为离线模拟值。CPU 使用率按相邻采样计算，频率、平均负载和硬件绑定数分列显示。终端页根据邻居表、租约和无线关联汇总设备，保留地址与链路来源。逐台分流适用于身份已确认的主 LAN 设备的 IPv4 新连接。IPv6 名单和系统 DNS 保持独立。

## 代理与解析

此源码树固定 PassWall 26.12.26 和 sing-box 1.14.11，沿用 ImmortalWrt 25.12 的工具链与联发科 Wi-Fi 7 SDK。构建脚本会在索引 feeds 前装入两份上游软件包。版本与仓库见 [sources.lock](scripts/sources.lock)。

首次设置无需订阅。导入订阅后，默认自动组定期测量节点的 HTTPS 响应时间，切换容差 15 毫秒，已建立的连接保持原路径。自动组无需根据应用数据再次分流。手动分流规则仍保留协议识别。需要恢复默认组的协议识别时，可把 `passwall.novax_auto.novax_fastpath` 设为 `0` 后应用。

全新安装时，受管 DNS 先用国内直连 DoH。开启默认代理后，ChinaDNS-NG 将国内名单送到本机 MosDNS 的 `5336`，国外和未分类域名送到 `5337`。后者只通过本机 SOCKS5 访问境外 DoH。两个分支各自缓存和合并请求。上游故障时不切换分支，也不回退到明文。用户指定的转发和节点地址的精确引导仍按各自规则处理。

WAN 上线时按需同步解析器。浏览器和应用自带的加密 DNS、终端 VPN 需单独管理。向导导入订阅时请保持本地 DNS 管理开启。详见[分流路径和刷机后核对方法](docs/dns-split.md)。

### 订阅与规则维护

全新设置时，PassWall 关闭，四份基础列表和两份 V2Fly DAT 已随固件安装。启用 PassWall 后，由它自己的计划任务按路由器本地时间运行。向导首次导入的订阅每天 04:00 更新，基础规则和 Geo 数据每周一 05:20 更新。只用手动节点时也可以更新规则。关闭 PassWall 后不运行这两类任务。错过执行时间或下载失败时沿用原数据，等下个周期或手动更新。

在 PassWall 的节点订阅中编辑对应订阅，在规则管理中编辑全局规则。两处分别调整自动更新模式和时间，选「关闭」后保存并应用即可停用。定时维护使用 HTTPS，Geo 数据源需同时提供 `.sha256sum`。自动任务拒绝条目数或 DAT 体积较现有值减少超过四分之一的替换。更换为精简数据源请先核对内容，再手动更新。避免同时开启 MosDNS 的 Geo 更新。

需要按类别分流时，自行在 PassWall 建立 sing-box 分流节点，给分流规则填写 `geoip:<标签>` 或 `geosite:<标签>`，自行选择顺序、出口和默认节点，再选择该分流节点。先用「Geo 查看」确认本地标签。geoview 仅按需转换本地规则集，默认自动组不加载分类规则。普通直连、屏蔽、端口排除、设备策略和 IPv6 名单仍可能先于分流节点生效。要撤销，可取消该条规则的关联或切回「自动选择」。普通手工列表的 Geo 解析是单独的可选开关。

[隔离测试](tests/bench-flow.py) 复用测试专用的 [模拟服务](tests/isolated-isp.go)。对照时必须给两份原盘使用同一个测试程序和模拟服务。结果为虚拟机内的端到端耗时，不能用于推算路由器的实际带宽。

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
