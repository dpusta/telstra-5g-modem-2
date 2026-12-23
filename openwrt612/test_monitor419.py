"""The 4.19 image's connection monitor: which failures make it end the session, and when."""
from pathlib import Path
import subprocess
import tempfile
import unittest

MONITOR = Path(__file__).resolve().parents[1] / 'full/hw/usr/sbin/telstra-monitor'
STUBS = """
state() { echo 4; }
sigs() { echo s; }
telstra_cli() { echo "$reg"; }
ip() { [ -z "$addr" ] || echo "    inet 192.0.2.2/32 scope global ccmni1"; }
ping() { [ "$reply" = 1 ]; }
t=0; reg=MIPC_NW_REGISTER_STATE_HOME; addr=1; reply=1
sleep() {
	t=$((t + $1))
	event
	[ "$t" -lt 7200 ]
}
trap 'echo "$t"' EXIT
set -- ccmni1
"""


class Monitor(unittest.TestCase):
    def run_for(self, event, flags='0x81'):
        """Seconds until the monitor ends the session, 7200 if it never does."""
        with tempfile.TemporaryDirectory() as tmp:
            net = Path(tmp) / 'net/ccmni1'
            (net / 'statistics').mkdir(parents=True)
            (net / 'flags').write_text(flags + '\n')
            (net / 'statistics/rx_packets').write_text('20\n')
            (Path(tmp) / 'sigs').write_text('s\n')
            text = MONITOR.read_text()
            for old, new in (('/sys/class/net', tmp + '/net'), ('/usr/sbin/telstra-state', 'state'),
                             ('/usr/sbin/telstra-sigs', 'sigs'), ('/tmp/telstra/sigs', tmp + '/sigs'),
                             ('/etc/init.d/telstra-modem stop', 'echo off'), ('telstra-cli', 'telstra_cli')):
                self.assertIn(old, text)
                text = text.replace(old, new)
            script = f'net={net}\nevent() {{ {event}; }}\n' + STUBS + text
            out = subprocess.run(['sh', '-c', script], text=True, capture_output=True).stdout
            return int(out.split()[-1])

    def test_stays_connected(self):
        self.assertEqual(self.run_for(':'), 7200)
        # a network that never answers pings, and one that lost its address for one check
        self.assertEqual(self.run_for('reply=0'), 7200)
        self.assertEqual(self.run_for('addr=1; [ "$t" != 600 ] || addr='), 7200)
        # no answers, but packets keep coming in
        self.assertEqual(self.run_for('[ "$t" -lt 600 ] || { reply=0; echo $t > $net/statistics/rx_packets; }'), 7200)

    def test_reconnects(self):
        # the network ended the session: interface down, no address, still registered (issue 4)
        down = '[ "$t" -lt 600 ] || { addr=; echo 0x80 > $net/flags; }'
        self.assertEqual(self.run_for(down), 620)
        self.assertEqual(self.run_for('[ "$t" -lt 600 ] || addr='), 620)
        # everything looks connected, but nothing answers any more
        self.assertLessEqual(self.run_for('[ "$t" -lt 610 ] || reply=0'), 740)
        self.assertLessEqual(self.run_for('[ "$t" -lt 600 ] || reg=MIPC_NW_REGISTER_STATE_SEARCHING'), 740)


if __name__ == '__main__':
    unittest.main()
