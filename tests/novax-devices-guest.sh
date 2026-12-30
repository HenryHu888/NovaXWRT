#!/bin/sh
# Sourced only after tests/guest-check.sh on the isolated seven-NIC QEMU guest.
# The static client uses eth4 on hub 0. No external backend is attached.
[ -b /dev/vdb ] && [ -f /tmp/novax-lab ] && [ -s /tmp/revision ] && [ -d /sys/class/net/eth4 ] || exit 1
[ "$(cat /sys/class/net/eth4/address)" = 02:00:00:00:20:04 ] || exit 1
step devices-boot
ubus list | grep -qx 'luci.novax_devices'
test -x /usr/sbin/bridge
test -x /usr/sbin/novax-device-apply
ip netns add manual
ip link set eth4 netns manual
ip -n manual link set lo up
ip -n manual link set eth4 up
ip -n manual addr add 10.0.0.99/24 dev eth4
ip -n manual route add default via "$gw"
for i in 5 6; do
	test "$(cat /sys/class/net/eth$i/address)" = "02:00:00:00:20:0$i"
	ip netns add "peer$i"
	ip link set "eth$i" netns "peer$i"
	ip -n "peer$i" link set lo up
	ip -n "peer$i" link set "eth$i" up
	ip -n "peer$i" addr add "10.0.0.9$i/24" dev "eth$i"
	ip -n "peer$i" route add default via "$gw"
done
cat >/tmp/lab-node.json <<'EOF'
{"inbounds":[{"type":"socks","listen":"198.51.100.1","listen_port":1081}],"outbounds":[{"type":"direct"}]}
EOF
ip netns exec isp sing-box run -c /tmp/lab-node.json >/tmp/lab-node.log 2>&1 </dev/null &
ip netns exec isp dnsmasq -k -C /dev/null --port=1053 --no-resolv --address=/#/11.0.0.1 \
	--pid-file=/tmp/lab-udp.pid --user=root >/tmp/lab-udp.log 2>&1 </dev/null &
