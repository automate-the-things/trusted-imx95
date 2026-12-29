#!/usr/bin/env python3
"""scripts/platform-image-cyclonedx.py: the CycloneDX SBOM of a platform image.

Converts the Yocto SPDX 3.0 file of a published output directory into one
CycloneDX 1.6 JSON file, after the checks of platform-image-sbom-check.py.
Offline, standard library only. docs/sbom/README.md says what is kept.

Usage: SOURCE_DATE_EPOCH=<seconds> platform-image-cyclonedx.py --out DIR --output FILE [--image <image>-<machine>]
Exit 0: FILE is written. Exit 1: an error, and nothing is at FILE. Exit 2: usage.
"""

import argparse
import importlib.util
import os
import re
import sys

# The helpers next to this file; no bytecode cache is written into the clone.
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))


def load(name):
    """The module of a script in this directory."""
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), os.path.join(HERE, f"{name}.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


check = load("platform-image-sbom-check")
cyclonedx = load("cyclonedx")
pins = load("pin-licences")
Error = cyclonedx.Error

SUM_LINE = re.compile(r"([0-9a-f]{64}) [ *](.+)")
COMMIT_KEY = re.compile(r"manifest_commit|layer_.*_commit")
KERNEL_ROW = f"{pins.MANIFEST}:kernel_commit"
PROPERTY = "trusted-imx95:"
PATCHES = "Local patches are in the layers of this SBOM and in platform-image/ of trusted-imx95."
HASHES = {
    "md5": "MD5",
    "sha1": "SHA-1",
    "sha256": "SHA-256",
    "sha384": "SHA-384",
    "sha512": "SHA-512",
    "sha3_256": "SHA3-256",
    "sha3_384": "SHA3-384",
    "sha3_512": "SHA3-512",
}


def read_sums(out):
    """The [(name, SHA-256)] of the output directory's SHA256SUMS."""
    with open(os.path.join(out, "SHA256SUMS"), encoding="utf-8") as handle:
        lines = handle.read().splitlines()
    sums = []
    for number, line in enumerate(lines, 1):
        match = SUM_LINE.fullmatch(line)
        if not match:
            raise Error(f"SHA256SUMS: line {number} is not '<SHA-256>  <name>'")
        sums.append((match[2], match[1]))
    return sums


def find_target(out, image):
    """The (stem, manifest, SPDX file) of the image, which may be left out when the directory holds one."""
    targets = check.pairs_in(out)
    names = [stem.partition(".rootfs")[0] for stem, _, _ in targets]
    if image:
        targets = [target for name, target in zip(names, targets) if name == image]
    if len(targets) != 1:
        raise Error(f"{len(targets)} targets match, want one; the directory holds {', '.join(names)}")
    return targets[0]


def hashes(element):
    """The checksums of an SPDX element."""
    found = []
    for item in check.as_list(element.get("verifiedUsing")):
        algorithm = HASHES.get(item.get("algorithm"))
        if not algorithm:
            raise Error(f"{element.get('name')}: unknown checksum algorithm {item.get('algorithm')!r}")
        found.append({"alg": algorithm, "content": item.get("hashValue")})
    return found


def source_references(location, checksums, licence):
    """The references of one source. A GPL or LGPL component also names it as its source distribution."""
    reference = {"type": "vcs" if check.GIT_LOCATION.match(location) else "distribution", "url": location}
    if checksums:
        reference["hashes"] = checksums
    if not cyclonedx.needs_source(licence):
        return [reference]
    return [reference, {**reference, "type": "source-distribution", "comment": PATCHES}]


def add_sources(sbom, package, component, licence):
    """Adds the download locations, checksums and revisions of the sources of the package's own recipe."""
    references, properties = {}, component["properties"]
    rootfs = set(sbom.rootfs_builds())
    for build in set(sbom.sources("hasOutput", package)) - rootfs:
        for source in sbom.targets("hasInput", build):
            element = sbom.by_id.get(source, {})
            location = element.get("software_downloadLocation")
            if not location or location in cyclonedx.NO_LICENCE:
                continue
            if location.startswith(("/", "file:")):
                raise Error(f"{component['name']}: a source has a local path as its download location")
            revision = check.GIT_LOCATION.match(location)
            references[source] = source_references(location, hashes(element), licence)
            if revision:
                properties.append({"name": PROPERTY + "source-revision", "value": revision[1]})
    component["externalReferences"] = [item for items in references.values() for item in items]


def package_component(sbom, package, element, licence):
    """The component of one installed package."""
    name = element["name"]
    component = {
        "bom-ref": f"package:{name}",
        "type": "application",
        "name": name,
        "version": element["software_packageVersion"],
        "hashes": hashes(element),
        "properties": [],
    }
    identifiers = [
        (item.get("externalIdentifierType"), item.get("identifier"))
        for item in check.as_list(element.get("externalIdentifier"))
    ]
    purls = [element.get("software_packageUrl")] + sorted(v for k, v in identifiers if k == "packageUrl")
    component["purl"] = next((purl for purl in purls if purl), None)
    # CycloneDX has one CPE per component, the others become properties.
    cpes = sorted({v for k, v in identifiers if k in ("cpe22", "cpe23")})
    component["cpe"] = cpes[0] if cpes else None
    component["properties"] += [{"name": PROPERTY + "cpe", "value": cpe} for cpe in cpes[1:]]
    supplier = element.get("suppliedBy")
    if supplier:
        agent = supplier if isinstance(supplier, dict) else sbom.by_id.get(supplier, {})
        if not agent.get("name"):
            raise Error(f"{name}: the supplier has no name in the SPDX file")
        component["supplier"] = {"name": agent["name"]}
    add_sources(sbom, package, component, licence)
    return {key: value for key, value in component.items() if value}


def check_build_info(out, lock):
    """Compares the manifest and layer commits of the lock with the build-info.txt of the output directory."""
    path = os.path.join(out, "build-info.txt")
    if not os.path.isfile(path):
        raise Error("the output directory has no build-info.txt")
    built = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle.read().splitlines():
            key, equals, value = line.partition("=")
            if equals and COMMIT_KEY.fullmatch(key):
                built.setdefault(key, []).append(value)
    pinned = {key: values for key, values in lock.items() if COMMIT_KEY.fullmatch(key)}
    for key in sorted({"manifest_commit", *pinned, *built}):
        for name, found in (("build-info.txt", built), (pins.MANIFEST, pinned)):
            if len(found.get(key, [])) != 1:
                raise Error(f"{key}: {len(found.get(key, []))} times in {name}, want once")
        if built[key] != pinned[key]:
            raise Error(f"{key}: build-info.txt has {built[key][0]}, {pins.MANIFEST} has {pinned[key][0]}")


def pin_row(rows, key, value):
    """The licence row of a pin, which must have been read at the pinned value."""
    row = rows.get(key)
    if not row:
        raise Error(f"{key}: no row in {pins.TABLE}")
    if row["value"] != value:
        raise Error(f"{key}: pinned at {value}, but its licence was read at {row['value']}")
    return row


def add_device_trees(bom, image, sums, row, repository):
    """Adds each published device tree. The kernel recipe builds them and no package holds them."""
    trees = [(name, digest) for name, digest in sums if name.endswith(".dtb")]
    if not trees:
        raise Error("SHA256SUMS lists no device tree (.dtb), and the SPDX file has no package for it")
    for name, digest in trees:
        component = {
            "bom-ref": f"devicetree:{name}",
            "type": "data",
            "name": name,
            "version": row["value"],
            "hashes": [{"alg": "SHA-256", "content": digest}],
            "externalReferences": source_references(f"git+{repository}@{row['value']}", [], row["licence"]),
        }
        bom.add_component(component, row["licence"])
        bom.add_dependency(image, component["bom-ref"])


def add_layers(bom, lock, rows):
    """Adds the layers the image was built from. They are not in the image, so it does not depend on them."""
    for key in sorted(key for key in lock if re.fullmatch(r"layer_.+_commit", key)):
        commit = lock[key][0]
        row = pin_row(rows, f"{pins.MANIFEST}:{key}", commit)
        component = {
            "bom-ref": f"layer:{row['component']}",
            "type": "application",
            "scope": "excluded",
            "name": row["component"],
            "version": commit,
            "externalReferences": [{"type": "vcs", "url": lock[key.removesuffix("commit") + "repo"][0]}],
        }
        licence = row["licence"]
        if licence == pins.NOASSERTION:
            licence = None
            component["properties"] = [{"name": PROPERTY + "licence", "value": "no licence file in the pinned tree"}]
        bom.add_component(component, licence)


def convert(out, image, root, epoch):
    """The Bom of one image of an output directory; root is the tree with the pins."""
    stem, manifest, spdx = find_target(out, image)
    sums = read_sums(out)
    wics = []
    for name, digest in sums:
        match = check.ROOTFS_STEM.match(name)
        if match and match[1] == stem and name.endswith(".wic"):
            wics.append((name, digest))
    if len(wics) != 1:
        raise Error(f"SHA256SUMS lists {len(wics)} .wic files for {stem}, want one")
    name, _, version = stem.partition(".rootfs")
    artifact = {
        "bom-ref": f"image:{name}",
        "type": "operating-system",
        "name": wics[0][0],
        "version": version.lstrip("-") or "0",
    }
    bom = cyclonedx.Bom(artifact, wics[0][1], epoch)

    if not check.check_pair(manifest, spdx):
        raise Error(f"{stem}: the SPDX file fails the check above")
    sbom = check.Sbom(check.read_graph(spdx))
    installed = sbom.installed()
    sourceless = []
    for package, element in installed.items():
        licences = sbom.licence(package)
        if len(licences) != 1:
            raise Error(f"{element['name']}: {len(licences)} declared licences, want one")
        component = package_component(sbom, package, element, licences[0])
        if cyclonedx.needs_source(licences[0]) and "externalReferences" not in component:
            sourceless.append(component["name"])
        bom.add_component(component, licences[0])
        bom.add_dependency(artifact["bom-ref"], component["bom-ref"])
    if sourceless:
        names = ", ".join(sorted(sourceless))
        print(f"NOTE {len(sourceless)} GPL or LGPL package(s) without a source location: {names}", file=sys.stderr)
    with open(manifest, encoding="utf-8") as handle:
        lines = sum(1 for line in handle if line.strip())
    if len(installed) != lines:
        raise Error(f"{len(installed)} package components, but the manifest has {lines} lines")

    lock_pins = pins.Pins(root)
    lock = pins.assignments(lock_pins, pins.MANIFEST)
    rows, errors = pins.read_rows(os.path.join(root, pins.TABLE))
    for error in lock_pins.errors + errors:
        raise Error(error)
    check_build_info(out, lock)
    names = [element["name"] for element in installed.values()]
    if not any(name.startswith("kernel-image") for name in names):
        raise Error("the SPDX file has no installed kernel-image package")
    if not any(name.startswith("kernel-devicetree") for name in names):
        row = pin_row(rows, KERNEL_ROW, lock["kernel_commit"][0])
        add_device_trees(bom, artifact["bom-ref"], sums, row, lock["kernel_repo"][0])
    add_layers(bom, lock, rows)
    return bom


def main(argv):
    """The command line."""
    parser = argparse.ArgumentParser(
        prog="platform-image-cyclonedx.py",
        description="Write the CycloneDX 1.6 SBOM of a platform image from its Yocto SPDX file. "
        "SOURCE_DATE_EPOCH gives its timestamp. Exit 0 written, 1 error, 2 usage.",
    )
    parser.add_argument("--out", metavar="DIR", required=True, help="a published platform-image output directory")
    parser.add_argument("--output", metavar="FILE", required=True, help="the SBOM to write, outside DIR; replaced")
    parser.add_argument("--image", metavar="NAME", help="<image>-<machine>, needed when DIR holds several")
    args = parser.parse_args(argv)
    # Only the directory is resolved: a link at the output path itself is refused.
    folder, name = os.path.split(args.output)
    out, output = os.path.realpath(args.out), os.path.join(os.path.realpath(folder), name)
    if name in ("", ".", ".."):
        parser.error("--output is not a regular file")
    if os.path.islink(output):
        parser.error("--output is a symbolic link")
    if os.path.commonpath([out, output]) == out:
        parser.error("--output is inside --out, whose files SHA256SUMS lists")
    if os.path.exists(output) and not os.path.isfile(output):
        parser.error("--output is not a regular file")
    try:
        if os.path.exists(output):
            os.unlink(output)
        convert(out, args.image, os.path.dirname(HERE), os.environ.get("SOURCE_DATE_EPOCH", "")).write(output)
    except (Error, check.InputError, OSError, UnicodeDecodeError) as err:
        sys.stdout.flush()
        print(f"platform-image-cyclonedx: {err}", file=sys.stderr)
        return 1
    print(f"platform-image-cyclonedx: wrote {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
