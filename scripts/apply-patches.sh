#!/usr/bin/env bash
set -euo pipefail

# Apply all NovaXWRT custom patches, external sources, feeds, and self-developed packages
# onto an ImmortalWrt 25.12 (chasey-dev/immortalwrt-mt798x-rebase 25.12-dev-wifi7) source tree.
#
# Usage:
#   ./scripts/apply-patches.sh <immortalwrt_src_dir> <ext_repos_dir>

SRC_DIR="${1:?Usage: $0 <immortalwrt_src_dir> <ext_repos_dir>}"
EXT_DIR="${2:?Usage: $0 <immortalwrt_src_dir> <ext_repos_dir>}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> [1/9] Ensuring feeds.conf includes luci-theme-vantage..."
cp -f "$SRC_DIR/feeds.conf.default" "$SRC_DIR/feeds.conf"
if ! grep -q "luci-theme-vantage" "$SRC_DIR/feeds.conf"; then
	echo "src-git vantage https://github.com/anothaDev/luci-theme-vantage.git" >> "$SRC_DIR/feeds.conf"
fi

echo "==> [2/9] Updating and installing feeds..."
rm -f "$SRC_DIR/feeds/packages.tmp/info/.packageinfo-net_mosdns"
(
	cd "$SRC_DIR"
	./scripts/feeds update -a
	./scripts/feeds install -a
)

echo "==> [3/9] Replacing bootstrap theme dependency in LuCI collections with vantage..."
for mk in \
	"$SRC_DIR/feeds/luci/collections/luci-light/Makefile" \
	"$SRC_DIR/feeds/luci/collections/luci-nginx/Makefile" \
	"$SRC_DIR/feeds/luci/collections/luci-layer2/Makefile" \
	"$SRC_DIR/feeds/luci/collections/luci/Makefile" \
	"$SRC_DIR/feeds/luci/collections/luci-ssl/Makefile"; do
	if [ -f "$mk" ]; then
		sed -i 's/+luci-theme-bootstrap/+luci-theme-vantage/g' "$mk"
	fi
done

echo "==> [4/9] Integrating MosDNS v5 (sbwml/luci-app-mosdns)..."
rm -rf "$SRC_DIR/feeds/packages/net/mosdns" \
       "$SRC_DIR/package/mosdns" \
       "$SRC_DIR/package/geo2txt" \
       "$SRC_DIR/package/luci-app-mosdns"
cp -a "$EXT_DIR/luci-app-mosdns/mosdns" "$SRC_DIR/package/mosdns"
cp -a "$EXT_DIR/luci-app-mosdns/geo2txt" "$SRC_DIR/package/geo2txt"
cp -a "$EXT_DIR/luci-app-mosdns/luci-app-mosdns" "$SRC_DIR/package/luci-app-mosdns"

echo "==> [5/9] Integrating native JS+ucode NovaXWRT packages (v6dns-policy, onboarding, novax-fanctrl)..."
rm -rf "$SRC_DIR/package/luci-app-fanctrl" \
       "$SRC_DIR/package/luci-app-v6dns-policy" \
       "$SRC_DIR/package/luci-app-onboarding" \
       "$SRC_DIR/package/luci-app-novax-fanctrl"

cp -a "$REPO_ROOT/packages/luci-app-v6dns-policy" "$SRC_DIR/package/luci-app-v6dns-policy"
chmod +x \
	"$SRC_DIR/package/luci-app-v6dns-policy/root/etc/init.d/v6dns_policy" \
	"$SRC_DIR/package/luci-app-v6dns-policy/root/etc/uci-defaults/99-v6dns-policy" \
	"$SRC_DIR/package/luci-app-v6dns-policy/root/usr/sbin/v6dns-policy-apply" \
	"$SRC_DIR/package/luci-app-v6dns-policy/root/usr/share/v6dns-policy/gen-config.uc"

cp -a "$REPO_ROOT/packages/luci-app-onboarding" "$SRC_DIR/package/luci-app-onboarding"

cp -a "$REPO_ROOT/packages/luci-app-novax-fanctrl" "$SRC_DIR/package/luci-app-novax-fanctrl"
chmod +x \
	"$SRC_DIR/package/luci-app-novax-fanctrl/root/etc/init.d/fanctrl" \
	"$SRC_DIR/package/luci-app-novax-fanctrl/root/etc/uci-defaults/99-novax-fanctrl" \
	"$SRC_DIR/package/luci-app-novax-fanctrl/root/usr/sbin/fanctrl-daemon" \
	"$SRC_DIR/package/luci-app-novax-fanctrl/root/usr/share/novax-fanctrl/fanctrl-common.sh"

echo "==> [6/9] Resetting patch target files to clean upstream state before re-applying..."
(
	cd "$SRC_DIR"
	git checkout -- \
		package/emortal/cpufreq/files/cpufreq.uci \
		package/mtk/applications/mtwifi-cfg-ucode/files/lib/wifi/mtwifi.uc \
		package/mtk/applications/mtwifi-cfg-ucode/files/usr/share/ucode/mtwifi/converter.uc \
		package/mtk/applications/mtwifi-cfg-ucode/files/usr/share/schema/mtwifi/dat-defs.json \
		package/mtk/drivers/wifi-profile/files/mt7993/mt7993.b0.dat \
		package/mtk/drivers/wifi-profile/files/mt7993/mt7993.b1.dat \
		package/network/services/dnsmasq/files/dnsmasq.init \
		2>/dev/null || true
	if [ -d "$SRC_DIR/feeds/luci/.git" ]; then
		git -C "$SRC_DIR/feeds/luci" checkout -- \
			applications/luci-app-passwall/root/usr/share/passwall/subscribe.lua \
			applications/luci-app-passwall/root/etc/init.d/passwall \
			2>/dev/null || true
	fi
)

