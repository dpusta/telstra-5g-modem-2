"""Inject PHY, clock and link failures into the MT6890 PCIe resume path."""
from pathlib import Path
import subprocess
import tempfile
import unittest

PORT = Path(__file__).resolve().parents[1] / 'kernel-port'
SOURCE = (PORT / 'backport/drivers/pci/controller/pcie-mediatek-gen3.c').read_text()


class PCIeResume(unittest.TestCase):
    def test_resume_unwind(self):
        start = SOURCE.index('static int __maybe_unused mtk_pcie_resume_noirq(')
        resume = SOURCE[start:SOURCE.index('\n}', start) + 2]
        source = r"""
#include <stdbool.h>
#include <assert.h>
#define __maybe_unused
struct mtk_pcie_port { bool is_suspended; int num_clks, clks[3]; };
struct device { struct mtk_pcie_port *p; };
#define dev_get_drvdata(d) ((d)->p)
static int failure, fixup, power, clocks, irq;
#define mtk_pcie_resume_noirq_fixup_mt6890(p) assert(++fixup==1)
#define mtk_pcie_suspend_noirq_fixup_mt6890(p) assert(--fixup==0)
#define phy_calibrate(p) (failure==6 ? -16 : 0)
#define phy_power_on(p) (failure==1 ? -11 : (++power,0))
#define phy_power_off(p) assert(--power==0)
#define clk_prepare_enable(c) (failure==2+(c) ? -12-(c) : (assert(clocks++==(c)),0))
#define clk_disable_unprepare(c) assert(--clocks==(c))
#define mtk_pcie_startup_port(p) (failure==5 ? -15 : 0)
#define mtk_pcie_irq_restore(p) (++irq)
#define dev_info(...)
#define dev_notice(...)
""" + resume + r"""
int main(void) {
    struct mtk_pcie_port p={true,3,{0,1,2}};
    struct device d={&p};
    for (failure=1;failure<=6;failure++) {
        assert(mtk_pcie_resume_noirq(&d)==-10-failure);
        assert(p.is_suspended && !fixup && !power && !clocks && !irq);
    }
    failure=0;
    for (int i=0;i<2;i++) {
        assert(mtk_pcie_resume_noirq(&d)==0);
        assert(!p.is_suspended && fixup==1 && power==1 && clocks==3 && irq==1);
    }
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'resume'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c',
                            '-', '-o', binary], input=source, text=True, check=True)
            subprocess.run([binary], check=True)
