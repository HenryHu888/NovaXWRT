"""Check direct-only TCP and UDP translation inside the fake.sh fixture."""

import concurrent.futures
import json
import os
import selectors
import socket
import socketserver
import struct
import sys
import threading
import time
from pathlib import Path

HOST = "2001:db8::2"
ALIAS = "198.18.1.2"
PORT = 51413
TIMEOUT = 20
DATA = bytes(range(256)) * 256


class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(TIMEOUT)
        try:
            op = self.request.recv(1)
            if op == b"F":
                self.request.sendall(b"FIN")
                self.request.shutdown(socket.SHUT_WR)
                with self.request.makefile("rb") as reader:
                    complete = all(reader.read(len(DATA)) == DATA for _ in range(64))
                    if complete and not reader.read(1):
                        Path("/run/half-closed").touch()
                return
            if op == b"B":
                time.sleep(0.08)  # force a short write while the client is sending
            while data := self.request.recv(65536):
                self.request.sendall(data)
            self.request.sendall(b"DONE")
            self.request.shutdown(socket.SHUT_WR)
        except OSError:
            pass  # some clients reset or disconnect abruptly


class TCPServer(socketserver.ThreadingTCPServer):
    address_family = socket.AF_INET6
    request_queue_size = 256
    daemon_threads = True


def serve():
    tcp = TCPServer((HOST, PORT), Echo)
    threading.Thread(target=tcp.serve_forever, daemon=True).start()
    sel = selectors.DefaultSelector()
    for port in [PORT, PORT + 1, 3478]:
        sock = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
        sock.bind((HOST, port))
        sel.register(sock, selectors.EVENT_READ)
    Path("/run/ready").touch()
    while True:
        for key, _ in sel.select():
            data, sender = key.fileobj.recvfrom(65536)
            if data == b"source":
                data = struct.pack("!H", sender[1])
            key.fileobj.sendto(data, sender)


def snapshot(pid):
    root = Path(f"/proc/{pid}")
    mem = {
        line.split(":")[0]: int(line.split()[1])
        for line in (root / "smaps_rollup").read_text().splitlines()
        if line.startswith(("Pss:", "Anonymous:", "Rss:"))
    }
    mem["fds"] = len(list((root / "fd").iterdir()))
    ticks = (root / "stat").read_text().rsplit(")", 1)[1].split()
    mem["cpu_s"] = (int(ticks[11]) + int(ticks[12])) / os.sysconf("SC_CLK_TCK")
    return mem


def connect(host=ALIAS):
    return socket.create_connection((host, PORT), timeout=TIMEOUT)


def round_trip(count):
    with connect() as sock:
        sock.sendall(b"B" if count > 32 else b"N")

        def send():
            for _ in range(count):
                sock.sendall(DATA)
            sock.shutdown(socket.SHUT_WR)

        writer = threading.Thread(target=send)
        writer.start()
        if count > 32:
            time.sleep(0.12)
        with sock.makefile("rb") as reader:
            for i in range(count):
                assert reader.read(len(DATA)) == DATA, i
            assert reader.read() == b"DONE", "half-close lost the last response"
        writer.join()


def reverse_fin():
    # A peer can finish sending while continuing to consume the upload.
    with connect() as sock:
        sock.sendall(b"F")
        assert sock.recv(3, socket.MSG_WAITALL) == b"FIN"
        assert sock.recv(1) == b""
        for _ in range(64):
            sock.sendall(DATA)
        sock.shutdown(socket.SHUT_WR)
    for _ in range(500):
        if Path("/run/half-closed").is_file():
            return
        time.sleep(0.01)
    raise AssertionError("reverse FIN truncated upload")


def reset(_):
    with connect() as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
        sock.sendall(b"Nreset")


def udp_tests():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(3)
        ports = []
        for port in [PORT, PORT + 1, PORT]:
            dest = (ALIAS, port)
            data_sizes = [b"", b"hi", DATA[:1280], b"source"]
            if not os.getenv("COMPAT_R2"):
                data_sizes.append(DATA[:30000])
            for data in data_sizes:
                sock.sendto(data, dest)
                got, peer = sock.recvfrom(65536)
                assert peer == dest, peer
                if data == b"source":
                    ports.append(got)
                else:
                    assert got == data, (len(data), len(got))
        assert len(set(ports)) == 1, "UDP mapping changed across ports"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(3)
        sock.sendto(b"timer", (ALIAS, 3478))
        assert sock.recvfrom(128) == (b"timer", (ALIAS, 3478))


