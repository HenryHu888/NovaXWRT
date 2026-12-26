#!/usr/bin/env python3
"""Measure a disposable, offline LAN. No changes to either installed firmware.
Use the isolated-x86 CLI with --scenario fresh. This does not replace the suite.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

tests = Path(__file__).resolve().parent
runner = (tests / "isolated-x86.py").read_text()
guest = (tests / "guest-check.sh").read_text()
assert "--scenario" in sys.argv and sys.argv[sys.argv.index("--scenario")+1] == "fresh"
# Compare against r1 as well. Require the operational checks shared by both,
# then measure the DNS routes actually used by each complete image.
guest = guest[:guest.index("isp_ready()")] + """isp_ready() {
    ! busybox pgrep -f '[v]6dns-policy-apply (sync|apply)' >/dev/null && agent dns
}
""" + guest[guest.index("for i in $(seq 1 90)"):]
bench = """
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
measure direct
if [ "$1" = first ]; then
"""
guest = guest[:guest.index("step local-dns")] + bench + guest[guest.index("\tstep firewall\n"):]
guest = guest[:guest.index("step proxy-frontend")] + "measure proxy\nsync\n"
with tempfile.TemporaryDirectory() as work:
    loc = Path(work)
    (loc / "guest-check.sh").write_text(guest)
    entry = loc / "isolated-x86.py"
    # Exercise just the first boot and shut down; the full suite handles reboots.
    assert "    for stages in boots:" in runner
    entry.write_text(runner.replace("    for stages in boots:", "    for stages in [('first',)]:"))
    subprocess.run([sys.executable, str(entry), *sys.argv[1:], "--power-cycle"], check=True)
