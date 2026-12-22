/* SPDX-License-Identifier: GPL-2.0 */
/* Match MT6330 factory rounding. Values in mV and millidegrees Celsius. */
static inline int m2_convert(const unsigned short *trim, int i, int adc, int *mc)
{
	int slope, vts, deg, factor, mv, result;

	if (i < 0 || i > 3 || adc <= 0 || adc >= 4095)
		return -EINVAL;
	factor = i ? 1863 : 1681;
	if (trim[0] & 0x4000) {
		vts = (trim[i + 1] >> 8) | ((trim[i + 2] & 31) << 8);
		deg = (trim[0] >> 8) & 63;
		if (deg < 38 || deg > 60)
			deg = 53;
		slope = (trim[1] & 1) ? (trim[1] >> 1) & 63 : 0;
		if (trim[1] & 128)
			slope = -slope;
	} else {
		vts = 1600;
		deg = 50;
		slope = 0;
	}
	if (!vts || vts >= 4095)
		return -ERANGE;
	mv = vts * 1800 / 4096;
	result = deg * 500 + mv * 1000000 / (factor + slope * 10)
		- (adc * 1800 / 4096) * 1000000 / (factor + slope);
	if (result < -40000 || result > 150000)
		return -ERANGE;
	*mc = result;
	return 0;
}
#ifdef __KERNEL__
int m2_die_register(struct spmi_device *s);
#endif
