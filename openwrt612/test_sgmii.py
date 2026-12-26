"""Run both MT6890 analogue sequences with injected register failures."""
from pathlib import Path
import subprocess
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] /
          'kernel-port/backport/drivers/net/ethernet/mediatek/mtk_sgmii_mt6890.c')

PRELUDE = r"""
#include <assert.h>
#include <errno.h>
#include <stdint.h>
#include <stddef.h>
#define MTK_MAX_DEVS 2
#define BIT(n) (1U << (n))
#define GENMASK(h,l) ((~0U >> (31-(h))) & (~0U << (l)))
#define dev_info(...) ((void)0)
#define usleep_range(a,b) ((void)0)
#define IS_ERR(p) ((p) == NULL)
#define PTR_ERR(p) (-EAGAIN)
typedef enum { PHY_INTERFACE_MODE_NA, SGMII, PHY_INTERFACE_MODE_2500BASEX } phy_interface_t;
struct regmap { int dummy; };
struct device_node { int dummy; };
struct device { struct device_node *of_node; };
struct mtk_eth {
    struct device *dev;
    struct regmap *sgmii_phy_regmap[2];
    phy_interface_t sgmii_phy_mode[2];
};
static struct device_node node;
static struct regmap regs;
static int step, fail, lost, deferred;
#define of_parse_phandle(...) (lost ? NULL : &node)
#define of_node_put(n) ((void)(n))
#define syscon_node_to_regmap(n) (deferred ? NULL : &regs)
static int regmap_write(struct regmap *p, unsigned a, unsigned v)
{
    assert(p == &regs);
    return ++step == fail ? -EIO : 0;
}
static int regmap_read(struct regmap *p, unsigned a, unsigned *out)
{
    *out = 0;
    return regmap_write(p, a, 0);
}
#define regmap_update_bits(p,a,m,v) regmap_write(p,a,(v)&(m))
"""

CHECK = """
#define configure mtk_sgmii_phy_mt6890_config
int main(void)
{
    struct device dev = {&node};
    struct mtk_eth one = {.dev=&dev, .sgmii_phy_regmap={&regs,&regs}}, two = one;
    assert(configure(&one, -1, SGMII) == -EINVAL);
    assert(configure(&one, MTK_MAX_DEVS, SGMII) == -EINVAL);
    lost = 1;
    assert(configure(&one, 0, SGMII) == -ENODEV);
    lost = 0;
    deferred = 1;
    assert(configure(&one, 0, SGMII) == -EAGAIN);
    deferred = 0;
    assert(!step);
    for (int id = 0; id < 2; id++) {
        phy_interface_t mode = id ? PHY_INTERFACE_MODE_2500BASEX : SGMII;
        step = 0;
        assert(!configure(&one,id,mode));
        int length = step;
        assert(length > 3);
        assert(!configure(&one,id,mode) && step == length);
        assert(!configure(&two,id,mode) && step == 2*length);
        for (int i = 1; i <= length; i++) {
            one.sgmii_phy_mode[id] = id ? SGMII : PHY_INTERFACE_MODE_2500BASEX;
            step = 0;
            fail = i;
            assert(configure(&one,id,mode) == -EIO && step == i);
            assert(one.sgmii_phy_mode[id] == PHY_INTERFACE_MODE_NA);
            fail = step = 0;
            assert(!configure(&one,id,mode) && step == length);
            assert(!configure(&one,id,mode) && step == length);
        }
    }
    return 0;
}
"""


class Sgmii(unittest.TestCase):
    def test_retry_and_skip(self):
        src = SOURCE.read_text()
        body = src[src.index("#define PHY_STEP"):src.index("void mtk_hw_init_mt6890")]
        with tempfile.TemporaryDirectory() as work:
            test = Path(work) / "sgmii"
            subprocess.run(["cc", "-std=gnu11", "-Wall", "-Werror", "-x", "c",
                            "-", "-o", test], check=True, text=True, input=PRELUDE + body + CHECK)
            subprocess.run([test], check=True)
