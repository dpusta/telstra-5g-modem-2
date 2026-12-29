"""Propagate a simulated MED startup timeout through DPMAIF, HIF and the modem FSM."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

PORT = Path(__file__).resolve().parents[1] / 'kernel-port'
CCCI = 'drivers/misc/mediatek/eccci/'


def prepare(tree, paths, suffixes):
    for path in paths:
        dest = tree / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes((PORT / 'backport' / path).read_bytes())
    headers = tuple('--- a/' + path + '\n' for path in paths)
    for suffix in suffixes:
        patch = (PORT / 'scripts' / ('mt6890-med' + suffix + '.patch')).read_text()
        hunks = ''.join(h for h in re.split(r'(?m)(?=^--- )', patch) if h.startswith(headers))
        subprocess.run(['patch', '--batch', '--forward', '--fuzz=0', '-p1'],
                       cwd=tree, input=hunks, text=True, check=True, stdout=subprocess.PIPE)


def snip(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


def fixture(dp, h, fsm):
    setup = r"""
#include <errno.h>
#include <assert.h>
#include <stddef.h>
#define CCCI_ERROR_LOG(...)
#define CCCI_NORMAL_LOG(...)
#define _DPMAIF_MED_SUPPORT_
#define CONFIG_MTK_TINYSYS_MEDMCU_SUPPORT 1
#define DPMAIF_TRAFFIC_MONITOR_INTERVAL 1
#define WRITE_ONCE(a,b) ((a)=(b))
#define unlikely(expr) (expr)
enum {HIFDPMAIF_STATE_MIN,HIFDPMAIF_STATE_PWRON,HIFDPMAIF_STATE_MED_FAILED};
enum MD_STATE { BOOT_WAITING_FOR_HS1,BOOT_WAITING_FOR_HS2,READY };
struct ccci_fsm_ctl {int md_state,md_id;};
static struct ctrl {int dpmaif_state;} state, *dpmaif_ctrl=&state;
static int irq,timer,ready,starts,error,main_start;
#define med_running() (ready)
#define med_start() (++starts,error)
#define dpmaif_disable_irq(c) (irq=0)
#define del_timer_sync(t) (timer=0)
#define ccci_dpmaif_notify(t) (++ready)
#define ccci_port_md_status_notify(x,y) ((void)0)
static int ccci_hif_start(void) {
    int ret;
"""
    dp = dp[dp.index('int dpmaif_start('):]
    gate = snip(dp, '#ifdef _DPMAIF_MED_SUPPORT_\n',
                '\n#ifdef _DPMAIF_MED_SUPPORT_\n\tret = med_wait_ready();')
    start = snip(dp, '\tdpmaif_ctrl->dpmaif_state = HIFDPMAIF_STATE_PWRON;',
                 '\n#ifdef DPMAIF_DEBUG_LOG')
    notify = snip(h, 'int ccci_hif_state_notification(', '\tcase READY:')
    broadcast = snip(fsm, 'static inline int fsm_broadcast_state(', 'static void fsm_routine_zombie')
    action = snip(fsm, '\tret = fsm_broadcast_state(ctl, BOOT_WAITING_FOR_HS1);', '\n\tctl->boot_count++;')
    action = action.replace('return;', 'return ret;')
    return setup + gate + '\n irq=timer=1;\n' + start + '\nreturn 0;}\n' + notify + '''
    default: break;
    }
    return ret;
}
''' + broadcast + '''
#define ccci_md_start(md) (++main_start,0)
static int relax, failed_start;
#define fsm_routine_exception(c, cmd, reason) (++failed_start)
#define fsm_finish_command(c, cmd, result) assert(relax==failed_start)
#define __pm_relax(lock) (++relax)
static int invoke(struct ccci_fsm_ctl *ctl) {
    int ret;
''' + action + '''
    return ret;
}
int main(void) {
    struct ccci_fsm_ctl ctl={0};
    error=-ETIMEDOUT;
    assert(invoke(&ctl)==-ETIMEDOUT);
    assert(!timer && !irq && !ready && !main_start && starts==1);
    assert(dpmaif_ctrl->dpmaif_state==HIFDPMAIF_STATE_MED_FAILED);
    error=0;
    assert(invoke(&ctl)==-EIO && starts==1 && main_start==0);
    dpmaif_ctrl->dpmaif_state=HIFDPMAIF_STATE_MIN;
    assert(invoke(&ctl)==0);
    assert(relax==2 && failed_start==2);
    assert(timer && irq && ready==1 && main_start==1 && starts==2);
}
'''


class MedStart(unittest.TestCase):
    def test_failed_start_and_retry(self):
        files = ['hif/ccci_hif_dpmaif.c', 'hif/ccci_hif.c', 'fsm/ccci_fsm.c']
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp)
            prepare(tree, [CCCI + n for n in files + ['hif/ccci_hif_dpmaif.h']],
                    ['', '-restart', '-start'])
            self.assertIn('HIFDPMAIF_STATE_MED_FAILED',
                          (tree / CCCI / 'hif/ccci_hif_dpmaif.h').read_text())
            source = fixture(*[(tree / CCCI / f).read_text() for f in files])
            binary = tree / 'start'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c',
                            '-', '-o', binary], input=source, text=True, check=True)
            subprocess.run([binary], check=True)
