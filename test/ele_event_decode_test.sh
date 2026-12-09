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

# --check-source: diff a code-table file with a made-up ele_ahab.c in U-Boot's
# layout. A match passes; one changed entry, a wrong commit or a wrong archive
# digest fails.
SRC="$TMP/uboot/arch/arm/mach-imx"
mkdir -p "$SRC"
printf '%s\n' \
	'static char *ele_ipc_str[] = {' \
	'	"IPC = MU RTD (0x1)\n",' \
	'	"IPC = MU APD (0x2)\n",' \
	'	"IPC = INVALID\n",' \
	'	NULL' \
	'};' \
	'' \
	'static char *ele_status_str[] = {' \
	'	"STA = ELE_SUCCESS_IND (0xD6)\n",' \
	'	"STA = ELE_FAILURE_IND (0x29)\n",' \
	'	"STA = INVALID\n",' \
	'	NULL' \
	'};' \
	'' \
	'static char *ele_cmd_str[] = {' \
	'	"CMD = ELE_FW_AUTH_REQ (0x02)\n",' \
	'	"CMD = ELE_OEM_CNTN_AUTH_REQ (0x87)\n",' \
	'	"CMD = INVALID\n",' \
	'	NULL' \
	'};' \
	'' \
	'static char *ele_ind_str[] = {' \
	'	"IND = ELE_BAD_SIGNATURE_FAILURE_IND (0xF0)\n",' \
	'	"IND = ELE_BAD_HASH_FAILURE_IND (0xF1)\n",' \
	'	"IND = INVALID\n",' \
	'	NULL' \
	'};' \
	'' \
	'#if IS_ENABLED(CONFIG_IMX95)' \
	'static void display_life_cycle(u32 lc)' \
	'{' \
	'	printf("Lifecycle: 0x%08X, ", lc);' \
	'	switch (lc) {' \
	'	case 0x1:' \
	'		printf("BLANK\n\n");' \
	'		break;' \
	'	case 0x400:' \
	'		printf("BRICKED\n\n");' \
	'		break;' \
	'	default:' \
	'		printf("Unknown\n\n");' \
	'	}' \
	'}' \
	'#else' \
	'static void display_life_cycle(u32 lc)' \
	'{' \
	'}' \
	'#endif' >"$SRC/ele_ahab.c"
commit=0123456789abcdef0123456789abcdef01234567
printf '%s\n' '# made-up tables' \
	'source repo https://example.invalid/uboot' 'source branch test' \
	"source commit $commit" 'source file arch/arm/mach-imx/ele_ahab.c' \
	'ipc 0x01 MU RTD' 'ipc 0x02 MU APD' \
	'status 0xD6 ELE_SUCCESS_IND' 'status 0x29 ELE_FAILURE_IND' \
	'cmd 0x02 ELE_FW_AUTH_REQ' 'cmd 0x87 ELE_OEM_CNTN_AUTH_REQ' \
	'ind 0xF0 ELE_BAD_SIGNATURE_FAILURE_IND' 'ind 0xF1 ELE_BAD_HASH_FAILURE_IND' \
	'lifecycle 0x001 BLANK' 'lifecycle 0x400 BRICKED' >"$TMP/codes.txt"
tar -C "$TMP" -czf "$TMP/uboot.tar.gz" uboot
digest=$(sha256sum "$TMP/uboot.tar.gz" | cut -d' ' -f1)
printf '%s\n' "uboot_commit=$commit" "uboot_archive_sha256=$digest" >"$TMP/src.lock"
printf '%s\n' "uboot_commit=$commit" \
	"uboot_archive_sha256=$(printf '%064d' 0)" >"$TMP/bad-digest.lock"
printf '%s\n' "uboot_commit=$(printf '%040d' 0)" \
	"uboot_archive_sha256=$digest" >"$TMP/other-commit.lock"

