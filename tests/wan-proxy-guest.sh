# shellcheck shell=dash
# Included after successful fresh import and frontend checks in a disposable VM.
step policy-proxy
resolve policy.probe.audit.example.org
passed policy-proxy
step native-queues
test "$(uci get network.globals.packet_steering)" = 1
test "$(uci get irqbalance.irqbalance.enabled)" = 1
test -x /etc/rc.d/S90irqbalance
test "$(cat /proc/sys/net/core/default_qdisc)" = fq
test "$(cat /proc/sys/net/ipv4/tcp_congestion_control)" = bbr
test ! -e /etc/init.d/mtk_smp
test ! -e /lib/novax-hnat.sh
for nic in eth0 eth1; do
	set -- /sys/class/net/$nic/queues/rx-*
	step "$nic-rx-$#"
	set -- /sys/class/net/$nic/queues/tx-*
	step "$nic-tx-$#"
done
if pidof irqbalance >/dev/null;then step irqbalance-running;else step irqbalance-absent;fi
if [ -x /usr/sbin/novax-forwarding ]; then
	novax-forwarding >/tmp/diag
	grep -q 'rx-0 rps=' /tmp/diag
	grep -q 'tx-0 xps=' /tmp/diag
	grep -q 'NET_RX:' /tmp/diag
	# Only the disposable UCI directory sees the manual settings test.
	(
		mkdir -p /tmp/defaults/config /tmp/defaults/delta
		for cfg in network system irqbalance firewall v6dns_policy; do cp "/etc/config/$cfg" /tmp/defaults/config/; done
		uci() { /sbin/uci -c /tmp/defaults/config -P /tmp/defaults/delta "$@"; }
		uci set 'network.globals.packet_steering=0'
		uci set 'firewall.@defaults[0].flow_offloading=1'
		uci set irqbalance.irqbalance.enabled=0
		uci add_list irqbalance.irqbalance.banirq=37
		uci -q delete 'system.@imm_init[0].packet_steering' || true
		uci commit
		# Run the shipping scripts, excluding unrelated filesystem changes.
		sed -n '/^case .*DISTRIB_TARGET/,/^esac/p' /rom/etc/uci-defaults/99-default-settings >/tmp/defaults/99
		. /etc/openwrt_release
		( . /rom/etc/uci-defaults/96-x86-tuning )
		. /tmp/defaults/99
		test "$(uci get 'system.@imm_init[0].packet_steering')" = 1
		test "$(uci get network.globals.packet_steering)" = 0
		test "$(uci get 'firewall.@defaults[0].flow_offloading')" = 1
		test "$(uci get irqbalance.irqbalance.enabled)" = 0
		test "$(uci get irqbalance.irqbalance.banirq)" = 37
	)
	passed manual-steering
fi
passed native-queues

ip -n isp addr add 11.0.9.9/32 dev lo
ip netns exec isp dnsmasq -k -C /dev/null --port=1053 --no-resolv --address=/#/11.0.0.1 \
	--pid-file=/tmp/lab-udp.pid --user=root >/tmp/lab-udp.log 2>&1 </dev/null &
ip netns exec isp nft add table inet path
ip netns exec isp nft 'add chain inet path input { type filter hook input priority filter; policy accept; }'
for via in lo eth3; do
	for pair in tcp-443 udp-1053; do
		ip netns exec isp nft "add rule inet path input iifname $via ip daddr 11.0.9.9 ${pair%-*} dport ${pair#*-} counter comment \"$via-$pair\""
	done
	ip netns exec isp nft "add rule inet path input iifname $via ip daddr { 1.1.1.1, 8.8.8.8 } tcp dport 443 counter comment \"$via-doh\""
