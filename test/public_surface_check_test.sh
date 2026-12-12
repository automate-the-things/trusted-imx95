#!/usr/bin/env bash
# Unit test of scripts/public-surface-check.py: the repository's list of public
# surfaces passes, and scratch trees that break each rule of L1 (each surface
# listed with its version), L2 (the vendor formats pinned, not versioned) and
# G1 (golden cases of each listed version) fail with the fault named. Writes
# only under $TMP_ROOT.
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
	"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" "public-surface-check: OK (3 checks)"

tree base
run python3 "$CHK" "$t"
check "a scratch copy of the list and its pinned files passes" 0 "public-surface-check: OK (3 checks)"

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
check "L1: the update interface takes a version once one exists" 0 "public-surface-check: OK (3 checks)"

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
	"FAIL G1" "no golden directory is named" "public-surface-check: 3 of 3 checks fail"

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
	"public-surface-check: 1 of 3 checks fail"

tree new-version
set_line "$t/$L" evidence_bundle_version "evidence_bundle_version=2"
run python3 "$CHK" "$t"
check "G1: a version raised without goldens of the new version fails" 1 "ok L1" "FAIL G1" \
	"the evidence bundle: test/golden/evidence-bundle/v2/ is missing: no golden of version 2"
mv "$t/$G1" "$t/test/golden/evidence-bundle/v2"
run python3 "$CHK" "$t"
check "G1: the raised version passes once its goldens are in place" 0 "ok G1 goldens" "public-surface-check: OK (3 checks)"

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
	"the provisioning record: $R1/ is missing: no golden of version 1" "public-surface-check: 1 of 3 checks fail"

tree record-new-version
set_line "$t/$L" station_record_version "station_record_version=2"
run python3 "$CHK" "$t"
check "G1: a record version raised without goldens of the new version fails" 1 "ok L1" "FAIL G1" \
	"the provisioning record: test/golden/station-record/v2/ is missing: no golden of version 2"
mv "$t/$R1" "$t/test/golden/station-record/v2"
run python3 "$CHK" "$t"
check "G1: the raised record version passes once its goldens are in place" 0 "ok G1 goldens" \
	"public-surface-check: OK (3 checks)"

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

# Usage and unreadable trees exit 2.
run python3 "$CHK"
check "no tree is a usage error" 2 "usage: public-surface-check.py <tree>"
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
