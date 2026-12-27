# shellcheck shell=dash
# Sourced only inside the isolated QEMU guest.
failures=0
watch_ready() {
	grep -Fq 'https://dns.alidns.com/dns-query' /var/etc/mosdns-v6dns.yaml || { step no-config;return 1; }
	! grep -q 'udp://' /var/etc/mosdns-v6dns.yaml || { step bad-route;return 1; }
	! busybox pgrep -f '[v]6dns-policy-apply (sync|apply)' >/dev/null || { step applying;return 1; }
	agent dns || { step state-not-ready;return 1; }
}
query_ready() {
	dig +short +tries=1 +time=4 @127.0.0.1 "transition-$1-$2.audit.example.org" A |grep -qx '11.0.0.1'
}
before=$(pidof mosdns)
for cycle in 1 2 3; do
	initial=$failures
	if [ "$cycle" != 1 ]; then
		ifup wan
		sleep 1
		for n in $(seq 1 60); do
			if agent wan && ip -4 route |grep -q ^default; then break; fi
			sleep 1
		done
		agent wan
		ip -4 route show default | grep -q '^default'
	fi
	for _ in $(seq 1 90); do
		isp_ready && break
		sleep 1
	done
	if watch_ready; then step "cycle-$cycle-second-ok"; else step "cycle-$cycle-second-transient"; fi
	for n in $(seq 1 10); do
		if busybox pgrep -f '[v]6dns-policy-apply (sync|apply)' >/dev/null; then step "cycle-$cycle-sample-$n-sync";fi
		if query_ready "$cycle" "$n";then step "cycle-$cycle-dns-$n-ok";else failures=$((failures+1)); step "cycle-$cycle-dns-$n-failed";fi
		sleep 1
	done
	isp_ready
	no_plaintext
	if [ "$frontend" = "$(frontend_pid)" ]; then
		step "cycle-$cycle-same-frontend"
	else
		failures=$((failures+1))
		step "cycle-$cycle-frontend-reloaded"
	fi
	if [ "$before" = "$(pidof mosdns)" ]; then
		step "cycle-$cycle-same-resolver"
	else
		failures=$((failures+1))
		step "cycle-$cycle-reloaded"
	fi
	if [ "$initial" = "$failures" ]; then passed "cycle-$cycle"; fi
done
test "$failures" = 0
passed wan-resume
