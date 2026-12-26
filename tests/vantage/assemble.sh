#!/usr/bin/env bash
# Project mode uses copies. Keep pristine 25.12 and generic Vantage untouched.
set -euo pipefail
project="$(cd "$(dirname "$0")/../.." && pwd)"
dest="$(realpath "${1:?preview directory required}")"
out="$dest/assembled"
mkdir "$out"
git init -q "$out"
mkdir "$out/feeds"
cp -R "$dest/luci" "$out/feeds/luci"
cp -R "$dest/patched" "$out/feeds/vantage"
# Apply only LuCI parts of 13. The MTK driver belongs to the target, not this preview.
git -C "$out" apply --include='feeds/luci/*' "$project/patches/13-luci-status-and-network.patch"
git -C "$out" apply "$project/patches/14-luci-vantage.patch"
cp "$project"/luci/brand/* "$out/feeds/vantage/luci-theme-vantage/htdocs/luci-static/vantage/"
cp "$project/luci/novax-notices.ut" "$out/feeds/luci/modules/luci-base/ucode/template/"
view="$out/feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status"
cp "$view/index.js" "$view/details.js"
cp "$project/luci/overview.js" "$view/index.js"
grep -q 'option mediaurlbase /luci-static/vantage' "$out/feeds/luci/modules/luci-base/root/etc/config/luci"
grep -q 'include(.novax-notices.)' "$out/feeds/luci/modules/luci-base/ucode/template/header.ut"
grep -q "http.formvalue('details')" "$out/feeds/luci/modules/luci-mod-status/ucode/template/admin_status/index.ut"
for name in luci-light luci-layer2 luci-nginx; do
	grep -q '+luci-theme-vantage' "$out/feeds/luci/collections/$name/Makefile"
done
test -f "$out/feeds/vantage/luci-theme-vantage/htdocs/luci-static/vantage/vantage.css"
test -f "$out/feeds/vantage/luci-theme-vantage/htdocs/luci-static/resources/menu-vantage.js"
test -f "$out/feeds/vantage/luci-theme-vantage/ucode/template/themes/vantage/sysauth.ut"
test -f "$project/packages/luci-app-onboarding/htdocs/luci-static/resources/novax.css"
