# XWRT 在线升级

独立的 LuCI 应用，入口在「系统 → 在线升级」。应用只在管理员点击检查时访问 [XWRT Releases](https://github.com/HenryHu888/XWRT/releases)。原生「备份与升级」仍可用于备份和手动刷机。

## 自动发行

向 `main` 推送一次，[GitHub Actions](../../.github/workflows/firmware.yml) 就为该次推送的最终提交构建一套固件。无需手工打标签或创建 Release。标签为 `vYYYY.MM.DD-rN`，使用工作流启动时的北京时间和工作流累计运行编号。同一次运行重试时沿用原标签。

1. 两个 Ubuntu 任务并行构建 MT3600BE 和 x86_64 UEFI。每个平台分别缓存下载目录、ccache 和 Go 构建缓存。源码锁或配置变化时，先恢复同平台最近的缓存。编译任务只有仓库读取权限。
2. 两套固件都通过 `scripts/verify.sh` 后，独立发行任务复核提交、版本、公钥与文件摘要，生成并验签 `ota.json` 和 `ota.json.sig`。提交标题用作更新说明。自动发布默认要求全新安装。
3. 工作流上传固件、清单、签名、构建信息、源码和校验文件到草稿，核对 GitHub 返回的每个附件的 SHA-256，再正式发布。较旧任务晚完成时不会替换更新的 Latest。失败时在 Actions 中重跑失败任务即可，已发布的文件不会被覆盖。

首次配置时，在仓库的 `ota-release` 环境中只允许 `main` 分支部署，添加环境密钥 `XWRT_OTA_KEY`，内容为与仓库公钥匹配的完整 usign 私钥文件。只在签名步骤注入密钥，维护者应妥善保留离线备份。请限制能推送到 `main` 的人员，并审查对工作流和签名脚本的修改。

## 首次启用

仓库已包含 [XWRT 发布公钥](root/usr/share/xwrt-ota/release.pub)，指纹为 `b6e1f8a761861642`。构建机只需要公钥。更换公钥会影响已安装固件对后续发行版的信任。

旧固件没有此应用或可信公钥时，需先手动安装一次包含应用、公钥和正式版本号的 XWRT 固件。按当前 [安装说明](../../GUIDE.md#安装与首次连接) 进行全新安装。普通开发构建仍可使用原生手动刷机。

## 手动发行备用流程

正常推送无需执行以下步骤。下面的示例在仓库根目录执行，假定发布机可用 `usign`，私钥存放在 `$HOME/.config/xwrt/ota.sec`。也可以用 `--key` 指定其他位置，用 `--usign` 指向 OpenWrt 构建目录的 `src/staging_dir/host/bin/usign`。发布脚本用构建产物中的公钥验证签名后才输出附件。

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

可选参数包括 `--usign /path/to/usign`、`--notes 更新说明.txt`（UTF-8，最多 4096 字节）和 `--keep-from vYYYY.MM.DD-rN`。默认要求清空配置并单独确认。仅当两个平台自指定版本起都支持配置迁移时才传 `--keep-from`。

工作流仅在目标版本为 r4 或 r5 时传入 `--keep-from v2026.12.29-r2`。r2 和 r3 可直接保留配置升级到 r4。r2、r3 和 r4 均可直接保留配置升级到 r5。[启动脚本](../../files-common/etc/uci-defaults/90-system-base) 在系统首次初始化前识别已恢复的 `imm_init` 标记，跳过会重写 LAN、WireGuard、防火墙等配置的出厂设置。后续版本需重新核对兼容范围，并同步更新[兼容性测试](../../tests/check-ota-compat.py)。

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
