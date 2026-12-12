#!/usr/bin/env bash
# The public-surface-stability row end to end through make: make
# public-surface-check and make hdp-boundary-check on the repository (every
# public surface listed with its version, the vendor formats pinned, golden
# cases of each listed version, the protocol boundary kept), and make public-surface-check on copies that break
# the list. Runs offline on a read-only root (make integration-test, make
# integration-test-public-surface-stability); writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

PINNED=(public-surface/surfaces.lock scripts/ahab/requirements.txt boot-container/inputs.lock secure-key-handling/ele-lib.lock)

# copy_tree <dir>: the list, every file it pins and the goldens, under <dir>.
copy_tree() {
	local f
	for f in "${PINNED[@]}"; do
		mkdir -p "$1/$(dirname "$f")"
		cp "$ROOT/$f" "$1/$f"
	done
	mkdir -p "$1/test"
	cp -R "$ROOT/test/golden" "$1/test/golden"
}

run make -s -C "$ROOT" public-surface-check
check "make public-surface-check: the repository lists every public surface with its version" 0 \
	"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" "public-surface-check: OK (3 checks)"

run make -s -C "$ROOT" hdp-boundary-check
check "make hdp-boundary-check: the protocol boundary guard passes on the repository" 0 \
	"hdp-boundary-check: OK"

t="$TMP_ROOT/tree"
copy_tree "$t"
printf 'station_record_version=1\n' >>"$t/public-surface/surfaces.lock"
printf 'boot_container_version=1\n' >>"$t/public-surface/surfaces.lock"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: a list that repeats a surface and versions a vendor format fails" nonzero \
	"FAIL L1 surfaces" "lists station_record_version a second time" \
	"FAIL L2 vendor pins" "boot_container_version gives the boot container a version"

# A list that names another go-xkms release than the xkmsd recipe pins: the list
# is well formed, so make public-surface-check passes, and make
# hdp-boundary-check fails it on B6.
t="$TMP_ROOT/release"
copy_tree "$t"
mkdir -p "$t/docs/references" "$t/platform-image/recipes-security/xkmsd"
cp "$ROOT/docs/SPEC.md" "$t/docs/"
cp "$ROOT/docs/references/README.md" "$t/docs/references/"
cp -R "$ROOT/docs/hsm-device-protocol" "$t/docs/"
cp "$ROOT/platform-image/recipes-security/xkmsd/xkmsd_git.bb" "$t/platform-image/recipes-security/xkmsd/"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$t"
check "make hdp-boundary-check: a copy of the recipe and the list agree" 0 "ok B6 version" "hdp-boundary-check: OK (6 checks"
python3 -I -c 'import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s, n = re.subn(r"(?m)^hdp_device_side_release=.*$", "hdp_device_side_release=v999.0.0", s)
assert n == 1
open(p, "w", encoding="utf-8").write(s)' \
	"$t/public-surface/surfaces.lock"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: a list naming another well-formed release passes its own check" 0 \
	"public-surface-check: OK (3 checks)"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$t"
check "make hdp-boundary-check: a list naming another release than the recipe pins fails B6" nonzero \
	"FAIL B6 version" "lists hdp_device_side_release=v999.0.0, but" "xkmsd_git.bb pins the go-xkms tag v"

t="$TMP_ROOT/gone"
copy_tree "$t"
rm "$t/boot-container/inputs.lock"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: a tree that lost a pinned vendor file fails" nonzero \
	"ok L1 surfaces" "FAIL L2 vendor pins" "boot-container/inputs.lock is not a file in the tree"

# A list that raises the evidence bundle's and the record's versions with no
# goldens of the new version fails G1, and passes once the goldens are moved to it.
t="$TMP_ROOT/raised"
copy_tree "$t"
python3 -I -c 'import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
for key in ("evidence_bundle_version", "station_record_version"):
    s, n = re.subn(r"(?m)^" + key + r"=.*$", key + "=2", s)
    assert n == 1
open(p, "w", encoding="utf-8").write(s)' \
	"$t/public-surface/surfaces.lock"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: raised versions without their goldens fail G1" nonzero \
	"ok L1 surfaces" "FAIL G1 goldens" "test/golden/evidence-bundle/v2/ is missing: no golden of version 2" \
	"test/golden/station-record/v2/ is missing: no golden of version 2"
mv "$t/test/golden/evidence-bundle/v1" "$t/test/golden/evidence-bundle/v2"
mv "$t/test/golden/station-record/v1" "$t/test/golden/station-record/v2"
run make -s -C "$ROOT" public-surface-check PSS_TREE="$t"
check "make public-surface-check: the raised version passes with its goldens" 0 "public-surface-check: OK (3 checks)"

# PSS_TREE is a path, never shell source: a directory whose name holds a
# backtick command, a $( ) command and a space reaches the check literally
# through the environment, and a command-line value with a dollar sign is
# refused before Make expands it.
PSS_MARK="$TMP_ROOT/pss-mark-backtick"
PSS_MARK2="$TMP_ROOT/pss-mark-dollar"
PSS_MARK3="$TMP_ROOT/pss-mark-shell"
export PSS_MARK PSS_MARK2 PSS_MARK3
t="$TMP_ROOT/inj/a \`touch \"\$PSS_MARK\"\` \$(touch \"\$PSS_MARK2\") b"
copy_tree "$t"
run env PSS_TREE="$t" make -s -C "$ROOT" public-surface-check
check "make public-surface-check: a tree path with a backtick, \$( ) and a space reaches the check literally" 0 \
	"public-surface-check: OK (3 checks)"
expect "make public-surface-check: no command in the tree path ran" \
	test ! -e "$PSS_MARK" -a ! -e "$PSS_MARK2"
run make -s -C "$ROOT" public-surface-check "PSS_TREE=$TMP_ROOT/\$(shell touch $PSS_MARK3)"
check "make public-surface-check: a command-line PSS_TREE holding a dollar sign is refused, not run" 2 \
	"a command-line PSS_TREE holding a dollar sign is refused"
expect "make public-surface-check: the command-line \$(shell ...) did not run" test ! -e "$PSS_MARK3"
run env PSS_TREE="$TMP_ROOT/absent" make -s -C "$ROOT" public-surface-check
check "make public-surface-check: a tree that does not exist exits 2" 2 "not a readable directory"

finish
