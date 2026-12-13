/* Minimal key-store client over the enclave HSM API: key generate, sign,
 * delete (docs/secure-key-handling/client.md): the caller is the Linux A55
 * side (the owner's decision).
 *
 * The client reaches the library through an ops table, so the policy below runs
 * on the host against a stub. Binding the table to the library's real calls is
 * left open (client.md, "What is left open"). No key material crosses this
 * interface: a key is a numeric id, and sign returns a signature only.
 */
#ifndef ELE_CLIENT_H
#define ELE_CLIENT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The two request flags of the rollback rule (owner decision 241; RM00284 section 2.4.2). */
#define ELE_REQ_STRICT_OPERATION 0x1u
#define ELE_REQ_MONOTONIC_COUNTER 0x2u

/* What the enclave reported for one operation. */
struct ele_ack {
	bool strict_acked;	  /* the strict-operation flag was acknowledged */
	bool counter_acked;	  /* the monotonic-counter flag was acknowledged */
	bool counter_warning;	  /* any counter warning (e.g. HSM_KEY_STORE_COUNTER) */
	bool split_configured;	  /* the counter split is configured */
};

/* The outcome of an update or delete, as the policy classifies it. */
enum ele_commit {
	ELE_NOT_COMMITTED = 0,	      /* strict-operation flag missing or not acknowledged */
	ELE_COMMITTED_UNPROTECTED,    /* committed, but not rollback-protected */
	ELE_ROLLBACK_PROTECTED, /* both flags sent and acknowledged, no warning, split set */
	/* The update call may have run, but its result was lost (the child died or
	 * the result was short after it reported "started"). The key store may have
	 * changed: check it before any retry. Never success, never retried here. */
	ELE_OUTCOME_UNKNOWN
};

/* An ops-table call returns this (not -1) for generate or del when the update
 * may have run and its result is lost or is an error. That is every outcome
 * other than verified success once the update call has started (status -1, any
 * vendor error code, a transport error, a short result): the vendor may report
 * a lost device reply as an error after the update was applied.
 * ele_generate_key and ele_delete_key then set *state to ELE_OUTCOME_UNKNOWN
 * and fail (exit 3: the key store may have changed; check it before retrying).
 * ELE_NOT_COMMITTED is only for failures before the started marker. */
#define ELE_OP_UNKNOWN (-2)

/* ele_generate_key and ele_sign return this (not -1) for a key parameter the
 * client holds but no firmware it supports lists (struct ele_key_params,
 * listed false): refused before any ops-table call, so nothing is sent, the
 * state stays ELE_NOT_COMMITTED and the CLI exits 4 (client.md, "Key
 * parameters"). */
#define ELE_OP_UNSUPPORTED (-3)

/* The decision, a pure function: rollback-protected only with both flags sent
 * and acknowledged for this operation, no counter warning and the counter
 * split configured (architecture.md, "Key store rollback protection"). */
enum ele_commit ele_classify(uint32_t flags_sent, const struct ele_ack *ack);
const char *ele_commit_name(enum ele_commit c);

/* The key parameter of a request: curve and size of an enclave device key
 * (docs/secure-key-handling/client.md, "Key parameters"). */
enum ele_key_alg { ELE_KEY_ECDSA_P256, ELE_KEY_ECDSA_P384 };

struct ele_key_params {
	const char *name;    /* the request name: ecdsa-p256, ecdsa-p384 */
	enum ele_key_alg alg;
	uint32_t bits;	     /* the key size in bits: 256, 384 */
	size_t sig_len;	     /* the raw r||s signature length in bytes: 64, 96 */
	bool listed;	     /* a firmware the client supports lists it; false:
			      * the name is known and every request with it is
			      * refused (ELE_OP_UNSUPPORTED), alg, bits and
			      * sig_len carry no value */
};

/* The entry for a request name, or NULL for a name the client does not hold.
 * An entry with listed false is returned too: the caller refuses it. */
