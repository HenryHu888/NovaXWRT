#!/bin/sh
# Only run by passwall-maintenance.py in a fresh chroot and PID/network namespace.
set -eu
test -f /tmp/isolated-maintenance
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
mkdir -p /tmp/run/ubus /tmp/etc/passwall /tmp/etc/passwall_tmp /tmp/log /tmp/.uci /tmp/lock /tmp/resolv.conf.d /etc/passwall/rules
share=/usr/share/passwall
check_suffixes() {
	# Refuse extra single words and duplicate suffixes, even from a valid feed.
	grep -v '[^.][.][^.]' "$share/rules/chnlist" >/tmp/suffixes
	printf '%s\n' cn xn--fiqs8s | cmp - /tmp/suffixes
}
check_suffixes
cp "$share/0_default_config" /etc/config/passwall
for k in direct proxy block; do cp "$share"/rules/"$k"_* /etc/passwall/rules/; done
sh /etc/uci-defaults/zz-novax-passwall
echo manual.lab.test >>/etc/passwall/rules/direct_host
echo "127.0.0.1 one.lab.test two.lab.test 00cdn.com" >>/etc/hosts
sha256sum /etc/passwall/rules/* > /tmp/unchanged
ubusd >/tmp/bus.log 2>&1 &
sleep 1
rpcd >/tmp/rpc.log 2>&1 &
sleep 1
# Observe restart requests. The x86 lab separately runs the full service lifecycle.
printf '#!/bin/sh\necho "$*" >> /tmp/restarts\n' >/etc/init.d/passwall
printf '#!/bin/sh\nexit 0\n' >/etc/init.d/cron
touch /tmp/restarts /tmp/requests
echo '1 2 * * * echo custom' >/etc/crontabs/root
schedule() {
	sh -c 'set -- source; . /usr/share/passwall/app.sh; ENABLED=$(uci get passwall.@global[0].enabled); start_crontab'
	grep -Fxq '1 2 * * * echo custom' /etc/crontabs/root
}
job() {
	line=$(grep "$1.lua " /etc/crontabs/root)
	test "$(echo "$line" | wc -l)" = 1
	sh -c "$(echo "$line" | cut -d' ' -f6-) wait"
}
inode() { ls -i "$1" | awk '{print $1}'; }
state() {
	for f in /etc/config/passwall /usr/share/v2ray/*.dat "$share"/rules/chn* "$share"/rules/gfwlist; do
		sha256sum "$f"
		inode "$f"
	done
	wc -l </tmp/restarts
}
unchanged() {
	state >/tmp/after
	cmp /tmp/before /tmp/after
}
trap 'tail -20 /tmp/log/passwall.log 2>/dev/null || true' EXIT
schedule
test "$(wc -l </etc/crontabs/root)" = 1
test "$(uci get mosdns.config.geo_auto_update)" = 0
test "$(uci get passwall.@global[0].node)" = novax_auto
test "$(uci get passwall.@global[0].enabled)" = 0
test ! -e /tmp/etc/passwall_tmp/singbox_srss
echo "PASS offline, native maintenance disabled until activation"
j=/var/run/novax-job
mkdir -p "$j/delta"
cp /etc/config/passwall "$j/novax_import"
echo '{"url":"https://127.0.0.1:18443/sub","remark":"Lab"}' >"$j/request"
echo 'socks://198.51.100.1:1080#Test' >"$j/subscription"
# Keep the real wizard parser and staged UCI, substituting only network activation.
echo 'exit(0);' >/usr/share/onboarding/import.uc
lua "$share/subscribe.lua" start sub_novax novax
cp "$j/novax_import" /etc/config/passwall
schedule
cat /etc/crontabs/root
cron=$(inode /etc/crontabs/root)
schedule
test "$cron" = "$(inode /etc/crontabs/root)"
test "$(wc -l </etc/crontabs/root)" = 3
grep -Eq '^0 4 \* \* \* .*subscribe.lua start sub_novax cron ' /etc/crontabs/root
grep -Eq '^20 5 \* \* 1 .*rule_update.lua log all cron ' /etc/crontabs/root
test "$(uci get passwall.@global_rules[0].geoip_update)" = 1
test "$(uci get passwall.@global_rules[0].geosite_update)" = 1
echo 'PASS wizard schedule, no duplicate cron writes'
url=https://127.0.0.1:18443
for k in gfwlist chnlist chnroute chnroute6; do
	uci delete "passwall.@global_rules[0].${k}_url"
	uci add_list "passwall.@global_rules[0].${k}_url=$url/$k"
done
uci add_list "passwall.@global_rules[0].chnlist_url=$url/other"
for k in geoip geosite; do uci set "passwall.@global_rules[0].${k}_url=$url/$k.dat"; done
uci set passwall.manual=nodes
uci set passwall.manual.type=sing-box
uci set passwall.manual.protocol=socks
uci set passwall.manual.group=Lab
uci set passwall.manual.remarks=Keep
uci set passwall.manual.port=9011
uci set passwall.manual.address=127.0.0.1
uci set passwall.sub_novax.user_agent=Custom
uci commit passwall
uci show passwall.manual >/tmp/manual
echo 'GLOBAL_SOCKS_server=127.0.0.1:1070' >/tmp/etc/passwall/var
state >/tmp/before
echo first >/tmp/mode
job rule_update
test ! -s /tmp/requests
microsocks -i 127.0.0.1 -p 1070 >/tmp/socks.log 2>&1 &
sleep 1
job subscribe
job rule_update
unchanged
test ! -s /tmp/requests
echo 'PASS missing proxy, no direct fallback, untrusted TLS'
cat /tmp/fixture.crt >>/etc/ssl/certs/ca-certificates.crt
for mode in first error html truncated partial; do
	echo "$mode" >/tmp/mode
	job subscribe
	grep -q "^$mode /sub" /tmp/requests
	unchanged
done
echo 'PASS unchanged subscription, 404, invalid, truncated, partial'
echo queued >/tmp/mode
job subscribe &
pending=$!
sleep 1
uci set passwall.sub_novax.user_agent=Pending
wait "$pending"
test "$(uci get passwall.sub_novax.user_agent)" = Pending
uci revert passwall
unchanged
echo changed >/tmp/mode
job subscribe
sleep 1
uci show passwall | grep -q "\.port='1081'"
test "$(uci get passwall.sub_novax.user_agent)" = Custom
test "$(uci get passwall.@global[0].node)" = novax_auto
test "$(uci get passwall.@global_forwarding[0].udp_proxy_drop_ports)" = 443
test "$(cat /tmp/restarts)" = "restart cron"
uci show passwall.manual | cmp - /tmp/manual
state >/tmp/before
job subscribe
unchanged
echo 'PASS subscription recovery, pending edits, manual node and one restart'
generator=/usr/lib/lua/luci/passwall/util_sing-box.lua
srs=/tmp/etc/passwall_tmp/singbox_srss
generate() {
	lua "$generator" gen_config '{"flag":"global","node":"manual_shunt","local_socks_address":"127.0.0.1","local_socks_port":"18081","log":"1","loglevel":"debug"}' >/tmp/routes.json
	sing-box check -c /tmp/routes.json
	sing-box run -c /tmp/routes.json >/tmp/box.log 2>&1 &
	box=$!
	sleep 1
	kill -0 "$box"
}
stop_box() {
	kill "$box"
	wait "$box" || true
}
probe() {
	curl -q -fs --max-time 4 --socks5-hostname 127.0.0.1:18081 -o /dev/null -w '%{http_code}' "http://$1:18080/probe"
}
allow() { test "$(probe "$1")" = 204; }
blocked() {
	test "$(probe "$1" || true)" = 000
	kill -0 "$box"
}
uci -q batch <<'EOT'
	set passwall.manual_shunt=nodes
	set passwall.manual_shunt.type=sing-box
	set passwall.manual_shunt.protocol=_shunt
	set passwall.manual_shunt.shunt_group=Lab
	set passwall.manual_shunt.remarks=Temporary
	set passwall.manual_shunt.default_node=_direct
	set passwall.first=shunt_rules
	set passwall.first.remarks=Priority
	set passwall.first.group=Lab
	set passwall.first.ip_list=198.51.100.77/32
	set passwall.custom=shunt_rules
	set passwall.custom.group=Lab
	set passwall.custom.remarks=Temporary
	set passwall.custom.network=tcp,udp
	set passwall.custom.domain_list=geosite:cn
	set passwall.custom.ip_list=geoip:cn
	set passwall.manual_shunt.custom=_blackhole
	commit passwall
EOT
generate
grep -q '"sniff"' /tmp/routes.json
test -s "$srs/geoip-cn.srs"
test -s "$srs/geosite-cn.srs"
blocked 1.0.1.1
blocked 00cdn.com
allow one.lab.test
allow 198.51.100.77
stop_box
echo 'PASS bundled DAT to local SRS and live sing-box match and miss'
# Exercise the ordinary update path with the original in-memory fixtures.
echo first >/tmp/mode
job rule_update
sleep 1
for k in gfwlist chnlist chnroute chnroute6; do grep -q "^first /$k" /tmp/requests; done
for list in chnlist gfwlist; do
	test "$(sha256sum "$share/rules/$list" | cut -d' ' -f1)" = "$(cat "$share/rules/$list.sha256")"
done
grep -Fxq 'direct.lab.test' "$share/rules/chnlist"
grep -Fxq 'extra.lab.test' "$share/rules/chnlist"
grep -Fxq 'specific.audit.top' "$share/rules/chnlist"
check_suffixes
grep -Fxq 'proxy.lab.test' "$share/rules/gfwlist"
grep -Fxq '198.51.100.0/24' "$share/rules/chnroute"
grep -Fxq '2001:db8:ffff::/48' "$share/rules/chnroute6"
for k in geoip geosite; do
	geoview -type "$k" -input "/usr/share/v2ray/$k.dat" | grep -qx LAB
	test -s "/tmp/bak_v2ray/$k.dat"
done
test "$(wc -l </tmp/restarts)" = 2
test ! -e "$srs/geoip-cn.srs"
test -e /var/lock/passwall_flush_sets
test -z "$(uci -q changes passwall)"
echo 'PASS six updates, cache invalidation, one reload request'
uci set passwall.custom.domain_list=geosite:lab
uci set passwall.custom.ip_list=geoip:lab
uci commit passwall
generate
blocked 198.51.100.77
blocked one.lab.test
allow 198.51.100.78
allow two.lab.test
stop_box
uci set passwall.manual_shunt.first=_direct
uci commit passwall
generate
allow 198.51.100.77
blocked one.lab.test
stop_box
uci delete passwall.manual_shunt.first
uci commit passwall
echo 'PASS manual priority and both synthetic matches'
state >/tmp/before
: >/tmp/requests
job rule_update
unchanged
for k in geoip geosite; do
	grep -q "^first /$k.dat.sha256sum" /tmp/requests
	if grep -q "^first /$k.dat$" /tmp/requests; then exit 1; fi
done
for mode in error html truncated partial corrupt digest missing small; do
	echo "$mode" >/tmp/mode
	job rule_update
	grep -q "^$mode /chnlist" /tmp/requests
	unchanged
done
echo 'PASS no changes, 404, HTML, truncation, missing source or checksum, invalid DAT, wrong digest, missing tag, undersized lists'
echo second >/tmp/mode
job rule_update
sleep 1
test "$(wc -l </tmp/restarts)" = 3
generate
allow 198.51.100.77
allow one.lab.test
blocked 198.51.100.78
blocked two.lab.test
stop_box
uci delete passwall.custom
uci delete passwall.first
uci delete passwall.manual_shunt.custom
uci commit passwall
generate
allow 198.51.100.78
allow two.lab.test
if grep -q '.srs' /tmp/routes.json; then exit 1; fi
stop_box
uci delete passwall.manual_shunt
uci commit passwall
test "$(uci get passwall.@global[0].node)" = novax_auto
sha256sum -c /tmp/unchanged
echo 'PASS recovery, changed SRS behavior and withdrawal'
rm -rf "$srs"
echo first >/tmp/mode
job rule_update
sleep 1
test "$(wc -l </tmp/restarts)" = 3
if cmp -s /tmp/bak_v2ray/geoip.dat /usr/share/v2ray/geoip.dat; then exit 1; fi
echo 'PASS DAT-only refresh leaves default group running'
# Change non-zero-padded fields through the native options, then disable them.
uci set passwall.sub_novax.update_week_mode=2
uci set passwall.sub_novax.update_time_mode=08:09
uci set passwall.@global_rules[0].update_time_mode=06:07
uci commit passwall
schedule
grep -Eq '^9 8 \* \* 2 .*subscribe.lua' /etc/crontabs/root
grep -Eq '^7 6 \* \* 1 .*rule_update.lua' /etc/crontabs/root
uci delete passwall.sub_novax.update_week_mode
uci delete passwall.@global_rules[0].update_week_mode
uci commit passwall
schedule
test "$(wc -l </etc/crontabs/root)" = 1
: >/tmp/requests
lua "$share/subscribe.lua" start sub_novax cron
lua "$share/rule_update.lua" log all cron
test ! -s /tmp/requests
cp /etc/config/passwall "$j/novax_import"
echo 'socks://198.51.100.1:1081#Test' >"$j/subscription"
lua "$share/subscribe.lua" start sub_novax novax
if uci -c "$j" -q get novax_import.sub_novax.update_week_mode; then exit 1; fi
test "$(uci -c "$j" get novax_import.sub_novax.user_agent)" = Custom
echo 'PASS native reschedule, disable both, reject stale tasks and retain changes on reimport'
uci set 'passwall.@global_rules[0].update_week_mode=1'
uci delete passwall.sub_novax
uci set passwall.@global[0].node=manual
uci commit passwall
schedule
test "$(wc -l </etc/crontabs/root)" = 2
grep -q 'rule_update.lua' /etc/crontabs/root
uci set passwall.@global[0].enabled=0
uci commit passwall
schedule
test "$(wc -l </etc/crontabs/root)" = 1
sha256sum -c /tmp/unchanged
echo 'PASS active manual node without subscription, global stop and intact lists'
trap - EXIT
