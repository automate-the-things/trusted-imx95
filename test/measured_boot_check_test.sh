#!/usr/bin/env bash
# test/measured_boot_check_test.sh: scripts/measured-boot-check.py on captures
# test/testdata/measured-boot-fixture.py writes at run time: a log that replays
# to the PCR values passes; an altered or removed event, an altered PCR and a
# digest missing from an event fail; a missing, cut or unparsable input is
# UNKNOWN. The quote of a capture must be over its PCR values, select every PCR of
# its log, carry its nonce and verify; the keys are made at run time. The log must
# hold exactly one event for each event stage of a list of stages, and the
# repository's list must agree with its two pages. No TPM, no board.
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

CHECKS="log-format log-replay quote-registers quote-selection quote-nonce quote-signature stage-events "
# What a log that does not parse leaves without a PASS.
BAD_LOG="FAIL log-format, UNKNOWN log-replay, UNKNOWN quote-selection, UNKNOWN stage-events"
NO_LOG="UNKNOWN log-format, UNKNOWN log-replay, UNKNOWN quote-selection, UNKNOWN stage-events"
# The same for PCR values, for a log that extends nothing and for a quote.
NO_VALUES="UNKNOWN log-replay, UNKNOWN quote-registers"
NO_EVENTS="UNKNOWN log-replay, UNKNOWN quote-selection, UNKNOWN stage-events"
NO_QUOTE="UNKNOWN quote-registers, UNKNOWN quote-selection, UNKNOWN quote-nonce, UNKNOWN quote-signature"

