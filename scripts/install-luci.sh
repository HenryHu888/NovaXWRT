#!/usr/bin/env bash
set -euo pipefail
project="$(cd "$(dirname "$0")/.." && pwd)"
cd "${1:?source tree required}"
test -d package/feeds/luci
for package in "$project"/packages/luci-app-*; do
	dir="package/${package##*/}"
	mkdir -p "$dir"
	cp -a "$package/." "$dir/"
	if [[ -d "$dir/root" ]]; then
		find "$dir/root" -type f \( -path '*/init.d/*' -o -path '*/uci-defaults/*' \
			-o -path '*/usr/sbin/*' -o -name gen-config.uc \) -exec chmod +x {} +
	fi
done
view=feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status
git -C feeds/luci show HEAD:modules/luci-mod-status/htdocs/luci-static/resources/view/status/index.js > "$view/details.js"
sed -i 's/return poll.add(L.bind(this.poll_status, this, includes, containers))/return poll.add(() => document.hidden ? null : this.poll_status(includes, containers), 20)/' "$view/details.js"
cp "$project/luci/overview.js" "$view/index.js"
test -f package/feeds/vantage/luci-theme-vantage/Makefile
test -f package/feeds/vantage/luci-app-vantage/Makefile
cp "$project"/luci/brand/* "feeds/vantage/luci-theme-vantage/htdocs/luci-static/vantage/"
cp "$project/luci/novax-notices.ut" feeds/luci/modules/luci-base/ucode/template/

# Pin the initial domain lists. Successful PassWall updates publish new digests.
rules=feeds/luci/applications/luci-app-passwall/root/usr/share/passwall/rules
for list in chnlist gfwlist; do
	sha256sum "$rules/$list" | cut -d' ' -f1 > "$rules/$list.sha256"
done
