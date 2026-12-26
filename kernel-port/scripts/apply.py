#!/usr/bin/env python3
"""Apply our small, idempotent edits to the 6.12.122 tree at /k/linux.
The big code comes from the backport/ overlay; this only registers it."""
import sys, pathlib

K = pathlib.Path("/k/linux")

def read(p): return (K / p).read_text()
def write(p, s): (K / p).write_text(s)

def guard(txt, marker):
    """True if the edit is already present (skip)."""
    return marker in txt

def insert_before_endmenu(path, stanza, marker):
    txt = read(path)
    if guard(txt, marker): return
    i = txt.rfind("endmenu")
    if i < 0: sys.exit(f"{path}: no endmenu found")
    write(path, txt[:i] + stanza + "\n" + txt[i:])

def append_line(path, line, marker):
    txt = read(path)
    if guard(txt, marker): return
    if not txt.endswith("\n"): txt += "\n"
    write(path, txt + line + "\n")

# 1) clock driver Kconfig
insert_before_endmenu("drivers/clk/mediatek/Kconfig", """config COMMON_CLK_MT6890
	bool "Clock driver for MediaTek MT6890"
	depends on ARM64 || COMPILE_TEST
	select COMMON_CLK_MEDIATEK
	default ARCH_MEDIATEK
	help
	  This driver supports MediaTek MT6890 (T750) system clocks
	  (topckgen/infracfg/pericfg/apmixedsys), from the vendor SDK source.
""", "COMMON_CLK_MT6890")

# 2) clock driver Makefile
append_line("drivers/clk/mediatek/Makefile",
            "obj-$(CONFIG_COMMON_CLK_MT6890) += clk-mt6890.o clk-bringup-mt6890.o",
            "COMMON_CLK_MT6890")

# 3) pinctrl Kconfig
insert_before_endmenu("drivers/pinctrl/mediatek/Kconfig", """config PINCTRL_MT6880
	bool "MediaTek MT6880 pin control"
	depends on OF
	depends on ARM64 || COMPILE_TEST
	default ARM64 && ARCH_MEDIATEK
	select PINCTRL_MTK_PARIS
	help
	  Pin controller and GPIO driver for MediaTek MT6890/MT6880 (paris),
	  from the vendor SDK source.
""", "PINCTRL_MT6880")

# 4) pinctrl Makefile
append_line("drivers/pinctrl/mediatek/Makefile",
            "obj-$(CONFIG_PINCTRL_MT6880)		+= pinctrl-mt6880.o",
            "PINCTRL_MT6880")

# 5) eMMC host: accept this board's msdc; first try reuses MT8183 host data
path = "drivers/mmc/host/mtk-sd.c"
txt = read(path)
if "mt6880-mmc" not in txt:
    anchor = '{ .compatible = "mediatek,mt8183-mmc", .data = &mt8183_compat},'
    if anchor not in txt: sys.exit(f"{path}: anchor not found")
    txt = txt.replace(
        anchor,
        anchor + '\n\t{ .compatible = "mediatek,mt6880-mmc", .data = &mt8183_compat}, /* Telstra 5G Modem 2 (MT6890): first bring-up, MT8183 host data */')
    write(path, txt)

# 6) our device tree
append_line("arch/arm64/boot/dts/mediatek/Makefile",
            "dtb-$(CONFIG_ARCH_MEDIATEK) += mt6890-meteor2.dtb",
            "mt6890-meteor2.dtb")

# ---------------------------------------------------------------------------
# 7) GMAC (gmac): MT6890 SoC data grafted onto mainline's mtk_eth_soc.
#    Facts taken from the vendor fork (mt6890_data, ana_rgc3=0x128, the eight
#    net_sel/med_sel... clock names, SGMII at 10060000/10070000).
# ---------------------------------------------------------------------------
ETHH = "drivers/net/ethernet/mediatek/mtk_eth_soc.h"
txt = read(ETHH)
if "MTK_CLK_MT6890_NET_SEL" not in txt:
    anchor = "\tMTK_CLK_MAX\n};"
    if anchor not in txt: sys.exit(f"{ETHH}: enum anchor not found")
    txt = txt.replace(anchor, """	MTK_CLK_MT6890_NET_SEL,
	MTK_CLK_MT6890_MED_SEL,
	MTK_CLK_MT6890_NET_500_SEL,
	MTK_CLK_MT6890_MED_MCU_SEL,
	MTK_CLK_MT6890_WED_MCU_SEL,
	MTK_CLK_MT6890_NET_2X_SEL,
	MTK_CLK_MT6890_SGMII_SEL,
	MTK_CLK_MT6890_SGMII_SBUS_SEL,
	MTK_CLK_MAX
};""")
    bitmap = """
/* MT6890 (from the vendor driver): the netsys clock gates we manage */
#define MT6890_CLKS_BITMAP	(BIT_ULL(MTK_CLK_MT6890_NET_SEL) | \\
	 BIT_ULL(MTK_CLK_MT6890_MED_SEL) | BIT_ULL(MTK_CLK_MT6890_NET_500_SEL) | \\
	 BIT_ULL(MTK_CLK_MT6890_MED_MCU_SEL) | BIT_ULL(MTK_CLK_MT6890_WED_MCU_SEL) | \\
	 BIT_ULL(MTK_CLK_MT6890_NET_2X_SEL) | BIT_ULL(MTK_CLK_MT6890_SGMII_SEL) | \\
	 BIT_ULL(MTK_CLK_MT6890_SGMII_SBUS_SEL))
"""
    e = txt.rfind("#endif")
    txt = txt[:e] + bitmap + "\n" + txt[e:]
    write(ETHH, txt)

ETHC = "drivers/net/ethernet/mediatek/mtk_eth_soc.c"
txt = read(ETHC)
if "mt6890_data" not in txt:
    anchor = '\t"top_netsys_warp_sel",'
    if anchor not in txt: sys.exit(f"{ETHC}: names anchor not found")
    txt = txt.replace(anchor, anchor + """
	"net_sel",
	"med_sel",
	"net_500_sel",
	"med_mcu_sel",
	"wed_mcu_sel",
	"net_2x_sel",
	"sgmii_sel",
	"sgmii_sbus_sel",""")

    data = """static const struct mtk_soc_data mt6890_data = {
	/* register layout matches the classic (mt7622-generation) map on the
	 * SGMII paths this board uses; PPE offload is left off for bring-up.
	 * MTK_QDMA: the vendor driver transmits through QDMA (irq[1]) and
	 * receives through PDMA (irq[2]), like MT7622; without it mainline
	 * would use its MT7628-only PDMA transmit path.
	 * MTK_MUX_GMAC12_TO_GEPHY_SGMII: sets ETHSYS_SYSCFG0 bit 9 (GMAC1) and
	 * bit 8 (GMAC2) to connect the GMACs to their SerDes; the vendor
	 * driver ends its SGMII path setup with exactly those two bits
	 * (0x3 << 8). Without it nothing sets them. */
	.reg_map = &mtk_reg_map,
	.ana_rgc3 = 0x128,
	.caps = MTK_GMAC1_SGMII | MTK_GMAC2_SGMII | MTK_QDMA |
		MTK_MUX_GMAC12_TO_GEPHY_SGMII,
	.hw_features = MTK_HW_FEATURES,
	.required_clks = MT6890_CLKS_BITMAP,
	.required_pctl = false,
	.version = 1,
	.tx = {
		.desc_size = sizeof(struct mtk_tx_dma),
		.dma_max_len = MTK_TX_DMA_BUF_LEN,
		.dma_len_offset = 16,
		.dma_size = MTK_DMA_SIZE(2K),
		.fq_dma_size = MTK_DMA_SIZE(2K),
	},
	.rx = {
		.desc_size = sizeof(struct mtk_rx_dma),
		.irq_done_mask = MTK_RX_DONE_INT,
		.dma_l4_valid = RX_DMA_L4_VALID,
		.dma_size = MTK_DMA_SIZE(2K),
		.dma_max_len = MTK_TX_DMA_BUF_LEN,
		.dma_len_offset = 16,
	},
};

static const struct of_device_id of_mtk_match[] = {"""
    anchor = "static const struct of_device_id of_mtk_match[] = {"
    if anchor not in txt:
        anchor = "const struct of_device_id of_mtk_match[] = {"
        data = data.replace("static const struct of_device_id of_mtk_match[] = {", anchor)
    if anchor not in txt: sys.exit(f"{ETHC}: of anchor not found")
    txt = txt.replace(anchor, data, 1)
    a2 = '\t{ .compatible = "mediatek,mt7988-eth", .data = &mt7988_data },'
    if a2 not in txt: sys.exit(f"{ETHC}: of tail anchor not found")
    txt = txt.replace(a2, a2 + '\n\t{ .compatible = "mediatek,mt6890-eth", .data = &mt6890_data },')
    write(ETHC, txt)

if "MTK_CCCI_DEVICES" not in txt:
    insert_before_endmenu("drivers/misc/Kconfig",
                          'source "drivers/misc/mediatek/Kconfig"\n',
                          "drivers/misc/mediatek/Kconfig")

path = "drivers/misc/Makefile"
txt = read(path)
if "mediatek/" not in txt:
    if not txt.endswith("\n"): txt += "\n"
    write(path, txt + "obj-y += mediatek/\n")

# ---------------------------------------------------------------------------
# 7b) MT6890 SGMII companion analog block ("sgmiisys_phy" / vendor
#     MTK_SGMII_PHY feature). The register sequences live in the added file
#     drivers/net/ethernet/mediatek/mtk_sgmii_mt6890.c; this wires it in.

ETHH = "drivers/net/ethernet/mediatek/mtk_eth_soc.h"
txt = read(ETHH)
if "sgmii_phy_regmap" not in txt:
    a = "\tstruct phylink_pcs\t\t*sgmii_pcs[MTK_MAX_DEVS];"
    if a not in txt: sys.exit(f"{ETHH}: sgmii_pcs anchor not found")
    txt = txt.replace(a, a + """
\tstruct regmap\t\t\t*sgmii_phy_regmap[MTK_MAX_DEVS];""")
    i = txt.rfind("#endif")
    txt = txt[:i] + ("void mtk_sgmii_phy_mt6890_config(struct mtk_eth *eth, int id,\n"
                     "\t\t\t\t phy_interface_t interface);\n"
                     "void mtk_hw_init_mt6890(struct mtk_eth *eth);\n\n") + txt[i:]
    write(ETHH, txt)

