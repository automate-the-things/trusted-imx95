#!/usr/bin/env bash
# Unit tests of scripts/hdp-boundary-check.py: the repository keeps the
# hsm-device-protocol row, and fixture trees that break each check (B1 to B5)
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
	list "$1" none none
}

# list <tree> <release> <commit>: the tree's surface list names that go-xkms
# release and commit (B6); none is what a tree with no recipe pins.
list() {
	mkdir -p "$1/public-surface"
	printf 'hdp_device_side_release=%s\nhdp_device_side_commit=%s\n' "$2" "$3" >"$1/public-surface/surfaces.lock"
}

run python3 "$CHK" "$ROOT"
check "the repository keeps the hsm-device-protocol row" 0 \
	"ok B1 row" "ok B2 missing" "ok B3 no-protocol" "ok B4 owner" "ok B5 release" "ok B6 version" \
	"hdp-boundary-check: OK (6 checks"

t="$TMP_ROOT/good"
tree "$t"
run python3 "$CHK" "$t"
check "a copy of the row's files keeps the row; with no recipe B5 says xkmsd is missing" 0 \
	"no xkmsd recipe yet: missing"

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
list "$t" v1.2.3 0123
run python3 "$CHK" "$t"
check "B5: an xkmsd recipe on a tagged go-xkms release passes" 0 "ok B5 release: xkmsd recipes fetch a tagged go-xkms release"

t="$TMP_ROOT/b5-branch"
tree "$t"
mkdir -p "$t/platform-image/recipes-xkms/xkmsd"
printf '%s\n' 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;branch=main"' "SRCREV = \"\${AUTOREV}\"" \
	>"$t/platform-image/recipes-xkms/xkmsd/xkmsd_git.bb"
run python3 "$CHK" "$t"
check "B5: an xkmsd recipe that follows a branch is a notice; its AUTOREV fails B6" 1 \
	"NOTICE B5 (proposed, pending owner approval)" "no tag= in the go-xkms SRC_URI entry" "follows a branch" \
	"FAIL B6 version" "SRCREV \${AUTOREV} cannot be resolved" "1 of 5 enforced checks break"

# b5_recipe <name> <recipe text, printf format> [<release> <commit>]: a tree
# whose xkmsd recipe is that text and whose surface list names that release and
# commit (none when not given).
b5_recipe() {
	t="$TMP_ROOT/b5-$1"
	tree "$t"
	mkdir -p "$t/platform-image/recipes-xkms/xkmsd"
	printf '%b' "$2" >"$t/platform-image/recipes-xkms/xkmsd/xkmsd_git.bb"
	list "$t" "${3:-none}" "${4:-none}"
	run python3 "$CHK" "$t"
}

b5_recipe comment-only 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;branch=main"\n# tag=v1.2.3 is planned\nSRCREV = "0123"\n' none 0123
check "B5: tag= only in a comment is a notice, exit 0" 0 "NOTICE B5 (proposed, pending owner approval)" "no tag= in the go-xkms SRC_URI entry" "ok B6 version"

b5_recipe trailing-comment 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1" # tag=v1.2.3\nSRCREV = "0123"\n' none 0123
check "B5: tag= only in a trailing comment is a notice, exit 0" 0 "NOTICE B5 (proposed, pending owner approval)" "no tag= in the go-xkms SRC_URI entry"

b5_recipe other-var 'XKMS_NOTE = "tag=v1.2.3"\nSRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1"\nSRCREV = "0123"\n' none 0123
check "B5: tag= only in another variable is a notice, exit 0" 0 "NOTICE B5 (proposed, pending owner approval)" "no tag= in the go-xkms SRC_URI entry"

b5_recipe other-entry 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1 file://x.patch;tag=1"\nSRCREV = "0123"\n' none 0123
check "B5: tag= on another SRC_URI entry is a notice, exit 0" 0 "NOTICE B5 (proposed, pending owner approval)" "no tag= in the go-xkms SRC_URI entry"

b5_recipe untagged-nobranch 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1"\nSRCREV = "0123456789abcdef"\n' none 0123456789abcdef
check "B5: an untagged SRCREV with nobranch=1 is a notice, exit 0" 0 "NOTICE B5 (proposed, pending owner approval)" "no tag= in the go-xkms SRC_URI entry"

b5_recipe indirection 'XKMS_URI = "git://example.invalid/go-xkms;tag=v1.2.3;nobranch=1"\nSRC_URI = "${XKMS_URI}"\nSRCREV = "0123"\n' v1.2.3 0123
check "B5: a variable indirection in SRC_URI is a notice; B6 cannot compare it and fails" 1 \
	"NOTICE B5 (proposed, pending owner approval)" "variable indirection" \
	"FAIL B6 version" "a variable in SRC_URI cannot be resolved"

