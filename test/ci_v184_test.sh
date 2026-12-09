#!/usr/bin/env bash
# ci-template v1.84.0: the CODE_PATTERN scope and ci:full keeping the path
# scopes under the merge queue, checked from the real ci.yml by
# test/testdata/ci-v184-tests.py: the diff step run under bash -e against a
# temporary repository, and CI Gate's fail-closed step. The suite reads
# ci.yml from the parent of its own directory, so the workflows are laid out
# beside a copy of it in a temporary directory.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay=$(mktemp -d)
trap 'rm -rf "$lay"' EXIT
mkdir -p "$lay/testdata"
cp "$ROOT"/.github/workflows/*.yml "$lay/"
cp "$ROOT/test/testdata/ci-v184-tests.py" "$lay/testdata/"

run python3 -I -B "$lay/testdata/ci-v184-tests.py"
check "ci-v184: the code-path scope and CI Gate's code skips" 0

finish
