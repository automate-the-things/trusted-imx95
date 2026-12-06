#!/usr/bin/env bash
# ci.yml's trigger list and CI Gate name (ci-template v1.81.1), checked from
# the real file by test/testdata/ci-trigger-gate-name-tests.py: no labeled or
# unlabeled pull_request trigger, and the gate job is named CI Gate.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run python3 -I -B "$ROOT/test/testdata/ci-trigger-gate-name-tests.py" "$ROOT/.github/workflows/ci.yml"
check "ci-trigger-gate-name: ci.yml passes T1 and T2" 0

finish
