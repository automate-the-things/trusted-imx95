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

# quoted_lines FILE: the notes stand alone, so every quoted line is reported except
# the status banner: line 3, after the title and a blank line, and its fixed second
# line on line 4. A page without the banner is reported too.
quoted_lines() {
	awk '
		NR == 1 { title = ($0 ~ /^# /) }
		NR == 2 { gap = (title && $0 == "") }
		NR == 3 && gap && /^> \*\*Status: (NORMATIVE|REFERENCE|PROPOSED)\*\* · Scope: .+ · Last verified: [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ { banner = 1; next }
		NR == 4 && banner && $0 == "> Conflicts with this document are defects. Fix them here first." { next }
		/^>/ { print "quoted block at line " NR }
		END { if (!banner) print "no status banner on line 3" }
	' "$1"
}

d_words() {
	grep -qi 'provisional' "$1" || echo "no provisional"
	quoted_lines "$1"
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

# Block 4: the A55 input-paths note.
IP_REL=docs/hsm-self-defence/a55-input-paths.md
IP="$ROOT/$IP_REL"
IP_HEADINGS=("## ELE counters" "## Watchdog boot status" "## Lockdown mode" "## dm-verity status and kernel log" "## Case-open switch" "## SM reset reason" "## What changes in the reader")
ip_headings() {
  local h
  for h in "${IP_HEADINGS[@]}"; do
    grep -qxF "$h" "$1" || echo "missing heading: $h"
  done
}
# Every input section (all but the last heading) has one Status line with an allowed value and cites the tag.
ip_sections() {
  awk '
    function flush() { if (name != "") { if (st != 1) print "bad status count: " name; if (!tag) print "no tag cited: " name } }
    /^## / { flush(); name = $0; st = 0; tag = 0; if ($0 == "## What changes in the reader") name = ""; next }
    name != "" && /^Status:/ { if ($0 == "Status: **confirmed from source**" || $0 == "Status: **not confirmed**") st++; else print "bad status: " name }
    name != "" && /lf-6\.18\.37-2\.1\.0/ { tag = 1 }
    END { flush() }
  ' "$1"
}
# The tag is cited once in the preamble and applies to every section.
ip_tag() { grep -q 'lf-6.18.37-2.1.0' "$1" || echo "tag not cited"; }
ip_words() {
  grep -inE '\b(shall|must|closes|fixes|resolves)\b' "$1" || true
  quoted_lines "$1"
}
ip_private() { grep -nE '/home/|[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' "$1" || true; }

if [ -f "$IP" ]; then pass "input-paths note exists"; else fail "input-paths note exists"; fi
OUT=$(ip_headings "$IP"); if [ -z "$OUT" ]; then pass "input-paths note has every input heading"; else fail "input-paths note has every input heading: $OUT"; fi
OUT=$(ip_sections "$IP"); if [ -z "$OUT" ]; then pass "every input section has one allowed status"; else fail "every input section has one allowed status: $OUT"; fi
OUT=$(ip_tag "$IP"); if [ -z "$OUT" ]; then pass "input-paths note cites the kernel tag"; else fail "input-paths note cites the kernel tag: $OUT"; fi
OUT=$(ip_words "$IP"); if [ -z "$OUT" ]; then pass "input-paths note avoids banned words and quote blocks"; else fail "input-paths note avoids banned words and quote blocks: $OUT"; fi
OUT=$(ip_private "$IP"); if [ -z "$OUT" ]; then pass "input-paths note has no private paths or addresses"; else fail "input-paths note has no private paths or addresses: $OUT"; fi
if grep -q 'a55-input-paths.md' "$ROOT/docs/hsm-self-defence/README.md"; then pass "README links the input-paths note"; else fail "README links the input-paths note"; fi

# Negative: a bad status value and a missing heading on temp copies.
TMPD=$(mktemp -d)
awk '$0 == "Status: **not confirmed**" && !done { print "Status: **maybe**"; done = 1; next } { print }' "$IP" >"$TMPD/ip1.md"
NEG=$(ip_sections "$TMPD/ip1.md")
if [ -n "$NEG" ]; then pass "negative: bad status value detected"; else fail "negative: bad status value detected"; fi
awk '$0 != "## Lockdown mode"' "$IP" >"$TMPD/ip2.md"
NEG=$(ip_headings "$TMPD/ip2.md")
if [ -n "$NEG" ]; then pass "negative: missing input heading detected"; else fail "negative: missing input heading detected"; fi
rm -rf "$TMPD"

# Block 5: the A55 notes state what is, not what a slice or a plan made. No slice,
# plan, board step or numbered open question, no "(done" mark, and no format version
# told as a past ("version 2 printed"), in any a55-*.md. Prints file:line:text for each hit.
A55_HISTORY_RE='(^|[^[:alnum:]])(slice|plan|open question) [0-9]+|(^|[^[:alnum:]])step b[0-9]+|\(done([^[:alnum:]]|$)|(^|[^[:alnum:]])version [0-9]+ (had|was|printed|wrote)([^[:alnum:]]|$)'
a55_history() { grep -H -n -i -E "$A55_HISTORY_RE" "$@" || true; }

OUT=$(cd "$ROOT" && a55_history docs/hsm-self-defence/a55-*.md)
if [ -z "$OUT" ]; then pass "a55 notes carry no slice, plan or step history"; else fail "a55 notes carry no slice, plan or step history: $OUT"; fi

# Negative: each kind of history sentence added to a temp copy is found, with its file and line.
TMPD=$(mktemp -d)
for s in "Slice 12 adds the reader." "This is plan 26 work." "Checked at step B4." \
	"That is open question 4." "The parser takes the word (done, slice 10)." "(Done)" \
	"Version 2 printed the state as a decimal."; do
	cp "$IP" "$TMPD/a55-neg.md"
	printf '%s\n' "$s" >>"$TMPD/a55-neg.md"
	n=$(grep -c '' "$TMPD/a55-neg.md")
	NEG=$(a55_history "$TMPD/a55-neg.md")
	case "$NEG" in
	"$TMPD/a55-neg.md:$n:"*) pass "negative: history wording detected: $s" ;;
	*) fail "negative: history wording detected: $s: got '$NEG'" ;;
	esac
done
rm -rf "$TMPD"

# Block 6: the status banner is the only quoted text a note may hold. Each case is a
# changed copy of each note, read by the checker that reads the note itself.
# quote_case NAME CHECKER FILE WANT: CHECKER's output on FILE holds WANT.
quote_case() {
	local out
	out=$("$2" "$3")
	if [[ $out == *"$4"* ]]; then pass "negative: $1"; else fail "negative: $1: got '$out'"; fi
}
TMPD=$(mktemp -d)
for entry in "d_words $DESIGN" "d_words $TR" "ip_words $IP"; do
	checker=${entry%% *}
	page=${entry#* }
	name=${page##*/}
	copy=$TMPD/$name

	awk 'NR != 4' "$page" >"$copy"
	OUT=$("$checker" "$copy")
	if [ -z "$OUT" ]; then pass "$name: a banner of one line passes"; else fail "$name: a banner of one line passes: $OUT"; fi

	{ cat "$page"; printf '\n%s\n' '> A pasted quote.'; } >"$copy"
	n=$(grep -c '' "$copy")
	quote_case "$name: a quote lower in the page is reported" "$checker" "$copy" "quoted block at line $n"
	{ cat "$page"; echo; sed -n 3p "$page"; } >"$copy"
	n=$(grep -c '' "$copy")
	quote_case "$name: a second banner is reported" "$checker" "$copy" "quoted block at line $n"
	awk '{ print } NR == 4 { print "> A pasted quote." }' "$page" >"$copy"
	quote_case "$name: a quote that extends the banner is reported" "$checker" "$copy" "quoted block at line 5"
	awk 'NR == 3 { print "> A pasted quote."; next } { print }' "$page" >"$copy"
	quote_case "$name: another quote in the banner's place is reported" "$checker" "$copy" "quoted block at line 3"
	awk 'NR == 4 { print "> A pasted quote."; next } { print }' "$page" >"$copy"
	quote_case "$name: another second line is reported" "$checker" "$copy" "quoted block at line 4"
	awk '{ print } NR == 2 { print "A paragraph."; print "" }' "$page" >"$copy"
	quote_case "$name: a banner not right after the title is reported" "$checker" "$copy" "quoted block at line 5"
	awk 'NR == 3 || NR == 4 { sub(/^> /, "") } { print }' "$page" >"$copy"
	quote_case "$name: a banner that is not a quote is reported" "$checker" "$copy" "no status banner on line 3"
done
rm -rf "$TMPD"

finish
