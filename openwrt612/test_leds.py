"""Run one LED loop against fake sysfs, hostapd and a connected mobile WAN."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = (Path(__file__).parent / 'files/usr/sbin/telstra-leds').read_text()
MOCK = """
ubus() {
    echo "$*" >>calls
    case "$*" in
        *network.interface.wan*) echo true ;;
        *list*) echo "$objects" ;;
        *hostapd.ap1*) echo ENABLED ;;
        *) echo DISABLED ;;
    esac
}
jsonfilter() { cat; }
sleep() { exit 0; }
"""


class StatusLEDs(unittest.TestCase):
    def run_loop(self, objects, dark=False):
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            for name in ('internet:single', 'wifi:green', 'status:green', 'signal:red'):
                led = folder / 'leds' / name
                led.mkdir(parents=True)
                (led / 'brightness').write_text('255')
            if dark:
                (folder / 'dark').touch()
            script = SCRIPT.replace('/sys/class/leds', 'leds').replace(
                '/tmp/telstra/leds_off', 'dark').replace('/usr/sbin/telstra-at', './no-at')
            run = subprocess.run(['sh', '-xc', MOCK + 'objects=$1\n' + script, 'test', objects],
                                 cwd=work, capture_output=True, text=True, timeout=5, check=True)
            if dark:
                self.assertNotIn('echo 255', run.stderr)
                self.assertFalse((folder / 'calls').exists())
                for led in folder.glob('leds/*/brightness'):
                    self.assertEqual(int(led.read_text()), 0)
            return int((folder / 'leds/wifi:green/brightness').read_text())

    def test_dark(self):
        self.run_loop('hostapd.ap1', dark=True)

    def test_ap_state(self):
        self.assertEqual(self.run_loop(''), 0)
        self.assertEqual(self.run_loop('hostapd.ap0'), 0)
        self.assertEqual(self.run_loop('hostapd.ap0 hostapd.ap1'), 255)