txt = read(ETHC)
if "mediatek,sgmiisys_phy" not in txt:
    a = """\t\teth->sgmii_pcs[i] = mtk_pcs_lynxi_create(eth->dev, regmap,
\t\t\t\t\t\t\t eth->soc->ana_rgc3,
\t\t\t\t\t\t\t flags);
\t}"""
    if a not in txt: sys.exit(f"{ETHC}: sgmii init anchor not found")
    txt = txt.replace(a, """\t\teth->sgmii_pcs[i] = mtk_pcs_lynxi_create(eth->dev, regmap,
\t\t\t\t\t\t\t eth->soc->ana_rgc3,
\t\t\t\t\t\t\t flags);

\t\t/* MT6890: companion SGMII PHY analog block (optional) */
\t\tnp = of_parse_phandle(eth->dev->of_node, "mediatek,sgmiisys_phy", i);
\t\tif (np) {
\t\t\teth->sgmii_phy_regmap[i] = syscon_node_to_regmap(np);
\t\t\tif (IS_ERR(eth->sgmii_phy_regmap[i]))
\t\t\t\teth->sgmii_phy_regmap[i] = NULL;
\t\t\tof_node_put(np);
\t\t}
\t}""")
    # analog init: in mtk_mac_finish(), i.e. after the PCS is configured and
    # before the GMAC is connected to the SerDes (the vendor's order)
    a = """\t/* Enable SGMII */
\tif (interface == PHY_INTERFACE_MODE_SGMII ||
\t    phy_interface_mode_is_8023z(interface))
\t\tregmap_update_bits(eth->ethsys, ETHSYS_SYSCFG0,
\t\t\t\t   SYSCFG0_SGMII_MASK, mac->syscfg0);"""
    if txt.count(a) != 1: sys.exit(f"{ETHC}: mac_finish anchor not found")
    txt = txt.replace(a, """\t/* MT6890: SerDes analog init, then connect the GMAC (vendor order);
\t * no-op without mediatek,sgmiisys_phy in DT */
\tif (interface == PHY_INTERFACE_MODE_SGMII ||
\t    phy_interface_mode_is_8023z(interface))
\t\tmtk_sgmii_phy_mt6890_config(eth, mac->id, interface);

""" + a)
    # first reset: PPE only, as the vendor kernel (its FE reset is commented out): LK powers NETSYS and sets up the MED
    # engine (medmcu firmware, medhw-gc microcode) before the kernel starts, and an FE reset would undo that state
    a = "\tethsys_reset(eth, RSTCTRL_ETH | RSTCTRL_FE | val);\n"
    if txt.count(a) != 1: sys.exit(f"{ETHC}: hw_reset anchor not found")
    txt = txt.replace(a, """\tif (of_device_is_compatible(eth->dev->of_node, "mediatek,mt6890-eth"))
\t\tethsys_reset(eth, val);		/* MT6890: PPE only, as the vendor kernel */
\telse
\t\tethsys_reset(eth, RSTCTRL_ETH | RSTCTRL_FE | val);
""")
    # MDC clock: the vendor kernel never writes PPSC and runs MDIO at the hardware default; mainline programs the
    # divider and turbo bit for MT7622/MT7986 clocks. Keep the default on MT6890.
    a = "static void mtk_mdio_config(struct mtk_eth *eth)\n{\n\tu32 val;\n"
    if txt.count(a) != 1: sys.exit(f"{ETHC}: mdio_config anchor not found")
    txt = txt.replace(a, a + """
\tif (of_device_is_compatible(eth->dev->of_node, "mediatek,mt6890-eth"))
\t\treturn;		/* MT6890: hardware default MDC, as the vendor kernel */
""")
    # ETHSYS 0x408 (DMA_AG_MAP, coherency on MT7622/MT7986): the vendor kernel never writes it on MT6890 and its
    # meaning there is unknown; leave it alone
    a = "\tif (eth->ethsys)\n\t\tregmap_update_bits(eth->ethsys, ETHSYS_DMA_AG_MAP, dma_mask,\n"
    if txt.count(a) != 1: sys.exit(f"{ETHC}: DMA_AG_MAP anchor not found")
    txt = txt.replace(a, "\tif (eth->ethsys &&\n\t    !of_device_is_compatible(eth->dev->of_node, \"mediatek,mt6890-eth\"))\n\t\tregmap_update_bits(eth->ethsys, ETHSYS_DMA_AG_MAP, dma_mask,\n")
    # vendor PSE/GDM/CDM thresholds at the end of mtk_hw_init()
    a = "\treturn 0;\n\nerr_disable_pm:\n"
    if txt.count(a) != 1: sys.exit(f"{ETHC}: hw_init tail anchor not found")
    txt = txt.replace(a, """\tif (of_device_is_compatible(eth->dev->of_node, "mediatek,mt6890-eth"))
\t\tmtk_hw_init_mt6890(eth);

""" + a)
    write(ETHC, txt)

path = "drivers/net/ethernet/mediatek/Makefile"
txt = read(path)
if "mtk_sgmii_mt6890.o" not in txt:
    txt = txt.replace("mtk_eth-y := mtk_eth_soc.o",
                      "mtk_eth-y := mtk_eth_soc.o mtk_sgmii_mt6890.o")
    write(path, txt)

# ---------------------------------------------------------------------------
# 8) eCCCI/ccmni/ccci_util: 4.19 -> 6.12 API fixes in the copied vendor tree.
#    Mechanical changes only; semantics-preserving. The rest of the drift is
#    handled by the force-included linux/mtk_ccci_compat.h shim.
# ---------------------------------------------------------------------------
import re as _re

def sub_all(path, old, new, count=None):
    """Replace old->new in a copied vendor file; must find at least one."""
    p = K / path
    txt = p.read_text()
    if old not in txt:
        sys.exit(f"{path}: expected pattern not found: {old[:60]!r}")
    n = txt.count(old) if count is None else count
    p.write_text(txt.replace(old, new, n))

M = "drivers/misc/mediatek"

# atomic_set() became void (4.x) -> callers must not return its value
def try_sub(path, old, new):
    p = K / path
    txt = p.read_text()
    if old in txt:
        p.write_text(txt.replace(old, new))

for f in (f"{M}/eccci/hif/ccci_hif_cldma.h", f"{M}/eccci/hif/ccci_hif_dpmaif.h",
          f"{M}/eccci/hif/ccci_hif_ccif.h"):
    try_sub(f, "return atomic_set(&", "atomic_set(&")
# insert the explicit return after each converted assignment
for f in (f"{M}/eccci/hif/ccci_hif_cldma.h", f"{M}/eccci/hif/ccci_hif_dpmaif.h",
          f"{M}/eccci/hif/ccci_hif_ccif.h"):
    p = K / f
    txt = p.read_text()
    txt = _re.sub(r"(atomic_set\(&(?:md_ctrl|hif_ctrl)->wakeup_src, value\);)",
                  r"\1\n\t\treturn 0;", txt)
    p.write_text(txt)

# the inserted return landed between the if-body and its else; re-brace
for f in (f"{M}/eccci/hif/ccci_hif_cldma.h", f"{M}/eccci/hif/ccci_hif_dpmaif.h",
          f"{M}/eccci/hif/ccci_hif_ccif.h"):
    p = K / f
    txt = p.read_text()
    txt = _re.sub(r"(\tif \((?:md_ctrl|hif_ctrl|hif_dpmaif_ctrl)\)\n)"
                  r"(\t+atomic_set\(&(?:md_ctrl|hif_ctrl)->wakeup_src, value\);\n)"
                  r"(\t\treturn 0;\n)"
                  r"(\telse\n)"
                  r"(\t\treturn -1;)",
                  r"\1{\2\3\t} else {\n\5\n\t}", txt)
    p.write_text(txt)

# dpmaif driver: same atomic_set() void change + syscore signature
try_sub(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
        "ret = atomic_set(&dpmaif_ctrl->wakeup_src, para[0]);",
        "atomic_set(&dpmaif_ctrl->wakeup_src, para[0]);\n\t\tret = 0;")
try_sub(f"{M}/eccci/hif/ccci_hif_dpmaif.c", "static int dpmaif_syssuspend(void)",
        "static void dpmaif_syssuspend(void *data)")
try_sub(f"{M}/eccci/hif/ccci_hif_dpmaif.c", "static void dpmaif_sysresume(void)",
        "static void dpmaif_sysresume(void *data)")

# cldma driver's own dump_status implementation/callsite miss the data arg
# that struct ccci_hif_ops declares (vendor bug hidden by older headers)
try_sub(f"{M}/eccci/hif/ccci_hif_cldma.c",
        "static int md_cldma_hif_dump_status(unsigned char hif_id,\n\tenum MODEM_DUMP_FLAG flag, int length)",
        "static int md_cldma_hif_dump_status(unsigned char hif_id,\n\tenum MODEM_DUMP_FLAG flag, void *data, int length)")
try_sub(f"{M}/eccci/hif/ccci_hif_cldma.c",
        "md_ctrl->ops->dump_status(CLDMA_HIF_ID,\n\t\t\t\t\tDUMP_FLAG_CLDMA, -1);",
        "md_ctrl->ops->dump_status(CLDMA_HIF_ID,\n\t\t\t\t\tDUMP_FLAG_CLDMA, NULL, -1);")

# cldma hif's dump_status wrapper forgot the void *data argument (ops has 4)
sub_all(f"{M}/eccci/hif/ccci_hif_cldma.h",
        "return md_ctrl->ops->dump_status(hif_id, dump_flag, length);",
        "return md_ctrl->ops->dump_status(hif_id, dump_flag, NULL, length);")

# class_create() lost its struct module *owner argument (6.4)
for f in (f"{M}/eccci/ccci_core.c", f"{M}/ccci_util/ccci_util_broadcast.c"):
    sub_all(f, "class_create(THIS_MODULE, ", "class_create(")

# vma->vm_flags became write-masked (6.3)
sub_all(f"{M}/eccci/port/port_smem.c", "vma->vm_flags |= VM_IO;",
        "vm_flags_set(vma, VM_IO);")

# struct timespec/getnstimeofday removed from in-kernel use (5.x/6.x)
TIME_FILES = [f"{M}/ccmni/ccmni.c", f"{M}/eccci/ccci_modem.c",
              f"{M}/ccmni/ccmni.h"]
for f in TIME_FILES:
    p = K / f
    txt = p.read_text()
    txt = txt.replace("struct timespec ", "struct timespec64 ")
    txt = txt.replace("getnstimeofday(", "ktime_get_real_ts64(")
    txt = txt.replace("timespec_sub(", "timespec64_sub(")
    p.write_text(txt)

# struct timeval users -> timespec64 (only tv_sec/tv_nsec fields are used)
for f in (f"{M}/ccci_util/ccci_util_broadcast.c",
          f"{M}/ccci_util/ccci_private_log.c",
          f"{M}/eccci/ccci_modem.c",
          f"{M}/eccci/fsm/mdee_dumper_v1.c",
          f"{M}/eccci/fsm/mdee_dumper_v2.c",
          f"{M}/eccci/port/port_ipc.c",
          f"{M}/ccmni/ccmni.h"):
    p = K / f
    txt = p.read_text()
    txt = txt.replace("struct timeval", "struct timespec64")
    txt = txt.replace("do_gettimeofday(&", "ktime_get_real_ts64(&")
    p.write_text(txt)

# proc_create()/proc_create_data() now take struct proc_ops (6.8)
for f, ops in ((f"{M}/ccmni/ccmni.c", ("ccmni_fops", "ccmni_idu_fops")),
               (f"{M}/ccci_util/ccci_private_log.c",
                ("ccci_log_fops", "ccci_dump_fops"))):
    p = K / f
    txt = p.read_text()
    for name in ops:
        m = _re.search(r"static const struct file_operations " + name +
                       r" = \{(.*?)\n\};", txt, _re.S)
        if not m:
            sys.exit(f"{f}: fops {name} not found")
        body = m.group(1)
        body = _re.sub(r"\n\s*\.owner\s*=\s*THIS_MODULE,", "", body)
        for a, b in ((".open", ".proc_open"), (".read", ".proc_read"),
                     (".write", ".proc_write"), (".release", ".proc_release"),
                     (".poll", ".proc_poll"), (".llseek", ".proc_lseek")):
            body = body.replace(a + " ", b + " ").replace(a + "\t", b + "\t")
            body = body.replace(a + "=", b + "=")
        if ".proc_lseek" not in body:
            body = body.rstrip() + "\n\t.proc_lseek = default_llseek,\n"
        txt = (txt[:m.start()]
               + "static const struct proc_ops " + name + " = {" + body + "};"
               + txt[m.end():])
    p.write_text(txt)

# PDE_DATA() renamed (5.17)
sub_all(f"{M}/ccmni/ccmni.c", "PDE_DATA(inode)", "pde_data(inode)")

# for_primary_ifa()/endfor_ifa() replaced by RCU iterators (5.11); the old
# macro also declared the `ifa` cursor itself, so declare it explicitly
sub_all(f"{M}/ccmni/ccmni.c", "\trcu_read_lock();\n\tfor_primary_ifa(in_dev) {",
        "\tstruct in_ifaddr *ifa;\n\n\trcu_read_lock();\n\tin_dev_for_each_ifa_rcu(ifa, in_dev) {")
sub_all(f"{M}/ccmni/ccmni.c", "endfor_ifa(in_dev);", ";")

# ethtool users must include the header explicitly now
sub_all(f"{M}/ccmni/ccmni.c", "#include <linux/netdevice.h>",
        "#include <linux/netdevice.h>\n#include <linux/ethtool.h>")

# netdev rx_dropped moved into stats; ndo_tx_timeout gained queue_index
sub_all(f"{M}/ccmni/ccmni.c", "atomic_long_read(&dev->rx_dropped)",
        "dev->stats.rx_dropped")
sub_all(f"{M}/ccmni/ccmni.c",
        "static void ccmni_tx_timeout(struct net_device *dev)\n{",
        "static void ccmni_tx_timeout(struct net_device *dev, unsigned int txqueue)\n{")

