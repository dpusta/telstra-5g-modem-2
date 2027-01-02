"""A restart keeps the watchdog running, without further pings; halt and power off stop it."""
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1] / 'kernel-port/scripts'
PATCH = (SCRIPTS / 'mtk-wdt-restart.patch').read_text()
CODE = ''.join(line[1:] for line in PATCH.splitlines(True) if line.startswith((' ', '+')) and not line.startswith('+++'))


class WatchdogRestart(unittest.TestCase):
    def test_in_the_openwrt_profile(self):
        prepare = (SCRIPTS / 'prepare.sh').read_text()
        self.assertLess(prepare.index('= openwrt'), prepare.index('mtk-wdt-restart.patch'))
        self.assertIn('-\twatchdog_stop_on_reboot(', PATCH)

    def test_restart_and_power_off(self):
        ping = re.search(r'\tif \(mtk_wdt->restarting\)\n\t\treturn 0;\n', CODE)[0]
        reboot = CODE[CODE.index('static int mtk_wdt_reboot('):CODE.index('static int mtk_wdt_set_pretimeout(')]
        src = r"""
#include <stdbool.h>
#include <stddef.h>
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define NOTIFY_DONE 0
#define WDT_MAX_TIMEOUT 31
enum { SYS_RESTART = 1, SYS_HALT, SYS_POWER_OFF };
struct notifier_block { int unused; };
struct watchdog_device { unsigned int timeout; };
struct mtk_wdt_dev { struct watchdog_device wdt_dev; struct notifier_block reboot_nb; bool restarting; };
static int left;	/* seconds until the reset, -1 = stopped */
static int mtk_wdt_ping(struct mtk_wdt_dev *mtk_wdt)
{
""" + ping + r"""
	left = mtk_wdt->wdt_dev.timeout;
	return 0;
}
static int mtk_wdt_start(struct watchdog_device *w) { return mtk_wdt_ping((struct mtk_wdt_dev *)w); }
static int mtk_wdt_stop(struct watchdog_device *w) { left = -1; return 0; }
""" + reboot + r"""
int main(void)
{
	struct mtk_wdt_dev d = { .wdt_dev.timeout = 3 };

	left = 2;
	mtk_wdt_reboot(&d.reboot_nb, SYS_RESTART, NULL);
	if (left != 31) return 1;
	left -= 20;
	mtk_wdt_ping(&d);	/* a hung system that still pings must not stay alive */
	if (left != 11) return 2;
	for (int code = SYS_HALT; code <= SYS_POWER_OFF; code++) {
		struct mtk_wdt_dev e = { .wdt_dev.timeout = 30 };
		left = 5;
		mtk_wdt_reboot(&e.reboot_nb, code, NULL);
		if (left != -1) return 3;
	}
	return 0;
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'wdt'
            subprocess.run(['cc', '-std=gnu99', '-Wall', '-Werror', '-x', 'c', '-', '-o', exe], input=src, text=True, check=True)
            self.assertEqual(subprocess.run([exe]).returncode, 0)


if __name__ == '__main__':
    unittest.main()
