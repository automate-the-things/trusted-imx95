/* Host tests of the ele_client argument handling (no vendor header). */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/prctl.h>
#endif

#include "ele_cli_args.h"
#include "ele_client.h"

static int fails;

#define CHECK(cond, what)                                                     \
	do {                                                                  \
		if (!(cond)) {                                                \
			printf("FAIL %s (line %d)\n", what, __LINE__);        \
			fails++;                                              \
		}                                                             \
	} while (0)

static int parse(const char *a, const char *b, const char *c, const char *d, const char *e)
{
	char *argv[7] = { (char *)"ele_client", (char *)a, (char *)b, (char *)c, (char *)d, (char *)e, NULL };
	struct ele_cli_cmd cmd;
	int argc = e ? 6 : d ? 5 : 4;

	return ele_cli_parse(argc, argv, &cmd);
}

/* sign <key-params> <key-id> <msg-fd> on store 1, nonce fd 3; a NULL last
 * word drops it. */
static int parse_sign(const char *kp, const char *id, const char *fd)
{
	char *argv[8] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"sign",
			  (char *)kp, (char *)id, (char *)fd, NULL };
	struct ele_cli_cmd cmd;

	return ele_cli_parse(fd ? 7 : 6, argv, &cmd);
}

/* attest <challenge-hex>: 8 or 32 hex digits, nothing after, no
 * --split-confirmed, and no credential or message descriptors. */
static void attest_args(void)
{
	static const char *const bad[] = { "", "0", "001122", "0011223344", "001122334455667788",
					   "00112233445566778899aabbccddeeff00", "0g112233", "0x112233",
					   " 0112233", "0011223 ", "-0112233" };
	struct ele_cli_cmd cmd;
	size_t k;

	{
		char *argv[] = { (char *)"ele_client", (char *)"attest", (char *)"0a0B0c0D", NULL };

		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(3, argv, &cmd) == 0 && cmd.op == ELE_CLI_ATTEST && cmd.challenge_len == 4 &&
			      cmd.challenge[0] == 0x0a && cmd.challenge[1] == 0x0b && cmd.challenge[2] == 0x0c &&
			      cmd.challenge[3] == 0x0d && !cmd.raw && cmd.nonce_fd == -1 && cmd.msg_fd == -1 &&
			      !cmd.info_out && !cmd.sig_out,
		      "attest with 8 hex digits: a 4-byte challenge, no descriptors, no output paths");
	}
	{
		char *argv[] = { (char *)"ele_client", (char *)"--raw", (char *)"attest",
				 (char *)"00112233445566778899aabbccddeeff", NULL };

		memset(&cmd, 0, sizeof(cmd));
		CHECK(ele_cli_parse(4, argv, &cmd) == 0 && cmd.op == ELE_CLI_ATTEST && cmd.raw && cmd.challenge_len == 16 &&
			      cmd.challenge[15] == 0xff && cmd.challenge[8] == 0x88,
		      "--raw attest with 32 hex digits: a 16-byte challenge");
	}
	for (k = 0; k < sizeof(bad) / sizeof(bad[0]); k++) {
		char *argv[] = { (char *)"ele_client", (char *)"attest", (char *)bad[k], NULL };

		CHECK(ele_cli_parse(3, argv, &cmd) != 0, "a challenge that is not 8 or 32 hex digits is refused");
	}
	{
		char *a1[] = { (char *)"ele_client", (char *)"attest", NULL };
		char *a2[] = { (char *)"ele_client", (char *)"attest", (char *)"00112233", (char *)"x", NULL };
		char *a3[] = { (char *)"ele_client", (char *)"--split-confirmed", (char *)"attest", (char *)"00112233", NULL };
		char *a4[] = { (char *)"ele_client", (char *)"5", (char *)"attest", NULL };

		CHECK(ele_cli_parse(2, a1, &cmd) != 0, "attest without a challenge is refused");
		CHECK(ele_cli_parse(4, a2, &cmd) != 0, "attest with an extra argument is refused");
		CHECK(ele_cli_parse(4, a3, &cmd) != 0, "--split-confirmed attest is refused");
		CHECK(ele_cli_parse(3, a4, &cmd) != 0, "a two-argument form that is not attest is refused");
	}
}

/* attest <challenge-hex> <info-out> <sig-out>: exactly one or exactly three
 * arguments after attest; the paths are non-empty and distinct, and --raw
 * and --split-confirmed do not combine with them. */
