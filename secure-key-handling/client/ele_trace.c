/* The trace of ele_client --trace-fd (ele_trace.h). */
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "ele_trace.h"

static int tr_generate(void *ctx, uint32_t flags, uint32_t *key_id, struct ele_ack *ack)
{
	struct ele_trace_rec *t = ctx;
	int rc;

	if (!t || !t->inner || !t->inner->generate)
		return -1;
	t->flags_sent = flags;
	memset(&t->ack, 0, sizeof(t->ack));
	rc = t->inner->generate(t->inner_ctx, flags, key_id, ack);
	if (rc == 0 && ack)
		t->ack = *ack;
	return rc;
}

static int tr_sign(void *ctx, uint32_t key_id, const uint8_t *msg, size_t msg_len, uint8_t *sig, size_t *sig_len)
{
	struct ele_trace_rec *t = ctx;

	/* Passed through: neither the message nor the signature is kept. */
	if (!t || !t->inner || !t->inner->sign)
		return -1;
	return t->inner->sign(t->inner_ctx, key_id, msg, msg_len, sig, sig_len);
}

static int tr_del(void *ctx, uint32_t flags, uint32_t key_id, struct ele_ack *ack)
{
	struct ele_trace_rec *t = ctx;
	int rc;

	if (!t || !t->inner || !t->inner->del)
		return -1;
	t->flags_sent = flags;
	memset(&t->ack, 0, sizeof(t->ack));
	rc = t->inner->del(t->inner_ctx, flags, key_id, ack);
	if (rc == 0 && ack)
		t->ack = *ack;
	return rc;
}

const struct ele_ops ele_trace_ops = { tr_generate, tr_sign, tr_del, NULL, NULL };

void ele_trace_wrap(struct ele_trace_rec *t, const struct ele_ops *inner, void *inner_ctx)
{
	if (!t)
		return;
	memset(t, 0, sizeof(*t));
	t->inner = inner;
	t->inner_ctx = inner_ctx;
}

/* The two rollback flags as the policy check names them. */
static const char *flags_json(bool strict, bool monotonic)
{
	if (strict && monotonic)
		return "[\"strict\",\"monotonic\"]";
	if (strict)
		return "[\"strict\"]";
	if (monotonic)
		return "[\"monotonic\"]";
	return "[]";
}

/* A commit-state name goes into the line unquoted-safe: lowercase letters
 * and hyphens only. */
static bool plain_name(const char *s)
{
	if (!s || !*s)
		return false;
	for (; *s; s++)
		if (!((*s >= 'a' && *s <= 'z') || *s == '-'))
			return false;
	return true;
}

int ele_trace_format(char *buf, size_t size, const struct ele_trace_line *l)
{
	static const char *const names[] = { "key_generate", "key_delete", "sign", "attest" };
	size_t n = 0;
	int w;
	bool update;

#define PUT(...)                                                        \
	do {                                                            \
		w = snprintf(buf + n, size - n, __VA_ARGS__);           \
		if (w < 0 || (size_t)w >= size - n)                     \
			return -1;                                      \
		n += (size_t)w;                                         \
	} while (0)

	if (!buf || size == 0 || !l || (unsigned int)l->op > ELE_TRACE_ATTEST)
		return -1;
	update = l->op == ELE_TRACE_GENERATE || l->op == ELE_TRACE_DELETE;
	if (update ? !plain_name(l->claimed) : l->claimed != NULL)
		return -1;
	PUT("{\"api\":\"hsm\",\"op\":\"%s\"", names[l->op]);
	/* ele_client generates only in the enclave: no import path exists. */
	if (l->op == ELE_TRACE_GENERATE)
		PUT(",\"generated_in\":\"enclave\"");
	if (update) {
		uint32_t f = l->rec ? l->rec->flags_sent : 0;
		const struct ele_ack *a = l->rec ? &l->rec->ack : NULL;

		PUT(",\"request_flags\":%s", flags_json(f & ELE_REQ_STRICT_OPERATION, f & ELE_REQ_MONOTONIC_COUNTER));
		PUT(",\"ack_flags\":%s", flags_json(a && a->strict_acked, a && a->counter_acked));
		PUT(",\"warnings\":%s", a && a->counter_warning ? "[\"counter\"]" : "[]");
		PUT(",\"counter_split\":%s", a && a->split_configured ? "true" : "false");
	}
	if (l->has_key_id)
		PUT(",\"key_id\":%u", (unsigned int)l->key_id);
	if (update)
		PUT(",\"claimed\":\"%s\"", l->claimed);
	PUT(",\"exit\":%d}\n", l->exit_code);
#undef PUT
	return (int)n;
}

int ele_trace_write(int fd, const struct ele_trace_line *l)
{
	char buf[512];
	const char *p = buf;
	int len = ele_trace_format(buf, sizeof(buf), l);
	size_t left;
	ssize_t w;

	if (fd < 0 || len < 0)
		return -1;
	left = (size_t)len;
	while (left > 0) {
		w = write(fd, p, left);
		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			return -1;
		p += w;
		left -= (size_t)w;
	}
	return 0;
}
