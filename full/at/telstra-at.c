/* telstra-at: send ONE AT command to the modem over MediaTek MIPC (MIPC_SYS_AT_REQ = 3, text TLV 0x8100) using the
 * router's own /opt/telstra/lib/libmipc_msg.so, and print the modem's reply. Protocol taken from the original
 * ql_ril_service (0x418e50) and mipc_wan_cli by static analysis; the values match MediaTek's MIPC headers
 * (MIPC_SYS_AT_REQ = 3, MIPC_SYS_AT_REQ_T_ATCMD / MIPC_SYS_AT_CNF_T_ATCMD = 0x8100, MIPC_T_RESULT = 0).
 * SAFETY: only commands in the read-only allowlist below are sent; everything else is refused before MIPC is opened.
 * Callers must hold /tmp/telstra/cli.lock (see telstra-at wrapper), because the MIPC channel is shared with telstra-cli. */
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *allow[] = {
	"AT", "ATI", "AT+CGMI", "AT+CGMM", "AT+CGMR", "AT+CSQ", "AT+CESQ", "AT+COPS?", "AT+CREG?", "AT+CEREG?", "AT+C5GREG?",
	"AT+CGREG?", "AT+CFUN?", "AT+CPIN?", "AT+ERAT?", "AT+ECELL", "AT+ECAINFO?", "AT+ECAINFO", "AT+EDMFAPP?", "AT+CGCONTRDP",
	"AT+CGPADDR", "AT+CGDCONT?", "AT+GTCCINFO?", "AT+GTSENRDY?", "AT+EPBSE?", "AT+EPBSEH?", "AT+ECSQ", "AT+ENWINFO?",
	"AT+EBAND?", "AT+ERFTX?", "AT+ESBP?", "AT+ECCINFO?", "AT+EOPS?", NULL };

typedef int (*init_f)(const char *);
typedef void (*deinit_f)(void);
typedef void *(*msg_init_f)(uint16_t, uint8_t);
typedef int (*add_tlv_f)(void *, uint16_t, uint16_t, const void *);
typedef void (*timeout_f)(uint32_t);
typedef void *(*sync_f)(void *);
typedef void *(*val_f)(void *, uint16_t, uint32_t *);
typedef void (*msg_deinit_f)(void *);

static int allowed(const char *c) { for (int i = 0; allow[i]; i++) if (!strcmp(c, allow[i])) return 1; return 0; }

/* usage: telstra-at <cmd> [<cmd> ...]; with more than one command, each reply is preceded by "### <cmd>".
 * TELSTRA_AT_TIMEOUT = per-command limit in ms (500-30000, default 5000). Every command is checked before MIPC is opened. */
int main(int argc, char **argv)
{
	if (argc < 2 || argc > 21) { fprintf(stderr, "usage: telstra-at <AT command> [more commands, up to 20]\n"); return 2; }
	for (int i = 1; i < argc; i++) if (!allowed(argv[i])) { fprintf(stderr, "refused: '%s' is not on the read-only list\n", argv[i]); return 3; }
	const char *e = getenv("TELSTRA_AT_TIMEOUT"); long to = e ? strtol(e, NULL, 10) : 5000; if (to < 500 || to > 30000) to = 5000;
	void *h = dlopen("/opt/telstra/lib/libmipc_msg.so", RTLD_NOW);
	if (!h) { fprintf(stderr, "cannot load the MIPC library: %s\n", dlerror()); return 4; }
	init_f mi = (init_f)dlsym(h, "mipc_init"); deinit_f md = (deinit_f)dlsym(h, "mipc_deinit");
	msg_init_f mm = (msg_init_f)dlsym(h, "mipc_msg_init"); add_tlv_f at = (add_tlv_f)dlsym(h, "mipc_msg_add_tlv");
	timeout_f st = (timeout_f)dlsym(h, "mipc_msg_set_timeout_once"); sync_f sy = (sync_f)dlsym(h, "mipc_msg_sync_timeout");
	val_f gv = (val_f)dlsym(h, "mipc_msg_get_val_ptr"); msg_deinit_f mf = (msg_deinit_f)dlsym(h, "mipc_msg_deinit");
	if (!mi || !md || !mm || !at || !st || !sy || !gv || !mf) { fprintf(stderr, "MIPC library is missing functions\n"); return 4; }
	int r = mi("mipc_wan_cli");
	if (r) { fprintf(stderr, "MIPC init failed (%d): port busy?\n", r); return 5; }
	int rc = 0;
	for (int i = 1; i < argc; i++) {
		const char *cmd = argv[i]; void *req = mm(3, 0x10), *cnf = NULL;
		if (argc > 2) printf("### %s\n", cmd);
		if (!req) { fprintf(stderr, "cannot create the request\n"); rc = 6; continue; }
		at(req, 0x8100, (uint16_t)strlen(cmd), cmd); st((uint32_t)to); cnf = sy(req);
		if (!cnf) { fprintf(stderr, "%s: no reply from the modem (%ld ms)\n", cmd, to); rc = 7; mf(req); continue; }
		uint32_t *res = gv(cnf, 0, NULL); uint32_t len = 0; const char *txt = gv(cnf, 0x8100, &len); len &= 0xffff;
		if (res && *res) { fprintf(stderr, "%s: modem result code %u\n", cmd, *res); rc = 8; }
		if (txt) { fwrite(txt, 1, len, stdout); if (!len || txt[len - 1] != '\n') putchar('\n'); } else if (!rc) rc = 9;
		fflush(stdout);
		mf(cnf);
		mf(req);
	}
	md();
	return rc;
}
