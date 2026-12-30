#!/usr/bin/env bash
# test/boot_image_cyclonedx_test.sh: scripts/boot-image-cyclonedx.py on the set
# of test/testdata/sbom/boot-image/, whose contents are invented. The script runs
# in a copy of the tree whose pins and licence rows hold the invented digests.
# The output is validated against the CycloneDX 1.6 schema. Offline.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "$0")/lib.sh"

SC="$ROOT/scripts/boot-image-cyclonedx.py"
DATA="$ROOT/test/testdata/sbom"
T=$TMP_ROOT
EPOCH=1767225600
TABLE=sbom/pin-licences.txt
M7_COMMIT=0123456789abcdef0123456789abcdef01234567
VENV=$("$ROOT/scripts/ahab/spsdk-venv.sh") || { fail "the pinned environment with fastjsonschema"; finish; }

# digest PAYLOAD: its SHA-256 in the fixture.
digest() { sed -n "s/^$1 real //p" "$DATA/boot-image/inputs.txt"; }

# tree NAME: a copy of the scripts, pins and patches, with the fixture's digests pinned.
tree() {
	local dir=$T/$1 file ele m7
	ele=$(digest ele.bin)
	m7=$(digest m7_image.bin)
	mkdir -p "$dir/scripts" "$dir/sbom" "$dir/boot-container" "$dir/secure-world" "$dir/system-manager" "$dir/platform-image"
	for file in boot-image-cyclonedx cyclonedx pin-licences; do cp "$ROOT/scripts/$file.py" "$dir/scripts/"; done
	for file in secure-world/bsp.lock system-manager/sm.lock platform-image/manifest.lock scripts/tool-pins.sh Makefile; do cp "$ROOT/$file" "$dir/$file"; done
	cp -R "$ROOT/system-manager/patches" "$dir/system-manager/"
	grep -v -e '^m7_' -e '^ele_container_sha256=' "$ROOT/boot-container/inputs.lock" >"$dir/boot-container/inputs.lock"
	printf 'ele_container_sha256=%s\nm7_repo=https://example.com/m7\nm7_commit=%s\nm7_sha256=%s\n' "$ele" "$M7_COMMIT" "$m7" >>"$dir/boot-container/inputs.lock"
	grep -v '^boot-container/inputs.lock:m7_commit' "$ROOT/$TABLE" |
		sed "s/^\(boot-container.inputs.lock:ele_version	[^	]*	[^ 	]*\) [0-9a-f]*/\1 $ele/" >"$dir/$TABLE"
	printf 'boot-container/inputs.lock:m7_commit\texample-m7\t%s %s\tMIT\tLICENSE\tshipped\tCortex-M7 image\n' "$M7_COMMIT" "$m7" >>"$dir/$TABLE"
}

