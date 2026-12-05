#!/usr/bin/env bash
# Tests for scripts/ele-event-decode.py: known, unknown and empty event logs
# from fixture `ahab_status` captures. Offline; no board.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEC="$ROOT/scripts/ele-event-decode.py"
LOCK="$ROOT/boot-container/inputs.lock"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAILS=0
RC=0
OUT="$TMP/out"

run() {
	RC=0
	python3 "$DEC" --lock "$LOCK" "$@" >"$OUT" 2>&1 || RC=$?
}

fail() {
	echo "FAIL: $*"
	sed 's/^/  | /' "$OUT"
	FAILS=$((FAILS + 1))
}

expect_rc() {
	if [ "$RC" -ne "$1" ]; then fail "$2: exit $RC, want $1"; fi
}

expect_line() {
	if ! grep -F -q -- "$1" "$OUT"; then fail "$2: missing '$1'"; fi
}

expect_no_line() {
	if grep -F -q -- "$1" "$OUT"; then fail "$2: unexpected '$1'"; fi
}

# The code tables (scripts/ele-event-codes.txt) must name the commit
# boot-container/inputs.lock pins; make ele-event-codes-check diffs them with
# ele_ahab.c at that commit.
pinned=$(grep '^uboot_commit=' "$LOCK" | cut -d= -f2)
if ! grep -F -x -q "source commit $pinned" "$ROOT/scripts/ele-event-codes.txt"; then
	echo "FAIL: tables do not name the pinned U-Boot commit $pinned"
	FAILS=$((FAILS + 1))
fi

# 1. Known events: a container signature failure and an image hash failure,
#    in U-Boot's own print format, with console noise, CR and ANSI codes.
printf '%s\r\n' \
	'U-Boot 2026.04 (Dec 04 2026)' \
	'=> ahab_status' \
	$'\e[0mLifecycle: 0x00000010, OEM Open' \
	'' \
	'' \
	$'\t0x0187f029' \
	$'\tIPC = MU RTD (0x1)' \
	$'\tCMD = ELE_OEM_CNTN_AUTH_REQ (0x87)' \
	$'\tIND = ELE_BAD_SIGNATURE_FAILURE_IND (0xF0)' \
	$'\tSTA = ELE_FAILURE_IND (0x29)' \
	'' \
	$'\t0x0288f129' \
	$'\tIPC = MU APD (0x2)' \
	$'\tCMD = ELE_VERIFY_IMAGE_REQ (0x88)' \
	$'\tIND = ELE_BAD_HASH_FAILURE_IND (0xF1)' \
	$'\tSTA = ELE_FAILURE_IND (0x29)' \
	'=> ' >"$TMP/known.log"

run --log "$TMP/known.log"
expect_rc 0 known
expect_line 'LIFECYCLE run 1: raw=0x00000010 value=0x010 OEM Open' known
expect_line 'EVENT run 1 #1: 0x0187F029 mu=0x01 MU RTD | cmd=0x87 ELE_OEM_CNTN_AUTH_REQ (container header) | ind=0xF0 ELE_BAD_SIGNATURE_FAILURE_IND [signature-key] | status=0x29 ELE_FAILURE_IND' known
expect_line 'EVENT run 1 #2: 0x0288F129 mu=0x02 MU APD | cmd=0x88 ELE_VERIFY_IMAGE_REQ (image) | ind=0xF1 ELE_BAD_HASH_FAILURE_IND [content]' known
expect_line 'SUMMARY ele-event-decode: OK; runs=1; lifecycle=OEM Open; events=2; unknown=0' known
expect_no_line 'WARN tables' known

run --log "$TMP/known.log" --expect-none
expect_rc 1 known-expect-none
expect_line 'SUMMARY ele-event-decode: FAIL' known-expect-none
expect_line '2 event(s) where none were expected' known-expect-none

run --log "$TMP/known.log" --strict
expect_rc 1 known-strict
expect_line '2 event(s) under --strict' known-strict

# Groups and stages: rollback, policy, other, firmware and release stages.
printf '%s\n' 'Lifecycle: 0x00000040, OEM closed' \
	$'\t0x0102ce29' $'\t0x0189f229' $'\t0x0187b029' >"$TMP/groups.log"
run --log "$TMP/groups.log"
expect_rc 0 groups
expect_line 'cmd=0x02 ELE_FW_AUTH_REQ (enclave firmware) | ind=0xCE ELE_OLD_VERSION_FAILURE_IND [rollback]' groups
expect_line 'cmd=0x89 ELE_RELEASE_CONTAINER_REQ (release) | ind=0xF2 ELE_INVALID_LIFECYCLE_IND [policy]' groups
expect_line 'ind=0xB0 ELE_TIME_OUT_FAILURE_IND [other]' groups
expect_line 'lifecycle=OEM closed' groups

