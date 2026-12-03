#!/usr/bin/env bash
# ci.yml's held pull request runs (ci-template v1.67, narrowed by v1.69 and
# v1.70) and automerge.yml's `Restart a held CI run` (v13.7), run as
# behaviour by the template's own tests, copied unchanged to
# test/testdata/hold-tests.py from handbook commit 1849e56. That script reads
# ci.yml and automerge.yml from the parent of its own directory, so it runs
# here on a copy laid out that way.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay="$TMP_ROOT/hold"
mkdir -p "$lay/testdata"
cp "$ROOT/.github/workflows/ci.yml" "$lay/ci.yml"
cp "$ROOT/.github/workflows/automerge.yml" "$lay/automerge.yml"
cp "$ROOT/test/testdata/hold-tests.py" "$lay/testdata/"

run python3 -I -B "$lay/testdata/hold-tests.py"
check "hold: held runs, the CI Gate held step and the held-run restart pass the template's tests" 0

finish