# kobj_type.default_attrs removed (5.14): wrap attrs in a group
def fix_ktype(path):
    p = K / path
    txt = p.read_text()
    m = _re.search(r"(static struct kobj_type (\w+) = \{[^}]*?)\.default_attrs = (\w+)", txt, _re.S)
    if not m:
        return
    kt, attrs = m.group(2), m.group(3)
    group = ("static const struct attribute_group %s_attrs_group = {\n"
             "\t.attrs = %s,\n};\n\n" % (kt, attrs))
    m = _re.search(r"static struct kobj_type " + kt, txt)
    txt = (txt[:m.start()] + group + txt[m.start():])
    m = _re.search(r"static struct kobj_type " + kt + r" = \{(?P<body>[^}]*)\};", txt, _re.S)
    body = m.group("body").replace(".default_attrs = " + attrs,
                                  ".default_groups = (const struct attribute_group *[]){ &"
                                  + kt + "_attrs_group, NULL },")
    txt = (txt[:m.start()] + "static struct kobj_type " + kt + " = {" + body + "};"
           + txt[m.end():])
    p.write_text(txt)

fix_ktype(f"{M}/ccci_util/ccci_util_lib_sys.c")
fix_ktype(f"{M}/eccci/ccci_modem.c")
fix_ktype(f"{M}/eccci/fsm/ccci_fsm_sys.c")

# platform_driver.remove + syscore suspend became void-returning (6.x)
def sub_re(path, pattern, repl):
    p = K / path
    txt = p.read_text()
    new = _re.sub(pattern, repl, txt)
    if new != txt:
        p.write_text(new)

for base in (f"{M}/eccci/mt6890/md_sys1_platform", f"{M}/eccci/mt6880/md_sys1_platform",
             f"{M}/eccci/mt6779/md_sys1_platform"):
    sub_re(base + ".c", r"int ccci_modem_remove\(struct platform_device \*dev\)\n\{\n\treturn 0;\n\}",
           "void ccci_modem_remove(struct platform_device *dev)\n{\n}")
    sub_re(base + ".h", r"int ccci_modem_remove\(struct platform_device \*dev\);",
           "void ccci_modem_remove(struct platform_device *dev);")
    sub_re(base + ".c", r"int ccci_modem_syssuspend\(void\)",
           "int ccci_modem_syssuspend(void *data)")
    sub_re(base + ".h", r"int ccci_modem_syssuspend\(void\);",
           "int ccci_modem_syssuspend(void *data);")
    # also catch an earlier pass' conversion: keep int-returning (syscore ops)
    sub_re(base + ".c", r"void ccci_modem_syssuspend\(void \*data\)",
           "int ccci_modem_syssuspend(void *data)")
    sub_re(base + ".h", r"void ccci_modem_syssuspend\(void \*data\);",
           "int ccci_modem_syssuspend(void *data);")
    # body must end with return 0; (was void or returned 0 directly)
    sub_re(base + ".c",
           r"(int ccci_modem_syssuspend\(void \*data\)\n\{((?:[^{}]|\n)*?)\n\})",
           lambda m: m.group(0) if "return" in m.group(2)
           else m.group(1) + "\n\treturn 0;\n}")
    sub_re(base + ".c", r"void ccci_modem_sysresume\(void\)",
           "void ccci_modem_sysresume(void *data)")
    sub_re(base + ".h", r"void ccci_modem_sysresume\(void\);",
           "void ccci_modem_sysresume(void *data);")
    # body: drop the stale `return 0;` from the now-void suspend helper
    sub_re(base + ".c",
           r"(void ccci_modem_syssuspend\(void \*data\)\n\{(?:[^}]|\n)*?)\treturn 0;\n(\})",
           r"\1\2")

# dpmaif hif: syscore callbacks take (void *data) and suspend returns int
sub_re(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
       r"static (?:int|void) dpmaif_syssuspend\(void\)",
       "static int dpmaif_syssuspend(void *data)")
sub_re(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
       r"static (?:int|void) dpmaif_syssuspend\(void \*data\)",
       "static int dpmaif_syssuspend(void *data)")
sub_re(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
       r"(static int dpmaif_syssuspend\(void \*data\)\n\{)\n\treturn (dpmaif_suspend\([^)]*\));",
       r"\1\n\treturn \2;")
sub_re(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
       r"(static int dpmaif_syssuspend\(void \*data\)\n\{)\n\t(dpmaif_suspend\([^)]*\));",
       r"\1\n\treturn \2;")
sub_re(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
       r"static (?:int|void) dpmaif_sysresume\(void\)",
       "static void dpmaif_sysresume(void *data)")
sub_re(f"{M}/eccci/hif/ccci_hif_dpmaif.c",
       r"static (?:int|void) dpmaif_sysresume\(void \*data\)",
       "static void dpmaif_sysresume(void *data)")

# ndo_select_queue lost the fallback argument (5.5)
try_sub(f"{M}/ccmni/ccmni.c",
        "static u16 ccmni_select_queue(struct net_device *dev, struct sk_buff *skb,\n\t\tstruct net_device *sb_dev, select_queue_fallback_t fallback)",
        "static u16 ccmni_select_queue(struct net_device *dev, struct sk_buff *skb,\n\t\tstruct net_device *sb_dev)")

# vmap area helpers moved header (already in 4.19, but this file missed it)
try_sub(f"{M}/ccci_util/ccci_util_lib_fo.c", "#include <linux/memblock.h>",
        "#include <linux/memblock.h>\n#include <linux/vmalloc.h>")

# headers that moved/changed name; 6.12 keeps syscore_ops in linux/pm.h
try_sub(f"{M}/eccci/modem_sys1.c", '#include "ccci_debug.h"',
        '#include "ccci_debug.h"\n#include <linux/syscore_ops.h>')
sub_all(f"{M}/ccci_util/ccci_util_lib_load_img.c", "#include <linux/of_fdt.h>",
        "#include <linux/of_fdt.h>\n#include <linux/memblock.h>")
try_sub(f"{M}/ccci_util/ccci_util_lib_fo.c", "\n#include <asm/memblock.h>", "")

# .tv_usec -> tv_nsec (timespec64) — but the compat_timeval mirror keeps
# its 32-bit ABI field name tv_usec, so only the timespec64 side converts
for f in (f"{M}/ccci_util/ccci_private_log.c", f"{M}/ccci_util/ccci_util_broadcast.c",
          f"{M}/eccci/fsm/mdee_dumper_v1.c", f"{M}/eccci/fsm/mdee_dumper_v2.c"):
    p = K / f
    txt = p.read_text()
    txt = txt.replace("compat_event.time_stamp.tv_usec = event->time_stamp.tv_usec;",
                      "compat_event.time_stamp.tv_usec = event->time_stamp.tv_nsec / 1000;")
    txt = _re.sub(r"(?<!compat_event\.time_stamp)\.tv_usec", ".tv_nsec / 1000", txt)
    p.write_text(txt)

# Kconfig: vendor shipped default y for CLDMA but the product config is off;
# force default n so --disable actually sticks through olddefconfig
p = K / f"{M}/eccci/Kconfig"
txt = p.read_text()
txt = _re.sub(r"(config MTK_ECCCI_CLDMA\n(?:\t.*\n)*?\t)default y",
              r"\1default n", txt)
p.write_text(txt)

# mainline's mtk_sip_svc.h lacks the CCCI/DCVS SMC function IDs the vendor
# modem glue uses; graft the MT6890-era definitions in (from SDK ATF + kernel)
p = K / "include/linux/soc/mediatek/mtk_sip_svc.h"
txt = p.read_text()
if "MTK_SIP_KERNEL_CCCI_CONTROL" not in txt:
    add = """
/* CCCI/modem + PCIe SMC calls (IDs from the vendor SDK header; match stock ATF) */
#define MTK_SIP_KERNEL_CCCI_GET_INFO \\
		MTK_SIP_SMC_CMD(0x206)
#define MTK_SIP_KERNEL_CCCI_CONTROL \\
		MTK_SIP_SMC_CMD(0x505)
#define MTK_SIP_PCIE_CONTROL \\
		MTK_SIP_SMC_CMD(0x522)

"""
    i = txt.rfind("#endif")
    txt = txt[:i] + add + txt[i:]
    p.write_text(txt)

# ---------------------------------------------------------------------------
# 9. PCIe host + PHY: overlay the vendor MT6890-era drivers (the SDK's
#    pcie-mediatek-gen3 / phy-mtk-pcie are a different IP generation than
#    mainline's mt8192/mt8195 variants). Compat fixes only:

P = "drivers/pci/controller/pcie-mediatek-gen3.c"

# PHY_MODE_PCIE_RC/EP moved to the set_mode "submode" namespace (phy/pcie.h)
sub_re(P, "#include <linux/phy/phy.h>",
       "#include <linux/phy/pcie.h>\n#include <linux/phy/phy.h>")
sub_re(P, r"phy_set_mode\(port->phy, PHY_MODE_PCIE_RC\);",
       "phy_set_mode_ext(port->phy, PHY_MODE_PCIE, PHY_MODE_PCIE_RC);")

# 6.12: platform driver remove() returns void again
sub_re(P, r"static int mtk_pcie_remove\(struct platform_device \*pdev\)",
       "static void mtk_pcie_remove(struct platform_device *pdev)")
sub_re(P, r"\tmtk_pcie_irq_teardown\(port\);\n\tmtk_pcie_power_down\(port\);\n"
          r"\n\treturn 0;\n\}",
       "\tmtk_pcie_irq_teardown(port);\n\tmtk_pcie_power_down(port);\n}")

# 6.12: devm_pci_alloc_host_bridge() now parses DT ranges/bus-range itself
# (devm_of_pci_bridge_init); pci_parse_request_of_pci_ranges is file-static
sub_re(P,
       r"\terr = pci_parse_request_of_pci_ranges\(dev, windows, &bus\);\n"
       r"\tif \(err\)\n\t\treturn err;\n\n\tport->busnr = bus->start;",
       "\t/* 6.12: bridge windows + busn were parsed by "
       "devm_pci_alloc_host_bridge() */\n"
       "\t{\n\t\tstruct resource_entry *win;\n\n"
       "\t\tport->busnr = 0;\n"
       "\t\tresource_list_for_each_entry(win, windows) {\n"
       "\t\t\tif (win->res->flags & IORESOURCE_BUS) {\n"
       "\t\t\t\tport->busnr = win->res->start;\n"
       "\t\t\t\tbreak;\n"
       "\t\t\t}\n\t\t}\n\t}")
sub_re(P, r"struct resource \*regs, \*bus;", "struct resource *regs;")

PH = "drivers/phy/mediatek/phy-mtk-pcie.c"

# phy_ops.set_mode gained the submode argument, and RC/EP now arrives there
sub_re(PH, "#include <linux/phy/phy.h>",
       "#include <linux/phy/pcie.h>\n#include <linux/phy/phy.h>")
sub_re(PH,
       r"static int mtk_pcie_phy_set_mode\(struct phy \*phy, enum phy_mode mode\)\n"
       r"\{\n\tstruct mtk_pcie_phy \*pcie_phy = phy_get_drvdata\(phy\);\n\n"
       r"\tpcie_phy->mode = mode;",
       "static int mtk_pcie_phy_set_mode(struct phy *phy, enum phy_mode mode, "
       "int submode)\n"
       "{\n\tstruct mtk_pcie_phy *pcie_phy = phy_get_drvdata(phy);\n\n"
       "\t/* 6.12: RC/EP is carried in the submode argument now */\n"
       "\tpcie_phy->mode = submode;")

# 6.12: the provider xlate callback takes a const of_phandle_args
sub_re(PH,
       r"static struct phy \*mtk_pcie_phy_xlate\(struct device \*dev,\n"
       r"\t\t\t\t\tstruct of_phandle_args \*args\)",
       "static struct phy *mtk_pcie_phy_xlate(struct device *dev,\n"
       "\t\t\t\t\tconst struct of_phandle_args *args)")

