"""Model EXT_INT_STATUS as write-one-to-clear, with a second WO consumer."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1] / 'kernel-port/scripts'
PATCH = (SCRIPTS / 'mt6890-wo-mid-ready.patch').read_text()
CODE = ''.join(line[1:] for line in PATCH.splitlines(True)
               if line.startswith((' ', '+')) and not line.startswith('+++'))


class WoMidReady(unittest.TestCase):
    def test_patch_in_common_profile(self):
        prepare = (SCRIPTS / 'prepare.sh').read_text()
        self.assertLess(prepare.index('mt6890-wo-restart.patch'),
                        prepare.index('mt6890-wo-mid-ready.patch'))
        self.assertLess(prepare.index('mt6890-wo-mid-ready.patch'),
                        prepare.index('mt76-rx-amsdu.patch'))

    def test_irq_ownership(self):
        start = CODE.index('val = wed_r32(dev, MTK_WED_EXT_INT_STATUS);')
        end = CODE.index('val &= ext_mask;', start)
        src = r"""
#include <stdbool.h>
#include <stdint.h>
#define MTK_WED_EXT_INT_STATUS_WPDMA_MID_RDY (1u << 27)
struct hw { bool mt6890; };
struct device { struct hw *hw; bool rx; };
static uint32_t status;
#define mtk_wed_get_rx_capa(dev) ((dev)->rx)
#define wed_r32(dev, reg) status
#define wed_w32(dev, reg, bits) (status &= ~(bits))
static void host_irq(struct device *dev)
{
    uint32_t val;
""" + CODE[start:end] + r"""
}
int main(void)
{
    const uint32_t mid = MTK_WED_EXT_INT_STATUS_WPDMA_MID_RDY;
    const uint32_t inputs[] = {0, 1, mid, mid | 1, UINT32_MAX};
    for (unsigned mode = 0; mode < 4; mode++) {
        struct hw hw = { .mt6890 = !!(mode & 1) };
        struct device dev = { .hw = &hw, .rx = !!(mode & 2) };
        for (unsigned i = 0; i < sizeof(inputs)/sizeof(inputs[0]); i++) {
            status = inputs[i];
            host_irq(&dev);
            host_irq(&dev);
            if (status != (mode == 3 ? inputs[i] & mid : 0))
                return 1;
            status &= ~mid; /* WO services its interrupt */
            if (status)
                return 2;
        }
    }
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'irq'
            subprocess.run(['cc', '-std=c11', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=src, text=True, check=True)
            subprocess.run([exe], check=True)
