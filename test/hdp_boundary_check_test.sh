#!/usr/bin/env bash
# Unit tests of scripts/hdp-boundary-check.py: the repository keeps the
# hsm-device-protocol row, and fixture trees that break each check (B1 to B6)
# fail with the check named. Offline; writes only under $TMP_ROOT.
# The recipe fixtures hold ${VAR} text that must reach the .bb file unexpanded.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/hdp-boundary-check.py"

# A tree holding the files the check reads, copied from the repository.
tree() {
	mkdir -p "$1/docs/references"
	cp "$ROOT/docs/SPEC.md" "$1/docs/"
	cp "$ROOT/docs/references/README.md" "$1/docs/references/"
	cp -R "$ROOT/docs/hsm-device-protocol" "$1/docs/"
	list_pin "$1" none none
}

# list_pin <tree> <release> <commit>: the surface list of the tree, holding the go-xkms pin.
list_pin() {
	mkdir -p "$1/public-surface"
	printf '# the list\nhdp_device_side_release=%s\nhdp_device_side_commit=%s\n' "$2" "$3" >"$1/public-surface/surfaces.lock"
}

run python3 "$CHK" "$ROOT"
check "the repository keeps the hsm-device-protocol row" 0 \
	"ok B1 row" "ok B2 missing" "ok B3 no-protocol" "ok B4 owner" "ok B5 release" "ok B6 version" "hdp-boundary-check: OK (6 checks"

t="$TMP_ROOT/good"
tree "$t"
run python3 "$CHK" "$t"
check "a copy of the row's files keeps the row; with no recipe B5 says xkmsd is missing" 0 \
	"ok B5 release" "no xkmsd recipe yet: missing" "hdp-boundary-check: OK (6 checks"

t="$TMP_ROOT/b1"
tree "$t"
python3 - "$t/docs/SPEC.md" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read().replace("go-xkms #1521", "go-xkms #1")
open(p, "w", encoding="utf-8").write(s)
EOF
run python3 "$CHK" "$t"
check "B1: a row that drops go-xkms #1521 fails" 1 "FAIL B1 row" "go-xkms #1521 owns the open questions"

