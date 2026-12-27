#!/usr/bin/env python3
"""Boot a disposable x86 disk copy. Use only a build made by this project."""
import argparse
import os
import re
import secrets
import select
import shutil
import subprocess
import tarfile
import tempfile
import time
from pathlib import Path

from wan_capture import verify_wan

tests = Path(__file__).resolve().parent
parser = argparse.ArgumentParser()
parser.add_argument("qcow2", type=Path)
parser.add_argument("fixture", type=Path)
parser.add_argument("revision")
parser.add_argument("--ovmf", type=Path, default=Path("/usr/share/edk2/ovmf"))
parser.add_argument("--accel", choices=("kvm", "tcg"), default="kvm",
                    help="Use tcg for an x86 guest on a host without x86 KVM")
parser.add_argument("--scenario", choices=("full", "fresh", "doh", "hot", "proxy"), default="full",
                    help="Failures before the same successful import and reboot checks")
parser.add_argument("--power-cycle", action="store_true",
                    help="Shut down cleanly and boot a second process on the same disk and EFI variables")
profiles = {
    "base": None,
    "devices": "novax-devices-guest.sh",
    "wan-proxy": "wan-proxy-guest.sh",
    "wan-resume": "wan-resume-guest.sh",
    "wan-pppoe": "wan-pppoe-guest.sh",
    "bench-lan": "bench-lan-guest.sh",
    "bench-flow": "bench-flow-guest.sh",
}
parser.add_argument("--profile", choices=profiles, default="base")
parser.add_argument("--pppoe-server", type=Path, help="OpenWrt x86_64 rp-pppoe-server binary for the ISP namespace")
args = parser.parse_args()
if (args.profile == "wan-pppoe") != bool(args.pppoe_server):
    parser.error("Use --profile wan-pppoe and --pppoe-server together")
one_boot = args.profile not in ("base", "devices")
if one_boot and args.scenario != "fresh":
    parser.error("WAN and benchmark profiles require --scenario fresh")
assert re.fullmatch("[0-9a-f]{40}", args.revision)


def find_ovmf(directory):
    # Ubuntu 24.04 ships a matching 4 MiB split image pair.
    for suffix in ("", "_4M"):
        code = directory / f"OVMF_CODE{suffix}.fd"
        template = directory / f"OVMF_VARS{suffix}.fd"
        if code.is_file() and template.is_file():
            return code.resolve(), template
    parser.error("Provide a matching OVMF_CODE and OVMF_VARS pair using --ovmf")


def check_guest(proc, stages):
    multiplier = 5 if args.accel == "tcg" else 1
    buf = b""

    def send(data):
        proc.stdin.write(data.encode() + b"\r")
        proc.stdin.flush()

    def until(pattern, timeout=100):
        nonlocal buf, last
        deadline = time.monotonic() + timeout * multiplier
        while time.monotonic() < deadline:
            match = re.search(pattern, buf)
            if match:
                buf = buf[match.end():]
                return match
            if select.select([proc.stdout], [], [], 1)[0]:
                data = os.read(proc.stdout.fileno(), 16384)
                if not data:
                    raise RuntimeError("guest console closed")
                # Only classify known boot events, never export the raw console.
                for needle, event in [(b"Restarting system", "kernel-restart"),
                                      (b"BdsDxe", "firmware-boot-select"),
                                      (b"UEFI Interactive Shell", "firmware-shell"),
                                      (b"GRUB", "grub"),
                                      (b"EFI v", "efi-version"),
                                      (b"Kernel command line:", "linux-cmdline"),
                                      (b"Power down", "powerdown"),
                                      (b"Linux version", "kernel"),
                                      (b"procd: - init -", "init"),
                                      (b"Kernel panic", "kernel-panic")]:
                    if needle in buf[1 - len(needle):] + data:
                        print(f"EVENT {stage}/{event}", flush=True)
                        if last.startswith("boot-"):
                            last = "boot-" + event
                buf = (buf + data)[-262144:]
        raise RuntimeError(f"guest console timed out at {stage}/{last}")

    for stage in stages:
        last = "boot-console"
        until(b"press Enter to activate this console", 180 if args.accel == "tcg" else 100)
        last = "boot-shell"
        send("")
        until(b"root@[^\\r\\n]+[#] ")
        send("stty -echo; PS1=''; printf 'SHELL_%s\\n' READY")
        until(b"SHELL_READY")
        send("tar xf /dev/vdb -C / && sh /tmp/guest-check.sh " + stage +
             " >/tmp/testlog 2>&1; echo LAB_DONE=$?")
        last = "fixture"
        while True:
            result = until(rb"LAB_(STEP|PASS|DONE)[ =]([a-z0-9-]+)[\r\n]", 150)
            kind, name = (x.decode() for x in result.groups())
            if kind == "DONE":
                if name != "0":
                    raise RuntimeError(f"guest check failed at {stage}/{last}")
                break
            if kind == "STEP":
                last = name
                print(f"STEP {stage}/{name}", flush=True)
            else:
                print(f"PASS {stage}/{name}", flush=True)
        send("sync; " + ("reboot" if stage == "first" and not (one_boot or args.power_cycle) else "poweroff"))
    assert proc.wait(timeout=45 * multiplier) == 0


