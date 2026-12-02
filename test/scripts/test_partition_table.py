"""
Tests for scripts/lib/partition_table.py: provision-device.sh erases exactly
the region it returns, so anything it cannot read exactly must be refused.

Run with: python3 -m unittest discover -s test/scripts
"""

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

from fake_esptool import DEFAULT, partition_table

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
SCRIPT = os.path.join(REPO, 'scripts', 'lib', 'partition_table.py')

spec = importlib.util.spec_from_file_location('partition_table', SCRIPT)
pt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pt)


class NvsRegionTest(unittest.TestCase):
    def test_finds_nvs_in_the_default_arduino_table(self):
        self.assertEqual(pt.nvs_region(partition_table()), (0x9000, 0x5000))

    def test_follows_the_table_rather_than_a_fixed_number(self):
        rows = [('nvs', 1, 2, 0x9000, 0x6000), ('otadata', 1, 0, 0xF000, 0x2000),
                ('app0', 0, 0x10, 0x20000, 0x140000)]
        self.assertEqual(pt.nvs_region(partition_table(rows)), (0x9000, 0x6000))

    def test_reads_a_table_without_an_md5_entry(self):
        self.assertEqual(pt.nvs_region(partition_table(md5=False)), (0x9000, 0x5000))

    def test_refuses_a_table_that_fails_its_md5(self):
        with self.assertRaisesRegex(pt.Refused, 'MD5'):
            pt.nvs_region(partition_table(damage_md5=True))

    def test_refuses_bytes_that_are_not_a_table(self):
        for data in (b'\x00' * 0xC00, b'\xff' * 0xC00, bytes(range(256)) * 12):
            with self.assertRaises(pt.Refused):
                pt.nvs_region(data)

    def test_refuses_a_table_without_nvs(self):
        rows = [r for r in DEFAULT if r[0] != 'nvs']
        with self.assertRaisesRegex(pt.Refused, 'exactly one'):
            pt.nvs_region(partition_table(rows))

    def test_ignores_other_nvs_partitions_but_refuses_two_named_nvs(self):
        keys = DEFAULT + [('nvs_key', 1, 4, 0x3E0000, 0x1000), ('nvs2', 1, 2, 0x3E1000, 0x5000)]
        self.assertEqual(pt.nvs_region(partition_table(keys)), (0x9000, 0x5000))
        twice = DEFAULT[:1] + [('nvs', 1, 2, 0x3E0000, 0x5000)] + DEFAULT[1:]
        with self.assertRaises(pt.Refused):
            pt.nvs_region(partition_table(twice))

    def test_refuses_an_nvs_over_the_bootloader_or_off_sector_boundaries(self):
        for offset, size in ((0x8000, 0x5000), (0x9100, 0x5000), (0x9000, 0x5100),
                             (0x9000, 0), (0x9000, 0x200000)):
            rows = [('nvs', 1, 2, offset, size)] + DEFAULT[2:]
            with self.assertRaises(pt.Refused, msg='{:#x} {:#x}'.format(offset, size)):
                pt.nvs_region(partition_table(rows))

    def test_refuses_an_nvs_that_overlaps_another_partition(self):
        rows = [('nvs', 1, 2, 0x9000, 0x8000)] + DEFAULT[1:]
        with self.assertRaisesRegex(pt.Refused, 'otadata'):
            pt.nvs_region(partition_table(rows))


class CommandLineTest(unittest.TestCase):
    def run_on(self, data):
        with tempfile.NamedTemporaryFile(suffix='.bin', delete=False) as f:
            f.write(data)
        self.addCleanup(os.remove, f.name)
        return subprocess.run([sys.executable, SCRIPT, 'nvs', f.name], capture_output=True, text=True)

    def test_prints_offset_and_size_in_hex(self):
        result = self.run_on(partition_table())
        self.assertEqual((result.returncode, result.stdout), (0, '0x9000 0x5000\n'))

    def test_says_why_and_fails_on_a_bad_table(self):
        result = self.run_on(partition_table(damage_md5=True))
        self.assertEqual(result.returncode, 1)
        self.assertIn('Nothing was erased', result.stdout)


class NeverTheWholeFlashTest(unittest.TestCase):
    def test_no_script_erases_the_whole_flash(self):
        # erase_flash takes the bootloader and firmware with NVS. Comments may
        # warn against it; no command may run it.
        scripts = os.path.join(REPO, 'scripts')
        for folder, _, names in os.walk(scripts):
            for name in names:
                if not name.endswith(('.sh', '.ps1', '.py')):
                    continue
                path = os.path.join(folder, name)
                with open(path, encoding='utf-8') as f:
                    for number, line in enumerate(f, 1):
                        code = line.split('#', 1)[0]
                        self.assertNotRegex(code, r'erase[_-]flash', '{}:{}'.format(path, number))


if __name__ == '__main__':
    unittest.main()
