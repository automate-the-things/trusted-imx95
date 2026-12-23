#!/usr/bin/env bash
# test/measured_boot_check_test.sh: scripts/measured-boot-check.py on captures
# test/testdata/measured-boot-fixture.py writes at run time: a log that replays
# to the PCR values passes; an altered or removed event, an altered PCR and a
# digest missing from an event fail; a missing, cut or unparsable input is
# UNKNOWN. The quote of a capture must be over its PCR values, select every PCR of
# its log, carry its nonce and verify; the keys are made at run time. No TPM, no
# board.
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

# patch <file> <offset> <hex>: overwrites bytes of a file of D.
patch() {
	python3 -I -c 'import sys
p, at, new = sys.argv[1], int(sys.argv[2]), bytes.fromhex(sys.argv[3])
d = bytearray(open(p, "rb").read())
assert d[at:at + len(new)] != new
d[at:at + len(new)] = new
open(p, "wb").write(d)' "$D/$1" "$2" "$3" || fail "patch $1 $2 $3"
}
patch_log() { patch eventlog.bin "$@"; }
patch_quote() { patch quote.msg "$@"; }

# good_registers: gives D the PCR values and the quote of the first capture.
good_registers() {
	cp "$GOOD/pcr-values.txt" "$GOOD/quote.msg" "$GOOD/quote.sig" "$GOOD/quote-key.pem" "$GOOD/nonce.bin" "$D/"
}

CHECKS="log-format log-replay quote-registers quote-selection quote-nonce quote-signature "
# What a log that does not parse leaves without a PASS.
BAD_LOG="FAIL log-format, UNKNOWN log-replay, UNKNOWN quote-selection"
NO_LOG="UNKNOWN log-format, UNKNOWN log-replay, UNKNOWN quote-selection"
# The same for PCR values, for a log that extends nothing and for a quote.
NO_VALUES="UNKNOWN log-replay, UNKNOWN quote-registers"
NO_EVENTS="UNKNOWN log-replay, UNKNOWN quote-selection"
NO_QUOTE="UNKNOWN quote-registers, UNKNOWN quote-selection, UNKNOWN quote-nonce, UNKNOWN quote-signature"

# verdicts <name> <lines that are not PASS> [substring...]: checks D. One line
# comes out for each check, in order; the second argument is the exact list of
# "STATUS check" that are not PASS, separated by ", ", empty when all are PASS.
verdicts() {
	local name=$1 want=$2 rc=1 line s names="" got=""
	shift 2
	[ -n "$want" ] || rc=0
	run "${CHECK[@]}" "$D"
	expect_rc "$name" "$rc" || return 0
	while IFS= read -r line; do
		s=${line%%:*}
		names+="${s#* } "
		[ "${s%% *}" = PASS ] || got+="${got:+, }$s"
	done <<<"$OUT"
	if [ "$names" != "$CHECKS" ] || [ "$got" != "$want" ]; then
		fail "$name" "want not PASS: '$want'; output: $OUT"
		return 0
	fi
	for s in "$@"; do expect_out "$name" "$s" || return 0; done
	pass "$name"
}

# --- Logs that replay.
capture one-bank "${EVENTS[@]}"
verdicts "one bank: every check PASS" "" "(sha256) and 4 events" "4 events replay to the captured PCR 0, 4, 7 in sha256"
GOOD="$D"
capture two-banks --alg sha1 --alg sha384 "${EVENTS[@]}"
verdicts "two banks, neither SHA-256: every check PASS" "" "in sha1, sha384"
capture no-action "${EVENTS[@]}" --event 0:3:note --event 9:3:note
verdicts "EV_NO_ACTION events are parsed and not replayed" "" "and 6 events" "4 events replay"
capture ones-pcr "${EVENTS[@]}" --event 17:0xd:late
verdicts "PCR 17 is replayed from all ones" "" "PCR 0, 4, 7, 17"
capture extra-bank --alg sha256 --alg sha1 "${EVENTS[@]}"
cp "$GOOD/eventlog.bin" "$D/"
verdicts "a captured bank the header does not list is named" "" "not judged: sha1"

