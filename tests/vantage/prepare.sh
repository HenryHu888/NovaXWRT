#!/usr/bin/env bash
# Source-only loopback preview, no OpenWrt build or package installation.
set -euo pipefail
project="$(cd "$(dirname "$0")/../.." && pwd)"
dest="$(realpath "${1:?new empty directory required}")"
[[ -d "$dest" && -z "$(ls -A "$dest")" ]] || { echo "Use an empty preview directory" >&2; exit 1; }
fetch() {
	local name="$1" url="$2" commit="$3"
	git init -q "$dest/$name"
	git -C "$dest/$name" fetch -q --depth=1 "$url" "$commit"
	git -C "$dest/$name" checkout --detach -q FETCH_HEAD
	test "$(git -C "$dest/$name" rev-parse HEAD)" = "$commit"
}
fetch stock https://github.com/openwrt/luci.git 796b9c619e61b5de9b61f07f6bedcc68e3b6cee6
while read -r name url commit; do
	case "$name" in
		luci|mosdns|vantage) fetch "$name" "$url" "$commit" ;;
	esac
done < "$project/scripts/sources.lock"
git clone -q --no-hardlinks --no-checkout "$dest/vantage" "$dest/patched"
git -C "$dest/patched" checkout -q --detach "$(git -C "$dest/vantage" rev-parse HEAD)"
"$project/scripts/vantage-source.sh" "$dest/patched"
"$project/tests/vantage/assemble.sh" "$dest"
