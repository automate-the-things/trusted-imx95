#!/usr/bin/env bash
# test/hsd_a55_collect_test.sh: host tests of the Cortex-A55 tamper detector's
# snapshot collector (hsm-self-defence/a55/detector-collect.sh, issue #297,
# part of #283 and #26). Stubs `dmesg`, `dmsetup` and `gpioget` in a temp bin dir; the
# collector runs through `sh` with a PATH of the stubs and a few linked tools
# only, so a missing command is really missing. Covers both snapshots written
# (content, mode 0600), overlong output kept to exactly bound + 1 bytes, a
# failing command, or a missing dmesg, removing the old snapshot (exit 1, the
# other still written), no dmsetup on PATH read as not available (exit 0, one
# stderr line, no dmsetup-status file, the others still written), a snapshot write failing part way (exit 1, nothing moved
# into place, plus a mutant that ignores the write's status and must fail),
# OUTDIR a symlink or missing (exit 2, nothing written), the case-open level
# written as `0` or `1`, and no gpioget, no line named case-open or any other
# answer read as not available (exit 0, one stderr line, no case-switch file,
# the other snapshots still written), and
# the collector feeding hsd-a55-detect end to end. Runs shellcheck on the
# collector when shellcheck is on PATH. No cc fails the test.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
. "$here/lib.sh"

src=$ROOT/hsm-self-defence/a55
collect=$src/detector-collect.sh

if ! command -v cc >/dev/null 2>&1; then
	echo "FAIL hsd_a55_collect: no C compiler (cc) on PATH; the end-to-end case cannot run"
	exit 1
fi

if command -v shellcheck >/dev/null 2>&1; then
	run shellcheck -s sh "$collect"
	check "collect: shellcheck is clean" 0
else
	echo "     shellcheck not on PATH: the collector was not linted"
fi

# tools: the commands the collector needs besides the stubs.
tools=$TMP_ROOT/tools
mkdir -p "$tools"
for t in sh mktemp head cat rm mv; do
	p=$(command -v "$t")
	ln -s "$p" "$tools/$t"
done
# Stubs print the file named by STUB_<CMD> and exit STUB_<CMD>_RC.
stubs=$TMP_ROOT/stubs
mkdir -p "$stubs"
# shellcheck disable=SC2016 # the stubs expand their variables when they run
printf '#!/bin/sh\ncat "$STUB_DMESG"\nexit "${STUB_DMESG_RC:-0}"\n' >"$stubs/dmesg"
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$*" = status ] || exit 9\ncat "$STUB_DMSETUP"\nexit "${STUB_DMSETUP_RC:-0}"\n' >"$stubs/dmsetup"
# gpioget: only the read the collector may make (libgpiod 2: by name, numeric,
# strict, input direction) is answered; any other argument list exits 9.
# Prints STUB_GPIO_ERR to stderr when set, then STUB_GPIO (escapes expanded;
# default the level 1), and exits STUB_GPIO_RC.
cat >"$stubs/gpioget" <<'EOF'
#!/bin/sh
[ "$*" = "--numeric --strict --by-name case-open" ] || exit 9
if [ -n "${STUB_GPIO_ERR-}" ]; then printf '%s\n' "$STUB_GPIO_ERR" >&2; fi
printf '%b' "${STUB_GPIO-1\n}"
exit "${STUB_GPIO_RC:-0}"
EOF
chmod 755 "$stubs/dmesg" "$stubs/dmsetup" "$stubs/gpioget"
nodmsetup=$TMP_ROOT/nodmsetup
mkdir -p "$nodmsetup"
cp "$stubs/dmesg" "$stubs/gpioget" "$nodmsetup/"
nogpio=$TMP_ROOT/nogpio
mkdir -p "$nogpio"
cp "$stubs/dmesg" "$stubs/dmsetup" "$nogpio/"
# badhead: the stubs plus a head that writes part of its output, then fails,
# as a write to a full OUTDIR does.
badhead=$TMP_ROOT/badhead
mkdir -p "$badhead"
cp "$stubs/dmesg" "$stubs/dmsetup" "$stubs/gpioget" "$badhead/"
printf '#!/bin/sh\nprintf partial\nexit 1\n' >"$badhead/head"
chmod 755 "$badhead/head"

