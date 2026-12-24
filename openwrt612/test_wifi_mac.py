"""Exercise the Wi-Fi staging code without loading any modules."""
from pathlib import Path
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent


def stage(src, macs, shell=('/bin/sh',)):
    script = (HERE / 'files/usr/sbin/telstra-wifi').read_text()
    script = script[script.index('F=/tmp/telstra-fw'):script.index('printf %s $F >')]
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        for key, data in {**src, **macs}.items():
            (root / key).write_bytes(data)
        script = script.replace('/mnt/vendor/nvcfg/', './').replace('/tmp/telstra-fw', './fw')
        subprocess.run([*shell, '-c', script + '\necho done > ready'], cwd=root, check=True)
        assert (root / 'ready').exists()
        assert all((root / k).read_bytes() == v for k, v in src.items())
        return [(root / f'fw/mediatek/meteor2-eeprom-{i:04d}.bin').read_bytes() for i in range(2)]


class WifiMac(unittest.TestCase):
    def test_templates(self):
        src = {'e2p-' + band: bytes.fromhex('15790000000c432646' + suffix) + bytes(range(256))
               for band, suffix in [('5g', '55'), ('2g', '22')]}
        macs = {'wifi_5g_mac': b'C8:00:11:22:33:FF\n', 'wifi_24g_mac': b'00:11:22:33:44:55\n'}
        for old, new, addr in zip(src.values(), stage(src, macs), ['ca00112233ff', '021122334455']):
            self.assertEqual(new, old[:4] + bytes.fromhex(addr) + old[10:])
        for bad in [b'', b'bad', b'00:00:00:00:00:00', b'01:22:33:44:55:66',
                    b'ff:ff:ff:ff:ff:ff', macs['wifi_5g_mac']]:
            self.assertEqual(stage(src, dict(macs, wifi_24g_mac=bad)), list(src.values()))
        self.assertEqual(stage(src, {}), list(src.values()))
        other = {k: v[:4] + bytes.fromhex('001122334466') + v[10:] for k, v in src.items()}
        self.assertEqual(stage(other, macs), list(other.values()))


if __name__ == '__main__':
    unittest.main()
