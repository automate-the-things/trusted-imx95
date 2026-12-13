/* Command-line front end of the client over the HSM library backend.
 * PROVISIONAL. Built for aarch64 by scripts/ele-lib-build.sh; this repository
 * never runs it on a board. It prints the commit state of every update, and
 * never a key: a key is an id.
 *
 *   ele_client <store-id> <nonce-fd> gen <key-params>
 *       <key-params>: ecdsa-p256 or ecdsa-p384, the curve and size of the key;
 *       sign takes the key's parameter, which sets the scheme and the
 *       signature length (64 or 96 bytes)
 *   ele_client [--raw] <store-id> <nonce-fd> sign <key-params> <key-id> <msg-fd>
 *       the signature on stdout: one line of lowercase hex, or --raw bytes
 *   ele_client <store-id> <nonce-fd> del <key-id>
 * The nonce is a credential: read from the descriptor, never from argv.
 */
/* realpath (XSI): the output-path check in attest. */
#ifndef _XOPEN_SOURCE
#define _XOPEN_SOURCE 700
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#include "ele_cli_args.h"
#include "ele_hsm_backend.h"
#include "ele_secure.h"
#include "ele_trace.h"

/* The fixed reason for a refused generate or delete (TENANT ASK 5, owner
 * question open): see docs/secure-key-handling/client.md. */
#define CTR_REASON "the pinned library cannot prove the monotonic-counter acknowledgement (fail closed)"

/* probe is in the board-validation client only (-DELE_BOARD_VALIDATION); the
 * image's client neither lists nor accepts it. */
#ifdef ELE_BOARD_VALIDATION
#define ELE_USAGE_PROBE                                                                                              \
	"       ele_client <store-id> <nonce-fd> probe <key-params> <msg-fd> <sig-fd> <pub-fd>\n"                    \
	"       probe creates a test key store without strict or counter flags, generates one volatile key, signs\n" \
	"       the message from <msg-fd> (at most 65536 bytes) and reads the key's public coordinates, then closes\n" \
	"       the store once: the key is never committed. The raw signature goes to <sig-fd>, X then Y to\n"        \
	"       <pub-fd>; it exits 0 only when both were written and the store and session closed\n"
#else
#define ELE_USAGE_PROBE ""
#endif

static int usage(void)
{
	fprintf(stderr, "usage: ele_client [--split-confirmed] [--raw] <store-id> <nonce-fd> gen <key-params> | sign <key-params> <key-id> <msg-fd> | del <key-id>\n"
			"       <key-params> is ecdsa-p256 or ecdsa-p384: the curve and size of the key gen asks for;\n"
			"       sign takes the key's parameter: the signature is 64 bytes for ecdsa-p256, 96 for ecdsa-p384\n"
			"       ele_client [--raw] <store-id> <nonce-fd> put <data-id> <data-fd> | get <data-id> | pub <key-params> <key-id>\n"
			"       pub prints the key's public coordinates, X then Y (64 bytes for ecdsa-p256, 96 for ecdsa-p384),\n"
			"       as hex, or exactly with --raw\n" ELE_USAGE_PROBE
			"       ele_client [--raw] attest <challenge-hex>\n"
			"       ele_client attest <challenge-hex> <info-out> <sig-out>\n"
			"       the nonce is read from that file descriptor (e.g. 3<nonce-file), never from arguments\n"
			"       sign reads the message from <msg-fd> to EOF (e.g. 6<msg-file; another fd, at most 65536 bytes), never from arguments\n"
			"       put reads 1 to 2048 bytes of data from <data-fd> to EOF (not the nonce fd) and stores them in the\n"
			"       enclave data storage under <data-id>; it prints \"stored <data-id> committed-not-rollback-protected\":\n"
			"       stored data is never rollback-protected. get prints the stored bytes as hex, or exactly with --raw\n"
			"       attest takes a 4- or 16-byte challenge (8 or 32 hex digits; 16 on i.MX 95) and prints the raw response:\n"
			"       \"info <hex>\" and \"sig <hex>\" lines, or with --raw the information bytes then the 96 signature bytes;\n"
			"       with <info-out> <sig-out> it writes the information bytes and the signature bytes to those two files\n"
			"       (both or neither) and prints nothing\n"
			"       --trace-fd <fd> (before the command, any form) appends one JSON line for the run to that open\n"
			"       descriptor: the update's flags and acknowledgement, the reported commit state and the exit status;\n"
			"       never the nonce, a message, a signature or a challenge; an unwritable trace makes the exit nonzero\n");
	return 2;
}