const struct ele_key_params *ele_key_params_find(const char *name);

/* The library side. Each call returns 0 or a negative error and fills ack
 * for the update calls. */
/* The probe (K1 of board-validation.md): what one run produced. done holds
 * ELE_PROBE_GENERATED, ELE_PROBE_SIGNED and ELE_PROBE_PUB, in that order:
 * a step runs only after the one before it succeeded. */
#define ELE_PROBE_MAX 96u	/* the largest signature and public key: P-384 */
#define ELE_PROBE_GENERATED 1u
#define ELE_PROBE_SIGNED 2u
#define ELE_PROBE_PUB 4u
#define ELE_PROBE_ALL 7u
struct ele_probe_out {
	unsigned int done;
	uint32_t key_id;	/* ELE_PROBE_GENERATED: the volatile key */
	uint8_t sig[ELE_PROBE_MAX];	/* ELE_PROBE_SIGNED: r||s, kp->sig_len bytes */
	size_t sig_len;
	uint8_t pub[ELE_PROBE_MAX];	/* ELE_PROBE_PUB: X||Y of the same key */
	size_t pub_len;
};

struct ele_ops {
	int (*generate)(void *ctx, const struct ele_key_params *kp, uint32_t flags, uint32_t *key_id,
			struct ele_ack *ack);
	/* kp is the parameter the key was generated with: it names the scheme
	 * and the signature length (kp->sig_len); any other length is refused. */
	int (*sign)(void *ctx, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
		    size_t msg_len, uint8_t *sig, size_t *sig_len);
	int (*del)(void *ctx, uint32_t flags, uint32_t key_id, struct ele_ack *ack);
	/* Data storage (RM00284 Rev. 4.5 §3.8): data only, never a key. */
	int (*data_store)(void *ctx, uint32_t flags, uint32_t data_id, const uint8_t *data, size_t len,
			  struct ele_ack *ack);
	int (*data_retrieve)(void *ctx, uint32_t data_id, uint8_t *out, size_t *out_len);
	/* The public key of key_id (RM00284 Rev. 4.5 §3.21): X then Y, each
	 * coordinate kp->bits / 8 bytes; a read, never an update. On entry
	 * *out_len is the capacity; on success the length written. */
	int (*pubkey)(void *ctx, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out, size_t *out_len);
	/* The probe: in one key-store lifetime, opened with neither the strict
	 * nor the monotonic flag, generate a volatile key of kp, sign msg with
	 * it and recover its public key, then close the store once. 0 only
	 * when out->done is ELE_PROBE_ALL. */
	int (*probe)(void *ctx, const struct ele_key_params *kp, const uint8_t *msg, size_t msg_len,
		     struct ele_probe_out *out);
};

/* The largest data object put or get moves (bytes). */
#define ELE_DATA_MAX 2048u

struct ele_client {
	const struct ele_ops *ops;
	void *ctx;
	uint32_t flags;	/* sent with every update: both flags by default */
};

void ele_client_init(struct ele_client *c, const struct ele_ops *ops, void *ctx);

/* Generate a key in the key store. A failed call or a not-committed update
 * returns -1 and no key id counts. *state is set whenever the call reached
 * the library. No generate succeeds through the shipped backend, which cannot
 * show the counter acknowledgement (fail closed, the owner's decision, client.md).
 * kp is the key parameter (ele_key_params_find); NULL makes no call, and an
 * unlisted kp makes none either and returns ELE_OP_UNSUPPORTED. */
int ele_generate_key(struct ele_client *c, const struct ele_key_params *kp, uint32_t *key_id,
		     enum ele_commit *state);
/* Sign with the key's parameter kp (ele_key_params_find); NULL makes no call,
 * an unlisted kp makes none and returns ELE_OP_UNSUPPORTED. */
