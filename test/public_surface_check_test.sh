#!/usr/bin/env bash
# scripts/public-surface-check.py: the repository passes, and scratch trees
# that break the list (a surface without a version, an unknown key, a key
# twice, a bundle format or version that differs from the reader's, a vendor
# format given a version, a vendor pin whose file or key is gone, none on a
# surface other than the update interface, an unreadable tree) fail.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/public-surface-check.py"
LIST=public-surface/surfaces.lock

# tree <dir>: a scratch tree holding the list and every file it reads.
tree() {
	local d=$1
	mkdir -p "$d/public-surface" "$d/scripts/ahab" "$d/boot-container" "$d/secure-key-handling"
	cp "$ROOT/$LIST" "$d/$LIST"
	cp "$ROOT/scripts/device-lifecycle-capture-check.py" "$d/scripts/"
	cp "$ROOT/scripts/ahab/requirements.txt" "$d/scripts/ahab/"
	cp "$ROOT/boot-container/inputs.lock" "$d/boot-container/"
	cp "$ROOT/secure-key-handling/ele-lib.lock" "$d/secure-key-handling/"
	mkdir -p "$d/test/fixtures/golden/evidence-bundle"
	cp -R "$ROOT/test/fixtures/golden/evidence-bundle/v1" "$d/test/fixtures/golden/evidence-bundle/"
	mkdir -p "$d/test/fixtures/golden/station-record"
	cp -R "$ROOT/test/fixtures/golden/station-record/v1" "$d/test/fixtures/golden/station-record/"
}

# listed <dir> <text>: append a line to the scratch list.
listed() { printf '%s\n' "$2" >>"$1/$LIST"; }

# without <dir> <key>: drop every line of the list that starts with <key>=.
without() {
	local d=$1 k=$2 line
	: >"$d/new"
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in "$k="*) ;; *) printf '%s\n' "$line" >>"$d/new" ;; esac
	done <"$d/$LIST"
	mv "$d/new" "$d/$LIST"
}

# put <dir> <key> <value>: replace the key's line.
put() {
	without "$1" "$2"
	listed "$1" "$2=$3"
}

run python3 -I "$CHK" "$ROOT"
check "the repository keeps its public surface list" 0 \
	"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" \
	"ok F1 no removal: every surface of the freeze record is still listed (pre-freeze: no public-surface/freeze.lock)" \
	"ok F2 majors" "ok F3 golden digests" "public-surface-check: OK (6 checks"

t="$TMP_ROOT/ok"
tree "$t"
run python3 -I "$CHK" "$t"
check "a copy of the list and its files passes" 0 "public-surface-check: OK"

t="$TMP_ROOT/noversion"
tree "$t"
put "$t" station_record_version ""
run python3 -I "$CHK" "$t"
check "a surface without a version fails" 1 "FAIL L1 surfaces" "station_record_version has no version"

t="$TMP_ROOT/missing"
tree "$t"
without "$t" evidence_bundle_version
run python3 -I "$CHK" "$t"
check "a surface whose key is gone fails" 1 "evidence_bundle_version has no version"

t="$TMP_ROOT/unknown"
tree "$t"
listed "$t" "protocol_version=1"
run python3 -I "$CHK" "$t"
check "an unknown key fails" 1 "FAIL L1 surfaces" "unknown key protocol_version"

t="$TMP_ROOT/twice"
tree "$t"
listed "$t" "station_record_version=1"
run python3 -I "$CHK" "$t"
check "a key listed twice fails" 1 "key station_record_version listed twice"

t="$TMP_ROOT/format"
tree "$t"
put "$t" evidence_bundle_format "trusted-imx95/other"
run python3 -I "$CHK" "$t"
check "a bundle format that differs from the reader's FORMAT fails" 1 "differs from FORMAT"

t="$TMP_ROOT/bversion"
tree "$t"
put "$t" evidence_bundle_version 2
run python3 -I "$CHK" "$t"
check "a bundle version that differs from the reader's VERSION fails" 1 "differs from VERSION"

t="$TMP_ROOT/none"
tree "$t"
put "$t" station_record_version none
run python3 -I "$CHK" "$t"
check "none on a surface other than the update interface fails" 1 "station_record_version may not be none"

