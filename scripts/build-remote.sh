#!/usr/bin/env bash
# Each invocation builds a committed snapshot in a fresh container mount.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-all}" in
	mt3600be|x86_64) targets=("$1") ;;
	all) targets=(mt3600be x86_64) ;;
	*) printf 'Usage: %s [all|mt3600be|x86_64]\n' "$0" >&2; exit 2 ;;
esac
# Keep the SSH destination in the caller's environment, outside the source archive.
if [[ ! "${NOVAXWRT_BUILD_HOST:-}" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
	printf '%s\n' 'Set NOVAXWRT_BUILD_HOST to the SSH alias of your Linux build host.' >&2
	exit 2
fi
remote=(ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ClearAllForwardings=yes "$NOVAXWRT_BUILD_HOST")
rev=$(git rev-parse HEAD)
for target in "${targets[@]}"; do
	tag=$("${remote[@]}" 'umask 077; cd "$HOME"; mktemp -d novax-build.XXXXXXXX')
	[[ "$tag" =~ ^novax-build\.[[:alnum:]]{8}$ ]]
	echo "$tag $rev $target"
	git archive "$rev" | "${remote[@]}" "cd '$tag' && mkdir custom && tar xf - -C custom"
	"${remote[@]}" "cd '$tag' && podman run --pull=never --rm --userns=keep-id --security-opt label=disable \
		-v \"\$PWD:/work\" -w /work -i -e TARGET='$target' -e REV='$rev' \
		localhost/openwrt-builder:ubuntu2404 bash -se" <<'BUILD'
set -euo pipefail
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 24.04 ]]
(cd /work/custom && sha256sum -c docs/build-inputs.sha256)
/work/custom/scripts/sources.sh "/work/$TARGET"
cd "/work/$TARGET/src"
/work/custom/scripts/apply-patches.sh "$PWD" ../ext
/work/custom/scripts/prepare-files.sh "$TARGET" "$PWD"
cp /work/custom/configs/"$TARGET".config .config
printf '%s\n' "$REV" > files/etc/novaxwrt_version
make defconfig
! grep -Eq '^CONFIG_PACKAGE_.*fullcone.*=y' .config || exit 1
make -j12 download
# base-files embeds these snapshots. Refresh its package even if the build
# tree already contains an older copy from the same upstream revision.
make buildinfo
make package/base-files/clean
make -j16
mkdir -p ../output
cp -a bin/targets/*/*/. ../output/
cp .config ../output/build.config
printf '%s\n' "$REV" > ../output/revision
cmp ../output/revision build_dir/target-*/root-*/etc/novaxwrt_version
root=$(echo build_dir/target-*/root-*)
cmp ../output/config.buildinfo <(sed '1,/^$/d' "$root/etc/build.config")
cmp ../output/feeds.buildinfo "$root/etc/build.feeds"
cmp ../output/version.buildinfo "$root/etc/build.version"
test -x "$root/usr/bin/geoview"
test ! -e "$root/usr/bin/xray"
cmp files/usr/lib/lua/luci/passwall/maintenance.lua "$root/usr/lib/lua/luci/passwall/maintenance.lua"
cmp dl/geoip.dat.* "$root/usr/share/v2ray/geoip.dat"
cmp dl/dlc.dat.* "$root/usr/share/v2ray/geosite.dat"
for list in chnlist chnroute chnroute6 gfwlist; do
	test -s "$root/usr/share/passwall/rules/$list"
	cmp ../ext/passwall/luci-app-passwall/root/usr/share/passwall/rules/"$list" "$root/usr/share/passwall/rules/$list"
done
cd ../output
sha256sum -c sha256sums
shopt -s nullglob
require_one() { [[ $# == 1 && -s "$1" ]]; }
require_one *.manifest
for pkg in luci-app-novax-devices luci-app-vantage luci-theme-vantage luci-app-onboarding \
	luci-app-v6dns-policy luci-app-passwall ip-bridge mosdns sing-box geoview v2ray-geoip v2ray-geosite firewall4; do
	grep -q "^$pkg - " *.manifest
done
if [[ "$TARGET" == x86_64 ]]; then
	require_one *-squashfs-combined-efi.img.gz
	require_one *-squashfs-combined-efi.qcow2
	gzip -dc *-efi.img.gz | dd bs=1M conv=sparse of=../verify.raw status=none
	python3 /work/custom/tests/check-gpt.py ../verify.raw
	qemu-img check *-efi.qcow2
	qemu-img compare -f raw -F qcow2 ../verify.raw *-efi.qcow2
	rm ../verify.raw
else
	require_one *gl-mt3600be-initramfs-kernel.bin
	require_one *gl-mt3600be-squashfs-sysupgrade.bin
	grep -q '^kmod-mt_wifi7 - ' *.manifest
	../src/staging_dir/host/bin/fwtool -i image.json *-sysupgrade.bin
	grep -q '"glinet,gl-mt3600be"' image.json
fi
artifacts=(*.{bin,img.gz,qcow2,qcow2.gz,manifest})
(( ${#artifacts[@]} > 1 ))
sha256sum revision "${artifacts[@]}" > checksums.tmp
test -s checksums.tmp
mv checksums.tmp SHA256SUMS
sha256sum -c SHA256SUMS
BUILD
done
