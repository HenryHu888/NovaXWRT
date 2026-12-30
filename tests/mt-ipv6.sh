#!/usr/bin/env bash
# One isolated MT smoke test. Run on arm64 Linux with a built MT root or sysupgrade.
set -euo pipefail
if [[ ${1:-} != --isolated ]]; then
	input=$(realpath "${1:?MT3600BE sysupgrade or root-mediatek directory}")
	d=$(mktemp -d)
	trap 'rm -rf -- "$d"' EXIT
	if [[ -d $input ]]; then
		cp -a --reflink=auto "$input" "$d/root"
	else
		tar -xOf "$input" --wildcards '*/root' >"$d/fs"
		unsquashfs -no-progress -no-xattrs -d "$d/root" "$d/fs" >/dev/null
	fi
	unshare -Urnmpf --mount-proc --propagation private bash "$0" --isolated "$d/root"
	exit
fi
[[ $$ == 1 && $(ip -o link | wc -l) == 1 ]]
cd "$2"
mkdir -p proc dev sys tmp/run/ubus tmp/.uci tmp/etc
mount -t proc proc proc
mount -t sysfs sysfs sys
for f in null urandom random zero; do touch dev/$f; mount --bind /dev/$f dev/$f; done
router() { chroot . "$@"; }
trap 'if [[ $? != 0 ]]; then tail -n 20 tmp/*.log; cat tmp/run/xwrt-ipv6.json; fi' EXIT
cat >etc/config/dhcp <<'CONFIG'
config dhcp lan
 option interface lan
 option ifname br-lan
 option ra server
 option ra_slaac 1
 option ra_default 0
 option prefix_filter 'fc00::/7'
 option dhcpv6 server
 option dhcpv6_pd 0
CONFIG
cat >etc/config/novax_devices <<'CONFIG'
config devices settings
config device nxdev_020000000001
 option mac '02:00:00:00:00:01'
 option public6 '1'
 list inbound6 'both:51413'
CONFIG
# Supply netifd's delegated-prefix event. Run the packaged odhcpd and controller.
cat >tmp/net.uc <<'UC'
import {connect} from 'ubus';
import {readfile} from 'fs';
import * as uloop from 'uloop';
uloop.init();
let bus = connect();
let obj = bus.publish('network.interface', {dump:{call: req => {
	let pd = trim(readfile('/tmp/pd'));
	req.reply({interface:[
		{interface:'lan', l3_device:'br-lan', up:true},
		{interface:'wan6', l3_device:'wan', up:!!pd, 'ipv6-prefix':[
			{address:pd, mask:60, preferred:1800, valid:3600, assigned:{lan:{address:pd, mask:64}}}]}
	]});
}}});
uloop.run();
UC
echo '2001:db8:1::' >tmp/pd
ip link set lo up
ip link add br-lan address 02:00:00:00:00:aa type bridge
ip link set br-lan up
sysctl -qw net.ipv6.conf.all.forwarding=1 net.ipv4.ip_forward=1
# MT does not load br_netfilter. Avoid a second host bridge traversal in Orb.
sysctl -eqw net.bridge.bridge-nf-call-iptables=0 net.bridge.bridge-nf-call-ip6tables=0
ip addr add 10.0.0.1/24 dev br-lan
ip -6 addr add fd00:3600:be::1/64 dev br-lan nodad
ip -6 addr add 2001:db8:1::1/64 dev br-lan nodad
unshare -n sleep 180 & a=$!
unshare -n sleep 180 & b=$!
unshare -n sleep 180 & w=$!
native() { nsenter -t "$a" -n "$@"; }
normal() { nsenter -t "$b" -n "$@"; }
isp() { nsenter -t "$w" -n "$@"; }
chroot . /sbin/ubusd >tmp/ubus.log 2>&1 &
sleep .1
ip link add wan type veth peer name isp netns "$w"
ip link set wan up
ip -6 addr add 3fff:0:100::1/64 dev wan nodad
isp ip link set isp up
ip addr add 192.0.2.1/24 dev wan
isp ip addr add 192.0.2.2/24 dev isp
ip route add default via 192.0.2.2
isp ip -6 addr add 3fff:0:100::2/64 dev isp nodad
isp ip route add 10.0.0.0/24 via 192.0.2.1
isp ip addr add 11.0.9.9/32 dev isp
isp ip -6 route add default via 3fff:0:100::1
ip -6 route add default via 3fff:0:100::2
chroot . /usr/bin/ucode /tmp/net.uc >tmp/net.log 2>&1 &
chroot . /usr/sbin/odhcpd -f -u >tmp/ra.log 2>&1 & ra=$!
router /usr/sbin/xwrt-ipv6 ensure
chroot . /usr/sbin/xwrt-ipv6 daemon >tmp/service.log 2>&1 &
sleep .3
sync_policy() { router /usr/sbin/xwrt-ipv6 sync; }
sync_policy
router /bin/sh /etc/uci-defaults/92-firewall-v6policy
router /sbin/fw4 print >tmp/ruleset
grep -q 'meta nfproto ipv4 masquerade' tmp/ruleset
if grep -q 'nfproto ipv6 .*masquerade' tmp/ruleset; then exit 1; fi
router /usr/sbin/nft -f /tmp/ruleset
for i in a b; do
	ns=${!i}
	id=$((ns==a?1:2))
	ip link add v$i type veth peer name lan netns "$ns"
	ip link set v$i master br-lan up
	nsenter -t "$ns" -n ip link set lan address "02:00:00:00:00:0$id" up
	nsenter -t "$ns" -n ip addr add 10.0.0.1$id/24 dev lan
	nsenter -t "$ns" -n ip route add default via 10.0.0.1
