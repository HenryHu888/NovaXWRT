#!/bin/sh
# Run the actual first-boot scripts with isolated paths. Pass --uci in an
# OpenWrt test guest to also apply the recorded commands with native UCI.
set -eu
cd "$(dirname "$0")/.."
mode=${1:-mock}
case "$mode" in mock) ;; --uci) command -v uci >/dev/null ;; *) exit 2 ;; esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

restore_r2() {
	cat > "$cfg/system" <<-EOF
		config system
			option hostname 'office'
		config imm_init
			option lang '1'
	EOF
	cat > "$cfg/novax_devices" <<-EOF
		config devices 'settings'
		config device 'nxdev_020000000010'
			option mac '02:00:00:00:00:10'
			option public6 '1'
			list inbound6 'both:55555'
	EOF
	cat > "$cfg/network" <<-EOF
		config interface 'lan'
			option ipaddr '192.0.2.1'
		config interface 'wan'
			option proto 'pppoe'
			option username 'test-pppoe'
			option password 'offline-only'
		config interface 'wg0'
			option proto 'wireguard'
			option disabled '0'
			option listen_port '51833'
			option private_key 'test-only'
			list addresses 'fd00:1234::1/64'
		config wireguard_wg0
			option public_key 'test-peer'
			list allowed_ips 'fd00:1234::2/128'
	EOF
	cat > "$cfg/dhcp" <<-EOF
		config dhcp 'lan'
			option ra 'disabled'
		config host
			option mac '02:00:00:00:00:10'
			option ip '192.0.2.10'
	EOF
	cat > "$cfg/firewall" <<-EOF
		config zone 'zone_wg'
			option forward 'ACCEPT'
		config rule 'custom'
			option dest_port '51833'
			option target 'ACCEPT'
	EOF
	cat > "$cfg/frpc" <<-EOF
		config conf 'common'
			option server_addr 'relay.example.org'
			option token 'test-only'
		config conf 'nas'
			option name 'nas'
			option local_port '55555'
	EOF
	cat > "$cfg/passwall" <<-EOF
		config global
			option enabled '0'
			option node 'office'
		config nodes 'office'
			option address 'proxy.example.org'
	EOF
	printf "%s\n" "config ddns-go 'config'" " option enabled '1'" > "$cfg/ddns-go"
	printf "%s\n" "config global 'global'" " option cache_size '8192'" > "$cfg/v6dns_policy"
	mkdir -p "$work/etc/ddns-go" "$work/etc/passwall/rules"
	echo 'dnsconf: []' > "$work/etc/ddns-go/config.yaml"
	echo 'nas.example.org' > "$work/etc/passwall/rules/direct_host"
}

native_uci() {
	command uci -c "$cfg" -C "$work/override" -P "$work/delta" "$@"
}

uci() {
	case "$*" in
		"-q get "*)
			if [ "$mode" = --uci ]; then native_uci "$@"; return; fi
			[ "$*" = "-q get system.@imm_init[0]" ] && grep -q '^config imm_init' "$cfg/system" || return 1
			echo imm_init
			return ;;
		"-q batch")
			cat > "$work/batch"
			cat "$work/batch" >> "$work/writes"
			if [ "$mode" = --uci ]; then native_uci "$@" < "$work/batch"; fi ;;
		*)
			echo "$*" >> "$work/writes"
			if [ "$mode" = --uci ]; then native_uci "$@"; fi ;;
	esac
}

