"""The slot steps against a simulated router: partitions are files, the bootloader follows the misc record."""
import hashlib
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'upgrade/slotA-trial-mac.sh'
MAGIC = '0041423000000000'
COMMITTED = MAGIC + '0f0201010e020101'
ORIGINAL = MAGIC + '0e0201010f020101'
USED_UP = MAGIC + '000000000f020101'
NAMES = {1: 'misc', 26: 'boot_a', 28: 'rootfs_a', 39: 'boot_b', 41: 'rootfs_b'}

SSH = r'''#!/usr/bin/env python3
import os, re, sys
w = os.environ['W']
paths = {'/dev/mmcblk0': 'dev/mmcblk0', '/sys/class/block': 'sys', '/proc/cmdline': 'cmdline', '/proc/mounts': 'mounts',
         '/etc/': 'etc/', '/tmp/': 'tmp/'}
cmd = re.sub('|'.join(map(re.escape, paths)), lambda m: f'{w}/{paths[m[0]]}', sys.argv[-1])
os.execvp('sh', ['sh', '-c', cmd])
'''
# priority, tries, success of both slots; a slot marked successful is started without counting
REBOOT = r'''#!/usr/bin/env python3
import os
from pathlib import Path
w = Path(os.environ['W']); misc = w/'dev/mmcblk0p1'
for f in (w/'tmp').glob('*'): f.unlink()
marks = (w/'marks').exists()
for _ in range(9):
    d = bytearray(misc.read_bytes()); a, b = 2056, 2060
    slot, other, name = (a, b, 'a') if d[a] > d[b] else (b, a, 'b')
    if not d[slot+2]:
        if d[slot+1]: d[slot+1] -= 1
        else: d[slot:slot+4] = bytes(4); d[other] = 15
        misc.write_bytes(d)
        if not d[slot]: continue
    kernel = (w/'dev'/('mmcblk0p26' if name == 'a' else 'mmcblk0p39')).read_bytes()
    if b'BROKEN' in kernel or not kernel.endswith(b'END'): continue
    (w/'cmdline').write_text(f"x bootslot={name} root=/dev/mmcblk0p{28 if name == 'a' else 41}\n")
    if (w/'healthy').exists(): (w/'tmp/bootguard.ok').touch()
    if marks and name == 'b': d[slot+2] = 1; misc.write_bytes(d)
    break
else:
    (w/'dead').touch()
(w/'down').touch()
'''
TOOLS = {
    'ssh': SSH, 'reboot': REBOOT,
    'sleep': '#!/bin/sh\nexit 0\n',
    # slot B's system: a stock one has the start script that marks the running slot
    'mount': '''#!/bin/sh
[ "$*" = "-t squashfs -o ro $W/dev/mmcblk0p41 $W/tmp/slotb" ] && ! grep -q UNREADABLE "$W/dev/mmcblk0p41" || exit 1
mkdir -p "$W/tmp/slotb/etc/rc.d"; grep -q zmtk "$W/dev/mmcblk0p41" && ln -s ../init.d/x "$W/tmp/slotb/etc/rc.d/S99zmtk_boot_done"; exit 0
''',
    'umount': '#!/bin/sh\nrm -r "$1/etc"\n',
    'ping': '#!/bin/sh\n[ -e "$W/down" ] && { rm "$W/down"; exit 1; }\n/bin/sleep 0.05\n',
    # macOS zcat only reads .Z files
    'zcat': '#!/bin/sh\nexec gzip -dc "$@"\n',
    # the 6 bytes of the test system stand for a full image
    'wc': '#!/bin/sh\nn=$(/usr/bin/wc "$@")\n[ "$(echo $n)" = 6 ] && echo 268435456 || echo "$n"\n',
    'uname': '#!/bin/sh\ngrep -q bootslot=a "$W/cmdline" && echo 6.12.122 || echo 4.19.190\n',
    # a read-only disk makes its partitions read-only
    'blockdev': '''#!/bin/sh
s=$W/sys/${2##*/}
case $1 in --setro) echo 1 > $s/ro;; --setrw) echo 0 > $s/ro;; --getsize64) echo $(($(cat $s/size) * 512));; esac
''',
    'dd': '''#!/bin/sh
for a; do shift
	case $a in iflag=direct|oflag=direct) continue;; of=*mmcblk0*) o=${a#of=};; esac
	set -- "$@" "$a"
done
if [ -n "$o" ]; then
	[ "$(cat $W/sys/mmcblk0/ro $W/sys/${o##*/}/ro | tr -d '\\n')" = 00 ] || exit 1
	echo "${o##*/}" >> $W/writes
	[ "$FAIL" = "${o##*/}" ] && { head -c 3 > "$o"; exit 1; }
fi
exec $DD "$@"
''',
}


