#define _DEFAULT_SOURCE
/* See ele_hsm_backend.h. PROVISIONAL.
 *
 * The flag and return-code names are the library's own, from hsm_api.h and
 * internal/hsm_key_store.h, hsm_key_generate.h, hsm_delete_key.h, hsm_utils.h
 * at the pinned commit; ele_hsm_consts_check.c asserts their values.
 */
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#include "hsm_api.h"

#include "ele_hsm_backend.h"
#include "ele_secure.h"

#ifdef ELE_TEST
/* Test hooks: they exist only in the test build (-DELE_TEST); the production
 * object has none of these symbols (test/ele_client_make_test.sh checks). */
void (*ele_hsm_wipe_hook)(const void *copy, size_t len);

int (*ele_hsm_lockall_override)(void);
void (*ele_hsm_scrub_hook)(size_t len);
size_t ele_hsm_result_len_override;
void (*ele_hsm_event_hook)(const char *event);
#endif

#ifndef MADV_WIPEONFORK
#define MADV_WIPEONFORK 18
#endif

static void ele_hsm_event(const char *event)
{
#ifdef ELE_TEST
	if (ele_hsm_event_hook)
		ele_hsm_event_hook(event);
#else
	(void)event;
#endif
}

/* The library copies the nonce into its own stack buffer (process_sab_msg's
 * cmd[MAX_CMD_WORD_SZ = 256] words, plus the response buffer and frames) and
 * does not wipe it. Every vendor call of an operation runs in a child
 * process (run_op), which is what removes the copy. This many bytes of dead stack are also
 * zeroed after the call, in both processes: defence in depth, best effort,
 * and not evidence that the vendor's copy is erased (client.md). */
#define ELE_SCRUB_BYTES 16384u

static int lock_process(void)
{
#ifdef ELE_TEST
	if (ele_hsm_lockall_override)
		return ele_hsm_lockall_override();
#endif
	return mlockall(MCL_CURRENT | MCL_FUTURE);
}

__attribute__((noinline)) static void scrub_stack(void)
{
	volatile unsigned char buf[ELE_SCRUB_BYTES];

	ele_secure_zero((void *)buf, sizeof(buf));
#ifdef ELE_TEST
	if (ele_hsm_scrub_hook)
		ele_hsm_scrub_hook(sizeof(buf));
#endif
}

/* The largest raw r||s signature a key parameter names: 96 bytes (P-384);
 * P-256 is 64. Provisional: the library does not report the length. */
#define ELE_SIG_MAX 96u

/* The request flags of the client, mapped to the library's. */
static uint8_t gen_flags(uint32_t f)
{
	uint8_t o = 0;

	if (f & ELE_REQ_STRICT_OPERATION)
		o |= HSM_OP_KEY_GENERATION_FLAGS_STRICT_OPERATION;
	if (f & ELE_REQ_MONOTONIC_COUNTER)
		o |= HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER;
	return o;
}

/* Fill the acknowledgement from the library's return code. A counter warning
 * (HSM_KEY_STORE_COUNTER) means the update was accepted without the counter
 * advancing: the strict operation is acknowledged, the counter flag is not. */
static bool fill_ack(hsm_err_t err, uint32_t sent, bool split, struct ele_ack *ack)
{
	/* Called only after the started marker. Anything but HSM_NO_ERROR, the
	 * counter warning HSM_KEY_STORE_COUNTER included, is not a result the
	 * client can vouch for: the caller leaves status -1 and the parent
	 * reports an unknown outcome (the update may have been applied). */
	if (err != HSM_NO_ERROR)
		return false;
	ack->strict_acked = (sent & ELE_REQ_STRICT_OPERATION) != 0;
	ack->counter_warning = false;
	/* Fail closed. The pinned library maps a success-tagged response that
	 * carries a warning rating to HSM_NO_ERROR (client.md, contract table),
	 * so HSM_NO_ERROR does not show that the counter advanced. No per-flag
	 * acknowledgement is exposed, so the counter flag is never reported
	 * acknowledged and nothing is reported rollback-protected from here;
	 * a generate is refused and the client releases no key handle.
	 * PROVISIONAL: lifted only by evidence from the board or a library
	 * that exposes the acknowledgement (the owner's call). */
	ack->counter_acked = false;
	ack->split_configured = split;
	return true;
}

/* One CLI operation runs as one unit in one forked child (run_op): open the
 * session, open the key store with the nonce, do the operation, close
 * everything, write this fixed-size result to the parent, _exit. The parent
 * holds no session or key-store handle and calls the vendor library never. */
enum op_kind { OP_GEN = 1, OP_SIGN, OP_DEL, OP_ATTEST, OP_DATA_PUT, OP_DATA_GET, OP_PUB, OP_PROBE };

struct op_req {
	enum op_kind kind;
	uint32_t store_id;
	uint32_t flags;
	enum ele_key_alg key_alg;	/* generate, sign, pub: the key parameter (ele_key_params) */
	uint32_t key_id;
	uint32_t data_id;	/* data storage */
	const uint8_t *msg;	/* sign: the message; put: the data (by pointer) */
	size_t msg_len;
	uint8_t challenge[ELE_ATTEST_CHALLENGE_V2];	/* attest */
	uint16_t challenge_len;
};

