#!/usr/bin/env bash
# Tests of secure-key-handling: scripts/ele-lib-build.sh --check-lock and its
# refusals, and the client policy unit tests on the host against the stub.
# Offline; no board, no key. The cross-build itself needs the network and the
# toolchain (scripts/ele-lib-build.sh --work ... --out ...), so it is not run here.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

script=$ROOT/scripts/ele-lib-build.sh
lock=$ROOT/secure-key-handling/ele-lib.lock
tmp=$TMP_ROOT

# show_skips: prints the "skip:" lines of the last run when it passed; the
# output of a failed run is already in its FAIL line.
show_skips() {
	local l
	[ "$RC" = 0 ] || return 0
	while IFS= read -r l; do
		case $l in skip:*) printf '%s\n' "$l" ;; esac
	done <<<"$OUT"
}

run bash "$script" --check-lock
check "check-lock on the shipped lock" 0 "lock OK"

# mutate NAME REPL: copy the lock to $tmp/lock with the NAME= line replaced by
# REPL (dropped when REPL is empty).
mutate() {
	local name=$1 repl=$2 line
	while IFS= read -r line; do
		case $line in
		"$name="*) [ -z "$repl" ] || printf '%s\n' "$repl" ;;
		*) printf '%s\n' "$line" ;;
		esac
	done <"$lock" >"$tmp/lock"
}
# refuse LABEL NAME REPL WANT: the mutated lock is refused with WANT in the message.
refuse() {
	mutate "$2" "$3"
	run bash "$script" --check-lock --lock "$tmp/lock"
	check "$1" 1 "$4"
}
refuse "short commit" ELE_COMMIT "ELE_COMMIT=abc123" "not 40 hex digits"
refuse "bad digest" ELE_ARCHIVE_SHA256 "ELE_ARCHIVE_SHA256=zz" "not 64 hex digits"
refuse "UNREAD commit" ELE_COMMIT "ELE_COMMIT=UNREAD" "is UNREAD"
refuse "missing name" ELE_PLAT "" "ELE_PLAT is missing"
refuse "http repo" ELE_REPO "ELE_REPO=http://example.invalid/x.git" "not an https URL"
refuse "toolchain lock outside the tree" TOOLCHAIN_LOCK "TOOLCHAIN_LOCK=/etc/passwd" "inside the tree"
refuse "toolchain lock missing" TOOLCHAIN_LOCK "TOOLCHAIN_LOCK=secure-world/none.lock" "is not a file"
{ cat "$lock"; echo "ELE_PLAT=ele"; } >"$tmp/lock"
run bash "$script" --check-lock --lock "$tmp/lock"
check "duplicate name" 1 "appears twice"

run bash "$script" --work "$ROOT/.ele-work" --out "$tmp/out"
check "work inside the checkout" 1 "outside the checkout"
# A nonexistent parent inside the checkout is still inside it, and nothing is created.
run bash "$script" --work "$ROOT/.fresh-ele/work" --out "$tmp/out"
check "work under a nonexistent directory of the checkout" 1 "outside the checkout"
[ ! -e "$ROOT/.fresh-ele" ] || { rm -rf "$ROOT/.fresh-ele"; fail "the refused work directory was created in the checkout"; }
run bash "$script" --work ".fresh-ele2/work" --out "$tmp/out"
check "relative work under a nonexistent directory (cwd is the checkout)" 1 "outside the checkout"
# A symlink as the final component, or on the way, that points into the checkout.
ln -s "$ROOT/secure-key-handling" "$tmp/lnk"
run bash "$script" --work "$tmp/lnk" --out "$tmp/out"
check "work is a symlink into the checkout" 1 "outside the checkout"
run bash "$script" --work "$tmp/lnk/new/work" --out "$tmp/out"
check "work under a symlink into the checkout, nonexistent tail" 1 "outside the checkout"
ln -s "$ROOT/.fresh-ele3" "$tmp/dangling"
run bash "$script" --work "$tmp/dangling" --out "$tmp/out"
check "work is a dangling symlink into the checkout" 1 "outside the checkout"
[ ! -e "$ROOT/.fresh-ele3" ] || { rm -rf "$ROOT/.fresh-ele3"; fail "a dangling symlink work directory was created in the checkout"; }
run bash "$script" --work "$ROOT/.." --out "$tmp/out"
check "work that contains the checkout" 1 "must not contain the checkout"
# The same ancestor, derived the physical way on both sides: the checkout root
# as git and realpath see it, its parent, and every ancestor up to "/" (CI may
# check out at /name, whose parent resolves to "/", or under a symlinked path).
phys_root=$(realpath "$(git -C "$ROOT" rev-parse --show-toplevel 2>/dev/null || echo "$ROOT")")
anc=$phys_root
while [ "$anc" != / ]; do
	anc=$(dirname "$anc")
	run bash "$script" --work "$anc" --out "$tmp/out"
	check "work that is an ancestor of the checkout ($anc)" 1 "must not contain the checkout"
done

# A reused --out is refused before anything is fetched: a stale, lexically
# earlier libele_hsm.so.* in it can never be selected or listed. (The build
# itself stages into $work/stage and publishes only into an empty --out; it
# needs the network, so only the refusal runs here.)
mkdir -p "$tmp/reused"
: >"$tmp/reused/libele_hsm.so.0.0.1"
run bash "$script" --work "$tmp/reused-work" --out "$tmp/reused"
check "a non-empty --out holding an older libele_hsm.so.* is refused" 1 "not an empty directory"
if [ ! -e "$tmp/reused-work" ]; then pass "the refusal came before anything was fetched"; else fail "the refusal came before anything was fetched"; fi
: >"$tmp/afile"
run bash "$script" --work "$tmp/reused-work" --out "$tmp/afile"
check "an --out that is a file is refused" 1 "not an empty directory"

# The work directory is emptied only when this script made it. Only the
# ownership check and what the script did before the fetch are observed, and no
# network call may run: a git stub first on PATH refuses (and logs) any http or
# https argument and passes every other call to the real git, so no DNS lookup
# or remote fetch happens and no case relies on a host failing to resolve.
mutate ELE_REPO "ELE_REPO=https://example.invalid/x.git"
cp "$tmp/lock" "$tmp/lock.invalid"
real_git=$(command -v git)
mkdir -p "$tmp/stubbin"
{
	printf '%s\n' '#!/bin/bash'
	printf '%s\n' 'for a in "$@"; do'
	# shellcheck disable=SC2016 # the stub's own text, expanded when the stub runs
	printf '%s\n' '	case $a in http://* | https://*) echo "network URL refused: $a" >>"$STUB_GIT_LOG"; exit 1 ;; esac'
	printf '%s\n' 'done'
	printf 'exec %q "$@"\n' "$real_git"
} >"$tmp/stubbin/git"
chmod +x "$tmp/stubbin/git"
export STUB_GIT_LOG="$tmp/stub-git.log"
rm -f "$STUB_GIT_LOG"
stub_rc=0
PATH="$tmp/stubbin:$PATH" git fetch https://example.invalid/x.git || stub_rc=$?
[ "$stub_rc" = 1 ] || fail "the git stub did not refuse a network URL (exit $stub_rc)"
[ -s "$STUB_GIT_LOG" ] || fail "the git stub did not log the refused network URL"
rm -f "$STUB_GIT_LOG"
mkdir -p "$tmp/foreign"
: >"$tmp/foreign/sentinel"
PATH="$tmp/stubbin:$PATH" run timeout 60 bash "$script" --work "$tmp/foreign" --src-only --lock "$tmp/lock.invalid"
check "a non-empty unmarked --work is refused" 1 "not empty and was not made by this script"
[ -e "$tmp/foreign/sentinel" ] || fail "the refused --work lost its sentinel file"
[ ! -e "$tmp/foreign/.ele-lib-build-work" ] || fail "the refused --work was given a marker"
PATH="$tmp/stubbin:$PATH" run timeout 60 bash "$script" --work "$tmp/fresh-owned" --src-only --lock "$tmp/lock.invalid"
case $OUT in *"not empty and was not made"*) fail "a fresh --work was refused" ;; esac
[ -e "$tmp/fresh-owned/.ele-lib-build-work" ] || fail "a fresh --work did not get the marker"
mkdir -p "$tmp/fresh-owned/src"
: >"$tmp/fresh-owned/src/stale"
PATH="$tmp/stubbin:$PATH" run timeout 60 bash "$script" --work "$tmp/fresh-owned" --src-only --lock "$tmp/lock.invalid"
case $OUT in *"not empty and was not made"*) fail "a marked --work was refused" ;; esac
[ ! -e "$tmp/fresh-owned/src/stale" ] || fail "a marked --work was not emptied"
mkdir -p "$tmp/empty-dir"
PATH="$tmp/stubbin:$PATH" run timeout 60 bash "$script" --work "$tmp/empty-dir" --src-only --lock "$tmp/lock.invalid"
case $OUT in *"not empty and was not made"*) fail "an empty --work was refused" ;; esac
# The stub was in effect (the script did ask git for the remote) and refused it.
[ -s "$STUB_GIT_LOG" ] || fail "the work-dir runs never reached the git stub"
[ "$(wc -l <"$STUB_GIT_LOG")" -ge 3 ] || fail "the three accepting work-dir runs did not each reach the git stub"

# The client policy tests, built with the host compiler.
d=$ROOT/secure-key-handling/client
dbl=$ROOT/secure-key-handling/client/testdata
if command -v cc >/dev/null 2>&1; then
	run cc -std=c99 -DELE_TEST -Wall -Wextra -Werror -I"$d" -I"$dbl" -o "$tmp/ele_client_test" \
		"$d/ele_client.c" "$dbl/ele_stub.c" "$d/ele_client_test.c"
	check "client tests compile" 0
	run "$tmp/ele_client_test"
	check "client policy tests: both flags, strict only, counter only, neither, counter warning fails" 0 "all passed"
	show_skips
	run cc -std=c99 -D_POSIX_C_SOURCE=200809L -DELE_TEST -Wall -Wextra -Werror -o "$tmp/ele_cli_args_test" \
		"$d/ele_cli_args.c" "$d/ele_client.c" "$d/ele_cli_args_test.c"
	check "cli argument tests compile" 0
	run "$tmp/ele_cli_args_test"
	check "cli args: strict numbers (4294967297, 1junk, -1, '' refused), nonce never from argv" 0 "all passed"
	show_skips

	# The trace formatter's key_params: optional, generate only. A record
	# without it is the line it was before the field existed; a generate that
	# names one writes it after generated_in; any other record, or a name
	# outside lowercase letters, digits and hyphens, is refused.
	cat >"$tmp/trace_fmt.c" <<'EOF'
#include <stdio.h>
#include "ele_trace.h"
int main(void)
{
	static const struct ele_trace_line t[] = {
		{ .op = ELE_TRACE_GENERATE, .claimed = "not-committed", .exit_code = 4 },
		{ .op = ELE_TRACE_GENERATE, .key_params = "ml-dsa-65", .claimed = "not-committed", .exit_code = 4 },
		{ .op = ELE_TRACE_GENERATE, .key_params = "ecdsa-p384", .has_key_id = 1, .key_id = 7,
		  .claimed = "not-committed", .exit_code = 1 },
		{ .op = ELE_TRACE_DELETE, .has_key_id = 1, .key_id = 7, .claimed = "not-committed", .exit_code = 1 },
		{ .op = ELE_TRACE_SIGN, .has_key_id = 1, .key_id = 7, .exit_code = 1 },
		{ .op = ELE_TRACE_DELETE, .key_params = "ecdsa-p256", .has_key_id = 1, .key_id = 7,
		  .claimed = "not-committed", .exit_code = 1 },
		{ .op = ELE_TRACE_SIGN, .key_params = "ecdsa-p256", .has_key_id = 1, .key_id = 7, .exit_code = 1 },
		{ .op = ELE_TRACE_PUB_KEY, .key_params = "ecdsa-p256", .has_key_id = 1, .key_id = 7, .exit_code = 0 },
		{ .op = ELE_TRACE_GENERATE, .key_params = "ML-DSA-65", .claimed = "not-committed", .exit_code = 4 },
		{ .op = ELE_TRACE_GENERATE, .key_params = "", .claimed = "not-committed", .exit_code = 4 },
		{ .op = ELE_TRACE_GENERATE, .key_params = "a\"b", .claimed = "not-committed", .exit_code = 4 },
	};
	char buf[1024];
	for (size_t i = 0; i < sizeof(t) / sizeof(t[0]); i++)
		if (ele_trace_format(buf, sizeof(buf), &t[i]) < 0)
			printf("%zu refused\n", i + 1);
		else
			printf("%zu %s", i + 1, buf);
	return 0;
}
EOF
	run cc -std=c99 -Wall -Wextra -Werror -I"$d" -o "$tmp/trace_fmt" "$tmp/trace_fmt.c" "$d/ele_trace.c"
	check "the trace formatter harness compiles" 0
	want_fmt='1 {"api":"hsm","op":"key_generate","generated_in":"enclave","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":4}
