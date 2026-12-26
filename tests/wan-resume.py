#!/usr/bin/env python3
"""Supplementary startup observation in the private hub-only guest.
Use with the same arguments as bench-flow.py, --scenario fresh.
"""
from pathlib import Path
import tempfile, subprocess, sys
assert sys.argv[sys.argv.index("--scenario")+1] == "fresh"
tests = Path(__file__).resolve().parent
runner = (tests/"isolated-x86.py").read_text()
g = (tests/"guest-check.sh").read_text()
# Keep the original first successful check. Record the immediate second
# result and the cause of any transient negative, then test actual answers.
g = g[:g.index("stable=0")] + r"""
watch_ready() {
    grep -Fq 'https://223.5.5.5/dns-query' /var/etc/mosdns-v6dns.yaml || { step no-config;return 1; }
    ! grep -q 'udp://' /var/etc/mosdns-v6dns.yaml || { step bad-route;return 1; }
    ! busybox pgrep -f '[v]6dns-policy-apply (sync|apply)' >/dev/null || { step applying;return 1; }
    agent dns || { step state-not-ready;return 1; }
}
query_ready() {
    dig +short +tries=1 +time=4 @127.0.0.1 "transition-$1-$2.audit.example.org" A |grep -qx '11.0.0.1'
}
for cycle in 1 2 3; do
    if [ "$cycle" != 1 ]; then
        ifup wan
        sleep 1
        for n in $(seq 1 60); do
            if agent wan && ip -4 route |grep -q ^default; then break; fi
            sleep 1
        done
        agent wan
    fi
    for i in $(seq 1 90); do
        isp_ready && break
        sleep 1
    done
    if watch_ready; then step "cycle-$cycle-second-ok"; else step "cycle-$cycle-second-transient"; fi
    before=$(pidof mosdns)
    for n in $(seq 1 10); do
        if busybox pgrep -f '[v]6dns-policy-apply (sync|apply)' >/dev/null; then step "cycle-$cycle-sample-$n-sync";fi
        if query_ready "$cycle" "$n";then step "cycle-$cycle-dns-$n-ok";else step "cycle-$cycle-dns-$n-failed";fi
        sleep 1
    done
    isp_ready
    no_plaintext
    if [ "$before" = "$(pidof mosdns)" ];then step "cycle-$cycle-same-resolver";else step "cycle-$cycle-reloaded";fi
    passed "cycle-$cycle"
done
"""
assert "    for stages in boots:" in runner
with tempfile.TemporaryDirectory() as work:
    loc=Path(work)
    (loc/"guest-check.sh").write_text(g)
    entry=loc/"isolated-x86.py"
    entry.write_text(runner.replace("    for stages in boots:", "    for stages in [('first',)]:"))
    # Keep collecting all samples so a failed run still shows every transition.
    ok = 0
    with subprocess.Popen([sys.executable,str(entry),*sys.argv[1:],"--power-cycle"],
                          text=True, stdout=subprocess.PIPE) as run:
        for line in run.stdout:
            print(line,end="",flush=True)
            if line.startswith("STEP first/cycle-") and line.strip().endswith(("-same-resolver","-ok")):
                if "-dns-" in line or "-same-resolver" in line:
                    ok += 1
        if run.wait() != 0 or ok != 33:
            raise SystemExit("WAN continuity check failed")
