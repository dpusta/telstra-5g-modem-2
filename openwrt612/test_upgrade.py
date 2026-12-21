"""No partitions, mounts or privileges required."""
import hashlib
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).parent


class Upgrade(unittest.TestCase):
    def test_running_build_identity(self):
        source = (ROOT / 'files/lib/upgrade/platform.sh').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            notes = Path(tmp) / 'notes'
            source = source.replace('/sys/kernel/notes', str(notes))
            def matches(value):
                return subprocess.run(['sh', '-c', source + '\ntu_kernel_matches "$1"', 'test', value],
                                      capture_output=True).returncode == 0
            self.assertFalse(matches(''))
            notes.write_bytes(b'build A')
            pin = hashlib.sha256(notes.read_bytes()).hexdigest()
            self.assertTrue(matches(pin))
            self.assertFalse(matches(pin[:12]))
            notes.write_bytes(b'build B')
            self.assertFalse(matches(pin))

    def test_settings_failure_prevents_writes(self):
        source = (ROOT / 'files/lib/upgrade/platform.sh').read_text()
        script = source + """
tu_target() { echo mock; }
tu_unpack() { return 0; }
tu_off() { echo 1048576; }
tu_log() { echo "$*"; }
dd() { exit 99; }
UPGRADE_BACKUP=missing
platform_do_upgrade unused
"""
        r = subprocess.run(['sh','-c',script], capture_output=True, text=True)
        self.assertEqual(r.returncode, 1)
        self.assertIn('could not preserve settings', r.stdout)

    def test_incompatible_archive_fails_before_unpack(self):
        source = (ROOT / 'files/lib/upgrade/platform.sh').read_text()
        for version in ('v1', 'v2'):
            script = source + '''
tu_manifest() { case "$2" in format) echo telstra-meteor2-612-p28-''' + version + ''';; kernel) echo mismatch;; esac; }
tu_log() { echo "$*"; }
rm() { exit 99; }
tu_unpack unused
'''
            r = subprocess.run(['sh','-c',script], capture_output=True, text=True)
            self.assertEqual(r.returncode,74)
            self.assertIn('different kernel' if version == 'v2' else 'not a 6.12', r.stdout)


if __name__ == '__main__':
    unittest.main()
