"""Inject allocation failures in the RX and TX queue initializers."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'kernel-port/backport' /
          'drivers/misc/mediatek/eccci/hif/ccci_hif_dpmaif.c').read_text()


def function(signature):
    start = SOURCE.index('static int ' + signature + '(')
    return SOURCE[start:SOURCE.index('\n}', start) + 2] + '\n'


class DpmaifInit(unittest.TestCase):
    def test_queue_errors(self):
        stub = r"""
#include <errno.h>
#include <assert.h>
#include <stdbool.h>
#include <stddef.h>
struct dpmaif_rx_queue { void *worker, *rx_thread; };
struct dpmaif_tx_queue { void *worker; };
static int marker, stage, destroyed, locks, works;
#define CCCI_ERROR_LOG(...) ((void)0)
#define dpmaif_rx_buf_init(q) (stage==1 ? -EIO : 0)
#define dpmaif_tx_buf_init(q) (stage==1 ? -EIO : 0)
#define tasklet_init(...) ((void)0)
#define INIT_WORK(...) ((void)0)
#define INIT_DELAYED_WORK(...) (++works)
#define alloc_workqueue(...) (stage==2 ? NULL : &marker)
#define destroy_workqueue(worker) (assert(worker==&marker), ++destroyed)
#define spin_lock_init(...) (++locks)
#define init_waitqueue_head(...) ((void)0)
#define ccci_skb_queue_init(...) ((void)0)
#define kthread_run(...) (assert(locks==1),stage==3 ? NULL : &marker)
#define IS_ERR(p) (!(p))
#define PTR_ERR(p) (-EAGAIN)
#define atomic_set(...) ((void)0)
"""
        case = r"""
int main(void)
{
    for (stage=0; stage<=3; ++stage) {
        struct dpmaif_rx_queue rx={0};
        struct dpmaif_tx_queue tx={0};
        destroyed=locks=works=0;
        int ret=dpmaif_rxq_init(&rx);
        assert(ret==(stage==1 ? -EIO : stage==2 ? -ENOMEM : stage==3 ? -EAGAIN : 0));
        assert(!!rx.worker==(ret==0));
        assert(destroyed==(stage==3));
        locks=0;
        ret=dpmaif_txq_init(&tx);
        assert(ret==(stage==1 ? -EIO : stage==2 ? -ENOMEM : 0));
        assert(locks==(ret==0) && works==locks);
    }
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'queues'
            source = stub + function('dpmaif_rxq_init') + function('dpmaif_txq_init') + case
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=source, text=True, check=True)
            subprocess.run([exe], check=True)

    def test_start_stops_after_failed_init(self):
        start = SOURCE.index('int dpmaif_start(unsigned char hif_id)\n{')
        head = SOURCE[start:SOURCE.index('ccci_hif_dpmaif_set_clk(1);', start)]
        code = r"""
#include <assert.h>
#include <errno.h>
#define CCCI_ERROR_LOG(...) ((void)0)
enum { HIFDPMAIF_STATE_MIN, HIFDPMAIF_STATE_PWROFF, HIFDPMAIF_STATE_PWRON };
struct dpmaif_rx_queue; struct dpmaif_tx_queue;
static struct { int dpmaif_state; } ctrl, *dpmaif_ctrl = &ctrl;
static int result, inits, clocks;
static int dpmaif_late_init(unsigned char hif_id) { (void)hif_id; ++inits; return result; }
""" + head + r"""
    ++clocks;
    (void)rxq; (void)txq; (void)i; (void)reg_value;
    return ret;
}
int main(void)
{
    result = -ENOMEM;
    assert(dpmaif_start(0) == -ENOMEM && inits == 1 && clocks == 0);
    result = 0;
    assert(dpmaif_start(0) == 0 && inits == 2 && clocks == 1);
    ctrl.dpmaif_state = HIFDPMAIF_STATE_PWROFF;
    assert(dpmaif_start(0) == 0 && inits == 2 && clocks == 2);
    ctrl.dpmaif_state = HIFDPMAIF_STATE_PWRON;
    assert(dpmaif_start(0) == 0 && inits == 2 && clocks == 2);
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'start'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-Wno-uninitialized',
                            '-x', 'c', '-', '-o', exe], input=code, text=True, check=True)
            subprocess.run([exe], check=True)

    def test_resource_publication(self):
        publish = SOURCE.index('dpmaif_ctrl = hif_ctrl;')
        self.assertLess(SOURCE.index('wakeup_source_unregister(hif_ctrl->rx_wakelock)'), publish)
        for callback in ('ccci_hif_register(DPMAIF_HIF_ID', 'register_syscore_ops(&dpmaif_sysops)',
                         'scp_A_register_notify(&apsync_notifier)'):
            self.assertGreater(SOURCE.index(callback), publish)
        for direction in ('rx', 'tx'):
            self.assertIn(f'ret = dpmaif_{direction}q_init({direction}_q);\n\t\tif (ret)\n\t\t\treturn ret;', SOURCE)