# the MT6330-era efuse/devinfo provider is not part of this port; keep the
# link alive with boot-default impedance trim values instead of failing init
sub_re(PH,
       r"err = pcie_fetch_efuse_scatter\(pcie_phy\);\n"
       r"\t\t\tif \(err\)\n\t\t\t\treturn -EINVAL;",
       "err = pcie_fetch_efuse_scatter(pcie_phy);\n"
       "\t\t\tif (err)\n\t\t\t\tdev_warn(dev, \"no efuse access, "
       "keeping PHY defaults\\\\n\");")
sub_re(PH,
       r"err = pcie_fetch_efuse_unify\(pcie_phy\);\n"
       r"\t\t\tif \(err\)\n\t\t\t\treturn -EINVAL;",
       "err = pcie_fetch_efuse_unify(pcie_phy);\n"
       "\t\t\tif (err)\n\t\t\t\tdev_warn(dev, \"no efuse access, "
       "keeping PHY defaults\\\\n\");")

# ---------------------------------------------------------------------------
# 10. AQR112C PHY (MDIO address 8, the stock "aqr112c" path on mac0): mainline 6.12 knows the AQR112 (0x03a1b662) and
#     the AQR113C family, not the AQR112C (0x03a1b792), which would fall back to the bare generic C45 driver. Add it
#     with the AQR112's operations. Its firmware boots from the PHY's own SPI flash (the vendor's aqrd keeps that flash
#     programmed), so aqr_firmware_load() sees running firmware and loads nothing.
# ---------------------------------------------------------------------------
AQ = "drivers/net/phy/aquantia/aquantia_main.c"
t = read(AQ)
if "PHY_ID_AQR112C" not in t:
    def once(t, old, new):
        if t.count(old) != 1:
            sys.exit(f"{AQ}: anchor not found exactly once: {old[:40]!r}")
        return t.replace(old, new)
    t = once(t, "#define PHY_ID_AQR112\t0x03a1b662\n",
             "#define PHY_ID_AQR112\t0x03a1b662\n#define PHY_ID_AQR112C\t0x03a1b792\n")
    i = t.index("\tPHY_ID_MATCH_MODEL(PHY_ID_AQR112),")
    start = t.rindex("{\n", 0, i)
    end = t.index("},\n", i) + 3
    t = t[:end] + t[start:end].replace("PHY_ID_AQR112)", "PHY_ID_AQR112C)").replace('"Aquantia AQR112"', '"Aquantia AQR112C"') + t[end:]
    t = once(t, "\t{ PHY_ID_MATCH_MODEL(PHY_ID_AQR112) },\n",
             "\t{ PHY_ID_MATCH_MODEL(PHY_ID_AQR112) },\n\t{ PHY_ID_MATCH_MODEL(PHY_ID_AQR112C) },\n")
    write(AQ, t)

# ---------------------------------------------------------------------------
# 11. SGMII power domains: mainline's mtk-pm-domains driver with an MT6890 table (backport/drivers/pmdomain/mediatek/
#     mt6890-pm-domains.h, the vendor's four SGMII domains only). The vendor kernel powers them on through
#     "mediatek,sgmii-bring-up" nodes; without them every access to the SGMII blocks would hit a powered-off domain.
# ---------------------------------------------------------------------------
PD = "drivers/pmdomain/mediatek/mtk-pm-domains.c"
t = read(PD)
if "mt6890-pm-domains.h" not in t:
    a = '#include "mt8365-pm-domains.h"\n'
    if t.count(a) != 1: sys.exit(f"{PD}: include anchor not found")
    t = t.replace(a, '#include "mt6890-pm-domains.h"\n' + a)
    a = "static const struct of_device_id scpsys_of_match[] = {\n"
    if t.count(a) != 1: sys.exit(f"{PD}: match anchor not found")
    t = t.replace(a, a + """\t{
\t\t.compatible = "mediatek,mt6890-power-controller",
\t\t.data = &mt6890_scpsys_data,
\t},
""")
    write(PD, t)

# ---------------------------------------------------------------------------
# 12. Bring-up defaults: never switch off clocks or power domains just because no driver claimed them. The vendor
#     kernel keeps bus and modem clocks on through "mediatek,clk-bring-up" (infra 133M/66M bus clocks among them);
#     this port has no consumer for them, and clk_disable_unused would gate them at late_initcall. Same as booting
#     with clk_ignore_unused pd_ignore_unused (also in the DT bootargs), but does not depend on the command line.
# ---------------------------------------------------------------------------
for path, old, new in (("drivers/clk/clk.c", "static bool clk_ignore_unused __initdata;\n",
                        "static bool clk_ignore_unused __initdata = true; /* Meteor2 bring-up (apply.py 12) */\n"),
                       ("drivers/pmdomain/core.c", "static bool pd_ignore_unused;\n",
                        "static bool pd_ignore_unused = true; /* Meteor2 bring-up (apply.py 12) */\n")):
    t = read(path)
    if "Meteor2 bring-up (apply.py 12)" not in t:
        if t.count(old) != 1: sys.exit(f"{path}: ignore_unused anchor not found")
        write(path, t.replace(old, new))

# ---------------------------------------------------------------------------
# 13. LynxI PCS identity check: mainline refuses an SGMII block whose ID register is not "MTIP" (0x4d544950) or whose
#     version is not 1, and the GMAC then has no PCS at all (the SerDes is never configured, the link stays down
#     without an error that stops anything). The vendor kernel drives MT6890's SGMSYS with exactly the LynxI register
#     layout (0x0 control, 0x18 link timer, 0x20 mode, 0xe8 PHYA power, ANA_RGC3 0x128) and never checks the ID, which
#     has not been read on this SoC yet; so warn and carry on instead.
# ---------------------------------------------------------------------------
LX = "drivers/net/pcs/pcs-mtk-lynxi.c"
t = read(LX)
if "Meteor2: continue" not in t:
    for label, fmt, variable in (("id", "%08x", "id"), ("version", "%04x", "ver")):
        msg = f'"unknown PCS device {label} {fmt}\\n", {variable}'
        old = f'\t\tdev_err(dev, {msg});\n\t\treturn NULL;\n'
        new = ('\t\tif (!of_machine_is_compatible("telstra,meteor2")) {\n'
               f'\t\t\tdev_err(dev, {msg});\n\t\t\treturn NULL;\n\t\t}}\n'
               f'\t\tdev_warn(dev, {msg}); /* Meteor2: continue */\n')
        if t.count(old) != 1: sys.exit(f"{LX}: id check anchor not found")
        t = t.replace(old, new)
    write(LX, t)

# ---------------------------------------------------------------------------
# 14. MT6890 QDMA is the NETSYS v2 QDMA, mapped at the v1 base (0x1800), while PDMA RX, the PSE and the rest are v1.
#     Evidence (vendor 4.19 driver for MT6890): 8-word TX descriptor (struct mtk_tx_dma txd1..txd8) with
#     TX_DMA_PLEN0 = (len & 0xffff) << 8, forward port << 8 in txd4, SWC bit 30, TSO bit 31 / checksum 0x7 << 28 in
#     txd5 -- mainline's mtk_tx_set_dma_desc_v2 layout; 4-word RX descriptor with the v1 fields; scheduler rate
#     registers at 0x1b98/0x1b9c (v2: qdma base + 0x398; v1 has it at 0x1a14); QDMA_GLO_CFG written as 0x95404535
#     (mainline's v2 value without TX_WB_DDONE, plus bit 8; the v1 value would put RX_BT_32DWORDS into bits 11-12).
#     A soc flag qdma_v2 selects the v2 TX descriptor, v2 QTX_SCH bits and the second rate register; the soc data
#     gets its own register map (tx_sch_rate 0x1b98) and the v2 TX sizes.
#     The FE is run as the vendor runs it: a plain pipe for the switch traffic -- no CDM special-tag parsing (the
#     vendor leaves MTK_CDMQ_STAG_EN off), no GDM special-tag bit, no RX VLAN untagging (CDMP_EG_CTRL = 0), no TX
#     checksum/TSO offload -- so the 4-byte MTK switch tag is added and removed in software (tag_mtk) and the
#     hardware never has to understand it.
# ---------------------------------------------------------------------------
ETHH = "drivers/net/ethernet/mediatek/mtk_eth_soc.h"
t = read(ETHH)
if "qdma_v2" not in t:
    a = "\tu8\t\tversion;\n"
    if t.count(a) != 1: sys.exit(f"{ETHH}: version field anchor not found")
    t = t.replace(a, a + "\tbool\t\tqdma_v2;\t/* MT6890: v2 QDMA (TX descriptors, scheduler) on a v1 NETSYS */\n")
    a = "static inline bool mtk_is_netsys_v2_or_greater(struct mtk_eth *eth)\n{\n\treturn eth->soc->version > 1;\n}\n"
    if t.count(a) != 1: sys.exit(f"{ETHH}: v2 helper anchor not found")
    t = t.replace(a, a + "\nstatic inline bool mtk_qdma_v2(struct mtk_eth *eth)\n{\n"
                  "\treturn mtk_is_netsys_v2_or_greater(eth) || eth->soc->qdma_v2;\n}\n")
    write(ETHH, t)

t = read(ETHC)
if "mt6890_reg_map" not in t:
    import re as _re14
    # TX descriptor writer, TX ring / free-queue init, QTX_SCH bits, second rate register
    def sub_n(t, pat, rep, n, what):
        t2, k = _re14.subn(pat, rep, t)
        if k != n: sys.exit(f"{ETHC}: {what}: expected {n} matches, got {k}")
        return t2
    t = sub_n(t, r"if \(mtk_is_netsys_v2_or_greater\(eth\)\)\n(\t+)mtk_tx_set_dma_desc_v2",
              r"if (mtk_qdma_v2(eth))\n\1mtk_tx_set_dma_desc_v2", 1, "desc dispatcher")
    t = sub_n(t, r"if \(mtk_is_netsys_v2_or_greater\(eth\)\) \{\n(\t+)txd->txd5 = 0;",
              r"if (mtk_qdma_v2(eth)) {\n\1txd->txd5 = 0;", 2, "txd5-8 init")
    t = sub_n(t, r"if \(mtk_is_netsys_v1\(eth\)\)\n(\t+)val \|= MTK_QTX_SCH_LEAKY_BUCKET_EN;",
              r"if (!mtk_qdma_v2(eth))\n\1val |= MTK_QTX_SCH_LEAKY_BUCKET_EN;", 2, "QTX_SCH leaky bucket")
    t = sub_n(t, r"if \(mtk_is_netsys_v2_or_greater\(eth\)\)\n(\t+)mtk_w32\(eth, val, soc->reg_map->qdma\.tx_sch_rate \+ 4\);",
              r"if (mtk_qdma_v2(eth))\n\1mtk_w32(eth, val, soc->reg_map->qdma.tx_sch_rate + 4);", 1, "tx_sch_rate + 4")
    # QDMA_GLO_CFG: the vendor's exact value
    a = "\t\tmtk_w32(eth, val, reg_map->qdma.glo_cfg);\n"
    if t.count(a) != 1: sys.exit(f"{ETHC}: qdma glo_cfg anchor not found")
    t = t.replace(a, "\t\tif (eth->soc->qdma_v2)\n\t\t\tval = 0x95404535;\t/* MT6890: the vendor kernel's value */\n" + a)
    # QDMA flow-control threshold: the vendor's 0x01014444 (HW drop bit 16, SW drop bit 24, min 0x4444) instead of
    # mainline's MT7622 random-early-drop setting (bits 16-18 and 20)
    a = "\t\tmtk_w32(eth, 0x0, eth->soc->reg_map->qdma.hred);\n"
    if t.count(a) != 1: sys.exit(f"{ETHC}: qdma hred anchor not found")
    t = t.replace(a, a + "\t\tif (eth->soc->qdma_v2)\t/* MT6890: the vendor kernel's value */\n"
                  "\t\t\tmtk_w32(eth, 0x01014444, eth->soc->reg_map->qdma.fc_th);\n")
    # DSA special tag: mainline's v1 handling is kept (hardware DSA untagging into the RX descriptor, CDM tag parsing,
    # GDM special-tag bit). An earlier "plain pipe" version turned all three off on MT6890, copying the vendor; but the
    # vendor's mt753x switch driver never tags frames, while mainline's MT7531 DSA driver always does. Without tag
    # awareness the GDM reads the tag as an 802.3 length field: trial 22 counted every RX error as a length error
    # (CRC 0) and every TX frame as a GDM TX skip.
    # register map: mtk_reg_map with the v2 scheduler rate register
    i = t.index("static const struct mtk_reg_map mtk_reg_map = {")
    j = t.index("};\n", i) + 3
    rm = t[i:j].replace("mtk_reg_map = {", "mt6890_reg_map = {", 1)
    if rm.count("\t.tx_sch_rate\t= 0x1a14,") != 1: sys.exit(f"{ETHC}: tx_sch_rate in mtk_reg_map not found")
    rm = rm.replace("\t.tx_sch_rate\t= 0x1a14,", "\t.tx_sch_rate\t= 0x1b98,\t/* MT6890: v2 QDMA layout at the v1 base */")
    t = t[:j] + "\n/* MT6890: mtk_reg_map with the v2 QDMA scheduler rate register (apply.py 14) */\n" + rm + t[j:]
    # soc data: own map, v2 TX sizes, qdma_v2, plain-pipe features
    i = t.index("static const struct mtk_soc_data mt6890_data = {")
    j = t.index("\n};\n", i)
    sd = t[i:j]
    for old, new in (("\t.reg_map = &mtk_reg_map,", "\t.reg_map = &mt6890_reg_map,"),
                     ("\t.hw_features = MTK_HW_FEATURES,", "\t.hw_features = NETIF_F_RXCSUM,\t/* plain pipe, see apply.py 14 */"),
                     ("\t.version = 1,", "\t.version = 1,\n\t.qdma_v2 = true,"),
                     ("\t\t.desc_size = sizeof(struct mtk_tx_dma),\n\t\t.dma_max_len = MTK_TX_DMA_BUF_LEN,\n\t\t.dma_len_offset = 16,",
                      "\t\t.desc_size = sizeof(struct mtk_tx_dma_v2),\n\t\t.dma_max_len = MTK_TX_DMA_BUF_LEN_V2,\n\t\t.dma_len_offset = 8,")):
        if sd.count(old) != 1: sys.exit(f"{ETHC}: mt6890_data field not found: {old.strip()[:40]}")
        sd = sd.replace(old, new)
    t = t[:i] + sd + t[j:]
    write(ETHC, t)

