#!/usr/bin/env bash
# `make ele-client-test`: fetch the pinned source outside the checkout, then run
# the backend test against it with REQUIRE_ELE_SRC=1. Runs the Makefile's own
# recipe in a scratch copy, with stub scripts: no network, no vendor source.
# To see the REQUIRE_ELE_SRC case fail, copy the Makefile to a scratch path,
# remove REQUIRE_ELE_SRC=1 from the copy's recipe, and run this test with
# ELE_MAKEFILE=<that copy>. The checked-in Makefile is never touched.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
fails=0
check() { # check DESCRIPTION CONDITION-COMMAND...
	local d=$1
	shift
	if "$@"; then echo "ok: $d"; else echo "FAIL $d"; fails=1; fi
}

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

# make_scratch DIR FETCH_RC: a copy of the Makefile with stub fetch and test.
make_scratch() {
	local d=$1 rc=$2
	mkdir -p "$d/scripts" "$d/test"
	cp "${ELE_MAKEFILE:-$here/Makefile}" "$d/Makefile"
	cat >"$d/scripts/ele-lib-build.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >"$d/fetch.args"
exit $rc
EOF
	chmod +x "$d/scripts/ele-lib-build.sh"
	cp "$here/scripts/tool-pins.sh" "$d/scripts/tool-pins.sh"
	cat >"$d/test/ele_client_test.sh" <<EOF
#!/usr/bin/env bash
printf 'ELE_SRC=%s REQUIRE_ELE_SRC=%s\n' "\${ELE_SRC-}" "\${REQUIRE_ELE_SRC-}" >"$d/test.env"
exit 0
EOF
}

ok=$tmp/ok
make_scratch "$ok" 0
base=$tmp/base
make -C "$ok" ele-client-test ELE_BASE="$base" >"$tmp/ok.log" 2>&1
check "target succeeds when fetch and test succeed" test $? -eq 0
check "fetch gets --src-only" grep -q -e '--src-only' "$ok/fetch.args"
check "fetch work dir is under ELE_BASE" grep -q -e "--work $base/src-work" "$ok/fetch.args"
check "test gets REQUIRE_ELE_SRC=1" grep -q 'REQUIRE_ELE_SRC=1$' "$ok/test.env"
check "test gets ELE_SRC=<work>/src" grep -q "^ELE_SRC=$base/src-work/src " "$ok/test.env"

bad=$tmp/bad
make_scratch "$bad" 3
make -C "$bad" ele-client-test ELE_BASE="$tmp/base2" >"$tmp/bad.log" 2>&1
rc=$?
check "target fails when the fetch fails" test "$rc" -ne 0
check "the test does not run after a failed fetch" test ! -e "$bad/test.env"

