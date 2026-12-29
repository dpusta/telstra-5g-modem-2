"""Exercise the backported driver with a host-side C fixture."""
from pathlib import Path
import subprocess
import tempfile
import unittest


def function(source, name):
    start = source.index(name)
    return source[start:source.index('\n}', start) + 2] + '\n'


def check(code):
    with tempfile.TemporaryDirectory() as work:
        exe = Path(work) / 'check'
        subprocess.run(['cc', '-std=gnu11', '-O2', '-Werror', '-Wall', '-x', 'c', '-', '-o', exe],
                       input=code, text=True, check=True)
        subprocess.run([exe], check=True)


class PCIeWindows(unittest.TestCase):
    def test_pcie_windows(self):
        base = Path(__file__).resolve().parents[1] / 'kernel-port/backport/drivers'
        pcie = (base / 'pci/controller/pcie-mediatek-gen3.c').read_text()
        regs = pcie[pcie.index('#define PCIE_ATR_SRC_ADDR_MSB_OFFSET'):pcie.index('\n\n', pcie.index('#define ATR_PARAM'))]
        check(r"""
#include <stdint.h>
#include <errno.h>
#include <assert.h>
typedef uint32_t u32;
typedef uint64_t u64;
#define __iomem
#define GENMASK(h,l) ((~0U << (l)) & (~0U >> (31-(h))))
#define BIT_ULL(n) (1ULL << (n))
#define SZ_4K 4096
#define IS_ALIGNED(n,a) (!((n) & ((a)-1)))
#define fls64(n) (64-__builtin_clzll(n))
#define writel(v,a) (*(u32 *)(a)=(v))
#define lower_32_bits(n) ((u32)(n))
#define upper_32_bits(n) ((u32)((n)>>32))
#define IORESOURCE_IO 1
""" + regs + '\n' + function(pcie, 'static int mtk_pcie_set_trans_table(') + r"""
int main(void)
{
    u32 t[9][8] = {};
    unsigned n = 0;
    assert(!mtk_pcie_set_trans_table(t,0x30000000,0,0x10000000,0,&n));
    assert(!mtk_pcie_set_trans_table(t,0xc0000000,0,0x4000000,0,&n));
    assert(!mtk_pcie_set_trans_table(t,0xc4000000,0,0x4000000,0,&n));
    assert(n==3 && t[0][0]==0x30000039 && t[1][0]==0xc0000035 && t[2][0]==0xc4000035);
    assert(mtk_pcie_set_trans_table(t,0,1,4096,0,&n)==-EINVAL && n==3);
    assert(mtk_pcie_set_trans_table(t,0,0,0,0,&n)==-EINVAL && n==3);
    assert(!mtk_pcie_set_trans_table(t,0x100001000ULL,0x200001000ULL,0x3000,1,&n));
    assert(n==5 && t[3][0]==0x1019 && t[3][1]==1 && t[3][2]==0x1000 && t[3][3]==2);
    assert(t[3][4]==0x20001 && t[4][0]==0x201b && t[4][2]==0x2000);
    n=7;
    assert(mtk_pcie_set_trans_table(t,0,0,0x3000,0,&n)==-ENOSPC && n==8 && !t[8][0]);
}
""")