# --- Logs and PCR values that disagree.
capture digest-altered "${EVENTS[@]}"
patch_log 79 "0000"
verdicts "one digest altered: log-replay FAIL" "FAIL log-replay" "sha256 PCR 0: the replay does not give"
capture type-altered "${EVENTS[@]}"
patch_log 69 "03000000"
verdicts "an event turned into EV_NO_ACTION: log-replay FAIL" "FAIL log-replay" "sha256 PCR 0:"
capture swapped --event 0:0x80000008:stage-b --event 0:0x80000008:stage-a --event 4:0xd:stage-c --event 7:0xd:stage-d
good_registers
verdicts "two events in the other order: log-replay FAIL" "FAIL log-replay" "sha256 PCR 0:"
capture event-removed --event 0:0x80000008:stage-a --event 4:0xd:stage-c --event 7:0xd:stage-d
good_registers
verdicts "one event of several removed: log-replay FAIL" "FAIL log-replay" "sha256 PCR 0: the replay does not give"
capture sole-event-removed --event 0:0x80000008:stage-a --event 0:0x80000008:stage-b --event 4:0xd:stage-c
good_registers
verdicts "the only event of PCR 7 removed: log-replay FAIL" "FAIL log-replay" "sha256 PCR 7: not at reset, and no event"
capture register-altered "${EVENTS[@]}" --extend 4:unlogged
verdicts "one PCR altered: log-replay FAIL" "FAIL log-replay" "sha256 PCR 4: the replay does not give"
capture second-bank --alg sha256 --alg sha384 "${EVENTS[@]}"
patch_log 117 "0000"
verdicts "a digest altered in the second bank only: log-replay FAIL" "FAIL log-replay" "sha384 PCR 0:"
REPLAY_LINE=${OUT#*FAIL log-replay: }
REPLAY_LINE=${REPLAY_LINE%%$'\n'*}
expect "a digest altered in the second bank only: the first bank is not named" test "${REPLAY_LINE#*sha256 PCR}" = "$REPLAY_LINE"

# --- PCR 10: IMA may extend it outside the log.
capture ima "${EVENTS[@]}" --extend 10:ima
verdicts "PCR 10 extended and not in the log: PASS that says so" "" "sha256 PCR 10 is not at reset"
capture ima-logged "${EVENTS[@]}" --event 10:0xd:logged --extend 10:ima
verdicts "PCR 10 named by the log is replayed like any other" "FAIL log-replay" "sha256 PCR 10: the replay does not give"

# --- Records that break the header's algorithm list.
capture omitted --alg sha256 --alg sha384 "${EVENTS[@]}" --omit 2:sha384
verdicts "a bank missing from an event: log-format FAIL" "$BAD_LOG" "event 2 has no digest of sha384" "nothing was replayed"
capture unlisted "${EVENTS[@]}"
patch_log 77 "0c00"
verdicts "a digest of an algorithm the header lacks: log-format FAIL" "$BAD_LOG" "event 1 has a digest of sha384"
capture twice --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}"
patch_log 115 "0b00"
verdicts "two digests of one algorithm: log-format FAIL" "$BAD_LOG" "event 1 has two sha256 digests"
capture count "${EVENTS[@]}"
patch_log 73 "ffffffff"
verdicts "a digest count over the header's: log-format FAIL" "$BAD_LOG" "event 1 has 4294967295 digests"

