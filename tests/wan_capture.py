"""Check only the synthetic WAN high-level counters. Never print packet contents."""
from collections import Counter
from struct import unpack_from


def transport(frame):
    protocol = unpack_from('!H', frame, 12)[0]
    if protocol == 0x8864:
        if len(frame) < 21 or frame[14:16] != b'\x11\x00':
            raise ValueError('Invalid PPPoE session header')
        # The PPP protocol field can be compressed to one octet.
        size = 1 if frame[20] & 1 else 2
        if len(frame) < 20 + size:
            raise ValueError('Incomplete PPP protocol field')
        ppp = int.from_bytes(frame[20:20 + size], 'big')
        protocol = {0x21: 0x0800, 0x57: 0x86dd}.get(ppp)
        frame = frame[:14] + frame[20 + size:]
    if protocol == 0x0800:
        if unpack_from('!H', frame, 20)[0] & 0x1fff:
            return
        offset = 14 + (frame[14] & 15) * 4
        version, next_header, dest = 4, frame[23], frame[30:34]
    elif protocol == 0x86dd:
        version, next_header, dest, offset = 6, frame[20], frame[38:54], 54
        while next_header in (0, 43, 44, 60):
            if next_header == 44:
                if unpack_from('!H', frame, offset + 2)[0] & 0xfff8:
                    return
                size = 8
            else:
                size = (frame[offset + 1] + 1) * 8
            next_header = frame[offset]
            offset += size
    else:
        return
    if next_header in (6, 17):
        return version, dest, unpack_from('!H', frame, offset + 2)[0]


def verify_wan(path, *, pppoe=False):
    counts = Counter()
    with path.open('rb') as stream:
        header = stream.read(24)
        endian = {b'\xd4\xc3\xb2\xa1': '<', b'\xa1\xb2\xc3\xd4': '>'}[header[:4]]
        if unpack_from(endian + 'I', header, 20)[0] != 1:
            raise ValueError('Expected Ethernet on the synthetic WAN')
        while packet := stream.read(16):
            size = unpack_from(endian + 'I', packet, 8)[0]
            if not 14 <= size <= 128:
                raise ValueError('Invalid WAN header size')
            frame = stream.read(size)
            if len(frame) != size:
                raise ValueError('Incomplete WAN capture')
            # n1 is the router WAN. Do not count replies from the mock ISP.
            if frame[6:12] != bytes.fromhex('020000002001'):
                continue
            fields = transport(frame)
            if not fields:
                continue
            version, dest, port = fields
            counts[version] += 1
            session = frame[12:14] == b'\x88\x64'
            if session:
                counts['ppp', version] += 1
            if port in (53, 853):
                counts['dns'] += 1
            if port == 443:
                if dest in (bytes([1] * 4), bytes([8] * 4)):
                    counts['bypass'] += 1
                elif dest in (bytes([223, 5, 5, 5]), bytes([1, 12, 12, 12])):
                    counts['doh'] += 1
                    if session:
                        counts['ppp', 'doh'] += 1
    result = (f"wan IPv4={counts[4]} IPv6={counts[6]} direct-DoH={counts['doh']} "
              f"port-53-or-853={counts['dns']} proxy-bypass={counts['bypass']}")
    if not counts[4] or not counts[6] or not counts['doh'] or counts['dns'] or counts['bypass']:
        raise RuntimeError(result)
    if pppoe:
        v4, v6, doh = (counts['ppp', field] for field in (4, 6, 'doh'))
        if not v4 or not v6 or not doh:
            raise RuntimeError("Incomplete PPPoE traffic")
        print(f'PASS pppoe IPv4={v4} IPv6={v6} direct-DoH={doh}', flush=True)
    print('PASS', result, flush=True)
