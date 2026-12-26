#!/usr/bin/env bash
# Install the two pinned packages before indexing feeds. The rest of the
# 25.12 feeds and the SDK toolchain are retained without mixing branches.
set -euo pipefail
src="$(realpath "${1:?new source checkout}")"
ext="$(realpath "${2:?locked external sources}")"
install_pkg() {
    local package=$1 feed=$2 path=$3 name=$4
    local tree="$src/feeds/$feed" dest="$src/feeds/$feed/$path"
    [[ -d "$dest" && ! -L "$dest" && -f "$package/Makefile" ]]
    [[ -z "$(git -C "$tree" status --porcelain --untracked-files=all -- "$path")" ]]
    [[ ! -e "$ext/feed-$name" ]]
    mv "$dest" "$ext/feed-$name"
    cp -a "$package" "$dest"
}
install_pkg "$ext/passwall/luci-app-passwall" luci applications/luci-app-passwall passwall
install_pkg "$ext/passwall-packages/sing-box" packages net/sing-box sing-box