struct op_res {
	int32_t status;		/* 0: the operation ran and its answer is valid */
	uint32_t key_id;	/* generate */
	uint32_t sig_len;	/* sign: the length the library reported */
	uint8_t strict_acked, counter_warning, counter_acked, split_configured;
	uint8_t sig[ELE_SIG_MAX];
	uint16_t att_info_len, att_sig_len;	/* attest */
	uint8_t att_info[ELE_ATTEST_INFO_MAX];
	uint8_t att_sig[ELE_ATTEST_SIG_LEN];
	uint32_t data_len;	/* get: the length the library reported */
	uint8_t data[ELE_DATA_MAX];
	uint32_t pub_len;	/* pub: the size the library reported (exp_out_key_size) */
	uint8_t pub[ELE_PUB_MAX];
	uint32_t probe_done;	/* probe: the ELE_PROBE_* steps that succeeded */
	uint8_t probe_closed;	/* probe: 1 when the store and the session both closed */
};

/* The result frame goes through one pipe: keep it within PIPE_BUF. */
_Static_assert(sizeof(struct op_res) <= PIPE_BUF, "struct op_res exceeds PIPE_BUF");

static int run_op(struct ele_hsm_ctx *c, const struct op_req *rq, struct op_res *out);

static void res_ack(struct op_res *r, const struct ele_ack *a)
{
	r->strict_acked = a->strict_acked;
	r->counter_warning = a->counter_warning;
	r->counter_acked = a->counter_acked;
	r->split_configured = a->split_configured;
}

static void ack_from_res(const struct op_res *r, struct ele_ack *a)
{
	a->strict_acked = r->strict_acked != 0;
	a->counter_warning = r->counter_warning != 0;
	a->counter_acked = r->counter_acked != 0;
	a->split_configured = r->split_configured != 0;
}

static int hsm_generate(void *p, const struct ele_key_params *kp, uint32_t flags, uint32_t *key_id,
			struct ele_ack *ack)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	int rc;

	if (!c->open || !kp)
		return -1;
	/* The counter split is not taken from the caller: the operation's child
	 * reads it from the device (read_split) before the key store opens, and
	 * refuses the generate there when it is not configured. */
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_GEN;
	rq.flags = flags;
	rq.key_alg = kp->alg;
	rc = run_op(c, &rq, &r);
	if (rc != 0)
		return rc == ELE_OP_UNKNOWN ? ELE_OP_UNKNOWN : -1;
	ack_from_res(&r, ack);
	*key_id = r.key_id;
	return 0;
}

static int hsm_sign(void *p, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
		    size_t msg_len, uint8_t *sig, size_t *sig_len)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	int rc;

	/* The key parameter names the length (64 for P-256, 96 for P-384 r||s,
	 * provisional); a buffer under it is refused before the call: the
	 * library does not report the size back (see client.md). */
	if (!c->open || !kp || kp->sig_len == 0 || kp->sig_len > ELE_SIG_MAX || msg_len > UINT32_MAX ||
	    *sig_len > UINT16_MAX || *sig_len < kp->sig_len)
		return -1;
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_SIGN;
	rq.key_alg = kp->alg;
	rq.key_id = key_id;
	rq.msg = msg;
	rq.msg_len = msg_len;
	rc = run_op(c, &rq, &r);
	/* The child refuses a length other than the scheme's; the parent checks
	 * again against the parameter and returns nothing on any mismatch. */
	if (rc != 0 || r.sig_len != kp->sig_len) {
		ele_secure_zero(&r, sizeof(r));
		ele_secure_zero(sig, *sig_len);
		return -1;
	}
	memcpy(sig, r.sig, kp->sig_len);
	ele_secure_zero(&r, sizeof(r));
	*sig_len = kp->sig_len;
	return 0;
}

/* The library's delete has HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION and no
 * monotonic-counter flag: only the strict flag is sent, and the counter flag
 * is never acknowledged for a delete (client.md). */
static int hsm_del(void *p, uint32_t flags, uint32_t key_id, struct ele_ack *ack)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	int rc;

	if (!c->open)
		return -1;
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_DEL;
	rq.flags = flags;
	rq.key_id = key_id;
	rc = run_op(c, &rq, &r);
	if (rc != 0)
		return rc == ELE_OP_UNKNOWN ? ELE_OP_UNKNOWN : -1;
	ack_from_res(&r, ack);
	return 0;
}

/* Data storage (RM00284 Rev. 4.5 §3.8): data, never a key. The store call
 * has no strict or counter flag, so flags is not used and no counter is
 * ever acknowledged: the client reports a put as not rollback-protected. */
static int hsm_data_store(void *p, uint32_t flags, uint32_t data_id, const uint8_t *data, size_t len,
			  struct ele_ack *ack)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	int rc;

	(void)flags;
	if (!c->open || !data || len == 0 || len > ELE_DATA_MAX)
		return -1;
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_DATA_PUT;
	rq.data_id = data_id;
	rq.msg = data;
	rq.msg_len = len;
	rc = run_op(c, &rq, &r);
	if (rc != 0)
		return rc == ELE_OP_UNKNOWN ? ELE_OP_UNKNOWN : -1;
	ack_from_res(&r, ack);
	ele_secure_zero(&r, sizeof(r));
	return 0;
}

static int hsm_data_retrieve(void *p, uint32_t data_id, uint8_t *out, size_t *out_len)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	int rc;

	if (!out || !out_len)
		return -1;
	if (!c->open || *out_len == 0) {
		ele_secure_zero(out, *out_len);
		*out_len = 0;
		return -1;
	}
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_DATA_GET;
	rq.data_id = data_id;
	rc = run_op(c, &rq, &r);
	/* The child checks the reported length; the parent checks it again. */
	if (rc != 0 || r.data_len == 0 || r.data_len > ELE_DATA_MAX || r.data_len > *out_len) {
		ele_secure_zero(&r, sizeof(r));
		ele_secure_zero(out, *out_len);
		*out_len = 0;
		return -1;
	}
	memcpy(out, r.data, r.data_len);
	*out_len = r.data_len;
	ele_secure_zero(&r, sizeof(r));
	return 0;
}

