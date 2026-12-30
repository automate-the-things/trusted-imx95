#!/usr/bin/env bash
# test/platform_image_cyclonedx_test.sh: scripts/platform-image-cyclonedx.py and
# its writer scripts/cyclonedx.py on the SPDX fixture of test/testdata/sbom/.
# The output is validated against the CycloneDX 1.6 schema there. Offline.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "$0")/lib.sh"

SC="$ROOT/scripts/platform-image-cyclonedx.py"
DATA="$ROOT/test/testdata/sbom"
S=example-image-example-machine.rootfs-1
T=$TMP_ROOT
EPOCH=1767225600
VENV=$("$ROOT/scripts/ahab/spsdk-venv.sh") || { fail "the pinned environment with fastjsonschema"; finish; }

# out_dir NAME: a published output directory made from the fixture.
out_dir() {
	mkdir -p "$T/$1"
	cp "$DATA/image/$S.manifest" "$DATA/image/$S.spdx.json" "$T/$1/"
	printf 'image\n' >"$T/$1/$S.wic"
	printf 'archive\n' >"$T/$1/$S.tar"
	printf 'tree\n' >"$T/$1/example.dtb"
	grep -E '^(manifest_commit|layer_[A-Za-z0-9_]+_commit)=' "$ROOT/platform-image/manifest.lock" >"$T/$1/build-info.txt"
	sums "$1"
}
sums() { (cd "$T/$1" && sha256sum -- *.dtb "$S".* >SHA256SUMS); }

# convert NAME [option...]: runs the converter on the directory, into NAME.json.
convert() {
	local name=$1
	shift
	run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/$name" --output "$T/$name.json" "$@"
}

# refused LABEL NAME MESSAGE: the last run failed for that reason and left nothing.
refused() {
	check "$1" 1 "$3"
	if [ -e "$T/$2.json" ]; then fail "$1: no output is left"; else pass "$1: no output is left"; fi
}

# edit NAME PYTHON: changes the SPDX graph g of the directory, or one element by its id, el("package/x").
edit() {
	python3 -I - "$T/$1/$S.spdx.json" "$2" <<'EOF'
import json, sys
path, code = sys.argv[1:]
with open(path, encoding="utf-8") as f:
    doc = json.load(f)
g = doc["@graph"]
def el(end):
    return next(o for o in g if o.get("spdxId", "").endswith("/image/" + end))
exec(code)
with open(path, "w", encoding="utf-8") as f:
    json.dump(doc, f)
EOF
	sums "$1"
}

# --- the kept fields ---------------------------------------------------------

out_dir ok
convert ok
check "the fixture converts" 0 "SUMMARY sbom: PASS" "platform-image-cyclonedx: wrote"

cat >"$T/fields.py" <<'EOF'
import hashlib, json, sys
bom_path, out, stem, lock_path = sys.argv[1:]
with open(bom_path, encoding="utf-8") as f:
    bom = json.load(f)