done
sleep 4
kill -HUP "$ra"
for attempt in {1..150}; do
	normal ip -6 -br addr | grep -q 'fd00:3600:be:' &&
		native ip -6 -br addr | grep -q 'fd00:3600:be:' &&
		native ip -6 -o addr show dev lan | grep '2001:db8:1:' | grep -qv tentative && break
	sleep .1
done
native ip -6 route show default | grep 'via fe80:'
test -z "$(normal ip -6 route show default)"
native ip -6 -br addr | grep -q 'fd00:3600:be:'
normal ip -6 -br addr | grep -q 'fd00:3600:be:'
if normal ip -6 -br addr | grep -q '2001:db8:'; then exit 1; fi
portset() { router /usr/sbin/nft list set inet xwrt inbound6; }
addr=$(native ip -6 -o addr show dev lan | awk '/2001:db8:1:/ && !found {sub(/\/.*/, "", $4); print $4; found=1}')
inbound_ready() {
	ip -6 neigh show to "$addr" dev br-lan | grep -q '02:00:00:00:00:01 REACHABLE' &&
		router /usr/sbin/nft get element inet xwrt inbound6 "{ $addr . tcp . 51413 }" >/dev/null 2>&1 &&
		router /usr/sbin/nft get element inet xwrt inbound6 "{ $addr . udp . 51413 }" >/dev/null 2>&1
}
# An observed source is only a hint. A stale neighbor must pass NUD.
native python3 - "$addr" <<'PY'
import socket, sys
with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as client:
    client.bind((sys.argv[1], 0))
    client.sendto(b"hello", ("2001:db8:1::1", 51413))
PY
for attempt in {1..120}; do inbound_ready && break; sleep .1; done
inbound_ready
ip -6 neigh del "$addr" dev br-lan
for attempt in {1..50}; do inbound_ready && break; sleep .1; done
inbound_ready
portset | grep '2001:db8:1:.*tcp . 51413'
portset | grep '2001:db8:1:.*udp . 51413'
if native ping -6 -qc1 -W1 3fff:0:100::2 >/dev/null; then exit 1; fi
echo 'PASS same LAN, ULA, directed RA, default deny and dual-protocol inbound binding'

