# GL-MT3600BE 受管 DNS 分流

适用于本分支新安装的默认配置。已发布的 `94b6122` 仍会把两个 ChinaDNS-NG 分支送到同一条 MosDNS 序列。旧配置中的两个 `5335` 地址会覆盖新默认值。升级前先备份，核对[设备与分区要求](validation.md)，取消保留配置。不要直接恢复旧的 PassWall、DHCP、MosDNS 和防火墙配置。

## 解析路径

LAN 客户端与路由器自身都使用 dnsmasq 的 53 端口。它处理本机和局域网名称，关闭上游响应缓存。PassWall 运行时只转给 ChinaDNS-NG，默认监听 15353。

| 场景 | MosDNS 本机入口 | 默认上游 |
| --- | --- | --- |
| 未启用代理 | 5335 | 直连国内 DoH |
| 命中国内直连名单 | 5336 | 直连国内 DoH |
| 国外或未分类域名 | 5337 | SOCKS5 127.0.0.1 端口 1070 到境外 DoH |
| 代理配置仍启用，ChinaDNS-NG 暂停 | 5335 | 先匹配境外名单，再匹配国内名单，其他用代理 |

国内 DoH 为 `223.5.5.5`、`1.12.12.12`，境外 DoH 为 `1.1.1.1`、`8.8.8.8`。同一分支内可并发请求两个验证证书的 HTTPS 上游。普通查询只选一个分支。国外未缓存的查询在 SOCKS 不可用时失败。已有的同策略缓存仍可能应答，排障时应使用新名称或等待缓存失效。

“IPv6 与 DNS”中的静态记录、地址族限制和显式转发先于普通分流。节点引导只匹配节点地址字段的完整主机名，限 A 和策略允许的 AAAA。子域、SNI 和订阅地址不会因此获得直连权限。默认屏蔽非白名单 AAAA、SVCB 和 HTTPS 记录，强制 IPv6 时还要屏蔽 A 及可能携带 IPv4 地址提示的 SVCB 和 HTTPS 记录。

两个分支分开缓存、合并并发请求和预取，不恢复旧缓存文件。开启代理时平分配置的缓存容量。名单更新时先核验摘要，再替换运行副本并重建解析器。损坏或缺失时先尝试上次有效副本，再尝试只读固件内的名单。摘要用于发现损坏和不完整替换。请通过 PassWall 维护功能更新名单。

## 干净升级后的只读核对

在路由器上先核对版本。源版本以 `/etc/novaxwrt_version` 为准，底层 SDK 版本号可以和旧版相同。

```sh
cat /etc/novaxwrt_version
cat /var/run/v6dns-policy.state
uci get dhcp.@dnsmasq[0].noresolv
dig @127.0.0.1 www.aliyun.com A
```

启用代理后，再核对两个本机地址、未知域名分组和实际加载的名单。预期值依次包含 `127.0.0.1#5336`、`tcp://127.0.0.1#5337` 和 `default-tag novax`。

```sh
grep -E '^(china-dns|trust-dns|default-tag|chnlist-file|gfwlist-file) ' /tmp/etc/passwall/acl/default/chinadns_ng.conf
grep -E 'tag: (domestic_cache|proxy_cache|china_sequence|trust_sequence)|socks5:|listen: ' /var/etc/mosdns-v6dns.yaml
nft list chain inet fw4 output_wan | grep -E 'DNS-53|DoT-853'
nft list chain inet fw4 forward_lan | grep 'DoT-853'
```

分别在路由器和 LAN 上运行以下查询。路由器使用 `127.0.0.1`，LAN 端把 `dns` 改为实际网关地址。保留超时、错误码和全部尝试。每次 HTTPS 请求使用当前设备的系统解析器。

```sh
dns=127.0.0.1
for host in aliyun.com www.aliyun.com console.aliyun.com mirrors.aliyun.com \
    www.taobao.com www.tmall.com www.jd.com www.baidu.com www.qq.com \
    www.bilibili.com www.douyin.com www.google.com www.youtube.com \
    github.com www.cloudflare.com www.wikipedia.org www.reddit.com
do
    echo "$host"
    dig +tries=1 +time=6 +noall +comments +answer +stats @"$dns" "$host" A
done
for host in www.aliyun.com console.aliyun.com
do
    curl -4 -sS -o /dev/null --max-time 10 \
        -w 'HTTP=%{http_code} IP=%{remote_ip} DNS=%{time_namelookup} CONNECT=%{time_connect} TLS=%{time_appconnect} TTFB=%{time_starttransfer} TOTAL=%{time_total}\n' \
        "https://$host/"
    echo "$host curl_rc=$?"
done
```

curl 的计时单位是秒。TCP 增量等于 CONNECT 减 DNS，TLS 增量等于 TLS 减 CONNECT。使用当地、同时段的国内 DoH 作为对照，CDN 没有固定的验收 IP。LAN 外部 53 已重定向，直接指定公共 53 不能取得独立对照。

在实际 WAN 设备上观察 53、853 和两个境外 DoH 地址的直连，PPPoE 的常见设备名是 `pppoe-wan`。IPv6 使用另一设备时也要覆盖它。结合受控上游日志和连接跟踪，分别在开机、正常运行、代理中断和 WAN 重新上线时复核。53 或 853 计数为零只能说明对应端口的观测结果。浏览器、应用内 DoH 和 VPN 另测。
