#!/bin/sh
# Runs only on the synthetic router in tests/isolated-x86.py.
set -eu
[ -f /tmp/novax-lab ] && [ -b /dev/vdb ] || exit 1
admin=$(cat /tmp/novax-lab)
profile=$(cat /tmp/profile)
scenario=$(cat /tmp/scenario)
# Both the path and query use lowercase s. The ISP accepts this exact query only.
subscription='subscribe/%E6%B5%8B%E8%AF%95?source=tests&format=clash&name=a%2Bb%2Fc%3D%26demo&flag=1'
method() { ubus call luci.onboarding "$@"; }
phase() {
	for i in $(seq 1 150); do
		p=$(method progress | jsonfilter -e '@.phase') || { step progress-unavailable; exit 1; }
		case "$p" in running|idle) sleep 1;; *) break;; esac
	done
	if [ "$p" != "$1" ]; then
		case "$p" in
			ready|offline|dns|internet|applied|running|idle|failed|import_failed|start_failed|enabled|\
			reload_failed|concurrent|busy|storage|restore_failed)
				step "$(echo "$1-$p" | tr '_' '-')-doh-$(grep -c '^doh' /tmp/lab-https 2>/dev/null || true)" ;;
		esac
		exit 1
	fi
}
login_ok() {
	ubus call session login "{\"username\":\"root\",\"password\":\"$admin\"}" | grep -q '"ubus_rpc_session"'
}
agent() {
	method overview | grep -q "\"$1\": true"
}
frontend_pid() {
	# The pidfile contains PID 1 inside ujail. Ask the supervisor instead.
	ubus call service list '{"name":"dnsmasq"}' | jsonfilter -e '@.dnsmasq.instances.*.pid'
}
checknet() {
	method check_network | grep -q '"ok": true'
	phase "$1"
}
resolve() {
	test "$(ip netns exec client dig +short +tries=1 +time=4 @"$gw" "$1" A)" = "${2:-11.0.0.1}"
}
hot_answers() {
	for name in connect.rom.miui.com cp.cloudflare.com; do
		ip netns exec client dig +tries=1 +time=5 @"$gw" "$name" A +noall +answer |
			awk '$4=="A" && $5=="11.0.0.2" && $2>0 {ok=1} END{exit !ok}' || return 1
	done
}
passed() { printf '\nLAB_PASS %s\n' "$1" >/dev/console; }
step() { printf '\nLAB_STEP %s\n' "$1" >/dev/console; }

step boot
for pair in client:eth2 isp:eth3; do
	ns=${pair%:*}; dev=${pair#*:}
	ip netns add "$ns"
	ip link set "$dev" netns "$ns"
	ip -n "$ns" link set lo up
	ip -n "$ns" link set "$dev" up
done
# procd can acknowledge restart before the new crond has exec'd.
# Still require a live process and a future deadline before the job runs.
wait_for_crond() {
	local n
	for n in 1 2 3; do
		pidof crond && return 0
		sleep 1
	done
	pidof crond
}

step boot-services
# The serial console can precede both first-boot defaults and DNS startup.
i=0
until grep -q '^ok ' /var/run/v6dns-policy.state 2>/dev/null && ubus list | grep -Fxq 'luci.onboarding'; do
	test "$i" -lt 180
	if [ "$((i % 30))" -eq 0 ]; then step "boot-wait-$i"; fi
	sleep 1
	i=$((i+1))
done
passed boot-services
step boot-defaults
test -d /sys/firmware/efi
test "$(uci -q get passwall.novax_auto.protocol)" = _urltest
test "$(uci get passwall.@global_forwarding[0].ipv6_tproxy)" = 1
test "$(uci get passwall.@global_forwarding[0].udp_proxy_drop_ports)" = 443
test "$(cat /etc/xwrt_version)" = "$(cat /tmp/revision)"
test "$(uci get network.wan.device)" = eth1
step boot-dns
local_resolver() {
	test ! -L /tmp/resolv.conf &&
		awk '$1=="nameserver" {
			if ($2=="127.0.0.1") loop=1
			else if ($2!="::1") wrong=1
		} END { exit !(loop && !wrong) }' /etc/resolv.conf
}
local_resolver
test "$(uci get network.wan.peerdns)" = 0
test "$(uci get network.wan6.peerdns)" = 0
step ntp
test "$(uci -q get system.ntp.server)" = '203.107.6.88 162.159.200.1 162.159.200.123'
passed boot
if [ "$1" = first ]; then
	step offline
	test "$(uci get onboarding.config.completed)" = 0
	test "$(uci get passwall.@global[0].enabled)" = 0
	# The ISP's dnsmasq supplies IA_NA only. Use odhcp6c's USERPREFIX
	# input for the routed /60. Leave LAN allocation and RA to the image.
	uci add_list network.wan6.ip6prefix='3fff:0:20::/60'
	uci commit network
	method apply "{\"wan_mode\":\"dhcp\",\"admin_password\":\"$admin\"}" | grep -q '"ok": true'
	sleep 3
	phase applied
	login_ok
	checknet offline
	method subscribe_passwall '{"url":"https://fixture.example.org/bad"}' | grep -q '"error": "offline"'
	passed offline