/* Resolves path's directory entry: the real path of its parent directory
 * and its last component. Returns -1 when the parent does not resolve. */
static int resolve_entry(const char *path, char dir[PATH_MAX], const char **base)
{
	char parent[PATH_MAX];
	const char *slash = strrchr(path, '/');
	size_t n;

	if (!slash) {
		strcpy(parent, ".");
		*base = path;
	} else {
		n = slash == path ? 1 : (size_t)(slash - path);
		if (n >= sizeof(parent))
			return -1;
		memcpy(parent, path, n);
		parent[n] = '\0';
		*base = slash + 1;
	}
	return realpath(parent, dir) ? 0 : -1;
}

/* Whether two output paths name the same directory entry (out and ./out,
 * or two paths through a symlinked directory): the second rename would
 * replace the first file of the pair. Paths whose parent does not resolve
 * are not compared here; writing to them fails later. */
static int same_entry(const char *a, const char *b)
{
	char da[PATH_MAX], db[PATH_MAX];
	const char *ba, *bb;

	if (resolve_entry(a, da, &ba) != 0 || resolve_entry(b, db, &bb) != 0)
		return 0;
	return !strcmp(da, db) && !strcmp(ba, bb);
}

/* Whether path names the same directory entry as <other>.lock, the lock
 * file of the pair whose information file is other: a rename onto it
 * would replace the locked inode and let a second writer lock a new one.
 * A lock path too long to build is refused later, before any write. */
static int names_lock_of(const char *path, const char *other)
{
	char lpath[PATH_MAX];
	int n = snprintf(lpath, sizeof(lpath), "%s.lock", other);

	if (n < 0 || n >= (int)sizeof(lpath))
		return 0;
	return same_entry(path, lpath);
}

/* Writes buf to a new temporary file in target's directory, created
 * exclusively with mode 0600; on success tmp names it. Every write, the
 * fsync and the close are checked; on failure the temporary file is removed
 * and tmp is left empty. */
static int write_tmp(const char *target, const uint8_t *buf, size_t len, char tmp[PATH_MAX])
{
	const char *slash = strrchr(target, '/');
	const char *base = slash ? slash + 1 : target;
	int dlen = slash ? (int)(slash - target) : 1;
	const char *dir = slash ? target : ".";
	size_t off = 0;
	ssize_t w;
	int fd, n;

	tmp[0] = '\0';
	if (slash == target)
		dlen = 0;	/* a target in /: the directory part is empty */
	n = snprintf(tmp, PATH_MAX, "%.*s/.%s.XXXXXX", dlen, dir, base);
	if (n < 0 || n >= PATH_MAX || !*base) {
		tmp[0] = '\0';
		return -1;
	}
	fd = mkstemp(tmp);
	if (fd < 0) {
		tmp[0] = '\0';
		return -1;
	}
	if (fchmod(fd, 0600) != 0)
		goto fail;
	while (off < len) {
		w = write(fd, buf + off, len - off);
		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			goto fail;
		off += (size_t)w;
	}
	if (fsync(fd) != 0) {
		close(fd);
		goto fail_closed;
	}
	if (close(fd) != 0)
		goto fail_closed;
	return 0;
fail:
	close(fd);
fail_closed:
	unlink(tmp);
	tmp[0] = '\0';
	return -1;
}

