#!/usr/bin/env bash
# test/measured_boot_check_test.sh: scripts/measured-boot-check.py on captures
# test/testdata/measured-boot-fixture.py writes at run time: a log that replays
# to the PCR values passes; an altered or removed event, an altered PCR and a
# digest missing from an event fail; a missing, cut or unparsable input is
# UNKNOWN. No TPM, no board.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/scripts/measured-boot-check.py"
CHECK=(python3 -I "$SCRIPT")

# Three events on two PCRs, and one that is the only event of its PCR.
EVENTS=(--event 0:0x80000008:stage-a --event 0:0x80000008:stage-b --event 4:0xd:stage-c --event 7:0xd:stage-d)

# capture <name> <fixture argument...>: writes a capture; its path is in D.
capture() {
	D="$TMP_ROOT/$1"
	shift
	python3 -I "$ROOT/test/testdata/measured-boot-fixture.py" "$@" "$D" || fail "fixture writer: $D"
}

# patch_log <offset> <hex>: overwrites bytes of D's log.
patch_log() {
	python3 -I -c 'import sys
p, at, new = sys.argv[1], int(sys.argv[2]), bytes.fromhex(sys.argv[3])
d = bytearray(open(p, "rb").read())
assert d[at:at + len(new)] != new
d[at:at + len(new)] = new
open(p, "wb").write(d)' "$D/eventlog.bin" "$1" "$2" || fail "patch_log $1 $2"
}

# verdicts <name> <rc> <log-format status> <log-replay status> [substring...]:
# checks D; exactly two lines come out, in order.
verdicts() {
	local name=$1 rc=$2 format=$3 replay=$4 s lines=()
	shift 4
	run "${CHECK[@]}" "$D"
	expect_rc "$name" "$rc" || return 0
	mapfile -t lines <<<"$OUT"
	if [ "${#lines[@]}" -ne 2 ] || [[ "${lines[0]}" != "$format log-format: "* ]] ||
		[[ "${lines[1]}" != "$replay log-replay: "* ]]; then
		fail "$name" "want $format log-format and $replay log-replay; output: $OUT"
		return 0
	fi
	for s in "$@"; do expect_out "$name" "$s" || return 0; done
	pass "$name"
}

# --- Logs that replay.
capture one-bank "${EVENTS[@]}"
verdicts "one bank: both checks PASS" 0 PASS PASS "(sha256) and 4 events" "4 events replay to the captured PCR 0, 4, 7 in sha256"
GOOD="$D"
capture two-banks --alg sha1 --alg sha384 "${EVENTS[@]}"
verdicts "two banks, neither SHA-256: both checks PASS" 0 PASS PASS "in sha1, sha384"
capture no-action "${EVENTS[@]}" --event 0:3:note --event 9:3:note
verdicts "EV_NO_ACTION events are parsed and not replayed" 0 PASS PASS "and 6 events" "4 events replay"
capture ones-pcr "${EVENTS[@]}" --event 17:0xd:late
verdicts "PCR 17 is replayed from all ones" 0 PASS PASS "PCR 0, 4, 7, 17"
capture extra-bank --alg sha256 --alg sha1 "${EVENTS[@]}"
cp "$GOOD/eventlog.bin" "$D/"
verdicts "a captured bank the header does not list is named" 0 PASS PASS "not judged: sha1"

# --- Logs and PCR values that disagree.
capture digest-altered "${EVENTS[@]}"
patch_log 79 "0000"
verdicts "one digest altered: log-replay FAIL" 1 PASS FAIL "sha256 PCR 0: the replay does not give"
capture type-altered "${EVENTS[@]}"
patch_log 69 "03000000"
verdicts "an event turned into EV_NO_ACTION: log-replay FAIL" 1 PASS FAIL "sha256 PCR 0:"
capture swapped --event 0:0x80000008:stage-b --event 0:0x80000008:stage-a --event 4:0xd:stage-c --event 7:0xd:stage-d
cp "$GOOD/pcr-values.txt" "$D/"
verdicts "two events in the other order: log-replay FAIL" 1 PASS FAIL "sha256 PCR 0:"
capture event-removed --event 0:0x80000008:stage-a --event 4:0xd:stage-c --event 7:0xd:stage-d
cp "$GOOD/pcr-values.txt" "$D/"
verdicts "one event of several removed: log-replay FAIL" 1 PASS FAIL "sha256 PCR 0: the replay does not give"
capture sole-event-removed --event 0:0x80000008:stage-a --event 0:0x80000008:stage-b --event 4:0xd:stage-c
cp "$GOOD/pcr-values.txt" "$D/"
verdicts "the only event of PCR 7 removed: log-replay FAIL" 1 PASS FAIL "sha256 PCR 7: not at reset, and no event"
capture register-altered "${EVENTS[@]}" --extend 4:unlogged
verdicts "one PCR altered: log-replay FAIL" 1 PASS FAIL "sha256 PCR 4: the replay does not give"
capture second-bank --alg sha256 --alg sha384 "${EVENTS[@]}"
patch_log 117 "0000"
verdicts "a digest altered in the second bank only: log-replay FAIL" 1 PASS FAIL "sha384 PCR 0:"
expect "a digest altered in the second bank only: the first bank is not named" test "${OUT#*sha256 PCR}" = "$OUT"