static int hsm_pubkey(void *p, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out, size_t *out_len)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	size_t want;
	int rc;

	if (!out || !out_len)
		return -1;
	want = kp && kp->listed ? 2u * (((size_t)kp->bits + 7u) / 8u) : 0;
	if (!c->open || want == 0 || want > ELE_PUB_MAX || *out_len < want) {
		ele_secure_zero(out, *out_len);
		*out_len = 0;
		return -1;
	}
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_PUB;
	rq.key_alg = kp->alg;
	rq.key_id = key_id;
	rc = run_op(c, &rq, &r);
	/* The child refuses a size other than twice the coordinate size; the
	 * parent checks again against the parameter. A read: a failure is a
	 * plain failure, never an unknown outcome. */
	if (rc != 0 || r.pub_len != want) {
		ele_secure_zero(&r, sizeof(r));
		ele_secure_zero(out, *out_len);
		*out_len = 0;
		return -1;
	}
	memcpy(out, r.pub, want);
	*out_len = want;
	ele_secure_zero(&r, sizeof(r));
	return 0;
}

#ifdef ELE_BOARD_VALIDATION
/* The probe exists only in the board-validation client (-DELE_BOARD_VALIDATION):
 * the image's client has no probe and no store-creation path. */
static int hsm_probe(void *p, const struct ele_key_params *kp, const uint8_t *msg, size_t msg_len,
		     struct ele_probe_out *out)
{
	struct ele_hsm_ctx *c = p;
	struct op_req rq;
	struct op_res r;
	size_t pub;
	bool closed;

	if (!out)
		return -1;
	memset(out, 0, sizeof(*out));
	/* Its B3 condition unmet: no fork, no nonce, no session. */
	if (!ele_probe_b3_met())
		return ELE_PROBE_B3_UNMET;
	pub = kp && kp->listed ? 2u * (((size_t)kp->bits + 7u) / 8u) : 0;
	if (!c->open || !kp || kp->sig_len == 0 || kp->sig_len > ELE_SIG_MAX || kp->sig_len > ELE_PROBE_MAX ||
	    pub == 0 || pub > ELE_PUB_MAX || pub > ELE_PROBE_MAX || msg_len > UINT32_MAX)
		return -1;
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_PROBE;
	rq.key_alg = kp->alg;
	rq.msg = msg;
	rq.msg_len = msg_len;
	/* One fork, one session, one store: run_op spends the nonce once. */
	if (run_op(c, &rq, &r) != 0) {
		ele_secure_zero(&r, sizeof(r));
		return -1;
	}
	/* The child checked each length; the parent checks again against the
	 * parameter, and a step counts only after the one before it. */
	if ((r.probe_done & ELE_PROBE_GENERATED) && r.key_id != 0) {
		out->key_id = r.key_id;
		out->done = ELE_PROBE_GENERATED;
	}
	if (out->done && (r.probe_done & ELE_PROBE_SIGNED) && r.sig_len == kp->sig_len) {
		memcpy(out->sig, r.sig, kp->sig_len);
		out->sig_len = kp->sig_len;
		out->done |= ELE_PROBE_SIGNED;
	}
	if ((out->done & ELE_PROBE_SIGNED) && (r.probe_done & ELE_PROBE_PUB) && r.pub_len == pub) {
		memcpy(out->pub, r.pub, pub);
		out->pub_len = pub;
		out->done |= ELE_PROBE_PUB;
	}
	/* Every step done is not enough: a store or session that did not close
	 * is not confirmed discarded, so the probe fails with its steps kept. */
	closed = r.probe_closed == 1;
	ele_secure_zero(&r, sizeof(r));
	return out->done == ELE_PROBE_ALL && closed ? 0 : -1;
}
#endif /* ELE_BOARD_VALIDATION */

#ifdef ELE_BOARD_VALIDATION
const struct ele_ops ele_hsm_ops = { hsm_generate, hsm_sign, hsm_del, hsm_data_store, hsm_data_retrieve, hsm_pubkey,
				     hsm_probe };
#else
const struct ele_ops ele_hsm_ops = { hsm_generate, hsm_sign, hsm_del, hsm_data_store, hsm_data_retrieve, hsm_pubkey,
				     NULL };
#endif

/* The service step of the child: open the service, run the one operation,
 * close the service. res->status stays -1 unless the answer is valid. */
/* The child's stream to the parent is one marker byte, then the result: 'S' is
 * written just before the update call (generate or delete) runs; 'N' goes in
 * front of the result when no update call was started. A parent that sees 'S'
 * and then no complete result cannot tell whether the update took effect. If
 * the marker cannot be written the update is not run. */
#define MARK_STARTED 'S'
#define MARK_NOT_STARTED 'N'
static bool child_started;

static void mark_started(int wfd)
{
	for (;;) {
		ssize_t w = write(wfd, "S", 1);

		if (w < 0 && errno == EINTR)
			continue;
		if (w != 1)
			_exit(4);
		break;
	}
	child_started = true;
}

/* The counter split, read from the device. The pinned library's
 * hsm_dev_mono_counter with a nil configuration (every fuse-word count 0) is a
 * read of the partition already written in OTP; it fails when none exists
 * (include/hsm/internal/hsm_dev_mono_counter.h at the commit in
 * secure-key-handling/ele-lib.lock; client.md). Configured means the read
 * succeeded with no warning rating and gave the ELE HSM at least one fuse
 * word; anything else is not configured (fail closed). That includes a
 * failed read, and a success-tagged reply whose rating the library stores in
 * the warning field while still returning HSM_NO_ERROR with the counts
 * copied. The arguments are zeroed and never set: a nonzero count would
 * write the fuses. */
