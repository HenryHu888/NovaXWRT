#!/usr/bin/env python3
"""Compare two unmodified disks in the hub-only lab using --scenario fresh.
Build the fixture from this revision's isolated-isp.go for both disks.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

tests = Path(__file__).resolve().parent
runner = (tests / "isolated-x86.py").read_text()
guest = (tests / "guest-check.sh").read_text()
assert sys.argv[sys.argv.index("--scenario")+1] == "fresh"
start = "ip netns exec isp /tmp/mock-isp >"
assert guest.count(start) == 1
guest = guest.replace(start, """ip -n isp addr add 11.0.9.9/32 dev lo
ip netns exec isp /tmp/mock-isp flow-origin >""")
measure = r"""
ip netns exec isp nft add table inet path
ip netns exec isp nft 'add chain inet path input { type filter hook input priority filter; policy accept; }'
for port in 443 32161; do
    for via in eth3 lo; do
        ip netns exec isp nft "add rule inet path input iifname $via ip daddr 11.0.9.9 tcp dport $port counter comment \"$via-$port\""
    done
done
hits() {
    ip netns exec isp nft list chain inet path input | awk -v rule="\"$1\"" '$NF==rule {for(i=1;i<=NF;i++) if($i=="packets") print $(i+1)}'
}
resources() {
    for service in mosdns sing-box dnsmasq chinadns-ng; do
        for pid in $(pidof "$service" || true); do
            ticks=$(awk '{print $14+$15}' "/proc/$pid/stat")
            rss=$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status")
            peak=$(awk '/^VmHWM:/ {print $2}' "/proc/$pid/status")
            step "proc-$1-$2-$service-$pid-ticks-$ticks-rss-$rss-peak-$peak"
        done
    done
}
measure() {
    step "measure-$1"
    if [ "$1" = direct ]; then good=eth3 bad=lo other=proxy; else good=lo bad=eth3 other=direct; fi
    old_good=$(hits "$good-443")
    old_bad=$(hits "$bad-443")
    hello=$(hits "$good-32161")
    wrong=$(hits "$bad-32161")
    before=$(grep -c "^audit-$1$" /tmp/lab-https || true)
    leak=$(grep -c "^audit-$other$" /tmp/lab-https || true)
    resources "$1" start
    ip netns exec client /tmp/mock-isp flow "$gw" "$1" >/tmp/numbers
    resources "$1" end
    while read -r line; do step "$line"; done </tmp/numbers
    sleep 1
    step "path-$1-verify"
    test "$(hits "$good-443")" -gt "$old_good"
    test "$(hits "$bad-443")" -eq "$old_bad"
    test "$(hits "$good-32161")" -gt "$hello"
    test "$(hits "$bad-32161")" -eq "$wrong"
    test "$(grep -c "^audit-$1$" /tmp/lab-https)" -gt "$before"
    test "$(grep -c "^audit-$other$" /tmp/lab-https || true)" -eq "$leak"
    step "upstream-$1-$(($(grep -c "^audit-$1$" /tmp/lab-https)-before))"
    no_plaintext
    if grep -qx unproxied /tmp/lab-https;then exit 1;fi
    passed "measure-$1"
}
measure direct
if [ "$1" = first ]; then
"""
guest = guest[:guest.index("step local-dns")] + measure + guest[guest.index("\tstep firewall\n"):]
guest = guest[:guest.index("step proxy-frontend")] + "measure proxy\nsync\n"
with tempfile.TemporaryDirectory() as work:
    loc = Path(work)
    (loc / "guest-check.sh").write_text(guest)
    entry = loc / "isolated-x86.py"
    assert runner.count("    for stages in boots:") == 1
    entry.write_text(runner.replace("    for stages in boots:", "    for stages in [('first',)]:"))
    subprocess.run([sys.executable, str(entry), *sys.argv[1:], "--power-cycle"], check=True)
