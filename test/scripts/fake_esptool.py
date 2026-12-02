#!/usr/bin/env python3
"""
A stand-in for esptool, for the provision-device.sh tests, and the partition
tables they use.

As a program (ESPTOOL=test/scripts/fake_esptool.py): logs each command line to
$FAKE_ESPTOOL_LOG; answers `version` with $FAKE_ESPTOOL_VERSION; answers
read-flash (or read_flash) with the bytes of $FAKE_PARTITION_TABLE; and for
erase-region (or erase_region) creates $FAKE_NVS_ERASED, which the simulated
board reads as "my NVS is gone" the next time it starts.

As a module: partition_table() builds a table the way ESP-IDF's
gen_esp32part.py does, and DEFAULT is the ESP32 Arduino core's default.csv,
the table scripts/firmware.sh flash writes.
"""

import hashlib
import os
import shutil
import struct
import sys

# name, type, subtype, offset, size: arduino-esp32's tools/partitions/default.csv
DEFAULT = [
    ('nvs', 0x01, 0x02, 0x9000, 0x5000),
    ('otadata', 0x01, 0x00, 0xE000, 0x2000),
    ('app0', 0x00, 0x10, 0x10000, 0x140000),
    ('app1', 0x00, 0x11, 0x150000, 0x140000),
    ('spiffs', 0x01, 0x82, 0x290000, 0x160000),
    ('coredump', 0x01, 0x03, 0x3F0000, 0x10000),
]


def partition_table(rows=DEFAULT, md5=True, damage_md5=False):
    raw = b''
    for name, ptype, subtype, offset, size in rows:
        raw += (b'\xaa\x50' + struct.pack('<BBII', ptype, subtype, offset, size)
                + name.encode('ascii').ljust(16, b'\x00') + struct.pack('<I', 0))
    table = raw
    if md5:
        digest = hashlib.md5(raw).digest()
        if damage_md5:
            digest = bytes([digest[0] ^ 0xFF]) + digest[1:]
        table += b'\xeb\xeb' + b'\xff' * 14 + digest
    return table + b'\xff' * (0xC00 - len(table))


def main(argv):
    with open(os.environ['FAKE_ESPTOOL_LOG'], 'a') as log:
        log.write(' '.join(argv) + '\n')
    if argv == ['version']:
        print(os.environ.get('FAKE_ESPTOOL_VERSION', 'esptool v5.3.1'))
        return 0
    if len(argv) < 3 or argv[0] != '--port':
        print('fake esptool: unexpected arguments', argv)
        return 2
    command = argv[2]
    if command in ('read-flash', 'read_flash') and argv[3:5] == ['0x8000', '0xC00']:
        if os.environ.get('FAKE_ESPTOOL_FAIL') == 'read':
            print('A fatal error occurred: Failed to connect to ESP32: No serial data received.')
            return 2
        shutil.copyfile(os.environ['FAKE_PARTITION_TABLE'], argv[5])
        return 0
    if command in ('erase-region', 'erase_region') and len(argv) == 5:
        open(os.environ['FAKE_NVS_ERASED'], 'w').close()
        print('Erased {} bytes at {}.'.format(argv[4], argv[3]))
        return 0
    print('fake esptool: refused', argv)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
