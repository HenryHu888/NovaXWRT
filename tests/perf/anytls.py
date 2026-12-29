#!/usr/bin/env python3
"""Exercise a local sing-box client through a second, fixed TLS server.
Only loopback is used. Generate a fresh certificate and synthetic credentials.
Usage: python3 tests/perf/anytls.py --server ... --client ... --connections 128
"""

import argparse
import asyncio
import json
import os
import secrets
import socket
import statistics
import subprocess
import tempfile
import time
import urllib.request
from pathlib import Path


def port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def sample(pid):
    result = {}
    for row in Path(f"/proc/{pid}/status").read_text().splitlines():
        k, _, val = row.partition(":")
        if k in ("RssAnon", "RssFile", "VmRSS", "VmHWM", "VmSwap"):
            result[k] = int(val.split()[0])
    stat = Path(f"/proc/{pid}/stat").read_text().split()
    result["cpu_ms"] = (int(stat[13]) + int(stat[14])) * 1000 / os.sysconf("SC_CLK_TCK")
    return result


async def listen_ready(proc, listen):
    for _ in range(300):
        if proc.poll() is not None:
            raise RuntimeError("sing-box failed to start")
        address = f"0100007F:{listen:04X}"
        rows = Path(f"/proc/{proc.pid}/net/tcp").read_text().splitlines()[1:]
        if any(row.split()[1] == address and row.split()[3] == "0A" for row in rows):
            return
        await asyncio.sleep(0.02)
    raise TimeoutError(listen)


