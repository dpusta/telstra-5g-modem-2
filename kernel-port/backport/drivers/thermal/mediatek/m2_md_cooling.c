// SPDX-License-Identifier: GPL-2.0
/*
 * Copyright (c) 2020 MediaTek Inc.
 * Author: Shun-Yao Yang <brian-sy.yang@mediatek.com>
 *
 * meteor2 (Linux 6.12): the vendor 4.19 modem cooling core (md_cooling.c) and its MUTT cooler (md_cooling_mutt.c) in
 * one file. The modem's thermal management (TMC) takes "cooler levels" over CCCI (ID_THROTTLING_CFG): per power
 * amplifier a TX duty-cycle limit (MUTT levels), and at the top level data off ("no IMS"). The stock tree binds the
 * PA NTC zones to them (nrpa -> PA2, ltepa -> PA1: 82 C step-wise MUTT, 90 C data off).
 * Changes from the vendor code: one file; no ftrace events; no uevent on data on/off (it walked thermal-core internals
 * that changed in 6.12; logged instead); the child-node loop no longer drops a reference it does not own; strscpy.
 * The other vendor MD coolers (TX power, SCG off) are not used by this board's tree and are not ported.
 */
#include <linux/err.h>
#include <linux/kernel.h>
#include <linux/list.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_device.h>
#include <linux/platform_device.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/thermal.h>

/* from the CCCI backport (mt-plat/mtk_ccci_common.h): kept minimal so this file does not pull in the vendor headers */
int exec_ccci_kern_func_by_md_id(int md_id, unsigned int id, char *buf, unsigned int len);
#define M2_MD_SYS1		0
#define M2_MD_STATE_INVALID	0
#define M2_MD_STATE_EXCEPTION	3
/* enum KERN_FUNC_ID: ID_GET_MD_WAKEUP_SRC, ID_PAUSE_LTE, ID_GET_MD_STATE (2), ID_THROTTLING_CFG (3), ... */
#define M2_ID_GET_MD_STATE	2
#define M2_ID_THROTTLING_CFG	3

/* ---- md_cooling.h (the parts the MUTT cooler uses) ---- */
#define MAX_MD_COOLER_NAME_LEN	(20)
#define MD_COOLING_UNLIMITED_LV	(0)

enum md_status {
	MD_LV_THROTTLE_DISABLED,
	MD_LV_THROTTLE_ENABLED,
	MD_IMS_ONLY,
	MD_NO_IMS,
	MD_OFF,
};
#define is_md_inactive(status)	(status == MD_OFF || status == MD_NO_IMS)
#define is_md_off(status)	(status == MD_OFF)

enum md_cooling_type {
	MD_COOLING_TYPE_MUTT,
	MD_COOLING_TYPE_NO_IMS,
};

enum tmc_ctrl_cmd {
	TMC_CTRL_CMD_THROTTLING = 0,
	TMC_CTRL_CMD_CA_CTRL,
	TMC_CTRL_CMD_PA_CTRL,
	TMC_CTRL_CMD_COOLER_LV,
};
enum tmc_cooler_lv_ctrl {
	TMC_COOLER_LV_ENABLE = 0,
	TMC_COOLER_LV_DISABLE
};
#define TMC_COOLER_LV_ENABLE_MSG	(TMC_CTRL_CMD_COOLER_LV | TMC_COOLER_LV_ENABLE << 8)
#define TMC_COOLER_LV_DISABLE_MSG	(TMC_CTRL_CMD_COOLER_LV | TMC_COOLER_LV_DISABLE << 8)
#define mutt_lv_to_tmc_msg(id, lv)	((TMC_COOLER_LV_ENABLE_MSG | (lv) << 16) | ((id) << 24))

struct md_cooling_device {
	char name[MAX_MD_COOLER_NAME_LEN];
	enum md_cooling_type type;
	unsigned int pa_id;
	unsigned long target_level;
	unsigned long max_level;
	struct thermal_cooling_device *cdev;
	struct list_head node;
	void *dev_data;
};

/* ---- md_cooling.c ---- */
#define is_no_ims_node(np)	(strstr((np)->name, "no-ims") != NULL)

