#ifndef ELE_TEST
#error "test-only: ele_hsm_fake.c must never be built into a production object"
#endif
/* A test double for the HSM library calls the backend makes. PROVISIONAL.
 * It is compiled against the pinned library's headers (so a prototype or a
 * structure member that drifts fails the build) and replaces libele_hsm in
 * the host tests: it records the request the backend sent and answers with a
 * configured return code. No enclave, no key, no board.
 *
 * ELE_FAKE_ERR (a number) sets the return code of generate and delete;
 * ELE_FAKE_LOG (a path) gets one line per call, for the command-line tests.
 */
#include <stdarg.h>
#include <stdio.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/prctl.h>
#endif

#include "hsm_api.h"

#include "ele_hsm_fake.h"

struct ele_fake *ele_fake_p;
struct ele_ks_seen *ks_seen;

#if defined(ELE_BOARD_VALIDATION) && defined(ELE_TEST)
/* ELE_TEST_PROBE_B3=met stands in for a met B3 condition of the probe
 * (ele_probe_b3_met, ele_client.c); unset, the probe is refused as in the
 * built client. A unit test may also set the hook itself. */
extern int ele_probe_b3_override;
static void __attribute__((constructor)) fake_probe_b3(void)
{
	const char *v = getenv("ELE_TEST_PROBE_B3");

	ele_probe_b3_override = v && strcmp(v, "met") == 0;
}
#endif