# A real TCP and UDP round trip to an IPv6-only peer in each direction.
cat >tmp/peer.py <<'PY'
import socket as s, sys
host, port = sys.argv[1], 51413
if host == 'listen':
    with s.socket(s.AF_INET6, s.SOCK_STREAM) as server, s.socket(s.AF_INET6, s.SOCK_DGRAM) as udp:
        udp.bind((sys.argv[2] if len(sys.argv) > 2 else '::', port))
        server.setsockopt(s.SOL_SOCKET, s.SO_REUSEADDR, 1)
        server.bind(('::', port))
        server.listen()
        conn, addr = server.accept()
        assert not addr[0].startswith('::ffff:')
        with conn:
            conn.sendall(conn.recv(32))
        data, src = udp.recvfrom(32)
        udp.sendto(data, src)
else:
    family = s.AF_INET6 if ':' in host else s.AF_INET
    for kind in (s.SOCK_STREAM, s.SOCK_DGRAM):
        with s.socket(family, kind) as sock:
            sock.settimeout(3)
            sock.connect((host, port))
            sock.sendall(b'mt6')
            assert sock.recv(32) == b'mt6'
PY
native python3 tmp/peer.py listen & peer=$!
sleep .2
isp python3 tmp/peer.py "$addr"
wait "$peer"
echo 'PASS WAN-initiated TCP/UDP and direct replies to an unlisted peer'

cat >>etc/config/v6dns_policy <<'CONFIG'

config whitelist_domain
 option domain 'mt6.example.org'
 option force_ipv6 '1'
config override
 option domain 'mt6.example.org'
 option record_type 'AAAA'
 option target_ip '3fff:0:100::2'
config override
 option domain 'dual.example.org'
 option record_type 'AAAA'
 option target_ip '3fff:0:100::3'
config override
 option domain 'dual.example.org'
 option record_type 'A'
 option target_ip '11.0.9.9'
config override
 option domain 'only.example.org'
 option record_type 'AAAA'
 option block_other_family '1'
 option target_ip '3fff:0:100::3'
CONFIG
router /usr/share/v6dns-policy/gen-config.uc /var/etc/v6dns-policy 0 1070
# Model the PassWall sets used by the packaged classifier in this netns.
mkdir -p tmp/etc/passwall
touch tmp/etc/passwall/PSW_RULE.nft
pw() { router /usr/sbin/nft "$@"; }
pw 'add table inet passwall'
pw 'add set inet passwall psw_fake_ready { type ipv4_addr; flags timeout; }'
for kind in block white black chn shunt; do
	pw "add set inet passwall psw_${kind}6_static { type ipv6_addr; flags interval; }"
	pw "add set inet passwall psw_${kind}_static { type ipv4_addr; flags interval,timeout; }"
done
pw 'add element inet passwall psw_chn6_static { 3fff:0:100::2 }'
chroot . /usr/bin/mosdns start -c /var/etc/v6dns-policy/mosdns-v6dns.yaml -d /etc/mosdns >tmp/mos.log 2>&1 &
chroot . /usr/sbin/dnsmasq -d --user=root -C /dev/null --no-resolv --no-hosts --add-mac \
	--stop-dns-rebind --cache-size=0 --server=127.0.0.1#5335 >tmp/dns.log 2>&1 &
# Exercise the actual procd selector including administrator overrides.
router /bin/sh -e <<'SH'
. /etc/init.d/xwrt-fake
procd_open_instance() { :; }
procd_set_param() {
	if [ "$1" = command ]; then shift; selected="$*"; fi
}
procd_close_instance() { :; }
config_path=/usr/share/xwrt-ipv6/fake.json
test -s /var/etc/v6dns-policy/rules/ipv6_allowed_domains.txt
start_service
test "$selected" = /usr/sbin/xwrt-fake
echo >>"$config_path"
start_service
test "$selected" = "/usr/bin/sing-box run -c $config_path"
cp /usr/share/xwrt-ipv6/fake.default "$config_path"
SH
echo 'PASS packaged direct relay and custom sing-box fallback'
chroot . /usr/sbin/xwrt-fake >tmp/box.log 2>&1 &
echo $! >tmp/run/xwrt-fake.ready
isp python3 tmp/peer.py listen & peer=$!
sleep .5
query() { "$1" chroot . /usr/bin/dig +short +time=2 +tries=1 @10.0.0.1 mt6.example.org "$2" "${@:3}"; }
test "$(query native AAAA)" = 3fff:0:100::2
test -z "$(query native A)"
test -z "$(query normal AAAA +ednsopt=65001:020000000001)"
fake=$(query normal A +tcp)
[[ $fake == 198.18.* ]]
python3 - "$fake" <<'PY'
import ipaddress, sys
alias = int(ipaddress.ip_address(sys.argv[1])) & 65535
with open("tmp/run/xwrt-fake/targets", "rb") as slots:
    slots.seek(alias * 16)
    assert ipaddress.ip_address(slots.read(16)) == ipaddress.ip_address("3fff:0:100::2")
