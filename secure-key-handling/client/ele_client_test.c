/* Host unit tests of the client policy against the stub. Exit 0 when all pass. */
#include <stdio.h>
#include <string.h>

#include "ele_client.h"
#include "ele_stub.h"

static int fails;

#define CHECK(cond, what)                                                     \
	do {                                                                  \
		if (!(cond)) {                                                \
			printf("FAIL %s (line %d)\n", what, __LINE__);        \
			fails++;                                              \
		}                                                             \
	} while (0)

static const struct ele_key_params *p256(void)
{
	return ele_key_params_find("ecdsa-p256");
}

static struct ele_stub make(bool strict, bool counter, bool warn, bool split)
{
	struct ele_stub s;

	memset(&s, 0, sizeof(s));
	s.reply.strict_acked = strict;
	s.reply.counter_acked = counter;
	s.reply.counter_warning = warn;
	s.reply.split_configured = split;
	return s;
}

/* Both operations that update the key store: generate, then delete. */
static void case_flags(const char *name, uint32_t sent, bool strict_ack, bool counter_ack,
		       bool warn, bool split, enum ele_commit want, bool want_ok)
{
	struct ele_stub s = make(strict_ack, counter_ack, warn, split);
	struct ele_client c;
	enum ele_commit st = ELE_NOT_COMMITTED;
	uint32_t id = 0;
	int rc;

	ele_client_init(&c, &ele_stub_ops, &s);
	c.flags = sent;
	rc = ele_generate_key(&c, p256(), &id, &st);
	CHECK((rc == 0) == want_ok, name);
	if (want_ok)
		CHECK(st == want, name);
	/* Fail closed: no key handle without the counter acknowledgement. */
	if (!((sent & ELE_REQ_MONOTONIC_COUNTER) && counter_ack))
		CHECK(rc != 0 && id == 0, "no counter acknowledgement: generate fails, no key handle");
	if (want_ok) {
		/* A delete is never rollback-protected: strict flag only. */
		rc = ele_delete_key(&c, id, &st);
		CHECK(rc != 0 && st == ELE_COMMITTED_UNPROTECTED, name);
		CHECK((s.last_flags & ELE_REQ_MONOTONIC_COUNTER) == 0, "delete sends no counter flag");
	}
}

/* A success followed by a failure on the same variables must not carry the
 * earlier operation's evidence: the state is not pre-initialised by hand, the
 * first (successful) call is what leaves it protected. */
static void case_success_then_failure(void)
{
	struct ele_stub s = make(true, true, false, true);
	struct ele_client c;
	enum ele_commit st;
	uint32_t id;

	ele_client_init(&c, &ele_stub_ops, &s);
	CHECK(ele_generate_key(&c, p256(), &id, &st) == 0 && st == ELE_ROLLBACK_PROTECTED && id != 0,
	      "first generate succeeds and is protected");
	s.fail = 1;
	CHECK(ele_generate_key(&c, p256(), &id, &st) != 0, "second generate fails");
	CHECK(st == ELE_NOT_COMMITTED, "a failed generate reports not committed, not the previous state");
	CHECK(id == 0, "a failed generate returns no key id");

	s.fail = 0;
	CHECK(ele_generate_key(&c, p256(), &id, &st) == 0 && st == ELE_ROLLBACK_PROTECTED, "generate again");
	CHECK(ele_delete_key(&c, id, &st) != 0 && st == ELE_COMMITTED_UNPROTECTED,
	      "delete fails closed: the counter acknowledgement cannot be established");
	s.fail = 1;
	CHECK(ele_delete_key(&c, id, &st) != 0, "failed delete");
	CHECK(st == ELE_NOT_COMMITTED, "a failed delete reports not committed, not the previous state");
}

static bool all_zero(const uint8_t *p, size_t n)
{
	size_t i;

	for (i = 0; i < n; i++)
		if (p[i])
			return false;
	return true;
}

static bool all_byte(const uint8_t *p, size_t n, uint8_t v)
{
	size_t i;

	for (i = 0; i < n; i++)
		if (p[i] != v)
			return false;
	return true;
}

/* Each output buffer is followed by guard bytes: ele_retrieve_data zeroes
 * exactly the capacity the caller declares, so a guard byte that changes
 * means a write past the buffer. */
struct guarded {
	uint8_t buf[ELE_DATA_MAX];
	uint8_t guard[16];
};

