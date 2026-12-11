/* The ops-table backend that calls the pinned imx-secure-enclave library's
 * HSM API (include/hsm/hsm_api.h and the headers under include/hsm/internal at the commit in
 * secure-key-handling/ele-lib.lock). PROVISIONAL (docs/secure-key-handling/
 * client.md). Built only against the fetched library (scripts/ele-lib-build.sh);
 * the host tests use the stub. Never run on a board by this repository.
 */
#ifndef ELE_HSM_BACKEND_H
#define ELE_HSM_BACKEND_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "ele_client.h"

struct ele_hsm_ctx {
	/* No vendor handle: each operation opens, uses and closes the session and
	 * the key store inside its own forked child (ele_hsm_backend.c, run_op). */
	uint32_t store_id;
	uint32_t *nonce;	/* the caller's slot; erased by the fork of the one operation */
	bool open;		/* one operation per open */
	/* The operator's --split-confirmed assertion, recorded only. It never
	 * sets split_configured: the split is read from the device by each
	 * update's child (ele_hsm_backend.c, read_split; client.md). */
	bool operator_split_asserted;
};

extern const struct ele_ops ele_hsm_ops;

/* Prepare an operation: lock all process memory and record the key-store
 * identifier and the caller's nonce slot. No vendor call is made here; the
 * session, the key store and the services are opened, used and closed by the
 * one forked child of each operation. Returns 0, -1, or ELE_HSM_OPEN_NOLOCK.
 * The store is only ever opened as an existing one, never CREATE here. */
int ele_hsm_open(struct ele_hsm_ctx *ctx, uint32_t key_store_id, uint32_t *nonce);
/* The nonce is a credential: *nonce is erased on every path, and so is the
 * library argument structure holding its copy. */

/* Device attestation (RM00284 Rev. 4.5, section 3.12), through the library's
 * hsm_dev_attest. The challenge is 4 bytes on attestation API version 1 and
 * 16 bytes on versions 2 and 3 (i.MX 95); the library refuses a length that
 * does not match the device. The answer is the raw response: the signed
 * information buffer, as the enclave returned it (device information, then
 * the enclave's nonce), and the enclave's signature over it. Nothing is
 * parsed or verified here: the verifier holds the enclave's public key. */
#define ELE_ATTEST_CHALLENGE_V1 4u
#define ELE_ATTEST_CHALLENGE_V2 16u
#define ELE_ATTEST_INFO_MAX 512u	/* the largest form (version 3) is 272 bytes */
#define ELE_ATTEST_SIG_LEN 96u

struct ele_attest_resp {
	uint16_t info_len;
	uint16_t sig_len;	/* always ELE_ATTEST_SIG_LEN on success */
	uint8_t info[ELE_ATTEST_INFO_MAX];
	uint8_t sig[ELE_ATTEST_SIG_LEN];
};

/* One attestation: a forked, memory-locked child opens a session, calls
 * hsm_dev_attest with the challenge, copies the information buffer and the
 * signature back and closes the session. No key store is opened and no
 * credential is read. Returns 0, or -1 with *out all zero (a bad challenge
 * length, a library error, a signature length other than 96 or an
 * information buffer that is empty or over ELE_ATTEST_INFO_MAX). */
int ele_hsm_attest(const uint8_t *challenge, size_t challenge_len, struct ele_attest_resp *out);

#ifdef ELE_TEST
/* The test hooks below exist only in the test build (-DELE_TEST); the
 * production build has none of them. */
/* Test hook: called after the library's argument structure (which held the
 * nonce) has been erased, with its address and size, so a test can check the
 * erasure. Unset by default. */
extern void (*ele_hsm_wipe_hook)(const void *copy, size_t len);
/* Test hook, 0 in production: when nonzero and below the result size, the
 * key-store child writes only this many bytes of its result (a short read). */
extern size_t ele_hsm_result_len_override;
/* Test hook, NULL in production: called with "child_locked" and
 * "nonce_received" in the child and "nonce_sending" in the parent, so a test
 * can check the order: the nonce is sent only after the child has locked. */
extern void (*ele_hsm_event_hook)(const char *event);
/* All vendor calls of an operation run in one forked child; the wipe hook is
 * called in that child. Test hooks, unset by default:
 * ele_hsm_lockall_override replaces the mlockall call (a unit test cannot
 * count on the memory-lock limit of its host); ele_hsm_scrub_hook is called
 * with the number of stack bytes zeroed each time the stack is scrubbed. */
extern int (*ele_hsm_lockall_override)(void);
extern void (*ele_hsm_scrub_hook)(size_t len);
#endif

/* ele_hsm_open locks all process memory (mlockall) before the library sees the
 * nonce, and fails closed when that fails. */
#define ELE_HSM_OPEN_NOLOCK (-2) /* ele_hsm_open: the memory could not be locked */
void ele_hsm_close(struct ele_hsm_ctx *ctx);

#endif
