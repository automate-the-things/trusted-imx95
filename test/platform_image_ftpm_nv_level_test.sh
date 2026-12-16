#!/usr/bin/env bash
# The fTPM NV protection level generator (SPEC row ftpm, issue #378; plan 378
# slice 8): ftpm-nv-level prints one line per selection, in the SPEC row's
# words, and refuses anything else with exit 2 and an empty standard output.
# optee-ftpm's do_deploy runs it; the image carries its output
# (test/platform_image_ftpm_test.sh guards the recipes).
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

gen=$ROOT/platform-image/recipes-security/optee/optee-ftpm/ftpm-nv-level
reefs_line='ftpm-nv-level: REE FS, no rollback protection'
rpmb_line='ftpm-nv-level: RPMB'

# has_text TEXT STRING / not_text TEXT STRING: TEXT holds (does not hold) STRING.
has_text() { [[ $1 == *"$2"* ]]; }
not_text() { [[ $1 != *"$2"* ]]; }
# no_device FILE: no non-comment line of FILE names /dev, /sys, /proc or a tpm2 tool.
no_device() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '' | '#'*) continue ;; esac
		case $l in *'/dev'* | *'/sys'* | *'/proc'* | *tpm2*) return 1 ;; esac
	done <"$1"
}

expect "the generator exists" test -s "$gen"
expect "the generator is POSIX sh" test "$(head -n 1 "$gen")" = '#!/bin/sh'

# lvl ARG...: runs the generator under sh with ARG..., standard output to
# $TMP_ROOT/out, standard error to $TMP_ROOT/err; prints the exit status.
lvl() {
	local rc=0
	sh "$gen" "$@" >"$TMP_ROOT/out" 2>"$TMP_ROOT/err" || rc=$?
	echo "$rc"
}

# printed SELECTION LINE: the generator prints exactly LINE and one newline for
# SELECTION, nothing on standard error, and exits 0.
printed() {
	[ "$(lvl "$1")" -eq 0 ] || return 1
	printf '%s\n' "$2" >"$TMP_ROOT/want"
	cmp -s "$TMP_ROOT/out" "$TMP_ROOT/want" || return 1
	[ ! -s "$TMP_ROOT/err" ]
}
expect "reefs prints its one line, byte for byte" printed reefs "$reefs_line"
expect "rpmb prints its one line, byte for byte" printed rpmb "$rpmb_line"

# refused ARG...: exit 2, nothing on standard output, a message on standard error.
refused() {
	[ "$(lvl "$@")" -eq 2 ] || return 1
	[ ! -s "$TMP_ROOT/out" ] || return 1
	[ -s "$TMP_ROOT/err" ]
}
expect "no argument is refused" refused
expect "an empty argument is refused" refused ''
expect "an unknown selection is refused" refused emmc
expect "an upper-case selection is refused" refused REEFS
expect "an upper-case rpmb is refused" refused RPMB
expect "a second argument is refused" refused reefs rpmb
expect "a second argument after rpmb is refused" refused rpmb ''
expect "a selection with a trailing space is refused" refused 'reefs '

expect "the development line holds 'no rollback protection'" has_text "$reefs_line" 'no rollback protection'
expect "the production line does not" not_text "$rpmb_line" 'no rollback protection'
expect "the production line names RPMB" has_text "$rpmb_line" 'RPMB'
expect "the development line names REE FS" has_text "$reefs_line" 'REE FS'

# The generator reads no device and no TPM and writes no file: run from an
# empty directory, it leaves that directory empty.
mkdir "$TMP_ROOT/cwd"
clean_run() {
	(cd "$TMP_ROOT/cwd" && sh "$gen" reefs >/dev/null && sh "$gen" rpmb >/dev/null) || return 1
	[ -z "$(ls -A "$TMP_ROOT/cwd")" ]
}
expect "the generator writes no file" clean_run
expect "the generator names no device or TPM" no_device "$gen"

finish
