/* Behavioural tests of ele_hsm_backend.c against the HSM test double
 * (ele_hsm_fake.c). Each CLI operation runs as one unit in one forked child:
 * the double logs every library call with its pid in shared memory, so the
 * tests check that the whole operation ran in one pid that is not the
 * parent's, and that the parent made no library call. */
#define _DEFAULT_SOURCE
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

#include "hsm_api.h"

#include "ele_client.h"
#include "ele_hsm_backend.h"
#include "ele_hsm_fake.h"

static int fails;

#define CHECK(cond, what)                                                     \
	do {                                                                  \
		if (!(cond)) {                                                \
			fprintf(stderr, "FAIL: %s (line %d)\n", what, __LINE__); \
			fails++;                                              \
		}                                                             \
	} while (0)

#define OTHER_ERR 0xFEu /* neither HSM_NO_ERROR nor HSM_KEY_STORE_COUNTER */
#define NONCE 0xdeadbeefu

static void wipe_hook(const void *p, size_t n)
{
	const unsigned char *b = p;
	size_t i;

	ks_seen->hook_calls++;
	for (i = 0; i < n; i++)
		if (b[i])
			ks_seen->hook_nonzero++;
}

static void scrub_hook(size_t n)
{
	ks_seen->scrubs++;
	ks_seen->scrub_bytes = (uint32_t)n;
}

static int lock_ok(void)
{
	return 0;
}

static int lock_fails(void)
{
	return -1;
}

static void reset(void)
{
	/* Every test's split reads were reads only: checked before the state goes. */
	CHECK(fake.mc_nonzero == 0, "no counter-split call carried a nonzero argument (a fuse write)");
	memset(&fake, 0, sizeof(fake));
	memset(ks_seen, 0, sizeof(*ks_seen));
}

/* The call log is exactly this sequence of names, in one pid, not the parent's. */
static bool one_child(const char *const *names, size_t n)
{
	size_t i;

	if (fake.calls != n || n > 32)
		return false;
	for (i = 0; i < n; i++) {
		/* The double stores the call's format string, cut at 15 bytes; match the name as a prefix. */
		size_t len = strlen(names[i]) < 15 ? strlen(names[i]) : 15;

		if (strncmp(fake.call_name[i], names[i], len) != 0)
			return false;
		if (fake.call_pid[i] != fake.call_pid[0])
			return false;
	}
	return fake.call_pid[0] != 0 && fake.call_pid[0] != (uint32_t)getpid();
}

static const char *const seq_gen[] = { "open_session", "dev_mono_counter", "key_store", "open_key_management", "generate",
				       "close_key_management", "close_key_store", "close_session" };
static const char *const seq_del[] = { "open_session", "dev_mono_counter", "key_store", "open_key_management", "delete",
				       "close_key_management", "close_key_store", "close_session" };
static const char *const seq_sign[] = { "open_session", "key_store", "open_sign_gen", "sign",
					"close_sign_gen", "close_key_store", "close_session" };
#define NSEQ(a) (sizeof(a) / sizeof((a)[0]))

/* The key parameter of every generate that is not about the parameter. */
#define P256 ele_key_params_find("ecdsa-p256")

static void begin(struct ele_hsm_ctx *x, struct ele_client *c, uint32_t *nonce, bool split)
{
	reset();
	*nonce = NONCE;
	CHECK(ele_hsm_open(x, 5, nonce) == 0, "open");
	/* split: what the device reports through the fake's counter-split read.
	 * The operator's assertion is left false: the backend never reads it. */
	fake.split_mode = split ? 0 : 1;
	ele_client_init(c, &ele_hsm_ops, x);
}

static int do_sign(uint32_t *nonce, uint8_t *sig, size_t *n)
{
	struct ele_hsm_ctx x;
	struct ele_client c;
	int rc;

	begin(&x, &c, nonce, true);
	rc = ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, n);
	ele_hsm_close(&x);
	return rc;
}

