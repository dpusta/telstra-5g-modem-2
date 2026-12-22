// SPDX-License-Identifier: GPL-2.0
/* Meteor2 MT6330 die sensors. No regulator or thermal policy changes. */
#include <linux/delay.h>
#include <linux/slab.h>
#include <linux/iopoll.h>
#include <linux/thermal.h>
#include <linux/spmi.h>
#include "m2-mt6330-cal.h"

struct m2_die {
	struct spmi_device *spmi;
	struct mutex lock;
	struct m2_sensor {
		struct m2_die *die;
		int index;
	} sensors[4];
	u16 trim[6];
};

static int m2_get(struct spmi_device *s, u16 reg)
{
	u8 data;
	int ret = spmi_ext_register_readl(s, reg, &data, 1);

	return ret ? ret : data;
}

static int m2_put(struct spmi_device *s, u16 reg, u8 val)
{
	return spmi_ext_register_writel(s, reg, &val, 1);
}

static int m2_word(struct spmi_device *s, u16 reg)
{
	u8 data[2];
	int ret = spmi_ext_register_readl(s, reg, data, 2);

	return ret ? ret : data[0] | (data[1] << 8);
}

/* Read only the factory temperature cell at 0x6c, using the OTP read
 * sequencer. Save clock and selector state before taking ownership. */
static int m2_read_trim(struct m2_die *d)
{
	struct spmi_device *s = d->spmi;
	int hw, pd, clk, sw, addr, trig, busy, i, ret, restore = 0;

	hw = m2_get(s, 0x121);
	pd = m2_get(s, 0x10f);
	if (hw < 0 || pd < 0)
		return -EIO;
	ret = m2_put(s, 0x123, BIT(2));
	if (ret)
		return ret;
	ret = m2_put(s, 0x111, BIT(4));
	if (ret)
		goto out_hw;
	clk = m2_get(s, 0x38a);
	if (clk < 0) {
		ret = clk;
		goto out_pd;
	}
	ret = m2_put(s, 0x38a, clk | 3);
	if (ret)
		goto out_clk;
	sw = m2_get(s, 0x398);
	addr = m2_get(s, 0x38b);
	trig = m2_get(s, 0x395);
	busy = m2_get(s, 0x39b);
	if (sw < 0 || addr < 0 || trig < 0 || busy < 0) {
		ret = -EIO;
		goto out_clk;
	}
	/* LK may leave software reads enabled. Only RD_BUSY signals a transfer. */
	if (busy & 1) {
		ret = -EBUSY;
		goto out_clk;
	}
	ret = m2_put(s, 0x398, sw | 1);
	if (ret)
		goto out_sw;
	for (i = 0; i < ARRAY_SIZE(d->trim); i++) {
		ret = m2_put(s, 0x38b, 0x6c + i * 2);
		if (ret)
			break;
		trig ^= 1;
		ret = m2_put(s, 0x395, trig);
		if (ret)
			break;
		ret = read_poll_timeout(m2_get, busy, busy < 0 || !(busy & 1),
					50, 30000, true, s, 0x39b);
		if (ret || busy < 0) {
			ret = ret ?: busy;
			break;
		}
		usleep_range(80, 120);
		ret = m2_word(s, 0x399);
		if (ret < 0)
			break;
		d->trim[i] = ret;
		ret = 0;
	}
	restore |= m2_put(s, 0x38b, addr);
out_sw:
	restore |= m2_put(s, 0x398, sw);
out_clk:
	restore |= m2_put(s, 0x38a, clk);
out_pd:
	if (pd & BIT(4))
		restore |= m2_put(s, 0x110, BIT(4));
out_hw:
	if (hw & BIT(2))
		restore |= m2_put(s, 0x122, BIT(2));
	return restore ? -EIO : ret;
}

static int m2_die_temp(struct thermal_zone_device *tz, int *temp)
{
	struct m2_sensor *sensor = thermal_zone_device_priv(tz);
	struct m2_die *d = sensor->die;
	int i = sensor->index, raw, ret;
	u16 reg = i ? 0x10c4 + 2 * (i - 1) : 0x1090;

	mutex_lock(&d->lock);
	ret = m2_put(d->spmi, i ? 0x110b : 0x1108, BIT(i ? i - 1 : 4));
	if (!ret) {
		usleep_range(80, 120);
		ret = read_poll_timeout(m2_word, raw, raw < 0 || (raw & BIT(15)),
					100, 32000, false, d->spmi, reg);
		if (!ret)
			ret = raw < 0 ? raw : m2_convert(d->trim, i, raw & 4095, temp);
	}
	mutex_unlock(&d->lock);
	return ret;
}

static const struct thermal_zone_device_ops m2_die_ops = {
	.get_temp = m2_die_temp,
};

static void m2_die_unregister(void *zone)
{
	thermal_zone_device_unregister(zone);
}


int m2_die_register(struct spmi_device *s)
{
	static const char * const names[] = { "pmic_temp", "pmic_vcore", "pmic_vproc", "pmic_vgpu" };
	struct m2_die *d;
	int i, ret;

	d = devm_kzalloc(&s->dev, sizeof(*d), GFP_KERNEL);
	if (!d)
		return -ENOMEM;
	d->spmi = s;
	mutex_init(&d->lock);
	ret = m2_read_trim(d);
	if (ret)
		return ret;
	for (i = 0; i < ARRAY_SIZE(names); i++) {
		struct thermal_zone_device *tz;

		d->sensors[i].index = i;
		d->sensors[i].die = d;
		tz = thermal_zone_device_register_with_trips(names[i], NULL, 0,
				&d->sensors[i], &m2_die_ops, NULL, 0, 0);
		if (IS_ERR(tz))
			return PTR_ERR(tz);
		ret = devm_add_action_or_reset(&s->dev, m2_die_unregister, tz);
		if (ret)
			return ret;
		ret = thermal_zone_device_enable(tz);
		if (ret)
			return ret;
	}
	return 0;
}
