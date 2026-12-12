#!/usr/bin/env bash
# Unit test of scripts/public-surface-check.py: the repository's list of public
# surfaces passes, and scratch trees that break each rule of L1 (each surface
# listed with its version), L2 (the vendor formats pinned, not versioned) and
# G1 (golden cases of each listed version) fail with the fault named; and, on
# scratch trees holding the freeze record --freeze-record prints, each rule of
# F1 (no surface removed, the record well formed), F2 (each surface keeps its
# major) and F3 (no recorded golden edited or removed). Writes only under
# $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/public-surface-check.py"
PINNED=(public-surface/surfaces.lock scripts/ahab/requirements.txt boot-container/inputs.lock secure-key-handling/ele-lib.lock)

# tree <name>: a fresh scratch tree holding the list, every file it pins and
# the goldens.
tree() {
	t="$TMP_ROOT/$1"
	rm -rf "$t"
	local f
	for f in "${PINNED[@]}"; do
		mkdir -p "$t/$(dirname "$f")"
		cp "$ROOT/$f" "$t/$f"
	done
	mkdir -p "$t/test"
	cp -R "$ROOT/test/golden" "$t/test/golden"
}

# set_line <file> <key> [<line>]: drop every <key>= or <key>== line of <file>,
# then append <line> when one is given.
set_line() {
	python3 -I -c 'import re, sys
path, key = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as f:
    lines = f.read().splitlines()
pat = re.compile(r"[ \t]*" + re.escape(key) + r"[ \t]*=")
lines = [l for l in lines if not pat.match(l)]
lines += sys.argv[3:]
with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")' "$@"
}

L="public-surface/surfaces.lock"

run python3 "$CHK" "$ROOT"
check "the repository's list passes" 0 \
	"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" \
	"ok F1 no removal: every surface of the freeze record is still listed (pre-freeze: no public-surface/freeze.lock)" \
	"ok F2 majors" "ok F3 golden digests" "public-surface-check: OK (6 checks)"

tree base
run python3 "$CHK" "$t"
check "a scratch copy of the list and its pinned files passes" 0 "public-surface-check: OK (6 checks)"

# L1: each surface listed with its version.
for key in hdp_device_side_release hdp_device_side_commit evidence_bundle_format evidence_bundle_version \
	station_record_version update_interface_version; do
	tree "no-$key"
	set_line "$t/$L" "$key"
	run python3 "$CHK" "$t"
	check "L1: a list without $key fails" 1 "FAIL L1 surfaces" "is not listed with its version: no $key" "ok L2"
done

tree empty
set_line "$t/$L" evidence_bundle_version "evidence_bundle_version="
run python3 "$CHK" "$t"
check "L1: a surface with an empty version fails" 1 "FAIL L1" "evidence_bundle_version has no value"

for key in hdp_device_side_release hdp_device_side_commit evidence_bundle_version station_record_version; do
	tree "none-$key"
	set_line "$t/$L" "$key" "$key=none"
	run python3 "$CHK" "$t"
	check "L1: none is refused for $key" 1 "FAIL L1" "$key is none; only the update interface may list none"
done

tree update-version
set_line "$t/$L" update_interface_version "update_interface_version=2.1"
run python3 "$CHK" "$t"
check "L1: the update interface takes a version once one exists" 0 "public-surface-check: OK (6 checks)"

tree bad-forms
set_line "$t/$L" hdp_device_side_commit "hdp_device_side_commit=9f040ce"
set_line "$t/$L" hdp_device_side_release "hdp_device_side_release=main"
set_line "$t/$L" evidence_bundle_version "evidence_bundle_version=1.0"
set_line "$t/$L" station_record_version "station_record_version=0"
run python3 "$CHK" "$t"
check "L1: versions not of their form fail" 1 "FAIL L1" \
	"hdp_device_side_commit=9f040ce is not a 40-digit commit" \
	"hdp_device_side_release=main is not a go-xkms release tag" \
	"evidence_bundle_version=1.0 is not a positive whole number" \
	"station_record_version=0 is not a positive whole number"