def shared_replies(pid):
    # Two LAN addresses use identical port numbers. Both aliases point to
    # the same IPv6 server, but have to remain separate on the way back.
    base = snapshot(pid)["fds"]
    aliases = [ALIAS, "198.18.1.6"]
    sockets = []
    external = set()

    def exchange(sock, dest, payload):
        sock.sendto(payload, dest)
        data, peer = sock.recvfrom(65536)
        assert peer == dest and data == payload

    def check_fds(expected):
        current = snapshot(pid)["fds"]
        assert current == base + expected, (current, base, expected)

    try:
        for host in ["192.0.2.2", "192.0.2.3"]:
            for port in range(20100, 20132):
                sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                sockets.append(sock)
                sock.settimeout(3)
                sock.bind((host, port))
                for alias in aliases:
                    dest = (alias, 3478)
                    sock.sendto(b"source", dest)
                    data, peer = sock.recvfrom(128)
                    assert peer == dest and len(data) == 2
                    external.add(data)
        assert len(external) == 128
        # 128 independently bound upstream sockets, two shared reply sources.
        check_fds(128 + 2)
        for port in [PORT, PORT + 1, 3478]:
            for alias in aliases:
                for i, sock in enumerate(sockets):
                    tag = struct.pack("!HH", i, port)
                    sock.sendto(tag, (alias, port))
                for i, sock in enumerate(sockets):
                    data, peer = sock.recvfrom(128)
                    assert (data, peer) == (struct.pack("!HH", i, port), (alias, port))
            check_fds(128 + 2)

        # Retain one reference per alias as all other mappings expire.
        time.sleep(6)
        for alias in aliases:
            exchange(sockets[0], (alias, 3478), b"keep")
        time.sleep(5)
        check_fds(2 + 2)
        for alias in aliases:
            exchange(sockets[0], (alias, 3478), b"last")
        time.sleep(10.5)
        check_fds(0)
    finally:
        for sock in sockets:
            sock.close()
    print(json.dumps({"mappings": 128, "reply_sources": 2, "expired": True}))


def udp_flows(pid, count):
    # Keep each mapping idle after its reply. Batch readers must let go
    # of unused packet storage while the socket waits for more traffic.
    stats = {"flows": count, "idle": snapshot(pid)}
    sockets = []
    dest = (ALIAS, PORT)
    try:
        for i in range(count):
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            sockets.append(sock)
            sock.settimeout(5)
            sock.connect(dest)
            payload = struct.pack("!I", i)
            sock.sendall(payload)
            assert sock.recv(65536) == payload
        time.sleep(0.25)
        stats["waiting"] = snapshot(pid)
        before = time.monotonic()
        for _ in range(4):
            for sock in sockets:
                for i in range(16):
                    sock.sendall(DATA[i : i + 1200])
                received = {sock.recv(65536) for _ in range(16)}
                assert received == {DATA[i : i + 1200] for i in range(16)}
        stats["burst_s"] = time.monotonic() - before
        stats["verified"] = 64 * count
        time.sleep(0.25)
        stats["settled"] = snapshot(pid)
    finally:
        for sock in sockets:
            sock.close()
    print(json.dumps(stats), flush=True)


def run(pid):
    time.sleep(0.5)
    if os.getenv("CHECK_SHARED"):
        return shared_replies(pid)
    if count := int(os.getenv("XWRT_UDP_FLOWS", "0")):
        return udp_flows(pid, count)
    stats = {"idle": snapshot(pid)}
    for bad in ["198.18.1.3", "198.18.1.4", "198.18.1.5"]:
        try:
            with connect(bad) as sock:
                sock.sendall(b"Ndeny")
                assert sock.recv(64) == b"", bad
        except (ConnectionResetError, BrokenPipeError, ConnectionRefusedError):
            pass
    udp_tests()
    round_trip(192)
    sockets = [connect() for _ in range(96)]
    for sock in sockets:
        sock.sendall(b"Nok")
        assert sock.recv(2, socket.MSG_WAITALL) == b"ok"
    stats["connected"] = snapshot(pid)
    for sock in sockets:
        sock.close()
    start = time.monotonic()
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        list(pool.map(round_trip, [32] * 64))
    stats["128MiB_echo_s"] = time.monotonic() - start
    time.sleep(0.3)
    stats["settled"] = snapshot(pid)
    if not os.getenv("COMPAT_R2"):
        reverse_fin()
        with concurrent.futures.ThreadPoolExecutor(8) as pool:
            list(pool.map(reset, range(96)))
        round_trip(2)
    if os.getenv("CHECK_EXPIRY"):
        time.sleep(10.2)
        stats["expired"] = snapshot(pid)
        assert stats["expired"]["fds"] == stats["idle"]["fds"] + 2, stats
    print(json.dumps(stats), flush=True)


if __name__ == "__main__":
    if sys.argv[1] == "server":
        serve()
    else:
        run(int(sys.argv[1]))
