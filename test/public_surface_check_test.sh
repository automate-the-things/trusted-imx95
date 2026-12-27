#!/usr/bin/env bash
# scripts/public-surface-check.py: the repository passes, and scratch trees
# that break the list (a surface without a version, an unknown key, a key
# twice, a bundle format or version that differs from the reader's, a vendor
# format given a version, a vendor pin whose file or key is gone, none on a
# surface other than the update interface, an unreadable tree) fail.
# --freeze-record prints a record of a tree and writes nothing, and refuses a
# bad release name and a tree it cannot record. A scratch tree that holds its
# own record passes; one that then drops a surface, changes a major, or edits or
# removes a recorded golden fails, as does a malformed record. A record that is
# not a regular file of the tree is refused. The repository is held to the
# checks of the tree it is, with a record or without one.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/public-surface-check.py"
LIST=public-surface/surfaces.lock
FREEZE=public-surface/freeze.lock
GOLDEN=test/fixtures/golden

# tree <dir>: a scratch tree holding the list and every file it reads.
tree() {
	local d=$1
	mkdir -p "$d/public-surface" "$d/scripts/ahab" "$d/boot-container" "$d/secure-key-handling"
	cp "$ROOT/$LIST" "$d/$LIST"
	cp "$ROOT/scripts/device-lifecycle-capture-check.py" "$d/scripts/"
	cp "$ROOT/scripts/ahab/requirements.txt" "$d/scripts/ahab/"
	cp "$ROOT/boot-container/inputs.lock" "$d/boot-container/"
	cp "$ROOT/secure-key-handling/ele-lib.lock" "$d/secure-key-handling/"
	mkdir -p "$d/test/fixtures"
	cp -R "$ROOT/$GOLDEN" "$d/test/fixtures/"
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

# record <dir> <release>: append the tree's own record to its freeze record.
record() {
	python3 -I "$CHK" --freeze-record "$2" "$1" >"$TMP_ROOT/section" || return 1
	cat "$TMP_ROOT/section" >>"$1/$FREEZE"
}

# stable <dir>: a scratch tree whose go-xkms release --freeze-record accepts.
stable() {
	tree "$1"
	put "$1" hdp_device_side_release v1.2.3
}

# frozen <dir>: a scratch tree that holds its own freeze record.
frozen() {
	stable "$1"
	record "$1" r1 || fail "a scratch tree is recorded"
}

# unrecorded <dir> <kind>: drop every line of that kind from the freeze record.
unrecorded() {
	local d=$1 k=$2 line
	: >"$d/new"
	while IFS= read -r line; do
		case $line in "$k "*) ;; *) printf '%s\n' "$line" >>"$d/new" ;; esac
	done <"$d/$FREEZE"
	mv "$d/new" "$d/$FREEZE"
}

# lacks <name> <substring>: the last run's output does not hold <substring>.
lacks() {
	if [[ "$OUT" == *"$2"* ]]; then fail "$1" "output holds '$2'"; else pass "$1"; fi
}

# marked: the last run printed three check lines, each ending in pre-freeze.
marked() {
	local line n=0
	while IFS= read -r line; do
		case $line in
		"ok "*pre-freeze) n=$((n + 1)) ;;
		"ok "* | "FAIL "*) return 1 ;;
		esac
	done <<<"$OUT"
	[ "$n" -eq 3 ]
}

# refused <name> <rc> <message> <arg...>: --freeze-record exits <rc>, says
# <message> on standard error and prints nothing on standard output.
refused() {
	local name=$1 rc=$2 want=$3
	shift 3
	RC=0
	python3 -I "$CHK" --freeze-record "$@" >"$TMP_ROOT/stdout" 2>"$TMP_ROOT/stderr" || RC=$?
	OUT=$(cat "$TMP_ROOT/stderr")
	check "$name" "$rc" "$want"
	expect "$name: nothing on standard output" test ! -s "$TMP_ROOT/stdout"
}

