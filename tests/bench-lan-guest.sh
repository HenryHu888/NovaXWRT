# shellcheck shell=dash
# Sourced only inside the isolated QEMU guest.
# Record anonymous memory separately from shared executable pages.
# Keep the sampling outside both timed loops. This profile uses only
# isolated test processes and the disposable 512 MiB x86 guest.
lan_memory() (
	set -- "$1" "$2" "$(awk '
		/^MemAvailable:/ { avail=$2 }
		/^AnonPages:/ { anon=$2 }
		/^SUnreclaim:/ { slab=$2 }
		END { printf "avail-%d-anon-%d-slab-%d",avail,anon,slab }
	' /proc/meminfo)"
	step "kib-$1-$2-$3"
	for service in mosdns sing-box xwrt-fake dnsmasq chinadns-ng; do
		total=0
		count=0
		for pid in $(pidof "$service" || true); do
			amount=$(awk '/^RssAnon:/ {print $2}' "/proc/$pid/status" 2>/dev/null) || continue
			[ -n "$amount" ] || continue
			total=$((total + amount))
			count=$((count + 1))
		done
		step "kib-$1-$2-$service-count-$count-anon-$total"
	done
)

measure() {
	step "measure-$1"
	lan_memory "$1" start
	before_d=$(grep -c '^audit-direct$' /tmp/lab-https || true)
	before_p=$(grep -c '^audit-proxy$' /tmp/lab-https || true)
	ip netns exec client /tmp/mock-isp bench "$gw" "$1" >/tmp/numbers
	while read -r line; do step "$line"; done </tmp/numbers
	sleep 1
	d=$(grep -c '^audit-direct$' /tmp/lab-https || true)
	p=$(grep -c '^audit-proxy$' /tmp/lab-https || true)
	step "count-$1-direct-$((d-before_d))-proxy-$((p-before_p))"
	lan_memory "$1" end
	passed "measure-$1"
}
