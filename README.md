# <img src="luci/brand/logo.svg" width="36" alt=""> XWRT

基于 ImmortalWrt 25.12 的路由器固件，支持 **GL.iNet GL-MT3600BE** 和 **x86_64 UEFI**。

[下载固件](https://github.com/HenryHu888/XWRT/releases) · [安装与配置](GUIDE.md#安装与首次连接) · [构建与验收](GUIDE.md#构建与验收) · [实测结果](GUIDE.md#r5-实测) · [源码补丁](patches)

## 特性清单

- **按设备开公网 IPv6**　同一局域网内，只给选中的设备[单独发送公网前缀和默认路由](packages/xwrt-ipv6)，不用划 VLAN。
- **IPv4 设备访问纯 IPv6 服务**　对白名单内的服务按需分配[临时 IPv4 地址](patches/sing-box/100-local-fakeip.patch)（FakeIP），TCP 和 UDP 都能转。
- **按设备统一分流**　IPv4、原生 IPv6 和 FakeIP 共用[同一套分流规则](patches/16-passwall-routing.patch)。从外网连回 NAS 时，NAS 的回复走直连。
- **共享 DNS 缓存，逐台放行**　只给查询域名的设备放行[最终的 IPv6 地址](patches/mosdns/245-ipv6-policy.patch)，别名和地址记录中哪条先过期，就按哪条算。
- **撤销 IPv6 权限，旧连接一起断**　路由器清理系统连接记录，MT3600BE 还会同步清掉[硬件加速表](patches/29-mt-hnat-ipv6.patch)里的对应记录。
- **代理重启时防止误走直连**　[独立防火墙规则](files-common/etc/init.d/xwrt-passwall-guard)在重启期间持续生效。[订阅更新](patches/17-passwall-updates.patch)后固定节点失效，只拦下依赖它的流量。
- **Wi-Fi 7 双频链路分开看**　MT3600BE 将同一设备的 [MLO 链路](packages/luci-app-novax-devices)合并为一项，分频段显示信号和收发量。
- **在虚拟机里模拟运营商**　反复测试[断线重拨](tests/wan-pppoe-guest.sh)，在[直连和代理两端数包](tests/novax-devices-guest.sh)，确认流量实际走了哪条路。

## 许可

XWRT 可独立授权的原创代码、文档和测试工具采用 [MIT + NO CLAUDE（MITNC-1.0）](LICENSES/MITNC-1.0.txt)，不向 Anthropic 及协议第 2 条列明的其他主体授权。

LuCI 包和 xwrt-ipv6 使用 [GPL-2.0-only](LICENSES/GPL-2.0-only.txt)，Vantage 和 MosDNS 沿用各自的 [GPLv3](LICENSES/GPL-3.0-or-later.txt) 声明。GPL 组件及其补丁、构建和安装所需的脚本、第三方组件和素材均保留原许可，不附加 No Claude 条款。
