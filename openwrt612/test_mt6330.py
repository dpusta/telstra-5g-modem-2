"""Check MT6330 conversion against synthetic AUXADC and trim words."""
from pathlib import Path
import tempfile
import subprocess
import unittest


class Sensors(unittest.TestCase):
    def test_temperature(self):
        src = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers/soc/mediatek'
        with tempfile.TemporaryDirectory() as tmp:
            program = Path(tmp) / 'convert'
            subprocess.run(['cc', '-Wall', '-Werror', '-I', src, '-x', 'c', '-', '-o', program],
                           text=True, check=True, input=r"""
#include <assert.h>
#include <errno.h>
#include "m2-mt6330-cal.h"
int main(void)
{
    unsigned short t[6] = {0};
    int mc;
    for (int i = 0; i < 4; i++) {
        assert(!m2_convert(t, i, 1600, &mc) && mc == 25000);
        assert(!m2_convert(t, i, 1500, &mc) && mc > 45000 && mc < 55000);
    }
    t[0] = 0x7000;
    for (int i = 0; i < 4; i++) {
        int v = 1580 + 20 * i;
        t[i+1] |= (v & 255) << 8;
        t[i+2] |= v >> 8;
    }
    for (int i = 0; i < 4; i++)
        assert(!m2_convert(t, i, 1580 + 20*i, &mc) && mc == 24000);
    t[1] |= 5;
    assert(!m2_convert(t, 0, 1580, &mc) && mc < 24000);
    t[1] |= 128;
    assert(!m2_convert(t, 0, 1580, &mc) && mc > 24000);
    assert(m2_convert(t, 0, 0, &mc) < 0);
    assert(m2_convert(t, 4, 1600, &mc) < 0);
    assert(m2_convert(t, 2, 4095, &mc) < 0);
}
""")
            subprocess.run([program], check=True)

    def test_read_sequencer(self):
        src = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers/soc/mediatek'
        source = (src / 'm2-mt6330-die.c').read_text()
        read = source[source.index('static int m2_read_trim'):source.index('static int m2_die_temp')]
        with tempfile.TemporaryDirectory() as tmp:
            program = Path(tmp) / 'sequencer'
            subprocess.run(['cc', '-Wall', '-Werror', '-x', 'c', '-', '-o', program],
                           text=True, check=True, input=r"""
#include <assert.h>
#include <errno.h>
#include <string.h>
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(x[0]))
#define BIT(n) (1 << (n))
#define usleep_range(a,b) ((void)0)
#define read_poll_timeout(fn,val,done,a,b,c,s,reg) ((val=fn(s,reg)),(done) ? 0 : -ETIMEDOUT)
struct spmi_device { unsigned char r[1024]; };
struct m2_die { struct spmi_device *spmi; unsigned short trim[6]; };
static int reads, fail_at;
static int m2_get(struct spmi_device *s, int r) { return s->r[r]; }
static int m2_word(struct spmi_device *s, int r) {
    assert(r == 0x399 && s->r[0x38b] == 0x6c + reads * 2);
    return ++reads == fail_at ? -EIO : reads;
}
static int m2_put(struct spmi_device *s, int r, int v) {
    switch (r) {
    case 0x122: case 0x110: s->r[r-1] |= v; break;
    case 0x123: case 0x111: s->r[r-2] &= ~v; break;
    case 0x38a: case 0x38b: case 0x395: case 0x398: s->r[r] = v; break;
    default: assert(0);
    }
    return 0;
}
""" + read + r"""
int main(void) {
    struct spmi_device dev = {0};
    struct m2_die d = { .spmi=&dev };
    for (int sw = 0; sw <= 1; sw++) {
        dev.r[0x121] = 0x2c;
        dev.r[0x10f] = 0x30;
        dev.r[0x398] = sw;
        dev.r[0x39b] = 4;
        dev.r[0x38b] = 42;
        for (fail_at = 0; fail_at <= 6; fail_at++) {
            reads = 0;
            assert(m2_read_trim(&d) == (fail_at ? -EIO : 0));
            assert(reads == (fail_at ? fail_at : 6));
            assert(dev.r[0x121] == 0x2c && dev.r[0x10f] == 0x30);
            assert(dev.r[0x398] == sw && !dev.r[0x38a] && dev.r[0x38b] == 42);
        }
        dev.r[0x39b] |= 1;
        reads = 0;
        assert(m2_read_trim(&d) == -EBUSY && !reads);
    }
}
""")
            subprocess.run([program], check=True)
