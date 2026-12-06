#!/usr/bin/env bash
# rel_fixtures_at.sh [<commit>]: runs the merge_group Releasability fixtures
# of test/ci_scripts_test.sh against the gate in <commit>'s
# .github/workflows/ci.yml (default: the working tree's) and prints, for each
# fixture fx logs, "<exit code> <fixture>". The suite's own verdict is not
# printed: an older gate is expected to fail its checks. A fixture named
# r4-*, r5-* or r6-* is a failure case (1 at the tip); pass-* passes (0).
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ $# -ge 1 ]; then
	git -C "$root" cat-file -e "$1^{commit}" || { echo "rel_fixtures_at: no commit '$1'" >&2; exit 2; }
	git -C "$root" show "$1:.github/workflows/ci.yml" >"$tmp/ci.yml"
	yml=$tmp/ci.yml
else
	yml=$root/.github/workflows/ci.yml
fi
: >"$tmp/fx.log"
REL_GATE_CI_YML=$yml REL_FIXTURE_LOG=$tmp/fx.log bash "$root/test/ci_scripts_test.sh" >"$tmp/suite.out" 2>&1 || true
[ -s "$tmp/fx.log" ] || { echo "rel_fixtures_at: no fixture ran" >&2; exit 1; }
cat "$tmp/fx.log"
