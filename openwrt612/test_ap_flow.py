"""Replay a radio netdev replacement with the real shell helper and stub tools."""
from pathlib import Path
import subprocess
import tempfile
import unittest

FILES = Path(__file__).parent / 'files'
SCRIPT = (FILES / 'usr/sbin/telstra-flow').read_text()


class ApFlow(unittest.TestCase):
    def run_helper(self, options='', device='phy1-ap0'):
        prelude = """
live='devices = { "eth0", "phy0-ap0" }
flags offload
counter'
plan='flowtable ft {
 devices = { "eth0", "phy1-ap0" };
 flags offload;
}'
sleep() { :; }
uci() { :; }
nft() {
    case "$1" in
        list) printf '%s\\n' "$live" ;;
        add) echo "$@" ;;
        *) exit 1 ;;
    esac
}
fw4() { printf '%s\\n' "$plan"; }
"""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'br-lan/brif/phy1-ap0').mkdir(parents=True)
            (root / 'phy1-ap0').mkdir()
            (root / 'phy1-ap0/ifindex').write_text('39')
            shell = prelude + options + '\n' + SCRIPT.replace('/sys/class/net/', './')
            return subprocess.check_output(['sh', '-c', shell, 'test', device],
                                           cwd=tmp, text=True).strip()

    def test_restore_one_device(self):
        self.assertEqual(self.run_helper(),
                         'add flowtable inet fw4 ft { devices = { "phy1-ap0" }; counter; flags offload; }')
        self.assertNotIn('counter', self.run_helper('live="flags offload"'))

    def test_leave_others_alone(self):
        for case in [
            'live=',
            'live=\'flags offload "phy1-ap0"\'',
            'plan=',
            'plan=\'flowtable other {\'',
            'fw4() { return 1; }',
            'uci() { echo pending; }',
            'sleep() { echo 40 >phy1-ap0/ifindex; }',
            'rmdir br-lan/brif/phy1-ap0',
        ]:
            with self.subTest(case=case):
                self.assertEqual(self.run_helper(case), '')
        for dev in ['eth0', 'phy1-ap1', 'phy1-sta0', 'phy1-ap0;exit 1']:
            self.assertEqual(self.run_helper(device=dev), '')
