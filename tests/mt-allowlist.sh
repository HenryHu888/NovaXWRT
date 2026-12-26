#!/bin/sh
# Invoked by mt-tail.sh only inside the temporary MT root.
set -eu
[ "$$" = 1 ] && [ ! -e /sys/class/net ] && [ -z "$(ip route show default)" ] || exit 2
mkdir -p /tmp/.uci /tmp/run /var/etc/v6dns-policy
policy=/var/etc/v6dns-policy
apply=/usr/sbin/v6dns-policy-apply
nft add table inet fw4
nft 'add set inet fw4 ipv6_allow_static { type ipv6_addr; flags interval; auto-merge; }'
gen() {
	/usr/share/v6dns-policy/gen-config.uc "$policy" 0 1070 >/dev/null
}
tick() { awk '{printf "%.0f\n", 100*$1}' /proc/uptime; }
present() { nft get element inet fw4 ipv6_allow_static "{ $1 }" >/dev/null 2>&1; }

cp /etc/config/v6dns_policy /tmp/empty
awk 'BEGIN { for (i=1; i<=1024; i++)
	printf "config whitelist_ip6\n\toption cidr \0472001:db8:%x::/64\047\n", i
}' >> /etc/config/v6dns_policy
gen
n=1
[ ! -s "$policy/static_ip6.nft" ] || n=32
for run in 1 2 3; do
	start=$(tick)
	for _ in $(seq 1 "$n"); do "$apply" reload-fw >/dev/null; done
	stop=$(tick)
	awk -v r="$run" -v n="$n" -v dt="$((stop-start))" 'BEGIN {print "allowlist",r,1024,n,dt*10/n,"ms/reload"}'
	present 2001:db8:1::1 && present 2001:db8:200::2 && present 2001:db8:400::3 || exit 1
	if present 2001:db8:401::1; then exit 1; fi
done
if [ -s "$policy/static_ip6.nft" ]; then
	echo 'add element inet fw4 ipv6_allow_static { ::gg }' > /tmp/bad
	printf 'flush set inet fw4 ipv6_allow_static\n' > "$policy/static_ip6.nft"
	cat /tmp/bad >> "$policy/static_ip6.nft"
	if "$apply" reload-fw 2>/dev/null; then exit 1; fi
	present 2001:db8:1::1
	echo 'PASS rejected batch kept the previous set'
fi
cp /tmp/empty /etc/config/v6dns_policy
gen
"$apply" reload-fw >/dev/null
if present 2001:db8:1::1; then exit 1; fi
echo 'PASS 1024 IPv6 prefixes and empty replacement'
