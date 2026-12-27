#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
cd "${1:?source tree required}"
case "${2:-}" in
	--views) ;;
	'')
		test -d package/feeds/luci
		test -f package/feeds/vantage/luci-theme-vantage/Makefile
		test -f package/feeds/vantage/luci-app-vantage/Makefile
		;;
	*) exit 2 ;;
esac
view=feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status
test ! -e "$view/details.js"
mv "$view/index.js" "$view/details.js"
cp "$project/luci/overview.js" "$view/index.js"
cp "$project"/luci/brand/* feeds/vantage/luci-theme-vantage/htdocs/luci-static/vantage/
cp "$project/luci/novax-notices.ut" feeds/luci/modules/luci-base/ucode/template/
if [[ ${2:-} == --views ]]; then exit 0; fi

for package in "$project"/packages/luci-app-*; do
	dir="package/${package##*/}"
	mkdir -p "$dir"
	cp -a "$package/." "$dir/"
	if [[ -d "$dir/root" ]]; then
		find "$dir/root" -type f \( -path '*/init.d/*' -o -path '*/uci-defaults/*' \
			-o -path '*/usr/sbin/*' -o -name gen-config.uc \) -exec chmod +x {} +
	fi
done

# The upstream snapshot omits single-label suffixes. Use the same reviewed
# set as rule_update.lua, in chnlist only, before publishing the digest.
rules=feeds/luci/applications/luci-app-passwall/root/usr/share/passwall/rules
LC_ALL=C sort -u -o "$rules/chnlist" "$rules/chnlist" "$project/files-common/usr/share/passwall/chnlist-tlds"
for list in chnlist gfwlist; do
	sha256sum "$rules/$list" | cut -d' ' -f1 > "$rules/$list.sha256"
done
