/* Called under cli.lock. Only the regional customization flag is writable. */
#include "mipc.h"

#define FLAG "SBP_SKIP_GLOBAL_SKU_CA_BAND_CUSTOMIZATION"
#define RF "SBP_CHECKING_CA_WITH_RF_CAP"

static int exchange(const char *cmd, int query)
{
	void *reply = mipc_exchange(cmd, 0, 2500);
	if (!reply)
		return -1;
	uint16_t n = 0;
	const char *text = mipc_msg_get_val_ptr(reply, 0x8100, &n);
	int result = -1;
	char buf[512];
	if (!text || mipc_rejected(reply) || n >= sizeof(buf))
		goto done;
	while (n && !text[n-1]) --n;
	if (memchr(text, 0, n))
		goto done;
	memcpy(buf, text, n);
	buf[n] = 0;
	int value = -1, ok = 0;
	for (char *p = strtok(buf, "\r\n"); p; p = strtok(NULL, "\r\n")) {
		if (ok) goto done;
		if (!strcmp(p, "OK")) ok = 1;
		else if (query && value < 0 && !strncmp(p, "+ESBP:", 6)) {
			p += 6;
			while (*p == ' ') ++p;
			if (strcmp(p, "0") && strcmp(p, "1")) goto done;
			value = *p - '0';
		} else if (strcmp(p, cmd)) goto done;
	}
	if (ok) result = query ? value : 0;
done:
	mipc_msg_deinit(reply);
	return result;
}

static int current(void)
{
	return exchange("AT+ESBP=7,\"" FLAG "\"", 1);
}

static int apply(int extended)
{
	int before = current();
	if (before < 0) return 1;
	if (extended && exchange("AT+ESBP=7,\"" RF "\"", 1) != 1)
		return 1;
	if (before == extended) {
		puts("unchanged");
		return 0;
	}
	int rc = exchange(extended ? "AT+ESBP=5,\"" FLAG "\",1" :
				    "AT+ESBP=5,\"" FLAG "\",0", 0);
	if (current() != extended || rc) return 1;
	puts("changed");
	return 0;
}

int main(int argc, char **argv)
{
	if (argc > 2 || (argc == 2 && strcmp(argv[1], "factory") && strcmp(argv[1], "extended")))
		return 2;
	int rc = mipc_open();
	if (rc) return rc;
	if (argc == 1) {
		int value = current();
		if (value < 0) rc = 1;
		else puts(value ? "extended" : "factory");
	} else {
		rc = apply(!strcmp(argv[1], "extended"));
	}
	mipc_deinit();
	return rc;
}
