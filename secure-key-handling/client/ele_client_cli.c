/* Command-line front end of the client over the HSM library backend.
 * PROVISIONAL. Built for aarch64 by scripts/ele-lib-build.sh; this repository
 * never runs it on a board. It prints the commit state of every update, and
 * never a key: a key is an id.
 *
 *   ele_client <store-id> <nonce-fd> gen
 *   ele_client [--raw] <store-id> <nonce-fd> sign <key-id> <msg-fd>
 *       the signature on stdout: one line of lowercase hex, or --raw bytes
 *   ele_client <store-id> <nonce-fd> del <key-id>
 * The nonce is a credential: read from the descriptor, never from argv.
 */
#include <signal.h>
#include <stdio.h>
#include <string.h>

#include "ele_cli_args.h"
#include "ele_hsm_backend.h"
#include "ele_secure.h"

/* The fixed reason for a refused generate or delete (TENANT ASK 5, owner
 * question open): see docs/secure-key-handling/client.md. */
#define CTR_REASON "the pinned library cannot prove the monotonic-counter acknowledgement (fail closed)"

static int usage(void)
{
	fprintf(stderr, "usage: ele_client [--split-confirmed] [--raw] <store-id> <nonce-fd> gen | sign <key-id> <msg-fd> | del <key-id>\n"
			"       ele_client [--raw] attest <challenge-hex>\n"
			"       the nonce is read from that file descriptor (e.g. 3<nonce-file), never from arguments\n"
			"       sign reads the message from <msg-fd> to EOF (e.g. 6<msg-file; another fd, at most 65536 bytes), never from arguments\n"
			"       attest takes a 4- or 16-byte challenge (8 or 32 hex digits; 16 on i.MX 95) and prints the raw response:\n"
			"       \"info <hex>\" and \"sig <hex>\" lines, or with --raw the information bytes then the 96 signature bytes\n");
	return 2;
}

/* The enclave's attestation response, as returned: one "info <hex>" line
 * (the signed information buffer) and one "sig <hex>" line, lowercase hex;
 * --raw writes the information bytes then the signature bytes. Nothing is
 * verified here. */
static int attest(const struct ele_cli_cmd *cmd)
{
	static struct ele_attest_resp r;
	size_t i;
	int rc = 0;

	if (ele_hsm_attest(cmd->challenge, cmd->challenge_len, &r) != 0) {
		fprintf(stderr, "ele_client: attest failed\n");
		return 1;
	}
	if (cmd->raw) {
		if (fwrite(r.info, 1, r.info_len, stdout) != r.info_len ||
		    fwrite(r.sig, 1, r.sig_len, stdout) != r.sig_len)
			rc = 1;
	} else {
		if (fputs("info ", stdout) == EOF)
			rc = 1;
		for (i = 0; i < r.info_len && rc == 0; i++)
			if (printf("%02x", r.info[i]) < 0)
				rc = 1;
		if (rc == 0 && fputs("\nsig ", stdout) == EOF)
			rc = 1;
		for (i = 0; i < r.sig_len && rc == 0; i++)
			if (printf("%02x", r.sig[i]) < 0)
				rc = 1;
		if (rc == 0 && putchar('\n') == EOF)
			rc = 1;
	}
	if (rc == 0 && (fflush(stdout) != 0 || ferror(stdout)))
		rc = 1;
	if (rc != 0)
		fprintf(stderr, "ele_client: cannot write the attestation response to stdout\n");
	return rc;
}