static void isolation(void)
{
	struct ele_hsm_ctx x;
	struct ele_client c;
	enum ele_commit st = ELE_NOT_COMMITTED;
	uint32_t id = 0, nonce;
	uint8_t sig[128];
	size_t n = sizeof(sig), i;
	int same = 1;

	/* Sign: the stub's 64 bytes reach the parent; every call in one child. */
	memset(sig, 0xaa, sizeof(sig));
	CHECK(do_sign(&nonce, sig, &n) == 0 && n == 64, "sign succeeds and reports 64");
	for (i = 0; i < 64; i++)
		if (sig[i] != (uint8_t)(3 * i + 1))
			same = 0;
	CHECK(same, "the stub's signature bytes reach the parent unchanged");
	CHECK(one_child(seq_sign, NSEQ(seq_sign)), "sign: open session, open key store, sign, close, close in one child pid, none in the parent");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after sign");
	CHECK(ks_seen->id == 5 && ks_seen->nonce == NONCE, "store id and nonce reached the library, in the child");
	CHECK(ks_seen->flags == (HSM_SVC_KEY_STORE_FLAGS_LOAD | HSM_SVC_KEY_STORE_FLAGS_STRICT_OPERATION |
				 HSM_SVC_KEY_STORE_FLAGS_MONOTONIC),
	      "key store opened LOAD|STRICT_OPERATION|MONOTONIC");
	CHECK((ks_seen->flags & HSM_SVC_KEY_STORE_FLAGS_CREATE) == 0, "key store never CREATE");
	CHECK(fake.sign_calls == 1, "one sign call");
	CHECK(ks_seen->scrubs >= 1 && ks_seen->scrub_bytes >= 4096, "the child scrubs its stack after the key store open");

	/* Generate: HSM_NO_ERROR cannot show the counter advanced: refused, and
	 * no key handle is released without the counter acknowledgement. */
	begin(&x, &c, &nonce, true);
	CHECK(ele_generate_key(&c, P256, &id, &st) != 0 && st == ELE_COMMITTED_UNPROTECTED && id == 0,
	      "generate: not rollback-protected, refused, no key handle");
	CHECK(one_child(seq_gen, NSEQ(seq_gen)), "generate: all vendor calls in one child pid, none in the parent");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after generate");
	CHECK(fake.gen_flags == (HSM_OP_KEY_GENERATION_FLAGS_STRICT_OPERATION | HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER),
	      "generate sends STRICT_OPERATION and MONOTONIC_COUNTER only");
	CHECK(fake.gen_key_type == HSM_KEY_TYPE_ECC_NIST, "generate asks for an ECC NIST key");
	CHECK(fake.gen_usage == (uint32_t)HSM_KEY_USAGE_SIGN_HASH,
	      "the persistent generate keeps the digest-signing usage (plan 764 slice 1: usage unchanged)");
	CHECK(fake.gen_lifetime == (uint32_t)HSM_SE_KEY_STORAGE_PERSISTENT, "the generated key is persistent");
	CHECK(fake.gen_calls == 1 && fake.gen_bit_key_sz == HSM_KEY_SIZE_ECC_NIST_256 &&
		      fake.gen_permitted_algo == PERMITTED_ALGO_ECDSA_SHA256,
	      "gen ecdsa-p256: the library gets 256 bits and ECDSA with SHA-256");
	ele_hsm_close(&x);

	/* gen ecdsa-p384: the same request but for the size and the algorithm. */
	begin(&x, &c, &nonce, true);
	st = ELE_NOT_COMMITTED;
	id = 0;
	CHECK(ele_generate_key(&c, ele_key_params_find("ecdsa-p384"), &id, &st) != 0 &&
		      st == ELE_COMMITTED_UNPROTECTED && id == 0,
	      "generate P-384: not rollback-protected, refused, no key handle");
	CHECK(one_child(seq_gen, NSEQ(seq_gen)), "generate P-384: all vendor calls in one child pid");
	CHECK(fake.gen_calls == 1 && fake.gen_bit_key_sz == HSM_KEY_SIZE_ECC_NIST_384 &&
		      fake.gen_permitted_algo == PERMITTED_ALGO_ECDSA_SHA384,
	      "gen ecdsa-p384: the library gets 384 bits and ECDSA with SHA-384");
	CHECK(fake.gen_key_type == HSM_KEY_TYPE_ECC_NIST &&
		      fake.gen_flags == (HSM_OP_KEY_GENERATION_FLAGS_STRICT_OPERATION |
					 HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER),
	      "generate P-384: the key type and the flags are unchanged");
	ele_hsm_close(&x);

	/* No key parameter: the backend refuses before any fork or library call. */
	{
		struct ele_ack ack;
		uint32_t kid = 0;

		begin(&x, &c, &nonce, true);
		CHECK(ele_hsm_ops.generate(&x, NULL, c.flags, &kid, &ack) != 0 && fake.calls == 0 &&
			      fake.gen_calls == 0 && kid == 0,
		      "generate without a key parameter: refused, no library call");
		ele_hsm_close(&x);
	}
	/* A key parameter whose algorithm has no request entry: the child sends
	 * no generate, and the outcome is not committed (before the marker). */
	{
		static const struct ele_key_params forged = { "forged", (enum ele_key_alg)99, 521, 132, true };

		begin(&x, &c, &nonce, true);
		st = ELE_ROLLBACK_PROTECTED;
		id = 7;
		CHECK(ele_generate_key(&c, &forged, &id, &st) != 0 && st == ELE_NOT_COMMITTED && id == 0 &&
			      fake.gen_calls == 0,
		      "an algorithm without a request entry: no generate call, not committed, no key id");
		CHECK(nonce == 0, "the parent's nonce buffer is zero after a refused generate");
		ele_hsm_close(&x);
	}
	/* A key parameter no firmware lists (ml-dsa-65): ele_generate_key and
	 * ele_sign refuse it as unsupported before any fork or library call;
	 * the backend's own sign refuses its empty signature length too. */
	{
		const struct ele_key_params *ml = ele_key_params_find("ml-dsa-65");
		uint8_t m[4] = { 1, 2, 3, 4 }, s[128];
		size_t sn = sizeof(s);

		begin(&x, &c, &nonce, true);
		st = ELE_ROLLBACK_PROTECTED;
		id = 7;
		CHECK(ml && !ml->listed && ele_generate_key(&c, ml, &id, &st) == ELE_OP_UNSUPPORTED &&
			      st == ELE_NOT_COMMITTED && id == 0 && fake.calls == 0 && fake.gen_calls == 0,
		      "gen ml-dsa-65: unsupported, no library call, not committed, no key id");
		CHECK(ele_sign(&c, ml, 7, m, sizeof(m), s, &sn) == ELE_OP_UNSUPPORTED && fake.calls == 0 &&
			      fake.sign_calls == 0,
		      "sign ml-dsa-65: unsupported, no library call");
		sn = sizeof(s);
		CHECK(ele_hsm_ops.sign(&x, ml, 7, m, sizeof(m), s, &sn) != 0 && fake.calls == 0 &&
			      fake.sign_calls == 0,
		      "the backend's sign refuses an unlisted parameter before any library call");
		ele_hsm_close(&x);
	}

	/* Generate on a counter warning and on another code. */
	begin(&x, &c, &nonce, true);
	fake.err = HSM_KEY_STORE_COUNTER;
	st = ELE_NOT_COMMITTED;
	id = 0;
	CHECK(ele_generate_key(&c, P256, &id, &st) != 0 && st == ELE_OUTCOME_UNKNOWN && id == 0,
	      "HSM_KEY_STORE_COUNTER on generate after the marker: unknown outcome, no key id claimed");
	ele_hsm_close(&x);
	begin(&x, &c, &nonce, true);
	fake.err = OTHER_ERR;
	st = ELE_NOT_COMMITTED;
	id = 0;
	CHECK(ele_generate_key(&c, P256, &id, &st) != 0 && st == ELE_OUTCOME_UNKNOWN && id == 0,
	      "other code on generate after the started marker: unknown outcome");
	ele_hsm_close(&x);
	/* HSM_NO_ERROR with the key id left at the zero sentinel names no key. */
	begin(&x, &c, &nonce, true);
	fake.err = HSM_NO_ERROR;
	setenv("ELE_FAKE_ID_ZERO", "1", 1);
	st = ELE_NOT_COMMITTED;
	id = 0;
	CHECK(ele_generate_key(&c, P256, &id, &st) != 0 && st == ELE_OUTCOME_UNKNOWN && id == 0,
	      "HSM_NO_ERROR with key id zero on generate: unknown outcome, no key id claimed");
	unsetenv("ELE_FAKE_ID_ZERO");
	ele_hsm_close(&x);

	/* The split comes from the device, read in the child before the key
	 * store opens. Not configured (no ELE HSM words), a failed read, or a
	 * read whose reply carries a warning rating (HSM_NO_ERROR with words):
	 * the generate is refused before any update; the session is closed. */
	{
		static const char *const seq_nosplit[] = { "open_session", "dev_mono_counter", "close_session" };
		static const uint32_t modes[] = { 1, 2, 3 };
		size_t k;

		for (k = 0; k < sizeof(modes) / sizeof(modes[0]); k++) {
			char msg[96];

			begin(&x, &c, &nonce, true);
			fake.split_mode = modes[k];
			id = 0;
			st = ELE_NOT_COMMITTED;
			snprintf(msg, sizeof(msg), "split mode %u: generate refused, no key store, no generate",
				 (unsigned)modes[k]);
			CHECK(ele_generate_key(&c, P256, &id, &st) != 0 && id == 0 && st == ELE_NOT_COMMITTED &&
				      fake.gen_calls == 0 && ks_seen->calls == 0,
			      msg);
			snprintf(msg, sizeof(msg), "split mode %u: open session, split read, close session, one child",
				 (unsigned)modes[k]);
			CHECK(one_child(seq_nosplit, NSEQ(seq_nosplit)), msg);
			CHECK(nonce == 0, "the parent's nonce buffer is zero after a refused generate");
			ele_hsm_close(&x);
		}
	}
	/* The operator's assertion alone cannot mark the split configured. */
	{
		struct ele_ack ack;
		uint32_t kid = 0;

		begin(&x, &c, &nonce, false);
		x.operator_split_asserted = true;
		CHECK(ele_hsm_ops.generate(&x, P256, c.flags, &kid, &ack) != 0 && fake.gen_calls == 0 && kid == 0,
		      "operator assertion alone, device not configured: generate refused, no generate call");
		ele_hsm_close(&x);
	}
	/* Device configured: a delete reports split_configured from the read;
	 * device not configured: the delete runs and reports it false. */
	{
		struct ele_ack ack;

		begin(&x, &c, &nonce, true);
		memset(&ack, 0, sizeof(ack));
		CHECK(ele_hsm_ops.del(&x, c.flags, 7, &ack) == 0 && ack.split_configured && fake.mc_calls == 1,
		      "device configured: delete reports split_configured");
		ele_hsm_close(&x);
		begin(&x, &c, &nonce, false);
		x.operator_split_asserted = true;
		memset(&ack, 0xff, sizeof(ack));
		CHECK(ele_hsm_ops.del(&x, c.flags, 7, &ack) == 0 && !ack.split_configured && fake.del_calls == 1,
		      "device not configured (operator asserted): delete reports split_configured false");
		ele_hsm_close(&x);
		begin(&x, &c, &nonce, true);
		fake.split_mode = 2;
		memset(&ack, 0xff, sizeof(ack));
		CHECK(ele_hsm_ops.del(&x, c.flags, 7, &ack) == 0 && !ack.split_configured,
		      "split read fails: delete reports split_configured false");
		CHECK(fake.mc_nonzero == 0, "the split read carried no nonzero argument");
		ele_hsm_close(&x);
		begin(&x, &c, &nonce, true);
		fake.split_mode = 3;
		memset(&ack, 0xff, sizeof(ack));
		CHECK(ele_hsm_ops.del(&x, c.flags, 7, &ack) == 0 && !ack.split_configured && fake.del_calls == 1,
		      "split read with a warning rating: delete reports split_configured false");
		ele_hsm_close(&x);
	}
	/* No operation ran: close erases the nonce. */
	begin(&x, &c, &nonce, true);
	ele_hsm_close(&x);
	CHECK(nonce == 0, "the nonce is erased by close when no operation ran");

	/* Delete: the strict flag only; never rollback-protected. */
	begin(&x, &c, &nonce, true);
	st = ELE_NOT_COMMITTED;
	CHECK(ele_delete_key(&c, 7, &st) != 0 && st == ELE_COMMITTED_UNPROTECTED,
	      "delete: fails closed, never rollback-protected");
	CHECK(one_child(seq_del, NSEQ(seq_del)), "delete: all vendor calls in one child pid, none in the parent");
	CHECK(fake.del_flags == HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION && fake.del_key == 7, "delete sends STRICT_OPERATION only");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after delete");
	ele_hsm_close(&x);
	begin(&x, &c, &nonce, true);
	fake.err = HSM_KEY_STORE_COUNTER;
	st = ELE_NOT_COMMITTED;
	CHECK(ele_delete_key(&c, 7, &st) != 0 && st == ELE_OUTCOME_UNKNOWN,
	      "HSM_KEY_STORE_COUNTER on delete after the marker: unknown outcome");
	ele_hsm_close(&x);
	begin(&x, &c, &nonce, true);
	fake.err = OTHER_ERR;
	st = ELE_NOT_COMMITTED;
	CHECK(ele_delete_key(&c, 7, &st) != 0 && st == ELE_OUTCOME_UNKNOWN,
	      "other code on delete after the started marker: unknown outcome");
	ele_hsm_close(&x);

	/* One operation per open: the nonce is spent, a second operation fails. */
	begin(&x, &c, &nonce, true);
	n = sizeof(sig);
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) == 0, "first operation");
	fake.calls = 0;
	n = sizeof(sig);
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0 && fake.calls == 0,
	      "a second operation on the same open fails without any library call");
	ele_hsm_close(&x);

	/* A buffer under 64 bytes is refused before any fork. */
	begin(&x, &c, &nonce, true);
	n = 63;
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0 && fake.calls == 0, "short buffer refused before the call");
	ele_hsm_close(&x);
}

