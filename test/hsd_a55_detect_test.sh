#!/usr/bin/env bash
# test/hsd_a55_detect_test.sh: host tests of hsd-a55-detect, the Cortex-A55
# tamper detector's command (hsm-self-defence/a55/detector_main.c, issue #297,
# part of #283 and #26). Compiles the command with the reader and the detector
# with cc -std=c99 -Wall -Wextra -Werror (plus -fsanitize=address,undefined
# when the compiler supports it) into a temp dir and runs it on fake root trees
# in that temp dir: the golden record, --set, refused --set forms, the out
# directory missing, a symlink or a directory at the out path, an unopenable
# root, the out file's mode and the stderr line. Mutants of detector_main.c
# that write in place through the out path, or leave the temp file behind on
# failure, must fail the same cases. No cc fails the test. Nothing outside the
# temp dir is opened or written.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
. "$here/lib.sh"

src=$ROOT/hsm-self-defence/a55

if ! command -v cc >/dev/null 2>&1; then
	echo "FAIL hsd_a55_detect: no C compiler (cc) on PATH; the host tests cannot run"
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
echo "hsd_a55_detect: compiler flags: ${cflags[*]} ($mode)"

# golden <name>: the text of static const char <name>[] in reader_test.c (the
# detector test's golden records, byte for byte).
golden() {
	local t line out=
	t=$(<"$src/reader_test.c")
	t=${t#*"$1"\[\] =}
	t=${t%%;*}
	while IFS= read -r line; do
		line=${line#"${line%%[![:space:]]*}"}
		[ -n "$line" ] || continue
		line=${line#\"}
		line=${line%\"}
		out+=$line
	done <<<"$t"
	printf '%b' "$out"
}
golden golden_full >"$TMP_ROOT/golden_full"
golden golden_absent >"$TMP_ROOT/golden_absent"

# A marker no record or summary may carry: input text is never echoed.
MARK=attacker-shaped-text-7c1e

# put <tree> <relpath> <text>: writes one fake input file.
put() {
	mkdir -p "$(dirname "$1/$2")"
	printf '%b' "$3" >"$1/$2"
}

# not_grep <text> <file>: no line of the file starts with the text.
not_grep() {
	! grep -q "^$1" "$2"
}

# full_tree <tree> <ele dir> <case switch path>: every input of the reader
# test's full tree (golden_full), the placeholders at the given places.
full_tree() {
	local t=$1 pfx='[    0.512345] imx-sm-misc scmi_dev.5: '
	put "$t" run/hsd-a55/kernel-log "[    0.100000] Booting Linux on physical CPU 0x0\n[    0.2] $MARK\n${pfx}SYS Boot reason: wdog3, origin: 2, errid: -1\n${pfx}SYS shutdown reason: wdog3, origin: 2, errid: -1\n${pfx}LM Boot reason: sw, origin: 7, errid: 0\n"
	put "$t" sys/class/watchdog/watchdog0/bootstatus '32\n'
	put "$t" "$2/timeout_count" '3\n'
	put "$t" "$2/recovery_count" '1\n'
	put "$t" "$2/circuit_breaker_state" 'closed\n'
	put "$t" run/hsd-a55/dmsetup-status 'rootfs: 0 2097152 verity V\n'
	put "$t" sys/kernel/security/lockdown 'none [integrity] confidentiality\n'
	put "$t" "$3" '1\n'
}

# no_temp <dir>: nothing but the expected names is left in the out directory.
no_temp() {
	local f
	for f in "$1"/.* "$1"/*; do
		# '*' and '.*' are the unmatched globs (bash 5.2 skips . and ..).
		case ${f##*/} in . | .. | '*' | '.*' | record | victim) ;; *) return 1 ;; esac
	done
	return 0
}

# suite <bin>: every case against one build of the command.
suite() {
	local bin=$1 w t o
	w=$(mktemp -d "$TMP_ROOT/w.XXXXXX")

	# Every input at its default path: the golden record, mode 0640.
	t=$w/tree
	o=$w/out
	mkdir -p "$o"
	full_tree "$t" hsd-a55-placeholder/ele_stats run/hsd-a55/case-switch
	run "$bin" --root "$t" --out "$o/record"
	check "detect: full tree exits 0" 0 "version=4 " "record=written" "present=10 absent=1 malformed=0 unreadable=0" \
		"kernel-log=ok" "case-switch=ok"
	if cmp -s "$o/record" "$TMP_ROOT/golden_full"; then
		pass "detect: full tree writes the golden record"
	else
		fail "detect: full tree writes the golden record" "$(diff "$TMP_ROOT/golden_full" "$o/record" 2>&1 | head -n 5)"
	fi
	if [ "$(stat -c %a "$o/record")" = 640 ]; then
		pass "detect: the record's mode is 0640"
	else
		fail "detect: the record's mode is 0640" "mode $(stat -c %a "$o/record")"
	fi
	if [[ $OUT != *"$MARK"* && $OUT != *wdog3* && $OUT != *integrity* ]]; then
		pass "detect: the stderr line carries no input text"
	else
		fail "detect: the stderr line carries no input text" "$OUT"
	fi
	if [ "$(printf '%s\n' "$OUT" | wc -l)" -eq 1 ]; then
		pass "detect: one stderr line"
	else
		fail "detect: one stderr line" "$OUT"
	fi
	expect "detect: no temp file after success" no_temp "$o"

	# The breaker state as the kernel prints it: the word, never a number.
	put "$t" hsd-a55-placeholder/ele_stats/circuit_breaker_state 'open\n'
	run "$bin" --root "$t" --out "$o/record"
	check "detect: an open breaker exits 0" 0 "record=written" "present=10 absent=1 malformed=0"
	expect "detect: an open breaker is recorded as the word" \
		grep -qx 'ele.circuit_breaker_state.value=open' "$o/record"
	put "$t" hsd-a55-placeholder/ele_stats/circuit_breaker_state '0\n'
	run "$bin" --root "$t" --out "$o/record"
	check "detect: a numeric breaker state exits 0" 0 "record=written" "present=9 absent=1 malformed=1"
	expect "detect: a numeric breaker state is malformed" \
		grep -qx 'ele.circuit_breaker_state.state=malformed' "$o/record"
	expect "detect: a numeric breaker state writes no value" \
		not_grep 'ele.circuit_breaker_state.value=' "$o/record"
	put "$t" hsd-a55-placeholder/ele_stats/circuit_breaker_state 'closed\n'

	# --set moves both placeholders to the fake files.
	t=$w/settree
	rm -f "$o/record"
	full_tree "$t" sys/ele sys/case/value
	run "$bin" --root "$t" --out "$o/record" --set ele-timeout-count=sys/ele/timeout_count \
		--set ele-recovery-count=sys/ele/recovery_count \
		--set ele-circuit-breaker-state=sys/ele/circuit_breaker_state \
		--set case-switch=sys/case/value
	check "detect: --set for the placeholders exits 0" 0 "ele-timeout-count=ok" "case-switch=ok"
	expect "detect: --set reads the fake placeholder files" cmp -s "$o/record" "$TMP_ROOT/golden_full"
	run "$bin" --root "$t" --out "$o/record"
	check "detect: without --set the moved placeholders are missing" 0 "ele-timeout-count=missing" "case-switch=missing"

	# The case switch's old placeholder path is no longer read by default.
	t=$w/oldtree
	full_tree "$t" hsd-a55-placeholder/ele_stats hsd-a55-placeholder/case_switch/value
	run "$bin" --root "$t" --out "$o/record"
	check "detect: the old case-switch placeholder is not read" 0 "ele-timeout-count=ok" "case-switch=missing"

	# Refused --set forms: usage error, nothing written.
	local bad
	for bad in bogus=x lockdown= lockdown=/abs lockdown=a/../b lockdown=.. lockdown; do
		rm -f "$o/record"
		run "$bin" --root "$t" --out "$o/record" --set "$bad"
		check "detect: --set $bad is a usage error" 1 "usage error"
		expect "detect: --set $bad writes nothing" test ! -e "$o/record"
	done
	run "$bin" --root "$t" --out "$o/record" --set lockdown=a --set lockdown=b
	check "detect: a second --set of one input is a usage error" 1 "given twice"
	expect "detect: a second --set writes nothing" test ! -e "$o/record"
	run "$bin" --root "$t" --out "$o/record" --verbose x
	check "detect: an unknown option is a usage error" 1 "usage error"
	run "$bin" --root "$t" --out "$o/"
	check "detect: an out path without a file name is a usage error" 1 "usage error"
	expect "detect: no temp file after usage errors" no_temp "$o"

	# Out directory missing: exit 2, nothing written, no directory made.
	run "$bin" --root "$t" --out "$w/nodir/record"
	check "detect: a missing out directory exits 2" 2 "record=not-written"
	expect "detect: a missing out directory is not created" test ! -e "$w/nodir"

	# A symlink at the out path is replaced, its target untouched.
	rm -f "$o/record"
	printf 'keep\n' >"$o/victim"
	ln -s victim "$o/record"
	run "$bin" --root "$w/tree" --out "$o/record"
	check "detect: a symlink at the out path exits 0" 0 "record=written"
	if [ ! -L "$o/record" ] && cmp -s "$o/record" "$TMP_ROOT/golden_full"; then
		pass "detect: a symlink at the out path is replaced by the record"
	else
		fail "detect: a symlink at the out path is replaced by the record"
	fi
	expect "detect: the symlink's target is untouched" test "$(<"$o/victim")" = keep
	rm -f "$o/victim"

	# A directory at the out path: the rename fails, exit 2, temp removed.
	rm -f "$o/record"
	mkdir "$o/record"
	run "$bin" --root "$t" --out "$o/record"
	check "detect: a directory at the out path exits 2" 2 "record=not-written"
	expect "detect: no temp file after a failed write" no_temp "$o"
	rmdir "$o/record"

	# Root that cannot be opened: exit 3, the all-absent record.
	run "$bin" --root "$w/noroot" --out "$o/record"
	check "detect: an unopenable root exits 3" 3 "present=0 absent=0 malformed=0 unreadable=11" "kernel-log=no-root" "record=written"
	# A fault is never absent: every field is unreadable.
	u=$(cat "$TMP_ROOT/golden_absent")
	printf '%s\n' "${u//.state=absent/.state=unreadable}" >"$TMP_ROOT/golden_unreadable"
	expect "detect: an unopenable root writes the all-unreadable record" cmp -s "$o/record" "$TMP_ROOT/golden_unreadable"

	# One input a fault on a full tree: exit 3, its field unreadable, never
	# absent; the other fields are still read.
	local ld long
	t=$w/tree
	ld=$t/sys/kernel/security/lockdown
	mv "$ld" "$ld.real"
	ln -s lockdown.real "$ld"
	run "$bin" --root "$t" --out "$o/record"
	check "detect: a symlink at an input exits 3" 3 "present=9 absent=1 malformed=0 unreadable=1" \
		"lockdown=symlink" "record=written"
	expect "detect: a symlink at an input is unreadable" grep -qx 'lockdown.state=unreadable' "$o/record"
	expect "detect: a symlink at an input leaves the others read" grep -qx 'watchdog.state=present' "$o/record"
	rm -f "$ld"
	mkdir "$ld"
	run "$bin" --root "$t" --out "$o/record"
	check "detect: a directory at an input exits 3" 3 "unreadable=1" "lockdown=not-regular" "record=written"
	expect "detect: a directory at an input is unreadable" grep -qx 'lockdown.state=unreadable' "$o/record"
	rmdir "$ld"
	mv "$ld.real" "$ld"
	long=$(printf '%300s' '' | tr ' ' 'x')
	run "$bin" --root "$t" --out "$o/record" --set "lockdown=$long"
	check "detect: an input that cannot be opened exits 3" 3 "unreadable=1" "lockdown=unreadable" "record=written"
	expect "detect: an input that cannot be opened is unreadable" grep -qx 'lockdown.state=unreadable' "$o/record"

	# Only a missing input is absent: exit 0.
	rm -f "$ld"
	run "$bin" --root "$t" --out "$o/record"
	check "detect: a missing input exits 0" 0 "present=9 absent=2 malformed=0 unreadable=0" \
		"lockdown=missing" "record=written"
	expect "detect: a missing input is absent" grep -qx 'lockdown.state=absent' "$o/record"
	put "$t" sys/kernel/security/lockdown 'none [integrity] confidentiality\n'
}

build() {
	run cc "${cflags[@]}" -I"$2" -o "$1" "$2/detector_main.c" "$2/reader.c" "$2/detector.c"
}

build "$TMP_ROOT/hsd-a55-detect" "$src"
check "detect: compiles cleanly" 0
suite "$TMP_ROOT/hsd-a55-detect"

# mutant <name> <needle> <replacement> <what>: a scratch copy of
# detector_main.c with needle replaced must compile and must fail the suite.
mutant() {
	local needle=$2 repl=$3 what=$4 dir=$TMP_ROOT/$1 text n
	mkdir -p "$dir"
	cp "$src"/reader.[ch] "$src"/detector.[ch] "$src/detector_main.c" "$dir/"
	text=$(<"$dir/detector_main.c")
	if [[ $text != *"$needle"* ]]; then
		fail "mutant $what: needle in detector_main.c" "needle not found: $needle"
		return 0
	fi
	# The replacement is quoted: bash 5.2 expands an unquoted '&' to the match.
	printf '%s\n' "${text/"$needle"/"$repl"}" >"$dir/detector_main.c"
	build "$dir/bin" "$dir"
	if [ "$RC" -ne 0 ]; then
		fail "mutant $what compiles" "$OUT"
		return 0
	fi
	n=$(FAILS=0; suite "$dir/bin" >/dev/null; echo "$FAILS")
	if [ "$n" -gt 0 ]; then
		pass "mutant $what fails the test"
	else
		fail "mutant $what fails the test" "every case passed"
	fi
}

mutant in_place \
	'fd = openat(dfd, tmp_name, HSD_TMP_FLAGS, HSD_OUT_MODE);' \
	'fd = openat(dfd, out_name, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, HSD_OUT_MODE); memcpy(tmp_name, out_name, sizeof out_name);' \
	"writing in place through the out path"
mutant temp_left \
	'unlinkat(dfd, tmp_name, 0);' \
	';' \
	"leaving the temp file on failure"
mutant no_mark \
	'hsd_reader_mark_faults(&bufs, &record);' \
	';' \
	"recording a fault as absent"

finish