# ---------------------------------------------------------------------------
# 15. PDMA RX interrupt registers and the DMA hang monitor, as the vendor kernel has them on MT6890.
#     * RX ring 0 is in PDMA interrupt group 0 (GRP1-3 = 0, apply.py 7b), and the vendor masks, polls and acks it
#       only through that group's own pair: MTK_PDMA_INT_STATUS0 0xa90 / MTK_PDMA_INT_MASK0 0xa94 (mtk_napi_rx,
#       mtk_rx_irq_enable/disable). The MT7622-style pair mainline v1 uses (0xa20/0xa28) is defined there but never
#       touched, so nothing shows that 0xa28 opens the group-0 line (SPI 402); with the wrong mask RX would never
#       interrupt. The MT6890 register map takes the vendor's pair.
#     * mainline polls a DMA hang check every second (WDMA/QDMA/ADMA state registers of other SoCs) and does a
#       full FE reset when it trips three times in a row. The vendor has no such path (its pending_work is not even
#       initialised), the register meanings on MT6890 are unverified, and a false trip would reset Ethernet in a
#       loop -- so the monitor is not started on MT6890 (the TX-timeout reset path stays).
#     * the vendor ends every GDMA forwarding change with "Reset and enable PSE" (MTK_RST_GL 0x04: bit 0 set, then
#       0); mainline 6.12 never writes MTK_RST_GL. If the PSE comes out of reset held on this SoC, nothing would be
#       forwarded at all, so mtk_open does the vendor's sequence at the vendor's point (DMA started, GDMs set).
# ---------------------------------------------------------------------------
t = read(ETHC)
if "apply.py 15" not in t:
    i = t.index("static const struct mtk_reg_map mt6890_reg_map = {")
    j = t.index("};\n", i) + 3
    rm = t[i:j]
    for old, new in (("\t\t.irq_status\t= 0x0a20,", "\t\t.irq_status\t= 0x0a90,\t/* PDMA group 0 (apply.py 15) */"),
                     ("\t\t.irq_mask\t= 0x0a28,", "\t\t.irq_mask\t= 0x0a94,\t/* PDMA group 0 (apply.py 15) */")):
        if rm.count(old) != 1: sys.exit(f"{ETHC}: mt6890_reg_map field not found: {old.strip()}")
        rm = rm.replace(old, new)
    t = t[:i] + rm + t[j:]
    a = "\tplatform_set_drvdata(pdev, eth);\n\tschedule_delayed_work(&eth->reset.monitor_work,\n\t\t\t      MTK_DMA_MONITOR_TIMEOUT);\n"
    if t.count(a) != 1: sys.exit(f"{ETHC}: monitor_work probe anchor not found")
    t = t.replace(a, "\tplatform_set_drvdata(pdev, eth);\n"
                  "\tif (!eth->soc->qdma_v2)\t/* MT6890: no DMA hang monitor, as the vendor (apply.py 15) */\n"
                  "\t\tschedule_delayed_work(&eth->reset.monitor_work,\n\t\t\t\t      MTK_DMA_MONITOR_TIMEOUT);\n")
    a = "\t\t\tmtk_gdm_config(eth, target_mac->id, gdm_config);\n\t\t}\n"
    if t.count(a) != 1: sys.exit(f"{ETHC}: mtk_open gdm_config anchor not found")
    t = t.replace(a, a + "\t\tif (soc->qdma_v2) {\t/* MT6890: \"Reset and enable PSE\", as the vendor (apply.py 15) */\n"
                  "\t\t\tmtk_w32(eth, RST_GL_PSE, MTK_RST_GL);\n\t\t\tmtk_w32(eth, 0, MTK_RST_GL);\n\t\t}\n")
    write(ETHC, t)

# ---------------------------------------------------------------------------
# 16. MT7531 SerDes spread spectrum: the vendor's mt753x driver (mt7531_mac_port_setup -> mt7531_sgmii_ssc) clears
#     SSUSB_PLL_SSC_EN (ANA_CKBG 0x100 bit 21) and FORCE_PLL_SSC_EN (ANA_DA_FORCE_MODE1 0x110 bit 30) in the port's
#     SGMII block whenever the port has no "mediatek,ssc-on" (the stock gsw port6 has none). Mainline never touches
#     them. The writes go into each SGMII block mainline creates, after the switch reset (create_sgmii runs after
#     sw_setup), so the SoC <-> switch link runs without spread spectrum, as on the stock system.
# ---------------------------------------------------------------------------
MDIO7530 = "drivers/net/dsa/mt7530-mdio.c"
t = read(MDIO7530)
if "apply.py 16" not in t:
    a = "\t\tpriv->ports[5 + i].sgmii_pcs = pcs;\n"
    if t.count(a) != 1: sys.exit(f"{MDIO7530}: sgmii_pcs anchor not found")
    t = t.replace(a, a +
                  "\t\t/* Meteor2: SGMII PLL spread spectrum off (apply.py 16) */\n"
                  "\t\tif (of_machine_is_compatible(\"telstra,meteor2\")) {\n"
                  "\t\t\tregmap_clear_bits(regmap, 0x100, BIT(21));\n"
                  "\t\t\tregmap_clear_bits(regmap, 0x110, BIT(30));\n"
                  "\t\t}\n")
    write(MDIO7530, t)

# ---------------------------------------------------------------------------
# 17. QDMA queue shaping as the vendor runs it on MT6890: none. The vendor writes every queue's QTX_SCH as
#     (TX_SCH_SELn << 30) -- scheduler select only, no min/max rate -- and defines but never writes the scheduler
#     rate registers 0x1b98/0x1b9c. Mainline sets a 10 Mbit/s minimum on every queue at init, a per-link maximum on
#     link up (mtk_set_queue_speed, rate units from other SoCs' QDMA clocks) and MAX_WFQ in the rate registers. On
#     MT6890: QTX_SCH = 0 (scheduler 0, as the vendor's first 16 queues), no per-link rates, rate registers at reset.
# ---------------------------------------------------------------------------
t = read(ETHC)
if "apply.py 17" not in t:
    a = ("\t\t\tif (!mtk_qdma_v2(eth))\n\t\t\t\tval |= MTK_QTX_SCH_LEAKY_BUCKET_EN;\n"
         "\t\t\tmtk_w32(eth, val, soc->reg_map->qdma.qtx_sch + ofs);\n")
    if t.count(a) != 1: sys.exit(f"{ETHC}: tx_alloc QTX_SCH anchor not found")
    t = t.replace(a, "\t\t\tif (!mtk_qdma_v2(eth))\n\t\t\t\tval |= MTK_QTX_SCH_LEAKY_BUCKET_EN;\n"
                  "\t\t\tif (eth->soc->qdma_v2)\t/* MT6890: no shaping, as the vendor (apply.py 17) */\n"
                  "\t\t\t\tval = 0;\n"
                  "\t\t\tmtk_w32(eth, val, soc->reg_map->qdma.qtx_sch + ofs);\n")
    a = ("\t\tval = MTK_QDMA_TX_SCH_MAX_WFQ | (MTK_QDMA_TX_SCH_MAX_WFQ << 16);\n"
         "\t\tmtk_w32(eth, val, soc->reg_map->qdma.tx_sch_rate);\n"
         "\t\tif (mtk_qdma_v2(eth))\n\t\t\tmtk_w32(eth, val, soc->reg_map->qdma.tx_sch_rate + 4);\n")
    if t.count(a) != 1: sys.exit(f"{ETHC}: tx_sch_rate block anchor not found")
    t = t.replace(a, "\t\tif (!eth->soc->qdma_v2) {\t/* MT6890: rate registers left at reset (apply.py 17) */\n"
                  "\t\t\tval = MTK_QDMA_TX_SCH_MAX_WFQ | (MTK_QDMA_TX_SCH_MAX_WFQ << 16);\n"
                  "\t\t\tmtk_w32(eth, val, soc->reg_map->qdma.tx_sch_rate);\n"
                  "\t\t\tif (mtk_qdma_v2(eth))\n\t\t\t\tmtk_w32(eth, val, soc->reg_map->qdma.tx_sch_rate + 4);\n\t\t}\n")
    a = "\tif (!MTK_HAS_CAPS(soc->caps, MTK_QDMA))\n\t\treturn;\n\n\tval = MTK_QTX_SCH_MIN_RATE_EN |\n"
    if t.count(a) != 1: sys.exit(f"{ETHC}: mtk_set_queue_speed anchor not found")
    t = t.replace(a, "\tif (!MTK_HAS_CAPS(soc->caps, MTK_QDMA))\n\t\treturn;\n"
                  "\tif (soc->qdma_v2)\t/* MT6890: no per-link queue rates, as the vendor (apply.py 17) */\n\t\treturn;\n"
                  "\n\tval = MTK_QTX_SCH_MIN_RATE_EN |\n")
    write(ETHC, t)

# ---------------------------------------------------------------------------
# 18. MT7531 init steps the vendor's mt753x driver (mt7531_sw_init) does and mainline's mt7531_setup does not:
#     * after the soft reset (which also resets the registers): wait 10-20 us, then enable the MDC input Schmitt
#       trigger (SMT0_IOLB 0x7f04 bit 5) -- signal integrity of the MDIO clock everything else depends on;
#     * "Disable AFIFO reset for extra short IPG": DIS_CLR (bit 31) in every port's DBG_CNT (0x3018 + port*0x100);
#       the SoC MAC sends with mainline's short-IPG setting on the 2.5G CPU link;
#     * collision pool on (CPGC_CTRL 0xb0: COL_CLK_EN, then COL_RST_N, then COL_EN, in that order).
# ---------------------------------------------------------------------------
M7530 = "drivers/net/dsa/mt7530.c"
t = read(M7530)
if "apply.py 18" not in t:
    a = "\t/* Reset the switch through internal reset */\n\tmt7530_write(priv, MT7530_SYS_CTRL, SYS_CTRL_SW_RST | SYS_CTRL_REG_RST);\n"
    if t.count(a) != 1: sys.exit(f"{M7530}: mt7531 soft reset anchor not found")
    t = t.replace(a, a +
                  "\t/* Meteor2: settle and enable the MDC Schmitt trigger (apply.py 18) */\n"
                  "\tif (of_machine_is_compatible(\"telstra,meteor2\")) {\n"
                  "\t\tusleep_range(10, 20);\n\t\tmt7530_set(priv, 0x7f04, BIT(5));\n\t}\n")
    a = "\tret = mt7531_setup_common(ds);\n\tif (ret)\n\t\treturn ret;\n\n\treturn 0;\n}\n"
    if t.count(a) != 1: sys.exit(f"{M7530}: mt7531_setup_common call anchor not found")
    t = t.replace(a,
                  "\t/* Meteor2: keep the AFIFO and enable the collision pool. */\n"
                  "\tif (of_machine_is_compatible(\"telstra,meteor2\")) {\n"
                  "\t\tfor (i = 0; i < MT7530_NUM_PORTS; i++)\n"
                  "\t\t\tmt7530_set(priv, 0x3018 + i * 0x100, BIT(31));\n"
                  "\t\tmt7530_set(priv, 0xb0, BIT(1));\n"
                  "\t\tmt7530_set(priv, 0xb0, BIT(2));\n"
                  "\t\tmt7530_set(priv, 0xb0, BIT(0));\n\t}\n\n" + a)
    write(M7530, t)

