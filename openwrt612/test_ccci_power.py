"""Exercise the actual MT6890 power acknowledgement loop on the host."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class PowerTest(unittest.TestCase):
    def test_polls(self):
        path = Path(__file__).resolve().parents[1] / 'kernel-port/backport'
        src = (path/'drivers/misc/mediatek/eccci/mt6890/md_sys1_platform.c').read_text()
        dts = (path/'arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts').read_text()
        self.assertIn('0x10006000 0x00 0x1000', dts.split('"mediatek,sleep"')[1].split('}')[0])
        fn = src[src.index('int md_cd_check_md_power_off('):src.index('int ccci_modem_remove(')]
        fixture = r"""
#include <assert.h>
#include <errno.h>
#define CCCI_NORMAL_LOG(...)
#define CCCI_ERROR_LOG(...)
#define __iomem
#define MD_POWER_STATE_MASK 1
#define MTCMOS_STA 0x16c
typedef unsigned int u32;
struct hw { void *spm_sleep_base; };
struct ccci_modem {struct hw *hw_info;};
static unsigned char spm[4096];
static int reads, sleeps, busy;
static u32 readl(void *p) {
    assert(p == spm+0x16c);
    return 0xf0 | (reads++ < busy);
}
static void msleep(int ms) {assert(ms == 10); sleeps++;}
""" + fn + r"""
int main(void) {
    struct hw h={0};
    struct ccci_modem md={&h};
    assert(md_cd_check_md_power_off(&md)==-ENODEV);
    h.spm_sleep_base=spm;
    for (busy=0; busy<=500; ++busy) {
        reads=sleeps=0;
        assert(md_cd_check_md_power_off(&md)==(busy==500 ? -ETIMEDOUT : 0));
        assert(sleeps==busy && reads==(busy==500 ? 500 : busy+1));
    }
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'test'
            subprocess.run(['cc','-Wall','-Werror','-x','c','-','-o',exe],
                           input=fixture,text=True,check=True)
            subprocess.run([exe],check=True)
