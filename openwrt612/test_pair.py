"""Build synthetic Android DT tables and run the real upgrade guards offline."""
from pathlib import Path
import gzip
import runpy
import struct
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
PAIR = runpy.run_path(str(HERE / 'check-pair.py'))
BOOT = PAIR['BOOT']
ARGS = 'root=/dev/mmcblk0p28 rootfstype=squashfs ro rootwait init=/etc/preinit panic=10'


def image(args=ARGS, board='telstra,meteor2', gps=True):
    gps_node = 'gps-reserve-memory {};' if gps else ''
    dts = '''/dts-v1/;
    / {
        compatible = "%s", "mediatek,mt6890";
        model = "telstra,meteor2";
        chosen { bootargs = "%s"; };
        memory {};
        reserved-memory {
            %s
            wocpu0_emi@50000000 {};
            wocpu1_emi@50040000 {};
            wocpu_data@50100000 {};
        };
    };''' % (board, args, gps_node)
    dtb = subprocess.check_output(['dtc', '-q', '-q', '-I', 'dts', '-O', 'dtb'], input=dts.encode())
    table = BOOT['dt_table_build']((0,) * 8, (0,) * 8, dtb)
    header = bytearray(2048)
    header[:8] = b'ANDROID!'
    struct.pack_into('<II', header, 36, 2048, 2)
    return BOOT['build'](header, b'kernel', table)


