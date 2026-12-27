#!/usr/bin/env bash
# A design note that says a fact is not confirmed, or that a design is only
# proposed, must keep saying so until the fact is confirmed or the design is
# decided. This test looks for each mark by its key terms in one sentence or
# table row, so a rewording passes and an edit that turns an unconfirmed claim
# or a proposal into a fact fails. Each mark is also tried on a scratch copy
# that reverses it.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# says FILE TERM...: one sentence or table row of FILE holds every TERM, a
# Python regex. Emphasis, code marks and line wraps do not count. With
# UNIT=paragraph the terms may be spread over one paragraph.
says() {
	python3 - "$@" <<'EOF'
import os, re, sys
whole = os.environ.get("UNIT") == "paragraph"
text = re.sub(r"[*`]", "", open(sys.argv[1], encoding="utf-8").read())
units = []
for block in re.split(r"\n\s*\n|\n(?=\s*(?:[-|#>]|[0-9]+\. |[A-Z]+ = ))", text):
    flat = " ".join(block.split())
    units += [flat] if whole or flat.startswith("|") else re.split(r"(?:(?<=[.!?])|(?<=[.!?]\)))\s+(?=[A-Z(\[])", flat)
sys.exit(not any(all(re.search(t, u) for t in sys.argv[2:]) for u in units))
EOF
}

# reversed FILE MARK WORD: a scratch copy of FILE with every MARK now WORD.
reversed() {
	local out
	out=$(mktemp "$TMP_ROOT/page.XXXXXX")
	python3 - "$1" "$2" "$3" >"$out" <<'EOF'
import re, sys
sys.stdout.write(re.sub(sys.argv[2], sys.argv[3], open(sys.argv[1], encoding="utf-8").read()))
EOF
	echo "$out"
}

# mark NAME FILE MARK WORD TERM...: FILE says TERM... with MARK in the same
# sentence, and the copy that says WORD for MARK does not.
mark() {
	local name=$1 file=$ROOT/$2 mark=$3 word=$4 copy
	shift 4
	expect "$name" says "$file" "$mark" "$@"
	copy=$(reversed "$file" "$mark" "$word")
	expect "negative: $name: the copy still has the sentence" says "$copy" "$word" "$@"
	run says "$copy" "$mark" "$@"
	check "negative: $name: '$word' instead is noticed" 1
}

UNCONFIRMED='(?<!no longer )(?:\bnot(?: yet)?\s+confirmed|\bunconfirmed)'
PROPOSED='(?<!no longer )\b[Pp]ropos(?:ed|al)\b'
note=docs/hsm-self-defence/a55-self-defence-design.md
unconfirmed() { mark "$1 stays unconfirmed" "$note" "$UNCONFIRMED" confirmed "${@:2}"; }

unconfirmed "whether a compromised kernel altered the IMA list" 'IMA' 'list' 'compromised kernel'
unconfirmed "the general kernel knowledge in the inputs table" 'kernel knowledge'
unconfirmed "whether a tamper source reaches the A55" 'tamper source' 'A55'
unconfirmed "the mapping of the SM's faults to a reset reason" 'reset reason' 'mapping' '[Dd]ebug-activation'
unconfirmed "the value for this board" 'value' 'this board'
unconfirmed "where the SM stores the reset record" 'SM' 'stores?' 'record'
unconfirmed "whether this board's SM has the watchdog reactions" 'SM' 'this board' 'reactions?'
unconfirmed "the notification path" 'notification path' 'M7'
unconfirmed "whether the non-secure A55 agent may read the reason" 'non-secure' 'A55' 'read'
unconfirmed "the M7's read grant" 'read grant'
unconfirmed "the dm-verity, lockdown, audit and IMA rows" 'dm-verity' 'lockdown' 'audit' 'IMA'
unconfirmed "a fact an answer rests on" '\bfact\b' 'stays?|remains?'
mark "the kernel's BBSM tamper code is for the i.MX 93 only" "$note" '\bonly\b' also 'BBSM' 'i\.MX 93'
mark "the A55's reaction to the M7's event is a proposal" "$note" "$PROPOSED" decided 'tamper-response note'

note=docs/hsm-self-defence/a55-tamper-response-design.md
mark "the tamper-response note is proposed" "$note" "$PROPOSED" decided 'Status:' 'design note'
mark "the message contract is proposed" "$note" "$PROPOSED" decided 'message contract'
UNIT=paragraph mark "the message's versioned record is proposed" "$note" "$PROPOSED" decided 'versioned record'
UNIT=paragraph mark "the A55 parser is built to a proposal" "$note" "$PROPOSED" decided 'Portable C99' 'host-tested'
mark "question 6 stays open" "$note" '\bopen\b' answered '[Qq]uestion 6'

# Requirement R6 is the owner's decision, and the production image installs its recipe
# (platform-image/recipes-core/images/trusted-imx95-image.bb).
recipe=platform-image/recipes-security/enclave-access/enclave-access.bb
mark "the enclave-access recipe summary says that R6 is the owner's decision" \
	"$recipe" "\bowner's decision\b" proposed '^SUMMARY = ' '\bR6\b'
run says "$ROOT/$recipe" "$PROPOSED" '^SUMMARY = '
check "the enclave-access recipe summary does not say proposed" 1

finish