with tempfile.TemporaryDirectory(prefix="xwrt-qemu-", dir=".") as scratch:
    lab = Path(scratch)
    data = lab / "tmp"
    data.mkdir(mode=0o700)
    shutil.copyfile(args.qcow2, lab / "router.qcow2")
    code, template = find_ovmf(args.ovmf)
    shutil.copyfile(template, lab / "vars.fd")
    shutil.copyfile(tests / "guest-check.sh", data / "guest-check.sh")
    if profiles[args.profile]:
        shutil.copyfile(tests / profiles[args.profile], data / "profile.sh")
    if args.pppoe_server:
        shutil.copyfile(args.pppoe_server, data / "pppoe-server")
        (data / "pppoe-server").chmod(0o700)
    (data / "profile").write_text(args.profile)
    shutil.copy(args.fixture, data / "mock-isp")
    (data / "novax-lab").write_text(secrets.token_hex(18))
    (data / "revision").write_text(args.revision)
    (data / "scenario").write_text(args.scenario)
    (data / "dhcp.sh").write_text("""#!/bin/sh
if [ "$1" = bound ] || [ "$1" = renew ]; then
    ip addr replace "$ip/24" dev "$interface"
    ip route replace default via "$router"
fi
exit 0
""")
    (data / "dhcp.sh").chmod(0o700)
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                    "-subj", "/CN=fixture.example.org", "-keyout", "key.pem", "-out", "test.crt",
                    "-addext", ("subjectAltName=DNS:connect.rom.miui.com,DNS:fixture.example.org,"
                                "DNS:cp.cloudflare.com,DNS:*.audit.example.org,"
                                "DNS:dns.alidns.com,IP:223.5.5.5,IP:1.12.12.12,IP:1.1.1.1,IP:8.8.8.8")],
                   cwd=data, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    with tarfile.open(lab / "data.tar", "w", format=tarfile.GNU_FORMAT) as tar:
        tar.add(data, arcname="tmp")
    accel, cpu = ("tcg,thread=multi,tb-size=256", "max") if args.accel == "tcg" else ("kvm", "host")
    cmd = ["qemu-system-x86_64", "-machine", "q35", "-accel", accel, "-cpu", cpu, "-smp", "2",
           "-m", "512", "-display", "none", "-monitor", "none", "-serial", "stdio", "-boot", "strict=on",
           "-drive", f"if=pflash,unit=0,readonly=on,format=raw,file={code}",
           "-drive", "if=pflash,unit=1,format=raw,file=vars.fd",
           "-drive", "if=none,id=os,format=qcow2,file=router.qcow2",
           "-device", "virtio-blk-pci,drive=os,bootindex=1",
           "-drive", "if=virtio,format=raw,readonly=on,file=data.tar"]
    # Pair LAN with client and WAN with ISP. No other NIC or network backend.
    for i in range(7 if args.profile == "devices" else 4):
        cmd.extend(["-netdev", f"hubport,id=n{i},hubid={i % 2 if i < 4 else 0}", "-device",
                    f"virtio-net-pci,romfile=,netdev=n{i},mac=02:00:00:00:20:0{i}"])
    # Independent of guest firewall state, from EFI until power-off.
    cmd.extend(["-object", "filter-dump,id=wan,netdev=n1,file=wan.pcap,maxlen=128"])
    boots = (("first",), ("reboot",)) if args.power_cycle else (("first", "reboot"),)
    if one_boot:
        boots = (("first",),)
    for stages in boots:
        capture = lab / "wan.pcap"
        capture.unlink(missing_ok=True)
        with subprocess.Popen(cmd, cwd=lab, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as vm:
            try:
                check_guest(vm, stages)
            finally:
                if vm.poll() is None:
                    vm.terminate()
                    try:
                        vm.wait(timeout=10)
                    except subprocess.TimeoutExpired:
                        vm.kill()
                        vm.wait()
        verify_wan(capture, pppoe=args.profile == "wan-pppoe")
