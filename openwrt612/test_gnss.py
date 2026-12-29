"""Offline regression tests for the optional Meteor2 GNSS build."""
from pathlib import Path
import subprocess
import tempfile
import unittest

PORT = Path(__file__).resolve().parents[1] / 'kernel-port'
GNSS = PORT / 'gnss'


class TestGNSS(unittest.TestCase):
    def test_supply_is_not_a_copied_phandle(self):
        path = 'arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts'
        patch = (GNSS / 'kernel.patch').read_text().split('--- a/drivers/', 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            dts = Path(tmp) / path
            dts.parent.mkdir(parents=True)
            # scripts/prepare.sh adds the host USB include for PROFILE=openwrt.
            dts.write_text((PORT / 'backport' / path).read_text() +
                           '#include "mt6890-meteor2-usb.dtsi"\n')
            subprocess.run(['patch', '-p1', '--batch', '--fuzz=0'], cwd=tmp,
                           input=patch, text=True, check=True, capture_output=True)
            gps = dts.read_text().split('gps@18c00000 {', 1)[1].split('};', 1)[0]
            self.assertIn('memory-region = <&gps_mem>;', gps)
            self.assertNotIn('mtk-vcore-supply', gps)

    def test_readiness(self):
        # /dev/null is a character device on both CI systems.
        init = (GNSS / 'files/etc/init.d/fg360-gnss-driver').read_text()
        loader = (GNSS / 'files/usr/sbin/fg360-gnss-load').read_text()
        for dl, emi in ((False, False), (False, True), (True, False), (True, True)):
            with self.subTest(dl=dl, emi=emi):
                def mapped(s):
                    return (s.replace('/dev/gpsdl0', '/dev/null' if dl else '/nonexistent/dl')
                             .replace('/dev/gps_emi', '/dev/null' if emi else '/nonexistent/emi'))
                stubs = ('uname() { echo 6.12.122; }\n'
                         'procd_open_instance() { echo load; }\n'
                         'procd_set_param() { :; }\n'
                         'procd_close_instance() { :; }\n')
                output = subprocess.check_output(['sh', '-c', stubs + mapped(init) +
                                                  '\nstart_service'], text=True)
                self.assertEqual(output.strip(), '' if dl and emi else 'load')
                # Only test the bounded wait, never load a module on the host.
                wait = loader[loader.index('remaining=10'):]
                result = subprocess.run(['sh', '-c', 'sleep() { :; }\n' + mapped(wait)],
                                        capture_output=True, timeout=3)
                self.assertEqual(result.returncode, 0 if dl and emi else 1)

    def test_wait_for_late_confirmation(self):
        loader = (GNSS / 'files/usr/sbin/fg360-gnss-load').read_text()
        wait = loader.split('[ -d /sys/module/conninfra ]', 1)[0]
        self.assertNotIn('insmod', wait)
        wait = wait.replace('/etc/bootguard.deadline', './deadline')
        wait = wait.replace('/tmp/bootguard.ok', './ok')
        stub = """
set -- --wait
uname() { echo 6.12.122; }
now=0
sleep() {
    now=$((now+$1))
    echo "$now" >elapsed
    if [ "$now" = 220 ]; then touch ok; fi
}
"""
        for deadline, elapsed, rc in ((None, 220, 0), ('300', 220, 0),
                                      ('100', 100, 1), ('bad', 220, 0)):
            with self.subTest(deadline=deadline), tempfile.TemporaryDirectory() as d:
                if deadline is not None:
                    Path(d, 'deadline').write_text(deadline)
                result = subprocess.run(['sh', '-c', stub + wait], cwd=d, timeout=5)
                self.assertEqual(result.returncode, rc)
                self.assertEqual(int(Path(d, 'elapsed').read_text()), elapsed)