struct guarded_big {
	uint8_t buf[ELE_DATA_MAX + 1];
	uint8_t guard[16];
};

/* Data storage: a put is never rollback-protected; a null member, an
 * oversize put or get and any failure fail closed with the output zero. */
static void case_data(void)
{
	static uint8_t big[ELE_DATA_MAX + 1];
	static struct guarded g;
	static struct guarded_big gb;
	struct ele_stub s = make(true, true, false, true);
	struct ele_ops nulls = ele_stub_ops;
	struct ele_client c;
	enum ele_commit st;
	size_t i, n;

	ele_client_init(&c, &ele_stub_ops, &s);
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_store_data(&c, 9, (const uint8_t *)"d\0a\n", 4, &st) == 0 && st == ELE_COMMITTED_UNPROTECTED,
	      "put succeeds as committed-not-rollback-protected");
	CHECK(s.last_flags == 0, "put sends no strict or counter flag");
	memset(&g, 0xaa, sizeof(g));
	n = sizeof(g.buf);
	CHECK(ele_retrieve_data(&c, 9, g.buf, &n) == 0 && n == 4 && memcmp(g.buf, "d\0a\n", 4) == 0 &&
		      all_byte(g.guard, sizeof(g.guard), 0xaa),
	      "get returns the bytes put");

	for (i = 0; i < ELE_DATA_MAX; i++)
		big[i] = (uint8_t)(i * 7u + 1u);
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_store_data(&c, 9, big, ELE_DATA_MAX, &st) == 0 && st == ELE_COMMITTED_UNPROTECTED,
	      "a put of exactly ELE_DATA_MAX bytes succeeds");
	memset(&g, 0xaa, sizeof(g));
	n = sizeof(g.buf);
	CHECK(ele_retrieve_data(&c, 9, g.buf, &n) == 0 && n == ELE_DATA_MAX && memcmp(g.buf, big, ELE_DATA_MAX) == 0 &&
		      all_byte(g.guard, sizeof(g.guard), 0xaa),
	      "a get of exactly ELE_DATA_MAX bytes returns them, guard untouched");
	CHECK(ele_store_data(&c, 9, (const uint8_t *)"d\0a\n", 4, &st) == 0, "put restores the short object");

	s.data_calls = 0;
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_store_data(&c, 9, big, sizeof(big), &st) != 0 && st == ELE_NOT_COMMITTED && s.data_calls == 0,
	      "an oversize put is refused before any call");
	memset(&gb, 0xaa, sizeof(gb));
	n = sizeof(gb.buf);
	CHECK(ele_retrieve_data(&c, 9, gb.buf, &n) != 0 && n == 0 && s.data_calls == 0,
	      "a get buffer over ELE_DATA_MAX is refused before any call");
	CHECK(all_zero(gb.buf, sizeof(gb.buf)) && all_byte(gb.guard, sizeof(gb.guard), 0xaa),
	      "the oversize refusal zeroes exactly the declared capacity, guard untouched");
	memset(&g, 0xaa, sizeof(g));
	n = sizeof(g.buf);
	CHECK(ele_retrieve_data(&c, 8, g.buf, &n) != 0 && n == 0 && all_zero(g.buf, sizeof(g.buf)) &&
		      all_byte(g.guard, sizeof(g.guard), 0xaa),
	      "a failed get zeroes the output, guard untouched");
	s.data_report = ELE_DATA_MAX + 1;
	memset(&g, 0xaa, sizeof(g));
	n = sizeof(g.buf);
	CHECK(ele_retrieve_data(&c, 9, g.buf, &n) != 0 && n == 0 && all_zero(g.buf, sizeof(g.buf)) &&
		      all_byte(g.guard, sizeof(g.guard), 0xaa),
	      "a get whose reported length exceeds the cap is refused, output zero, guard untouched");
	s.data_report = 0;
	s.fail = 1;
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_store_data(&c, 9, (const uint8_t *)"x", 1, &st) != 0 && st == ELE_NOT_COMMITTED,
	      "a failed put is not committed");
	s.fail = 0;

	nulls.data_store = NULL;
	nulls.data_retrieve = NULL;
	ele_client_init(&c, &nulls, &s);
	s.data_calls = 0;
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_store_data(&c, 9, (const uint8_t *)"x", 1, &st) != 0 && st == ELE_NOT_COMMITTED,
	      "a null data_store member fails closed");
	memset(&g, 0xaa, sizeof(g));
	n = sizeof(g.buf);
	CHECK(ele_retrieve_data(&c, 9, g.buf, &n) != 0 && n == 0 && all_zero(g.buf, sizeof(g.buf)) &&
		      s.data_calls == 0 && all_byte(g.guard, sizeof(g.guard), 0xaa),
	      "a null data_retrieve member fails closed, output zero, guard untouched");
}