run python3 -I "$CHK" "$ROOT"
if [ -e "$ROOT/$FREEZE" ] || [ -L "$ROOT/$FREEZE" ]; then
	check "the repository keeps its public surface list and its freeze record" 0 \
		"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" \
		"ok F1 no removal" "ok F2 majors" "ok F3 golden digests" "public-surface-check: OK (6 checks"
	lacks "the repository prints no pre-freeze" "pre-freeze"
else
	check "the repository keeps its public surface list" 0 \
		"ok L1 surfaces" "ok L2 vendor pins" "ok G1 goldens" "public-surface-check: OK (3 checks"
	expect "the repository prints pre-freeze on each check line" marked
	expect "the repository holds no freeze record" test ! -e "$ROOT/$FREEZE"
fi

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

t="$TMP_ROOT/notkv"
tree "$t"
listed "$t" "station_record_version"
run python3 -I "$CHK" "$t"
check "a line that is not key=value fails" 1 "FAIL L1 surfaces" ": not a key=value line" "1 of 3 checks fail"

t="$TMP_ROOT/commit"
tree "$t"
put "$t" hdp_device_side_commit 0123abc
run python3 -I "$CHK" "$t"
check "a commit that is not 40 digits fails" 1 "FAIL L1 surfaces" \
	"hdp_device_side_commit is not a 40-digit commit" "1 of 3 checks fail"

t="$TMP_ROOT/notnumber"
tree "$t"
put "$t" evidence_bundle_version 1.0
put "$t" station_record_version 1.0
put "$t" update_interface_version later
run python3 -I "$CHK" "$t"
check "a version that is not a whole number fails" 1 "FAIL L1 surfaces" \
	"evidence_bundle_version is not a whole number" "station_record_version is not a whole number" \
	"update_interface_version is neither none nor a whole number" "1 of 3 checks fail"

t="$TMP_ROOT/noconstant"
tree "$t"
printf 'VERSION = 1\n' >"$t/scripts/device-lifecycle-capture-check.py"
run python3 -I "$CHK" "$t"
check "a reader without FORMAT fails" 1 "scripts/device-lifecycle-capture-check.py holds no FORMAT" "1 of 3 checks fail"
printf 'FORMAT = "trusted-imx95/endorse-evidence"\n' >"$t/scripts/device-lifecycle-capture-check.py"
run python3 -I "$CHK" "$t"
check "a reader without VERSION fails" 1 "scripts/device-lifecycle-capture-check.py holds no VERSION" "1 of 3 checks fail"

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
check "a tree with no list fails" 1 "no public-surface/surfaces.lock" "pre-freeze" "1 of 3 checks fail"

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

t="$TMP_ROOT/badpin"
tree "$t"
put "$t" vendor_pin_boot_container "nocolon :nofile nokey:"
run python3 -I "$CHK" "$t"
check "a pin that is not <file>:<key> fails" 1 "FAIL L2 vendor pins" \
	"vendor_pin_boot_container: nocolon is not <file>:<key>" "vendor_pin_boot_container: :nofile is not <file>:<key>" \
	"vendor_pin_boot_container: nokey: is not <file>:<key>" "1 of 3 checks fail"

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

# unlistable <name> <dir> <arg...>: with <dir> of the tree t unlistable, the check
# exits 2, names the directory and prints no traceback.
unlistable() {
	local name=$1 dir=$2
	shift 2
	if [ "$(id -u)" = 0 ]; then
		echo "skip: uid 0 can list any directory ($name)"
		return
	fi
	chmod 000 "$t/$dir"
	run python3 -I "$CHK" "$@" "$t"
	chmod 755 "$t/$dir"
	check "$name exits 2" 2 "public-surface-check: " "Permission denied" "$dir"
	lacks "$name: no traceback" "Traceback"
}

t="$TMP_ROOT/unlistable"
stable "$t"
unlistable "a golden version directory that cannot be listed" "$GOLDEN/evidence-bundle/v1"
unlistable "--freeze-record on a case directory that cannot be listed" "$GOLDEN/evidence-bundle/v1/rsa-ek-v2" \
	--freeze-record r1

run python3 -I "$CHK" "$TMP_ROOT/does-not-exist"
check "an unreadable tree exits 2" 2 "not a readable directory"

