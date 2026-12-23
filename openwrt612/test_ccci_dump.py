"""MMIO must be read as complete words, including short tails on HS1 failure."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] /
          'kernel-port/backport/drivers/misc/mediatek/eccci/mt6890/ap_md_reg_dump.c').read_text()


class RegisterDump(unittest.TestCase):
    def test_windows(self):
        maps = {k: (int(addr, 16), int(size, 16)) for k, addr, size in
                re.findall(r'{&(\w+),(0x\w+), (0x\w+)}', SOURCE)}
        windows = re.findall(r'mt6890_dump_regs\(md_index, CCCI_DUMP_MEM_DUMP,\s*'
                             r'\((\w+) \+ (0x\w+)\), (0x\w+)\);', SOURCE)
        self.assertEqual(len(windows), 200)
        self.assertNotIn('ccci_util_mem_dump(', SOURCE)
        for key, offset, length in windows:
            start, size = maps[key]
            self.assertEqual((start + int(offset, 16)) % 4, 0)
            self.assertEqual(int(length, 16) % 4, 0)
            self.assertLessEqual(int(offset, 16) + int(length, 16), size)

    def test_short_tail(self):
        helper = SOURCE[SOURCE.index('static void mt6890_dump_regs'):
                        SOURCE.index('void internal_md_dump_debug_register')]
        test = r'''
#include <assert.h>
#include <stdarg.h>
#include <string.h>
#define __iomem
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(*(x)))
#define IS_ALIGNED(x,a) ((x)%(a)==0)
typedef unsigned int u32;
static u32 reg[16], reads, lines, count;
static u32 readl(const void *p) {
    assert(reads < count && p == reg + reads);
    return ++reads;
}
static void ccci_dump_write(int id, int type, int flags, const char *fmt, ...) {
    if (!strncmp(fmt, "Base", 4)) return;
    va_list ap;
    va_start(ap, fmt);
    assert(va_arg(ap, unsigned int) == lines*16);
    for (unsigned i=1; i<=4; i++) {
        unsigned n=lines*4+i;
        assert(va_arg(ap, unsigned int) == (n <= count ? n : 0));
    }
    va_end(ap);
    ++lines;
}
''' + helper + r'''
int main(void) {
    mt6890_dump_regs(0, 4, 0, 16);
    mt6890_dump_regs(0, 4, (char *)reg+1, 16);
    mt6890_dump_regs(0, 4, reg, 15);
    for (count=1; count<=16; count++) {
        reads=lines=0;
        mt6890_dump_regs(0, 4, reg, count*4);
        assert(reads==count && lines==(count+3)/4);
    }
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp)/'test'
            subprocess.run(['cc', '-O2', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe],
                           input=test, text=True, check=True)
            subprocess.run([exe], check=True)