2 {"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ml-dsa-65","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":4}
3 {"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p384","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"key_id":7,"claimed":"not-committed","exit":1}
4 {"api":"hsm","op":"key_delete","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"key_id":7,"claimed":"not-committed","exit":1}
5 {"api":"hsm","op":"sign","key_id":7,"exit":1}
6 refused
7 refused
8 refused
9 refused
10 refused
11 refused'
	got_fmt=$("$tmp/trace_fmt" 2>&1 || true)
	if [ "$got_fmt" = "$want_fmt" ]; then
		pass "trace key_params: absent writes the earlier line, generate only, request names only"
	else
		fail "trace key_params: absent writes the earlier line, generate only, request names only" "got: $got_fmt"
	fi
else
	fail "client policy tests: no C compiler (cc) on PATH"
fi

# The success double (ele_hsm_cli_double.c) answers every update as committed
# with the acknowledgements; only this test may link it. The shipped ele_client
# link line in the build script names neither it nor the fake.
# link_line FILE: the ele_client link command (from its -o to its die line).
# shellcheck disable=SC2016 # the script's own text, not to be expanded here
link_line() {
	local l on=0 acc=
	while IFS= read -r l; do
		case $l in *'-o "$out/ele_client"'*) on=1 ;; esac
		if [ "$on" = 1 ]; then
			acc+="$l"$'\n'
			case $l in *'die "the client does not build'*) break ;; esac
		fi
	done <"$1"
	printf '%s' "$acc"
}
# link_check FILE: fail when the shipped link line names a test-only source.
link_check() {
	local ll
	ll=$(link_line "$1")
	[ -n "$ll" ] || { echo "link_check: no ele_client link line found in $1"; return 2; }
	case $ll in *ele_hsm_cli_double.c*) echo "the ele_client link line names the success double ele_hsm_cli_double.c"; return 1 ;; esac
	case $ll in *ele_hsm_fake.c*) echo "the ele_client link line names the test double ele_hsm_fake.c"; return 1 ;; esac
	echo "link line OK"
}
run link_check "$script"
check "the shipped ele_client link line names neither the success double nor the fake" 0 "link line OK"
# The check bites: a copy of the script with the double added is refused.
# shellcheck disable=SC2016 # the script's own text, not to be expanded here
while IFS= read -r line; do
	printf '%s\n' "${line/'"$cdir/ele_client.c"'/'"$cdir/testdata/ele_hsm_cli_double.c" "$cdir/ele_client.c"'}"
done <"$script" >"$tmp/ele-lib-build.mut.sh"
cmp -s "$script" "$tmp/ele-lib-build.mut.sh" && fail "the mutated build script copy is identical to the original"
run link_check "$tmp/ele-lib-build.mut.sh"
check "a build script that links the success double is refused, naming it" 1 "ele_hsm_cli_double.c"

# The backend's flag constants against the library's headers. Needs the fetched
# source (ELE_SRC=<work>/src from scripts/ele-lib-build.sh), which `make test`
# does not fetch: without it the check is reported as skipped, not passed.
# The build script runs the same check on every build.
if [ -n "${ELE_SRC:-}" ] && [ -d "$ELE_SRC/include/hsm" ]; then
	inc=(-I"$ELE_SRC/include" -I"$ELE_SRC/include/hsm" -I"$ELE_SRC/include/common" -I"$ELE_SRC/include/she"
		-I"$ELE_SRC/include/crrm" -I"$ELE_SRC/include/prime" -I"$ELE_SRC/src/plat/ele/include"
		-I"$ELE_SRC/src/common/include" -I"$d" -I"$dbl" -DPSA_COMPLIANT)
	run cc -std=gnu11 -fsyntax-only "${inc[@]}" "$d/ele_hsm_consts_check.c"
	check "backend flag constants equal the library header's (strict 1<<7, counter 1<<5, delete strict only)" 0
	# The check bites: a wrong expected value fails the compile.
	python3 -I -c 'import sys
