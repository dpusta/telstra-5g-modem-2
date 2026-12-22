/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * MT6890 (T750) power domains for mainline's mtk-pm-domains driver.
 *
 * The NETSYS (Ethernet frame engine) domain and the four SGMII domains are described: the two SerDes paths of the
 * Ethernet block (sgmiisys 0x10060000/0x10070000 and their analog companions
 * 0x11ed0000/0x11ee0000) sit in them, and nothing else in this port powers
 * them up. Values from the vendor 4.19 kernel (drivers/soc/mediatek/
 * mtk-scpsys.c, scp_domain_data_mt6890 + mt6890_data.regs): no SRAM bits, no
 * bus protection, no clocks; status in PWR_STATUS 0x16c / PWR_STATUS_2ND
 * 0x170. The vendor makes each *_PHY domain the parent of its *_TOP domain;
 * the device tree nests them the same way.
 *
 * MTK_SCPD_ALWAYS_ON: the vendor kernel keeps these on for its whole lifetime
 * ("mediatek,sgmii-bring-up"), and mainline's Ethernet driver can only be
 * attached to one domain, so all four are switched on when the driver probes
 * and never switched off. Only domains present in the device tree are registered.
 * SSUSB and its parent PHY use the MT6890 vendor scpsys sequence.
 */
#ifndef __SOC_MEDIATEK_MT6890_PM_DOMAINS_H
#define __SOC_MEDIATEK_MT6890_PM_DOMAINS_H

#include "mtk-pm-domains.h"
#include <dt-bindings/power/mt6890-power.h>

/* NETSYS SRAM power-down bits in SPM NETSYS_S_SRAM_CON (0x378), cleared at power-on (apply.py 23) */
#define MTK_SCPD_MT6890_NETSYS_SRAM	BIT(15)
/* modem (MD1): the vendor's MTK_SCPD_MD_OPS sequence, not mainline's generic one (apply.py 24) */
#define MTK_SCPD_MT6890_MD	BIT(14)

#define MT6890_PWR_STATUS	0x16c
#define MT6890_PWR_STATUS_2ND	0x170