# ---------------------------------------------------------------------------
# 19. Crash log for bring-up: drivers/soc/mediatek/meteor2-ramlog.c (backport/) copies the console into the stock
#     ramoops console zone from the earliest early_param on ("meteor2_ramlog=0x4290f000" in the DT bootargs), so a
#     failed slot-A boot leaves its log for slot B's pstore. Built in unconditionally; inert without the parameter.
# ---------------------------------------------------------------------------
append_line("drivers/soc/mediatek/Makefile", "obj-y += meteor2-ramlog.o", "meteor2-ramlog.o")
# MT6890 Vcore DVFS start (backport/drivers/soc/mediatek/mtk-dvfsrc-mt6890.c): without it the NETSYS clocks stay at 26 MHz
append_line("drivers/soc/mediatek/Makefile", "obj-y += mtk-dvfsrc-mt6890.o", "mtk-dvfsrc-mt6890.o")
# MT6330 RF/modem rails under hardware control as on stock (backport/drivers/soc/mediatek/m2-mt6330-lp.c)
append_line("drivers/soc/mediatek/Makefile", "obj-$(CONFIG_SPMI) += m2-mt6330-lp.o", "m2-mt6330-lp.o")
append_line("drivers/soc/mediatek/Makefile", "obj-$(CONFIG_SPMI) += m2-mt6330-die.o", "m2-mt6330-die.o")

# ---------------------------------------------------------------------------
# 20. TEMPORARY bring-up stage markers through the hardware watchdog (TOPRGU 0x10007000; WDT_LENGTH +0x04 =
#     (seconds << 6) << 5 | key 0x8, WDT_RST +0x08 = 0x1971 restarts the count, as mainline mtk_wdt). Each marker
#     sets a different timeout, so the time the router needs to come back on slot B tells how far the kernel got
#     (no console is reachable, and LK restores a stale pstore snapshot from expdb on every boot):
#       not entered at all: LK's 32 s | entered, stuck before the end of the early parameters (FDT, earlycon,
#       meteor2_ramlog): 22 s | stuck later, before the watchdog driver: 12 s | stuck after the mtk_wdt driver took
#       over: its timeout, 3 s here (it keeps feeding the watchdog while the system is alive).
#     Only with STAGE_MARKERS=1 in the environment of build.sh.
# ---------------------------------------------------------------------------
import os
# STAGE_MARKERS=2: only one marker, the first kernel instruction (MMU off) resets the board at once through the
# watchdog's software reset (WDT_SWRST +0x14 = key 0x1209, as mainline mtk_wdt_restart): "the kernel was entered"
# shows as a return about 30 s faster than LK's watchdog, impossible to misread.
if os.environ.get("STAGE_MARKERS") == "2":
    HS = "arch/arm64/kernel/head.S"
    t = read(HS)
    if "apply.py 20" not in t:
        a = "SYM_CODE_START(primary_entry)\n\tbl\trecord_mmu_state\n\tbl\tpreserve_boot_args\n"
        if t.count(a) != 1: sys.exit(f"{HS}: primary_entry anchor not found")
        t = t.replace(a, a + "\t/* Meteor2 bring-up (apply.py 20, STAGE_MARKERS=2): entered -> immediate watchdog reset */\n"
                      "\tcbnz\tx19, 1f\n\tmov_q\tx0, 0x10007000\n\tmov\tw1, #0x1209\n\tstr\tw1, [x0, #0x14]\n"
                      "2:\twfe\n\tb\t2b\n1:\n")
        write(HS, t)
if os.environ.get("STAGE_MARKERS") == "1":
    HS = "arch/arm64/kernel/head.S"
    t = read(HS)
    if "apply.py 20" not in t:
        a = "SYM_CODE_START(primary_entry)\n\tbl\trecord_mmu_state\n\tbl\tpreserve_boot_args\n"
        if t.count(a) != 1: sys.exit(f"{HS}: primary_entry anchor not found")
        t = t.replace(a, a + "\t/* Meteor2 bring-up stage marker (apply.py 20): kernel entered -> watchdog 22 s\n"
                      "\t * (MMU off only: x19 = 0; x0/x1 are free here, preserve_boot_args saved them) */\n"
                      "\tcbnz\tx19, 1f\n\tmov_q\tx0, 0x10007000\n\tmov_q\tx1, (((22 << 6) << 5) | 0x8)\n"
                      "\tstr\tw1, [x0, #4]\n\tmov\tw1, #0x1971\n\tstr\tw1, [x0, #8]\n1:\n")
        write(HS, t)
    SU = "arch/arm64/kernel/setup.c"
    t = read(SU)
    if "apply.py 20" not in t:
        a = "void __init __no_sanitize_address setup_arch(char **cmdline_p)\n{\n"
        if t.count(a) != 1: sys.exit(f"{SU}: setup_arch anchor not found")
        t = t.replace(a, "/* Meteor2 bring-up stage marker (apply.py 20) */\n"
                      "static void __init m2_wdt_stage(unsigned int secs, bool stop)\n{\n"
                      "\tvoid __iomem *w = early_ioremap(0x10007000, PAGE_SIZE);\n\n"
                      "\tif (!w)\n\t\treturn;\n"
                      "\twritel_relaxed(((secs << 6) << 5) | 0x8, w + 0x4);\n"
                      "\twritel_relaxed(0x1971, w + 0x8);\n"
                      "\tif (stop)\n\t\tfor (;;)\n\t\t\tcpu_relax();\n"
                      "\tearly_iounmap(w, PAGE_SIZE);\n}\n\n" + a)
        for old, new in (("\tparse_early_param();\n",
                          "\tparse_early_param();\n\tm2_wdt_stage(12, false);\t/* apply.py 20 */\n"),):
            if t.count(old) != 1: sys.exit(f"{SU}: anchor not found: {old.strip()}")
            t = t.replace(old, new)
        write(SU, t)
    WD = "drivers/watchdog/mtk_wdt.c"
    t = read(WD)
    if "apply.py 20" not in t:
        a = "\tmtk_wdt->wdt_dev.timeout = WDT_MAX_TIMEOUT;\n"
        if t.count(a) != 1: sys.exit(f"{WD}: default timeout anchor not found")
        t = t.replace(a, "\tmtk_wdt->wdt_dev.timeout = 3;\t/* apply.py 20: stage marker, driver running */\n")
        write(WD, t)

# ---------------------------------------------------------------------------
# 21. TX queue id 0 on MT6890, as the vendor: its QDMA TX descriptor carries no queue id (txd4 = SWC | forward port;
#     the per-mark QoS queue code is commented out), so every frame uses QDMA queue 0. Mainline puts the netdev queue
#     into txd4 (QID_BITS_V2), and with DSA picks queue = port + 3 (lan2 -> 5). Trials 15-20: QDMA consumed every TX
#     descriptor, GDM2 counted each frame as TX skip and sent none (stock: GDM2 sends, 0 skips).
# ---------------------------------------------------------------------------
t = read(ETHC)
if "apply.py 21" not in t:
    a = "\tdata |= TX_DMA_SWC_V2 | QID_BITS_V2(info->qid);\n"
    if t.count(a) != 1: sys.exit(f"{ETHC}: v2 txd4 QID anchor not found")
    t = t.replace(a, "\tdata |= TX_DMA_SWC_V2 |\n"
                  "\t\tQID_BITS_V2(eth->soc->qdma_v2 ? 0 : info->qid);\t/* apply.py 21: MT6890 queue 0, as the vendor */\n")
    write(ETHC, t)

# ---------------------------------------------------------------------------
# 22. Bring-up diagnostics: /sys/kernel/debug/meteor2-mt7531 lists MT7531 registers read over MDIO -- global and
#     port 2/6 configuration (comparable with the stock kernel's mtketh/mt7530sw_regs dump) and the port 2/6 MIB
#     counters (RX CRC/undersize/drops per port), which busybox cannot show (no ethtool). Read only.
# ---------------------------------------------------------------------------
SW = "drivers/net/dsa/mt7530.c"
t = read(SW)
if "apply.py 22" not in t:
    a = "static int\nmt753x_setup(struct dsa_switch *ds)\n{\n"
    if t.count(a) != 1: sys.exit(f"{SW}: mt753x_setup anchor not found")
    t = t.replace(a,
        "/* apply.py 22: bring-up register/MIB dump (debugfs meteor2-mt7531) */\n"
        "static int m2_mt7531_show(struct seq_file *s, void *data)\n{\n"
        "\tstruct mt7530_priv *priv = dev_get_drvdata(s->private);\n"
        "\tstatic const u32 r[][2] = {\n"
        "\t\t{ 0x0010, 0x0024 }, { 0x2200, 0x2214 }, { 0x2600, 0x2614 }, { 0x3200, 0x320c },\n"
        "\t\t{ 0x3600, 0x360c }, { 0x4200, 0x42d4 }, { 0x4600, 0x46d4 }, { 0x7000, 0x7038 },\n"
        "\t\t{ 0x7a00, 0x7a7c },\n\t};\n"
        "\tint i;\n\tu32 a;\n\n"
        "\tfor (i = 0; i < ARRAY_SIZE(r); i++)\n"
        "\t\tfor (a = r[i][0]; a <= r[i][1]; a += 4)\n"
        "\t\t\tseq_printf(s, \"%04x: %08x\\n\", a, mt7530_read(priv, a));\n"
        "\treturn 0;\n}\n\n" + a)
    a = ("\tif (priv->create_sgmii) {\n\t\tret = priv->create_sgmii(priv);\n"
         "\t\tif (ret && priv->irq)\n\t\t\tmt7530_free_irq(priv);\n\t}\n\n\treturn ret;\n}\n")
    if t.count(a) != 1: sys.exit(f"{SW}: mt753x_setup end anchor not found")
    t = t.replace(a, a[:-len("\treturn ret;\n}\n")] +
                  "\tif (of_machine_is_compatible(\"telstra,meteor2\"))\n"
                  "\t\tdebugfs_create_devm_seqfile(priv->dev, \"meteor2-mt7531\", NULL, m2_mt7531_show); /* apply.py 22 */\n"
                  "\treturn ret;\n}\n")
    a = "#include <linux/etherdevice.h>\n"
    if t.count(a) != 1: sys.exit(f"{SW}: include anchor not found")
    t = t.replace(a, "#include <linux/debugfs.h>\n#include <linux/seq_file.h>\n" + a)
    write(SW, t)