b5_recipe indirection-in-uri 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;tag=${XKMS_TAG};nobranch=1"\nSRCREV = "0123"\n' v1.2.3 0123
check "B5: a variable inside the go-xkms entry is a notice; B6 cannot compare it and fails" 1 \
	"NOTICE B5 (proposed, pending owner approval)" "cannot be resolved" \
	"FAIL B6 version" "the go-xkms fetch entry holds a variable"

b5_recipe no-fetch 'SRC_URI = "file://x.patch"\nSRCREV = "0123"\n' none 0123
check "B5: a recipe with no go-xkms fetch entry is a notice, exit 0" 0 "NOTICE B5 (proposed, pending owner approval)" "no go-xkms fetch entry"

b5_recipe autorev-tagged 'SRC_URI = "git://example.invalid/go-xkms;tag=v1.2.3;nobranch=1"\nSRCREV = "${AUTOREV}"\n' v1.2.3 none
check "B5: a tag with SRCREV AUTOREV is a notice; B6 cannot compare AUTOREV and fails" 1 \
	"NOTICE B5 (proposed, pending owner approval)" "SRCREV is AUTOREV" \
	"FAIL B6 version" "SRCREV \${AUTOREV} cannot be resolved"

b5_recipe continued 'SRC_URI = "file://x.patch \\\\\n    git://example.invalid/go-xkms;protocol=https;tag=v1.2.3;nobranch=1 \\\\\n    file://y.patch"\n# SRCREV = "${AUTOREV}"\nSRCREV = "0123"\n' v1.2.3 0123
check "B5: a tag on a continued SRC_URI line passes; a commented AUTOREV is ignored" 0 "ok B5 release: xkmsd recipes fetch a tagged go-xkms release" \
	"ok B6 version"

# A B5 violation with B1, B3 and B4 also broken still fails closed.
t="$TMP_ROOT/b5-and-others"
b5_recipe and-others 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;branch=main"\nSRCREV = "0123"\n'
printf '# A new trace\n\nNo owner named.\n' >"$t/docs/hsm-device-protocol/new.md"
: >"$t/wire.proto"
printf '# spec\n' >"$t/docs/SPEC.md"
run python3 "$CHK" "$t"
check "B5 together with B1, B3 and B4 violations exits non-zero" 1 \
	"FAIL B1 row" "FAIL B3 no-protocol" "FAIL B4 owner" "NOTICE B5 (proposed, pending owner approval)" \
	"FAIL B6 version" "4 of 5 enforced checks break"

