#!/usr/bin/env bash
# Runs the handbook template's code-review regression suites (test/testdata,
# copied unchanged from handbook commit 129788e) against this repository's
# .github/workflows/code-review.yml. Each suite reads the gate, twin-exit,
# approval and lock-wait code out of the workflow and runs it under bash and jq
# against a fake forge; nothing reaches the network. Needs python3, jq, curl.
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
wf=${CODE_REVIEW_TEST_YML:-$root/.github/workflows/code-review.yml}
want_version=v5.14.0
fail=0
n=0
# The workflow under test must be the adopted template version (#347). The
# suites' own ALL PASS lines name the version each suite was written for.
read -r line1 < "$wf" || line1=
case "$line1" in
"# code-review-template: $want_version -- "*) echo "ok   line 1 names code-review $want_version" ;;
*)
	echo "FAIL: line 1 of $(basename "$wf") does not name code-review $want_version: $line1"
	fail=1
	;;
esac
for suite in "$root"/test/testdata/code-review-*-tests.py; do
	n=$((n + 1))
	echo "== $(basename "$suite")"
	if ! python3 -I "$suite" "$wf"; then
		echo "FAIL: $(basename "$suite")"
		fail=1
	fi
done
[ "$n" -gt 0 ] || { echo "FAIL: no code-review suites found"; exit 1; }
[ "$fail" -eq 0 ] && echo "code_review_workflow_test: ALL PASS (code-review $want_version, $n suites)"
exit "$fail"