int main(int argc, char **argv)
{
	struct ele_cli_cmd cmd;
	struct ele_hsm_ctx ctx;
	struct ele_client cl;
	enum ele_commit st = ELE_NOT_COMMITTED;
	struct ele_nonce_slot *slot;
	uint32_t id = 0;
	uint8_t sig[128] = { 0 };
	size_t n = sizeof(sig), i;
	static uint8_t msg[ELE_MSG_MAX];
	size_t msg_len = 0;
	int rc = 1;

	/* No core file and no ptrace may carry the credential; the one copy of
	 * the nonce is locked in memory and erased as soon as the store is open
	 * (ele_hsm_open) or on any failure. */
	if (ele_harden_process() != 0) {
		fprintf(stderr, "ele_client: cannot make the process non-dumpable\n");
		return 2;
	}
	/* A closed reader must surface as EPIPE on the checked write, not kill the
	 * process after the HSM operation with the key id unreported. */
	{
		struct sigaction ign;

		memset(&ign, 0, sizeof(ign));
		ign.sa_handler = SIG_IGN;
		sigemptyset(&ign.sa_mask);
		if (sigaction(SIGPIPE, &ign, NULL) != 0) {
			fprintf(stderr, "ele_client: cannot ignore SIGPIPE\n");
			return 2;
		}
	}
	/* Everything is validated before any HSM service is opened. */
	if (ele_cli_parse(argc, argv, &cmd) != 0)
		return usage();
	/* Attestation opens no key store and reads no credential. */
	if (cmd.op == ELE_CLI_ATTEST)
		return attest(&cmd);
	/* A generate on an unconfirmed counter split is refused here, before the
	 * credential is read and before any HSM call. */
	if (cmd.op == ELE_CLI_GEN && !cmd.split_confirmed) {
		fprintf(stderr, "ele_client: generate refused: the counter split is not confirmed (--split-confirmed); failed\n");
		return 1;
	}
	/* The message to sign comes from its descriptor, never from argv, and is
	 * read whole before the credential and before any HSM call. */
	if (cmd.op == ELE_CLI_SIGN && ele_cli_read_msg(cmd.msg_fd, msg, sizeof(msg), &msg_len) != 0) {
		fprintf(stderr, "ele_client: cannot read the message from fd %d (a file or pipe, not a terminal; at most %d bytes)\n",
			cmd.msg_fd, ELE_MSG_MAX);
		return 2;
	}
	/* Locked storage first: when it cannot be locked the credential is never read. */
	rc = ele_cli_open_nonce(cmd.nonce_fd, &slot);
	if (rc == ELE_CLI_NONCE_NOLOCK) {
		fprintf(stderr, "ele_client: cannot lock memory for the nonce; nothing was read\n");
		return 2;
	}
	if (rc != 0) {
		fprintf(stderr, "ele_client: cannot read the nonce from fd %d\n", cmd.nonce_fd);
		return 2;
	}
	rc = ele_hsm_open(&ctx, cmd.store_id, &slot->value);
	if (rc != 0) {
		ele_nonce_slot_free(slot);
		if (rc == ELE_HSM_OPEN_NOLOCK) {
			fprintf(stderr, "ele_client: cannot lock the process memory (mlockall; check RLIMIT_MEMLOCK); the nonce was not used\n");
			return 2;
		}
		fprintf(stderr, "ele_client: cannot open the key store\n");
		return 1;
	}
	rc = 1;
	/* The slot stays until the operation's fork erases the nonce; it is
	 * freed (and wiped) at done. */
	ctx.operator_split_asserted = cmd.split_confirmed;
	ele_client_init(&cl, &ele_hsm_ops, &ctx);
	switch (cmd.op) {
	case ELE_CLI_GEN:
		rc = ele_generate_key(&cl, &id, &st) == 0 ? 0 : 1;
		if (rc == 0 && (printf("key %u %s\n", id, ele_commit_name(st)) < 0 || fflush(stdout) != 0)) {
			/* The key exists whatever stdout did: name it on stderr. */
			fprintf(stderr, "ele_client: cannot write the result; key %u was generated, commit state %s\n",
				id, ele_commit_name(st));
			rc = 1;
			goto done;
		}
		break;
	case ELE_CLI_SIGN:
		rc = ele_sign(&cl, cmd.key_id, msg, msg_len, sig, &n) == 0 ? 0 : 1;
		if (rc == 0 && cmd.raw) {
			/* The signature bytes, exactly, on stdout. */
			if (fwrite(sig, 1, n, stdout) != n || ferror(stdout))
				rc = 1;
		} else if (rc == 0) {
			/* One line of lowercase hex, two digits per byte. */
			for (i = 0; i < n && rc == 0; i++)
				if (printf("%02x", sig[i]) < 0)
					rc = 1;
			if (rc == 0 && putchar('\n') == EOF)
				rc = 1;
		}
		/* Every write above is checked; the flush and the stream error
		 * flag catch what a buffer held back (/dev/full, a closed pipe). */
		if (rc == 0 && (fflush(stdout) != 0 || ferror(stdout)))
			rc = 1;
		if (rc == 1 && st == ELE_NOT_COMMITTED && ferror(stdout))
			fprintf(stderr, "ele_client: cannot write the signature to stdout\n");
		break;
	case ELE_CLI_DEL:
		rc = ele_delete_key(&cl, cmd.key_id, &st) == 0 ? 0 : 1;
		if (rc == 0 && (printf("deleted %s\n", ele_commit_name(st)) < 0 || fflush(stdout) != 0)) {
			fprintf(stderr, "ele_client: cannot write the result; key %u was deleted, commit state %s\n",
				cmd.key_id, ele_commit_name(st));
			rc = 1;
			goto done;
		}
		break;
	case ELE_CLI_ATTEST:	/* answered before the nonce was read */
		break;
	}
	/* A lost result after the update call started: the key store may have
	 * changed. Never success, never retried here; exit 3, distinct from a
	 * plain failure (1) and a setup failure (2). */
	if (rc != 0 && st == ELE_OUTCOME_UNKNOWN) {
		fprintf(stderr, "ele_client: outcome unknown (%s): the result of the %s was lost after it started; the key store may have changed. Check the key store before any retry; nothing was retried\n",
			ele_commit_name(st),
			cmd.op == ELE_CLI_GEN ? "generate" : "delete");
		rc = 3;
		goto done;
	}
	/* A failed update keeps its diagnostic state: print it, exit nonzero. */
	if (rc != 0 && cmd.op == ELE_CLI_GEN && st != ELE_NOT_COMMITTED && id != 0)
		/* The key exists but the update was refused: name it so it can be
		 * reconciled or deleted. Not a protected key. */
		fprintf(stderr, "ele_client: generate failed (%s): key %u created but NOT rollback-protected: reconcile or delete it; %s\n",
			ele_commit_name(st), id, CTR_REASON);
	else if (rc != 0 && cmd.op == ELE_CLI_GEN && st != ELE_NOT_COMMITTED)
		/* The counter acknowledgement failed or was absent: no key handle
		 * is released (fail closed), though the enclave may hold a key. */
		fprintf(stderr, "ele_client: generate failed (%s): a key was created but NOT rollback-protected, and no key handle is released without the counter acknowledgement: the key store may hold an unnamed key; reconcile the key store; %s\n",
			ele_commit_name(st), CTR_REASON);
	else if (rc != 0 && cmd.op == ELE_CLI_DEL && st != ELE_NOT_COMMITTED)
		/* Every key-store update fails closed: the counter acknowledgement
		 * cannot be established for a delete (client.md, "Fail-closed rule"). The delete may
		 * have taken effect, but its old store blob may stay replayable. */
		fprintf(stderr, "ele_client: delete failed (%s): key %u deleted but NOT rollback-protected: the old key-store state may be replayable; reconcile the key store; %s\n",
			ele_commit_name(st), cmd.key_id, CTR_REASON);
	else if (rc != 0 && cmd.op != ELE_CLI_SIGN && st != ELE_NOT_COMMITTED)
		fprintf(stderr, "ele_client: update failed (%s): the key store may have changed; reconcile it\n", ele_commit_name(st));
	else if (rc != 0)
		fprintf(stderr, "ele_client: failed\n");
done:
	ele_hsm_close(&ctx);
	ele_nonce_slot_free(slot);
	return rc;
}
