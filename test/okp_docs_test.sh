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
# with one needs "provisioning station" on the same line or the next.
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
		if [ -n "$prev" ] && [[ "$line" != *"provisioning station"* ]]; then
			echo "$f:$prevn: $prev"
			bad=1
		fi
		prev=""
		for p in "${PHRASES[@]}"; do
			if [[ "${line,,}" =~ $p ]]; then
				if [[ "$line" == *"provisioning station"* ]]; then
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

arch=$(<"$DOCS/architecture.md")
arch=${arch//$'\n'/ } # the file wraps its lines; a phrase may span two
if [[ "$arch" == *"the life cycle is closed only at the provisioning station, never on a development board"* ]]; then
	pass "architecture.md states the station rule"
else
	fail "architecture.md lacks the station rule"
fi

spec_ok=0
while IFS= read -r line || [ -n "$line" ]; do
	if [[ "$line" == "| oem-key-provisioning |"* && "$line" == *"The life cycle is closed only at the provisioning station, never on a development board"* ]]; then
		spec_ok=1
	fi
done <"$ROOT/docs/SPEC.md"
if [ "$spec_ok" -eq 1 ]; then
	pass "SPEC.md oem-key-provisioning row closes the life cycle only at the provisioning station"
else
	fail "SPEC.md oem-key-provisioning row lacks 'The life cycle is closed only at the provisioning station, never on a development board'"
fi

finish
