#!/usr/bin/env bash
# test/tamper_event_vectors_check_test.sh: scripts/tamper-event-vectors-check.py,
# the oracle for the tamper-event contract's test vectors (issue #362), on the
# real design note, header and source, then on copies mutated at run time.
# Offline, no compiler, nothing written outside the temp dir.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

chk=$ROOT/scripts/tamper-event-vectors-check.py
note=$ROOT/docs/hsm-self-defence/a55-tamper-response-design.md
hdr=$ROOT/hsm-self-defence/a55/tamper_event.h
src=$ROOT/hsm-self-defence/a55/tamper_event.c
t=$TMP_ROOT
command -v python3 >/dev/null || { fail "python3 is on PATH"; finish; }

# mut IN OUT OLD NEW [OLD NEW ...]: OUT is IN with each OLD, which must occur
# exactly once, replaced by NEW. NEW given as - deletes the whole line holding OLD.
mut() {
	python3 - "$@" <<'PY'
import sys
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
with open(src, encoding="utf-8") as f:
    text = f.read()
for old, new in zip(pairs[0::2], pairs[1::2]):
    if text.count(old) != 1:
        sys.exit(f"mut: '{old}' occurs {text.count(old)} times in {src}")
    if new == "-":
        lines = text.splitlines(keepends=True)
        text = "".join(l for l in lines if old not in l)
    else:
        text = text.replace(old, new)
with open(dst, "w", encoding="utf-8") as f:
    f.write(text)
PY
}

nofail() { # nofail NAME: the last run printed no FAIL line
	if [[ $OUT == *$'\n'"FAIL "* || $OUT == "FAIL "* ]]; then fail "$1" "a FAIL line: $OUT"; else pass "$1"; fi
}

# The real note, header and source.
run python3 "$chk" "$note" --header "$hdr" --source "$src"
check "real note, header and source: nothing fails" 0 \
	"OK vectors: 18 counted, V1 to V6 accepted and R1 to R12 rejected (Test vectors:" \
	"OK Fields: 9 fields contiguous from offset 0, 28 bytes, the record length" \
	"OK V6: code 0x0100 is unassigned (UNKNOWN_CODE), the unknown code row applies" \
	"OK R12: replay (Test vectors:" \
	"OK sequence V1 then V2 then V3: all accepted, last 3" \
	"OK sequence V2 then V1: V1 is replay" \
	"OK sequence V5 then V1: V1 is replay" \
	"OK header: TAMPER_EVENT_SIZE 28 is the note's record length (tamper_event.h:" \
	"OK source: reject name 'bad-sequence' (tamper_event.c:" \
	"INFO source: 'replay' is not a parser string; the note puts that check in the service (tamper_event.h:" \
	"INFO source: other name-like string literals: ok, unknown-status (tamper_event.c)" \
	", 0 fail, 2 info"
nofail "real note: no FAIL line"
run python3 "$chk" "$note"
check "real note alone: nothing fails, no parser lines" 0 "SUMMARY tamper-event-vectors: "
expect "real note alone: no header or source line" test "${OUT//header: /}" = "$OUT" -a "${OUT//source: /}" = "$OUT"

# Note mutations.
v2='00 00 00 00 00 00 d7 cb e1 2b`'
mut "$note" "$t/crc.md" "$v2" '00 00 00 00 00 00 d7 cb e1 2c`'
run python3 "$chk" "$t/crc.md"
check "note: a CRC byte changed in V2 fails V2" 1 "FAIL V2: result bad-crc, the note says accepted (Test vectors:"

mut "$note" "$t/r7.md" '| R7 | bad-source |' '| R7 | bad-crc |'
run python3 "$chk" "$t/r7.md"
check "note: R7 says bad-crc fails R7" 1 \
	"FAIL R7: result bad-source, the note says bad-crc; check 7 bad-source comes after check 6 bad-crc"

mut "$note" "$t/r5.md" '| R5 | bad-length |' '| R5 | bad-crc |'
run python3 "$chk" "$t/r5.md"
check "note: R5 labelled with a later check fails, naming the earlier one" 1 \
	"FAIL R5: result bad-length, the note says bad-crc; check 5 bad-length comes before check 6 bad-crc"

mut "$note" "$t/del.md" '| V3 | ZEROISATION_DONE |' -
run python3 "$chk" "$t/del.md"
check "note: a vector row removed fails the count line" 1 \
	"FAIL vectors: 17 counted, ids not consecutive: V ids [1, 2, 4, 5, 6], missing V3" \
	"FAIL vectors: no accepted vector for 0x0003" \
	"FAIL sequence V1 then V2 then V3: names a vector the tables lack"

