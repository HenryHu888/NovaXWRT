# 测试说明

构建环境为 Ubuntu 24.04。本版 x86_64 网络回归使用 QEMU TCG 和隔离网络。请只在专用测试环境中使用可信固件和合成输入。

### DNS 长尾和转发

在 ARM64 Linux 的隔离工作目录运行以下命令。MT 测试会解包可信固件并另建仅有回环的用户、挂载、进程和网络命名空间。临时证书仅供模拟端使用。不要在实际路由器上执行来宾测试脚本。

```sh
CGO_ENABLED=0 GOARCH=arm64 go build -o tail tests/isolated-isp.go tests/dns-tail.go
tests/mt-tail.sh "$MT_SYSUPGRADE" "$REV" ./tail box nodelay split > split-1.log
tests/mt-tail.sh "$BASE_SYSUPGRADE" "$BASE_REV" ./tail box nodelay baseline > baseline-1.log
python3 tests/summarize-split.py split-*.log > split.json
python3 tests/summarize-split.py baseline-*.log > baseline.json
tests/mt-tail.sh "$MT_SYSUPGRADE" "$REV" ./tail direct nodelay full
tests/mt-tail.sh "$MT_SYSUPGRADE" "$REV" ./tail box nodelay china
TRACE_QUEUE=1 tests/mt-tail.sh "$MT_SYSUPGRADE" "$REV" ./tail socks downstream diag
CGO_ENABLED=0 GOARCH=amd64 go build -o isp tests/isolated-isp.go
python3 tests/wan-proxy.py "$QCOW2" ./isp "$REV" --ovmf "$OVMF" --accel tcg --scenario fresh
```

`REV` 和 `BASE_REV` 使用各自镜像内的完整 Git 提交。基准模式 `baseline` 专门复现 `94b6122` 把国内域名发给境外上游的旧行为。其通过表示成功复现。`split` 检查修复后的国内、国外和未知域名、节点精确引导、转发、IPv6、跨分支缓存和并发、代理中断、证书错误以及名单替换。两种模式都使用镜像内的 PassWall 生成器、ChinaDNS-NG、MosDNS、sing-box 和 dnsmasq。由脚本接管进程启停，另用 QEMU 核对实际启动顺序和防火墙。

每轮包含 1792 次 DNS 和 48 次 HTTPS 请求。汇总时保留所有轮次，按阶段报告失败、超时、P50、P95 和 P99。先检查 `incomplete` 是否为空。故障注入与正常负载分开统计。模拟域名、证书、节点和 DoH 均在隔离环境，不能据此判断真实公网 CDN 调度或路由器吞吐。

`socks` 直接在本地 1070 模拟接收，`box` 使用成品生成的自动组和 sing-box 后接模拟节点。接收端可选 `micro`、`nodelay`、`nagle`，或只让通往上游的 `upstream` 或回客户端的 `downstream` 一侧使用 Nagle。按相同 CPU 和工作负载交错运行旧版和新版，分开看首次建连、复用 DoH 的新名字、缓存、前端、后端、突发与持续流量。查看 `q` 行的阶段、端口、序号、客户端、模拟标签、起始时间和耗时（微秒）、应答状态。用 `up` 行核对模拟上游请求，`proc` 行核对进程 CPU ticks、RSS 和峰值 KiB、存活线程运行和等待纳秒。队列追踪会增加开销，正式对照关闭。

`wan-proxy.py` 在首次导入后逐项验证实际 TCP/UDP 出口、受管解析、例外、名单和缓存切换，保留两次断网及重连过渡期的失败样本。与 `wan-resume.py` 的直连首次上行观测互补。将 `tests/mosdns` 中两份缓存测试放入打过补丁的 `plugin/executable/cache`，连接测试放入 `pkg/upstream`，执行 `go test -race -count=8 -run TestNova ./plugin/executable/cache ./pkg/upstream`。`mt-hardware.sh` 仅限无 sysfs 的隔离成品根，以 PID 1 运行，使用合成的中断和设备文件。

| 变量 | 内容 |
| --- | --- |
| `PROJECT` | 含 tests 的仓库副本 |
| `MT`、`X86` | 两个已完成构建的底层源码目录 |
| `NATIVE` | 测试专用原生 ucode、UCI、ubus、libubox 安装前缀 |
| `OUT` | x86_64 交付目录，含 revision 文件和两种 EFI 镜像 |

## 版本及完整性