run python3 -I "$CHK"
check "no argument exits 2" 2 "usage: public-surface-check.py"

# The record --freeze-record prints.

t="$TMP_ROOT/rec"
stable "$t"
cp -R "$t" "$TMP_ROOT/rec.before"
python3 -I "$CHK" --freeze-record r1 "$t" >"$TMP_ROOT/rec1"
expect "--freeze-record exits 0" test "$?" -eq 0
python3 -I "$CHK" --freeze-record r1 "$t" >"$TMP_ROOT/rec2"
expect "--freeze-record leaves the tree unchanged" diff -r "$TMP_ROOT/rec.before" "$t"
expect "--freeze-record gives the same bytes twice" cmp "$TMP_ROOT/rec1" "$TMP_ROOT/rec2"
run cat "$TMP_ROOT/rec1"
check "the record holds the release, the surfaces and the writer's inputs" 0 "release r1" \
	"surface hdp_device_side_release " "surface hdp_device_side_commit " "surface evidence_bundle_format " \
	"surface evidence_bundle_version 1" "surface station_record_version 1" "surface update_interface_version none" \
	$'\npin go-xkms 1\ngolden ' " $GOLDEN/evidence-bundle/v1.inputs/rsa-ek-v2/sig.dat"
lacks "the record holds no vendor pin" "vendor_pin"
expect "the record has one golden line per file" test \
	"$(find "$t/$GOLDEN" -type f | wc -l)" -eq "$(grep -c '^golden ' "$TMP_ROOT/rec1")"

refused "--freeze-record with an empty name exits 2" 2 "release name is empty" "" "$t"
refused "--freeze-record with a space in the name exits 2" 2 "holds whitespace" "r 1" "$t"
refused "--freeze-record with a control character in the name exits 2" 2 "control character" $'r\0011' "$t"
refused "--freeze-record with no tree exits 2" 2 "usage: public-surface-check.py" r1
refused "--freeze-record on an unreadable tree exits 2" 2 "not a readable directory" r1 "$TMP_ROOT/does-not-exist"

t="$TMP_ROOT/rec-l1"
stable "$t"
without "$t" station_record_version
refused "--freeze-record on a tree with an L1 fault exits 1" 1 "station_record_version has no version" r1 "$t"

t="$TMP_ROOT/rec-nolist"
stable "$t"
rm "$t/$LIST"
refused "--freeze-record on a tree with no list exits 1" 1 "no $LIST" r1 "$t"

t="$TMP_ROOT/rec-g1"
stable "$t"
rm -r "$t/$GOLDEN/station-record/v1"
refused "--freeze-record on a tree with a G1 fault exits 1" 1 "station-record/v1 is missing" r1 "$t"

t="$TMP_ROOT/rec-link"
stable "$t"
ln -s after-a1.json "$t/$GOLDEN/station-record/v1/link.json"
refused "--freeze-record on a golden that is a symbolic link exits 1" 1 "link.json is a symbolic link" r1 "$t"

t="$TMP_ROOT/rec-linked-root"
stable "$t"
mv "$t/$GOLDEN" "$t/moved"
ln -s ../../moved "$t/$GOLDEN"
refused "--freeze-record on a linked golden directory exits 1" 1 "$GOLDEN is reached through a symbolic link" r1 "$t"

t="$TMP_ROOT/rec-bytes"
stable "$t"
: >"$t/$GOLDEN/station-record/v1/"$'\377.json'
refused "--freeze-record on a golden's name that is not UTF-8 exits 1" 1 "has a name that is not UTF-8" r1 "$t"

t="$TMP_ROOT/rec-fifo"
stable "$t"
mkfifo "$t/$GOLDEN/station-record/v1/pipe.json"
refused "--freeze-record on a golden that is a named pipe exits 1" 1 \
	"$GOLDEN/station-record/v1/pipe.json is not a regular file" r1 "$t"

t="$TMP_ROOT/rec-control"
stable "$t"
: >"$t/$GOLDEN/station-record/v1/"$'a\nb.json'
refused "--freeze-record on a control character in a golden's name exits 1" 1 "has a control character in its name" r1 "$t"

