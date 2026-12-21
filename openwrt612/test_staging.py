"""Exercise both packaging paths with synthetic module fixtures."""
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


class Staging(unittest.TestCase):
    def test_optional_runtime_and_matching_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            out = base / 'out'
            runtime = base / 'runtime'
            (runtime / 'lib').mkdir(parents=True)
            (runtime / 'lib/libgnsshal.so').write_bytes(b'test')
            for name in ('mnld', 'receiver'):
                (runtime / name).touch(mode=0o755)
            (out / 'modules').mkdir(parents=True)
            (out / 'power').mkdir()
            (out / 'config').write_text('# Linux/arm64 6.12.122 Kernel Configuration\n')
            notes = out / 'kernel.notes'
            notes.write_bytes(b'build A')
            wifi = ['modules/' + name + '.ko' for name in ('mt76', 'mt76-connac-lib', 'mt7915e')]
            gps = ['gps_drv.ko', 'conninfra.ko', 'power/vcn18.ko']
            for name in wifi + gps:
                (out / name).write_bytes(b'vermagic=6.12.122 test\0~Module signature appended~\n')

            def manifest(filename, names):
                (out / filename).write_text(''.join(
                    hashlib.sha256((out / n).read_bytes()).hexdigest() + '  ' + n + '\n'
                    for n in names))

            def stage(name, enabled, success):
                root = base / name
                env = dict(os.environ, GNSS_RUNTIME=str(runtime) if enabled else '')
                result = subprocess.run(['bash', HERE/'stage-kernel.sh', out, root],
                                        cwd=HERE.parent, env=env, capture_output=True)
                self.assertEqual(result.returncode == 0, success, result.stderr)
                return root

            manifest('SHA256SUMS', ['kernel.notes', 'config'] + wifi)
            plain = stage('plain', False, True)
            self.assertEqual(len(list(plain.rglob('*.ko'))), 3)
            self.assertFalse((plain/'opt/fg360-gnss').exists())
            stage('missing', True, False)
            manifest('GNSS-SHA256SUMS', ['kernel.notes'] + gps)
            full = stage('full', True, True)
            self.assertEqual(len(list(full.rglob('*.ko'))), 6)
            self.assertTrue((full/'etc/rc.d/S99fg360-gnss-driver').is_file())
            self.assertFalse(list((full/'etc/rc.d').glob('S*fg360-gnss')))
            notes.write_bytes(b'build B')
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + wifi)
            stage('mixed', True, False)
            (out/wifi[0]).write_bytes(b'stale')
            stage('changed', False, False)


if __name__ == '__main__':
    unittest.main()