# All DNS answers share one address, including direct-list names. Use a
# separate isolated target for forwarding so their set entries cannot leak
# into the measurement. Count both the SOCKS entrance and final HTTPS hop.
ip -n isp addr add 11.0.9.9/32 dev lo
# Count new connections, excluding delayed FINs and ACKs from a previous test.
ip netns exec isp nft add table inet lab
ip netns exec isp nft 'add chain inet lab input { type filter hook input priority filter; policy accept; }'
ip netns exec isp nft 'add rule inet lab input iifname eth3 ip daddr 198.51.100.1 tcp dport 1081 tcp flags & (syn | ack) == syn counter comment "selected"'
ip netns exec isp nft 'add rule inet lab input iifname eth3 ip daddr 11.0.9.9 tcp dport 443 tcp flags & (syn | ack) == syn counter comment "direct"'
ip netns exec isp nft 'add rule inet lab input iifname lo ip daddr 11.0.9.9 tcp dport 443 tcp flags & (syn | ack) == syn counter comment "tunnel"'
ip netns exec isp nft 'add rule inet lab input iifname eth3 ip daddr 198.51.100.1 tcp dport 1080 tcp flags & (syn | ack) == syn counter comment "default"'
ip netns exec isp nft 'add rule inet lab input iifname eth3 ip daddr 11.0.9.9 udp dport 1053 counter comment "udp-direct"'
ip netns exec isp nft 'add rule inet lab input iifname lo ip daddr 11.0.9.9 udp dport 1053 counter comment "udp-node"'
count_flow() {
	ip netns exec isp nft list chain inet lab input | awk -v rule="\"$1\"" '$NF==rule {for(i=1;i<=NF;i++) if($i=="packets") print $(i+1)}'
}
test_flow() {
	local ns=$1 label=$2 count direct tunnel selected
	step "flow-$ns-$label-dns"
	ip netns exec "$ns" dig +short +tries=1 +time=5 @"$gw" "$label.example.org" A |grep -qx '11.0.0.1'
	count=$(count_flow "$label")
	direct=$(count_flow direct)
	tunnel=$(count_flow tunnel)
	selected=$(count_flow selected)
	step "flow-$ns-$label-https"
	test "$(ip netns exec "$ns" curl --noproxy '*' -4 -s -m6 -o /dev/null -w '%{http_code}' \
		--resolve connect.rom.miui.com:443:11.0.9.9 https://connect.rom.miui.com/generate_204)" = 204
	step "flow-$ns-$label-path"
	test "$(count_flow "$label")" -gt "$count"
	if [ "$label" = direct ]; then
		test "$(count_flow tunnel)" -eq "$tunnel"
	else
		test "$(count_flow tunnel)" -gt "$tunnel"
		test "$(count_flow direct)" -eq "$direct"
	fi
	if [ "$label" != selected ]; then test "$(count_flow selected)" -eq "$selected"; fi
}
see_both() {
	for n in manual client; do ip netns exec "$n" ping -w3 -c1 "$gw"; done
	ubus -t 10 call luci.novax_devices list > /tmp/clients.json
	jsonfilter -i /tmp/clients.json -e '@.devices[@.mac="02:00:00:00:20:04"].can_target' |grep -qx true
	jsonfilter -i /tmp/clients.json -e '@.devices[@.mac="02:00:00:00:20:02"].can_target' |grep -qx true
	jsonfilter -i /tmp/clients.json -e '@.devices[@.mac="02:00:00:00:20:04"].addresses[*].ip' |grep -qx '10.0.0.99'
}
set_client() {
	local m="02:00:00:00:20:$1" status
	see_both
	ubus call luci.novax_devices policy "{\"id\":\"br-lan/$m\",\"mac\":\"$m\",\"before\":\"$2\",\"choice\":\"$3\",\"before_route\":\"${5:-follow}\",\"route\":\"${6:-follow}\"}" |
		jsonfilter -e '@.ok' |grep -qx true
	for _ in $(seq 1 160); do
		status=$(ubus call luci.novax_devices progress | jsonfilter -e '@.phase')
		[ "$status" = running ] || break
		sleep 1
	done
	if [ "$status" != "$4" ]; then
		case "$status" in restored|verify|concurrent|profile|storage|changed|stopped|conflict|running|busy|identity|missing)
			step "policy-$1-$status";; esac
		exit 1
	fi
}
test_udp() {
	local count other opposite
	count=$(count_flow "$2")
	if [ "$2" = udp-node ]; then other=udp-direct; else other=udp-node; fi
	opposite=$(count_flow "$other")
	step "flow-$1-$2"
	ip netns exec "$1" dig +short +tries=1 +time=8 -p 1053 @11.0.9.9 fixture.example.org A | grep -qx '11.0.0.1'
	test "$(count_flow "$2")" -gt "$count"
	test "$(count_flow "$other")" -eq "$opposite"
	step "$1-$2-$(($(count_flow "$2")-count))-other-0"
}
v6check() {
	step v6-aaaa
	ip netns exec client dig +short +tries=1 +time=8 @"$gw" dual.example.org AAAA |grep -qx '3fff:0:1::1'
	step v6-dynamic
	nft get element inet xwrt ipv6_allow_dyn "{ $client_mac . 3fff:0:1::1 }" >/dev/null
	step v6-forward
	ip netns exec client curl -6 -fsS -m8 -o /dev/null --resolve 'connect.rom.miui.com:443:[3fff:0:1::1]' https://connect.rom.miui.com/generate_204
}
if [ "$1" = first ]; then
	step devices-add
	uci set v6dns_policy.lab=whitelist_domain
	uci set v6dns_policy.lab.domain='dual.example.org'
	uci set v6dns_policy.lab.force_ipv6='0'
	uci commit v6dns_policy
	/usr/sbin/v6dns-policy-apply apply
	uci set passwall.labnode=nodes
	uci set passwall.labnode.type='sing-box'
	uci set passwall.labnode.protocol='socks'
	uci set passwall.labnode.address='198.51.100.1'
	uci set passwall.labnode.port='1081'
	uci set passwall.labnode.remarks='Lab'
	uci set passwall.labshunt=nodes
	uci set passwall.labshunt.type='sing-box'
	uci set passwall.labshunt.protocol='_shunt'
	uci set passwall.labshunt.remarks='LabRouting'
	uci set passwall.labshunt.shunt_group='lab'
	uci set passwall.labshunt.default_node='_direct'
	uci set passwall.labshunt.labroute='labnode'
	uci set passwall.labroute=shunt_rules
	uci set passwall.labroute.group='lab'
	uci set passwall.labroute.remarks='Fixture'
	uci set passwall.labroute.network='tcp,udp'
	uci set passwall.labroute.ip_list='11.0.9.9/32'
	uci set passwall.@global[0].acl_enable='1'
	uci set passwall.peer=acl_rule
	uci set passwall.peer.enabled='1'
	uci set passwall.peer.mode='0'
	uci set passwall.peer.remarks='Peer'
	uci set passwall.peer.interface='lan'
	uci set passwall.peer.sources='02:00:00:00:20:06'
	uci commit passwall
	/etc/init.d/passwall restart
	step devices-direct
	resolver_before=$(pidof mosdns)
	see_both
	set_client 02 inherit direct applied
	step devices-node
	set_client 04 inherit labnode applied
	test "$resolver_before" = "$(pidof mosdns)"
	passed devices-add