# B6: the surface list names the go-xkms release and commit the recipes pin.
# real <name>: a tree holding the repository's xkmsd recipe and surface list.
real() {
	t="$TMP_ROOT/b6-$1"
	tree "$t"
	mkdir -p "$t/platform-image/recipes-security/xkmsd" "$t/public-surface"
	cp "$ROOT/platform-image/recipes-security/xkmsd/xkmsd_git.bb" "$t/platform-image/recipes-security/xkmsd/"
	cp "$ROOT/public-surface/surfaces.lock" "$t/public-surface/"
}
# relist <key> <value>: the list of $t with <key> set to <value> (dropped when empty).
relist() {
	python3 -I -c 'import sys
path, key, value = sys.argv[1:]
with open(path, encoding="utf-8") as f:
    lines = [l for l in f.read().splitlines() if l.partition("=")[0].strip() != key]
if value:
    lines.append(key + "=" + value)
with open(path, "w", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")' "$t/public-surface/surfaces.lock" "$1" "$2"
}

# The release and commit the repository lists (and its recipe pins).
listed() {
	python3 -I -c 'import sys
for line in open(sys.argv[1], encoding="utf-8"):
    key, _, value = line.strip().partition("=")
    if key == sys.argv[2]:
        print(value)' "$ROOT/public-surface/surfaces.lock" "$1"
}
REL=$(listed hdp_device_side_release)
COMMIT=$(listed hdp_device_side_commit)
RECIPE=platform-image/recipes-security/xkmsd/xkmsd_git.bb
expect "the repository lists the go-xkms release and commit" test -n "$REL" -a -n "$COMMIT"

real ok
run python3 "$CHK" "$t"
check "B6: the repository's recipe and list agree" 0 "ok B5 release" "ok B6 version" \
	"of the major the freeze recorded (pre-freeze: no public-surface/freeze.lock)" "OK (6 checks"

real release
relist hdp_device_side_release v0.64.3-alpha
run python3 "$CHK" "$t"
check "B6: a list naming another release than the recipe's tag fails" 1 "FAIL B6 version" \
	"lists hdp_device_side_release=v0.64.3-alpha, but $RECIPE pins the go-xkms tag $REL" \
	"1 of 5 enforced checks break"

real commit
relist hdp_device_side_commit 0000000000000000000000000000000000000000
run python3 "$CHK" "$t"
check "B6: a list naming another commit than the recipe's SRCREV fails" 1 "FAIL B6 version" \
	"lists hdp_device_side_commit=0000000000000000000000000000000000000000, but $RECIPE pins the go-xkms SRCREV $COMMIT"

real twice
printf 'hdp_device_side_release=v0.63.0\n' >>"$t/public-surface/surfaces.lock"
run python3 "$CHK" "$t"
check "B6: a release listed twice fails on the value the recipe does not pin" 1 "FAIL B6 version" \
	"lists hdp_device_side_release=v0.63.0, but"

for key in hdp_device_side_release hdp_device_side_commit; do
	real "no-$key"
	relist "$key" ""
	run python3 "$CHK" "$t"
	check "B6: a list without $key fails" 1 "FAIL B6 version" "public-surface/surfaces.lock lists no $key"
done

real no-list
rm "$t/public-surface/surfaces.lock"
run python3 "$CHK" "$t"
check "B6: a tree with no surface list fails" 1 "FAIL B6 version" \
	"public-surface/surfaces.lock is missing: the device side's go-xkms release is listed nowhere"

real link-list
mv "$t/public-surface/surfaces.lock" "$t/public-surface/real.lock"
ln -s real.lock "$t/public-surface/surfaces.lock"
run python3 "$CHK" "$t"
check "B6: a surface list that is a symlink fails" 1 "FAIL B6 version" "surfaces.lock is not a regular file"

real not-utf8
printf '\377\376\n' >>"$t/public-surface/surfaces.lock"
run python3 "$CHK" "$t"
check "B6: a surface list that is not UTF-8 fails" 1 "FAIL B6 version" "surfaces.lock is not UTF-8 text"

t="$TMP_ROOT/b6-no-recipe"
tree "$t"
list "$t" "$REL" "$COMMIT"
run python3 "$CHK" "$t"
check "B6: a list naming a release when no recipe pins one fails" 1 "FAIL B6 version" \
	"lists hdp_device_side_release=$REL, but no xkmsd recipe names a go-xkms tag (none)" \
	"lists hdp_device_side_commit=$COMMIT, but no xkmsd recipe names a go-xkms SRCREV (none)"

# Two recipes (a recipe and its bbappend) must both pin what the list names.
real append
printf 'SRCREV = "1111111111111111111111111111111111111111"\n' \
	>"$t/platform-image/recipes-security/xkmsd/xkmsd_git.bbappend"
run python3 "$CHK" "$t"
check "B6: a bbappend that pins another SRCREV than the list fails" 1 "FAIL B6 version" \
	"xkmsd_git.bbappend pins the go-xkms SRCREV 1111111111111111111111111111111111111111"

# B6 from the freeze: with public-surface/freeze.lock in the tree, every go-xkms
# tag the recipes pin has the major of the release each section records.
FR="public-surface/freeze.lock"
real frozen
printf 'release v1.0.0-rc1\nsurface hdp_device_side_release v0.1.0\nrelease v1.0.1\nsurface hdp_device_side_release %s\n' \
	"$REL" >"$t/$FR"
run python3 "$CHK" "$t"
check "B6: a frozen tree pinning a release of the recorded major passes" 0 "ok B6 version" "OK (6 checks"
if [[ $OUT != *pre-freeze* ]]; then pass "B6: the frozen tree's line does not say pre-freeze"; else
	fail "B6: the frozen tree's line does not say pre-freeze" "$OUT"
fi

real frozen-major
printf 'release v1.0.0-rc1\nsurface hdp_device_side_release v1.2.0\n' >"$t/$FR"
run python3 "$CHK" "$t"
check "B6: a recipe pinning another major than the freeze recorded fails" 1 "FAIL B6 version" \
	"$RECIPE pins the go-xkms tag $REL, not of the major of v1.2.0, recorded at the freeze of v1.0.0-rc1 in $FR" \
	"1 of 5 enforced checks break"

real frozen-no-release
printf 'release v1.0.0-rc1\nsurface station_record_version 1\n' >"$t/$FR"
run python3 "$CHK" "$t"
check "B6: a freeze record without the go-xkms release fails" 1 "FAIL B6 version" \
	"$FR records no hdp_device_side_release"

real frozen-link
printf 'release v1.0.0-rc1\nsurface hdp_device_side_release %s\n' "$REL" >"$t/public-surface/real-freeze.lock"
ln -s real-freeze.lock "$t/$FR"
run python3 "$CHK" "$t"
check "B6: a freeze record that is a symlink fails" 1 "FAIL B6 version" "$FR is not a regular file"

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

run python3 "$CHK" "$TMP_ROOT/absent"
check "an unreadable tree exits 2" 2 "hdp-boundary-check:"

run python3 "$CHK"
check "no tree prints the usage" 2 "usage: hdp-boundary-check.py <tree>"

finish