t="$TMP_ROOT/nolist"
tree "$t"
rm "$t/$LIST"
run python3 -I "$CHK" "$t"
check "a tree with no list fails" 1 "no public-surface/surfaces.lock"

t="$TMP_ROOT/vversion"
tree "$t"
listed "$t" "vendor_pin_boot_container_version=1"
run python3 -I "$CHK" "$t"
check "a vendor format given a version fails" 1 "FAIL L2 vendor pins" "pinned, never versioned here"

t="$TMP_ROOT/nopins"
tree "$t"
put "$t" vendor_pin_enclave_messages ""
run python3 -I "$CHK" "$t"
check "a vendor format with no pin fails" 1 "vendor_pin_enclave_messages names no <file>:<key>"

t="$TMP_ROOT/nofile"
tree "$t"
rm "$t/secure-key-handling/ele-lib.lock"
run python3 -I "$CHK" "$t"
check "a vendor pin whose file is gone fails" 1 "FAIL L2 vendor pins" "secure-key-handling/ele-lib.lock is missing or unreadable"

t="$TMP_ROOT/nokey"
tree "$t"
printf 'ELE_BRANCH=x\n' >"$t/secure-key-handling/ele-lib.lock"
run python3 -I "$CHK" "$t"
check "a vendor pin whose key is gone fails" 1 "holds no ELE_COMMIT with a value"

t="$TMP_ROOT/nospsdk"
tree "$t"
printf 'spsdk-mcu-link==0.6.19 \\\n' >"$t/scripts/ahab/requirements.txt"
run python3 -I "$CHK" "$t"
check "spsdk-mcu-link does not stand for spsdk" 1 "holds no spsdk with a value"

t="$TMP_ROOT/outside"
tree "$t"
put "$t" vendor_pin_boot_container "../x:key"
run python3 -I "$CHK" "$t"
check "a pin outside the tree fails" 1 "is outside the tree"

t="$TMP_ROOT/nogolden"
tree "$t"
rm -rf "$t/test/fixtures/golden/evidence-bundle/v1"
run python3 -I "$CHK" "$t"
check "a missing golden directory fails" 1 "FAIL G1 goldens" "test/fixtures/golden/evidence-bundle/v1 is missing"

t="$TMP_ROOT/norecordgolden"
tree "$t"
rm -rf "$t/test/fixtures/golden/station-record/v1"
run python3 -I "$CHK" "$t"
check "a missing station-record golden directory fails" 1 "FAIL G1 goldens" "test/fixtures/golden/station-record/v1 is missing"

t="$TMP_ROOT/emptygolden"
tree "$t"
rm -rf "$t/test/fixtures/golden/evidence-bundle/v1"
mkdir -p "$t/test/fixtures/golden/evidence-bundle/v1"
run python3 -I "$CHK" "$t"
check "an empty golden directory fails" 1 "FAIL G1 goldens" "test/fixtures/golden/evidence-bundle/v1 is empty"

run python3 -I "$CHK" "$TMP_ROOT/does-not-exist"
check "an unreadable tree exits 2" 2 "not a readable directory"

run python3 -I "$CHK"
check "no argument exits 2" 2 "usage: public-surface-check.py"

# F1 to F3: the rules that bind from the freeze, once public-surface/freeze.lock
# is in the tree. Each frozen tree holds the record --freeze-record prints.
F="public-surface/freeze.lock"
G1="test/fixtures/golden/evidence-bundle/v1"
SR="test/fixtures/golden/station-record/v1"
# frozen <name>: a scratch tree $t whose update interface has a version.
frozen() {
	t="$TMP_ROOT/$1"
	tree "$t"
	put "$t" update_interface_version 2
}
# freeze <release>: append the record section of <release> for $t to its freeze
# record (the section is written to a file first: the check reads the tree).
freeze() {
	python3 -I "$CHK" --freeze-record "$1" "$t" >"$t.section" && cat "$t.section" >>"$t/$F"
}
# no_pre_freeze <name>: the last output does not say pre-freeze.
no_pre_freeze() {
	if [[ $OUT != *pre-freeze* ]]; then pass "$1"; else fail "$1" "$OUT"; fi
}

