# shellcheck shell=dash
# Sourced by mt-tail-inside.sh only in the extracted, loopback-only MT image.
# Run the packaged generators and daemons. Stand in for procd in this chroot.
set -eu
test "$mode" = box
test "$receiver" = nodelay
test -f /tmp/test.crt
test -z "$(ip route show default)"
fail_lab() {
	echo "Failed at $step"
	for file in /tmp/mos.log /tmp/mosdns-v6dns.log /tmp/china.log /tmp/dns.log /tmp/origin.log /tmp/box.log; do
		[ ! -f "$file" ] || tail -12 "$file"
	done
}
step=init
trap 'if [ $? -ne 0 ]; then fail_lab; fi' EXIT
mkdir -p /etc/passwall/rules /tmp/etc/passwall/acl/default /tmp/etc/v6dns-policy
for name in block_host direct_host proxy_host; do
	cp "/usr/share/passwall/rules/$name" "/etc/passwall/rules/$name"
done
# Both user groups and GFWList must outrank the broad chnlist suffixes.
echo direct.listed.audit.cn >>/etc/passwall/rules/direct_host
echo '*.proxy.audit.cn' >>/etc/passwall/rules/proxy_host
echo blocked.audit.cn >>/etc/passwall/rules/block_host
gfw=/usr/share/passwall/rules/gfwlist
printf '%s\n' listed.audit.cn listed.audit.top >>"$gfw"
sha256sum "$gfw" | cut -d' ' -f1 >"$gfw.sha256"
chn=/usr/share/passwall/rules/chnlist
printf '%s\n' specific.audit.top listed.audit.top >>"$chn"
sha256sum "$chn" | cut -d' ' -f1 >"$chn.sha256"
for name in white black gfw vps chn_static; do
	nft "add set inet passwall psw_$name { type ipv4_addr; flags interval; }"
	nft "add set inet passwall psw_${name}6 { type ipv6_addr; flags interval; }"
done
nft 'add set inet passwall psw_chn6_static { type ipv6_addr; flags interval; }'
nft 'add rule inet lab input ip daddr { 1.1.1.1, 8.8.8.8 } ip saddr != 127.0.0.2 tcp dport 443 counter comment "wrong-doh"'
nft 'add rule inet lab input ip daddr != 127.0.0.0/8 meta l4proto { tcp, udp } th dport { 53, 853 } counter comment "external"'
sh /etc/uci-defaults/92-firewall-v6policy
uci -q batch <<'EOT'
set passwall.edge=nodes
set passwall.edge.address='node.probe.audit.example.org'
set passwall.edge.download_address='download.probe.audit.example.org'
set passwall.edge.type='sing-box'
set passwall.edge.protocol='socks'
set passwall.edge.port='1080'
set passwall.edge.group='unused'
commit passwall
set v6dns_policy.dual=whitelist_domain
set v6dns_policy.dual.domain='dual.audit.example.org'
set v6dns_policy.force=whitelist_domain
set v6dns_policy.force.domain='force.audit.example.org'
set v6dns_policy.force.force_ipv6='1'
set v6dns_policy.manual=forward
set v6dns_policy.manual.domain='manual.probe.audit.example.org'
set v6dns_policy.manual.match_type='full'
set v6dns_policy.manual.target_type='custom'
set v6dns_policy.manual.upstream='https://223.5.5.5/dns-query'
set v6dns_policy.remote=forward
set v6dns_policy.remote.domain='manual.aliyun.com'
set v6dns_policy.remote.target_type='passwall_proxy'
set v6dns_policy.cn_proxy=forward
set v6dns_policy.cn_proxy.domain='forward.audit.cn'
set v6dns_policy.cn_proxy.target_type='passwall_proxy'
set v6dns_policy.cn_direct=forward
set v6dns_policy.cn_direct.domain='forward.listed.audit.cn'
set v6dns_policy.cn_direct.target_type='domestic_doh'
commit v6dns_policy
EOT
cat >/etc/init.d/mosdns <<'SVC'
#!/bin/sh
case "$1" in
start)
	mosdns start -c /var/etc/mosdns-v6dns.yaml -d /etc/mosdns 8>&- >>/tmp/mos.log 2>&1 &
	echo $! >/tmp/mos.pid ;;