/* A backend that counts generate calls and keeps the key parameter it got. */
struct kp_seen {
	struct ele_stub s;
	int calls;
	const struct ele_key_params *kp;
};

static int seen_generate(void *ctx, const struct ele_key_params *kp, uint32_t flags, uint32_t *key_id,
			 struct ele_ack *ack)
{
	struct kp_seen *k = ctx;

	k->calls++;
	k->kp = kp;
	return ele_stub_ops.generate(&k->s, kp, flags, key_id, ack);
}

static int seen_sign(void *ctx, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
		     size_t msg_len, uint8_t *sig, size_t *sig_len)
{
	struct kp_seen *k = ctx;

	k->calls++;
	k->kp = kp;
	return ele_stub_ops.sign(&k->s, kp, key_id, msg, msg_len, sig, sig_len);
}

/* The key parameter table, and the parameter carried to the backend as is;
 * a NULL parameter makes no call and leaves no earlier evidence. */
static void case_key_params(void)
{
	const struct ele_key_params *a = ele_key_params_find("ecdsa-p256");
	const struct ele_key_params *b = ele_key_params_find("ecdsa-p384");
	struct ele_ops ops = ele_stub_ops;
	struct kp_seen k;
	struct ele_client c;
	enum ele_commit st;
	uint32_t id;

	CHECK(a && strcmp(a->name, "ecdsa-p256") == 0 && a->alg == ELE_KEY_ECDSA_P256 && a->bits == 256 &&
		      a->sig_len == 64,
	      "ecdsa-p256: P-256, 256 bits, 64-byte signature");
	CHECK(b && strcmp(b->name, "ecdsa-p384") == 0 && b->alg == ELE_KEY_ECDSA_P384 && b->bits == 384 &&
		      b->sig_len == 96,
	      "ecdsa-p384: P-384, 384 bits, 96-byte signature");
	CHECK(!ele_key_params_find(NULL) && !ele_key_params_find("") && !ele_key_params_find("ecdsa-p521") &&
		      !ele_key_params_find("ECDSA-P256") && !ele_key_params_find("ecdsa-p256 ") &&
		      !ele_key_params_find("ecdsa-p25"),
	      "an unknown, empty, partial or differently cased name finds no parameter");

	memset(&k, 0, sizeof(k));
	k.s = make(true, true, false, true);
	ops.generate = seen_generate;
	ele_client_init(&c, &ops, &k);
	CHECK(ele_generate_key(&c, b, &id, &st) == 0 && st == ELE_ROLLBACK_PROTECTED && id != 0 && k.calls == 1 &&
		      k.kp == b,
	      "generate passes the P-384 parameter to the backend");
	CHECK(ele_generate_key(&c, a, &id, &st) == 0 && k.calls == 2 && k.kp == a,
	      "generate passes the P-256 parameter to the backend");
	CHECK(ele_generate_key(&c, NULL, &id, &st) != 0 && k.calls == 2 && id == 0 && st == ELE_NOT_COMMITTED,
	      "a NULL key parameter makes no call: no key id, not committed");
}

/* The ML-DSA names are known and listed for no firmware: generate and sign
 * return ELE_OP_UNSUPPORTED before any backend call. */
