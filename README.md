# <img src="luci/brand/logo.svg" width="36" alt=""> XWRT

基于 ImmortalWrt 25.12 的双平台固件。内置 LuCI、Vantage、PassWall、sing-box、MosDNS 和 IPv6 白名单。

[发行版](https://github.com/HenryHu888/XWRT/releases) · [源码锁定](scripts/sources.lock) · [测试入口](tests/run.sh)

| 平台 | 镜像 | 使用范围 |
| --- | --- | --- |
| GL.iNet GL-MT3600BE | `*-sysupgrade.bin` | 仅限板型、分区和升级通道匹配的系统。先备份，除下述情况外建议不保留配置。原厂直刷未验证 |
| GL.iNet GL-MT3600BE | `*-initramfs-kernel.bin` | 临时内存启动 |
| x86_64 UEFI | `*-efi.img.gz`、`*-efi.qcow2` | 整盘镜像与虚拟机磁盘。写盘会覆盖原数据 |

从同机型 XWRT `4dac528` 升级到仅包含本次 DNS 修复的版本，可使用标准「保留配置」。先用 `sysupgrade -l` 确认备份包含 `/etc/config/passwall`、`/etc/passwall/rules/` 下的自定义规则，不包含 `/usr/share/passwall/` 下的旧脚本和规则表。避免恢复整个 overlay。升级后请核对 LAN、WireGuard 和 DNS 设置，首次启动脚本会重新应用部分默认值。

## 首次连接

用网线连接 LAN，打开 `https://10.0.0.1` 或 `https://xwrt.lan`。每台设备首启生成自签名证书，首次访问会有浏览器提示。进入「系统 → 快速设置」，先设管理密码，再配置上行。MT3600BE 默认关闭无线，启用时选择实际地区。可选 HTTPS 订阅，代理默认关闭。

「网络 → IPv6 与 DNS」管理 LAN 的 TCP/UDP 53 重定向和 853 阻断。默认上游使用校验证书的 DoH。启用代理后，国内和代理解析分别缓存，代理故障时外部查询不会回退至直连。自定义上游须使用 HTTPS，域名地址需填写连接 IP。终端自带 DoH、VPN 和未经过本机的流量需另行管理。

国内解析首选 `https://dns.alidns.com/dns-query`，直连 `223.5.5.5:443` 并按域名校验证书。查询出错时立即尝试备用 `https://1.12.12.12/dns-query`，正常等待 150 毫秒仍未收到答复时也会启动备用。两个上游中先返回的有效应答生效，下一次未命中缓存时仍先查阿里。

启用代理后，默认分流优先采用自定义规则，其次是 GFWList，再匹配国内域名表，未命中时经代理解析。固件内置和 PassWall 自动更新的 `chnlist` 都只保留 [`.cn` 和 `.中国` 两条顶级域名规则](files-common/usr/share/passwall/chnlist-tlds)。`www.itdog.cn` 默认走国内，GFWList 中的 `google.cn` 仍走代理。`.top`、`.wang`、`.公司`、`.网络` 按具体域名分流。后缀只用于选择 DNS 线路，不能据此确定返回 IP 的位置。

## 构建与验证

在已安装 OpenWrt 构建依赖、Python 3 和 qemu-utils 的 Linux 主机上，从当前 Git 提交构建。输出目录须为新目录。源码检查需要 Node.js，界面测试另需 Python Playwright 和 Chromium。

```sh
tests/run.sh source
scripts/build.sh mt3600be build/mt
scripts/build.sh x86_64 build/x86
(cd build/mt/output && sha256sum -c SHA256SUMS)
(cd build/x86/output && sha256sum -c SHA256SUMS)
```

本地可设置 `XWRT_CACHE_DIR` 按平台复用下载与编译缓存。已有 Go 1.24.6 及以上版本时，可设置 `GOROOT_BOOTSTRAP` 省去引导编译。`XWRT_BUILD_HOST=主机别名 scripts/build-remote.sh all` 使用远端预装的 `localhost/openwrt-builder:ubuntu2404` 和 `~/.cache/xwrt`。

镜像内的 `/etc/xwrt_version` 与输出目录中的 `revision` 对应。运行 `tests/run.sh help` 查看入口。仅在隔离环境中测试可信镜像，勿在路由器上执行来宾脚本。

本仓库 LuCI 包标注 [GPL-2.0-only](LICENSES/GPL-2.0-only.txt)。Vantage 与 MosDNS 沿用各自的 [GPLv3](LICENSES/GPL-3.0-or-later.txt) 声明。字体、联发科 Wi-Fi 7 SDK 及其他第三方组件保留各自许可。
