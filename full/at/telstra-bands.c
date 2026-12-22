/* telstra-bands: set band masks or a temporary LTE cell lock over MediaTek MIPC (AT+EPBSEH=...).
 * SAFETY: validate every argument before opening MIPC. No free-form AT input.
 * Because the modem runs against RAM copies of nvdata/nvram, changes live in modem RAM only (re-applied on boot via UCI).
 * Callers must hold /tmp/telstra/cli.lock (see /usr/sbin/telstra-bands wrapper). */
#include <ctype.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "mipc.h"

static int is_hex(const char *s, size_t n)
{
	if (strlen(s) != n)
		return 0;
	for (size_t i = 0; i < n; i++)
		if (!isxdigit((unsigned char)s[i]))
			return 0;
	return 1;
}

static int number(const char *s, unsigned limit)
{
	if (!*s || strlen(s) > 5 || (s[0] == '0' && s[1]))
		return 0;
	for (const char *p = s; *p; ++p)
		if (*p < '0' || *p > '9')
			return 0;
	return strtoul(s, NULL, 10) <= limit;
}

int main(int argc, char **argv)
{
	char cmd[128];
	if (argc == 2 && !strcmp(argv[1], "unlock")) {
		strcpy(cmd, "AT+EMMCHLCK=0");
	} else if (argc == 4 && !strcmp(argv[1], "lte-cell") &&
		   number(argv[2], 46589) && number(argv[3], 503)) {
		snprintf(cmd, sizeof(cmd), "AT+EMMCHLCK=1,7,0,%s,%s", argv[2], argv[3]);
	} else if (argc == 5 && is_hex(argv[1], 8) && is_hex(argv[2], 8) &&
		   is_hex(argv[3], 16) && is_hex(argv[4], 24)) {
		snprintf(cmd, sizeof(cmd), "AT+EPBSEH=\"%s\",\"%s\",\"%s\",\"%s\"", argv[1], argv[2], argv[3], argv[4]);
	} else {
		fprintf(stderr, "usage: telstra-bands <gsm:8hex> <umts:8hex> <lte:16hex> <nr:24hex> | lte-cell EARFCN PCI | unlock\n");
		return 2;
	}

	int rc = mipc_open();
	if (rc) return rc;
	rc = mipc_print(cmd, 10000, 0);
	mipc_deinit();
	return rc;
}
