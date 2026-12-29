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
            header = '# Linux/arm64 6.12.122 Kernel Configuration\nCONFIG_KEYBOARD_GPIO=y\n'
            (out / 'config').write_text(header + 'CONFIG_NFT_FLOW_OFFLOAD=m\n')
            notes = out / 'kernel.notes'
            notes.write_bytes(b'build A')
            base_modules = ['modules/' + name + '.ko' for name in ('mt76', 'mt76-connac-lib', 'mt7915e', 'nft_flow_offload')]
            gps = ['gps_drv.ko', 'conninfra.ko', 'power/vcn18.ko']
            key, other = make_key(base, 'build'), make_key(base, 'other')
            (out / 'signing_key.x509').write_bytes(key[2])
            (out / 'Image').write_bytes(b'kernel' + key[2] + b'end')
            for name in base_modules + gps:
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

            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules)
            offload = out / 'modules/nft_flow_offload.ko'
            signed = offload.read_bytes()
            offload.unlink()
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules[:-1])
            stage('missing-offload', False, False)
            (out / 'config').write_text(header + 'CONFIG_NFT_FLOW_OFFLOAD=y\n')
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules[:-1])
            legacy = stage('built-in', False, True)
            self.assertEqual(len(list(legacy.rglob('*.ko'))), 3)
            self.assertFalse((legacy/'etc/modules.d/25-nft-offload').exists())
            (out / 'config').write_text(header + 'CONFIG_NFT_FLOW_OFFLOAD=m\n')
            offload.write_bytes(signed)
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules)
            plain = stage('plain', False, True)
            self.assertEqual(len(list(plain.rglob('*.ko'))), 4)
            self.assertTrue((plain/'etc/rc.d/S97telstra-buttons').is_file())
            self.assertTrue((plain/'usr/sbin/telstra-buttons').is_file())
            self.assertTrue((plain/'etc/rc.button/lights').is_file())
            self.assertFalse((plain/'etc/rc.button/lights_toggle').exists())
            self.assertFalse((plain/'etc/modules.d/30-gpio-button-hotplug').exists())
            self.assertEqual((plain/'etc/modules.d/25-nft-offload').read_text().strip(), 'nft_flow_offload')
            self.assertFalse((plain/'opt/fg360-gnss').exists())

            old_config = (out / 'config').read_text()
            gpio = 'modules/gpio-button-hotplug.ko'
            (out / gpio).write_bytes(sign(base, key, b'vermagic=6.12.122 gpio-button-hotplug'))
            with_gpio = ['kernel.notes', 'config'] + base_modules + [gpio]
            manifest('SHA256SUMS', with_gpio)
            stage('both-drivers', False, False)
            native = old_config.replace('CONFIG_KEYBOARD_GPIO=y', '# CONFIG_KEYBOARD_GPIO is not set')
            (out / 'config').write_text(native + 'CONFIG_KEYBOARD_GPIO_POLLED=m\n')
            manifest('SHA256SUMS', with_gpio)
            stage('polled-conflict', False, False)
            (out / 'config').write_text(native)
            manifest('SHA256SUMS', with_gpio)
            buttons = stage('native', False, True)
            self.assertEqual((buttons/'etc/modules-boot.d/30-gpio-button-hotplug').read_text(), 'gpio-button-hotplug\n')
            self.assertTrue((buttons/'etc/rc.button/lights_toggle').is_file())
            for path in ('usr/sbin/telstra-buttons', 'etc/rc.d/S97telstra-buttons',
                         'etc/init.d/telstra-buttons', 'etc/rc.button/lights'):
                self.assertFalse(os.path.lexists(buttons/path))
            manifest('SHA256SUMS', with_gpio[:-1])
            stage('unlisted-buttons', False, False)
            (out / gpio).unlink()
            stage('no-buttons', False, False)
            (out / 'config').write_text(old_config)
            manifest('SHA256SUMS', with_gpio[:-1])
            stage('missing', True, False)
            manifest('GNSS-SHA256SUMS', ['kernel.notes'] + gps)
            full = stage('full', True, True)
            self.assertEqual(len(list(full.rglob('*.ko'))), 7)
            self.assertTrue((full/'etc/rc.d/S99fg360-gnss-driver').is_file())
            self.assertFalse(list((full/'etc/rc.d').glob('S*fg360-gnss')))
            # the open receiver: no vendor program goes into the image
            self.assertTrue((full/'opt/fg360-gnss/mnld').is_file())
            vendor = {p.name: p.read_bytes() for p in runtime.iterdir() if p.is_file()}
            (runtime/'opengnss').write_bytes(b'x')
            (runtime/'opengnss').chmod(0o755)
            stage('open-incomplete', True, False)
            (runtime/'chip').mkdir()
            for name in ('chip/gnss-l1.bin', 'chip/gnss-l5.bin', 'almanac.txt'):
                (runtime/name).write_bytes(b'x')
            opened = stage('open', True, True)
            got = sorted(str(p.relative_to(opened/'opt/fg360-gnss')) for p in (opened/'opt/fg360-gnss').rglob('*') if p.is_file())
            self.assertEqual(got, ['almanac.txt', 'chip/gnss-l1.bin', 'chip/gnss-l5.bin', 'opengnss', 'vcn18.ko'])
            self.assertEqual(vendor.keys() - {p.name for p in runtime.iterdir()}, set())
            (runtime/'opengnss').unlink()
            notes.write_bytes(b'build B')
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules)
            stage('mixed', True, False)
            manifest('GNSS-SHA256SUMS', gps)
            stage('unbound', True, False)
            (out/base_modules[0]).write_bytes(b'stale')
            stage('changed', False, False)

            def rejected(name, data, manifest_names=tuple(base_modules)):
                good = (out / base_modules[0]).read_bytes()
                (out / base_modules[0]).write_bytes(data)
                manifest('SHA256SUMS', ['kernel.notes', 'config'] + list(manifest_names))
                stage(name, False, False)
                (out / base_modules[0]).write_bytes(good)

            valid = sign(base, key, b'vermagic=6.12.122 module')
            (out / base_modules[0]).write_bytes(valid)
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules)
            stage('valid-again', False, True)
            rejected('marker-only', b'vermagic=6.12.122 test\0~Module signature appended~\n')
            rejected('altered', valid.replace(b' module', b' modulE', 1))
            rejected('trailer', valid[:-33] + b'\1' + valid[-32:])
            rejected('release', sign(base, key, b'vermagic=6.12.118 module'))
            rejected('wrong-key', sign(base, other, b'vermagic=6.12.122 module'))
            rejected('unlisted', valid, base_modules[1:])
            manifest('SHA256SUMS', ['kernel.notes', 'config'] + base_modules)
            (out / 'Image').write_bytes(b'kernel' + other[2] + b'end')
            stage('other-kernel', False, False)


if __name__ == '__main__':
    unittest.main()
