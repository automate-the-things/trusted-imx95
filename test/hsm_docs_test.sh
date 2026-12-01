#!/usr/bin/env bash
# Offline structure test for the docs/hsm-self-defence/ design notes (issue #26).
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# ---- Block 2: docs/hsm-self-defence/a55-self-defence-design.md (issue #26) ----
DESIGN_REL=docs/hsm-self-defence/a55-self-defence-design.md

d_headings() {
	local h
	grep -q '^\(## \)\?Scope' "$1" || echo "missing Scope"
	for h in "## Principle: the A55 is a witness" "## Inputs the A55 can use" \
		"## What the A55 cannot do" "## What the SM and M7 carry" \
		"## Response ladder (provisional)" "## Provisional defaults" \
		"## Board validation list" "## Open questions"; do
		grep -qxF "$h" "$1" || echo "missing heading $h"
	done
}

d_words() {
	grep -qi 'provisional' "$1" || echo "no provisional"
	grep -q '^>' "$1" && echo "quoted block"
	grep -qi 'closes' "$1" && echo "claims Closes"
	local q r
	q=$(grep -cE '^[0-9]+\. \*\*' "$1")
	r=$(grep -c '^   Recommendation:' "$1")
	[ "$q" -gt 0 ] && [ "$q" = "$r" ] || echo "questions $q, recommendations $r"
}

# The notes stand alone: no survey finding id and no link to a survey.
d_ids() {
	grep -qE '\b(a55|tamper|fault-sca) F[0-9]+\b' "$1" && echo "survey finding id"
	grep -qE '[a-z0-9-]+-survey\.md' "$1" && echo "survey link"
}

d_links() {
	local t dir
	dir=$(dirname "$1")
	grep -oE '\]\([^)]+\)' "$1" | sed 's/^](//; s/)$//; s/#.*//' | sort -u | while read -r t; do
		case "$t" in "" | http*) continue ;; esac
		[ -e "$dir/$t" ] || echo "broken link $t"
	done
}

d_private() {
	grep -qE '/home/|\b[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\b' "$1" && echo "host, IP or /home path"
}

d_all() {
	{ d_headings "$1"; d_words "$1"; d_ids "$1"; d_links "$1"; d_private "$1"; } 2>&1
}

DESIGN="$ROOT/$DESIGN_REL"
if [ -f "$DESIGN" ]; then pass "design note exists"; else fail "design note exists"; finish; fi

OUT=$(d_all "$DESIGN")
if [ -z "$OUT" ]; then pass "design note structure"; else fail "design note structure: $OUT"; fi

# Negative: drop the first Recommendation line on a temp copy, the checker must fail.
TMPD=$(mktemp -d)
awk '/^   Recommendation:/ && !d { d=1; next } { print }' "$DESIGN" >"$TMPD/neg.md"
NEG=$(d_words "$TMPD/neg.md")
if [ -n "$NEG" ]; then pass "negative: missing Recommendation detected"; else fail "negative: missing Recommendation detected"; fi
rm -rf "$TMPD"

# ---- Block 3: docs/hsm-self-defence/a55-tamper-response-design.md (issue #26) ----
TR_REL=docs/hsm-self-defence/a55-tamper-response-design.md

e_headings() {
	local h
	for h in "## Scope" "## Who does what on a tamper event" \
		"## Candidate channels from the M7, through the SM, to the A55" \
		"## The tamper-event message contract" "### Test vectors" \
		"## The service's state machine" \
		"## What a compromised A55 can and cannot do to this path" \
		"## Board validation list" "## Open questions"; do
		grep -qxF "$h" "$1" || echo "missing heading $h"
	done
}

# Every event code in the event-code table has a V vector, every reject name in
# the validation table has an R vector.
e_vectors() {
	local n codes=0
	# A backtick in the pattern is matched with a dot, to keep it out of quotes.
	while read -r n; do
		codes=$((codes + 1))
		grep -qE "^\| V[0-9]+ \| $n \| " "$1" || echo "event code $n has no test vector"
	done < <(grep -oE '^\| .0x[0-9a-f]+. \| [A-Z_]+ \|' "$1" | grep -oE '[A-Z_]{3,}')
	while read -r n; do
		grep -qE "^\| R[0-9]+ \| $n \| " "$1" || echo "reject $n has no test vector"
	done < <(grep -oE '^\| [0-9]+ \| [a-z-]+ \|' "$1" | grep -oE '[a-z]+(-[a-z]+)*')
	[ "$codes" -ge 5 ] || echo "fewer than 5 event codes"
}

e_all() {
	{ e_headings "$1"; e_vectors "$1"; d_words "$1"; d_ids "$1"; d_links "$1"; d_private "$1"; } 2>&1
}

TR="$ROOT/$TR_REL"
if [ -f "$TR" ]; then pass "tamper-response note exists"; else fail "tamper-response note exists"; finish; fi

OUT=$(e_all "$TR")
if [ -z "$OUT" ]; then pass "tamper-response note structure"; else fail "tamper-response note structure: $OUT"; fi

if grep -q 'a55-tamper-response-design.md' "$ROOT/$DESIGN_REL"; then
	pass "design note links the tamper-response note"
else
	fail "design note links the tamper-response note"
fi

# Negative: drop one heading, then one test vector row, on temp copies.
TMPD=$(mktemp -d)
awk '$0 != "## The service'"'"'s state machine"' "$TR" >"$TMPD/neg1.md"
NEG=$(e_headings "$TMPD/neg1.md")
if [ -n "$NEG" ]; then pass "negative: missing tamper-response heading detected"; else fail "negative: missing tamper-response heading detected"; fi
awk '/^\| V3 \|/ { next } { print }' "$TR" >"$TMPD/neg2.md"
NEG=$(e_vectors "$TMPD/neg2.md")
if [ -n "$NEG" ]; then pass "negative: missing event-code vector detected"; else fail "negative: missing event-code vector detected"; fi
awk '/^\| R7 \|/ { next } { print }' "$TR" >"$TMPD/neg3.md"
NEG=$(e_vectors "$TMPD/neg3.md")
if [ -n "$NEG" ]; then pass "negative: missing reject vector detected"; else fail "negative: missing reject vector detected"; fi
rm -rf "$TMPD"

finish