# --- What cannot be judged is UNKNOWN.
capture header-only
verdicts "a log of the header only: log-replay UNKNOWN" "$NO_EVENTS" "nothing to replay"
capture only-no-action --event 0:3:note
verdicts "a log of EV_NO_ACTION events only: log-replay UNKNOWN" "$NO_EVENTS" "nothing to replay"
capture locality --startup-locality 3 "${EVENTS[@]}"
verdicts "a startup-locality event: log-replay UNKNOWN" "UNKNOWN log-replay" "event 1 is a startup-locality event"
capture no-hash --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}"
verdicts "a bank with no hash: log-replay UNKNOWN" "UNKNOWN log-replay" "algorithm identifier 0x00ff"
capture no-hash-and-altered --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}" --extend 4:unlogged
verdicts "a bank with no hash does not hide another's failure" "FAIL log-replay" "sha256 PCR 4:" "0x00ff"
capture bank-lacking --alg sha256 --alg sha384 "${EVENTS[@]}"
good_registers
verdicts "a bank pcr-values.txt lacks: log-replay UNKNOWN" "UNKNOWN log-replay" "pcr-values.txt has no sha384 bank"

# --- Missing, empty or unparsable files.
capture no-log "${EVENTS[@]}"; rm "$D/eventlog.bin"
verdicts "missing eventlog.bin: UNKNOWN" "$NO_LOG" "eventlog.bin is missing"
capture empty-log "${EVENTS[@]}"; : >"$D/eventlog.bin"
verdicts "empty eventlog.bin: UNKNOWN" "$NO_LOG" "eventlog.bin is empty"
capture signature "${EVENTS[@]}"; patch_log 46 "32"
verdicts "another header signature: UNKNOWN" "$NO_LOG" "not the header event of a crypto-agile log"
capture header-type "${EVENTS[@]}"; patch_log 4 "08"
verdicts "a first record that is no header event: UNKNOWN" "$NO_LOG" "not the header event of a crypto-agile log"
capture no-algorithm "${EVENTS[@]}"; patch_log 56 "00"
verdicts "an empty algorithm list: UNKNOWN" "$NO_LOG" "the algorithm list is empty"
capture many-algorithms "${EVENTS[@]}"; patch_log 56 "ffffffff"
verdicts "an algorithm count past the header: UNKNOWN" "$NO_LOG" "do not fit"
capture digest-size "${EVENTS[@]}"; patch_log 62 "14"
verdicts "a digest size that is not the algorithm's: UNKNOWN" "$NO_LOG" "sha256 has a digest size of 20"
capture event-size "${EVENTS[@]}"; patch_log 111 "ffffffff"
verdicts "an event size past the end: UNKNOWN" "$NO_LOG" "event 1's event data needs 4294967295 bytes"
capture trailing "${EVENTS[@]}"; printf 'x' >>"$D/eventlog.bin"
verdicts "a byte after the last record: UNKNOWN" "$NO_LOG" "event 5's PCR index needs 4 bytes"

capture no-values "${EVENTS[@]}"; rm "$D/pcr-values.txt"
verdicts "missing pcr-values.txt: log-replay UNKNOWN" "$NO_VALUES" "pcr-values.txt is missing"
capture error-values "${EVENTS[@]}"; printf 'ERROR: Esys_PCR_Read failed\n' >"$D/pcr-values.txt"
verdicts "an error message for pcr-values.txt: log-replay UNKNOWN" "$NO_VALUES" "pcr-values.txt:1: neither"
capture cut-values "${EVENTS[@]}"; head -c 700 "$GOOD/pcr-values.txt" >"$D/pcr-values.txt"
verdicts "pcr-values.txt cut inside a line: log-replay UNKNOWN" "$NO_VALUES" "truncated"
capture short-values "${EVENTS[@]}"; head -n 6 "$GOOD/pcr-values.txt" >"$D/pcr-values.txt"
verdicts "pcr-values.txt cut after PCR 4: log-replay UNKNOWN" "$NO_VALUES" "lacks PCR 5, 6, 7, 8"
capture bank-twice "${EVENTS[@]}"; cat "$GOOD/pcr-values.txt" >>"$D/pcr-values.txt"
verdicts "a bank given twice: log-replay UNKNOWN" "$NO_VALUES" "bank sha256 appears twice"
capture wrong-width --alg sha1 "${EVENTS[@]}"
printf '  sha256:\n' >"$D/new"; tail -n +2 "$D/pcr-values.txt" >>"$D/new"; mv "$D/new" "$D/pcr-values.txt"
verdicts "values of another bank's width: log-replay UNKNOWN" "$NO_VALUES" "PCR 0 has 20 bytes, a sha256 value has 32"

