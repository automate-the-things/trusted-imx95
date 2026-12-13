/* See ele_client.h. PROVISIONAL. */
#include "ele_client.h"
#include "ele_secure.h"

#include <string.h>

enum ele_commit ele_classify(uint32_t flags_sent, const struct ele_ack *ack)
{
	bool strict = (flags_sent & ELE_REQ_STRICT_OPERATION) && ack && ack->strict_acked;
	bool counter = (flags_sent & ELE_REQ_MONOTONIC_COUNTER) && ack && ack->counter_acked;

	/* An update counts only after the strict operation is acknowledged. */
	if (!strict)
		return ELE_NOT_COMMITTED;
	if (counter && !ack->counter_warning && ack->split_configured)
		return ELE_ROLLBACK_PROTECTED;
	return ELE_COMMITTED_UNPROTECTED;
}

/* An update succeeds only when every flag sent was acknowledged: a counter
 * warning (accepted, counter not advanced, so the prior blob can be replayed)
 * fails it, as does a missing strict acknowledgement, and a call that sent the
 * counter flag needs rollback-protected (counter acknowledged, split
 * configured). A strict-only send (a delete) needs the strict acknowledgement. */
static bool ele_update_ok(uint32_t flags_sent, const struct ele_ack *ack, enum ele_commit st)
{
	if (st == ELE_NOT_COMMITTED || !ack || ack->counter_warning)
		return false;
	/* Fail closed (owner, Q2 (c)): a generate sent without the counter flag
	 * (strict only) skips the acknowledgement, so it never succeeds. */
	if (!(flags_sent & ELE_REQ_MONOTONIC_COUNTER) || st != ELE_ROLLBACK_PROTECTED)
		return false;
	return true;
}

const char *ele_commit_name(enum ele_commit c)
{
	switch (c) {
	case ELE_NOT_COMMITTED:
		return "not-committed";
	case ELE_COMMITTED_UNPROTECTED:
		return "committed-not-rollback-protected";
	case ELE_ROLLBACK_PROTECTED:
		return "rollback-protected";
	case ELE_OUTCOME_UNKNOWN:
		return "outcome-unknown";
	}
	return "unknown";
}

void ele_client_init(struct ele_client *c, const struct ele_ops *ops, void *ctx)
{
	c->ops = ops;
	c->ctx = ctx;
	c->flags = ELE_REQ_STRICT_OPERATION | ELE_REQ_MONOTONIC_COUNTER;
}

/* An unlisted entry has no algorithm: a value outside enum ele_key_alg, which
 * every backend mapping of the algorithm refuses, should one ever be reached. */
#define ELE_KEY_NO_ALG ((enum ele_key_alg) - 1)

/* The ML-DSA names are known so that a request for one is refused as
 * unsupported (exit 4), not as an unknown name (exit 2): no firmware the
 * client supports lists them, and the entry carries no vendor key type and no
 * size (architecture.md, "Algorithms": a header constant does not show
 * firmware support). */
static const struct ele_key_params ele_key_table[] = {
	{ "ecdsa-p256", ELE_KEY_ECDSA_P256, 256, 64, true },
	{ "ecdsa-p384", ELE_KEY_ECDSA_P384, 384, 96, true },
	{ "ml-dsa-44", ELE_KEY_NO_ALG, 0, 0, false },
	{ "ml-dsa-65", ELE_KEY_NO_ALG, 0, 0, false },
	{ "ml-dsa-87", ELE_KEY_NO_ALG, 0, 0, false },
};

const struct ele_key_params *ele_key_params_find(const char *name)
{
	size_t i;

	if (!name)
		return NULL;
	for (i = 0; i < sizeof(ele_key_table) / sizeof(ele_key_table[0]); i++)
		if (!strcmp(ele_key_table[i].name, name))
			return &ele_key_table[i];
	return NULL;
}

int ele_generate_key(struct ele_client *c, const struct ele_key_params *kp, uint32_t *key_id,
		     enum ele_commit *state)
{
	struct ele_ack ack = { 0 };
	uint32_t id = 0;
	int rc;

