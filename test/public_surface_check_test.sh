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
	"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" "public-surface-check: OK (3 checks"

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

finish
