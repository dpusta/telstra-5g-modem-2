"""Replay the external mt7915 RX BA startup sequence with a fake MCU."""
from pathlib import Path
import subprocess
import tempfile
import unittest

PATCH = (Path(__file__).resolve().parents[1] /
         'kernel-port/scripts/wifi/mt7915-med-unwind.patch').read_text()
CODE = ''.join(line[1:] for line in PATCH.splitlines(True) if line.startswith((' ', '+')))


class WifiBA(unittest.TestCase):
    def test_rx_start_error(self):
        arm = CODE[CODE.index('case IEEE80211_AMPDU_RX_START:'):CODE.index('case IEEE80211_AMPDU_RX_STOP:')]
        source = r"""
#include <assert.h>
#include <errno.h>
#define IEEE80211_AMPDU_RX_START 1
#define mt76_rx_aggr_start(...) (local)
#define mt7915_mcu_add_rx_ba(...) (++commands, fw)
#define mt76_rx_aggr_stop(...) (++stops)
static int commands, stops;
static int start(int local, int fw) {
    int ret;
    switch (IEEE80211_AMPDU_RX_START) {
""" + arm + r"""
    }
    return ret;
}
int main(void) {
    assert(start(-ENOMEM,0)==-ENOMEM && commands==0 && stops==0);
    assert(start(0,-EIO)==-EIO && commands==1 && stops==1);
    assert(!start(0,0) && commands==2 && stops==1);
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'ba'
            subprocess.run(['cc', '-std=c11', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=source, text=True, check=True)
            subprocess.run([exe], check=True)

    def test_interface_rollback(self):
        rollback = CODE.split('err_bss:', 1)[1].split('err:', 1)[0]
        self.assertIn('mt7915_mcu_add_bss_info(phy, vif, false)', rollback)
        self.assertIn('mt76_wcid_cleanup', rollback)
        self.assertIn('mt76_wcid_mask_clear', rollback)
        self.assertEqual(CODE.count('goto err_bss;'), 2)
        self.assertIn('ret && conn_state != CONN_STATE_DISCONNECT', CODE)
        self.assertEqual(CODE.count('ret && enable'), 2)
