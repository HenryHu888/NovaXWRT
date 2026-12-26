# shellcheck shell=dash
# Sourced only inside the isolated QEMU guest.
measure() {
	step "measure-$1"
	before_d=$(grep -c '^audit-direct$' /tmp/lab-https || true)
	before_p=$(grep -c '^audit-proxy$' /tmp/lab-https || true)
	ip netns exec client /tmp/mock-isp bench "$gw" "$1" >/tmp/numbers
	while read -r line; do step "$line"; done </tmp/numbers
	sleep 1
	d=$(grep -c '^audit-direct$' /tmp/lab-https || true)
	p=$(grep -c '^audit-proxy$' /tmp/lab-https || true)
	step "count-$1-direct-$((d-before_d))-proxy-$((p-before_p))"
	passed "measure-$1"
}