else
	step devices-persistent
	see_both
	passed devices-persistent
fi
step devices-flow
test "$(uci get passwall.nxdev_020000002002.mode)" = 0
test "$(uci get passwall.nxdev_020000002004.node)" = labnode
test "$(uci get passwall.@global[0].node)" = novax_auto
test "$(uci get passwall.@global_forwarding[0].ipv6_tproxy)" = 1
test_flow client direct
test_flow manual selected
test_flow peer5 default
test_flow peer6 direct
step devices-udp
test_udp client udp-direct
test_udp manual udp-node
grep -q 'passwall_socks=1' /var/run/v6dns-policy.state
if nft list chain inet passwall PSW_DNS |grep nxdev_; then exit 1; fi
passed devices-flow
if [ "$1" = first ]; then
	step devices-v6
	resolve dual.example.org
	step v6-proxy-set
	nft get element inet passwall psw_black '{ 11.0.0.1 }'
	v6check
	nft flush set inet xwrt ipv6_allow_dyn
	v6check
	uci set v6dns_policy.lab.force_ipv6='1'
	uci commit v6dns_policy
	/usr/sbin/v6dns-policy-apply apply
	step v6-forced
	ip netns exec client dig +tries=1 +time=5 @"$gw" dual.example.org A >/tmp/forced-a
	grep -q 'status: NOERROR' /tmp/forced-a
	grep -q 'ANSWER: 0,' /tmp/forced-a
	v6check
	passed devices-v6
	# The ordinary client on the same bridge must get a different answer
	# and reach the same HTTPS endpoint through its own selected node.
	step devices-fake
	test -z "$(ip -n manual -6 route show default)"
	ip netns exec manual dig +tries=1 +time=6 @"$gw" dual.example.org AAAA >/tmp/manual-aaaa
	grep -q 'status: NOERROR' /tmp/manual-aaaa
	grep -q 'ANSWER: 0,' /tmp/manual-aaaa
	fake=$(ip netns exec manual dig +short +tries=1 +time=6 @"$gw" dual.example.org A)
	case "$fake" in 198.18.*) ;; *) exit 1 ;; esac
	nft get element inet xwrt fake_allow "{ 02:00:00:00:20:04 . $fake }" >/dev/null
	nft get element inet passwall psw_fake_ready "{ $fake }" >/dev/null
	test "$fake" = "$(ip netns exec manual dig +short +tries=1 +time=6 @"$gw" dual.example.org A)"
	node_before=$(count_flow selected)
	ip netns exec manual curl -4 -fsS -m8 -o /dev/null --resolve "connect.rom.miui.com:443:$fake" https://connect.rom.miui.com/generate_204
	test "$(count_flow selected)" -gt "$node_before"
	passed devices-fake
	step devices-revoke
	step stale-1
	if client_ipv6 1 false; then exit 1; fi
	passed stale-1
	step valid-1
	client_ipv6 1/ false
	passed valid-1
	if nft get element inet xwrt public6 "{ $client_mac }" 2>/dev/null; then exit 1; fi
	if nft get element inet xwrt ipv6_allow_dyn "{ $client_mac . 3fff:0:1::1 }" 2>/dev/null; then exit 1; fi
	nft get element inet xwrt fake_allow "{ 02:00:00:00:20:04 . $fake }" >/dev/null
	test -z "$(ip -n client -6 route show default)"
	if tcp6; then exit 1; fi
	step stale-0
	if client_ipv6 0 true; then exit 1; fi
	passed stale-0
	step valid-0
	client_ipv6 0/ true
	passed valid-0
	for i in $(seq 1 15); do native_ready && break; sleep 1; done
	native_ready
	v6check
	passed devices-revoke
	step devices-shunt
	set_client 04 labnode labshunt applied
	nft add element inet passwall psw_chn '{ 11.0.9.9 }'
	test_flow manual selected
	test_udp manual udp-node
	test_flow client direct
	test_flow peer6 direct
	nft delete element inet passwall psw_chn '{ 11.0.9.9 }'
	set_client 04 labshunt labnode applied
	test_flow peer5 default
	passed devices-shunt

	# Use independent ISP-side counters, including UDP. A SOCKS direct
	# outbound would loop back on the ISP, unlike a real wire packet.
	route6() {
		see_both
		ubus -t 15 call luci.novax_devices ipv6 \
			"{\"id\":\"br-lan/$client_mac\",\"mac\":\"$client_mac\",\"before\":\"$1\",\"enabled\":true,\"ports\":[],\"dual\":$2,\"native\":$3}" |
			jsonfilter -e '@.ok' |grep -qx true
	}
	step devices-route
	# 3fff::/20 and 2001:db8::/32 are in PassWall’s reserved LAN list.
	# This global-scope test address exists only on the isolated ISP.
	target6=2001:db9:be::9
	ip -n isp -6 addr add "$target6/128" dev lo
	for tuple in wire:eth3 relay:lo; do
		for proto in tcp:443 udp:1053; do
			flags=''
			[ "$proto" != tcp:443 ] || flags='tcp flags & (syn | ack) == syn'
			ip netns exec isp nft "add rule inet lab input iifname ${tuple#*:} ip6 daddr $target6 ${proto%:*} dport ${proto#*:} $flags counter comment \"v6-${tuple%:*}-${proto%:*}\""
		done
	done
	test6() {
		local p="$1" other=wire tcp udp x y
		[ "$p" != wire ] || other=relay
		tcp=$(count_flow "v6-$p-tcp")
		udp=$(count_flow "v6-$p-udp")
		x=$(count_flow "v6-$other-tcp")
		y=$(count_flow "v6-$other-udp")
		step "devices-$p-tcp"
		ip netns exec client curl --noproxy '*' -6 -fsS -m8 -o /dev/null --resolve "connect.rom.miui.com:443:[$target6]" https://connect.rom.miui.com/generate_204
		test "$(count_flow "v6-$p-tcp")" -gt "$tcp"
		test "$(count_flow "v6-$other-tcp")" -eq "$x"
		step "devices-$p-udp"
		ip netns exec client dig -6 +short +tries=1 +time=8 -p 1053 @"$target6" fixture.example.org A |grep -qx '11.0.0.1'
		test "$(count_flow "v6-$p-udp")" -gt "$udp"
		test "$(count_flow "v6-$other-udp")" -eq "$y"
	}
	route6 1/ true false
	set_client 02 direct labnode applied follow all
	nft add element inet passwall psw_white '{ 11.0.9.9 }'
	nft add element inet passwall psw_white6 "{ $target6 }"
	test_flow client selected
	test_udp client udp-node
	test_flow peer5 direct
	test6 relay
	# Stop only the proxy in the disposable seven-NIC QEMU guest.
	step devices-full-off
	direct_before=$(count_flow direct)
	tunnel_before=$(count_flow tunnel)
	/etc/init.d/passwall stop
	nft list chain inet xwrt_psw required | grep -F "$client_mac"
	if ip netns exec client curl --noproxy '*' -4 -fsS -m2 -o /dev/null \
		--resolve connect.rom.miui.com:443:11.0.9.9 https://connect.rom.miui.com/generate_204; then exit 1; fi
	test "$(count_flow direct)" -eq "$direct_before"
	test "$(count_flow tunnel)" -eq "$tunnel_before"
	/etc/init.d/passwall start
	step devices-full-restored
	nft add element inet passwall psw_white '{ 11.0.9.9 }'
	nft add element inet passwall psw_white6 "{ $target6 }"
	test_flow client selected
	test6 relay
	passed devices-full
	step devices-native
	route6 dual/ true true
	nft get element inet xwrt native6 "{ $client_mac }"
	test6 wire
	/usr/sbin/xwrt-ipv6 sync
	/etc/init.d/firewall reload
	test6 wire
	test_flow client selected
	test_udp client udp-node
	test_flow peer6 direct
	test -z "$(ip -n manual -6 route show default)"
	route6 native/dual/ true false
	test6 relay
	passed devices-native
	step devices-split
	nft delete element inet passwall psw_white '{ 11.0.9.9 }'
	nft delete element inet passwall psw_white6 "{ $target6 }"
	set_client 02 labnode inherit applied all split
	nft add element inet passwall psw_white '{ 11.0.9.9 }'
	nft add element inet passwall psw_white6 "{ $target6 }"
	test_flow client direct
	test_udp client udp-direct
	test6 wire
	nft delete element inet passwall psw_white6 "{ $target6 }"
	nft add element inet passwall psw_black6 "{ $target6 }"
	route6 dual/ true true
	test6 wire
	test_flow client direct
	nft delete element inet passwall psw_white '{ 11.0.9.9 }'
	nft delete element inet passwall psw_black6 "{ $target6 }"
	route6 native/dual/ false false
	set_client 02 inherit direct applied split follow
	test "$(uci get passwall.@global[0].node)" = novax_auto
	passed devices-split
	step devices-rollback
	# Inject one failed postcondition in this disposable VM only.
	cp /usr/share/novax-devices/apply.uc /tmp/verify-original
	sed -i '/^function verify(m, choice, lan, expect_dns, prior, route) {/a\	if (choice == "direct" && m == "02:00:00:00:20:04") return false;' /usr/share/novax-devices/apply.uc
	set_client 04 labnode direct restored
	cp /tmp/verify-original /usr/share/novax-devices/apply.uc
	test "$(uci get passwall.nxdev_020000002004.node)" = labnode
	test_flow manual selected
	test_flow client direct
	passed devices-rollback
else
	step devices-inherit
	set_client 04 labnode inherit applied
	set_client 02 direct inherit applied
	test "$(uci -q get passwall.@global[0].acl_enable)" = 1
	test "$(uci -q get passwall.peer.sources)" = 02:00:00:00:20:06
	test_flow peer6 direct
	test_flow manual default
	test -z "$(uci -q changes passwall)"
	passed devices-inherit
fi
sync