static bool read_split(hsm_hdl_t sess)
{
	op_dev_mono_counter_args_t a;

	memset(&a, 0, sizeof(a));
	if (hsm_dev_mono_counter(sess, &a) != HSM_NO_ERROR)
		return false;
	return a.warning == 0 && a.ele_hsm_fuse_word != 0;
}

/* Data storage in the child, on the open key store. A put is an update: the
 * started marker goes out just before the store call. A get is a read: its
 * reported length must be 1..ELE_DATA_MAX, else nothing is returned. */
static void op_data(const struct op_req *rq, hsm_hdl_t store, struct op_res *res, int wfd)
{
	open_svc_data_storage_args_t ds;
	op_data_storage_args_t a;
	hsm_hdl_t svc = 0;

	memset(&ds, 0, sizeof(ds));
	if (hsm_open_data_storage_service(store, &ds, &svc) != HSM_NO_ERROR)
		return;
	memset(&a, 0, sizeof(a));
	a.data_id = rq->data_id;
	if (rq->kind == OP_DATA_PUT) {
		a.data = (uint8_t *)rq->msg;
		a.data_size = (uint32_t)rq->msg_len;
		a.flags = HSM_OP_DATA_STORAGE_FLAGS_STORE;
		mark_started(wfd);
		if (hsm_data_storage(svc, &a) == HSM_NO_ERROR)
			res->status = 0;
	} else {
		a.data = res->data;
		a.data_size = ELE_DATA_MAX;
		a.flags = HSM_OP_DATA_STORAGE_FLAGS_RETRIEVE;
		if (hsm_data_storage(svc, &a) == HSM_NO_ERROR && a.exp_output_size > 0 &&
		    a.exp_output_size <= ELE_DATA_MAX) {
			res->data_len = a.exp_output_size;
			res->status = 0;
		} else {
			ele_secure_zero(res->data, sizeof(res->data));
		}
	}
	(void)hsm_close_data_storage_service(svc);
}

/* The generate request's size and permitted algorithm for a key parameter
 * (ele_hsm_consts_check.c pins the values): -1 for an algorithm without an
 * entry, and then nothing is sent. Key type, lifetime and usage do not
 * depend on it. */
static int gen_key_params(enum ele_key_alg alg, op_generate_key_args_t *a)
{
	switch (alg) {
	case ELE_KEY_ECDSA_P256:
		a->bit_key_sz = HSM_KEY_SIZE_ECC_NIST_256;
		a->permitted_algo = PERMITTED_ALGO_ECDSA_SHA256;
		return 0;
	case ELE_KEY_ECDSA_P384:
		a->bit_key_sz = HSM_KEY_SIZE_ECC_NIST_384;
		a->permitted_algo = PERMITTED_ALGO_ECDSA_SHA384;
		return 0;
	}
	return -1;
}

/* The sign scheme and raw r||s length of a key parameter (the scheme names
 * the hash of the key's permitted algorithm, gen_key_params). */
static int sign_key_params(enum ele_key_alg alg, hsm_signature_scheme_id_t *scheme, uint16_t *len)
{
	switch (alg) {
	case ELE_KEY_ECDSA_P256:
		*scheme = (hsm_signature_scheme_id_t)ALGO_ECDSA_SHA256;
		*len = 64u;
		return 0;
	case ELE_KEY_ECDSA_P384:
		*scheme = (hsm_signature_scheme_id_t)ALGO_ECDSA_SHA384;
		*len = 96u;
		return 0;
	}
	return -1;
}

static int pub_key_len(enum ele_key_alg alg, uint16_t *len)
{
	switch (alg) {
	case ELE_KEY_ECDSA_P256:
		*len = 64u;
		return 0;
	case ELE_KEY_ECDSA_P384:
		*len = 96u;
		return 0;
	}
	return -1;
}