# ---------------------------------------------------------------------------
# 23. NETSYS SRAM power (MT6890): besides the SRAM bit in NETSYS_PWR_CON, the NETSYS SRAMs (packet buffers, MAC/GDM
#     FIFOs) have their own power-down bits in SPM NETSYS_S_SRAM_CON (0x378): SRAM_PDN bits 17:16, acks bits 25:24
#     (ATF mt_spm_reg.h; the vendor's scpsys_netsys_sram_enable cleared them). Stock system: 0x00001012 (on); under
#     6.12 they stayed 0x03031012 (both banks off): registers worked, but GMAC2 aborted every TX after ~5 bytes and
#     truncated every RX frame (trials 15-36). Cleared after the domain's power-on; a missing ack only warns.
# ---------------------------------------------------------------------------
PDC = "drivers/pmdomain/mediatek/mtk-pm-domains.c"
t = read(PDC)
if "apply.py 23" not in t:
    # The SRAMs are brought up with the full MediaTek SRAM sequence, while NETSYS is still held in reset (the vendor's
    # netsys power-on releases its SRAM before RST_B; mainline does it after): at power-on the register reads
    # 0x03031012 -- banks down but SLEEP_B and ISOINT_B already set -- and only clearing PDN (first version of this
    # fix) left the PSE buffers returning frames assembled from the wrong places (trials 46-48). Order: CKISO=1,
    # ISOINT_B=0, SLEEP_B=0; PDN off, wait PDN acks; SLEEP_B=1, wait SLEEP_B ack (bit 12); ISOINT_B=1; CKISO=0.
    # The NETSYS_PWR_CON SRAM bit (8) is released at the same point, as the vendor does.
    # bring-up: log NETSYS's state as the kernel finds it (did LK leave NETSYS / the MED engine running?)
    a = ("static int scpsys_power_on(struct generic_pm_domain *genpd)\n{\n"
         "\tstruct scpsys_domain *pd = container_of(genpd, struct scpsys_domain, genpd);\n"
         "\tstruct scpsys *scpsys = pd->scpsys;\n\tbool tmp;\n\tint ret;\n\n")
    if t.count(a) != 1: sys.exit(f"{PDC}: power_on head anchor not found")
    t = t.replace(a, a +
        "#ifdef MTK_SCPD_MT6890_NETSYS_SRAM\t/* apply.py 23 */\n"
        "\tif (MTK_SCPD_CAPS(pd, MTK_SCPD_MT6890_NETSYS_SRAM)) {\n"
        "\t\tu32 c, s, st;\n\n"
        "\t\tregmap_read(scpsys->base, pd->data->ctl_offs, &c);\n"
        "\t\tregmap_read(scpsys->base, 0x378, &s);\n"
        "\t\tregmap_read(scpsys->base, 0x16c, &st);\n"
        "\t\tdev_info(scpsys->dev, \"%s as found: PWR_CON %#x S_SRAM_CON %#x PWR_STATUS %#x\\n\",\n"
        "\t\t\t genpd->name, c, s, st);\n"
        "\t\t/* LK powers NETSYS for the MED engine (medmcu firmware, medhw-gc microcode) when the DT has\n"
        "\t\t * the stock medmcu node: leave its state alone instead of running the power-on again */\n"
        "\t\tif ((st & pd->data->sta_mask) && (c & PWR_RST_B_BIT) && !(c & PWR_ISO_BIT) &&\n"
        "\t\t    !(s & GENMASK(17, 16))) {\n"
        "\t\t\tdev_info(scpsys->dev, \"%s: already on (LK), kept as is\\n\", genpd->name);\n"
        "\t\t\treturn 0;\n"
        "\t\t}\n"
        "\t}\n#endif\n")
    a = "\tregmap_set_bits(scpsys->base, pd->data->ctl_offs, PWR_RST_B_BIT);\n"
    if t.count(a) != 1: sys.exit(f"{PDC}: RST_B anchor not found")
    t = t.replace(a,
        "#ifdef MTK_SCPD_MT6890_NETSYS_SRAM\t/* apply.py 23 */\n"
        "\tif (MTK_SCPD_CAPS(pd, MTK_SCPD_MT6890_NETSYS_SRAM)) {\n"
        "\t\tu32 s, r = 0;\n\n"
        "\t\tregmap_set_bits(scpsys->base, 0x378, BIT(0));\t\t/* CKISO */\n"
        "\t\tregmap_clear_bits(scpsys->base, 0x378, BIT(1));\t\t/* ISOINT_B */\n"
        "\t\tregmap_clear_bits(scpsys->base, 0x378, BIT(4));\t\t/* SLEEP_B */\n"
        "\t\tudelay(1);\n"
        "\t\tregmap_clear_bits(scpsys->base, 0x378, GENMASK(17, 16));\t/* SRAM_PDN */\n"
        "\t\tr |= regmap_read_poll_timeout(scpsys->base, 0x378, s, !(s & GENMASK(25, 24)),\n"
        "\t\t\t\t\t       MTK_POLL_DELAY_US, MTK_POLL_TIMEOUT);\n"
        "\t\tregmap_set_bits(scpsys->base, 0x378, BIT(4));\t\t/* SLEEP_B */\n"
        "\t\tr |= regmap_read_poll_timeout(scpsys->base, 0x378, s, s & BIT(12),\n"
        "\t\t\t\t\t       MTK_POLL_DELAY_US, MTK_POLL_TIMEOUT);\n"
        "\t\tudelay(1);\n"
        "\t\tregmap_set_bits(scpsys->base, 0x378, BIT(1));\t\t/* ISOINT_B */\n"
        "\t\tregmap_clear_bits(scpsys->base, 0x378, BIT(0));\t\t/* CKISO */\n"
        "\t\tregmap_clear_bits(scpsys->base, pd->data->ctl_offs, BIT(8));\t/* NETSYS_PWR_CON SRAM_PDN */\n"
        "\t\tregmap_read(scpsys->base, 0x378, &s);\n"
        "\t\tif (r)\n"
        "\t\t\tdev_warn(scpsys->dev, \"%s: NETSYS SRAM acks missing: %#x\\n\", genpd->name, s);\n"
        "\t\telse\n"
        "\t\t\tdev_info(scpsys->dev, \"%s: NETSYS SRAMs on (NETSYS_S_SRAM_CON %#x)\\n\", genpd->name, s);\n"
        "\t}\n#endif\n" + a)
    write(PDC, t)

# ---------------------------------------------------------------------------
# 24. MT6890 modem power domain (MD1): the vendor's MD sequence (mtk-scpsys.c scpsys_md_power_on/off). The eCCCI
#     driver power-cycles the modem through runtime PM when ccci_mdinit starts it; without a domain the power-off
#     never happens and the modem boot handshake times out (trial 83). Power on: external buck isolation off
#     (SPM 0x398 bits 1:0), RST_B, then PWR_ON, wait PWR_STATUS, release bus protection. Off: the reverse, with the
#     isolation set before RST_B is cleared. If LK left the modem on (status bit set, RST_B set), probe keeps it.
# ---------------------------------------------------------------------------
t = read(PDC)
if "apply.py 24" not in t:
    a = "static int scpsys_power_on(struct generic_pm_domain *genpd)\n{\n"
    if t.count(a) != 1: sys.exit(f"{PDC}: power_on anchor (24) not found")
    t = t.replace(a, r"""#ifdef MTK_SCPD_MT6890_MD	/* apply.py 24 */
/* bus protection of the MT6890 modem: {set, clr, sta, mask} in infracfg_ao, in the vendor's order */
static const u32 mt6890_md_bp[][4] = {
	{ 0x02a0, 0x02a4, 0x0228, BIT(7) },
	{ 0x0b84, 0x0b88, 0x0b90, BIT(2) | BIT(10) },
	{ 0x0ba4, 0x0ba8, 0x0bb0, BIT(6) },
};

static int mt6890_md_power_on(struct scpsys_domain *pd)
{
	struct scpsys *scpsys = pd->scpsys;
	u32 c, st, v;
	int i, ret;

	regmap_read(scpsys->base, pd->data->ctl_offs, &c);
	regmap_read(scpsys->base, pd->data->pwr_sta_offs, &st);
	if ((st & pd->data->sta_mask) && (c & PWR_RST_B_BIT)) {
		dev_info(scpsys->dev, "md1: on (PWR_CON %#x PWR_STATUS %#x), kept as is\n", c, st);
		return 0;
	}
	regmap_clear_bits(scpsys->base, 0x398, GENMASK(1, 0));		/* external buck isolation off */
	regmap_set_bits(scpsys->base, pd->data->ctl_offs, PWR_RST_B_BIT);	/* MD: RST_B before PWR_ON */
	regmap_set_bits(scpsys->base, pd->data->ctl_offs, PWR_ON_BIT);
	ret = regmap_read_poll_timeout(scpsys->base, pd->data->pwr_sta_offs, st, st & pd->data->sta_mask,
				       MTK_POLL_DELAY_US, MTK_POLL_TIMEOUT);
	if (ret) {
		dev_err(scpsys->dev, "md1: no power ack (PWR_STATUS %#x)\n", st);
		return ret;
	}
	for (i = ARRAY_SIZE(mt6890_md_bp) - 1; i >= 0; i--) {
		regmap_write(pd->infracfg, mt6890_md_bp[i][1], mt6890_md_bp[i][3]);
		if (regmap_read_poll_timeout(pd->infracfg, mt6890_md_bp[i][2], v, !(v & mt6890_md_bp[i][3]),
					     MTK_POLL_DELAY_US, MTK_POLL_TIMEOUT))
			dev_warn(scpsys->dev, "md1: bus protection %#x not released (%#x)\n", mt6890_md_bp[i][2], v);
	}
	dev_info(scpsys->dev, "md1: powered on\n");
	return 0;
}

static int mt6890_md_power_off(struct scpsys_domain *pd)
{
	struct scpsys *scpsys = pd->scpsys;
	u32 st, v;
	int i, ret;

	for (i = 0; i < ARRAY_SIZE(mt6890_md_bp); i++) {
		regmap_write(pd->infracfg, mt6890_md_bp[i][0], mt6890_md_bp[i][3]);
		ret = regmap_read_poll_timeout(pd->infracfg, mt6890_md_bp[i][2], v,
					       (v & mt6890_md_bp[i][3]) == mt6890_md_bp[i][3],
					       MTK_POLL_DELAY_US, MTK_POLL_TIMEOUT);
		if (ret) {
			dev_err(scpsys->dev, "md1: bus protection %#x not set (%#x)\n", mt6890_md_bp[i][2], v);
			return ret;
		}
	}
	regmap_clear_bits(scpsys->base, pd->data->ctl_offs, PWR_ON_BIT);
	ret = regmap_read_poll_timeout(scpsys->base, pd->data->pwr_sta_offs, st, !(st & pd->data->sta_mask),
				       MTK_POLL_DELAY_US, MTK_POLL_TIMEOUT);
	if (ret) {
		dev_err(scpsys->dev, "md1: still on after power-off (PWR_STATUS %#x)\n", st);
		return ret;
	}
	regmap_set_bits(scpsys->base, 0x398, GENMASK(1, 0));		/* isolation before RST_B */
	regmap_clear_bits(scpsys->base, pd->data->ctl_offs, PWR_RST_B_BIT);
	dev_info(scpsys->dev, "md1: powered off\n");
	return 0;
}
#endif

""" + a)
    a = ("static int scpsys_power_on(struct generic_pm_domain *genpd)\n{\n"
         "\tstruct scpsys_domain *pd = container_of(genpd, struct scpsys_domain, genpd);\n"
         "\tstruct scpsys *scpsys = pd->scpsys;\n\tbool tmp;\n\tint ret;\n\n")
    if t.count(a) != 1: sys.exit(f"{PDC}: power_on head anchor (24) not found")
    t = t.replace(a, a + "#ifdef MTK_SCPD_MT6890_MD\t/* apply.py 24 */\n"
                  "\tif (MTK_SCPD_CAPS(pd, MTK_SCPD_MT6890_MD))\n\t\treturn mt6890_md_power_on(pd);\n#endif\n")
    a = ("static int scpsys_power_off(struct generic_pm_domain *genpd)\n{\n"
         "\tstruct scpsys_domain *pd = container_of(genpd, struct scpsys_domain, genpd);\n"
         "\tstruct scpsys *scpsys = pd->scpsys;\n\tbool tmp;\n\tint ret;\n\n")
    if t.count(a) != 1: sys.exit(f"{PDC}: power_off head anchor (24) not found")
    t = t.replace(a, a + "#ifdef MTK_SCPD_MT6890_MD\t/* apply.py 24 */\n"
                  "\tif (MTK_SCPD_CAPS(pd, MTK_SCPD_MT6890_MD))\n\t\treturn mt6890_md_power_off(pd);\n#endif\n")
    write(PDC, t)

