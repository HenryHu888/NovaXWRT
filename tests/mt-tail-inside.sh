#!/bin/sh
set -eu
[ "$$" = 1 ] && [ ! -e /sys/class/net ] && [ -z "$(ip route show default)" ] || exit 2
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mkdir -p /tmp/run/ubus /tmp/etc/passwall /tmp/etc/passwall_tmp /tmp/log /tmp/.uci /tmp/lock /tmp/resolv.conf.d
echo fresh >/tmp/scenario
touch /tmp/doh-online
export SSL_CERT_FILE=/tmp/test.crt
mode=$(cat /tmp/mode)
receiver=$(cat /tmp/receiver)
scope=$(cat /tmp/scope)
cp /usr/share/passwall/0_default_config /etc/config/passwall
sh /etc/uci-defaults/93-dnsmasq-mosdns
sh /etc/uci-defaults/zz-novax-passwall
max_forwards=$(uci get 'dhcp.@dnsmasq[0].dnsforwardmax')
run_dnsmasq() {
	exec dnsmasq -d --log-facility=- -C /dev/null --user=root --no-resolv --no-hosts --cache-size=0 \
		--dns-forward-max="$max_forwards" --interface=lo "$@" >>/tmp/dns.log 2>&1
}
echo '11.0.0.1 cp.cloudflare.com' >> /etc/hosts
echo 'nameserver 127.0.0.1' > /tmp/resolv.conf
echo 'nameserver 198.51.100.1' >/tmp/resolv.conf.d/resolv.conf.auto
nft add table inet fw4
nft 'add set inet fw4 ipv6_allow_static { type ipv6_addr; flags interval; auto-merge; }'
nft 'add set inet fw4 ipv6_allow_dyn { type ipv6_addr; flags timeout; timeout 7200s; }'
nft add table inet passwall
nft 'add set inet passwall psw_chn { type ipv4_addr; flags interval; }'
nft 'add set inet passwall psw_chn6 { type ipv6_addr; flags interval; }'
nft add table inet lab
nft 'add chain inet lab input { type filter hook input priority filter; policy accept; }'
nft 'add rule inet lab input ip daddr 198.51.100.1 tcp dport 1080 counter'
nft 'add rule inet lab input ip daddr 127.0.0.1 tcp dport 1070 counter'
case "$scope" in burst-*) test_kind='burst' ;; *) test_kind='tail' ;; esac
/tmp/mock-isp "$test_kind-server" >/tmp/origin.log 2>&1 &
origin=$!
if [ "$mode" = box ];then
	ubusd >/tmp/bus.log 2>&1 &
	sleep 1
	rpcd >/tmp/rpc.log 2>&1 &
	sleep 1
	uci -q batch <<'EOT'
	set passwall.@global[0].enabled='1'
	set passwall.novax_auto.node_group='Lab'
	set passwall.lab=nodes
	set passwall.lab.type='sing-box'
	set passwall.lab.protocol='socks'
	set passwall.lab.address='198.51.100.1'
	set passwall.lab.port='1080'
	set passwall.lab.remarks='Node'
	set passwall.lab.group='Lab'
	commit passwall
EOT
	gen=/usr/lib/lua/luci/passwall/util_sing-box.lua
	lua "$gen" gen_config '{"flag":"global","node":"novax_auto","local_socks_address":"127.0.0.1","local_socks_port":"1070","no_run":"1","log":"0"}' >/tmp/lab.json
	sing-box check -c /tmp/lab.json
	grep -q 'ut-lab' /tmp/lab.json
	! grep -q '"sniff"' /tmp/lab.json || exit 1
	test "$(jsonfilter -i /tmp/lab.json -e '@.outbounds[@.type="urltest"].tolerance')" = 15
	echo "PASS automatic group"
	lua "$gen" gen_config '{"flag":"acl","node":"lab","redir_port":"1199","tcp_proxy_way":"tproxy","no_run":"1","log":"0"}' >/tmp/manual.json
	grep -q '"sniff"' /tmp/manual.json
	sing-box check -c /tmp/manual.json
	echo "PASS manual inspection"

	sing-box run -c /tmp/lab.json >/tmp/box.log 2>&1 &
	box=$!