static void op_service(const struct op_req *rq, hsm_hdl_t store, bool split, struct op_res *res, int wfd)
{
	hsm_hdl_t svc = 0;
	struct ele_ack ack;

	memset(&ack, 0, sizeof(ack));
	if (rq->kind == OP_DATA_PUT || rq->kind == OP_DATA_GET) {
		op_data(rq, store, res, wfd);
		return;
	}
	if (rq->kind == OP_PUB) {
		op_pub_key_recovery_args_t a;
		uint16_t len;

		/* Twice the coordinate size of the key parameter: 64 for P-256, 96
		 * for P-384. A read: no started marker is written. */
		if (pub_key_len(rq->key_alg, &len) != 0)
			return;
		memset(&a, 0, sizeof(a));
		a.key_identifier = rq->key_id;
		a.out_key = res->pub;
		a.out_key_size = len;
		/* The reply size is exp_out_key_size (sab_key_recovery.c:66); any
		 * size other than the parameter's is refused and nothing returned. */
		if (hsm_pub_key_recovery(store, &a) == HSM_NO_ERROR && a.exp_out_key_size == len) {
			res->pub_len = len;
			res->status = 0;
		} else {
			res->pub_len = a.exp_out_key_size;
			ele_secure_zero(res->pub, sizeof(res->pub));
		}
		return;
	}
	if (rq->kind == OP_SIGN) {
		open_svc_sign_gen_args_t sg;
		op_generate_sign_args_t a;
		hsm_signature_scheme_id_t scheme;
		uint16_t len;

		/* The scheme and the size come from the key parameter; an
		 * algorithm without an entry opens nothing and sends nothing. */
		if (sign_key_params(rq->key_alg, &scheme, &len) != 0)
			return;
		memset(&sg, 0, sizeof(sg));
		if (hsm_open_signature_generation_service(store, &sg, &svc) != HSM_NO_ERROR)
			return;
		memset(&a, 0, sizeof(a));
		a.key_identifier = rq->key_id;
		a.message = (uint8_t *)rq->msg;
		a.message_size = (uint32_t)rq->msg_len;
		a.signature = res->sig;
		a.signature_size = len;
		a.scheme_id = scheme;
		a.flags = HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE;
		/* A successful sign does not update signature_size (sab_sign_gen.c:178);
		 * the response size is exp_signature_size. Any length other than the
		 * scheme's (64 for P-256, 96 for P-384) is refused and nothing is
		 * returned. */
		if (hsm_generate_signature(svc, &a) == HSM_NO_ERROR && a.exp_signature_size == len) {
			res->sig_len = len;
			res->status = 0;
		} else {
			res->sig_len = a.exp_signature_size;
			ele_secure_zero(res->sig, sizeof(res->sig));
		}
		(void)hsm_close_signature_generation_service(svc);
		return;
	} else {
		open_svc_key_management_args_t km;

		memset(&km, 0, sizeof(km));
		if (hsm_open_key_management_service(store, &km, &svc) != HSM_NO_ERROR)
			return;
		if (rq->kind == OP_GEN) {
			op_generate_key_args_t a;
			uint32_t id = 0;
			hsm_err_t err;

			memset(&a, 0, sizeof(a));
			/* The size and the permitted algorithm come from the key
			 * parameter; an algorithm without an entry sends nothing. */
			if (gen_key_params(rq->key_alg, &a) != 0) {
				(void)hsm_close_key_management_service(svc);
				return;
			}
			a.key_identifier = &id;	/* 0: the enclave picks the identifier */
			a.flags = gen_flags(rq->flags);
			/* No plaintext export: HSM_OP_KEY_GENERATION_FLAGS_PLAINTEXT_KEY is never set. */
			a.key_type = HSM_KEY_TYPE_ECC_NIST;
			a.key_group = 0;
			a.key_lifetime = HSM_SE_KEY_STORAGE_PERSISTENT;
			/* The persistent key's type, lifetime and usage are
			 * unchanged by the board-validation work (plan 764, slice
			 * 1): only the probe's volatile key carries SIGN_MSG. */
			a.key_usage = HSM_KEY_USAGE_SIGN_HASH;
			mark_started(wfd);
			err = hsm_generate_key(svc, &a);
			/* A success reply that leaves the identifier at the zero
			 * sentinel names no key: status stays -1 (unknown outcome). */
			if (err == HSM_NO_ERROR && id != 0 && fill_ack(err, rq->flags, split, &ack)) {
				res_ack(res, &ack);
				res->key_id = id;
				res->status = 0;
			}
		} else {
			op_delete_key_args_t a;
			hsm_err_t err;

			memset(&a, 0, sizeof(a));
			a.key_identifier = rq->key_id;
			if (rq->flags & ELE_REQ_STRICT_OPERATION)
				a.flags = HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION;
			mark_started(wfd);
			err = hsm_delete_key(svc, &a);
			if (fill_ack(err, rq->flags & ELE_REQ_STRICT_OPERATION, split, &ack)) {
				res_ack(res, &ack);
				res->status = 0;
			}
		}
		(void)hsm_close_key_management_service(svc);
	}
}

/* The probe (K1): in the one store op_child opened with neither update flag,
 * generate a volatile key, sign the message with it and recover its public
 * key, each step only after the one before it succeeded. status 0 means the
 * probe ran; probe_done names the steps that succeeded. Nothing is persistent
 * and no flag is sent, so no started marker is written: a lost reply is a
 * plain failure. op_child closes the store once, whatever happened here.
 * The message goes to the enclave whole (HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE),
 * so the key is generated with the message-signing usage, HSM_KEY_USAGE_SIGN_MSG
 * (hsm_key.h), not the digest one. */
#ifdef ELE_BOARD_VALIDATION
static void op_probe(const struct op_req *rq, hsm_hdl_t store, struct op_res *res)
{
	open_svc_key_management_args_t km;
	open_svc_sign_gen_args_t sg;
	op_generate_key_args_t g;
	op_generate_sign_args_t s;
	op_pub_key_recovery_args_t a;
	hsm_signature_scheme_id_t scheme;
	hsm_hdl_t svc = 0;
	uint16_t sig_len, pub_len;
	uint32_t id = 0;
	hsm_err_t err;

	res->status = 0;
	memset(&g, 0, sizeof(g));
	if (gen_key_params(rq->key_alg, &g) != 0 || sign_key_params(rq->key_alg, &scheme, &sig_len) != 0 ||
	    pub_key_len(rq->key_alg, &pub_len) != 0)
		return;
	memset(&km, 0, sizeof(km));
	if (hsm_open_key_management_service(store, &km, &svc) != HSM_NO_ERROR)
		return;
	g.key_identifier = &id;	/* 0: the enclave picks the identifier */
	g.flags = 0;		/* neither the strict nor the monotonic flag */
	g.key_type = HSM_KEY_TYPE_ECC_NIST;
	g.key_group = 0;
	g.key_lifetime = HSM_SE_KEY_STORAGE_VOLATILE;
	g.key_usage = HSM_KEY_USAGE_SIGN_MSG;
	err = hsm_generate_key(svc, &g);
	(void)hsm_close_key_management_service(svc);
	if (err != HSM_NO_ERROR || id == 0)
		return;
	res->key_id = id;
	res->probe_done = ELE_PROBE_GENERATED;
	memset(&sg, 0, sizeof(sg));
	if (hsm_open_signature_generation_service(store, &sg, &svc) != HSM_NO_ERROR)
		return;
	memset(&s, 0, sizeof(s));
	s.key_identifier = id;
	s.message = (uint8_t *)rq->msg;
	s.message_size = (uint32_t)rq->msg_len;
	s.signature = res->sig;
	s.signature_size = sig_len;
	s.scheme_id = scheme;
	s.flags = HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE;
	err = hsm_generate_signature(svc, &s);
	(void)hsm_close_signature_generation_service(svc);
	if (err != HSM_NO_ERROR || s.exp_signature_size != sig_len) {
		ele_secure_zero(res->sig, sizeof(res->sig));
		return;
	}
	res->sig_len = sig_len;
	res->probe_done |= ELE_PROBE_SIGNED;
	memset(&a, 0, sizeof(a));
	a.key_identifier = id;
	a.out_key = res->pub;
	a.out_key_size = pub_len;
	if (hsm_pub_key_recovery(store, &a) != HSM_NO_ERROR || a.exp_out_key_size != pub_len) {
		ele_secure_zero(res->pub, sizeof(res->pub));
		return;
	}
	res->pub_len = pub_len;
	res->probe_done |= ELE_PROBE_PUB;
}
#endif /* ELE_BOARD_VALIDATION */