# ---------------------------------------------------------------------------
# 25. QDMA TX reclaim on MT6890 (QDMA v2 descriptors on a NETSYS v1 SoC): the vendor checks the CPU-owner bit on
#     the CURRENT descriptor before stepping to and reclaiming the next one; mainline steps first and checks the next
#     one. On this hardware mainline's order always stops one descriptor short (live: QDMA DRX_PTR permanently one
#     descriptor (0x20) ahead of CRX_PTR), so the last frame of every burst stayed unreclaimed; with BQL that stops
#     the queue when the stranded frame exceeds the queue's limit, until the 5 s TX watchdog (lan2 = tx queue 5).
# ---------------------------------------------------------------------------
ETH = "drivers/net/ethernet/mediatek/mtk_eth_soc.c"
t = read(ETH)
if "apply.py 25" not in t:
    a = ("	while ((cpu != dma) && budget) {\n"
         "		u32 next_cpu = desc->txd2;\n\n"
         "		desc = mtk_qdma_phys_to_virt(ring, desc->txd2);\n"
         "		if ((desc->txd3 & TX_DMA_OWNER_CPU) == 0)\n"
         "			break;\n")
    if t.count(a) != 1: sys.exit(f"{ETH}: poll_tx_qdma anchor (25) not found")
    t = t.replace(a,
         "	while ((cpu != dma) && budget) {\n"
         "		u32 next_cpu = desc->txd2;\n\n"
         "		/* apply.py 25: MT6890 (qdma_v2 on version 1) owns the CURRENT descriptor, as the vendor checks */\n"
         "		if (eth->soc->qdma_v2 && eth->soc->version == 1 &&\n"
         "		    (desc->txd3 & TX_DMA_OWNER_CPU) == 0)\n"
         "			break;\n"
         "		desc = mtk_qdma_phys_to_virt(ring, desc->txd2);\n"
         "		if (!(eth->soc->qdma_v2 && eth->soc->version == 1) &&\n"
         "		    (desc->txd3 & TX_DMA_OWNER_CPU) == 0)\n"
         "			break;\n")
    write(ETH, t)

# ---------------------------------------------------------------------------
# 26. MT7915 EEPROM from the board's calibration (meteor2): the stock vendor driver reads e2p-5g (pcie0) and e2p-2g
#     (pcie1) from nvcfg; the 6.12 test system copies them from its checked RAM copies to
#     /lib/firmware/mediatek/meteor2-eeprom-<pci domain>.bin before it loads mt7915e. Used only when the chip has
#     no flash EEPROM (efuse mode), exactly as the driver's own default-bin path (flash_mode).
# ---------------------------------------------------------------------------
EE = "drivers/net/wireless/mediatek/mt76/mt7915/eeprom.c"
t = read(EE)
if "apply.py 26" not in t:
    a = ("	ret = mt76_eeprom_init(&dev->mt76, eeprom_size);\n"
         "	if (ret < 0)\n"
         "		return ret;\n\n"
         "	if (ret) {\n"
         "		dev->flash_mode = true;\n"
         "	} else {\n")
    if t.count(a) != 1: sys.exit(f"{EE}: eeprom_load anchor (26) not found")
    t = t.replace(a,
         "	ret = mt76_eeprom_init(&dev->mt76, eeprom_size);\n"
         "	if (ret < 0)\n"
         "		return ret;\n\n"
         "	/* apply.py 26: the board's calibration, per PCI domain (meteor2) */\n"
         "	if (!ret && dev_is_pci(dev->mt76.dev) && is_mt7915(&dev->mt76) &&\n"
         "	    of_machine_is_compatible(\"telstra,meteor2\")) {\n"
         "		const struct firmware *fw = NULL;\n"
         "		int domain = pci_domain_nr(to_pci_dev(dev->mt76.dev)->bus);\n"
         "		u8 *eeprom = dev->mt76.eeprom.data;\n"
         "		char name[48];\n\n"
         "		snprintf(name, sizeof(name), \"mediatek/meteor2-eeprom-%04x.bin\", domain);\n"
         "		if ((domain == 0 || domain == 1) &&\n"
         "		    !request_firmware_direct(&fw, name, dev->mt76.dev) &&\n"
         "		    fw->size >= eeprom_size) {\n"
         "			memcpy(eeprom, fw->data, eeprom_size);\n"
         "			/* each chip's band, as the stock driver's profiles: pcie0 = 5 GHz, pcie1 = 2.4 GHz (the board's\n"
         "			 * EEPROMs leave it unset, which reads as dual band: OpenWrt then put both radios on 5 GHz) */\n"
         "			u8p_replace_bits(&eeprom[MT_EE_WIFI_CONF],\n"
         "					 domain ? MT_EE_BAND_SEL_2GHZ : MT_EE_BAND_SEL_5GHZ,\n"
         "					 MT_EE_WIFI_CONF0_BAND_SEL);\n"
         "			dev_info(dev->mt76.dev, \"EEPROM from %s\\n\", name);\n"
         "			ret = 1;\n"
         "		}\n"
         "		release_firmware(fw);\n"
         "	}\n\n"
         "	if (ret) {\n"
         "		dev->flash_mode = true;\n"
         "	} else {\n")
    if "#include <linux/pci.h>" not in t:
        t = t.replace("#include <linux/firmware.h>\n", "#include <linux/firmware.h>\n#include <linux/pci.h>\n", 1)
    if "#include <linux/of.h>" not in t:
        t = t.replace("#include <linux/pci.h>\n", "#include <linux/of.h>\n#include <linux/pci.h>\n", 1)
    write(EE, t)

# ---------------------------------------------------------------------------
# 27. LVTS (SoC/modem die temperature, hardware reset at 117 C): the vendor 4.19 driver ported to the 6.12 API
#     (backport/drivers/thermal/mediatek/m2_*.c)
# ---------------------------------------------------------------------------
append_line("drivers/thermal/mediatek/Makefile", "obj-$(CONFIG_THERMAL_OF) += m2_soc_temp_lvts.o m2_lvts_v5.o", "m2_soc_temp_lvts.o")
# board NTCs (PA, RF, crystal, SoC/DRAM) via the TIA registers, calibrated from the PMIC efuse over SPMI
append_line("drivers/thermal/mediatek/Makefile", "obj-$(CONFIG_SPMI) += m2_board_temp.o", "m2_board_temp.o")
# modem coolers (MUTT: PA TX duty cycle / data off) over CCCI, bound to the PA NTC zones
append_line("drivers/thermal/mediatek/Makefile", "obj-$(CONFIG_MTK_ECCCI_DRIVER) += m2_md_cooling.o", "m2_md_cooling.o")

# 28. efuse cells from LK's copy (atag,devinfo): the vendor mtk-devinfo nvmem driver
append_line("drivers/nvmem/Makefile", "obj-$(CONFIG_NVMEM) += m2-mtk-devinfo.o", "m2-mtk-devinfo.o")

# 29. the secure firmware's random number generator (stock hwrng "mediatek,mt67xx-rng"), credited
append_line("drivers/char/hw_random/Makefile", "obj-$(CONFIG_HW_RANDOM) += m2-mt67xx-rng.o", "m2-mt67xx-rng.o")

# ---------------------------------------------------------------------------
# 30. MT6890: the DSA conduit (eth1, the fixed 2.5G link to the MT7531) is never taken down again once it is up. A
#     second phylink stop/start on it (OpenWrt's preinit/netifd, a MAC change) left the transmit path to the switch
#     dead (QDMA queue 5 never completed; test system and OpenWrt, 2026-12-04). ndo_stop only stops its queues,
#     ndo_open starts them again; the link, the SerDes and the DMA reference stay as they are.
# ---------------------------------------------------------------------------
EH = "drivers/net/ethernet/mediatek/mtk_eth_soc.h"
t = read(EH)
if "m2_kept" not in t:
    a = "struct mtk_mac {\n"
    if t.count(a) != 1: sys.exit(f"{EH}: struct mtk_mac anchor (30) not found")
    t = t.replace(a, a + "\tbool\t\t\t\tm2_kept;\t/* apply.py 30: MT6890 conduit stays up */\n")
    write(EH, t)
t = read(ETH)
if "apply.py 30" not in t:
    a = ("static int mtk_open(struct net_device *dev)\n{\n"
         "	struct mtk_mac *mac = netdev_priv(dev);\n"
         "	struct mtk_eth *eth = mac->hw;\n")
    if t.count(a) != 1: sys.exit(f"{ETH}: mtk_open anchor (30) not found")
    t = t.replace(a, a)
    b = "	ppe_num = eth->soc->ppe_num;\n\n	err = phylink_of_phy_connect(mac->phylink, mac->of_node, 0);\n"
    if t.count(b) != 1: sys.exit(f"{ETH}: mtk_open connect anchor (30) not found")
    t = t.replace(b, "	ppe_num = eth->soc->ppe_num;\n\n"
         "	/* apply.py 30: MT6890 DSA conduit already up: only its queues were stopped */\n"
         "	if (mac->m2_kept) {\n"
         "		netif_tx_start_all_queues(dev);\n"
         "		return 0;\n"
         "	}\n\n"
         "	err = phylink_of_phy_connect(mac->phylink, mac->of_node, 0);\n")
    c = ("	if (mtk_uses_dsa(dev) && !eth->prog) {\n"
         "		for (i = 0; i < ARRAY_SIZE(eth->dsa_meta); i++) {\n")
    if t.count(c) != 1: sys.exit(f"{ETH}: mtk_open dsa anchor (30) not found")
    t = t.replace(c, "	if (mtk_uses_dsa(dev) && eth->soc->qdma_v2 && eth->soc->version == 1)\n"
         "		mac->m2_kept = true;	/* apply.py 30 */\n\n" + c)
    d = ("static int mtk_stop(struct net_device *dev)\n{\n"
         "	struct mtk_mac *mac = netdev_priv(dev);\n"
         "	struct mtk_eth *eth = mac->hw;\n"
         "	int i;\n\n")
    if t.count(d) != 1: sys.exit(f"{ETH}: mtk_stop anchor (30) not found")
    t = t.replace(d, d + "	/* apply.py 30: MT6890 DSA conduit: stop the queues only, keep the link to the switch */\n"
         "	if (mac->m2_kept) {\n"
         "		netif_tx_disable(dev);\n"
         "		return 0;\n"
         "	}\n\n")
    write(ETH, t)

# 31. ccmni TCP receive stalls (issue #2): with ENABLE_WQ_GRO and no MODEM_CAP_NAPI (DPMAIF on MT6890) the vendor
#     driver feeds TCP to napi_gro_receive()/napi_gro_flush() from its own RX path, never from a NAPI poll. On 4.19
#     that delivered packets at once; since 5.4 GRO queues finished skbs on napi->rx_list (gro_normal_one), which only
#     reaches the stack at napi_complete_done() or once net.core.gro_normal_batch (8) segments pile up. So every
#     inbound TCP packet waited for 7 more from any flow (seconds on a quiet link; ICMP/UDP unaffected). Deliver the
#     list ourselves after each flush. (openwrt612 also ships net.core.gro_normal_batch=1 as a backstop.)
CC = f"{M}/ccmni/ccmni.c"
sub_all(CC, "#include <net/ip.h>\n", "#include <net/ip.h>\n#include <net/gro.h>\n", 1)
sub_all(CC, "\t\t\tnapi_gro_receive(ccmni->napi, skb);\n\t\t\tccmni_gro_flush(ccmni);\n",
        "\t\t\tnapi_gro_receive(ccmni->napi, skb);\n\t\t\tccmni_gro_flush(ccmni);\n"
        "\t\t\tgro_normal_list(ccmni->napi);\t/* apply.py 31 */\n")
sub_all(CC, "\t\tccmni->rx_gro_cnt++;\n\t\tnapi_gro_flush(ccmni->napi, false);\n",
        "\t\tccmni->rx_gro_cnt++;\n\t\tnapi_gro_flush(ccmni->napi, false);\n"
        "\t\tgro_normal_list(ccmni->napi);\t/* apply.py 31 */\n")

# MCUPM firmware owns the shared A55 clock and rails.
append_line("drivers/cpufreq/Makefile", "obj-$(CONFIG_CPU_FREQ) += mt6890-mcupm.o", "mt6890-mcupm.o")

print("apply: all edits present")
