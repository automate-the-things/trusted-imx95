#ifndef ELE_TEST
#error "test-only: ele_hsm_cli_double.c must never be built into a production object"
#endif
/* A test-only stand-in for ele_hsm_backend.c, linked with ele_client_cli.c by
 * test/ele_client_test.sh and never by the shipped build. The shipped backend
 * cannot report a counter acknowledgement (client.md, "Fail-closed rule"), so a generate or a
 * delete never succeeds through it; this double answers every update as
 * committed with both flags acknowledged, so the command line's success path,
 * and the checks of its stdout writes, can be run. No library, no nonce kept. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ele_client.h"
#include "ele_hsm_backend.h"
#include "ele_secure.h"

/* The split the device would report, as the shipped backend's fake does:
 * ELE_FAKE_SPLIT unset or 0 configured, anything else not. The operator's
 * --split-confirmed (ctx->operator_split_asserted) never sets it. */
static bool device_split(void)
{
	const char *e = getenv("ELE_FAKE_SPLIT");

	return !e || strcmp(e, "0") == 0;
}

static void ack_all(uint32_t flags, bool split, struct ele_ack *ack)
{
	ack->strict_acked = (flags & ELE_REQ_STRICT_OPERATION) != 0;
	ack->counter_warning = false;
	ack->counter_acked = (flags & ELE_REQ_MONOTONIC_COUNTER) != 0;
	ack->split_configured = split;
}

static int dbl_generate(void *ctx, const struct ele_key_params *kp, uint32_t flags, uint32_t *key_id,
			struct ele_ack *ack)
{
	struct ele_hsm_ctx *x = ctx;

	(void)x;
	if (!kp)
		return -1;
	ack_all(flags, device_split(), ack);
	*key_id = 7;
	return 0;
}

static int dbl_sign(void *ctx, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
		    size_t msg_len, uint8_t *sig, size_t *sig_len)
{
	(void)ctx;
	(void)kp;
	(void)key_id;
	(void)msg;
	(void)msg_len;
	(void)sig;
	(void)sig_len;
	return -1;
}

static int dbl_del(void *ctx, uint32_t flags, uint32_t key_id, struct ele_ack *ack)
{
	struct ele_hsm_ctx *x = ctx;

	(void)key_id;
	(void)x;
	ack_all(flags, device_split(), ack);
	/* A delete sends the strict flag only; ele_delete_key still needs the
	 * counter acknowledgement, which only a library exposing it could give. */
	ack->counter_acked = true;
	return 0;
}

/* Data storage: one object in this process's memory. A put succeeds; a get
 * returns what this process put under the same id, else fails. */
static struct {
	uint32_t id;
	size_t len;
	uint8_t data[ELE_DATA_MAX];
} dbl_data;

static int dbl_data_store(void *ctx, uint32_t flags, uint32_t data_id, const uint8_t *data, size_t len,
			  struct ele_ack *ack)
{
	(void)ctx;
	if (!data || len == 0 || len > ELE_DATA_MAX)
		return -1;
	ack_all(flags, device_split(), ack);
	memcpy(dbl_data.data, data, len);
	dbl_data.len = len;
	dbl_data.id = data_id;
	return 0;
}

static int dbl_data_retrieve(void *ctx, uint32_t data_id, uint8_t *out, size_t *out_len)
{
	(void)ctx;
	if (dbl_data.len == 0 || data_id != dbl_data.id || *out_len < dbl_data.len)
		return -1;
	memcpy(out, dbl_data.data, dbl_data.len);
	*out_len = dbl_data.len;
	return 0;
}

static int dbl_pubkey(void *ctx, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out, size_t *out_len)
{
	(void)ctx;
	(void)kp;
	(void)key_id;
	(void)out;
	(void)out_len;
	return -1;
}

/* The bytes of a probe output: the file the environment variable names, read
 * whole when it holds exactly want bytes (a test's own signature or public
 * key, so a capture check can verify them); otherwise known bytes. */
static void dbl_probe_bytes(const char *var, uint8_t *out, size_t want, uint8_t seed)
{
	const char *path = getenv(var);
	FILE *f;
	size_t i, n = 0;
	int extra = EOF;

	if (path && *path && (f = fopen(path, "rb")) != NULL) {
		n = fread(out, 1, want, f);
		extra = fgetc(f);
		fclose(f);
	}
	if (n == want && extra == EOF)
		return;
	for (i = 0; i < want; i++)
		out[i] = (uint8_t)(seed + 3u * i);
}