/* Test seam, compiled only into a test build with ELE_CLI_PUBLISH_HOOK
 * (never the shipped binary): runs the shell command in
 * ELE_TEST_BETWEEN_RENAMES after the first rename, before the second. */
#ifdef ELE_CLI_PUBLISH_HOOK
static void between_renames(void)
{
	const char *c = getenv("ELE_TEST_BETWEEN_RENAMES");
	int r;

	if (c && *c) {
		r = system(c);
		(void)r;
	}
}
#else
#define between_renames() ((void)0)
#endif

/* attest <challenge-hex> <info-out> <sig-out>: the information buffer and
 * the signature, raw, each in a temporary file beside its target; both are
 * renamed onto their targets only after the call and both writes
 * succeeded. A failure leaves neither target changed, except when the second
 * rename fails: the new first target and any previous second target are
 * then removed, so a failure leaves no file of a pair, with one exception:
 * when the previous second target cannot be removed, the run exits 1 and
 * says so, and no information file is left beside that old signature, so
 * nothing pairs with it. Neither target may
 * name the other's lock file (checked before any HSM call). Writers of one pair are serialized by an exclusive flock
 * on <info-out>.lock (left in place: removing it would let two writers lock
 * different files), and SIGINT, SIGTERM, SIGHUP and SIGQUIT are blocked
 * over the two renames. */
