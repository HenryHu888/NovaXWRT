#!/usr/bin/env python3
"""Sign a GitHub Release index from XWRT build outputs. Never uploads anything."""
import argparse
import datetime
import hashlib
import json
import re
import subprocess
import tempfile
from pathlib import Path

TARGETS = {
    "mediatek/filogic": ("mt3600be", "glinet_gl-mt3600be",
                         "xwrt-mediatek-filogic-glinet_gl-mt3600be-squashfs-sysupgrade.bin"),
    "x86/64": ("x86_64", "generic", "xwrt-x86-64-generic-squashfs-combined-efi.img.gz"),
}


def version(tag):
    if not re.fullmatch(r"v[0-9]{4}\.[0-9]{2}\.[0-9]{2}-r[1-9][0-9]{0,5}", tag):
        raise ValueError("Expected vYYYY.MM.DD-rN")
    return datetime.datetime.strptime(tag[1:11], "%Y.%m.%d").date(), int(tag[13:])


def build(directory):
    def read(name):
        return (directory / name).read_text(encoding="utf-8").strip()

    tag, revision = read("ota.tag"), read("revision")
    version(tag)
    if not re.fullmatch("[0-9a-f]{40}", revision):
        raise ValueError(f"Invalid revision in {directory}")
    index = json.loads(read("profiles.json"))
    platform, device, name = TARGETS[index["target"]]
    profile = index["profiles"][device]
    if platform == "mt3600be" and "glinet,gl-mt3600be" not in profile["supported_devices"]:
        raise ValueError("Missing MT3600BE board ID")
    image, = (i for i in profile["images"] if i["name"] == name and i["filesystem"] == "squashfs")
    digest = hashlib.sha256()
    with (directory / name).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        size = stream.tell()
    if not 0 < size <= 256 * 1024 * 1024 or (size, digest.hexdigest()) != (image["size"], image["sha256"]):
        raise ValueError(f"Image differs from profiles.json in {directory}")
    if f"{digest.hexdigest()}  {name}" not in read("SHA256SUMS").splitlines():
        raise ValueError(f"Image missing from SHA256SUMS in {directory}")
    return (tag, revision, read("ota.pub")), platform, dict(name=name, size=size, sha256=digest.hexdigest())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("outputs", nargs="+", type=Path, help="one output directory per platform")
    parser.add_argument("--key", required=True, type=Path, help="private usign key outside the source tree")
    parser.add_argument("--out", required=True, type=Path, help="destination for ota.json and ota.json.sig")
    parser.add_argument("--usign", default="usign", help="path to the host usign executable")
    parser.add_argument("--notes", type=Path, help="short UTF-8 release notes")
    parser.add_argument("--keep-from", help="oldest compatible tag, otherwise a clean install is required")
    args = parser.parse_args()
    identity, images = None, {}
    for directory in args.outputs:
        info, platform, image = build(directory)
        if (identity and info != identity) or platform in images:
            raise ValueError("Expected unique targets with the same tag, revision and public key")
        identity, images[platform] = info, image
    tag, revision, _ = identity
    if args.keep_from and version(args.keep_from) >= version(tag):
        raise ValueError("--keep-from must precede the release tag")
    notes = args.notes.read_text(encoding="utf-8").strip() if args.notes else ""
    if len(notes.encode("utf-8")) > 4096:
        raise ValueError("Release notes exceed 4096 bytes")
    manifest = dict(schema=1, tag=tag, revision=revision, images=images, keep_from=args.keep_from, notes=notes)
    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.out) as temp:
        metadata = Path(temp) / "ota.json"
        metadata.write_text(json.dumps(manifest, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")
        if metadata.stat().st_size > 16384:
            raise ValueError("Release metadata exceeds 16 KiB")
        sig = metadata.with_suffix(".json.sig")
        subprocess.run([args.usign, "-S", "-s", args.key, "-m", metadata, "-x", sig], check=True)
        subprocess.run([args.usign, "-V", "-p", args.outputs[0] / "ota.pub", "-m", metadata, "-x", sig], check=True)
        for path in (metadata, sig):
            path.replace(args.out / path.name)
    print(tag, revision, *images)
    print("Release assets:", "ota.json", "ota.json.sig", *(i["name"] for i in images.values()))


if __name__ == "__main__":
    main()