echo "==> [7/9] Applying Wi-Fi 7 MLO/AU/MaxPower, EQoS 2500M, TurboACC, cpufreq, PassWall & nofile patches..."
if ! grep -rq "Set the BSS index for each peer MLD link" "$SRC_DIR/package/mtk/drivers/mt_wifi7/patches/"; then
	cp -f "$REPO_ROOT/patches/01-mt_wifi7-028-set-bss-index-for-each-peer-mld-link.patch" \
		"$SRC_DIR/package/mtk/drivers/mt_wifi7/patches/028-set-bss-index-for-each-peer-mld-link.patch"
fi

# Unlock AU 2.4G + 5G 160MHz max TX power (36 dBm, zero DFS wait) in wireless-regdb
cp -f "$REPO_ROOT/patches/09-wireless-regdb-601-au-max-power.patch" \
	"$SRC_DIR/package/firmware/wireless-regdb/patches/601-au-max-power.patch"

apply_once() {
	local pfile="$1"
	if patch -d "$SRC_DIR" -p1 --dry-run -R -s < "$pfile" >/dev/null 2>&1; then
		echo "  (already applied) $(basename "$pfile")"
	else
		patch -d "$SRC_DIR" -p1 --fuzz=0 < "$pfile"
		echo "  (applied) $(basename "$pfile")"
	fi
}

apply_once "$REPO_ROOT/patches/02-luci-app-eqos-mtk-2500m.patch"
apply_once "$REPO_ROOT/patches/05-luci-app-turboacc-mtk-sonic-fullcone.patch"
apply_once "$REPO_ROOT/patches/06-cpufreq-mt7987-filogic.patch"
apply_once "$REPO_ROOT/patches/07-mtwifi-cfg-firstboot-defaults.patch"
apply_once "$REPO_ROOT/patches/08-luci-app-passwall-nftables-bypass.patch"
apply_once "$REPO_ROOT/patches/10-wifi-profile-mt7993-au-defaults.patch"
apply_once "$REPO_ROOT/patches/11-luci-app-passwall-novax-auto-activate.patch"
apply_once "$REPO_ROOT/patches/12-mosdns-dnsmasq-nofile-limits.patch"

echo "==> [8/9] Integrating mufeng05/openwrt-sonic-fullcone (IPv4 WAN UDP FullCone only, IPv6 FullCone disabled)..."
rm -f "$SRC_DIR/package/network/config/firewall4/patches/001-firewall4-add-support-for-fullcone-nat.patch"
rm -f "$SRC_DIR/package/network/config/firewall/patches/fullconenat.patch"
sed -i 's/+kmod-nft-fullcone//g' "$SRC_DIR/package/network/config/firewall4/Makefile"
if [ -f "$SRC_DIR/package/network/config/firewall/Makefile" ]; then
	sed -i 's/+iptables-mod-fullconenat//g' "$SRC_DIR/package/network/config/firewall/Makefile"
fi

mkdir -p "$SRC_DIR/target/linux/generic/hack-6.12"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/kernel/984-add-sonic-fullcone-support.patch" "$SRC_DIR/target/linux/generic/hack-6.12/"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/kernel/985-add-sonic-fullcone-to-ipt.patch" "$SRC_DIR/target/linux/generic/hack-6.12/"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/kernel/986-add-sonic-fullcone-to-nft.patch" "$SRC_DIR/target/linux/generic/hack-6.12/"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/kernel/987-sonic-fullcone-fix-races-and-drops.patch" "$SRC_DIR/target/linux/generic/hack-6.12/"

cp -f "$EXT_DIR/openwrt-sonic-fullcone/patches/libnftnl/001-libnftnl-add-fullcone-expression-support.patch" \
	"$SRC_DIR/package/libs/libnftnl/patches/"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/patches/nftables/002-nftables-add-fullcone-expression-support.patch" \
	"$SRC_DIR/package/network/utils/nftables/patches/"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/patches/nftables/003-nftables-handle-fullcone-in-json-parser-and-optimizer.patch" \
	"$SRC_DIR/package/network/utils/nftables/patches/"
cp -f "$EXT_DIR/openwrt-sonic-fullcone/patches/iptables/901-sonic-fullcone.patch" \
	"$SRC_DIR/package/network/utils/iptables/patches/"

mkdir -p "$SRC_DIR/package/network/config/firewall4/patches"
cp -f "$REPO_ROOT/patches/03-firewall4-001-sonic-fullcone-ipv4-only.patch" \
	"$SRC_DIR/package/network/config/firewall4/patches/001-sonic-fullcone.patch"

apply_once "$REPO_ROOT/patches/04-luci-app-firewall-sonic-fullcone.patch"
FW_ZH_PO="$SRC_DIR/feeds/luci/applications/luci-app-firewall/po/zh_Hans/firewall.po"
if [ -f "$FW_ZH_PO" ] && ! grep -q "BEGIN openwrt-sonic-fullcone" "$FW_ZH_PO"; then
	printf '\n' >> "$FW_ZH_PO"
	cat "$EXT_DIR/openwrt-sonic-fullcone/translations/zh_Hans.po" >> "$FW_ZH_PO"
fi

echo "==> [9/9] Re-indexing packages after custom additions..."
(
	cd "$SRC_DIR"
	./scripts/feeds install -a -f -p vantage
	rm -rf tmp
)

echo "==> All NovaXWRT patches and packages applied successfully!"
