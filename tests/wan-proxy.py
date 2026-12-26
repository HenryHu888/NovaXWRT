#!/usr/bin/env python3
"""One fresh boot with a UDP-capable ISP-side SOCKS receiver, no external NIC."""
from pathlib import Path
import subprocess
import sys
import tempfile

assert sys.argv[sys.argv.index("--scenario")+1] == "fresh"
here = Path(__file__).resolve().parent
runner = (here / "isolated-x86.py").read_text()
guest = (here / "guest-check.sh").read_text()
needle = "ip netns exec isp microsocks -i 198.51.100.1 -p 1080"
assert guest.count(needle) == runner.count("    for stages in boots:") == 1
guest = guest.replace(needle, """cp /usr/bin/sing-box /tmp/ispbox
echo '{"inbounds":[{"type":"socks","listen":"198.51.100.1","listen_port":1080}],"outbounds":[{"type":"direct"}]}' >/tmp/ispbox.json
ip netns exec isp /tmp/ispbox run -c /tmp/ispbox.json""")
guest = guest.replace("passed direct-encrypted", """passed direct-encrypted
    ip netns exec client dig +short +tries=1 +time=6 @"$gw" policy.probe.audit.example.org A | grep -qx '11.0.0.2'
    passed policy-direct""")
guest = guest[:guest.index("if [ \"$1\" = first ] && [ \"$(cat /tmp/scenario)\" = fresh ]; then")]
guest += (here / "wan-proxy-guest.sh").read_text()
with tempfile.TemporaryDirectory() as work:
    loc = Path(work)
    (loc / "guest-check.sh").write_text(guest)
    entry = loc / "isolated-x86.py"
    entry.write_text(runner.replace("    for stages in boots:", "    for stages in [('first',)]:"))
    subprocess.run([sys.executable, str(entry), *sys.argv[1:], "--power-cycle"], check=True)
