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

# statuses PAGE PATH...: no sentence of the files at or under each PATH calls a
# requirement proposed that the requirement table of PAGE calls decided. Wrapped
# comment lines are joined first. A table that cannot be read fails, and so does
# a PATH with no file.
statuses() {
	python3 - "$@" <<'EOF'
import os, re, sys

def cells(line):
    return [c.strip() for c in re.split(r"(?<!\\)\|", line.strip())[1:-1]]

def table(page):
    lines = iter(open(page, encoding="utf-8").read().splitlines())
    for line in lines:
        head = cells(line)
        if head[:2] == ["#", "Requirement"] and "Status" in head:
            break
    else:
        sys.exit(f"{page}: no requirement table with a Status column")
    next(lines, None)
    found = {}
    for line in lines:
        if not line.startswith("|"):
            break
        row = cells(line)
        if len(row) != len(head) or not re.fullmatch(r"R[0-9]+", row[0]):
            sys.exit(f"{page}: a row of the requirement table cannot be read: {line[:60]}")
        status = row[head.index("Status")]
        if status != "decided" and not status.startswith("proposed"):
            sys.exit(f"{page}: {row[0]} has the unknown status '{status}'")
        found[row[0]] = status
    if not found:
        sys.exit(f"{page}: the requirement table holds no requirement")
    return found

def sentences(text):
    blocks, comment, joined = [], None, False
    for line in text.splitlines():
        note = re.match(r"\s*[#;]+(.*)", line)
        if note and not note.group(1).strip():
            comment = None
        elif note and comment is not None:
            blocks[-1] += " " + note.group(1)
        elif note:
            blocks.append(note.group(1))
            comment = True
        else:
            if joined:
                blocks[-1] += " " + line
            else:
                blocks.append(line)
            comment = None
        joined = not note and line.endswith("\\")
    for block in blocks:
        flat = " ".join(block.split())
        yield from re.split(r"(?:(?<=[.!?])|(?<=[.!?]\)))\s+(?=[A-Z(\[])", flat)

status = table(sys.argv[1])
faults = []
for path in sys.argv[2:]:
    files = [path] if os.path.isfile(path) else [os.path.join(d, n) for d, _, names in os.walk(path) for n in names]
    if not files:
        sys.exit(f"{path}: no file to read")
    for file in sorted(files):
        for sentence in sentences(open(file, encoding="utf-8").read()):
            if re.search(r"(?<!no longer )\bpropos(?:ed|al)\b", sentence, re.I):
                for name in re.findall(r"\bR[0-9]+\b", sentence):
                    if status.get(name) == "decided":
                        faults.append(f"{file}: {name} is decided, not proposed: {sentence}")
print("\n".join(faults))
sys.exit(bool(faults))
EOF
}

page=$ROOT/docs/hsm-device-protocol/xkmsd-node.md
recipes=$ROOT/platform-image/recipes-security
run statuses "$page" "$recipes/enclave-access" "$recipes/gbe-network" "$recipes/xkmsd"
check "the files of the xkmsd node's recipes call no decided requirement proposed" 0

copy=$(reversed "$recipes/enclave-access/enclave-access.bb" "\(R6, the owner's decision\)" '(R6, proposed)')
run statuses "$page" "$copy"
check "negative: the enclave-access summary with R6 proposed is noticed" 1 "R6 is decided, not proposed: SUMMARY = "

copy=$(reversed "$recipes/gbe-network/gbe-network.bb" "\(R7, the owner's decision\)" '(R7, proposed)')
run statuses "$page" "$copy"
check "negative: the gbe-network summary with R7 proposed is noticed" 1 "R7 is decided, not proposed: SUMMARY = "

copy=$TMP_ROOT/one-sentence.conf
cat >"$copy" <<'EOF'
# Drop-in for xkmsd.service: the enclave node is reserved for the unit, and
# xkmsd stops when the node goes (Requirement R6, the owner's decision; R11, proposed,
# pending owner approval). The udev rule tags the node for systemd.
[Unit]
EOF
run statuses "$page" "$copy"
check "negative: the drop-in's comment with R6 and R11 in one sentence is noticed" 1 "R6 is decided, not proposed: Drop-in"

copy=$TMP_ROOT/wrapped.conf
printf '%s\n' '# The mode of the node is Requirement R6,' '# proposed, pending owner approval.' >"$copy"
run statuses "$page" "$copy"
check "negative: R6 and proposed on two comment lines are noticed" 1 "R6 is decided, not proposed"

copy=$TMP_ROOT/open.conf
printf '%s\n' '# The stop is Requirement R11,' '# proposed, pending owner approval.' >"$copy"
run statuses "$page" "$copy"
check "a sentence that calls only R11 proposed passes" 0

copy=$(reversed "$page" '(?m)^\| R[0-9]+ \|.*\n' '')
run statuses "$copy" "$recipes/enclave-access"
check "negative: a table with no requirement is noticed" 1 "the requirement table holds no requirement"

copy=$(reversed "$page" '\| Status \|' '| State |')
run statuses "$copy" "$recipes/enclave-access"
check "negative: a table with no Status column is noticed" 1 "no requirement table with a Status column"

finish