static void wrong_length(void)
{
	static const uint32_t bad[] = { 0, 32, 63, 65, 72 };
	uint8_t sig[128];
	uint32_t nonce;
	size_t k, i, n;

	for (k = 0; k < sizeof(bad) / sizeof(bad[0]); k++) {
		struct ele_hsm_ctx x;
		struct ele_client c;
		int clean = 1;

		begin(&x, &c, &nonce, true);
		fake.sign_exp_set = true;
		fake.sign_exp_size = bad[k];
		memset(sig, 0xaa, sizeof(sig));
		n = sizeof(sig);
		CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0, "a length other than 64 is refused");
		for (i = 0; i < sizeof(sig); i++)
			if (sig[i] != 0)
				clean = 0;
		CHECK(clean, "no signature bytes are left in the caller's buffer after a refused length");
		CHECK(nonce == 0, "the parent's nonce buffer is zero after a refused length");
		ele_hsm_close(&x);
	}
}

/* Sign takes the key parameter: the scheme and the size come from it. */
static void sign_params(void)
{
	const struct ele_key_params *p384 = ele_key_params_find("ecdsa-p384");
	uint8_t sig[128];
	uint32_t nonce;
	size_t i, n;
	int ok;

	/* P-256 is unchanged: SHA-256 scheme, 64 bytes. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		n = sizeof(sig);
		CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) == 0 && n == 64 &&
			      fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA256,
		      "sign ecdsa-p256: the library gets ECDSA with SHA-256, 64 bytes back");
		ele_hsm_close(&x);
	}
	/* P-384 on a P-384 key: SHA-384 scheme, 96 known bytes. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		setenv("ELE_FAKE_KEY_PARAMS", "ecdsa-p384", 1);
		begin(&x, &c, &nonce, true);
		memset(sig, 0xaa, sizeof(sig));
		n = sizeof(sig);
		CHECK(ele_sign(&c, p384, 7, (const uint8_t *)"m", 1, sig, &n) == 0 && n == 96 &&
			      fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA384,
		      "sign ecdsa-p384: the library gets ECDSA with SHA-384, 96 bytes back");
		ok = 1;
		for (i = 0; i < 96; i++)
			if (sig[i] != (uint8_t)(3 * i + 1))
				ok = 0;
		CHECK(ok, "the 96 signature bytes reach the parent unchanged");
		CHECK(nonce == 0, "the parent's nonce buffer is zero after a P-384 sign");
		ele_hsm_close(&x);
	}
	/* A 64-byte (or any other) reply to a P-384 request is refused, the
	 * caller's buffer zeroed. */
	{
		static const uint32_t bad[] = { 64, 0, 95, 97, 128 };
		size_t k;

		for (k = 0; k < sizeof(bad) / sizeof(bad[0]); k++) {
			struct ele_hsm_ctx x;
			struct ele_client c;

			begin(&x, &c, &nonce, true);
			fake.sign_exp_set = true;
			fake.sign_exp_size = bad[k];
			memset(sig, 0xaa, sizeof(sig));
			n = sizeof(sig);
			CHECK(ele_sign(&c, p384, 7, (const uint8_t *)"m", 1, sig, &n) != 0,
			      "a P-384 reply of a length other than 96 is refused");
			ok = 1;
			for (i = 0; i < sizeof(sig); i++)
				if (sig[i] != 0)
					ok = 0;
			CHECK(ok, "no signature bytes are left in the caller's buffer after a refused P-384 reply");
			CHECK(nonce == 0, "the parent's nonce buffer is zero after a refused P-384 reply");
			ele_hsm_close(&x);
		}
	}
	/* A buffer under 96 bytes for P-384 is refused before any fork. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		n = 95;
		CHECK(ele_sign(&c, p384, 7, (const uint8_t *)"m", 1, sig, &n) != 0 && fake.calls == 0,
		      "a P-384 sign into a 95-byte buffer is refused before the call");
		ele_hsm_close(&x);
	}
	/* The double refuses a scheme other than the key's: P-256 on the P-384
	 * key, then P-384 on a P-256 key. Both fail with the buffer zeroed. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		memset(sig, 0xaa, sizeof(sig));
		n = sizeof(sig);
		CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0 &&
			      fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA256,
		      "sign ecdsa-p256 on a P-384 key is refused");
		ok = 1;
		for (i = 0; i < sizeof(sig); i++)
			if (sig[i] != 0)
				ok = 0;
		CHECK(ok, "no bytes are left in the caller's buffer after a refused scheme");
		ele_hsm_close(&x);
		unsetenv("ELE_FAKE_KEY_PARAMS");

		begin(&x, &c, &nonce, true);
		n = sizeof(sig);
		CHECK(ele_sign(&c, p384, 7, (const uint8_t *)"m", 1, sig, &n) != 0 &&
			      fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA384,
		      "sign ecdsa-p384 on a P-256 key is refused");
		ele_hsm_close(&x);
	}
	/* No key parameter: refused before any fork or library call. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		n = sizeof(sig);
		CHECK(ele_hsm_ops.sign(&x, NULL, 7, (const uint8_t *)"m", 1, sig, &n) != 0 && fake.calls == 0,
		      "sign without a key parameter: refused, no library call");
		ele_hsm_close(&x);
	}
}

/* The child can die or lie: every such outcome fails the operation, and the
 * parent's nonce buffer is zero regardless. */
static void child_failures(void)
{
	static const struct {
		const char *what;
		uint32_t mode;
		size_t short_len;
		bool after;	/* the child reported "started" before it failed */
	} cases[] = {
		/* Before the started marker: a plain failure. */
		{ "a child killed by a signal before the update", 1, 0, false },
		{ "a child that exits nonzero before the update", 2, 0, false },
		/* After it: the update may have run, so a generate or a delete is
		 * an unknown outcome (a sign is not an update). */
		{ "a child killed by a signal in the update", 3, 0, true },
		{ "a child that exits nonzero in the update", 4, 0, true },
		{ "a short result (1 byte)", 0, 1, true },
		{ "a short result (7 bytes)", 0, 7, true },
		{ "a short result (79 bytes)", 0, 79, true },
	};
	size_t k, o;

	for (k = 0; k < sizeof(cases) / sizeof(cases[0]); k++) {
		for (o = 0; o < 3; o++) {
			static const char *const opn[] = { "sign", "generate", "delete" };
			struct ele_hsm_ctx x;
			struct ele_client c;
			enum ele_commit st = ELE_NOT_COMMITTED;
			uint8_t sig[64];
			uint32_t nonce, id = 0;
			size_t n = sizeof(sig);
			int rc;
			char msg[96];

			if (o == 0 && cases[k].mode >= 3)
				continue;	/* the update-call faults only reach generate and delete */
			begin(&x, &c, &nonce, true);
			fake.ks_mode = cases[k].mode;
			ele_hsm_result_len_override = cases[k].short_len;
			if (o == 0)
				rc = ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n);
			else if (o == 1)
				rc = ele_generate_key(&c, P256, &id, &st);
			else
				rc = ele_delete_key(&c, 7, &st);
			ele_hsm_result_len_override = 0;
			snprintf(msg, sizeof(msg), "%s fails closed on %s", opn[o], cases[k].what);
			CHECK(rc != 0 && id == 0 &&
				      st == (cases[k].after && o != 0 ? ELE_OUTCOME_UNKNOWN : ELE_NOT_COMMITTED),
			      msg);
			snprintf(msg, sizeof(msg), "%s: the parent's nonce buffer is zero after %s", opn[o], cases[k].what);
			CHECK(nonce == 0, msg);
			ele_hsm_close(&x);
		}
	}
}