static void attest_files_args(void)
{
	static const char ch[] = "00112233445566778899aabbccddeeff";
	struct ele_cli_cmd cmd;

	{
		char *argv[] = { (char *)"ele_client", (char *)"attest", (char *)ch, (char *)"out/info.bin",
				 (char *)"out/sig.bin", NULL };

		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, argv, &cmd) == 0 && cmd.op == ELE_CLI_ATTEST && cmd.challenge_len == 16 &&
			      !cmd.raw && cmd.nonce_fd == -1 && cmd.msg_fd == -1 && cmd.info_out == argv[3] &&
			      cmd.sig_out == argv[4],
		      "attest with two paths: the paths point into argv");
	}
	{
		char *argv[] = { (char *)"ele_client", (char *)"attest", (char *)"0a0b0c0d", (char *)"i", (char *)"s", NULL };

		CHECK(ele_cli_parse(5, argv, &cmd) == 0 && cmd.challenge_len == 4 && cmd.info_out == argv[3] &&
			      cmd.sig_out == argv[4],
		      "attest with a 4-byte challenge and two paths");
	}
	{
		char *two[] = { (char *)"ele_client", (char *)"attest", (char *)ch, (char *)"i", NULL };
		char *four[] = { (char *)"ele_client", (char *)"attest", (char *)ch, (char *)"i", (char *)"s",
				 (char *)"t", NULL };
		char *e1[] = { (char *)"ele_client", (char *)"attest", (char *)ch, (char *)"", (char *)"s", NULL };
		char *e2[] = { (char *)"ele_client", (char *)"attest", (char *)ch, (char *)"i", (char *)"", NULL };
		char *same[] = { (char *)"ele_client", (char *)"attest", (char *)ch, (char *)"o", (char *)"o", NULL };
		char *raw[] = { (char *)"ele_client", (char *)"--raw", (char *)"attest", (char *)ch, (char *)"i",
				(char *)"s", NULL };
		char *split[] = { (char *)"ele_client", (char *)"--split-confirmed", (char *)"attest", (char *)ch,
				  (char *)"i", (char *)"s", NULL };
		char *badch[] = { (char *)"ele_client", (char *)"attest", (char *)"001122", (char *)"i", (char *)"s", NULL };

		CHECK(ele_cli_parse(4, two, &cmd) != 0, "attest with two arguments is refused");
		CHECK(ele_cli_parse(6, four, &cmd) != 0, "attest with four arguments is refused");
		CHECK(ele_cli_parse(5, e1, &cmd) != 0, "attest with an empty information path is refused");
		CHECK(ele_cli_parse(5, e2, &cmd) != 0, "attest with an empty signature path is refused");
		CHECK(ele_cli_parse(5, same, &cmd) != 0, "attest with two equal paths is refused");
		CHECK(ele_cli_parse(6, raw, &cmd) != 0, "--raw attest with paths is refused");
		CHECK(ele_cli_parse(6, split, &cmd) != 0, "--split-confirmed attest with paths is refused");
		CHECK(ele_cli_parse(5, badch, &cmd) != 0, "attest with paths and a bad challenge is refused");
	}
}

/* --trace-fd N: an option before the command, for every command (attest
 * too); N is a strict number of at most 1023 and is neither the nonce nor
 * the message descriptor. Without it there is no trace (-1). */