/* The attestation call, in the operation's child, on an open session. The
 * library allocates every output buffer of a successful call; they are copied
 * (the information buffer and the signature only) and freed here. After an
 * error the library may have freed some of them already without clearing the
 * pointers, so nothing is freed: the child exits right after. */
static void op_attest(hsm_hdl_t sess, const struct op_req *rq, struct op_res *res)
{
	op_dev_attest_args_t a;
	uint8_t ch[ELE_ATTEST_CHALLENGE_V2];

	if (rq->challenge_len != ELE_ATTEST_CHALLENGE_V1 && rq->challenge_len != ELE_ATTEST_CHALLENGE_V2)
		return;
	memset(&a, 0, sizeof(a));
	memcpy(ch, rq->challenge, rq->challenge_len);
	a.nounce = ch;
	a.nounce_sz = rq->challenge_len;
	if (hsm_dev_attest(sess, &a) != HSM_NO_ERROR)
		return;
	if (a.info_buf && a.signature && a.info_buf_sz > 0 && a.info_buf_sz <= ELE_ATTEST_INFO_MAX &&
	    a.sign_sz == ELE_ATTEST_SIG_LEN) {
		memcpy(res->att_info, a.info_buf, a.info_buf_sz);
		memcpy(res->att_sig, a.signature, ELE_ATTEST_SIG_LEN);
		res->att_info_len = a.info_buf_sz;
		res->att_sig_len = ELE_ATTEST_SIG_LEN;
		res->status = 0;
	}
	free(a.uid);
	free(a.sha_rom_patch);
	free(a.sha_fw);
	free(a.rsp_nounce);
	free(a.info_buf);
	free(a.signature);
	free(a.oem_srkh);
	free(a.oem_pqc_srkh);
}

/* The whole operation, in the child: session, key store, service, operation,
 * close all, then the fixed-size result to the parent and _exit(). The child
 * owns the only live copy of the credential after the fork: it is
 * non-dumpable and locked, builds the library's arguments in its own memory,
 * erases what it can reach, and leaves with _exit() (no atexit handler, no
 * stdio flush); its pages, the vendor stack included, go when it exits. */