t="$TMP_ROOT/rec-empty"
stable "$t"
mkdir "$t/$GOLDEN/evidence-bundle/v1/empty"
refused "--freeze-record on an empty case directory exits 1" 1 \
	"$GOLDEN/evidence-bundle/v1/empty is an empty directory" r1 "$t"

t="$TMP_ROOT/rec-empty-deep"
stable "$t"
mkdir -p "$t/$GOLDEN/evidence-bundle/v1/case/empty"
refused "--freeze-record on an empty directory one level deeper exits 1" 1 \
	"$GOLDEN/evidence-bundle/v1/case/empty is an empty directory" r1 "$t"

t="$TMP_ROOT/rec-empty-link"
stable "$t"
mkdir "$t/empty"
ln -s ../../../../../empty "$t/$GOLDEN/evidence-bundle/v1/link"
refused "--freeze-record on a link to an empty directory exits 1" 1 "v1/link is a symbolic link" r1 "$t"
lacks "a link to an empty directory is one fault" "is an empty directory"

t="$TMP_ROOT/rec-nofile"
stable "$t"
rm -r "${t:?}/$GOLDEN"
mkdir -p "$t/$GOLDEN/evidence-bundle/v1/empty" "$t/$GOLDEN/station-record/v1/empty"
refused "--freeze-record on goldens that hold no file exits 1" 1 "$GOLDEN holds no file" r1 "$t"

# The go-xkms release a record can be made with.