pfx='[    0.512345] imx-sm-misc scmi_dev.5: '
printf '[    0.100000] Booting Linux on physical CPU 0x0\n%sSYS Boot reason: wdog3, origin: 2, errid: -1\n' "$pfx" >"$TMP_ROOT/log"
printf 'rootfs: 0 2097152 verity V\n' >"$TMP_ROOT/dm"
printf '%*s' 300000 '' >"$TMP_ROOT/biglog"
printf '%*s' 70000 '' >"$TMP_ROOT/bigdm"

# collect_run <bin dir> <outdir> [VAR=value...]: runs the collector via sh.
collect_run() {
	local bin=$1 dir=$2
	shift 2
	run env -i PATH="$bin:$tools" STUB_DMESG="$TMP_ROOT/log" STUB_DMSETUP="$TMP_ROOT/dm" "$@" \
		sh "$collect" "$dir"
}
size() { wc -c <"$1" | tr -d ' '; }

# Both commands succeed.
o=$TMP_ROOT/o1
mkdir -p "$o"
collect_run "$stubs" "$o"
check "collect: both commands ok exits 0" 0
expect "collect: kernel-log holds dmesg's output" cmp -s "$o/kernel-log" "$TMP_ROOT/log"
expect "collect: dmsetup-status holds dmsetup status's output" cmp -s "$o/dmsetup-status" "$TMP_ROOT/dm"
if [ "$(stat -c %a "$o/kernel-log")" = 600 ] && [ "$(stat -c %a "$o/dmsetup-status")" = 600 ]; then
	pass "collect: snapshots are mode 0600"
else
	fail "collect: snapshots are mode 0600" "$(stat -c '%n %a' "$o"/*)"
fi
expect "collect: no temp file left" test "$(find "$o" -mindepth 1 -name '.*' | wc -l)" -eq 0

# Overlong output keeps exactly bound + 1 bytes.
collect_run "$stubs" "$o" STUB_DMESG="$TMP_ROOT/biglog" STUB_DMSETUP="$TMP_ROOT/bigdm"
check "collect: overlong output exits 0" 0
expect "collect: overlong kernel log keeps 262145 bytes" test "$(size "$o/kernel-log")" = 262145
expect "collect: overlong dmsetup status keeps 65537 bytes" test "$(size "$o/dmsetup-status")" = 65537

# A failing command removes its old snapshot; the other is still written.
collect_run "$stubs" "$o"
collect_run "$stubs" "$o" STUB_DMESG_RC=1
check "collect: a failing dmesg exits 1" 1 "kernel-log not collected"
expect "collect: a failing dmesg removes the old kernel-log" test ! -e "$o/kernel-log"
expect "collect: dmsetup-status is still written" cmp -s "$o/dmsetup-status" "$TMP_ROOT/dm"
collect_run "$stubs" "$o"
# A dmsetup that is there but fails is a fault, unlike a missing one.
for dmrc in 1 3; do
	collect_run "$stubs" "$o"
	collect_run "$stubs" "$o" STUB_DMSETUP_RC="$dmrc"
	check "collect: a dmsetup exiting $dmrc exits 1" 1 "dmsetup-status not collected (dmsetup exit $dmrc)"
	expect "collect: a dmsetup exiting $dmrc removes the old dmsetup-status" test ! -e "$o/dmsetup-status"
	expect "collect: kernel-log is still written (dmsetup exit $dmrc)" cmp -s "$o/kernel-log" "$TMP_ROOT/log"
done
collect_run "$stubs" "$o"
collect_run "$nodmsetup" "$o"
# No dmsetup on PATH is "not available" (no dm-verity tooling on this image),
# not a collector fault: exit 0 and one stderr line.
check "collect: a missing dmsetup exits 0" 0
expect "collect: a missing dmsetup prints one not-available line" \
	test "$OUT" = "dmsetup-status: not available (no dmsetup)"