# verdicts <name> <lines that are not PASS> [substring...]: checks D against its
# own stages.txt. One line comes out for each check, in order; the second argument is the exact list of
# "STATUS check" that are not PASS, separated by ", ", empty when all are PASS.
verdicts() {
	local name=$1 want=$2 rc=1 line s names="" got=""
	shift 2
	[ -n "$want" ] || rc=0
	run "${CHECK[@]}" --stages "$D/stages.txt" "$D"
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
verdicts "an event turned into EV_NO_ACTION: log-replay FAIL" "FAIL log-replay, FAIL stage-events" \
	"sha256 PCR 0:" "stage stage-1 has no event"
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
for pcr in 11 12 13 14 15 16; do
	capture "register-unlogged-$pcr" "${EVENTS[@]}" --extend "$pcr:unlogged"
	verdicts "PCR $pcr extended and not in the log: log-replay FAIL" "FAIL log-replay" "sha256 PCR $pcr: not at reset, and no event"
done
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
run make -s -C "$ROOT" measured-boot-check MB_CAPTURE="$GOOD" MB_STAGES="$GOOD/stages.txt"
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

# --- The events of the log and the stages of the list.
D="$GOOD"
verdicts "one event for each stage: PASS that names what was not compared" "" \
	"each of the 4 event stages of stages.txt has one event, and no event is left over" \
	"not define it as the hash of the data: stage-1, stage-2, stage-3, stage-4"
capture stage-nul "${EVENTS[@]}" --data 1:'stage-a\0'
verdicts "event data that one NUL byte ends: PASS" ""
capture stage-two-nul "${EVENTS[@]}" --data 1:'stage-a\0\0'
verdicts "event data that two NUL bytes end: FAIL" "FAIL stage-events" "stage stage-1 has no event"
capture stage-longer "${EVENTS[@]}" --data 1:stage-ab
cp "$GOOD/stages.txt" "$D/"
verdicts "event data that only starts with the match text: FAIL" "FAIL stage-events" "stage stage-1 has no event"
capture stage-twice "${EVENTS[@]}" --event 4:0xd:stage-c
verdicts "a stage with two events: FAIL" "FAIL stage-events" "stage stage-3 has 2 events: 3, 5"
capture stage-left-over "${EVENTS[@]}" --event 4:0xd:stage-e
cp "$GOOD/stages.txt" "$D/"
verdicts "an event no stage matches: FAIL" "FAIL stage-events" "event 5 (PCR 4, type 0x0000000d) belongs to no stage"
capture stage-other-pcr "${EVENTS[@]:0:6}" --event 5:0xd:stage-d
cp "$GOOD/stages.txt" "$D/"
verdicts "a stage's event in another PCR: FAIL" "FAIL stage-events" \
	"stage stage-4 has no event; event 4 (PCR 5, type 0x0000000d) belongs to no stage"
capture stage-other-type "${EVENTS[@]:0:6}" --event 7:0xe:stage-d
cp "$GOOD/stages.txt" "$D/"
verdicts "a stage's event of another type: FAIL" "FAIL stage-events" \
	"stage stage-4 has no event; event 4 (PCR 7, type 0x0000000e) belongs to no stage"

# EV_EVENT_TAG defines its digest as the hash of the event data.
capture stage-hash --alg sha256 --alg sha384 "${EVENTS[@]}" --event 8:6:stage-e
verdicts "a digest that its type defines is compared: PASS" "" "of the data: stage-1, stage-2, stage-3, stage-4"
expect "a stage whose data was compared is not named" test "${OUT/stage-5/}" = "$OUT"
capture stage-hash-differs --alg sha256 --alg sha384 "${EVENTS[@]}" --event 8:6:stage-e --data 5:stage-f
verdicts "data that is not what its digest hashes: FAIL" "FAIL stage-events" \
	"stage stage-5: the sha256 digest of event 5 is not the hash of its data" "the sha384 digest of event 5"
capture stage-action-differs "${EVENTS[@]}" --event 8:5:stage-e --data 5:stage-f
verdicts "data of another type that is not what its digest hashes: FAIL" "FAIL stage-events" \
	"stage stage-5: the sha256 digest of event 5 is not the hash of its data"
capture stage-no-hash --alg sha256 --alg 0x00ff:32 "${EVENTS[@]}" --event 8:6:stage-e
verdicts "a bank with no hash to compare with: UNKNOWN" "UNKNOWN log-replay, UNKNOWN stage-events" \
	"no algorithm 0x00ff hash to compare event 5's data with"

# --- A list of stages that is unset or does not parse is UNKNOWN.
# stages <name> <substring> <line...>: checks the good log with these lines.
stages() {
	local name=$1 want=$2
	shift 2
	printf '%s\n' "$@" >"$D/stages.txt"
	verdicts "$name: UNKNOWN" "UNKNOWN stage-events" "$want"
}
capture stage-list "${EVENTS[@]}"
A='a|event|0|0x80000008|stage-a|G'
stages "an unset stage" "does not say yet which event measures: b, c" "$A" 'b|event|unset|unset|unset|G' 'c|event|unset|unset|unset|G'
stages "a list with no event stage" "no stage of class event" 'n|named|-|-|a reason|G' 'i|ima-list|-|-|-|G'
stages "a list of comments" "stages.txt holds no stage" '# a comment' ''
stages "a duplicate id" "stages.txt:3: stage a is already on line 2" '# a comment' "$A" 'a|named|-|-|a reason|G'
stages "two stages for one event" "stages.txt:2: stage b expects the same event as line 1" "$A" "b${A#a}"
stages "an unknown class" "stages.txt:2: the class is none of named, event, ima-list" "$A" 'b|measured|-|-|-|G'
stages "five cells" "stages.txt:1: 5 cells" 'a|event|0|0x80000008|stage-a'
stages "seven cells" "stages.txt:1: 7 cells" "$A|x"
stages "an empty cell" "stages.txt:1: a cell is empty" 'a|event|0|0x80000008||G'
stages "a space around a cell" "stages.txt:1: a cell is empty or has a space" 'a |event|0|0x80000008|stage-a|G'
stages "a carriage return" "stages.txt:1: a character that is not printable" "$A"$'\r'
stages "an id in capitals" "stages.txt:1: the id is not" "A${A#a}"
stages "a stage that is partly unset" "stages.txt:1: only some" 'a|event|0|0x80000008|unset|G'
stages "PCR 24" "stages.txt:1: the PCR is not" 'a|event|24|0x80000008|stage-a|G'
stages "a decimal event type" "stages.txt:1: the event type is not" 'a|event|0|13|stage-a|G'
stages "an EV_NO_ACTION stage" "stages.txt:1: the event type is EV_NO_ACTION" 'a|event|0|0x00000003|stage-a|G'
stages "a named stage with a PCR" "stages.txt:1: a stage of class named has a dash" 'a|named|0|-|a reason|G'
stages "a named stage with no reason" "stages.txt:1: a named stage gives no reason" 'a|named|-|-|-|G'
stages "an IMA stage with a match text" "stages.txt:1: a stage of class ima-list" 'a|ima-list|-|-|x|G'
stages "a list that is not ASCII" "stages.txt is not ASCII text" "$A"$'\xc3\xa9'
printf '%s' "$A" >"$D/stages.txt"
verdicts "a list cut before its last newline: UNKNOWN" "UNKNOWN stage-events" "truncated"
rm "$D/stages.txt"
verdicts "a missing list: UNKNOWN" "UNKNOWN stage-events" "stages.txt is missing"
run "${CHECK[@]}" "$GOOD"
check "the repository's list is the default and stays UNKNOWN until the chain is built" 1 "PASS log-replay:" \
	"UNKNOWN stage-events: stages.txt does not say yet which event measures: kernel, command-line, initrd"

# --- The repository's lines of the firmware TPM application and of the stages SPL measures.
SPL_EVENTS=(--event 0:0x00000001:SECURE_RT_EL3 --event 0:0x00000001:SECURE_RT_EL1_OPTEE --event 0:0x00000001:BL_33)
# spl_stages: gives D those four lines of the repository's list.
spl_stages() {
	local line n=0
	: >"$D/stages.txt"
	while IFS= read -r line; do
		case $line in
		"bl31|"* | "op-tee|"* | "ftpm-ta|"* | "u-boot|"*)
			printf '%s\n' "$line" >>"$D/stages.txt"
			n=$((n + 1))
			;;
		esac
	done <"$ROOT/measured-boot/stages.txt"
	[ "$n" -eq 4 ] || fail "spl_stages: $n lines, want 4"
}
capture ftpm-ta-named "${SPL_EVENTS[@]}"
spl_stages
verdicts "no event for the firmware TPM application: PASS" "" "each of the 3 event stages of stages.txt has one event"
capture ftpm-ta-event "${SPL_EVENTS[@]}" --event 0:0x00000001:FTPM_TA
spl_stages
verdicts "an event for the firmware TPM application: FAIL" "FAIL stage-events" \
	"stage-events: event 4 (PCR 0, type 0x00000001) belongs to no stage"