for target in mt3600be x86_64; do
	case "$target" in mt3600be) cache=32768 ;; x86_64) cache=131072 ;; esac
	for state in fresh restored; do
		work="$tmp/$target-$state"
		cfg="$work/etc/config"
		mkdir -p "$cfg" "$work/var/run" "$work/override" "$work/delta"
		mkdir -p "$work/etc/sysctl.d"
		cp files-"$target"/etc/sysctl.d/*.conf "$work/etc/sysctl.d/"
		printf '%s\n' 'config upnpd config' > "$cfg/upnpd"
		if [ "$state" = restored ]; then
			restore_r2
			cp -R "$work/etc" "$work/before"
		else
			printf '%s\n' 'config system' 'config timeserver ntp' > "$cfg/system"
			printf '%s\n' 'config globals globals' 'config interface lan' 'config interface wan' 'config interface wan6' > "$cfg/network"
			printf '%s\n' 'config dnsmasq' 'config dhcp lan' > "$cfg/dhcp"
			echo 'config defaults' > "$cfg/firewall"
			echo 'config global global' > "$cfg/v6dns_policy"
			printf '%s\n' 'config global' 'config global_delay' 'config global_forwarding' 'config global_subscribe' > "$cfg/passwall"
		fi
		: > "$work/writes"
		for file in files-common/etc/uci-defaults/9* files-"$target"/etc/uci-defaults/96* files-common/etc/uci-defaults/zz*; do
			# 99-default-settings adds the marker after 90-system-base on a
			# clean installation. The late defaults must still run.
			if [ "$state" = fresh ] && [ "${file##*/}" = zz-novax-clock ]; then
				echo 'config imm_init' >> "$cfg/system"
			fi
			sed -e "s|/var/run/|$work/var/run/|g" -e "s|/etc/|$work/etc/|g" \
				-e 's|^\. /lib/functions.sh$|config_load() { :; }; config_foreach() { :; }|' "$file" > "$work/test"
			( set +eu; . "$work/test" )
		done
		if [ "$state" = restored ]; then
			test -f "$work/var/run/xwrt-restored"
			test ! -s "$work/writes"
			for path in "$work"/before/config/* "$work"/before/ddns-go/config.yaml "$work"/before/passwall/rules/direct_host; do
				cmp "$path" "$work/etc/${path#"$work"/before/}"
			done
			if [ "$mode" = --uci ]; then
				test "$(native_uci get novax_devices.nxdev_020000000010.public6)" = 1
				if native_uci -q get novax_devices.nxdev_020000000010.outbound6; then exit 1; fi
				if native_uci -q get novax_devices.nxdev_020000000010.native6; then exit 1; fi
				if native_uci -q show passwall | grep -q '\.novax_route='; then exit 1; fi
				test "$(native_uci get novax_devices.nxdev_020000000010.inbound6)" = both:55555
				test "$(native_uci get network.wg0.disabled)" = 0
				test "$(native_uci get network.wan.proto)" = pppoe
				test "$(native_uci get 'dhcp.@host[0].ip')" = 192.0.2.10
				test "$(native_uci get firewall.zone_wg.forward)" = ACCEPT
				test "$(native_uci get frpc.common.server_addr)" = relay.example.org
				test "$(native_uci get 'passwall.@global[0].node')" = office
				test "$(native_uci get ddns-go.config.enabled)" = 1
			fi
		else
			test ! -f "$work/var/run/xwrt-restored"
			if [ "$target" = mt3600be ]; then
				! grep -q 'system.@system.*log_file' "$work/writes" || exit 1
			else
				grep -q 'log_file=.*/tmp/system.log' "$work/writes"
			fi
			grep -q 'set network.wg0.disabled=' "$work/writes"
			grep -q 'set firewall.zone_wg.forward=' "$work/writes"
			grep -q 'set passwall.@global' "$work/writes"
			grep -q "set v6dns_policy.global.cache_size=$cache" "$work/writes"
			if [ "$mode" = --uci ]; then
				native_uci commit
				test "$(native_uci get network.lan.ipaddr)" = 10.0.0.1
				test "$(native_uci get network.wg0.disabled)" = 1
				test "$(native_uci get firewall.v6dns_in.mark)" = 0x02000000/0x02000000
				test "$(native_uci get dhcp.lan.ra)" = server
				test "$(native_uci get 'passwall.@global[0].node')" = novax_auto
				test "$(native_uci get v6dns_policy.global.cache_size)" = "$cache"
			fi
		fi
		echo "$target $state $mode OK"
	done
done
