"""Build synthetic Android DT tables and run the real upgrade guards offline."""
from pathlib import Path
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
    def test_bootargs(self):
        PAIR['check_tree'](image())
        for arg in ARGS.split():
            with self.subTest(missing=arg), self.assertRaises(SystemExit):
                PAIR['check_tree'](image(ARGS.replace(arg, '')))
        for arg in ['rdinit=/init panic=0', 'root=/dev/mmcblk0p41', 'init=/sbin/init',
                    'rw', 'meteor2_ramlog=1', 'panic=0', 'rdinit=/init', '--']:
            with self.subTest(extra=arg), self.assertRaises(SystemExit):
                PAIR['check_tree'](image(ARGS + ' ' + arg))

    def test_wrong_board_or_missing_node(self):
        for invalid in [image(board='other'), image(gps=False), image()[:2050]]:
            with self.assertRaises(SystemExit):
                PAIR['check_tree'](invalid)

    def test_all_wifi_modules(self):
        script = HERE / 'files/lib/upgrade/platform.sh'
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            old, new = root/'live', root/'upgrade'
            names = ('mt76.ko', 'mt76-connac-lib.ko', 'mt7915e.ko')
            for folder in (old, new):
                folder.mkdir()
                for name in names:
                    (folder/name).write_text(name)

            def matches():
                return subprocess.run(['sh', '-c', '. "$1"; tu_wifi_matches "$2" "$3"',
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


if __name__ == '__main__':
    unittest.main()