struct mutt_platform_data {
	unsigned long (*state_to_cooler_lv)(unsigned long state);
	unsigned long max_lv;
};

struct mutt_driver_data {
	unsigned long current_level;
	struct mutex lock;
	struct list_head devices;
	struct platform_device *pdev;
	const struct mutt_platform_data *pdata;
};

static DEFINE_MUTEX(md_cooling_lock);
static enum md_status md_current_status;

static enum md_status get_md_status(void)
{
	enum md_status cur_status = MD_OFF;
	int md_state;

	mutex_lock(&md_cooling_lock);
	md_state = exec_ccci_kern_func_by_md_id(M2_MD_SYS1, M2_ID_GET_MD_STATE, NULL, 0);
	if (md_state == M2_MD_STATE_INVALID || md_state == M2_MD_STATE_EXCEPTION) {
		pr_warn("md_cooling: invalid MD state(%d)!\n", md_state);
		cur_status = MD_OFF;
	} else {
		cur_status = md_current_status;
	}
	mutex_unlock(&md_cooling_lock);

	return cur_status;
}

static void set_md_status(enum md_status status)
{
	mutex_lock(&md_cooling_lock);
	md_current_status = status;
	mutex_unlock(&md_cooling_lock);
}

static int send_throttle_msg(unsigned int msg)
{
	int ret;

	mutex_lock(&md_cooling_lock);
	ret = exec_ccci_kern_func_by_md_id(M2_MD_SYS1, M2_ID_THROTTLING_CFG, (char *)&msg, 4);
	mutex_unlock(&md_cooling_lock);

	if (ret)
		pr_err("md_cooling: send tmc msg 0x%x failed, ret:%d\n", msg, ret);
	else
		pr_info("md_cooling: sent tmc msg 0x%x\n", msg);

	return ret;
}

static int _md_cooling_register(struct device_node *np, enum md_cooling_type type, unsigned long max_level,
				const struct thermal_cooling_device_ops *cooling_ops, struct mutt_driver_data *data)
{
	struct md_cooling_device *md_cdev;
	struct thermal_cooling_device *cdev;
	unsigned int id;

	if (of_property_read_u32(np, "id", &id)) {
		pr_err("%s: Missing id property in DT\n", __func__);
		return -EINVAL;
	}

	md_cdev = kzalloc(sizeof(*md_cdev), GFP_KERNEL);
	if (!md_cdev)
		return -ENOMEM;

	strscpy(md_cdev->name, np->name, sizeof(md_cdev->name));
	md_cdev->type = type;
	md_cdev->pa_id = id;
	md_cdev->target_level = MD_COOLING_UNLIMITED_LV;
	md_cdev->max_level = max_level;
	md_cdev->dev_data = data;

	cdev = thermal_of_cooling_device_register(np, md_cdev->name, md_cdev, cooling_ops);
	if (IS_ERR(cdev)) {
		kfree(md_cdev);
		return PTR_ERR(cdev);
	}
	md_cdev->cdev = cdev;

	mutex_lock(&data->lock);
	list_add(&md_cdev->node, &data->devices);
	mutex_unlock(&data->lock);

	pr_info("md_cooling: register %s done, id=%d\n", md_cdev->name, md_cdev->pa_id);

	return 0;
}

static int md_cooling_register(struct device_node *np, enum md_cooling_type type, unsigned long max_level,
			       const struct thermal_cooling_device_ops *cooling_ops, struct mutt_driver_data *data)
{
	struct device_node *child;
	int ret = -EINVAL;

	if (!np || !of_get_child_count(np))
		return -EINVAL;

	for_each_child_of_node(np, child) {
		/* ignore type mis-matched child node */
		if ((type == MD_COOLING_TYPE_MUTT && is_no_ims_node(child)) ||
		    (type == MD_COOLING_TYPE_NO_IMS && !is_no_ims_node(child)))
			continue;
		ret = _md_cooling_register(child, type, max_level, cooling_ops, data);
		if (ret) {
			of_node_put(child);
			return ret;
		}
	}

	return ret;
}

