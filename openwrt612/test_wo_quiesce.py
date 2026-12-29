"""Exercise both outcomes of WO mailbox teardown without a wedged radio."""
from pathlib import Path
import subprocess
import tempfile
import unittest

PATCH = (Path(__file__).resolve().parents[1] /
         'kernel-port/scripts/mt6890-wo-quiesce.patch').read_text()
CODE = ''.join(line[1:] for line in PATCH.splitlines(True) if line.startswith((' ', '+')))


class WoQuiesce(unittest.TestCase):
    def test_keep_mailbox_until_idle(self):
        start = CODE.index('mtk_wed_wo_hw_deinit(struct')
        end = CODE.index('mtk_wed_wo_queue_rx_clean(wo, &wo->q_rx);', start)
        teardown = CODE[start:end] + 'mtk_wed_wo_queue_rx_clean(wo, &wo->q_rx);\n}\n'
        src = r"""
#include <assert.h>
#include <stdbool.h>
struct mtk_wed_wo { int x; };
static int masked, irq, killed, purged, clean;
#define mtk_wed_wo_set_isr(dev, flags) (assert(!(flags)), ++masked)
#define devm_free_irq(...) (assert(masked), ++irq)
#define tasklet_kill(...) (assert(irq), ++killed)
#define skb_queue_purge(...) (assert(killed), ++purged)
#define dev_warn(...) ((void)0)
#define mtk_wed_wo_queue_tx_clean(...) (assert(purged), ++clean)
#define mtk_wed_wo_queue_rx_clean(...) (assert(purged), ++clean)
static void
""" + teardown + r"""
int main(void)
{
    struct mtk_wed_wo wo = {0};
    for (int stopped = 0; stopped <= 1; ++stopped) {
        masked = irq = killed = purged = clean = 0;
        mtk_wed_wo_hw_deinit(&wo, stopped);
        assert(masked==2 && irq==1 && killed==1 && purged==1);
        assert(clean == 2*stopped);
    }
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'stop'
            subprocess.run(['cc', '-std=c11', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=src, text=True, check=True)
            subprocess.run([exe], check=True)

    def test_no_partial_ring_exposure(self):
        self.assertLess(CODE.index('mtk_wed_wo_queue_refill(wo, &wo->q_rx'),
                        CODE.index('devm_request_irq('))
        self.assertLess(CODE.index('dev->hw->detaching = true;'),
                        CODE.index('mt6890_ppe_flush_wed('))
        self.assertIn('if (wo && !mt6890_wo_wait_idle(dev))', CODE)
        self.assertIn('mtk_wed_wo_hw_deinit(wo, ret != -ETIMEDOUT)', CODE)
