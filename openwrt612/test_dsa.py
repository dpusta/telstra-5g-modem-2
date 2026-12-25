from pathlib import Path
import re
import unittest

HERE = Path(__file__).resolve().parent
KERNEL = HERE.parent / 'kernel-port'


class Meteor2Ports(unittest.TestCase):
    def test_jacks_and_cpu(self):
        dts = (KERNEL / 'backport/arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts').read_text()
        switch = dts.split('switch@1f {', 1)[1].split('port@6 {', 1)
        ports = re.findall(r'port@(\d+)\s*\{\s*reg = <(\d+)>;\s*label = "(lan\d+)";', switch[0])
        self.assertEqual(ports, [(str(i), str(i), f'lan{i+1}') for i in range(4)])
        self.assertNotIn('port@4', switch[0])
        cpu = switch[1].split('};', 1)[0]
        self.assertIn('ethernet = <&gmac1>', cpu)
        self.assertIn('speed = <2500>', cpu)
        names = ' '.join(p[2] for p in ports)
        self.assertIn(f"ucidef_set_interface_lan '{names}'", (HERE / 'files/etc/board.d/02_network').read_text())
        self.assertIn('/sys/class/net/lan1 ', (KERNEL / 'initramfs/init').read_text())
        self.assertIn(f'for i in {names};', (KERNEL / 'initramfs/modem.sh').read_text())
