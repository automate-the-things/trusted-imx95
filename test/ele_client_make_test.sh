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
hooks='ele_hsm_wipe_hook|ele_hsm_lockall_override|ele_hsm_scrub_hook|ele_hsm_result_len_override|ele_hsm_event_hook|ele_parse_u32_calls|ele_cli_lockall_override|ele_cli_read_hook'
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

exit $fails