/* The probe answers every step, the key being 7. ELE_DBL_PROBE_FAIL names the
 * first step that fails (gen, sign or pub, or close: all three answered and
 * the close failed); ELE_DBL_PROBE_SIG and
 * ELE_DBL_PROBE_PUB name files whose bytes it returns. */
static int dbl_probe(void *ctx, const struct ele_key_params *kp, const uint8_t *msg, size_t msg_len,
		     struct ele_probe_out *out)
{
	const char *fail = getenv("ELE_DBL_PROBE_FAIL");
	size_t pub = kp && kp->listed ? 2u * (((size_t)kp->bits + 7u) / 8u) : 0;

	(void)ctx;
	(void)msg;
	(void)msg_len;
	if (!kp || pub == 0 || pub > ELE_PROBE_MAX || kp->sig_len > ELE_PROBE_MAX)
		return -1;
	if (fail && strcmp(fail, "gen") == 0)
		return -1;
	out->key_id = 7;
	out->done = ELE_PROBE_GENERATED;
	if (fail && strcmp(fail, "sign") == 0)
		return -1;
	dbl_probe_bytes("ELE_DBL_PROBE_SIG", out->sig, kp->sig_len, 1);
	out->sig_len = kp->sig_len;
	out->done |= ELE_PROBE_SIGNED;
	if (fail && strcmp(fail, "pub") == 0)
		return -1;
	dbl_probe_bytes("ELE_DBL_PROBE_PUB", out->pub, pub, 7);
	out->pub_len = pub;
	out->done |= ELE_PROBE_PUB;
	/* close: every step answered, then the store or session close failed. */
	if (fail && strcmp(fail, "close") == 0)
		return -1;
	return 0;
}

const struct ele_ops ele_hsm_ops = { dbl_generate, dbl_sign, dbl_del, dbl_data_store, dbl_data_retrieve, dbl_pubkey,
				     dbl_probe };

#if defined(ELE_BOARD_VALIDATION) && defined(ELE_TEST)
/* ELE_TEST_PROBE_B3=met stands in for a met B3 condition of the probe
 * (ele_probe_b3_met); unset, the probe is refused as in the built client. */
__attribute__((constructor)) static void dbl_probe_b3(void)
{
	const char *v = getenv("ELE_TEST_PROBE_B3");

	ele_probe_b3_override = v && strcmp(v, "met") == 0;
}
#endif

int ele_hsm_open(struct ele_hsm_ctx *c, uint32_t key_store_id, uint32_t *nonce)
{
	memset(c, 0, sizeof(*c));
	if (!nonce)
		return -1;
	ele_secure_zero(nonce, sizeof(*nonce));
	c->store_id = key_store_id;
	c->open = true;
	return 0;
}

void ele_hsm_close(struct ele_hsm_ctx *ctx)
{
	memset(ctx, 0, sizeof(*ctx));
}

/* Attestation: the same known bytes as the backend's fake (information byte
 * i is (5*i + 2) & 0xff over 272 bytes, ending in the challenge; signature
 * byte i is (7*i + 3) & 0xff); ELE_FAKE_ATTEST=1 fails it. */
int ele_hsm_attest(const uint8_t *challenge, size_t challenge_len, struct ele_attest_resp *out)
{
	const char *e = getenv("ELE_FAKE_ATTEST");
	uint16_t i;

	if (!out)
		return -1;
	memset(out, 0, sizeof(*out));
	if (!challenge || (challenge_len != ELE_ATTEST_CHALLENGE_V1 && challenge_len != ELE_ATTEST_CHALLENGE_V2) ||
	    (e && !strcmp(e, "1")))
		return -1;
	out->info_len = 272;
	for (i = 0; i < out->info_len; i++)
		out->info[i] = (uint8_t)(5 * i + 2);
	memcpy(out->info + out->info_len - challenge_len, challenge, challenge_len);
	out->sig_len = ELE_ATTEST_SIG_LEN;
	for (i = 0; i < ELE_ATTEST_SIG_LEN; i++)
		out->sig[i] = (uint8_t)(7 * i + 3);
	/* ELE_FAKE_ATTEST=bind: the signature ends with the challenge too, so
	 * a test can tell whether an information file and a signature file
	 * come from one response. */
	if (e && !strcmp(e, "bind"))
		memcpy(out->sig + out->sig_len - challenge_len, challenge, challenge_len);
	return 0;
}