	if (!c || !c->ops || !c->ops->generate || !key_id || !state)
		return -1;
	/* A failure must never carry the previous operation's evidence: the
	 * state and the identifier are reset before the backend is called. */
	*state = ELE_NOT_COMMITTED;
	*key_id = 0;
	/* No key parameter, no call: the curve and size are never guessed. */
	if (!kp)
		return -1;
	/* A parameter no firmware lists: refused, nothing sent. */
	if (!kp->listed)
		return ELE_OP_UNSUPPORTED;
	rc = c->ops->generate(c->ctx, kp, c->flags, &id, &ack);
	if (rc == ELE_OP_UNKNOWN) {
		*state = ELE_OUTCOME_UNKNOWN;
		return -1;
	}
	if (rc != 0)
		return -1;
	*state = ele_classify(c->flags, &ack);
	/* The state is kept for the caller's diagnostics even when the call fails. */
	/* No key handle is released unless the counter flag was sent and
	 * acknowledged (fail closed, owner Q2 (c)). With the acknowledgement, a
	 * refused update (a counter warning, no split) still returns the
	 * identifier with the failure so the caller can reconcile or delete it.
	 * 0 is never a returned key. */
	if (*state != ELE_NOT_COMMITTED && (c->flags & ELE_REQ_MONOTONIC_COUNTER) &&
	    ack.counter_acked)
		*key_id = id;
	if (!ele_update_ok(c->flags, &ack, *state))
		return -1;
	return 0;
}

int ele_sign(struct ele_client *c, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
	     size_t msg_len, uint8_t *sig, size_t *sig_len)
{
	if (!c || !c->ops || !c->ops->sign || !kp || !msg || !sig || !sig_len)
		return -1;
	/* A parameter no firmware lists: refused, nothing sent. */
	if (!kp->listed)
		return ELE_OP_UNSUPPORTED;
	return c->ops->sign(c->ctx, kp, key_id, msg, msg_len, sig, sig_len) == 0 ? 0 : -1;
}

int ele_delete_key(struct ele_client *c, uint32_t key_id, enum ele_commit *state)
{
	struct ele_ack ack = { 0 };
	/* The library's delete offers the strict-operation flag only: there is no
	 * monotonic-counter flag on a delete, so the enclave can never acknowledge
	 * both flags for it. Send the strict flag alone and never report a delete
	 * as rollback-protected (client.md, "Fail-closed rule"). */
	uint32_t flags = c ? (c->flags & ELE_REQ_STRICT_OPERATION) : 0;
	int rc;

	if (!c || !c->ops || !c->ops->del || !state)
		return -1;
	*state = ELE_NOT_COMMITTED;	/* never the previous operation's evidence */
	rc = c->ops->del(c->ctx, flags, key_id, &ack);
	if (rc == ELE_OP_UNKNOWN) {
		*state = ELE_OUTCOME_UNKNOWN;
		return -1;
	}
	if (rc != 0)
		return -1;
	*state = ele_classify(flags, &ack);
	/* Fail closed like generate. A delete updates the key store, and the
	 * library can return HSM_NO_ERROR for a success-tagged counter warning,
	 * so a clean return does not show the counter advanced: success needs
	 * the counter acknowledgement itself, with no warning and the split
	 * configured. The library's delete cannot supply it (no counter flag),
	 * so until the owner answers Q2 (the ELE rollback gap) every delete is
	 * refused here, the diagnostic state kept. The strict flag is not what
	 * decides this. */
	if (*state == ELE_NOT_COMMITTED || !ack.counter_acked || ack.counter_warning || !ack.split_configured)
		return -1;
	return 0;
}

/* Data storage. A stored object is data, never a key, and is never reported
 * rollback-protected (plan 380, Q9): a put that the backend reports done is
 * ELE_COMMITTED_UNPROTECTED and succeeds. The data call has no strict or
 * counter flag, so none is sent. */
int ele_store_data(struct ele_client *c, uint32_t data_id, const uint8_t *data, size_t len, enum ele_commit *state)
{
	struct ele_ack ack = { 0 };
	int rc;

	if (!state)
		return -1;
	*state = ELE_NOT_COMMITTED;
	if (!c || !c->ops || !c->ops->data_store || !data || len == 0 || len > ELE_DATA_MAX)
		return -1;
	rc = c->ops->data_store(c->ctx, 0, data_id, data, len, &ack);
	if (rc == ELE_OP_UNKNOWN) {
		*state = ELE_OUTCOME_UNKNOWN;
		return -1;
	}
	if (rc != 0)
		return -1;
	*state = ELE_COMMITTED_UNPROTECTED;
	return 0;
}

