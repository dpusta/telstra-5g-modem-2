// SPDX-License-Identifier: GPL-2.0
/*
 * Meteor2 bring-up (apply.py 19): a copy of the kernel's console output, from the earliest early_param on, kept in
 * the ramoops console zone that the stock 4.19 kernel on slot B reads after a warm restart. LK keeps DRAM across
 * both the software restart and the watchdog reset, so after a failed slot-A boot the fallback system shows this
 * log as /sys/fs/pstore/console-ramoops-0.
 *
 * Layout, from the stock ramoops (mem_address 0x42880000, mem_size 0xe0000, record_size 4096, console_size
 * 0x40000, ftrace_size 4096, pmsg_size 0x10000, ecc 0): 143 dump records of 4 KiB, then the console zone at
 * 0x4290f000, 0x40000 bytes: a persistent_ram_buffer header (sig "DBGC" = 0x43474244, start, size) and a ring of
 * 0x40000 - 12 bytes of text. 4.19 accepts it when size <= ring size and start <= size.
 *
 * The zone lies in LK's "pstore" reservation (no-map). It is mapped here with early_ioremap (device memory, a
 * fixmap slot that stays valid after paging_init), so every byte reaches DRAM without cache maintenance even if
 * the next thing that happens is a watchdog reset. Enabled by "meteor2_ramlog=<physical address>".
 *
 * If this kernel has its own ramoops built in, it takes the zone over at postcore level (and replays the whole log
 * into it through its pstore console), so this console steps aside just before that.
 */
#include <linux/console.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/kernel.h>
#include <linux/mm.h>
#include <linux/printk.h>
#include <asm/early_ioremap.h>

#define RAMLOG_SIZE	0x40000
#define RAMLOG_HDR	12
#define RAMLOG_CAP	(RAMLOG_SIZE - RAMLOG_HDR)
#define RAMLOG_SIG	0x43474244	/* "DBGC": persistent_ram_buffer.sig of a zone created with sig 0 */

static void __iomem *ramlog_base;
static phys_addr_t ramlog_pa;
static bool ramlog_handed_over;
static u32 ramlog_start, ramlog_used;

static void ramlog_write(struct console *con, const char *s, unsigned int n)
{
	void __iomem *data = ramlog_base + RAMLOG_HDR;

	while (n--) {
		__raw_writeb(*s++, data + ramlog_start);
		if (++ramlog_start == RAMLOG_CAP)
			ramlog_start = 0;
		if (ramlog_used < RAMLOG_CAP)
			ramlog_used++;
	}
	__raw_writel(ramlog_start, ramlog_base + 4);
	__raw_writel(ramlog_used, ramlog_base + 8);
}

/* not a boot console: it stays when the real ttyS0 console registers (only CON_BOOT consoles are dropped then) */
static struct console ramlog_console = {
	.name	= "m2ramlog",
	.write	= ramlog_write,
	.flags	= CON_PRINTBUFFER | CON_ENABLED | CON_ANYTIME,
	.index	= -1,
};

static int __init ramlog_setup(char *arg)
{
	unsigned long long pa;

	if (!arg || kstrtoull(arg, 0, &pa) || !PAGE_ALIGNED(pa))
		return -EINVAL;
	ramlog_pa = pa;
	ramlog_base = early_ioremap(pa, RAMLOG_SIZE);
	if (!ramlog_base)
		return -ENOMEM;
	__raw_writel(0, ramlog_base + 4);
	__raw_writel(0, ramlog_base + 8);
	__raw_writel(RAMLOG_SIG, ramlog_base);
	register_console(&ramlog_console);
	pr_info("meteor2 ramlog: console copy at 0x%llx (stock ramoops console zone)\n", pa);
	return 0;
}
early_param("meteor2_ramlog", ramlog_setup);

#if IS_BUILTIN(CONFIG_PSTORE_RAM)
static int __init ramlog_handover(void)
{
	if (ramlog_base) {
		pr_info("meteor2 ramlog: handing the zone to ramoops\n");
		unregister_console(&ramlog_console);
		ramlog_handed_over = true;
	}
	return 0;
}
core_initcall_sync(ramlog_handover);
#endif

/*
 * early_ioremap slots are for early boot only (the kernel warns about any still mapped at late_initcall and taints
 * itself). Once ioremap works, move the console copy to a normal device mapping of the same zone (same memory type,
 * so every byte still reaches DRAM at once) and release the early slot. The swap happens under the console lock, so
 * no write uses the old mapping afterwards.
 */
static int __init ramlog_remap(void)
{
	void __iomem *n, *old = ramlog_base;

	if (!old)
		return 0;
	if (ramlog_handed_over) {
		ramlog_base = NULL;
		early_iounmap(old, RAMLOG_SIZE);
		return 0;
	}
	n = ioremap(ramlog_pa, RAMLOG_SIZE);
	if (!n) {
		pr_warn("meteor2 ramlog: ioremap failed, keeping the early mapping\n");
		return 0;
	}
	console_lock();
	ramlog_base = n;
	console_unlock();
	early_iounmap(old, RAMLOG_SIZE);
	return 0;
}
arch_initcall(ramlog_remap);