t="$TMP_ROOT/rec-pin"
stable "$t"
for v in v1.0.0-rc.1 v1.0.0 v1.2.0 v1.3.0-alpha v2.0.0; do
	put "$t" hdp_device_side_release "$v"
	run python3 -I "$CHK" --freeze-record r1 "$t"
	major=${v#v}
	check "--freeze-record on go-xkms $v records its MAJOR" 0 "pin go-xkms ${major%%.*}"$'\n'
done
for v in v0.67.0-alpha v0.99.0 v0.99.0-rc.1 v1.0.0-alpha v1.0.0-rc v1.0.0-rc.1.2; do
	put "$t" hdp_device_side_release "$v"
	refused "--freeze-record on go-xkms $v exits 1" 1 "hdp_device_side_release $v is below v1.0.0" r1 "$t"
done
for v in 1.2.3 v1 v1.2 v01.2.3 v1.2.3- v1.2.3+build main; do
	put "$t" hdp_device_side_release "$v"
	refused "--freeze-record on the go-xkms release $v exits 1" 1 "$v is not vMAJOR.MINOR.PATCH" r1 "$t"
done

# The repository's own list is refused for as long as its go-xkms release is below 1.0.
t="$TMP_ROOT/rec-today"
tree "$t"
if grep -q '^hdp_device_side_release=v0\.' "$t/$LIST"; then
	refused "--freeze-record on the repository's list exits 1" 1 "is below v1.0.0" r1 "$t"
else
	echo "skip: the repository's go-xkms release is not below 1.0"
fi

# A tree that holds a record.

t="$TMP_ROOT/frozen"
frozen "$t"
run python3 -I "$CHK" "$t"
check "a tree that holds its own record passes" 0 "ok F1 no removal" "ok F2 majors" "ok F3 golden digests" \
	"public-surface-check: OK (6 checks"
lacks "a tree that holds a record is not pre-freeze" "pre-freeze"

ln -s frozen "$TMP_ROOT/frozen-link"
run python3 -I "$CHK" "$TMP_ROOT/frozen-link"
check "a link to a tree that holds its own record passes" 0 "public-surface-check: OK (6 checks"

# The record has to be a regular file of the tree. The same record passes as a
# file, so each case below fails only because of the link.

t="$TMP_ROOT/linked-record"
tree "$t"
cp "$TMP_ROOT/frozen/$FREEZE" "$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "another tree's record passes as a regular file" 0 "public-surface-check: OK (6 checks"
rm "$t/$FREEZE"
ln -s "$TMP_ROOT/frozen/$FREEZE" "$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "a record that is a link to another tree's record exits 2" 2 "$FREEZE is not a regular file of the tree"

t="$TMP_ROOT/linked-inside"
frozen "$t"
mv "$t/$FREEZE" "$t/public-surface/other.lock"
ln -s other.lock "$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "a record that is a link to another file of the tree exits 2" 2 "$FREEZE is not a regular file of the tree"

t="$TMP_ROOT/linked-surface"
frozen "$t"
mv "$t/public-surface" "$TMP_ROOT/surface-target"
ln -s "$TMP_ROOT/surface-target" "$t/public-surface"
run python3 -I "$CHK" "$t"
check "a record in a linked public-surface directory exits 2" 2 "$FREEZE is not a regular file of the tree"

t="$TMP_ROOT/frozen-nolist"
frozen "$t"
rm "$t/$LIST"
run python3 -I "$CHK" "$t"
check "a tree that holds a record and no list fails" 1 "no $LIST" "1 of 6 checks fail"

t="$TMP_ROOT/f1"
frozen "$t"
without "$t" station_record_version
run python3 -I "$CHK" "$t"
check "F1: a recorded surface gone from the list fails" 1 "FAIL F1 no removal" \
	"station_record_version is recorded for r1 and gone from the list" "ok F2 majors"

t="$TMP_ROOT/f2"
frozen "$t"
put "$t" station_record_version 2
cp -R "$t/$GOLDEN/station-record/v1" "$t/$GOLDEN/station-record/v2"
run python3 -I "$CHK" "$t"
check "F2: a changed version fails, and only F2" 1 "FAIL F2 majors" \
	"station_record_version is 2, recorded as 1 for r1" "1 of 6 checks fail"

t="$TMP_ROOT/f2-none"
frozen "$t"
put "$t" update_interface_version 1
run python3 -I "$CHK" "$t"
check "F2: none equals only none" 1 "update_interface_version is 1, recorded as none" "1 of 6 checks fail"

t="$TMP_ROOT/f2-xkms"
frozen "$t"
put "$t" hdp_device_side_release v9.0.0
put "$t" hdp_device_side_commit 0123456789012345678901234567890123456789
run python3 -I "$CHK" "$t"
check "F2: a changed go-xkms release and commit pass" 0 "ok F2 majors" "OK (6 checks"

t="$TMP_ROOT/f3-edit"
frozen "$t"
printf '\n' >>"$t/$GOLDEN/station-record/v1/after-a1.json"
run python3 -I "$CHK" "$t"
check "F3: an edited golden fails" 1 "FAIL F3 golden digests" \
	"after-a1.json differs from the digest recorded for r1" "1 of 6 checks fail"

t="$TMP_ROOT/f3-gone"
frozen "$t"
rm "$t/$GOLDEN/station-record/v1/after-a1.json"
run python3 -I "$CHK" "$t"
check "F3: a removed golden fails" 1 "FAIL F3 golden digests" \
	"after-a1.json, recorded for r1, is missing" "1 of 6 checks fail"

t="$TMP_ROOT/f3-link"
frozen "$t"
mv "$t/$GOLDEN/station-record/v1/after-a1.json" "$t/moved.json"
ln -s ../../../../../moved.json "$t/$GOLDEN/station-record/v1/after-a1.json"
run python3 -I "$CHK" "$t"
check "F3: a golden that became a symbolic link fails" 1 "is not a regular file of the tree" "1 of 6 checks fail"

t="$TMP_ROOT/f3-second"
frozen "$t"
printf '{}\n' >"$t/$GOLDEN/station-record/v1/new.json"
run python3 -I "$CHK" "$t"
check "a new golden beside the recorded ones passes" 0 "OK (6 checks"
record "$t" r2 || fail "a second section is recorded"
run python3 -I "$CHK" "$t"
check "a record of two sections passes" 0 "OK (6 checks"
printf '\n' >>"$t/$GOLDEN/station-record/v1/new.json"
run python3 -I "$CHK" "$t"
check "F3: an edited golden of the second section fails" 1 "FAIL F3 golden digests" \
	"new.json differs from the digest recorded for r2" "1 of 6 checks fail"

# Malformed records are faults of F1. The scratch tree is the same for all.

t="$TMP_ROOT/malformed"
frozen "$t"
cp "$t/$FREEZE" "$TMP_ROOT/good"
zeros=$(printf '%064d' 0)

# malformed <name> <message>: the tree's record fails F1 with <message>.
malformed() {
	run python3 -I "$CHK" "$t"
	check "F1: $1 fails" 1 "FAIL F1 no removal" "$2"
}

# with_line <name> <line> <message>: the good record and one more line.
with_line() {
	cp "$TMP_ROOT/good" "$t/$FREEZE"
	printf '%s\n' "$2" >>"$t/$FREEZE"
	malformed "$1" "$3"
}

with_line "an unknown line" "image x" "not a release, surface, pin or golden line"
with_line "a release line with no name" "release" "malformed release line"
with_line "a release name that holds a space" "release a b" "malformed release line"
with_line "a surface line with no value" "surface update_interface_version" "malformed surface line"
with_line "a vendor pin in the record" "surface vendor_pin_boot_container x" "is a vendor pin, not a surface"
with_line "a surface recorded twice in a section" "surface station_record_version 1" \
	"surface station_record_version recorded twice"
with_line "a pin line recorded twice" "pin go-xkms 1" "pin go-xkms recorded twice in one section"
with_line "a pin of another name" "pin other 1" "the pin is not of go-xkms"
with_line "a pin line with no MAJOR" "pin go-xkms" "malformed pin line"
with_line "a pin line that holds a tag" "pin go-xkms v1.2.3" "malformed pin line"
with_line "a pin line with MAJOR 0" "pin go-xkms 0" "malformed pin line"
with_line "a pin line with one field too many" "pin go-xkms 1 2" "malformed pin line"
with_line "a short digest" "golden abc $GOLDEN/x" "not 64 lowercase hex digits"
with_line "an uppercase digest" "golden ${zeros%0}A $GOLDEN/x" "not 64 lowercase hex digits"
with_line "an absolute golden path" "golden $zeros /$GOLDEN/x" "the golden path is absolute"
with_line "a golden path that holds .." "golden $zeros $GOLDEN/../x" "the golden path holds .."
with_line "a golden path outside the goldens" "golden $zeros test/lib.sh" "is not under $GOLDEN/"

{
	printf 'surface update_interface_version none\n'
	cat "$TMP_ROOT/good"
} >"$t/$FREEZE"
malformed "a line before the first release" "surface line before the first release line"

: >"$t/$FREEZE"
malformed "an empty record" "holds no release section"

printf '# a comment\n\n' >"$t/$FREEZE"
malformed "a record of comments only" "holds no release section"

cp "$TMP_ROOT/good" "$t/$FREEZE"
unrecorded "$t" surface
malformed "a first section with no surface" "the first section has no surface line"

cp "$TMP_ROOT/good" "$t/$FREEZE"
unrecorded "$t" pin
malformed "a first section with no pin" "the first section has no pin line of go-xkms"
printf 'release r2\npin go-xkms 1\n' >>"$t/$FREEZE"
malformed "a pin in the second section only" "the first section has no pin line of go-xkms"

cp "$TMP_ROOT/good" "$t/$FREEZE"
unrecorded "$t" golden
malformed "a first section with no golden" "the first section has no golden line"

{
	printf '# a comment\n\n'
	cat "$TMP_ROOT/good"
} >"$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "comments and blank lines in a record are ignored" 0 "OK (6 checks"

printf '\377\n' >>"$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "a record that is not UTF-8 exits 2" 2 "$FREEZE: not UTF-8"

rm "$t/$FREEZE"
mkdir "$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "a record that is a directory exits 2" 2 "$FREEZE is not a regular file of the tree"

rmdir "$t/$FREEZE"
ln -s gone "$t/$FREEZE"
run python3 -I "$CHK" "$t"
check "a record that is a dangling link exits 2" 2 "$FREEZE is not a regular file of the tree"

finish
