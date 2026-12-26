// SPDX-License-Identifier: GPL-2.0
/*
 * Copyright (c) 2020 MediaTek Inc.
 * Author: Mac Lu <mac.lu@mediatek.com>
 *
 * Meteor2: the efuse block reads as zeros from
 * the normal world; LK passes its contents in /chosen/atag,devinfo, and the calibration cells (LVTS 0x1e0, PCIe PHY
 * segment 0x78) are served from that copy, as on stock.
 */

#define pr_fmt(fmt) KBUILD_MODNAME ": " fmt

#include <linux/device.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/mod_devicetable.h>
#include <linux/nvmem-provider.h>
#include <linux/of.h>
#include <linux/of_device.h>
#include <linux/platform_device.h>
#include <linux/slab.h>
#include <linux/unaligned.h>

struct mtk_devinfo_priv {
	const u8 *data;
	size_t size;
};

/* LK stores a little-endian word count followed by the raw NVMEM bytes. */
static int devinfo_parse_dt(struct mtk_devinfo_priv *priv, struct device *dev)
{
	const u8 *tag;
	u32 words;
	int len;

	if (!of_chosen)
		return -ENXIO;

	tag = of_get_property(of_chosen, "atag,devinfo", &len);
	if (!tag)
		return -ENXIO;
	if (len < (int)sizeof(u32))
		return -EINVAL;

	words = get_unaligned_le32(tag);
	if (!words || words > (len - sizeof(u32)) / sizeof(u32))
		return -EINVAL;

	priv->size = words * sizeof(u32);
	priv->data = devm_kmemdup(dev, tag + sizeof(u32), priv->size, GFP_KERNEL);
	if (!priv->data)
		return -ENOMEM;

	return 0;
}

static int mtk_reg_read(void *context, unsigned int reg, void *val, size_t bytes)
{
	const struct mtk_devinfo_priv *priv = context;

	if (reg > priv->size || bytes > priv->size - reg)
		return -EINVAL;

	memcpy(val, priv->data + reg, bytes);
	return 0;
}

static int mtk_devinfo_probe(struct platform_device *pdev)
{
	struct device *dev = &pdev->dev;
	struct nvmem_device *nvmem;
	struct nvmem_config econfig = {};
	struct mtk_devinfo_priv *priv;
	int ret;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	ret = devinfo_parse_dt(priv, dev);
	if (ret)
		return dev_err_probe(dev, ret, "cannot read LK devinfo\n");

	econfig.size = priv->size;
	econfig.stride = 4;
	econfig.word_size = 4;
	econfig.name = "mtk-devinfo";
	econfig.read_only = true;
	econfig.add_legacy_fixed_of_cells = true;	/* 6.7+: the DT cells (data1@1e0, segment@78) */
	econfig.reg_read = mtk_reg_read;
	econfig.priv = priv;
	econfig.dev = dev;
	nvmem = devm_nvmem_register(dev, &econfig);

	return PTR_ERR_OR_ZERO(nvmem);
}

static const struct of_device_id mtk_devinfo_of_match[] = {
	{ .compatible = "mediatek,devinfo",},
	{/* sentinel */},
};
MODULE_DEVICE_TABLE(of, mtk_devinfo_of_match);

static struct platform_driver mtk_devinfo_driver = {
	.probe = mtk_devinfo_probe,
	.driver = {
		.name = "mediatek,devinfo",
		.of_match_table = mtk_devinfo_of_match,
	},
};

static int __init mtk_devinfo_init(void)
{
	int ret;

	ret = platform_driver_register(&mtk_devinfo_driver);
	if (ret) {
		pr_err("Failed to register devinfo driver\n");
		return ret;
	}

	return 0;
}

static void __exit mtk_devinfo_exit(void)
{
	return platform_driver_unregister(&mtk_devinfo_driver);
}

#ifdef MODULE
module_init(mtk_devinfo_init);
#else
subsys_initcall(mtk_devinfo_init);
#endif
module_exit(mtk_devinfo_exit);

MODULE_AUTHOR("Mac Lu <mac.lu@mediatek.com>");
MODULE_DESCRIPTION("Mediatek device information driver");
MODULE_LICENSE("GPL v2");
