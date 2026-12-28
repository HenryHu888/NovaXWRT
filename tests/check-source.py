#!/usr/bin/env python3
"""Fast, offline checks. No cross compiler or installed OpenWrt required."""

import ast
import base64
import json
import re
import struct
import subprocess
from pathlib import Path
from xml.etree import ElementTree

root = Path(__file__).resolve().parents[1]
sources = (
    "configs",
    "scripts",
    "packages",
    "files-common",
    "files-mt3600be",
    "files-x86_64",
    "luci",
    "tests",
    "patches",
)
js = []
patched = {}
count = 0
for folder in sources:
    for path in sorted((root / folder).rglob("*")):
        if not path.is_file() or "__pycache__" in path.parts or path.name.startswith("."):
            continue
        count += 1
        if path.suffix == ".json":
            json.loads(path.read_text())
        elif path.suffix == ".py":
            ast.parse(path.read_text(), str(path))
        elif path.suffix in (".js", ".cjs"):
            js.append(str(path))
        elif path.suffix == ".patch":
            subprocess.run(
                ["git", "apply", "--numstat", str(path)], cwd=root, check=True, stdout=subprocess.DEVNULL
            )
            targets = re.findall(r"^\+\+\+ b/(\S+)", path.read_text(), re.MULTILINE)
            assert targets, path
            for target in targets:
                key = (path.parent, target)
                assert key not in patched, f"Overlapping patches for {target}: {patched[key]} and {path}"
                patched[key] = path
        elif path.suffix == ".sh" or path.read_bytes().startswith(b"#!/bin/sh"):
            first = path.read_text().splitlines()[0]
            subprocess.run(["bash" if "bash" in first else "sh", "-n", str(path)], check=True)
        if any(part in ("uci-defaults", "init.d", "sbin", "rc.button") for part in path.parts):
            assert path.stat().st_mode & 0o111, path

subprocess.run(
    [
        "node",
        "-e",
        """
const fs = require('node:fs');
for (const path of process.argv.slice(1)) {
    try { new Function(fs.readFileSync(path, 'utf8').replace(/^#!.*/, '')); }
    catch (e) { throw new Error(path + ': ' + e.message); }
}
""",
        *js,
    ],
    check=True,
)

for target in ("mt3600be", "x86_64"):
    text = (root / "configs" / f"{target}.config").read_text()
    keys = re.findall(r"^(?:# )?(CONFIG_[A-Za-z0-9_.+-]+)(?:=| is not set)", text, re.MULTILINE)
    assert len(keys) == len(set(keys)), f"Duplicate configuration for {target}"
    assert 'CONFIG_VERSION_DIST="XWRT"' in text
    assert 'CONFIG_VERSION_HOME_URL="https://github.com/HenryHu888/XWRT"' in text
    assert "CONFIG_PACKAGE_luci-ssl-openssl=y" in text
    assert "CONFIG_PACKAGE_luci-app-xwrt-ota=y" in text
    assert "CONFIG_PACKAGE_luci-i18n-xwrt-ota-zh-cn=y" in text
    assert "# CONFIG_PACKAGE_luci-ssl is not set" in text
    for build_only in ("vantage", "video"):
        assert f"# CONFIG_FEED_{build_only} is not set" in text
    assert not re.search(r"^CONFIG_PACKAGE_.*fullcone.*=y", text, re.MULTILINE)
    board = "mediatek_filogic_DEVICE_glinet_gl-mt3600be" if target == "mt3600be" else "x86_64_DEVICE_generic"
    assert f"CONFIG_TARGET_{board}=y" in text

ota = root / "packages/luci-app-xwrt-ota"
share = ota / "root/usr/share"
comment, encoded = (share / "xwrt-ota/release.pub").read_text().splitlines()
key = base64.b64decode(encoded, validate=True)
assert comment.startswith("untrusted comment: ") and len(key) == 42 and key[:2] == b"Ed"
assert not list(ota.rglob("*.sec")), "Never ship OTA private keys"
assert "+jq" not in (ota / "Makefile").read_text()
assert (share / "xwrt-ota/worker.uc").is_file()
acl = json.loads((share / "rpcd/acl.d/luci-app-xwrt-ota.json").read_text())["luci-app-xwrt-ota"]
assert acl["read"]["ubus"] == {"luci.xwrt_ota": ["status"]}
assert set(acl["write"]["ubus"]["luci.xwrt_ota"]) == {"check", "download", "discard", "install"}

names = set()
for line in (root / "scripts/sources.lock").read_text().splitlines():
    name, url, rev = line.split()
    assert name not in names and re.fullmatch(r"[a-z][a-z0-9-]*", name)
    assert url.startswith("https://") and re.fullmatch("[0-9a-f]{40}", rev)
    names.add(name)
assert {"base", "luci", "vantage", "passwall", "passwall-packages", "mosdns"} <= names
brand = root / "luci/brand"
assert ElementTree.parse(brand / "logo.svg").getroot().tag.endswith("}svg")
for name, size in (("apple-touch-icon", 180), ("icon-192", 192), ("icon-512", 512), ("icon-maskable-512", 512)):
    png = (brand / f"{name}.png").read_bytes()
    assert png.startswith(b"\x89PNG\r\n\x1a\n") and struct.unpack(">II", png[16:24]) == (size, size), name
print(
    f"PASS {count} source files, {len(names)} pinned revisions, {len(patched)} patch targets, two boards and XWRT icons"
)
