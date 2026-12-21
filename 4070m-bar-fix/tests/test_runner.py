#!/usr/bin/env python3
"""Test the embedded runtime on mock sysfs and commands, never actual hardware."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

SRC = Path(__file__).resolve().parents[1] / '4070m-fix.sh'
RUNNER = SRC.read_text().split("<<'RUNNER_EOF'\n", 1)[1].split('\nRUNNER_EOF', 1)[0]
ZERO = '0x0000000000000000'
EMPTY = (f'{ZERO} {ZERO} 0x0\n' * 6)
VALID = '\n'.join([
    '0x0000000092000000 0x0000000092ffffff 0x200',
    '0x00000000a0000000 0x00000000afffffff 0x200',
    f'{ZERO} {ZERO} 0x0',
    '0x000000009e000000 0x000000009fffffff 0x200',
    f'{ZERO} {ZERO} 0x0',
    '0x0000000000004000 0x000000000000407f 0x100',
]) + '\n'


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.sys = self.root / 'sys'
        top = self.sys / 'devices/pci0000:00/0000:00:01.0'
        self.gpu = top / '0000:01:00.0'
        self.audio = top / '0000:01:00.1'
        devices = self.sys / 'bus/pci/devices'
        for p in (self.gpu, self.audio, devices, self.sys / 'class/dmi/id',
                  self.sys / 'class/pci_bus/0000:01', self.root / 'bin'):
            p.mkdir(parents=True, exist_ok=True)
        (devices / self.gpu.name).symlink_to(self.gpu)
        (devices / self.audio.name).symlink_to(self.audio)
        (self.sys / 'class/dmi/id/product_name').write_text('OptiPlex 7070\n')
        for p, device in ((self.gpu, '0x2860'), (self.audio, '0x22bd')):
            (p / 'vendor').write_text('0x10de\n')
            (p / 'device').write_text(device + '\n')
            (p / 'remove').write_text('0\n')
        (self.gpu / 'resource').write_text(EMPTY)
        (self.root / 'ctrl').write_text('00000d01\n')
        (self.root / 'valid-resource').write_text(VALID)
        self.runner = self.root / 'runner.sh'
        self.runner.write_text(RUNNER.replace('/sys/', str(self.sys) + '/'))
        self.env = dict(os.environ, PATH=str(self.root / 'bin') + ':' + os.environ['PATH'], MOCK=str(self.root), GPU=str(self.gpu), ALLOCATE='yes')
        self.command('setpci', '''case "$3" in
            COMMAND) echo 0100 ;;
            bc0.L) cat "$MOCK/ctrl" ;;
            bc0.L=00000800:00001f00) echo 00000801 > "$MOCK/ctrl" ;;
            *) exit 1 ;;
        esac''')
        self.command('modprobe', 'echo "$*" >> "$MOCK/driver.log"')
        self.command('sleep', 'if [[ "$ALLOCATE" == yes ]]; then cp "$MOCK/valid-resource" "$GPU/resource"; fi')

    def command(self, name, source):
        path = self.root / 'bin' / name
        path.write_text('#!/bin/bash\n' + source + '\n')
        path.chmod(0o755)

    def run_fix(self):
        return subprocess.run(['bash', str(self.runner)], env=self.env, capture_output=True, text=True)

    def test_resize_then_load(self):
        proc = self.run_fix()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual((self.root / 'ctrl').read_text().strip(), '00000801')
        self.assertEqual((self.audio / 'remove').read_text().strip(), '1')
        self.assertIn('--ignore-install nvidia', (self.root / 'driver.log').read_text())

    def test_allocation_failure_prevents_driver(self):
        self.env['ALLOCATE'] = 'no'
        proc = self.run_fix()
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse((self.root / 'driver.log').exists())

    def test_already_allocated_does_not_remove(self):
        (self.gpu / 'resource').write_text(VALID)
        proc = self.run_fix()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual((self.gpu / 'remove').read_text().strip(), '0')
        self.assertTrue((self.root / 'driver.log').exists())

    def test_wrong_gpu_does_not_touch_register_or_load_driver(self):
        (self.gpu / 'device').write_text('0x1234\n')
        proc = self.run_fix()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual((self.root / 'ctrl').read_text().strip(), '00000d01')
        self.assertFalse((self.root / 'driver.log').exists())

    def test_unexpected_register_blocks_driver(self):
        (self.root / 'ctrl').write_text('00000f01\n')
        proc = self.run_fix()
        self.assertNotEqual(proc.returncode, 0)
        self.assertFalse((self.root / 'driver.log').exists())


if __name__ == '__main__':
    unittest.main()
