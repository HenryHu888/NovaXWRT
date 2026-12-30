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
awk -v vantage="$(cat "$project/upstream/vantage.rev")" '
	$1 ~ /^(base|mosdns|passwall|passwall-packages)$/ { next }
	{ print "src-git", $1, $2 "^" ($1=="vantage" ? vantage : $3) }
' "$project/scripts/sources.lock" | diff -u - "$out/feeds.buildinfo"
roots=("$PWD"/build_dir/target-*/root-*)
[[ ${#roots[@]} == 1 && -d "${roots[0]}" ]]
root=${roots[0]}
cmp "$out/revision" "$root/etc/xwrt_version"
# The signed keep_from promise depends on these exact first-boot scripts.
for file in "$project"/files-{common,"$target"}/etc/uci-defaults/*; do
	cmp "$file" "$root/etc/uci-defaults/${file##*/}"
done
cmp feeds/packages/net/frp/files/frpc.init "$root/etc/init.d/frpc"
grep -q '^frpc:' "$root/etc/passwd"
grep -q '^frpc:' "$root/etc/group"
grep -Fxq '/etc/config/frpc' "$root/lib/apk/packages/frpc.conffiles"
test -s "$root/usr/bin/frpc"
test -s "$root/www/luci-static/resources/view/frpc.js"
test -s "$root/etc/config/ddns-go"
cmp feeds/packages/net/ddns-go/files/ddns-go.init "$root/etc/init.d/ddns-go"
bash "$project/tests/check-ddns-go.sh" "$root"
bash "$project/tests/check-memory.sh" "$root" "$target"
test -x "$root/usr/sbin/xwrt-fake"
test -x "$root/usr/sbin/xwrt-grants"
cmp "$root/usr/share/xwrt-ipv6/fake.json" "$root/usr/share/xwrt-ipv6/fake.default"

if [[ -n "${XWRT_RELEASE_TAG:-}" ]]; then
	printf '%s\n' "$XWRT_RELEASE_TAG" | cmp - "$root/usr/share/xwrt-ota/tag"
	cp "$root/usr/share/xwrt-ota/tag" "$out/ota.tag"
	cp "$root/usr/share/xwrt-ota/release.pub" "$out/ota.pub"
	cp "${targets[0]}/profiles.json" "$out/"
fi
if LC_ALL=C grep -ralF -- "$PWD/" "$root" "$out" >&2; then
	echo "Build directory embedded in release files" >&2
	exit 1
else
	[[ $? == 1 ]]
fi
"$project/scripts/check-config.sh" "$project/configs/$target.config" "$out/build.config"
python3 -I "$project/tests/check-linkage.py" "$root" "$target"
python3 -I "$project/tests/check-trust.py" "$root"
cmp package/network/services/ppp/files/ppp.sh "$root/lib/netifd/proto/ppp.sh"
grep -Fxq 'HOME_URL="https://github.com/HenryHu888/XWRT"' "$root/etc/os-release"
repo=$(sed -n 's/^CONFIG_VERSION_REPO="\(.*\)"$/\1/p' "$project/configs/$target.config")
arch=$(sed -n 's/^OPENWRT_ARCH="\(.*\)"$/\1/p' "$root/etc/os-release")
board=$(sed -n 's/^OPENWRT_BOARD="\(.*\)"$/\1/p' "$root/etc/os-release")
[[ "$repo" == https://* && -n "$arch" && -n "$board" ]]
{
	printf '%s/targets/%s/packages/packages.adb\n' "$repo" "$board"
	for feed in base luci packages routing telephony; do
		printf '%s/packages/%s/%s/packages.adb\n' "$repo" "$arch" "$feed"
	done
} | diff -u - "$root/etc/apk/repositories.d/distfeeds.list"
shopt -s globstar
for dir in "$project"/files-{common,"$target"} "$project"/packages/*/root; do
	if [[ "$target" == x86_64 && "$dir" == */luci-app-novax-fanctrl/root ]]; then continue; fi
	for file in "$dir"/**/*; do
		[[ -f "$file" ]] || continue
		dest="$root/${file#"$dir/"}"
		cmp "$file" "$dest"
		[[ ! -x "$file" || -x "$dest" ]]
	done
done
cmp package/base-files/files/etc/init.d/boot "$root/etc/init.d/boot"
cmp package/network/services/dnsmasq/files/dnsmasq.init "$root/etc/init.d/dnsmasq"
cmp package/network/services/uhttpd/files/uhttpd.init "$root/etc/init.d/uhttpd"
[[ ! -e "$root/etc/uhttpd.key" && ! -e "$root/etc/uhttpd.crt" ]]
awk '
	/^\// && ($0 in owners) && owners[$0] != FILENAME {
		print "Duplicate package path", $0, owners[$0], FILENAME
		bad = 1
	}
	/^\// { owners[$0] = FILENAME }
	END { exit bad ? 1 : 0 }
' "$root"/lib/apk/packages/*.list
for file in package/luci-app-mosdns/root/etc/{init.d/mosdns,hotplug.d/iface/99-mosdns} \
	feeds/luci/applications/luci-app-passwall/root/etc/{init.d/passwall,hotplug.d/iface/98-passwall} \
	feeds/luci/applications/luci-app-passwall/root/usr/share/passwall/{app.sh,utils.sh,monitor.sh,nftables.sh,rule_update.lua,helper_{chinadns_add,dnsmasq}.lua}; do
	cmp "$file" "$root/${file#*/root/}"
done
for asset in "$project"/luci/brand/*; do
	cmp "$asset" "$root/www/luci-static/vantage/${asset##*/}"
