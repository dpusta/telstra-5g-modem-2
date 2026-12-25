// SPDX-License-Identifier: GPL-2.0
/*
 * MT6330 PMIC: the modem's RF and modem power rails under hardware control, as the stock system has them.
 *
 * On the stock system the vendor PMIC driver's low-power setup (PMIC_LP_INIT_SETTING) binds the RF LDOs (vrf18,
 * vrf13, vrf09: SRCLKEN1; vrfck, vbbck: SRCLKEN14), vsram_rfdig and the modem bucks (vrfdig, vmd11, vsram_md) to
 * the modem's clock-request signals: they are off in software and switched on by the modem itself. This 6.12 port
 * has no MT6330 driver. The values below are the stock system's, read register by register from the running stock
 * router (pmic_access, read only). At probe: every register is logged with its current value (what LK left) and
 * the stock value; with "telstra,apply-stock" in the DT node, differing registers are set to the stock value and
 * read back. Only enable-control / op-mode / op-config bits are touched; no voltage selector is written.
 */
#include <linux/mod_devicetable.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/spmi.h>

static const struct {
	u16 addr;
	u8 val;
	const char *name;
} m2_mt6330_stock[] = {
	{ 0x1cd7, 0x00, "LDO_VRF18_CON0" },
	{ 0x1cd9, 0x14, "LDO_VRF18_CON2" },
	{ 0x1cdb, 0x02, "LDO_VRF18_OP_EN0" },
	{ 0x1cde, 0x80, "LDO_VRF18_OP_EN1" },
	{ 0x1ce1, 0x00, "LDO_VRF18_OP_CFG0" },
	{ 0x1ce4, 0x00, "LDO_VRF18_OP_CFG1" },
	{ 0x1cc7, 0x00, "LDO_VRF13_CON0" },
	{ 0x1cc9, 0x14, "LDO_VRF13_CON2" },
	{ 0x1ccb, 0x02, "LDO_VRF13_OP_EN0" },
	{ 0x1cce, 0x80, "LDO_VRF13_OP_EN1" },
	{ 0x1cd1, 0x00, "LDO_VRF13_OP_CFG0" },
	{ 0x1cd4, 0x00, "LDO_VRF13_OP_CFG1" },
	{ 0x1ca7, 0x00, "LDO_VRF09_CON0" },
	{ 0x1ca9, 0x14, "LDO_VRF09_CON2" },
	{ 0x1cab, 0x02, "LDO_VRF09_OP_EN0" },
	{ 0x1cae, 0x80, "LDO_VRF09_OP_EN1" },
	{ 0x1cb1, 0x00, "LDO_VRF09_OP_CFG0" },
	{ 0x1cb4, 0x00, "LDO_VRF09_OP_CFG1" },
	{ 0x1bb7, 0x00, "LDO_VRFCK_CON0" },
	{ 0x1bb9, 0x1c, "LDO_VRFCK_CON2" },
	{ 0x1bbb, 0x00, "LDO_VRFCK_OP_EN0" },
	{ 0x1bbe, 0xc0, "LDO_VRFCK_OP_EN1" },
	{ 0x1bc1, 0x00, "LDO_VRFCK_OP_CFG0" },
	{ 0x1bc4, 0x00, "LDO_VRFCK_OP_CFG1" },
	{ 0x1ba7, 0x00, "LDO_VBBCK_CON0" },
	{ 0x1ba9, 0x1c, "LDO_VBBCK_CON2" },
	{ 0x1bab, 0x00, "LDO_VBBCK_OP_EN0" },
	{ 0x1bae, 0xc0, "LDO_VBBCK_OP_EN1" },
	{ 0x1bb1, 0x00, "LDO_VBBCK_OP_CFG0" },
	{ 0x1bb4, 0x00, "LDO_VBBCK_OP_CFG1" },
	{ 0x1e07, 0x01, "LDO_VSRAM_RFDIG_CON0" },
	{ 0x1e09, 0x1c, "LDO_VSRAM_RFDIG_CON2" },
	{ 0x1e13, 0x02, "LDO_VSRAM_RFDIG_OP_EN0" },
	{ 0x1e16, 0x80, "LDO_VSRAM_RFDIG_OP_EN1" },
	{ 0x1e19, 0x02, "LDO_VSRAM_RFDIG_OP_CFG0" },
	{ 0x1e1c, 0x00, "LDO_VSRAM_RFDIG_OP_CFG1" },
	{ 0x1bc7, 0x01, "LDO_VXO22_CON0" },
	{ 0x1bc9, 0x1c, "LDO_VXO22_CON2" },
	{ 0x1bcb, 0x05, "LDO_VXO22_OP_EN0" },
	{ 0x1bce, 0xc0, "LDO_VXO22_OP_EN1" },
	{ 0x1bd1, 0x05, "LDO_VXO22_OP_CFG0" },
	{ 0x1bd4, 0x00, "LDO_VXO22_OP_CFG1" },
	{ 0x150c, 0x05, "BUCK_VMD11_OP_EN_0" },
	{ 0x150f, 0x80, "BUCK_VMD11_OP_EN_1" },
	{ 0x1512, 0x05, "BUCK_VMD11_OP_CFG_0" },
	{ 0x1515, 0x00, "BUCK_VMD11_OP_CFG_1" },
	{ 0x1518, 0xff, "BUCK_VMD11_OP_MODE_0" },
	{ 0x151b, 0x7f, "BUCK_VMD11_OP_MODE_1" },
	{ 0x160c, 0x05, "BUCK_VSRAM_MD_OP_EN_0" },
	{ 0x160f, 0x80, "BUCK_VSRAM_MD_OP_EN_1" },
	{ 0x1612, 0x05, "BUCK_VSRAM_MD_OP_CFG_0" },
	{ 0x1615, 0x00, "BUCK_VSRAM_MD_OP_CFG_1" },
	{ 0x1618, 0xff, "BUCK_VSRAM_MD_OP_MODE_0" },
	{ 0x161b, 0x7f, "BUCK_VSRAM_MD_OP_MODE_1" },
	{ 0x168c, 0x02, "BUCK_VRFDIG_OP_EN_0" },
	{ 0x168f, 0x80, "BUCK_VRFDIG_OP_EN_1" },
	{ 0x1692, 0x02, "BUCK_VRFDIG_OP_CFG_0" },
	{ 0x1695, 0x00, "BUCK_VRFDIG_OP_CFG_1" },
	{ 0x1698, 0xff, "BUCK_VRFDIG_OP_MODE_0" },
	{ 0x169b, 0x7f, "BUCK_VRFDIG_OP_MODE_1" },
};