else
	step persistent
	test "$(uci get onboarding.config.completed)" = 1
	test "$(uci get network.wan.proto)" = dhcp
	test "$(uci get passwall.@global[0].enabled)" = 1
	test -n "$(uci get passwall.sub_novax.md5)"
	test "$(uci get passwall.sub_novax.domain_resolver)" = disable
	test "$(uci get passwall.sub_novax.url)" = "https://fixture.example.org/$subscription"
	login_ok
	touch /tmp/doh-online
	# Wait for the asynchronous PassWall boot before a second WAN event.
	for i in $(seq 1 120); do
		test -f /var/lock/passwall_ready.lock && agent proxy && break
		sleep 1
	done
	test -f /var/lock/passwall_ready.lock
	agent proxy
	passed persistent
fi

step management-tls
test "$(uci get uhttpd.main.redirect_https)" = 1
ucode -e 'let key = require("fs").lstat("/etc/uhttpd.key"); assert(key.type == "file" && (key.mode & 07777) == 0600);'
openssl x509 -inform DER -in /etc/uhttpd.crt -out /tmp/router.pem
if [ "$1" = first ]; then
	sha256sum /etc/uhttpd.crt >/etc/lab-cert.sha256
else
	sha256sum -c /etc/lab-cert.sha256
fi
web() {
	curl -q --noproxy '*' --cacert /tmp/router.pem --resolve xwrt.lan:443:127.0.0.1 "$@"
}
test "$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' http://127.0.0.1/cgi-bin/luci/)" = '307 https://127.0.0.1/cgi-bin/luci/'
base=https://xwrt.lan/cgi-bin/luci
web -fsS https://xwrt.lan/luci-static/vantage/logo.svg | cmp - /www/luci-static/vantage/logo.svg
passed management-tls
step luci
test "$(web -sc /tmp/cookies -o /tmp/login -w '%{http_code}' -d "luci_username=root&luci_password=$admin" "$base/")" = 302
for entry in status/overview:status/index 'status/overview?details=1:status/details' system/onboarding:onboarding/index network/v6dns_policy/status:v6dns_policy/status network/network:network/interfaces network/novax-devices:novax_devices/index; do
	web -fsS -b /tmp/cookies -H 'Accept-Language: zh-CN' -o /tmp/html "$base/admin/${entry%:*}"
	grep -Fq '/luci-static/vantage/vantage.css' /tmp/html
	if grep -Fq 'novax.css' /tmp/html; then exit 1; fi
	grep -Fq "instantiateView('${entry#*:}')" /tmp/html
done
step luci-assets
version="$(cat /etc/xwrt_version)-$(ucode -e 'print(require("fs").stat("/lib/apk/db/installed").mtime)')"
grep -Fq "luci.js?v=$version" /tmp/html
catalog="/cgi-bin/luci/admin/translations/zh-cn?v=$version"
grep -Fq "$catalog" /tmp/html
web -fsS -b /tmp/cookies -H 'Accept-Language: en' -H 'Accept-Encoding: gzip' \
	-D /tmp/h -o /tmp/plain "$base/admin/translations/en?v=$version"
if grep -iq '^content-encoding:' /tmp/h; then exit 1; fi
grep -Fxq 'window.TR={};' /tmp/plain
for path in "$catalog" "/luci-static/vantage/vantage.css?v=$version" \
	"/luci-static/resources/menu-vantage.js?v=$version" "/luci-static/resources/cbi.js?v=$version"; do
	web -fsS -b /tmp/cookies -H 'Accept-Language: zh-CN' -H 'Accept-Encoding: gzip;q=0, deflate' \
		-D /tmp/h -o /tmp/plain "https://xwrt.lan$path"
	if grep -iq '^content-encoding:' /tmp/h; then exit 1; fi
	web -fsS -b /tmp/cookies -H 'Accept-Language: zh-CN' -H 'Accept-Encoding: br, gzip, deflate' \
		-D /tmp/h -o /tmp/page.gz "https://xwrt.lan$path"
	grep -iq '^content-encoding: gzip' /tmp/h
	grep -iq '^vary: Accept-Encoding' /tmp/h
	grep -iq '^cache-control: private, max-age=86400' /tmp/h
	test "$(wc -c </tmp/page.gz)" -lt "$(wc -c </tmp/plain)"
	gzip -dc /tmp/page.gz | cmp - /tmp/plain
	if [ "$path" = "$catalog" ]; then
		grep -q '^window.TR={' /tmp/plain
	else
		etag=$(awk 'tolower($1) == "etag:" {print $2}' /tmp/h | tr -d '\r')
		test -n "$etag"
		test "$(web -sS -m 10 -H 'Accept-Encoding: gzip' -H "If-None-Match: $etag" \
			-o /dev/null -w '%{http_code}' "https://xwrt.lan$path")" = 304
		test "$(web -sS -m 10 -H 'Accept-Encoding: identity' -H "If-Match: $etag" \
			-o /dev/null -w '%{http_code}' "https://xwrt.lan$path")" = 412
	fi
