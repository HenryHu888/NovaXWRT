# <img src="luci/brand/logo.svg" width="36" alt=""> XWRT

基于 ImmortalWrt 25.12 的路由器固件，支持 **GL.iNet GL-MT3600BE** 和 **x86_64 UEFI**。

[下载固件](https://github.com/HenryHu888/XWRT/releases) · [安装与配置](GUIDE.md#安装与首次连接) · [构建与验收](GUIDE.md#构建与验收) · [实机记录](GUIDE.md#r5-实测) · [性能对照](PERFORMANCE.md) · [源码补丁](patches)

XWRT 以终端设备为单位管理网络访问策略。DNS 解析、代理分流、防火墙和硬件转发分别维护自己的状态。设备权限变更后，这些状态必须同步更新，否则已建立的连接仍可能沿用旧策略。

为此，XWRT 修改了 dnsmasq、MosDNS、PassWall、sing-box 和联发科 HNAT 驱动，使设备策略从域名解析到连接撤销保持一致。

## 特性清单

- **多协议统一分流**　IPv4、原生 IPv6 和 FakeIP 流量遵循同一套[设备出口策略](patches/16-passwall-routing.patch)。
- **设备级 IPv6 授权**　在同一局域网内，为单台设备启用公网 IPv6 并指定入站端口，无需划分 VLAN。
- **DNS 与防火墙联动**　同组设备可[共享解析缓存](patches/mosdns/242-route-cache.patch)。防火墙默认按设备 MAC 和白名单域名解析出的 IPv6 地址放行。
- **[上游 DNS 策略](GUIDE.md#上游-dns-策略)**　全新刷机和恢复出厂默认选用 K。分流生效后，符合条件的国内普通 A 查询优先使用 WAN 的 IPv4 DNS，IPv4 不可用时才使用 WAN6 的 IPv6 DNS。支持单栈。运营商能看到这些域名。异常时回退国内 DoH，也可选择全加密的 A 或 I。
- **同步清理软硬件转发状态**　撤销公网 IPv6 权限时，清理 Linux 连接跟踪记录和联发科 PPE 硬件转发表中的对应条目。
- **Wi-Fi 7 MLO 设备管理**　MT3600BE 将同一终端的多条无线链路[合并为一台设备](packages/luci-app-novax-devices)，统一管理策略，按链路显示信号强度和收发量。

## 核心技术实现

### 1. 公网 IPv6 的设备级授权与撤销

在同一个局域网内，组播路由通告会将公网前缀发布给整个网段。按 IPv6 地址配置访问规则时，运营商更换前缀或终端启用临时地址，都可能导致原有规则失效。

[XWRT 的 IPv6 控制服务](packages/xwrt-ipv6/root/usr/sbin/xwrt-ipv6) 按 MAC 地址识别终端，结合运营商下发的前缀和邻居表维护设备与公网地址的对应关系。路由器先更新防火墙规则，再通过单播路由通告（RA）向获授权的终端发布公网前缀和默认路由。其他终端保留 IPv4 和本地 IPv6 通信能力。

```mermaid
flowchart TD
    dev["终端设备"] -->|按 MAC 识别| auth["XWRT 核对授权和公网前缀"]
    auth --> ra["定向路由通告（RA）<br/>下发公网前缀和默认路由"]
    auth --> fw["动态防火墙<br/>限制访问目标和入站端口"]
    ra --> access["授权设备使用原生 IPv6"]
    fw --> access
```

入站与出站分别控制。例如，外网通过已开放的端口访问 NAS 时，响应流量直连返回。NAS 主动连接默认受目标白名单限制。需要访问直接获得的 IPv6 地址时，可只为这台设备开启[允许访问白名单外的公网 IPv6](GUIDE.md#原生-ipv6-与局部-fakeip)。默认继续按设备策略分流。也可以只为这台设备开启「IPv6 原生直连」，让获准的公网 IPv6 流量直连，对端可见真实 IPv6。IPv4 保留原策略。[设备代理模式](GUIDE.md) 支持跟随全局、全量代理和按规则分流。

**撤销授权同时影响新连接和已建立的连接。** 即使终端暂时保留旧地址，路由器也会依次执行以下操作。

1. 更新 [nftables 规则](packages/xwrt-ipv6/root/usr/share/xwrt-ipv6/policy.nft)，撤销该设备的公网转发和入站权限，并发送有效期为零的 RA。
2. 通过 [Linux conntrack](packages/xwrt-ipv6/src/xwrt6ctl.c) 删除与该设备公网 IPv6 地址相关的连接跟踪记录。
3. 在 MT3600BE 上，通知联发科硬件转发引擎（PPE）清除对应表项，防止硬件继续按旧规则转发。

### 2. 通过局部 FakeIP 访问纯 IPv6 服务

仅支持 IPv4 的终端可以通过 XWRT 访问白名单内的纯 IPv6 服务。终端继续使用 IPv4，路由器或所选代理出口负责连接真实的 IPv6 目标。

1. **识别查询来源。** [dnsmasq](patches/dnsmasq/240-client-identity.patch) 将本机识别的终端 MAC 传给 MosDNS。MosDNS 在查询上游前移除该标识。
2. **建立地址映射。** [MosDNS](patches/mosdns/245-ipv6-policy.patch) 确认目标只有 IPv6 地址后，从 `198.18.0.0/16` 分配临时 IPv4 地址，并记录对应的真实 IPv6 地址。
3. **同步授权与分流。** MosDNS 核对 [PassWall 分流分类](patches/mosdns/246-passwall-fake.patch)，写入设备与临时地址的放行规则，再向终端返回 DNS 应答。
4. **还原目标地址。** [sing-box](patches/sing-box/100-local-fakeip.patch) 在选路前将临时地址还原为原始 AAAA 记录中的 IPv6 地址，按该设备的出口策略转发 TCP 和 UDP 流量。

**访问授权与地址复用采用不同的有效期。** 这样既能及时收回访问权限，也能避免旧的分流标记影响新连接。

| 环节 | 处理方式 |
| --- | --- |
| 授权有效期 | 取域名别名链（CNAME）与最终 IPv6 记录（AAAA）中最短的 TTL。例如，别名剩余 15 秒、地址记录剩余 300 秒，本次授权最多持续 15 秒。 |
| 重复查询 | 分别检查内核授权和分流标记的剩余有效期。缺失或即将失效的条目按需更新，DNS 应答的 TTL 不超过有效授权时长。 |
| 映射回收 | 授权到期后删除映射。考虑到旧分流标记可能保留 48 小时，地址保留期取 DNS TTL 与 48 小时中的较长值，再增加 4 秒余量。 |
| 服务重启 | MosDNS 重启后继续读取地址保留记录，避免将临时地址过早分配给其他目标。保留记录仅在本次系统启动期间有效。 |

### 3. 联发科 HNAT 驱动的 IPv6 表项清理

MT3600BE 通过 HNAT 驱动按 IPv6 地址清理 PPE 转发表项。驱动接收的命令由操作编号、空格和目标地址组成。以下示例采用完整的 IPv6 地址表示形式。

```text
10 2001:0db8:0000:0000:0000:0000:0000:0001
```

完整地址占 39 字节，整条命令占 **42 字节**，超过了驱动原有的 **32 字节** 缓冲区。XWRT 在 [`hnat_debugfs.c`](patches/29-mt-hnat-ipv6.patch) 中将缓冲区扩展至 **64 字节**，使驱动能够完整接收清理命令。

```diff
- char buf[32];
+ char buf[64];
```

## 实机验证

在 [r5 的 MT3600BE 实机测试](GUIDE.md#r5-实测)中，Mac 经 Wi-Fi 分别通过 FakeIP 和原生 IPv6 访问同一纯 IPv6 站点。两次 HTTPS 请求均返回 200，响应正文一致。撤销公网 IPv6 权限后，原有连接跟踪记录被清除，新建原生 IPv6 连接被阻断。

## 许可

XWRT 可独立授权的原创代码、文档和测试工具采用 [MIT + NO CLAUDE（MITNC-1.0）](LICENSES/MITNC-1.0.txt)，不向 Anthropic 及协议第 2 条列明的其他主体授权。

LuCI 包和 xwrt-ipv6 使用 [GPL-2.0-only](LICENSES/GPL-2.0-only.txt)，Vantage 和 MosDNS 沿用各自的 [GPLv3](LICENSES/GPL-3.0-or-later.txt) 声明。GPL 组件及其补丁、构建和安装所需的脚本、第三方组件和素材均保留原许可，不附加 No Claude 条款。
