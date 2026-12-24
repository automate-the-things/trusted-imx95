#!/usr/bin/env bash
# The public-surface-stability row through make: make public-surface-check on
# the repository and on a scratch tree whose list is broken, and a PSS_TREE
# holding a dollar sign on the command line is refused, not run. Runs offline
# on a read-only root; writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

# Three checks without a freeze record, six with one.
checks=("public-surface-check: OK (3 checks")
if [ -e "$ROOT/public-surface/freeze.lock" ] || [ -L "$ROOT/public-surface/freeze.lock" ]; then
	checks=("ok F1 no removal" "ok F2 majors" "ok F3 golden digests" "public-surface-check: OK (6 checks")
fi
run make -s -C "$ROOT" public-surface-check
check "make public-surface-check: the repository keeps its surface list" 0 \
	"ok L1 surfaces" "ok L2 vendor pins" "${checks[@]}"

t="$TMP_ROOT/tree"
mkdir -p "$t/public-surface" "$t/scripts/ahab" "$t/boot-container" "$t/secure-key-handling"
cp "$ROOT/public-surface/surfaces.lock" "$t/public-surface/"
cp "$ROOT/scripts/device-lifecycle-capture-check.py" "$t/scripts/"
cp "$ROOT/scripts/ahab/requirements.txt" "$t/scripts/ahab/"
cp "$ROOT/boot-container/inputs.lock" "$t/boot-container/"
cp "$ROOT/secure-key-handling/ele-lib.lock" "$t/secure-key-handling/"
mkdir -p "$t/test/fixtures/golden/evidence-bundle"
cp -R "$ROOT/test/fixtures/golden/evidence-bundle/v1" "$t/test/fixtures/golden/evidence-bundle/"
mkdir -p "$t/test/fixtures/golden/station-record"
cp -R "$ROOT/test/fixtures/golden/station-record/v1" "$t/test/fixtures/golden/station-record/"
run env PSS_TREE="$t" make -s -C "$ROOT" public-surface-check
check "make public-surface-check: a copy of the list passes" 0 "public-surface-check: OK"

printf 'unlisted_surface=1\n' >>"$t/public-surface/surfaces.lock"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: a list with an unknown key fails" nonzero \
	"FAIL L1 surfaces" "unknown key unlisted_surface"

# The boundary check holds the go-xkms pin to the list: a tree whose list names
# another release than the recipe pins fails B6.
h="$TMP_ROOT/hdp-tree"
mkdir -p "$h/docs/references" "$h/public-surface" "$h/platform-image/recipes-security/xkmsd"
cp "$ROOT/docs/SPEC.md" "$h/docs/"
cp "$ROOT/docs/references/README.md" "$h/docs/references/"
cp -R "$ROOT/docs/hsm-device-protocol" "$h/docs/"
cp "$ROOT/platform-image/recipes-security/xkmsd/xkmsd_git.bb" "$h/platform-image/recipes-security/xkmsd/"
cp "$ROOT/public-surface/surfaces.lock" "$h/public-surface/"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$h"
check "make hdp-boundary-check: a tree whose list names the recipe's release passes B6" 0 "ok B6 version"
printf 'hdp_device_side_release=v0.0.1-alpha\n' >"$h/public-surface/surfaces.lock.new"
python3 -I -c 'import sys
p = sys.argv[1]
lines = [l for l in open(p) if not l.startswith("hdp_device_side_release=")]
lines.append(open(p + ".new").read())
open(p, "w").write("".join(lines))' "$h/public-surface/surfaces.lock"
rm "$h/public-surface/surfaces.lock.new"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$h"
check "make hdp-boundary-check: a tree whose list names another release than the recipe pins fails B6" nonzero \
	"FAIL B6 version" "hdp_device_side_release is v0.0.1-alpha"

# PSS_TREE is a path, never shell source: a command-line value holding a
# dollar sign is refused before anything runs.
PSS_MARK="$TMP_ROOT/pss-mark"
rm -f "$PSS_MARK"
run make -s -C "$ROOT" public-surface-check "PSS_TREE=$TMP_ROOT/\$(shell touch $PSS_MARK)"
check "make public-surface-check: a command-line \$(shell ...) PSS_TREE is refused, not run" 2 \
	"a command-line PSS_TREE holding a dollar sign is refused"
expect "make public-surface-check: the command-line \$(shell ...) did not run" test ! -e "$PSS_MARK"

finish
