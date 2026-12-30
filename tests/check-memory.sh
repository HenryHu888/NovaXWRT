#!/usr/bin/env bash
# Run on the builder against an installed image tree. No target executables.
set -e
root=$(realpath "${1:?image root required}")
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# Exercise the real policy staging function without touching the host's /rom.
mkdir -p "$tmp/rom/usr/share/passwall/rules" "$tmp/stage"
sed -n '/^stage_list() {/,/^}/p' "$root/usr/sbin/v6dns-policy-apply" |
	sed "s|/rom/|$tmp/rom/|g" >"$tmp/policy"
. "$tmp/policy"
rom="$tmp/rom/usr/share/passwall/rules/chnlist"
dest="$tmp/stage/chnlist"
echo original >"$rom"
cp "$rom" "$tmp/source"
sha256sum "$rom" | cut -d' ' -f1 >"$rom.sha256"
stage_list "$(sha256sum "$tmp/source")" "$dest"
[[ -L "$dest" && "$(readlink "$dest")" == "$rom" ]]
rm "$dest"
echo updated >"$tmp/source"
stage_list "$(sha256sum "$tmp/source")" "$dest"
echo changed >"$tmp/source"
[[ ! -L "$dest" && "$(cat "$dest")" == updated && "$(cat "$rom")" == original ]]
if stage_list "$(sha256sum "$rom" | cut -d' ' -f1)  $tmp/source" "$tmp/stage/gfwlist"; then exit 1; fi

wrap="$root/usr/libexec/xwrt-go"
if [[ "$2" == x86_64 ]]; then
	test ! -e "$wrap"
	exit 0
fi
test -x "$wrap"
test -L "$root/etc/rc.d/S15zram"
test -f "$root/etc/hotplug.d/block/09-xwrt-blockd"
grep -Fq 'vm.swappiness = 1' "$root/etc/sysctl.d/99-mt3600be.conf"
grep -Fq 'vm.page-cluster = 0' "$root/etc/sysctl.d/99-mt3600be.conf"
grep -Fq 'WPAD_NOT_READY' "$root/usr/share/ucode/mtwifi/wpad.uc"
for name in mosdns frpc ddns-go xwrt-fake; do
	grep -Fq '/usr/libexec/xwrt-go' "$root/etc/init.d/$name"
done
grep -Fq '/usr/libexec/xwrt-go' "$root/usr/share/passwall/utils.sh"
(
	extra_command() { :; }
	. "$root/etc/init.d/zram"
	uci() { echo "$size"; }
	size=
	test "$(zram_getsize)" = 96
	for size in 0 32 192; do test "$(zram_getsize)" = "$size"; done
)
unset GOGC GOMEMLIMIT
check_budget() {
	local program="$tmp/$1"
	printf '%s\n' '#!/bin/sh' 'echo "$GOGC $GOMEMLIMIT $# $1"' >"$program"
	chmod +x "$program"
	[[ "$("$wrap" "$program" "a b")" == "$2 $3 1 a b" ]]
	[[ "$(GOGC=85 GOMEMLIMIT=111MiB "$wrap" "$program" test)" == '85 111MiB 1 test' ]]
}
check_budget mosdns 50 48MiB
check_budget sing-box 60 80MiB
check_budget frpc 70 32MiB
check_budget ddns-go 70 16MiB
echo 'PASS immutable rule sharing, mutable snapshots, zram overrides and Go budgets'
