// SPDX-License-Identifier: GPL-2.0
/*
 * Copyright (C) 2019 MediaTek Inc.
 *
 * meteor2 (Linux 6.12): the vendor driver, but for the SMC ID (not in mainline's mtk_sip_svc.h) and the check that a
 * call returned something new: an error or a repeated value must not be credited as random. The secure
 * firmware's random numbers, 16 bytes per call, credited (quality 900) as on stock: without a credited source the
 * kernel's generator is ready only after ~28 s, and an early blocking request froze this board (OpenWrt bring-up,
 * 2026-12-04: dropbearkey/ubusd at ~5-10 s).
 */

#include <linux/err.h>
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/hw_random.h>
#include <linux/of.h>
#include <linux/string.h>
#include <linux/arm-smccc.h>
#include <linux/soc/mediatek/mtk_sip_svc.h>

#define PFX			KBUILD_MODNAME ": "
#define MT67XX_RNG_MAGIC	0x74726e67
#ifndef MTK_SIP_KERNEL_GET_RND
#define MTK_SIP_KERNEL_GET_RND	MTK_SIP_SMC_CMD(0x26A)
#endif
#define SMC_RET_NUM		4

struct mt67xx_rng_priv {
	struct hwrng rng;
	u32 last[SMC_RET_NUM];
};


static void __rng_sec_read(uint32_t *val)
{
	struct arm_smccc_res res;

	arm_smccc_smc(MTK_SIP_KERNEL_GET_RND,
		      MT67XX_RNG_MAGIC, 0, 0, 0, 0, 0, 0, &res);

	val[0] = res.a0;
	val[1] = res.a1;
	val[2] = res.a2;
	val[3] = res.a3;
}

/*
 * A failed call returns a small negative number, a stuck source repeats itself. A random value can look like that too
 * (about one in a million), so the caller tries again before it gives up.
 */
static bool mt67xx_rng_ok(struct mt67xx_rng_priv *priv, const uint32_t *val)
{
	if ((s32)val[0] < 0 && (s32)val[0] >= -MAX_ERRNO)
		return false;
	if (val[0] == val[1] && val[1] == val[2] && val[2] == val[3])
		return false;
	return memcmp(val, priv->last, sizeof(priv->last)) != 0;
}

static int mt67xx_rng_read(struct hwrng *rng, void *buf, size_t max, bool wait)
{
	struct mt67xx_rng_priv *priv = container_of(rng, struct mt67xx_rng_priv, rng);
	int tries, retval = 0;
	uint32_t val[SMC_RET_NUM] = {0};
	size_t get_rnd_size = sizeof(u32) * SMC_RET_NUM;

	if (!buf) {
		pr_err("%s, buf is NULL\n", __func__);
		return -EFAULT;
	}

	while (max >= get_rnd_size) {
		for (tries = 0; tries < 3; tries++) {
			__rng_sec_read(val);
			if (mt67xx_rng_ok(priv, val))
				break;
		}
		if (tries == 3)
			return retval ? retval : -EIO;
		memcpy(priv->last, val, get_rnd_size);
		memcpy(buf, val, get_rnd_size);
		buf += get_rnd_size;

		retval += get_rnd_size;
		max -= get_rnd_size;
	}

	return retval;
}

static int mt67xx_rng_probe(struct platform_device *pdev)
{
	int ret;
	struct mt67xx_rng_priv *priv;

	pr_info(PFX "driver registered\n");
	priv = devm_kzalloc(&pdev->dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	priv->rng.name = KBUILD_MODNAME;
	priv->rng.read = mt67xx_rng_read;
	priv->rng.priv = (unsigned long)&pdev->dev;
	priv->rng.quality = 900;

	ret = devm_hwrng_register(&pdev->dev, &priv->rng);
	if (ret) {
		dev_err(&pdev->dev, "failed to register rng device: %d\n", ret);
		return ret;
	}

	return 0;
}

static const struct of_device_id mt67xx_rng_match[] = {
	{ .compatible = "mediatek,mt67xx-rng", },
	{}
};
MODULE_DEVICE_TABLE(of, mt67xx_rng_match);

static struct platform_driver mt67xx_rng_driver = {
	.probe = mt67xx_rng_probe,
	.driver = {
		.name = KBUILD_MODNAME,
		.owner = THIS_MODULE,
		.of_match_table = mt67xx_rng_match,
	},
};

module_platform_driver(mt67xx_rng_driver);

MODULE_DESCRIPTION("Mediatek MT67XX Random Number Generator Driver");
MODULE_AUTHOR("Neal Liu <neal.liu@mediatek.com>");
MODULE_LICENSE("GPL");
