"""Exercise the actual MD power and register dump routines with fake I/O."""
from pathlib import Path
import tempfile
import subprocess
import unittest


class ModemPower(unittest.TestCase):
    def test_separate_modem_buck_bus(self):
        tree = Path(__file__).resolve().parents[1] / 'kernel-port/backport'
        dts = (tree / 'arch/arm64/boot/dts/mediatek/mt6890-meteor2.dts').read_text()
        main, power = dts.split('spmi@10027000 {')
        self.assertIn('telstra,meteor2-mt6330-lp', main.split('spmi@10026000 {')[1])
        power = power.split('gpio@10005000')[0]
        self.assertIn('0x10028000', power)
        self.assertIn('CLK_TOP_SPMI_P_MST_SEL', power)
        self.assertIn('mediatek,mt6330-spmi_p', power)
        self.assertIn('0x4 SPMI_USID', power)
        base = tree / 'drivers/misc/mediatek/eccci/mt6890'
        glue = (base / 'ccci_pmic_glue.c').read_text()
        self.assertIn('mediatek,mt6330-spmi_p', glue)
        self.assertNotIn('telstra,meteor2-mt6330-lp', glue)
        start = (base / 'md_sys1_platform.c').read_text().split('int md_cd_power_on(')[1]
        self.assertLess(start.index('md_cd_check_md_power_off(md)'), start.index('meteor2_prepare_md_rails()'))
        self.assertLess(start.index('meteor2_prepare_md_rails()'), start.index('pm_runtime_get_sync('))

    def test_start_failure_never_reads_gated_registers(self):
        base = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers/misc/mediatek/eccci'
        fsm = (base / 'fsm/ccci_fsm.c').read_text()
        start = fsm.split('ret = ccci_md_start(ctl->md_id);')[1].split('ctl->boot_count++')[0]
        self.assertIn('EXCEPTION_START_FAILED', start)
        self.assertIn('fsm_finish_command(ctl, cmd, -1);', start)
        self.assertIn('return;', start)
        branch = fsm.split('case EXCEPTION_START_FAILED:')[1].split('case EXCEPTION_HS1_TIMEOUT:')[0]
        self.assertIn('break;', branch)
        self.assertNotIn('dump', branch)
        self.assertNotIn('timeout_handler', branch)
        self.assertEqual(fsm.count('fsm_md_bootup_timeout_handler(&ctl->ee_ctl)'), 2)
        power = (base / 'mt6890/md_sys1_platform.c').read_text().split('int md_cd_power_on(')[1]
        failed = power.split('if (pm_ret < 0) {')[1].split('}')[0]
        self.assertLess(failed.index('pm_runtime_put_noidle('), failed.index('return pm_ret;'))
        self.assertIn('if (!sampled && ret)', (base / 'mt6890/ccci_pmic_glue.c').read_text())

    def test_fsd_restart_budget(self):
        init = Path(__file__).resolve().parents[1] / 'full/hw/etc/init.d/telstra-modem'
        script = """
procd_open_instance() { :; }
procd_close_instance() { :; }
procd_set_param() { if [ "$1" = respawn ]; then shift; echo "$@"; fi; }
. "$1"
for service in ccci_fsd ccci_mdinit thermal_core mtk_netagent; do
    prog "$service" /bin/true
done
"""
        lines = subprocess.check_output(['sh','-c',script,'sh',init], text=True).splitlines()
        self.assertEqual(lines[1:], ['3600 10 5'] * 3)
        threshold, delay, retries = map(int, lines[0].split())
        self.assertEqual((delay, retries), (10, 5))
        def survives(durations):
            crashes = 0
            for uptime in durations:
                crashes = 0 if uptime >= threshold else crashes + 1
                if crashes > retries:
                    return False
            return True
        self.assertTrue(survives([34] * 10))
        self.assertFalse(survives([1] * 6))

    def test_selectors_and_mmio(self):
        base = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers/misc/mediatek/eccci'
        pm = (base / 'mt6890/ccci_pmic_glue.c').read_text()
        io = (base / 'hif/ccci_hif_dpmaif.c').read_text()
        self.assertNotIn('ccci_util_mem_dump(', io[io.index('static void dpmaif_dump_register('):
                                                 io.index('void dpmaif_dump_reg(void)')])
        src = r"""
#include <assert.h>
#include <stdbool.h>
#include <errno.h>
#include <string.h>
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
struct spmi_device { u8 sel[512]; };
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(x[0]))
#define dev_info(...)
#define dev_err(...)
#define __iomem
#define IS_ALIGNED(x,n) ((x) % (n) == 0)
#define ccci_dump_write(...)
static int reads, writes, fail;
static int spmi_ext_register_writel(struct spmi_device *s, int r, u8 *v, int n) {
    writes++;
    if (fail == 1) return -EIO;
    if (!fail) s->sel[r] = *v;
    return 0;
}
static u32 readl_relaxed(const void *p) {
    assert(IS_ALIGNED((unsigned long)p,4));
    reads++;
    return *(const u32 *)p;
}
static int spmi_ext_register_readl(struct spmi_device *s, int r, u8 *v, int n) {
    *v = s->sel[r]; return 0;
}
""" + pm[pm.index('static const u16 md_sel'):pm.index('static int sample_md_rails')] + io[
            io.index('static void dpmaif_dump_io'):io.index('static void dpmaif_dump_register')] + r"""
int main(void) {
    u32 window[129] = {};
    struct spmi_device s = {0};
    assert(md_selectors(&s, false) == -ERANGE && !captured);
    for (int i=0;i<3;i++) s.sel[md_sel[i]] = 10+i;
    assert(md_selectors(&s, true) == -ENODATA && !captured);
    assert(!md_selectors(&s, false) && captured);
    assert(!md_selectors(&s, true));
    for (int i=0;i<3;i++) s.sel[md_sel[i]]++;
    sampled = true;
    assert(!md_selectors(&s,true));
    assert(writes == 0);
    for (int i=0;i<3;i++) assert(initial[i] == 10+i);
    for (int i=0;i<3;i++) assert(s.sel[md_sel[i]] == 11+i);
    fail = 1;
    assert(md_selectors(&s, false) == -EIO);
    fail = 2;
    assert(md_selectors(&s, false) == -EIO);
    fail = 0;
    assert(!md_selectors(&s, false) && writes == 5);
    assert(!md_selectors(&s, false) && writes == 5);
    assert(!md_selectors(&s, true));
    for (int i=0;i<3;i++) assert(s.sel[md_sel[i]] == 10+i);
    for (int n=1;n<=512;n++) {
        reads=0;
        dpmaif_dump_io(0,0,window+1,n);
        assert(reads==n/4);
    }
    return 0;
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            program = Path(tmp) / 'power'
            subprocess.run(['cc', '-O2', '-x', 'c', '-', '-o', program], input=src, text=True, check=True)
            subprocess.run([program], check=True)

    def test_requests(self):
        here = Path(__file__).resolve().parent
        script = (here / 'files/usr/sbin/telstra-power').read_text()
        with tempfile.TemporaryDirectory() as tmp:
            tool = Path(tmp) / 'power'
            subprocess.run(['cc', '-Wall', '-Wextra', '-Werror', here.parent/'full/at/telstra-power.c',
                            '-o', tool], check=True)
            self.assertEqual(subprocess.run([tool, 'invalid']).returncode, 2)
            script = (script.replace('/tmp', tmp).replace('pidof ccci_mdinit', 'true')
                      .replace('/usr/sbin/telstra-state', 'cat state')
                      .replace('/usr/sbin/telstra-sigs', 'echo intact')
                      .replace('/usr/libexec/telstra/telstra-power', 'sh request')
                      .replace('sleep 1', ':'))
            (Path(tmp)/'telstra').mkdir()
            (Path(tmp)/'telstra/OK').touch()
            (Path(tmp)/'telstra/sigs').write_text('intact\n')
            def invoke(action, state, result):
                (Path(tmp)/'state').write_text(str(state))
                (Path(tmp)/'request').write_text(f'echo {result} > state\n')
                return subprocess.run(['sh','-c',script,'power',action],cwd=tmp,capture_output=True).returncode
            self.assertNotEqual(invoke('off',4,1), 0)
            (Path(tmp)/'bootguard.ok').touch()
            self.assertEqual(invoke('off',4,1), 0)
            self.assertEqual(invoke('on',1,4), 0)
            self.assertNotEqual(invoke('on',7,4), 0)
            self.assertNotEqual(invoke('restart',4,4), 0)
            (Path(tmp)/'telstra/sigs').write_text('changed\n')
            self.assertNotEqual(invoke('off',4,1), 0)