stop)
	kill "$(cat /tmp/mos.pid)" ;;
esac
SVC
cat >/etc/init.d/xwrt-fake <<'SVC'
#!/bin/sh
case "$1" in
start)
	ln -sf /usr/bin/sing-box /tmp/fake-box
	/tmp/fake-box run -c /usr/share/xwrt-ipv6/fake.json 8>&- >>/tmp/box.log 2>&1 &
	echo $! >/var/run/xwrt-fake.ready ;;
stop)
	kill "$(cat /var/run/xwrt-fake.ready)"
	rm -f /var/run/xwrt-fake.ready ;;
esac
SVC
start_frontend() {
	run_dnsmasq --server=127.0.0.1#15353 --local=/lan/ --address=/router.lan/10.77.0.1 &
	front=$!
}
start_frontend
step=policy
/usr/sbin/v6dns-policy-apply apply
local_dns=$(uci get passwall.@global[0].direct_dns | tr : '#')
trust_dns=$(uci get passwall.@global[0].remote_dns | tr : '#')
china() {
	lua /usr/share/passwall/helper_chinadns_add.lua -FLAG default -NODE novax_auto -LISTEN_PORT 15353 \
		-DNS_LOCAL "$local_dns" -DNS_TRUST "tcp://$trust_dns" -USE_DIRECT_LIST 1 -USE_PROXY_LIST 1 \
		-USE_BLOCK_LIST 1 -GFWLIST 1 -CHNLIST direct -NO_IPV6_TRUST 0 -DEFAULT_MODE proxy \
		-USE_SHUNT_RULES 1 -DEFAULT_TAG none -NFTFLAG 1 -NO_LOGIC_LOG 1 -FILTER_HTTPS 0 \
		-LOG_FILE /dev/null >/tmp/china.conf
	grep -qx 'default-tag novax' /tmp/china.conf
	grep -E '^(china-dns|trust-dns|default-tag|chnlist-file|group-upstream)' /tmp/china.conf
	chinadns-ng -C /tmp/china.conf >/tmp/china.log 2>&1 &
	cpid=$!
	sleep 1
	kill -0 "$cpid"
}
step=china
china
expect() {
	step="query $1 via ${3:-53}"
	result=$(dig +short +tries=1 +time=5 "${4:-+notcp}" @127.0.0.1 -p "${3:-53}" "$1" "${5:-A}" | tail -1)
	echo "$step ${5:-A} $result"
	test "$result" = "$2"
}
empty() {
	step="blocked $1 $2 via ${3:-53}"
	dig +tries=1 +time=4 @127.0.0.1 -p "${3:-53}" "$1" "$2" >/tmp/check
	grep -q 'status: NOERROR' /tmp/check
	grep -q 'ANSWER: 0,' /tmp/check
}
deny() {
	step="failure $1"
	dig +tries=1 +time=7 @127.0.0.1 "$1" A >/tmp/check
	grep -q 'status: SERVFAIL' /tmp/check
	echo "expected SERVFAIL $1"
}
domestic='aliyun.com www.aliyun.com console.aliyun.com mirrors.aliyun.com www.taobao.com www.tmall.com www.jd.com www.baidu.com www.qq.com www.bilibili.com www.douyin.com'
foreign='www.google.com www.youtube.com github.com www.cloudflare.com www.wikipedia.org www.reddit.com unknown.probe.audit.example.org'
cn=11.0.0.2
via=11.0.0.1
if [ "$scope" = baseline ]; then cn=$via; fi
for name in $domestic; do expect "$name" "$cn"; done
for name in $foreign; do expect "$name" "$via"; done
expect router.lan 10.77.0.1
expect console.aliyun.com "$cn" 53 +tcp
expect alias.aliyun.com "$cn"
expect alias.audit.example.org "$via"
step=upstreams
for name in $domestic $foreign; do
	want=proxy
	case " $domestic " in *" $name "*) [ "$scope" = baseline ] || want=direct ;; esac
	awk -v n="$name" -v via="$want" '$1=="answer" && $2==n {
		count++; if ((($3=="223.5.5.5" || $3=="1.12.12.12") ? "direct" : "proxy") != via) bad++
	} END {exit !(count && !bad)}' /tmp/origin.log
