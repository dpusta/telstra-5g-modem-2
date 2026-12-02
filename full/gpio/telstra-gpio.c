/* telstra-gpio: minimal GPIO tool for the meteor2 antenna switch over /dev/gpiochip0 (GPIO uAPI v1; the vendor 4.19 kernel
 * has no v2 and its mt_gpio sysfs file is read-only). Only lines 17 (switch input) and 19 (antenna select output) are allowed.
 *   telstra-gpio get 17            request line 17 as input, print its value (0/1), release it
 *   telstra-gpio set 19 <0|1>      drive line 19, hold it for 1 s, release it (the pin keeps its last state)
 *   telstra-gpio follow            daemon: line 17 input, line 19 output; board hw_ver 01: switch 1 = external -> 19 low,
 *                                  switch 0 = internal -> 19 high (vendor comment in arc-antenna-switch.sh). Logs changes.
 */
#include <fcntl.h>
#include <linux/gpio.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <syslog.h>
#include <unistd.h>

static int req(int chip, unsigned line, int out, int val, const char *label)
{
	struct gpiohandle_request r; memset(&r, 0, sizeof r);
	r.lineoffsets[0] = line; r.lines = 1; r.flags = out ? GPIOHANDLE_REQUEST_OUTPUT : GPIOHANDLE_REQUEST_INPUT;
	r.default_values[0] = val; strncpy(r.consumer_label, label, sizeof r.consumer_label - 1);
	if (ioctl(chip, GPIO_GET_LINEHANDLE_IOCTL, &r) < 0) { perror("line request"); return -1; }
	return r.fd;
}
static int get(int h) { struct gpiohandle_data d; memset(&d, 0, sizeof d); if (ioctl(h, GPIOHANDLE_GET_LINE_VALUES_IOCTL, &d) < 0) return -1; return d.values[0]; }
static int put(int h, int v) { struct gpiohandle_data d; memset(&d, 0, sizeof d); d.values[0] = v; return ioctl(h, GPIOHANDLE_SET_LINE_VALUES_IOCTL, &d); }

int main(int argc, char **argv)
{
	int chip = open("/dev/gpiochip0", O_RDWR | O_CLOEXEC);
	if (chip < 0) { perror("/dev/gpiochip0"); return 1; }
	if (argc == 3 && !strcmp(argv[1], "get") && !strcmp(argv[2], "17")) {
		int h = req(chip, 17, 0, 0, "antenna-switch"); if (h < 0) return 1;
		int v = get(h); printf("%d\n", v); close(h); return v < 0;
	}
	if (argc == 4 && !strcmp(argv[1], "set") && !strcmp(argv[2], "19") && (!strcmp(argv[3], "0") || !strcmp(argv[3], "1"))) {
		int h = req(chip, 19, 1, atoi(argv[3]), "antenna-select"); if (h < 0) return 1;
		sleep(1); close(h); return 0;
	}
	if (argc == 2 && !strcmp(argv[1], "follow")) {
		int in = req(chip, 17, 0, 0, "antenna-switch"); if (in < 0) return 1;
		int v = get(in), out = req(chip, 19, 1, v == 1 ? 0 : 1, "antenna-select"); if (out < 0 || v < 0) return 1;
		openlog("antenna", 0, LOG_DAEMON); syslog(LOG_NOTICE, "using %s antennas", v == 1 ? "external" : "internal");
		FILE *s = fopen("/tmp/antenna", "w"); if (s) { fputs(v == 1 ? "external\n" : "internal\n", s); fclose(s); }
		for (;;) {
			sleep(1); int n = get(in); if (n < 0 || n == v) continue;
			v = n; put(out, v == 1 ? 0 : 1); syslog(LOG_NOTICE, "switch moved: using %s antennas", v == 1 ? "external" : "internal");
			FILE *f = fopen("/tmp/antenna", "w"); if (f) { fputs(v == 1 ? "external\n" : "internal\n", f); fclose(f); }
		}
	}
	fprintf(stderr, "usage: telstra-gpio get 17 | set 19 <0|1> | follow\n"); return 2;
}