done
path_count() {
	ip netns exec isp nft list chain inet path input | awk -v rule="\"$1\"" '$NF==rule {for(i=1;i<=NF;i++) if($i=="packets") print $(i+1)}'
}
flows() {
	local tcp udp sock
	step "$1-default-tcp"
	tcp=$(path_count lo-tcp-443)
	udp=$(path_count lo-udp-1053)
	sock=$(attempt_packets 1080)
	test "$(ip netns exec client curl --noproxy '*' -4 -s -m10 -o /dev/null -w '%{http_code}' \
		--resolve connect.rom.miui.com:443:11.0.9.9 https://connect.rom.miui.com/generate_204)" = 204
	test "$(path_count lo-tcp-443)" -gt "$tcp"
	test "$(path_count eth3-tcp-443)" = 0
	test "$(attempt_packets 1080)" -gt "$sock"
	step "$1-default-udp"
	ip netns exec client dig +short +tries=1 +time=8 -p 1053 @11.0.9.9 fixture.example.org A | grep -qx '11.0.0.1'
	test "$(path_count lo-udp-1053)" -gt "$udp"
	test "$(path_count eth3-udp-1053)" = 0
	step "$1-via-socks-tcp-$(($(path_count lo-tcp-443)-tcp))-udp-$(($(path_count lo-udp-1053)-udp))-direct-0"
	passed "$1-data"
}
direct_count() { grep -c '^audit-direct$' /tmp/lab-https || true; }
proxy_count() { grep -c '^audit-proxy$' /tmp/lab-https || true; }
guard() {
	sleep 1
	step "$1-proxy-$(($(proxy_count)-proxy))-direct-$(($(direct_count)-direct))-wan-doh-$(path_count eth3-doh)"
	no_plaintext
	test "$(direct_count)" = "$direct"
	test "$(path_count eth3-doh)" = 0
	! grep -qx unproxied /tmp/lab-https || exit 1
	test "$(uci get passwall.@global[0].enabled)" = 1
	passed "$1-no-bypass"
}
fresh() {
	local p
	p=$(proxy_count)
	resolve "$1.probe.audit.example.org"
	test "$(proxy_count)" -gt "$p"
}
v6() {
	step "$1-v6"
	test "$(uci get passwall.@global_forwarding[0].ipv6_tproxy)" = 1
	if [ "$1" = normal ]; then
		# No client has asked XWRT about this name. A client with its
		# own resolver can already connect to the configured endpoint.
		nft get element inet xwrt ipv6_allow_dyn "{ $client_mac . 3fff:0:1::1 }" >/dev/null
		ip netns exec client ping -6 -c1 -W2 3fff:0:1::1 >/dev/null
		passed first-native-without-client-dns
	fi
	nft flush set inet xwrt ipv6_allow_dyn
	ip netns exec client dig +tries=1 +time=6 @"$gw" blocked.probe.audit.example.org AAAA >/tmp/denied
	grep -q 'status: NOERROR' /tmp/denied
	grep -q 'ANSWER: 0,' /tmp/denied
	ip netns exec client dig +noall +answer +tries=1 +time=6 @"$gw" dual.probe.audit.example.org AAAA |
		awk '$4=="AAAA" && $5=="3fff:0:1::1" && $2>0 && $2<=2 {ok=1} END {exit !ok}'
	nft get element inet xwrt ipv6_allow_dyn "{ $client_mac . 3fff:0:1::1 }" >/dev/null
	if [ "$1" = normal ]; then
		# The client can reuse the address past TTL without another lookup.
		sleep 3
		nft get element inet xwrt ipv6_allow_dyn "{ $client_mac . 3fff:0:1::1 }" >/dev/null
		ip netns exec client ping -6 -c1 -W2 3fff:0:1::1 >/dev/null
	fi
	nft list chain inet fw4 forward_lan |grep -q 'Reject-LAN-WAN-IPv6-Default'
	passed "$1-v6"
}
step exceptions
uci set passwall.testendpoint=nodes
uci set passwall.testendpoint.address=node.probe.audit.example.org
uci set passwall.testendpoint.type=sing-box
uci set passwall.testendpoint.protocol=socks
uci set passwall.testendpoint.port=1080
uci set passwall.testendpoint.remarks=Fixture
uci set passwall.testendpoint.group=unused
uci commit passwall
uci set v6dns_policy.dual=whitelist_domain
uci set v6dns_policy.dual.domain=dual.probe.audit.example.org
uci set v6dns_policy.manual=forward
uci set v6dns_policy.manual.domain=manual.probe.audit.example.org
uci set v6dns_policy.manual.match_type=full
uci set v6dns_policy.manual.target_type=custom
uci set v6dns_policy.manual.upstream=https://223.5.5.5/dns-query
uci commit v6dns_policy
# A changed configuration must invalidate the saved uplink.
if /usr/share/passwall/xwrt-ifup resume; then exit 1; fi
/etc/init.d/passwall restart
/usr/sbin/v6dns-policy-apply apply
test -s /tmp/etc/passwall/xwrt-uplink
passed changed-uplink
for host in node manual; do
	d=$(direct_count)
	ip netns exec client dig +short +tries=1 +time=6 @"$gw" "$host.probe.audit.example.org" A |grep -qx '11.0.0.2'
	test "$(direct_count)" -gt "$d"
	passed "$host-exact"
