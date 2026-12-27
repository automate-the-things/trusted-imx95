#!/usr/bin/env bash
# The sbom row through make: make licence-check on a copy of the repository
# that keeps the row, and on copies that break it. Runs offline on a read-only
# root; writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

LIST=docs/licence-allowlist
TABLE=sbom/pin-licences.txt
PIN=scripts/tool-pins.sh:ACTIONLINT_VERSION
TAB=$'\t'
T="$TMP_ROOT/tree"

# fresh: a new copy in $T of all that the check reads.
fresh() {
	local f
	rm -rf "${TMP_ROOT:?}/tree"
	mkdir -p "$T/docs" "$T/.github"
	for f in boot-container build platform-image sbom scripts secure-key-handling secure-world system-manager; do
		cp -R "$ROOT/$f" "$T/$f"
	done
	cp -R "$ROOT/.github/workflows" "$T/.github/workflows"
	cp "$ROOT/$LIST" "$T/$LIST"
	cp "$ROOT/Makefile" "$T/Makefile"
}

# stand_in <line...>: a program in place of the inventory of the copy, which prints these lines.
# The real inventory has pending sources, so with it no copy can pass.
stand_in() {
	printf '%s\n' "$@" >"$T/entries"
	printf 'import sys\nsys.stdout.write(open(sys.argv[1] + "/entries").read())\n' >"$T/scripts/licence-inventory.py"
}
ALLOWED=("base${TAB}1${TAB}-${TAB}environment${TAB}Dockerfile${TAB}-" "one${TAB}1${TAB}MIT${TAB}build${TAB}a.lock${TAB}-"
	"two${TAB}2${TAB}Apache-2.0 AND ISC${TAB}shipped${TAB}a.lock${TAB}BL31")

fresh
stand_in "${ALLOWED[@]}"
run make -s -C "$T" licence-check
check "make licence-check: a tree whose every licence is allowed passes" 0 "licence-check: OK (2 entries)"

stand_in "${ALLOWED[@]}" "three${TAB}3${TAB}MIT AND Zlib${TAB}shipped${TAB}a.lock${TAB}BL31"
run make -s -C "$T" licence-check
check "make licence-check: an unlisted licence fails" nonzero \
	"three${TAB}3${TAB}MIT AND Zlib${TAB}shipped${TAB}a.lock${TAB}not on the allowlist: Zlib" "FAIL (1 of 3 entries, 0 errors)"

stand_in "${ALLOWED[@]}"
printf 'except\tgone\tZlib\tbuild\t-\tapproval\treason\n' >>"$T/$LIST"
run make -s -C "$T" licence-check
check "make licence-check: an exception that matches nothing fails" nonzero \
	"the exception of gone (Zlib) matches no entry" "FAIL (0 of 2 entries, 1 errors)"

fresh
text=$(<"$T/$TABLE")
expect "the table has the row that the next case removes" test "${text/"$PIN$TAB"/}" != "$text"
printf '%s\n' "${text/"$PIN$TAB"/"# "}" >"$T/$TABLE"
run make -s -C "$T" licence-check
check "make licence-check: a removed pin row fails" nonzero "$PIN: pinned at" "has no row in $TABLE" \
	"licence-inventory.py failed with exit code 1"

finish
