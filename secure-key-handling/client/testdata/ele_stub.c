#ifndef ELE_TEST
#error "test-only: ele_stub.c must never be built into a production object"
#endif
/* See ele_stub.h. A flag the caller did not send is never acknowledged. */
#include <string.h>

#include "ele_stub.h"

static void fill_ack(struct ele_stub *s, uint32_t flags, struct ele_ack *ack)
{
	s->last_flags = flags;
	*ack = s->reply;
	ack->strict_acked = s->reply.strict_acked && (flags & ELE_REQ_STRICT_OPERATION);
	ack->counter_acked = s->reply.counter_acked && (flags & ELE_REQ_MONOTONIC_COUNTER);
}

static int stub_generate(void *ctx, const struct ele_key_params *kp, uint32_t flags, uint32_t *key_id,
			 struct ele_ack *ack)
{
	struct ele_stub *s = ctx;

	if (s->fail || !kp)
		return -1;
	fill_ack(s, flags, ack);
	*key_id = ++s->next_id;
	s->live++;
	return 0;
}

static int stub_sign(void *ctx, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
		     size_t msg_len, uint8_t *sig, size_t *sig_len)
{
	struct ele_stub *s = ctx;

	if (s->fail || !kp || key_id == 0 || key_id > s->next_id || *sig_len < 1)
		return -1;
	/* Not a signature: one byte derived from the message, enough to see the call. */
	sig[0] = msg_len ? msg[0] : 0;
	*sig_len = 1;
	return 0;
}

static int stub_del(void *ctx, uint32_t flags, uint32_t key_id, struct ele_ack *ack)
{
	struct ele_stub *s = ctx;

	if (s->fail || key_id == 0 || key_id > s->next_id)
		return -1;
	fill_ack(s, flags, ack);
	s->live--;
	return 0;
}

/* Data storage: one object in memory. A store fails on the fail flag, no data
 * or a length over ELE_DATA_MAX, and replaces the object under any id. */
static int stub_data_store(void *ctx, uint32_t flags, uint32_t data_id, const uint8_t *data, size_t len,
			   struct ele_ack *ack)
{
	struct ele_stub *s = ctx;

	s->data_calls++;
	if (s->fail || len == 0 || len > ELE_DATA_MAX)
		return -1;
	fill_ack(s, flags, ack);
	memcpy(s->data, data, len);
	s->data_len = len;
	s->data_id = data_id;
	return 0;
}

/* A retrieve fails on the fail flag, an empty store or an unknown id. A short
 * buffer is not refused: it gets what fits and the object's full length. */
static int stub_data_retrieve(void *ctx, uint32_t data_id, uint8_t *out, size_t *out_len)
{
	struct ele_stub *s = ctx;
	size_t n;

	s->data_calls++;
	if (s->fail || s->data_len == 0 || data_id != s->data_id)
		return -1;
	n = s->data_report ? s->data_report : s->data_len;
	/* A reported length over the buffer is the stub's answer, not refused
	 * here: the client must refuse it. Only what fits is copied. */
	memcpy(out, s->data, s->data_len < *out_len ? s->data_len : *out_len);
	*out_len = n;
	return 0;
}

static int stub_pubkey(void *ctx, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out, size_t *out_len)
{
	struct ele_stub *s = ctx;
	size_t i, n = ele_pub_len(kp);

	if (s->fail || n == 0 || key_id == 0 || key_id > s->next_id || *out_len < n)
		return -1;
	/* Not a public key: bytes derived from the key id, enough to see the call. */
	for (i = 0; i < n; i++)
		out[i] = (uint8_t)(key_id + i);
	*out_len = n;
	return 0;
}

const struct ele_ops ele_stub_ops = { stub_generate, stub_sign, stub_del, stub_data_store, stub_data_retrieve, stub_pubkey };