__attribute__((noreturn)) static void op_child(int wfd, int rfd, const struct op_req *rq)
{
	open_session_args_t sa;
	open_svc_key_store_args_t ks;
	struct op_res res;
	size_t n = sizeof(res);
	const unsigned char *p = (const unsigned char *)&res;
	hsm_hdl_t sess = 0, store = 0;
	hsm_err_t err;
	bool split = false;
	uint32_t nonce = 0;
	unsigned char *np = (unsigned char *)&nonce;
	size_t nleft = sizeof(nonce);

	/* The child holds no credential yet (the parent's copy sits in a page that
	 * is zero after the fork). It goes non-dumpable and locks first, says so,
	 * and only then does the parent send the nonce. */
	if (prctl(PR_SET_DUMPABLE, 0) != 0 || lock_process() != 0)
		_exit(3);
	ele_hsm_event("child_locked");
	for (;;) {
		ssize_t w = write(wfd, "L", 1);

		if (w < 0 && errno == EINTR)
			continue;
		if (w != 1)
			_exit(4);
		break;
	}
	while (nleft > 0) {
		ssize_t r = read(rfd, np, nleft);

		if (r < 0 && errno == EINTR)
			continue;
		if (r <= 0) {
			ele_secure_zero(&nonce, sizeof(nonce));
			_exit(5);
		}
		np += r;
		nleft -= (size_t)r;
	}
	close(rfd);
	ele_hsm_event("nonce_received");
	memset(&res, 0, sizeof(res));
	res.status = -1;
	memset(&sa, 0, sizeof(sa));
	if (hsm_open_session(&sa, &sess) != HSM_NO_ERROR) {
		ele_secure_zero(&nonce, sizeof(nonce));
		scrub_stack();
		goto out;
	}
	/* An attestation needs the session only: the key-store nonce it was sent
	 * (zero, see ele_hsm_attest) is dropped and no store is opened. */
	if (rq->kind == OP_ATTEST) {
		ele_secure_zero(&nonce, sizeof(nonce));
		scrub_stack();
		op_attest(sess, rq, &res);
		(void)hsm_close_session(sess);
		goto out;
	}
	/* An update needs the counter split from the device, read before the
	 * key store opens. A generate on a split that is not configured, or
	 * that could not be read, would update the store without rollback
	 * protection and then be refused, leaving an untracked key: it is
	 * refused here, before any update (status -1, not started). A delete
	 * runs and reports what was read. */
	if (rq->kind == OP_GEN || rq->kind == OP_DEL)
		split = read_split(sess);
	if (rq->kind == OP_GEN && !split) {
		ele_secure_zero(&nonce, sizeof(nonce));
		scrub_stack();
		(void)hsm_close_session(sess);
		goto out;
	}
	memset(&ks, 0, sizeof(ks));
	ks.key_store_identifier = rq->store_id;
	ks.authentication_nonce = nonce;
	/* Every operation but the probe loads the store, never creates it; both
	 * update flags are set so the store's updates are strict and counted.
	 * The probe, built only into the board-validation client
	 * (-DELE_BOARD_VALIDATION, never the image's), creates a test store with
	 * neither flag: without the strict flag the store is not written to the
	 * NVM, and without it the monotonic flag moves no counter
	 * (hsm_key_store.h); it lives until the one close below. */
	ks.flags = HSM_SVC_KEY_STORE_FLAGS_LOAD | HSM_SVC_KEY_STORE_FLAGS_STRICT_OPERATION |
		   HSM_SVC_KEY_STORE_FLAGS_MONOTONIC;
#ifdef ELE_BOARD_VALIDATION
	if (rq->kind == OP_PROBE)
		ks.flags = HSM_SVC_KEY_STORE_FLAGS_CREATE;
#endif
	err = hsm_open_key_store_service(sess, &ks, &store);
	ele_secure_zero(&nonce, sizeof(nonce));
	ele_secure_zero(&ks, sizeof(ks));
#ifdef ELE_TEST
	if (ele_hsm_wipe_hook)
		ele_hsm_wipe_hook(&ks, sizeof(ks));
#endif
	scrub_stack();
#ifdef ELE_BOARD_VALIDATION
	/* The probe's store is discarded by its close (hsm_key_store.h): the
	 * probe counts as done only when the store and the session both close. */
	if (rq->kind == OP_PROBE) {
		if (err == HSM_NO_ERROR) {
			op_probe(rq, store, &res);
			res.probe_closed = hsm_close_key_store_service(store) == HSM_NO_ERROR;
		}
		if (hsm_close_session(sess) != HSM_NO_ERROR)
			res.probe_closed = 0;
		goto out;
	}
#endif
	if (err == HSM_NO_ERROR) {
		op_service(rq, store, split, &res, wfd);
		(void)hsm_close_key_store_service(store);
	}
	(void)hsm_close_session(sess);
out:
#ifdef ELE_TEST
	if (ele_hsm_result_len_override && ele_hsm_result_len_override < n)
		n = ele_hsm_result_len_override;
#endif
	if (!child_started) {
		for (;;) {
			ssize_t w = write(wfd, "N", 1);

			if (w < 0 && errno == EINTR)
				continue;
			if (w != 1)
				_exit(4);
			break;
		}
	}
	while (n > 0) {
		ssize_t w = write(wfd, p, n);

		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			_exit(4);
		p += w;
		n -= (size_t)w;
	}
	_exit(0);
}

/* Run one whole operation in a forked child. Returns 0 with the result only
 * when the child exited 0 and sent exactly one fixed-size result with status
 * 0; a signal, a nonzero exit, a short or long result, or any failure to fork
 * or read is a failure. The caller's nonce is erased on every path. */