expect "collect: a missing dmsetup still writes case-switch" test -s "$o/case-switch"
expect "collect: a missing dmsetup removes the old dmsetup-status" test ! -e "$o/dmsetup-status"
expect "collect: kernel-log is written without dmsetup" cmp -s "$o/kernel-log" "$TMP_ROOT/log"
expect "collect: no temp file left after failures" test "$(find "$o" -mindepth 1 -name '.*' | wc -l)" -eq 0

# A symlink at a snapshot name is replaced, its target untouched.
printf 'keep\n' >"$TMP_ROOT/victim"
ln -s "$TMP_ROOT/victim" "$o/dmsetup-status"
collect_run "$stubs" "$o"
check "collect: a symlink at a snapshot name exits 0" 0
if [ ! -L "$o/dmsetup-status" ] && cmp -s "$o/dmsetup-status" "$TMP_ROOT/dm" &&
	[ "$(<"$TMP_ROOT/victim")" = keep ]; then
	pass "collect: a symlink at a snapshot name is replaced, not followed"
else
	fail "collect: a symlink at a snapshot name is replaced, not followed"
fi

# OUTDIR a symlink or missing: exit 2, nothing written.
mkdir -p "$TMP_ROOT/real"
ln -s "$TMP_ROOT/real" "$TMP_ROOT/link"
collect_run "$stubs" "$TMP_ROOT/link"
check "collect: a symlinked OUTDIR exits 2" 2 "nothing written"
expect "collect: a symlinked OUTDIR gets nothing" test "$(find "$TMP_ROOT/real" -mindepth 1 | wc -l)" -eq 0
collect_run "$stubs" "$TMP_ROOT/missing"
check "collect: a missing OUTDIR exits 2" 2 "nothing written"
expect "collect: a missing OUTDIR is not created" test ! -e "$TMP_ROOT/missing"

# The case-open level: gpioget's 0 or 1 is written as read, mode 0600.
o=$TMP_ROOT/o2
mkdir -p "$o"
for lv in 0 1; do
	printf '%s\n' "$lv" >"$TMP_ROOT/level"
	collect_run "$stubs" "$o" STUB_GPIO="$lv\n"
	check "collect: gpioget level $lv exits 0" 0
	expect "collect: case-switch holds the level $lv" cmp -s "$o/case-switch" "$TMP_ROOT/level"
	expect "collect: case-switch is mode 0600" test "$(stat -c %a "$o/case-switch")" = 600
done
# na_case <label> <reason>: the collector just ran on a board where the case switch
# cannot be read. Not available is not a collector fault: exit 0, the one
# stderr line, no case-switch file (the old one removed), and both other
# snapshots still written.
na_case() {
	local label=$1 why=$2
	check "collect: $label exits 0" 0
	expect "collect: $label prints one not-available line" \
		test "$OUT" = "case-switch: not available ($why)"
	expect "collect: $label leaves no case-switch" test ! -e "$o/case-switch"
	expect "collect: $label still writes kernel-log" cmp -s "$o/kernel-log" "$TMP_ROOT/log"
	expect "collect: $label still writes dmsetup-status" cmp -s "$o/dmsetup-status" "$TMP_ROOT/dm"
}
# No gpioget on PATH (an image without libgpiod).
collect_run "$stubs" "$o"
rm -f "$o/kernel-log" "$o/dmsetup-status"
collect_run "$nogpio" "$o"
na_case "no gpioget on PATH" "gpioget not found"
# No line named case-open (no overlay): libgpiod 2 says so on stderr, exit 1.
collect_run "$stubs" "$o"
rm -f "$o/kernel-log" "$o/dmsetup-status"
collect_run "$stubs" "$o" STUB_GPIO='' STUB_GPIO_RC=1 STUB_GPIO_ERR="cannot find line 'case-open'"
na_case "gpioget on an unknown line name" "gpioget exit 1"
# Any answer other than exactly 0 or 1.
for bad in '' '\n' '1' '2\n' '01\n' '1\n\n' '0 1\n' '"case-open"=active\n' 'inactive\n'; do
	collect_run "$stubs" "$o"
	rm -f "$o/kernel-log" "$o/dmsetup-status"
	collect_run "$stubs" "$o" STUB_GPIO="$bad"
	na_case "gpioget output '$bad'" "gpioget gave no level 0 or 1"