t="$TMP_ROOT/record-print"
tree "$t"
run python3 -I "$CHK" --freeze-record v1.0.0-rc1 "$t"
check "--freeze-record prints the release, each surface's version and each golden's sha256" 0 \
	"release v1.0.0-rc1" "surface evidence_bundle_version 1" \
	"surface station_record_version 1" "surface update_interface_version none" \
	"$(sha256sum "$ROOT/$SR/after-a1.json" | cut -d' ' -f1) $SR/after-a1.json" \
	" $G1/rsa-ek-v2/d3-bundle.json"
expect "--freeze-record writes nothing in the tree" test ! -e "$t/$F"

t="$TMP_ROOT/record-failing"
tree "$t"
without "$t" station_record_version
run python3 -I "$CHK" --freeze-record v1.0.0-rc1 "$t"
check "--freeze-record of a tree whose checks fail prints no record" 1 \
	"FAIL L1" "public-surface-check: no freeze record:"
if [[ $OUT != *"release v1.0.0-rc1"* ]]; then
	pass "--freeze-record of a failing tree: no release line"
else
	fail "--freeze-record of a failing tree: no release line" "$OUT"
fi

t="$TMP_ROOT/record-link"
tree "$t"
ln -s d3-bundle.json "$t/$G1/rsa-ek-v2/alias.json"
run python3 -I "$CHK" --freeze-record v1.0.0-rc1 "$t"
check "--freeze-record refuses a symlink under test/fixtures/golden/" 1 \
	"no freeze record: $G1/rsa-ek-v2/alias.json under test/fixtures/golden/ is a symlink: a golden is a regular file"

run python3 -I "$CHK" --freeze-record "bad name" "$ROOT"
check "--freeze-record refuses a release name that is not one" 2 "'bad name' is not a release name"
run python3 -I "$CHK" --freeze-record "$ROOT"
check "--freeze-record without a release is a usage error" 2 "usage: public-surface-check.py [--freeze-record <release>] <tree>"

frozen frozen
freeze v1.0.0-rc1
run python3 -I "$CHK" "$t"
check "a frozen tree that keeps its record passes" 0 "ok F1 no removal" "ok F2 majors" "ok F3 golden digests" \
	"public-surface-check: OK (6 checks"
no_pre_freeze "a frozen tree's checks do not say pre-freeze"
freeze v1.0.0
run python3 -I "$CHK" "$t"
check "a later release appends its section and passes" 0 "public-surface-check: OK (6 checks"
freeze v1.0.0
run python3 -I "$CHK" "$t"
check "F1: a release recorded twice fails" 1 "FAIL F1" "records release v1.0.0 a second time"

# F1: no surface removed.
frozen frozen-removed
freeze v1.0.0-rc1
without "$t" update_interface_version
run python3 -I "$CHK" "$t"
check "F1: a surface the record holds, gone from the list, fails" 1 "FAIL F1 no removal" \
	"update_interface_version, recorded at the freeze of v1.0.0-rc1, is gone from public-surface/surfaces.lock"
no_pre_freeze "F1: the failing frozen tree does not say pre-freeze"

# F2: each surface keeps its major.
for change in "hdp_device_side_release=v1.0.0" "evidence_bundle_version=2" "update_interface_version=3"; do
	key=${change%%=*}
	frozen "frozen-major-$key"
	freeze v1.0.0-rc1
	put "$t" "$key" "${change#*=}"
	run python3 -I "$CHK" "$t"
	check "F2: $change changes the major and fails" 1 "FAIL F2 majors" "$change is not of the major of $key=" \
		"recorded at the freeze of v1.0.0-rc1: an incompatible change needs a new major version"
done

frozen frozen-minor
freeze v1.0.0-rc1
put "$t" hdp_device_side_release v0.65.0
put "$t" hdp_device_side_commit 1111111111111111111111111111111111111111
run python3 -I "$CHK" "$t"
check "F2: a change within the major (another go-xkms minor and commit) passes" 0 "ok F2 majors" "public-surface-check: OK (6 checks"

