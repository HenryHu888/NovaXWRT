#!/usr/bin/env python3
"""Exercise the signing step's release arguments offline, without any signing key."""
import os
import runpy
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]
version = runpy.run_path(str(root / "scripts/release-ota.py"))["version"]
workflow = (root / ".github/workflows/firmware.yml").read_text()
step = workflow.split("unset XWRT_OTA_KEY\n", 1)[1].split("\n\n", 1)[0]
# Record the actual argv passed to release-ota.py instead of invoking the signer.
capture = 'python3() { printf "%s\\n" "$@"; }\nkey=unused\nRUNNER_TEMP=unused\n'
installed = ["v2026.12.29-r1", "v2026.12.29-r2", "v2026.12.29-r3", "v2026.12.30-r4", "v2026.12.30-r5", "v2026.12.30-r6", "v2026.12.30-r7", "v2026.12.30-r8"]
for target, expected in [
    ("v2026.12.29-r4", installed[1:3]),
    ("v2026.12.30-r4", installed[1:3]),
    ("v2026.12.30-r5", installed[1:4]),
    ("v2026.12.31-r5", installed[1:]),
    ("v2026.12.30-r6", installed[1:5]),
    ("v2026.12.31-r6", installed[1:]),
    ("v2026.12.30-r7", installed[1:6]),
    ("v2026.12.31-r7", installed[1:]),
    ("v2026.12.30-r8", installed[1:7]),
    ("v2026.12.31-r8", installed[1:]),
    ("v2026.12.30-r9", installed[1:]),
    ("v2026.12.31-r9", installed[1:]),
    ("v2026.12.30-r10", []),
    ("v2026.12.30-r19", []),
    ("v2026.12.30-r18", []),
    ("v2026.12.30-r17", []),
    ("v2026.12.30-r16", []),
    ("v2026.12.30-r15", []),
    ("v2026.12.30-r14", []),
]:
    argv = subprocess.check_output(
        ["bash", "-eu", "-c", capture + step], text=True,
        env={"PATH": os.environ["PATH"], "XWRT_RELEASE_TAG": target},
    ).splitlines()
    assert argv[:2] == ["-I", "scripts/release-ota.py"]
    options = argv[2:argv.index("--usign")]
    assert options == (["--keep-from", expected[0]] if expected else []), (target, options)
    # Released clients use an inclusive keep_from and an exclusive destination.
    eligible = [tag for tag in installed if options and version(options[1]) <= version(tag) < version(target)]
    assert eligible == expected, (target, eligible)
    print(f"PASS {target} keep from {eligible}")
