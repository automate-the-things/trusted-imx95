#!/usr/bin/env bash
# ci-template v1.85.1: every CI image is built at most once per run (the
# toolchain and integration-image jobs hand their one build over), the hosted
# Go cache, and the cache trust classes, checked from the real ci.yml and
# scripts/ci-image-cache.sh and scripts/in-toolchain-image.sh by
# test/testdata/ci-v185-tests.py with stub make, docker and curl: no daemon,
# no network. That file is the template's, copied unchanged (v1.86.0: this
# repository's values are in .github/ci-template-data.json). This repository's
# own trusted-run rule, a pull on a trusted run names the image by its
# verified ID, is held by the L1 cases of test/testdata/ci-verified-id-tests.py
# on the same stubs.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run python3 -I -B "$ROOT/test/testdata/ci-v185-tests.py"
check "ci-v185: one image build per run, the hosted Go cache, the trust classes" 0

run python3 -I -B "$ROOT/test/testdata/ci-verified-id-tests.py"
check "ci-v185: a trusted run takes its images by their verified ID (L1)" 0 "ci-verified-id-tests: 0 failure(s)"

finish