done
nft get element inet passwall psw_chn "{ $cn }" >/dev/null
if [ "$scope" = split ]; then
	if nft get element inet passwall psw_chn "{ $via }" >/dev/null 2>&1; then exit 1;fi
fi
echo "PASS $scope domain matrix, CNAME and psw_chn"
stats() {
	for service in mosdns sing-box dnsmasq chinadns-ng; do
		pid=$(pidof "$service")
		awk -v label="$1" -v service="$service" '/^VmRSS:/ {rss=$2} /^VmHWM:/ {peak=$2}
		FILENAME ~ /\/stat$/ {ticks=$14+$15} END {print "proc",label,service,ticks,rss,peak}' /proc/$pid/status /proc/$pid/stat
	done
}
step=bench
stats start
/tmp/mock-isp tail-client "$scope"
stats end
# TLS is local to the fixture. Each curl uses the packaged resolver on :53
# and a new TCP connection. Emit a sample even on error or timeout.
bad=0
for i in $(seq 1 24); do
	for host in "web-$i.aliyun.com" "web-$i.audit.example.org"; do
		rc=0
		sample=$(curl -q -4 -sS --noproxy '*' --cacert /tmp/test.crt -m 6 -o /dev/null \
			-w '%{http_code} %{time_namelookup} %{time_connect} %{time_appconnect} %{time_starttransfer} %{time_total}' \
			"https://$host/generate_204") || rc=$?
		echo "web $host $rc $sample"
		[ "$rc" = 0 ] && [ "${sample%% *}" = 204 ] || bad=$((bad+1))
	done
