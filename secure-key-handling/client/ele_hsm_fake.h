/* State the HSM test double records (ele_hsm_fake.c). It deliberately holds
 * plain integers, so the backend test needs no vendor header. */
#ifndef ELE_HSM_FAKE_H
#define ELE_HSM_FAKE_H

#include <stdbool.h>
#include <stdint.h>

struct ele_fake {
	uint32_t err;	/* return code of generate and delete; 0 = HSM_NO_ERROR */
	uint32_t ks_mode;	/* key store open: 1 = the process dies of SIGKILL, 2 = exits 3; 3 and 4 the same inside the generate/delete update call */
	uint32_t gen_flags, gen_key_type, gen_calls;
	uint32_t gen_bit_key_sz, gen_permitted_algo; /* generate: size and permitted algorithm sent */
	uint32_t gen_lifetime;	/* generate: the key_lifetime sent (persistent or volatile) */
	uint32_t gen_usage;	/* generate: the key_usage sent */
	uint32_t sign_flags;	/* sign: the flags sent (input message or digest) */
	uint32_t sign_usage_refused;	/* signs refused: the input mode did not match the key's usage */
	/* nonzero: hsm_close_key_store_service / hsm_close_session fail with it */
	uint32_t ks_close_err, session_close_err;
	uint32_t del_flags, del_key, del_calls;
	uint32_t sign_calls;
	uint32_t sign_scheme;	/* scheme_id the last sign sent */
	uint32_t sign_exp_size;	/* exp_signature_size the double reports ... */
	bool sign_exp_set;	/* ... when set; otherwise the scheme's size (64 or 96) */
	uint32_t calls;
	uint32_t session_err, ks_err;	/* nonzero: open_session / open_key_store fail with it */
	/* The counter-split read (hsm_dev_mono_counter): mode 0 configured, 1 no
	 * ELE HSM words, 2 the read fails (else ELE_FAKE_SPLIT); its calls, and
	 * the calls that carried any nonzero argument (must stay 0). */
	uint32_t split_mode, mc_calls, mc_nonzero;
	/* hsm_dev_attest: mode 0 answers like a version-3 device (a 272-byte
	 * information buffer ending in the challenge, a 96-byte signature),
	 * 1 fails, 2 answers a 64-byte signature, 3 a 600-byte information
	 * buffer, 4 an empty one. The calls, and the challenge length and bytes
	 * of the last call. */
	uint32_t attest_mode, attest_calls, attest_ch_len;
	uint8_t attest_ch[16];
	/* Data storage: mode 0 keeps one object (and, with ELE_FAKE_DATA set,
	 * a file ELE_FAKE_DATA.<id> per object so a later process reads it);
	 * 1 a retrieve reports one byte more than the caller's buffer; 2 every
	 * data call fails. The calls, the last flags, id and length. */
	uint32_t ds_mode, ds_calls, ds_flags, ds_id, ds_len;
	uint8_t ds_buf[2048];
	/* hsm_pub_key_recovery: X then Y of the key's curve (64 or 96 bytes,
	 * byte i is (key_id + 5*i) & 0xff); pub_err nonzero fails the call with
	 * it; pub_exp_size is the exp_out_key_size reported when pub_exp_set
	 * (else ELE_FAKE_PUB_SIZE, else the curve's size). The calls, the last
	 * key id and the out_key_size sent. */
	uint32_t pub_calls, pub_key, pub_out_size, pub_err, pub_exp_size;
	bool pub_exp_set;
	/* One entry per library call, in order: the pid it ran in and the first
	 * 15 characters of its format string (open_session, key_store, ...). */
	uint32_t call_pid[32];
	char call_name[32][16];
};

/* The double's state lives in a MAP_SHARED mapping: the backend runs every
 * library call of an operation in a forked child, and the parent reads the
 * counters and the call log the child wrote. */
extern struct ele_fake *ele_fake_p;
#define fake (*ele_fake_p)

/* What the key store open saw. The backend runs that call in a forked child,
 * so the record is in a MAP_SHARED mapping the parent can read. */
struct ele_ks_seen {
	uint32_t flags, id, nonce;
	uint32_t pid;			/* the pid the library call ran in */
	uint32_t calls;
	uint32_t hook_calls, hook_nonzero;	/* the test's wipe hook, run in the child */
	uint32_t scrubs, scrub_bytes;		/* the test's scrub hook, run in the child */
	uint32_t ev_n;				/* the test's event hook: the ordered event log */
	char ev[8][16];
};

extern struct ele_ks_seen *ks_seen;

#endif