static int run_op(struct ele_hsm_ctx *c, const struct op_req *rq_in, struct op_res *out)
{
	struct op_req rq = *rq_in;
	struct op_res res;
	unsigned char buf[sizeof(res) + 2], ready = 0;
	bool started = false;
	int lost;
	size_t off = 0, got = 0, ps = (size_t)sysconf(_SC_PAGESIZE), left = sizeof(uint32_t);
	int up[2], down[2], status = 0, rd_ok = 1, sent_ok = 1, rc = -1;
	uint32_t *slot = c->nonce;
	volatile unsigned char *held;
	const unsigned char *hp;
	ssize_t r;
	pid_t pid;

	/* One operation per open: the nonce is spent by the one fork. */
	c->open = false;
	c->nonce = NULL;
	if (!slot)
		return -1;
	rq.store_id = c->store_id;
	/* The parent's copy lives in its own locked page (the process is under
	 * mlockall), marked to be zero in a forked child; the caller's slot is
	 * wiped now. The child therefore inherits no credential at all. */
	held = mmap(NULL, ps, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (held == MAP_FAILED) {
		ele_secure_zero(slot, sizeof(*slot));
		return -1;
	}
	if (madvise((void *)held, ps, MADV_WIPEONFORK) != 0) {
		ele_secure_zero(slot, sizeof(*slot));
		munmap((void *)held, ps);
		return -1;
	}
	memcpy((void *)held, slot, sizeof(*slot));
	ele_secure_zero(slot, sizeof(*slot));
	if (pipe(up) != 0) {
		ele_secure_zero((void *)held, ps);
		munmap((void *)held, ps);
		return -1;
	}
	if (pipe(down) != 0) {
		close(up[0]);
		close(up[1]);
		ele_secure_zero((void *)held, ps);
		munmap((void *)held, ps);
		return -1;
	}
	pid = fork();
	if (pid < 0) {
		close(up[0]);
		close(up[1]);
		close(down[0]);
		close(down[1]);
		ele_secure_zero((void *)held, ps);
		munmap((void *)held, ps);
		return -1;
	}
	if (pid == 0) {
		close(up[0]);
		close(down[1]);
		op_child(up[1], down[0], &rq);
	}
	close(up[1]);
	close(down[0]);
	/* Send the nonce only after the child says it is locked and non-dumpable;
	 * a child that cannot lock exits without a word and gets nothing. */
	do {
		r = read(up[0], &ready, 1);
	} while (r < 0 && errno == EINTR);
	if (r == 1 && ready == 'L') {
		hp = (const unsigned char *)held;
		ele_hsm_event("nonce_sending");
		while (left > 0) {
			ssize_t w = write(down[1], hp, left);

			if (w < 0 && errno == EINTR)
				continue;
			if (w <= 0) {
				sent_ok = 0;
				break;
			}
			hp += w;
			left -= (size_t)w;
		}
	} else {
		sent_ok = 0;
	}
	ele_secure_zero((void *)held, ps);
	munmap((void *)held, ps);
	close(down[1]);
	for (; sent_ok;) {
		r = read(up[0], buf + got, sizeof(buf) - got);
		if (r < 0 && errno == EINTR)
			continue;
		if (r < 0)
			rd_ok = 0;
		if (r <= 0)
			break;
		got += (size_t)r;
		if (got == sizeof(buf))
			break;
	}
	close(up[0]);
	/* The first byte is the child's marker (see mark_started). 'S' means the
	 * update call was started: whatever goes wrong from here on is an unknown
	 * outcome for a generate or a delete, never a plain failure. */
	if (got >= 1 && (buf[0] == MARK_STARTED || buf[0] == MARK_NOT_STARTED)) {
		started = buf[0] == MARK_STARTED;
		off = 1;
	}
	lost = started && rq.kind != OP_SIGN ? ELE_OP_UNKNOWN : -1;
	while (waitpid(pid, &status, 0) < 0) {
		if (errno != EINTR) {
			ele_secure_zero(buf, sizeof(buf));
			return lost;
		}
	}
	if (!sent_ok || !rd_ok || !WIFEXITED(status) || WEXITSTATUS(status) != 0 || got - off != sizeof(res)) {
		ele_secure_zero(buf, sizeof(buf));
		return lost;
	}
	memcpy(&res, buf + off, sizeof(res));
	ele_secure_zero(buf, sizeof(buf));
	if (res.status == 0) {
		*out = res;
		rc = 0;
	} else {
		/* Status -1 or any vendor error after the update call started:
		 * the vendor may report a lost device reply as an error after the
		 * update was applied, so it is unknown, whatever the code. */
		rc = lost;
	}
	ele_secure_zero(&res, sizeof(res));
	return rc;
}

int ele_hsm_open(struct ele_hsm_ctx *c, uint32_t key_store_id, uint32_t *nonce)
{
	memset(c, 0, sizeof(*c));
	if (!nonce)
		return -1;
	/* The library keeps an unwiped stack copy of the nonce; with all memory
	 * locked it can never reach swap. When the lock fails the credential is
	 * never handed over (fail closed). */
	if (lock_process() != 0) {
		ele_secure_zero(nonce, sizeof(*nonce));
		return ELE_HSM_OPEN_NOLOCK;
	}
	/* No vendor call here: the session and the key store are opened, used and
	 * closed by the one forked child of each operation (run_op), so the
	 * library's command buffer holding the nonce lives and dies there. The
	 * context keeps the caller's nonce slot until that fork, which erases it. */
	c->store_id = key_store_id;
	c->nonce = nonce;
	c->open = true;
	return 0;
}

void ele_hsm_close(struct ele_hsm_ctx *c)
{
	/* Nothing to release: the parent holds no vendor handle. An operation
	 * never run leaves the nonce in the caller's slot: erase it. */
	if (c->nonce)
		ele_secure_zero(c->nonce, sizeof(*c->nonce));
	memset(c, 0, sizeof(*c));
}

int ele_hsm_attest(const uint8_t *challenge, size_t challenge_len, struct ele_attest_resp *out)
{
	struct ele_hsm_ctx c;
	struct op_req rq;
	struct op_res r;
	uint32_t none = 0;	/* no credential: the child drops it unused */
	int rc;

	if (!out)
		return -1;
	memset(out, 0, sizeof(*out));
	if (!challenge || (challenge_len != ELE_ATTEST_CHALLENGE_V1 && challenge_len != ELE_ATTEST_CHALLENGE_V2))
		return -1;
	memset(&c, 0, sizeof(c));
	c.nonce = &none;
	c.open = true;
	memset(&rq, 0, sizeof(rq));
	rq.kind = OP_ATTEST;
	memcpy(rq.challenge, challenge, challenge_len);
	rq.challenge_len = (uint16_t)challenge_len;
	memset(&r, 0, sizeof(r));
	rc = run_op(&c, &rq, &r);
	/* The parent checks the child's lengths again before it copies. */
	if (rc != 0 || r.att_info_len == 0 || r.att_info_len > ELE_ATTEST_INFO_MAX ||
	    r.att_sig_len != ELE_ATTEST_SIG_LEN) {
		ele_secure_zero(&r, sizeof(r));
		return -1;
	}
	memcpy(out->info, r.att_info, r.att_info_len);
	memcpy(out->sig, r.att_sig, ELE_ATTEST_SIG_LEN);
	out->info_len = r.att_info_len;
	out->sig_len = ELE_ATTEST_SIG_LEN;
	ele_secure_zero(&r, sizeof(r));
	return 0;
}