static const struct scpsys_domain_data scpsys_domain_data_mt6890[] = {
	/* PCIe (Wi-Fi radios): the vendor's PEXTP domains (mtk-scpsys.c scp_domain_data_mt6890): the three MAC
	 * domains with their SRAM bit 8 / ack bit 12, and the four PHY domains (plain). Stock DT: pcie0 in D_2LX1 + phy
	 * 17, pcie1 in R_2LX1 + phy 18, pcie2/pcie3 in R_1LX2 + phy 19/20. Switched on when the PCIe host/PHY probe. */
	[MT6890_POWER_DOMAIN_PEXTP_D_2LX1] = {
		.name = "pextp_d_2lx1",
		.sta_mask = BIT(12),
		.ctl_offs = 0x330,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.sram_pdn_bits = GENMASK(8, 8),
		.sram_pdn_ack_bits = GENMASK(12, 12),
	},
	[MT6890_POWER_DOMAIN_PEXTP_R_2LX1] = {
		.name = "pextp_r_2lx1",
		.sta_mask = BIT(13),
		.ctl_offs = 0x334,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.sram_pdn_bits = GENMASK(8, 8),
		.sram_pdn_ack_bits = GENMASK(12, 12),
	},
	[MT6890_POWER_DOMAIN_PEXTP_R_1LX2] = {
		.name = "pextp_r_1lx2",
		.sta_mask = BIT(14),
		.ctl_offs = 0x338,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.sram_pdn_bits = GENMASK(8, 8),
		.sram_pdn_ack_bits = GENMASK(12, 12),
	},
	[MT6890_POWER_DOMAIN_PEXTP_D_2LX1_PHY] = {
		.name = "pextp_d_2lx1_phy",
		.sta_mask = BIT(3),
		.ctl_offs = 0x30c,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
	},
	[MT6890_POWER_DOMAIN_PEXTP_R_2LX1_PHY] = {
		.name = "pextp_r_2lx1_phy",
		.sta_mask = BIT(4),
		.ctl_offs = 0x310,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
	},
	[MT6890_POWER_DOMAIN_PEXTP_R_1LX2_0P_PHY] = {
		.name = "pextp_r_1lx2_0p_phy",
		.sta_mask = BIT(5),
		.ctl_offs = 0x314,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
	},
	[MT6890_POWER_DOMAIN_PEXTP_R_1LX2_1P_PHY] = {
		.name = "pextp_r_1lx2_1p_phy",
		.sta_mask = BIT(6),
		.ctl_offs = 0x318,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
	},
	/* MD1: the modem. SPM MD1_PWR_CON 0x300, PWR_STATUS bit 0, external buck isolation SPM 0x398 bits 1:0;
	 * bus protection infracfg_ao 0x2a0/0x2a4/0x228 bit 7, 0xb84/0xb88/0xb90 bits 2|10, 0xba4/0xba8/0xbb0
	 * bit 6 (vendor mtk-scpsys.c scp_domain_data_mt6890). LK powers it and starts the modem; the eCCCI driver
	 * resets it when ccci_mdinit starts the modem (pm_runtime put, then get), so it needs a real domain:
	 * with none, "md_cd_check_md_power_off() return -1" and the modem boot handshake times out. Power on/off
	 * use the vendor's MD order (RST_B before PWR_ON; isolation before RST_B on the way down): apply.py 24 */
	[MT6890_POWER_DOMAIN_MD1] = {
		.name = "md1",
		.sta_mask = BIT(0),
		.ctl_offs = 0x300,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.caps = MTK_SCPD_MT6890_MD | MTK_SCPD_ACTIVE_WAKEUP,
	},
	/* NETSYS: frame engine, PDMA/QDMA, GMACs, MDIO (0x15000000-0x1511ffff).
	 * SPM NETSYS_PWR_CON 0x34c, PWR_STATUS bit 19 (vendor clk-mt6890.c
	 * pwr_names[19], ATF mt_spm_reg.h). The vendor 4.19 kernel never powers
	 * it (its DT comments out power-domains = <... NETSYS>); with the stock
	 * kernel it is on (0x34c = 0x0d: RST_B, ON, ON_2ND; SRAM bit 8 and ack
	 * bit 12 clear). Under 6.12 bit 19 stayed 0 and every NETSYS register
	 * read 0 (switch MDIO "reset timeout", TX queue timeouts). Bus
	 * protection: the vendor's infracfg_ao VDNR_1 bits 4 and 17 (its unused
	 * "eth" domain at 0x33c names them; with the stock kernel they are
	 * clear), released without waiting for the ack, as the vendor does. The
	 * NETSYS clock muxes are named in the DT node and enabled first */
	[MT6890_POWER_DOMAIN_SSUSB_PHY] = {
		.name = "ssusb_phy",
		.sta_mask = BIT(7),
		.ctl_offs = 0x31c,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
	},
	[MT6890_POWER_DOMAIN_SSUSB] = {
		.name = "ssusb",
		.sta_mask = BIT(16),
		.ctl_offs = 0x340,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.sram_pdn_bits = BIT(8),
		.sram_pdn_ack_bits = BIT(12),
		.bp_cfg = {
			BUS_PROT_WR_IGN(INFRA, BIT(1) | BIT(2), 0x0ba4, 0x0ba8, 0x0bb0),
			BUS_PROT_WR_IGN(INFRA, BIT(11), 0x0ba4, 0x0ba8, 0x0bb0),
		},
	},
	[MT6890_POWER_DOMAIN_NETSYS] = {
		.name = "netsys",
		.sta_mask = BIT(19),
		.ctl_offs = 0x34c,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.sram_pdn_bits = GENMASK(8, 8),
		.sram_pdn_ack_bits = GENMASK(12, 12),
		.bp_cfg = {
			BUS_PROT_WR_IGN(INFRA, BIT(4) | BIT(17), 0x0ba4, 0x0ba8, 0x0bb0),
		},
		.caps = MTK_SCPD_ALWAYS_ON | MTK_SCPD_MT6890_NETSYS_SRAM,
	},
	[MT6890_POWER_DOMAIN_SGMII_0_PHY] = {
		.name = "sgmii_0_phy",
		.sta_mask = BIT(8),
		.ctl_offs = 0x358,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.caps = MTK_SCPD_ALWAYS_ON,
	},
	[MT6890_POWER_DOMAIN_SGMII_0_TOP] = {
		.name = "sgmii_0_top",
		.sta_mask = BIT(17),
		.ctl_offs = 0x360,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.caps = MTK_SCPD_ALWAYS_ON,
	},
	[MT6890_POWER_DOMAIN_SGMII_1_PHY] = {
		.name = "sgmii_1_phy",
		.sta_mask = BIT(10),
		.ctl_offs = 0x35c,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.caps = MTK_SCPD_ALWAYS_ON,
	},
	[MT6890_POWER_DOMAIN_SGMII_1_TOP] = {
		.name = "sgmii_1_top",
		.sta_mask = BIT(18),
		.ctl_offs = 0x364,
		.pwr_sta_offs = MT6890_PWR_STATUS,
		.pwr_sta2nd_offs = MT6890_PWR_STATUS_2ND,
		.caps = MTK_SCPD_ALWAYS_ON,
	},
};

static const struct scpsys_soc_data mt6890_scpsys_data = {
	.domains_data = scpsys_domain_data_mt6890,
	.num_domains = ARRAY_SIZE(scpsys_domain_data_mt6890),
};

#endif /* __SOC_MEDIATEK_MT6890_PM_DOMAINS_H */
