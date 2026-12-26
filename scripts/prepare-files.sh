#!/usr/bin/env bash
set -euo pipefail
target=${1:?platform required}
src="$(realpath "${2:?source directory required}")"
project="$(cd "$(dirname "$0")/.." && pwd)"
case "$target" in mt3600be|x86_64) ;; *) exit 2 ;; esac

[[ -f "$src/include/toplevel.mk" && -f "$src/package/base-files/Makefile" ]]
if [[ -e "$src/files" || -L "$src/files" ]]; then
	echo "Use a fresh source tree. An overlay already exists at $src/files" >&2
	exit 1
fi
overlay="$(mktemp -d "$src/.xwrt-files.XXXXXXXX")"
trap 'rm -rf -- "$overlay"' EXIT
cp -a "$project/files-common/." "$project/files-$target/." "$overlay/"
chmod 755 "$overlay"
test -x "$overlay/usr/share/passwall/xwrt-ifup"
test -x "$overlay/etc/uci-defaults/93-dnsmasq-mosdns"
mv -T "$overlay" "$src/files"
trap - EXIT