# set_dir NAME: a copy of the fixture set, with its boot-image.bin, which the repository does not hold.
set_dir() {
	mkdir -p "$T/$1"
	cp "$DATA/boot-image"/* "$T/$1/"
	printf 'example boot container, not firmware\n' >"$T/$1/boot-image.bin"
}
sums() { (cd "$T/$1" && sha256sum boot-image.bin srk-table-hash.txt inputs.txt record.txt >SHA256SUMS); }

# change NAME FILE SED: edits one file of the set and makes SHA256SUMS again.
change() {
	sed "$3" "$T/$1/$2" >"$T/edited"
	cp "$T/edited" "$T/$1/$2"
	sums "$1"
}

# convert TREE NAME: runs the script of the tree on the set, into NAME.json. An old output is there.
convert() {
	printf 'old\n' >"$T/$2.json"
	run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$T/$1/scripts/boot-image-cyclonedx.py" --set "$T/$2" --output "$T/$2.json"
}

# refused LABEL NAME MESSAGE: the last run failed for that reason and left nothing.
refused() {
	check "$1" 1 "$3"
	if [ -e "$T/$2.json" ]; then fail "$1: no output is left"; else pass "$1: no output is left"; fi
}

# --- the contents ------------------------------------------------------------

tree good
set_dir ok
convert good ok
check "the fixture set gives an SBOM" 0 "wrote $T/ok.json"

cat >"$T/contents.py" <<'EOF'
import hashlib, json, os, sys
root, folder, sbom, m7_commit = sys.argv[1:]
def lines(*path):
    with open(os.path.join(*path), encoding="utf-8") as f:
        return f.read().splitlines()
def lock(path):
    return dict(line.split("=", 1) for line in lines(root, path) if "=" in line and not line.startswith("#"))
def same(what, got, want):
    if got != want:
        sys.exit(f"{what}: got {got!r}, want {want!r}")
def properties(component, name):
    return [p["value"] for p in component["properties"] if p["name"] == "trusted-imx95:" + name]
boot, bsp, sm, image = map(lock, ("boot-container/inputs.lock", "secure-world/bsp.lock", "system-manager/sm.lock",
                                  "platform-image/manifest.lock"))
rows = {line.split("\t")[0]: line.split("\t") for line in lines(root, "sbom/pin-licences.txt") if "\t" in line}
digests = {line.split()[0]: line.split()[2] for line in lines(folder, "inputs.txt")}
with open(sbom, encoding="utf-8") as f:
    bom = json.load(f)
with open(os.path.join(folder, "boot-image.bin"), "rb") as f:
    digest = hashlib.sha256(f.read()).hexdigest()
top = bom["metadata"]["component"]
same("the image", (top["name"], top["hashes"]), ("boot-image.bin", [{"alg": "SHA-256", "content": digest}]))
refs = {c["bom-ref"]: c for c in bom["components"]}
needs = {d["ref"]: d["dependsOn"] for d in bom["dependencies"]}

layer = "platform-image/manifest.lock:layer_meta_imx_commit"
uboot = ("boot-container/inputs.lock:uboot_commit", boot["uboot_commit"], boot["uboot_repo"])
payloads = {
    "ele.bin": ("boot-container/inputs.lock:ele_version", boot["ele_version"], None),
    "oei.bin": (layer + "#imx-oei", image["layer_meta_imx_commit"], image["layer_meta_imx_repo"]),
    "m33_image.bin": ("system-manager/sm.lock:sm_commit", sm["sm_commit"], sm["sm_repo"]),
    "m7_image.bin": ("boot-container/inputs.lock:m7_commit", m7_commit, "https://example.com/m7"),
    "spl.bin": uboot,
    "u-boot.bin": uboot,
    "bl31.bin": ("secure-world/bsp.lock:TFA_COMMIT", bsp["TFA_COMMIT"], bsp["TFA_REPO"]),
    "tee.bin": ("secure-world/bsp.lock:OPTEE_COMMIT", bsp["OPTEE_COMMIT"], bsp["OPTEE_REPO"]),
}
same("the payloads", needs["container:boot-image.bin"], sorted("payload:" + name for name in payloads))
for name, (key, version, repository) in payloads.items():
    c = refs["payload:" + name]
    same(name, (c["name"], c["version"], c["licenses"][0]["expression"], c["hashes"], properties(c, "pin")),
         (name, version, rows[key][3], [{"alg": "SHA-256", "content": digests[name]}], [key]))
    url = f"git+{repository}@{version}" if repository else boot["ele_installer_url"]
    same(name + " source", {r["url"] for r in c["externalReferences"]}, {url})
    types = [r["type"] for r in c["externalReferences"]]
    same(name + " source reference", "source-distribution" in types, "GPL" in rows[key][3])
    same(name + " commit note", len(properties(c, "commit-source")), int(name in ("m33_image.bin", "bl31.bin", "tee.bin")))
for name, patches in (("spl.bin", "platform-image/recipes-bsp/u-boot/"), ("u-boot.bin", "platform-image/recipes-bsp/u-boot/"),
                      ("m33_image.bin", "system-manager/patches/"), ("oei.bin", "platform-image/recipes-bsp/imx-oei/")):
    for r in refs["payload:" + name]["externalReferences"]:
        same(name + " patches comment", patches in r["comment"], True)
print("eight payloads")

patches = os.path.join(root, "system-manager/patches")
want = []
for name in sorted(os.listdir(patches)):
    with open(os.path.join(patches, name), "rb") as f:
        want.append(f"{name} sha256:{hashlib.sha256(f.read()).hexdigest()}")
same("the patches", (len(want) > 0, sorted(properties(refs["payload:m33_image.bin"], "patch"))), (True, want))
diffs = [p["diff"]["url"] for p in refs["payload:m33_image.bin"]["pedigree"]["patches"]]
same("the patch files", diffs, ["system-manager/patches/" + line.split()[0] for line in want])
print("the System Manager patches")

parts = {
    "tee.bin": ["secure-world/bsp.lock:FTPM_COMMIT", "secure-world/bsp.lock:MSTPM_COMMIT"],
    "oei.bin": [f"{layer}#lpddr5_{part}_v202409.bin" for part in ("dmem_qb", "dmem", "imem_qb", "imem")],
    "m33_image.bin": ["system-manager/sm.lock:toolchain_version#" + part for part in ("libgcc", "newlib")],
}
for payload, keys in parts.items():
    same(payload + " parts", needs["payload:" + payload], sorted("part:" + key for key in keys))
    for key in keys:
        c = refs["part:" + key]
        same(key, (c["name"], c["version"], c["licenses"][0]["expression"]), (rows[key][1], rows[key][2].split()[0], rows[key][3]))
libgcc = refs["part:system-manager/sm.lock:toolchain_version#libgcc"]
same("libgcc source", ([r["type"] for r in libgcc["externalReferences"]], len(properties(libgcc, "source"))), (["distribution"], 1))
print("the parts")

tools = {ref: c for ref, c in refs.items() if ref.startswith("tool:")}
same("the tools", {c["name"]: c["version"] for c in tools.values()},
     {"nxpimage": "nxpimage, version 3.15.0", "python": "3.13.0", "spsdk-venv": "example-venv"})
same("their scope", {c["scope"] for c in tools.values()}, {"excluded"})
same("what depends on them", [ref for d in needs.values() for ref in d if ref in tools], [])
same("the number of components", len(refs), 8 + 8 + 3)
print("the tools are not contents")
EOF
run python3 -I "$T/contents.py" "$T/good" "$T/ok" "$T/ok.json" "$M7_COMMIT"
check "the SBOM holds what the container holds" 0 "eight payloads" "the System Manager patches" "the parts" "the tools are not contents"

cat >"$T/validate.py" <<'EOF'
import json, os, sys
import fastjsonschema
folder, path = sys.argv[1:]
def read(name):
    with open(name, encoding="utf-8") as f:
        return json.load(f)
def local(uri):
    return read(os.path.join(folder, os.path.basename(uri)))
valid = fastjsonschema.compile(read(os.path.join(folder, "bom-1.6.schema.json")), handlers={"http": local})
bom = read(path)
valid(bom)
print("valid")
bom["components"][0]["type"] = "package"
try:
    valid(bom)
except fastjsonschema.JsonSchemaValueException as err:
    print("refused:", str(err)[:70])
EOF
run "$VENV/bin/python" -I "$T/validate.py" "$DATA/cyclonedx-1.6" "$T/ok.json"
check "the output validates and a broken copy does not" 0 "valid" "refused: data.components[0].type"

cp "$T/ok.json" "$T/first.json"
convert good ok
check "a second run replaces the output" 0 "wrote"
expect "two runs give the same bytes" cmp "$T/first.json" "$T/ok.json"

# --- refused sets ------------------------------------------------------------

other=$(printf 'other' | sha256sum | cut -d' ' -f1)

# bad NAME LABEL MESSAGE FILE SED: a set with one changed file is refused.
bad() {
	set_dir "$1"
	change "$1" "$4" "$5"
	convert good "$1"
	refused "$2" "$1" "$3"
}
bad standin "a stand-in" "ele.bin is marked STAND-IN" inputs.txt 's/^ele.bin real/ele.bin STAND-IN/'
bad word "another word than real" "ele.bin is marked maybe" inputs.txt 's/^ele.bin real/ele.bin maybe/'
bad differs "a digest that differs in inputs.txt" "bl31.bin: inputs.txt has $other, record.txt has" inputs.txt "s/^bl31.bin real .*/bl31.bin real $other/"
bad rdiffers "a digest that differs in record.txt" "record.txt has $other" record.txt "s/^input bl31.bin real .*/input bl31.bin real $other/"
bad missing "a missing payload" "tee.bin: no line in inputs.txt" inputs.txt '/^tee.bin /d'
bad rmissing "a payload missing in record.txt" "tee.bin: no line in record.txt" record.txt '/^input tee.bin /d'
bad repeated "a repeated payload" "a second line for spl.bin" inputs.txt '/^spl.bin /p'
bad unknown "an unknown payload" "unknown payload 'x.bin'" inputs.txt 's/^spl.bin /x.bin /'
bad line "a line of inputs.txt that does not parse" "inputs.txt: line 1 is not" inputs.txt '1s/ real / /'
bad rword "an unknown word in record.txt" "unknown word 'other'" record.txt 's/^policy /other /'
bad rline "a line of record.txt that does not parse" "is not a policy line" record.txt 's/^policy .*/policy x/'
bad rimage "another image digest in record.txt" "boot-image.bin: its SHA-256 is" record.txt "s/^image boot-image.bin .*/image boot-image.bin $other/"
bad noimage "a record without an image line" "not exactly one image line" record.txt '/^image /d'
bad notool "a record without a tool" "no tool line for python" record.txt '/^tool python/d'
bad changed "a changed image" "boot-image.bin: its SHA-256 is" boot-image.bin 's/example/changed/'

set_dir unsummed
printf 'more\n' >>"$T/unsummed/boot-image.bin"
convert good unsummed
refused "an image that differs from SHA256SUMS" unsummed "SHA256SUMS has"
set_dir short
sed '/record.txt/d' "$DATA/boot-image/SHA256SUMS" >"$T/short/SHA256SUMS"
convert good short
refused "a file that SHA256SUMS does not list" short "SHA256SUMS does not list record.txt"
set_dir extra
printf '%s  extra.txt\n' "$other" >>"$T/extra/SHA256SUMS"
convert good extra
refused "a file too many in SHA256SUMS" extra "an unknown or repeated file 'extra.txt'"
for file in boot-image.bin srk-table-hash.txt inputs.txt record.txt SHA256SUMS; do
	set_dir "no-$file"
	rm "${T:?}/no-${file:?}/${file:?}"
	convert good "no-$file"
	refused "a set without $file" "no-$file" "$file: missing in the set"
done

# --- refused pins ------------------------------------------------------------

tree pins

# rows LABEL MESSAGE SED: a tree with changed licence rows is refused.
rows() {
	sed "$3" "$T/good/$TABLE" >"$T/pins/$TABLE"
	convert pins ok
	refused "$1" ok "$2"
}
rows "a payload without a row" "bl31.bin: secure-world/bsp.lock:TFA_COMMIT: no row in $TABLE" '/^secure-world.bsp.lock:TFA_COMMIT/d'
rows "the OEI image without a row" "oei.bin: platform-image/manifest.lock:layer_meta_imx_commit#imx-oei: no row" '/#imx-oei/d'
rows "the fTPM without a row" "secure-world/bsp.lock:FTPM_COMMIT: no row" '/:FTPM_COMMIT/d'
rows "a linked part without a row" "system-manager/sm.lock:toolchain_version#newlib: no row" '/#newlib/d'
rows "a row that was not read" "secure-world/bsp.lock:TFA_COMMIT: $TABLE line" '/:TFA_COMMIT/s/BSD-3-Clause/UNREAD/'
rows "a row read at another commit" "its licence was read at" '/:TFA_COMMIT/s/	[0-9a-f]\{40\}	/	0123	/'
rows "a part of an unknown artifact" "which names no payload" '/#newlib/s/System Manager$/Unknown/'
rows "a Cortex-M7 image without a row" "m7_image.bin: no row in $TABLE for the digest $(digest m7_image.bin)" '/:m7_commit/d'
rows "a Cortex-M7 row for another digest" "m7_image.bin: no row in $TABLE for the digest $(digest m7_image.bin)" "/:m7_commit/s/$(digest m7_image.bin)/$other/"
cp "$T/good/$TABLE" "$T/pins/$TABLE"
sed "s/^ele_container_sha256=.*/ele_container_sha256=$other/" "$T/good/boot-container/inputs.lock" >"$T/pins/boot-container/inputs.lock"
convert pins ok
refused "an enclave firmware digest that is not pinned" ok "ele.bin: $(digest ele.bin) is not an ele_container_sha256 line"
cp "$T/good/boot-container/inputs.lock" "$T/pins/boot-container/inputs.lock"
for file in "$T/pins/system-manager/patches"/*.patch; do printf 'more\n' >>"$file"; done
convert pins ok
refused "changed patches" ok "system-manager/patches: the patches have the SHA-256"

printf 'old\n' >"$T/real.json"
run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --set "$T/ok" --output "$T/real.json"
refused "the pins of this repository do not hold the invented digests" real "is not an ele_container_sha256 line"

# --- the command line --------------------------------------------------------

convert good ok
cp -R "$T/ok" "$T/before"
run python3 "$SC" --set "$T/ok" --output "$T/ok/inputs.txt"
check "an output inside the set is refused" 2 "--output is inside --set"
run python3 "$SC" --set "$T/ok" --output "$T/before"
check "an output that is a directory is refused" 2 "--output is not a regular file"
printf 'another file\n' >"$T/target"
ln -s "$T/target" "$T/link.json"
run python3 "$SC" --set "$T/ok" --output "$T/link.json"
check "an output that is a link is refused" 2 "--output is a symbolic link"
expect "the link is kept" test "$(readlink "$T/link.json")" = "$T/target"
expect "the linked file is kept" test "$(cat "$T/target")" = "another file"
run python3 "$SC" --set "$T/ok" --output "$T/x.json" --root "$T/good"
check "there is no option for another tree" 2 "unrecognized arguments: --root"
expect "the set is not changed" diff -r "$T/before" "$T/ok"

# --- the Makefile target -----------------------------------------------------

mkdir "$T/out" "$T/a\$b"
cp -R "$T/ok" "$T/out/current"
mk() { run env -u CYCLONEDX -u BI_OUT SOURCE_DATE_EPOCH="$EPOCH" "$@"; }
mk make -C "$T/good" boot-image-cyclonedx BI_OUT="$T/out"
check "make boot-image-cyclonedx" 0 "wrote $T/out/boot-image.cdx.json"
expect "it writes the same file" cmp "$T/ok.json" "$T/out/boot-image.cdx.json"
mk BI_OUT="$T/out" CYCLONEDX="$T/a\$b/x.json" make -C "$T/good" boot-image-cyclonedx
check "a dollar sign in the environment is kept" 0 "wrote"
expect "at the path as given" cmp "$T/ok.json" "$T/a\$b/x.json"
mk make -C "$T/good" boot-image-cyclonedx
check "the default BI_OUT is in the clone" 2 "missing in the set"
for name in BI_OUT CYCLONEDX SOURCE_DATE_EPOCH; do
	mk make -C "$T/good" boot-image-cyclonedx "$name=\$(shell touch $T/ran)"
	check "a dollar sign in $name on the command line is refused" 2 "a command-line $name holding a dollar sign is refused"
done
mk SOURCE_DATE_EPOCH="\$(shell touch $T/ran)" make -C "$T/good" boot-image-cyclonedx BI_OUT="$T/out"
check "a dollar sign in SOURCE_DATE_EPOCH in the environment reaches the script" 2 "is not a number of seconds: '\$(shell touch"
if [ -e "$T/ran" ]; then fail "no command in a value is run"; else pass "no command in a value is run"; fi
run env -u SOURCE_DATE_EPOCH make -C "$T/good" boot-image-cyclonedx BI_OUT="$T/out"
check "make without SOURCE_DATE_EPOCH" 2 "SOURCE_DATE_EPOCH is not set"

finish