tree unknown
printf 'api_version=1\n' >>"$t/$L"
run python3 "$CHK" "$t"
check "L1: an unknown key fails" 1 "FAIL L1" "api_version is not a key of the list" "ok L2"

tree twice
printf 'evidence_bundle_version=2\n' >>"$t/$L"
run python3 "$CHK" "$t"
check "L1: a key listed twice fails" 1 "FAIL L1" "lists evidence_bundle_version a second time"

tree not-kv
printf 'the update interface\n' >>"$t/$L"
run python3 "$CHK" "$t"
check "L1: a line that is not key=value fails" 1 "FAIL L1" "is not a key=value line"

tree no-list
rm "$t/$L"
run python3 "$CHK" "$t"
check "a tree without the list fails every check" 1 \
	"FAIL L1" "public-surface/surfaces.lock is missing" "FAIL L2" "no vendor format is pinned" \
	"FAIL G1" "no golden directory is named" "ok F1" "public-surface-check: 3 of 6 checks fail"

tree link-list
mv "$t/$L" "$t/$L.real"
ln -s surfaces.lock.real "$t/$L"
run python3 "$CHK" "$t"
check "a list that is a symlink fails" 1 "FAIL L1" "is not a regular file"

tree not-utf8
printf '\377\376\n' >>"$t/$L"
run python3 "$CHK" "$t"
check "a list that is not UTF-8 fails" 1 "FAIL L1" "is not UTF-8 text"

