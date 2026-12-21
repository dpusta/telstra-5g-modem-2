// SPDX-License-Identifier: GPL-2.0-only
/* Meteor2 has no MT6330 regulator or clock-buffer driver on Linux 6.12.
 * Mirror the two stock GNSS requests. Do not select any voltage or mode.
 * Only use the board's fixed SPMI supply with the other clients inactive. */
#include <linux/module.h>
#include <linux/spmi.h>
#include <linux/of.h>
#include <linux/delay.h>
#include <linux/clk.h>
#include <linux/clk-provider.h>
#include <dt-bindings/clock/mt6890-clk.h>

static void check_pmic_clock(void)
{
	struct of_phandle_args spec = { .args_count = 1, .args = { CLK_IFRAO_PMIC_CONN_SET } };
	struct clk *clk;

	spec.np = of_find_compatible_node(NULL, NULL, "mediatek,mt6890-infracfg_ao");
	if (!spec.np)
		return;
	clk = of_clk_get_from_provider(&spec);
	of_node_put(spec.np);
	if (IS_ERR(clk))
		return;
	pr_info("meteor2-gnss: pmic_conn enabled=%d rate=%lu\n",
		__clk_is_enabled(clk), clk_get_rate(clk));
	clk_put(clk);
}

#define VCN18_CON0 0x1c29
#define VCN18_MON  0x1c2c
#define SRCLKEN_IN3 0x412

static struct spmi_device *pmic;
static bool monitor;
module_param(monitor, bool, 0400);

static int read8(u16 reg)
{
	u8 val;
	int ret = spmi_ext_register_readl(pmic, reg, &val, 1);

	return ret ? ret : val;
}

static int change(u16 reg, u8 old, u8 val)
{
	int ret = read8(reg);

	if (ret < 0)
		return ret;
	if (ret != old)
		return -EBUSY;
	ret = spmi_ext_register_writel(pmic, reg, &val, 1);
	if (ret)
		return ret;
	return read8(reg) == val ? 0 : -EIO;
}

static int __init gnss_power_init(void)
{
	struct device_node *np;
	int ret = -ENODEV;

	np = of_find_compatible_node(NULL, NULL, "telstra,meteor2-mt6330-lp");
	if (!np)
		return -ENODEV;
	pmic = spmi_find_device_by_of_node(np);
	of_node_put(np);
	if (!pmic)
		return -ENODEV;
	if (pmic->usid != 4)
		goto out;
	pr_info("meteor2-gnss: supply=%d monitor=%d clock=%d\n",
		read8(VCN18_CON0), read8(VCN18_MON), read8(SRCLKEN_IN3));
	if (monitor)
		return 0;
	if (read8(SRCLKEN_IN3) != 0 || read8(VCN18_CON0) != 0) {
		ret = -EBUSY;
		goto out;
	}
	check_pmic_clock();
	ret = change(VCN18_CON0, 0, 1);
	if (ret)
		goto out;
	usleep_range(250, 500);
	ret = change(SRCLKEN_IN3, 0, 1);
	if (ret)
		goto disable;
	usleep_range(1000, 1500);
	pr_info("meteor2-gnss: VCN18 monitor=%d XO request=%d\n",
		read8(VCN18_MON), read8(SRCLKEN_IN3));
	return 0;
disable:
	if (read8(VCN18_CON0) != 0 && change(VCN18_CON0, 1, 0))
		pr_err("meteor2-gnss: supply rollback failed\n");
out:
	put_device(&pmic->dev);
	return ret;
}

static void __exit gnss_power_exit(void)
{
	if (monitor) {
		put_device(&pmic->dev);
		return;
	}
	if (read8(SRCLKEN_IN3) != 0 && change(SRCLKEN_IN3, 1, 0))
		pr_err("meteor2-gnss: clock release failed\n");
	if (change(VCN18_CON0, 1, 0))
		pr_err("meteor2-gnss: supply release failed\n");
	put_device(&pmic->dev);
}
module_init(gnss_power_init);
module_exit(gnss_power_exit);
MODULE_LICENSE("GPL");
