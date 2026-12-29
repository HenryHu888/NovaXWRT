#!/usr/bin/env bash
# Run either adapter behind a real TPROXY rule in a throwaway network.
# Example: bash tests/perf/fake.sh /path/to/xwrt-fake
set -euo pipefail
if [[ $1 != --isolated ]]; then
	exec unshare -Urnmpf --mount-proc --propagation private bash "$0" --isolated "$@"
fi
shift
[[ $$ == 1 && $(ip -o link | wc -l) == 1 ]]
mount -t tmpfs tmpfs /run
mkdir /run/xwrt-fake
ip link set lo up
ip -6 addr add 2001:db8::2/128 dev lo nodad
ip -6 addr add 2001:db8::3/128 dev lo nodad
unshare -n sleep 180 & client=$!
for ((i=0; i<100; i++)); do
	[[ /proc/self/ns/net -ef /proc/$client/ns/net ]] || break
	sleep .01
done
peer() { nsenter -t "$client" -n "$@"; }
ip link add lan type veth peer name eth0 netns "$client"
ip addr add 192.0.2.1/24 dev lan
ip link set lan up
peer ip link set eth0 up
peer ip addr add 192.0.2.2/24 dev eth0
peer ip addr add 192.0.2.3/24 dev eth0
peer ip route add 198.18.0.0/16 via 192.0.2.1
ip -4 rule add priority 10618 fwmark 0x04000000 lookup 618
ip -4 route add local default dev lo table 618
nft -f - <<'RULES'
table inet fixture {
	chain pre {
		type filter hook prerouting priority -150; policy accept;
		iifname "lan" ip daddr 198.18.0.0/16 meta l4proto { tcp, udp } tproxy ip to 127.0.0.1:15064 meta mark set 0x04000000 accept
	}
}
RULES
echo 2001:db8::2 >/run/xwrt-fake/198.18.1.2
echo 2001:db8::2 >/run/xwrt-fake/198.18.1.6
echo ::ffff:192.0.2.1 >/run/xwrt-fake/198.18.1.3
echo invalid >/run/xwrt-fake/198.18.1.4
# R2 and new relays can be compared on the old format. Also test the
# compact live table, including an empty slot with a stale legacy file.
if [[ ${LEGACY_SLOTS:-${COMPAT_R2:-0}} != 1 ]]; then
	echo 2001:db8::2 >/run/xwrt-fake/198.18.1.5
	python3 - <<'PY'
import ipaddress
with open('/run/xwrt-fake/targets', 'wb') as out:
    out.seek(0x0102 * 16)
    for address in ('2001:db8::2', '::ffff:192.0.2.1', '::1', '::', '2001:db8::2'):
        out.write(ipaddress.ip_address(address).packed)
PY
fi
script=$(dirname "$0")/fake.py
python3 "$script" server & server=$!
"$@" & adapter=$!
for ((i=0; i<1000; i++)); do
	kill -0 "$adapter" && kill -0 "$server" || exit 1
	if [[ -e /run/ready ]] && grep -q '0100007F:3AD8 ' /proc/net/tcp && grep -q '0100007F:3AD8 ' /proc/net/udp; then
		break
	fi
	sleep .01
done
[[ -e /run/ready ]] && grep -q '0100007F:3AD8 ' /proc/net/udp || exit 1
peer python3 "$script" "$adapter"
kill -0 "$adapter" "$server"