static int attest_files(const struct ele_cli_cmd *cmd, const struct ele_attest_resp *r)
{
	char tinfo[PATH_MAX], tsig[PATH_MAX], lpath[PATH_MAX];
	sigset_t stop, old;
	int lfd, n, rc = 1;

	/* One writer per pair: an exclusive lock on <info-out>.lock, held from
	 * the first temporary to the second rename. */
	n = snprintf(lpath, sizeof(lpath), "%s.lock", cmd->info_out);
	if (n < 0 || n >= (int)sizeof(lpath)) {
		fprintf(stderr, "ele_client: the lock path for %s is too long; nothing was written\n", cmd->info_out);
		return 1;
	}
	lfd = open(lpath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
	if (lfd < 0) {
		fprintf(stderr, "ele_client: cannot open the lock file %s; nothing was written\n", lpath);
		return 1;
	}
	while ((n = flock(lfd, LOCK_EX)) != 0 && errno == EINTR)
		;
	if (n != 0) {
		close(lfd);
		fprintf(stderr, "ele_client: cannot lock %s; nothing was written\n", lpath);
		return 1;
	}
	if (write_tmp(cmd->info_out, r->info, r->info_len, tinfo) != 0) {
		fprintf(stderr, "ele_client: cannot write the attestation information to a temporary file beside %s; nothing was written\n",
			cmd->info_out);
		goto out;
	}
	if (write_tmp(cmd->sig_out, r->sig, r->sig_len, tsig) != 0) {
		unlink(tinfo);
		fprintf(stderr, "ele_client: cannot write the attestation signature to a temporary file beside %s; nothing was written\n",
			cmd->sig_out);
		goto out;
	}
	/* SIGINT, SIGTERM, SIGHUP and SIGQUIT wait until both renames are done
	 * or rolled back; a pending one then acts on a complete pair. */
	sigemptyset(&stop);
	sigaddset(&stop, SIGINT);
	sigaddset(&stop, SIGTERM);
	sigaddset(&stop, SIGHUP);
	sigaddset(&stop, SIGQUIT);
	if (sigprocmask(SIG_BLOCK, &stop, &old) != 0) {
		unlink(tinfo);
		unlink(tsig);
		fprintf(stderr, "ele_client: cannot defer signals over the publication; nothing was written\n");
		goto out;
	}
	if (rename(tinfo, cmd->info_out) != 0) {
		unlink(tinfo);
		unlink(tsig);
		fprintf(stderr, "ele_client: cannot rename the attestation information onto %s; nothing was written\n",
			cmd->info_out);
		goto restore;
	}
	between_renames();
	if (rename(tsig, cmd->sig_out) != 0) {
		/* No file of a pair may remain: the new information and any
		 * previous signature both go. */
		unlink(tsig);
		unlink(cmd->info_out);
		if (unlink(cmd->sig_out) == 0 || errno == ENOENT)
			fprintf(stderr, "ele_client: cannot rename the attestation signature onto %s; %s and %s were removed\n",
				cmd->sig_out, cmd->info_out, cmd->sig_out);
		else
			fprintf(stderr, "ele_client: cannot rename the attestation signature onto %s; %s was removed, %s could not be removed\n",
				cmd->sig_out, cmd->info_out, cmd->sig_out);
		goto restore;
	}
	rc = 0;
restore:
	sigprocmask(SIG_SETMASK, &old, NULL);
out:
	close(lfd);
	return rc;
}

/* attest <challenge-hex> [<info-out> <sig-out>]: the enclave's attestation
 * response, as returned. With the two paths, attest_files writes it; else
 * one "info <hex>" line (the signed information buffer) and one "sig <hex>"
 * line, lowercase hex, and --raw writes the information bytes then the
 * signature bytes. Nothing is verified here. */
static int attest(const struct ele_cli_cmd *cmd)
{
	static struct ele_attest_resp r;
	size_t i;
	int rc = 0;

	if (ele_hsm_attest(cmd->challenge, cmd->challenge_len, &r) != 0) {
		fprintf(stderr, "ele_client: attest failed\n");
		return 1;
	}
	if (cmd->info_out)
		return attest_files(cmd, &r);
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

/* The parsed command, from the attest dispatch to the key-store operation's
 * report. The updates go through the trace recorder (ele_trace.h), which
 * forwards every call to ele_hsm_ops; *id and *st are what was reported. */
static int trace_fd_writable(int fd);

#ifdef ELE_BOARD_VALIDATION
/* Every byte of buf to fd, retried on EINTR and short writes. 0 or -1.
 * Only the probe writes raw output bytes. */
static int write_fd(int fd, const uint8_t *buf, size_t len)
{
	size_t off = 0;
	ssize_t w;

	while (off < len) {
		w = write(fd, buf + off, len - off);
		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			return -1;
		off += (size_t)w;
	}
	return 0;
}
#endif /* ELE_BOARD_VALIDATION */

static int run_command(const struct ele_cli_cmd *c, struct ele_trace_rec *tr, uint32_t *idp, enum ele_commit *stp,
		       unsigned int *donep)
{
	struct ele_cli_cmd cmd = *c;
	struct ele_hsm_ctx ctx;
	struct ele_client cl;
	enum ele_commit st = ELE_NOT_COMMITTED;
	struct ele_nonce_slot *slot;
	uint32_t id = 0;
	uint8_t sig[128] = { 0 };
	size_t n = sizeof(sig), i;
	static uint8_t msg[ELE_MSG_MAX];
	size_t msg_len = 0;
	static uint8_t data[ELE_DATA_MAX];
	size_t data_len = 0;
	int rc = 1;

	/* Attestation opens no key store and reads no credential. */
	if (cmd.op == ELE_CLI_ATTEST) {
		/* Two spellings of one file are equal paths: refused before
		 * any HSM call, like two equal strings. */
		if (cmd.info_out && same_entry(cmd.info_out, cmd.sig_out)) {
			fprintf(stderr, "ele_client: <info-out> and <sig-out> name the same file\n");
			return usage();
		}
		/* Neither target may be the other's lock file, <info-out>.lock
		 * or <sig-out>.lock, in any spelling: refused before any HSM call. */
		if (cmd.info_out && (names_lock_of(cmd.sig_out, cmd.info_out) ||
				     names_lock_of(cmd.info_out, cmd.sig_out))) {
			fprintf(stderr, "ele_client: <info-out> or <sig-out> names the other's lock file\n");
			return usage();
		}
		return attest(&cmd);
	}
	/* A key parameter the client knows but no firmware it supports lists
	 * (ML-DSA): refused first, before the split check, the message, the
	 * nonce and any HSM call. Exit 4, distinct from a usage error (2, an
	 * unknown name) and a failure (1); the trace line has nothing sent. */
	if ((cmd.op == ELE_CLI_GEN || cmd.op == ELE_CLI_SIGN || cmd.op == ELE_CLI_PUB || cmd.op == ELE_CLI_PROBE) &&
	    cmd.params && !cmd.params->listed) {
		fprintf(stderr, "ele_client: unsupported %s\n", cmd.params->name);
		return 4;
	}
#ifdef ELE_BOARD_VALIDATION
	/* The probe runs only once its B3 condition is met (board-validation.md):
	 * until then it is refused before the message, the nonce and any HSM
	 * call. Its trace line is a key_generate with nothing generated. */
	if (cmd.op == ELE_CLI_PROBE && !ele_probe_b3_met()) {
		fprintf(stderr, "ele_client: probe refused: its B3 condition (no counter split configured) is not shown "
				"(board-validation.md); nothing was sent to the enclave\n");
		return 1;
	}
#endif
	/* A generate on an unconfirmed counter split is refused here, before the
	 * credential is read and before any HSM call. */
	if (cmd.op == ELE_CLI_GEN && !cmd.split_confirmed) {
		fprintf(stderr, "ele_client: generate refused: the counter split is not confirmed (--split-confirmed); failed\n");
		return 1;
	}
	/* The message to sign comes from its descriptor, never from argv, and is
	 * read whole before the credential and before any HSM call. */
	if ((cmd.op == ELE_CLI_SIGN || cmd.op == ELE_CLI_PROBE) &&
	    ele_cli_read_msg(cmd.msg_fd, msg, sizeof(msg), &msg_len) != 0) {
		fprintf(stderr, "ele_client: cannot read the message from fd %d (a file or pipe, not a terminal; at most %d bytes)\n",
			cmd.msg_fd, ELE_MSG_MAX);
		return 2;
	}
	/* The probe's two output descriptors are open for writing, or nothing
	 * is sent to the enclave. */
	if (cmd.op == ELE_CLI_PROBE && (!trace_fd_writable(cmd.sig_fd) || !trace_fd_writable(cmd.pub_fd))) {
		fprintf(stderr, "ele_client: <sig-fd> %d or <pub-fd> %d is not open for writing; nothing was sent to the enclave\n",
			cmd.sig_fd, cmd.pub_fd);
		return 2;
	}
	/* Locked storage first: when the process memory cannot be locked
	 * (mlockall) neither the credential nor the data to store is read. */
	rc = ele_cli_open_nonce(cmd.nonce_fd, &slot);
	if (rc == ELE_CLI_NONCE_NOLOCK) {
		fprintf(stderr, "ele_client: cannot lock memory for the nonce; nothing was read\n");
		return 2;
	}
	if (rc != 0) {
		fprintf(stderr, "ele_client: cannot read the nonce from fd %d\n", cmd.nonce_fd);
		return 2;
	}
	/* The data to store comes from its descriptor the same way as a message,
	 * read whole to EOF only now, into locked memory, and before any HSM
	 * call. More than ELE_DATA_MAX bytes is refused, never truncated;
	 * nothing is empty. */
	if (cmd.op == ELE_CLI_PUT &&
	    (ele_cli_read_msg(cmd.msg_fd, data, sizeof(data), &data_len) != 0 || data_len == 0)) {
		ele_nonce_slot_free(slot);
		ele_secure_zero(data, sizeof(data));
		fprintf(stderr, "ele_client: cannot read the data from fd %d (a file or pipe, not a terminal; 1 to %u bytes)\n",
			cmd.msg_fd, ELE_DATA_MAX);
		return 2;
	}
	rc = ele_hsm_open(&ctx, cmd.store_id, &slot->value);
	if (rc != 0) {
		ele_nonce_slot_free(slot);
		ele_secure_zero(data, sizeof(data));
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
	ele_trace_wrap(tr, &ele_hsm_ops, &ctx);
	ele_client_init(&cl, &ele_trace_ops, tr);
	switch (cmd.op) {
	case ELE_CLI_GEN:
		rc = ele_generate_key(&cl, cmd.params, &id, &st) == 0 ? 0 : 1;
		if (rc == 0 && (printf("key %u %s\n", id, ele_commit_name(st)) < 0 || fflush(stdout) != 0)) {
			/* The key exists whatever stdout did: name it on stderr. */
			fprintf(stderr, "ele_client: cannot write the result; key %u was generated, commit state %s\n",
				id, ele_commit_name(st));
			rc = 1;
			goto done;
		}
		break;
	case ELE_CLI_SIGN:
		rc = ele_sign(&cl, cmd.params, cmd.key_id, msg, msg_len, sig, &n) == 0 ? 0 : 1;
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
	case ELE_CLI_PUT:
		/* Stored data is never rollback-protected: success reports
		 * committed-not-rollback-protected and nothing else. */
		rc = ele_store_data(&cl, cmd.data_id, data, data_len, &st) == 0 ? 0 : 1;
		if (rc == 0 && (printf("stored %u %s\n", cmd.data_id, ele_commit_name(st)) < 0 || fflush(stdout) != 0)) {
			fprintf(stderr, "ele_client: cannot write the result; data %u was stored, commit state %s\n",
				cmd.data_id, ele_commit_name(st));
			rc = 1;
			goto done;
		}
		break;
	case ELE_CLI_GET:
		data_len = sizeof(data);
		rc = ele_retrieve_data(&cl, cmd.data_id, data, &data_len) == 0 ? 0 : 1;
		if (rc == 0 && cmd.raw) {
			if (fwrite(data, 1, data_len, stdout) != data_len || ferror(stdout))
				rc = 1;
		} else if (rc == 0) {
			for (i = 0; i < data_len && rc == 0; i++)
				if (printf("%02x", data[i]) < 0)
					rc = 1;
			if (rc == 0 && putchar('\n') == EOF)
				rc = 1;
		}
		if (rc == 0 && (fflush(stdout) != 0 || ferror(stdout)))
			rc = 1;
		if (rc == 1 && ferror(stdout))
			fprintf(stderr, "ele_client: cannot write the data to stdout\n");
		break;
	case ELE_CLI_PUB:
		/* A read: no started marker, so a failure is a plain failure.
		 * X then Y, each the curve's coordinate size, as one line of
		 * lowercase hex or exactly with --raw. */
		n = ELE_PUB_MAX;
		rc = ele_public_key(&cl, cmd.params, cmd.key_id, sig, &n) == 0 ? 0 : 1;
		if (rc == 0 && cmd.raw) {
			if (fwrite(sig, 1, n, stdout) != n || ferror(stdout))
				rc = 1;
		} else if (rc == 0) {
			for (i = 0; i < n && rc == 0; i++)
				if (printf("%02x", sig[i]) < 0)
					rc = 1;
			if (rc == 0 && putchar('\n') == EOF)
				rc = 1;
		}
		if (rc == 0 && (fflush(stdout) != 0 || ferror(stdout)))
			rc = 1;
		if (rc == 1 && ferror(stdout))
			fprintf(stderr, "ele_client: cannot write the public key to stdout\n");
		break;
	case ELE_CLI_PROBE: {
#ifdef ELE_BOARD_VALIDATION
		/* One volatile key, generated, used and read back in this one
		 * key-store lifetime; nothing reaches NVM, so nothing is
		 * committed and the key is gone when the store closes. */
		struct ele_probe_out po;
		unsigned int pdone, delivered;

		rc = ele_probe(&cl, cmd.params, msg, msg_len, &po) == 0 ? 0 : 1;
		id = po.key_id;
		/* pdone: the steps the enclave answered; delivered: what the
		 * trace may report done. A signature or public key counts only
		 * once its bytes were written, and nothing is written unless the
		 * whole probe succeeded (its store and session closed), so a
		 * failed close leaves the sign record failed, never exit 0. */
		pdone = po.done;
		delivered = pdone & ELE_PROBE_GENERATED;
		if (rc == 0) {
			if (write_fd(cmd.sig_fd, po.sig, po.sig_len) != 0) {
				fprintf(stderr, "ele_client: cannot write the signature of probe key %u\n", id);
				rc = 1;
			} else {
				delivered |= ELE_PROBE_SIGNED;
				if (write_fd(cmd.pub_fd, po.pub, po.pub_len) != 0) {
					fprintf(stderr, "ele_client: cannot write the public key of probe key %u\n", id);
					rc = 1;
				} else {
					delivered |= ELE_PROBE_PUB;
				}
			}
		} else {
			fprintf(stderr, "ele_client: probe failed at %s\n",
				!(pdone & ELE_PROBE_GENERATED) ? "generate" :
				!(pdone & ELE_PROBE_SIGNED)    ? "sign" :
				!(pdone & ELE_PROBE_PUB)       ? "public key recovery" :
								 "the close of its key store or session (not confirmed discarded)");
		}
		*donep = delivered;
		ele_secure_zero(&po, sizeof(po));
#else
		/* Never parsed: the image's client has no probe. */
		*donep = 0;
		rc = 2;
#endif
		goto done;
	}
	case ELE_CLI_ATTEST:	/* answered before the nonce was read */
		break;
	}
	/* A lost result after the update call started: the key store may have
	 * changed. Never success, never retried here; exit 3, distinct from a
	 * plain failure (1) and a setup failure (2). */
	if (rc != 0 && st == ELE_OUTCOME_UNKNOWN) {
		fprintf(stderr, "ele_client: outcome unknown (%s): the result of the %s was lost after it started; the %s may have changed. Check it before any retry; nothing was retried\n",
			ele_commit_name(st),
			cmd.op == ELE_CLI_GEN ? "generate" : cmd.op == ELE_CLI_PUT ? "data store" : "delete",
			cmd.op == ELE_CLI_PUT ? "data storage" : "key store");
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
	ele_secure_zero(data, sizeof(data));
	*idp = id;
	*stp = st;
	ele_hsm_close(&ctx);
	ele_nonce_slot_free(slot);
	return rc;
}

/* --trace-fd: one line for the run, after the operation's own report and
 * before the exit. A trace that cannot be written turns a success into
 * exit 1 and keeps any other status. */
#ifdef ELE_BOARD_VALIDATION
/* The probe's trace: one line per step it ran, in order. key_generate
 * always (no strict and no counter flag is sent, and the volatile key is
 * never committed), then sign once the key exists, then pub_key_recovery
 * once the signature was delivered, each on the probe's key. done is what
 * was delivered, not what the enclave answered: sign exits 0 only once the
 * signature was written to <sig-fd>, pub_key_recovery only once X||Y was
 * written to <pub-fd>, and neither is written unless the whole probe
 * succeeded, so a later step, a store or a session close that failed leaves
 * the sign record failed. The first record that is not 0 ends the trace. */
static int trace_probe(int fd, uint32_t id, int rc, unsigned int done)
{
	static const enum ele_trace_op ops[] = { ELE_TRACE_GENERATE, ELE_TRACE_SIGN, ELE_TRACE_PUB_KEY };
	static const unsigned int bits[] = { ELE_PROBE_GENERATED, ELE_PROBE_SIGNED, ELE_PROBE_PUB };
	struct ele_trace_line l;
	size_t i;
	bool ok;

	for (i = 0; i < 3; i++) {
		memset(&l, 0, sizeof(l));
		l.op = ops[i];
		l.has_key_id = (done & ELE_PROBE_GENERATED) != 0;
		l.key_id = id;
		l.claimed = i == 0 ? ele_commit_name(ELE_NOT_COMMITTED) : NULL;
		ok = (done & bits[i]) != 0 && (i + 1 < 3 || rc == 0);
		l.exit_code = ok ? 0 : rc != 0 ? rc : 1;
		if (ele_trace_write(fd, &l) != 0) {
			fprintf(stderr, "ele_client: cannot write the trace to fd %d\n", fd);
			return rc == 0 ? 1 : rc;
		}
		if (!ok)
			break;
	}
	return rc;
}
#endif

static int trace_exit(const struct ele_cli_cmd *cmd, const struct ele_trace_rec *tr, uint32_t id, enum ele_commit st,
		      int rc, unsigned int done)
{
	struct ele_trace_line l;

	if (cmd->trace_fd < 0)
		return rc;
	memset(&l, 0, sizeof(l));
	l.exit_code = rc;
#ifdef ELE_BOARD_VALIDATION
	if (cmd->op == ELE_CLI_PROBE)
		return trace_probe(cmd->trace_fd, id, rc, done);
#else
	(void)done;
#endif
	switch (cmd->op) {
	case ELE_CLI_GEN:
		l.op = ELE_TRACE_GENERATE;
		l.rec = tr;
		l.has_key_id = id != 0;	/* 0 is never a returned key */
		l.key_id = id;
		l.claimed = ele_commit_name(st);
		break;
	case ELE_CLI_DEL:
		l.op = ELE_TRACE_DELETE;
		l.rec = tr;
		l.has_key_id = true;
		l.key_id = cmd->key_id;
		l.claimed = ele_commit_name(st);
		break;
	case ELE_CLI_SIGN:
		l.op = ELE_TRACE_SIGN;
		l.has_key_id = true;
		l.key_id = cmd->key_id;
		break;
	case ELE_CLI_ATTEST:
		l.op = ELE_TRACE_ATTEST;
		break;
	case ELE_CLI_PUT:
		l.op = ELE_TRACE_DATA_PUT;
		l.has_key_id = true;
		l.key_id = cmd->data_id;
		l.claimed = ele_commit_name(st);
		break;
	case ELE_CLI_GET:
		l.op = ELE_TRACE_DATA_GET;
		l.has_key_id = true;
		l.key_id = cmd->data_id;
		break;
	case ELE_CLI_PUB:
		l.op = ELE_TRACE_PUB_KEY;
		l.has_key_id = true;
		l.key_id = cmd->key_id;
		break;
	case ELE_CLI_PROBE:	/* traced by trace_probe */
		break;
	}
	if (ele_trace_write(cmd->trace_fd, &l) != 0) {
		fprintf(stderr, "ele_client: cannot write the trace to fd %d\n", cmd->trace_fd);
		return rc == 0 ? 1 : rc;
	}
	return rc;
}

/* --trace-fd: the descriptor must be open for writing before any HSM call,
 * so an update never commits in the enclave behind an exit that says the
 * trace failed, and a closed number is never taken by a descriptor the run
 * opens later. A full device still fails only at the write (trace_exit). */
static int trace_fd_writable(int fd)
{
	int fl;

	if (fd < 0)
		return 1;
	fl = fcntl(fd, F_GETFL);
	if (fl < 0)
		return 0;
	fl &= O_ACCMODE;
	return fl == O_WRONLY || fl == O_RDWR;
}

int main(int argc, char **argv)
{
	struct ele_cli_cmd cmd;
	struct ele_trace_rec tr;
	enum ele_commit st = ELE_NOT_COMMITTED;
	uint32_t id = 0;
	unsigned int done = 0;
	int rc;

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
	if (!trace_fd_writable(cmd.trace_fd)) {
		fprintf(stderr, "ele_client: trace fd %d is not open for writing; nothing was sent to the enclave\n",
			cmd.trace_fd);
		return 2;
	}
	/* Nothing sent until an update call goes through the recorder. */
	ele_trace_wrap(&tr, NULL, NULL);
	rc = run_command(&cmd, &tr, &id, &st, &done);
	return trace_exit(&cmd, &tr, id, st, rc, done);
}
