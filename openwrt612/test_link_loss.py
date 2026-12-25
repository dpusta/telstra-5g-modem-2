"""Run the real monitor on synthetic link samples, before the first ICMP probe."""
from pathlib import Path
import tempfile
import subprocess
import unittest

FILES = Path(__file__).parent / 'files'

class LinkLoss(unittest.TestCase):
    def run_monitor(self, samples):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d/'ccmni1').mkdir()
            health = (FILES/'usr/libexec/telstra/health.sh').read_text()
            monitor = (FILES/'usr/sbin/telstra-monitor').read_text()
            monitor = monitor.replace('. /usr/libexec/telstra/health.sh', health)
            monitor = monitor.replace('/sys/class/net/', './').replace('/usr/sbin/telstra-state', 'echo 4')
            script = """
sleep() {
    read -r sample || return 1
    if [ "$sample" = down ]; then echo 0; else echo 1; fi >ccmni1/carrier
}
ip() {
    case "$sample" in
      missing) return 0 ;;
      unknown) return 1 ;;
      v6) echo '3: ccmni1 inet6 2001:db8::1/64 scope global' ;;
      *) echo '3: ccmni1 inet 192.0.2.1/32 scope global' ;;
    esac
}
""" + monitor
            p=subprocess.run(['sh','-c',script,'monitor','ccmni1','ipv4v6'],cwd=d,
                             input=''.join(x+'\n' for x in samples.split()), text=True,
                             capture_output=True,timeout=3)
            return p.returncode,p.stdout.strip()

    def test_unknown_does_not_establish_link(self):
        self.assertEqual(self.run_monitor('unknown missing missing'), (0, ''))

    def test_confirmed_loss(self):
        for loss in ('down', 'missing'):
            self.assertEqual(self.run_monitor(f'up {loss} {loss}'), (1, 'mobile carrier or address lost'))

    def test_grace_and_recovery(self):
        for case in ('missing missing missing v6', 'up down up down', 'up missing v6 v6',
                     'up unknown unknown', 'up down unknown down'):
            self.assertEqual(self.run_monitor(case), (0, ''))
