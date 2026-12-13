/* Compile-time check that the library's flag and return-code values are the
 * ones the client was written against (decision 241 path: the strict-operation
 * and monotonic-counter flags). Compiled by scripts/ele-lib-build.sh and by
 * test/ele_client_test.sh against the fetched library headers (-fsyntax-only);
 * a mismatch fails the compile. The values are from hsm_key_store.h,
 * hsm_key_generate.h, hsm_key.h, hsm_delete_key.h and hsm_utils.h at the pinned commit.
 */
#include "hsm_api.h"

#include "ele_client.h"
#include "ele_hsm_backend.h"

_Static_assert(HSM_SVC_KEY_STORE_FLAGS_LOAD == 0, "key store LOAD");
_Static_assert(HSM_SVC_KEY_STORE_FLAGS_CREATE == (1u << 0), "key store CREATE");
_Static_assert(HSM_SVC_KEY_STORE_FLAGS_SHARED == (1u << 2), "key store SHARED");
_Static_assert(HSM_SVC_KEY_STORE_FLAGS_SET_MAC_LEN == (1u << 3), "key store SET_MAC_LEN");
_Static_assert(HSM_SVC_KEY_STORE_FLAGS_MONOTONIC == (1u << 5), "key store MONOTONIC");
_Static_assert(HSM_SVC_KEY_STORE_FLAGS_STRICT_OPERATION == (1u << 7), "key store STRICT_OPERATION");

_Static_assert(HSM_OP_KEY_GENERATION_FLAGS_PLAINTEXT_KEY == (1u << 3), "generate PLAINTEXT_KEY");
_Static_assert(HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER == (1u << 5), "generate MONOTONIC_COUNTER");
_Static_assert(HSM_OP_KEY_GENERATION_FLAGS_STRICT_OPERATION == (1u << 7), "generate STRICT_OPERATION");

_Static_assert(HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION == (1u << 7), "delete STRICT_OPERATION");

/* The board-validation probe signs the whole message, so its volatile key is
 * generated with the message-signing usage (hsm_key.h, hsm_sign_gen.h); the
 * persistent key of gen keeps the digest-signing usage. */
_Static_assert(HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE == (1u << 0), "sign INPUT_MESSAGE");
_Static_assert(HSM_OP_GENERATE_SIGN_FLAGS_INPUT_DIGEST == 0, "sign INPUT_DIGEST");
_Static_assert(HSM_KEY_USAGE_SIGN_MSG == (1u << 10), "key usage SIGN_MSG");
_Static_assert(HSM_KEY_USAGE_SIGN_HASH == (1u << 12), "key usage SIGN_HASH");

/* Generate: the size and permitted algorithm of each key parameter
 * (hsm_key.h at the pinned commit). */
_Static_assert(HSM_KEY_SIZE_ECC_NIST_256 == 256, "key size ECC NIST 256");
_Static_assert(HSM_KEY_SIZE_ECC_NIST_384 == 384, "key size ECC NIST 384");
_Static_assert(PERMITTED_ALGO_ECDSA_SHA256 == 0x06000609, "permitted algorithm ECDSA SHA-256");
_Static_assert(PERMITTED_ALGO_ECDSA_SHA384 == 0x0600060A, "permitted algorithm ECDSA SHA-384");
_Static_assert(ALGO_ECDSA_SHA256 == 0x06000609, "sign scheme ECDSA SHA-256");
_Static_assert(ALGO_ECDSA_SHA384 == 0x0600060A, "sign scheme ECDSA SHA-384");

/* Data storage (PSA build): the store and retrieve request flags the backend sends. */
_Static_assert(HSM_OP_DATA_STORAGE_FLAGS_STORE == (1u << 1), "data storage STORE");
_Static_assert(HSM_OP_DATA_STORAGE_FLAGS_RETRIEVE == 0, "data storage RETRIEVE");
_Static_assert(HSM_OP_DATA_STORAGE_FLAGS_EL2GO == (1u << 0), "data storage EL2GO (never sent)");
_Static_assert(sizeof(((op_data_storage_args_t *)0)->data_id) == 4, "data storage id is 32 bits");

_Static_assert(HSM_NO_ERROR == 0x0, "HSM_NO_ERROR");
_Static_assert(HSM_NVM_ERROR == 0x5, "HSM_NVM_ERROR");
_Static_assert(HSM_KEY_STORE_ERROR == 0xA, "HSM_KEY_STORE_ERROR");
_Static_assert(HSM_KEY_STORE_COUNTER == 0x10, "HSM_KEY_STORE_COUNTER");
_Static_assert(HSM_FEATURE_NOT_SUPPORTED == 0x11, "HSM_FEATURE_NOT_SUPPORTED");
_Static_assert(HSM_GENERAL_ERROR == 0xFF, "HSM_GENERAL_ERROR");

/* The client's abstract request flags map onto the same bit positions, so the
 * mapping in ele_hsm_backend.c is a renaming, not a shift. */
_Static_assert(ELE_REQ_STRICT_OPERATION == 0x1u && ELE_REQ_MONOTONIC_COUNTER == 0x2u,
	       "client request flags");

/* Device attestation: the challenge lengths the backend accepts are the
 * library's request nonce sizes (API version 1, and versions 2 and 3). */
_Static_assert(DEV_ATTEST_NOUNCE_SIZE_V1 == ELE_ATTEST_CHALLENGE_V1, "attest challenge, API version 1");
_Static_assert(DEV_ATTEST_NOUNCE_SIZE_V2 == ELE_ATTEST_CHALLENGE_V2, "attest challenge, API version 2 and 3");
/* Public key recovery (include/hsm/internal/hsm_key_recovery.h:29-47; RM00284
 * Rev. 4.5 §3.21): the PSA build reports the reply size in exp_out_key_size,
 * which must hold ELE_PUB_MAX. */
_Static_assert(sizeof(((op_pub_key_recovery_args_t *)0)->exp_out_key_size) == sizeof(uint16_t),
	       "pub reply size field");
_Static_assert(sizeof(((op_pub_key_recovery_args_t *)0)->key_identifier) == sizeof(uint32_t),
	       "pub key identifier");
_Static_assert(ELE_PUB_MAX <= UINT16_MAX, "pub size fits out_key_size");

int ele_hsm_consts_ok;