static void trace_fd_args(void)
{
	static const char ch[] = "00112233445566778899aabbccddeeff";
	struct ele_cli_cmd cmd;

	{
		char *gen[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p256", NULL };
		char *sign[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"sign", (char *)"ecdsa-p256", (char *)"7", (char *)"6", NULL };
		char *att[] = { (char *)"ele_client", (char *)"attest", (char *)ch, NULL };

		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, gen, &cmd) == 0 && cmd.trace_fd == -1, "gen without --trace-fd has no trace");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(7, sign, &cmd) == 0 && cmd.trace_fd == -1, "sign without --trace-fd has no trace");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(3, att, &cmd) == 0 && cmd.trace_fd == -1, "attest without --trace-fd has no trace");
	}
	{
		char *gen[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"9", (char *)"1", (char *)"3",
				(char *)"gen", (char *)"ecdsa-p256", NULL };
		char *gen2[] = { (char *)"ele_client", (char *)"--split-confirmed", (char *)"--trace-fd", (char *)"1023",
				 (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p256", NULL };
		char *sign[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"0x9", (char *)"--raw", (char *)"1",
				 (char *)"3", (char *)"sign", (char *)"ecdsa-p256", (char *)"7", (char *)"6", NULL };
		char *del[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"0", (char *)"1", (char *)"3",
				(char *)"del", (char *)"7", NULL };
		char *att[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"9", (char *)"attest", (char *)ch, NULL };
		char *attf[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"9", (char *)"attest", (char *)ch,
				 (char *)"i", (char *)"s", NULL };

		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(7, gen, &cmd) == 0 && cmd.op == ELE_CLI_GEN && cmd.trace_fd == 9 && cmd.nonce_fd == 3 &&
			      cmd.store_id == 1 && !cmd.split_confirmed,
		      "--trace-fd 9 gen: the trace descriptor is 9");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(8, gen2, &cmd) == 0 && cmd.trace_fd == 1023 && cmd.split_confirmed,
		      "--trace-fd 1023 with --split-confirmed is accepted");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(10, sign, &cmd) == 0 && cmd.op == ELE_CLI_SIGN && cmd.trace_fd == 9 && cmd.raw &&
			      cmd.msg_fd == 6,
		      "--trace-fd 0x9 --raw sign is accepted");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(7, del, &cmd) == 0 && cmd.op == ELE_CLI_DEL && cmd.trace_fd == 0,
		      "--trace-fd 0 del is accepted");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, att, &cmd) == 0 && cmd.op == ELE_CLI_ATTEST && cmd.trace_fd == 9 &&
			      !cmd.info_out,
		      "--trace-fd 9 attest is accepted");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(7, attf, &cmd) == 0 && cmd.trace_fd == 9 && cmd.info_out == attf[5] &&
			      cmd.sig_out == attf[6],
		      "--trace-fd 9 attest with two paths is accepted");
	}
	{
		static const char *const bad[] = { "1024", "4294967295", "-1", "+9", " 9", "9 ", "9x", "", "0x", "09z" };
		size_t i;

		for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
			char *gen[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)bad[i], (char *)"1", (char *)"3",
					(char *)"gen", (char *)"ecdsa-p256", NULL };

			CHECK(ele_cli_parse(7, gen, &cmd) != 0, "--trace-fd with a value that is not a number up to 1023 is refused");
		}
	}
	{
		char *nonce[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"3", (char *)"1", (char *)"3",
				  (char *)"gen", (char *)"ecdsa-p256", NULL };
		char *nonce_hex[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"0x3", (char *)"1", (char *)"3",
				      (char *)"del", (char *)"7", NULL };
		char *msg[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"6", (char *)"1", (char *)"3",
				(char *)"sign", (char *)"ecdsa-p256", (char *)"7", (char *)"6", NULL };
		char *twice[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"9", (char *)"--trace-fd", (char *)"8",
				  (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p256", NULL };
		char *novalue[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"--trace-fd", NULL };
		char *last[] = { (char *)"ele_client", (char *)"--trace-fd", NULL };
		char *opt_value[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"--raw", (char *)"1", (char *)"3",
				      (char *)"gen", (char *)"ecdsa-p256", NULL };
		char *after_gen[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p256",
				      (char *)"--trace-fd", (char *)"9", NULL };
		char *after_sign[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"sign", (char *)"ecdsa-p256", (char *)"7", (char *)"6",
				       (char *)"--trace-fd", (char *)"9", NULL };
		char *after_store[] = { (char *)"ele_client", (char *)"1", (char *)"--trace-fd", (char *)"9", (char *)"3",
					(char *)"gen", (char *)"ecdsa-p256", NULL };
		char *joined[] = { (char *)"ele_client", (char *)"--trace-fd=9", (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p256", NULL };

		CHECK(ele_cli_parse(7, nonce, &cmd) != 0, "--trace-fd equal to the nonce descriptor is refused");
		CHECK(ele_cli_parse(7, nonce_hex, &cmd) != 0, "--trace-fd 0x3 equal to the nonce descriptor 3 is refused");
		CHECK(ele_cli_parse(9, msg, &cmd) != 0, "--trace-fd equal to the message descriptor is refused");
		CHECK(ele_cli_parse(9, twice, &cmd) != 0, "--trace-fd given twice is refused");
		CHECK(ele_cli_parse(4, novalue, &cmd) != 0, "--trace-fd without a value is refused");
		CHECK(ele_cli_parse(2, last, &cmd) != 0, "--trace-fd alone is refused");
		CHECK(ele_cli_parse(7, opt_value, &cmd) != 0, "--trace-fd followed by another option is refused");
		CHECK(ele_cli_parse(7, after_gen, &cmd) != 0, "--trace-fd after gen is refused");
		CHECK(ele_cli_parse(9, after_sign, &cmd) != 0, "--trace-fd after sign is refused");
		CHECK(ele_cli_parse(7, after_store, &cmd) != 0, "--trace-fd after the store identifier is refused");
		CHECK(ele_cli_parse(6, joined, &cmd) != 0, "--trace-fd=9 (one word) is refused");
	}
}

/* Feeds len bytes of 0x5a through a pipe into ele_cli_read_msg with the
 * data cap; returns its result and the length it read. */
static int data_from_pipe(size_t len, size_t *got)
{
	static uint8_t src[ELE_DATA_MAX + 1], buf[ELE_DATA_MAX];
	int p[2];
	int rc;

	memset(src, 0x5a, sizeof(src));
	memset(buf, 0, sizeof(buf));
	*got = 0;
	if (len > sizeof(src) || pipe(p) != 0)
		return -2;
	if (write(p[1], src, len) != (ssize_t)len) {
		close(p[0]);
		close(p[1]);
		return -2;
	}
	close(p[1]);
	rc = ele_cli_read_msg(p[0], buf, ELE_DATA_MAX, got);
	close(p[0]);
	if (rc == 0 && *got && (buf[0] != 0x5a || buf[*got - 1] != 0x5a))
		return -3;
	return rc;
}

/* put DATA-ID DATA-FD and get DATA-ID [--raw]: strict numbers, the data
 * descriptor is a number up to 1023 and not the nonce descriptor, and the
 * data is read to EOF under ELE_DATA_MAX, never truncated. */
static void data_args(void)
{
	struct ele_cli_cmd cmd;
	size_t got;

	{
		char *put[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"put", (char *)"0x10", (char *)"6", NULL };
		char *get[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"get", (char *)"16", NULL };
		char *rget[] = { (char *)"ele_client", (char *)"--raw", (char *)"1", (char *)"3", (char *)"get", (char *)"16",
				 NULL };
		char *tput[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"9", (char *)"1", (char *)"3",
				 (char *)"put", (char *)"7", (char *)"6", NULL };

		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(6, put, &cmd) == 0 && cmd.op == ELE_CLI_PUT && cmd.store_id == 1 && cmd.nonce_fd == 3 &&
			      cmd.data_id == 16 && cmd.msg_fd == 6 && !cmd.raw && cmd.trace_fd == -1,
		      "put 0x10 6: data id 16 from descriptor 6");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, get, &cmd) == 0 && cmd.op == ELE_CLI_GET && cmd.data_id == 16 && !cmd.raw &&
			      cmd.msg_fd == -1,
		      "get 16: no data descriptor");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(6, rget, &cmd) == 0 && cmd.op == ELE_CLI_GET && cmd.raw, "--raw get is accepted");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(8, tput, &cmd) == 0 && cmd.op == ELE_CLI_PUT && cmd.trace_fd == 9,
		      "--trace-fd 9 put is accepted");
	}
	{
		static const char *const bad[] = { "-1", "+1", " 1", "1 ", "1x", "", "0x", "0x0x1", "4294967296" };
		size_t i;

		for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
			CHECK(parse("1", "3", "put", bad[i], "6") != 0, "put with a data id that is not a strict number is refused");
			CHECK(parse("1", "3", "get", bad[i], NULL) != 0, "get with a data id that is not a strict number is refused");
			CHECK(parse("1", "3", "put", "7", bad[i]) != 0, "put with a descriptor that is not a strict number is refused");
		}
	}
	{
		char *rput[] = { (char *)"ele_client", (char *)"--raw", (char *)"1", (char *)"3", (char *)"put", (char *)"7",
				 (char *)"6", NULL };
		char *sput[] = { (char *)"ele_client", (char *)"--split-confirmed", (char *)"1", (char *)"3", (char *)"put",
				 (char *)"7", (char *)"6", NULL };
		char *sget[] = { (char *)"ele_client", (char *)"--split-confirmed", (char *)"1", (char *)"3", (char *)"get",
				 (char *)"7", NULL };
		char *tmsg[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"6", (char *)"1", (char *)"3",
				 (char *)"put", (char *)"7", (char *)"6", NULL };

		CHECK(parse("1", "3", "put", "7", "3") != 0, "put with the data descriptor equal to the nonce descriptor is refused");
		CHECK(parse("1", "3", "put", "7", "0x3") != 0, "put with data descriptor 0x3 equal to the nonce descriptor is refused");
		CHECK(parse("1", "3", "put", "7", "1024") != 0, "put with a data descriptor above 1023 is refused");
		CHECK(parse("1", "3", "put", "7", NULL) != 0, "put without a data descriptor is refused");
		CHECK(parse("1", "3", "put", "7", "-") != 0, "put with data on argv is refused");
		CHECK(parse("1", "3", "get", NULL, NULL) != 0, "get without a data id is refused");
		CHECK(parse("1", "3", "get", "7", "6") != 0, "get with an extra argument is refused");
		CHECK(ele_cli_parse(7, rput, &cmd) != 0, "--raw put is refused");
		CHECK(ele_cli_parse(7, sput, &cmd) != 0, "--split-confirmed put is refused");
		CHECK(ele_cli_parse(6, sget, &cmd) != 0, "--split-confirmed get is refused");
		CHECK(ele_cli_parse(8, tmsg, &cmd) != 0, "--trace-fd equal to the data descriptor is refused");
	}
	CHECK(data_from_pipe(1, &got) == 0 && got == 1, "one byte of data is read");
	CHECK(data_from_pipe(ELE_DATA_MAX, &got) == 0 && got == ELE_DATA_MAX, "ELE_DATA_MAX bytes are read to EOF");
	CHECK(data_from_pipe(ELE_DATA_MAX + 1, &got) != 0 && got == 0,
	      "one byte over ELE_DATA_MAX is refused, never truncated");
	{
		int t = open("/dev/ptmx", O_RDWR | O_NOCTTY);
		uint8_t b[4];

		if (t < 0 || !isatty(t)) {
			printf("skip: no terminal for the descriptor check\n");
		} else {
			got = 0;
			CHECK(ele_cli_read_msg(t, b, sizeof(b), &got) != 0 && got == 0, "a terminal as the data descriptor is refused");
		}
		if (t >= 0)
			close(t);
	}
}