/* A refusal by the library at the session or the key store fails the
 * operation; the nonce copies are zero in the parent and in the child. */
static void nonce_erasure(void)
{
	struct ele_hsm_ctx x;
	struct ele_client c;
	uint8_t sig[64];
	uint32_t nonce;
	size_t n = sizeof(sig);

	ele_hsm_wipe_hook = wipe_hook;
	begin(&x, &c, &nonce, true);
	CHECK(nonce == NONCE, "the slot still holds the nonce until the operation forks");
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) == 0, "sign for the erasure test");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after a successful operation");
	CHECK(ks_seen->hook_calls == 1 && ks_seen->hook_nonzero == 0,
	      "the child's authentication_nonce copy is zero after a successful open");
	ele_hsm_close(&x);

	begin(&x, &c, &nonce, true);
	fake.ks_err = OTHER_ERR;
	n = sizeof(sig);
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0, "the operation fails when the key store refuses");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after a failed key store open");
	CHECK(ks_seen->hook_calls == 1 && ks_seen->hook_nonzero == 0,
	      "the child's authentication_nonce copy is zero after a failed key store open");
	CHECK(fake.calls == 3 && strncmp(fake.call_name[2], "close_session", 15) == 0,
	      "after a refused key store the child closes the session and nothing else");
	ele_hsm_close(&x);

	begin(&x, &c, &nonce, true);
	fake.session_err = OTHER_ERR;
	n = sizeof(sig);
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0, "the operation fails when the session does not open");
	CHECK(nonce == 0, "nonce zero after a failed session open");
	CHECK(ks_seen->calls == 0, "the key store is never reached without a session");
	CHECK(ks_seen->scrubs >= 1, "the stack is scrubbed after a failed session open");
	ele_hsm_close(&x);
	ele_hsm_wipe_hook = NULL;
}

/* mlockall fails: nothing is opened and the library never sees the nonce. */
static void lock_failures(void)
{
	struct ele_hsm_ctx x;
	struct ele_client c;
	uint8_t sig[64];
	uint32_t nonce;
	size_t n = sizeof(sig);

	ele_hsm_lockall_override = lock_fails;
	reset();
	nonce = NONCE;
	CHECK(ele_hsm_open(&x, 5, &nonce) == ELE_HSM_OPEN_NOLOCK, "open refused when the process cannot be locked");
	CHECK(nonce == 0 && ks_seen->nonce == 0 && fake.calls == 0, "the nonce is erased and never reached the library");

	/* The lock holds in the parent but fails in the child: the operation fails. */
	ele_hsm_lockall_override = lock_ok;
	begin(&x, &c, &nonce, true);
	ele_hsm_lockall_override = lock_fails;
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0 && fake.calls == 0,
	      "a child that cannot lock its memory fails closed before any library call");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after a child lock failure");
	ele_hsm_lockall_override = lock_ok;
	ele_hsm_close(&x);

	/* The real mlockall with a zero limit, in a child so the limit stays there. */
	{
		pid_t pid;
		int status = 0;

		fflush(stdout);
		pid = fork();
		if (pid == 0) {
			struct rlimit rl = { 0, 0 };
			uint32_t nn = NONCE;

			ele_hsm_lockall_override = NULL;
			if (setrlimit(RLIMIT_MEMLOCK, &rl) != 0)
				_exit(77);
			reset();
			if (ele_hsm_open(&x, 5, &nn) == 0)
				_exit(77); /* lock is not limited here */
			_exit(nn == 0 && ks_seen->nonce == 0 ? 0 : 1);
		}
		CHECK(pid > 0 && waitpid(pid, &status, 0) == pid && WIFEXITED(status), "mlock child ran");
		if (WIFEXITED(status) && WEXITSTATUS(status) == 77)
			printf("skip: memory locking is not limited for this user\n");
		else
			CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "open fails closed when the memory cannot be locked");
	}
}

static void event_hook(const char *e)
{
	uint32_t i = __atomic_fetch_add(&ks_seen->ev_n, 1, __ATOMIC_SEQ_CST);

	if (i < 8)
		snprintf(ks_seen->ev[i], sizeof(ks_seen->ev[i]), "%s", e);
}

