"""Compile the Meteor2 eMMC node and check the board timing contract."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


class Emmc(unittest.TestCase):
    def test_bus_modes(self):
        tree = Path(__file__).resolve().parents[1] / 'kernel-port/backport'
        dts = (tree / 'arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts').read_text()
        start = dts.index('mmc0: mmc@11230000 {')
        node = dts[start:dts.index('};', start) + 2]
        # Supply just the external clock, interrupt and pin references.
        source = """
/dts-v1/;
/ {
    #address-cells = <2>;
    #size-cells = <2>;
    interrupt-parent = <&gic>;
    gic: interrupt-controller { #interrupt-cells = <3>; #address-cells = <0>; interrupt-controller; };
    topckgen: top { #clock-cells = <1>; };
    infracfg_ao: infra { #clock-cells = <1>; };
    mmc0_pins_default: default-pins {};
    mmc0_pins_uhs: uhs-pins {};
    emmc_vcc: regulator {};
"""
        node = re.sub(r'\b(?:CLK_[A-Z0-9_]+|GIC_SPI|IRQ_TYPE_LEVEL_HIGH)\b', '0', node)
        with tempfile.TemporaryDirectory() as tmp:
            dtb = Path(tmp) / 'test.dtb'
            subprocess.run(['dtc', '-I', 'dts', '-O', 'dtb', '-o', dtb],
                           input=source + node + '\n};', text=True, check=True)

            def get(name):
                return subprocess.check_output(['fdtget', dtb, '/mmc@11230000', name],
                                               text=True).strip()

            self.assertEqual(get('compatible'), 'mediatek,mt6880-mmc')
            self.assertEqual(get('bus-width'), '8')
            self.assertEqual(get('max-frequency'), '200000000')
            self.assertEqual(int(get('hs400-ds-delay')), 0x12814)
            for name in ('non-removable', 'cap-mmc-highspeed', 'mmc-hs200-1_8v',
                         'mmc-hs400-1_8v', 'cap-mmc-hw-reset'):
                self.assertEqual(get(name), '')

            # the 52 MHz variant that export-openwrt.sh adds for other eMMC chips
            script = (tree.parent / 'scripts/export-openwrt.sh').read_text()
            steps = [line for line in script.splitlines() if line.startswith('fdtput') and '$safe' in line]
            self.assertEqual(len(steps), 2)
            subprocess.run(['sh', '-ec', '\n'.join(steps).replace('/soc/', '/')], check=True,
                           env={**os.environ, 'stage': tmp, 'safe': 'test.dtb'})
            self.assertEqual(get('max-frequency'), '52000000')
            self.assertEqual(get('cap-mmc-highspeed'), '')
            left = subprocess.check_output(['fdtget', '-p', dtb, '/mmc@11230000'], text=True).split()
            self.assertFalse([name for name in left if 'hs200' in name or 'hs400' in name])
