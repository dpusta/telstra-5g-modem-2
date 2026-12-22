// SPDX-License-Identifier: GPL-2.0-only
/* Same secure firmware interface as m2-mt67xx-rng, before driver init. */
#include <linux/arm-smccc.h>
#include <linux/soc/mediatek/mtk_sip_svc.h>

static u64 __init meteor2_random(void)
{
	struct arm_smccc_res res;
	u64 lo, hi;

	arm_smccc_1_1_smc(MTK_SIP_SMC_CMD(0x26a), 0x74726e67UL,
			  0UL, 0UL, 0UL, 0UL, 0UL, 0UL, &res);
	/* Four 32-bit words. Reject firmware errors and stuck outputs. */
	if ((u32)res.a0 >= 0xfffffff0U)
		return 0;
	lo = (u32)res.a0 | ((u64)(u32)res.a1 << 32);
	hi = (u32)res.a2 | ((u64)(u32)res.a3 << 32);
	if (!lo || !hi || lo == hi)
		return 0;
	return lo;
}

static u64 __init meteor2_kaslr_seed(void *fdt)
{
	u64 first, second;

	if (fdt_node_check_compatible(fdt, 0, "telstra,meteor2"))
		return 0;
	first = meteor2_random();
	if (!first)
		return 0;
	second = meteor2_random();
	return first == second ? 0 : second;
}
