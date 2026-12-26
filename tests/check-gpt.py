#!/usr/bin/env python3
"""Check both GPT copies, ESP, and SquashFS on an uncompressed x86 disk."""
import os
import struct
import sys
import uuid
import zlib

sector = 512
size = os.path.getsize(sys.argv[1])
assert size % sector == 0
last = size // sector - 1


def header(stream, here, other):
    stream.seek(here * sector)
    block = bytearray(stream.read(sector))
    assert block[:8] == b"EFI PART"
    length, checksum = struct.unpack_from("<II", block, 12)
    assert 92 <= length <= sector
    block[16:20] = bytes(4)
    assert zlib.crc32(block[:length]) == checksum
    assert struct.unpack_from("<QQ", block, 24) == (here, other)
    first, end = struct.unpack_from("<QQ", block, 40)
    offset, count, entry_size, crc = struct.unpack_from("<QIII", block, 72)
    assert first >= 34 and end < last
    assert (count, entry_size) == (128, 128)
    assert offset == (2 if here == 1 else last - 32)
    stream.seek(offset * sector)
    entries = stream.read(count * entry_size)
    assert zlib.crc32(entries) == crc
    return block[40:72], entries


with open(sys.argv[1], "rb") as disk:
    mbr = disk.read(sector)
    assert mbr[510:] == b"\x55\xaa" and mbr[450] == 0xEE
    assert struct.unpack_from("<II", mbr, 454) == (1, last)
    primary = header(disk, 1, last)
    assert primary == header(disk, last, 1)
    data = primary[1]
    assert str(uuid.UUID(bytes_le=data[:16])) == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
    esp, end_esp = struct.unpack_from("<QQ", data, 32)
    root, end_root = struct.unpack_from("<QQ", data, 160)
    assert 34 <= esp < end_esp < root < end_root == last - 33
    disk.seek(esp * sector)
    assert b"FAT" in disk.read(sector)
    disk.seek(root * sector)
    assert disk.read(4) == b"hsqs"
    print(f"PASS PMBR, both GPT CRCs, EFI FAT, SquashFS. Disk sectors {last + 1}")