/* The credential reaches the child only after the child reports it is locked. */
static void nonce_order(void)
{
	struct ele_hsm_ctx x;
	struct ele_client c;
	uint8_t sig[64];
	uint32_t nonce;
	size_t n = sizeof(sig);

	ele_hsm_event_hook = event_hook;
	begin(&x, &c, &nonce, true);
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) == 0, "sign for the ordering test");
	CHECK(ks_seen->ev_n == 3 && strcmp(ks_seen->ev[0], "child_locked") == 0 &&
		      strcmp(ks_seen->ev[1], "nonce_sending") == 0 && strcmp(ks_seen->ev[2], "nonce_received") == 0,
	      "event order: child locked, parent sends the nonce, child receives it");
	CHECK(nonce == 0 && ks_seen->nonce == NONCE, "the nonce reached the library and the parent's slot is zero");
	ele_hsm_close(&x);

	/* A child that cannot lock reports nothing: no send, no receive, no library call. */
	ele_hsm_lockall_override = lock_ok;
	begin(&x, &c, &nonce, true);
	ele_hsm_lockall_override = lock_fails;
	n = sizeof(sig);
	CHECK(ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n) != 0, "a child that cannot lock fails the operation");
	CHECK(ks_seen->ev_n == 0 && fake.calls == 0 && ks_seen->nonce == 0,
	      "the nonce is never sent to a child that did not lock, and never reached the library");
	CHECK(nonce == 0, "the parent's slot is zero after the refused send");
	ele_hsm_lockall_override = lock_ok;
	ele_hsm_close(&x);
	ele_hsm_event_hook = NULL;
}

/* TENANT ASK 5, fail closed: through the shipped backend no generate or delete
 * returns success or reports ELE_ROLLBACK_PROTECTED, for any vendor return code,
 * before and after the started marker. */
static void fail_closed_default(void)
{
	static const uint32_t codes[] = { HSM_NO_ERROR, HSM_KEY_STORE_COUNTER, HSM_NVM_ERROR, HSM_GENERAL_ERROR,
					  OTHER_ERR };
	/* ks_mode 0: the update runs (after the marker); 1, 2: the child dies before it. */
	static const uint32_t modes[] = { 0, 1, 2 };
	size_t k, m, o;

	for (k = 0; k < sizeof(codes) / sizeof(codes[0]); k++) {
		for (m = 0; m < sizeof(modes) / sizeof(modes[0]); m++) {
			for (o = 0; o < 2; o++) {
				struct ele_hsm_ctx x;
				struct ele_client c;
				enum ele_commit st = ELE_NOT_COMMITTED;
				uint32_t nonce, id = 0;
				int rc;
				char msg[96];

				begin(&x, &c, &nonce, true);
				fake.err = codes[k];
				fake.ks_mode = modes[m];
				rc = o == 0 ? ele_generate_key(&c, P256, &id, &st) : ele_delete_key(&c, 7, &st);
				snprintf(msg, sizeof(msg), "%s code 0x%x mode %u: never success, never protected",
					 o == 0 ? "generate" : "delete", (unsigned)codes[k], (unsigned)modes[m]);
				CHECK(rc != 0 && st != ELE_ROLLBACK_PROTECTED, msg);
				/* The backend's own acknowledgement is never set. */
				{
					struct ele_ack ack = { .strict_acked = false, .counter_acked = true };
					uint32_t kid = 0, n2;
					int orc;
					/* A generate or a delete reports success when the update ran
					 * (mode 0) and the library returned no error. The refusal of a
					 * generate is the client's, covered by the check above. */
					bool expect_ok = codes[k] == HSM_NO_ERROR && modes[m] == 0;

					/* The client operation above consumed the context (one
					 * operation per open): open a fresh one so the direct
					 * backend call reaches the fake. begin() resets the fake,
					 * so set its code and mode after it. */
					ele_hsm_close(&x);
					begin(&x, &c, &n2, true);
					fake.err = codes[k];
					fake.ks_mode = modes[m];
					/* ack starts "true": a path that reports success must
					 * overwrite it with false. */
					if (o == 0)
						orc = ele_hsm_ops.generate(&x, P256, c.flags, &kid, &ack);
					else
						orc = ele_hsm_ops.del(&x, c.flags, 7, &ack);
					snprintf(msg, sizeof(msg), "%s code 0x%x mode %u: backend result",
						 o == 0 ? "generate" : "delete", (unsigned)codes[k], (unsigned)modes[m]);
					CHECK((orc == 0) == expect_ok, msg);
					snprintf(msg, sizeof(msg), "%s code 0x%x mode %u: counter_acked stays false",
						 o == 0 ? "generate" : "delete", (unsigned)codes[k], (unsigned)modes[m]);
					CHECK(expect_ok ? !ack.counter_acked : ack.counter_acked, msg);
					if (o == 0 && expect_ok) {
						snprintf(msg, sizeof(msg), "generate code 0x%x mode %u: key id is the fake's",
							 (unsigned)codes[k], (unsigned)modes[m]);
						CHECK(kid == 7, msg);
					}
				}
				ele_hsm_close(&x);
			}
		}
	}
}

/* Fuse safety: whatever the caller passes (operation, request flags, the
 * operator's assertion) and whatever the device reports, the only call that
 * reaches hsm_dev_mono_counter is the all-zero read form, at most once per
 * operation, never on a sign. A nonzero count would program OTP. */
static void read_form_only(void)
{
	static const uint32_t flags[] = { 0, ELE_REQ_STRICT_OPERATION, ELE_REQ_MONOTONIC_COUNTER,
					  ELE_REQ_STRICT_OPERATION | ELE_REQ_MONOTONIC_COUNTER, 0xffffffffu };
	static const uint32_t modes[] = { 0, 1, 2 };
	size_t f, m, o, a;

	for (f = 0; f < sizeof(flags) / sizeof(flags[0]); f++)
		for (m = 0; m < sizeof(modes) / sizeof(modes[0]); m++)
			for (a = 0; a < 2; a++)
				for (o = 0; o < 3; o++) {
					struct ele_hsm_ctx x;
					struct ele_client c;
					struct ele_ack ack;
					uint32_t nonce, kid = 0;
					uint8_t sig[64];
					size_t n = sizeof(sig);
					char msg[112];

					begin(&x, &c, &nonce, true);
					fake.split_mode = modes[m];
					x.operator_split_asserted = a != 0;
					memset(&ack, 0, sizeof(ack));
					if (o == 0)
						(void)ele_hsm_ops.generate(&x, P256, flags[f], &kid, &ack);
					else if (o == 1)
						(void)ele_hsm_ops.del(&x, flags[f], 7, &ack);
					else
						(void)ele_sign(&c, P256, 7, (const uint8_t *)"m", 1, sig, &n);
					snprintf(msg, sizeof(msg),
						 "%s flags 0x%x split mode %u asserted %u: only the read form, %s",
						 o == 0 ? "generate" : o == 1 ? "delete" : "sign", (unsigned)flags[f],
						 (unsigned)modes[m], (unsigned)a, o == 2 ? "no call" : "one call");
					CHECK(fake.mc_nonzero == 0 && fake.mc_calls == (o == 2 ? 0u : 1u), msg);
					ele_hsm_close(&x);
				}
}

/* Device attestation: the session only (no key store, no credential), in one
 * child; the signed information and the 96-byte signature reach the parent;
 * any other length, an error or a bad challenge fails closed. */