/* pub <key-params> <key-id>: a read of the public coordinates; the
 * parameter is a known name, the key id a strict number, --raw accepted,
 * --split-confirmed refused (no update). */
static void pub_args(void)
{
	struct ele_cli_cmd cmd;
	char *pub[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"pub", (char *)"ecdsa-p384", (char *)"7",
			NULL };
	char *rpub[] = { (char *)"ele_client", (char *)"--raw", (char *)"1", (char *)"3", (char *)"pub",
			 (char *)"ecdsa-p256", (char *)"0x7", NULL };
	char *spub[] = { (char *)"ele_client", (char *)"--split-confirmed", (char *)"1", (char *)"3", (char *)"pub",
			 (char *)"ecdsa-p256", (char *)"7", NULL };
	char *tpub[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"9", (char *)"1", (char *)"3", (char *)"pub",
			 (char *)"ecdsa-p256", (char *)"7", NULL };
	char *tnonce[] = { (char *)"ele_client", (char *)"--trace-fd", (char *)"3", (char *)"1", (char *)"3",
			   (char *)"pub", (char *)"ecdsa-p256", (char *)"7", NULL };
	char *mldsa[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"pub", (char *)"ml-dsa-65", (char *)"7",
			  NULL };
	static const char *const bad[] = { "-1", "+1", " 1", "1x", "", "0x", "4294967296" };
	size_t i;

	memset(&cmd, 0xaa, sizeof(cmd));
	CHECK(ele_cli_parse(6, pub, &cmd) == 0 && cmd.op == ELE_CLI_PUB && cmd.params &&
		      !strcmp(cmd.params->name, "ecdsa-p384") && cmd.key_id == 7 && cmd.store_id == 1 &&
		      cmd.nonce_fd == 3 && cmd.msg_fd == -1 && !cmd.raw && !cmd.split_confirmed && cmd.trace_fd == -1,
	      "pub ecdsa-p384 7: key 7, parameter ecdsa-p384");
	memset(&cmd, 0xaa, sizeof(cmd));
	CHECK(ele_cli_parse(7, rpub, &cmd) == 0 && cmd.op == ELE_CLI_PUB && cmd.raw && cmd.key_id == 7 &&
		      !strcmp(cmd.params->name, "ecdsa-p256"),
	      "--raw pub is accepted");
	memset(&cmd, 0xaa, sizeof(cmd));
	CHECK(ele_cli_parse(8, tpub, &cmd) == 0 && cmd.op == ELE_CLI_PUB && cmd.trace_fd == 9,
	      "--trace-fd 9 pub is accepted");
	/* A known but unlisted parameter parses: the CLI refuses it, exit 4. */
	memset(&cmd, 0xaa, sizeof(cmd));
	CHECK(ele_cli_parse(6, mldsa, &cmd) == 0 && cmd.op == ELE_CLI_PUB && cmd.params && !cmd.params->listed,
	      "pub ml-dsa-65 parses; the parameter is not listed");
	CHECK(ele_cli_parse(7, spub, &cmd) != 0, "--split-confirmed pub is refused");
	CHECK(ele_cli_parse(8, tnonce, &cmd) != 0, "--trace-fd equal to the nonce descriptor is refused for pub");
	CHECK(parse("1", "3", "pub", "ecdsa-p521", "7") != 0, "pub with an unknown key parameter is refused (exit 2)");
	CHECK(parse("1", "3", "pub", "ECDSA-P256", "7") != 0, "pub with a parameter in another case is refused");
	CHECK(parse("1", "3", "pub", "7", NULL) != 0, "pub without a key parameter is refused");
	CHECK(parse("1", "3", "pub", "ecdsa-p256", NULL) != 0, "pub without a key id is refused");
	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
		CHECK(parse("1", "3", "pub", "ecdsa-p256", bad[i]) != 0, "pub with a key id that is not a strict number is refused");
	{
		char *extra[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"pub", (char *)"ecdsa-p256",
				  (char *)"7", (char *)"6", NULL };

		CHECK(ele_cli_parse(7, extra, &cmd) != 0, "pub with an extra argument is refused");
	}
}