class Pair(unittest.TestCase):
    def test_band_permissions_in_squashfs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / 'root'
            tools = [root / folder / 'telstra-bands' for folder in ('usr/sbin', 'usr/libexec/telstra')]
            for tool in tools:
                tool.parent.mkdir(parents=True)
                tool.write_text('test')
                tool.chmod(0o755)
            for i, bad in enumerate([None, *tools]):
                if bad:
                    bad.chmod(0o644)
                image_file = Path(tmp) / str(i)
                subprocess.run(['mksquashfs', root, image_file, '-quiet', '-no-progress'], check=True)
                if bad:
                    with self.assertRaisesRegex(SystemExit, 'non-executable'):
                        PAIR['check_band_tools'](image_file)
                    bad.chmod(0o755)
                else:
                    PAIR['check_band_tools'](image_file)
        self.assertTrue((HERE / 'files/usr/sbin/telstra-bands').stat().st_mode & 0o100)

    def test_alignment(self):
        image = struct.pack('<IIQQQ24x4sI', 0xd503201f, 0x1400000f, 0,
                            0x200000, 10, b'ARMd', 0) + b'kernel'
        wrapped = BOOT['aligned_image'](image)
        branch, _, offset, size = struct.unpack_from('<IIQQ', wrapped)
        self.assertEqual(branch >> 26, 5)
        jump = (branch & 0x3ffffff) * 4
        self.assertEqual(0x40080000 + jump, 0x40200000)
        self.assertEqual(offset, 0x80000)
        self.assertEqual(size, jump + 0x200000)
        self.assertEqual(wrapped[jump:], image)
        self.assertEqual(gzip.decompress(BOOT['raw_kernel'](wrapped)[0]), wrapped)
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / 'Image'
            src.write_bytes(image)
            check = PAIR['native_image']
            self.assertEqual(check(wrapped, src), image)
            self.assertEqual(check(image, src), image)
            for i in [0, 3, 16, 512, jump, len(wrapped)-1]:
                damaged = bytearray(wrapped)
                damaged[i] ^= 1
                with self.subTest(byte=i), self.assertRaises(SystemExit):
                    check(damaged, src)
        for pos, value in [(0, 0), (8, 0x80000), (16, 64), (16, 0x2680001)]:
            bad = bytearray(image)
            struct.pack_into('<Q', bad, pos, value)
            with self.subTest(pos=pos, value=value), self.assertRaises(SystemExit):
                BOOT['aligned_image'](bad)
        with self.assertRaises(SystemExit):
            BOOT['aligned_image'](wrapped)

    def test_bootargs(self):
        PAIR['check_tree'](image())
        for arg in ARGS.split():
            with self.subTest(missing=arg), self.assertRaises(SystemExit):
                PAIR['check_tree'](image(ARGS.replace(arg, '')))
        for arg in ['rdinit=/init panic=0', 'root=/dev/mmcblk0p41', 'init=/sbin/init',
                    'rw', 'meteor2_ramlog=1', 'panic=0', 'rdinit=/init', '--']:
            with self.subTest(extra=arg), self.assertRaises(SystemExit):
                PAIR['check_tree'](image(ARGS + ' ' + arg))

    def test_slot_b(self):
        def tree(boot):
            return BOOT['dt_table_parse'](BOOT['parse'](boot)['dtb'])[1][0][1]
        a, b = ARGS, ARGS.replace('p28', 'p41')
        PAIR['check_tree'](image(b), 'b')
        for args, slot in ((a, 'b'), (b, 'a')):
            with self.subTest(slot=slot), self.assertRaisesRegex(SystemExit, 'for slot ' + slot.upper()):
                PAIR['check_tree'](image(args), slot)
        self.assertEqual(BOOT['slot_b_tree'](tree(image(a))), tree(image(b)))
        for args in (b, a + ' root=/dev/mmcblk0p28', a.replace('p28', 'p2'), a.replace('p28', 'p281'), 'ro'):
            with self.subTest(args=args), self.assertRaises(SystemExit):
                BOOT['slot_b_tree'](tree(image(args)))

    def test_lk_slot_root(self):
        args = ARGS.replace('p28', 'p32')
        shared = image(args)
        for slot in ('a', 'b'):
            PAIR['check_tree'](shared, slot, lk_slot_root=True)
            with self.assertRaises(SystemExit):
                PAIR['check_tree'](shared, slot)
            for bad in (ARGS, ARGS.replace('p28', 'p41'), args + ' bootslot=a',
                        args + ' root=/dev/mmcblk0p32', args + ' root=/dev/mmcblk0p41',
                        'other=/dev/mmcblk0p32 ' + args, args.replace('p32', 'p320')):
                with self.subTest(slot=slot, args=bad), self.assertRaises(SystemExit):
                    PAIR['check_tree'](image(bad), slot, lk_slot_root=True)

    def test_wrong_board_or_missing_node(self):
        for invalid in [image(board='other'), image(gps=False), image()[:2050]]:
            with self.assertRaises(SystemExit):
                PAIR['check_tree'](invalid)

    def test_backport_files_in_builtin_rootfs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)/'root'
            folder = root/'lib/modules/6.12.122'
            folder.mkdir(parents=True)
            blob = Path(tmp)/'test.squashfs'
            for module in ('mt76', 'compat', 'cfg80211', 'mac80211'):
                path = folder/(module + '.ko')
                path.write_bytes(b'x')
                subprocess.run(['mksquashfs', root, blob, '-noappend', '-quiet', '-no-progress',
                                '-processors', '1'], check=True)
                if module == 'mt76':
                    self.assertEqual(PAIR['backports'](blob, []), [])
                else:
                    with self.subTest(module=module), self.assertRaises(SystemExit):
                        PAIR['backports'](blob, [])
                path.unlink()

    def test_all_base_modules(self):
        script = HERE / 'files/lib/upgrade/platform.sh'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            old, new = root/'live', root/'upgrade'
            names = ('mt76.ko', 'mt76-connac-lib.ko', 'mt7915e.ko', 'nft_flow_offload.ko')
            for folder in (old, new):
                folder.mkdir()
                for name in names:
                    (folder/name).write_text(name)

            def matches():
                return subprocess.run(['sh', '-c', '. "$1"; tu_modules_match "$2" "$3"',
                                       'test', script, old, new]).returncode == 0

            self.assertTrue(matches())
            for name in names:
                for folder in (old, new):
                    with self.subTest(module=name, folder=folder.name):
                        file = folder/name
                        file.write_text('other build')
                        self.assertFalse(matches())
                        file.write_bytes(b'')
                        self.assertFalse(matches())
                        file.unlink()
                        self.assertFalse(matches())
                        file.write_text(name)
            self.assertTrue(matches())
            for folder in (old, new):
                (folder/'nft_flow_offload.ko').unlink()
            self.assertTrue(matches())  # built into both kernels

            stack = ('compat.ko', 'cfg80211.ko', 'mac80211.ko')
            for name in stack:
                for folder in (old, new):
                    with self.subTest(extra=name, folder=folder.name):
                        (folder/name).write_text(name)
                        self.assertFalse(matches())
                        (folder/name).unlink()
            self.assertTrue(matches())
            for name in stack:
                (new/name).write_text(name)
            self.assertFalse(matches())
            for name in stack:
                (old/name).write_text(name)
            self.assertTrue(matches())
            for name in stack:
                for folder in (old, new):
                    with self.subTest(backport=name, folder=folder.name):
                        (folder/name).unlink()
                        self.assertFalse(matches())
                        (folder/name).write_bytes(b'changed')
                        self.assertFalse(matches())
                        (folder/name).write_text(name)
            self.assertTrue(matches())


if __name__ == '__main__':
    unittest.main()
