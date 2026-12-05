#!/usr/bin/env bash
# ci.yml's CI Gate job-level `if:` (v1.53, #159), evaluated from the real file
# by test/testdata/ci-gate-cancel-tests.py. The script reads ci.yml from the
# parent of its own directory, so it runs here on a copy laid out that way.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay="$TMP_ROOT/ci-gate-cancel"
mkdir -p "$lay/testdata"
cp "$ROOT/.github/workflows/ci.yml" "$lay/ci.yml"
cp "$ROOT/test/testdata/ci-gate-cancel-tests.py" "$lay/testdata/"

run python3 -I "$lay/testdata/ci-gate-cancel-tests.py"
check "ci-gate: the job condition passes the cancellation cases" 0

# has_ok <id>: the script printed an "ok" line for case <id>. A case that is
# missing from the script or that failed leaves no such line.
has_ok() {
	local line
	while IFS= read -r line; do
		case $line in "ok   $1"*) return 0 ;; esac
	done <<<"$OUT"
	return 1
}

# Fail-fast cases (#178), each named by its id.
for c in \
	"G16 |a queued pull request cancelled by a red lint runs the gate" \
	"G17 |a queued pull request cancelled by a red row runs the gate" \
	"G18 |a queued pull request cancelled by a red releasability runs the gate" \
	"G19 |a queued pull request cancelled by a red preflight runs the gate" \
	"G20 |a pull request cancelled by a red lint runs the gate" \
	"G21 |a merge group cancelled by a red lint runs the gate" \
	"M4 |the gate condition without the red-gating-job term fails G16-G19" \
	"C0 |every need green passes the gate" \
	"C1 a cancelled lint |a cancelled job never passes the gate" \
	"C2 |a red lint with the rest cancelled fails the gate"; do
	id=${c%%|*}
	expect "ci-gate: case ${id% } ran and passed: ${c#*|}" has_ok "$id"
done
for job in cancel-on-red cancel-on-red-row; do
	expect "ci-gate: case F0 ran and passed: $job's needs, permissions and target" has_ok "F0 $job "
	for n in 1 2 3 4 5 6 7 8 9; do
		expect "ci-gate: case F$n ran and passed for $job" has_ok "$job: F$n "
	done
	expect "ci-gate: case F10 ran and passed: a run $job cancels runs the gate" has_ok "F10 $job: "
	expect "ci-gate: case F13 ran and passed: $job's if: names no merge_group (#460)" has_ok "F13 $job's if: names no merge_group"
	expect "ci-gate: case M5 ran and passed: the pre-#460 $job condition fails F2" has_ok "M5 $job: "
done
expect "ci-gate: case F11 ran and passed: a red lint cancels a pull request run" has_ok "cancel-on-red: F11 pull_request with a red lint cancels"
expect "ci-gate: case F12 ran and passed: a push with a red lint is never cancelled" has_ok "cancel-on-red: F12 push with a red lint never cancels"

finish
