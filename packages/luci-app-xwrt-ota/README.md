# XWRT 在线升级

独立的 LuCI 应用，入口在「系统 → 在线升级」。应用只在管理员点击检查时访问 [XWRT Releases](https://github.com/HenryHu888/XWRT/releases)。原生「备份与升级」仍可用于备份和手动刷机。

## 首次启用

仓库已包含 [XWRT 发布公钥](root/usr/share/xwrt-ota/release.pub)，指纹为 `b6e1f8a761861642`。构建机只需要公钥。发布机用配套私钥签名，请在仓库外妥善保管并离线备份。更换公钥会影响已安装固件对后续发行版的信任。

下面的示例在仓库根目录执行，假定发布机可用 `usign`，私钥存放在 `$HOME/.config/xwrt/ota.sec`。也可以用 `--key` 指定其他位置，用 `--usign` 指向 OpenWrt 构建目录的 `src/staging_dir/host/bin/usign`。发布脚本用构建产物中的公钥验证签名后才输出附件。

旧固件没有此应用或可信公钥时，需先手动安装一次包含应用、公钥和正式版本号的 XWRT 固件。按当前 [安装说明](../../GUIDE.md#安装与首次连接) 进行全新安装。普通开发构建仍可使用原生手动刷机。

## 每次发布

1. 为要发布的提交创建唯一标签，格式为 `vYYYY.MM.DD-rN`，同一天按整数比较修订号。构建会从当前提交读取标签。先构建后打标签时，可显式设置 `XWRT_RELEASE_TAG`，发布时须使用相同标签和提交。示例中的标签和输出目录按本次发行替换。

```sh
tag=v2026.12.28-r1
git tag "$tag" HEAD
scripts/build.sh mt3600be "build/$tag/mt"
scripts/build.sh x86_64 "build/$tag/x86"
```

2. 在发布机上生成一对签名附件。远程构建时，带回各平台完整的 `output` 目录即可。也可只传一个平台，缺少对应镜像的设备会停止升级。

```sh
mt="build/$tag/mt/output"
x86="build/$tag/x86/output"
out="build/$tag/release"
python3 scripts/release-ota.py --key "$HOME/.config/xwrt/ota.sec" \
  --out "$out" "$mt" "$x86"
```

可选参数包括 `--usign /path/to/usign`、`--notes 更新说明.txt`（UTF-8，最多 4096 字节）和 `--keep-from vYYYY.MM.DD-rN`。默认要求清空配置并单独确认。仅当两个平台自指定版本起都支持配置迁移时才传 `--keep-from`。当前 [网络初始化脚本](../../files-common/etc/uci-defaults/91-network-ula-wg) 会设置 LAN 地址和 WireGuard 默认值，保留配置前需要考虑这些写入。

3. 用相同标签创建 GitHub Release 草稿，上传下面四个附件和常规发行资料，再发布为正式 Latest。请保留固件原名，预发布版不设为 Latest。

| 附件 | 来源 |
| --- | --- |
| `ota.json`、`ota.json.sig` | `$out` |
| `xwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin` | `$mt` |
| `xwrt-x86-64-generic-squashfs-combined-efi.img.gz` | `$x86` |

## 设备行为

- 路由器从 `releases/latest/download/` 下载清单与签名。使用本机公钥验签后，只从签名标签的 `releases/download/<tag>/` 下载本机固定文件名。发布切换期间若签名不匹配，重新检查即可。
- 应用使用 `luci.xwrt_ota` 的专用权限，清单和设备信息由原生 ucode 解析。后台任务共用一把锁，下载临时文件放在 `/var/run/xwrt-ota`。刷新页面可继续查看状态。若下载进程异常退出，状态查询会在取得锁后清理残留并提示重新检查。已交给系统刷写的镜像不会被回收。
- MT3600BE 需匹配板型、UBI 分区及镜像元数据。x86_64 需以 UEFI 启动，使用 512 字节逻辑扇区，GPT 各分区类型与起止位置须与镜像一致。已扩容或自定义分区的机器使用手动维护流程。
- 安装前复核签名、清单标识、文件长度、SHA-256、`system.validate_firmware_image` 和 `sysupgrade -T`。只有签名兼容范围和系统检查都允许才可保留配置。选择清空时调用 `sysupgrade -n`，不提供强刷选项。
- 设备不会自动刷机。安装时保持供电，全新安装后通过有线 LAN 访问 `https://10.0.0.1`。原生升级不提供自动回滚。