PY
pw "get element inet passwall psw_chn_static { $fake }" >/dev/null
# The marker must survive a hit, but the separate per-device grant must be
# reinstalled if the controller removed it. Short markers must be renewed.
marker() {
	pw "delete element inet passwall psw_fake_ready { $fake }"
	pw "add element inet passwall psw_fake_ready { $fake timeout $1 comment \"probe\" }"
}
ready() { pw "get element inet passwall psw_fake_ready { $fake }"; }
marker 1d
grant="02:00:00:00:00:02 . $fake"
ttl=$(native chroot . /usr/bin/dig +noall +answer +time=2 +tries=1 @10.0.0.1 mt6.example.org AAAA | awk '$4=="AAAA"{print $2}')
pw "delete element inet xwrt fake_allow { $grant }"
pw "add element inet xwrt fake_allow { $grant timeout ${ttl}s comment \"live\" }"
test "$(query normal A)" = "$fake"
[[ $(pw "get element inet xwrt fake_allow { $grant }") == *live* ]]
pw "delete element inet xwrt fake_allow { $grant }"
test "$(query normal A)" = "$fake"
[[ $(ready) == *probe* ]]
pw "get element inet xwrt fake_allow { $grant }" >/dev/null
marker 1s
test "$(query normal A)" = "$fake"
renewed=$(ready)
[[ $renewed != *probe* ]]
for set in psw_fake_ready psw_chn_static psw_chn6_static; do pw "flush set inet passwall $set"; done
pw 'add element inet passwall psw_black6_static { 3fff:0:100::2 }'
test "$(query normal A)" = "$fake"
pw "get element inet passwall psw_black_static { $fake }" >/dev/null
pw 'flush set inet passwall psw_fake_ready'
pw 'flush set inet passwall psw_black_static'
router /usr/bin/mosdns xwrt-reclassify
ready >/dev/null
pw "get element inet passwall psw_black_static { $fake }" >/dev/null
echo 'PASS FakeIP classification reuse, independent grants, renewal and rule replacement'
normal python3 tmp/peer.py "$fake"
wait "$peer"
native ping -6 -qc1 -W1 3fff:0:100::2 >/dev/null
normal ip -6 addr add 2001:db8:1::100/64 dev lan nodad
normal ip -6 route add default via 2001:db8:1::1
if normal ping -6 -qc1 -W1 3fff:0:100::2 >/dev/null; then exit 1; fi
echo 'PASS client identity, forced AAAA, FakeIP TCP/UDP and manual-address denial'
isp ip -6 addr add 3fff:0:100::3/64 dev isp nodad
# The client already has PD, a default route and inbound access. The
# destination is reachable, yet neither a resolver nor a literal can use
# it until the individual device explicitly opts in.
scope_query() { "$1" chroot . /usr/bin/dig +short +time=2 +tries=1 @10.0.0.1 "$2.example.org" "$3" "$4"; }
test -z "$(scope_query native dual AAAA +tcp)"
test "$(scope_query native dual A +notcp)" = 11.0.9.9
native ping -4 -qc1 -W1 11.0.9.9
if native ping -6 -qc1 -W1 3fff:0:100::3; then exit 1; fi
echo 'PASS default scope denies unlisted AAAA and literal, IPv4 fallback reachable'
set_scope() {
	router /sbin/uci set "novax_devices.nxdev_020000000001.outbound6=$1"
	router /sbin/uci commit novax_devices
	sync_policy
	for attempt in {1..30}; do
		test "$(scope_query native dual AAAA +notcp)" != "$2" || return 0
		sleep .1
	done
	return 1
}
set_scope dual 3fff:0:100::3
test "$(scope_query native dual AAAA +tcp)" = 3fff:0:100::3
test "$(scope_query native dual A +tcp)" = 11.0.9.9
test -z "$(scope_query native only A +tcp)"
test -z "$(query native A)"
test "$(query native AAAA)" = 3fff:0:100::2
test -z "$(scope_query normal dual AAAA +notcp)"
if normal ping -6 -qc1 -W1 3fff:0:100::3; then exit 1; fi
if pw 'get element inet xwrt ipv6_allow_dyn { 02:00:00:00:00:01 . 3fff:0:100::3 }' >/dev/null 2>&1; then exit 1; fi
native ip -6 addr add 2001:db8:1::bb/64 dev lan nodad
native ping -6 -I 2001:db8:1::bb -qc2 -W1 3fff:0:100::3
# Renewal with a live privacy address must keep the current /64 usable.
sync_policy
sync_policy
native ping -6 -I 2001:db8:1::bb -qc1 -W1 3fff:0:100::3
echo 'PASS repeat sync while dual-stack permission is in use'
pw 'get element inet xwrt dual6_seen { 02:00:00:00:00:01 . 2001:db8:1::bb }'
isp python3 tmp/peer.py listen 3fff:0:100::3 & peer=$!
sleep .2
native python3 tmp/peer.py 3fff:0:100::3
wait "$peer"
set_scope listed ''
if native ping -6 -I 2001:db8:1::bb -qc1 -W1 3fff:0:100::3; then exit 1; fi
if pw 'get element inet xwrt dual6_seen { 02:00:00:00:00:01 . 2001:db8:1::bb }' >/dev/null 2>&1; then exit 1; fi
native ping -6 -qc1 -W1 3fff:0:100::2
test "$(scope_query native dual A +notcp)" = 11.0.9.9
echo 'PASS explicit dual stack, separate device, temporary source, TCP/UDP, forced family and narrowing'
# Observe the temporary routing bit exactly where PassWall receives it.
# Check that neither a source address alone nor the native option can
# expand the destination policy. The bit must be gone before forwarding.
has_native() { pw 'get element inet xwrt native6 { 02:00:00:00:00:01 }' >/dev/null 2>&1; }
if has_native; then exit 1; fi
router /sbin/uci set novax_devices.nxdev_020000000001.native6=1
router /sbin/uci commit novax_devices
sync_policy
has_native
test -z "$(scope_query native dual AAAA +notcp)"
pw 'add chain inet passwall observe { type filter hook prerouting priority -151; policy accept; }'
pw 'add rule inet passwall observe iifname br-lan meta mark & 0x00800000 != 0 ip6 daddr 3fff:0:100::2 meta l4proto tcp counter comment "native-tcp"'
pw 'add rule inet passwall observe iifname br-lan meta mark & 0x00800000 != 0 ip6 daddr 3fff:0:100::2 meta l4proto udp counter comment "native-udp"'
pw 'add rule inet passwall observe iifname br-lan meta mark & 0x00800000 != 0 ip6 daddr 3fff:0:100::3 counter comment "unlisted"'
pw 'add chain inet passwall after_route { type filter hook forward priority -10; policy accept; }'
pw 'add rule inet passwall after_route iifname br-lan meta mark & 0x00800000 != 0 counter drop'
isp python3 tmp/peer.py listen 3fff:0:100::2 & peer=$!
sleep .2
native python3 tmp/peer.py 3fff:0:100::2
wait "$peer"
native python3 - <<'PY'
import socket
with socket.socket(socket.AF_INET6, socket.SOCK_DGRAM) as s:
    s.bind(('2001:db8:1::bb', 0))
    for dst in ['3fff:0:100::3', '3fff:0:100::2']:
        s.sendto(b'check', (dst, 51413))