done
rm -f /tmp/h /tmp/plain /tmp/page.gz
passed luci-assets
web -fsS -o /tmp/html https://xwrt.lan/luci-static/resources/novax.css
grep -Fq '.nx-app' /tmp/html
web -fsS -o /tmp/html https://xwrt.lan/luci-static/resources/novax.js
grep -Fq 'novax.css' /tmp/html
rm -f /tmp/cookies /tmp/html /tmp/login
passed luci

step isp
if [ "$profile" = wan-resume ]; then
	grep -qx 'no-dhcp-interface=eth1' /var/etc/dnsmasq.conf.*
	frontend=$(frontend_pid)
	test -n "$frontend"
fi
ip -n isp addr add 198.51.100.1/24 dev eth3
ip -n isp -6 addr add 3fff:0:1::1/64 dev eth3
# Mock endpoints exist exclusively on the isolated ISP loopback. dnsmasq
# deliberately returns a global-form address so rebind protection stays on.
for addr in 11.0.0.1 11.0.0.2 223.5.5.5 1.12.12.12 1.1.1.1 8.8.8.8; do
	ip -n isp addr add "$addr/32" dev lo
done
mkdir -p /etc/netns/isp
echo 'nameserver 198.51.100.1' >/etc/netns/isp/resolv.conf
if [ "$1" = first ]; then
	# Install the private fixture CA in the disposable guest. Go snapshots
	# system roots at resolver startup. Reload it after changing the trust
	# store, before any ISP path exists. No reload is needed on reboot.
	cat /tmp/test.crt >>/etc/ssl/certs/ca-certificates.crt
	/etc/init.d/mosdns restart
fi
ttlopt=
if [ "$scenario" = hot ]; then
	ttlopt='--local-ttl=300 --address=/connect.rom.miui.com/cp.cloudflare.com/11.0.0.2'
fi
isp_config=/dev/null
if [ "$profile" = wan-pppoe ]; then
	isp_config=/tmp/peer-dhcp6.conf
	printf '%s\n' 'interface=ppp*' 'dhcp-range=::210,::240,constructor:ppp*,64,1h' >"$isp_config"
fi
ip netns exec isp dnsmasq -k -C "$isp_config" --interface=eth3 --no-resolv \
	$ttlopt \
	--dhcp-range=198.51.100.10,198.51.100.50,255.255.255.0,1h --dhcp-option=6,198.51.100.1 \
	--address=/#/11.0.0.1 --address=/#/3fff:0:1::1 --enable-ra --dhcp-range=::100,::200,constructor:eth3,64,1h \
	--pid-file=/tmp/lab.pid --dhcp-leasefile=/tmp/lab.leases --user=root >/tmp/lab-dnsmasq 2>&1 </dev/null &
ip netns exec isp nft add table inet audit
ip netns exec isp nft 'add chain inet audit input { type filter hook prerouting priority raw; policy accept; }'
ip netns exec isp nft 'add rule inet audit input iifname eth3 meta l4proto { tcp, udp } th dport { 53, 853 } counter'
ip netns exec isp nft 'add rule inet audit input iifname lo ip daddr { 1.1.1.1, 8.8.8.8 } meta l4proto { tcp, udp } th dport { 53, 853 } counter'
ip netns exec isp nft 'add rule inet audit input iifname eth3 ip daddr { 1.1.1.1, 8.8.8.8 } meta l4proto { tcp, udp } th dport 443 counter'
no_plaintext() {
	test "$(ip netns exec isp nft list chain inet audit input | grep -c 'counter packets 0 bytes 0')" = 3
}
if [ "$profile" = bench-flow ]; then
	ip -n isp addr add 11.0.9.9/32 dev lo
	ip netns exec isp /tmp/mock-isp flow-origin >/tmp/lab-https 2>&1 </dev/null &
else
	ip netns exec isp /tmp/mock-isp >/tmp/lab-https 2>&1 </dev/null &
fi
if [ "$profile" = wan-proxy ]; then
	cp /usr/bin/sing-box /tmp/ispbox
	echo '{"inbounds":[{"type":"socks","listen":"198.51.100.1","listen_port":1080}],"outbounds":[{"type":"direct"}]}' >/tmp/ispbox.json
	ip netns exec isp /tmp/ispbox run -c /tmp/ispbox.json >/tmp/lab-socks 2>&1 </dev/null &
else
	ip netns exec isp microsocks -i 198.51.100.1 -p 1080 >/tmp/lab-socks 2>&1 </dev/null &
fi
sleep 1
ifup wan
ifup wan6
# The routed USERPREFIX lets the first RA raise wan6 before dnsmasq
# assigns IA_NA. The bound event then replaces that provisional state.
isp_lease_ready() {
	ip -6 -o addr show dev eth1 scope global | awk '
		$4 ~ /^3fff:0:1:.*\/128$/ && !/tentative|deprecated|dadfailed/ { ready=1 }
		END { exit !ready }'
}
for i in $(seq 1 75); do
	if agent wan && agent ipv6 && agent dns &&
		ip -6 route show default |grep -q '^default' && isp_lease_ready; then break; fi
	sleep 1