s=open(sys.argv[1]).read().replace("HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER == (1u << 5)","HSM_OP_KEY_GENERATION_FLAGS_MONOTONIC_COUNTER == (1u << 6)")
open(sys.argv[2],"w").write(s)' "$d/ele_hsm_consts_check.c" "$tmp/bad_consts.c"
	run cc -std=gnu11 -fsyntax-only "${inc[@]}" "$tmp/bad_consts.c"
	check "a wrong constant fails the check" nonzero "static assertion failed"
	run cc -std=gnu11 -fsyntax-only "${inc[@]}" "$d/ele_hsm_backend.c"
	check "backend compiles against the library headers" 0

	# The shipped backend against a test double of libele_hsm (built on the
	# library's headers): the flags it sends and its return-code translation.
	bsrc=("$d/ele_hsm_backend.c" "$dbl/ele_hsm_fake.c" "$d/ele_client.c")
	run cc -std=gnu11 -DELE_TEST -Wall -Wextra -Werror "${inc[@]}" -o "$tmp/ele_hsm_backend_test" \
		"${bsrc[@]}" "$d/ele_hsm_backend_test.c"
	check "backend test compiles against the double" 0
	run "$tmp/ele_hsm_backend_test"
	check "backend: flags sent (strict+counter; delete strict only; no CREATE/PLAINTEXT) and HSM_NO_ERROR/HSM_KEY_STORE_COUNTER/other" 0 "all passed"
	show_skips

	# The command line over the same double.
	run cc -std=gnu11 -D_POSIX_C_SOURCE=200809L -DELE_TEST -Wall -Wextra -Werror "${inc[@]}" -o "$tmp/ele_cli" \
		"${bsrc[@]}" "$d/ele_cli_args.c" "$d/ele_client_cli.c" "$d/ele_trace.c"
	check "ele_client command line compiles against the double" 0
	# This is the shipped link (backend plus the library's double, no success
	# double): none of the success double's own symbols are in it.
	if command -v nm >/dev/null 2>&1; then
		nm "$tmp/ele_cli" >"$tmp/ele_cli.nm" 2>&1 || fail "nm could not read the host command line"
		for sym in ack_all dbl_generate dbl_sign dbl_del; do
			if grep -qw "$sym" "$tmp/ele_cli.nm"; then fail "the shipped-link host CLI has the success double's symbol $sym"; fi
		done
		pass "the shipped-link host CLI has none of the success double's symbols"
	else
		fail "nm is not available here"
	fi
	printf '1234\n' >"$tmp/nonce"
	# The shipped backend never reports the counter acknowledged (client.md, "Fail-closed rule"),
	# so no generate or delete succeeds through it. The success path and the
	# checks of its stdout writes run against a test-only backend double,
	# linked with the same command line source; it is not part of the shipped build.
	run cc -std=gnu11 -D_POSIX_C_SOURCE=200809L -DELE_TEST -Wall -Wextra -Werror "${inc[@]}" -o "$tmp/ele_cli_ok" \
		"$dbl/ele_hsm_cli_double.c" "$d/ele_client.c" "$d/ele_cli_args.c" "$d/ele_client_cli.c" "$d/ele_trace.c"
	check "ele_client command line compiles against the success double" 0
	# Control for the nm check above: the success double's symbols do show in its own build.
	nm "$tmp/ele_cli_ok" >"$tmp/ele_cli_ok.nm" 2>&1 || fail "nm could not read the success-double CLI"
	grep -qw dbl_generate "$tmp/ele_cli_ok.nm" || fail "the nm control did not find dbl_generate in the success-double build"
	run "$tmp/ele_cli_ok" --split-confirmed 5 3 gen ecdsa-p256 3<"$tmp/nonce"
	check "gen that commits with both acknowledgements prints the key and exits 0" 0 "key 7 rollback-protected"
	run "$tmp/ele_cli_ok" --split-confirmed 5 3 del 7 3<"$tmp/nonce"
	check "del that commits with the strict acknowledgement exits 0" 0 "deleted "
	run "$tmp/ele_cli_ok" 5 3 gen ecdsa-p256 3<"$tmp/nonce"
	check "gen with the split unconfirmed still fails on the double" 1 "refused"
	# The split comes from the device (here the double's ELE_FAKE_SPLIT): the
	# operator flag alone does not make the update rollback-protected.
	for sm in 1 2; do
		ELE_FAKE_SPLIT=$sm run "$tmp/ele_cli_ok" --split-confirmed 5 3 gen ecdsa-p256 3<"$tmp/nonce"
		check "gen with --split-confirmed but the device split not configured ($sm) is refused" 1 "NOT rollback-protected"
		case $OUT in *"key 7 rollback-protected"*) fail "the operator flag alone marked the split configured" ;; esac
	done
	# The message to sign is read from a descriptor (here fd 6), never argv.
	# Binary, with NUL bytes and a newline: a cut at a NUL or a newline shows.
	printf 'm\000s\000\000g\n' >"$tmp/msg"
	cli() { # cli ERR ARGS...: run with nonce on fd 3 and the message on fd 6, the double's log in $tmp/hsm.log
		local err=$1
		shift
		rm -f "$tmp/hsm.log"
		rm -f "$tmp/got.msg"
		ELE_FAKE_ERR=$err ELE_FAKE_LOG="$tmp/hsm.log" ELE_FAKE_MSG="$tmp/got.msg" run "$tmp/ele_cli" "$@" 3<"$tmp/nonce" 6<"$tmp/msg"
	}
	no_hsm_call() { [ ! -e "$tmp/hsm.log" ] || fail "$1: an HSM call was made"; }
	# ele_hsm_open locks all process memory before the library sees the nonce.
	# Try to raise the soft limit to the hard one; the command is refused (exit 2)
	# when the lock still fails, so a host that cannot lock is reported here.
	ulimit -S -l "$(ulimit -H -l)" 2>/dev/null || true
	cli 0 --split-confirmed 5 3 del 7
	case $OUT in *"cannot lock the process memory"*) fail "the host cannot mlockall this process (RLIMIT_MEMLOCK $(ulimit -l)): the CLI tests cannot run" ;; esac
	for bad in 4294967297 1junk -1 "" 0x0x7 0X0x7 0x +7 " 7" "7 "; do
		cli 0 --split-confirmed 5 3 del "$bad"
		check "del '$bad' refused" 2 "usage"
		no_hsm_call "del '$bad'"
	done
	# gen takes exactly one key parameter, ecdsa-p256 or ecdsa-p384: none, an
	# unknown name or an extra word is a usage error before any HSM call.
	cli 0 --split-confirmed 5 3 gen
	check "gen without a key parameter refused" 2 "usage"
	no_hsm_call "gen without a key parameter"
	cli 0 --split-confirmed 5 3 gen ecdsa-p256 7
	check "gen with an extra word after the key parameter refused" 2 "usage"
	no_hsm_call "gen with an extra word after the key parameter"
	for kp in ecdsa ecdsa-p521 ECDSA-P256 p384; do
		cli 0 --split-confirmed 5 3 gen "$kp"
		check "gen with key parameter '$kp' refused" 2 "usage"
		no_hsm_call "gen with key parameter '$kp'"
	done
	# A known name no firmware lists (ML-DSA): exit 4 before the nonce is
	# read, with no library call (no fake log line, so no generate or sign
	# call and no started marker), with or without --split-confirmed.
	for kp in ml-dsa-44 ml-dsa-65 ml-dsa-87; do
		cli 0 --split-confirmed 5 3 gen "$kp"
		check "gen $kp refused as unsupported" 4 "ele_client: unsupported $kp"
		no_hsm_call "gen $kp"
	done
	cli 0 5 3 gen ml-dsa-65
	check "gen ml-dsa-65 without --split-confirmed: still unsupported" 4 "ele_client: unsupported ml-dsa-65"
	no_hsm_call "gen ml-dsa-65 without --split-confirmed"
	cli 0 5 3 sign ml-dsa-65 7 6
	check "sign ml-dsa-65 refused as unsupported" 4 "ele_client: unsupported ml-dsa-65"
	no_hsm_call "sign ml-dsa-65"
	case $OUT in
	*"outcome unknown"* | *failed*) fail "sign ml-dsa-65 reported a failure besides unsupported: $OUT" ;;
	*) pass "sign ml-dsa-65 reports unsupported only" ;;
	esac
	cli 0 5 3 sign ml-dsa-66 7 6
	check "sign with an unknown ML-DSA name stays a usage error" 2 "usage"
	no_hsm_call "sign ml-dsa-66"
	# pub <key-params> <key-id>: the key's public coordinates, X then Y,
	# from hsm_pub_key_recovery. The double's enclave key is the curve of
	# ELE_FAKE_KEY_PARAMS (P-256 without it); byte i is (key id + 5*i).
	pub_hex() { awk -v n="$1" -v k="$2" 'BEGIN { for (i = 0; i < n; i++) printf "%02x", (k + 5 * i) % 256 }'; }
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 cli 0 5 3 pub ecdsa-p384 7
	check "pub ecdsa-p384 7 exits 0" 0
	if [ "$OUT" = "$(pub_hex 96 7)" ]; then
		pass "pub ecdsa-p384 prints 96 bytes, X then Y, as one hex line"
	else
		fail "pub ecdsa-p384 printed something else" "$OUT"
	fi
	if grep -q "pub key=7 size=96" "$tmp/hsm.log" 2>/dev/null; then
		pass "pub ecdsa-p384 asks the library for 96 bytes of key 7"
	else
		fail "pub ecdsa-p384 made no 96-byte recovery call"
	fi
	cli 0 5 3 pub ecdsa-p256 0x9
	check "pub ecdsa-p256 9 exits 0" 0
	if [ "$OUT" = "$(pub_hex 64 9)" ]; then
		pass "pub ecdsa-p256 prints 64 bytes as one hex line"
	else
		fail "pub ecdsa-p256 printed something else" "$OUT"
	fi
	rm -f "$tmp/hsm.log"
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" --raw 5 3 pub ecdsa-p384 7 \
		3<"$tmp/nonce" >"$tmp/pub.raw" 2>"$tmp/pub.err" && RC=0 || RC=$?
	if [ "$RC" = 0 ] && [ "$(wc -c <"$tmp/pub.raw" | tr -d ' ')" = 96 ] &&
		[ "$(od -An -tx1 -v "$tmp/pub.raw" | tr -d ' \n')" = "$(pub_hex 96 7)" ]; then
		pass "--raw pub ecdsa-p384 writes exactly the 96 bytes"
	else
		fail "--raw pub ecdsa-p384 wrote something else (rc $RC)" "$(cat "$tmp/pub.err")"
	fi
	# A reply of the wrong size (64 bytes to a P-384 request) is refused:
	# exit 1, nothing on stdout but the failure, never outcome unknown.
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 ELE_FAKE_PUB_SIZE=64 cli 0 5 3 pub ecdsa-p384 7
	check "pub ecdsa-p384 with a 64-byte reply fails, exit 1" 1 "ele_client: failed"
	case $OUT in
	*"outcome unknown"* | *[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*)
		fail "the refused reply printed key bytes or claimed an unknown outcome" "$OUT" ;;
	*) pass "the refused reply prints no key bytes" ;;
	esac
	# A curve mismatch the other way: a P-256 key read as P-384 gets 64 bytes.
	cli 0 5 3 pub ecdsa-p384 7
	check "pub ecdsa-p384 of a P-256 key fails, exit 1" 1 "ele_client: failed"
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 cli 0 5 3 pub ml-dsa-65 7
	check "pub ml-dsa-65 refused as unsupported" 4 "ele_client: unsupported ml-dsa-65"
	no_hsm_call "pub ml-dsa-65"
	for bad in ecdsa-p521 ECDSA-P256 ""; do
		cli 0 5 3 pub "$bad" 7
		check "pub with key parameter '$bad' refused" 2 "usage"
		no_hsm_call "pub with key parameter '$bad'"
	done
	for bad in -1 1junk 4294967296 ""; do
		cli 0 5 3 pub ecdsa-p256 "$bad"
		check "pub with key id '$bad' refused" 2 "usage"
		no_hsm_call "pub with key id '$bad'"
	done
	cli 0 --split-confirmed 5 3 pub ecdsa-p256 7
	check "--split-confirmed pub refused: a read, no update" 2 "usage"
	no_hsm_call "--split-confirmed pub"
	cli 0 --split-confirmed 5 3 gen ""
	check "gen with an empty key parameter refused" 2 "usage"
	no_hsm_call "gen with an empty key parameter"
	cli 0 --split-confirmed 5 3 gen "ecdsa-p256 "
	check "gen with a trailing space in the key parameter refused" 2 "usage"
	no_hsm_call "gen with a trailing space in the key parameter"
	# Each key parameter reaches the library as its size and permitted algorithm.
	for kp in ecdsa-p256 ecdsa-p384; do
		case $kp in
		ecdsa-p256) bits=256 algo=0x6000609 ;;
		*) bits=384 algo=0x600060a ;;
		esac
		cli 0 --split-confirmed 5 3 gen "$kp"
		check "gen $kp over the shipped backend fails closed" 1 "no key handle is released"
		grep -q "^generate flags=0x[0-9a-f]* bits=$bits algo=$algo\$" "$tmp/hsm.log" 2>/dev/null ||
			fail "gen $kp: the library did not get $bits bits and algorithm $algo: $(cat "$tmp/hsm.log" 2>/dev/null)"
		pass "gen $kp: the library gets $bits bits and algorithm $algo"
	done
	cli 0 --split-confirmed 5 1234 gen ecdsa-p256
	check "a nonce in argv is not accepted" 2 "usage"
	no_hsm_call "nonce in argv"
	cli 0 --split-confirmed 5 99 gen ecdsa-p256
	check "an unreadable nonce descriptor is refused before the store opens" 2 "cannot read the nonce"
	no_hsm_call "bad nonce fd"
	cli 0 --split-confirmed 5 3 gen ecdsa-p256
	# HSM_NO_ERROR cannot show the counter advanced (a success-tagged warning maps to it): fail closed.
	check "gen with a confirmed split is refused, never reported rollback-protected" 1 "no key handle is released without the counter acknowledgement"
	case $OUT in *"key 7"*) fail "gen released a key handle without the counter acknowledgement" ;; esac
	cli 0 5 3 gen ecdsa-p256
	check "gen with the split unconfirmed fails" 1 "refused"
	no_hsm_call "gen with the split unconfirmed (no session, no service, no generate)"
	cli 0 --split-confirmed 5 3 gen ecdsa-p256
	check "gen with a confirmed split releases no key handle" 1 "no key handle"
	# Over the shipped backend: the split is read from the device before the
	# key store opens; not configured (1) or a failed read (2) refuses the
	# generate before any update, whatever --split-confirmed says.
	for sm in 1 2; do
		ELE_FAKE_SPLIT=$sm cli 0 --split-confirmed 5 3 gen ecdsa-p256
		[ "$RC" = 1 ] || fail "gen with the device split mode $sm: exit $RC, want 1"
		grep -q '^dev_mono_counter' "$tmp/hsm.log" 2>/dev/null || fail "gen with the device split mode $sm: the split was not read"
		if grep -q -e '^generate' -e '^key_store' "$tmp/hsm.log" 2>/dev/null; then
			fail "gen with the device split mode $sm: the key store opened or a generate ran"
		fi
		pass "gen with --split-confirmed and the device split mode $sm: exit 1, split read, no key store, no generate"
	done
	grep -q '^open_session dumpable=0$' "$tmp/hsm.log" || fail "the CLI did not set PR_SET_DUMPABLE 0 before opening the HSM"
	# sign prints the double's known signature bytes, byte i = (3i+1)&0xff.
	want=
	for i in $(seq 0 63); do want+=$(printf '%02x' $(((3 * i + 1) & 255))); done
	cli 0 5 3 sign ecdsa-p256 7 6
	check "sign of a message read from fd 6 prints the signature as one line of lowercase hex" 0 "$want"
	[ "$OUT" = "$want" ] || fail "sign output is not exactly the signature hex"
	# The library got exactly the bytes and the length of the input.
	cmp -s "$tmp/msg" "$tmp/got.msg" || fail "sign: the message the library got differs from fd 6's bytes"
	check_len() { # check_len N WHAT: the double logged a sign of exactly N bytes
		case $(cat "$tmp/hsm.log" 2>/dev/null) in
		*"sign key=7 len=$1"$'\n'* | *"sign key=7 len=$1") ;;
		*) fail "$2: the library was not given $1 bytes" ;;
		esac
	}
	check_len 7 "sign of a 7-byte binary message"
	# sign ecdsa-p384 on a P-384 key prints 96 known bytes.
	want384=
	for i in $(seq 0 95); do want384+=$(printf '%02x' $(((3 * i + 1) & 255))); done
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 cli 0 5 3 sign ecdsa-p384 7 6
	check "sign ecdsa-p384 prints the 96-byte signature as one line of lowercase hex" 0 "$want384"
	[ "$OUT" = "$want384" ] || fail "sign ecdsa-p384 output is not exactly the 96-byte signature hex"
	# A 64-byte reply to a P-384 request is refused: exit 1, no signature.
	want_head=$(printf '%s' "$want" | cut -c1-32)
	refused() { # refused NAME [LOG-TEXT]: exit 1, no signature bytes, the double's log has LOG-TEXT
		if [ "$RC" != 1 ]; then
			fail "$1 exited $RC, want 1"
		else
			case $OUT in
			*"$want_head"*) fail "$1 printed signature bytes" ;;
			*)
				if [ -n "${2:-}" ] && ! awk -v t="$2" 'index($0, t) { f = 1 } END { exit !f }' "$tmp/hsm.log"; then
					fail "$1: the double's log lacks '$2'"
				else
					pass "$1"
				fi
				;;
			esac
		fi
	}
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 ELE_FAKE_SIGN_SIZE=64 cli 0 5 3 sign ecdsa-p384 7 6
	refused "a 64-byte reply to a P-384 sign is refused: exit 1, no signature" "sign key=7"
	# The double refuses a scheme other than the key's: exit 1, no signature.
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 cli 0 5 3 sign ecdsa-p256 7 6
	refused "sign ecdsa-p256 on a P-384 key is refused by the library: exit 1, no signature" "sign refused key=7"
	cli 0 5 3 sign ecdsa-p384 7 6
	refused "sign ecdsa-p384 on a P-256 key is refused by the library: exit 1, no signature" "sign refused key=7"
	cli 0 5 3 sign 7 6
	check "sign without a key parameter is refused" 2 "usage"
	no_hsm_call "sign without a key parameter"
	# The argv form is gone: a message on the command line is a usage error,
	# and nothing is read or opened.
	cli 0 5 3 sign ecdsa-p256 7 msg
	check "a message on argv is refused" 2 "usage"
	[ ! -e "$tmp/hsm.log" ] || fail "a message on argv reached the key store"
	cli 0 5 3 sign ecdsa-p256 7 3
	check "the message fd must differ from the nonce fd" 2 "usage"
	cli 0 5 3 sign ecdsa-p256 7 1024
	check "a message fd above 1023 is refused" 2 "usage"
	signfd() { # signfd FILE: sign with the message on fd 6 from FILE, capturing what the library got
		rm -f "$tmp/hsm.log" "$tmp/got.msg"
		ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" ELE_FAKE_MSG="$tmp/got.msg" run "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 3<"$tmp/nonce" 6<"$1"
	}
	signfd /dev/null
	check "an empty message from fd 6 is signed" 0 "$want"
	[ -e "$tmp/got.msg" ] && [ ! -s "$tmp/got.msg" ] || fail "empty message: the library did not get an empty message"
	check_len 0 "empty message"
	# Random test data generated at run time, NUL bytes included.
	head -c 65536 /dev/urandom >"$tmp/msg.max"
	signfd "$tmp/msg.max"
	check "a 65536-byte message is signed" 0 "$want"
	cmp -s "$tmp/msg.max" "$tmp/got.msg" || fail "65536-byte message: the library got other bytes"
	check_len 65536 "65536-byte message"
	head -c 65537 /dev/urandom >"$tmp/msg.big"
	rm -f "$tmp/hsm.log" "$tmp/got.msg"
	ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" ELE_FAKE_MSG="$tmp/got.msg" run "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 3<"$tmp/nonce" 6<"$tmp/msg.big"
	check "a message over 65536 bytes is refused before the key store opens" 2 "cannot read the message from fd 6"
	[ ! -e "$tmp/hsm.log" ] && [ ! -e "$tmp/got.msg" ] || fail "an over-long message reached the key store"
	rm -f "$tmp/hsm.log"
	ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 3<"$tmp/nonce"
	check "a closed message fd is refused" 2 "cannot read the message from fd 6"
	# A producer that writes the nonce line and keeps its end open (no EOF):
	# the client must stop at the newline. The timeout turns a hang into a failure.
	mkfifo "$tmp/nfifo"
	exec 4<>"$tmp/nfifo"
	printf '1234\n' >&4
	ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" run timeout 10 "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nfifo"
	check "the nonce line is read without waiting for EOF (producer keeps its end open)" 0 "$want"
	# Over-length, empty and newline-only input still fail.
	printf '12345678901234567\n' >&4
	ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" run timeout 10 "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nfifo"
	check "an over-long nonce line is refused" 2 "cannot read the nonce"
	printf '\n' >&4
	ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" run timeout 10 "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nfifo"
	check "an empty nonce line is refused" 2 "cannot read the nonce"
	exec 4>&-
	# A refused message leaves the credential unread: the nonce comes from a
	# pipe the test still holds, and its bytes must be there after the refusal.
	mkfifo "$tmp/mfifo"
	exec 8<>"$tmp/mfifo"
	nonce_unread() { # nonce_unread WHAT: the nonce line written to fd 8 is still in the pipe
		local left=
		IFS= read -r -t 2 left <&8 || true
		[ "$left" = 4321 ] || fail "$1: the nonce was read (left in the pipe: '$left')"
	}
	printf '4321\n' >&8
	rm -f "$tmp/hsm.log" "$tmp/got.msg"
	ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" ELE_FAKE_MSG="$tmp/got.msg" run timeout 10 "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg.big" 3<&8
	check "an over-long message is refused with the nonce pipe open" 2 "cannot read the message from fd 6"
	no_hsm_call "over-long message, nonce on a pipe"
	nonce_unread "over-long message"
	# A terminal on the message fd is refused without reading it or the nonce.
	# The pty's master end stays open in the child, so a read of the slave
	# would block until the timeout (exit 124) instead of failing.
	printf '4321\n' >&8
	rm -f "$tmp/hsm.log" "$tmp/got.msg"
	if command -v python3 >/dev/null 2>&1; then
		# shellcheck disable=SC2016 # Python source, not shell
		ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" ELE_FAKE_MSG="$tmp/got.msg" run python3 -I -c '