# --- Quotes that pass.
capture quote-p384 --alg sha256 --alg sha384 "${EVENTS[@]}" --quote-hash sha384 \
	--select sha384:0,4,7,16 --select sha256:0,1
verdicts "a quote of two selections, SHA-384 bank first: every check PASS" "" \
	"sha384 digest of the captured sha384 PCR 0, 4, 7, 16; sha256 PCR 0, 1" "not quoted in sha256: PCR 4, 7" \
	"as ECDSA with sha384 under the EC key"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$TMP_ROOT/rsa.key" 2>/dev/null || fail "openssl genpkey RSA"
capture quote-rsa "${EVENTS[@]}" --key "$TMP_ROOT/rsa.key" --quote-hash sha512
verdicts "an RSA quote with SHA-512: every check PASS" "" \
	"as RSASSA-PKCS1-v1_5 with sha512 under the RSA key of quote-key.pem; whose key it is was not judged"
D="$GOOD"
verdicts "the quote's lines say what was compared" "" "sha256 digest of the captured sha256 PCR 0, 1, 2" \
	"selects every PCR the log extends: PCR 0, 4, 7" "carries the 32 bytes of nonce.bin" \
	"as ECDSA with sha256 under the EC key of quote-key.pem; whose key it is was not judged"
run make -s -C "$ROOT" measured-boot-check MB_CAPTURE="$GOOD"
check "make measured-boot-check passes the same capture" 0 "PASS quote-signature:"

# --- Quotes that disagree with the capture.
capture quote-other-values "${EVENTS[@]}" --extend 12:other
OTHER="$D"
capture quote-other "${EVENTS[@]}"
cp "$OTHER/quote.msg" "$OTHER/quote.sig" "$OTHER/quote-key.pem" "$D/"
verdicts "a quote over other PCR values: FAIL" "FAIL quote-registers" "is not the sha256 digest of the captured sha256 PCR 0, 1"
capture quote-leaves-out "${EVENTS[@]}" --select sha256:0,1,2,3,7
verdicts "a selection without a PCR the log extends: FAIL" "FAIL quote-selection" "the log extends PCR 4, which the quote selects in no bank"
capture quote-unlisted-bank --alg sha256 --alg sha1 "${EVENTS[@]}" --select sha1:0,4,7 --select sha256:0,7
cp "$GOOD/eventlog.bin" "$D/"
verdicts "a PCR selected only in a bank the header does not list: FAIL" "FAIL quote-selection" "the log extends PCR 4,"
capture quote-nonce "${EVENTS[@]}"; patch nonce.bin 31 "00"
verdicts "another nonce: FAIL" "FAIL quote-nonce" "qualifying data is not nonce.bin"
capture quote-nonce-prefix "${EVENTS[@]}"; head -c 31 "$GOOD/nonce.bin" >"$D/nonce.bin"
verdicts "a nonce that is only a prefix: FAIL" "FAIL quote-nonce"
capture quote-other-key "${EVENTS[@]}"; cp "$GOOD/quote-key.pem" "$D/"
verdicts "a signature by another key: FAIL" "FAIL quote-signature" "does not verify over quote.msg as ECDSA with sha256"
capture quote-altered "${EVENTS[@]}"; patch_quote 83 "00"
verdicts "one byte of the message altered: FAIL" "FAIL quote-signature" "does not verify over quote.msg"
capture quote-pss "${EVENTS[@]}" --key "$TMP_ROOT/rsa.key"
openssl dgst -sha256 -sign "$TMP_ROOT/rsa.key" -sigopt rsa_padding_mode:pss -out "$D/quote.sig" "$D/quote.msg" || fail "openssl dgst PSS"
verdicts "an RSA-PSS signature: FAIL that says it is not supported" "FAIL quote-signature" "(RSA-PSS is not supported)"

