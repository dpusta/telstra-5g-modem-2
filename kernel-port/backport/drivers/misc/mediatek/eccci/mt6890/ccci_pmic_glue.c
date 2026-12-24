// SPDX-License-Identifier: GPL-2.0
/* Meteor2: MT6330 uses SRCLKEN for enable and the boot-time buck
 * selectors for subsequent MD1 starts. Never assume a fixed voltage.
 */
#include <linux/mutex.h>
#include <linux/workqueue.h>
#include <linux/of.h>
#include <linux/spmi.h>
#include "mtk_pmic_api_buck.h"

int meteor2_prepare_md_rails(void);

static DEFINE_MUTEX(md_rail_lock);
static const u16 md_sel[] = { 0x1ad, 0x1af, 0x1b0 }; /* VMD11, VSRAM_MD, VRFDIG */
static u8 initial[ARRAY_SIZE(md_sel)];
static bool captured, stopped, sampled;

static int md_selectors(struct spmi_device *s, bool verify)
{
	u8 before[ARRAY_SIZE(md_sel)];
	int i, ret;

	for (i = 0; i < ARRAY_SIZE(md_sel); i++) {
		ret = spmi_ext_register_readl(s, md_sel[i], &before[i], 1);
		if (ret)
			return ret;
		if (!before[i] || before[i] > 0x7f)
			return -ERANGE;
	}
	if (!captured) {
		if (verify || sampled)
			return -ENODATA;
		memcpy(initial, before, sizeof(initial));
		captured = true;
		dev_info(&s->dev, "MD1 boot selectors %02x/%02x/%02x\n",
			 initial[0], initial[1], initial[2]);
		return 0;
	}
	/* SRCLKEN transitions can still be in progress at power-on.
	 * Check the settled values without racing firmware voltage changes. */
	if (memcmp(initial, before, sizeof(initial))) {
		dev_info(&s->dev, "MD1 %s selectors %02x/%02x/%02x (boot %02x/%02x/%02x)\n",
			 verify ? "active" : "pre-start",
			 before[0], before[1], before[2], initial[0], initial[1], initial[2]);
		if (!verify) {
			/* Follow MT6330 buck manager order. MD1 is gated and
			 * isolated here. Only replay this boot's own selectors. */
			for (i = 0; i < ARRAY_SIZE(md_sel); i++) {
				u8 val;

				if (before[i] == initial[i])
					continue;
				ret = spmi_ext_register_writel(s, md_sel[i], &initial[i], 1);
				if (ret)
					return ret;
				ret = spmi_ext_register_readl(s, md_sel[i], &val, 1);
				if (ret || val != initial[i])
					return ret ?: -EIO;
			}
			dev_info(&s->dev, "MD1 boot selectors restored and verified\n");
		}
		return 0;
	}
	if (verify)
		dev_info(&s->dev, "MD1 selectors verified after restart\n");
	return 0;
}

static int sample_md_rails(bool verify)
{
	struct device_node *np;
	struct spmi_device *s;
	int ret;

	np = of_find_compatible_node(NULL, NULL, "mediatek,mt6330-spmi_p");
	if (!np)
		return -ENODEV;
	s = spmi_find_device_by_of_node(np);
	of_node_put(np);
	if (!s)
		return -ENODEV;
	mutex_lock(&md_rail_lock);
	ret = md_selectors(s, verify);
	mutex_unlock(&md_rail_lock);
	if (ret)
		dev_warn(&s->dev, "MD1 selector check failed: %d\n", ret);
	put_device(&s->dev);
	return ret;
}

static void check_md_rails(struct work_struct *work)
{
	sample_md_rails(true);
}

static DECLARE_DELAYED_WORK(rail_check, check_md_rails);

int meteor2_prepare_md_rails(void)
{
	int ret;

	if (!stopped)
		return -EBUSY;
	/* LK already powered MD1. Even the first CCCI start follows a stop.
	 * Sample before MD firmware can change the buck selectors. */
	ret = sample_md_rails(false);
	if (!sampled && ret)
		pr_warn("MD1: PMIF-P baseline unavailable (%d), rail restore disabled for this boot\n", ret);
	sampled = true;
	/* On a board without a valid cold sample, keep the old read-only
	 * behavior. Never start the modem after a failed restore. */
	if (ret && captured)
		return ret;
	if (captured)
		mod_delayed_work(system_wq, &rail_check, 20 * HZ);
	stopped = false;
	return 0;
}

void vmd1_pmic_setting_off(void)
{
	/* Hardware gates the rails. Do not force them low from software. */
	cancel_delayed_work_sync(&rail_check);
	stopped = true;
}