import os, sys
m, s = os.openpty()
os.set_inheritable(m, True)
os.dup2(s, 6)
os.execvp(sys.argv[1], sys.argv[1:])
' timeout 5 "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 3<&8
	elif command -v script >/dev/null 2>&1; then
		ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" ELE_FAKE_MSG="$tmp/got.msg" run script -qec "timeout 5 '$tmp/ele_cli' 5 3 sign ecdsa-p256 7 6 6<>/dev/tty 3<&8" /dev/null
	else
		fail "a terminal on the message fd: neither python3 nor script(1) is on PATH"
		OUT=skip
	fi
	if [ "$OUT" != skip ]; then
		check "a terminal on the message fd is refused" 2 "cannot read the message from fd 6"
		no_hsm_call "terminal message fd"
		nonce_unread "terminal message fd"
	else
		IFS= read -r -t 2 _ <&8 || true
	fi
	exec 8>&-
	for i in $(seq 0 63); do printf '%b' "\\x$(printf '%02x' $(((3 * i + 1) & 255)))"; done >"$tmp/sig.bin"
	rm -f "$tmp/hsm.log"
	ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" --raw 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nonce" >"$tmp/sig.out"
	cmp -s "$tmp/sig.out" "$tmp/sig.bin" || fail "sign --raw is not exactly the signature bytes"
	cli 0 --raw 5 3 del 7
	check "--raw on del refused" 2 "usage"
	cli 0x10 --split-confirmed 5 3 gen ecdsa-p256
	check "counter warning (0x10) after the marker on generate: exit 3, unknown outcome" 3 "outcome unknown"
	case $OUT in *"was generated"* | *"key 7"*) fail "0x10 on generate claimed a key" ;; esac
	cli 0x10 --split-confirmed 5 3 del 7
	check "counter warning (0x10) after the marker on delete: exit 3, unknown outcome" 3 "the key store may have changed"
	cli 0xfe --split-confirmed 5 3 gen ecdsa-p256
	check "other HSM error after the started marker: exit 3, unknown outcome" 3 "outcome unknown"
	# HSM_NO_ERROR with the key id left at zero names no key: unknown outcome, never a committed key.
	ELE_FAKE_ID_ZERO=1 cli 0 --split-confirmed 5 3 gen ecdsa-p256
	check "generate, HSM_NO_ERROR with key id zero: exit 3, unknown outcome" 3 "outcome unknown"
	case $OUT in *"was generated"* | *"key 0"*) fail "key id zero on generate claimed a key" ;; esac
	cli 0 --split-confirmed 5 3 del 7
	check "delete with HSM_NO_ERROR (a hidden counter warning looks the same) fails closed" 1 "delete failed (committed-not-rollback-protected): key 7 deleted but NOT rollback-protected"
	case $OUT in "deleted "* | *$'\n'"deleted "*) fail "del claimed success without a counter acknowledgement" ;; esac
	# The fail-closed rule (docs/secure-key-handling/client.md): over the shipped backend plus the
	# fake returning HSM_NO_ERROR, gen and del exit 1, stdout is empty, and
	# stderr names the key, "NOT rollback-protected" and the fixed reason.
	# Which evidence of the acknowledgement can count later is open: Q1 of
	# docs/plans/380.md.
	ctr_reason='the pinned library cannot prove the monotonic-counter acknowledgement (fail closed)'
	for op in "gen ecdsa-p256" "del 7"; do
		rc=0
		# shellcheck disable=SC2086
		ELE_FAKE_ERR=0 ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" --split-confirmed 5 3 $op 3<"$tmp/nonce" >"$tmp/fc.out" 2>"$tmp/fc.err" || rc=$?
		[ "$rc" = 1 ] || fail "$op over the shipped backend (HSM_NO_ERROR): exit $rc, want 1"
		[ ! -s "$tmp/fc.out" ] || fail "$op over the shipped backend: stdout is not empty"
		if [ "$op" = "gen ecdsa-p256" ]; then
			# No counter acknowledgement: no key handle is released (Q2 (c)).
			grep -q 'no key handle is released' "$tmp/fc.err" || fail "gen fail-closed: 'no key handle is released' is missing on stderr"
			if grep -q 'key 7' "$tmp/fc.err"; then fail "gen fail-closed: a key handle was released"; fi
		else
			grep -q 'key 7' "$tmp/fc.err" || fail "$op fail-closed: the key id is missing on stderr"
		fi
		grep -q 'NOT rollback-protected' "$tmp/fc.err" || fail "$op fail-closed: 'NOT rollback-protected' is missing on stderr"
		grep -qF "$ctr_reason" "$tmp/fc.err" || fail "$op fail-closed: the fixed reason is missing on stderr"
		# The message ends in a real newline, never an escaped backslash-n.
		[ -s "$tmp/fc.err" ] && [ -z "$(tail -c 1 "$tmp/fc.err")" ] || fail "$op fail-closed: stderr does not end in a newline"
		if grep -qF '\n' "$tmp/fc.err"; then fail "$op fail-closed: stderr holds a literal backslash-n"; fi
		# The operation ran on the device: stderr says what happened, never a plain "refused".
		if grep -q 'refused' "$tmp/fc.err"; then fail "$op fail-closed: stderr says refused for an operation that ran"; fi
		grep -Eq 'created but NOT rollback-protected|key 7 deleted but NOT rollback-protected' "$tmp/fc.err" || fail "$op fail-closed: stderr does not say the key was created or deleted"
		grep -q 'reconcile' "$tmp/fc.err" || fail "$op fail-closed: the reconcile hint is missing on stderr"
		if python3 -I -c 'import re,sys