# --- gaps: the repository's list, the stage sections and the stage table.
run "${CHECK[@]}" gaps
check "gaps: the repository's list and its two pages agree" 0 "PASS gaps: the 13 stages of stages.txt"
PAGE=docs/ftpm/measured-boot.md
DESIGN=docs/measured-boot-chain/README.md
LIST=measured-boot/stages.txt
# tree <name>: a copy of the script and of the files gaps reads; its path is in D.
tree() {
	local f
	D="$TMP_ROOT/$1"
	for f in scripts/measured-boot-check.py "$PAGE" "$DESIGN" "$LIST"; do
		mkdir -p "$D/$(dirname "$f")"
		cp "$ROOT/$f" "$D/$f"
	done
}
# swap <file> <old> <new>: replaces the one occurrence of a text in a file of D.
swap() {
	python3 -I -c 'import sys
p, old, new = sys.argv[1:]
t = open(p, encoding="utf-8").read()
assert t.count(old) == 1, (t.count(old), old)
open(p, "w", encoding="utf-8").write(t.replace(old, new))' "$D/$1" "$2" "$3" || fail "swap $1: $2"
}
# gaps <name> <status> <substring...>: runs gaps in D.
gaps() {
	local name=$1 rc=1
	[ "$2" != PASS ] || rc=0
	run python3 -I "$D/scripts/measured-boot-check.py" gaps
	check "gaps: $name: $2" "$rc" "$2 gaps:" "${@:3}"
}
NL=$'\n'
tree gaps-section; swap "$PAGE" "## Summary" "## U-Boot falcon mode$NL$NL## Summary"
gaps "a section no stage names" FAIL "no stage names the section 'U-Boot falcon mode'"
tree gaps-fence; swap "$PAGE" "## Summary" "\`\`\`text$NL## not a heading$NL\`\`\`$NL$NL## Summary"
gaps "a heading in a code fence is not a section" PASS
swap "$PAGE" "## not a heading$NL\`\`\`" "## not a heading"
gaps "a code fence that does not end" UNKNOWN "a code fence that does not end"
tree gaps-section-renamed; swap "$PAGE" "## U-Boot SPL" "## U-Boot first stage"
gaps "a section renamed" FAIL "no stage names the section 'U-Boot first stage'" "has no stage section 'U-Boot SPL'"
tree gaps-other-section; swap "$LIST" "|U-Boot SPL" "|Summary"
gaps "a stage that names a section about no stage" FAIL "no stage section 'Summary'" "names the section 'U-Boot SPL'"
tree gaps-row-added; swap "$DESIGN" "| Secure monitor (TF-A BL31) |" "| U-Boot SPL | nothing | named | - |$NL| Secure monitor (TF-A BL31) |"
gaps "a row added to the stage table" FAIL "knows no row 'U-Boot SPL'"
tree gaps-row-renamed; swap "$DESIGN" "| Cortex-M7 image |" "| Cortex-M7 firmware |"
gaps "a row renamed" FAIL "knows no row 'Cortex-M7 firmware'" "has no row 'Cortex-M7 image'"
tree gaps-row-missing; swap "$DESIGN" "$NL| First boot loader (U-Boot SPL) |" "$NL$NL| First boot loader (U-Boot SPL) |"
gaps "a stage table cut in two" UNKNOWN "the section has 2 tables"
python3 -I - "$D/$DESIGN" <<'EOF'
import sys
from pathlib import Path
page = Path(sys.argv[1])
lines = page.read_text().replace("\n\n| First boot loader", "\n| First boot loader").splitlines(True)
page.write_text("".join(line for line in lines if not line.startswith("| First boot loader (U-Boot SPL) |")))
EOF
gaps "no row for U-Boot SPL" FAIL "the stage table has no row 'First boot loader (U-Boot SPL)'"
tree gaps-row-twice; swap "$DESIGN" "| Cortex-M7 image |" "| System Manager |"
gaps "a row given twice" FAIL "the row 'System Manager' twice"
tree gaps-no-table; swap "$DESIGN" "## Stage table" "## Stages"
gaps "no stage table" UNKNOWN "0 sections named Stage table"
tree gaps-table-head; swap "$DESIGN" "| Stage | Measured by |" "| Name | Measured by |"
gaps "a stage table with another first column" UNKNOWN "no rows under a column named Stage"
tree gaps-id; swap "$LIST" "${NL}kernel|" "${NL}linux|"
gaps "a stage renamed" FAIL "has a stage linux that the stage table does not have" "has no stage kernel"
tree gaps-spl; swap "$LIST" "${NL}u-boot-spl|" "$NL#u-boot-spl|"
gaps "no line for U-Boot SPL" FAIL "has no stage u-boot-spl"
tree gaps-list; swap "$LIST" "bl31|event" "bl31|measured"
gaps "a list that does not parse" UNKNOWN "the class is none of"
rm "$D/$LIST"
gaps "a missing list" UNKNOWN "stages.txt is missing"
tree gaps-no-page; rm "$D/$PAGE"
gaps "a missing page" UNKNOWN "measured-boot.md is missing"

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
        return check.main(["--stages", str(work / "stages.txt"), str(work)])