PY
if normal ping -6 -qc1 -W1 3fff:0:100::2; then exit 1; fi
pw 'list chain inet passwall observe' | grep -Eq 'packets [1-9].*"native-tcp"'
pw 'list chain inet passwall observe' | grep -Eq 'packets [1-9].*"native-udp"'
pw 'list chain inet passwall observe' | grep -Eq 'packets 0 bytes 0.*"unlisted"'
pw 'list chain inet passwall after_route' | grep -q 'packets 0 bytes 0'
pw 'get element inet xwrt dual6_seen { 02:00:00:00:00:01 . 2001:db8:1::bb }'
router /usr/sbin/xwrt-ipv6 reroute 02:00:00:00:00:01
echo 'PASS native limited to authorized destinations, TCP/UDP, temporary source and no mark leak'
# Prefix handover must discard old per-client grants. The configured
# hostname is immediately resolved again by the target worker, so test
# a distinct old address as well as successful re-enrolment of its answer.
dynamic() { pw "get element inet xwrt ipv6_allow_dyn { 02:00:00:00:00:01 . $1 }" >/dev/null 2>&1; }
old=3fff:0:100::99
pw "add element inet xwrt ipv6_allow_dyn { 02:00:00:00:00:01 . $old }"
dynamic "$old"
old_fake=198.18.250.240
old_pair="02:00:00:00:00:01 . $old_fake"
pw "add element inet xwrt fake_allow { $old_pair timeout 3m }"
router /usr/sbin/xwrt-grants fake >tmp/fakes
grep -Fx "02:00:00:00:00:01 $old_fake" tmp/fakes
router /usr/sbin/xwrt-grants >tmp/grants
grep -Fx '#2' tmp/grants
grep -Fx "02:00:00:00:00:01 $old" tmp/grants
router /usr/bin/ucode -e '
	let rpc = loadfile("/usr/share/rpcd/ucode/luci.v6dns_policy")()["luci.v6dns_policy"];
	let data = rpc.status.call();
	assert(data.mosdns_listening && data.fake_ready && data.dyn_set.count == 2);
	assert(length(data.dyn_set.entries) == 2);