static int nonce_from(const char *text, uint32_t *v)
{
	int p[2];
	int rc;

	if (pipe(p) != 0)
		return -2;
	if (write(p[1], text, strlen(text)) < 0) {
		close(p[0]);
		close(p[1]);
		return -2;
	}
	close(p[1]);
	{
		struct ele_nonce_slot s;

		memset(&s, 0, sizeof(s));
		rc = ele_nonce_slot_read(p[0], &s);
		*v = s.value;
	}
	close(p[0]);
	return rc;
}

static int hook_calls, lock_calls;

static int lock_fail(void)
{
	lock_calls++;
	return -1;
}

static int lock_ok(void)
{
	lock_calls++;
	return 0;
}

static void read_hook(void)
{
	/* The read hook runs after a successful lock only. */
	hook_calls++;
}

int main(void)
{
	uint32_t v = 0;

	attest_args();
	attest_files_args();
	trace_fd_args();
	data_args();
	pub_args();
	CHECK(ele_parse_u32("4294967295", &v) == 0 && v == 4294967295u, "UINT32_MAX accepted");
	CHECK(ele_parse_u32("0x10", &v) == 0 && v == 16, "hex accepted");
	CHECK(ele_parse_u32("4294967297", &v) != 0, "2^32+1 refused");
	CHECK(ele_parse_u32("4294967296", &v) != 0, "2^32 refused");
	CHECK(ele_parse_u32("99999999999999999999999", &v) != 0, "overflow refused");
	CHECK(ele_parse_u32("1junk", &v) != 0, "trailing characters refused");
	CHECK(ele_parse_u32("-1", &v) != 0, "minus sign refused");
	CHECK(ele_parse_u32("+1", &v) != 0, "plus sign refused");
	CHECK(ele_parse_u32(" 1", &v) != 0, "leading space refused");
	CHECK(ele_parse_u32("1 ", &v) != 0, "trailing space refused");
	CHECK(ele_parse_u32("", &v) != 0, "empty refused");
	CHECK(ele_parse_u32("0x", &v) != 0, "bare 0x refused");
	CHECK(ele_parse_u32("0x-1", &v) != 0, "signed hex refused");
	CHECK(ele_parse_u32("0x0x7", &v) != 0, "repeated 0x refused");
	CHECK(ele_parse_u32("0X0x7", &v) != 0, "0X0x refused");
	CHECK(ele_parse_u32("0x0X7", &v) != 0, "0x0X refused");
	CHECK(ele_parse_u32("0xg", &v) != 0, "non-hex digit refused");
	CHECK(ele_parse_u32("0x100000000", &v) != 0, "hex overflow refused");
	CHECK(ele_parse_u32("0xFFFFFFFF", &v) == 0 && v == 0xffffffffu, "hex max accepted");
	CHECK(ele_parse_u32("7", &v) == 0 && v == 7, "7 accepted");
	CHECK(ele_parse_u32("0x7", &v) == 0 && v == 7, "0x7 accepted");
	CHECK(ele_parse_u32("0X7", &v) == 0 && v == 7, "0X7 accepted");
	CHECK(parse("1", "3", "del", "0x0x7", NULL) != 0, "del 0x0x7 refused");
	CHECK(parse("0x0x1", "3", "gen", "ecdsa-p256", NULL) != 0, "store id 0x0x1 refused");
	CHECK(nonce_from("0x0x7\n", &v) != 0, "nonce 0x0x7 refused");
	CHECK(ele_parse_u32(NULL, &v) != 0, "null refused");

	/* The nonce has its own parser: the same strict cases, and the nonce
	 * path never calls the generic ele_parse_u32. */
	{
		static const struct { const char *t; int ok; uint32_t v; } c[] = {
			{ "7", 1, 7 }, { "0x7", 1, 7 }, { "0X7", 1, 7 },
			{ "4294967295", 1, 4294967295u }, { "0xFFFFFFFF", 1, 0xffffffffu },
			{ "0x0x7", 0, 0 }, { "0X0x7", 0, 0 }, { "0x", 0, 0 }, { "", 0, 0 },
			{ "+7", 0, 0 }, { " 7", 0, 0 }, { "7 ", 0, 0 }, { "-1", 0, 0 },
			{ "4294967296", 0, 0 }, { "0x100000000", 0, 0 },
			{ "99999999999999999999999", 0, 0 }, { "0xg", 0, 0 },
		};
		unsigned long before;
		uint32_t acc;
		size_t i;

		before = ele_parse_u32_calls;
		for (i = 0; i < sizeof(c) / sizeof(c[0]); i++) {
			acc = 0xdeadbeefu;
			if (c[i].ok)
				CHECK(ele_nonce_parse(c[i].t, &acc) == 0 && acc == c[i].v, c[i].t);
			else
				CHECK(ele_nonce_parse(c[i].t, &acc) != 0 && acc == 0, c[i].t);
		}
		CHECK(nonce_from("0x7\n", &v) == 0 && v == 7, "nonce via the slot accepted");
		CHECK(nonce_from("+7\n", &v) != 0, "nonce via the slot +7 refused");
		CHECK(ele_parse_u32_calls == before, "the nonce path never calls ele_parse_u32");
		(void)ele_parse_u32("1", &v);
		CHECK(ele_parse_u32_calls == before + 1, "the call counter counts the generic parser");
	}

	CHECK(parse("1", "3", "gen", "ecdsa-p256", NULL) == 0, "gen ecdsa-p256 accepted");
	/* gen takes exactly one key parameter, by its full name. */
	{
		static const char *const unknown[] = { "", "ecdsa", "ecdsa-p521", "ECDSA-P256", "ecdsa-p256 ",
							"p256", "ecdsa-p25", "rsa-2048" };
		char *p384[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p384", NULL };
		char *p256[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"gen", (char *)"ecdsa-p256", NULL };
		struct ele_cli_cmd cmd;
		size_t i;

		CHECK(parse("1", "3", "gen", NULL, NULL) != 0, "gen without a key parameter refused");
		for (i = 0; i < sizeof(unknown) / sizeof(unknown[0]); i++)
			CHECK(parse("1", "3", "gen", unknown[i], NULL) != 0, "gen with an unknown key parameter refused");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, p384, &cmd) == 0 && cmd.op == ELE_CLI_GEN && cmd.params &&
			      cmd.params == ele_key_params_find("ecdsa-p384") && cmd.params->alg == ELE_KEY_ECDSA_P384,
		      "gen ecdsa-p384 sets the P-384 parameter");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, p256, &cmd) == 0 && cmd.op == ELE_CLI_GEN &&
			      cmd.params == ele_key_params_find("ecdsa-p256") && cmd.params->alg == ELE_KEY_ECDSA_P256,
		      "gen ecdsa-p256 sets the P-256 parameter");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, (char *[]){ (char *)"ele_client", (char *)"1", (char *)"3", (char *)"del",
						   (char *)"7", NULL },
				    &cmd) == 0 &&
			      cmd.params == NULL,
		      "del sets no key parameter");
	}
	CHECK(parse("1", "3", "del", "4", NULL) == 0, "del accepted");
	CHECK(parse_sign("ecdsa-p256", "4", "5") == 0, "sign ecdsa-p256 accepted");
	{
		char *p384[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"sign", (char *)"ecdsa-p384",
				 (char *)"4", (char *)"5", NULL };
		struct ele_cli_cmd cmd;

		CHECK(ele_cli_parse(7, p384, &cmd) == 0 && cmd.op == ELE_CLI_SIGN && cmd.params &&
			      cmd.params->sig_len == 96 && cmd.key_id == 4 && cmd.msg_fd == 5,
		      "sign ecdsa-p384 accepted with a 96-byte signature length");
	}
	/* A known but unlisted parameter parses: the command refuses it as
	 * unsupported (exit 4), not as a usage error. */
	{
		char *gen[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"gen", (char *)"ml-dsa-65", NULL };
		char *sign[] = { (char *)"ele_client", (char *)"1", (char *)"3", (char *)"sign", (char *)"ml-dsa-65",
				 (char *)"4", (char *)"5", NULL };
		struct ele_cli_cmd cmd;

		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(5, gen, &cmd) == 0 && cmd.op == ELE_CLI_GEN &&
			      cmd.params == ele_key_params_find("ml-dsa-65") && !cmd.params->listed,
		      "gen ml-dsa-65 parses with an unlisted parameter");
		memset(&cmd, 0xaa, sizeof(cmd));
		CHECK(ele_cli_parse(7, sign, &cmd) == 0 && cmd.op == ELE_CLI_SIGN &&
			      cmd.params == ele_key_params_find("ml-dsa-65") && !cmd.params->listed,
		      "sign ml-dsa-65 parses with an unlisted parameter");
	}
	CHECK(parse_sign("ml-dsa-66", "4", "5") != 0, "sign with an unknown ML-DSA name refused");
	CHECK(parse_sign("ecdsa-p521", "4", "5") != 0, "sign with an unknown key parameter refused");
	CHECK(parse_sign("4", "5", NULL) != 0, "sign in the old grammar (no key parameter) refused");
	CHECK(parse_sign("ecdsa-p256", "4", NULL) != 0, "sign with a key parameter but no message fd refused");
	CHECK(parse_sign("ecdsa-p256", "ecdsa-p256", "5") != 0, "sign with a key parameter for the key id refused");
	CHECK(parse("1", "3", "del", "4294967297", NULL) != 0, "del 4294967297 refused");
	CHECK(parse("1", "3", "del", "1junk", NULL) != 0, "del 1junk refused");
	CHECK(parse("1", "3", "del", "-1", NULL) != 0, "del -1 refused");
	CHECK(parse("1", "3", "del", "", NULL) != 0, "del '' refused");
	CHECK(parse_sign("ecdsa-p256", "-1", "5") != 0, "sign -1 refused");
	CHECK(parse_sign("ecdsa-p256", "4", "m") != 0, "a message on argv refused");
	CHECK(parse_sign("ecdsa-p256", "4", "3") != 0, "message fd equal to the nonce fd refused");
	CHECK(parse_sign("ecdsa-p256", "4", "1024") != 0, "message fd above 1023 refused");
	CHECK(parse("1x", "3", "gen", "ecdsa-p256", NULL) != 0, "bad store id refused");
	CHECK(parse("1", "99999", "gen", "ecdsa-p256", NULL) != 0, "bad nonce fd refused");
	CHECK(parse("1", "3", "gen", "4", NULL) != 0, "gen with a key id refused");
	CHECK(parse("1", "3", "gen", "ecdsa-p256", "4") != 0, "gen with a key parameter and a key id refused");
	CHECK(parse("1", "3", "frob", NULL, NULL) != 0, "unknown command refused");
	/* The nonce is never an argument: a number where the fd goes is a descriptor, and
	 * a nonce-sized value there is refused as one. */
	CHECK(parse("1", "305419896", "gen", "ecdsa-p256", NULL) != 0, "a nonce in argv is not accepted");

	CHECK(nonce_from("1234\n", &v) == 0 && v == 1234, "nonce from a descriptor");
	CHECK(nonce_from("0xdeadbeef", &v) == 0 && v == 0xdeadbeefu, "hex nonce, no newline");
	CHECK(nonce_from("12x\n", &v) != 0, "nonce with trailing characters refused");
	CHECK(nonce_from("-5\n", &v) != 0, "negative nonce refused");
	CHECK(nonce_from("4294967297\n", &v) != 0, "oversized nonce refused");
	CHECK(nonce_from("", &v) != 0, "empty nonce refused");
	CHECK(nonce_from("\n", &v) != 0, "blank nonce refused");
	CHECK(nonce_from("123456789012345678901234567890\n", &v) != 0, "long nonce refused");
	{
		struct ele_nonce_slot s;

		memset(&s, 0, sizeof(s));
		CHECK(ele_nonce_slot_read(-1, &s) != 0, "bad descriptor refused");
	}

	{
		char *ok[] = { "x", "--raw", "1", "3", "sign", "ecdsa-p256", "4", "5" };
		char *bad[] = { "x", "--raw", "1", "3", "del", "4" };
		char *unk[] = { "x", "--rw", "1", "3", "gen" };
		struct ele_cli_cmd cmd;

		CHECK(ele_cli_parse(8, ok, &cmd) == 0 && cmd.raw && cmd.op == ELE_CLI_SIGN, "--raw sign accepted");
		CHECK(ele_cli_parse(6, bad, &cmd) != 0, "--raw on del refused");
		CHECK(ele_cli_parse(5, unk, &cmd) != 0, "unknown option refused");
	}

	/* The process is made non-dumpable and core dumps are disabled. */
	CHECK(ele_harden_process() == 0, "hardening succeeds");
