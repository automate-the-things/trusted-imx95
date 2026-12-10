#!/usr/bin/env bash
# ci-template v1.85.1: every CI image is built at most once per run (the
# toolchain and integration-image jobs hand their one build over), the hosted
# Go cache, and the cache trust classes, checked from the real ci.yml and
# scripts/ci-image-cache.sh and scripts/in-toolchain-image.sh by
# test/testdata/ci-v185-tests.py with stub make, docker and curl: no daemon,
# no network. Its L1 cases hold this repository's trusted-run rule: a pull
# on a trusted run names the image by its verified ID.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run python3 -I -B "$ROOT/test/testdata/ci-v185-tests.py"
check "ci-v185: one image build per run, the hosted Go cache, the trust classes" 0

finish
