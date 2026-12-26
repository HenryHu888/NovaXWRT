#!/bin/sh
# Exercise the installed generator with the L2 and L3 state exposed by netifd.
set -e
eval "$(sed -n '/^dhcp_add() {/,/^}/p; /^append_bool() {/,/^}/p' "$1")"
cachelocal=1
ADD_WAN_FQDN=0
config_get() {
	case "$1" in net) net=$logical ;; networkid) networkid= ;; *) exit 1 ;; esac
}
config_get_bool() { test "$3" = ignore || exit 1; _loctmp=$ignore; }
network_get_device() { ifname=$l3; test -n "$l3"; }
network_get_protocol() { proto=$mode; test -n "$mode"; }
network_get_physdev() { ifname=$l2; test -n "$l2"; }
uci_get() {
	test "$*" = "network wan pppname" || exit 1
	test -n "$pppname" && printf '%s\n' "$pppname"
}
network_get_subnet() { return 1; }
dhcp_this_host_add() { test "$3" = 0; }
xappend() { printf '%s\n' "$1"; }
check() (
	logical=$1; mode=$2; ignore=$3; l2=$4; l3=$5; pppname=${7-}
	result=$(dhcp_add "$logical" || exit 1)
	test "$result" = "${6:+--no-dhcp-interface=$6}"
)
check wan dhcp 1 eth1 eth1 eth1
check wan dhcp 1 eth1 '' eth1
check wan dhcp 1 eth1.10 '' eth1.10
check wan dhcp 1 '' '' ''
check wan dhcp 0 eth1 '' ''
check wan pppoe 1 eth1 '' pppoe-wan
check wan pppoe 1 eth1 pppoe-wan pppoe-wan
check wan pppoe 1 eth1 '' home-ppp home-ppp
check wan pppoe 1 eth1 live-ppp live-ppp other-ppp
check wan pppoe 0 eth1 '' ''
check wan static 1 eth1 '' ''
check lan static 1 br-lan '' ''
echo 'PASS dnsmasq interface exclusions (12 cases)'
