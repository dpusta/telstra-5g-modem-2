"""Check the per-core PSCI states in the compiled Meteor2 CPU subtree."""
from pathlib import Path
import subprocess
import tempfile
import unittest


PORT = Path(__file__).resolve().parents[1] / 'kernel-port'


class CpuIdle(unittest.TestCase):
    def test_profile(self):
        profile = (PORT / 'config/openwrt.config').read_text().splitlines()
        for option in ('CPU_IDLE', 'CPU_IDLE_GOV_MENU', 'ARM_PSCI_CPUIDLE'):
            self.assertIn('CONFIG_' + option + '=y', profile)
        self.assertIn('# CONFIG_ARM_PSCI_CPUIDLE_DOMAIN is not set', profile)
        self.assertIn('# CONFIG_CPU_IDLE is not set',
                      (PORT / 'config/netboot.config').read_text().splitlines())

    def test_core_suspend(self):
        src = (PORT / 'backport/arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts').read_text()
        cpus = src[src.index('\tcpus {'):src.index('\tpsci {')]
        with tempfile.TemporaryDirectory() as tmp:
            dtb = Path(tmp) / 'test.dtb'
            subprocess.run(['dtc', '-I', 'dts', '-O', 'dtb', '-o', dtb],
                           input='/dts-v1/; / {\n' + cpus + '};', text=True, check=True)

            def get(*args):
                return subprocess.check_output(['fdtget', *args], text=True).strip()

            base = '/cpus/idle-states'
            self.assertEqual(get(dtb, base, 'entry-method'), 'arm,psci')
            self.assertEqual(get('-l', dtb, base), 'cpu-sleep')
            state = base + '/cpu-sleep'
            self.assertEqual(get(dtb, state, 'compatible'), 'arm,idle-state')
            self.assertEqual(get('-t', 'x', dtb, state, 'arm,psci-suspend-param'), '10001')
            self.assertEqual(get(dtb, state, 'local-timer-stop'), '')
            for name, value in [('entry-latency', 50), ('exit-latency', 100),
                                ('min-residency', 1600)]:
                self.assertEqual(int(get(dtb, state, name + '-us')), value)
            handle = get(dtb, state, 'phandle')
            for addr in ('0', '100', '200', '300'):
                self.assertEqual(get(dtb, '/cpus/cpu@' + addr, 'cpu-idle-states'), handle)
