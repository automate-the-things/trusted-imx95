/* The trace of ele_client --trace-fd: one JSON line per run, in the fields
 * scripts/skh-policy-check.py reads (docs/secure-key-handling/architecture.md,
 * "The policy check"; client.md, "The trace").
 *
 * The record holds the operation, the flags the update sent and the
 * acknowledgement the enclave returned for it, the counter warning, the
 * counter split, the numeric key identifier, the commit state the command
 * reported ("claimed", on an update only) and the exit status. It never holds
 * the nonce, a message, a signature, an attestation challenge or response:
 * none of them is ever passed here.
 */
#ifndef ELE_TRACE_H
#define ELE_TRACE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "ele_client.h"

/* The update recorder: ele_trace_ops forwards every call to the wrapped
 * backend and keeps, for the last generate or delete, the flags it sent and
 * the acknowledgement it returned (all false when the call failed). */
struct ele_trace_rec {
	const struct ele_ops *inner;
	void *inner_ctx;
	uint32_t flags_sent;	/* 0 until an update call is made */
	struct ele_ack ack;
};

extern const struct ele_ops ele_trace_ops;

/* Points the recorder at a backend and clears what it recorded. */
void ele_trace_wrap(struct ele_trace_rec *t, const struct ele_ops *inner, void *inner_ctx);

enum ele_trace_op { ELE_TRACE_GENERATE, ELE_TRACE_DELETE, ELE_TRACE_SIGN, ELE_TRACE_ATTEST };

struct ele_trace_line {
	enum ele_trace_op op;
	const struct ele_trace_rec *rec;	/* generate, delete: the recorder (NULL: nothing sent) */
	bool has_key_id;
	uint32_t key_id;
	const char *claimed;	/* the reported commit state; NULL on sign and attest */
	int exit_code;
};

/* The line, newline included, in buf; its length, or -1 when it does not fit
 * or a field is invalid. */
int ele_trace_format(char *buf, size_t size, const struct ele_trace_line *l);

/* Appends the line to fd in one write (short writes and EINTR retried):
 * 0, or -1 when it cannot be written in full. */
int ele_trace_write(int fd, const struct ele_trace_line *l);

#endif