static void attest(void)
{
	static const char *const seq_att[] = { "open_session", "dev_attest", "close_session" };
	static const size_t lens[] = { ELE_ATTEST_CHALLENGE_V1, ELE_ATTEST_CHALLENGE_V2 };
	struct ele_attest_resp r;
	uint8_t ch[ELE_ATTEST_CHALLENGE_V2 + 1];
	size_t k, i;

	for (i = 0; i < sizeof(ch); i++)
		ch[i] = (uint8_t)(0x40 + i);

	for (k = 0; k < sizeof(lens) / sizeof(lens[0]); k++) {
		size_t len = lens[k];
		int same = 1;

		reset();
		memset(&r, 0xaa, sizeof(r));
		CHECK(ele_hsm_attest(ch, len, &r) == 0, "attest succeeds");
		CHECK(r.info_len == 272 && r.sig_len == ELE_ATTEST_SIG_LEN, "attest reports 272 info bytes and 96 signature bytes");
		for (i = 0; i + len < r.info_len; i++)
			if (r.info[i] != (uint8_t)(5 * i + 2))
				same = 0;
		CHECK(same && memcmp(r.info + r.info_len - len, ch, len) == 0,
		      "the fake's information bytes and the challenge reach the parent unchanged");
		same = 1;
		for (i = 0; i < ELE_ATTEST_SIG_LEN; i++)
			if (r.sig[i] != (uint8_t)(7 * i + 3))
				same = 0;
		CHECK(same, "the fake's signature bytes reach the parent unchanged");
		CHECK(fake.attest_calls == 1 && fake.attest_ch_len == len && memcmp(fake.attest_ch, ch, len) == 0,
		      "one attest call carrying the challenge and its length");
		CHECK(one_child(seq_att, NSEQ(seq_att)), "attest: open session, attest, close session in one child pid");
		CHECK(ks_seen->calls == 0 && ks_seen->nonce == 0, "attest opens no key store and passes no credential");
		CHECK(fake.mc_calls == 0, "attest reads no counter split");
	}

	/* A challenge of another length is refused before any fork. */
	{
		static const size_t bad[] = { 0, 3, 5, 8, 15, 17 };

		for (k = 0; k < sizeof(bad) / sizeof(bad[0]); k++) {
			reset();
			memset(&r, 0xaa, sizeof(r));
			CHECK(ele_hsm_attest(ch, bad[k], &r) != 0 && fake.calls == 0 && r.info_len == 0 && r.sig_len == 0,
			      "a challenge length other than 4 or 16 is refused before any library call");
		}
		reset();
		CHECK(ele_hsm_attest(NULL, 16, &r) != 0 && fake.calls == 0, "no challenge is refused");
		CHECK(ele_hsm_attest(ch, 16, NULL) != 0 && fake.calls == 0, "no response buffer is refused");
	}

	/* An error, a signature of another length, oversize or empty information. */
	{
		static const struct {
			uint32_t mode;
			const char *what;
		} cases[] = {
			{ 1, "a library error" },
			{ 2, "a 64-byte signature" },
			{ 3, "600 bytes of information" },
			{ 4, "empty information" },
		};

		for (k = 0; k < sizeof(cases) / sizeof(cases[0]); k++) {
			char msg[96];
			int clean = 1;

			reset();
			fake.attest_mode = cases[k].mode;
			memset(&r, 0xaa, sizeof(r));
			snprintf(msg, sizeof(msg), "attest fails closed on %s", cases[k].what);
			CHECK(ele_hsm_attest(ch, 16, &r) != 0 && fake.attest_calls == 1, msg);
			for (i = 0; i < sizeof(r); i++)
				if (((const uint8_t *)&r)[i] != 0)
					clean = 0;
			snprintf(msg, sizeof(msg), "no response bytes are left after %s", cases[k].what);
			CHECK(clean, msg);
			snprintf(msg, sizeof(msg), "%s: the session is closed in the child", cases[k].what);
			CHECK(one_child(seq_att, NSEQ(seq_att)), msg);
		}
	}

	/* The session does not open: no attest call. */
	reset();
	fake.session_err = OTHER_ERR;
	CHECK(ele_hsm_attest(ch, 16, &r) != 0 && fake.attest_calls == 0, "no attest call without a session");

	/* A child that cannot lock its memory fails before any library call. */
	reset();
	ele_hsm_lockall_override = lock_fails;
	CHECK(ele_hsm_attest(ch, 16, &r) != 0 && fake.calls == 0, "attest fails closed when the child cannot lock");
	ele_hsm_lockall_override = lock_ok;
	reset();
}

/* Data storage: put and get each run in one child with the key-store nonce;
 * a put killed after the started marker is an unknown outcome, before it a
 * plain failure; a get whose reported length exceeds the cap returns nothing. */
static void data_storage(void)
{
	static const char *const seq_put[] = { "open_session", "key_store", "open_data_storage", "data_storage",
					       "close_data_storage", "close_key_store", "close_session" };
	static const struct {
		uint32_t mode;
		enum ele_commit want;
		const char *what;
	} kills[] = {
		{ 1, ELE_NOT_COMMITTED, "a put killed before the started marker is a plain failure" },
		{ 2, ELE_NOT_COMMITTED, "a put whose child exits before the started marker is a plain failure" },
		{ 3, ELE_OUTCOME_UNKNOWN, "a put killed after the started marker is an unknown outcome" },
		{ 4, ELE_OUTCOME_UNKNOWN, "a put whose child exits after the started marker is an unknown outcome" },
	};
	struct ele_hsm_ctx x;
	struct ele_client c;
	enum ele_commit st;
	uint32_t nonce;
	uint8_t out[ELE_DATA_MAX];
	size_t n, k, i;
	bool zero;

	begin(&x, &c, &nonce, false);
	st = ELE_ROLLBACK_PROTECTED;
	CHECK(ele_store_data(&c, 11, (const uint8_t *)"a\0b", 3, &st) == 0 && st == ELE_COMMITTED_UNPROTECTED,
	      "put succeeds, committed-not-rollback-protected, with the split not configured");
	CHECK(one_child(seq_put, NSEQ(seq_put)), "put: every vendor call in one child pid, none in the parent");
	CHECK(fake.ds_flags == HSM_OP_DATA_STORAGE_FLAGS_STORE && fake.ds_id == 11 && fake.ds_len == 3 &&
		      memcmp(fake.ds_buf, "a\0b", 3) == 0,
	      "put sends STORE, the id and the bytes");
	CHECK(fake.mc_calls == 0, "put reads no counter split");
	CHECK(nonce == 0 && ks_seen->nonce == NONCE, "put: the nonce reached the key store in the child, parent copy zero");
	ele_hsm_close(&x);

	begin(&x, &c, &nonce, true);
	memcpy(fake.ds_buf, "a\0b", 3);
	fake.ds_len = 3;
	memset(out, 0xaa, sizeof(out));
	n = sizeof(out);
	CHECK(ele_retrieve_data(&c, 11, out, &n) == 0 && n == 3 && memcmp(out, "a\0b", 3) == 0,
	      "get returns the stored bytes");
	CHECK(fake.ds_flags == HSM_OP_DATA_STORAGE_FLAGS_RETRIEVE && fake.ds_id == 11, "get sends RETRIEVE and the id");
	CHECK(fake.calls == NSEQ(seq_put) && fake.call_pid[0] != 0 && fake.call_pid[0] != (uint32_t)getpid(),
	      "get: the vendor calls ran in another pid");
	ele_hsm_close(&x);

	begin(&x, &c, &nonce, true);
	memcpy(fake.ds_buf, "a\0b", 3);
	fake.ds_len = 3;
	fake.ds_mode = 1;
	memset(out, 0xaa, sizeof(out));
	n = sizeof(out);
	CHECK(ele_retrieve_data(&c, 11, out, &n) != 0 && n == 0, "a get reporting more than the cap is refused");
	for (zero = true, i = 0; i < sizeof(out); i++)
		if (out[i])
			zero = false;
	CHECK(zero, "the refused get's buffer is zero");
	CHECK(nonce == 0, "the parent's nonce buffer is zero after a refused get");
	ele_hsm_close(&x);

	for (k = 0; k < sizeof(kills) / sizeof(kills[0]); k++) {
		begin(&x, &c, &nonce, true);
		fake.ks_mode = kills[k].mode;
		st = ELE_ROLLBACK_PROTECTED;
		CHECK(ele_store_data(&c, 11, (const uint8_t *)"x", 1, &st) != 0 && st == kills[k].want, kills[k].what);
		CHECK(nonce == 0, "the parent's nonce buffer is zero after a failed put");
		ele_hsm_close(&x);
	}
}