# F3: no golden of the record edited or removed; a new case is additive.
frozen frozen-edited
freeze v1.0.0-rc1
printf ' \n' >>"$t/$SR/after-a1.json"
run python3 -I "$CHK" "$t"
check "F3: an edited golden fails" 1 "FAIL F3 golden digests" \
	"$SR/after-a1.json, a golden of release v1.0.0-rc1, is edited" "a golden of an earlier release is never edited"

frozen frozen-gone
freeze v1.0.0-rc1
rm "$t/$G1/ecc-ek-v3/d3-bundle.json"
run python3 -I "$CHK" "$t"
check "F3: a removed golden fails" 1 "FAIL F3" "$G1/ecc-ek-v3/d3-bundle.json, a golden of release v1.0.0-rc1, is gone"

frozen frozen-link
freeze v1.0.0-rc1
mv "$t/$SR/after-b0.json" "$t/after-b0.json"
ln -s ../../../../../after-b0.json "$t/$SR/after-b0.json"
run python3 -I "$CHK" "$t"
check "F3: a golden replaced by a symlink to the same bytes fails" 1 "FAIL F3" \
	"$SR/after-b0.json, a golden of release v1.0.0-rc1, is not a regular file"

frozen frozen-added
freeze v1.0.0-rc1
cp "$t/$SR/after-a1.json" "$t/$SR/after-a1-second.json"
run python3 -I "$CHK" "$t"
check "F3: a golden case added beside the recorded ones passes" 0 "ok F3" "public-surface-check: OK (6 checks"

frozen frozen-two-digests
freeze v1.0.0-rc1
printf 'release v1.0.0\nsurface station_record_version 1\ngolden %s %s\n' "$(printf '0%.0s' {1..64})" \
	"$SR/after-a1.json" >>"$t/$F"
run python3 -I "$CHK" "$t"
check "F3: a record holding two digests for one golden fails" 1 "FAIL F3" \
	"records two digests for $SR/after-a1.json (v1.0.0-rc1 and v1.0.0)"

# The record's own form, judged by F1.
for bad in "bogus line:is not a release, surface or golden line" \
	"golden abc $SR/after-a1.json:holds no sha256 for $SR/after-a1.json" \
	"golden $(printf 'a%.0s' {1..64}) ../outside.json:names ../outside.json, which is not a path under test/fixtures/golden/" \
	"golden $(printf 'a%.0s' {1..64}) docs/x.json:names docs/x.json, which is not a path under test/fixtures/golden/" \
	"surface station_record_version 2:records station_record_version a second time in its release" \
	"release bad/name:is not a release, surface or golden line"; do
	line=${bad%%:*}
	form=$((${form:-0} + 1))
	frozen "frozen-form-$form"
	freeze v1.0.0-rc1
	printf '%s\n' "$line" >>"$t/$F"
	run python3 -I "$CHK" "$t"
	check "F1: a record line '$line' fails" 1 "FAIL F1" "${bad#*:}"
done

frozen frozen-before
printf 'surface station_record_version 1\n' >"$t/$F"
freeze v1.0.0-rc1
run python3 -I "$CHK" "$t"
check "F1: a line before any release line fails" 1 "FAIL F1" "public-surface/freeze.lock:1 comes before any release line"

frozen frozen-empty
printf '# no release yet\n' >"$t/$F"
run python3 -I "$CHK" "$t"
check "F1: a record with no release fails" 1 "FAIL F1" "public-surface/freeze.lock records no release"
no_pre_freeze "F1: an empty record is not pre-freeze"

frozen frozen-bare
printf 'release v1.0.0-rc1\n' >"$t/$F"
run python3 -I "$CHK" "$t"
check "F1: a release recording no surface fails" 1 "FAIL F1" "release v1.0.0-rc1 records no surface"

frozen frozen-link-record
freeze v1.0.0-rc1
mv "$t/$F" "$t/$F.real"
ln -s freeze.lock.real "$t/$F"
run python3 -I "$CHK" "$t"
check "F1: a record that is a symlink fails" 1 "FAIL F1" "public-surface/freeze.lock is not a regular file"

frozen frozen-not-utf8
freeze v1.0.0-rc1
printf '\377\376\n' >>"$t/$F"
run python3 -I "$CHK" "$t"
check "F1: a record that is not UTF-8 fails" 1 "FAIL F1" "public-surface/freeze.lock is not UTF-8 text"

finish
