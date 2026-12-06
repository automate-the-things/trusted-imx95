#!/usr/bin/env bash
# Keeps the oem-key-provisioning documents in line with the station rule: the life
# cycle is closed only at the provisioning station, never on a development board.
# Reads files only.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ROOT=${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
DOCS=${OKP_DOCS_DIR:-$ROOT/docs/oem-key-provisioning}
FAILS=${FAILS:-0}

# Phrases that recommend or plan a close on a board that is not the station. A line
# with one needs the rule sentence MARK on the same line, or across it and the next
# (the documents wrap their lines). A bare "provisioning station" is not enough: "close
# it on a spare board, then send it to the provisioning station" must fail.
MARK="closed only at the provisioning station"
PHRASES=(
	'sacrificial board'
	'spare board'
	'on the bench'
	'close[a-z]* [a-z ]*on (a|the|one) development board'
)

# scan_file <file>: report each unmarked phrase line; return 1 if any.
scan_file() {
	local f=$1 n=0 prev="" prevn=0 line bad=0 p
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		if [ -n "$prev" ] && [[ "$prev $line" != *"$MARK"* ]]; then
			echo "$f:$prevn: $prev"
			bad=1
		fi
		prev=""
		for p in "${PHRASES[@]}"; do
			if [[ "${line,,}" =~ $p ]]; then
				if [[ "$line" == *"$MARK"* ]]; then
					break
				fi
				prev=$line
				prevn=$n
				break
			fi
		done
	done <"$f"
	if [ -n "$prev" ]; then
		echo "$f:$prevn: $prev"
		bad=1
	fi
	return $bad
}

scan_all() {
	local f rc=0
	for f in "$DOCS"/*.md; do
		scan_file "$f" || rc=1
	done
	return $rc
}

if OUT=$(scan_all); then
	pass "no document recommends a close away from the provisioning station"
else
	fail "document line recommends or plans a close off the station" "$OUT"
fi

# scan_file on fixtures: the marker is the rule sentence, not the station's name.
TMPD=$(mktemp -d)
trap 'rm -rf "$TMPD"' EXIT
# scan_case <label> <want rc> <line>...
scan_case() {
	local label=$1 want=$2 rc=0
	shift 2
	printf '%s\n' "$@" >"$TMPD/case.md"
	scan_file "$TMPD/case.md" >/dev/null || rc=$?
	if [ "$rc" -eq "$want" ]; then
		pass "scan_file: $label"
	else
		fail "scan_file: $label (rc $rc, want $want)"
	fi
}
scan_case "a spare-board close handed on to the provisioning station fails" 1 \
	"close it on a spare board, then send it to the provisioning station"
scan_case "a bench close with the station named on the next line fails" 1 \
	"Close the life cycle on the bench first," "then ship the board to the provisioning station."
scan_case "a spare-board line holding the rule sentence passes" 0 \
	"A spare board stays open: the life cycle is closed only at the provisioning station."
scan_case "the rule sentence wrapped onto the next line passes" 0 \
	"A spare board stays open: the life cycle is closed only at the" "provisioning station, never on a development board."
scan_case "a development-board close with no marker fails" 1 \
	"We close the life cycle on a development board to test it."

arch=$(<"$DOCS/architecture.md")
arch=${arch//$'\n'/ } # the file wraps its lines; a phrase may span two
if [[ "$arch" == *"the life cycle is closed only at the provisioning station, never on a development board"* ]]; then
	pass "architecture.md states the station rule"
else
	fail "architecture.md lacks the station rule"
fi

spec_ok=0
while IFS= read -r line || [ -n "$line" ]; do
	if [[ "$line" == "| oem-key-provisioning |"* && "$line" == *"the life cycle is closed only at the provisioning station, never on a development board"* ]]; then
		spec_ok=1
	fi
done <"$ROOT/docs/SPEC.md"
if [ "$spec_ok" -eq 1 ]; then
	pass "SPEC.md oem-key-provisioning row closes the life cycle only at the provisioning station"
else
	fail "SPEC.md oem-key-provisioning row lacks 'the life cycle is closed only at the provisioning station, never on a development board'"
fi

finish