# --- PCR 10: IMA may extend it outside the log.
capture ima "${EVENTS[@]}" --extend 10:ima
verdicts "PCR 10 extended and not in the log: PASS that says so" 0 PASS PASS "sha256 PCR 10 is not at reset"
capture ima-logged "${EVENTS[@]}" --event 10:0xd:logged --extend 10:ima
verdicts "PCR 10 named by the log is replayed like any other" 1 PASS FAIL "sha256 PCR 10: the replay does not give"

# --- Records that break the header's algorithm list.
capture omitted --alg sha256 --alg sha384 "${EVENTS[@]}" --omit 2:sha384
verdicts "a bank missing from an event: log-format FAIL" 1 FAIL UNKNOWN "event 2 has no digest of sha384" "nothing was replayed"
capture unlisted "${EVENTS[@]}"
patch_log 77 "0c00"
verdicts "a digest of an algorithm the header lacks: log-format FAIL" 1 FAIL UNKNOWN "event 1 has a digest of sha384"
capture twice --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}"
patch_log 115 "0b00"
verdicts "two digests of one algorithm: log-format FAIL" 1 FAIL UNKNOWN "event 1 has two sha256 digests"
capture count "${EVENTS[@]}"
patch_log 73 "ffffffff"
verdicts "a digest count over the header's: log-format FAIL" 1 FAIL UNKNOWN "event 1 has 4294967295 digests"

# --- What cannot be judged is UNKNOWN.
capture header-only
verdicts "a log of the header only: log-replay UNKNOWN" 1 PASS UNKNOWN "nothing to replay"
capture only-no-action --event 0:3:note
verdicts "a log of EV_NO_ACTION events only: log-replay UNKNOWN" 1 PASS UNKNOWN "nothing to replay"
capture locality --startup-locality 3 "${EVENTS[@]}"
verdicts "a startup-locality event: log-replay UNKNOWN" 1 PASS UNKNOWN "event 1 is a startup-locality event"
capture no-hash --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}"
verdicts "a bank with no hash: log-replay UNKNOWN" 1 PASS UNKNOWN "algorithm identifier 0x00ff"
capture no-hash-and-altered --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}" --extend 4:unlogged
verdicts "a bank with no hash does not hide another's failure" 1 PASS FAIL "sha256 PCR 4:" "0x00ff"
capture bank-lacking --alg sha256 --alg sha384 "${EVENTS[@]}"
cp "$GOOD/pcr-values.txt" "$D/"
verdicts "a bank pcr-values.txt lacks: log-replay UNKNOWN" 1 PASS UNKNOWN "pcr-values.txt has no sha384 bank"