def digest(name):
    with open(f"{out}/{name}", "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()
with open(lock_path, encoding="utf-8") as f:
    lock = dict(line.strip().split("=", 1) for line in f if "=" in line and not line.startswith("#"))
with open(f"{out}/{stem}.manifest", encoding="utf-8") as f:
    manifest = [line.split()[0] for line in f]
parts = {c["bom-ref"]: c for c in bom["components"]}
image = bom["metadata"]["component"]
kernel, lib, base = (parts["package:" + n] for n in ("kernel-image-6.1.0", "libexample", "base-example"))
tree = parts["devicetree:example.dtb"]
layers = {r: c for r, c in parts.items() if r.startswith("layer:")}
packages = [r for r in parts if r.startswith("package:")]
contents = sorted(packages + ["devicetree:example.dtb"])
revision = "0123456789abcdef" * 2 + "01234567"
patches = "Local patches are in the layers of this SBOM and in platform-image/ of trusted-imx95."
kernel_source = f"git+{lock['kernel_repo']}@{lock['kernel_commit']}"
def declared(expression):
    return [{"acknowledgement": "declared", "expression": expression}]
text = json.dumps(bom)
cases = [
    ("format", (bom["bomFormat"], bom["specVersion"], bom["version"]), ("CycloneDX", "1.6", 1)),
    ("timestamp", bom["metadata"]["timestamp"], "2026-01-01T00:00:00Z"),
    ("image name", image["name"], stem + ".wic"),
    ("image SHA-256", image["hashes"], [{"alg": "SHA-256", "content": digest(stem + ".wic")}]),
    ("packages are the manifest", sorted(packages), sorted("package:" + n for n in manifest)),
    ("the image depends on its contents", bom["dependencies"], [{"ref": image["bom-ref"], "dependsOn": contents}]),
    ("names", (kernel["name"], lib["name"], base["name"]), ("kernel-image-6.1.0", "libexample", "base-example")),
    ("versions", (kernel["version"], lib["version"], base["version"]), ("6.1.0", "2.4", "1.0")),
    ("kernel licence", kernel["licenses"], declared("GPL-2.0-only WITH Linux-syscall-note")),
    ("LicenseRef- licence", lib["licenses"], declared("MIT AND LicenseRef-Example")),
    ("git location", kernel["externalReferences"],
     [{"type": "source-distribution", "url": f"git+https://example.invalid/linux.git@{revision}", "comment": patches},
      {"type": "vcs", "url": f"git+https://example.invalid/linux.git@{revision}"}]),
    ("device tree source", tree["externalReferences"],
     [{"type": "source-distribution", "url": kernel_source, "comment": patches}, {"type": "vcs", "url": kernel_source}]),
    ("only GPL components have a source distribution", sorted(r for r, c in parts.items() if "source-distribution" in
     [e["type"] for e in c.get("externalReferences", [])]), ["devicetree:example.dtb", "package:kernel-image-6.1.0"]),
    ("source revision and second CPE", {p["name"]: p["value"] for p in kernel["properties"]},
     {"trusted-imx95:source-revision": revision, "trusted-imx95:cpe": "cpe:2.3:*:example:kernel:6.1.0:*:*:*:*:*:*:*"}),
    ("archive location and checksum", lib["externalReferences"],
     [{"type": "distribution", "url": "https://example.invalid/libexample-2.4.tar.gz",
       "hashes": [{"alg": "SHA-256", "content": "a" * 64}]}]),
    ("package checksum", lib["hashes"], [{"alg": "SHA-512", "content": "b" * 128}]),
    ("CPE", (kernel["cpe"], lib["cpe"]),
     ("cpe:2.3:*:*:example_kernel:6.1.0:*:*:*:*:*:*:*", "cpe:2.3:*:*:libexample:2.4:*:*:*:*:*:*:*")),
    ("package URL", lib["purl"], "pkg:yocto/example/libexample@2.4"),
    ("supplier", lib["supplier"], {"name": "Example Supplier"}),
    ("a package without the optional fields", sorted(base), ["bom-ref", "licenses", "name", "type", "version"]),
    ("device tree", (tree["version"], tree["hashes"][0]["content"], tree["licenses"]),
     (lock["kernel_commit"], digest("example.dtb"), declared("GPL-2.0-only WITH Linux-syscall-note"))),
    ("layers have their pinned commits", sorted(c["version"] for c in layers.values()),
     sorted(v for k, v in lock.items() if k.startswith("layer_") and k.endswith("_commit"))),
    ("layers are not contents", {c["scope"] for c in layers.values()}, {"excluded"}),
    ("a layer's licence", layers["layer:meta-arm"]["licenses"], declared("MIT")),
    ("a layer without a licence file", (layers["layer:meta-timesys"].get("licenses"),
     layers["layer:meta-timesys"]["properties"][0]["value"]), (None, "no licence file in the pinned tree")),
    ("dropped: files, licence text, build steps",
     [w for w in ("libexample.so", "leaves out", "do_create", "formulation") if w in text], []),
]
wrong = [f"{name}: {got!r}, want {want!r}" for name, got, want in cases if got != want]
print("\n".join(wrong) or f"{len(cases)} fields agree")
sys.exit(bool(wrong))
EOF
run python3 -I "$T/fields.py" "$T/ok.json" "$T/ok" "$S" "$ROOT/platform-image/manifest.lock"
check "every kept field has its value" 0 "fields agree"

# --- the schema --------------------------------------------------------------

cat >"$T/validate.py" <<'EOF'
import json, os, sys
import fastjsonschema
folder, *paths = sys.argv[1:]
def read(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)
def local(uri):
    return read(os.path.join(folder, os.path.basename(uri)))
valid = fastjsonschema.compile(read(os.path.join(folder, "bom-1.6.schema.json")), handlers={"http": local})
good = read(paths[0])
valid(good)
print("valid")
def broken(change):
    bom = read(paths[0])
    change(bom)
    try:
        valid(bom)
    except fastjsonschema.JsonSchemaValueException as err:
        print("refused:", str(err)[:70])
    else:
        sys.exit("a broken copy is accepted")
broken(lambda bom: bom["components"][0].update(type="package"))
broken(lambda bom: bom.update(serialNumber="1"))
broken(lambda bom: bom["metadata"]["component"]["hashes"][0].update(content="x"))
EOF
run "$VENV/bin/python" -I "$T/validate.py" "$DATA/cyclonedx-1.6" "$T/ok.json"
check "the output validates and a broken copy does not" 0 "valid" "refused: data.components[0].type" "refused: data.serialNumber" "refused: data.metadata.component.hashes[0].content"

# --- the source of GPL and LGPL packages --------------------------------------

out_dir lgpl
edit lgpl 'el("license/libexample")["simplelicensing_licenseExpression"] = "MIT AND (BSD-3-Clause OR LGPL-2.1-or-later)"; el("license/base-example")["simplelicensing_licenseExpression"] = "GPL-3.0-only"'
convert lgpl
check "a GPL package without a source is named and is no error" 0 "NOTE 1 GPL or LGPL package(s) without a source location: base-example" "wrote"
cat >"$T/source.py" <<'EOF'
import json, sys
with open(sys.argv[1], encoding="utf-8") as f:
    parts = {c["name"]: c for c in json.load(f)["components"]}
hashes = [{"alg": "SHA-256", "content": "a" * 64}]
url = "https://example.invalid/libexample-2.4.tar.gz"
comment = "Local patches are in the layers of this SBOM and in platform-image/ of trusted-imx95."
want = [{"type": "distribution", "url": url, "hashes": hashes},
        {"type": "source-distribution", "url": url, "hashes": hashes, "comment": comment}]
got = sorted(parts["libexample"]["externalReferences"], key=lambda r: r["type"])
sys.exit(f"{got!r}" if got != want or "externalReferences" in parts["base-example"] else 0)
EOF
expect "an LGPL archive is a source distribution with its checksum" python3 -I "$T/source.py" "$T/lgpl.json"
expect "that SBOM validates too" "$VENV/bin/python" -I "$T/validate.py" "$DATA/cyclonedx-1.6" "$T/lgpl.json"

# --- the same bytes ----------------------------------------------------------

out_dir order
edit order 'g.reverse(); [o["to"].reverse() for o in g if "to" in o]; [o["externalIdentifier"].reverse() for o in g if "externalIdentifier" in o]'
convert order
check "a graph in another order converts" 0 "wrote"
expect "it gives the same bytes" cmp "$T/ok.json" "$T/order.json"
EPOCH=1767225601 convert order
if cmp -s "$T/ok.json" "$T/order.json"; then fail "the timestamp follows SOURCE_DATE_EPOCH"; else pass "the timestamp follows SOURCE_DATE_EPOCH"; fi

# --- refusals ----------------------------------------------------------------

out_dir none
printf 'an older SBOM\n' >"$T/none.json"
edit none 'el("license/libexample")["simplelicensing_licenseExpression"] = "NONE"'
convert none
refused "the licence NONE" none "libexample: the licence is NONE"

out_dir noassertion
edit noassertion 'el("license/libexample")["simplelicensing_licenseExpression"] = "NOASSERTION"'
convert noassertion
refused "the licence NOASSERTION" noassertion "libexample declares NOASSERTION"

out_dir extra
printf 'zlib aarch64 1.3-r0\n' >>"$T/extra/$S.manifest"
convert extra
refused "an SBOM that disagrees with the manifest" extra "zlib 1.3-r0 is not in the SBOM"

out_dir version
printf 'kernel-image-6.1.0 aarch64 6.1.0-r0\nlibexample aarch64 2.5-r0\nbase-example aarch64 1.0-r0\n' >"$T/version/$S.manifest"
sums version
convert version
refused "a package of another version than the manifest" version "the SPDX file fails the check above"

out_dir twice
printf 'libexample aarch64 2.4-r0\n' >>"$T/twice/$S.manifest"
convert twice
refused "a repeated manifest line" twice "3 package components, but the manifest has 4 lines"

out_dir nowic
rm "$T/nowic/$S.wic"
sums nowic
convert nowic
refused "no .wic" nowic "SHA256SUMS lists 0 .wic files"

out_dir twowic
printf 'image\n' >"$T/twowic/$S.second.wic"
sums twowic
convert twowic
refused "two .wic files" twowic "SHA256SUMS lists 2 .wic files"

out_dir epoch
run env -u SOURCE_DATE_EPOCH python3 "$SC" --out "$T/epoch" --output "$T/epoch.json"
refused "no SOURCE_DATE_EPOCH" epoch "SOURCE_DATE_EPOCH is not set"
EPOCH=today convert epoch
refused "a malformed SOURCE_DATE_EPOCH" epoch "SOURCE_DATE_EPOCH is not a number of seconds: 'today'"

out_dir nokernel
edit nokernel 'el("package/kernel-image-6.1.0")["name"] = "other"'
printf 'other aarch64 6.1.0-r0\nlibexample aarch64 2.4-r0\nbase-example aarch64 1.0-r0\n' >"$T/nokernel/$S.manifest"
convert nokernel
refused "no kernel package" nokernel "no installed kernel-image package"

out_dir nodtb
(cd "$T/nodtb" && sha256sum -- "$S".* >SHA256SUMS)
convert nodtb
refused "no device tree" nodtb "SHA256SUMS lists no device tree"

out_dir local
edit local 'el("source/libexample/0")["software_downloadLocation"] = "file:///example/libexample.tar.gz"'
convert local
refused "a source with a local path" local "libexample: a source has a local path"

out_dir licences
edit licences 'el("relationship/lic-libexample")["to"].append(el("license/base-example")["spdxId"])'
convert licences
refused "two declared licences" licences "libexample: 2 declared licences, want one"

out_dir hash
edit hash 'el("package/libexample")["verifiedUsing"][0]["algorithm"] = "crc32"'
convert hash
refused "an unknown checksum algorithm" hash "libexample: unknown checksum algorithm 'crc32'"

# The element, its algorithm in the message, and a value that is wrong only in length or in one character.
n=0
while read -r element name algorithm value; do
	n=$((n + 1))
	out_dir "digest$n"
	edit "digest$n" "el('$element')['verifiedUsing'][0]['hashValue'] = $value"
	convert "digest$n"
	refused "the checksum $value of $element" "digest$n" "$name: not a $algorithm of"
done <<'EOF'
package/libexample libexample SHA-512 'b'*127
package/libexample libexample SHA-512 'b'*127+'B'
source/libexample/0 libexample SHA-256 'a'*63
source/libexample/0 libexample SHA-256 'a'*63+'g'
EOF

out_dir supplier
edit supplier 'el("package/libexample")["suppliedBy"] = "https://example.invalid/unknown"'
convert supplier
refused "a supplier without a name" supplier "libexample: the supplier has no name"

out_dir badsums
printf 'no checksum\n' >>"$T/badsums/SHA256SUMS"
convert badsums
refused "a malformed line in SHA256SUMS" badsums "SHA256SUMS: line 6 is not"

# info NAME SED: changes the build-info.txt of the directory, which SHA256SUMS does not list.
info() {
	sed "$2" "$T/$1/build-info.txt" >"$T/$1.info"
	mv "${T:?}/$1.info" "${T:?}/$1/build-info.txt"
}
for key in manifest_commit layer_meta_arm_commit; do
	out_dir "other-$key"
	info "other-$key" "s/^$key=.*/$key=0123/"
	convert "other-$key"
	refused "a build with another $key" "other-$key" "$key: build-info.txt has 0123, platform-image/manifest.lock has"
	out_dir "no-$key"
	info "no-$key" "/^$key=/d"
	convert "no-$key"
	refused "a build-info.txt without $key" "no-$key" "$key: 0 times in build-info.txt, want once"
	out_dir "double-$key"
	info "double-$key" "/^$key=/p"
	convert "double-$key"
	refused "a build-info.txt with $key twice" "double-$key" "$key: 2 times in build-info.txt, want once"
done
out_dir layer
printf 'layer_meta_example_commit=0123\n' >>"$T/layer/build-info.txt"
convert layer
refused "a layer that the lock does not have" layer "layer_meta_example_commit: 0 times in platform-image/manifest.lock, want once"
out_dir noinfo
rm "$T/noinfo/build-info.txt"
convert noinfo
refused "no build-info.txt" noinfo "the output directory has no build-info.txt"

# pins NAME PATTERN: a tree with the scripts and the pins, without the licence rows that match.
pins() {
	mkdir -p "$T/$1-tree/sbom" "$T/$1-tree/platform-image" "$T/$1-tree/scripts"
	for script in platform-image-cyclonedx platform-image-sbom-check cyclonedx pin-licences; do
		cp "$ROOT/scripts/$script.py" "$T/$1-tree/scripts/"
	done
	cp "$ROOT/platform-image/manifest.lock" "$T/$1-tree/platform-image/"
	grep -v "$2" "$ROOT/sbom/pin-licences.txt" >"$T/$1-tree/sbom/pin-licences.txt"
}
for key in kernel_commit layer_meta_arm_commit; do
	out_dir "$key"
	pins "$key" "^platform-image/manifest.lock:$key"
	SC="$T/$key-tree/scripts/platform-image-cyclonedx.py" convert "$key"
	refused "no licence row for $key" "$key" "platform-image/manifest.lock:$key: no row in sbom/pin-licences.txt"
done
sed 's/^kernel_commit=.*/kernel_commit=0123456789abcdef0123456789abcdef01234567/' "$ROOT/platform-image/manifest.lock" >"$T/kernel_commit-tree/platform-image/manifest.lock"
cp "$ROOT/sbom/pin-licences.txt" "$T/kernel_commit-tree/sbom/"
SC="$T/kernel_commit-tree/scripts/platform-image-cyclonedx.py" convert kernel_commit
refused "a licence read at another commit" kernel_commit "but its licence was read at"
convert kernel_commit --root "$T/kernel_commit-tree"
check "there is no option for another tree" 2 "unrecognized arguments: --root"

sed '/^manifest_commit=/p' "$ROOT/platform-image/manifest.lock" >"$T/kernel_commit-tree/platform-image/manifest.lock"
SC="$T/kernel_commit-tree/scripts/platform-image-cyclonedx.py" convert kernel_commit
refused "a lock with manifest_commit twice" kernel_commit "manifest_commit: 2 times in platform-image/manifest.lock, want once"

# --- the target and the output path ------------------------------------------

out_dir two
for suffix in manifest spdx.json wic; do cp "$T/two/$S.$suffix" "$T/two/other-example-machine.rootfs-1.$suffix"; done
(cd "$T/two" && sha256sum -- *.dtb *.rootfs-1.* >SHA256SUMS)
convert two
refused "two images and no choice" two "2 targets match, want one"
convert two --image other-example-machine
check "--image names one of two images" 0 "wrote"

run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/ok" --output "$T/ok/$S.wic"
check "an output inside the directory is refused" 2 "--output is inside --out"
expect "and its files are kept" test -s "$T/ok/$S.wic"

mkdir "$T/folder"
run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/ok" --output "$T/folder"
check "an output that is a directory is refused" 2 "--output is not a regular file"
run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/ok" --output "$T/newfolder/"
check "an output that ends in a slash is refused" 2 "--output is not a regular file"

# A link at the output path: neither the link nor its target changes, whatever the inputs are.
printf 'another file\n' >"$T/target"
for name in ok none; do
	ln -s "$T/target" "$T/$name-link.json"
	run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/$name" --output "$T/$name-link.json"
	check "an output that is a link is refused ($name)" 2 "--output is a symbolic link"
	expect "the link is kept ($name)" test "$(readlink "$T/$name-link.json")" = "$T/target"
	expect "the linked file is kept ($name)" test "$(cat "$T/target")" = "another file"
done
ln -s "$T/absent" "$T/dangling.json"
run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/ok" --output "$T/dangling.json"
check "an output that is a dangling link is refused" 2 "--output is a symbolic link"
expect "the dangling link is kept" test -L "$T/dangling.json"
if [ -e "$T/absent" ]; then fail "the target of a dangling link is not made"; else pass "the target of a dangling link is not made"; fi
ln -s "$T/ok" "$T/linked-out"
run env SOURCE_DATE_EPOCH="$EPOCH" python3 "$SC" --out "$T/ok" --output "$T/linked-out/x.json"
check "an output inside the directory through a link is refused" 2 "--output is inside --out"

# --- the writer --------------------------------------------------------------

run python3 "$ROOT/scripts/cyclonedx.py"
check "the writer is no command" 2 "usage: a module for the SBOM scripts"

cat >"$T/writer.py" <<'EOF'
import importlib.util, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("cyclonedx", sys.argv[1])
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
def new():
    bom = c.Bom({"bom-ref": "image", "type": "file", "name": "image"}, "0" * 64, "0")
    bom.add_component({"bom-ref": "a", "type": "file", "name": "part-a"}, "MIT")
    return bom
def error(action):
    try:
        action(new())
    except c.Error as err:
        print(err)
    else:
        sys.exit("no error")
error(lambda b: b.add_component({"bom-ref": "a", "type": "file", "name": "part-b"}, "MIT"))
error(lambda b: b.add_component({"bom-ref": "b", "type": "file", "name": "part-c"}, " "))
error(lambda b: b.add_component({"bom-ref": "b", "type": "file", "name": "part-d"}))
error(lambda b: b.add_component({"bom-ref": "b", "type": "file", "name": "part-e"}, "MIT AND (NONE)"))
error(lambda b: c.Bom({"bom-ref": "image", "type": "file", "name": "image-g"}, "0" * 63, "0"))
error(lambda b: (b.add_dependency("image", "missing"), b.document()))
error(lambda b: (b.add_dependency("lost", "a"), b.document()))
def listed(properties):
    bom = new()
    bom.add_component({"bom-ref": "b", "type": "file", "name": "part-f", "properties": properties}, "MIT")
    return bom.document()
items = [{"name": "x", "value": "1"}, {"name": "x", "value": "2"}]
def hashed(algorithm, content):
    return {"bom-ref": "b", "type": "file", "name": "part-h", "hashes": [{"alg": algorithm, "content": content}]}
error(lambda b: b.add_component(hashed("CRC-32", "0" * 8), "MIT"))
error(lambda b: b.add_component(hashed("MD5", None), "MIT"))
error(lambda b: c.Bom({**hashed("MD5", ""), "externalReferences": [hashed("SHA-1", "0" * 41)]}, "0" * 64, "0"))
for algorithm, digits in c.HASH_DIGITS.items():
    new().add_component(hashed(algorithm, "0f" * (digits // 2)), "MIT")
gpl = ["GPL-2.0-only", "GPL-2.0+", "GPL-3.0-or-later WITH GCC-exception-3.1", "LGPL-2.1-only", "LGPL-3.0-or-later",
       "MIT AND (Zlib OR GPL-2.0-or-later)", "gpl-2.0-only", "LicenseRef-GPL-2.0-with-OpenSSL-exception", "GPL"]
other = ["MIT", "AGPL-3.0-only", "GFDL-1.3-only", "NGPL", "LicenseRef-Example", "Apache-2.0 WITH LLVM-exception"]
wrong = [e for e in gpl if not c.needs_source(e)] + [e for e in other if c.needs_source(e)]
print("GPL and LGPL need a source" if not wrong else f"wrong: {wrong}")
print("lists are sorted" if listed(items) == listed(items[::-1]) else "lists keep their order")
EOF
run python3 -I "$T/writer.py" "$ROOT/scripts/cyclonedx.py"
check "the writer refuses bad components and references" 0 "part-b: a second component with the reference a" "part-c: the licence is empty" "part-d: the licence is empty" "part-e: the licence is NONE" "image-g: not a SHA-256" "unknown reference missing" "unknown reference lost" "part-h: unknown checksum algorithm 'CRC-32'" "part-h: not a MD5 of 32" "part-h: not a SHA-1 of 40" "GPL and LGPL need a source" "lists are sorted"

cat >"$T/algorithms.py" <<'EOF'
import importlib.util, json, sys
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("cyclonedx", sys.argv[1])
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)
with open(sys.argv[2], encoding="utf-8") as f:
    wanted = json.load(f)["definitions"]["hash-alg"]["enum"]
differ = sorted(set(wanted) ^ set(c.HASH_DIGITS))
print(f"differ: {differ}" if differ else "every algorithm of the schema")
EOF
run python3 -I "$T/algorithms.py" "$ROOT/scripts/cyclonedx.py" "$DATA/cyclonedx-1.6/bom-1.6.schema.json"
check "the writer knows the checksum algorithms of the schema" 0 "every algorithm of the schema"

# The converter runs with a conversion that also makes a link at the output path.
cat >"$T/late.py" <<'EOF'
import importlib.util, os, sys
sys.dont_write_bytecode = True
script, link, target, *args = sys.argv[1:]
spec = importlib.util.spec_from_file_location("converter", script)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
convert = m.convert
def late(*given):
    bom = convert(*given)
    os.symlink(target, link)
    return bom
m.convert = late
sys.exit(m.main(args))
EOF
mkdir "$T/late"
run env SOURCE_DATE_EPOCH="$EPOCH" python3 -I "$T/late.py" "$SC" "$T/late/x.json" "$T/target" --out "$T/ok" --output "$T/late/x.json"
check "a link made during the conversion is refused" 1 "a file or link appeared there during the conversion"
expect "that link is kept" test "$(readlink "$T/late/x.json")" = "$T/target"
expect "the file it points to is kept" test "$(cat "$T/target")" = "another file"
expect "no partial file stays" test "$(ls -A "$T/late")" = x.json

# --- the Makefile target -----------------------------------------------------

mk() { run env SOURCE_DATE_EPOCH="$EPOCH" "$@"; }
mk make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok" CYCLONEDX="$T/make.json"
check "make platform-image-cyclonedx" 0 "wrote $T/make.json"
expect "it writes the same file" cmp "$T/ok.json" "$T/make.json"
mk make -C "$ROOT" platform-image-cyclonedx
check "make without OUT" 2 "set OUT=<output directory>"
mk make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok" CYCLONEDX="\$(HOME)/x.json"
check "a dollar sign on the command line is refused" 2 "a command-line CYCLONEDX holding a dollar sign is refused"
mkdir "$T/a\$b"
mk CYCLONEDX="$T/a\$b/x.json" make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok"
check "a dollar sign in the environment is kept" 0 "wrote"
expect "at the path as given" test -s "$T/a\$b/x.json"
run env -u SOURCE_DATE_EPOCH make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok" CYCLONEDX="$T/line.json" SOURCE_DATE_EPOCH="$EPOCH"
check "SOURCE_DATE_EPOCH on the command line" 0 "wrote $T/line.json"
expect "it gives the same bytes as in the environment" cmp "$T/ok.json" "$T/line.json"
run env -u SOURCE_DATE_EPOCH make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok" CYCLONEDX="$T/line.json"
check "make without SOURCE_DATE_EPOCH" 2 "SOURCE_DATE_EPOCH is not set"
run env -u SOURCE_DATE_EPOCH make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok" CYCLONEDX="$T/line.json" SOURCE_DATE_EPOCH="\$(shell touch $T/ran; echo $EPOCH)"
check "a dollar sign in SOURCE_DATE_EPOCH on the command line is refused" 2 "a command-line SOURCE_DATE_EPOCH holding a dollar sign is refused"
if [ -e "$T/ran" ]; then fail "a command in it is not run"; else pass "a command in it is not run"; fi
run env SOURCE_DATE_EPOCH="\$(shell touch $T/ran)" make -C "$ROOT" platform-image-cyclonedx OUT="$T/ok" CYCLONEDX="$T/line.json"
check "a dollar sign in SOURCE_DATE_EPOCH in the environment reaches the script as it is" 2 "is not a number of seconds: '\$(shell touch"
if [ -e "$T/ran" ]; then fail "a command in the environment value is not run"; else pass "a command in the environment value is not run"; fi
run make -C "$ROOT" -n platform-image-verify OUT="$T/ok" SOURCE_DATE_EPOCH="\$(EPOCH)"
check "another target does not refuse it" 0 "scripts/platform-image-verify.sh"

finish