async def echo(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except ConnectionError:
        pass
    finally:
        writer.close()


async def open_flow(socks, target):
    reader, writer = await asyncio.open_connection("127.0.0.1", socks)
    writer.write(b"\x05\x01\x00")
    assert await reader.readexactly(2) == b"\x05\x00"
    writer.write(b"\x05\x01\x00\x01\x7f\x00\x00\x01" + target.to_bytes(2, "big"))
    head = await reader.readexactly(4)
    assert head[:3] == b"\x05\x00\x00", head
    await reader.readexactly({1: 4, 4: 16}[head[3]] + 2)
    v = secrets.token_bytes(64)
    writer.write(v)
    assert await reader.readexactly(len(v)) == v
    return reader, writer


async def udp_round_trip(socks):
    """Use the same stream for UDP-over-TCP with mixed datagram sizes."""

    class DatagramEcho(asyncio.DatagramProtocol):
        def connection_made(self, transport):
            self.transport = transport

        def datagram_received(self, data, addr):
            self.transport.sendto(data, addr)

    loop = asyncio.get_running_loop()
    echo, _ = await loop.create_datagram_endpoint(
        DatagramEcho, local_addr=("127.0.0.1", 0)
    )
    target = echo.get_extra_info("sockname")[1]
    reader, writer = await asyncio.open_connection("127.0.0.1", socks)
    try:
        writer.write(b"\x05\x01\x00")
        assert await reader.readexactly(2) == b"\x05\x00"
        writer.write(b"\x05\x03\x00\x01" + bytes(6))
        head = await reader.readexactly(4)
        assert head == b"\x05\x00\x00\x01", head
        host = socket.inet_ntoa(await reader.readexactly(4))
        assert host in ("127.0.0.1", "0.0.0.0")
        relay = ("127.0.0.1", int.from_bytes(await reader.readexactly(2), "big"))
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.setblocking(False)
            for length in (1, 256, 1250, 4096, 8192, 32):
                data = secrets.token_bytes(length)
                packet = b"\0\0\0\x01\x7f\0\0\x01" + target.to_bytes(2, "big") + data
                await loop.sock_sendto(s, packet, relay)
                got, src = await asyncio.wait_for(loop.sock_recvfrom(s, 65535), 5)
                if got != packet or src != relay:
                    raise ValueError((length, len(got), src, relay))
    finally:
        writer.close()
        await writer.wait_closed()
        echo.close()


async def transfer(flow, blocks, size):
    r, w = flow
    data = secrets.token_bytes(size)
    for _ in range(blocks):
        w.write(data)
        await w.drain()
        if await r.readexactly(size) != data:
            raise RuntimeError("incorrect payload")


async def run(args, work, children):
    ports = set()
    while len(ports) < 4:
        ports.add(port())
    target, server, socks, debug = sorted(ports)
    key, cert = work / "key.pem", work / "cert.pem"
    await asyncio.to_thread(
        subprocess.run,
        [
            "openssl",
            "req",
            "-x509",
            "-newkey",
            "rsa:2048",
            "-nodes",
            "-days",
            "1",
            "-subj",
            "/CN=fixture.invalid",
            "-addext",
            "subjectAltName=DNS:fixture.invalid",
            "-keyout",
            str(key),
            "-out",
            str(cert),
        ],
        check=True,
        stderr=subprocess.DEVNULL,
    )
    secret = secrets.token_hex(20)

    def start(name, exe, conf):
        f = work / (name + ".json")
        f.write_text(json.dumps(dict(log={"level": "error"}, **conf)))
        env = dict(os.environ, GOMAXPROCS=str(args.cpus))
        p = subprocess.Popen(
            [exe, "run", "-c", str(f)], env=env, stdout=subprocess.DEVNULL
        )
        children.append(p)
        return p

    remote = start(
        "server",
        args.server,
        {
            "inbounds": [
                {
                    "type": "anytls",
                    "listen": "127.0.0.1",
                    "listen_port": server,
                    "users": [{"name": "loop", "password": secret}],
                    "tls": {
                        "enabled": True,
                        "certificate_path": str(cert),
                        "key_path": str(key),
                    },
                }
            ],
            "outbounds": [{"type": "direct"}],
        },
    )
    await listen_ready(remote, server)

    conf = {
        "inbounds": [{"type": "socks", "listen": "127.0.0.1", "listen_port": socks}],
        "outbounds": [
            {
                "type": "anytls",
                "server": "127.0.0.1",
                "server_port": server,
                "password": secret,
                "tls": {
                    "enabled": True,
                    "server_name": "fixture.invalid",
                    "certificate_path": str(cert),
                },
            }
        ],
    }
    if args.profile:
        conf["experimental"] = {"debug": {"listen": f"127.0.0.1:{debug}"}}
    proc = start("client", args.client, conf)
    await listen_ready(proc, socks)
    await asyncio.sleep(0.3)
    result = {
        "binary": Path(args.client).name,
        "count": args.connections,
        "idle": sample(proc.pid),
    }
    listener = await asyncio.start_server(echo, "127.0.0.1", target, backlog=512)
    async with listener:
        flows = []
        start = time.monotonic()
        for i in range(0, args.connections, 16):
            flows.extend(
                await asyncio.gather(
                    *(
                        open_flow(socks, target)
                        for _ in range(min(16, args.connections - i))
                    )
                )
            )
        result["connect_ms"] = round(1000 * (time.monotonic() - start), 3)
        await asyncio.sleep(0.5)
        result["connected"] = sample(proc.pid)
        if args.profile:
            req = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            for kind in ("heap", "allocs"):
                with req.open(
                    f"http://127.0.0.1:{debug}/debug/pprof/{kind}?gc=1", timeout=10
                ) as res:
                    Path(f"{args.profile}-{kind}.pb").write_bytes(res.read())
            with req.open(f"http://127.0.0.1:{debug}/debug/memory", timeout=10) as res:
                result["instrumented"] = json.load(res)
        samples = []
        for _ in range(args.rounds):
            before = time.monotonic()
            await asyncio.gather(*(transfer(f, 1, 256) for f in flows))
            samples.append((time.monotonic() - before) * 1000)
        result["round_ms"] = round(statistics.median(samples), 3)
        result["small"] = sample(proc.pid)
        active = flows[: min(8, len(flows))]
        t = time.monotonic()
        await asyncio.gather(*(transfer(f, args.mib * 16, 65536) for f in active))
        dt = time.monotonic() - t
        result["echo_MiBs"] = round(len(active) * args.mib / dt, 2)
        result["bulk"] = sample(proc.pid)
        for f in flows:
            f[1].close()
        await asyncio.gather(*(w.wait_closed() for _, w in flows))
        await asyncio.sleep(0.8)
        result["after"] = sample(proc.pid)
        await udp_round_trip(socks)
        result["udp_verified"] = True
        result["bytes_checked"] = len(active) * args.mib * 1048576 + len(flows) * (
            64 + args.rounds * 256
        )
        print(json.dumps(result), flush=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--client", required=True)
    p.add_argument("--server", required=True)
    p.add_argument("--connections", type=int, default=128)
    p.add_argument("--cpus", type=int, default=4)
    p.add_argument(
        "--profile", help="separate instrumented run only, changes GC timing"
    )
    p.add_argument("--mib", type=int, default=8)
    p.add_argument("--rounds", type=int, default=25)
    args = p.parse_args()
    if min(args.connections, args.cpus, args.rounds, args.mib) < 1:
        p.error("positive numbers required")
    with tempfile.TemporaryDirectory() as tmp:
        children = []
        try:

            async def test():
                await asyncio.wait_for(run(args, Path(tmp), children), 120)

            asyncio.run(test())
        finally:
            for proc in reversed(children):
                proc.terminate()
                try:
                    proc.wait(8)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


if __name__ == "__main__":
    main()