done
for file in runtime.uc controller/admin/index.uc; do
	cmp "feeds/luci/modules/luci-base/ucode/$file" "$root/usr/share/ucode/luci/$file"
done
test -s "$root/usr/lib/ucode/zlib.so"
grep -Fq 'entityencode(xwrt_assets, true)' "$root/usr/share/ucode/luci/template/themes/vantage/header.ut"
static="$root/www/luci-static"
test -s "$static/vantage/vantage.css"
test -s "$static/resources/menu-vantage.js"
find "$static" -type f -size +4k \( -name '*.js' -o -name '*.css' \) -print0 |
while IFS= read -r -d '' file; do
	test -s "$file.gz"
done
for compressed in "$static"/**/*.gz; do
	file=${compressed%.gz}
	[[ ! "$file" -nt "$compressed" && ! "$compressed" -nt "$file" ]]
	gzip -dc "$compressed" | cmp - "$file"
done
grep -q '^DISTRIB_ID=.XWRT.' "$root/etc/openwrt_release"
cmp "$out/config.buildinfo" <(sed '1,/^$/d' "$root/etc/build.config")
cmp "$out/feeds.buildinfo" "$root/etc/build.feeds"
cmp "$out/version.buildinfo" "$root/etc/build.version"
test -x "$root/usr/bin/geoview"
test ! -e "$root/usr/bin/xray"
for dat in geoip geosite; do
	hash=$(awk -v key="Download/$dat" '
		$1 == "define" { selected = ($2 == key) }
		selected && sub(/^HASH:=/, "", $1) { print $1; exit }
	' feeds/packages/net/v2ray-geodata/Makefile)
	[[ "$hash" =~ ^[0-9a-f]{64}$ ]]
	printf '%s  %s/usr/share/v2ray/%s.dat\n' "$hash" "$root" "$dat" | sha256sum --strict -c -
done
upstream_rules=../ext/passwall/luci-app-passwall/root/usr/share/passwall/rules
test -s "$upstream_rules/chnlist"
grep -E '[^.][.][^.]' "$upstream_rules/chnlist" | LC_ALL=C sort -u - "$project/files-common/usr/share/passwall/chnlist-tlds" |
	cmp - "$root/usr/share/passwall/rules/chnlist"
grep -vF . "$root/usr/share/passwall/rules/chnlist" | cmp - "$root/usr/share/passwall/chnlist-tlds"
for list in chnroute chnroute6 gfwlist; do
	test -s "$root/usr/share/passwall/rules/$list"
	cmp "$upstream_rules/$list" "$root/usr/share/passwall/rules/$list"
done
for list in chnlist gfwlist; do
	file="$root/usr/share/passwall/rules/$list"
	sha256sum "$file" | cut -d' ' -f1 | cmp - "$file.sha256"
done
src=$PWD
cd "${targets[0]}"
shopt -s nullglob
require_one() { [[ $# == 1 && -s "$1" ]]; }
require_one *.manifest
cp *.manifest "$out/"
for pkg in luci-ssl-openssl px5g-openssl ucode-mod-zlib luci-app-novax-devices luci-app-vantage luci-theme-vantage luci-app-onboarding \
	luci-app-xwrt-ota usign luci-app-v6dns-policy luci-app-passwall ip-bridge bind-dig dnsmasq-full chinadns-ng mosdns ca-bundle sing-box \
	geoview v2ray-geoip v2ray-geosite firewall4; do
	grep -q "^$pkg - " *.manifest
done
if [[ "$target" == x86_64 ]]; then
	test ! -e "$root/usr/sbin/fanctrl-daemon"
	require_one *-squashfs-combined-efi.img.gz
	require_one *-squashfs-combined-efi.qcow2
	gzip -dc *-efi.img.gz | dd bs=1M conv=sparse of="$out/verify.raw" status=none
	python3 -I "$project/tests/check-gpt.py" "$out/verify.raw"
	qemu-img check *-efi.qcow2
	qemu-img compare -f raw -F qcow2 "$out/verify.raw" *-efi.qcow2
	rm "$out/verify.raw"
	cp *-efi.img.gz *-efi.qcow2 "$out/"
else
	test -x "$root/usr/sbin/fanctrl-daemon"
	if grep -E '^(htop|iperf3|tcpdump(-mini)?|jq) - ' *.manifest; then exit 1; fi
	for pkg in zram-swap kmod-zram kmod-wireguard; do
		grep -q "^$pkg - " *.manifest
	done
	grep -Fq 'snat.family = 4;' "$root/usr/share/ucode/fw4.uc"
	if grep -q 'zone-masq.uc.*family: 6' "$root/usr/share/firewall4/templates/ruleset.uc"; then exit 1; fi
	grep -q '^xwrt-ipv6 - ' *.manifest
	test -x "$root/usr/sbin/xwrt6ctl"
	for service in S17xwrt-passwall-guard S18xwrt-ipv6 S97xwrt-fake; do
		test -L "$root/etc/rc.d/$service"
	done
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
