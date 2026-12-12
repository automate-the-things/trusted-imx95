#!/usr/bin/env bash
# The public-surface-stability row through make: make public-surface-check on
# the repository and on a scratch tree whose list is broken, and a PSS_TREE
# holding a dollar sign on the command line is refused, not run. Runs offline
# on a read-only root; writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

run make -s -C "$ROOT" public-surface-check
check "make public-surface-check: the repository keeps its surface list" 0 \
	"ok L1 surfaces" "ok L2 vendor pins" "public-surface-check: OK (3 checks"

t="$TMP_ROOT/tree"
mkdir -p "$t/public-surface" "$t/scripts/ahab" "$t/boot-container" "$t/secure-key-handling"
cp "$ROOT/public-surface/surfaces.lock" "$t/public-surface/"
cp "$ROOT/scripts/device-lifecycle-capture-check.py" "$t/scripts/"
cp "$ROOT/scripts/ahab/requirements.txt" "$t/scripts/ahab/"
cp "$ROOT/boot-container/inputs.lock" "$t/boot-container/"
cp "$ROOT/secure-key-handling/ele-lib.lock" "$t/secure-key-handling/"
mkdir -p "$t/test/fixtures/golden/evidence-bundle"
cp -R "$ROOT/test/fixtures/golden/evidence-bundle/v1" "$t/test/fixtures/golden/evidence-bundle/"
run env PSS_TREE="$t" make -s -C "$ROOT" public-surface-check
check "make public-surface-check: a copy of the list passes" 0 "public-surface-check: OK"

printf 'unlisted_surface=1\n' >>"$t/public-surface/surfaces.lock"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: a list with an unknown key fails" nonzero \
	"FAIL L1 surfaces" "unknown key unlisted_surface"

# PSS_TREE is a path, never shell source: a command-line value holding a
# dollar sign is refused before anything runs.
PSS_MARK="$TMP_ROOT/pss-mark"
rm -f "$PSS_MARK"
run make -s -C "$ROOT" public-surface-check "PSS_TREE=$TMP_ROOT/\$(shell touch $PSS_MARK)"
check "make public-surface-check: a command-line \$(shell ...) PSS_TREE is refused, not run" 2 \
	"a command-line PSS_TREE holding a dollar sign is refused"
expect "make public-surface-check: the command-line \$(shell ...) did not run" test ! -e "$PSS_MARK"

finish
