/* Single-process MIPC transport. The caller validates commands and holds
 * /tmp/telstra/cli.lock throughout the entire transaction. */
#ifndef TELSTRA_MIPC_H
#define TELSTRA_MIPC_H
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static void *lib;
static void (*mipc_deinit)(void);
static void *(*mipc_msg_init)(uint16_t, uint8_t);
static int (*mipc_msg_add_tlv)(void *, uint16_t, uint16_t, const void *);
static void (*mipc_msg_set_timeout_once)(uint32_t);
static void *(*mipc_msg_sync_timeout)(void *);
static void *(*mipc_msg_get_val_ptr)(void *, uint16_t, uint16_t *);
static void (*mipc_msg_deinit)(void *);

static int mipc_open(void)
{
	int (*mipc_init)(const char *);
	lib = dlopen("/opt/telstra/lib/libmipc_msg.so", RTLD_NOW);
	if (!lib) return 4;
#define RESOLVE(name) do { name = dlsym(lib, #name); if (!name) return 4; } while (0)
	RESOLVE(mipc_init);
	RESOLVE(mipc_deinit);
	RESOLVE(mipc_msg_init);
	RESOLVE(mipc_msg_add_tlv);
	RESOLVE(mipc_msg_set_timeout_once);
	RESOLVE(mipc_msg_sync_timeout);
	RESOLVE(mipc_msg_get_val_ptr);
	RESOLVE(mipc_msg_deinit);
#undef RESOLVE
	return mipc_init("mipc_wan_cli") ? 5 : 0;
}

static void *mipc_exchange(const char *cmd, int nul, uint32_t ms)
{
	size_t len = strlen(cmd) + nul;
	if (len > UINT16_MAX) return NULL;
	void *req = mipc_msg_init(3, 0x10);
	if (!req) return NULL;
	mipc_msg_add_tlv(req, 0x8100, len, cmd);
	mipc_msg_set_timeout_once(ms);
	void *reply = mipc_msg_sync_timeout(req);
	mipc_msg_deinit(req);
	return reply;
}

static int mipc_rejected(void *reply)
{
	uint16_t n = 0;
	const unsigned char *p = mipc_msg_get_val_ptr(reply, 0, &n);
	if (p) for (unsigned i = 0; i < n; ++i) if (p[i]) return 1;
	return 0;
}

static inline int mipc_print(const char *cmd, uint32_t ms, int require_text)
{
	void *reply = mipc_exchange(cmd, 0, ms);
	if (!reply) return 7;
	uint16_t len = 0;
	const char *txt = mipc_msg_get_val_ptr(reply, 0x8100, &len);
	int rc = mipc_rejected(reply) ? 8 : 0;
	if (txt) {
		while (len && !txt[len - 1]) --len;
		fwrite(txt, 1, len, stdout);
		if (!len || txt[len - 1] != '\n') putchar('\n');
	}
	if (!rc && require_text && (!txt || !len)) rc = 9;
	mipc_msg_deinit(reply);
	return rc;
}
#endif
