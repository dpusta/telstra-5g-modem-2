// SPDX-License-Identifier: GPL-2.0
/* Meteor2 has a single A55 cluster. MCUPM owns both the PLL and voltage. */
#include <linux/bitfield.h>
#include <linux/cpufreq.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/mfd/syscon.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/regmap.h>

#define DVFS_OPPS	0x10
#define DVFS_TARGET	0x37c
#define ARMPLL_PCW	0x20c
#define MBOX_SEND	0x00
#define MBOX_SET	0x04
#define MBOX_RECV	0x10
#define MBOX_CLEAR	0x18
#define CPU_DVFS_BIT	BIT(1)

/* Only enable the verified MT6890 firmware ABI. These are MHz, not voltages. */
static const unsigned int mhz[] = {
	500, 600, 684, 768, 820, 937, 1060, 1134,
	1275, 1387, 1500, 1666, 1750, 1833, 1916, 2000
};

struct m2_dvfs {
	void __iomem *sram;
	void __iomem *msg;
	void __iomem *irq;
	struct regmap *pll;
	struct cpufreq_frequency_table table[ARRAY_SIZE(mhz) + 1];
};

/* Round the fractional 26 MHz PLL rate to the nearest MHz. */
static unsigned int pll_khz(u32 con2)
{
	u32 pcw = FIELD_GET(GENMASK(21, 0), con2);
	u32 shift = 14 + FIELD_GET(GENMASK(26, 24), con2);

	return ((pcw * 26 + BIT(shift - 1)) >> shift) * 1000;
}

static unsigned int m2_get(unsigned int cpu)
{
	struct m2_dvfs *d = cpufreq_get_driver_data();
	u32 val;

	if (regmap_read(d->pll, ARMPLL_PCW, &val))
		return 0;
	return pll_khz(val);
}

static int m2_target(struct cpufreq_policy *policy, unsigned int idx)
{
	struct m2_dvfs *d = policy->driver_data;
	u32 old, val;
	int ret;

	if (idx >= ARRAY_SIZE(mhz))
		return -EINVAL;
	old = readl(d->sram + DVFS_TARGET);
	writel(idx, d->sram + DVFS_TARGET);
	ret = regmap_read_poll_timeout(d->pll, ARMPLL_PCW, val,
			pll_khz(val) == d->table[idx].frequency, 20, 10000);
	if (ret && old < ARRAY_SIZE(mhz))
		writel(old, d->sram + DVFS_TARGET);
	return ret;
}

static int m2_policy(struct cpufreq_policy *policy)
{
	struct m2_dvfs *d = cpufreq_get_driver_data();

	policy->driver_data = d;
	cpufreq_generic_init(policy, d->table, 1000000);
	policy->transition_delay_us = 1000;
	return 0;
}

static struct cpufreq_driver m2_driver = {
	.name = "mt6890-mcupm",
	.flags = CPUFREQ_IS_COOLING_DEV,
	.verify = cpufreq_generic_frequency_table_verify,
	.init = m2_policy,
	.get = m2_get,
	.target_index = m2_target,
	.attr = cpufreq_generic_attr,
};

/* Channel 1 has a dedicated 160-byte mailbox. Never acknowledge other pins. */
static int m2_start(struct m2_dvfs *d)
{
	u32 pending, reply;
	int i, ret;

	if ((readl(d->irq + MBOX_SEND) | readl(d->irq + MBOX_RECV)) & CPU_DVFS_BIT)
		return -EBUSY;
	/* IPI_DVFS_INIT followed by three zero arguments. */
	for (i = 0; i < 4; i++)
		writel(0, d->msg + i * 4);
	writel(CPU_DVFS_BIT, d->irq + MBOX_SET);
	ret = readl_poll_timeout(d->irq + MBOX_RECV, pending,
				 pending & CPU_DVFS_BIT, 50, 2000000);
	if (ret)
		return ret;
	reply = readl(d->msg + 80);
	writel(CPU_DVFS_BIT, d->irq + MBOX_CLEAR);
	return reply ? -EIO : 0;
}

static int m2_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct m2_dvfs *d;
	u32 i, val, boot;
	int ret;

	if (num_possible_cpus() != 4 || m2_driver.driver_data)
		return -ENODEV;
	d = devm_kzalloc(dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->pll = syscon_regmap_lookup_by_phandle(dev->of_node, "mediatek,apmixedsys");
	if (IS_ERR(d->pll))
		return PTR_ERR(d->pll);
	d->sram = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(d->sram))
		return PTR_ERR(d->sram);
	d->msg = devm_platform_ioremap_resource(pdev, 1);
	if (IS_ERR(d->msg))
		return PTR_ERR(d->msg);
	d->irq = devm_platform_ioremap_resource(pdev, 2);
	if (IS_ERR(d->irq))
		return PTR_ERR(d->irq);

	if (regmap_read(d->pll, ARMPLL_PCW, &val))
		return -EIO;
	boot = ARRAY_SIZE(mhz);
	for (i = 0; i < ARRAY_SIZE(mhz); i++) {
		u32 pos = ARRAY_SIZE(mhz) - 1 - i;
		u32 opp = readl(d->sram + DVFS_OPPS + 4 * pos);

		if ((opp & 0xffff) != mhz[i])
			return dev_err_probe(dev, -EINVAL, "unknown MCUPM OPP table\n");
		d->table[i].frequency = mhz[i] * 1000;
		if (pll_khz(val) == d->table[i].frequency)
			boot = i;
	}
	/* LK boots at 1 GHz. Use the next lower OPP until the governor starts. */
	if (pll_khz(val) == 1000000)
		boot = 5; /* 937 MHz */
	if (boot == ARRAY_SIZE(mhz) || readl(d->sram + 0x50) != 0xdeadba5e)
		return -ENODEV;
	d->table[i].frequency = CPUFREQ_TABLE_END;

	ret = m2_start(d);
	if (ret)
		return dev_err_probe(dev, ret, "MCUPM DVFS init failed\n");
	writel(boot, d->sram + DVFS_TARGET);
	ret = regmap_read_poll_timeout(d->pll, ARMPLL_PCW, val,
			pll_khz(val) == d->table[boot].frequency, 50, 20000);
	if (ret)
		return dev_err_probe(dev, ret, "cannot confirm initial rate\n");
	m2_driver.driver_data = d;
	ret = cpufreq_register_driver(&m2_driver);
	if (ret) {
		m2_driver.driver_data = NULL;
		writel(boot, d->sram + DVFS_TARGET);
		return dev_err_probe(dev, ret, "CPUFreq registration failed\n");
	}
	dev_info(dev, "MCUPM CPUFreq active, 500-2000 MHz\n");
	return 0;
}

static const struct of_device_id m2_match[] = {
	{ .compatible = "mediatek,mt6890-mcupm-cpufreq" },
	{}
};

static struct platform_driver m2_platform = {
	.probe = m2_probe,
	.driver = {
		.name = "mt6890-mcupm-cpufreq",
		.of_match_table = m2_match,
		.suppress_bind_attrs = true,
	},
};
builtin_platform_driver(m2_platform);