'
echo 'PASS streaming MAC and IPv6 grants and LuCI listener status'
ip -6 addr add 2001:db8:2::1/64 dev br-lan nodad
echo '2001:db8:2::' >tmp/pd
sync_policy
for attempt in {1..120}; do
	native ip -6 -br addr | grep -q '2001:db8:2:' && break
	sleep .1
done
native ip -6 -br addr | grep -q '2001:db8:2:'
if portset | grep -q '2001:db8:1:'; then exit 1; fi
has_native
if pw 'get element inet xwrt dual6_seen { 02:00:00:00:00:01 . 2001:db8:1::bb }' >/dev/null 2>&1; then exit 1; fi
if dynamic "$old"; then exit 1; fi
if pw "get element inet xwrt fake_allow { $old_pair }" >/dev/null 2>&1; then exit 1; fi
pw "get element inet xwrt fake_allow { $grant }" >/dev/null
for attempt in {1..100}; do dynamic 3fff:0:100::2 && break; sleep .1; done
dynamic 3fff:0:100::2
: >tmp/pd
sync_policy
if has_native; then exit 1; fi
if dynamic 3fff:0:100::2; then exit 1; fi
test -z "$(native ip -6 route show default)"
native ping -6 -qc1 -W1 fd00:3600:be::1 >/dev/null
normal ping -4 -qc1 -W1 10.0.0.1 >/dev/null
echo '2001:db8:2::' >tmp/pd
sync_policy
for attempt in {1..120}; do
	native ip -6 route show default | grep -q 'via fe80:' && break
	sleep .1
done
native ip -6 route show default | grep 'via fe80:'
has_native
sed -i 's/public6 .1./public6 0/' etc/config/novax_devices
sync_policy
if has_native; then exit 1; fi
test -z "$(native ip -6 route show default)"
if portset | grep -q '51413'; then exit 1; fi
if dynamic 3fff:0:100::2; then exit 1; fi
echo 'PASS renumber, PD loss, recovery and revocation'
