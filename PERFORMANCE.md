# 512 MiB 设备性能对照

## R6 到 R7 的代理与 DNS

以下是发布前的隔离测试。使用 x86_64 Linux 虚拟机、4 个虚拟 CPU 和相同的 Go 工具链，对照重编的 R6 与候选程序。虚拟机中的密码算法加速、调度和网络路径与 MT3600BE 不同。

- **AnyTLS**　减少完整数据帧交接和 UDP 包头分段读取时的同步。32 个 UDP 套接字经本地 AnyTLS 节点回显 24,000 个 1,250 字节的数据报，四轮中位数中，客户端 CPU 时间从 1,560 ms 降至 1,420 ms，P95 往返延迟从 2.75 ms 降至 2.61 ms。高并发 TCP 的收益随负载波动。没有改变协议、加密、并发上限或会话保留时间。
- **DNS**　缩小地址应答快照，共用只读 SquashFS 上的域名规则页。可写规则仍读入进程。保持原缓存容量和 TTL。每轮先做 8,192 个冷查询，再做 98,304 个 UDP 和 32,768 个 TCP 热查询，热查询没有额外上游请求。匿名驻留下降，QPS 和延迟随轮次变化，不能据此承诺提速。
- **验证范围**　[代理测试](tests/perf)覆盖分段、短读、关闭、并发和缓冲区复用，[DNS 测试](tests/mosdns)覆盖缓存共享、策略切换和只读规则。[无线延迟加载测试](tests/mt-deferred.sh)使用模拟模块和 PHY，未计入内存收益。

## R5 到 R6 的运行时内存

表中是构建前的对照测试。R5 使用发布版程序，R6 使用相同平台上按 MT3600BE 功能选项编译的候选程序。内存按 MosDNS、sing-box 和 xwrt-fake 三个进程同一时刻的 `RssAnon` 求和，不含文件映射、内核和测试客户端。该指标不能直接换算成路由器的剩余内存。

| 测量内容 | R5 | R6 候选 |
| --- | ---: | ---: |
| 512 MiB Linux x86_64 隔离组，混合负载中位数 | 56.57 MiB | 43.55 MiB |
| 同一负载，采样峰值的中位数 | 61.74 MiB | 47.88 MiB |
| 同一负载，三个进程 CPU 时间中位数 | 79.35 秒 | 78.97 秒 |
| 32,768 条完整缓存，增量堆 | 15.18 MiB | 13.43 MiB |

- 交错各跑三轮，禁止交换。每轮查询 24,576 个不同缓存键，随后 TCP 和 UDP 分别命中 393,216 和 1,179,648 次，均无额外上游请求。同时校验 192 条 AnyTLS 连接、UDP 和 128 MiB TCP 回传。六轮均未发生 OOM。CPU 时间差小于轮间波动。
- 缓存另在五个独立进程中各填满两组 16,384 个键，取增量堆中位数。只在名称逐字节一致时复用键中的域名。普通地址记录不再保存字符串指针，别名链单独保存，保留大小写、TTL 和导出恢复行为。
- 在 512 MiB ARM64 QEMU 虚拟机单独测试 zram。使用 Fedora 7.3 内核与目标固件的启动脚本，常规阶段未换页。逐步增加可压缩匿名页后，`swappiness=0` 的对照组触发 OOM，`1` 组使用约 25 MiB 交换空间并通过数据回读和释放检查。该结果仅覆盖这组压力条件。
- MT3600BE 常规用户空间按 Cortex-A53 使用 `-Os`，内核、dnsmasq 和原生转发程序保留 `-O2`，对选定程序启用 LTO 与未使用节回收。相同工具链下，裁剪扩展让未压缩的 ARM64 sing-box 文件减少约 14.33 MiB。文件体积与运行时内存分开计量。
- [服务测试](tests/mt-services.sh)覆盖关闭无线、单独 AP、单独 STA、混合模式、磁盘热插拔事件、定时巡检、异常退出恢复和停服清理。测试用隔离的文件系统和模拟设备事件，未测物理射频和存储硬件。

## R2 到 R5 的优化记录

