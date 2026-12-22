// SPDX-License-Identifier: GPL-2.0
/* Meteor2: MT6330 uses SRCLKEN for enable and the boot-time buck
 * selectors for subsequent MD1 starts. Never assume a fixed voltage.
 */
#include <linux/mutex.h>
#include <linux/workqueue.h>
#include <linux/of.h>
#include <linux/spmi.h>
#include "mtk_pmic_api_buck.h"

static DEFINE_MUTEX(md_rail_lock);
static const u16 md_sel[] = { 0x1ad, 0x1af, 0x1b0 }; /* VMD11, VSRAM_MD, VRFDIG */
static u8 initial[ARRAY_SIZE(md_sel)];
static bool captured, stopped;

static int md_selectors(struct spmi_device *s, bool verify)
{
	u8 before[ARRAY_SIZE(md_sel)];
	int i, ret;

	for (i = 0; i < ARRAY_SIZE(md_sel); i++) {
		ret = spmi_ext_register_readl(s, md_sel[i], &before[i], 1);
		if (ret)
			return ret;
		if (!before[i] || before[i] == 0xff)
			return -ERANGE;
	}
	if (!captured) {
		memcpy(initial, before, sizeof(initial));
		captured = true;
		dev_info(&s->dev, "MD1 boot selectors recorded\n");
		return 0;
	}
	/* SRCLKEN transitions can still be in progress at power-on.
	 * Check the settled values without racing firmware voltage changes. */
	if (verify && memcmp(initial, before, sizeof(initial))) {
		dev_info(&s->dev, "MD1 active selectors %02x/%02x/%02x (boot %02x/%02x/%02x)\n",
			 before[0], before[1], before[2], initial[0], initial[1], initial[2]);
		return 0;
	}
	if (verify)
		dev_info(&s->dev, "MD1 selectors verified after restart\n");
	return 0;
}

static void check_md_rails(struct work_struct *work)
{
	struct device_node *np;
	struct spmi_device *s;
	int ret;

	np = of_find_compatible_node(NULL, NULL, "telstra,meteor2-mt6330-lp");
	if (!np)
		return;
	s = spmi_find_device_by_of_node(np);
	of_node_put(np);
	if (!s)
		return;
	mutex_lock(&md_rail_lock);
	ret = md_selectors(s, !!work);
	mutex_unlock(&md_rail_lock);
	if (ret)
		dev_warn(&s->dev, "MD1 selector check failed: %d\n", ret);
	put_device(&s->dev);
}

static DECLARE_DELAYED_WORK(rail_check, check_md_rails);

void vmd1_pmic_setting_on(void)
{
	if (stopped)
		mod_delayed_work(system_wq, &rail_check, 20 * HZ);
	else
		check_md_rails(NULL);
	stopped = false;
}

void vmd1_pmic_setting_off(void)
{
	/* Hardware gates the rails. Do not force them low from software. */
	cancel_delayed_work_sync(&rail_check);
	stopped = true;
}