# --- A key file with a private key: FAIL, and nothing of the file is printed.
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$TMP_ROOT/ec.key" || fail "openssl genpkey EC"
capture quote-private "${EVENTS[@]}" --key "$TMP_ROOT/ec.key"
cp "$D/quote-key.pem" "$TMP_ROOT/ec.pub"
# private_key <name>: D's quote-key.pem holds a private key.
private_key() {
	local line leaked=no
	verdicts "$1: FAIL" "FAIL quote-signature" "quote-key.pem holds a private key"
	while IFS= read -r line; do
		[ -z "$line" ] || [[ "$OUT" != *"$line"* ]] || leaked=yes
	done <"$TMP_ROOT/ec.key"
	expect "$1: no line of it is printed" test "$leaked" = no
}
cp "$TMP_ROOT/ec.key" "$D/quote-key.pem"
private_key "a private key for quote-key.pem"
cat "$TMP_ROOT/ec.pub" "$TMP_ROOT/ec.key" >"$D/quote-key.pem"
private_key "a private key after the public one"
openssl pkey -in "$TMP_ROOT/ec.key" -outform DER -out "$D/quote-key.pem"
private_key "a private key in DER"
{ head -n 1 "$TMP_ROOT/ec.pub"; tail -n +2 "$TMP_ROOT/ec.key" | head -n -1; tail -n 1 "$TMP_ROOT/ec.pub"; } >"$D/quote-key.pem"
private_key "a private key under the public label"

# --- Quotes that cannot be judged are UNKNOWN.
PYTHON=$(command -v python3)
mkdir "$TMP_ROOT/empty-path"
D="$GOOD"
CHECK=(env PATH="$TMP_ROOT/empty-path" "$PYTHON" -I "$SCRIPT")
verdicts "no openssl on PATH: UNKNOWN, never PASS" "UNKNOWN quote-signature" "openssl is not on PATH"
CHECK=(python3 -I "$SCRIPT")
capture quote-sha224 "${EVENTS[@]}" --quote-hash sha224
verdicts "a PCR digest of 28 bytes: UNKNOWN" "UNKNOWN quote-registers, UNKNOWN quote-signature" "28 bytes names no hash"
capture quote-empty-selection "${EVENTS[@]}" --select sha256:
verdicts "a quote that selects no PCR" "UNKNOWN quote-registers, FAIL quote-selection" "selects no PCR"
capture quote-bank-lacking --alg sha256 --alg sha384 "${EVENTS[@]}"
cp "$GOOD/eventlog.bin" "$GOOD/pcr-values.txt" "$D/"
verdicts "a quoted bank pcr-values.txt lacks: UNKNOWN" "UNKNOWN quote-registers" "pcr-values.txt lacks sha384 PCR 0, 1"
capture quote-type "${EVENTS[@]}"; patch_quote 4 "801a"
verdicts "an attestation of another type: UNKNOWN" "$NO_QUOTE" "type 0x801a, not a quote"
capture quote-magic "${EVENTS[@]}"; patch_quote 0 "00"
verdicts "a message that is no attestation: UNKNOWN" "$NO_QUOTE" "not a TPM attestation structure"
capture quote-safe "${EVENTS[@]}"; patch_quote 92 "02"
verdicts "a safe flag that is neither 0 nor 1: UNKNOWN" "$NO_QUOTE" "safe flag is 2"
capture quote-count "${EVENTS[@]}"; patch_quote 101 "ffffffff"
verdicts "a selection count past the end: UNKNOWN" "$NO_QUOTE" "bytes at offset"
capture quote-trailing "${EVENTS[@]}"; printf 'x' >>"$D/quote.msg"
verdicts "a byte after the PCR digest: UNKNOWN" "$NO_QUOTE" "1 bytes follow the PCR digest"
capture quote-missing "${EVENTS[@]}"; rm "$D/quote.msg"
verdicts "missing quote.msg: UNKNOWN" "$NO_QUOTE" "quote.msg is missing"
capture quote-no-nonce "${EVENTS[@]}"; rm "$D/nonce.bin"
verdicts "missing nonce.bin: UNKNOWN" "UNKNOWN quote-nonce" "nonce.bin is missing"
: >"$D/nonce.bin"
verdicts "empty nonce.bin: UNKNOWN" "UNKNOWN quote-nonce" "nonce.bin is empty"
patch_quote 42 "0000"
verdicts "empty nonce.bin and a message cut out of step: UNKNOWN" "$NO_QUOTE"
capture quote-unsigned "${EVENTS[@]}" --unsigned
verdicts "missing quote-key.pem: UNKNOWN" "UNKNOWN quote-signature" "quote-key.pem is missing"
cp "$GOOD/quote-key.pem" "$D/"
verdicts "missing quote.sig: UNKNOWN" "UNKNOWN quote-signature" "quote.sig is missing"
{ printf '\000\030\000\013'; cat "$GOOD/quote.sig"; } >"$D/quote.sig"
verdicts "a signature in a TPM structure: UNKNOWN" "UNKNOWN quote-signature" "not one DER ECDSA signature"
capture quote-rsa-length "${EVENTS[@]}" --key "$TMP_ROOT/rsa.key"; printf 'x' >>"$D/quote.sig"
verdicts "an RSA signature of another length: UNKNOWN" "UNKNOWN quote-signature" "257 bytes, a signature of this RSA key has 256"
capture quote-bad-key "${EVENTS[@]}"; printf 'not a key\n' >"$D/quote-key.pem"
verdicts "a key file that is no PEM: UNKNOWN" "UNKNOWN quote-signature" "not one PEM public key"
cat "$TMP_ROOT/ec.pub" "$TMP_ROOT/ec.pub" >"$D/quote-key.pem"
verdicts "two public keys: UNKNOWN" "UNKNOWN quote-signature" "not one PEM public key"
openssl genpkey -algorithm ED25519 -out "$TMP_ROOT/ed.key" || fail "openssl genpkey ED25519"
openssl pkey -in "$TMP_ROOT/ed.key" -pubout -out "$D/quote-key.pem"
verdicts "a key that is neither EC nor RSA: UNKNOWN" "UNKNOWN quote-signature" "neither EC nor RSA"