t=open(sys.argv[1]).read()
sys.exit(0 if re.search(r"(?<!NOT )(?<!not-)rollback-protected", t) else 1)' "$tmp/fc.err"; then
			fail "$op fail-closed: stderr says rollback-protected without NOT"
		fi
		pass "$op over the shipped backend and HSM_NO_ERROR: exit 1, empty stdout, key id (del) or no key handle (gen), NOT rollback-protected, fixed reason"
	done
	# The child dies after the started marker (mode 3: SIGKILL, 4: exit 3 inside
	# the update call): the outcome is unknown, exit 3, never a plain failure.
	for mode in 3 4; do
		ELE_FAKE_MODE=$mode cli 0 --split-confirmed 5 3 gen ecdsa-p256
		check "generate, child dies after the started marker (mode $mode): exit 3" 3 "outcome unknown"
		ELE_FAKE_MODE=$mode cli 0 --split-confirmed 5 3 del 7
		check "delete, child dies after the started marker (mode $mode): exit 3" 3 "the key store may have changed"
	done
	# Any vendor error after the marker is the same unknown outcome.
	cli 0xfe --split-confirmed 5 3 gen ecdsa-p256
	check "generate, vendor error after the started marker: exit 3" 3 "outcome unknown"
	cli 0xfe --split-confirmed 5 3 del 7
	check "delete, vendor error after the started marker: exit 3" 3 "outcome unknown"
	# A death before the marker (mode 2: the key store open) is a plain failure.
	ELE_FAKE_MODE=2 cli 0 --split-confirmed 5 3 gen ecdsa-p256
	check "generate, child dies before the started marker: exit 1" 1 "failed"
	case $OUT in *"outcome unknown"*) fail "a death before the marker was reported as unknown" ;; esac
	# Data storage over the fake's file-per-id store (ELE_FAKE_DATA): a put in
	# one process, a get in the next. Stored data is never rollback-protected.
	ds=$tmp/ds
	head -c 300 /dev/urandom >"$tmp/data.bin"
	printf '\0\n\377' >>"$tmp/data.bin"
	f0=$FAILS
	rc=0
	ELE_FAKE_DATA=$ds "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" 6<"$tmp/data.bin" >"$tmp/put.out" 2>"$tmp/put.err" || rc=$?
	[ "$rc" = 0 ] || fail "put over the fake: exit $rc, want 0" "$(cat "$tmp/put.err")"
	[ "$(cat "$tmp/put.out")" = "stored 9 committed-not-rollback-protected" ] ||
		fail "put output is not exactly 'stored 9 committed-not-rollback-protected'" "$(cat "$tmp/put.out")"
	rc=0
	ELE_FAKE_DATA=$ds "$tmp/ele_cli" 5 3 get 9 3<"$tmp/nonce" >"$tmp/get.hex" 2>"$tmp/get.err" || rc=$?
	[ "$rc" = 0 ] || fail "get over the fake: exit $rc, want 0" "$(cat "$tmp/get.err")"
	[ "$(cat "$tmp/get.hex")" = "$(od -An -v -tx1 "$tmp/data.bin" | tr -d ' \n')" ] ||
		fail "get returned other bytes than the put stored (hex)"
	rc=0
	ELE_FAKE_DATA=$ds "$tmp/ele_cli" --raw 5 3 get 9 3<"$tmp/nonce" >"$tmp/get.raw" 2>"$tmp/get.err" || rc=$?
	[ "$rc" = 0 ] || fail "raw get over the fake: exit $rc, want 0" "$(cat "$tmp/get.err")"
	cmp -s "$tmp/get.raw" "$tmp/data.bin" || fail "raw get returned other bytes than the put stored"
	[ "$FAILS" != "$f0" ] ||
		pass "put then get over the fake returns the same bytes (hex and --raw); put reports committed-not-rollback-protected"
	# The trace of a put and a get: op data_storage, the put's claim only.
	rm -f "$tmp/tr_ds.jsonl"
	ELE_FAKE_DATA=$ds "$tmp/ele_cli" --trace-fd 8 5 3 put 9 6 3<"$tmp/nonce" 6<"$tmp/data.bin" 8>>"$tmp/tr_ds.jsonl" >/dev/null 2>&1 ||
		fail "put with --trace-fd exited nonzero"
	ELE_FAKE_DATA=$ds "$tmp/ele_cli" --trace-fd 8 5 3 get 9 3<"$tmp/nonce" 8>>"$tmp/tr_ds.jsonl" >/dev/null 2>&1 ||
		fail "get with --trace-fd exited nonzero"
	want_ds='{"api":"hsm","op":"data_storage","direction":"store","data_id":9,"claimed":"committed-not-rollback-protected","exit":0}
{"api":"hsm","op":"data_storage","direction":"retrieve","data_id":9,"exit":0}'
	[ "$(cat "$tmp/tr_ds.jsonl")" = "$want_ds" ] || fail "the put/get trace differs" "$(cat "$tmp/tr_ds.jsonl")"
	run python3 "$ROOT/scripts/skh-policy-check.py" "$tmp/tr_ds.jsonl"
	check "the put/get trace: op data_storage, the put claims committed-not-rollback-protected, the policy check accepts it" 0 \
		"data_storage: not rollback-protected (reported)" "data_storage: ok"
	ELE_FAKE_DATA=$ds run "$tmp/ele_cli" 5 3 get 10 3<"$tmp/nonce"
	check "get of an id never stored exits 1" 1 "failed"
	head -c 2049 /dev/zero >"$tmp/data.big"
	rm -f "$tmp/hsm.log"
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" 6<"$tmp/data.big"
	check "put of 2049 bytes exits 2" 2 "cannot read the data"
	no_hsm_call "put of 2049 bytes"
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" 6</dev/null
	check "put of no bytes exits 2" 2 "cannot read the data"
	no_hsm_call "put of no bytes"
	# A data descriptor that is not open: exit 2 with the data message, read
	# after the memory lock and the nonce, and no HSM call.
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" 6<&-
	check "put with a closed data descriptor exits 2" 2 "cannot read the data"
	no_hsm_call "put with a closed data descriptor"
	# The put data is read only after the process memory is locked: with the
	# lock refused (RLIMIT_MEMLOCK 0) a put exits 2 and has not read its data
	# descriptor. The descriptor shares one open file description with this
	# shell, so any byte the client read would be missing from what is left.
	if [ "$(id -u)" = 0 ]; then
		echo "skip: uid 0 can lock memory under any RLIMIT_MEMLOCK (put reads no data before the lock)"
	else
		rm -f "$tmp/hsm.log" "$tmp/left"
		rc=0
		{
			(
				ulimit -l 0
				ELE_FAKE_LOG="$tmp/hsm.log" exec "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" >/dev/null 2>"$tmp/nolock.err"
			) || rc=$?
			cat <&6 >"$tmp/left"
		} 6<"$tmp/data.bin"
		f0=$FAILS
		[ "$rc" = 2 ] || fail "put with the memory lock refused: exit $rc, want 2" "$(cat "$tmp/nolock.err")"
		grep -q 'cannot lock memory' "$tmp/nolock.err" ||
			fail "put with the memory lock refused: no lock-failure message" "$(cat "$tmp/nolock.err")"
		cmp -s "$tmp/left" "$tmp/data.bin" || fail "put with the memory lock refused read its data descriptor"
		no_hsm_call "put with the memory lock refused"
		[ "$FAILS" != "$f0" ] ||
			pass "put with the memory lock refused exits 2 and has not read its data descriptor"
	fi
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" --raw 5 3 put 9 6 3<"$tmp/nonce" 6<"$tmp/data.bin"
	check "--raw on put is refused" 2
	no_hsm_call "--raw on put"
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" --split-confirmed 5 3 get 9 3<"$tmp/nonce"
	check "--split-confirmed on get is refused" 2
	no_hsm_call "--split-confirmed on get"
	for mode in 3 4; do
		ELE_FAKE_MODE=$mode ELE_FAKE_DATA=$ds run "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" 6<"$tmp/data.bin"
		check "put, child dies after the started marker (mode $mode): exit 3" 3 "outcome unknown" "data stor"
		case $OUT in *"stored 9"*) fail "put mode $mode: a lost result printed stored" ;; esac
	done
	ELE_FAKE_ERR=0xfe ELE_FAKE_DATA=$ds run "$tmp/ele_cli" 5 3 put 9 6 3<"$tmp/nonce" 6<"$tmp/data.bin"
	check "put, vendor error after the started marker: exit 3" 3 "outcome unknown"
	# Hexadecimal sign output on an unbuffered stdout that cannot be written.
	if [ -w /dev/full ] && command -v stdbuf >/dev/null 2>&1; then
		rc=0
		ELE_FAKE_LOG="$tmp/hsm.log" stdbuf -o0 "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nonce" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" != 0 ] || fail "hex sign with an unbuffered full stdout exited 0"
		rc=0
		ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nonce" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" != 0 ] || fail "hex sign with a buffered full stdout exited 0"
		rc=0
		ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" --raw 5 3 sign ecdsa-p256 7 6 6<"$tmp/msg" 3<"$tmp/nonce" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" != 0 ] || fail "raw sign with a full stdout exited 0"
	else
		fail "/dev/full or stdbuf is not available here"
	fi
	# sign, get and pub, hexadecimal and raw: a full stdout exits 1, and each
	# names what it could not write.
	full_stdout() { # full_stdout WHAT ARGS...
		local what=$1 rc=0
		shift
		ELE_FAKE_DATA=$ds "$tmp/ele_cli" "$@" 6<"$tmp/msg" 3<"$tmp/nonce" >/dev/full 2>"$tmp/full.err" || rc=$?
		if [ "$rc" = 1 ] && grep -q "cannot write the $what to stdout" "$tmp/full.err"; then
			pass "$* with a full stdout exits 1 and says so"
		else
			fail "$* with a full stdout: exit $rc, want 1 and 'cannot write the $what'" "$(cat "$tmp/full.err")"
		fi
	}
	for raw in "" --raw; do
		full_stdout signature ${raw:+"$raw"} 5 3 sign ecdsa-p256 7 6
		full_stdout data ${raw:+"$raw"} 5 3 get 9
		full_stdout "public key" ${raw:+"$raw"} 5 3 pub ecdsa-p256 7
	done
	# A result that cannot be written: exit 1, the key id and its state on stderr.
	if [ -w /dev/full ]; then
		rc=0
		"$tmp/ele_cli_ok" --split-confirmed 5 3 gen ecdsa-p256 3<"$tmp/nonce" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" = 1 ] || fail "gen with a full stdout: exit $rc, want 1"
		grep -q 'cannot write the result; key 7 was generated' "$tmp/full.err" || fail "gen with a full stdout: the write-failure diagnostic with the key id is missing"
		rc=0
		"$tmp/ele_cli_ok" --split-confirmed 5 3 del 7 3<"$tmp/nonce" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" = 1 ] || fail "del with a full stdout: exit $rc, want 1"
		grep -q 'cannot write the result; key 7 was deleted' "$tmp/full.err" || fail "del with a full stdout: the write-failure diagnostic with the key id is missing"
	else
		fail "/dev/full is not writable here"
	fi
	# A reader that has gone away: EPIPE reaches the checked write (SIGPIPE is
	# ignored), so the exit is 1 and the key id is on stderr, not a signal death.
	for op in "gen ecdsa-p256" "del 7"; do
		rm -f "$tmp/pipe.rc" "$tmp/pipe.err"
		{
			sleep 0.5 # the reader below has closed its end by now
			prc=0
			# shellcheck disable=SC2086
			"$tmp/ele_cli_ok" --split-confirmed 5 3 $op 3<"$tmp/nonce" 2>"$tmp/pipe.err" || prc=$?
			echo "$prc" >"$tmp/pipe.rc"
		} | { exec 0<&-; sleep 1; }
		[ "$(cat "$tmp/pipe.rc" 2>/dev/null)" = 1 ] || fail "$op with a closed reader: exit $(cat "$tmp/pipe.rc" 2>/dev/null), want 1"
		grep -Eq 'cannot write the result; key 7 (was generated|was deleted)' "$tmp/pipe.err" || fail "$op with a closed reader: the key id is not on stderr"
	done

	# Wrapped-key import is out of scope for this row (oem-key-provisioning):
	# the verb is not a command, a usage error before any HSM call.
	cli 0 --split-confirmed 5 3 import "$tmp/blob.bin"
	check "import is not a command: usage error" 2 "usage"
	no_hsm_call "the removed import verb"

	# attest <challenge-hex>: the device attestation over the shipped backend
	# and the library's double. A session only: no key store, no nonce read.
	ch=00112233445566778899aabbccddeeff
	want_info=$(for i in $(seq 0 255); do printf '%02x' $(((5 * i + 2) & 255)); done)$ch
	want_sig=$(for i in $(seq 0 95); do printf '%02x' $(((7 * i + 3) & 255)); done)
	rm -f "$tmp/hsm.log"
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" attest "$ch" 3<&- 6<&-
	check "attest prints the information and the signature" 0 "info $want_info"
	[ "$OUT" = "info $want_info
sig $want_sig" ] || fail "attest output is not exactly the info and sig lines"
	grep -q 'dev_attest len=16' "$tmp/hsm.log" || fail "attest did not reach hsm_dev_attest with the 16-byte challenge"
	if grep -Eq 'key_store|open_key|sign|generate|delete|mono_counter' "$tmp/hsm.log"; then
		fail "attest made a key-store, key or counter call"
	fi
	rm -f "$tmp/hsm.log"
	ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" attest 0a0b0c0d 3<&- 6<&-
	check "attest with a 4-byte challenge" 0 "0a0b0c0d"
	grep -q 'dev_attest len=4' "$tmp/hsm.log" || fail "attest did not pass the 4-byte challenge"
	ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" --raw attest "$ch" 3<&- 6<&- >"$tmp/att.out"
	{
		for i in $(seq 0 255); do printf '%b' "\\x$(printf '%02x' $(((5 * i + 2) & 255)))"; done
		for i in $(seq 0 15); do printf '%b' "\\x$(printf '%02x' $((0x11 * i)))"; done
		for i in $(seq 0 95); do printf '%b' "\\x$(printf '%02x' $(((7 * i + 3) & 255)))"; done
	} >"$tmp/att.bin"
	cmp -s "$tmp/att.out" "$tmp/att.bin" || fail "attest --raw is not exactly the information then the signature bytes"
	for bad in '' 0 001122 0011223344 001122334455667788 0011223344556677889900aabbccddeeff00 00112233445566778899aabbccddeeffzz \
		0g112233 '00 11 22 33'; do
		rm -f "$tmp/hsm.log"
		cli 0 attest "$bad"
		check "attest with challenge '$bad' is a usage error" 2 "usage"
		no_hsm_call "attest with challenge '$bad'"
	done
	cli 0 attest
	check "attest without a challenge is a usage error" 2 "usage"
	cli 0 --split-confirmed attest "$ch"
	check "--split-confirmed on attest refused" 2 "usage"
	no_hsm_call "--split-confirmed on attest"
	cli 0 attest "$ch" extra
	check "attest with an extra argument is a usage error" 2 "usage"
	run "$tmp/ele_cli_ok" attest "$ch"
	check "attest over the CLI double" 0 "sig $want_sig"
	ELE_FAKE_ATTEST=1 run "$tmp/ele_cli_ok" attest "$ch"
	check "a failed attest exits 1" 1 "attest failed"
	case $OUT in *"info "* | *"sig "*) fail "a failed attest printed a response" ;; esac
	if [ -w /dev/full ]; then
		rc=0
		"$tmp/ele_cli_ok" attest "$ch" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" = 1 ] || fail "attest with a full stdout: exit $rc, want 1"
		rc=0
		"$tmp/ele_cli_ok" --raw attest "$ch" >/dev/full 2>"$tmp/full.err" || rc=$?
		[ "$rc" = 1 ] || fail "raw attest with a full stdout: exit $rc, want 1"
	fi

	# attest <challenge-hex> <info-out> <sig-out>: the information bytes and
	# the 96 signature bytes in two files, both or neither, nothing on stdout.
	{
		for i in $(seq 0 255); do printf '%b' "\\x$(printf '%02x' $(((5 * i + 2) & 255)))"; done
		for i in $(seq 0 15); do printf '%b' "\\x$(printf '%02x' $((0x11 * i)))"; done
	} >"$tmp/att_info.bin"
	for i in $(seq 0 95); do printf '%b' "\\x$(printf '%02x' $(((7 * i + 3) & 255)))"; done >"$tmp/att_sig.bin"
	# no_tmp DIR NAME: DIR holds no temporary file of the client (".<name>.*").
	no_tmp() {
		local f
		for f in "$1"/.*; do
			[ -e "$f" ] || continue
			case ${f##*/} in . | ..) ;; *) fail "$2: a temporary file was left: $f" ;; esac
		done
	}
	for bin in ele_cli ele_cli_ok; do
		rm -rf "$tmp/af" && mkdir "$tmp/af"
		rm -f "$tmp/hsm.log"
		ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/$bin" attest "$ch" "$tmp/af/info.bin" "$tmp/af/sig.bin" 3<&- 6<&-
		check "$bin: attest with two paths exits 0" 0
		[ -z "$OUT" ] || fail "$bin: attest with two paths printed: $OUT"
		cmp -s "$tmp/af/info.bin" "$tmp/att_info.bin" || fail "$bin: the information file is not the fake's information bytes"
		cmp -s "$tmp/af/sig.bin" "$tmp/att_sig.bin" || fail "$bin: the signature file is not the fake's 96 signature bytes"
		no_tmp "$tmp/af" "$bin: attest with two paths"
		# Existing targets are replaced whole.
		printf 'an older, longer information file than the new one: %0400d\n' 0 >"$tmp/af/info.bin"
		run "$tmp/$bin" attest "$ch" "$tmp/af/info.bin" "$tmp/af/sig.bin" 3<&- 6<&-
		check "$bin: attest with two paths over existing targets" 0
		cmp -s "$tmp/af/info.bin" "$tmp/att_info.bin" || fail "$bin: an existing information file was not replaced whole"
	done
	if [ "$(stat -c %a "$tmp/af/info.bin")" != 600 ] || [ "$(stat -c %a "$tmp/af/sig.bin")" != 600 ]; then
		fail "the attestation files are not mode 0600"
	fi
	(cd "$tmp/af" && rm -f info.bin sig.bin && "$tmp/ele_cli_ok" attest "$ch" info.bin sig.bin) >"$tmp/af.out" 2>&1 ||
		fail "attest with two relative paths failed: $(cat "$tmp/af.out")"
	if ! cmp -s "$tmp/af/info.bin" "$tmp/att_info.bin" || ! cmp -s "$tmp/af/sig.bin" "$tmp/att_sig.bin"; then
		fail "attest with two relative paths did not write both files"
	fi
	[ "$(stat -c %a "$tmp/af/info.bin.lock")" = 600 ] || fail "the pair's lock file is not mode 0600"

	# Publication of the pair, through a build with the test-only seam
	# between the two renames (ELE_CLI_PUBLISH_HOOK; no shipped build has it).
	# ELE_FAKE_ATTEST=bind ends both files with the challenge.
	run cc -std=gnu11 -D_POSIX_C_SOURCE=200809L -DELE_TEST -DELE_CLI_PUBLISH_HOOK -Wall -Wextra -Werror "${inc[@]}" \
		-o "$tmp/ele_cli_hook" "$dbl/ele_hsm_cli_double.c" "$d/ele_client.c" "$d/ele_cli_args.c" "$d/ele_client_cli.c" "$d/ele_trace.c"
	check "ele_client command line compiles with the publication seam" 0
	if grep -qw between_renames < <(nm "$tmp/ele_cli") || grep -qw between_renames < <(nm "$tmp/ele_cli_ok"); then
		fail "a build without ELE_CLI_PUBLISH_HOOK has the publication seam"
	fi
	ch_a=a1a2a3a4a5a6a7a8a9aaabacadaeafa0
	ch_b=b1b2b3b4b5b6b7b8b9babbbcbdbebfb0
	# pair_of DIR: the challenge both files of DIR end with, or "mixed".
	pair_of() {
		local i s
		i=$(tail -c 16 "$1/info.bin" | od -An -tx1 | tr -d ' \n')
		s=$(tail -c 16 "$1/sig.bin" | od -An -tx1 | tr -d ' \n')
		if [ -n "$i" ] && [ "$i" = "$s" ]; then printf '%s' "$i"; else printf 'mixed'; fi
	}
	rm -rf "$tmp/ap" && mkdir "$tmp/ap"
	ELE_FAKE_ATTEST=bind "$tmp/ele_cli_hook" attest "$ch_a" "$tmp/ap/info.bin" "$tmp/ap/sig.bin" ||
		fail "the seam build could not write the first pair"
	[ "$(pair_of "$tmp/ap")" = "$ch_a" ] || fail "the bound pair does not carry its challenge in both files"
	# SIGTERM between the two renames: it waits for the second rename, so
	# the pair is the old one or the new one, never one file of each.
	rc=0
	# shellcheck disable=SC2016 # $PPID expands in the seam's shell
	ELE_FAKE_ATTEST=bind ELE_TEST_BETWEEN_RENAMES='kill -TERM $PPID' \
		"$tmp/ele_cli_hook" attest "$ch_b" "$tmp/ap/info.bin" "$tmp/ap/sig.bin" >/dev/null 2>&1 || rc=$?
	[ "$rc" = 143 ] || fail "SIGTERM between the renames: exit $rc, want 143 (the signal acts after the pair)"
	case $(pair_of "$tmp/ap") in
	"$ch_a" | "$ch_b") pass "SIGTERM between the two renames leaves a matching pair" ;;
	*) fail "SIGTERM between the two renames left the information and the signature of different attestations" ;;
	esac
	no_tmp "$tmp/ap" "SIGTERM between the two renames"
	# Two writers of one pair: writer A, between its renames, starts writer
	# B and waits up to 2 s for it. Unserialized, B publishes its whole pair
	# inside A's window and A's signature then lands on B's information.
	# A's output (captured) stays open in B's subshell until B is done.
	rm -f "$tmp/ap.fifo" && mkfifo "$tmp/ap.fifo"
	# B runs without the seam command, so it starts no writer of its own.
	# shellcheck disable=SC2016 # the hook script's own arguments
	printf '%s\n' 'unset ELE_TEST_BETWEEN_RENAMES' 'exec 9<>"$1"' \
		'( ELE_FAKE_ATTEST=bind "$4" attest "$2" "$3/info.bin" "$3/sig.bin" >/dev/null 2>&1; echo "B rc=$?"; echo done >&9 ) &' \
		'IFS= read -r -t 2 line <&9' 'exit 0' >"$tmp/ap_hook.sh"
	out=$(ELE_FAKE_ATTEST=bind ELE_TEST_BETWEEN_RENAMES="bash $tmp/ap_hook.sh $tmp/ap.fifo $ch_b $tmp/ap $tmp/ele_cli_hook" \
		"$tmp/ele_cli_hook" attest "$ch_a" "$tmp/ap/info.bin" "$tmp/ap/sig.bin" 2>&1; echo "A rc=$?")
	case $out in *"B rc=0"*"A rc=0"* | *"A rc=0"*"B rc=0"*) ;; *) fail "two writers of one pair: $out" ;; esac
	case $(pair_of "$tmp/ap") in
	"$ch_b") pass "two writers of one pair: the second waits, the final pair matches" ;;
	*) fail "two writers of one pair left the information and the signature of different attestations" ;;
	esac
	no_tmp "$tmp/ap" "two writers of one pair"
	# The second rename fails over an existing pair (the seam removes the
	# signature's temporary file): neither file of the pair is left, not
	# the new information and not the previous signature.
	[ -f "$tmp/ap/info.bin" ] && [ -f "$tmp/ap/sig.bin" ] || fail "no previous pair before the second-rename failure"
	ELE_FAKE_ATTEST=bind ELE_TEST_BETWEEN_RENAMES="rm -f $tmp/ap/.sig.bin.*" \
		run "$tmp/ele_cli_hook" attest "$ch_a" "$tmp/ap/info.bin" "$tmp/ap/sig.bin"
	check "a failed second rename exits 1 and reports both files removed" 1 "were removed"
	[ ! -e "$tmp/ap/info.bin" ] || fail "a failed second rename left the new information file"
	[ ! -e "$tmp/ap/sig.bin" ] || fail "a failed second rename left the previous signature file"
	no_tmp "$tmp/ap" "a failed second rename"
	# The one exception: the previous signature cannot be removed. The seam
	# also puts a non-empty directory where the signature was (unlink fails
	# on a directory, as root too). The run exits 1 and says so, and no
	# information file is left beside it, so nothing pairs with it.
	rm -rf "$tmp/ap" && mkdir "$tmp/ap"
	ELE_FAKE_ATTEST=bind "$tmp/ele_cli_hook" attest "$ch_a" "$tmp/ap/info.bin" "$tmp/ap/sig.bin" ||
		fail "the seam build could not write the pair before the unremovable-signature case"
	ELE_FAKE_ATTEST=bind ELE_TEST_BETWEEN_RENAMES="rm -f $tmp/ap/.sig.bin.* $tmp/ap/sig.bin && mkdir $tmp/ap/sig.bin && : >$tmp/ap/sig.bin/keep" \
		run "$tmp/ele_cli_hook" attest "$ch_b" "$tmp/ap/info.bin" "$tmp/ap/sig.bin"
	check "a failed second rename over an unremovable signature exits 1 and says so" 1 "could not be removed"
	[ ! -e "$tmp/ap/info.bin" ] || fail "a failed second rename left an information file beside an unremovable signature"
	[ -d "$tmp/ap/sig.bin" ] && [ -e "$tmp/ap/sig.bin/keep" ] ||
		fail "the unremovable signature (a non-empty directory) is not in place"
	no_tmp "$tmp/ap" "a failed second rename over an unremovable signature"
	rm -rf "$tmp/ap"

	# A failed attestation: exit 1, neither file created, an existing target
	# byte for byte as it was, no temporary file.
	rm -rf "$tmp/af" && mkdir "$tmp/af"
	printf 'previous information\n' >"$tmp/af/info.bin"
	cp "$tmp/af/info.bin" "$tmp/af.keep"
	ELE_FAKE_ATTEST=1 run "$tmp/ele_cli_ok" attest "$ch" "$tmp/af/info.bin" "$tmp/af/sig.bin"
	check "a failed attest with two paths exits 1" 1 "attest failed"
	cmp -s "$tmp/af/info.bin" "$tmp/af.keep" || fail "a failed attest changed an existing target"
	[ ! -e "$tmp/af/sig.bin" ] || fail "a failed attest created the signature file"
	no_tmp "$tmp/af" "a failed attest"
	ELE_FAKE_ATTEST=1 run "$tmp/ele_cli_ok" attest "$ch" "$tmp/af/new.bin" "$tmp/af/sig.bin"
	check "a failed attest with two new paths exits 1" 1 "attest failed"
	[ ! -e "$tmp/af/new.bin" ] && [ ! -e "$tmp/af/sig.bin" ] || fail "a failed attest created a file"

	# A target directory that cannot be written. The lane and CI may run as
	# root, where a mode-0500 directory is still writable, so the directory is
	# a regular file or missing; a non-root run also tries mode 0500.
	printf 'x' >"$tmp/af/notdir"
	bad_dirs="$tmp/af/notdir $tmp/af/missing"
	if [ "$(id -u)" != 0 ]; then
		mkdir "$tmp/af/ro" && chmod 0500 "$tmp/af/ro"
		bad_dirs="$bad_dirs $tmp/af/ro"
	fi
	for d in $bad_dirs; do
		# The signature directory is the bad one: the information file was
		# already written to its temporary file and must be removed.
		run "$tmp/ele_cli_ok" attest "$ch" "$tmp/af/info.bin" "$d/sig.bin"
		check "attest into the unwritable directory ${d##*/} exits 1" 1 "nothing was written"
		cmp -s "$tmp/af/info.bin" "$tmp/af.keep" || fail "${d##*/}: a failed write changed an existing target"
		no_tmp "$tmp/af" "${d##*/} (signature)"
		run "$tmp/ele_cli_ok" attest "$ch" "$d/info.bin" "$tmp/af/sig.bin"
		check "attest of the information into ${d##*/} exits 1" 1 "nothing was written"
		[ ! -e "$tmp/af/sig.bin" ] || fail "${d##*/}: a failed write created the signature file"
		no_tmp "$tmp/af" "${d##*/} (information)"
	done
	[ ! -d "$tmp/af/ro" ] || chmod 0700 "$tmp/af/ro"

	# Usage errors: exit 2 before any HSM call.
	cli 0 attest "$ch" "$tmp/af/i"
	check "attest with two arguments is a usage error" 2 "usage"
	no_hsm_call "attest with two arguments"
	cli 0 attest "$ch" "$tmp/af/i" "$tmp/af/s" "$tmp/af/t"
	check "attest with four arguments is a usage error" 2 "usage"
	no_hsm_call "attest with four arguments"
	cli 0 attest "$ch" "" "$tmp/af/s"
	check "attest with an empty information path is a usage error" 2 "usage"
	no_hsm_call "attest with an empty information path"
	cli 0 attest "$ch" "$tmp/af/s" ""
	check "attest with an empty signature path is a usage error" 2 "usage"
	no_hsm_call "attest with an empty signature path"
	cli 0 attest "$ch" "$tmp/af/o" "$tmp/af/o"
	check "attest with two equal paths is a usage error" 2 "usage"
	no_hsm_call "attest with two equal paths"
	# Two spellings of one file: a and ./a, a dot-dot path, a symlinked
	# directory. Each is a usage error before any HSM call.
	mkdir -p "$tmp/af/sub"
	ln -sfn "$tmp/af" "$tmp/afl"
	for pair in "$tmp/af/o $tmp/af/./o" "$tmp/af/o $tmp/af/sub/../o" "$tmp/af/o $tmp/afl/o" "$tmp/afl/o $tmp/af/o"; do
		# shellcheck disable=SC2086 # the pair is split into two paths on purpose
		cli 0 attest "$ch" $pair
		check "attest with two spellings of one file ($pair) is a usage error" 2 "same file" "usage"
		no_hsm_call "attest with two spellings of one file ($pair)"
	done
	# A target that names the other target's lock file (<info-out>.lock or
	# <sig-out>.lock, any spelling): the rename would replace the locked
	# inode, so it is a usage error before any HSM call.
	for pair in "$tmp/af/o $tmp/af/o.lock" "$tmp/af/o $tmp/af/./o.lock" "$tmp/af/o $tmp/afl/o.lock" "$tmp/af/s.lock $tmp/af/s" "$tmp/af/sub/../s.lock $tmp/af/s"; do
		# shellcheck disable=SC2086 # the pair is split into two paths on purpose
		cli 0 attest "$ch" $pair
		check "attest with a target on the other's lock file ($pair) is a usage error" 2 "lock file" "usage"
		no_hsm_call "attest with a target on the other's lock file ($pair)"
	done
	cd "$tmp/af" || fail "cannot enter $tmp/af"
	for pair in "o o.lock" "o ./o.lock"; do
		# shellcheck disable=SC2086 # the pair is split into two paths on purpose
		cli 0 attest "$ch" $pair
		check "attest with a relative target on the lock file ($pair) is a usage error" 2 "lock file" "usage"
		no_hsm_call "attest with a relative target on the lock file ($pair)"
	done
	cd - >/dev/null || fail "cannot leave $tmp/af"
	rm -f "$tmp/hsm.log"
	rc=0
	(cd "$tmp/af" && ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" attest "$ch" a ./a 3<&- 6<&-) >"$tmp/af.out" 2>&1 || rc=$?
	[ "$rc" = 2 ] || fail "attest a ./a: exit $rc, want 2"
	no_hsm_call "attest a ./a"
	[ ! -e "$tmp/af/a" ] || fail "attest a ./a wrote a file"
	# Distinct entries in one directory, one through the symlink, still work.
	run "$tmp/ele_cli_ok" attest "$ch" "$tmp/afl/i2" "$tmp/af/s2"
	check "attest with distinct paths through a symlinked directory" 0
	rm -f "$tmp/af/i2" "$tmp/af/s2" "$tmp/afl"
	cli 0 --raw attest "$ch" "$tmp/af/i" "$tmp/af/s"
	check "--raw attest with paths is a usage error" 2 "usage"
	no_hsm_call "--raw attest with paths"
	cli 0 --split-confirmed attest "$ch" "$tmp/af/i" "$tmp/af/s"
	check "--split-confirmed attest with paths is a usage error" 2 "usage"
	no_hsm_call "--split-confirmed attest with paths"
	[ ! -e "$tmp/af/i" ] && [ ! -e "$tmp/af/s" ] && [ ! -e "$tmp/af/o" ] || fail "a usage error wrote a file"

	# collect-evidence.sh with ELE_ATTEST_CMD bound to this client, in the
	# whole order of the stand-in control plane (test/device_lifecycle/
	# control_plane.py, a test double): its nonce, the collector, endorse-01 of
	# the bundle, enroll-01, device-attest-01 tpm. The bundle's signed region
	# and signature are the fake's. The TPM commands are doubles, as in
	# test/device_lifecycle_collect_test.sh; tpm2_readpublic logs each run.
	rm -rf "$tmp/col" && mkdir -p "$tmp/col/bin"
	{
		printf '\000\076\000\043'
		head -c 60 /dev/urandom
	} >"$tmp/col/ek.bin"
	cat >"$tmp/col/bin/tpm2_readpublic" <<'EOF'
#!/usr/bin/env bash
echo run >>"$TPM_RUNS"
out=
while [ $# -gt 0 ]; do
	[ "$1" != -o ] || out=$2
	shift
done
cp "$EK_FX" "$out"
EOF
	for n in tpm2_createek tpm2_clear tpm2_evictcontrol tpm2_nvwrite tpm2_nvdefine; do
		printf '#!/usr/bin/env bash\nexit 1\n' >"$tmp/col/bin/$n"
	done
	chmod +x "$tmp/col/bin"/*
	cp_() { CP_STATE="$tmp/col/cp.json" python3 -I "$ROOT/test/device_lifecycle/control_plane.py" "$@"; }
	collect() { # collect NONCE OUT CLIENT: the collector with ELE_ATTEST_CMD="CLIENT attest"
		rm -f "$tmp/hsm.log" "$tmp/col/tpm.runs"
		ELE_FAKE_LOG="$tmp/hsm.log" EK_FX="$tmp/col/ek.bin" TPM_RUNS="$tmp/col/tpm.runs" PATH="$tmp/col/bin:$PATH" \
			ELE_ATTEST_CMD="$3 attest" run bash "$ROOT/scripts/device-lifecycle/collect-evidence.sh" \
			--nonce "$1" --response-version 3 --ek-handle 0x81010001 --ek-template test-template -o "$2"
	}
	nonce=$(cp_ nonce)
	[[ $nonce =~ ^[0-9a-f]{32}$ ]] || fail "the stand-in's nonce is not 16 bytes of hex: $nonce"
	collect "$nonce" "$tmp/col/out.json" "$tmp/ele_cli"
	check "collect-evidence.sh with ELE_ATTEST_CMD bound to ele_client attest" 0
	[ -s "$tmp/col/tpm.runs" ] || fail "collect-evidence.sh did not run the tpm2_readpublic double"
	grep -q 'dev_attest len=16' "$tmp/hsm.log" || fail "collect-evidence.sh did not reach hsm_dev_attest with the 16-byte nonce"
	{
		for i in $(seq 0 255); do printf '%b' "\\x$(printf '%02x' $(((5 * i + 2) & 255)))"; done
		i=0
		while [ "$i" -lt 32 ]; do
			printf '%b' "\\x${nonce:i:2}"
			i=$((i + 2))
		done
	} >"$tmp/col/info.bin"
	b64() { base64 <"$1" | tr -d '\n=' | tr '+/' '-_'; }
	json=$(cat "$tmp/col/out.json" 2>/dev/null || true)
	case $json in
	*"\"signature\":\"$(b64 "$tmp/att_sig.bin")\""*) ;;
	*) fail "the bundle's signature is not the fake's signature bytes" ;;
	esac
	case $json in
	*"\"signed\":\"$(b64 "$tmp/col/info.bin")\""*) ;;
	*) fail "the bundle's signed region is not the fake's information bytes" ;;
	esac
	run cp_ endorse "$tmp/col/out.json"
	check "the stand-in's endorse-01 accepts the bundle of ele_client attest" 0 "endorse-01: EK certified"
	run cp_ enroll
	check "the stand-in's enroll-01 after endorse-01" 0 "enroll-01: enrolled"
	run cp_ device-attest tpm
	check "the stand-in's device-attest-01 tpm after enroll-01" 0 "device-attest-01: tpm attested"
	# A bundle made for an earlier nonce is refused after a new nonce.
	cp_ nonce >/dev/null
	run cp_ endorse "$tmp/col/out.json"
	check "endorse-01 refuses a bundle made for an earlier nonce" 1 "refused: endorse-01: the enclave attestation is not for this challenge"

	# hsm_dev_attest fails: the client is linked with --wrap=hsm_dev_attest
	# to a wrapper that sets the fake's own failure switch (attest_mode 1)
	# and calls it. The collector exits non-zero, writes no bundle and never
	# runs tpm2_readpublic; endorse-01 then has no bundle and refuses.
	cat >"$tmp/col/attest_fail.c" <<'EOF'
#include "hsm_api.h"
#include "ele_hsm_fake.h"
hsm_err_t __real_hsm_dev_attest(hsm_hdl_t sess_hdl, op_dev_attest_args_t *args);
hsm_err_t __wrap_hsm_dev_attest(hsm_hdl_t sess_hdl, op_dev_attest_args_t *args);
hsm_err_t __wrap_hsm_dev_attest(hsm_hdl_t sess_hdl, op_dev_attest_args_t *args)
{
	fake.attest_mode = 1;
	return __real_hsm_dev_attest(sess_hdl, args);
}
EOF
	run cc -std=gnu11 -D_POSIX_C_SOURCE=200809L -DELE_TEST -Wall -Wextra -Werror "${inc[@]}" -Wl,--wrap=hsm_dev_attest \
		-o "$tmp/ele_cli_attest_fail" "${bsrc[@]}" "$ROOT/secure-key-handling/client/ele_cli_args.c" \
		"$ROOT/secure-key-handling/client/ele_client_cli.c" "$ROOT/secure-key-handling/client/ele_trace.c" \
		"$tmp/col/attest_fail.c"
	check "ele_client over the fake with hsm_dev_attest failing compiles" 0
	nonce=$(cp_ nonce)
	collect "$nonce" "$tmp/col/fail.json" "$tmp/ele_cli_attest_fail"
	check "collect-evidence.sh exits non-zero when hsm_dev_attest fails" nonzero
	grep -q 'dev_attest len=16' "$tmp/hsm.log" || fail "the failing case did not reach hsm_dev_attest"
	[ ! -e "$tmp/col/fail.json" ] || fail "collect-evidence.sh wrote a bundle after a failed attestation"
	[ ! -s "$tmp/col/tpm.runs" ] || fail "collect-evidence.sh ran tpm2_readpublic after a failed attestation"
	run cp_ endorse "$tmp/col/fail.json"
	check "endorse-01 refuses when the collector wrote no bundle" 1 "refused: endorse-01 without an enclave attestation"
	run cp_ enroll
	check "enroll-01 refuses with no endorse-01" 1 "refused: enroll-01 before endorse-01"

	# --trace-fd N: the client appends one JSON line per operation, in the
	# fields of scripts/skh-policy-check.py, after the operation's own report
	# and before the exit; `make skh-policy-check` judges what it claimed.
	printf '0xaabbccdd\n' >"$tmp/tnonce"
	printf 'trace-test-message-5f3e\n' >"$tmp/tmsg"
	tsig=$(for i in $(seq 0 63); do printf '%02x' $(((3 * i + 1) & 255)); done)
	tr_policy() { # tr_policy NAME WANT_RC TRACE [WANT...]: make skh-policy-check on TRACE
		local name=$1 want=$2 trace=$3
		shift 3
		run make -s -C "$ROOT" skh-policy-check SKH_TRACE="$trace"
		check "$name" "$want" "$@"
	}
	# tr_clean NAME TRACE: printable ASCII only (no raw signature, response or
	# message bytes), and none of the nonce, message, signature, challenge or
	# response the runs used, in any spelling the test can name.
	tr_clean() {
		local name=$1 trace=$2 s bad=
		[ -s "$trace" ] || { fail "$name: the trace is empty"; return 0; }
		[ "$(LC_ALL=C tr -d '\n -~' <"$trace" | wc -c)" -eq 0 ] || bad="a byte that is not printable ASCII"
		for s in aabbccdd 2864434397 trace-test-message 7472616365 "$ch" 0a0b0c0d "${tsig:0:16}" "${want_sig:0:16}" \
			"${want_info:0:16}" "$(printf '%s' "$ch" | tr a-f A-F)"; do
			if grep -qiF -e "$s" "$trace"; then bad="${bad:+$bad; }$s"; fi
		done
		if [ -z "$bad" ]; then pass "$name"; else fail "$name" "the trace holds: $bad"; fi
	}

	# Over the success double: every command, one exact line each.
	rm -f "$tmp/tr_ok.jsonl"
	"$tmp/ele_cli_ok" --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256 3<"$tmp/tnonce" 8>>"$tmp/tr_ok.jsonl" >/dev/null 2>&1 ||
		fail "gen over the success double with --trace-fd exited nonzero"
	"$tmp/ele_cli_ok" --trace-fd 8 5 3 del 7 3<"$tmp/tnonce" 8>>"$tmp/tr_ok.jsonl" >/dev/null 2>&1 ||
		fail "del over the success double with --trace-fd exited nonzero"
	rc=0
	"$tmp/ele_cli_ok" --trace-fd 8 5 3 sign ecdsa-p256 7 6 3<"$tmp/tnonce" 6<"$tmp/tmsg" 8>>"$tmp/tr_ok.jsonl" >/dev/null 2>&1 || rc=$?
	[ "$rc" = 1 ] || fail "sign over the success double (which refuses every sign) exited $rc, want 1"
	"$tmp/ele_cli_ok" --trace-fd 8 attest "$ch" 8>>"$tmp/tr_ok.jsonl" >/dev/null 2>&1 ||
		fail "attest over the success double with --trace-fd exited nonzero"
	rc=0
	"$tmp/ele_cli_ok" --trace-fd 8 5 3 gen ecdsa-p256 3<"$tmp/tnonce" 8>>"$tmp/tr_ok.jsonl" >/dev/null 2>&1 || rc=$?
	[ "$rc" = 1 ] || fail "gen with the split unconfirmed and --trace-fd exited $rc, want 1"
	rc=0
	ELE_FAKE_SPLIT=1 "$tmp/ele_cli_ok" --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256 3<"$tmp/tnonce" 8>>"$tmp/tr_ok.jsonl" \
		>/dev/null 2>&1 || rc=$?
	[ "$rc" = 1 ] || fail "gen with the device split not configured and --trace-fd exited $rc, want 1"
	want_tr='{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p256","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true,"key_id":7,"claimed":"rollback-protected","exit":0}
{"api":"hsm","op":"key_delete","request_flags":["strict"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":true,"key_id":7,"claimed":"committed-not-rollback-protected","exit":0}
{"api":"hsm","op":"sign","key_id":7,"exit":1}
{"api":"hsm","op":"attest","exit":0}
{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p256","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":1}
{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p256","request_flags":["strict","monotonic"],"ack_flags":["strict","monotonic"],"warnings":[],"counter_split":false,"key_id":7,"claimed":"committed-not-rollback-protected","exit":1}'
	got_tr=$(cat "$tmp/tr_ok.jsonl" 2>/dev/null || true)
	if [ "$got_tr" = "$want_tr" ]; then
		pass "--trace-fd over the success double: one line per command, in the policy check's fields"
	else
		fail "--trace-fd over the success double: one line per command, in the policy check's fields" "got: $got_tr"
	fi
	tr_policy "make skh-policy-check accepts the success double's trace" 0 "$tmp/tr_ok.jsonl" "OK (6 records" \
		"ok 1 key_generate: rollback-protected" "ok 2 key_delete: not rollback-protected (reported)" \
		"ok 5 key_generate: not rollback-protected (reported)"
	tr_clean "the success double's trace holds no nonce, message, signature, challenge or response" "$tmp/tr_ok.jsonl"

	# Over the shipped backend and the fake: the backend never reports the
	# counter acknowledged, so no update claims protection, and the check
	# accepts every record as reported.
	rm -f "$tmp/tr_fake.jsonl" "$tmp/tr_att_i" "$tmp/tr_att_s"
	trun() { # trun WANT_RC ARGS...: the shipped-backend CLI, trace on fd 8
		local want=$1 rc=0
		shift
		ELE_FAKE_LOG="$tmp/hsm.log" "$tmp/ele_cli" "$@" 3<"$tmp/tnonce" 6<"$tmp/tmsg" 8>>"$tmp/tr_fake.jsonl" \
			>"$tmp/trun.out" 2>&1 || rc=$?
		[ "$rc" = "$want" ] || fail "ele_client $* over the fake with --trace-fd exited $rc, want $want"
	}
	trun 1 --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256
	trun 0 --trace-fd 8 5 3 sign ecdsa-p256 7 6
	[ "$(head -n 1 "$tmp/trun.out")" = "$tsig" ] || fail "sign with --trace-fd did not print the signature as before"
	trun 1 --trace-fd 8 5 3 del 7
	trun 0 --trace-fd 8 attest "$ch"
	trun 0 --trace-fd 8 attest "$ch" "$tmp/tr_att_i" "$tmp/tr_att_s"
	if [ ! -s "$tmp/tr_att_i" ] || [ ! -s "$tmp/tr_att_s" ]; then
		fail "attest with paths and --trace-fd did not write both files"
	fi
	# A failed attest: its target directory does not exist.
	trun 1 --trace-fd 8 attest "$ch" "$tmp/tr_none/i" "$tmp/tr_none/s"
	ELE_FAKE_SPLIT=1 trun 1 --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256
	n=$(wc -l <"$tmp/tr_fake.jsonl" 2>/dev/null || echo 0)
	[ "$n" -eq 7 ] || fail "the fake's trace has $n lines, want one per command (7)"
	for want in '"op":"key_generate","generated_in":"enclave","key_params":"ecdsa-p256","request_flags":["strict","monotonic"]' \
		'{"api":"hsm","op":"sign","key_id":7,"exit":0}' '"op":"key_delete","request_flags":["strict"]' \
		'{"api":"hsm","op":"attest","exit":0}' '{"api":"hsm","op":"attest","exit":1}'; do
		grep -qF -e "$want" "$tmp/tr_fake.jsonl" || fail "the fake's trace lacks $want"
	done
	if grep -qF '"claimed":"rollback-protected"' "$tmp/tr_fake.jsonl"; then
		fail "an update over the shipped backend claimed rollback protection"
	fi
	tr_policy "make skh-policy-check accepts the shipped backend's trace" 0 "$tmp/tr_fake.jsonl" "OK (7 records"
	tr_clean "the shipped backend's trace holds no nonce, message, signature, challenge or response" "$tmp/tr_fake.jsonl"

	# An unlisted key parameter (ML-DSA): exit 4 and no library call. The
	# generate's own record, the K2 evidence, is judged alone, as the board
	# step runs it (docs/secure-key-handling/board-validation.md, K2: no
	# --split-confirmed): it names the parameter asked for, sent and
	# acknowledged no flag, holds no key and carries exit 4. The trace file
	# is compared byte for byte, its one newline included.
	k2_gen='{"api":"hsm","op":"key_generate","generated_in":"enclave","key_params":"ml-dsa-65","request_flags":[],"ack_flags":[],"warnings":[],"counter_split":false,"claimed":"not-committed","exit":4}'
	printf '%s\n' "$k2_gen" >"$tmp/k2_want.jsonl"
	k2_gen_ok() { # k2_gen_ok TRACE: TRACE is exactly the K2 generate record and its newline
		cmp -s "$tmp/k2_want.jsonl" "$1"
	}
	# The board's K2 command as board-validation.md's K2 row writes it: its
	# arguments, its descriptors and its redirections, run below with only the
	# placeholders replaced by fixture values.
	k2_row=$(grep -m 1 -F -- '| K2 | `' "$ROOT/docs/secure-key-handling/board-validation.md" || true)
	k2_cmd=${k2_row#'| K2 | `'}
	k2_cmd=${k2_cmd%%'`'*}
	# The row is run by bash below, and bash opens every redirection target
	# before the client starts: the whole command must match one narrow
	# grammar, the trace into k2-trace.jsonl in the run directory and the
	# nonce from <nonce-file>, or nothing runs. No other word, operator,
	# redirection, path or option (--split-confirmed among them) passes.
	k2_cmd_ok() { # k2_cmd_ok CMD: CMD is the K2 command shape, else the reason on stdout
		local re='^ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace\.jsonl 4< <nonce-file>$'
		# The descriptors first, by name: the client exits 4 before it reads
		# the nonce, so a wrong nonce descriptor would not show in the run.
		local fds='^ele_client --trace-fd ([0-9]+) <store-id> ([0-9]+) gen '
		if [[ $1 =~ $fds ]]; then
			[ "${BASH_REMATCH[1]}" = 3 ] || { echo "the trace descriptor argument is ${BASH_REMATCH[1]}, want 3"; return 1; }
			[ "${BASH_REMATCH[2]}" = 4 ] || { echo "the nonce descriptor argument is ${BASH_REMATCH[2]}, want 4"; return 1; }
		fi
		[[ $1 == *' 3> k2-trace.jsonl'* ]] || { echo "the trace is not written to fd 3 (3> k2-trace.jsonl)"; return 1; }
		[[ $1 == *' 4< <nonce-file>'* ]] || { echo "the nonce is not read on fd 4 (4< <nonce-file>)"; return 1; }
		# board-validation.md writes the trace redirection first.
		[[ ${1%%' 3> k2-trace.jsonl'*} != *' 4< <nonce-file>'* ]] ||
			{ echo "the redirections are not in the documented order (3> k2-trace.jsonl, then 4< <nonce-file>)"; return 1; }
		[[ $1 =~ $re ]] && return 0
		echo "not the K2 command shape: ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65, 3> k2-trace.jsonl and 4< <nonce-file>"
		return 1
	}
	if ! k2_why=$(k2_cmd_ok "$k2_cmd"); then
		fail "board-validation.md's K2 command: $k2_why" "got: $k2_cmd"
		k2_cmd=
	fi
	# The grammar bites: a row that writes, reads or runs anything else fails it.
	k2_doc='ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file>'
	k2_cmd_ok "$k2_doc" >/dev/null || fail "the K2 grammar refuses the documented command" "got: $k2_doc"
	for k2_bad in \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> /etc/k2-trace.jsonl 4< <nonce-file>' \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> ../k2-trace.jsonl 4< <nonce-file>' \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file> > /tmp/k2-out' \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file> 2>> ~/.bashrc' \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3>k2-trace.jsonl 4<<nonce-file>' \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file>; true' \
		'ele_client --split-confirmed --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file>' \
		'ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file> 5> x'; do
		if k2_cmd_ok "$k2_bad" >/dev/null; then
			fail "the K2 grammar accepts a command that redirects or runs more" "got: $k2_bad"
			k2_bit=no
		fi
	done
	[ "${k2_bit:-}" = no ] || pass "the K2 grammar refuses redirections outside the run directory, extra redirections and operators"
	# The descriptors: trace on fd 3, nonce on fd 4, as argument and as
	# redirection, in the documented order. Each mutant names its own fault.
	while IFS='|' read -r k2_bad k2_want; do
		if k2_why=$(k2_cmd_ok "$k2_bad"); then
			fail "the K2 grammar accepts a wrong descriptor" "got: $k2_bad"
		elif [ "$k2_why" != "$k2_want" ]; then
			fail "the K2 grammar refuses a wrong descriptor for another reason" "got: $k2_why; want: $k2_want; command: $k2_bad"
		else
			pass "the K2 grammar refuses: $k2_want"
		fi
	done <<'K2FDS'
ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 3> k2-trace.jsonl 5< <nonce-file>|the nonce is not read on fd 4 (4< <nonce-file>)
ele_client --trace-fd 3 <store-id> 5 gen ml-dsa-65 3> k2-trace.jsonl 4< <nonce-file>|the nonce descriptor argument is 5, want 4
ele_client --trace-fd 3 <store-id> 5 gen ml-dsa-65 3> k2-trace.jsonl 5< <nonce-file>|the nonce descriptor argument is 5, want 4
ele_client --trace-fd 8 <store-id> 4 gen ml-dsa-65 8> k2-trace.jsonl 4< <nonce-file>|the trace descriptor argument is 8, want 3
ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 5> k2-trace.jsonl 4< <nonce-file>|the trace is not written to fd 3 (3> k2-trace.jsonl)
ele_client --trace-fd 3 <store-id> 4 gen ml-dsa-65 4< <nonce-file> 3> k2-trace.jsonl|the redirections are not in the documented order (3> k2-trace.jsonl, then 4< <nonce-file>)
K2FDS
	# The comparison itself: an extra blank line, or no final newline, fails.
	printf '%s\n\n' "$k2_gen" >"$tmp/k2_blank.jsonl"
	printf '%s' "$k2_gen" >"$tmp/k2_nonl.jsonl"
	if k2_gen_ok "$tmp/k2_blank.jsonl" || k2_gen_ok "$tmp/k2_nonl.jsonl"; then
		fail "the K2 comparison accepts an extra blank line or a missing newline"
	else
		pass "the K2 comparison refuses an extra blank line and a missing newline"
	fi
	rm -f "$tmp/tr_fake.jsonl" "$tmp/hsm.log" "$tmp/k2_blank.jsonl" "$tmp/k2_nonl.jsonl"
	# Run in its own directory, ele_client on PATH, into a trace file that
	# already holds a stale line: the board's 3> truncates it, so the file
	# holds the one record only.
	rm -rf "$tmp/k2run" "$tmp/k2bin"
	mkdir "$tmp/k2run" "$tmp/k2bin"
	ln -s "$tmp/ele_cli" "$tmp/k2bin/ele_client"
	printf '%s\n' '{"api":"hsm","op":"attest","exit":0}' >"$tmp/k2run/k2-trace.jsonl"
	k2_run=${k2_cmd//'<store-id>'/5}
	k2_run=${k2_run//'<nonce-file>'/$(printf '%q' "$tmp/tnonce")}
	rc=0
	(cd "$tmp/k2run" && PATH="$tmp/k2bin:$PATH" ELE_FAKE_LOG="$tmp/hsm.log" bash -c "$k2_run") >"$tmp/k2run.out" 2>&1 || rc=$?
	[ "$rc" = 4 ] || fail "board-validation.md's K2 command exited $rc, want 4" "command: $k2_run; output: $(cat "$tmp/k2run.out")"
	[ ! -e "$tmp/hsm.log" ] || fail "board-validation.md's K2 command made a library call"
	cp "$tmp/k2run/k2-trace.jsonl" "$tmp/tr_k2gen.jsonl"
	if k2_gen_ok "$tmp/tr_k2gen.jsonl"; then
		pass "board-validation.md's K2 command, run as written, traces one generate record: key_params ml-dsa-65, no flag, no key, exit 4"
	else
		fail "board-validation.md's K2 command, run as written, traces one generate record: key_params ml-dsa-65, no flag, no key, exit 4" \
			"got: $(cat "$tmp/tr_k2gen.jsonl")"
	fi
	trun 4 --split-confirmed --trace-fd 8 5 3 gen ml-dsa-65
	if k2_gen_ok "$tmp/tr_fake.jsonl"; then
		pass "gen ml-dsa-65 with --split-confirmed traces the same record"
	else
		fail "gen ml-dsa-65 with --split-confirmed traces another record" "got: $(cat "$tmp/tr_fake.jsonl")"
	fi
	rm -f "$tmp/tr_fake.jsonl"
	trun 4 --trace-fd 8 5 3 sign ml-dsa-65 7 6
	printf '%s\n' '{"api":"hsm","op":"sign","key_id":7,"exit":4}' >"$tmp/k2_sign_want.jsonl"
	cmp -s "$tmp/k2_sign_want.jsonl" "$tmp/tr_fake.jsonl" ||
		fail "sign ml-dsa-65 did not trace one sign record with exit 4" "got: $(cat "$tmp/tr_fake.jsonl")"
	[ ! -e "$tmp/hsm.log" ] || fail "an unsupported request over the fake made a library call"
	cat "$tmp/tr_k2gen.jsonl" "$tmp/tr_fake.jsonl" >"$tmp/tr_k2.jsonl"
	tr_policy "make skh-policy-check keeps an unsupported request with no flag sent" 0 "$tmp/tr_k2.jsonl" \
		"OK (2 records"

	# The client directory by its own name: the attest loop above reuses d.
	cdir=$ROOT/secure-key-handling/client
	mkdir -p "$tmp/mut"
	# The K2 test bites: a client that writes the wrong exit on the generate
	# record alone (test-only copy) fails it, though the process still exits 4.
	src=$(cat "$cdir/ele_client_cli.c")
	mut=${src/'l.key_params = cmd->params->name;'/'l.key_params = cmd->params->name; l.exit_code = rc == 4 ? 0 : rc;'}
	[ "$mut" != "$src" ] || fail "the generate exit mutation did not apply"
	printf '%s\n' "$mut" >"$tmp/mut/ele_client_cli.c"
	run cc -std=gnu11 -D_POSIX_C_SOURCE=200809L -DELE_TEST -Wall -Wextra -Werror "${inc[@]}" -I"$cdir" -o "$tmp/ele_cli_gexit" \
		"${bsrc[@]}" "$cdir/ele_cli_args.c" "$tmp/mut/ele_client_cli.c" "$cdir/ele_trace.c"
	check "the wrong-exit client compiles" 0
	rm -f "$tmp/tr_gexit.jsonl"
	rc=0
	"$tmp/ele_cli_gexit" --trace-fd 8 5 3 gen ml-dsa-65 3<"$tmp/tnonce" 8>>"$tmp/tr_gexit.jsonl" \
		>/dev/null 2>&1 || rc=$?
	[ "$rc" = 4 ] || fail "the wrong-exit client's gen ml-dsa-65 exited $rc, want 4"
	if k2_gen_ok "$tmp/tr_gexit.jsonl"; then
		fail "the K2 generate test passed a generate record with the wrong exit" "got: $(cat "$tmp/tr_gexit.jsonl")"
	elif grep -qF '"key_params":"ml-dsa-65",' "$tmp/tr_gexit.jsonl" && grep -qF '"exit":0}' "$tmp/tr_gexit.jsonl"; then
		pass "the K2 generate test refuses a generate record with the wrong exit"
	else
		fail "the wrong-exit client did not write its generate record" "got: $(cat "$tmp/tr_gexit.jsonl")"
	fi

	# pub: a read, so a record with the key id and the exit, no flags and
	# no claim; the coordinates never enter the trace.
	rm -f "$tmp/tr_fake.jsonl" "$tmp/hsm.log"
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 trun 0 --trace-fd 8 5 3 pub ecdsa-p384 7
	[ "$(head -n 1 "$tmp/trun.out")" = "$(pub_hex 96 7)" ] || fail "pub with --trace-fd did not print the key as before"
	ELE_FAKE_KEY_PARAMS=ecdsa-p384 ELE_FAKE_PUB_SIZE=64 trun 1 --trace-fd 8 5 3 pub ecdsa-p384 7
	trun 4 --trace-fd 8 5 3 pub ml-dsa-65 7
	for want in '{"api":"hsm","op":"pub_key_recovery","key_id":7,"exit":0}' \
		'{"api":"hsm","op":"pub_key_recovery","key_id":7,"exit":1}' \
		'{"api":"hsm","op":"pub_key_recovery","key_id":7,"exit":4}'; do
		grep -qF -e "$want" "$tmp/tr_fake.jsonl" || fail "the pub trace lacks $want"
	done
	if grep -qF -e "$(pub_hex 96 7 | cut -c1-16)" "$tmp/tr_fake.jsonl"; then
		fail "the pub trace holds public key bytes"
	fi
	tr_policy "make skh-policy-check accepts a pub_key_recovery record" 0 "$tmp/tr_fake.jsonl" "OK (3 records"

	# A double changed to claim protection without the counter acknowledgement
	# (test-only copies: the double withholds the counter acknowledgement and
	# the client's classifier no longer asks for it) writes a trace the check
	# refuses.
	src=$(cat "$cdir/testdata/ele_hsm_cli_double.c")
	mut=${src/'ack->counter_acked = (flags & ELE_REQ_MONOTONIC_COUNTER) != 0;'/'ack->counter_acked = false;'}
	[ "$mut" != "$src" ] || fail "the double mutation did not apply"
	printf '%s\n' "$mut" >"$tmp/mut/ele_hsm_cli_double.c"
	src=$(cat "$cdir/ele_client.c")
	mut=${src/'&& ack && ack->counter_acked;'/'&& ack;'}
	[ "$mut" != "$src" ] || fail "the classifier mutation did not apply"
	printf '%s\n' "$mut" >"$tmp/mut/ele_client.c"
	run cc -std=gnu11 -D_POSIX_C_SOURCE=200809L -DELE_TEST -Wall -Wextra -Werror "${inc[@]}" -I"$cdir" -o "$tmp/ele_cli_mut" \
		"$tmp/mut/ele_hsm_cli_double.c" "$tmp/mut/ele_client.c" "$cdir/ele_cli_args.c" "$cdir/ele_client_cli.c" "$cdir/ele_trace.c"
	check "the claiming double compiles" 0
	rm -f "$tmp/tr_mut.jsonl"
	run "$tmp/ele_cli_mut" --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256 3<"$tmp/tnonce" 8>>"$tmp/tr_mut.jsonl"
	check "the claiming double reports rollback protection" 0 "rollback-protected"
	grep -qF '"ack_flags":["strict"],' "$tmp/tr_mut.jsonl" || fail "the claiming double's trace does not show the counter unacknowledged"
	# make exits 2 when the check's recipe fails (the check itself exits 1).
	tr_policy "make skh-policy-check refuses a claim of protection without the counter acknowledgement" 2 "$tmp/tr_mut.jsonl" \
		"FAIL 1 key_generate" "monotonic flag not acknowledged"

	# A trace descriptor that is not open for writing (closed or read-only)
	# is refused before any HSM call: no update commits in the enclave
	# behind a nonzero exit, and a closed number cannot be reused by a
	# descriptor the run opens later.
	cli 0 --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256 8</dev/null
	check "gen with a read-only trace descriptor is refused" 2 "trace fd 8 is not open for writing"
	no_hsm_call "gen with a read-only trace descriptor"
	cli 0 --split-confirmed --trace-fd 9 5 3 gen ecdsa-p256 9<&-
	check "gen with a closed trace descriptor is refused" 2 "trace fd 9 is not open for writing"
	no_hsm_call "gen with a closed trace descriptor"
	cli 0 --trace-fd 8 5 3 del 7 8</dev/null
	check "del with a read-only trace descriptor is refused" 2 "trace fd 8 is not open for writing"
	no_hsm_call "del with a read-only trace descriptor"
	cli 0 --trace-fd 9 5 3 del 7 9<&-
	check "del with a closed trace descriptor is refused" 2 "trace fd 9 is not open for writing"
	no_hsm_call "del with a closed trace descriptor"
	cli 0 --trace-fd 8 5 3 sign ecdsa-p256 7 6 8</dev/null
	check "sign with a read-only trace descriptor is refused" 2 "trace fd 8 is not open for writing"
	no_hsm_call "sign with a read-only trace descriptor"
	cli 0 --trace-fd 9 5 3 sign ecdsa-p256 7 6 9<&-
	check "sign with a closed trace descriptor is refused" 2 "trace fd 9 is not open for writing"
	no_hsm_call "sign with a closed trace descriptor"
	cli 0 --trace-fd 8 attest "$ch" 8</dev/null
	check "attest with a read-only trace descriptor is refused" 2 "trace fd 8 is not open for writing"
	no_hsm_call "attest with a read-only trace descriptor"
	cli 0 --trace-fd 9 attest "$ch" 9<&-
	check "attest with a closed trace descriptor is refused" 2 "trace fd 9 is not open for writing"
	no_hsm_call "attest with a closed trace descriptor"
	# A trace that cannot be written at the end (a full device) makes the
	# exit nonzero, after the operation's own report.
	if [ -w /dev/full ]; then
		run "$tmp/ele_cli_ok" --split-confirmed --trace-fd 8 5 3 gen ecdsa-p256 3<"$tmp/tnonce" 8>/dev/full
		check "gen with a full trace descriptor exits 1 after its report" 1 "key 7 rollback-protected" "cannot write the trace"
		case $OUT in *"key 7 rollback-protected"*"cannot write the trace"*) ;; *) fail "the trace failure came before the gen report" ;; esac
		run "$tmp/ele_cli_ok" --trace-fd 8 attest "$ch" 8>/dev/full
		check "attest with a full trace descriptor exits 1 after its report" 1 "sig $want_sig" "cannot write the trace"
		ELE_FAKE_LOG="$tmp/hsm.log" run "$tmp/ele_cli" --trace-fd 8 5 3 sign ecdsa-p256 7 6 3<"$tmp/tnonce" 6<"$tmp/tmsg" 8>/dev/full
		check "sign with a full trace descriptor exits 1 after the signature" 1 "$tsig" "cannot write the trace"
		# An update that already failed keeps its own exit status.
		run "$tmp/ele_cli_ok" --trace-fd 8 5 3 gen ecdsa-p256 3<"$tmp/tnonce" 8>/dev/full
		check "a refused gen with a full trace descriptor keeps exit 1" 1 "refused" "cannot write the trace"
	fi
	# The trace never shares the nonce or the message descriptor: a usage
	# error before any HSM call.
	cli 0 --split-confirmed --trace-fd 3 5 3 gen ecdsa-p256
	check "--trace-fd on the nonce descriptor is a usage error" 2 "usage"
	no_hsm_call "--trace-fd on the nonce descriptor"
	cli 0 --trace-fd 6 5 3 sign ecdsa-p256 7 6
	check "--trace-fd on the message descriptor is a usage error" 2 "usage"
	no_hsm_call "--trace-fd on the message descriptor"
	cli 0 --trace-fd 1024 attest "$ch"
	check "--trace-fd 1024 is a usage error" 2 "usage"
	no_hsm_call "--trace-fd 1024"
elif [ "${REQUIRE_ELE_SRC:-}" = 1 ]; then
	# The toolchain image sets REQUIRE_ELE_SRC=1 beside ELE_SRC, the verified
	# pinned source. There, not finding it is a failure, not a skip.
	fail "ELE_SRC is required (REQUIRE_ELE_SRC=1) and does not name the pinned source: ${ELE_SRC:-unset}"
else
	echo "skip: ELE_SRC unset (backend constants check skipped; the build script runs it)"
fi

finish
