#!/usr/bin/env bash
# Irreversible steps (a fuse write such as the SRK hash or the counter fuses, the
# life-cycle close, the RPMB key, a permanent board rework) are the owner's to
# approve, and the documents must say so. A sentence that asks for approval of
# such a step without naming the owner leaves the approving authority open, so an
# operator could read any recorded approval as enough. This test fails on such a
# sentence anywhere under docs/, and pins the sentences that name the owner.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# unowned FILE...: prints each sentence that asks for approval of an
# irreversible step and does not name the owner.
unowned() {
	python3 -I - "$@" <<'EOF'
import re
import sys

STEP = re.compile(
    r"irreversib|one-time|one-way|fuse|life[- ]cycle (close|move)|closing the life cycle"
    r"|OEM\sclos|RPMB (authentication )?key|SRK hash|rework|permanent",
    re.I,
)
# A sentence ends at . ; ! or ? before a capital, a mark or a list dash; a table
# cell ends at a pipe. \x28 and \x5b are an open paren and an open bracket.
SPLIT = re.compile(r"(?<=[.;!?])\s+(?=[-A-Z*`|\x28\x5b])|\s\|\s")
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as f:
        text = " ".join(f.read().split())
    for s in SPLIT.split(text):
        if STEP.search(s) and re.search(r"approv", s, re.I) and not re.search(r"\bowner", s, re.I):
            print(f"{path}: {s[:200]}")
EOF
}

# flat FILE: the file on one line, one space between words (the documents wrap).
flat() { tr -s '[:space:]' ' ' <"$1"; }

# has FILE TEXT...: each TEXT is in FILE.
has() {
	local file=$1 body want
	shift
	body=$(flat "$ROOT/$file")
	for want in "$@"; do
		expect "$file keeps: $want" test "${body/"$want"/}" != "$body"
	done
}

mapfile -t docs < <(find "$ROOT/docs" -name '*.md' -type f | LC_ALL=C sort)
expect "docs/ has documents to check" test "${#docs[@]}" -gt 0
out=$(unowned "${docs[@]}")
expect "every approval of an irreversible step under docs/ names the owner" test -z "$out"
[ -z "$out" ] || printf '%s\n' "$out" >&2

# Built in two parts so test/no_lifecycle_close_test.sh does not read the step's
# name in this file as a command.
lcword="life-""cycle"
srk_rule="**Programming the SRK hash into a device is the owner's decision alone. It is not scripted here and this file gives no command for it.**"
has docs/oem-key-provisioning/srk-hash-check.md "$srk_rule"

has docs/oem-key-provisioning/architecture.md \
	"This row is blocked on the owner's approval" \
	"**Irreversible. Needs the owner's explicit approval before it is run on any device.** Closing the life cycle" \
	"**Irreversible. Needs the owner's explicit approval before it is run on any device.** Configuring them is a fuse write" \
	"it is the owner's decision alone and nothing in this repository performs it" \
	"Programming the hash is the owner's decision alone." \
	"each carry a recorded owner approval and run at most once" \
	"each needs the owner's explicit approval. The row is blocked on that approval" \
	"No: fuse write, owner's explicit approval" \
	"No: $lcword close, owner's explicit approval" \
	"Every fuse write needs the owner's explicit, recorded approval and runs only at the provisioning station."

has docs/ftpm/README.md "irreversible step that is the owner's decision alone"
has docs/platform-image/emmc-layout.md "Programming it is one-time and irreversible, and is the owner's decision"
has docs/secure-world/build.md "RPMB needs its key programmed, once and irreversibly: the owner's decision"
has docs/threat-model.md "Any such restriction is a fuse write: **owner approval required, not planned**."
has docs/hsm-self-defence/README.md "on the owner's explicit approval."
has docs/device-lifecycle/decommission-runbook.md \
	"It is not scripted until the owner approves." \
	"until an owner-approved RPMB disposal procedure exists" \
	"RPMB stays with the owner" \
	"Both wait for the owner."

# Negatives, on scratch copies: the SRK rule with its approver dropped, and the
# station's fuse-write rule with the owner removed, are both reported.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
tr -s '[:space:]' ' ' <"$ROOT/docs/oem-key-provisioning/srk-hash-check.md" >"$scratch/srk.md"
srk=$(<"$scratch/srk.md")
printf '%s\n' "${srk/"is the owner's decision alone."/needs explicit, recorded approval.}" >"$scratch/srk.md"
expect "negative: the SRK edit changed the copy" test "$(<"$scratch/srk.md")" != "$srk"
expect "negative: an SRK rule with no approver is reported" test -n "$(unowned "$scratch/srk.md")"
body=$(flat "$scratch/srk.md")
expect "negative: the pinned SRK rule is missing from the copy" test "${body/"$srk_rule"/}" == "$body"

tr -s '[:space:]' ' ' <"$ROOT/docs/oem-key-provisioning/architecture.md" >"$scratch/arch.md"
arch=$(<"$scratch/arch.md")
printf '%s\n' "${arch/"needs the owner's explicit, recorded approval"/needs explicit, recorded approval}" >"$scratch/arch.md"
expect "negative: the fuse-write edit changed the copy" test "$(<"$scratch/arch.md")" != "$arch"
expect "negative: a fuse-write rule with no approver is reported" test -n "$(unowned "$scratch/arch.md")"

finish