done
step isp-address
isp_lease_ready
step isp-wan
agent wan
step isp-v6
agent ipv6
step isp-dns
agent dns
step isp-routes
test "$(ip -4 route |grep -c ^default)" = 1
test "$(ip -6 route |grep -c ^default)" = 1
step isp-resolver
isp_ready() {
	grep -Fq 'https://dns.alidns.com/dns-query' /var/etc/mosdns-v6dns.yaml &&
		! grep -q 'udp://' /var/etc/mosdns-v6dns.yaml &&
		! busybox pgrep -f '[v]6dns-policy-apply (sync|apply)' >/dev/null &&
		agent dns
}
if [ "$profile" = wan-resume ]; then
	. /tmp/profile.sh
	exit 0
fi
# A WAN trigger can start between two observations.
wait_stable() {
	local tries=90 stable=0
	while [ "$tries" -gt 0 ]; do
		if "$@"; then
			[ "$stable" = 0 ] || return 0
			stable=1
		else
			stable=0
		fi
		tries=$((tries-1))
		sleep 1
	done
	return 1
}
wait_stable isp_ready
passed isp
if [ "$1" = reboot ]; then
	# Observe the actual hotplug worker without taking its lock.
	step wan-reload
	wan_ready() {
		test -f /var/lock/passwall_ifup.lock || return 1
		if busybox pgrep -f '/etc/ini[t].d/passwall restart' >/dev/null; then return 1; fi
		agent proxy && pidof sing-box >/dev/null &&
			nft list chain inet passwall PSW_MANGLE |grep 'comment "默认"' |grep -q tproxy
	}
	for i in $(seq 1 120); do
		wan_ready && break
		sleep 1
	done
	wan_ready
	passed wan-reload
fi
step dhcp
ip netns exec client udhcpc -n -t4 -T3 -q -i eth2 -s /tmp/dhcp.sh
gw=$(uci get network.lan.ipaddr)
ip netns exec client ping -w3 -c1 "$gw"
step lan-management
ip netns exec client dig +short +tries=1 +time=3 @"$gw" xwrt.lan A | grep -Fxq "$gw"
ip netns exec client curl --cacert /tmp/router.pem -fsS "https://$gw/luci-static/vantage/logo.svg" | cmp - /www/luci-static/vantage/logo.svg
passed lan-management
step dhcp-dns
for i in $(seq 1 10); do resolve example.org && break; sleep 1; done
resolve example.org
test -z "$(ip netns exec client dig +short +tries=1 +time=2 @"$gw" example.org AAAA)"
step dhcp-https
test "$(ip netns exec client curl -4 -s -m6 -o /dev/null -w '%{http_code}' --resolve connect.rom.miui.com:443:11.0.0.1 https://connect.rom.miui.com/generate_204)" = 204
passed dhcp
step directed-ra
client_mac=02:00:00:00:20:02
link_local() {
	ip -6 -o addr show dev "$1" scope link | awk '!/deprecated|tentative/ {split($4,a,"/");print a[1];exit}'
}
ip -n isp -6 route replace 3fff:0:20::/60 via "$(link_local eth1)" dev eth3
test "$(jsonfilter -i /var/run/xwrt-ipv6.json -e '@.pd')" = '3fff:0:20::/60'
test "$(jsonfilter -i /var/run/xwrt-ipv6.json -e '@.ra')" = true
ip netns exec client ping -6 -w4 -c1 "$(link_local br-lan)%eth2"
client_ipv6() {
	ubus -t 15 call luci.novax_devices list >/dev/null
	ubus -t 15 call luci.novax_devices ipv6 \
		"{\"id\":\"br-lan/$client_mac\",\"mac\":\"$client_mac\",\"before\":\"$1\",\"enabled\":$2,\"ports\":${3:-[]}}" |
		jsonfilter -e '@.ok' |grep -qx true
}
native_ready() {
	ip -n client -6 route show default |grep -q '^default' &&
		ip -n client -6 -o addr show dev eth2 |grep '3fff:0:20:' |grep -qvE 'deprecated|tentative'
}
if [ "$1" = first ]; then
	ip -n client -6 addr show dev eth2 |grep -q 'fd00:3600:be:'
	test -z "$(ip -n client -6 route show default)"
	if ip -n client -6 addr show dev eth2 |grep -q '3fff:'; then exit 1; fi
	client_ipv6 0/ true
