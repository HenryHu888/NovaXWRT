#!/usr/bin/env python3
"""Exercise the capture verdict with synthetic Ethernet records only."""
from contextlib import redirect_stdout
from io import StringIO
from ipaddress import ip_address
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory

from wan_capture import verify_wan


def frame(address, transport, port, ppp_bytes):
    ip = ip_address(address)
    ethernet = bytes.fromhex('020000002003020000002001')
    if ip.version == 4:
        payload = b'\x45' + bytes(8) + bytes([transport]) + bytes(6) + ip.packed
        ethertype, ppp = 0x0800, 0x21
    else:
        # Include a destination options header before the transport.
        payload = b'\x60' + bytes(5) + bytes([60]) + bytes(17) + ip.packed + bytes([transport]) + bytes(7)
        ethertype, ppp = 0x86dd, 0x57
    payload += pack('!HH', 20000, port) + bytes(16)
    if ppp_bytes:
        payload = ppp.to_bytes(ppp_bytes, 'big') + payload
        return ethernet + pack('!HBBHH', 0x8864, 0x11, 0, 1, len(payload)) + payload
    return ethernet + pack('!H', ethertype) + payload


def check(path, endian, packets, *, pppoe=False, reject=None):
    records = (pack(endian + '4I', 0, 0, len(p), len(p)) + p for p in packets)
    path.write_bytes(pack(endian + 'IHHIIII', 0xa1b2c3d4, 2, 4, 0, 0, 128, 1) + b''.join(records))
    try:
        with redirect_stdout(StringIO()):
            verify_wan(path, pppoe=pppoe)
    except RuntimeError as error:
        if reject and reject in str(error):
            return
        raise
    if reject:
        raise AssertionError(f'Missed {reject}')


with TemporaryDirectory() as tmp:
    path = Path(tmp) / 'fixture.pcap'
    for endian in '<>':
        for size in (0, 1, 2):
            good = [frame('223.5.5.5', 6, 443, size), frame('2001:db8::1', 17, 547, size)]
            check(path, endian, good, pppoe=bool(size))
            if not size:
                check(path, endian, good, pppoe=True, reject='Incomplete PPPoE')
            for proto in (6, 17):
                for target in ('192.0.2.1', '2001:db8::2'):
                    for port in (53, 853):
                        check(path, endian, good + [frame(target, proto, port, size)], reject='port-53-or-853=1')
                for target in ('1.1.1.1', '8.8.8.8'):
                    check(path, endian, good + [frame(target, proto, 443, size)], reject='proxy-bypass=1')

print('PASS WAN capture verdicts for Ethernet and PPPoE, IPv4 and IPv6, TCP and UDP')