fi
if [ "$mode" != direct ];then
 if [ "$mode" = box ]; then ip=198.51.100.1 port=1080;else ip=127.0.0.1 port=1070;fi
 if [ "$receiver" = micro ];then
  microsocks -i "$ip" -p "$port" >/tmp/socks.log 2>&1 &
 else
  /tmp/mock-isp tail-relay "$ip:$port" "$receiver" >/tmp/socks.log 2>&1 &
 fi
 relay=$!
 if [ -n "${NOVAX_SPLIT:-}" ]; then
	. /tmp/mt-split.sh
	exit 0
 fi
 direct=$(uci get passwall.@global[0].direct_dns | tr : '#')
 trust=$(uci get passwall.@global[0].remote_dns | tr : '#')
 chinadns-ng -b :: -l 15353 -c "$direct" -t "tcp://$trust" --group novax --group-upstream "$trust" --default-tag novax >/tmp/china.log 2>&1 &
	port=15353
	enabled=1
else port=5335; enabled=0;fi
run_dnsmasq "--server=127.0.0.1#$port" &
front=$!
mkdir -p /var/etc/v6dns-policy/rules
cp /usr/share/passwall/rules/chnlist /usr/share/passwall/rules/gfwlist /var/etc/v6dns-policy/rules/
/usr/share/v6dns-policy/gen-config.uc /var/etc/v6dns-policy "$enabled" 1070
mosdns start -c /var/etc/v6dns-policy/mosdns-v6dns.yaml -d /etc/mosdns >/tmp/mos.log 2>&1 &
p=$!
sleep 1
kill -0 "$origin" "$p" "$front"
if [ "$mode" = box ];then kill -0 "$box";fi
stats() {
 for service in mosdns sing-box dnsmasq chinadns-ng microsocks mock-isp; do
  for pid in $(pidof "$service" || true); do
   awk -v label="$1" -v service="$service" -v pid="$pid" '
    /^VmRSS:/ {rss=$2} /^VmHWM:/ {peak=$2}
    FILENAME ~ /\/stat$/ {ticks=$14+$15}
    FILENAME ~ /schedstat$/ {runtime+=$1; waitns+=$2}
    END{print "proc",label,service,pid,ticks,rss,peak,runtime,waitns}
   ' /proc/$pid/status /proc/$pid/stat /proc/$pid/task/*/schedstat
  done
 done
}
stats start
rc=0
if [ "$test_kind" = burst ]; then
	/tmp/mock-isp burst-client || rc=$?
else
	/tmp/mock-isp tail-client "$scope" || rc=$?
fi
stats end
cat /tmp/origin.log
case "$scope" in
	burst-h1) grep -qx 'protocol 1' /tmp/origin.log; ! grep -qx 'protocol 2' /tmp/origin.log || exit 1 ;;
	burst-h2) grep -qx 'protocol 2' /tmp/origin.log; ! grep -qx 'protocol 1' /tmp/origin.log || exit 1 ;;
	burst-fail) grep -qx 'unavailable' /tmp/origin.log ;;
esac
if [ "$mode" != direct ]; then
 if [ "$receiver" != micro ]; then cat /tmp/socks.log;fi
 kill -0 "$relay"
 ! grep -Eq '^audit-direct|^unproxied' /tmp/origin.log || exit 4
 grep -q '^audit-proxy' /tmp/origin.log
else
 ! grep -q '^audit-proxy' /tmp/origin.log || exit 5
 grep -q '^audit-direct' /tmp/origin.log
fi
nft list chain inet lab input | grep counter
case "$mode" in
	direct) expected=0 ;;
	socks) expected=1 ;;
	box) expected=2 ;;
esac
test "$(nft list chain inet lab input | grep -c 'counter packets [1-9]' || true)" = "$expected"
exit "$rc"
