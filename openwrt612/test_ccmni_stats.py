"""Run the two dump helpers with independent driver, per-CPU and qdisc data."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class CcmniStats(unittest.TestCase):
    def test_stats_sources(self):
        tree = Path(__file__).resolve().parents[1] / 'kernel-port/backport'
        c = (tree / 'drivers/misc/mediatek/ccmni/ccmni.c').read_text()
        start = c.index('static unsigned long ccmni_core_rx_drops')
        end = c.index('static void ccmni_dump(', start)
        self.assertEqual(c.count('ccmni_core_rx_drops(dev)'), 2)
        source = """
#include <stdint.h>
#include <assert.h>
typedef uint32_t u32;
typedef uint64_t u64;
struct net_device_core_stats { unsigned long rx_dropped; };
struct net_device { struct net_device_core_stats *core_stats; };
struct Qdisc {
    struct { u64 packets; } bstats;
    struct { u32 qlen; } q;
    struct { u32 drops; } qstats;
};
static int held;
#define __rcu
#define __percpu
#define READ_ONCE(v) (v)
#define per_cpu_ptr(p,c) ((p)+(c))
#define for_each_possible_cpu(c) for ((c)=0; (c)<3; ++(c))
#define rcu_read_lock() (++held)
#define rcu_read_unlock() (--held)
#define rcu_dereference(ptr) (assert(held), (ptr))
#define u64_stats_read(p) (assert(held), *(p))
""" + c[start:end] + """
int main(void)
{
    struct net_device_core_stats cores[] = {{2}, {3}, {11}};
    struct net_device dev = {0};
    struct Qdisc q = {{0x100000005ULL}, {7}, {9}}, *ptr = 0;
    struct ccmni_qstats s;

    assert(ccmni_core_rx_drops(&dev) == 0);
    dev.core_stats = cores;
    assert(ccmni_core_rx_drops(&dev) == 16);
    s = ccmni_read_qstats(&ptr);
    assert(!held && !s.packets && !s.qlen && !s.drops);
    ptr = &q;
    s = ccmni_read_qstats(&ptr);
    assert(!held && s.packets == 0x100000005ULL && s.qlen == 7 && s.drops == 9);
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / 'replay'
            subprocess.run(['cc', '-std=gnu11', '-Wall', '-Werror', '-x', 'c',
                            '-', '-o', out], input=source, text=True, check=True)
            subprocess.run([out], check=True)
