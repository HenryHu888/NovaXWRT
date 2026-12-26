#!/bin/sh
# Extract the exact shipped launcher. Replace only netifd input and the
# process launch, so no PPP instance or network interface is created.
set -e
proto=$1
grep -q '^ppp_generic_setup() {' "$proto"
eval "$(sed -n '/^ppp_generic_setup() {/,/^}/p' "$proto")"

json_get_vars() { :; }
json_get_var() {
	if [ "$1" = ipv6 ]; then ipv6=$mode; fi
}
uci() {
	case "$3" in
		network.wan6.proto) echo "$proto6";;
		network.wan6.device) echo "$device";;
		network.wan6.disabled) echo "$disabled";;
		network.wan6.auto) echo "$autostart";;
		*) exit 1;;
	esac
}
proto_run_command() {
	negotiated=0; dynamic=0
	for arg; do
		case "$arg" in
			+ipv6) negotiated=1;;
			AUTOIPV6=1) dynamic=1;;
		esac
	done
	test "$negotiated:$dynamic" = "$expected"
}
check() (
	unset autoipv6 ipv6
	mode=$1; proto6=$2; device=$3; disabled=$4; autostart=$5; expected=$7
	ppp_generic_setup "$6"
)
test -d /proc/sys/net/ipv6
check auto dhcpv6 @wan 0 1 wan 1:0
check '' dhcpv6 @wan 0 1 wan 1:0
check 1 dhcpv6 @wan 0 1 wan 1:0
check 0 dhcpv6 @wan 0 1 wan 0:0
check auto '' '' 0 1 wan 1:1
check auto dhcpv6 @wan 1 1 wan 1:1
check auto dhcpv6 @wan 0 0 wan 1:1
check auto dhcpv6 @other 0 1 wan 1:1
check auto dhcpv6 @wan 0 1 other 1:1
echo 'PASS PPP negotiation and DHCPv6 ownership (9 cases)'
