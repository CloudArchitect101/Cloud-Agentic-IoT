#!/usr/bin/env python3
"""
partition_table.py - finds the NVS partition in an ESP32 partition table.

    partition_table.py nvs <partitions.bin>

Prints the NVS partition's offset and size in hex, for example "0x9000 0x5000",
or says why it cannot and exits 1. scripts/reset-device-identity.sh uses it on
the table it reads back from the board itself, so the region it erases is the
one that board really has, not a number written into the script.

NVS holds the board's identity (Thing name, endpoint, certificate, private
key), its Wi-Fi networks and its settings. The app, the bootloader, the
partition table and the OTA data are all outside it, so erasing exactly this
region leaves the firmware in place and the board asks for a new bundle.

The format is ESP-IDF's (components/partition_table/gen_esp32part.py): 32-byte
entries of magic 0xAA 0x50, type, subtype, offset, size (little-endian), a
16-byte label and flags; then an optional MD5 entry (0xEB 0xEB, 14 bytes of
0xFF, the MD5 of every entry before it); then 0xFF padding. Anything that does
not parse exactly is refused: guessing here could erase the firmware.

Standard library only, Python 3.8 or later.
"""

import hashlib
import struct
import sys

ENTRY = 32
TABLE_MAX = 0xC00          # the partition table sector holds at most this
MAGIC = b'\xaa\x50'
MD5_MAGIC = b'\xeb\xeb' + b'\xff' * 14
TYPE_DATA = 0x01
SUBTYPE_NVS = 0x02
SECTOR = 0x1000            # flash erases in 4 KB sectors
TABLE_END = 0x9000         # bootloader and table end here on the ESP32
MAX_NVS = 0x100000         # far above any real NVS: a bigger one is a misread


class Refused(Exception):
    pass


def entries(data):
    """The table's entries as (type, subtype, offset, size, label) tuples."""
    data = bytes(data[:TABLE_MAX])
    found, raw = [], b''
    md5_checked = False
    for start in range(0, len(data) - ENTRY + 1, ENTRY):
        chunk = data[start:start + ENTRY]
        if chunk == b'\xff' * ENTRY:
            break
        if chunk[:16] == MD5_MAGIC:
            if hashlib.md5(raw).digest() != chunk[16:]:
                raise Refused('The partition table read from the board fails its own MD5 check, '
                              'so it was misread or is damaged. Nothing was erased.')
            md5_checked = True
            continue
        if chunk[:2] != MAGIC:
            raise Refused('That is not an ESP32 partition table (entry {} starts with {}). '
                          'Nothing was erased.'.format(start // ENTRY, chunk[:2].hex()))
        if md5_checked:
            raise Refused('The partition table has entries after its MD5 entry. Nothing was erased.')
        ptype, subtype, offset, size = struct.unpack_from('<BBII', chunk, 2)
        label = chunk[12:28].split(b'\x00', 1)[0].decode('ascii', 'replace')
        found.append((ptype, subtype, offset, size, label))
        raw += chunk
    if not found:
        raise Refused('The partition table is empty: is this board flashed? Nothing was erased.')
    return found


def nvs_region(data):
    """(offset, size) of the partition named "nvs", checked against the rest."""
    table = entries(data)
    nvs = [e for e in table if e[0] == TYPE_DATA and e[1] == SUBTYPE_NVS and e[4] == 'nvs']
    if len(nvs) != 1:
        raise Refused('The partition table has {} data partitions of subtype nvs named "nvs"; '
                      'expected exactly one. Nothing was erased.'.format(len(nvs)))
    _, _, offset, size, _ = nvs[0]
    if offset < TABLE_END or offset % SECTOR or size == 0 or size % SECTOR or size > MAX_NVS:
        raise Refused('The nvs partition at {:#x}, {:#x} bytes, is not a region this erases '
                      '(it must start at or after {:#x}, on 4 KB boundaries, and be at most '
                      '{:#x} bytes). Nothing was erased.'.format(offset, size, TABLE_END, MAX_NVS))
    for ptype, subtype, other_offset, other_size, label in table:
        if (ptype, subtype, other_offset, other_size, label) == nvs[0]:
            continue
        if other_offset < offset + size and offset < other_offset + other_size:
            raise Refused('The nvs partition overlaps partition "{}", so erasing it would damage '
                          'that one too. Nothing was erased.'.format(label))
    return offset, size


def main(argv):
    if len(argv) != 2 or argv[0] != 'nvs':
        print('usage: partition_table.py nvs <partitions.bin>')
        return 1
    try:
        with open(argv[1], 'rb') as f:
            data = f.read()
    except OSError as err:
        print('Could not read {}: {}.'.format(argv[1], err.strerror))
        return 1
    try:
        offset, size = nvs_region(data)
    except Refused as why:
        print(why)
        return 1
    print('{:#x} {:#x}'.format(offset, size))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
