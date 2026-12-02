#!/usr/bin/env bash
# ci.yml v1.77's toolchain image cache on github.com: toolchain-image.yml,
# the pull steps in ci.yml and scripts/ci-image-cache.sh v5, checked by the
# template's own tests, copied unchanged to test/testdata/toolchain-image-tests.py
# from handbook commit ebe5a6f. That script reads ci.yml, toolchain-image.yml
# and ci-image-cache.sh from the parent of its own directory, so it runs here
# on a copy laid out that way.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay="$TMP_ROOT/toolchain-image"
mkdir -p "$lay/testdata"
cp "$ROOT/.github/workflows/ci.yml" "$lay/ci.yml"
cp "$ROOT/.github/workflows/toolchain-image.yml" "$lay/toolchain-image.yml"
cp "$ROOT/scripts/ci-image-cache.sh" "$lay/ci-image-cache.sh"
cp "$ROOT/test/testdata/toolchain-image-tests.py" "$lay/testdata/"

run python3 -I -B "$lay/testdata/toolchain-image-tests.py"
check "toolchain-image: the v1.77 toolchain image cache passes the template's tests" 0

finish