# 2. Unknown codes in every field and an unknown life cycle print raw.
printf '%s\n' '=> ahab_status' 'Lifecycle: 0x00000003, Unknown' '' \
	$'\t0x7f3c1255' $'\tIPC = INVALID' '=>' >"$TMP/unknown.log"
run --log "$TMP/unknown.log"
expect_rc 0 unknown
expect_line 'value=0x003 UNKNOWN(0x003)' unknown
expect_line 'EVENT run 1 #1: 0x7F3C1255 mu=0x7F UNKNOWN(0x7F) | cmd=0x3C UNKNOWN(0x3C) | ind=0x12 UNKNOWN(0x12) [unknown] | status=0x55 UNKNOWN(0x55)' unknown
expect_line 'unknown=5' unknown

run --log "$TMP/unknown.log" --strict
expect_rc 1 unknown-strict
expect_line 'unknown codes: run 1 lifecycle=0x003, run 1 #1 mu=0x7F' unknown-strict

# U-Boot masks with 0x3ff before it prints, so no capture shows 0x400
# (BRICKED); the --lifecycle form below decodes 0x400.
# A printed 0 gets the masking note.
printf '%s\n' 'Lifecycle: 0x00000000, Unknown' $'\tNo Events Found!' >"$TMP/zero.log"
run --log "$TMP/zero.log"
expect_line 'a printed 0 can hide 0x400 (BRICKED)' zero

# 3. Empty event log: said explicitly, and passes --expect-none.
printf '%s\n' '=> ahab_status' 'Lifecycle: 0x00000010, OEM Open' '' '' \
	$'\tNo Events Found!' '=> ' >"$TMP/empty.log"
run --log "$TMP/empty.log" --expect-none --strict
expect_rc 0 empty
expect_line "EVENTS run 1: none (U-Boot printed 'No Events Found!')" empty
expect_line 'SUMMARY ele-event-decode: OK; runs=1; lifecycle=OEM Open; events=none; unknown=0' empty

# Two runs: the verdict comes from the last.
cat "$TMP/known.log" "$TMP/empty.log" >"$TMP/two.log"
run --log "$TMP/two.log" --expect-none
expect_rc 0 two-runs
expect_line 'runs=2' two-runs
cat "$TMP/empty.log" "$TMP/known.log" >"$TMP/two-b.log"
run --log "$TMP/two-b.log" --expect-none
expect_rc 1 two-runs-last-has-events

# Get-events error.
printf '%s\n' 'Lifecycle: 0x00000010, OEM Open' 'Get ELE EVENTS error -110' >"$TMP/error.log"
run --log "$TMP/error.log"
expect_rc 1 error
expect_line 'U-Boot reported get-events error -110' error
expect_line 'events=error' error

# Input errors: empty file, no ahab_status output, truncated capture, missing file.
: >"$TMP/blank.log"
run --log "$TMP/blank.log"
expect_rc 2 blank-file
expect_line 'is empty' blank-file

printf '%s\n' 'U-Boot 2026.04' '=> boot' >"$TMP/none.log"
run --log "$TMP/none.log"
expect_rc 2 no-ahab-status
expect_line 'no Lifecycle line' no-ahab-status

printf '%s\n' 'Lifecycle: 0x00000010, OEM Open' >"$TMP/cut.log"
run --log "$TMP/cut.log"
expect_rc 2 truncated
expect_line 'INCOMPLETE run 1' truncated

run --log "$TMP/missing.log"
expect_rc 2 missing-file

# A lock pinning another U-Boot commit warns.
printf '%s\n' 'uboot_commit=0000000000000000000000000000000000000000' >"$TMP/other.lock"
RC=0
python3 "$DEC" --lock "$TMP/other.lock" --log "$TMP/empty.log" >"$OUT" 2>&1 || RC=$?
expect_rc 0 other-lock
expect_line 'WARN tables: taken from U-Boot bb41975aeb4c, the lock pins 000000000000' other-lock

# Under --strict the same drift is a failure naming both commits.
RC=0
python3 "$DEC" --strict --lock "$TMP/other.lock" --log "$TMP/empty.log" >"$OUT" 2>&1 || RC=$?
expect_rc 1 other-lock-strict
expect_line 'tables taken from U-Boot bb41975aeb4c, the lock pins 000000000000' other-lock-strict

# 4. Words and a life cycle given directly, as arguments or on standard input,
#    decode each word exactly as the console-log form does.
run --log "$TMP/known.log"
grep -e '^EVENT ' -e '^LIFECYCLE ' "$OUT" >"$TMP/from-log"
run --lifecycle 0x00000010 0x0187f029 0x0288f129
expect_rc 0 args
grep -e '^EVENT ' -e '^LIFECYCLE ' "$OUT" >"$TMP/from-args"
if ! cmp -s "$TMP/from-log" "$TMP/from-args"; then fail "args: decode differs from --log"; fi
RC=0
printf '0x0187f029\n0x0288f129\n' |
	python3 "$DEC" --lock "$LOCK" --lifecycle 0x10 - >"$OUT" 2>&1 || RC=$?