static void md_cooling_unregister(struct mutt_driver_data *data)
{
	struct md_cooling_device *md_cdev, *next;
	LIST_HEAD(retired);

	mutex_lock(&data->lock);
	list_splice_init(&data->devices, &retired);
	mutex_unlock(&data->lock);

	/* Unregister may wait for a callback taking data->lock. */
	list_for_each_entry_safe(md_cdev, next, &retired, node) {
		thermal_cooling_device_unregister(md_cdev->cdev);
		list_del(&md_cdev->node);
		kfree(md_cdev);
	}
}

/* Caller holds data->lock. A PA has independent MUTT and no-IMS votes.
 * Only replace the vote currently being updated, even on a single PA.
 */
static unsigned long find_max_mutt_level(struct md_cooling_device *request,
					 unsigned long level, unsigned int *pa)
{
	struct mutt_driver_data *data = request->dev_data;
	struct md_cooling_device *peer;

	*pa = request->pa_id;
	list_for_each_entry(peer, &data->devices, node) {
		unsigned long vote = peer->target_level;

		if (peer == request || !vote)
			continue;
		if (peer->type == MD_COOLING_TYPE_NO_IMS)
			vote = data->pdata->max_lv;
		if (vote > level) {
			level = vote;
			*pa = peer->pa_id;
		}
	}
	return level;
}

static enum md_status state_to_md_status(unsigned long state, unsigned long max_lv)
{
	if (state == max_lv)
		return MD_NO_IMS;
	if (state == max_lv - 1)
		return MD_IMS_ONLY;
	if (state == MD_COOLING_UNLIMITED_LV)
		return MD_LV_THROTTLE_DISABLED;
	return MD_LV_THROTTLE_ENABLED;
}

static int md_cooling_mutt_get_max_state(struct thermal_cooling_device *cdev, unsigned long *state)
{
	struct md_cooling_device *md_cdev = cdev->devdata;

	*state = md_cdev->max_level;
	return 0;
}

static int md_cooling_mutt_get_cur_state(struct thermal_cooling_device *cdev, unsigned long *state)
{
	struct md_cooling_device *md_cdev = cdev->devdata;

	*state = READ_ONCE(md_cdev->target_level);
	return 0;
}

static int md_cooling_mutt_set_cur_state(struct thermal_cooling_device *cdev, unsigned long state)
{
	struct md_cooling_device *md_cdev = cdev->devdata;
	struct mutt_driver_data *drv_data;
	struct device *dev;
	enum md_status status, new_status;
	unsigned int msg, pa;
	unsigned long target_lv, final_lv;
	int ret;

	/* Request state should be less than max_level */
	if (WARN_ON(state > md_cdev->max_level))
		return -EINVAL;

	drv_data = md_cdev->dev_data;
	if (!drv_data)
		return -EINVAL;
	dev = &drv_data->pdev->dev;

	mutex_lock(&drv_data->lock);
	if (md_cdev->target_level == state) {
		mutex_unlock(&drv_data->lock);
		return 0;
	}

	target_lv = (md_cdev->type == MD_COOLING_TYPE_NO_IMS && state) ?
		drv_data->pdata->max_lv : state;

	status = get_md_status();
	if (is_md_off(status)) {
		dev_info(dev, "skip mutt due to MD is off\n");
		WRITE_ONCE(md_cdev->target_level, MD_COOLING_UNLIMITED_LV);
		drv_data->current_level = MD_COOLING_UNLIMITED_LV;
		mutex_unlock(&drv_data->lock);
		return 0;
	}

	final_lv = find_max_mutt_level(md_cdev, target_lv, &pa);
	if (final_lv == drv_data->current_level) {
		WRITE_ONCE(md_cdev->target_level, state);
		mutex_unlock(&drv_data->lock);
		return 0;
	}

	msg = (final_lv == MD_COOLING_UNLIMITED_LV)
		? TMC_COOLER_LV_DISABLE_MSG
		: mutt_lv_to_tmc_msg(pa, drv_data->pdata->state_to_cooler_lv(final_lv));
	ret = send_throttle_msg(msg);
	if (ret) {
		mutex_unlock(&drv_data->lock);
		return ret;
	}

	new_status = state_to_md_status(final_lv, drv_data->pdata->max_lv);
	set_md_status(new_status);
	WRITE_ONCE(md_cdev->target_level, state);
	drv_data->current_level = final_lv;

	if (new_status == MD_IMS_ONLY && !is_md_inactive(status))
		dev_warn(dev, "%s: mobile data is off (too hot)\n", md_cdev->name);
	else if (new_status == MD_LV_THROTTLE_ENABLED && status == MD_IMS_ONLY)
		dev_warn(dev, "%s: mobile data is on again\n", md_cdev->name);

	mutex_unlock(&drv_data->lock);
	dev_info(dev, "%s: set lv = %ld done\n", md_cdev->name, state);

	return 0;
}

