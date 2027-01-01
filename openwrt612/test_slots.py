"""The slot A steps against a simulated router: partitions are files, the bootloader follows the misc record."""
import hashlib
import os
from pathlib import Path
import subprocess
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
paths = {'/dev/mmcblk0': 'dev/mmcblk0', '/sys/class/block': 'sys', '/proc/cmdline': 'cmdline',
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
    break
else:
    (w/'dead').touch()
(w/'down').touch()
'''
TOOLS = {
    'ssh': SSH, 'reboot': REBOOT,
    'sleep': '#!/bin/sh\nexit 0\n',
    'ping': '#!/bin/sh\n[ -e "$W/down" ] && { rm "$W/down"; exit 1; }\n/bin/sleep 0.05\n',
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
	[ "$FAIL" = "${o##*/}" ] && { head -c 1000 > "$o"; exit 1; }
fi
exec $DD "$@"
''',
}


class Slots(unittest.TestCase):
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

    def step(self, name, ok=True, **env):
        r = subprocess.run(['bash', SCRIPT, self.w/'mac/system', name], env={**self.env, **env},
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode == 0, ok, r.stdout + r.stderr)
        return r.stdout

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


if __name__ == '__main__':
    unittest.main()
