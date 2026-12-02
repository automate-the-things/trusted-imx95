#!/usr/bin/env bash
# ci.yml's merge queue wiring (ci-template v1.64, #347): the merge_group
# trigger and the jobs and gate that run on it, checked by the template's own
# tests, copied unchanged to test/testdata/merge-queue-tests.py from handbook
# commit 9272cac. That script reads ci.yml (and, since v1.67, automerge.yml)
# from the parent of its own directory, so it runs here on a copy laid out
# that way.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay="$TMP_ROOT/merge-queue"
mkdir -p "$lay/testdata"
cp "$ROOT/.github/workflows/ci.yml" "$lay/ci.yml"
cp "$ROOT/.github/workflows/automerge.yml" "$lay/automerge.yml"
cp "$ROOT/test/testdata/merge-queue-tests.py" "$lay/testdata/"

run python3 -I -B "$lay/testdata/merge-queue-tests.py"
check "merge-queue: ci.yml's merge queue wiring passes the template's tests" 0

finish