# --- Every cut of a file, and every byte of the log and of the quote altered:
# never an exception, no cut passes, and no altered quote does.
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

# openssl judges none of the log: a stand-in that accepts keeps this sweep short.
openssl_verify = check.openssl_verify
check.openssl_verify = lambda *_: True
assert rc(log) == 0
bad = [n for n in range(len(log)) if rc(log[:n]) != 1]
for n in range(len(log)):
    if rc(log[:n] + bytes([log[n] ^ 0xFF]) + log[n + 1:]) not in (0, 1):
        bad.append(-n)

# The quote's files: every cut is refused even when openssl would accept, and
# every altered byte of the message with the real openssl. The last byte of
# quote-key.pem is a newline that no check needs.
rc(log)
for name, spare in (("quote.msg", 0), ("quote.sig", 0), ("quote-key.pem", 1), ("nonce.bin", 0)):
    whole = (good / name).read_bytes()
    for n in range(len(whole) - spare):
        (work / name).write_bytes(whole[:n])
        if rc(log) != 1:
            bad.append((name, n))
    (work / name).write_bytes(whole)
check.openssl_verify = openssl_verify
assert rc(log) == 0
whole = (good / "quote.msg").read_bytes()
for n in range(len(whole)):
    (work / "quote.msg").write_bytes(whole[:n] + bytes([whole[n] ^ 0xFF]) + whole[n + 1:])
    if rc(log) != 1:
        bad.append(("quote.msg altered", n))
print("clean" if not bad else f"bad: {bad}")
EOF
)
expect "every cut file and every altered byte of the quote is refused, and no altered byte of the log raises" test "$SWEEP" = clean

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