fi
for i in $(seq 1 15); do native_ready && break; sleep 1; done
native_ready
nft get element inet xwrt public6 "{ $client_mac }" >/dev/null
passed directed-ra
if [ "$profile:$scenario:$1" = base:fresh:first ]; then
	step inbound6
	client_ipv6 1/ true '["both:55555"]'
	prefix=$(jsonfilter -i /var/run/xwrt-ipv6.json -e '@.prefix')
	nas="${prefix%/64}abcd:1234"
	# Model an existing, quiet SLAAC address. No DAD, client traffic or ping.
	ip -n client -6 addr add "$nas/64" dev eth2 nodad
	ip netns exec client dnsmasq -k -C /dev/null --no-resolv --no-hosts --port=55555 \
		--pid-file=/tmp/inbound6.pid --address=/test.invalid/192.0.2.7 >/tmp/inbound6.log 2>&1 &
	nas_pid=$!
	inbound_query() {
		ip netns exec isp dig -6 +short +tries=1 +time=1 -p 55555 "@$nas" test.invalid A "$1" |
			grep -qx '192.0.2.7'
	}
	inbound_grant() {
		nft get element inet xwrt inbound6 "{ $nas . $1 . 55555 }" >/dev/null 2>&1
	}
	inbound_ready() {
		ip -6 neigh show to "$nas" dev br-lan | grep -q "$client_mac REACHABLE" &&
			inbound_grant tcp && inbound_grant udp
	}
	sleep 1
	test -z "$(ip -6 neigh show to "$nas" dev br-lan)"
	if inbound_query +notcp; then exit 1; fi
	for i in $(seq 1 10); do inbound_ready && break; sleep 1; done
	inbound_ready
	inbound_query +tcp
	inbound_query +notcp
	ip -6 neigh del "$nas" dev br-lan
	for i in $(seq 1 5); do inbound_ready && break; sleep 1; done
	inbound_ready
	inbound_query +tcp
	ip -6 neigh replace "$nas" dev br-lan lladdr 02:00:00:00:20:04 nud reachable
	for i in $(seq 1 5); do inbound_grant tcp || break; sleep 1; done
	if inbound_grant tcp || inbound_grant udp; then exit 1; fi
	client_ipv6 1/both:55555 true
	kill "$nas_pid"
	ip -n client -6 addr del "$nas/64" dev eth2
	ip -6 neigh del "$nas" dev br-lan
	passed inbound6
fi
case "$profile" in
	bench-*) . /tmp/profile.sh; measure direct ;;
esac
step local-dns
test "$(uci get dhcp.@dnsmasq[0].noresolv)" = 1
test "$(cat /proc/sys/net/core/rmem_default)" = 1048576
grep -qx 'dns-forward-max=512' /var/etc/dnsmasq.conf.*
local_resolver
local_answer() {
	ip netns exec client dig +short +tries=1 +time=3 @"$gw" "$(uci get system.@system[0].hostname).lan" A | grep -Fxq "$gw"
}
local_answer
if [ "$profile" = base ] && [ "$scenario" = fresh ] && [ "$1" = first ]; then
	step resolver-stop
	auto=/tmp/resolv.conf.d/resolv.conf.auto
	cp "$auto" /tmp/previous-resolvers
	echo 'nameserver 198.51.100.1' >"$auto"
	/etc/init.d/dnsmasq stop
	local_resolver
	if dig +tries=1 +time=1 stopped.example.org A >/dev/null; then exit 1; fi
	no_plaintext
	/etc/init.d/dnsmasq start
	mv /tmp/previous-resolvers "$auto"
	for i in $(seq 1 10); do local_answer && break; sleep 1; done
	local_answer
	local_resolver
	no_plaintext
	passed resolver-stop
fi
dot_guard() {
	for addr in 198.51.100.1 3fff:0:1::1 8.8.8.8; do
		for mode in +tcp +notcp; do
			if dig "$mode" +tries=1 +time=1 @"$addr" -p 853 guard.example.org A >/dev/null; then exit 1; fi
			if ip netns exec client dig "$mode" +tries=1 +time=1 @"$addr" -p 853 guard.example.org A >/dev/null; then exit 1; fi
		done
	done
	no_plaintext
}
step dns-redirect
for addr in 198.51.100.1 3fff:0:1::1 8.8.8.8; do
	for mode in +tcp +notcp; do
		# Raw ISP returns a nonempty AAAA. A blocked packet alone is not a pass.
		ip netns exec client dig "$mode" +tries=1 +time=4 @"$addr" not-listed.example.org AAAA >/tmp/read-aaaa
		grep -q 'status: NOERROR' /tmp/read-aaaa
		grep -q 'ANSWER: 0,' /tmp/read-aaaa
		if dig "$mode" +tries=1 +time=2 @"$addr" guard.example.org A >/dev/null; then exit 1; fi
	done
done
no_plaintext
passed dns-redirect

if [ "$profile" = wan-pppoe ]; then
	. /tmp/profile.sh
	exit 0
fi