done
test "$bad" = 0
if [ "$scope" = split ]; then
	if [ -e /etc/xwrt_version ]; then
		step=transport
		grep -qx 'trust-dns 127.0.0.1#5337' /tmp/china.conf
		for proto in udp tcp; do
			nft "add rule inet lab input ip daddr 127.0.0.1 $proto dport 5337 counter"
		done
		for mode in +notcp +tcp; do
			dig +bufsize=512 +short +tries=1 +time=5 "$mode" @127.0.0.1 wide.wikimedia.org A >/tmp/wide
			test "$(grep '^11[.]0[.]4[.]' /tmp/wide | sort -u | wc -l)" -eq 160
		done
		for proto in udp tcp; do
			nft -n list chain inet lab input | grep -Eq "$proto dport 5337 counter packets [1-9]"
		done
		echo 'PASS loopback UDP, TCP and large replies'
		step=upstream-age
		for mode in +notcp +tcp; do
			dig +noall +answer +tries=1 +time=5 "$mode" @127.0.0.1 aged.audit.example.org A |
				awk '$2 > 340 && $2 <= 350 && $5 == "11.0.0.1" {found++} END {exit found != 1}'
			dig +nocookie +tries=1 +time=5 "$mode" @127.0.0.1 absent.audit.example.org A >/tmp/negative
			grep -q 'status: NXDOMAIN' /tmp/negative
			awk '$4=="SOA" && $2>40 && $2<=50 && $NF==300 {found++} END {exit found!=1}' /tmp/negative
		done
		echo 'PASS positive and negative DoH response age on miss and hit'
	fi
	expect node.probe.audit.example.org "$cn"
	expect child.node.probe.audit.example.org "$via"
	expect download.probe.audit.example.org "$via"
	expect manual.probe.audit.example.org "$cn"
	if [ -e /etc/xwrt_version ]; then
		before=$(grep -c '^answer manual.probe.audit.example.org ' /tmp/origin.log)
		expect manual.probe.audit.example.org "$cn"
		test "$(grep -c '^answer manual.probe.audit.example.org ' /tmp/origin.log)" = "$before"
		echo 'PASS custom resolver cache'
	fi
	expect child.manual.probe.audit.example.org "$via"
	expect manual.aliyun.com "$via"
	step=tld-priority
	for port in 53 5335; do
		expect www.itdog.cn "$cn" "$port"
		for tld in cn xn--fiqs8s; do
			expect "child.audit.$tld" "$cn" "$port"
		done
		for tld in top wang xn--55qx5d xn--io0a7i; do
			expect "child.audit.$tld" "$via" "$port"
		done
		expect child.specific.audit.top "$cn" "$port"
		expect child.listed.audit.cn "$via" "$port"
		expect listed.audit.top "$via" "$port" +tcp
		expect forward.audit.cn "$via" "$port"
		expect forward.listed.audit.cn "$cn" "$port"
		expect cn.audit.example.org "$via" "$port"
		expect direct.listed.audit.cn "$cn" "$port"
		expect child.proxy.audit.cn "$via" "$port"
		expect google.cn "$via" "$port"
		expect googleapis.cn "$via" "$port"
		empty blocked.audit.cn A "$port"
	done
	if grep -q '^answer blocked.audit.cn ' /tmp/origin.log; then exit 1; fi
	echo 'PASS domestic suffixes, GFWList, explicit DNS forwards and PassWall user groups'
	expect dual.audit.example.org 3fff:0:1::1 53 +tcp AAAA
	nft flush set inet xwrt ipv6_allow_dyn
	expect dual.audit.example.org 3fff:0:1::1 53 +notcp AAAA
	# A loopback diagnostic must not grant any LAN device access.
	if nft list set inet xwrt ipv6_allow_dyn | grep -q '3fff:0:1::1'; then exit 1; fi
	expect force.audit.example.org 3fff:0:1::1 53 +notcp AAAA
	for type in AAAA HTTPS SVCB; do empty blocked.audit.example.org "$type"; done
	for type in A HTTPS SVCB; do empty force.audit.example.org "$type"; done
	if grep -Eq '^answer (router.lan|blocked.audit.example.org) ' /tmp/origin.log; then exit 1;fi
	echo 'PASS exact bootstrap, custom precedence and IPv6'
	expect fallback.aliyun.com "$cn" 5335
	expect fallback.audit.example.org "$via" 5335
	expect same-name.probe.audit.example.org "$cn" 5336
	expect same-name.probe.audit.example.org "$via" 5337 +tcp
	expect same-name.probe.audit.example.org "$cn" 5336 +tcp
	expect same-name.probe.audit.example.org "$via" 5337
	# Both sides issue the same cold name before either delayed DoH reply.
	# A single shared in-flight group would return the same address to both.
	expect same-parallel.probe.audit.example.org "$cn" 5336 &
	direct_pid=$!
	expect same-parallel.probe.audit.example.org "$via" 5337 &
	proxy_pid=$!
	wait "$direct_pid"
	wait "$proxy_pid"
	expect fail-1.aliyun.com "$cn"
	expect primary-offline.aliyun.com "$cn"
	expect recovered.aliyun.com "$cn"
	grep -qx 'failed-primary dns.alidns.com dns.alidns.com' /tmp/origin.log
	grep -Fq 'answer primary-offline.aliyun.com 1.12.12.12 ' /tmp/origin.log
	grep -Fq 'answer recovered.aliyun.com 223.5.5.5 ' /tmp/origin.log
	if grep -Fq 'answer recovered.aliyun.com 1.12.12.12 ' /tmp/origin.log; then exit 1; fi
	echo 'PASS AliDNS Host, SNI, failover and recovery'
	deny down-1.aliyun.com
	kill -KILL "$box"
	wait "$box" || true
	deny unavailable.audit.example.org
	expect outage.aliyun.com "$cn"
	sing-box run -c /tmp/lab.json >>/tmp/box.log 2>&1 &
	box=$!
	sleep 1
	expect unavailable.audit.example.org "$via"
	echo 'PASS cache separation, same-policy failover, SOCKS outage and recovery'
	step=certificate
	mv /tmp/test.crt /tmp/withheld.crt
	/usr/sbin/v6dns-policy-apply flush
	deny certificate.aliyun.com
	deny certificate.audit.example.org
	if grep -q '^answer certificate[.]' /tmp/origin.log; then exit 1; fi
	grep -Eq 'TLS handshake error from (223[.]5[.]5[.]5|1[.]12[.]12[.]12):.*bad certificate' /tmp/origin.log
	grep -Eq 'TLS handshake error from 127[.]0[.]0[.]2:.*bad certificate' /tmp/origin.log
	mv /tmp/withheld.crt /tmp/test.crt
	/usr/sbin/v6dns-policy-apply flush
	expect certificate.aliyun.com "$cn"
	expect certificate.audit.example.org "$via"
	echo 'PASS TLS validation failure on both routes and recovery'
	if [ -f /var/etc/v6dns-policy/static_ip6.nft ]; then
		old=$(cat /tmp/mos.pid)
		expect frontend.audit.example.org "$via"
		step=frontend-restart
		before=$(grep -c '^answer frontend.audit.example.org ' /tmp/origin.log)
		kill "$front"
		wait "$front" || true
		/usr/sbin/v6dns-policy-apply sync &
		worker=$!
		sleep 1
		kill -0 "$worker"
		start_frontend
		wait "$worker"
		test "$old" = "$(cat /tmp/mos.pid)"
		expect frontend.audit.example.org "$via"
		test "$before" = "$(grep -c '^answer frontend.audit.example.org ' /tmp/origin.log)"
		echo 'PASS dnsmasq restart during policy sync keeps the backend and warm cache'
		step=static-update
		old=$(cat /tmp/mos.pid)
		expect warm.audit.example.org "$via"
		uci set v6dns_policy.labprefix=whitelist_ip6
		uci set v6dns_policy.labprefix.cidr=3fff:abcd::/64
		uci commit v6dns_policy
		/usr/sbin/v6dns-policy-apply apply
		nft get element inet xwrt ipv6_allow_static '{ 3fff:abcd::2 }' >/dev/null
		uci delete v6dns_policy.labprefix
		uci commit v6dns_policy
		/usr/sbin/v6dns-policy-apply apply
		if nft get element inet xwrt ipv6_allow_static '{ 3fff:abcd::2 }' >/dev/null 2>&1; then exit 1; fi
		test "$old" = "$(cat /tmp/mos.pid)"
		before=$(grep -c '^answer warm.audit.example.org ' /tmp/origin.log)
		expect warm.audit.example.org "$via"
		test "$before" = "$(grep -c '^answer warm.audit.example.org ' /tmp/origin.log)"
		uci set v6dns_policy.labprefix=whitelist_ip6
		uci set v6dns_policy.labprefix.cidr='not-a-prefix'
		uci commit v6dns_policy
		if /usr/sbin/v6dns-policy-apply apply; then exit 1; fi
		test "$old" = "$(cat /tmp/mos.pid)"
		expect warm.audit.example.org "$via"
		uci delete v6dns_policy.labprefix
		uci commit v6dns_policy
		/usr/sbin/v6dns-policy-apply apply
		echo 'PASS static prefix add/remove preserves cache and invalid input preserves service'
	fi
	step=rule-update
	expect edited.audit.cn "$cn" 5335
	echo edited.audit.cn >>/etc/passwall/rules/proxy_host
	/usr/sbin/v6dns-policy-apply sync
	expect edited.audit.cn "$via" 5335
	rules=/usr/share/passwall/rules
	n=changed.probe.audit.example.org
	expect "$n" "$via"
	old=$(cat /tmp/mos.pid)
	echo "$n" >> "$rules/chnlist"
	/usr/sbin/v6dns-policy-apply sync
	test "$old" = "$(cat /tmp/mos.pid)"
	expect "$n" "$via"
	sha256sum "$rules/chnlist" | cut -d' ' -f1 > "$rules/chnlist.sha256"
	kill "$cpid"
	wait "$cpid" || true
	/usr/sbin/v6dns-policy-apply sync
	test "$old" != "$(cat /tmp/mos.pid)"
	china
	expect "$n" "$cn"
	rm "$rules/chnlist"
	/usr/sbin/v6dns-policy-apply sync
	expect "$n" "$cn"
	echo 'PASS missing/corrupt list, updated digest and eviction'
fi
step=guard
if grep -q '^unproxied' /tmp/origin.log; then exit 1;fi
nft list chain inet lab input | grep counter
test "$(nft list chain inet lab input |grep -Ec 'counter packets 0 bytes 0 comment "(wrong-doh|external)"')" = 2
cat /tmp/origin.log
echo "PASS $scope isolated MT"