int ele_retrieve_data(struct ele_client *c, uint32_t data_id, uint8_t *out, size_t *out_len)
{
	size_t cap, n;

	if (!out || !out_len)
		return -1;
	cap = *out_len;
	n = cap;
	*out_len = 0;
	if (!c || !c->ops || !c->ops->data_retrieve || cap == 0 || cap > ELE_DATA_MAX)
		goto fail;
	if (c->ops->data_retrieve(c->ctx, data_id, out, &n) != 0 || n == 0 || n > cap)
		goto fail;
	*out_len = n;
	return 0;
fail:
	ele_secure_zero(out, cap);
	return -1;
}

size_t ele_pub_len(const struct ele_key_params *kp)
{
	if (!kp || !kp->listed)
		return 0;
	return 2u * (((size_t)kp->bits + 7u) / 8u);
}

int ele_public_key(struct ele_client *c, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out,
		   size_t *out_len)
{
	size_t cap, n, want;
	int rc = -1;

	if (!out || !out_len)
		return -1;
	cap = *out_len;
	*out_len = 0;
	if (!kp)
		goto fail;
	/* A parameter no firmware lists: refused, nothing sent. */
	if (!kp->listed) {
		rc = ELE_OP_UNSUPPORTED;
		goto fail;
	}
	want = ele_pub_len(kp);
	if (!c || !c->ops || !c->ops->pubkey || want == 0 || want > ELE_PUB_MAX || cap < want)
		goto fail;
	n = cap;
	/* Only the parameter's length is accepted: X then Y, no prefix. */
	if (c->ops->pubkey(c->ctx, kp, key_id, out, &n) != 0 || n != want)
		goto fail;
	*out_len = n;
	return 0;
fail:
	ele_secure_zero(out, cap);
	return rc;
}

#ifdef ELE_BOARD_VALIDATION
#ifdef ELE_TEST
int ele_probe_b3_override;
#endif

bool ele_probe_b3_met(void)
{
	/* board-validation.md runs the probe (K1, and B4 with it) only after B3
	 * shows no counter split is configured. No B3 result shows that: the
	 * pinned library reads a split only when one is configured
	 * (hsm_dev_mono_counter.h), and the owner has not said what stands in
	 * for it. Until that answer is in this file, the condition is unmet and
	 * the probe sends nothing. */
#ifdef ELE_TEST
	return ele_probe_b3_override != 0;
#else
	return false;
#endif
}

int ele_probe(struct ele_client *c, const struct ele_key_params *kp, const uint8_t *msg, size_t msg_len,
	      struct ele_probe_out *out)
{
	size_t pub;
	int rc;

	if (!out)
		return -1;
	memset(out, 0, sizeof(*out));
	if (!kp)
		return -1;
	/* A parameter no firmware lists: refused, nothing sent. */
	if (!kp->listed)
		return ELE_OP_UNSUPPORTED;
	/* Its B3 condition unmet: refused, nothing sent. */
	if (!ele_probe_b3_met())
		return ELE_PROBE_B3_UNMET;
	pub = ele_pub_len(kp);
	if (!c || !c->ops || !c->ops->probe || (!msg && msg_len) || kp->sig_len == 0 ||
	    kp->sig_len > ELE_PROBE_MAX || pub == 0 || pub > ELE_PROBE_MAX)
		return -1;
	rc = c->ops->probe(c->ctx, kp, msg, msg_len, out);
	/* Each step counts only after the one before it, at its own length;
	 * what does not count is zeroed. */
	if (!(out->done & ELE_PROBE_GENERATED) || out->key_id == 0)
		out->done = 0;
	if (!(out->done & ELE_PROBE_SIGNED) || out->sig_len != kp->sig_len)
		out->done &= ELE_PROBE_GENERATED;
	if (!(out->done & ELE_PROBE_PUB) || out->pub_len != pub)
		out->done &= ELE_PROBE_GENERATED | ELE_PROBE_SIGNED;
	if (!(out->done & ELE_PROBE_GENERATED))
		out->key_id = 0;
	if (!(out->done & ELE_PROBE_SIGNED)) {
		ele_secure_zero(out->sig, sizeof(out->sig));
		out->sig_len = 0;
	}
	if (!(out->done & ELE_PROBE_PUB)) {
		ele_secure_zero(out->pub, sizeof(out->pub));
		out->pub_len = 0;
	}
	return rc == 0 && out->done == ELE_PROBE_ALL ? 0 : -1;
}
#endif /* ELE_BOARD_VALIDATION */
