"""A checkout made with umask 077 must not produce an image that only root can enter.

ubusd runs as its own user. With / or /lib at 0700 it cannot be executed, and procd waits for it forever.
"""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

SCRIPT = (Path(__file__).resolve().parent / 'build-in-container.sh').read_text()


class ImageModes(unittest.TestCase):
    def test_private_checkout_is_opened_before_the_copy(self):
        line = re.search(r'^chmod -R \S+ \$S/root$', SCRIPT, re.M)
        self.assertIsNotNone(line)
        self.assertLess(line.start(), SCRIPT.index('cp -a $S/root/. $R/'))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'root'
            (root / 'lib/upgrade').mkdir(parents=True)
            modes = {'lib/bootguard.sh': (0o600, 0o644), 'lib/upgrade/run': (0o700, 0o755), 'lib/shared': (0o664, 0o644)}
            for name, (mode, _) in modes.items():
                (root / name).touch()
                (root / name).chmod(mode)
            (root / 'link').symlink_to('/nonexistent')
            for folder in ('lib/upgrade', 'lib', '.'):
                (root / folder).chmod(0o700)
            subprocess.run(['sh', '-ec', line.group()], env={**os.environ, 'S': tmp}, check=True)
            for name, (_, mode) in modes.items():
                self.assertEqual((root / name).stat().st_mode & 0o777, mode, name)
            for folder in ('lib/upgrade', 'lib', '.'):
                self.assertEqual((root / folder).stat().st_mode & 0o777, 0o755, folder)

    def test_build_check_rejects_closed_folders(self):
        # The part that needs root and an ARM64 busybox (chroot) only runs in the build container.
        check = re.search(r"^ck \"system folders and libraries open to services without root\" '(.*) && chroot .*'$", SCRIPT, re.M)
        self.assertIsNotNone(check)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'image'
            for folder in ('etc', 'lib/deep', 'usr/lib', 'bin', 'sbin', 'www'):
                (root / folder).mkdir(parents=True)
            for folder in [root, *(p for p in root.rglob('*') if p.is_dir())]:
                folder.chmod(0o755)
            library = root / 'usr/lib/libtest.so.1'
            library.touch()
            library.chmod(0o755)

            def passes():
                return subprocess.run(['bash', '-c', check.group(1)], env={**os.environ, 'R': str(root)}).returncode == 0

            self.assertTrue(passes())
            for path, good in ((root, 0o755), (root / 'etc', 0o755), (root / 'lib', 0o755), (root / 'lib/deep', 0o755),
                               (root / 'usr', 0o755), (library, 0o755)):
                path.chmod(0o700)
                self.assertFalse(passes(), path)
                path.chmod(good)
            self.assertTrue(passes())


if __name__ == '__main__':
    unittest.main()
