"""Run the Meteor2 CPUFreq callbacks against simulated MCUPM registers."""
from pathlib import Path
import subprocess
import tempfile
import unittest


class CpuFreq(unittest.TestCase):
    def test_controller(self):
        tree = Path(__file__).resolve().parents[1] / 'kernel-port/backport'
        src = (tree / 'drivers/cpufreq/mt6890-mcupm.c').read_text()
        body = src[src.index('#define DVFS_OPPS'):src.index('static int m2_policy')]
        body += src[src.index('static int m2_start'):src.index('static const struct of_device_id')]
        code = r"""
#include <assert.h>
#include <stdint.h>
#include <errno.h>
#include <string.h>
typedef uint32_t u32;
#define __iomem
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(*x))
#define BIT(i) (1ul<<(i))
#define GENMASK(h,l) (((2ul<<(h))-1)&~((1ul<<(l))-1))
#define FIELD_GET(mask,x) (((mask)&(x))>>__builtin_ctzl(mask))
#define CPUFREQ_TABLE_END 0xffffffff
struct regmap { u32 pll; } pll;
struct cpufreq_frequency_table { u32 frequency; };
struct cpufreq_policy { void *driver_data; };
struct device { void *of_node; };
struct platform_device { struct device dev; };
static struct { void *driver_data; } m2_driver;
static u32 sram[1280], msg[40], irq[7];
static int ack, writes, fail;
#define cpufreq_get_driver_data() m2_driver.driver_data
#define num_possible_cpus() 4
#define devm_kzalloc(dev,n,gfp) ((void *)storage)
#define syscon_regmap_lookup_by_phandle(...) (&pll)
#define devm_platform_ioremap_resource(p,n) ((void *[]) {sram,msg,irq})[n]
#define dev_err_probe(dev,err,...) (err)
#define dev_info(...)
#define IS_ERR(x) 0
#define PTR_ERR(x) (-EINVAL)
#define cpufreq_register_driver(d) fail
#define regmap_read(m,r,v) (*(v)=(m)->pll,0)
#define readl(x) (*(u32 *)(x))
#define readl_poll_timeout(r,v,cond,...) ((v)=readl(r),(cond)?0:-ETIMEDOUT)
#define regmap_read_poll_timeout(m,r,v,cond,...) ((v)=(m)->pll,(cond)?0:-ETIMEDOUT)
static uint64_t storage[128];
static void writel(u32 v,void *addr) {
    writes++;
    if (addr==irq+1) {assert(v==2); if (ack) irq[4]|=2;}
    else if (addr==irq+6) {assert(v==2); irq[4]&=~v;}
    else *(u32*)addr=v;
}
""" + body + r"""
int main(void) {
    struct platform_device p={0};
    struct cpufreq_policy policy={storage};
    pll.pll=0x01133b13;
    assert(m2_probe(&p)==-EINVAL && !writes);
    const u32 pcw[] = {
        0x82133b13, 0x021713b1, 0x821a4ec4, 0x021d89d8,
        0x821f89d8, 0x011204ec, 0x81146276, 0x0115cec4,
        0x811884ec, 0x011aac4e, 0x811cd89d, 0x012009d8,
        0x0010d3b1, 0x8011a000, 0x00126c4e, 0x80133b13,
    };
    for (int i=0;i<16;i++) assert(pll_khz(pcw[i])==mhz[i]*1000);
    assert(pll_khz(pll.pll)==1000000);
    for (int i=0;i<16;i++) sram[4+i]=mhz[15-i];
    sram[20]=0xdeadba5e;
    irq[0]=2;
    assert(m2_probe(&p)==-EBUSY && !writes);
    irq[0]=0;
    assert(m2_probe(&p)==-ETIMEDOUT && !sram[0x37c/4]);
    ack=1; irq[4]=8; msg[20]=1;
    assert(m2_probe(&p)==-EIO && irq[4]==8);
    msg[20]=0; fail=-ENODEV;
    assert(m2_probe(&p)==-ETIMEDOUT && !m2_driver.driver_data);
    pll.pll=0x011204ec;
    assert(m2_probe(&p)==-ENODEV && !m2_driver.driver_data);
    assert(sram[0x37c/4]==5);
    fail=0;
    pll.pll=0x011204ec;
    assert(m2_probe(&p)==0 && sram[0x37c/4]==5);
    assert(m2_get(0)==937000);
    pll.pll=0x80133b13;
    assert(m2_get(0)==2000000);
    assert(m2_target(&policy,16)==-EINVAL);
    assert(m2_target(&policy,0)==-ETIMEDOUT && sram[0x37c/4]==5);
    pll.pll=0x82133b13;
    assert(!m2_target(&policy,0) && m2_get(0)==500000);
    assert(!sram[0x37c/4] && irq[4]==8);
    return 0;
}
"""
        with tempfile.TemporaryDirectory() as td:
            out = Path(td)/'test'
            subprocess.run(['cc','-O2','-x','c','-','-o',out],input=code,text=True,check=True)
            subprocess.run([out],check=True)