/* MT6295: throttle levels start from 1; MT6297: from 0 */
static unsigned long mt6295_thermal_state_to_cooler_lv(unsigned long state)
{
	return state;
}

static unsigned long mt6297_thermal_state_to_cooler_lv(unsigned long state)
{
	return (state > 0) ? (state - 1) : 0;
}

static const struct mutt_platform_data mt6295_mutt_pdata = {
	.state_to_cooler_lv = mt6295_thermal_state_to_cooler_lv,
	.max_lv = 5,
};

static const struct mutt_platform_data mt6297_mutt_pdata = {
	.state_to_cooler_lv = mt6297_thermal_state_to_cooler_lv,
	.max_lv = 9,
};

static const struct of_device_id md_cooling_mutt_of_match[] = {
	{ .compatible = "mediatek,mt6295-md-cooler-mutt", .data = &mt6295_mutt_pdata },
	{ .compatible = "mediatek,mt6297-md-cooler-mutt", .data = &mt6297_mutt_pdata },
	{},
};
MODULE_DEVICE_TABLE(of, md_cooling_mutt_of_match);

static const struct thermal_cooling_device_ops md_cooling_mutt_ops = {
	.get_max_state = md_cooling_mutt_get_max_state,
	.get_cur_state = md_cooling_mutt_get_cur_state,
	.set_cur_state = md_cooling_mutt_set_cur_state,
};

static int md_cooling_mutt_probe(struct platform_device *pdev)
{
	struct device_node *np = pdev->dev.of_node;
	struct device *dev = &pdev->dev;
	struct mutt_driver_data *drv_data;
	int ret;

	if (!np)
		return -ENODEV;

	drv_data = devm_kzalloc(dev, sizeof(*drv_data), GFP_KERNEL);
	if (!drv_data)
		return -ENOMEM;

	mutex_init(&drv_data->lock);
	INIT_LIST_HEAD(&drv_data->devices);
	drv_data->current_level = MD_COOLING_UNLIMITED_LV;
	drv_data->pdev = pdev;
	drv_data->pdata = of_device_get_match_data(dev);
	platform_set_drvdata(pdev, drv_data);

	ret = md_cooling_register(np, MD_COOLING_TYPE_MUTT, drv_data->pdata->max_lv - 1,
				  &md_cooling_mutt_ops, drv_data);
	if (ret) {
		dev_err(dev, "register mutt cdev failed!\n");
		md_cooling_unregister(drv_data);
		return ret;
	}

	ret = md_cooling_register(np, MD_COOLING_TYPE_NO_IMS, 1, &md_cooling_mutt_ops, drv_data);
	if (ret) {
		dev_err(dev, "register mutt_no_ims cdev failed!\n");
		md_cooling_unregister(drv_data);
		return ret;
	}

	return 0;
}

static void md_cooling_mutt_remove(struct platform_device *pdev)
{
	md_cooling_unregister(platform_get_drvdata(pdev));
}

static struct platform_driver md_cooling_mutt_driver = {
	.probe = md_cooling_mutt_probe,
	.remove = md_cooling_mutt_remove,
	.driver = {
		.name = "mtk-md-cooling-mutt",
		.of_match_table = md_cooling_mutt_of_match,
	},
};
module_platform_driver(md_cooling_mutt_driver);

MODULE_DESCRIPTION("Mediatek modem cooling (MUTT), meteor2 port");
MODULE_LICENSE("GPL v2");