# The decoder reads only the table beside it, so a fixture table is tested
# through a copy of the script with the fixture saved as ele-event-codes.txt.
copy_dec() {
	COPY=$(mktemp -d "$TMP/dec.XXXXXX")
	cp "$DEC" "$COPY/ele-event-decode.py"
	cp "$1" "$COPY/ele-event-codes.txt"
}
check() {
	RC=0
	copy_dec "$2"
	python3 "$COPY/ele-event-decode.py" --lock "$1" --check-source "$3" >"$OUT" 2>&1 || RC=$?
}
run_codes() {
	RC=0
	copy_dec "$1"
	shift
	python3 "$COPY/ele-event-decode.py" --lock "$LOCK" "$@" >"$OUT" 2>&1 || RC=$?
}

check "$TMP/src.lock" "$TMP/codes.txt" "$SRC/ele_ahab.c"
expect_rc 0 check-file
expect_line 'SUMMARY ele-event-codes: OK; 10 codes equal arch/arm/mach-imx/ele_ahab.c at 0123456789ab' check-file
check "$TMP/src.lock" "$TMP/codes.txt" "$TMP/uboot"
expect_rc 0 check-tree
check "$TMP/src.lock" "$TMP/codes.txt" "$TMP/uboot.tar.gz"
expect_rc 0 check-archive

# One changed entry fails and the diff names it.
python3 -c 'import sys
text = open(sys.argv[1], encoding="utf-8").read()
open(sys.argv[2], "w", encoding="utf-8").write(
    text.replace("ind 0xF1 ELE_BAD_HASH_FAILURE_IND", "ind 0xF1 ELE_BAD_HASH_IND"))' \
	"$TMP/codes.txt" "$TMP/changed.txt"
check "$TMP/src.lock" "$TMP/changed.txt" "$SRC/ele_ahab.c"
expect_rc 1 check-changed
expect_line 'DIFF -ind 0xF1 ELE_BAD_HASH_FAILURE_IND' check-changed
expect_line 'DIFF +ind 0xF1 ELE_BAD_HASH_IND' check-changed
expect_line 'SUMMARY ele-event-codes: FAIL' check-changed
check "$TMP/src.lock" "$TMP/changed.txt" "$TMP/uboot.tar.gz"
expect_rc 1 check-changed-archive

# A code the source lacks, and a life cycle the source lacks, fail too.
printf '%s\n' 'ind 0xF2 ELE_INVALID_LIFECYCLE_IND' 'lifecycle 0x002 FAB Default' \
	| cat "$TMP/codes.txt" - >"$TMP/extra.txt"
check "$TMP/src.lock" "$TMP/extra.txt" "$SRC/ele_ahab.c"
expect_rc 1 check-extra
expect_line 'DIFF +lifecycle 0x2 FAB Default' check-extra

# The data file must name the commit the lock pins.
check "$TMP/other-commit.lock" "$TMP/codes.txt" "$SRC/ele_ahab.c"
expect_rc 1 check-other-commit
expect_line 'is not the lock' check-other-commit

# An archive whose SHA-256 is not the pinned one is not read.
check "$TMP/bad-digest.lock" "$TMP/codes.txt" "$TMP/uboot.tar.gz"
expect_rc 2 check-bad-digest
expect_line 'is not the pinned' check-bad-digest
# Against the real lock the fixture table names another commit: that fails
# first (1), and the fixture archive is never read.
check "$LOCK" "$TMP/codes.txt" "$TMP/uboot.tar.gz"
expect_rc 1 check-lock-digest
expect_no_line 'is not the pinned' check-lock-digest

# A table whose source commit is not the lock's stops before the archive is
# read: the diff would be against the wrong source, so no DIFF line.
check "$TMP/other-commit.lock" "$TMP/changed.txt" "$TMP/uboot.tar.gz"
expect_rc 1 check-other-commit-stops
expect_line "source commit $commit is not the lock's uboot_commit $(printf '%040d' 0)" check-other-commit-stops
expect_no_line 'DIFF' check-other-commit-stops

# make ele-event-codes-check with a cached archive whose SHA-256 is not the
# pinned one names the cached file and the command that removes it; it does
# not use the archive and does not fetch (a curl stand-in records any call).
mkdir -p "$TMP/cache" "$TMP/bin"
cached="$TMP/cache/uboot-imx-stale.tar.gz"
printf 'not the pinned archive\n' >"$cached"
printf '%s\n' '#!/bin/sh' "echo called >>'$TMP/curl.log'" 'exit 7' >"$TMP/bin/curl"
chmod +x "$TMP/bin/curl"
RC=0
PATH="$TMP/bin:$PATH" ELE_UBOOT_ARCHIVE="$cached" \
	make -C "$ROOT" --no-print-directory ele-event-codes-check >"$OUT" 2>&1 || RC=$?
