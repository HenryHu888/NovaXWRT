#!/bin/sh
# Run the actual first-boot scripts with isolated paths and a recording UCI.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for target in mt3600be x86_64; do
	for state in fresh restored; do
		work="$tmp/$target-$state"
		mkdir -p "$work/etc/config" "$work/var/run"
		echo "config global" > "$work/etc/config/passwall"
		touch "$work/etc/config/upnpd"
		uci() {
			case "$*" in
				"-q get system.@imm_init[0]") [ "$state" = restored ] && echo imm_init || : ;;
				"-q get "* ) return 1 ;;
				"-q batch") cat >> "$work/writes" ;;
				*) echo "$*" >> "$work/writes" ;;
			esac
		}
		: > "$work/writes"
		for file in files-common/etc/uci-defaults/9* files-"$target"/etc/uci-defaults/96* files-common/etc/uci-defaults/zz*; do
			sed -e "s|/var/run/|$work/var/run/|g" -e "s|/etc/|$work/etc/|g" \
				-e 's|^\. /lib/functions.sh$|config_load() { :; }; config_foreach() { :; }|' "$file" > "$work/test"
			( set +eu; . "$work/test" )
		done
		if [ "$state" = restored ]; then
			test -f "$work/var/run/xwrt-restored"
			test ! -s "$work/writes"
		else
			test ! -f "$work/var/run/xwrt-restored"
			grep -q 'set network.wg0.disabled=' "$work/writes"
			grep -q 'set firewall.zone_wg.forward=' "$work/writes"
			grep -q 'set passwall.@global' "$work/writes"
		fi
		echo "$target $state OK"
	done
done
