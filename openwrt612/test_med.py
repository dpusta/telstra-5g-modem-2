"""Compile the MED ABI helpers and exercise the WO command gate on the host."""
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / 'kernel-port/scripts'
PATCH = (SCRIPTS / 'mt6890-med.patch').read_text()


def additions(name):
    hunk = PATCH.split('/' + name + '\n@@', 1)[1].split('\n--- ', 1)[0]
    return '\n'.join(line[1:] for line in hunk.splitlines() if line.startswith('+'))


class Med(unittest.TestCase):
    def run_c(self, source):
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / 'test'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c',
                            '-', '-o', binary], input=source, text=True, check=True)
            subprocess.run([binary], check=True)

    def test_ring_layout(self):
        source = """
#include <stdint.h>
#include <stdbool.h>
#include <assert.h>
#include <errno.h>
#include <endian.h>
#include <string.h>
typedef uint32_t u32, __le32;
typedef uint64_t u64;
typedef uint16_t u16;
typedef uint8_t u8;
#define cpu_to_le32 htole32
#define le32_to_cpu le32toh
"""
        self.run_c(source + additions('med_layout.h') + '\n' +
                   additions('med_desc.h') + """
int main(void)
{
    struct med_init out;
    const u32 expected[] = {
        0, 0x6f180000, 0x5eec0, 0x6f1deec0, 0x20d00,
        0x6f2208c0, 0x38720, 0x6f258fe0, 0xb4a0, 0x6f264480, 0x2a940,
        0x6f28edc0, 0x80f80, 0x6f30fd40, 0x189c0, 0x6f1ffbc0, 0x20d00, 0
    };
    assert(sizeof(out) == sizeof(expected));
    assert(!med_build_init(0x6f000000, 0x328700, &out));
    for (int i = 0; i < 18; i++) {
        u32 v;
        memcpy(&v, (char *)&out + 4*i, 4);
        assert(le32toh(v) == expected[i]);
    }
    assert(med_build_init(0x6f000001, 0x328700, &out) == -EINVAL);
    assert(med_build_init(UINT64_MAX, 0x328700, &out) == -EINVAL);
    assert(med_build_init(0x70000000, 0x328700, &out) == -EINVAL);
    assert(med_build_init(0x60000000, 0x328701, &out) == -EINVAL);
    u32 info[MED_INFO_WORDS] = {0x60001000, 92, [16] = 0x30};
    assert(med_loader_valid(info, 0x60001000, 0x6000105b));
    assert(!med_loader_valid(info, 0x60001000, 0x6000105a));
    struct med_host v = med_decode(htole32(0xa6b58abc), htole32(0x98760027));
    assert(v.entry == 0xabc && v.host && v.reason == 21 && v.last);
    assert(v.pit_count == 26 && v.pit_low == 20 && v.host_count == 39 && v.bid == 0x9876);
}
""")

    def test_wo_gate(self):
        code = additions('mt7915/mcu.c').split('\n}', 1)[0] + '\n}'
        self.run_c("""
#include <assert.h>
#define CONFIG_NET_MEDIATEK_SOC_WED 1
struct mtk_wed_device { int flags; };
struct mt7915_dev { struct { struct { struct mtk_wed_device wed; } mmio; } mt76; };
#define mtk_wed_device_active(w) ((w)->flags & 1)
#define mtk_wed_sw_reorder(w) ((w)->flags & 2)
#define mtk_wed_get_rx_capa(w) ((w)->flags & 4)
#define mtk_wed_device_update_msg(w, cmd, data, len) (-42)
""" + code + """
int main(void)
{
    struct mt7915_dev dev = {0};
    for (int n = 0; n < 8; n++) {
        dev.mt76.mmio.wed.flags = n;
        assert(mt7915_mcu_wo_update(&dev, 4, &dev, sizeof(dev)) == (n == 7 ? -42 : 0));
    }
}
""")

    def test_probe_preserves_early_fault(self):
        func = 'static bool med_boot_initial'
        code = func + additions('medmcu/transport.c').split(func, 1)[1].split('\n}', 1)[0] + '\n}'
        self.run_c("""
#include <stdbool.h>
#include <stdint.h>
#include <assert.h>
typedef uint32_t u32;
struct med_ipi { void *core; };
enum { OFF, BOOTING, READY, FAILED };
static int phase, writes;
static int atomic_cmpxchg(int *p, int old, int new)
{
    int prev = *p;
    if (prev == old)
        *p = new;
    return prev;
}
static void writel(u32 value, void *reg)
{
    writes++;
    *(u32 *)reg = value;
}
""" + code + """
int main(void)
{
    u32 core[32] = {0};
    struct med_ipi ip = {core};
    phase = FAILED;
    assert(!med_boot_initial(&ip, 1, 2));
    assert(!writes && phase == FAILED);
    phase = OFF;
    assert(med_boot_initial(&ip, 0x6f000000, 0x328700));
    assert(phase == BOOTING && writes == 3 && core[0] == 1);
    assert(core[17] == 0x6f000000 && core[18] == 0x328700);
    phase = READY;
    assert(!med_boot_initial(&ip, 1, 2) && phase == READY && writes == 3);
}
""")

    def test_fe_handoff(self):
        func = 'static int med_prepare_fe'
        code = func + additions('mtk_ppe_offload.c').split(func, 1)[1].split('\n}', 1)[0] + '\n}'
        self.run_c("""
#include <stdbool.h>
#include <assert.h>
#include <errno.h>
typedef unsigned u32;
struct mtk_eth { bool med_owns_dma, pse_initialized; unsigned state, dma_refcnt; };
enum { MTK_RESETTING, RST_GL_PSE, MTK_RST_GL };
static unsigned polls, busy, writes;
#define test_bit(bit,p) (*(p) & (1u << (bit)))
#define refcount_read(p) (*(p))
#define readl_poll_timeout(addr,v,ok,...) ((v) = (++polls == busy) ? 8 : 0, !(ok))
static void mtk_w32(struct mtk_eth *eth, u32 v, u32 reg)
{
    assert(!eth->med_owns_dma && !eth->dma_refcnt);
    assert(reg == MTK_RST_GL && v == (writes ? 0 : RST_GL_PSE));
    writes++;
}
""" + code + """
int main(void)
{
    struct mtk_eth e = { .state = 1 };
    assert(med_prepare_fe(&e) == -EBUSY && !polls && !writes);
    e.state = 0;
    busy = 1;
    assert(med_prepare_fe(&e) == -EBUSY && !writes && !e.med_owns_dma);
    e.dma_refcnt = 1;
    assert(med_prepare_fe(&e) == -EBUSY && !writes && !e.med_owns_dma);
    e.dma_refcnt = 0;
    busy = polls + 2;
    assert(med_prepare_fe(&e) == -EBUSY && writes == 2 && !e.med_owns_dma);
    assert(!med_prepare_fe(&e) && writes == 2 && e.med_owns_dma);
    assert(med_prepare_fe(&e) == -EBUSY && writes == 2);
    e = (struct mtk_eth){ .dma_refcnt = 1, .pse_initialized = true };
    assert(!med_prepare_fe(&e) && writes == 2 && e.med_owns_dma);
    e = (struct mtk_eth){0};
    writes = 0;
    assert(!med_prepare_fe(&e) && writes == 2 && e.med_owns_dma);
}
""")

    def test_fe_publication_order(self):
        tr = additions('medmcu/transport.c')
        setup = tr.split('static int setup_dma(', 1)[1].split('\n}', 1)[0]
        self.assertNotIn('of_find_compatible_node', tr)
        self.assertIn('of_parse_phandle(dev->of_node, "memory-region", 0)', tr)
        before, after = setup.split('return PTR_ERR(fe);')
        self.assertLess(before.index('dmam_alloc_coherent'), before.index('med_claim_fe'))
        self.assertNotIn('writel(', before)
        self.assertNotIn('memset_io(', before)
        self.assertNotIn('return -', after)
        probe = tr.split('static int med_probe(', 1)[1]
        self.assertLess(probe.index('setup_dma('), probe.index('gMedmcuDrb0PhyBase ='))
        soc = additions('mtk_eth_soc.c')
        self.assertIn('soc->qdma_v2 && !eth->med_owns_dma', soc)
        self.assertIn('if (eth->med_owns_dma)', soc)
