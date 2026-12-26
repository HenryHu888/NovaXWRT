#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
target=${1:?platform required}
case "$target" in mt3600be|x86_64) ;; *) exit 2 ;; esac
rev=${3:?revision required}
[[ "$rev" =~ ^[0-9a-f]{40}$ ]]
cd "${2:?build directory required}/src"
[[ ! -e ../output && ! -L ../output ]]
out=$(mktemp -d "$PWD/../.xwrt-verify.XXXXXXXX")
trap 'rm -rf -- "$out"' EXIT
targets=(bin/targets/*/*)
[[ ${#targets[@]} == 1 && -d "${targets[0]}" ]]
(cd "${targets[0]}" && sha256sum --strict -c sha256sums)
cp .config "$out/build.config"
printf '%s\n' "$rev" > "$out/revision"
cp "${targets[0]}"/{config,feeds,version}.buildinfo "$out/"
roots=(build_dir/target-*/root-*)
[[ ${#roots[@]} == 1 && -d "${roots[0]}" ]]
root=${roots[0]}
cmp "$out/revision" "$root/etc/xwrt_version"
test -x "$root/usr/share/passwall/xwrt-ifup"
cmp files/usr/share/passwall/xwrt-ifup "$root/usr/share/passwall/xwrt-ifup"
cmp package/luci-app-v6dns-policy/root/usr/sbin/v6dns-policy-apply "$root/usr/sbin/v6dns-policy-apply"
cmp "$project/luci/brand/logo.svg" "$root/www/luci-static/vantage/logo.svg"
grep -q '^DISTRIB_ID=.XWRT.' "$root/etc/openwrt_release"
cmp "$out/config.buildinfo" <(sed '1,/^$/d' "$root/etc/build.config")
cmp "$out/feeds.buildinfo" "$root/etc/build.feeds"
cmp "$out/version.buildinfo" "$root/etc/build.version"
test -x "$root/usr/bin/geoview"
test ! -e "$root/usr/bin/xray"
cmp files/usr/lib/lua/luci/passwall/maintenance.lua "$root/usr/lib/lua/luci/passwall/maintenance.lua"
cmp dl/geoip.dat.* "$root/usr/share/v2ray/geoip.dat"
cmp dl/dlc.dat.* "$root/usr/share/v2ray/geosite.dat"
for list in chnlist chnroute chnroute6 gfwlist; do
	test -s "$root/usr/share/passwall/rules/$list"
	cmp ../ext/passwall/luci-app-passwall/root/usr/share/passwall/rules/"$list" "$root/usr/share/passwall/rules/$list"
done
src=$PWD
cd "${targets[0]}"
shopt -s nullglob
require_one() { [[ $# == 1 && -s "$1" ]]; }
require_one *.manifest
cp *.manifest "$out/"
for pkg in luci-app-novax-devices luci-app-vantage luci-theme-vantage luci-app-onboarding \
	luci-app-v6dns-policy luci-app-passwall ip-bridge mosdns sing-box geoview v2ray-geoip v2ray-geosite firewall4; do
	grep -q "^$pkg - " *.manifest
done
if [[ "$target" == x86_64 ]]; then
	require_one *-squashfs-combined-efi.img.gz
	require_one *-squashfs-combined-efi.qcow2
	gzip -dc *-efi.img.gz | dd bs=1M conv=sparse of="$out/verify.raw" status=none
	python3 "$project/tests/check-gpt.py" "$out/verify.raw"
	qemu-img check *-efi.qcow2
	qemu-img compare -f raw -F qcow2 "$out/verify.raw" *-efi.qcow2
	rm "$out/verify.raw"
	cp *-efi.img.gz *-efi.qcow2 "$out/"
else
	require_one *gl-mt3600be-initramfs-kernel.bin
	require_one *gl-mt3600be-squashfs-sysupgrade.bin
	grep -q '^kmod-mt_wifi7 - ' *.manifest
	"$src/staging_dir/host/bin/fwtool" -i "$out/image.json" *-sysupgrade.bin
	grep -q '"glinet,gl-mt3600be"' "$out/image.json"
	cp *gl-mt3600be-{initramfs-kernel,squashfs-sysupgrade}.bin "$out/"
fi
cd "$out"
sha256sum * > SHA256SUMS
sha256sum --strict -c SHA256SUMS
cd "$src"
mv -T "$out" ../output
trap - EXIT
