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

    def test_only_the_running_system_is_the_target(self):
        source = (ROOT / 'files/lib/upgrade/platform.sh').read_text()
        names = {'28': 'rootfs_a', '41': 'rootfs_b', '39': 'boot_b', '1': 'misc'}
        with tempfile.TemporaryDirectory() as tmp:
            w = Path(tmp)
            for n in names:
                (w/f'mmcblk0p{n}').mkdir()
            (w/'compatible').write_bytes(b'telstra,meteor2\0mediatek,mt6890\0')
            source = source.replace('/proc/cmdline', f'{w}/cmdline').replace('/sys/class/block', tmp).replace(
                '/proc/device-tree/compatible', f'{w}/compatible')
            def target(root, kernel='6.12.122', slot='bootslot=b', **other):
                for n, name in {**names, **{k[1:]: v for k, v in other.items()}}.items():
                    (w/f'mmcblk0p{n}/uevent').write_text(f'PARTNAME={name}\n')
                (w/'cmdline').write_text(f'console=x {root} ro  {slot}\n')
                script = source + f'\nuname() {{ echo {kernel}; }}\ntu_target'
                return subprocess.run(['sh', '-c', script], capture_output=True, text=True).stdout.strip()
            self.assertEqual(target('root=/dev/mmcblk0p28', slot='bootslot=a'), '/dev/mmcblk0p28')
            self.assertEqual(target('root=/dev/mmcblk0p41'), '/dev/mmcblk0p41')
            for args, slot in [('root=/dev/mmcblk0p28', 'bootslot=b'),
                               ('root=/dev/mmcblk0p41', 'bootslot=a'),
                               ('root=/dev/mmcblk0p32', 'bootslot=b'),
                               ('root=/dev/mmcblk0p41', ''),
                               ('root=/dev/mmcblk0p41', 'bootslot=b bootslot=b'),
                               ('root=/dev/mmcblk0p41', 'bootslot=a bootslot=b'),
                               ('root=/dev/mmcblk0p28 root=/dev/mmcblk0p41', 'bootslot=b'),
                               ('root=/dev/mmcblk0p41 root=/dev/mmcblk0p41', 'bootslot=b')]:
                with self.subTest(args=args, slot=slot):
                    self.assertEqual(target(args, slot=slot), '')
            for bad in (target('root=/dev/mmcblk0p39'), target('root=/dev/mmcblk0p1'), target('root=/dev/sda1'), target(''),
                        target('root=/dev/mmcblk0p41', '4.19.190'), target('root=/dev/mmcblk0p41', p41='nvram'),
                        target('root=/dev/mmcblk0p41', p41='rootfs_a'),
                        target('root=/dev/mmcblk0p28', slot='bootslot=a', p28='rootfs_b')):
                self.assertEqual(bad, '')
            (w/'compatible').write_bytes(b'telstra,meteor2-other\0')
            self.assertEqual(target('root=/dev/mmcblk0p41'), '')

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

    def test_real_image_check_rejects_mixed_module_set(self):
        source = (ROOT / 'files/lib/upgrade/platform.sh').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            live = root/'live'
            candidate = root/'telstra-chk'
            (candidate/'etc').mkdir(parents=True)
            init = candidate/'etc/preinit'
            init.write_text('# bootguard')
            init.chmod(0o755)
            (candidate/'etc/telstra-kernel.sha256').write_text('matching')
            names = ('mt76.ko', 'mt76-connac-lib.ko', 'mt7915e.ko', 'nft_flow_offload.ko')
            for path in (live, candidate):
                folder = path/'lib/modules/test'
                folder.mkdir(parents=True)
                for name in names:
                    (folder/name).write_text(name)

            script = source.replace('/tmp/telstra-', tmp + '/telstra-').replace(
                '"/lib/modules/$kv"', str(live) + '/lib/modules/$kv') + """
tu_target() { echo mock; }
blockdev() { echo "$TU_SIZE"; }
tu_unpack() { return 0; }
uname() { echo test; }
mount() { return 0; }
umount() { return 0; }
tu_kernel_matches() { [ "$1" = matching ]; }
tu_log() { echo "$*"; }
platform_check_image sample
"""
            def check(expected):
                result = subprocess.run(['sh', '-c', script], capture_output=True, text=True)
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)

            check(0)
            for name in names:
                file = folder/name
                file.write_text('different')
                check(74)
                file.write_text(name)
            (candidate/'etc/telstra-kernel.sha256').unlink()
            check(74)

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