class Router(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.w = w = Path(tmp.name)
        for d in ('bin', 'dev', 'sys/mmcblk0', 'tmp', 'etc', 'mac'):
            (w/d).mkdir(parents=True)
        for name, text in TOOLS.items():
            (w/'bin'/name).write_text(text)
            (w/'bin'/name).chmod(0o755)
        (w/'sys/mmcblk0/ro').write_text('0\n')
        for n, name in NAMES.items():
            s = w/f'sys/mmcblk0p{n}'
            s.mkdir()
            (s/'uevent').write_text(f'PARTNAME={name}\n')
            (s/'ro').write_text('1\n')
            (s/'size').write_text({'misc': '1024', 'boot': '65536', 'root': '524288'}[name[:4]])
        (w/'mounts').write_text('/dev/mmcblk0p28 / squashfs ro 0 0\n')
        (w/'etc/openwrt_release').touch()
        (w/'etc/telstra-image').write_text('612-1\n')
        (w/'healthy').touch()
        self.old, self.new, self.stock = (b'ANDROID!' + k * 40000 + b'END' for k in (b'old', b'new', b'4.19'))
        for name, data in (('system', b'system'), ('boot-612-1.img', self.old), ('boot-612-2.img', self.new)):
            (w/'mac'/name).write_bytes(data)
            (w/'mac'/(name + '.sha256')).write_text(hashlib.sha256(data).hexdigest() + '\n')
        self.part(26).write_bytes(self.old)
        self.part(39).write_bytes(self.stock)
        self.env = {**os.environ, 'W': str(w), 'PATH': f'{w}/bin:' + os.environ['PATH'],
                    'DD': subprocess.check_output(['sh', '-c', 'command -v dd'], text=True).strip()}
        self.env.pop('LK_SLOT_ROOT', None)
        self.start(COMMITTED)

    def part(self, n):
        return self.w/f'dev/mmcblk0p{n}'

    def start(self, record):
        self.part(1).write_bytes(bytes(2048) + bytes.fromhex(record) + bytes(6128))
        self.reboot()

    def reboot(self):
        subprocess.run([self.w/'bin/reboot'], env=self.env, check=True)
        (self.w/'down').unlink()
        (self.w/'writes').write_text('')

    def record(self):
        return self.part(1).read_bytes()[2048:2064].hex()

    def slot(self):
        return 'dead' if (self.w/'dead').exists() else (self.w/'cmdline').read_text().split('bootslot=')[1][0]

    def step(self, name, ok=True, image=None, cwd=None, **env):
        r = subprocess.run(['bash', SCRIPT, image or self.w/'mac/system', name], env={**self.env, **env}, cwd=cwd,
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode == 0, ok, r.stdout + r.stderr)
        return r.stdout


class Slots(Router):
    def live(self, ok=True, **env):
        return self.step('live', ok, BOOT=str(self.w/'mac/boot-612-2.img'), **env)

    def test_ping_waits_a_second(self):
        line = next(x for x in SCRIPT.read_text().splitlines() if x.startswith('PW='))
        for system, wait in ('Darwin', '1000'), ('Linux', '1'):
            p = subprocess.run(['bash', '-c', f'uname() {{ echo {system}; }}\n{line}\necho $PW'], text=True, capture_output=True)
            self.assertEqual(p.stdout.strip(), wait)

    def test_live(self):
        self.assertIn('bootslot=a', self.live())
        self.assertEqual(self.part(26).read_bytes(), self.new)
        self.assertEqual(self.record(), MAGIC + '0f0000000e020101')
        self.step('commit')
        self.assertEqual(self.record(), COMMITTED)
        self.reboot()
        self.assertEqual(self.slot(), 'a')

    def test_live_failed_write_falls_back(self):
        out = self.live(ok=False, FAIL='mmcblk0p26')
        self.assertIn('Run back, then kernel-restore', out)
        # the running system lives on this disk and must stay writable
        self.assertEqual((self.w/'sys/mmcblk0/ro').read_text(), '0\n')
        self.reboot()
        self.assertEqual(self.slot(), 'b')
        self.assertEqual(self.part(39).read_bytes(), self.stock)

    def test_live_failed_write_can_be_repaired(self):
        self.live(ok=False, FAIL='mmcblk0p26')
        self.step('back')
        self.assertEqual((self.slot(), self.record()), ('b', ORIGINAL))
        self.step('kernel-restore')
        self.assertEqual(self.part(26).read_bytes(), self.stock)

    def test_live_failed_record_touches_no_kernel(self):
        self.live(ok=False, FAIL='mmcblk0p1')
        self.assertEqual(self.part(26).read_bytes(), self.old)
        self.assertNotIn('mmcblk0p26', (self.w/'writes').read_text())

    def test_kernel_restore_needs_slot_b(self):
        self.step('kernel-restore', ok=False)
        self.assertEqual((self.w/'writes').read_text(), '')
        self.start(ORIGINAL)
        (self.w/'sys/mmcblk0p26/uevent').write_text('PARTNAME=nvram\n')
        self.step('kernel-restore', ok=False)
        self.assertEqual((self.w/'writes').read_text(), '')

    def test_kernel_restore_refuses_a_slot_b_kernel(self):
        self.start(ORIGINAL)
        self.part(39).write_bytes(b'ANDROID! ro root=/dev/mmcblk0p41 END')
        self.assertIn('cannot start slot A', self.step('kernel-restore', ok=False))
        self.assertEqual((self.w/'writes').read_text(), '')

    def test_to_a(self):
        self.start(ORIGINAL)
        self.assertEqual(self.slot(), 'b')
        self.step('to-a')
        self.assertEqual((self.slot(), self.record()), ('a', COMMITTED))

    def test_to_a_unhealthy_is_not_permanent(self):
        self.start(ORIGINAL)
        (self.w/'healthy').unlink()
        self.assertIn('not healthy', self.step('to-a', ok=False))
        self.reboot()
        self.assertEqual((self.slot(), self.record()), ('b', USED_UP))

    def test_to_a_broken_kernel_falls_back(self):
        self.start(ORIGINAL)
        self.part(26).write_bytes(b'ANDROID!BROKEN')
        self.assertIn('fell back', self.step('to-a', ok=False))
        self.assertEqual((self.slot(), self.record()), ('b', USED_UP))

    def test_back(self):
        self.step('back')
        self.assertEqual((self.slot(), self.record()), ('b', ORIGINAL))

    def test_misc_is_checked_before_writing(self):
        for record, name in ((MAGIC + '0f0201010e030000', 'misc'), ('00' * 16, 'misc'), (COMMITTED, 'para')):
            self.part(1).write_bytes(bytes(2048) + bytes.fromhex(record) + bytes(6128))
            (self.w/'sys/mmcblk0p1/uevent').write_text(f'PARTNAME={name}\n')
            self.step('back', ok=False)
            self.assertEqual((self.record(), (self.w/'writes').read_text()), (record, ''))

class SlotB(Router):
    """A router that keeps its system in slot A and gets the new one in slot B."""
    # a stock router: slot B never marked as bootable, last byte of slot A zero
    STOCK = MAGIC + '0f02010000000000'
    TRIAL = MAGIC + '0e0201000f000000'

    def setUp(self):
        super().setUp()
        pair = runpy.run_path(str(Path(__file__).with_name('test_pair.py')))
        args = pair['ARGS']
        self.boot_b = pair['image'](args.replace('p28', 'p41')) + b'END'
        for name, data in (('boot-b.img', self.boot_b), ('boot-a.img', pair['image'](args) + b'END')):
            (self.w/'mac'/name).write_bytes(data)
            (self.w/'mac'/(name + '.sha256')).write_text(hashlib.sha256(data).hexdigest() + '\n')
        self.part(28).write_bytes(b'hsqs stock a')
        self.part(41).write_bytes(b'hsqs stock b')
        self.start(self.STOCK)

    def writes(self):
        return (self.w/'writes').read_text().split()

    def b(self, name, ok=True, boot='boot-b.img', **env):
        return self.step(name, ok, BOOT=str(self.w/'mac'/boot), **env)

    def unchanged_a(self):
        self.assertEqual((self.part(26).read_bytes(), self.part(28).read_bytes()), (self.old, b'hsqs stock a'))

    def test_shared_boot_image_requires_opt_in(self):
        pair = runpy.run_path(str(Path(__file__).with_name('test_pair.py')))
        shared = pair['image'](pair['ARGS'].replace('p28', 'p32')) + b'END'
        path = self.w/'mac/shared.img'
        path.write_bytes(shared)
        path.with_suffix('.img.sha256').write_text(hashlib.sha256(shared).hexdigest() + '\n')
        self.b('b-install', False, path.name)
        self.b('b-install', False, path.name, LK_SLOT_ROOT='invalid')
        self.b('b-install', False, 'boot-a.img', LK_SLOT_ROOT='1')
        self.assertEqual((self.writes(), self.record()), ([], self.STOCK))
        self.b('b-install', boot=path.name, LK_SLOT_ROOT='1')
        self.assertEqual(self.part(39).read_bytes(), shared)
        self.b('b-trial', boot=path.name, LK_SLOT_ROOT='1')
        self.assertEqual((self.slot(), self.record()), ('b', self.TRIAL))
        self.unchanged_a()

    def test_install_trial_commit_back(self):
        self.b('b-install')
        self.assertEqual((self.writes(), self.record()), (['mmcblk0p41', 'mmcblk0p39'], self.STOCK))
        self.assertEqual((self.part(39).read_bytes(), self.part(41).read_bytes()), (self.boot_b, b'system'))
        saved = {f.name: f for f in (self.w/'mac').glob('slotA-results-*/old-*.img')}
        self.assertEqual(saved['old-boot_b-PRIVATE.img'].read_bytes(), self.stock)
        self.assertEqual(saved['old-rootfs_b-PRIVATE.img'].read_bytes(), b'hsqs stock b')
        self.assertEqual(saved['old-rootfs_b-PRIVATE.img'].stat().st_mode & 0o77, 0)
        self.b('b-trial')
        self.assertEqual((self.slot(), self.record()), ('b', self.TRIAL))
        self.step('b-commit')
        self.assertEqual(self.record(), MAGIC + '0e0201000f020101')
        self.reboot()
        self.assertEqual(self.slot(), 'b')
        self.step('b-back')
        self.assertEqual((self.slot(), self.record()), ('a', MAGIC + '0f0201000e020101'))
        self.unchanged_a()

    def test_restore(self):
        for record in (COMMITTED, self.STOCK):
            with self.subTest(record):
                for d in (self.w/'mac').glob('slotA-results-*'):
                    shutil.rmtree(d)
                self.part(39).write_bytes(self.stock)
                self.part(41).write_bytes(b'hsqs 8')
                self.start(record)
                self.b('b-install')
                saved = next((self.w/'mac').glob('slotA-results-*/old-boot_b-PRIVATE.img')).parent
                def restore(ok=True, **env):
                    return self.step('b-restore', ok, image=saved/'old-rootfs_b-PRIVATE.img',
                                     BOOT=str(saved/'old-boot_b-PRIVATE.img'), **env)
                off = self.record()
                restore(ok=False, FAIL='mmcblk0p39')
                self.assertEqual(self.record(), off)
                restore()
                self.assertEqual((self.part(39).read_bytes(), self.part(41).read_bytes(), self.record()),
                                 (self.stock, b'hsqs 8', record))
                (saved/'old-record-b.txt').write_text('0f020101')
                self.reboot()
                restore(ok=False)
                self.assertEqual(self.writes(), [])
        self.unchanged_a()

    def test_trial_returns_to_a_without_commit(self):
        self.b('b-install')
        (self.w/'healthy').unlink()
        self.b('b-trial')
        self.step('b-commit', ok=False)
        self.assertEqual(self.record(), self.TRIAL)
        self.reboot()
        self.assertEqual((self.slot(), self.record()), ('a', self.STOCK))

    def test_broken_kernel_returns_to_a(self):
        data = self.boot_b + b'BROKEN'
        (self.w/'mac/boot-b.img').write_bytes(data)
        (self.w/'mac/boot-b.img.sha256').write_text(hashlib.sha256(data).hexdigest() + '\n')
        self.b('b-install')
        self.assertIn('fell back', self.b('b-trial', ok=False))
        self.assertEqual((self.slot(), self.record()), ('a', self.STOCK))
        self.unchanged_a()

    def test_back_from_trial_leaves_b_off(self):
        self.b('b-install')
        self.b('b-trial')
        self.step('b-back')
        self.assertEqual((self.slot(), self.record()), ('a', self.STOCK))

    def test_valid_slot_b_is_switched_off_first(self):
        self.start(COMMITTED)
        for bad, written in (('mmcblk0p41', ['mmcblk0p1', 'mmcblk0p41']),
                             ('mmcblk0p39', ['mmcblk0p1', 'mmcblk0p41', 'mmcblk0p39'])):
            with self.subTest(bad=bad):
                self.start(COMMITTED)
                self.b('b-install', ok=False, FAIL=bad)
                self.assertEqual((self.writes(), self.record()), (written, MAGIC + '0f02010100000000'))
                self.reboot()
                self.assertEqual(self.slot(), 'a')
        self.start(COMMITTED)
        self.b('b-install', ok=False, FAIL='mmcblk0p1')
        self.assertEqual(set(self.writes()), {'mmcblk0p1'})
        self.unchanged_a()

    def test_install_refuses(self):
        def refused(why, **kw):
            with self.subTest(why):
                self.assertIn(why, self.b('b-install', ok=False, **kw))
                self.assertEqual(self.writes(), [])
        refused('not a boot image for slot B', boot='boot-a.img')
        for mount in ('/dev/mmcblk0p41 /mnt/mmcblk0p41 squashfs ro 0 0\n', '/dev/mmcblk0p39 /x ext4 rw 0 0\n'):
            (self.w/'mounts').write_text(mount)
            refused('in use')
        (self.w/'mounts').unlink()
        refused('in use')
        (self.w/'mounts').touch()
        (self.w/'sys/mmcblk0p41/uevent').write_text('PARTNAME=nvram\n')
        refused('unexpected partitions')
        for record in ('0f02000000000000', '0f0201000f020101', '0f02010003030000', '0000000000000000'):
            self.part(1).write_bytes(bytes(2048) + bytes.fromhex(MAGIC + record) + bytes(6128))
            refused('not first in line')
        self.start(ORIGINAL)
        refused('not running from slot A')

    def test_trial_needs_the_installed_images(self):
        self.assertIn('run b-install first', self.b('b-trial', ok=False))
        self.assertEqual(self.writes(), [])

    def test_dry_run(self):
        self.b('b-install', DRYRUN='1')
        self.step('b-test', DRYRUN='1')
        self.assertEqual(self.writes(), [])

    def test_fallback_test(self):
        for record in (self.STOCK, COMMITTED):
            with self.subTest(record):
                self.start(record)
                out = self.step('b-test')
                self.assertIn('from slot B to slot A by itself', out)
                self.assertEqual((self.slot(), self.record(), set(self.writes())), ('a', record, {'mmcblk0p1'}))
        self.unchanged_a()

    @unittest.skipUnless(shutil.which('perl'), 'needs perl')
    def test_no_image_needed(self):
        # an older Mac has no timeout command
        old = self.w/'old-mac'
        old.mkdir()
        for d in ('/bin', '/usr/bin'):
            for f in Path(d).iterdir():
                if f.name != 'timeout' and not (old/f.name).exists():
                    (old/f.name).symlink_to(f)
        if not (old/'python3').exists():
            (old/'python3').symlink_to(sys.executable)
        path = f'{self.w}/bin:{old}'
        self.assertIsNone(shutil.which('timeout', path=path))
        out = self.step('b-test', image='-', cwd=self.w, PATH=path)
        self.assertIn('from slot B to slot A by itself', out)
        self.assertEqual(self.record(), self.STOCK)
        self.reboot()
        for step in ('b-install', 'b-trial', 'b-restore', 'prepare', 'kernel', 'live'):
            self.assertIn('image or its .sha256 missing', self.step(step, ok=False, image='-', cwd=self.w))
        self.assertEqual(self.writes(), [])

    def test_fallback_test_refuses_a_stock_slot_b(self):
        for system, message in ((b'hsqs zmtk', 'holds a stock system'), (b'hsqs UNREADABLE', 'could not read')):
            self.part(41).write_bytes(system)
            self.assertIn(message, self.step('b-test', ok=False))
            self.assertEqual((self.writes(), self.record(), list((self.w/'tmp').glob('slotb'))), ([], self.STOCK, []))

    def test_fallback_test_when_slot_b_marks_itself(self):
        (self.w/'marks').touch()
        self.assertIn('no automatic return', self.step('b-test', ok=False))
        self.assertEqual((self.slot(), self.record()), ('a', self.STOCK))

    def test_fallback_test_with_a_dead_slot_b(self):
        self.part(39).write_bytes(b'ANDROID!BROKEN')
        self.start(COMMITTED)
        self.assertIn('was not seen running', self.step('b-test', ok=False))
        self.assertEqual((self.slot(), self.record()), ('a', MAGIC + '0f02010100000000'))
        self.part(39).write_bytes(b'nothing')
        self.start(COMMITTED)
        self.step('b-test', ok=False)
        self.assertEqual(self.writes(), [])


if __name__ == '__main__':
    unittest.main()
