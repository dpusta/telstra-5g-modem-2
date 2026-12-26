"""Exercise the optional service with synthetic mountinfo and no block device."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SERVICE = Path(__file__).resolve().parents[1] / 'integrations/user-data/telstra-user'


class UserData(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        for directory in ('mnt', 'sys', 'tmp', 'tmp/sysinfo', 'tmp/telstra'):
            (self.root / directory).mkdir()
        for name, value in {
            'tmp/sysinfo/board_name': 'telstra,meteor2', 'tmp/telstra/OK': '',
            'sys/dev': '179:50', 'sys/uevent': 'PARTNAME=user_data',
            'sys/start': '2170944', 'sys/size': '28344192', 'ro': '1',
            'mountinfo': '', 'events': '', 'fs': 'ext4'
        }.items():
            (self.root / name).write_text(value + '\n')
        script = SERVICE.read_text()
        for old, new in [
            ('/sys/class/block/mmcblk0p50', './sys'), ('/proc/self/mountinfo', 'mountinfo'),
            ('/var/lock/', './'), ('/tmp/', './tmp/'), ('/mnt', './mnt'),
            ('[ -b "$dev" ]', 'true')
        ]:
            script = script.replace(old, new)
        self.script = r"""
flock() { :; }
logger() { :; }
block() { echo "/dev/mmcblk0p50: UUID=x TYPE=\"$(cat fs)\""; }
blockdev() {
    case "$1" in
        --getro) cat ro ;;
        --setrw) echo rw >>events; echo 0 >ro ;;
        --setro) echo ro >>events; echo 1 >ro ;;
        *) exit 99 ;;
    esac
}
ls() {
    if [ "$1" = -ldn ]; then echo "drwx------ 2 0 0"; else command ls "$@"; fi
}
mount() {
    if [ "$2" = bind ]; then
        [ ! -e failbind ] || return 1
        echo "2 1 179:50 /openwrt-user $4 rw,nosuid,nodev,noexec - ext4 dev rw" >>mountinfo
    else
        [ ! -e failmount ] || return 1
        echo "1 0 179:50 / $6 rw,nosuid,nodev,noexec - ext4 dev rw" >>mountinfo
        if [ -e symlink ]; then ln -s / "$6/openwrt-user"; fi
    fi
}
umount() {
    if [ "$1" = ./mnt/user ]; then
        [ ! -e busy ] || return 1
    else
        if [ -L "$1/openwrt-user" ]; then unlink "$1/openwrt-user"; else rmdir "$1/openwrt-user"; fi
    fi
    awk -v p="$1" '$5 != p' mountinfo >new && mv new mountinfo
}
""" + script + '\n"$1"\n'

    def service(self, action, success=True):
        p = subprocess.run(['sh', '-c', self.script, 'test', action], cwd=self.root,
                           capture_output=True, text=True, timeout=5)
        self.assertEqual(p.returncode == 0, success, p.stderr)

    def test_start_stop(self):
        self.service('start')
        self.service('start')
        self.assertEqual((self.root / 'events').read_text().strip(), 'rw')
        self.assertEqual((self.root / 'mountinfo').read_text().split()[3:5],
                         ['/openwrt-user', './mnt/user'])
        (self.root / 'busy').touch()
        self.service('stop', False)
        self.assertEqual((self.root / 'ro').read_text().strip(), '0')
        (self.root / 'busy').unlink()
        self.service('stop')
        self.assertEqual((self.root / 'ro').read_text().strip(), '1')

    def test_failure_relocks(self):
        for flag in ('failmount', 'failbind', 'symlink'):
            (self.root / flag).touch()
            self.service('start', False)
            self.assertEqual((self.root / 'ro').read_text().strip(), '1')
            self.assertFalse((self.root / 'mountinfo').read_text().strip())
            (self.root / flag).unlink()

    def test_refuse_before_unlock(self):
        for name, bad in [('sys/start', '1'), ('sys/size', '2'), ('sys/uevent', 'PARTNAME=other'),
                          ('tmp/sysinfo/board_name', 'other'), ('fs', 'vfat'), ('ro', '0'),
                          ('mountinfo', '1 0 179:50 / /other rw'),
                          ('mountinfo', '1 0 1:1 / ./mnt/user rw')]:
            path = self.root / name
            original = path.read_text()
            path.write_text(bad + '\n')
            self.service('start', False)
            path.write_text(original)
        (self.root / 'mnt/user').mkdir()
        (self.root / 'mnt/user/.existing').touch()
        self.service('start', False)
        (self.root / 'mnt/user').rename(self.root / 'mnt/other')
        (self.root / 'mnt/user').symlink_to('other')
        self.service('start', False)
        self.assertFalse((self.root / 'events').read_text().strip())
