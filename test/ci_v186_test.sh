#!/usr/bin/env bash
# ci-template v1.86.0: test/testdata/ci-v186-tests.py checks the template's
# selector (scripts/ci-affected.py), the component scope, the queue sweep and
# scripts/ci-free-disk.sh against the real ci.yml (PyYAML: py3-yaml in the
# toolchain image). This repository has no Go module and its Makefile takes no
# GO_TEST_PKGS, so a pull request under the merge queue selects everything.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

run python3 -I -B "$ROOT/test/testdata/ci-v186-tests.py"
check "ci-v186: the selector, the component scope, the queue sweep, ci-free-disk" 0 "0 failure(s)"

out="$TMP_ROOT/ci-affected.out"
run env CI_MERGE_QUEUE=true python3 -I "$ROOT/scripts/ci-affected.py" select --event pull_request \
  --workdir "$ROOT" --makefile-var GO_TEST_PKGS --output "$out"
check "ci-affected: a pull request here selects everything (the Makefile takes no GO_TEST_PKGS)" 0 \
  "affected-package selection (v1): full; the Makefile takes no GO_TEST_PKGS"
expect "ci-affected: the scope output is full" grep -qx full "$out"

finish