if [ "$1" = first ]; then
	step direct-encrypted
	resolve direct.audit.example.org
	grep -qx audit-direct /tmp/lab-https
	if grep -qx audit-proxy /tmp/lab-https; then exit 1; fi
	no_plaintext
	passed direct-encrypted
	if [ "$profile" = wan-proxy ]; then
		ip netns exec client dig +short +tries=1 +time=6 @"$gw" policy.probe.audit.example.org A | grep -qx '11.0.0.2'
		passed policy-direct
	fi
	step firewall
	test "$(uci get dhcp.@dnsmasq[0].rebind_protection)" = 1
	ip -n client -6 route |grep -q ^default
	tcp6() {
		ip netns exec client curl -6 -fsS -m4 -o /dev/null --resolve 'connect.rom.miui.com:443:[3fff:0:1::1]' https://connect.rom.miui.com/generate_204
	}
	if tcp6; then exit 1; fi
	nft list chain inet xwrt lan6 |grep -Eq '^[[:space:]]+counter packets [1-9].* drop'
	nft list chain inet fw4 forward_lan |grep -q 'Reject-LAN-WAN-IPv6-Default'
	ip netns exec isp nft 'add rule inet audit input iifname eth3 ip6 saddr 3fff:0:20::/60 tcp dport 443 counter comment "native"'
	nft add element inet xwrt ipv6_allow_static '{ 3fff:0:1::1 }'
	tcp6
	ip netns exec isp nft list chain inet audit input |grep -Eq 'packets [1-9].*"native"'
	nft list chain inet fw4 forward_lan |grep 'Authorized-LAN-IPv6' |grep -Eq 'packets [1-9]'
	nft delete element inet xwrt ipv6_allow_static '{ 3fff:0:1::1 }'
	if nft list ruleset | grep -Eq 'fullcone|flowtable|nfproto ipv6 .*masquerade'; then exit 1; fi
	passed firewall
	# PassWall caches its parsed domain lists on first service startup.
	if [ -d /sys/class/net/eth4 ]; then
		printf '\ndual.example.org\n' >> /etc/passwall/rules/proxy_host
	fi
	before=$(sha256sum /etc/config/passwall)
	test "$(uci get passwall.@global[0].node_socks_port)" = 1070
	ip netns exec isp nft add table inet subscription
	ip netns exec isp nft 'add chain inet subscription input { type filter hook input priority filter; policy accept; }'
	for port in 1080 1099; do
		ip netns exec isp nft "add rule inet subscription input iifname eth3 tcp dport $port counter"
	done
	attempt_packets() {
		ip netns exec isp nft -n list chain inet subscription input |
			awk -v port="$1" '$4=="dport" && $5==port && $6=="counter" {print $8}'
	}
	# Exercise LuCI's authenticated /ubus interface in the disposable guest.
	# Keep the synthetic session and JSON response off the console.
	subscribe_rpc() {
		local sid reply
		sid=$(ubus call session login "{\"username\":\"root\",\"password\":\"$admin\"}" | jsonfilter -e '@.ubus_rpc_session')
		test -n "$sid"
		reply=$(printf '{"jsonrpc":"2.0","id":1,"method":"call","params":["%s","luci.onboarding","subscribe_passwall",{"remark":"Fixture","url":"https://fixture.example.org/%s"}]}' "$sid" "$2" |
			web -fsS -m 15 -H 'Content-Type: application/json' --data-binary @- https://xwrt.lan/ubus/)
		test "$(printf '%s' "$reply" | jsonfilter -e '@.result[0]')" = 0
		if [ "$(printf '%s' "$reply" | jsonfilter -e '@.result[1].ok')" != true ]; then
			if [ "$(printf '%s' "$reply" | jsonfilter -e '@.result[1].error')" = url ]; then
				step "$1-rpc-url-rejected"
			fi
			exit 1
		fi
		step "$1-https-rpc"
	}
	attempt() {
		step "$1-check"
		checknet ready
		step "$1-request"
		local live dead denied requests
		live=$(attempt_packets 1080)
		dead=$(attempt_packets 1099)
		denied=$(grep -c '^offline-doh$' /tmp/lab-https || true)
		requests=$(grep -c '^subscription-path-query$' /tmp/lab-https || true)
		subscribe_rpc "$1" "$2"
		phase "$3"
		if [ "$2" = "$subscription" ]; then
			test "$(grep -c '^subscription-path-query$' /tmp/lab-https)" -gt "$requests"
			step "$1-path-query"
		fi
		case "$1" in
			dead-proxy) test "$(attempt_packets 1099)" -gt "$dead" ;;
			dead-doh)
				test "$(attempt_packets 1080)" -gt "$live"
				test "$(grep -c '^offline-doh$' /tmp/lab-https)" -gt "$denied" ;;
			imported)
				test "$(uci get passwall.sub_novax.domain_resolver)" = disable
				test "$(uci get passwall.sub_novax.url)" = "https://fixture.example.org/$subscription"
				test "$(attempt_packets 1080)" -gt "$live"
				grep -qx 'doh' /tmp/lab-https ;;
		esac
		if [ "$3" != enabled ]; then
			test "$(sha256sum /etc/config/passwall)" = "$before"
			test "$(uci get passwall.@global[0].enabled)" = 0
			test -z "$(uci -q changes passwall)"
			grep -q 'passwall_socks=0' /var/run/v6dns-policy.state
			if pidof sing-box; then exit 1; fi
			resolve example.org
		fi
		passed "$1"
	}
	case "$scenario" in
		full)
			attempt malformed bad import_failed
			attempt dead-proxy good1099 start_failed
			attempt dead-doh "$subscription" start_failed ;;
		doh) attempt dead-doh "$subscription" start_failed ;;
		hot)
			step hot-dns
			for i in $(seq 1 6); do hot_answers && break; sleep 1; done
			hot_answers
			passed hot-dns
			attempt dead-doh "$subscription" start_failed
			step hot-restored
			hot_answers
			passed hot-restored ;;
		proxy) attempt dead-proxy good1099 start_failed ;;
		fresh) : ;;
		*) exit 1 ;;
	esac
	touch /tmp/doh-online
	# Verify the ISP endpoint alone before retrying. Keep this probe out of
	# the guest's resolver, SOCKS counters and successful DoH request count.
	step doh-recovered
	answer=$(ip netns exec isp curl -fsS -m6 -H 'X-Lab-Check: recover' \
		'https://1.1.1.1/dns-query?dns=AAABAAABAAAAAAAAB2V4YW1wbGUDb3JnAAABAAE' | base64)
	test "$answer" = AACBgAABAAEAAAAAB2V4YW1wbGUDb3JnAAABAAHADAABAAEAAAAFAAQLAAAB
	grep -qx 'probe-doh' /tmp/lab-https
	passed doh-recovered
	attempt imported "$subscription" enabled