if [ "$RC" -eq 0 ]; then fail "make-stale-cache: exit 0 on a stale cached archive"; fi
expect_line "rm -f '$cached'" make-stale-cache
expect_no_line 'SUMMARY ele-event-codes' make-stale-cache
if [ -e "$TMP/curl.log" ]; then fail "make-stale-cache: fetched over the network"; fi

# A source the parser does not understand fails closed.
printf '%s\n' 'int main(void) { return 0; }' >"$TMP/empty.c"
check "$TMP/src.lock" "$TMP/codes.txt" "$TMP/empty.c"
expect_rc 2 check-no-arrays
expect_line 'no ele_ipc_str array' check-no-arrays
check "$TMP/src.lock" "$TMP/codes.txt" "$TMP/missing.c"
expect_rc 2 check-missing
run --check-source "$SRC/ele_ahab.c" --lifecycle 0x10
expect_rc 2 check-with-lifecycle

# A broken code-table file fails closed in decoding too.
printf '%s\n' 'source commit x' 'ipc 0x01 MU RTD' >"$TMP/short.txt"
run_codes "$TMP/short.txt" --lifecycle 0x10
expect_rc 2 codes-short
expect_line 'missing' codes-short
printf '%s\n' 'bogus 0x01 X' >"$TMP/bogus.txt"
run_codes "$TMP/bogus.txt" --lifecycle 0x10
expect_rc 2 codes-bogus
expect_line "unknown table 'bogus'" codes-bogus

# The stage and group tables are described in the "Output" section of
# docs/boot-container/ele-events.md; the comments over them cite it, and the
# survey the public docs no longer hold is not named.
DOC="$ROOT/docs/boot-container/ele-events.md"
: >"$OUT"
if grep -qi survey "$DEC"; then
	grep -ni survey "$DEC" >"$OUT"
	fail "cite: the decoder still names the survey"
fi

# Prints one problem per line: a table whose comment does not cite the doc,
# a missing "## Output" heading, or a stage or group name the decoder holds
# that the section does not mention. The names come from the decoder itself.
RC=0
python3 -I - "$DEC" "$DOC" >"$OUT" 2>&1 <<'EOF' || RC=$?
import importlib.util
import re
import sys

dec_path, doc_path = sys.argv[1], sys.argv[2]
cite = "docs/boot-container/ele-events.md"
problems = []

spec = importlib.util.spec_from_file_location("ele_event_decode", dec_path)
dec = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dec)

with open(dec_path, encoding="utf-8") as f:
    src = f.read().splitlines()
for table in ("STAGES", "GROUPS"):
    at = [i for i, line in enumerate(src) if line.startswith(table + " = ")]
    if not at:
        problems.append("no %s table in the decoder" % table)
        continue
    i = at[0] - 1
    comment = []
    while i >= 0 and src[i].startswith("#"):
        comment.insert(0, src[i].lstrip("#").strip())
        i -= 1
    if cite not in " ".join(comment) or "Output" not in " ".join(comment):
        problems.append("the comment over %s does not cite %s (Output)"
                        % (table, cite))

with open(doc_path, encoding="utf-8") as f:
    doc = f.read().splitlines()
if "## Output" not in doc:
    problems.append("%s has no '## Output' heading" % cite)
else:
    start = doc.index("## Output") + 1
    end = start
    while end < len(doc) and not doc[end].startswith("## "):
        end += 1
    section = re.sub(r"\s+", " ", " ".join(doc[start:end]))
    names = [("stage", n) for n in dec.STAGES.values()]
    names += [("group", n) for n in dec.GROUPS]
    if len(names) < 8:
        problems.append("the decoder holds only %d names" % len(names))
    for kind, name in names:
        if name not in section:
            problems.append("%s '%s' is not in the Output section"
                            % (kind, name))

