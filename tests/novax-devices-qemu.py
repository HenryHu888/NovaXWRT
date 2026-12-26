#!/usr/bin/env python3
"""Run the EFI regression with three extra clients on the private LAN hub."""
from pathlib import Path
import subprocess
import sys
import tempfile

tests = Path(__file__).resolve().parent
runner = (tests / "isolated-x86.py").read_text()
assert runner.count("range(4)") == 1 and "hubid={i % 2}" in runner
guest = (tests / "guest-check.sh").read_text()
assert "network/network:network/interfaces" in guest
guest = guest.replace("network/network:network/interfaces",
                      "network/network:network/interfaces network/novax-devices:novax_devices/index")
guest += "\n" + (tests / "novax-devices-guest.sh").read_text()
with tempfile.TemporaryDirectory() as work:
    location = Path(work)
    (location / "guest-check.sh").write_text(guest)
    entry = location / "isolated-x86.py"
    entry.write_text(runner.replace("range(4)", "range(7)").replace(
        "hubid={i % 2}", "hubid={i % 2 if i < 4 else 0}"))
    subprocess.run([sys.executable, str(entry), *sys.argv[1:]], check=True)
