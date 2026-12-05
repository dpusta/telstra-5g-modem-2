/* telstra-bands: set the modem's GSM/UMTS/LTE/NR band bitmasks over MediaTek MIPC (AT+EPBSEH=...).
 * SAFETY: strictly validates 4 fixed-length hex bitmask arguments before opening MIPC; cannot send any other AT command.
 * Because the modem runs against RAM copies of nvdata/nvram, changes live in modem RAM only (re-applied on boot via UCI).
 * Callers must hold /tmp/telstra/cli.lock (see /usr/sbin/telstra-bands wrapper). */
#include <ctype.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int (*init_f)(const char *);
typedef void (*deinit_f)(void);
typedef void *(*msg_init_f)(uint16_t, uint8_t);
typedef int (*add_tlv_f)(void *, uint16_t, uint16_t, const void *);
typedef void (*timeout_f)(uint32_t);
typedef void *(*sync_f)(void *);
typedef void *(*val_f)(void *, uint16_t, uint32_t *);
typedef void (*msg_deinit_f)(void *);

static int is_hex(const char *s, size_t n)
{
	if (strlen(s) != n)
		return 0;
	for (size_t i = 0; i < n; i++)
		if (!isxdigit((unsigned char)s[i]))
			return 0;
	return 1;
}

int main(int argc, char **argv)
{
	if (argc != 5 || !is_hex(argv[1], 8) || !is_hex(argv[2], 8) || !is_hex(argv[3], 16) || !is_hex(argv[4], 24)) {
		fprintf(stderr, "usage: telstra-bands <gsm:8hex> <umts:8hex> <lte:16hex> <nr:24hex>\n");
		return 2;
	}
	char cmd[128];
	snprintf(cmd, sizeof(cmd), "AT+EPBSEH=\"%s\",\"%s\",\"%s\",\"%s\"", argv[1], argv[2], argv[3], argv[4]);

	void *h = dlopen("/opt/telstra/lib/libmipc_msg.so", RTLD_NOW);
	if (!h) { fprintf(stderr, "cannot load MIPC library: %s\n", dlerror()); return 4; }
	init_f mi = (init_f)dlsym(h, "mipc_init"); deinit_f md = (deinit_f)dlsym(h, "mipc_deinit");
	msg_init_f mm = (msg_init_f)dlsym(h, "mipc_msg_init"); add_tlv_f at = (add_tlv_f)dlsym(h, "mipc_msg_add_tlv");
	timeout_f st = (timeout_f)dlsym(h, "mipc_msg_set_timeout_once"); sync_f sy = (sync_f)dlsym(h, "mipc_msg_sync_timeout");
	val_f gv = (val_f)dlsym(h, "mipc_msg_get_val_ptr"); msg_deinit_f mf = (msg_deinit_f)dlsym(h, "mipc_msg_deinit");
	if (!mi || !md || !mm || !at || !st || !sy || !gv || !mf) { fprintf(stderr, "MIPC library missing symbols\n"); return 4; }

	int r = mi("mipc_wan_cli");
	if (r) { fprintf(stderr, "MIPC init failed (%d)\n", r); return 5; }
	void *req = mm(3, 0x10), *cnf = NULL;
	if (!req) { md(); return 6; }
	at(req, 0x8100, (uint16_t)strlen(cmd), cmd);
	st(10000);
	cnf = sy(req);
	int rc = 0;
	if (!cnf) {
		fprintf(stderr, "no reply from modem\n");
		rc = 7;
	} else {
		uint32_t *res = gv(cnf, 0, NULL);
		uint32_t len = 0;
		const char *txt = gv(cnf, 0x8100, &len);
		len &= 0xffff;
		if (res && *res) { fprintf(stderr, "modem result code %u\n", *res); rc = 8; }
		if (txt) { fwrite(txt, 1, len, stdout); if (!len || txt[len - 1] != '\n') putchar('\n'); }
		mf(cnf);
	}
	mf(req);
	md();
	return rc;
}