#ifdef __linux__
	CHECK(prctl(PR_GET_DUMPABLE) == 0, "process is non-dumpable");
#endif
	{
		struct rlimit rl;

		CHECK(getrlimit(RLIMIT_CORE, &rl) == 0 && rl.rlim_cur == 0 && rl.rlim_max == 0, "RLIMIT_CORE is 0");
	}

	/* The nonce slot is its own locked mapping: read, then erased on free. */
	{
		struct ele_nonce_slot *s = ele_nonce_slot_new();
		int p[2];

		CHECK(s != NULL, "nonce slot allocated and locked");
		if (s && pipe(p) == 0) {
			CHECK(write(p[1], "77\n", 3) == 3, "pipe write");
			close(p[1]);
			CHECK(ele_nonce_slot_read(p[0], s) == 0 && s->value == 77, "slot read");
			CHECK(s->text[0] == 0 && s->text[1] == 0, "text erased after the read");
			close(p[0]);
		}
		ele_nonce_slot_free(s);
	}
	/* The lock comes before the first read; a failed lock reads nothing. */
	{
		struct ele_nonce_slot *s = NULL;
		int p[2];
		char rest[8] = { 0 };

		ele_cli_lockall_override = lock_fail;
		ele_cli_read_hook = read_hook;
		if (pipe(p) == 0) {
			CHECK(write(p[1], "55\n", 3) == 3, "pipe write");
			CHECK(ele_cli_open_nonce(p[0], &s) == ELE_CLI_NONCE_NOLOCK && !s, "failed lock refused");
			CHECK(hook_calls == 0, "no read after a failed lock");
			CHECK(read(p[0], rest, 3) == 3 && !strncmp(rest, "55\n", 3), "the producer's bytes stay unread");
			close(p[0]);
			close(p[1]);
		}
		ele_cli_lockall_override = lock_ok;
		lock_calls = 0;
		if (pipe(p) == 0) {
			CHECK(write(p[1], "55\n", 3) == 3, "pipe write");
			CHECK(ele_cli_open_nonce(p[0], &s) == 0 && s && s->value == 55, "nonce read after the lock");
			CHECK(hook_calls == 1 && lock_calls == 1, "the lock ran once, before the read");
			ele_nonce_slot_free(s);
			close(p[0]);
			close(p[1]);
		}
		ele_cli_lockall_override = NULL;
		ele_cli_read_hook = NULL;
	}
	/* Fail closed: when memory cannot be locked there is no slot, so no
	 * credential is read. The test's own mlock shows whether the limit
	 * applies to this user (a privileged one ignores it). */
	{
		struct rlimit rl = { 0, 0 };
		static char page[16];
		struct ele_nonce_slot *s;

		if (setrlimit(RLIMIT_MEMLOCK, &rl) != 0) {
			CHECK(0, "RLIMIT_MEMLOCK set to 0");
		} else if (mlock(page, sizeof(page)) == 0) {
			munlock(page, sizeof(page));
			printf("skip: memory locking is not limited for this user\n");
		} else {
			s = ele_nonce_slot_new();
			CHECK(!s, "no slot when mlock fails");
			ele_nonce_slot_free(s);
		}
	}

	if (fails)
		return 1;
	printf("ele_cli_args_test: all passed\n");
	return 0;
}