static void case_key_params_unlisted(void)
{
	static const char *const names[] = { "ml-dsa-44", "ml-dsa-65", "ml-dsa-87" };
	const struct ele_key_params *ml;
	struct ele_ops ops = ele_stub_ops;
	struct kp_seen k;
	struct ele_client c;
	enum ele_commit st;
	uint8_t msg[4] = { 1, 2, 3, 4 }, sig[128];
	size_t n, i;
	uint32_t id;

	CHECK(ele_key_params_find("ecdsa-p256")->listed && ele_key_params_find("ecdsa-p384")->listed,
	      "both ECDSA parameters are listed");
	for (i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		ml = ele_key_params_find(names[i]);
		CHECK(ml && strcmp(ml->name, names[i]) == 0 && !ml->listed && ml->bits == 0 && ml->sig_len == 0,
		      "an ML-DSA name is known, not listed, with no size");
	}
	CHECK(!ele_key_params_find("ml-dsa-66") && !ele_key_params_find("ML-DSA-65") && !ele_key_params_find("ml-dsa"),
	      "an unknown ML-DSA spelling finds no parameter");

	ml = ele_key_params_find("ml-dsa-65");
	memset(&k, 0, sizeof(k));
	k.s = make(true, true, false, true);
	ops.generate = seen_generate;
	ops.sign = seen_sign;
	ele_client_init(&c, &ops, &k);
	id = 7;
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_generate_key(&c, ml, &id, &st) == ELE_OP_UNSUPPORTED && k.calls == 0 && id == 0 &&
		      st == ELE_NOT_COMMITTED,
	      "gen ml-dsa-65: unsupported, no backend call, no key id, not committed");
	n = sizeof(sig);
	CHECK(ele_sign(&c, ml, 7, msg, sizeof(msg), sig, &n) == ELE_OP_UNSUPPORTED && k.calls == 0,
	      "sign ml-dsa-65: unsupported, no backend call");
}

static size_t short_pub_len;

/* A backend that answers a pub with short_pub_len bytes. */
static int short_pubkey(void *ctx, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out, size_t *out_len)
{
	(void)ctx;
	(void)kp;
	(void)key_id;
	memset(out, 0x5a, *out_len);
	*out_len = short_pub_len;
	return 0;
}

static void case_pub(void)
{
	const struct ele_key_params *p384 = ele_key_params_find("ecdsa-p384");
	struct ele_stub s = make(true, true, false, true);
	struct ele_ops ops = ele_stub_ops;
	struct ele_client c;
	enum ele_commit st;
	uint8_t out[128];
	uint32_t id;
	size_t n;

	CHECK(ele_pub_len(p256()) == 64 && ele_pub_len(p384) == 96, "pub length: twice the coordinate size");
	CHECK(ele_pub_len(ele_key_params_find("ml-dsa-65")) == 0 && ele_pub_len(NULL) == 0,
	      "no pub length for an unlisted or absent parameter");
	ele_client_init(&c, &ele_stub_ops, &s);
	CHECK(ele_generate_key(&c, p384, &id, &st) == 0, "generate for pub");
	n = sizeof(out);
	CHECK(ele_public_key(&c, p384, id, out, &n) == 0 && n == 96 && out[0] == (uint8_t)id, "pub ecdsa-p384: 96 bytes");
	n = sizeof(out);
	CHECK(ele_public_key(&c, p256(), id, out, &n) == 0 && n == 64, "pub ecdsa-p256: 64 bytes");
	n = 95;
	memset(out, 0xaa, sizeof(out));
	CHECK(ele_public_key(&c, p384, id, out, &n) == -1 && n == 0 && all_zero(out, 95) && out[95] == 0xaa,
	      "a buffer under the size is refused, zeroed up to its capacity");
	n = sizeof(out);
	CHECK(ele_public_key(&c, ele_key_params_find("ml-dsa-65"), id, out, &n) == ELE_OP_UNSUPPORTED &&
		      all_zero(out, sizeof(out)),
	      "pub ml-dsa-65: unsupported, output zeroed");
	n = sizeof(out);
	CHECK(ele_public_key(&c, NULL, id, out, &n) == -1, "pub without a key parameter fails");

	/* A reply of the other curve's size is refused and leaves nothing. */
	ops.pubkey = short_pubkey;
	ele_client_init(&c, &ops, &s);
	short_pub_len = 64;
	n = sizeof(out);
	CHECK(ele_public_key(&c, p384, id, out, &n) == -1 && n == 0 && all_zero(out, sizeof(out)),
	      "a 64-byte reply to a P-384 pub is refused, output zeroed");
	short_pub_len = 97;
	n = sizeof(out);
	CHECK(ele_public_key(&c, p384, id, out, &n) == -1 && all_zero(out, sizeof(out)), "a 97-byte reply is refused");
	ops.pubkey = NULL;
	ele_client_init(&c, &ops, &s);
	n = sizeof(out);
	CHECK(ele_public_key(&c, p384, id, out, &n) == -1, "a backend without pub fails");
}

