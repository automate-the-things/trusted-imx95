/* Argument handling of the ele_client command line. PROVISIONAL.
 * No vendor header: it is tested on the host (test/ele_client_test.sh).
 * Every number is parsed strictly and the whole command line is validated
 * before any HSM service is opened. The key-store nonce is a credential: it
 * is read from a file descriptor, never from the argument list.
 */
#ifndef ELE_CLI_ARGS_H
#define ELE_CLI_ARGS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "ele_client.h"

enum ele_cli_op { ELE_CLI_GEN, ELE_CLI_SIGN, ELE_CLI_DEL, ELE_CLI_ATTEST, ELE_CLI_PUT, ELE_CLI_GET, ELE_CLI_PUB };

struct ele_cli_cmd {
	bool split_confirmed;	/* --split-confirmed: the caller confirmed the counter split on the device */
	bool raw;		/* --raw (sign, get, pub, attest): raw bytes, not lowercase hex */
	uint32_t store_id;
	int nonce_fd;
	enum ele_cli_op op;
	/* gen, sign and pub <key-params>: the key parameter
	 * (ele_key_params_find), never NULL for gen, sign and pub; NULL for
	 * every other command. */
	const struct ele_key_params *params;
	uint32_t key_id;
	uint32_t data_id; /* put, get: the data object's id */
	int msg_fd; /* sign: the message, put: the data, is read from this descriptor */
	/* attest (no store, no nonce): the challenge, 4 or 16 bytes, given as
	 * 8 or 32 hex digits; it is public, so it may come from argv. */
	uint8_t challenge[16];
	size_t challenge_len;
	/* attest <challenge-hex> <info-out> <sig-out>: the two output paths
	 * (pointers into argv, non-empty and distinct), or both NULL for the
	 * one-argument form, which prints the response on stdout. */
	const char *info_out;
	const char *sig_out;
	/* --trace-fd N (before the command, any command): one JSON line per
	 * operation is appended to this descriptor after the operation; -1
	 * without the option. At most 1023, never the nonce or the message
	 * descriptor. */
	int trace_fd;
};

/* Decimal digits, or 0x and hex digits. No sign, no space, no trailing
 * character, no overflow, at most UINT32_MAX. Returns 0 or -1. */
int ele_parse_u32(const char *s, uint32_t *out);

/* The command line, options first and in any order:
 *   ele_client [--split-confirmed] [--trace-fd <fd>] <store-id> <nonce-fd> gen <key-params> | del <key-id>
 *   ele_client [--split-confirmed] [--raw] [--trace-fd <fd>] <store-id> <nonce-fd> sign <key-params> <key-id> <msg-fd>
 *   ele_client [--trace-fd <fd>] <store-id> <nonce-fd> put <data-id> <data-fd>
 *   ele_client [--raw] [--trace-fd <fd>] <store-id> <nonce-fd> get <data-id> | pub <key-params> <key-id>
 *   ele_client [--raw] [--trace-fd <fd>] attest <challenge-hex>
 *   ele_client [--trace-fd <fd>] attest <challenge-hex> <info-out> <sig-out>
 * <key-params> is a name ele_key_params_find knows, listed or not. Every
 * descriptor is at most 1023; the nonce's and the trace's are shared with no
 * other. The message and the data are never arguments. Returns 0 or -1;
 * nothing is opened here. */
int ele_cli_parse(int argc, char **argv, struct ele_cli_cmd *cmd);

/* The largest message sign accepts, in bytes. */
#define ELE_MSG_MAX 65536
/* Reads the message to sign from fd to EOF into buf (cap bytes). A terminal,
 * a read error or more than cap bytes returns -1; on 0, *len is the length
 * (possibly 0). */
int ele_cli_read_msg(int fd, uint8_t *buf, size_t cap, size_t *len);

/* The one home of the credential: the text read from the descriptor and the
 * parsed value, in an anonymous mapping of its own that is locked (mlock)
 * for its whole life. ele_nonce_slot_new returns NULL when the lock fails
 * (e.g. RLIMIT_MEMLOCK), and the caller must then refuse before reading any
 * credential. ele_nonce_slot_free erases the slot and only then unlocks it. */
struct ele_nonce_slot {
	char text[18];
	uint32_t value;
};
struct ele_nonce_slot *ele_nonce_slot_new(void);
void ele_nonce_slot_free(struct ele_nonce_slot *s);

/* Read the nonce (one line, at most 16 characters) from fd into s->value,
 * parsed strictly; the text is erased on every path. Refuses a terminal.
 * Returns 0 or -1. */
int ele_nonce_slot_read(int fd, struct ele_nonce_slot *s);

/* The nonce's own strict parser: the rules of ele_parse_u32, but it
 * accumulates straight into *acc (the locked slot's value) and never calls
 * ele_parse_u32. ele_parse_u32_calls counts calls to the generic parser, for
 * a test of that. */
int ele_nonce_parse(const char *text, uint32_t *acc);
#ifdef ELE_TEST /* test build only */
extern volatile unsigned long ele_parse_u32_calls;
#endif

/* The one entry the CLI uses to obtain the nonce. Order: PR_SET_DUMPABLE 0,
 * mlockall(MCL_CURRENT|MCL_FUTURE), the locked slot, and only then the first
 * read of the descriptor. A failed lock returns ELE_CLI_NONCE_NOLOCK and reads
 * nothing; an unreadable or malformed nonce returns ELE_CLI_NONCE_BAD. On 0,
 * *out is the slot. Test hooks, only in the test build: ele_cli_lockall_override
 * replaces mlockall; ele_cli_read_hook runs just before the first read. */
#define ELE_CLI_NONCE_NOLOCK (-2)
#define ELE_CLI_NONCE_BAD (-1)
int ele_cli_open_nonce(int fd, struct ele_nonce_slot **out);
#ifdef ELE_TEST /* test build only */
extern int (*ele_cli_lockall_override)(void);
extern void (*ele_cli_read_hook)(void);
#endif

/* Make the process non-dumpable (prctl PR_SET_DUMPABLE 0) and set
 * RLIMIT_CORE to 0, so no core file or ptrace carries the credential.
 * Returns 0 or -1. */
int ele_harden_process(void);

#endif
