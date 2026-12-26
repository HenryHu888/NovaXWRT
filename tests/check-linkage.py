#!/usr/bin/env python3
"""Check the target's musl dependency graph without executing target binaries."""

import os
import struct
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve(strict=True)
machine = {"mt3600be": 183, "x86_64": 62}[sys.argv[2]]  # EM_AARCH64, EM_X86_64
os.chdir(root)
os.environ["LC_ALL"] = "C"


def resolve(name):
    for folder in ("lib", "usr/local/lib", "usr/lib"):
        path = Path(folder) / name
        if path.is_file():
            return path.resolve().relative_to(root)
    raise SystemExit(f"Missing target library {name}")


libraries, imports, exports, programs = {}, {}, {}, set()
for folder, dirs, files in os.walk("."):
    if folder in ("./lib/firmware", "./lib/modules"):
        dirs.clear()
        continue
    for name in files:
        path = Path(folder) / name
        if path.is_symlink() or not path.is_file():
            continue
        with path.open("rb") as stream:
            header = stream.read(20)
        if header[:4] != b"\x7fELF":
            continue
        if header[4:6] != b"\x02\x01" or struct.unpack_from("<H", header, 18)[0] != machine:
            raise SystemExit(f"Wrong target architecture in {path}")

        libraries[path], imports[path], exports[path] = set(), set(), set()
        # OpenWrt strips section headers. Use the dynamic table instead.
        data = subprocess.check_output(["readelf", "-WlDsd", path], text=True, errors="replace")
        for line in data.splitlines():
            if "(NEEDED)" in line:
                libraries[path].add(resolve(line.rsplit("[", 1)[1].rstrip("]")))
            elif "Requesting program interpreter:" in line:
                loader = Path(line.split(": ")[1].strip("]/"))
                libraries[path].add(loader.resolve(strict=True).relative_to(root))
                programs.add(path)
            fields = line.split()
            if len(fields) < 8 or not fields[0].endswith(":") or fields[4] not in ("GLOBAL", "WEAK", "UNIQUE"):
                continue
            symbol = fields[7].split("@")[0]
            if fields[6] != "UND" and fields[5] in ("DEFAULT", "PROTECTED"):
                exports[path].add(symbol)
            elif fields[6] == "UND" and fields[4] != "WEAK":
                imports[path].add(symbol)


def verify(label, pending):
    seen, required, provided = set(), set(), set()
    while pending:
        path = pending.pop()
        seen.add(path)
        pending.update(libraries[path] - seen)
        required.update(imports[path])
        provided.update(exports[path])
    if required - provided:
        raise SystemExit(f"{label} cannot resolve {', '.join(sorted(required - provided))}")


if not programs:
    raise SystemExit("No dynamic programs found")
for program in sorted(programs):
    if not imports[program]:
        raise SystemExit(f"Missing dynamic symbols for {program}")
    verify(program, {program})

# Plugins may import symbols from the process that loads them.
hosts = {"lua": "usr/bin/lua", "ucode": "usr/bin/ucode", "rpcd": "sbin/rpcd", "pppd": "usr/sbin/pppd"}
for plugin, host in hosts.items():
    for path in libraries:
        if Path("usr/lib", plugin) in path.parents:
            verify(path, {path, Path(host).resolve(strict=True).relative_to(root)})
verify("rootfs", set(libraries))
print(f"PASS {len(libraries)} target ELF files, {len(programs)} dynamic programs and plugin dependencies")