# openssl judges none of the log: a stand-in that accepts keeps this sweep short.
openssl_verify = check.openssl_verify
check.openssl_verify = lambda *_: True
assert rc(log) == 0
bad = [n for n in range(len(log)) if rc(log[:n]) != 1]
for n in range(len(log)):
    if rc(log[:n] + bytes([log[n] ^ 0xFF]) + log[n + 1:]) not in (0, 1):
        bad.append(-n)

# The quote's files and the list of stages: every cut is refused even when openssl would accept, and
# every altered byte of the message with the real openssl. The last byte of
# quote-key.pem is a newline that no check needs.
rc(log)
for name, spare in (("quote.msg", 0), ("quote.sig", 0), ("quote-key.pem", 1), ("nonce.bin", 0),
                    ("stages.txt", 0)):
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
check "no argument: a usage error" 2 "usage: measured-boot-check [--stages FILE] CAPTURE_DIR"
run "${CHECK[@]}" "$GOOD" "$GOOD"
check "two directories: a usage error" 2 "give one capture directory"
run "${CHECK[@]}" --stage "$GOOD"
check "an unknown option: a usage error" 2 "unknown option --stage"
run "${CHECK[@]}" "$GOOD" --stages
check "--stages without a file: a usage error" 2 "--stages needs a file"
run "${CHECK[@]}" gaps "$GOOD"
check "gaps with an argument: a usage error" 2 "gaps takes no argument"
run "${CHECK[@]}" "$TMP_ROOT/none"
check "no such directory: a usage error" 2 "is not a directory"

finish
