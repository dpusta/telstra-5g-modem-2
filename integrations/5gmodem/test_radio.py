#!/usr/bin/env python3
"""FG360 radio adapter tests, with no modem, UCI or network access."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
CAP = '0000009A 00000091 8A0E00D5000007A0 080800D5000001A000007000'
CODEC = ROOT / 'openwrt612/files/usr/libexec/telstra/epbseh.awk'


class Radio(unittest.TestCase):
    def run_codec(self, *args, current=CAP, ok=True, view=False):
        result = subprocess.run(['awk', '-f', CODEC, *args], text=True, capture_output=True,
                                env=dict(os.environ, CUR=current, ALL=CAP, VIEW=str(int(view))))
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        return result.stdout.strip()

    def test_roundtrip(self):
        view = json.loads('{"ok":true' + self.run_codec(view=True) + '}')
        for tag, group, size in [('2g', '2g', 4), ('3g', '3g', 3), ('', 'lte', 16), ('5gnsa', 'nsa', 13)]:
            active = view['enabled' + tag]
            self.assertEqual(len(active), size)
            for band in active:
                subset = self.run_codec(f'{group}={band}')
                data = json.loads('{"ok":true' + self.run_codec(view=True, current=subset) + '}')
                self.assertEqual(data['enabled' + tag], [band])
                self.assertEqual(data['supported' + tag], view['supported' + tag])
                self.assertEqual(self.run_codec(group + '=default', current=subset), CAP)

    def test_mask(self):
        self.assertEqual(self.run_codec('2g=900 1800 1900', '3g=1 8', 'nsa=78'),
                         '0000001A 00000081 8A0E00D5000007A0 000000000000000000002000')
        for bad in ['lte=', 'lte=0', 'lte=2', 'lte=3x', 'nsa=97', 'sa=1', '3g=2', '2g=1']:
            self.run_codec(bad, ok=False)
        self.run_codec('lte=1', 'lte=3', ok=False)
        self.run_codec('lte=1', current=CAP.replace('9A', 'FF'), ok=False)

    def test_command_limits(self):
        with tempfile.TemporaryDirectory() as d:
            exe = Path(d) / 'bands'
            subprocess.run(['cc', '-Wall', '-Wextra', '-Werror', ROOT / 'full/at/telstra-bands.c',
                            '-o', exe, '-ldl'], check=True)
            for args in ['lte-cell 1 504', 'lte-cell 46590 2', 'lte-cell 01 1', 'lte-cell 1 -1',
                         'unlock extra', 'lte-cell 1 2;AT', 'lte-cell 12']:
                self.assertEqual(subprocess.run([exe, *args.split()], capture_output=True).returncode, 2)

    def test_verify_before_commit(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            script = Path(__file__).with_name('fg360-telstra-bands.sh').read_text()
            (root / 'epbseh.awk').write_bytes(CODEC.read_bytes())
            for prefix in ['/usr/libexec/telstra/', '/usr/sbin/', '/tmp/5gmodem/']:
                script = script.replace(prefix, d + '/')
            (root / 'adapter').write_text(script)
            mocks = {
                'uci': '''case "$3" in network.wan.proto) echo telstra;; network.wan.auto) echo 0;; network.wan.band_steer) echo "$STEER";;
                   *) [ "$2" != commit ] || touch committed;; esac''',
                'sleep': ':',
                'telstra-at': '''case "$1" in
                  'AT+EPBSEH?') echo "+EPBSEH: $(tr " " "," < mask)";;
                  'AT+EPBSEH=?') echo "+EPBSEH: $(echo "$CAP" | tr " " ",")";;
                  'AT+EMMCHLCK?') echo "+EMMCHLCK: $(cat lock)";; esac''',
                'telstra-bands': '''echo "$*" >> calls
                  case "$1" in
                  lte-cell) echo "1,7,0,$2,$3,0" > lock;;
                  unlock) echo 0 > lock;;
                  *) case "$IGNORE" in
                      yes) :;;
                      partial) if [ "$*" = "$CAP" ]; then echo "$CAP"; else echo "$PART"; fi >mask;;
                      *) echo "$*" > mask;;
                  esac;; esac''',
            }
            for name, body in mocks.items():
                path = root / name
                path.write_text('#!/bin/sh\n' + body + '\n')
                path.chmod(0o755)
            (root / 'mask').write_text(CAP)
            (root / 'lock').write_text('0')
            def call(*args, ignore='no', steer='0'):
                return subprocess.check_output(['sh', 'adapter', *args], cwd=d, text=True,
                    env=dict(os.environ, PATH=d + ':' + os.environ['PATH'], CAP=CAP, IGNORE=ignore, STEER=steer,
                             PART=CAP.replace("00000091", "00000081")))
            for kwargs in [dict(steer='1'), dict(ignore='yes'), dict(ignore='partial')]:
                self.assertTrue(json.loads(call('setall', 'nsa=78', **kwargs))['failed'])
                self.assertEqual((root / 'mask').read_text().strip(), CAP)
            self.assertEqual((root / 'calls').read_text().splitlines()[-1], CAP)
            self.assertEqual(len((root / 'calls').read_text().splitlines()), 3)
            self.assertTrue(json.loads(call('setall', '-f'))['failed'])
            self.assertFalse((root / 'committed').exists())
            self.assertEqual(json.loads(call('setall', 'nsa=78'))['applied'], ['nsa'])
            self.assertTrue((root / 'committed').exists())
            call('setcelllock', 'cell', '100', '11')
            self.assertEqual(call('getcelllock').strip(), 'cell 100 11')
            call('setcelllock', 'off')
            self.assertEqual(call('getcelllock').strip(), 'off')


if __name__ == '__main__':
    unittest.main()

