"""The crash log is saved after an unclean restart only, newest three, once per start."""
import gzip
from pathlib import Path
import subprocess
import tempfile
import unittest

INIT = Path(__file__).resolve().parent / 'files/etc/init.d/telstra-crashlog'


class CrashLog(unittest.TestCase):
    def test_saved_logs(self):
        with tempfile.TemporaryDirectory() as tmp:
            old, logs = Path(tmp) / 'old', Path(tmp) / 'logs'
            text = INIT.read_text().replace('/sys/fs/pstore/pmsg-ramoops-0', str(old))
            text = text.replace('/root/crash-logs', str(logs))
            script = 'logger() { :; }\n' + text + '\nsave_crash\n'

            def boot(content):
                old.write_bytes(content)
                subprocess.run(['sh', '-ec', script], check=True)
                return [gzip.decompress(f.read_bytes()) for f in sorted(logs.glob('*.gz'))]

            self.assertEqual(boot(b''), [])
            self.assertEqual(boot(b'log\ntelstra-crashlog: clean shutdown\n'), [])
            self.assertEqual(boot(b'\x00one\n'), [b'\x00one\n'])
            for name in (b'two', b'three', b'four'):
                saved = boot(name)
            self.assertEqual(saved, [b'two', b'three', b'four'])
            self.assertEqual(logs.stat().st_mode & 0o777, 0o700)
            self.assertEqual({f.stat().st_mode & 0o777 for f in logs.glob('*.gz')}, {0o600})


if __name__ == '__main__':
    unittest.main()