以下以 [v2026.12.29-r2](https://github.com/HenryHu888/XWRT/releases/tag/v2026.12.29-r2) 为基线。保留缓存容量、直连和代理隔离、原生 IPv6 视图、TTL、过期应答、预取和白名单授权。升级兼容性见[安装说明](GUIDE.md#安装与首次连接)。

### 结果

下表来自 Fedora 虚拟机内的 Linux x86_64 隔离测试。旧版和新版使用同一负载。冷查询使用本地上游，特意覆盖上游在调用方开始等待读取前就已返回的情况。公网往返延迟、无线速率和硬件转发会改变实际收益。

| 测量内容 | R2 | R5 |
| --- | ---: | ---: |
| 8,192 个新 DNS 问题，用时 | 3.242 s | 0.308 s |
| 同一批冷查询的 MosDNS 进程 CPU 时间 | 940 ms | 570 ms |
| UDP 热查询，98,304 次 | 49,543 次/s | 51,540 次/s |
| TCP 热查询，32,768 次 | 47,086 次/s | 48,545 次/s |
| 两批热查询额外访问上游的次数 | 0 | 0 |
| 完成以上查询后 MosDNS 匿名内存 | 35.7 MiB | 19.0 MiB |
| 两个缓存都填满，共 32,768 条，增量堆 | 24.6 MiB | 15.2 MiB |
| 32,768 条均未过期时，一轮清理检查 | 303.7 µs | 2.66 µs |
| 直连 FakeIP 进程，空闲匿名内存 | 7,076 KiB | 44 KiB |
| 同一进程，96 个并发 TCP 连接 | 9,802 KiB | 108 KiB |
| 直连 FakeIP 进程，4,096 个 UDP 映射突发后匿名内存 | 208,628 KiB | 750 KiB |
| 同一测试，转发进程累计 CPU 时间 | 8.84 s | 1.82 s |
| 同一测试，262,144 个数据包回传用时 | 9.62 s | 5.47 s |
| 16,384 个活跃 FakeIP，tmpfs 数据块 | 64 MiB | 260 KiB |
| 192 条 AnyTLS 连接传输后，客户端匿名内存 | 27.4 MiB | 21.2 MiB |
| 128 个批量 UDP 读取器，等待时的增量堆 | 130.7 MiB | 29 KiB |
| LuCI 状态查询子进程峰值 RSS | 37.1 MiB | 2.47 MiB |

这些指标分别反映进程、运行时堆和内核文件系统的开销，彼此有重叠，不能相加。部分单项超过百倍，整机 CPU、内存和吞吐量没有百倍提升的证据。

- DNS 和 AnyTLS 测试各取六次交替运行的中位数。Go 1.26.12，代理和解析器各用 4 个逻辑处理器。DNS 负载包含 A、AAAA、CNAME、多地址和 EDNS，两个上游分别收到 4,096 个独立问题。无响应重试会增加转发次数。
- 缓存容量和清理检查取五次中位数。分别写满两组 16,384 条记录，逐项校验结果、TTL 和缓存键。稳定期检查可跳过未到期的分片。发生过期、变更或时钟校正时仍按实际截止时间处理。
- 直连对照在同一个 R2 musl 环境下使用真实 TPROXY 规则。只有随固件提供的直连配置启用专用进程，自定义配置和代理分流仍使用 sing-box。TCP 各测六次，取中位数。两种实现都完成 128 MiB 回传。内存盘数据按实际分配的数据块计，保留地址的独立日志未变。低活跃度时，这项节省会小很多。
- 高并发直连 UDP 测试交替运行四次取中位数。每次在 512 MiB、无交换的独立 cgroup 中建立 4,096 个映射，访问同一别名和端口。逐包校验每个映射的 64 次 1,200 字节回传。用时只计突发，进程 CPU 时间从进程启动统计到突发结束后 250 ms，匿名内存不含内核套接字。不同映射各自保留上游套接字，仅共享同一别名和端口的下行发送套接字。总文件描述符从 8,201 个减至 4,103 个。
- AnyTLS 用同一旧版服务端，客户端在 192 条连接上做小包回传，其中 8 条各传输 48 MiB。每次校验 407,580,672 字节，另测新旧客户端和服务端互通。
- UDP 独立测试在 128 个套接字上触发 EAGAIN，保持读取器存活，在两轮垃圾回收后测量。此项只覆盖批量读取路径。普通透明代理在 128 条 UDP 映射上回传 8,192 包，CPU 时间相近，突发结束后 sing-box 匿名内存从 12.96 MiB 增至 13.92 MiB。新版能完整转发原先会截短的 30,000 字节 UDP 报文。
- LuCI 使用 16,384 条真实 nftables 授权和 20,002 条模拟 TCP 状态行，校验返回对象、计数、前 100 项的顺序和全量数据。统计两次测量的中位数。读取授权中断时回退至原 nftables 接口。

## 改动与边界

1. MosDNS 将常见地址记录保存为只读快照，命中时还原独立的应答。复杂 DNS 记录保留原有深复制。域名后缀索引按实际字符串确认命中，复杂表达式走原匹配器。两份规则共验证了 459,476 个匹配样例。
2. 每个请求 ID 可以接收一个提前到达的应答。重复应答、取消和断开会归还缓冲区。AnyTLS 读取时移交数据所有权，写入时复用头部空间。UDP 等待期间释放批量临时存储，持续吞吐时仍能一次接收 64 包。
3. FakeIP 授权通过后，转发器按地址槽读取 16 字节的 IPv6 目标。映射和授权独立，地址保留期、每台设备的权限和撤权流程不变。设备规则、邻居有效期或前缀改变时重新同步。状态查询按行读取 TCP 表，按批读取内核授权集合。

## 复测方法

在一次性 Linux 测试环境中准备已应用补丁的 MosDNS 和 sing-box 源码树。使用固件内经摘要校验的 chnlist 与 gfwlist。以下变量均为绝对路径。网络命名空间测试需要 Linux 的 user namespace、nftables 和 TPROXY 支持。

```sh
project="$PWD"
export XWRT_RULES="$rootfs/usr/share/passwall/rules"
bash tests/run.sh source
bash tests/run.sh mosdns "$mosdns_src"
bash tests/run.sh anytls "$singbox_src"
(cd "$mosdns_src" && go build -o "$project/dns-fixture" "$project/tests/perf/dns.go")
unshare -Urn sh -ec 'ip link set lo up; exec "$1" "$2" "$3"' sh \
    "$project/dns-fixture" "$mosdns_bin" "$XWRT_RULES"
bash tests/perf/fake.sh "$fake_bin"
CHECK_EXPIRY=1 bash tests/perf/fake.sh "$fake_bin"
CHECK_SHARED=1 bash tests/perf/fake.sh "$fake_bin"
(ulimit -Sn 65535 && XWRT_UDP_FLOWS=4096 bash tests/perf/fake.sh "$fake_bin")
XWRT_UDP_FLOWS=128 bash tests/perf/fake.sh "$singbox_bin" run -c "$fake_json"
python3 tests/perf/anytls.py --server "$r2_singbox" --client "$singbox_bin" \
    --connections 192 --cpus 4 --rounds 100 --mib 48
```

- [直连测试](tests/perf/fake.sh) 默认读取紧凑地址表。共享回包测试用两个客户端访问两个指向同一目标的别名，验证源端口、不同端口切换、部分过期和全部回收。比较 R2 时不启用共享回包测试，设 `COMPAT_R2=1`。对新版执行相同负载并使用新表时，另设 `LEGACY_SLOTS=0`。
- [缓存容量](tests/mosdns/footprint_test.go)、[清理](tests/mosdns/expiry_test.go)、[映射数据块](tests/mosdns/storage_test.go)和 [UDP 等待内存](tests/perf/udp_heap_test.go)可在前后版本使用同一份测试。后两项设 `XWRT_STORAGE=1`，并为 TMPDIR 准备至少 128 MiB 的独立 tmpfs。使用 `go test -v` 读取实际数值。测增量堆时关闭竞态检测，另跑带竞态检测的正确性测试。
- 整机对照使用 [isolated-x86.py](tests/isolated-x86.py) 的 `--scenario fresh --profile bench-lan`，分别采集直连和启用代理时的匿名内存、系统可用内存及 WAN 流量。模拟器的用时不能换算成 MT3600BE 实机速率。