static void __attribute__((constructor)) seen_init(void)
{
	void *m = mmap(NULL, sizeof(*ks_seen), PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
	void *f = mmap(NULL, sizeof(*ele_fake_p), PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);

	if (m == MAP_FAILED || f == MAP_FAILED)
		abort();
	ks_seen = m;
	ele_fake_p = f;
}

static void note(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void note(const char *fmt, ...)
{
	const char *path = getenv("ELE_FAKE_LOG");
	FILE *f;
	va_list ap;

	if (fake.calls < 32) {
		fake.call_pid[fake.calls] = (uint32_t)getpid();
		snprintf(fake.call_name[fake.calls], sizeof(fake.call_name[0]), "%s", fmt);
	}
	fake.calls++;
	if (!path || !(f = fopen(path, "a")))
		return;
	va_start(ap, fmt);
	vfprintf(f, fmt, ap);
	va_end(ap);
	fputc('\n', f);
	fclose(f);
}

static hsm_err_t env_err(void)
{
	const char *e = getenv("ELE_FAKE_ERR");

	return fake.err ? fake.err : (hsm_err_t)(e ? strtoul(e, NULL, 0) : 0);
}

/* ELE_FAKE_MODE sets ks_mode for the command-line tests (see ele_hsm_fake.h). */
static uint32_t env_mode(void)
{
	const char *e = getenv("ELE_FAKE_MODE");

	return fake.ks_mode ? fake.ks_mode : (uint32_t)(e ? strtoul(e, NULL, 0) : 0);
}

hsm_err_t hsm_open_session(open_session_args_t *args, hsm_hdl_t *session_hdl)
{
	(void)args;
#ifdef __linux__
	note("open_session dumpable=%d", prctl(PR_GET_DUMPABLE));
#else
	note("open_session");
#endif
	if (fake.session_err)
		return (hsm_err_t)fake.session_err;
	*session_hdl = 1;
	return HSM_NO_ERROR;
}

hsm_err_t hsm_close_session(hsm_hdl_t session_hdl)
{
	(void)session_hdl;
	note("close_session");
	return (hsm_err_t)fake.session_close_err;
}

hsm_err_t hsm_open_key_store_service(hsm_hdl_t session_hdl, open_svc_key_store_args_t *args,
				     hsm_hdl_t *key_store_hdl)
{
	(void)session_hdl;
	ks_seen->flags = args->flags;
	ks_seen->id = args->key_store_identifier;
	ks_seen->nonce = args->authentication_nonce;
	ks_seen->pid = (uint32_t)getpid();
	ks_seen->calls++;
	note("key_store id=%u flags=0x%x pid=%d ppid=%d", (unsigned)args->key_store_identifier, (unsigned)args->flags,
	     (int)getpid(), (int)getppid());
	if (env_mode() == 1)
		raise(SIGKILL);
	if (env_mode() == 2)
		_exit(3);
	if (fake.ks_err)
		return (hsm_err_t)fake.ks_err;
	*key_store_hdl = 2;
	return HSM_NO_ERROR;
}

hsm_err_t hsm_close_key_store_service(hsm_hdl_t key_store_hdl)
{
	(void)key_store_hdl;
	note("close_key_store");
	/* ELE_FAKE_KS_CLOSE_FAIL=1: the close fails, as fake.ks_close_err does
	 * for a unit test. */
	if (getenv("ELE_FAKE_KS_CLOSE_FAIL"))
		return HSM_GENERAL_ERROR;
	return (hsm_err_t)fake.ks_close_err;
}

hsm_err_t hsm_open_key_management_service(hsm_hdl_t key_store_hdl, open_svc_key_management_args_t *args,
					  hsm_hdl_t *key_management_hdl)
{
	(void)key_store_hdl;
	(void)args;
	note("open_key_management");
	*key_management_hdl = 3;
	return HSM_NO_ERROR;
}

hsm_err_t hsm_close_key_management_service(hsm_hdl_t key_management_hdl)
{
	(void)key_management_hdl;
	note("close_key_management");
	return HSM_NO_ERROR;
}

hsm_err_t hsm_open_signature_generation_service(hsm_hdl_t key_store_hdl, open_svc_sign_gen_args_t *args,
						hsm_hdl_t *signature_gen_hdl)
{
	(void)key_store_hdl;
	(void)args;
	note("open_sign_gen");
	*signature_gen_hdl = 4;
	return HSM_NO_ERROR;
}

hsm_err_t hsm_close_signature_generation_service(hsm_hdl_t signature_gen_hdl)
{
	(void)signature_gen_hdl;
	note("close_sign_gen");
	return HSM_NO_ERROR;
}

/* ks_mode 3: the process dies of SIGKILL inside the update call (after the
 * child's "started" marker); 4: it exits 3 there. */
static void update_dies(void)
{
	if (env_mode() == 3)
		raise(SIGKILL);
	if (env_mode() == 4)
		_exit(3);
}

hsm_err_t hsm_generate_key(hsm_hdl_t key_management_hdl, op_generate_key_args_t *args)
{
	update_dies();
	(void)key_management_hdl;
	fake.gen_flags = args->flags;
	fake.gen_key_type = args->key_type;
	fake.gen_bit_key_sz = args->bit_key_sz;
	fake.gen_permitted_algo = args->permitted_algo;
	fake.gen_lifetime = (uint32_t)args->key_lifetime;
	fake.gen_usage = (uint32_t)args->key_usage;
	fake.gen_calls++;
	/* ELE_FAKE_ID_ZERO=1: a success reply that leaves the identifier at 0. */
	*args->key_identifier = getenv("ELE_FAKE_ID_ZERO") ? 0 : 7;
	note("generate flags=0x%x bits=%u algo=0x%x", (unsigned)args->flags, (unsigned)args->bit_key_sz,
	     (unsigned)args->permitted_algo);
	return env_err();
}

hsm_err_t hsm_delete_key(hsm_hdl_t key_management_hdl, op_delete_key_args_t *args)
{
	update_dies();
	(void)key_management_hdl;
	fake.del_flags = args->flags;
	fake.del_key = args->key_identifier;
	fake.del_calls++;
	note("delete key=%u flags=0x%x", (unsigned)args->key_identifier, (unsigned)args->flags);
	return env_err();
}

hsm_err_t hsm_open_data_storage_service(hsm_hdl_t key_store_hdl, open_svc_data_storage_args_t *args,
					hsm_hdl_t *data_storage_hdl)
{
	(void)key_store_hdl;
	note("open_data_storage flags=0x%x", (unsigned)args->flags);
	*data_storage_hdl = 5;
	return HSM_NO_ERROR;
}

hsm_err_t hsm_close_data_storage_service(hsm_hdl_t data_storage_hdl)
{
	(void)data_storage_hdl;
	note("close_data_storage");
	return HSM_NO_ERROR;
}

static FILE *data_file(uint32_t id, const char *mode)
{
	const char *base = getenv("ELE_FAKE_DATA");
	char path[512];

	if (!base || snprintf(path, sizeof(path), "%s.%u", base, (unsigned)id) >= (int)sizeof(path))
		return NULL;
	return fopen(path, mode);
}

hsm_err_t hsm_data_storage(hsm_hdl_t data_storage_hdl, op_data_storage_args_t *args)
{
	FILE *f;

	(void)data_storage_hdl;
	fake.ds_calls++;
	fake.ds_flags = args->flags;
	fake.ds_id = args->data_id;
	note("data_storage id=%u flags=0x%x size=%u", (unsigned)args->data_id, (unsigned)args->flags,
	     (unsigned)args->data_size);
	if (args->flags & HSM_OP_DATA_STORAGE_FLAGS_STORE) {
		update_dies();
		if (fake.ds_mode == 2 || args->data_size > sizeof(fake.ds_buf))
			return HSM_GENERAL_ERROR;
		memcpy(fake.ds_buf, args->data, args->data_size);
		fake.ds_len = args->data_size;
		if ((f = data_file(args->data_id, "wb"))) {
			fwrite(args->data, 1, args->data_size, f);
			fclose(f);
		}
		return env_err();
	}
	if (fake.ds_mode == 2)
		return HSM_GENERAL_ERROR;
	if ((f = data_file(args->data_id, "rb"))) {
		fake.ds_len = (uint32_t)fread(fake.ds_buf, 1, sizeof(fake.ds_buf), f);
		fclose(f);
	}
	if (fake.ds_len == 0)
		return HSM_GENERAL_ERROR;
	memcpy(args->data, fake.ds_buf, fake.ds_len < args->data_size ? fake.ds_len : args->data_size);
	args->exp_output_size = fake.ds_mode == 1 ? args->data_size + 1 : fake.ds_len;
	return HSM_NO_ERROR;
}

/* The counter-split read. Mode (fake.split_mode, else ELE_FAKE_SPLIT): 0 the
 * device reports a split with ELE HSM words, 1 a split with none for the ELE
 * HSM, 2 the read fails, 3 the read succeeds with ELE HSM words and a warning
 * rating. Any nonzero argument is recorded: the backend must
 * only ever read (a nonzero count would write the fuses). */
hsm_err_t hsm_dev_mono_counter(hsm_hdl_t sess_hdl, op_dev_mono_counter_args_t *args)
{
	const char *e = getenv("ELE_FAKE_SPLIT");
	uint32_t mode = fake.split_mode ? fake.split_mode : (uint32_t)(e ? strtoul(e, NULL, 0) : 0);

	(void)sess_hdl;
	fake.mc_calls++;
	/* The read form is the all-zero structure: any nonzero field (a fuse-word
	 * count, enforce_fuse, even the output-only warning) is recorded. */
	if (args->ele_hsm_fuse_word || args->v2x_hsm_fuse_word || args->v2x_she_fuse_word || args->enforce_fuse ||
	    args->warning)
		fake.mc_nonzero++;
	note("dev_mono_counter mode=%u", (unsigned)mode);
	if (mode == 2)
		return HSM_GENERAL_ERROR;
	args->ele_hsm_fuse_word = mode == 1 ? 0 : 2;
	args->v2x_hsm_fuse_word = mode == 1 ? 3 : 1;
	args->v2x_she_fuse_word = 1;
	/* Mode 3: a success-tagged reply with a warning rating, which the
	 * library returns as HSM_NO_ERROR with the counts copied. */
	if (mode == 3)
		args->warning = 0x10;
	return HSM_NO_ERROR;
}

/* Known bytes: information byte i is (5*i + 2) & 0xff, then the challenge;
 * signature byte i is (7*i + 3) & 0xff. Every output buffer is allocated,
 * as the pinned library does, for the caller to free. */
hsm_err_t hsm_dev_attest(hsm_hdl_t sess_hdl, op_dev_attest_args_t *args)
{
	uint16_t info = fake.attest_mode == 3 ? 600 : fake.attest_mode == 4 ? 0 : 272;
	uint16_t sig = fake.attest_mode == 2 ? 64 : 96;
	uint16_t i;

	(void)sess_hdl;
	fake.attest_calls++;
	fake.attest_ch_len = args->nounce_sz;
	if (args->nounce && args->nounce_sz <= sizeof(fake.attest_ch))
		memcpy(fake.attest_ch, args->nounce, args->nounce_sz);
	note("dev_attest len=%u", (unsigned)args->nounce_sz);
	if (fake.attest_mode == 1 || !args->nounce || (args->nounce_sz != 4 && args->nounce_sz != 16))
		return HSM_GENERAL_ERROR;
	args->uid = malloc(16);
	args->sha_rom_patch = malloc(32);
	args->sha_fw = malloc(32);
	args->rsp_nounce = malloc(16);
	args->oem_srkh = malloc(64);
	args->oem_pqc_srkh = malloc(64);
	args->info_buf = malloc(info ? info : 1);
	args->signature = malloc(sig);
	if (!args->uid || !args->sha_rom_patch || !args->sha_fw || !args->rsp_nounce || !args->oem_srkh ||
	    !args->oem_pqc_srkh || !args->info_buf || !args->signature)
		abort();
	for (i = 0; i < info; i++)
		args->info_buf[i] = (uint8_t)(5 * i + 2);
	if (info >= args->nounce_sz)
		memcpy(args->info_buf + info - args->nounce_sz, args->nounce, args->nounce_sz);
	for (i = 0; i < sig; i++)
		args->signature[i] = (uint8_t)(7 * i + 3);
	args->info_buf_sz = info;
	args->sign_sz = sig;
	return HSM_NO_ERROR;
}

/* The scheme key id 7 was generated with: the permitted algorithm of a
 * generate in this state; without one, ELE_FAKE_KEY_PARAMS=ecdsa-p384 says
 * an earlier process generated it as P-384, else it is a P-256 key. */
static uint32_t key_scheme(void)
{
	const char *e = getenv("ELE_FAKE_KEY_PARAMS");

	if (fake.gen_calls)
		return fake.gen_permitted_algo;
	if (e && strcmp(e, "ecdsa-p384") == 0)
		return (uint32_t)ALGO_ECDSA_SHA384;
	return (uint32_t)ALGO_ECDSA_SHA256;
}

/* ELE_FAKE_SIGN_SIZE=<n>: the exp_signature_size a sign reports, so a test
 * can answer a size that does not match the scheme. */
static bool env_sign_size(uint32_t *n)
{
	const char *e = getenv("ELE_FAKE_SIGN_SIZE");

	if (!e || !*e)
		return false;
	*n = (uint32_t)strtoul(e, NULL, 0);
	return true;
}

hsm_err_t hsm_generate_signature(hsm_hdl_t signature_gen_hdl, op_generate_sign_args_t *args)
{
	uint32_t i, want, sz;

	(void)signature_gen_hdl;
	fake.sign_calls++;
	fake.sign_scheme = (uint32_t)args->scheme_id;
	if (fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA256)
		want = 64;
	else if (fake.sign_scheme == (uint32_t)ALGO_ECDSA_SHA384)
		want = 96;
	else
		want = 0;
	/* Like the device, a key signs only with the scheme it was generated
	 * for: any other scheme is refused and nothing is written. */
	if (want == 0 || fake.sign_scheme != key_scheme()) {
		note("sign refused key=%u scheme=0x%x", (unsigned)args->key_identifier, (unsigned)args->scheme_id);
		return HSM_INVALID_PARAM;
	}
	/* Like firmware that enforces the declared usage: a whole message
	 * needs HSM_KEY_USAGE_SIGN_MSG, a digest HSM_KEY_USAGE_SIGN_HASH. Only
	 * a volatile key generated in this state (the board-validation probe's)
	 * is checked: the persistent key's usage is unchanged by plan 764
	 * (slice 1) and not judged here, and an earlier process's is not seen. */
	fake.sign_flags = (uint32_t)args->flags;
	if (fake.gen_calls && fake.gen_lifetime == (uint32_t)HSM_SE_KEY_STORAGE_VOLATILE &&
	    !(fake.gen_usage & ((args->flags & HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE) ? HSM_KEY_USAGE_SIGN_MSG :
										   HSM_KEY_USAGE_SIGN_HASH))) {
		fake.sign_usage_refused++;
		note("sign refused key=%u usage=0x%x flags=0x%x", (unsigned)args->key_identifier,
		     (unsigned)fake.gen_usage, (unsigned)args->flags);
		return HSM_INVALID_PARAM;
	}
	/* Known bytes: byte i is (3*i + 1) & 0xff. */
	for (i = 0; i < want && i < args->signature_size; i++)
		args->signature[i] = (uint8_t)(3 * i + 1);
	/* Like the pinned source (sab_sign_gen.c:178): signature_size is not
	 * updated by a successful sign; the response size is stored in
	 * exp_signature_size (PSA build). */
	if (fake.sign_exp_set)
		args->exp_signature_size = fake.sign_exp_size;
	else if (env_sign_size(&sz))
		args->exp_signature_size = sz;
	else
		args->exp_signature_size = want;
	/* The exact message bytes and length the library would sign, so a test
	 * can compare them with its input (a zero length, a cut at a NUL byte or
	 * the wrong buffer shows). */
	{
		const char *path = getenv("ELE_FAKE_MSG");
		FILE *f;

		if (path && (f = fopen(path, "wb")) != NULL) {
			if (args->message_size &&
			    fwrite(args->message, 1, args->message_size, f) != args->message_size)
				note("sign message capture failed");
			fclose(f);
		}
	}
	note("sign key=%u len=%u", (unsigned)args->key_identifier, (unsigned)args->message_size);
	return HSM_NO_ERROR;
}

hsm_err_t hsm_pub_key_recovery(hsm_hdl_t key_store_hdl, op_pub_key_recovery_args_t *args)
{
	const char *e = getenv("ELE_FAKE_PUB_SIZE");
	uint32_t i, want;

	(void)key_store_hdl;
	fake.pub_calls++;
	fake.pub_key = args->key_identifier;
	fake.pub_out_size = args->out_key_size;
	want = key_scheme() == (uint32_t)ALGO_ECDSA_SHA384 ? 96u : 64u;
	if (fake.pub_err) {
		note("pub refused key=%u", (unsigned)args->key_identifier);
		return (hsm_err_t)fake.pub_err;
	}
	/* Known bytes, per key: byte i is (key_id + 5*i) & 0xff. */
	for (i = 0; i < want && i < args->out_key_size; i++)
		args->out_key[i] = (uint8_t)(args->key_identifier + 5u * i);
	/* Like the pinned source (sab_key_recovery.c:66): the response size is
	 * stored in exp_out_key_size (PSA build). */
	if (fake.pub_exp_set)
		args->exp_out_key_size = (uint16_t)fake.pub_exp_size;
	else if (e && *e)
		args->exp_out_key_size = (uint16_t)strtoul(e, NULL, 0);
	else
		args->exp_out_key_size = (uint16_t)want;
	note("pub key=%u size=%u", (unsigned)args->key_identifier, (unsigned)args->out_key_size);
	return HSM_NO_ERROR;
}
