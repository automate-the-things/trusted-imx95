#!/usr/bin/env bash
# test/hsd_a55_reader_test.sh: host tests of the Cortex-A55 tamper detector's
# reader (hsm-self-defence/a55/reader.{c,h}, issue #291, part of #283 and #26).
# Compiles reader_test.c with the reader and the detector with cc -std=c99
# -Wall -Wextra -Werror (plus -fsanitize=address,undefined when the compiler
# supports it) into a temp dir, runs it on a fake root tree in that temp dir,
# checks that its golden record is the detector test's, and that mutants which
# drop O_NOFOLLOW or read only the bound (not bound + 1) fail the test. No cc
# fails the test. Nothing outside the temp dir is opened; nothing is written
# outside it.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
. "$here/lib.sh"

src=$ROOT/hsm-self-defence/a55

if ! command -v cc >/dev/null 2>&1; then
	echo "FAIL hsd_a55_reader: no C compiler (cc) on PATH; the host tests cannot run"
	exit 1
fi

cflags=(-std=c99 -Wall -Wextra -Werror -O1 -g)
mode=plain
printf 'int main(void){return 0;}\n' >"$TMP_ROOT/probe.c"
if cc "${cflags[@]}" -fsanitize=address,undefined "$TMP_ROOT/probe.c" -o "$TMP_ROOT/probe" >/dev/null 2>&1 &&
	"$TMP_ROOT/probe" >/dev/null 2>&1; then
	cflags+=("-fsanitize=address,undefined" -fno-sanitize-recover=undefined)
	mode=sanitized
fi
echo "hsd_a55_reader: compiler flags: ${cflags[*]} ($mode)"

# build_and_run <name> <dir with reader.[ch], detector.[ch], reader_test.c>:
# compiles, then runs the test on a fresh empty tree; leaves RC and OUT.
build_and_run() {
	local name=$1 dir=$2
	run cc "${cflags[@]}" -I"$dir" -o "$TMP_ROOT/$name" "$dir/reader_test.c" "$dir/reader.c" "$dir/detector.c"
	[ "$RC" -eq 0 ] || return 0
	mkdir "$TMP_ROOT/$name.tree"
	run "$TMP_ROOT/$name" "$TMP_ROOT/$name.tree"
}

build_and_run reader_test "$src"
check "reader_test runs" 0 "all passed"
# Say which cases were skipped (the unreadable file, when run as root).
while IFS= read -r line; do
	if [[ $line == "SKIP "* ]]; then echo "     $line"; fi
done <<<"$OUT"

# The end-to-end golden record is the detector test's, byte for byte.
golden_of() {
	local t
	t=$(<"$1")
	t=${t#*golden_full\[\] =}
	printf '%s' "${t%%;*}"
}
if [ "$(golden_of "$src/reader_test.c")" = "$(golden_of "$src/detector_test.c")" ]; then
	pass "reader_test golden record is detector_test's"
else
	fail "reader_test golden record is detector_test's" "golden_full differs"
fi

# mutant <name> <needle> <replacement> <what>: a scratch copy of reader.c with
# needle replaced must still compile and must fail the test.
mutant() {
	local name=$1 needle=$2 repl=$3 what=$4 dir=$TMP_ROOT/$1 text
	mkdir -p "$dir"
	cp "$src"/reader.[ch] "$src"/detector.[ch] "$src/reader_test.c" "$dir/"
	text=$(<"$dir/reader.c")
	if [[ $text != *"$needle"* ]]; then
		fail "mutant $what: needle in reader.c" "needle not found: $needle"
		return 0
	fi
	# The replacement is quoted: bash 5.2 expands an unquoted '&' to the match.
	printf '%s\n' "${text/"$needle"/"$repl"}" >"$dir/reader.c"
	build_and_run "$name.bin" "$dir"
	if [ ! -x "$TMP_ROOT/$name.bin" ]; then
		fail "mutant $what compiles" "$OUT"
		return 0
	fi
	check "mutant $what fails the test" nonzero "FAIL"
}

mutant no_nofollow \
	'(O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)' \
	'(O_RDONLY | O_CLOEXEC | O_NONBLOCK)' \
	"dropping O_NOFOLLOW"
mutant bound_only \
	'read_upto(fd, buf, bound + 1u)' \
	'read_upto(fd, buf, bound)' \
	"reading only the bound"

finish
