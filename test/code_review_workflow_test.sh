#!/usr/bin/env bash
# Runs the handbook template's code-review regression suites (test/testdata,
# copied from handbook commits 129788e, 6d217fc, 32e4d41, 673f49f, a2d7cf9 and
# 1849e56; code-review-v5146-tests.py runs its section L only where the
# handbook's security-review.md is, its one CARRIER change) against this repository's
# .github/workflows/code-review.yml. Each suite reads the gate, twin-exit,
# approval and lock-wait code out of the workflow and runs it under bash and jq
# against a fake forge; nothing reaches the network. Needs python3, jq, curl.
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
wf=${CODE_REVIEW_TEST_YML:-$root/.github/workflows/code-review.yml}
want_version=v5.20.7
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
# Some suites read code-review.yml from the parent of their own directory
# (code-review-v5140-tests.py takes no path argument) and others load sibling
# suites from it, so every suite runs from a copy laid out that way; each
# still gets the workflow path as its argument.
lay=$(mktemp -d)
trap 'rm -rf "$lay"' EXIT
mkdir -p "$lay/testdata"
cp "$wf" "$lay/code-review.yml"
# code-review-v5190-tests.py reads code-review-claude.yml and code-review-on-ci.yml
# beside code-review.yml, and its path fixture beside itself.
cp "$(dirname "$wf")/code-review-claude.yml" "$(dirname "$wf")/code-review-on-ci.yml" "$lay/"
cp "$root"/test/testdata/code-review-*-tests.py "$root/test/testdata/code-review-v5190-paths.txt" "$lay/testdata/"
# The adopted versions' own suites must be among them (v5.14.5 to v5.14.8;
# v5.14.8 is tested by the v5.14.6 suite, its V3).
for want in v5145 v5146 v5147 v5152 v5160 v5180 v5190 v5200 v5206; do
	[ -f "$lay/testdata/code-review-$want-tests.py" ] || { echo "FAIL: code-review-$want-tests.py is missing from test/testdata"; fail=1; }
done
for suite in "$lay"/testdata/code-review-*-tests.py; do
	n=$((n + 1))
	echo "== $(basename "$suite")"
	# The code-review-claude suite checks code-review-claude.yml, which it
	# reads beside code-review.yml when it gets no path.
	args=("$wf")
	case $suite in */code-review-claude-*) args=() ;; esac
	if ! python3 -I -B "$suite" "${args[@]}"; then
		echo "FAIL: $(basename "$suite")"
		fail=1
	fi
done
[ "$n" -gt 0 ] || { echo "FAIL: no code-review suites found"; exit 1; }
[ "$fail" -eq 0 ] && echo "code_review_workflow_test: ALL PASS (code-review $want_version, $n suites)"
exit "$fail"
