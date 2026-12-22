"""Exercise the actual MD power and register dump routines with fake I/O."""
from pathlib import Path
import tempfile
import subprocess
import unittest


class ModemPower(unittest.TestCase):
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
static int reads;
static u32 readl_relaxed(const void *p) {
    assert(IS_ALIGNED((unsigned long)p,4));
    reads++;
    return *(const u32 *)p;
}
static int spmi_ext_register_readl(struct spmi_device *s, int r, u8 *v, int n) {
    *v = s->sel[r]; return 0;
}
""" + pm[pm.index('static const u16 md_sel'):pm.index('static void check_md_rails')] + io[
            io.index('static void dpmaif_dump_io'):io.index('static void dpmaif_dump_register')] + r"""
int main(void) {
    u32 window[129] = {};
    struct spmi_device s = {0};
    assert(md_selectors(&s, false) == -ERANGE && !captured);
    for (int i=0;i<3;i++) s.sel[md_sel[i]] = 10+i;
    assert(!md_selectors(&s, false) && captured);
    assert(!md_selectors(&s, true));
    for (int i=0;i<3;i++) s.sel[md_sel[i]]++;
    assert(!md_selectors(&s, false));
    assert(!md_selectors(&s,true));
    for (int i=0;i<3;i++) assert(s.sel[md_sel[i]] == 11+i);
    for (int i=0;i<3;i++) s.sel[md_sel[i]]--;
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