# --- Missing, empty or unparsable files.
capture no-log "${EVENTS[@]}"; rm "$D/eventlog.bin"
verdicts "missing eventlog.bin: UNKNOWN" 1 UNKNOWN UNKNOWN "eventlog.bin is missing"
capture empty-log "${EVENTS[@]}"; : >"$D/eventlog.bin"
verdicts "empty eventlog.bin: UNKNOWN" 1 UNKNOWN UNKNOWN "eventlog.bin is empty"
capture signature "${EVENTS[@]}"; patch_log 46 "32"
verdicts "another header signature: UNKNOWN" 1 UNKNOWN UNKNOWN "not the header event of a crypto-agile log"
capture header-type "${EVENTS[@]}"; patch_log 4 "08"
verdicts "a first record that is no header event: UNKNOWN" 1 UNKNOWN UNKNOWN "not the header event of a crypto-agile log"
capture no-algorithm "${EVENTS[@]}"; patch_log 56 "00"
verdicts "an empty algorithm list: UNKNOWN" 1 UNKNOWN UNKNOWN "the algorithm list is empty"
capture many-algorithms "${EVENTS[@]}"; patch_log 56 "ffffffff"
verdicts "an algorithm count past the header: UNKNOWN" 1 UNKNOWN UNKNOWN "do not fit"
capture digest-size "${EVENTS[@]}"; patch_log 62 "14"
verdicts "a digest size that is not the algorithm's: UNKNOWN" 1 UNKNOWN UNKNOWN "sha256 has a digest size of 20"
capture event-size "${EVENTS[@]}"; patch_log 111 "ffffffff"
verdicts "an event size past the end: UNKNOWN" 1 UNKNOWN UNKNOWN "event 1's event data needs 4294967295 bytes"
capture trailing "${EVENTS[@]}"; printf 'x' >>"$D/eventlog.bin"
verdicts "a byte after the last record: UNKNOWN" 1 UNKNOWN UNKNOWN "event 5's PCR index needs 4 bytes"

capture no-values "${EVENTS[@]}"; rm "$D/pcr-values.txt"
verdicts "missing pcr-values.txt: log-replay UNKNOWN" 1 PASS UNKNOWN "pcr-values.txt is missing"
capture error-values "${EVENTS[@]}"; printf 'ERROR: Esys_PCR_Read failed\n' >"$D/pcr-values.txt"
verdicts "an error message for pcr-values.txt: log-replay UNKNOWN" 1 PASS UNKNOWN "pcr-values.txt:1: neither"
capture cut-values "${EVENTS[@]}"; head -c 700 "$GOOD/pcr-values.txt" >"$D/pcr-values.txt"
verdicts "pcr-values.txt cut inside a line: log-replay UNKNOWN" 1 PASS UNKNOWN "truncated"
capture short-values "${EVENTS[@]}"; head -n 6 "$GOOD/pcr-values.txt" >"$D/pcr-values.txt"
verdicts "pcr-values.txt cut after PCR 4: log-replay UNKNOWN" 1 PASS UNKNOWN "lacks PCR 5, 6, 7, 8"
capture bank-twice "${EVENTS[@]}"; cat "$GOOD/pcr-values.txt" >>"$D/pcr-values.txt"
verdicts "a bank given twice: log-replay UNKNOWN" 1 PASS UNKNOWN "bank sha256 appears twice"
capture wrong-width --alg sha1 "${EVENTS[@]}"
printf '  sha256:\n' >"$D/new"; tail -n +2 "$D/pcr-values.txt" >>"$D/new"; mv "$D/new" "$D/pcr-values.txt"
verdicts "values of another bank's width: log-replay UNKNOWN" 1 PASS UNKNOWN "PCR 0 has 20 bytes, a sha256 value has 32"

# --- Every cut of a log, and every byte of it altered: never an exception, and
# no cut passes.
SWEEP=$(python3 -I - "$SCRIPT" "$GOOD" "$TMP_ROOT/sweep" <<'EOF'
import contextlib, importlib.util, io, pathlib, shutil, sys
script, good, work = sys.argv[1], pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3])
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("check", script)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)
shutil.copytree(good, work)
log = (good / "eventlog.bin").read_bytes()

def rc(data):
    (work / "eventlog.bin").write_bytes(data)
    with contextlib.redirect_stdout(io.StringIO()):
        return check.main([str(work)])

assert rc(log) == 0
bad = [n for n in range(len(log)) if rc(log[:n]) != 1]
for n in range(len(log)):
    if rc(log[:n] + bytes([log[n] ^ 0xFF]) + log[n + 1:]) not in (0, 1):
        bad.append(-n)
print("clean" if not bad else f"bad: {bad}")
EOF
)
expect "every cut log is refused and no altered byte raises" test "$SWEEP" = clean

# --- Usage.
run "${CHECK[@]}"
check "no argument: a usage error" 2 "usage: measured-boot-check CAPTURE_DIR"
run "${CHECK[@]}" "$GOOD" "$GOOD"
check "two directories: a usage error" 2 "give one capture directory"
run "${CHECK[@]}" --stages "$GOOD"
check "an unknown option: a usage error" 2 "unknown option --stages"
run "${CHECK[@]}" "$TMP_ROOT/none"
check "no such directory: a usage error" 2 "is not a directory"

finish