fi
step proxy
agent proxy
pidof sing-box
step proxy-default
for chain in PSW_MANGLE PSW_MANGLE_V6; do
	nft list chain inet passwall "$chain" |grep -q tproxy
	nft list chain inet passwall "$chain" |grep -q 'udp dport 443 .*reject'
done
step proxy-socks
test "$(curl -s -m6 --socks5-hostname 127.0.0.1:1070 -o /dev/null -w '%{http_code}' https://connect.rom.miui.com/generate_204)" = 204
step proxy-resolver
resolve example.org
domestic=11.0.0.1
if [ "$scenario" = hot ]; then domestic=11.0.0.2; fi
resolve connect.rom.miui.com "$domestic"
resolve cp.cloudflare.com
if [ "$scenario" = hot ]; then
	# miui.com stays direct. The other warm answer must change routes.
	awk '$1=="answer" && $4==1 {
		if ($2=="connect.rom.miui.com") {
			direct++
			if ($3!="223.5.5.5" && $3!="1.12.12.12") bad++
		}
		if ($2=="cp.cloudflare.com" && ($3=="1.1.1.1" || $3=="8.8.8.8")) proxy++
	} END {exit !(direct && proxy && !bad)}' /tmp/lab-https
	passed hot-split
fi
step proxy-doh
grep -q '^doh' /tmp/lab-https
passed proxy
case "$profile" in
	bench-*) measure proxy; no_plaintext; exit 0 ;;
esac
step proxy-frontend
test "$(geoview -version)" = "Geoview 0.2.9"
test -s /usr/share/v2ray/geoip.dat
test -s /usr/share/v2ray/geosite.dat
test ! -x /usr/bin/xray
test ! -d /tmp/etc/passwall_tmp/singbox_srss
test "$(uci get mosdns.config.geo_auto_update)" = 0
test "$(grep -c 'subscribe.lua start' /etc/crontabs/root)" = 1
test "$(grep -c 'rule_update.lua log' /etc/crontabs/root)" = 1
grep -Eq '^0 4 \* \* \* .*subscribe.lua start sub_novax cron ' /etc/crontabs/root
grep -Eq '^20 5 \* \* 1 .*rule_update.lua log all cron ' /etc/crontabs/root
wait_for_crond
passed schedule
grep -qx '# novax-policy-frontend' /tmp/dnsmasq*.d/dnsmasq-passwall.conf
test "$(grep -hc '^server=' /tmp/dnsmasq*.d/dnsmasq-passwall.conf)" = 1
if grep -q '^server=127.0.0.1#5335$' /var/etc/dnsmasq.conf.*; then exit 1; fi
step proxy-routing
direct_before=$(grep -c '^audit-direct$' /tmp/lab-https || true)
proxy_before=$(grep -c '^audit-proxy$' /tmp/lab-https || true)
for i in 1 2 3; do resolve "uncached-$i.audit.example.org"; done
sleep 1
proxy_after=$(grep -c '^audit-proxy$' /tmp/lab-https || true)
step "proxy-upstream-$((proxy_after-proxy_before))"
test "$proxy_after" -ge "$((proxy_before+3))"
test "$proxy_after" -le "$((proxy_before+6))"
for i in 1 2 3; do resolve "uncached-$i.audit.example.org"; done
sleep 1
test "$(grep -c '^audit-proxy$' /tmp/lab-https || true)" = "$proxy_after"
test "$(grep -c '^audit-direct$' /tmp/lab-https || true)" = "$direct_before"
if grep -qx unproxied /tmp/lab-https; then exit 1; fi
no_plaintext
passed proxy-routing
if [ "$(uci -q get passwall.@global[0].remote_dns)" = 127.0.0.1:5337 ]; then
	step encrypted-split
	file=/tmp/etc/passwall/acl/default/chinadns_ng.conf
	grep -qx 'bind-addr 127.0.0.1' "$file"
	grep -qx 'china-dns 127.0.0.1#5336' "$file"
	grep -qx 'trust-dns 127.0.0.1#5337' "$file"
	grep -qx 'default-tag novax' "$file"
	for side in client router; do
		for domain in aliyun.com google.com unlisted.example.org; do
			host="$side.$domain"
			if [ "$side" = client ]; then resolve "$host"; else
				dig +short +tcp +tries=1 +time=6 @127.0.0.1 "$host" A | grep -qx '11.0.0.1'
			fi
			awk -v h="$host" -v domain="$domain" '$1=="answer" && $2==h {
				n++; if (($3=="223.5.5.5" || $3=="1.12.12.12") != (domain=="aliyun.com")) bad++
			} END {exit !(n && !bad)}' /tmp/lab-https
		done
	done
	for mode in +notcp +tcp; do
		ip netns exec client dig +bufsize=512 +short +tries=1 +time=6 "$mode" @"$gw" wide.wikimedia.org A >/tmp/wide
		test "$(grep '^11[.]0[.]4[.]' /tmp/wide | sort -u | wc -l)" -eq 160
	done
	passed encrypted-split
	step dns-ports
	dot_guard
	nft list chain inet fw4 output_wan | grep 'Reject-Router-WAN-DoT-853' | grep -Eq 'packets [1-9]'
	nft list chain inet fw4 forward_lan | grep 'Block-LAN-WAN-DoT-853' | grep -Eq 'packets [1-9]'
	nft list chain inet fw4 forward_lan | grep -q 'Reject-LAN-WAN-DNS-53'
	local_resolver
	passed dns-ports