expect_rc 0 stdin-words
grep -e '^EVENT ' -e '^LIFECYCLE ' "$OUT" >"$TMP/from-stdin"
if ! cmp -s "$TMP/from-log" "$TMP/from-stdin"; then fail "stdin-words: decode differs from --log"; fi
RC=0
printf '0x10 0x0187f029 0x0288f129\n' |
	python3 "$DEC" --lock "$LOCK" --lifecycle - >"$OUT" 2>&1 || RC=$?
expect_rc 0 stdin-all
grep -e '^EVENT ' -e '^LIFECYCLE ' "$OUT" >"$TMP/from-stdin-all"
if ! cmp -s "$TMP/from-log" "$TMP/from-stdin-all"; then fail "stdin-all: decode differs from --log"; fi

# One word of each indication group; each fails --strict as an event.
for case in \
	'0x0187f029 signature-key' \
	'0x0288f129 content' \
	'0x0102ce29 rollback' \
	'0x0189f229 policy' \
	'0x0187b029 other'; do
	# shellcheck disable=SC2086 # split the case into its two fields
	set -- $case
	run --lifecycle 0x10 "$1"
	expect_rc 0 "group-$2"
	expect_line "[$2]" "group-$2"
	expect_line 'events=1; unknown=0' "group-$2"
	run --lifecycle 0x10 "$1" --strict
	expect_rc 1 "group-$2-strict"
	expect_line '1 event(s) under --strict' "group-$2-strict"
done

# An unknown indication and an unknown command print raw, and fail --strict.
run --lifecycle 0x10 0x01871229
expect_rc 0 unknown-ind
expect_line 'ind=0x12 UNKNOWN(0x12) [unknown]' unknown-ind
expect_line 'unknown=1' unknown-ind
run --lifecycle 0x10 0x013cf029 --strict
expect_rc 1 unknown-cmd-strict
expect_line 'cmd=0x3C UNKNOWN(0x3C) | ind=0xF0' unknown-cmd-strict
expect_line 'unknown codes: run 1 #1 cmd=0x3C' unknown-cmd-strict
run --lifecycle 0x10 0x01871229 --strict
expect_rc 1 unknown-ind-strict
expect_line 'unknown codes: run 1 #1 ind=0x12' unknown-ind-strict

# The empty log, given directly: said explicitly, and passes --strict.
run --lifecycle 0x10
expect_rc 0 args-empty
expect_line 'EVENTS run 1: none (no event words given)' args-empty
expect_line 'events=none; unknown=0' args-empty
run --lifecycle 0x10 --strict
expect_rc 0 args-empty-strict

# Each life-cycle value, plain and under --strict (no events: passes).
for case in \
	'0x001 BLANK' '0x002 FAB_Default' '0x004 FAB' '0x008 NXP_Provisioned' \
	'0x010 OEM_Open' '0x020 OEM_secure_world_closed' '0x040 OEM_closed' \
	'0x080 OEM_Locked' '0x100 Field_Return_OEM' '0x200 Field_Return_NXP' \
	'0x400 BRICKED'; do
	# shellcheck disable=SC2086 # split the case into its two fields
	set -- $case
	name=$(printf '%s' "$2" | tr _ ' ')
	run --lifecycle "$1"
	expect_rc 0 "lifecycle-$1"
	expect_line "value=$1 $name" "lifecycle-$1"
	run --lifecycle "$1" --strict
	expect_rc 0 "lifecycle-$1-strict"
done

# 0x400 lies outside U-Boot's narrow 0x3ff mask: the wide mask keeps it; a
# bit outside the wide mask is dropped.
run --lifecycle 0x400
expect_line 'raw=0x00000400 value=0x400 BRICKED' outside-narrow-mask
run --lifecycle 0x810
expect_line 'raw=0x00000810 value=0x010 OEM Open' outside-wide-mask
# An unknown life cycle fails --strict.
run --lifecycle 0x003 --strict
expect_rc 1 lifecycle-unknown-strict
expect_line 'unknown codes: run 1 lifecycle=0x003' lifecycle-unknown-strict

# Input errors in the direct form.
run --lifecycle 0x10 0xzz
expect_rc 2 bad-word
expect_line "'0xzz' is not a hex number" bad-word
run --lifecycle 0x10 0x100000000
expect_rc 2 wide-word
run
expect_rc 2 no-input
run --log "$TMP/known.log" --lifecycle 0x10
expect_rc 2 both-inputs
run --log "$TMP/known.log" 0x0187f029
expect_rc 2 log-with-words
RC=0
python3 "$DEC" --lock "$LOCK" --lifecycle - </dev/null >"$OUT" 2>&1 || RC=$?
expect_rc 2 stdin-empty

if [ "$FAILS" -ne 0 ]; then
	echo "ele_event_decode_test: $FAILS failure(s)"
	exit 1
fi
echo "ele_event_decode_test: PASS"