mut "$note" "$t/v5.md" '| normal, last 5 |' '| quarantined, last 5 |'
run python3 "$chk" "$t/v5.md"
check "note: V5 says quarantined fails V5's state" 1 \
	"FAIL V5: state normal, last 5, the note says quarantined, last 5"

mut "$note" "$t/order.md" '| 10 | bad-sequence |' '| 10 | replay |' '| 11 | replay |' '| 11 | bad-sequence |'
run python3 "$chk" "$t/order.md"
check "note: bad-sequence and replay swapped fails R11, where the order matters" 1 \
	"FAIL R11: result replay, the note says bad-sequence; check 10 replay comes before check 11 bad-sequence" \
	"OK R12: replay" "OK R6: bad-crc"
mut "$note" "$t/order2.md" '| 6 | bad-crc |' '| 6 | bad-sequence |' '| 10 | bad-sequence |' '| 10 | bad-crc |'
run python3 "$chk" "$t/order2.md"
check "note: bad-crc and bad-sequence swapped fails R6" 1 \
	"FAIL R6: result bad-sequence, the note says bad-crc; check 6 bad-sequence comes before check 10 bad-crc" \
	"OK R11: bad-sequence"

mut "$note" "$t/head.md" '### Test vectors' '### Test vector list'
run python3 "$chk" "$t/head.md"
check "note: the Test vectors heading renamed fails naming the section" 1 \
	"FAIL section 'Test vectors' is missing (The tamper-event message contract:" \
	"FAIL vectors: not checked, the note's contract could not be read (note)"

mut "$note" "$t/gap.md" '| 20 | 4 | reserved |' '| 21 | 4 | reserved |'
run python3 "$chk" "$t/gap.md"
check "note: a gap in the Fields table fails" 1 \
	"FAIL Fields: not contiguous from offset 0: reserved at offset 21, expected 20"

# Header and source mutations.
mut "$hdr" "$t/size.h" '_SIZE 28u' '_SIZE 32u'
run python3 "$chk" "$note" --header "$t/size.h"
check "header: size 32 fails" 1 "FAIL header: TAMPER_EVENT_SIZE 32, the note's record length is 28 (size.h:"
mut "$hdr" "$t/code.h" 'TEST_EVENT = 0x00ff' 'TEST_EVENT = 0x00fe'
run python3 "$chk" "$note" --header "$t/code.h"
check "header: a code value changed fails" 1 \
	"FAIL header: event code 0x00ff (TEST_EVENT) has no enumerator in enum" \
	"FAIL header: TAMPER_TEST_EVENT = 0x00fe is not one of the note's event code values (code.h:"
mut "$src" "$t/name.c" '"bad-magic"' '"bad-magik"'
run python3 "$chk" "$note" --source "$t/name.c"
check "source: a misspelt reject string fails" 1 \
	"FAIL source: reject name 'bad-magic' has no string literal (name.c)" \
	"INFO source: other name-like string literals: bad-magik, ok, unknown-status (name.c)"

# Usage.
run python3 "$chk" "$t/absent.md"
check "a missing note exits 2" 2 "cannot read note"
run python3 "$chk" "$note" --bogus
check "an unknown option exits 2" 2 "unrecognized arguments: --bogus"
run python3 "$chk" "$note" --header "$t"
check "an unreadable --header exits 2" 2 "cannot read header"
run python3 "$chk"
check "no note exits 2" 2 "usage:"
run python3 "$chk" --help
check "--help exits 0" 0 "usage: tamper-event-vectors-check.py" "--header H" "Exit 0: nothing fails"

# The script stays outside make hsm-self-defence-check's scripts/ scan: none of
# its blocked strings, and a name that does not start with the row name.
run python3 - "$chk" <<'PY'
import os, re, sys
blocked = re.compile(r"tamper_event|quarantine|hsm-self-defence/(?!a55/(?:detector|reader))")
with open(sys.argv[1], encoding="utf-8") as f:
    text = f.read()
hits = [str(i + 1) for i, l in enumerate(text.splitlines()) if blocked.search(l)]
print("blocked lines: " + (", ".join(hits) or "none"))
name = os.path.basename(sys.argv[1])
print("name starts with the row name" if name.startswith("hsm-self-defence") else "name ok")
PY
check "the script carries no blocked string and has a name outside the row" 0 "blocked lines: none" "name ok"

finish