在源码根目录运行第一条命令。第二条用于在已下载完整发布附件的目录核对文件。仅下载某个平台时可使用对应的 `sha256sums-mt3600be.txt` 或 `sha256sums-x86_64.txt`。

```sh
sha256sum -c docs/build-inputs.sha256
(cd "$RELEASE" && sha256sum -c sha256sums.txt)
```

[check-gpt.py](check-gpt.py) 接受解压后的磁盘。构建脚本会校验分区表，再用 qemu-img 检查 QCOW2 并比较两份磁盘。

## UCI、PPP 和 SDK

测试容器中的原生解释器、库和 datconf 取自本次构建树的同版源码。原生库应提供 fs、uci 和 ubus 模块。执行以下命令只需已有成品树和原生测试前缀。

```sh
set -eu
export PATH="$NATIVE/bin:$NATIVE/sbin:$PATH"
export LD_LIBRARY_PATH="$NATIVE/lib:$NATIVE/lib64"
export UCODE_LIB="$NATIVE/lib/ucode"
python3 "$PROJECT/tests/check-uci.py"
for tree in "$MT" "$X86"; do
    sh "$PROJECT/tests/check-ppp.sh" "$tree"/build_dir/target-*/root-*/lib/netifd/proto/ppp.sh
done
```

UCI 使用临时配置和真实解析器，替换改密、重载与网络操作。PPP 测试抽取成品脚本中的 ppp_generic_setup，替换 netifd 输入、UCI 读取及 pppd 启动，断言实际拼出的 IPv6 与 AUTOIPV6 参数。它不会发起拨号。

用成品目录中的 converter.uc、配置模式和同源 C 模块测试 DAT 转换。仅为测试副本重定位模式文件目录。

```sh
set -eu
work=$(mktemp -d)
mkdir "$work/mtwifi"
root=$(echo "$MT"/build_dir/target-*/root-mediatek)
d=$(echo "$MT"/build_dir/target-*/datconf/datconf)
k="$d/../kvcutil"
cp "$root/usr/share/ucode/mtwifi/converter.uc" "$work/mtwifi/"
sed "s@/usr/share/schema/mtwifi@$root/usr/share/schema/mtwifi@g" \
    "$root/usr/share/ucode/mtwifi/defaults.uc" >"$work/mtwifi/defaults.uc"
gcc '-DL1PROFILE_PATH="/etc/wireless/l1profile.dat"' -DMAX_VALUE_INDEX=64 -shared -fPIC \
    -I"$NATIVE/include" -I"$d" -I"$k" "$d/ucode/datconf.c" "$d/libdatconf.c" \
    "$k/libkvcutil.c" -L"$NATIVE/lib" -lucode -o "$work/datconf.so"
ucode -L "$UCODE_LIB/*.so" -L "$work/*.so" -L "$work/*.uc" "$PROJECT/tests/check-mtwifi.uc"
```

## 隔离启动

### PassWall 维护

在支持非特权 user、PID、mount 和 network namespace 的 ARM64 Ubuntu 测试机上，用 Python 3、OpenSSL、iproute2、util-linux 和 unsquashfs 执行以下命令。仅使用本次构建的可信 MT 镜像，不能在路由器上直接运行来宾脚本。

```sh
python3 "$PROJECT/tests/passwall-maintenance.py" "$MT_OUT"/*sysupgrade.bin "$(cat "$MT_OUT/revision")"
```

该脚本从 sysupgrade 提取临时根，只启用命名空间内的回环接口，启动模拟 HTTPS、原生 ubus、rpcd、UCI 和 sing-box。它用真实调度函数生成 crontab 并执行其中的命令，检查重配、停用与重导、TLS、截断、校验、无变更写入、手工内容和本地 SRS 命中。为单独统计重启请求，替换了该副本里的服务重启和向导网络激活。x86 的 fresh 场景在重启后另用真实 crond 调度模拟订阅，等待约一至两分钟，保留系统时钟。

### x86_64 虚拟机

[isolated-x86.py](isolated-x86.py) 每次生成随机管理密码、临时证书和磁盘副本。只连接两个 QEMU 内部 hub，无外部网卡后端。固件内的两个额外网卡分别交给模拟客户端和 ISP 网络命名空间。测试根证书只加入该虚拟机副本。测试脚本只返回步骤和结果，进程退出后清除临时数据。