# The row and the documents may name the open issue go-xkms#1573 instead; another number does not count.
for n in 1573 15731; do
	t="$TMP_ROOT/successor-$n"
	tree "$t"
	python3 - "$n" "$t/docs/SPEC.md" "$t"/docs/hsm-device-protocol/*.md <<'EOF'
import re, sys
for p in sys.argv[2:]:
    s = open(p, encoding="utf-8").read()
    s, n = re.subn(r"go-xkms ?#(?:1521|1573)\b", "go-xkms#" + sys.argv[1], s)
    assert n, p
    open(p, "w", encoding="utf-8").write(s)
EOF
done
run python3 "$CHK" "$TMP_ROOT/successor-1573"
check "B1 and B4: go-xkms#1573 in place of go-xkms #1521 passes" 0 "ok B1 row" "ok B4 owner"
run python3 "$CHK" "$TMP_ROOT/successor-15731"
check "B1 and B4: another issue number fails" 1 "FAIL B1 row" "FAIL B4 owner"

# The ruling numbers and the issue reference are cited, but not with the statements they back.
t="$TMP_ROOT/b1-statements"
tree "$t"
python3 - "$t/docs/SPEC.md" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = s.replace("The HSM is an xkmsd node (owner", "The HSM is a device (owner").replace("go-xkms's open questions (go-xkms #1521)", "go-xkms's questions (go-xkms #1521)")
s = s.replace("which go-xkms still owns.", "which go-xkms still owns. The open questions are listed elsewhere.")
open(p, "w", encoding="utf-8").write(s)
EOF
run python3 "$CHK" "$t"
check "B1: the rulings and #1521 cited without their statements fail" 1 "FAIL B1 row" \
	"not in the sentence that states the HSM is an xkmsd node" "not in the sentence that states go-xkms #1521 owns the open questions"

# A sentence that starts with go-xkms must not join the open-question sentence before it.
t="$TMP_ROOT/b1-go-xkms-sentence"
tree "$t"
python3 - "$t/docs/SPEC.md" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
old = "go-xkms's open questions (go-xkms #1521), which go-xkms still owns."
assert old in s
s = s.replace(old, "go-xkms's open questions. go-xkms #1521 tracks unrelated work.")
open(p, "w", encoding="utf-8").write(s)
EOF
run python3 "$CHK" "$t"
check "B1: a go-xkms sentence after the open questions does not carry #1521 for them" 1 "FAIL B1 row" \
	"not in the sentence that states go-xkms #1521 owns the open questions"

t="$TMP_ROOT/b1-gone"
tree "$t"
printf '# spec\n' >"$t/docs/SPEC.md"
run python3 "$CHK" "$t"
check "B1: a SPEC without the row fails" 1 "docs/SPEC.md has no hsm-device-protocol row"

t="$TMP_ROOT/b2"
tree "$t"
printf '# references\n\n| UM12527 | x |\n\n## Missing documents\n\nNone.\n' >"$t/docs/references/README.md"
run python3 "$CHK" "$t"
check "B2: references that do not list the 10 GbE card documentation as missing fail" 1 \
	"FAIL B2 missing" "10 GbE expansion card documentation as missing"

# The card's entry moved out of the Missing documents section into an available-documents table.
t="$TMP_ROOT/b2-available"
tree "$t"
python3 - "$t/docs/references/README.md" <<'EOF'
import sys
p = sys.argv[1]
lines = open(p, encoding="utf-8").read().split("\n")
entry = next(ln for ln in lines if ln.startswith("| 10 GbE expansion card documentation |"))
lines.remove(entry)
at = lines.index("## Missing documents")
lines.insert(at, entry + "\n")
open(p, "w", encoding="utf-8").write("\n".join(lines))
EOF
run python3 "$CHK" "$t"
check "B2: the card entry in an available-documents table, outside Missing documents, fails" 1 \
	"FAIL B2 missing" "Missing documents section of docs/references/README.md does not list the 10 GbE expansion card documentation as missing"

t="$TMP_ROOT/b2-no-section"
tree "$t"
printf '# references\n\nUM12527\n\n| 10 GbE expansion card documentation | hsm-device-protocol |\n' >"$t/docs/references/README.md"
run python3 "$CHK" "$t"
check "B2: references with the entry and no Missing documents section fail" 1 \
	"FAIL B2 missing" "has no Missing documents section"

for f in wire.proto api/openapi.yaml cmd/xkmsd/README go.mod; do
	t="$TMP_ROOT/b3-${f//\//-}"
	tree "$t"
	mkdir -p "$t/$(dirname "$f")"
	: >"$t/$f"
	run python3 "$CHK" "$t"
	check "B3: $f in the tree fails" 1 "FAIL B3 no-protocol" "go-xkms owns"
done

# B3 reads the content of YAML and JSON files: the name does not hide an API document.
t="$TMP_ROOT/b3-content-yaml"
tree "$t"
mkdir -p "$t/api"
printf 'openapi: 3.1.0\ninfo:\n  title: device\n' >"$t/api/api.yaml"
run python3 "$CHK" "$t"
check "B3: api.yaml holding a top-level openapi key fails" 1 "FAIL B3 no-protocol" "api/api.yaml declares an API document"

t="$TMP_ROOT/b3-content-json"
tree "$t"
printf '{"asyncapi": "2.6.0"}\n' >"$t/device-protocol.json"
run python3 "$CHK" "$t"
check "B3: device-protocol.json holding a top-level asyncapi key fails" 1 "FAIL B3 no-protocol" "device-protocol.json declares an API document"

t="$TMP_ROOT/b3-content-bad-json"
tree "$t"
printf '{"asyncapi": ' >"$t/device-protocol.json"
run python3 "$CHK" "$t"
check "B3: an unparsable JSON file is reported, not skipped" 1 "FAIL B3 no-protocol" "device-protocol.json is not parsable JSON"

t="$TMP_ROOT/b3-content-not-utf8"
tree "$t"
printf 'name: \377\n' >"$t/ci.yaml"
run python3 "$CHK" "$t"
check "B3: a YAML file that is not UTF-8 is reported, not skipped" 1 "FAIL B3 no-protocol" "ci.yaml is not UTF-8 text and cannot be inspected"

t="$TMP_ROOT/b3-content-ok"
tree "$t"
printf 'name: ci\nsteps:\n  - openapi: nested\n' >"$t/ci.yaml"
printf '{"name": "x", "nested": {"swagger": "2.0"}}\n' >"$t/data.json"
run python3 "$CHK" "$t"
check "B3: YAML and JSON files with no top-level API key pass" 0 "ok B3 no-protocol"

t="$TMP_ROOT/b4"
tree "$t"
printf '# A new trace\n\nNo owner named.\n' >"$t/docs/hsm-device-protocol/new.md"
run python3 "$CHK" "$t"
check "B4: a device-side document that does not name go-xkms #1521 fails" 1 \
	"FAIL B4 owner" "new.md does not name go-xkms #1521"

t="$TMP_ROOT/b5-tag"
tree "$t"
mkdir -p "$t/platform-image/recipes-xkms/xkmsd"
printf 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;tag=v1.2.3;nobranch=1"\nSRCREV = "0123"\n' \
	>"$t/platform-image/recipes-xkms/xkmsd/xkmsd_1.2.3.bb"
list_pin "$t" v1.2.3 0123
run python3 "$CHK" "$t"
check "B5: an xkmsd recipe on a tagged go-xkms release passes" 0 "ok B5 release: xkmsd recipes fetch a tagged go-xkms release"

t="$TMP_ROOT/b5-branch"
tree "$t"
mkdir -p "$t/platform-image/recipes-xkms/xkmsd"
printf '%s\n' 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;branch=main"' "SRCREV = \"\${AUTOREV}\"" \
	>"$t/platform-image/recipes-xkms/xkmsd/xkmsd_git.bb"
run python3 "$CHK" "$t"
check "B5: an xkmsd recipe that follows a branch fails" 1 \
	"FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "follows a branch" \
	"1 of 6 checks break"

# b5_recipe <name> <recipe text, printf format>: a tree whose xkmsd recipe is that text.
b5_recipe() {
	t="$TMP_ROOT/b5-$1"
	tree "$t"
	mkdir -p "$t/platform-image/recipes-xkms/xkmsd"
	printf '%b' "$2" >"$t/platform-image/recipes-xkms/xkmsd/xkmsd_git.bb"
	run python3 "$CHK" "$t"
}

b5_recipe comment-only 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;branch=main"\n# tag=v1.2.3 is planned\nSRCREV = "0123"\n'
check "B5: tag= only in a comment fails" 1 "FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "1 of 6 checks break"

b5_recipe trailing-comment 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1" # tag=v1.2.3\nSRCREV = "0123"\n'
check "B5: tag= only in a trailing comment fails" 1 "FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "1 of 6 checks break"

b5_recipe other-var 'XKMS_NOTE = "tag=v1.2.3"\nSRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1"\nSRCREV = "0123"\n'
check "B5: tag= only in another variable fails" 1 "FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "1 of 6 checks break"

b5_recipe other-entry 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1 file://x.patch;tag=1"\nSRCREV = "0123"\n'
check "B5: tag= on another SRC_URI entry fails" 1 "FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "1 of 6 checks break"

b5_recipe untagged-nobranch 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1"\nSRCREV = "0123456789abcdef"\n'
check "B5: an untagged SRCREV with nobranch=1 fails" 1 "FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "1 of 6 checks break"

b5_recipe indirection 'XKMS_URI = "git://example.invalid/go-xkms;tag=v1.2.3;nobranch=1"\nSRC_URI = "${XKMS_URI}"\nSRCREV = "0123"\n'
check "B5: a variable indirection in SRC_URI fails as unresolvable" 1 "FAIL B5 release" "variable indirection" "1 of 6 checks break"

b5_recipe indirection-in-uri 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;tag=${XKMS_TAG};nobranch=1"\nSRCREV = "0123"\n'
check "B5: a variable inside the go-xkms entry fails as unresolvable" 1 "FAIL B5 release" "cannot be resolved" "1 of 6 checks break"

b5_recipe no-fetch 'SRC_URI = "file://x.patch"\nSRCREV = "0123"\n'
check "B5: a recipe with no go-xkms fetch entry fails" 1 "FAIL B5 release" "no go-xkms fetch entry" "1 of 6 checks break"

b5_recipe autorev-tagged 'SRC_URI = "git://example.invalid/go-xkms;tag=v1.2.3;nobranch=1"\nSRCREV = "${AUTOREV}"\n'
list_pin "$t" v1.2.3 '${AUTOREV}'
run python3 "$CHK" "$t"
check "B5: a tag with SRCREV AUTOREV fails" 1 "FAIL B5 release" "SRCREV is AUTOREV" "1 of 6 checks break"

b5_recipe continued 'SRC_URI = "file://x.patch \\\\\n    git://example.invalid/go-xkms;protocol=https;tag=v1.2.3;nobranch=1 \\\\\n    file://y.patch"\n# SRCREV = "${AUTOREV}"\nSRCREV = "0123"\n'
check "B5: a tag on a continued SRC_URI line, with the list not holding it, fails B6 only" 1 "ok B5 release: xkmsd recipes fetch a tagged go-xkms release" "FAIL B6 version"
list_pin "$t" v1.2.3 0123
run python3 "$CHK" "$t"
check "B5: a tag on a continued SRC_URI line passes; a commented AUTOREV is ignored" 0 "ok B5 release: xkmsd recipes fetch a tagged go-xkms release" "ok B6 version"

# A B5 violation with B1, B3 and B4 also broken: each one counts.
t="$TMP_ROOT/b5-and-others"
b5_recipe and-others 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;branch=main"\nSRCREV = "0123"\n'
printf '# A new trace\n\nNo owner named.\n' >"$t/docs/hsm-device-protocol/new.md"
: >"$t/wire.proto"
printf '# spec\n' >"$t/docs/SPEC.md"
run python3 "$CHK" "$t"
check "B5 together with B1, B3 and B4 violations exits non-zero" 1 \
	"FAIL B1 row" "FAIL B3 no-protocol" "FAIL B4 owner" "FAIL B5 release" \
	"4 of 6 checks break"

# B6: the surface list holds the go-xkms release and commit the recipe pins.
tagged='SRC_URI = "git://example.invalid/go-xkms;protocol=https;tag=v1.2.3;nobranch=1"\nSRCREV = "0123"\n'
b5_recipe b6-nolist "$tagged"
rm "$t/public-surface/surfaces.lock"
run python3 "$CHK" "$t"
check "B6: a tree with no surface list fails" 1 "FAIL B6 version" "public-surface/surfaces.lock is missing"

b5_recipe b6-commit "$tagged"
list_pin "$t" v1.2.3 4567
run python3 "$CHK" "$t"
check "B6: a list naming another commit than SRCREV fails" 1 "FAIL B6 version" "hdp_device_side_commit is 4567" "pins SRCREV 0123"

b5_recipe b6-release "$tagged"
list_pin "$t" v1.2.4 0123
run python3 "$CHK" "$t"
check "B6: a list naming another release than the tag fails" 1 "FAIL B6 version" "hdp_device_side_release is v1.2.4" "pins tag v1.2.3"

b5_recipe b6-none-list "$tagged"
list_pin "$t" none none
run python3 "$CHK" "$t"
check "B6: none in the list for a recipe that pins a tag fails" 1 "FAIL B6 version" "hdp_device_side_release is none"

b5_recipe b6-none-recipe 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1"\nSRCREV = "0123"\n'
list_pin "$t" v1.2.3 0123
run python3 "$CHK" "$t"
check "B6: a list naming a release for a recipe that names no tag fails" 1 "FAIL B6 version" "pins tag none"

t="$TMP_ROOT/b6-no-recipe"
tree "$t"
list_pin "$t" v1.2.3 0123
run python3 "$CHK" "$t"
check "B6: a list naming a release for a tree with no recipe fails" 1 "FAIL B6 version" "no xkmsd recipe"

t="$TMP_ROOT/b6-key-missing"
tree "$t"
printf 'hdp_device_side_release=none\n' >"$t/public-surface/surfaces.lock"
run python3 "$CHK" "$t"
check "B6: a list without the commit key fails" 1 "FAIL B6 version" "has no hdp_device_side_commit"

# With a freeze record the recipe's tag stays on the MAJOR of the first section's pin line.
FREEZE=public-surface/freeze.lock

# pinned <name> <tag> <record>: runs the check on a tree whose recipe and list pin <tag> and whose record is <record>.
pinned() {
	b5_recipe "$1" "SRC_URI = \"git://example.invalid/go-xkms;protocol=https;tag=$2;nobranch=1\"\nSRCREV = \"0123\"\n"
	list_pin "$t" "$2" 0123
	printf '%b' "$3" >"$t/$FREEZE"
	run python3 "$CHK" "$t"
}

line1='release r1\nsurface station_record_version 1\npin go-xkms 1\n'
for tag in v1.2.3 v1.3.0 v1.2.4 v1.4.0-rc.1; do
	pinned "b6-line-$tag" "$tag" "$line1"
	check "B6: $tag on the recorded MAJOR 1 passes" 0 "ok B6 version"
done
for tag in v2.0.0 v0.67.0-alpha v11.0.0 v2.0.0-rc.1; do
	pinned "b6-line-$tag" "$tag" "$line1"
	check "B6: $tag leaves the recorded MAJOR 1 and fails" 1 "FAIL B6 version" \
		"pins tag $tag, which leaves go-xkms 1" "1 of 6 checks break"
done
pinned b6-line-no-major v1 "$line1"
check "B6: a tag without a MAJOR.MINOR.PATCH fails with a record" 1 "FAIL B6 version" "pins tag v1, which has no MAJOR"

t="$TMP_ROOT/b6-line-none"
tree "$t"
printf '%b' "$line1" >"$t/$FREEZE"
run python3 "$CHK" "$t"
check "B6: no recipe fails with a record" 1 "FAIL B6 version" "pins tag none, which has no MAJOR"

pinned b6-second-section v1.2.3 "${line1}release r2\npin go-xkms 2\n"
check "B6: only the first section's pin line counts" 0 "ok B6 version"
pinned b6-second-only v1.2.3 'release r1\nrelease r2\npin go-xkms 1\n'
check "B6: a record whose first section has no pin line fails" 1 "FAIL B6 version" "the first section has no pin line"
pinned b6-empty-record v1.2.3 ''
check "B6: an empty record fails" 1 "FAIL B6 version" "the first section has no pin line"
pinned b6-early v1.2.3 "pin go-xkms 1\n$line1"
check "B6: a pin line before the first release line fails" 1 "FAIL B6 version" "pin line before the first release line"
pinned b6-twice v1.2.3 "${line1}pin go-xkms 1\n"
check "B6: a repeated pin line fails" 1 "FAIL B6 version" "more than one pin line"
n=0
for bad in 'pin' 'pin go-xkms' 'pin go-xkms v1' 'pin go-xkms 0' 'pin go-xkms 1 ' 'pin  go-xkms 1' ' pin go-xkms 1' 'pin other 1'; do
	n=$((n + 1))
	pinned "b6-malformed-$n" v1.2.3 "release r1\n$bad\n"
	check "B6: the malformed line '$bad' fails" 1 "FAIL B6 version" "$FREEZE line 2: malformed pin line"
done

# The same record passes as a file, so each case fails only because of what the record is.
pinned b6-record-kind v1.2.3 "$line1"
check "B6: the record as a regular file passes" 0 "ok B6 version"
mv "$t/$FREEZE" "$t/public-surface/other.lock"
for kind in link dangling directory pipe; do
	case $kind in
	link) ln -s other.lock "$t/$FREEZE" ;;
	dangling) ln -s gone "$t/$FREEZE" ;;
	directory) mkdir "$t/$FREEZE" ;;
	pipe) mkfifo "$t/$FREEZE" ;;
	esac
	run python3 "$CHK" "$t"
	check "B6: a record that is a $kind fails" 1 "FAIL B6 version" "$FREEZE is not a regular file of the tree"
	rm -r "${t:?}/${FREEZE:?}"
done

t="$TMP_ROOT/b4-nested"
tree "$t"
mkdir -p "$t/docs/hsm-device-protocol/design"
printf '# A nested trace\n\nNo owner named.\n' >"$t/docs/hsm-device-protocol/design/new.md"
run python3 "$CHK" "$t"
check "B4: a nested document that does not name go-xkms #1521 fails" 1 \
	"FAIL B4 owner" "docs/hsm-device-protocol/design/new.md does not name go-xkms #1521"

t="$TMP_ROOT/b4-nested-ok"
tree "$t"
mkdir -p "$t/docs/hsm-device-protocol/design"
printf '# A nested trace\n\nOwned by go-xkms #1521.\n' >"$t/docs/hsm-device-protocol/design/new.md"
run python3 "$CHK" "$t"
check "B4: a nested document that names go-xkms #1521 passes" 0 "ok B4 owner"

# The go-xkms build cache scripts/xkms/xkmsd-build.sh keeps under build/go-xkms
# (src checkout, module cache, work dirs) is not this repository's code.
t="$TMP_ROOT/b3-cache"
tree "$t"
mkdir -p "$t/build/go-xkms/src/cmd/xkmsd" "$t/build/go-xkms/gopath/pkg/mod/example.invalid/dep@v1" \
	"$t/build/go-xkms/build.abc123/api" "$t/build/xkms/0123"
: >"$t/build/go-xkms/src/go.mod"
: >"$t/build/go-xkms/src/main.go"
: >"$t/build/go-xkms/src/cmd/xkmsd/main.go"
: >"$t/build/go-xkms/gopath/pkg/mod/example.invalid/dep@v1/go.mod"
: >"$t/build/go-xkms/build.abc123/api/wire.proto"
: >"$t/build/xkms/0123/xkmsd"
run python3 "$CHK" "$t"
check "B3: a populated build/go-xkms cache passes" 0 "ok B3 no-protocol" "no xkmsd recipe yet: missing"

for f in stray.go build/stray.go build/xkms/go.mod build/go-xkms-other/go.mod go-xkms/go.mod scripts/build/go-xkms/main.go; do
	t="$TMP_ROOT/b3-stray-${f//\//-}"
	tree "$t"
	mkdir -p "$t/build/go-xkms/src" "$t/$(dirname "$f")"
	: >"$t/build/go-xkms/src/go.mod"
	: >"$t/$f"
	run python3 "$CHK" "$t"
	check "B3: $f outside the go-xkms cache still fails beside a populated cache" 1 \
		"FAIL B3 no-protocol" "$f implements xkmsd"
done

# The artefact exclusions are paths from the tree root, never directory names:
# the same names deeper in the tree are tracked content and are inspected.
t="$TMP_ROOT/b3-root-artefacts"
tree "$t"
mkdir -p "$t/out/sm" "$t/.tools/bin"
: >"$t/out/sm/wire.proto"
: >"$t/out/sm/main.go"
: >"$t/.tools/bin/go.mod"
run python3 "$CHK" "$t"
check "B3: the root out/ and .tools/ artefact directories are not inspected" 0 "ok B3 no-protocol"

for f in scripts/out/wire.proto scripts/out/main.go system-manager/out/go.mod scripts/.tools/main.go node_modules/x/main.go; do
	t="$TMP_ROOT/b3-nested-${f//\//-}"
	tree "$t"
	mkdir -p "$t/$(dirname "$f")"
	: >"$t/$f"
	run python3 "$CHK" "$t"
	check "B3: $f, an artefact directory name below the root, is inspected and fails" 1 \
		"FAIL B3 no-protocol" "$f"
done

# A directory symlink is not followed by the walk: the check refuses it (exit 2)
# and does not report success over a subtree it did not inspect.
t="$TMP_ROOT/b3-symlink"
tree "$t"
mkdir -p "$t/real"
: >"$t/real/wire.proto"
mkdir -p "$t/scripts"
ln -s ../real "$t/scripts/linked"
run python3 "$CHK" "$t"
check "B3: a directory symlink to a tree holding a protocol schema exits 2" 2 \
	"hdp-boundary-check:" "scripts/linked is a directory symlink"

t="$TMP_ROOT/b4-symlink"
tree "$t"
mkdir -p "$t/elsewhere"
printf '# A linked trace\n\nNo owner named.\n' >"$t/elsewhere/new.md"
ln -s ../../elsewhere "$t/docs/hsm-device-protocol/design"
run python3 "$CHK" "$t"
check "B4: a directory symlink under docs/hsm-device-protocol exits 2" 2 \
	"hdp-boundary-check:" "docs/hsm-device-protocol/design is a directory symlink"

t="$TMP_ROOT/b4-folder-symlink"
tree "$t"
mv "$t/docs/hsm-device-protocol" "$t/elsewhere"
ln -s ../elsewhere "$t/docs/hsm-device-protocol"
run python3 "$CHK" "$t"
check "B4: docs/hsm-device-protocol itself a directory symlink exits 2" 2 \
	"hdp-boundary-check:" "docs/hsm-device-protocol is a directory symlink"

# as_nobody <cmd...>: runs the command as uid and gid 65534 with no
# supplementary groups. A drop that fails exits non-zero, so the case that
# uses it fails; it is never skipped.
as_nobody() {
	python3 -I -c 'import os, sys
os.setgroups([])
os.setgid(65534)
os.setuid(65534)
os.execvp(sys.argv[1], sys.argv[1:])' "$@"
}

# An unreadable subtree must fail closed (exit 2), not read as "no protocol here".
# chmod 000 does not deny reads to root, so as root the check runs as uid 65534
# on a copy of the script and on trees that uid can search: it then sees a real
# EACCES, and the cases expect the same exit status and messages.
if [ "$(id -u)" = 0 ]; then
	chmod o+x "$TMP_ROOT"
	mkdir -p "$TMP_ROOT/nobody"
	cp "$CHK" "$TMP_ROOT/nobody/hdp-boundary-check.py"
	chmod -R o+rX "$TMP_ROOT/nobody"
	unreadable_chk=(as_nobody python3 "$TMP_ROOT/nobody/hdp-boundary-check.py")
else
	unreadable_chk=(python3 "$CHK")
fi

t="$TMP_ROOT/b3-unreadable"
tree "$t"
mkdir -p "$t/vendor/deep"
: >"$t/vendor/deep/wire.proto"
[ "$(id -u)" != 0 ] || chmod -R o+rX "$t"
chmod 000 "$t/vendor/deep"
run "${unreadable_chk[@]}" "$t"
check "B3: an unreadable subtree exits 2 and does not report success" 2 \
	"hdp-boundary-check:" "Permission denied"
chmod 755 "$t/vendor/deep"

t="$TMP_ROOT/b4-unreadable"
tree "$t"
mkdir -p "$t/docs/hsm-device-protocol/design"
[ "$(id -u)" != 0 ] || chmod -R o+rX "$t"
chmod 000 "$t/docs/hsm-device-protocol/design"
run "${unreadable_chk[@]}" "$t"
check "B4: an unreadable document subtree exits 2 and does not report success" 2 \
	"hdp-boundary-check:" "Permission denied"
chmod 755 "$t/docs/hsm-device-protocol/design"

# A file the check needs as text that is not UTF-8 exits 2 with its path.
t="$TMP_ROOT/spec-not-utf8"
tree "$t"
printf '\377\n' >>"$t/docs/SPEC.md"
run python3 "$CHK" "$t"
check "a SPEC that is not UTF-8 exits 2" 2 "hdp-boundary-check: $t/docs/SPEC.md: not UTF-8 text"

b5_recipe not-utf8 "$tagged"'# \0377\n'
list_pin "$t" v1.2.3 0123
run python3 "$CHK" "$t"
check "an image recipe that is not UTF-8 exits 2" 2 "hdp-boundary-check: $t/platform-image/recipes-xkms/xkmsd/xkmsd_git.bb: not UTF-8 text"

# ids_match <script>: the check ids the script reports for the repository are
# the ids of the list in its docstring.
ids_match() {
	python3 - "$1" "$ROOT" <<'EOF'
import ast, re, subprocess, sys
script, tree = sys.argv[1:]
doc = ast.get_docstring(ast.parse(open(script, encoding="utf-8").read())) or ""
listed = sorted(re.findall(r"^- (B[0-9]+) ", doc, re.M))
out = subprocess.run([sys.executable, script, tree], stdout=subprocess.PIPE, universal_newlines=True).stdout
reported = sorted(re.findall(r"^(?:ok|FAIL) (B[0-9]+)\b", out, re.M))
print(f"docstring: {' '.join(listed)}; reported: {' '.join(reported)}")
sys.exit(not listed or listed != reported)
EOF
}

# docstring_copy <name> <regex> <text>: a scratch copy of the script with the one match replaced.
docstring_copy() {
	python3 - "$CHK" "$TMP_ROOT/$1.py" "$2" "$3" <<'EOF'
import re, sys
src, dst, old, new = sys.argv[1:]
text, n = re.subn(old, lambda m: new, open(src, encoding="utf-8").read(), flags=re.M | re.S)
assert n == 1, f"{n} matches of {old}"
open(dst, "w", encoding="utf-8").write(text)
EOF
}

run ids_match "$CHK"
check "the docstring lists the checks the script reports" 0 "reported: B1 B2 B3 B4 B5 B6"

expect "the copy without B6 is written" docstring_copy no-b6 '^- B6 version: .*?\n(?=\n)' ''
run ids_match "$TMP_ROOT/no-b6.py"
check "negative: a docstring without B6 is noticed" 1 "docstring: B1 B2 B3 B4 B5; reported: B1 B2 B3 B4 B5 B6"

expect "the copy with B7 is written" docstring_copy with-b7 '^(?=- B6 version: )' $'- B7 extra: a check the script does not run.\n'
run ids_match "$TMP_ROOT/with-b7.py"
check "negative: a docstring with an id the script does not report is noticed" 1 "docstring: B1 B2 B3 B4 B5 B6 B7; reported: B1 B2 B3 B4 B5 B6"

run python3 "$CHK" "$TMP_ROOT/absent"
check "an unreadable tree exits 2" 2 "hdp-boundary-check:"

run python3 "$CHK"
check "no tree prints the usage" 2 "usage: hdp-boundary-check.py <tree>"

finish
