#!/usr/bin/env bash
# ci-template v1.81.1 parts V, C, F and P, checked from the real workflows by
# test/testdata/ci-v181-tests.py: govulncheck and ci.yml's concurrency, the
# failure-issue jobs and failure-issue.yml's step (issues: write) against a
# fake gh, and pr-closed.yml's cancel step (actions: write) against a fake gh.
# The suite reads the workflows from the parent of its own directory, so they
# are laid out beside a copy of it in a temporary directory.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay=$(mktemp -d)
trap 'rm -rf "$lay"' EXIT
mkdir -p "$lay/testdata"
cp "$ROOT"/.github/workflows/*.yml "$lay/"
cp "$ROOT/test/testdata/ci-v181-tests.py" "$lay/testdata/"

run python3 -I -B "$lay/testdata/ci-v181-tests.py"
check "ci-v181: workflows pass parts V, C, F and P" 0

finish
