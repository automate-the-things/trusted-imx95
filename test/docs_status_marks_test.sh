#!/usr/bin/env bash
# A design note that says a fact is not confirmed, or that a design is only
# proposed, must keep saying so until the fact is confirmed or the design is
# decided. This test pins those marks in the notes whose rewrite dropped them,
# so a later edit cannot turn an unconfirmed claim or a proposal into a fact.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# flat FILE: the file on one line, one space between words (the notes wrap).
flat() { tr -s '[:space:]' ' ' <"$ROOT/$1"; }

# marks FILE TEXT...: each TEXT is in FILE.
marks() {
	local file=$1 body want
	shift
	body=$(flat "$file")
	for want in "$@"; do
		expect "$file keeps: $want" test "${body/"$want"/}" != "$body"
	done
}

marks docs/hsm-self-defence/a55-self-defence-design.md \
	"it is designed, as a proposal, in the" \
	"Which watchdog the i.MX 95 uses in the tree is not confirmed" \
	"whether the list was altered by a compromised kernel; not confirmed from source" \
	"the last four are general kernel knowledge and **not confirmed** for this kernel" \
	"The kernel's BBSM tamper code is wired for the i.MX 93 only" \
	"Whether any i.MX 95 tamper source reaches the A55 at all is **not confirmed**" \
	"and that mapping is **not confirmed**" \
	"the value for this board is **unconfirmed**" \
	"where this board's SM stores the record is **unconfirmed**" \
	"Whether this board's SM configuration has those reactions is **unconfirmed**" \
	"The notification path for Linux and for the M7 is partly **unconfirmed**" \
	"Whether the non-secure A55 agent may read it on this board is **unconfirmed**" \
	"Which rung applies to which input is not decided" \
	"Each is a provisional default, not a decision." \
	"a fact an answer rests on that is marked **unconfirmed** or not confirmed stays so." \
	"its read grant is **unconfirmed**" \
	"the dm-verity, lockdown, audit and IMA rows are not confirmed"

marks docs/hsm-self-defence/a55-tamper-response-design.md \
	"Status: design note, **proposed, pending owner approval** (issue #26)" \
	"message contract is **proposed**, not decided" \
	"versioned record. **Proposed.** Version 1" \
	"Status: **proposed, pending owner approval**. Portable C99" \
	"Question 6 has no recommendation and stays open."

expect "the enclave-access recipe summary stays proposed, pending owner approval" \
	grep -qF 'reserving the enclave node for xkmsd (proposed, pending owner approval)"' "$ROOT/platform-image/recipes-security/enclave-access/enclave-access.bb"

# Negative: the check notices a dropped mark (run on a scratch copy).
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/docs"
sed 's/ and that mapping is \*\*not confirmed\*\*//' \
	"$ROOT/docs/hsm-self-defence/a55-self-defence-design.md" >"$scratch/docs/n.md"
body=$(tr -s '[:space:]' ' ' <"$scratch/docs/n.md")
want="and that mapping is **not confirmed**"
# The edit must have removed something: a copy equal to the page would pass the
# next line only because the mark was already missing.
expect "negative: the edit changed the copy" \
	test "$(tr -s '[:space:]' ' ' <"$ROOT/docs/hsm-self-defence/a55-self-defence-design.md")" != "$body"
expect "negative: a dropped 'not confirmed' mark is noticed" test "${body/"$want"/}" == "$body"

finish
