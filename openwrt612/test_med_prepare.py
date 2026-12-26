"""Replay the source-creating hunks in the same disposable kernel build tree."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1] / 'kernel-port/scripts'


class MedPrepare(unittest.TestCase):
    def test_repeat_and_disable(self):
        src = (SCRIPTS / 'prepare.sh').read_text()
        reset = re.search(r'^reset_med_sources\(\) \{.*?^\}', src, re.M | re.S)[0]
        self.assertIn('reset_med_sources "$P" /k/linux', src)
        patch = (SCRIPTS / 'mt6890-med.patch').read_text()
        additions = ''.join(h for h in re.split(r'(?m)(?=^--- )', patch)
                            if h.startswith('--- /dev/null\n'))
        paths = re.findall(r'^\+\+\+ b/(.+)$', additions, re.M)
        self.assertIn('drivers/misc/mediatek/medmcu/transport.c', paths)
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp) / 'linux'
            base = Path(tmp) / 'pristine'
            tree.mkdir()
            base.mkdir()
            marker = tree / 'drivers/misc/mediatek/medmcu/transport.o'
            marker.parent.mkdir(parents=True)
            marker.write_bytes(b'object')
            files = [tree / p for p in paths]
            for enabled in (True, True, False, True):
                subprocess.run(['bash', '-eu', '-c', reset + '\nreset_med_sources "$1" "$2"',
                                'prepare', base, tree], check=True)
                self.assertFalse(any(f.exists() for f in files))
                self.assertEqual(marker.read_bytes(), b'object')
                if enabled:
                    subprocess.run(['patch', '--batch', '--forward', '--fuzz=0', '-p1'],
                                   cwd=tree, input=additions, text=True, check=True,
                                   stdout=subprocess.PIPE)
                    self.assertTrue(all(f.stat().st_size for f in files))
