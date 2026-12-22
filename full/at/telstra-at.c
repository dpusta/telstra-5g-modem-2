/* telstra-at: send read-only AT commands to the modem over MediaTek MIPC (MIPC_SYS_AT_REQ = 3, text TLV 0x8100) using the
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
	"AT+EBAND?", "AT+ERFTX?", "AT+ESBP?", "AT+ECCINFO?", "AT+EOPS?",
	/* Explicit FG360 status queries. Never accept arbitrary EDMFAPP subcommands. */
	"AT+EDMFAPP=6,4", "AT+EDMFAPP=6,9", "AT+EDMFAPP=6,10", "AT+CIREG?",
	"AT+CPMS?", "AT+CPMS=?", "AT+CNMI?", "AT+CMGF?", "AT+CUSD?",
	"AT+EPBSEH=?", "AT+EMMCHLCK?", "AT+EMMCHLCK=?", "AT+E5GOPT?",
	/* Sensitive identifiers, for explicit requests only. Keep out of public status and diagnostic logs. */
	"AT+CCID", "AT+EDMFAPP=6,3", "AT+C5GQOSRDP=1", "AT+C5GQOSRDP=2",
	"AT+CGSN", "AT+CIMI", "AT+ICCID", "AT+CNUM", NULL };

#include "mipc.h"

static int allowed(const char *c) { for (int i = 0; allow[i]; i++) if (!strcmp(c, allow[i])) return 1; return 0; }

/* usage: telstra-at <cmd> [<cmd> ...]; with more than one command, each reply is preceded by "### <cmd>".
 * TELSTRA_AT_TIMEOUT = per-command limit in ms (500-30000, default 5000). Every command is checked before MIPC is opened. */
int main(int argc, char **argv)
{
	if (argc < 2 || argc > 21) { fprintf(stderr, "usage: telstra-at <AT command> [more commands, up to 20]\n"); return 2; }
	for (int i = 1; i < argc; i++) if (!allowed(argv[i])) { fprintf(stderr, "refused: '%s' is not on the read-only list\n", argv[i]); return 3; }
	const char *e = getenv("TELSTRA_AT_TIMEOUT"); long to = e ? strtol(e, NULL, 10) : 5000; if (to < 500 || to > 30000) to = 5000;
	int rc = mipc_open();
	if (rc) return rc;
	for (int i = 1; i < argc; ++i) {
		if (argc > 2) printf("### %s\n", argv[i]);
		int err = mipc_print(argv[i], to, 1);
		if (err) {
			fprintf(stderr, "%s: MIPC error %d\n", argv[i], err);
			rc = err;
		}
		fflush(stdout);
	}
	mipc_deinit();
	return rc;
}
