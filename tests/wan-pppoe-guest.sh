# shellcheck shell=dash
# IPCP DNS hints must remain inactive, outside the system resolver.
step ppp-peer
cat >/tmp/peer.options <<'EOF'
noauth
nodefaultroute
noipdefault
ms-dns 192.0.2.1
ms-dns 198.51.100.1
+ipv6
ipv6 ::1,::2
ipv6cp-accept-remote
mtu 1492
mru 1492
ip-up-script /bin/true
ip-down-script /bin/true
ipv6-up-script /bin/true
ipv6-down-script /bin/true
EOF
ip netns exec isp /tmp/pppoe-server -F -k -I eth3 -L 192.0.2.1 -R 192.0.2.32 -N 4 \
	-O /tmp/peer.options >/tmp/peer-log 2>&1 </dev/null &
peer=$!
sleep 1
kill -0 "$peer"
passed ppp-peer

step ppp-apply
resolver=$(pidof mosdns)
method apply '{"wan_mode":"pppoe","pppoe_user":"fixture","pppoe_pass":"fixture"}' | grep -q '"ok": true'
sleep 3
phase applied
test "$(uci get network.wan.proto)" = pppoe
test "$(uci get network.wan.peerdns)" = 0
test "$(uci get network.wan6.peerdns)" = 0
test "$(uci get network.wan6.device)" = '@wan'
passed ppp-apply

ppp_ready() {
	ip -4 route | grep -q '^default .* dev pppoe-wan' &&
		ip -4 addr show dev pppoe-wan | grep -q 'inet 192\.0\.2\.3[2-5][ /]' &&
		ip -6 addr show dev pppoe-wan | grep -q 'inet6 fe80:' &&
		test "$(busybox pgrep -f '[o]dhcp6c .*pppoe-wan' | wc -l)" = 1 &&
		agent wan && isp_ready
}

ppp6_ready() {
	ip -6 addr show dev pppoe-wan | grep -q 'inet6 3fff:0:2:.*/128 ' &&
		ip -6 route show default | grep -q 'dev pppoe-wan' && agent ipv6
}

wired_ready() {
	ip -4 route | grep -q '^default .* dev eth1' && agent wan && agent ipv6 && isp_ready
}

fresh_queries() {
	for i in 1 2 3 4 5 6; do
		resolve "$1-$i.audit.example.org"
	done
}

for cycle in 1 2; do
	step "ppp-dial-$cycle"
	if [ "$cycle" = 2 ]; then
		ifdown wan
		for i in $(seq 1 30); do
			test -d /sys/class/net/pppoe-wan || break
			sleep 1
		done
		test ! -d /sys/class/net/pppoe-wan
		ifup wan
	fi
	wait_stable ppp_ready
	grep -qx 'no-dhcp-interface=pppoe-wan' /var/etc/dnsmasq.conf.*
	if [ "$cycle" = 1 ]; then frontend=$(frontend_pid); fi
	test -n "$frontend"
	test "$(cat /sys/class/net/pppoe-wan/mtu)" = 1492
	test "$(ip -4 route | grep -c ^default)" = 1
	if ubus list network.interface.wan_6 | grep -Fxq network.interface.wan_6; then exit 1; fi
	passed "ppp-dial-$cycle"

	step "ppp-dns-$cycle"
	busybox pgrep -f '[p]ppd .*usepeerdns noresolvconf' >/dev/null
	hints=$(ubus call network.interface.wan status | jsonfilter -e '@.inactive["dns-server"][*]')
	echo "$hints" | grep -Fxq '192.0.2.1'
	echo "$hints" | grep -Fxq '198.51.100.1'
	test -z "$(ubus call network.interface.wan status | jsonfilter -e '@["dns-server"][*]')"
	if grep -q '^nameserver ' /tmp/resolv.conf.d/resolv.conf.auto; then exit 1; fi
	test ! -s /tmp/resolv.conf.ppp
	test "$(uci get dhcp.@dnsmasq[0].noresolv)" = 1
	local_resolver
	fresh_queries "ppp-$cycle"
	dig +tcp +short +tries=1 +time=5 @127.0.0.1 "router-$cycle.audit.example.org" A | grep -Fxq 11.0.0.1
	test "$frontend" = "$(frontend_pid)"
	test "$resolver" = "$(pidof mosdns)"
	no_plaintext
	passed "ppp-dns-$cycle"

	step "ppp6-$cycle"
	dev=$(ip -n isp -o link | awk -F': ' '$2 ~ /^ppp[0-9]+$/ {print $2; exit}')
	test -n "$dev"
	ip -n isp -6 addr add 3fff:0:2::1/64 dev "$dev"
	wait_stable ppp6_ready
	grep -Fq '3fff:0:2:' /tmp/lab.leases
	ping6 -I pppoe-wan -w3 -c1 3fff:0:2::1
	ip netns exec client dig +short +tries=1 +time=4 @3fff:0:2::1 "ppp6-$cycle.audit.example.org" A |
		grep -Fxq 11.0.0.1
	local_resolver
	no_plaintext
	passed "ppp6-$cycle"
done

step ppp-back-dhcp
method apply '{"wan_mode":"dhcp"}' | grep -q '"ok": true'
sleep 3
phase applied
wait_stable wired_ready
test ! -d /sys/class/net/pppoe-wan
test "$(uci get network.wan.proto)" = dhcp
local_resolver
fresh_queries back-wired
test "$resolver" = "$(pidof mosdns)"
no_plaintext
passed ppp-back-dhcp