#include "m2-mt6330-cal.h"

#if IS_ENABLED(CONFIG_RTC_CLASS)
#include <linux/rtc.h>

/* MT6330 TC registers are spaced two bytes apart. The PMIC weekday is
 * unreliable on Meteor2. Derive weekday and day of year from the date.
 * Do not change clock gates, clear interrupt status or unlock writes.
 */
static int m2_read_time(struct device *dev, struct rtc_time *tm)
{
	struct spmi_device *sdev = to_spmi_device(dev);
	static const u8 masks[] = { 63, 63, 31, 31, 7, 15, 127 };
	u8 data[7], last;
	int i, rc, tries;

	for (tries = 0; tries < 3; tries++) {
		for (i = 0; i < ARRAY_SIZE(data); i++) {
			rc = spmi_ext_register_readl(sdev, 0x592 + 2 * i,
						     &data[i], 1);
			if (rc)
				return rc;
			data[i] &= masks[i];
		}
		rc = spmi_ext_register_readl(sdev, 0x592, &last, 1);
		if (rc)
			return rc;
		if (data[0] != (last & masks[0]))
			continue;
		tm->tm_sec = data[0];
		tm->tm_min = data[1];
		tm->tm_hour = data[2];
		tm->tm_mday = data[3];
		tm->tm_mon = data[5] - 1;
		tm->tm_year = data[6] + 68;
		if (rtc_valid_tm(tm))
			return -EINVAL;
		rtc_time64_to_tm(rtc_tm_to_time64(tm), tm);
		return 0;
	}
	return -EAGAIN;
}

static const struct rtc_class_ops m2_rtc_ops = {
	.read_time = m2_read_time,
};

static int m2_add_rtc(struct device *dev)
{
	struct rtc_device *rtc = devm_rtc_allocate_device(dev);

	if (IS_ERR(rtc))
		return PTR_ERR(rtc);
	rtc->ops = &m2_rtc_ops;
	rtc->range_max = mktime64(2095, 12, 31, 23, 59, 59);
	clear_bit(RTC_FEATURE_ALARM, rtc->features);
	return devm_rtc_register_device(rtc);
}
#endif

static int m2_mt6330_probe(struct spmi_device *sdev)
{
	bool apply = of_property_read_bool(sdev->dev.of_node, "telstra,apply-stock");
	unsigned int i, diff = 0, set = 0;
	u8 v, r;
	int ret;

	for (i = 0; i < ARRAY_SIZE(m2_mt6330_stock); i++) {
		ret = spmi_ext_register_readl(sdev, m2_mt6330_stock[i].addr, &v, 1);
		if (ret) {
			dev_err(&sdev->dev, "%s (%#x): read failed %d\n", m2_mt6330_stock[i].name,
				m2_mt6330_stock[i].addr, ret);
			continue;
		}
		if (v == m2_mt6330_stock[i].val)
			continue;
		diff++;
		r = v;
		if (apply) {
			ret = spmi_ext_register_writel(sdev, m2_mt6330_stock[i].addr, &m2_mt6330_stock[i].val, 1);
			if (!ret)
				ret = spmi_ext_register_readl(sdev, m2_mt6330_stock[i].addr, &r, 1);
			if (!ret && r == m2_mt6330_stock[i].val)
				set++;
		}
		dev_info(&sdev->dev, "%-24s %#06x: LK %#04x stock %#04x%s %#04x\n", m2_mt6330_stock[i].name,
			 m2_mt6330_stock[i].addr, v, m2_mt6330_stock[i].val, apply ? " now" : "", r);
	}
	dev_info(&sdev->dev, "%u of %zu RF/modem power-control registers differed from stock%s\n", diff,
		 ARRAY_SIZE(m2_mt6330_stock), apply ? (set == diff ? ", all set to stock" : ", NOT all set") : "");
	if (of_property_read_bool(sdev->dev.of_node, "telstra,die-sensors")) {
		ret = m2_die_register(sdev);
		if (ret)
			dev_warn(&sdev->dev, "PMIC temperature sensors unavailable: %d\n", ret);
	}
#if IS_ENABLED(CONFIG_RTC_CLASS)
	ret = m2_add_rtc(&sdev->dev);
	if (ret)
		dev_warn(&sdev->dev, "RTC unavailable: %d\n", ret);
#endif
	return 0;
}

static const struct of_device_id m2_mt6330_of_match[] = {
	{ .compatible = "telstra,meteor2-mt6330-lp" },
	{ }
};

static struct spmi_driver m2_mt6330_driver = {
	.probe = m2_mt6330_probe,
	.driver = {
		.name = "m2-mt6330-lp",
		.of_match_table = m2_mt6330_of_match,
		.suppress_bind_attrs = true,
	},
};
module_spmi_driver(m2_mt6330_driver);
MODULE_LICENSE("GPL");