# L2: the vendor formats pinned, not versioned here.
for line in "boot_container_version=1:the boot container" "vendor_boot_container_version=2.0:the boot container" \
	"enclave_messages_version=1:the enclave's messages" "vendor_version=1:a vendor format"; do
	name=${line#*:}
	line=${line%%:*}
	key=${line%%=*}
	tree "vendor-$key"
	printf '%s\n' "$line" >>"$t/$L"
	run python3 "$CHK" "$t"
	check "L2: a vendor format given a version ($key) fails" 1 "ok L1" "FAIL L2" \
		"$key gives $name a version: a vendor format is pinned, not versioned here"
done

for key in vendor_pin_boot_container vendor_pin_enclave_messages; do
	tree "no-$key"
	set_line "$t/$L" "$key"
	run python3 "$CHK" "$t"
	check "L2: a vendor format without $key fails" 1 "FAIL L2" "names no pin: no $key"
	tree "empty-$key"
	set_line "$t/$L" "$key" "$key="
	run python3 "$CHK" "$t"
	check "L2: a vendor format with an empty $key fails" 1 "FAIL L2" "names no pin: no $key"
done

tree file-gone
rm "$t/secure-key-handling/ele-lib.lock"
run python3 "$CHK" "$t"
check "L2: a pin whose file is gone fails" 1 "FAIL L2" \
	"pin secure-key-handling/ele-lib.lock:ELE_COMMIT: secure-key-handling/ele-lib.lock is not a file in the tree"

tree key-gone
set_line "$t/secure-key-handling/ele-lib.lock" ELE_COMMIT
set_line "$t/scripts/ahab/requirements.txt" spsdk
run python3 "$CHK" "$t"
check "L2: a pin whose key is gone fails" 1 "FAIL L2" \
	"secure-key-handling/ele-lib.lock has no ELE_COMMIT line" \
	"scripts/ahab/requirements.txt has no spsdk line"

tree key-unread
set_line "$t/boot-container/inputs.lock" ele_version "ele_version=UNREAD"
set_line "$t/boot-container/inputs.lock" uboot_commit "uboot_commit="
run python3 "$CHK" "$t"
check "L2: a pin whose key has no value fails, for each format naming it" 1 "FAIL L2" \
	"the boot container: pin boot-container/inputs.lock:ele_version: boot-container/inputs.lock holds ele_version with no value" \
	"the enclave's messages: pin boot-container/inputs.lock:ele_version" \
	"holds uboot_commit with no value"

tree bad-pins
set_line "$t/$L" vendor_pin_boot_container "vendor_pin_boot_container=nocolon ../outside:key /etc/passwd:root boot-container:inputs.lock:x-y"
run python3 "$CHK" "$t"
check "L2: pins not naming a file in the tree fail" 1 "FAIL L2" \
	"pin 'nocolon' is not <file>:<key>" \
	"pin '../outside:key' names a file outside the tree" \
	"pin '/etc/passwd:root' names a file outside the tree" \
	"pin 'boot-container:inputs.lock:x-y' is not <file>:<key>"

tree pin-dir
set_line "$t/$L" vendor_pin_enclave_messages "vendor_pin_enclave_messages=secure-key-handling:ELE_COMMIT"
run python3 "$CHK" "$t"
check "L2: a pin naming a directory fails" 1 "FAIL L2" "secure-key-handling is not a file in the tree"

# G1: golden cases of each listed version.
G1="test/golden/evidence-bundle/v1"
tree no-goldens
rm -r "$t/test/golden"
run python3 "$CHK" "$t"
check "G1: a tree without the goldens fails" 1 "ok L1" "ok L2" "FAIL G1 goldens" \
	"the evidence bundle: $G1/ is missing: no golden of version 1" \
	"the provisioning record: test/golden/station-record/v1/ is missing: no golden of version 1" \
	"public-surface-check: 1 of 6 checks fail"

tree new-version
set_line "$t/$L" evidence_bundle_version "evidence_bundle_version=2"
run python3 "$CHK" "$t"
check "G1: a version raised without goldens of the new version fails" 1 "ok L1" "FAIL G1" \
	"the evidence bundle: test/golden/evidence-bundle/v2/ is missing: no golden of version 2"
mv "$t/$G1" "$t/test/golden/evidence-bundle/v2"
run python3 "$CHK" "$t"
check "G1: the raised version passes once its goldens are in place" 0 "ok G1 goldens" "public-surface-check: OK (6 checks)"

tree bad-version
set_line "$t/$L" evidence_bundle_version "evidence_bundle_version=1.0"
run python3 "$CHK" "$t"
check "G1: a version not of its form names no golden directory" 1 "FAIL L1" "FAIL G1" \
	"the evidence bundle: evidence_bundle_version names no version, so no golden directory can be named"

tree empty-goldens
rm -r "${t:?}/$G1"/*
run python3 "$CHK" "$t"
check "G1: a version directory without cases fails" 1 "FAIL G1" "the evidence bundle: $G1/ holds no golden case"

tree stray-goldens
printf 'note\n' >"$t/$G1/README"
ln -s rsa-ek-v2 "$t/$G1/alias"
run python3 "$CHK" "$t"
check "G1: a file or a link beside the cases fails" 1 "FAIL G1" \
	"the evidence bundle: $G1/ holds README, alias, not a case directory"

tree link-goldens
mv "$t/$G1" "$t/test/golden/evidence-bundle/real"
ln -s real "$t/$G1"
run python3 "$CHK" "$t"
check "G1: a version directory that is a symlink fails" 1 "FAIL G1" "the evidence bundle: $G1 is not a directory"

tree file-goldens
rm -r "${t:?}/$G1"
printf 'x\n' >"$t/$G1"
run python3 "$CHK" "$t"
check "G1: a version path that is a file fails" 1 "FAIL G1" "the evidence bundle: $G1 is not a directory"

# G1 for the provisioning record: each case is a regular <case>.json file.
R1="test/golden/station-record/v1"
tree no-record-goldens
rm -r "${t:?}/$R1"
run python3 "$CHK" "$t"
check "G1: a tree without the record goldens fails" 1 "ok L1" "FAIL G1" \
	"the provisioning record: $R1/ is missing: no golden of version 1" "public-surface-check: 1 of 6 checks fail"

tree record-new-version
set_line "$t/$L" station_record_version "station_record_version=2"
run python3 "$CHK" "$t"
check "G1: a record version raised without goldens of the new version fails" 1 "ok L1" "FAIL G1" \
	"the provisioning record: test/golden/station-record/v2/ is missing: no golden of version 2"
mv "$t/$R1" "$t/test/golden/station-record/v2"
run python3 "$CHK" "$t"
check "G1: the raised record version passes once its goldens are in place" 0 "ok G1 goldens" \
	"public-surface-check: OK (6 checks)"

tree record-empty
rm "${t:?}/$R1"/*
run python3 "$CHK" "$t"
check "G1: a record version directory without cases fails" 1 "FAIL G1" \
	"the provisioning record: $R1/ holds no golden case"

tree record-stray
printf 'note\n' >"$t/$R1/README"
mkdir "$t/$R1/case.json.d"
ln -s closed-a1.json "$t/$R1/alias.json"
printf '{}\n' >"$t/$R1/.json"
run python3 "$CHK" "$t"
check "G1: a non-JSON file, a directory, a link or a nameless .json beside the records fails" 1 "FAIL G1" \
	"the provisioning record: $R1/ holds .json, README, alias.json, case.json.d, not a case file <case>.json"

tree record-dir-case
rm "${t:?}/$R1"/*
mkdir "$t/$R1/closed-a1"
run python3 "$CHK" "$t"
check "G1: a record version holding only a directory has no case" 1 "FAIL G1" \
	"holds closed-a1, not a case file <case>.json" "the provisioning record: $R1/ holds no golden case"

# F1 to F3: the rules that bind from the freeze, once public-surface/freeze.lock
# is in the tree. Each frozen tree holds the record --freeze-record prints.
F="public-surface/freeze.lock"
# freeze <release>: append the record section of <release> for $t to its freeze
# record (the section is written to a file first: the check reads the tree).
freeze() {
	python3 "$CHK" --freeze-record "$1" "$t" >"$t.section" && cat "$t.section" >>"$t/$F"
}
# no_pre_freeze <name>: the last output does not say pre-freeze.
no_pre_freeze() {
	if [[ $OUT != *pre-freeze* ]]; then pass "$1"; else fail "$1" "$OUT"; fi
}
SR="test/golden/station-record/v1"

tree record-print
run python3 "$CHK" --freeze-record v1.0.0-rc1 "$t"
check "--freeze-record prints the release, each surface's version and each golden's sha256" 0 \
	"release v1.0.0-rc1" "surface hdp_device_side_release v0.64.2-alpha" "surface evidence_bundle_version 1" \
	"surface station_record_version 1" "surface update_interface_version none" \
	"$(sha256sum "$ROOT/$SR/closed-a1.json" | cut -d' ' -f1) $SR/closed-a1.json" \
	" $G1/rsa-ek-v2/d3-bundle.json"
expect "--freeze-record writes nothing in the tree" test ! -e "$t/$F"

tree record-failing
set_line "$t/$L" station_record_version
run python3 "$CHK" --freeze-record v1.0.0-rc1 "$t"
check "--freeze-record of a tree whose checks fail prints no record" 1 \
	"FAIL L1" "FAIL G1" "public-surface-check: no freeze record: 2 of 6 checks fail"
if [[ $OUT != *"release v1.0.0-rc1"* ]]; then
	pass "--freeze-record of a failing tree: no release line"
else
	fail "--freeze-record of a failing tree: no release line" "$OUT"
fi

tree record-link
ln -s d3-bundle.json "$t/$G1/rsa-ek-v2/alias.json"
run python3 "$CHK" --freeze-record v1.0.0-rc1 "$t"
check "--freeze-record refuses a symlink under test/golden/" 1 \
	"no freeze record: $G1/rsa-ek-v2/alias.json under test/golden/ is a symlink: a golden is a regular file"

run python3 "$CHK" --freeze-record "bad name" "$ROOT"
check "--freeze-record refuses a release name that is not one" 2 "'bad name' is not a release name"
run python3 "$CHK" --freeze-record "$ROOT"
check "--freeze-record without a release is a usage error" 2 "usage: public-surface-check.py [--freeze-record <release>] <tree>"

tree frozen
freeze v1.0.0-rc1
run python3 "$CHK" "$t"
check "a frozen tree that keeps its record passes" 0 "ok F1 no removal" "ok F2 majors" "ok F3 golden digests" \
	"public-surface-check: OK (6 checks)"
no_pre_freeze "a frozen tree's checks do not say pre-freeze"

freeze v1.0.0
run python3 "$CHK" "$t"
check "a later release appends its section and passes" 0 "public-surface-check: OK (6 checks)"
freeze v1.0.0
run python3 "$CHK" "$t"
check "F1: a release recorded twice fails" 1 "FAIL F1" "records release v1.0.0 a second time"

# F1: no surface removed.
tree frozen-removed
freeze v1.0.0-rc1
set_line "$t/$L" update_interface_version
run python3 "$CHK" "$t"
check "F1: a surface the record holds, gone from the list, fails" 1 "FAIL L1" "FAIL F1 no removal" \
	"update_interface_version, recorded at the freeze of v1.0.0-rc1, is gone from public-surface/surfaces.lock"
no_pre_freeze "F1: the failing frozen tree does not say pre-freeze"

tree frozen-no-list
freeze v1.0.0-rc1
rm "$t/$L"
run python3 "$CHK" "$t"
check "F1: a frozen tree without the list fails F1 too" 1 "FAIL F1" \
	"station_record_version of release v1.0.0-rc1 is listed nowhere" "public-surface-check: 4 of 6 checks fail"

# F2: each surface keeps its major.
for change in "hdp_device_side_release=v1.0.0" "evidence_bundle_format=trusted-imx95/endorse-evidence-2" \
	"update_interface_version=3.0"; do
	key=${change%%=*}
	tree "frozen-major-$key"
	set_line "$t/$L" update_interface_version "update_interface_version=2.1"
	freeze v1.0.0-rc1
	set_line "$t/$L" "$key" "$change"
	run python3 "$CHK" "$t"
	check "F2: $change changes the major and fails" 1 "ok L1" "FAIL F2 majors" "$change is not of the major of $key=" \
		"recorded at the freeze of v1.0.0-rc1: an incompatible change needs a new major version" \
		"public-surface-check: 1 of 6 checks fail"
done

tree frozen-bundle-version
freeze v1.0.0-rc1
cp -R "$t/$G1" "$t/test/golden/evidence-bundle/v2"
set_line "$t/$L" evidence_bundle_version "evidence_bundle_version=2"
run python3 "$CHK" "$t"
check "F2: a raised bundle version, its goldens in place, is a new major and fails" 1 "ok G1" "ok F3" \
	"FAIL F2" "evidence_bundle_version=2 is not of the major of evidence_bundle_version=1"

tree frozen-minor
set_line "$t/$L" update_interface_version "update_interface_version=2.1"
freeze v1.0.0-rc1
set_line "$t/$L" update_interface_version "update_interface_version=2.3"
set_line "$t/$L" hdp_device_side_release "hdp_device_side_release=v0.65.0"
set_line "$t/$L" hdp_device_side_commit "hdp_device_side_commit=1111111111111111111111111111111111111111"
run python3 "$CHK" "$t"
check "F2: a change within the major (a minor, another commit) passes" 0 "ok F2 majors" "public-surface-check: OK (6 checks)"

# F3: no golden of the record edited or removed; a new case is additive.
tree frozen-edited
freeze v1.0.0-rc1
printf ' \n' >>"$t/$SR/closed-a1.json"
run python3 "$CHK" "$t"
check "F3: an edited golden fails" 1 "ok G1" "FAIL F3 golden digests" \
	"$SR/closed-a1.json, a golden of release v1.0.0-rc1, is edited" "a golden of an earlier release is never edited"

tree frozen-gone
freeze v1.0.0-rc1
rm "$t/$G1/ecc-ek-v3/d3-bundle.json"
run python3 "$CHK" "$t"
check "F3: a removed golden fails" 1 "FAIL F3" "$G1/ecc-ek-v3/d3-bundle.json, a golden of release v1.0.0-rc1, is gone"

tree frozen-link
freeze v1.0.0-rc1
mv "$t/$SR/closed-b0.json" "$t/closed-b0.json"
ln -s ../../../../closed-b0.json "$t/$SR/closed-b0.json"
run python3 "$CHK" "$t"
check "F3: a golden replaced by a symlink to the same bytes fails" 1 "FAIL F3" \
	"$SR/closed-b0.json, a golden of release v1.0.0-rc1, is not a regular file"

tree frozen-added
freeze v1.0.0-rc1
cp "$t/$SR/closed-a1.json" "$t/$SR/closed-a1-second.json"
run python3 "$CHK" "$t"
check "F3: a golden case added beside the recorded ones passes" 0 "ok F3" "public-surface-check: OK (6 checks)"

tree frozen-two-digests
freeze v1.0.0-rc1
printf 'release v1.0.0\nsurface station_record_version 1\ngolden %s %s\n' "$(printf '0%.0s' {1..64})" \
	"$SR/closed-a1.json" >>"$t/$F"
run python3 "$CHK" "$t"
check "F3: a record holding two digests for one golden fails" 1 "FAIL F3" \
	"records two digests for $SR/closed-a1.json (v1.0.0-rc1 and v1.0.0)"

# The record's own form, judged by F1.
for bad in "bogus line:is not a release, surface or golden line" \
	"golden abc $SR/closed-a1.json:holds no sha256 for $SR/closed-a1.json" \
	"golden $(printf 'a%.0s' {1..64}) ../outside.json:names ../outside.json, which is not a path under test/golden/" \
	"golden $(printf 'a%.0s' {1..64}) docs/x.json:names docs/x.json, which is not a path under test/golden/" \
	"surface station_record_version 2:records station_record_version a second time in its release" \
	"release bad/name:is not a release, surface or golden line"; do
	line=${bad%%:*}
	tree frozen-form
	freeze v1.0.0-rc1
	printf '%s\n' "$line" >>"$t/$F"
	run python3 "$CHK" "$t"
	check "F1: a record line '$line' fails" 1 "FAIL F1" "${bad#*:}"
done

tree frozen-before
printf 'surface station_record_version 1\n' >"$t/$F"
freeze v1.0.0-rc1
run python3 "$CHK" "$t"
check "F1: a line before any release line fails" 1 "FAIL F1" "public-surface/freeze.lock:1 comes before any release line"

tree frozen-empty
printf '# no release yet\n' >"$t/$F"
run python3 "$CHK" "$t"
check "F1: a record with no release fails" 1 "FAIL F1" "public-surface/freeze.lock records no release"
no_pre_freeze "F1: an empty record is not pre-freeze"

tree frozen-bare
printf 'release v1.0.0-rc1\n' >"$t/$F"
run python3 "$CHK" "$t"
check "F1: a release recording no surface fails" 1 "FAIL F1" "release v1.0.0-rc1 records no surface"

tree frozen-link-record
freeze v1.0.0-rc1
mv "$t/$F" "$t/$F.real"
ln -s freeze.lock.real "$t/$F"
run python3 "$CHK" "$t"
check "F1: a record that is a symlink fails" 1 "FAIL F1" "public-surface/freeze.lock is not a regular file"

tree frozen-not-utf8
freeze v1.0.0-rc1
printf '\377\376\n' >>"$t/$F"
run python3 "$CHK" "$t"
check "F1: a record that is not UTF-8 fails" 1 "FAIL F1" "public-surface/freeze.lock is not UTF-8 text"

# Usage and unreadable trees exit 2.
run python3 "$CHK"
check "no tree is a usage error" 2 "usage: public-surface-check.py [--freeze-record <release>] <tree>"
run python3 "$CHK" "$TMP_ROOT/absent"
check "a tree that does not exist exits 2" 2 "not a readable directory"
if [ "$(id -u)" != 0 ]; then
	tree unreadable
	chmod 000 "$t/$L"
	run python3 "$CHK" "$t"
	chmod 644 "$t/$L"
	check "an unreadable list exits 2" 2 "public-surface-check:" "Permission denied"
fi

finish