# The production build has no test hooks: each client source compiled without
# -DELE_TEST neither defines nor references a test-only symbol (nm), and the
# same source compiled with -DELE_TEST has them, so the check can see them.
# The backend and the command line need the vendor headers: ELE_SRC, or the
# source `make ele-client-test` fetched (REQUIRE_ELE_SRC=1 makes it required).
hooks='ele_probe_b3_override|ele_hsm_wipe_hook|ele_hsm_lockall_override|ele_hsm_scrub_hook|ele_hsm_result_len_override|ele_hsm_event_hook|ele_parse_u32_calls|ele_cli_lockall_override|ele_cli_read_hook'
cdir=$here/secure-key-handling/client
src=${ELE_SRC:-${ELE_BASE:-${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/ele-lib}/src-work/src}
# shellcheck disable=SC2329 # both are called through check
has_hooks() { nm "$1" | grep -Ewq "$hooks"; }
# shellcheck disable=SC2329
no_hooks() { ! has_hooks "$1"; }
if command -v cc >/dev/null 2>&1 && command -v nm >/dev/null 2>&1; then
	cflags=(-std=gnu11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -I"$cdir")
	files=(ele_cli_args.c)
	if [ -d "$src/include/hsm" ]; then
		cflags+=(-I"$src/include" -I"$src/include/hsm" -I"$src/include/common" -I"$src/include/she"
			-I"$src/include/crrm" -I"$src/include/prime" -I"$src/src/plat/ele/include"
			-I"$src/src/common/include" -DPSA_COMPLIANT)
		files+=(ele_hsm_backend.c ele_client_cli.c)
	else
		echo "note: no vendor source at $src: only ele_cli_args.c is checked for test hooks"
		[ "${REQUIRE_ELE_SRC:-}" = 1 ] && check "vendor source present (REQUIRE_ELE_SRC=1)" false
	fi
	for f in "${files[@]}"; do
		o=$tmp/prod-${f%.c}.o
		cc "${cflags[@]}" -c -o "$o" "$cdir/$f" >"$tmp/cc.log" 2>&1
		check "$f compiles without ELE_TEST" test $? -eq 0
		check "$f production object has no test-hook symbols" no_hooks "$o"
		[ "$f" = ele_client_cli.c ] && continue
		cc "${cflags[@]}" -DELE_TEST -c -o "$tmp/test-${f%.c}.o" "$cdir/$f" >"$tmp/cc.log" 2>&1
		check "$f test object (-DELE_TEST) has the hooks, so the check sees them" has_hooks "$tmp/test-${f%.c}.o"
	done
else
	echo "note: no cc or nm: the test-hook symbol check is skipped"
fi

# Header-free, so it runs in CI (`make test`) without the vendor source: the
# production sources are compiled the production way (no -DELE_TEST), the
# backend against a declarations-only hsm_api.h written here (types,
# constants and prototypes, no definitions; never the fake). No object may
# name a test hook, getenv or an ELE_FAKE_ variable, as a symbol (nm) or as
# a string (strings). Two control objects show the check sees each kind.
# The three test-only sources must not compile without -DELE_TEST.
# shellcheck disable=SC2329 # called through check
test_refs() { # test_refs OBJ: OBJ names a test hook, getenv or ELE_FAKE_
	nm "$1" | grep -Eq "\\b($hooks|getenv)\\b|ELE_FAKE_" && return 0
	strings -a "$1" | grep -q 'ELE_FAKE_'
}
# shellcheck disable=SC2329
no_test_refs() { [ -s "$1" ] && ! test_refs "$1"; }
# shellcheck disable=SC2329 # called through check
probe_refs() { # probe_refs OBJ: OBJ carries the board-validation probe (symbols or its command word)
	nm "$1" | grep -Eq '\b(hsm_probe|op_probe|trace_probe|ele_probe|ele_probe_b3_met)\b' && return 0
	strings -a "$1" | grep -Eq '^probe$|probe <key-params>'
}
# shellcheck disable=SC2329 # called through check
no_probe_refs() { [ -s "$1" ] && ! probe_refs "$1"; }
if command -v cc >/dev/null 2>&1 && command -v nm >/dev/null 2>&1 && command -v strings >/dev/null 2>&1; then
	decl=$tmp/decl
	mkdir "$decl"
	cat >"$decl/hsm_api.h" <<'EOF'
/* Declarations only, for the header-free hook check: no definition here. */
#include <stdint.h>
typedef uint32_t hsm_hdl_t;
typedef int hsm_err_t;
typedef uint32_t hsm_signature_scheme_id_t;
#define HSM_NO_ERROR 0
#define HSM_KEY_STORE_COUNTER 0x10
#define HSM_OP_KEY_GENERATION_FLAGS_STRICT_OPERATION (1u << 7)
#define HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER (1u << 5)
#define HSM_OP_DEL_KEY_FLAGS_STRICT_OPERATION (1u << 7)
#define HSM_OP_GENERATE_SIGN_FLAGS_INPUT_MESSAGE (1u << 0)
#define HSM_SVC_KEY_STORE_FLAGS_LOAD (1u << 0)
#define HSM_SVC_KEY_STORE_FLAGS_STRICT_OPERATION (1u << 7)
#define HSM_SVC_KEY_STORE_FLAGS_MONOTONIC (1u << 5)
#define HSM_SVC_KEY_STORE_FLAGS_CREATE (1u << 0)
#define HSM_KEY_TYPE_ECC_NIST 0x7112
#define HSM_SE_KEY_STORAGE_PERSISTENT 0x1
#define HSM_SE_KEY_STORAGE_VOLATILE 0x0
#define HSM_KEY_USAGE_SIGN_HASH 0x1000
#define HSM_KEY_USAGE_SIGN_MSG 0x400
#define HSM_KEY_SIZE_ECC_NIST_256 256
#define ALGO_ECDSA_SHA256 0x06000609
#define PERMITTED_ALGO_ECDSA_SHA256 0x06000609
#define HSM_KEY_SIZE_ECC_NIST_384 384
#define PERMITTED_ALGO_ECDSA_SHA384 0x0600060A
#define ALGO_ECDSA_SHA384 0x0600060A
typedef struct { uint32_t session_priority; } open_session_args_t;
typedef struct { uint32_t key_store_identifier; uint32_t authentication_nonce; uint8_t flags; } open_svc_key_store_args_t;
typedef struct { uint8_t flags; } open_svc_key_management_args_t;
typedef struct { uint8_t flags; } open_svc_sign_gen_args_t;
typedef struct {
	uint32_t *key_identifier; uint8_t flags; uint32_t key_type; uint32_t key_group;
	uint32_t key_lifetime; uint32_t key_usage; uint32_t permitted_algo; uint32_t bit_key_sz;
} op_generate_key_args_t;
typedef struct { uint32_t key_identifier; uint8_t flags; } op_delete_key_args_t;
typedef struct {
	uint32_t key_identifier; uint8_t *message; uint32_t message_size; uint8_t *signature;
	uint16_t signature_size; uint16_t exp_signature_size; hsm_signature_scheme_id_t scheme_id; uint8_t flags;
} op_generate_sign_args_t;
hsm_err_t hsm_open_session(open_session_args_t *args, hsm_hdl_t *session_hdl);
hsm_err_t hsm_close_session(hsm_hdl_t session_hdl);
hsm_err_t hsm_open_key_store_service(hsm_hdl_t session_hdl, open_svc_key_store_args_t *args, hsm_hdl_t *key_store_hdl);
hsm_err_t hsm_close_key_store_service(hsm_hdl_t key_store_hdl);
hsm_err_t hsm_open_key_management_service(hsm_hdl_t key_store_hdl, open_svc_key_management_args_t *args, hsm_hdl_t *key_management_hdl);
hsm_err_t hsm_close_key_management_service(hsm_hdl_t key_management_hdl);
hsm_err_t hsm_open_signature_generation_service(hsm_hdl_t key_store_hdl, open_svc_sign_gen_args_t *args, hsm_hdl_t *signature_hdl);
hsm_err_t hsm_close_signature_generation_service(hsm_hdl_t signature_hdl);
hsm_err_t hsm_generate_key(hsm_hdl_t key_management_hdl, op_generate_key_args_t *args);
hsm_err_t hsm_delete_key(hsm_hdl_t key_management_hdl, op_delete_key_args_t *args);
hsm_err_t hsm_generate_signature(hsm_hdl_t signature_hdl, op_generate_sign_args_t *args);
typedef struct {
	uint8_t ele_hsm_fuse_word; uint8_t v2x_hsm_fuse_word; uint8_t v2x_she_fuse_word;
	uint8_t enforce_fuse; uint8_t warning;
} op_dev_mono_counter_args_t;
hsm_err_t hsm_dev_mono_counter(hsm_hdl_t sess_hdl, op_dev_mono_counter_args_t *args);
typedef struct {
	uint8_t *uid; uint8_t *sha_rom_patch; uint8_t *sha_fw;
	uint16_t nounce_sz; uint8_t *nounce; uint8_t *rsp_nounce;
	uint8_t *oem_srkh; uint8_t *oem_pqc_srkh;
	uint16_t info_buf_sz; uint8_t *info_buf; uint16_t sign_sz; uint8_t *signature;
} op_dev_attest_args_t;
hsm_err_t hsm_dev_attest(hsm_hdl_t sess_hdl, op_dev_attest_args_t *args);
#define HSM_OP_DATA_STORAGE_FLAGS_STORE (1u << 1)
#define HSM_OP_DATA_STORAGE_FLAGS_RETRIEVE 0u
typedef struct { uint8_t flags; } open_svc_data_storage_args_t;
typedef struct {
	uint8_t *data; uint32_t data_size; uint32_t data_id; uint8_t flags; uint32_t exp_output_size;
} op_data_storage_args_t;
hsm_err_t hsm_open_data_storage_service(hsm_hdl_t key_store_hdl, open_svc_data_storage_args_t *args, hsm_hdl_t *data_storage_hdl);
hsm_err_t hsm_close_data_storage_service(hsm_hdl_t data_storage_hdl);
hsm_err_t hsm_data_storage(hsm_hdl_t data_storage_hdl, op_data_storage_args_t *args);
typedef struct {
	uint32_t key_identifier;
	uint8_t *out_key;
	uint16_t out_key_size;
	uint16_t exp_out_key_size;
} op_pub_key_recovery_args_t;
hsm_err_t hsm_pub_key_recovery(hsm_hdl_t key_store_hdl, op_pub_key_recovery_args_t *args);
EOF
	hcflags=(-std=gnu11 -D_POSIX_C_SOURCE=200809L -Wall -Wextra -Werror -I"$cdir" -I"$decl")
	for f in ele_cli_args.c ele_client.c ele_client_cli.c ele_hsm_backend.c ele_trace.c; do
		o=$tmp/hf-${f%.c}.o
		cc "${hcflags[@]}" -c -o "$o" "$cdir/$f" >"$tmp/cc.log" 2>&1 || head -20 "$tmp/cc.log"
		check "$f compiles header-free without ELE_TEST" test -s "$o"
		check "$f production object names no test hook, getenv or ELE_FAKE_ (nm, strings)" no_test_refs "$o"
	done
	# Finding 1 of the r5 round: the image's client (no ELE_BOARD_VALIDATION,
	# as the recipe and the ele_client link line build it) carries no probe
	# and no key-store CREATE path; only the board-validation build has them.
	# ele_client.c too: the image's client has no ele_probe API and no B3
	# gate (Codex round 2 at 25f0b57e).
	for f in ele_cli_args.c ele_client.c ele_client_cli.c ele_hsm_backend.c; do
		check "$f image object carries no probe (nm, strings)" no_probe_refs "$tmp/hf-${f%.c}.o"
		o=$tmp/bv-${f%.c}.o
		cc "${hcflags[@]}" -DELE_BOARD_VALIDATION -c -o "$o" "$cdir/$f" >"$tmp/cc.log" 2>&1 || head -20 "$tmp/cc.log"
		check "$f compiles header-free with -DELE_BOARD_VALIDATION" test -s "$o"
		check "$f board-validation object carries the probe, so the check sees it" probe_refs "$o"
		check "$f board-validation object names no test hook, getenv or ELE_FAKE_" no_test_refs "$o"
	done
	printf '#include <stdlib.h>\nconst char *ctl_env(void) { return getenv("HOME"); }\n' >"$tmp/ctl-getenv.c"
	printf 'const char ctl_name[] = "ELE_FAKE_LOG";\n' >"$tmp/ctl-name.c"
	for c in ctl-getenv ctl-name; do
		cc -c -o "$tmp/$c.o" "$tmp/$c.c" >"$tmp/cc.log" 2>&1
		check "control: an object with $c is caught by the check" test_refs "$tmp/$c.o"
	done
	for f in ele_hsm_fake.c ele_hsm_cli_double.c ele_stub.c; do
		cc "${hcflags[@]}" -c -o "$tmp/tonly.o" "$cdir/$f" >"$tmp/tonly.log" 2>&1
		check "$f does not compile without -DELE_TEST" test $? -ne 0
		check "$f names the test-only error" grep -q "test-only: $f must never be built into a production object" "$tmp/tonly.log"
	done
else
	echo "FAIL no cc, nm or strings: the header-free test-hook check cannot run"
	fails=1
fi

exit $fails
