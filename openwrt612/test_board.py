import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
PORT = HERE.parent / 'kernel-port/backport'


class Board(unittest.TestCase):
    def test_pcie(self):
        host = (PORT / 'drivers/pci/controller/pcie-mediatek-gen3.c').read_text()
        phy = (PORT / 'drivers/phy/mediatek/phy-mtk-pcie.c').read_text()
        dts = (PORT / 'arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts').read_text()
        self.assertIn('devm_kcalloc(dev, port->num_clks, sizeof(*port->clks)', host)
        self.assertNotIn('port->phy->id =', host)
        self.assertIn('of_alias_get_id(dev->of_node, "pciephy")', phy)
        for i in range(3):
            self.assertIn(f'pciephy{i} = &pciephy{i};', dts)
        steps = ['phy_init(port->phy)', 'phy_power_on(port->phy)', 'phy_calibrate(port->phy)']
        offsets = [host.index(step) for step in steps]
        self.assertEqual(offsets, sorted(offsets))

    def test_boot_log_default(self):
        cmd, = [line for line in (HERE / 'build-in-container.sh').read_text().splitlines()
                if line.startswith('sed ') and 'log_buffer_size' in line]
        with tempfile.TemporaryDirectory() as root:
            script = Path(root) / 'bin/config_generate'
            script.parent.mkdir()
            line = "  set system.@system[-1].log_size='128'\n"
            script.write_text(line)
            subprocess.run(['bash', '-ec', cmd], env={'R': root}, check=True)
            self.assertEqual(script.read_text().splitlines()[1].strip(),
                             "set system.@system[-1].log_buffer_size='512'")
            script.write_text(line.replace('128', '1024'))
            subprocess.run(['bash', '-ec', cmd], env={'R': root}, check=True)
            self.assertNotIn('512', script.read_text())