for p in problems:
    print(p)
sys.exit(1 if problems else 0)
EOF
expect_rc 0 cite-doc

# --lock-value reads a pin with the parser the decoder itself uses: trailing
# blanks and CRLF endings are stripped, a missing or empty key exits 2 naming
# the key and the lock. make ele-event-codes-check reads its pins with it, so
# a pin line the decoder accepts cannot give make another value.
lock_value() {
	RC=0
	python3 -I "$DEC" --lock "$1" --lock-value "$2" >"$OUT" 2>"$TMP/lock-value.err" || RC=$?
	cat "$TMP/lock-value.err" >>"$OUT"
}
want_commit=$(grep '^uboot_commit=' "$LOCK" | cut -d= -f2)
while IFS= read -r l; do
	case $l in
	uboot_commit=*) printf '%s  \t \n' "$l" ;;
	*) printf '%s\n' "$l" ;;
	esac
done <"$LOCK" >"$TMP/spaced.lock"
while IFS= read -r l; do printf '%s\r\n' "$l"; done <"$LOCK" >"$TMP/crlf.lock"
grep -v '^uboot_commit=' "$LOCK" >"$TMP/missing.lock"
{ printf 'uboot_commit=  \r\n'; grep -v '^uboot_commit=' "$LOCK"; } >"$TMP/empty.lock"

lock_value "$LOCK" uboot_commit
expect_rc 0 lock-value-clean
if [ "$(cat "$OUT")" != "$want_commit" ]; then fail "lock-value-clean: not the pinned commit '$want_commit'"; fi
lock_value "$TMP/spaced.lock" uboot_commit
expect_rc 0 lock-value-trailing-blanks
if [ "$(cat "$OUT")" != "$want_commit" ]; then fail "lock-value-trailing-blanks: value not stripped"; fi
lock_value "$TMP/crlf.lock" uboot_commit
expect_rc 0 lock-value-crlf
if [ "$(cat "$OUT")" != "$want_commit" ]; then fail "lock-value-crlf: value not stripped"; fi
for key in uboot_archive_url uboot_archive_sha256; do
	lock_value "$TMP/crlf.lock" "$key"
	expect_rc 0 "lock-value-crlf-$key"
	if [ "$(cat "$OUT")" != "$(grep "^$key=" "$LOCK" | cut -d= -f2-)" ]; then
		fail "lock-value-crlf-$key: value not stripped"
	fi
done
lock_value "$TMP/missing.lock" uboot_commit
expect_rc 2 lock-value-missing
expect_line "uboot_commit" lock-value-missing
expect_line "$TMP/missing.lock" lock-value-missing
lock_value "$TMP/empty.lock" uboot_commit
expect_rc 2 lock-value-empty
expect_line "uboot_commit" lock-value-empty
lock_value "$TMP/absent.lock" uboot_commit
expect_rc 2 lock-value-no-lock
expect_line "$TMP/absent.lock" lock-value-no-lock
lock_value "$LOCK" 'uboot commit'
expect_rc 2 lock-value-bad-key
RC=0
python3 -I "$DEC" --lock "$LOCK" --lock-value uboot_commit --check-source "$TMP/none" >"$OUT" 2>&1 || RC=$?
expect_rc 2 lock-value-with-check-source
expect_no_line "$want_commit" lock-value-with-check-source
RC=0
python3 -I "$DEC" --lock "$LOCK" --lock-value uboot_commit --lifecycle 0x8 >"$OUT" 2>&1 || RC=$?
expect_rc 2 lock-value-with-lifecycle
expect_no_line "$want_commit" lock-value-with-lifecycle

RC=0
make -C "$ROOT" -n --no-print-directory ele-event-codes-check >"$OUT" 2>&1 || RC=$?
expect_rc 0 make-n-lock-value
for key in uboot_commit uboot_archive_url uboot_archive_sha256; do
	expect_line "--lock-value $key" make-n-lock-value
done
expect_no_line 's/^uboot_' make-n-lock-value

if [ "$FAILS" -ne 0 ]; then
	echo "ele_event_decode_test: $FAILS failure(s)"
	exit 1
fi
echo "ele_event_decode_test: PASS"
