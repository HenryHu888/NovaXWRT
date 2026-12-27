#!/usr/bin/env bash
# Only run in a disposable, freshly populated source tree.
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
ext="$(realpath "${2:?external repository directory required}")"
cd "${1:?source tree required}"
while read -r name _ commit; do
	case "$name" in
		base) tree=. ;;
		vantage) tree=feeds/vantage; commit="$(cat "$project/upstream/vantage.rev")" ;;
		passwall|passwall-packages) tree="$ext/$name" ;;
		mosdns) tree="$ext/luci-app-mosdns" ;;
		*) tree="feeds/$name" ;;
	esac
	if [[ "$(git -C "$tree" rev-parse HEAD)" != "$commit" ]]; then
		echo "Revision mismatch for $name" >&2
		exit 1
	fi
done < "$project/scripts/sources.lock"

diff -qr "$ext/passwall/luci-app-passwall" feeds/luci/applications/luci-app-passwall
diff -qr "$ext/passwall-packages/sing-box" feeds/packages/net/sing-box

# No reset or checkout. Refuse unrelated trees and patch drift.
test -d package/feeds/luci && test -f package/network/config/firewall4/Makefile
# Upstream feed cycles on these unselected packages make defconfig report
# bogus self-dependencies. Only remove the build-tree links, never feed data.
for link in package/feeds/packages/{mosdns,dnsdist,knot-resolver,snort3,weechat,openappid} package/feeds/luci/luci-app-weechat; do
	if [[ -L "$link" ]]; then unlink "$link"; fi
done
for name in mosdns geo2txt luci-app-mosdns; do
	if [[ ! -d "package/$name" ]]; then
		cp -a "$ext/luci-app-mosdns/$name" "package/$name"
	fi
done

# One fw4 masquerade path. The default upstream tree also carries an
# independent fullcone extension for fw3, fw4, libnftnl and nft.
rm -f package/network/config/firewall4/patches/001-firewall4-add-support-for-fullcone-nat.patch \
	package/network/config/firewall/patches/fullconenat.patch \
	package/libs/libnftnl/patches/001-libnftnl-add-fullcone-expression-support.patch \
	package/network/utils/nftables/patches/002-nftables-add-fullcone-expression-support.patch
sed -i 's/ +kmod-nft-fullcone//g' package/network/config/firewall4/Makefile
sed -i '/+kmod-ipt-nat \\$/s/ \\$//; /+iptables-mod-fullconenat/d' package/network/config/firewall/Makefile

driver=package/mtk/drivers/mt_wifi7/patches
cp "$project"/patches/01-*.patch "$driver/028-set-bss-index-for-each-peer-mld-link.patch"
for diff in "$project"/patches/*.patch; do
	[[ ${diff##*/} == 01-* ]] && continue
	patch -p1 --batch --forward --fuzz=0 --no-backup-if-mismatch < "$diff" || {
		echo "Patch conflict: ${diff##*/}" >&2
		exit 1
	}
done
cp "$project"/patches/mosdns/*.patch package/mosdns/patches/
cp "$project"/patches/dnsmasq/*.patch package/network/services/dnsmasq/patches/
cp "$project"/patches/firewall4/*.patch package/network/config/firewall4/patches/
mkdir -p feeds/packages/net/sing-box/patches
cp "$project"/patches/sing-box/*.patch feeds/packages/net/sing-box/patches/
mkdir -p package/network/services/uhttpd/patches
cp "$project"/patches/uhttpd/*.patch package/network/services/uhttpd/patches/
"$project/scripts/install-luci.sh" "$PWD"
