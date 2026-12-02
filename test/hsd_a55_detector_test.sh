#!/usr/bin/env bash
# test/hsd_a55_detector_test.sh: host tests of the Cortex-A55 tamper detector
# (hsm-self-defence/a55/detector.{c,h}, issue #283, part of #26).
# Compiles detector_test.c with cc -std=c99 -Wall -Wextra -Werror (plus
# -fsanitize=address,undefined when the compiler supports it) into a temp
# dir, runs it, checks that the record format the doc describes is the one
# the test pins, and that a mutant which guesses a malformed counter fails
# the test. No cc fails the test; nothing is skipped. Nothing opens a device.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
. "$here/lib.sh"

src=$ROOT/hsm-self-defence/a55
doc=$ROOT/docs/hsm-self-defence/a55-detector.md

if ! command -v cc >/dev/null 2>&1; then
	echo "FAIL hsd_a55_detector: no C compiler (cc) on PATH; the host tests cannot run"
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
echo "hsd_a55_detector: compiler flags: ${cflags[*]} ($mode)"

bin=$TMP_ROOT/detector_test
run cc "${cflags[@]}" -I"$src" -o "$bin" "$src/detector_test.c" "$src/detector.c"
if expect_rc "detector_test compiles" 0; then
	run "$bin"
	check "detector_test runs" 0 "all passed"
else
	echo "$OUT"
fi

# Every key of the full golden record in detector_test.c is documented in
# a55-detector.md.
testtxt=$(<"$src/detector_test.c")
doctxt=$(<"$doc")
golden=${testtxt#*golden_full\[\] =}
golden=${golden%%;*}
keys=()
while IFS= read -r line; do
	[[ $line =~ ^[[:space:]]+\"([a-z_.]+)= ]] || continue
	keys+=("${BASH_REMATCH[1]}")
done <<<"$golden"
missing=
for k in "${keys[@]}"; do
	[[ $doctxt == *"$k="* ]] || missing+=" $k"
done
if [ "${#keys[@]}" -ge 30 ] && [ -z "$missing" ]; then
	pass "every golden record key (${#keys[@]}) is in a55-detector.md"
else
	fail "golden record keys in a55-detector.md" "keys: ${#keys[@]}; missing:$missing"
fi

# Negative case: a scratch copy whose counter parser accepts trailing junk
# (guessing "12a" is 12) must make the test fail.
scratch=$TMP_ROOT/mutant
mkdir -p "$scratch"
cp "$src"/detector.[ch] "$src/detector_test.c" "$scratch/"
parser=$(<"$scratch/detector.c")
needle='if (!take_u64(t.text, n, &pos, UINT32_MAX, &v) || pos != n)'
if [[ $parser != *"$needle"* ]]; then
	fail "mutant: trailing-junk check present in parser" "needle not found"
else
	# The replacement is quoted: bash 5.2 expands an unquoted '&' to the match.
	mutant='if (!take_u64(t.text, n, &pos, UINT32_MAX, &v))'
	printf '%s\n' "${parser/"$needle"/"$mutant"}" >"$scratch/detector.c"
	run cc "${cflags[@]}" -I"$scratch" -o "$scratch/t" "$scratch/detector_test.c" "$scratch/detector.c"
	if [ "$RC" -ne 0 ]; then
		fail "mutant parser (accepts trailing junk) compiles" "$OUT"
	else
		run "$scratch/t"
		check "mutant parser accepting trailing junk fails the test" nonzero "FAIL"
	fi
fi

finish