int main(void)
{
	const uint32_t both = ELE_REQ_STRICT_OPERATION | ELE_REQ_MONOTONIC_COUNTER;

	/* The four flag combinations of the two-flag rule (the owner's decision;
	 * RM00284 section 2.4.2 describes the flags). */
	case_flags("both flags", both, true, true, false, true, ELE_ROLLBACK_PROTECTED, true);
	/* Strict only skips the counter acknowledgement: fails closed (Q2 (c)). */
	case_flags("strict only", ELE_REQ_STRICT_OPERATION, true, true, false, true,
		   ELE_COMMITTED_UNPROTECTED, false);
	case_flags("counter only", ELE_REQ_MONOTONIC_COUNTER, true, true, false, true,
		   ELE_NOT_COMMITTED, false);
	case_flags("neither", 0, true, true, false, true, ELE_NOT_COMMITTED, false);

	/* Both sent, but the enclave acknowledges one, or warns. */
	/* The diagnostic state is kept, but the call fails (case_flags). */
	case_flags("strict acked, counter not", both, true, false, false, true,
		   ELE_COMMITTED_UNPROTECTED, false);
	case_flags("counter acked, strict not", both, false, true, false, true,
		   ELE_NOT_COMMITTED, false);
	case_flags("counter warning", both, true, true, true, true, ELE_COMMITTED_UNPROTECTED, false);
	case_flags("no counter split", both, true, true, false, false, ELE_COMMITTED_UNPROTECTED, false);
	case_flags("counter warning, strict only", ELE_REQ_STRICT_OPERATION, true, false, true, true,
		   ELE_COMMITTED_UNPROTECTED, false);

	/* A failed update still reports why (the state is not cleared). */
	{
		struct ele_stub s = make(true, true, true, true);
		struct ele_client c;
		enum ele_commit st = ELE_NOT_COMMITTED;
		uint32_t id = 0;

		ele_client_init(&c, &ele_stub_ops, &s);
		CHECK(ele_generate_key(&c, p256(), &id, &st) != 0 && st == ELE_COMMITTED_UNPROTECTED && id == 1,
		      "counter warning fails, state kept, the accepted key id is returned");
		st = ELE_NOT_COMMITTED;
		CHECK(ele_delete_key(&c, 1, &st) != 0 && st == ELE_COMMITTED_UNPROTECTED,
		      "counter warning on delete fails, state kept");
	}

	/* The default client sends both flags. */
	{
		struct ele_stub s = make(true, true, false, true);
		struct ele_client c;
		enum ele_commit st;
		uint32_t id;
		uint8_t sig[8];
		size_t n = sizeof(sig);

		ele_client_init(&c, &ele_stub_ops, &s);
		CHECK(c.flags == both, "default sends both flags");
		CHECK(ele_generate_key(&c, p256(), &id, &st) == 0 && st == ELE_ROLLBACK_PROTECTED, "default generate");
		CHECK(s.last_flags == both, "stub saw both flags");
		CHECK(ele_sign(&c, p256(), id, (const uint8_t *)"m", 1, sig, &n) == 0 && n == 1, "sign");
		n = sizeof(sig);
		CHECK(ele_sign(&c, NULL, id, (const uint8_t *)"m", 1, sig, &n) != 0, "sign without a key parameter fails");
		CHECK(ele_delete_key(&c, id, &st) != 0 && st == ELE_COMMITTED_UNPROTECTED,
		      "default delete fails closed, never rollback-protected");
		CHECK(ele_sign(&c, p256(), 99, (const uint8_t *)"m", 1, sig, &n) != 0, "sign unknown key fails");
	}

	/* A failing library fails the call; a missing ack pointer is not protected. */
	{
		struct ele_stub s = make(true, true, false, true);
		struct ele_client c;
		enum ele_commit st = ELE_ROLLBACK_PROTECTED;
		uint32_t id = 0;

		s.fail = 1;
		ele_client_init(&c, &ele_stub_ops, &s);
		CHECK(ele_generate_key(&c, p256(), &id, &st) != 0 && id == 0, "library failure");
		CHECK(ele_classify(both, NULL) == ELE_NOT_COMMITTED, "null ack");
	}

	case_success_then_failure();
	case_key_params();
	case_key_params_unlisted();
	case_pub();
	case_data();
	CHECK(strcmp(ele_commit_name(ELE_ROLLBACK_PROTECTED), "rollback-protected") == 0, "name");

	if (fails)
		return 1;
	printf("ele_client_test: all passed\n");
	return 0;
}