/* pub: X then Y from hsm_pub_key_recovery, the parameter's size only. */
static void pub_key(void)
{
	static const struct {
		const char *kp, *key;
		size_t want;
	} ok[] = { { "ecdsa-p256", "ecdsa-p256", 64 }, { "ecdsa-p384", "ecdsa-p384", 96 } };
	static const uint32_t bad[] = { 0, 64, 95, 97, 128 };
	const struct ele_key_params *p384 = ele_key_params_find("ecdsa-p384");
	uint8_t out[128];
	uint32_t nonce;
	size_t k, i, n;
	int clean, pattern;

	for (k = 0; k < sizeof(ok) / sizeof(ok[0]); k++) {
		struct ele_hsm_ctx x;
		struct ele_client c;

		setenv("ELE_FAKE_KEY_PARAMS", ok[k].key, 1);
		begin(&x, &c, &nonce, true);
		memset(out, 0xaa, sizeof(out));
		n = sizeof(out);
		CHECK(ele_public_key(&c, ele_key_params_find(ok[k].kp), 9, out, &n) == 0, "pub succeeds");
		CHECK(n == ok[k].want, "pub returns twice the coordinate size");
		pattern = 1;
		for (i = 0; i < ok[k].want; i++)
			if (out[i] != (uint8_t)(9u + 5u * i))
				pattern = 0;
		CHECK(pattern, "pub returns the library's bytes, X then Y");
		CHECK(fake.pub_calls == 1 && fake.pub_key == 9, "one pub_key_recovery call for key 9");
		CHECK(fake.pub_out_size == ok[k].want, "out_key_size is the parameter's size");
		CHECK(fake.gen_calls == 0 && fake.del_calls == 0 && fake.sign_calls == 0, "pub is not an update");
		CHECK(nonce == 0, "the parent's nonce buffer is zero after pub");
		ele_hsm_close(&x);
	}
	/* A reply of another size (a 64-byte reply to a P-384 request among
	 * them) is refused: -1, the output zeroed. */
	for (k = 0; k < sizeof(bad) / sizeof(bad[0]); k++) {
		struct ele_hsm_ctx x;
		struct ele_client c;

		setenv("ELE_FAKE_KEY_PARAMS", "ecdsa-p384", 1);
		begin(&x, &c, &nonce, true);
		fake.pub_exp_set = true;
		fake.pub_exp_size = bad[k];
		memset(out, 0xaa, sizeof(out));
		n = sizeof(out);
		CHECK(ele_public_key(&c, p384, 9, out, &n) == -1, "a pub reply size other than 96 is refused");
		clean = 1;
		for (i = 0; i < sizeof(out); i++)
			if (out[i] != 0)
				clean = 0;
		CHECK(clean && n == 0, "no public key bytes are left after a refused size");
		ele_hsm_close(&x);
	}
	/* A library error: a plain failure (-1, never unknown), output zeroed. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.pub_err = 0x1d;
		memset(out, 0xaa, sizeof(out));
		n = sizeof(out);
		CHECK(ele_public_key(&c, p384, 9, out, &n) == -1, "a pub library error is a plain failure");
		clean = 1;
		for (i = 0; i < sizeof(out); i++)
			if (out[i] != 0)
				clean = 0;
		CHECK(clean, "the output is zeroed after a pub library error");
		ele_hsm_close(&x);
	}
	/* An unlisted parameter makes no call; a short buffer makes none. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		n = sizeof(out);
		CHECK(ele_public_key(&c, ele_key_params_find("ml-dsa-65"), 9, out, &n) == ELE_OP_UNSUPPORTED,
		      "pub ml-dsa-65 is unsupported");
		n = 95;
		CHECK(ele_public_key(&c, p384, 9, out, &n) == -1, "a buffer under 96 bytes is refused");
		CHECK(fake.pub_calls == 0, "no pub_key_recovery call for a refused request");
		ele_hsm_close(&x);
	}
	unsetenv("ELE_FAKE_KEY_PARAMS");
}

/* The K1 probe: one fork, one session, one key store created with neither
 * the strict nor the monotonic flag, a volatile key generated with no flag,
 * signed with and read back, and the store closed once on every path. */
static void probe(void)
{
	static const char *const seq_ok[] = { "open_session", "key_store", "open_key_management", "generate",
					      "close_key_management", "open_sign_gen", "sign", "close_sign_gen",
					      "pub", "close_key_store", "close_session" };
	static const char *const seq_gen_err[] = { "open_session", "key_store", "open_key_management", "generate",
						   "close_key_management", "close_key_store", "close_session" };
	static const char *const seq_sign_err[] = { "open_session", "key_store", "open_key_management", "generate",
						    "close_key_management", "open_sign_gen", "sign", "close_sign_gen",
						    "close_key_store", "close_session" };
	static const char *const seq_pub_err[] = { "open_session", "key_store", "open_key_management", "generate",
						   "close_key_management", "open_sign_gen", "sign", "close_sign_gen",
						   "pub refused", "close_key_store", "close_session" };
	static const char *const seq_ks_err[] = { "open_session", "key_store", "close_session" };
	static const uint8_t msg[] = "k1 probe message";
	const struct ele_key_params *p384 = ele_key_params_find("ecdsa-p384");
	struct ele_probe_out o;
	uint32_t nonce;
	size_t i;
	int pattern;

	/* Its B3 condition unmet (the default, as in every built client): the
	 * probe is refused before any fork, nonce or library call. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		ele_probe_b3_override = 0;
		CHECK(!ele_probe_b3_met(), "the probe's B3 condition is unmet by default");
		begin(&x, &c, &nonce, true);
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == ELE_PROBE_B3_UNMET, "the probe is refused");
		CHECK(ele_hsm_ops.probe(&x, p384, msg, sizeof(msg), &o) == ELE_PROBE_B3_UNMET,
		      "the backend's probe refuses on its own too");
		CHECK(fake.calls == 0 && ks_seen->calls == 0 && fake.gen_calls == 0,
		      "a refused probe opens no session or store and generates nothing");
		CHECK(o.done == 0 && o.key_id == 0, "nothing done");
		ele_hsm_close(&x);
	}
	ele_probe_b3_override = 1;
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, false);
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == 0, "the probe succeeds");
		CHECK(one_child(seq_ok, sizeof(seq_ok) / sizeof(seq_ok[0])),
		      "one child: open, generate, sign, recover, then one key-store close");
		CHECK(ks_seen->calls == 1 && ks_seen->id == 5 && ks_seen->nonce == NONCE, "one key-store open of store 5");
		CHECK(ks_seen->flags == HSM_SVC_KEY_STORE_FLAGS_CREATE, "the probe store is created with no other flag");
		CHECK(!(ks_seen->flags & HSM_SVC_KEY_STORE_FLAGS_STRICT_OPERATION), "no strict flag: nothing written to the NVM");
		CHECK(!(ks_seen->flags & HSM_SVC_KEY_STORE_FLAGS_MONOTONIC), "no monotonic flag: no counter moves");
		CHECK(fake.gen_calls == 1 && fake.gen_flags == 0, "one generate, with neither update flag");
		CHECK(fake.gen_lifetime == (uint32_t)HSM_SE_KEY_STORAGE_VOLATILE, "the probe key is volatile");
		CHECK(fake.gen_bit_key_sz == HSM_KEY_SIZE_ECC_NIST_384, "a P-384 key");
		CHECK(fake.mc_calls == 0, "the probe reads no counter split");
		CHECK(fake.del_calls == 0 && fake.ds_calls == 0, "no delete and no data storage");
		CHECK(fake.sign_calls == 1 && fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA384, "one P-384 sign");
		CHECK(fake.sign_flags == (uint32_t)HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE,
		      "the probe signs the whole message");
		CHECK(fake.gen_usage == (uint32_t)HSM_KEY_USAGE_SIGN_MSG,
		      "the probe key's usage is message signing, the input mode the sign uses");
		CHECK(!(fake.gen_usage & HSM_KEY_USAGE_SIGN_HASH) && fake.sign_usage_refused == 0,
		      "no digest-signing usage; no sign refused for its usage");
		CHECK(fake.pub_calls == 1 && fake.pub_key == 7 && fake.pub_out_size == 96, "one pub of the generated key");
		CHECK(o.done == ELE_PROBE_ALL && o.key_id == 7, "every step done, on key 7");
		CHECK(o.sig_len == 96 && o.pub_len == 96, "96-byte signature and public key");
		pattern = 1;
		for (i = 0; i < 96; i++)
			if (o.sig[i] != (uint8_t)(3u * i + 1u) || o.pub[i] != (uint8_t)(7u + 5u * i))
				pattern = 0;
		CHECK(pattern, "the library's signature and public key bytes");
		CHECK(nonce == 0, "the parent's nonce buffer is zero after the probe");
		ele_hsm_close(&x);
	}
	/* A failed generate: no sign, no pub, the store closed once. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.err = 0x1d;
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1, "a failed generate fails the probe");
		CHECK(one_child(seq_gen_err, sizeof(seq_gen_err) / sizeof(seq_gen_err[0])),
		      "a failed generate closes the store once");
		CHECK(o.done == 0 && o.key_id == 0 && o.sig_len == 0 && o.pub_len == 0, "nothing done after a failed generate");
		ele_hsm_close(&x);
	}
	/* A signature of another length: the key counts, the store closed once. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.sign_exp_set = true;
		fake.sign_exp_size = 64;
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1, "a 64-byte P-384 signature fails the probe");
		CHECK(one_child(seq_sign_err, sizeof(seq_sign_err) / sizeof(seq_sign_err[0])),
		      "a failed sign makes no pub and closes the store once");
		pattern = 1;
		for (i = 0; i < sizeof(o.sig); i++)
			if (o.sig[i] != 0)
				pattern = 0;
		CHECK(o.done == ELE_PROBE_GENERATED && o.key_id == 7 && o.sig_len == 0 && pattern,
		      "only the generate counts; no signature bytes are left");
		ele_hsm_close(&x);
	}
	/* A failed public key recovery: the store closed once. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.pub_err = 0x1d;
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1, "a failed pub fails the probe");
		CHECK(one_child(seq_pub_err, sizeof(seq_pub_err) / sizeof(seq_pub_err[0])),
		      "a failed pub closes the store once");
		CHECK(o.done == (ELE_PROBE_GENERATED | ELE_PROBE_SIGNED) && o.sig_len == 96 && o.pub_len == 0,
		      "generate and sign count, the public key does not");
		ele_hsm_close(&x);
	}
	/* A store that does not open: nothing runs and nothing is closed but
	 * the session. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.ks_err = 0x1d;
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1, "a store that does not open fails the probe");
		CHECK(one_child(seq_ks_err, sizeof(seq_ks_err) / sizeof(seq_ks_err[0])), "only the session is closed");
		CHECK(fake.gen_calls == 0 && o.done == 0, "no generate without the store");
		ele_hsm_close(&x);
	}
	/* Every step succeeds but the store does not close: the store is not
	 * confirmed discarded, so the probe fails; the steps it ran stay. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.ks_close_err = 0x1d;
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1, "a failed store close fails the probe");
		CHECK(one_child(seq_ok, sizeof(seq_ok) / sizeof(seq_ok[0])), "the session is still closed after it");
		CHECK(o.done == ELE_PROBE_ALL && o.sig_len == 96 && o.pub_len == 96,
		      "the steps are reported done; only the close failed");
		ele_hsm_close(&x);
	}
	/* The same when the session does not close. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		fake.session_close_err = 0x1d;
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1, "a failed session close fails the probe");
		CHECK(o.done == ELE_PROBE_ALL, "the steps are reported done; only the close failed");
		ele_hsm_close(&x);
	}
	/* A generate and a sign that do not pair: the double refuses a message
	 * sign on a key whose usage is digest signing, as firmware enforcing
	 * the declared usage would. The probe's own pairing is checked above. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;
		op_generate_key_args_t g;
		op_generate_sign_args_t s;
		uint32_t id = 0;
		uint8_t sig[96];

		begin(&x, &c, &nonce, true);
		memset(&g, 0, sizeof(g));
		g.key_identifier = &id;
		g.key_usage = HSM_KEY_USAGE_SIGN_HASH;
		g.key_lifetime = HSM_SE_KEY_STORAGE_VOLATILE;
		g.permitted_algo = PERMITTED_ALGO_ECDSA_SHA384;
		CHECK(hsm_generate_key(3, &g) == HSM_NO_ERROR, "the double generates a digest-signing key");
		memset(&s, 0, sizeof(s));
		s.key_identifier = id;
		s.signature = sig;
		s.signature_size = sizeof(sig);
		s.scheme_id = (hsm_signature_scheme_id_t)ALGO_ECDSA_SHA384;
		s.flags = HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE;
		CHECK(hsm_generate_signature(4, &s) != HSM_NO_ERROR && fake.sign_usage_refused == 1,
		      "a message sign with a digest-signing key is refused");
		ele_hsm_close(&x);
	}
	/* An unlisted parameter makes no call; one probe per open. */
	{
		struct ele_hsm_ctx x;
		struct ele_client c;

		begin(&x, &c, &nonce, true);
		CHECK(ele_probe(&c, ele_key_params_find("ml-dsa-65"), msg, sizeof(msg), &o) == ELE_OP_UNSUPPORTED,
		      "probe ml-dsa-65 is unsupported");
		CHECK(fake.calls == 0, "no library call for an unlisted parameter");
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == 0, "the probe runs on the open");
		CHECK(ele_probe(&c, p384, msg, sizeof(msg), &o) == -1 && ks_seen->calls == 1, "a second probe on one open is refused");
		ele_hsm_close(&x);
	}
}

int main(void)
{
	/* A unit test cannot count on its host's memory-lock limit: the real
	 * mlockall is exercised in a child with the limit at 0 (lock_failures). */
	ele_hsm_lockall_override = lock_ok;
	ele_hsm_scrub_hook = scrub_hook;

	isolation();
	wrong_length();
	sign_params();
	child_failures();
	nonce_erasure();
	lock_failures();
	nonce_order();
	fail_closed_default();
	read_form_only();
	attest();
	data_storage();
	pub_key();
	probe();
	reset();	/* checks the last test's split reads too */
	if (fails)
		return 1;
	printf("ele_hsm_backend_test: all passed\n");
	return 0;
}