done
sleep 1
direct=$(direct_count)
proxy=$(proxy_count)
fresh child.node
fresh child.manual
v6 normal
fresh cached
flows normal
guard normal
test "$(path_count lo-doh)" -gt 0

step upstream-down
rm -f /tmp/doh-online
denied=$(grep -c '^offline-doh$' /tmp/lab-https || true)
resolve cached.probe.audit.example.org
for i in 1 2 3; do
	ip netns exec client dig +tries=1 +time=8 @"$gw" "down-$i.probe.audit.example.org" A >/tmp/dnsdown
	grep -q 'status: SERVFAIL' /tmp/dnsdown
	step "down-$i-servfail"
done
test "$(grep -c '^offline-doh$' /tmp/lab-https)" -gt "$denied"
guard outage
touch /tmp/doh-online
fresh down-1
fresh recovered
guard recovery

services() {
	frontend_pid || return 1
	for proc in mosdns sing-box chinadns-ng; do pidof "$proc" || return 1; done
}
before=$(services)
missed=0
for cycle in 1 2; do
	step "cycle-$cycle-down"
	ifdown wan
	sleep 2
	if ip -4 route |grep -q '^default'; then exit 1;fi
	probe() {
		local status
		if ip netns exec client dig +tries=1 +time=3 @"$gw" "$1.probe.audit.example.org" A >/tmp/answer; then
			if grep -q 'status: SERVFAIL' /tmp/answer; then status=servfail
			elif grep -Eq '[[:space:]]A[[:space:]]+11\.0\.0\.1$' /tmp/answer; then status=ok
			else step "cycle-$cycle-wrong-answer"; exit 1;fi
		elif grep -Eq 'timed out|no servers could be reached' /tmp/answer;then status=timeout
		else status=transport-error;fi
		step "cycle-$cycle-$1-$status"
		case "$1" in
			cached) test "$status" = ok ;;
			offline-*) test "$status" != ok ;;
			resume-*) if [ "$route" = up ] && [ "$status" != ok ]; then missed=$((missed + 1)); fi ;;
		esac
	}
	probe cached
	probe "offline-$cycle"
	# Wall clocks may be corrected by NTP. Measure the completed responses
	# from ifup with guest monotonic uptime, including all failed probes.
	uptime_cs() { awk '{printf "%.0f", $1 * 100}' /proc/uptime; }
	started=$(uptime_cs)
	ifup wan
	available=0
	for i in $(seq 1 15); do
		if ip -4 route show default | grep -q '^default'; then
			route=up
			available=$((available + 1))
		else
			route=down
		fi
		step "route-$cycle-$i-$route"
		probe "resume-$cycle-$i"
		step "elapsed-$cycle-$i-cs-$(($(uptime_cs)-started))"
		sleep 1
	done
	test "$available" -gt 0
	for i in $(seq 1 100); do
		if agent wan && agent proxy && isp_ready && ! busybox pgrep -f '/etc/ini[t].d/passwall restart' >/dev/null; then break;fi
		sleep 1
	done
	agent proxy
	isp_ready
	local_resolver
	step "continuity-$cycle"
	test "$(services)" = "$before"
	passed "continuity-$cycle"
	for i in 1 2 3 4 5; do fresh "post-$cycle-$i";done
	v6 "post-$cycle"
	guard "post-$cycle"
	flows "post-$cycle"
done
step "route-up-misses-$missed"
test "$missed" = 0
no_plaintext
step policy-roundtrip
fresh reverse
uci set 'passwall.@global[0].enabled=0'
uci commit passwall
/etc/init.d/passwall restart
/usr/sbin/v6dns-policy-apply sync
ip netns exec client dig +short +tries=1 +time=8 @"$gw" reverse.probe.audit.example.org A | grep -qx '11.0.0.2'
test "$(direct_count)" -gt "$direct"
uci set 'passwall.@global[0].enabled=1'
uci commit passwall
/etc/init.d/passwall restart
/usr/sbin/v6dns-policy-apply sync
direct=$(direct_count)
fresh reverse
guard reactivated
passed policy-roundtrip
passed wan-proxy