done
expect "collect: no temp file left after level failures" test "$(find "$o" -mindepth 1 -name '.*' | wc -l)" -eq 0

# write_fail <collector>: a snapshot write that fails part way removes the old
# snapshots, moves no partial file into place, leaves no temp file, exits 1.
write_fail() {
	local collect=$1 d
	d=$(mktemp -d "$TMP_ROOT/wf.XXXXXX")
	collect_run "$stubs" "$d"
	collect_run "$badhead" "$d" STUB_GPIO_RC=1
	check "collect: a failed snapshot write exits 1" 1 \
		"kernel-log not collected (write failed)" "dmsetup-status not collected (write failed)"
	expect "collect: a failed write moves no kernel-log into place" test ! -e "$d/kernel-log"
	expect "collect: a failed write moves no dmsetup-status into place" test ! -e "$d/dmsetup-status"
	expect "collect: no temp file left after a failed write" test "$(find "$d" -mindepth 1 | wc -l)" -eq 0
}
write_fail "$collect"

# Mutant: a collector that ignores the write's status must fail write_fail.
# shellcheck disable=SC2016 # the needle is collector text, not expanded here
needle='[ "$wst" != 0 ]'
text=$(<"$collect")
if [[ $text != *"$needle"* ]]; then
	fail "mutant write_ignored: needle in detector-collect.sh" "needle not found: $needle"
else
	printf '%s\n' "${text/"$needle"/false}" >"$TMP_ROOT/mutant-collect.sh"
	n=$(FAILS=0; write_fail "$TMP_ROOT/mutant-collect.sh" >/dev/null; echo "$FAILS")
	if [ "$n" -gt 0 ]; then
		pass "mutant write_ignored (the write's status unchecked) fails the test"
	else
		fail "mutant write_ignored (the write's status unchecked) fails the test" "every case passed"
	fi
fi

# End to end: collector -> hsd-a55-detect --root <tree>.
run cc -std=c99 -Wall -Wextra -Werror -O1 -I"$src" -o "$TMP_ROOT/hsd-a55-detect" \
	"$src/detector_main.c" "$src/reader.c" "$src/detector.c"
check "collect: hsd-a55-detect compiles" 0
tree=$TMP_ROOT/tree
mkdir -p "$tree/run/hsd-a55"
collect_run "$stubs" "$tree/run/hsd-a55"
check "collect: collector into the tree exits 0" 0
run "$TMP_ROOT/hsd-a55-detect" --root "$tree" --out "$tree/run/hsd-a55/record"
check "collect: hsd-a55-detect reads the snapshots" 0 "kernel-log=ok" "dmsetup-status=ok" "case-switch=ok" "record=written"
rec=$(<"$tree/run/hsd-a55/record")
if [[ $rec == *"sm.sys_boot.reason=wdog3"* && $rec == *"verity.targets=1"* && $rec == *"verity.state=present"* &&
	$rec == *"case_switch.level=1"$'\n'"case_switch.state=present"* ]]; then
	pass "collect: the record carries the snapshots' observations"
else
	fail "collect: the record carries the snapshots' observations" "$rec"
fi
collect_run "$stubs" "$tree/run/hsd-a55" STUB_DMESG="$TMP_ROOT/biglog"
run "$TMP_ROOT/hsd-a55-detect" --root "$tree" --out "$tree/run/hsd-a55/record"
rec=$(<"$tree/run/hsd-a55/record")
if [[ $rec == *"sm.sys_boot.state=malformed"* ]]; then
	pass "collect: an overlong kernel log reaches the detector as malformed"
else
	fail "collect: an overlong kernel log reaches the detector as malformed" "$rec"
fi

finish
