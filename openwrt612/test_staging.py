"""Exercise both packaging paths with synthetic module fixtures."""
import hashlib
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


def make_key(folder, name):
    key, pem, der = (folder / (name + end) for end in ('.key', '.pem', '.x509'))
    subprocess.run(['openssl', 'req', '-new', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=' + name,
                    '-keyout', key, '-out', pem], check=True, capture_output=True)
    subprocess.run(['openssl', 'x509', '-in', pem, '-outform', 'DER', '-out', der], check=True)
    return key, pem, der.read_bytes()


def sign(folder, key, content):
    """The kernel's sign-file format: module, CMS signature, 12-byte trailer, marker."""
    (folder / 'content').write_bytes(content)
    subprocess.run(['openssl', 'cms', '-sign', '-binary', '-noattr', '-nocerts', '-md', 'sha256', '-outform', 'DER',
                    '-in', folder / 'content', '-signer', key[1], '-inkey', key[0], '-out', folder / 'sig'], check=True)
    sig = (folder / 'sig').read_bytes()
    return content + sig + struct.pack('>BBBBB3xI', 0, 0, 2, 0, 0, len(sig)) + b'~Module signature appended~\n'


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
            key, other = make_key(base, 'build'), make_key(base, 'other')
            (out / 'signing_key.x509').write_bytes(key[2])
            (out / 'Image').write_bytes(b'kernel' + key[2] + b'end')
            for name in wifi + gps:
                (out / name).write_bytes(sign(base, key, b'vermagic=6.12.122 ' + name.encode()))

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
            manifest('GNSS-SHA256SUMS', gps)
            stage('unbound', True, False)
            (out/wifi[0]).write_bytes(b'stale')
            stage('changed', False, False)

            def rejected(name, data, manifest_names=tuple(wifi)):
                good = (out / wifi[0]).read_bytes()
                (out / wifi[0]).write_bytes(data)
                manifest('SHA256SUMS', ['kernel.notes', 'config'] + list(manifest_names))
                stage(name, False, False)
                (out / wifi[0]).write_bytes(good)

            valid = sign(base, key, b'vermagic=6.12.122 module')
            (out / wifi[0]).write_bytes(valid)
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + wifi)
            stage('valid-again', False, True)
            rejected('marker-only', b'vermagic=6.12.122 test\0~Module signature appended~\n')
            rejected('altered', valid.replace(b' module', b' modulE', 1))
            rejected('trailer', valid[:-33] + b'\1' + valid[-32:])
            rejected('release', sign(base, key, b'vermagic=6.12.118 module'))
            rejected('wrong-key', sign(base, other, b'vermagic=6.12.122 module'))
            rejected('unlisted', valid, wifi[1:])
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + wifi)
            (out / 'Image').write_bytes(b'kernel' + other[2] + b'end')
            stage('other-kernel', False, False)


if __name__ == '__main__':
    unittest.main()