int ele_sign(struct ele_client *c, const struct ele_key_params *kp, uint32_t key_id, const uint8_t *msg,
	     size_t msg_len, uint8_t *sig, size_t *sig_len);
/* Delete a key. The library's delete has the strict-operation flag and no
 * monotonic-counter flag, so the counter is never acknowledged and *state is
 * never ELE_ROLLBACK_PROTECTED for a delete. Under the owner's fail-closed rule this
 * therefore always returns failure (nonzero): no delete succeeds through the
 * shipped backend. The operation can still have
 * taken effect on the device while failing the rollback policy: on failure
 * with *state ELE_COMMITTED_UNPROTECTED treat the key as possibly deleted. */
int ele_delete_key(struct ele_client *c, uint32_t key_id, enum ele_commit *state);

/* Store len bytes (1..ELE_DATA_MAX) under data_id. Data only, never a key.
 * 0 with *state ELE_COMMITTED_UNPROTECTED on success: a stored object is
 * never rollback-protected. -1 otherwise; *state is ELE_OUTCOME_UNKNOWN when
 * the store may have run. A null member or an oversize length makes no call. */
int ele_store_data(struct ele_client *c, uint32_t data_id, const uint8_t *data, size_t len, enum ele_commit *state);

/* Read the object data_id into out. *out_len must be the real size of out
 * (a capacity of 1..ELE_DATA_MAX is accepted). 0 with *out_len the length; on
 * any failure -1, *out_len 0 and exactly the declared *out_len bytes of out
 * zeroed, a capacity of ELE_DATA_MAX + 1 and above included (it is refused
 * before any call, and still zeroed). */
int ele_retrieve_data(struct ele_client *c, uint32_t data_id, uint8_t *out, size_t *out_len);

/* The largest public key pub returns: X then Y of P-384 (bytes). */
#define ELE_PUB_MAX 96u

/* The public key length of a listed parameter: twice the coordinate size
 * (64 for P-256, 96 for P-384); 0 for NULL or an unlisted parameter. */
size_t ele_pub_len(const struct ele_key_params *kp);

/* Read the public key of key_id, generated with kp: X then Y. A read, not an
 * update: no rollback state. 0 with *out_len = ele_pub_len(kp); -1 on any
 * failure, a reply of another length included, with out zeroed up to the
 * capacity and *out_len 0. kp NULL makes no call; an unlisted kp makes none
 * and returns ELE_OP_UNSUPPORTED (out zeroed). */
int ele_public_key(struct ele_client *c, const struct ele_key_params *kp, uint32_t key_id, uint8_t *out,
		   size_t *out_len);

/* The K1 probe (ele_ops.probe): generate a volatile key, sign msg and
 * recover the public key in one key-store lifetime that writes nothing to
 * the NVM. 0 when every step succeeded, with the signature kp->sig_len and
 * the public key ele_pub_len(kp) bytes long; -1 otherwise, out->done naming
 * the steps that did succeed (a key id is kept, failed outputs are zeroed).
 * kp NULL makes no call; an unlisted kp makes none and returns
 * ELE_OP_UNSUPPORTED; while ele_probe_b3_met() is false it makes none and
 * returns ELE_PROBE_B3_UNMET. Board-validation client only. */
#ifdef ELE_BOARD_VALIDATION
/* ele_probe's return when its B3 condition is unmet: nothing was sent. */
#define ELE_PROBE_B3_UNMET (-4)
/* The probe's execution condition (board-validation.md, K1): B3 has shown no
 * counter split is configured. False until that can be shown; ele_probe
 * refuses while it is false. */
bool ele_probe_b3_met(void);
#ifdef ELE_TEST
/* Test hook, absent from every other build: nonzero stands in for a met B3
 * condition so the probe's own path can be tested. */
extern int ele_probe_b3_override;
#endif
int ele_probe(struct ele_client *c, const struct ele_key_params *kp, const uint8_t *msg, size_t msg_len,
	      struct ele_probe_out *out);
#endif

#endif