fi
if [ "$profile" = wan-proxy ]; then
	. /tmp/profile.sh
	exit 0
fi
if [ "$1" = first ] && [ "$scenario" = fresh ]; then
	step socks-unavailable
	/etc/init.d/passwall stop
	test "$(uci get passwall.@global[0].enabled)" = 1
	grep -q 'passwall_socks=0' /var/run/v6dns-policy.state
	agent proxy_required
	local_answer
	resolve uncached-1.audit.example.org
	ip netns exec client dig +tries=1 +time=9 @"$gw" outage.audit.example.org A >/tmp/outage
	grep -q 'status: SERVFAIL' /tmp/outage
	test "$(grep -c '^audit-direct$' /tmp/lab-https || true)" = "$direct_before"
	no_plaintext
	/etc/init.d/passwall start
	resolve outage.audit.example.org
	grep -q 'passwall_socks=1' /var/run/v6dns-policy.state
	passed socks-unavailable
fi
if [ "$1" = reboot ] && [ "$scenario" = fresh ]; then
	step subscription-cron
	# Allow two full minutes for a service restart on an emulated CPU.
	deadline=$((($(date +%s) / 60 + 3) * 60))
	due=$(date -d "@$deadline" +%H:%M)
	uci set "passwall.sub_novax.update_time_mode=$due"
	uci commit passwall
	/etc/init.d/passwall restart
	step subscription-scheduled
	test "$(date +%s)" -lt "$deadline"
	awk -v due="$due" '/subscribe\.lua start sub_novax cron / {
		if (sprintf("%02d:%02d", $2, $1) == due) found++
	} END {exit found != 1}' /etc/crontabs/root
	wait_for_crond
	test "$(date +%s)" -lt "$deadline"
	before=$(sha256sum /etc/config/passwall)
	pids=$(pidof sing-box)
	step subscription-execute
	for i in $(seq 1 225); do
		grep -q '没有变化，无需更新' /tmp/log/passwall.log && break
		sleep 1
	done
	requests=$(grep -c '^subscription-path-query' /tmp/lab-https || true)
	step "subscription-requests-$requests"
	test "$requests" = 1
	grep -q '没有变化，无需更新' /tmp/log/passwall.log
	step subscription-unchanged
	test "$before" = "$(sha256sum /etc/config/passwall)"
	test "$pids" = "$(pidof sing-box)"
	step subscription-health
	agent proxy
	no_plaintext
	passed subscription-cron
	step lan-policy-off
	# Simulate the volatile configuration disappearing, then reapply the
	# disabled policy. Only the isolated guest is edited.
	uci set v6dns_policy.global.enabled=0
	uci commit v6dns_policy
	/etc/init.d/mosdns stop
	rm -f /var/etc/mosdns-v6dns.yaml
	/usr/sbin/v6dns-policy-apply apply
	grep -q '^disabled ' /var/run/v6dns-policy.state
	test "$(uci get firewall.v6dns_hijack_53.enabled)" = 0
	test "$(uci get firewall.v6dns_hijack_53_v6.enabled)" = 0
	test "$(uci get firewall.v6dns_output_53.enabled)" = 0
	resolve policy-off.audit.example.org
	no_plaintext
	passed lan-policy-off
fi
if [ "$profile" = devices ]; then . /tmp/profile.sh; fi
sync