在 Ubuntu 24.04 容器中用已有 Go 工具链编译仅依赖标准库的 [模拟服务](isolated-isp.go)。将输出放在本次专用目录中，再从同一开发机上启动测试。

```sh
CGO_ENABLED=0 GOPROXY=off GO111MODULE=off go build -trimpath -ldflags '-s -w' \
    -o mock-isp "$PROJECT/tests/isolated-isp.go"
```

```sh
python3 "$PROJECT/tests/isolated-x86.py" "$OUT"/*-efi.qcow2 ./mock-isp "$(cat "$OUT/revision")"
```

需要 qemu-system-x86_64、OpenSSL 和同一套 OVMF_CODE.fd、OVMF_VARS.fd 或对应的 _4M 版本，可用 `--ovmf` 指定固件所在目录。默认使用 KVM。在 ARM64 Linux 或没有 x86 KVM 的机器上，使用 `GOOS=linux GOARCH=amd64` 交叉编译上面的模拟服务，给两个启动脚本传入 `--accel tcg`。TCG 模式只放宽宿主等待时间，保持原有网络隔离和检查条件。

```sh
python3 "$PROJECT/tests/isolated-x86.py" "$OUT"/*-efi.qcow2 ./mock-isp "$(cat "$OUT/revision")" \
    --ovmf /usr/share/OVMF --accel tcg
python3 "$PROJECT/tests/novax-devices-qemu.py" "$OUT"/*-efi.qcow2 ./mock-isp "$(cat "$OUT/revision")" \
    --ovmf /usr/share/OVMF --accel tcg
```

启动时 QEMU 会提示两个 hub 与宿主网络断开，这是预期状态。[guest-check.sh](guest-check.sh) 由虚拟机从只读夹具盘载入，切勿在路由器或开发机上直接执行。

默认发出系统 reboot。若需验证正常关机再启动后的持久性，增加 `--power-cycle`，来宾正常关机后用同一磁盘副本和 EFI 变量重新启动 QEMU。两种路径都在第二次启动后等待 PassWall 启动和 WAN 上线触发的异步重载完成，再核验真实转发。TCG 的引导等待与业务检查有独立的超时，控制台仅记录已知的阶段名。

两个脚本默认用 `--scenario full` 依次注入格式错误、代理断连和 DoH 503，再恢复同一模拟订阅并重启。用 `--scenario fresh` 验证正常首导，`--scenario proxy` 或 `--scenario doh` 分别只注入一次故障。`--scenario hot` 先让两个探测域收到 TTL 300 的直连 A，确认 503 触发回滚且直连可用，再验证恢复后获得不同的 DoH 应答。模拟 ISP 的端点自检与路由器业务请求分开计数。额外客户端的转发探针使用单独的环回目标，避免直连域和分流域共用应答地址干扰出口计数。

模拟 ISP 通过 DHCP、RA、DNS、HTTPS、DoH 和 SOCKS 服务覆盖成功及故障场景。部分地址用公有地址形式以保留 dnsmasq 重绑定防护，均只存在于无出口虚拟机的模拟 ISP 上。测试用 HTTPS 服务返回无效内容、不可达的代理端口和可用节点三种结果。DoH 起初返回错误，单独开启后模拟恢复。重启后再次检查登录、代理和客户端网络。

## 本机 LuCI 预览

成品主题的预览和移动开关回归见 [Vantage](../docs/vantage.md#本地复现)。以下简化页面可用于单独调试表单。

```sh
python3 tests/preview.py --bootstrap "$BOOTSTRAP"
```

`BOOTSTRAP` 指向已锁定 LuCI 主题中的 `htdocs/luci-static/bootstrap` 目录。服务只绑定回环地址，允许访问指定页面、资源和模拟数据。可省略主题参数预览交互，此时不加载上游样式。

- [首页](http://127.0.0.1:18642/) · [快速设置](http://127.0.0.1:18642/?view=setup) · [x86 界面](http://127.0.0.1:18642/?view=setup&x86)
- [离线](http://127.0.0.1:18642/?view=setup&done&offline#subscription) · [导入失败](http://127.0.0.1:18642/?view=setup&done&fail#subscription) · [导入成功](http://127.0.0.1:18642/?view=setup&done#subscription)
- [IPv6 与 DNS](http://127.0.0.1:18642/?view=dns) · [风扇控制](http://127.0.0.1:18642/?view=fan)

只填写模拟数据。浏览器测试示例使用 `https://example.invalid/fixture`。预览页不会请求该地址，也不保存输入。
