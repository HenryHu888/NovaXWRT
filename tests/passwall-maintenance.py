#!/usr/bin/env python3
"""Exercise the MT sysupgrade userspace in a disposable ARM64 Linux namespace."""
import argparse
import hashlib
import http.server
import ipaddress
import os
import platform
import shutil
import ssl
import subprocess as sp
import sys
import tarfile
import tempfile
import threading
import time
from pathlib import Path

tests = Path(__file__).resolve().parent


def field(number, data):
    assert len(data) < 128
    return bytes([8 * number + 2, len(data)]) + data


def tagged(kind, second):
    if kind == "geoip":
        value = field(1, ipaddress.ip_address("198.51.100.78" if second else "198.51.100.77").packed) + b"\x10\x20"
    else:
        value = b"\x08\x03" + field(2, b"two.lab.test" if second else b"one.lab.test")
    return field(1, field(1, b"LAB") + field(2, value))


def run(*cmd):
    sp.run(cmd, check=True)


def inside(root):
    # No interface inherited from the host, no default route and no device access.
    assert os.getuid() == 0 and not sp.check_output(["ip", "route"])
    assert len(sp.check_output(["ip", "-o", "link"]).splitlines()) == 1
    run("ip", "link", "set", "lo", "up")
    for addr in ["198.51.100.77", "198.51.100.78", "1.0.1.1"]:
        run("ip", "addr", "add", addr + "/32", "dev", "lo")
    for sub in ("dev", "proc"):
        (root / sub).mkdir(exist_ok=True)
    run("mount", "-t", "proc", "proc", root / "proc")
    for name in ("null", "zero", "random", "urandom"):
        (root / "dev" / name).touch()
        run("mount", "--bind", "/dev/" + name, root / "dev" / name)
    tmp = root / "tmp"
    data = {}
    for kind in ("geoip", "geosite"):
        data[kind] = (root / "usr/share/v2ray" / (kind + ".dat")).read_bytes()
    for name in ("chnroute", "chnroute6", "chnlist", "gfwlist"):
        data[name] = (root / "usr/share/passwall/rules" / name).read_bytes()
    # Exercise an update where only some suffixes are present in the download.
    data["chnlist"] = b"\n".join(line for line in data["chnlist"].splitlines() if b"." in line)
    data["chnlist"] += b"\ncn\r\ncn\ntop\ntop.\n.wang\n..wang\nwang\nxn--55qx5d\nxn--io0a7i\ncom\ninvalid\nspecific.audit.top\n"
    updates = {"chnroute": b"198.51.100.0/24", "chnroute6": b"2001:db8:ffff::/48",
               "chnlist": b"direct.lab.test", "gfwlist": b"proxy.lab.test"}

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path == "/probe":
                self.send_response(204)
                self.end_headers()
                return
            mode = (tmp / "mode").read_text().strip()
            key = self.path[1:].split(".")[0]
            with (tmp / "requests").open("a") as log:
                print(mode, self.path, file=log)
            if mode == "error" or (mode == "partial" and key == "other"):
                self.send_error(404)
                return
            if key == "sub":
                port = "1081" if mode in ("changed", "truncated", "partial", "queued") else "1080"
                body = f"socks://198.51.100.1:{port}#Test\n".encode()
            elif key in ("geoip", "geosite"):
                body = data[key] + tagged(key, mode in ("second", "corrupt", "digest", "partial"))
                if mode == "corrupt":
                    body = b"\xff" * len(body)
                if mode == "missing":
                    body = data[key]
                if self.path.endswith(".sha256sum"):
                    if mode == "partial":
                        self.send_error(404)
                        return
                    digest = "f" * 64 if mode == "digest" else hashlib.sha256(body).hexdigest()
                    body = (digest + "  " + key + ".dat\n").encode()
            elif key == "other":
                body = b"extra.lab.test\n"
            else:
                body = data[key] + b"\n" + updates[key] + b"\n"
                if mode == "small":
                    body = updates[key] + b"\n"
            if mode == "html":
                body = b"<html>not a rule: error.lab.test</html>\n"
            if mode == "queued":
                time.sleep(2)
            self.send_response(206 if mode == "partial" and key == "sub" else 200)
            self.send_header("Content-Length", str(len(body) + int(mode == "truncated")))
            self.end_headers()
            self.wfile.write(body)

    cert = tmp / "fixture.crt"
    sp.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
            "-subj", "/CN=lab.test", "-addext", "subjectAltName=IP:127.0.0.1",
            "-keyout", "key.pem", "-out", cert], stderr=sp.DEVNULL, check=True)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, "key.pem")
    https = http.server.ThreadingHTTPServer(("127.0.0.1", 18443), Handler)
    https.socket = tls.wrap_socket(https.socket, server_side=True)
    for server in (https, http.server.ThreadingHTTPServer(("", 18080), Handler)):
        threading.Thread(target=server.serve_forever, daemon=True).start()
    (tmp / "isolated-maintenance").touch()
    run("chroot", root, "/bin/sh", "/tmp/maintenance.sh")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument("revision")
    args = parser.parse_args()
    assert platform.machine() == "aarch64" and os.getuid() != 0
    with tempfile.TemporaryDirectory() as work:
        root = Path(work) / "root"
        with tarfile.open(args.image) as tar:
            part, = (e for e in tar if e.name.endswith("/root") and e.isfile())
            with (root.parent / "fs").open("wb") as file:
                shutil.copyfileobj(tar.extractfile(part), file)
        sp.run(["unsquashfs", "-excludes", "-processors", "2", "-no-progress", "-no-xattrs",
                "-d", root, root.parent / "fs", "dev"], stdout=sp.DEVNULL, check=True)
        assert (root / "etc/xwrt_version").read_text().strip() == args.revision
        shutil.copy(tests / "passwall-maintenance.sh", root / "tmp/maintenance.sh")
        shutil.copy(__file__, root.parent / "fixture.py")
        sp.run(["unshare", "-Urnmpf", "--mount-proc", "--propagation", "private",
                sys.executable, "-c", "from fixture import inside, Path; inside(Path('root'))"],
               cwd=work, check=True)
