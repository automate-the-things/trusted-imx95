#!/usr/bin/env python3
"""scripts/boot-image-cyclonedx.py: the CycloneDX SBOM of a signed boot container.

Reads a set that `make boot-image` published and writes one CycloneDX 1.6 JSON
file with its eight payloads. The pins and licences are those of the tree this
script is in. Offline, standard library only. docs/sbom/README.md.

Usage: SOURCE_DATE_EPOCH=<seconds> boot-image-cyclonedx.py --set DIR --output FILE
Exit 0: FILE is written. Exit 1: an error, and nothing is at FILE. Exit 2: usage.
"""

import argparse
import hashlib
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


cyclonedx = load("cyclonedx")
pins = load("pin-licences")
Error = cyclonedx.Error

IMAGE = "boot-image.bin"
SUMMED = (IMAGE, "srk-table-hash.txt", "inputs.txt", "record.txt")
PAYLOADS = ("ele.bin", "oei.bin", "m33_image.bin", "m7_image.bin", "spl.bin", "bl31.bin", "u-boot.bin", "tee.bin")
TOOLS = ("nxpimage", "python", "spsdk-venv")
SUM_LINE = re.compile(r"([0-9a-f]{64}) [ *](.+)")
INPUT_LINE = re.compile(r"(\S+) (\S+) ([0-9a-f]{64})")
# The kinds of line of record.txt, each with what follows its first word.
RECORD_LINES = {
    "tool": re.compile(r"(\S+) (\S.*)"),
    "signer": re.compile(r"type=.+"),
    "srk_type": re.compile(r"\S.*"),
    "hash_type": re.compile(r"\S.*"),
    "config": re.compile(r"\S+ [0-9a-f]{64}"),
    "manifest": re.compile(r"\S+ [0-9a-f]{64}"),
    "policy": re.compile(r"[0-9a-f]{64}"),
    "srk_pubkey": re.compile(r"[0-3] [0-9a-f]{64}"),
    "srk_table_hash": re.compile(r"[0-9A-F]{64}(?:[0-9A-F]{64})?"),
    "input": INPUT_LINE,
    "image": re.compile(r"(\S+) ([0-9a-f]{64})"),
}
INPUTS = "boot-container/inputs.lock"
BSP = "secure-world/bsp.lock"
SM_LOCK = "system-manager/sm.lock"
SM_PATCHES = "system-manager/patches"
PROPERTY = "trusted-imx95:"
OEI_PIN = f"{pins.MANIFEST}:layer_meta_imx_commit#imx-oei"
# The licence row of each payload.
PAYLOAD_PINS = {
    "ele.bin": f"{INPUTS}:ele_version",
    "oei.bin": OEI_PIN,
    "m33_image.bin": f"{SM_LOCK}:sm_commit",
    "m7_image.bin": f"{INPUTS}:m7_commit",
    "spl.bin": f"{INPUTS}:uboot_commit",
    "bl31.bin": f"{BSP}:TFA_COMMIT",
    "u-boot.bin": f"{INPUTS}:uboot_commit",
    "tee.bin": f"{BSP}:OPTEE_COMMIT",
}
FTPM_PINS = (f"{BSP}:FTPM_COMMIT", f"{BSP}:MSTPM_COMMIT")
# The payload that the last column of a part's row names, and the artifacts outside the boot container.
ARTIFACTS = {"OEI": "oei.bin", "System Manager": "m33_image.bin", "fTPM trusted application": "tee.bin"}
ELSEWHERE = ("Linux image", "enclave client")
# The pins that are a download, with the keys of its address and SHA-256.
DOWNLOADS = {
    "ele_version": ("ele_installer_url", "ele_installer_sha256"),
    "toolchain_version": ("toolchain_url", "toolchain_sha256"),
}
LOCAL_PATCHES = {
    f"{INPUTS}:uboot_commit": "platform-image/recipes-bsp/u-boot/",
    f"{SM_LOCK}:sm_commit": f"{SM_PATCHES}/",
    OEI_PIN: "platform-image/recipes-bsp/imx-oei/",
}
# The payloads that boot-image-inputs.sh also takes as a file without a build record.
UNPROVEN = ("m33_image.bin", "bl31.bin", "tee.bin")
COMMIT_SOURCE = "the pin of the tree that wrote this SBOM; the published set does not prove the commit of this file"


def read_payloads(lines):
    """The {payload: SHA-256} of the lines of inputs.txt, or of the input lines of record.txt."""
    found = {}
    for source, text in lines:
        match = INPUT_LINE.fullmatch(text)
        if not match:
            raise Error(f"{source} is not '<payload> real <SHA-256>'")
        name, word, digest = match.groups()
        if name not in PAYLOADS:
            raise Error(f"{source}: unknown payload {name!r}")
        if name in found:
            raise Error(f"{source}: a second line for {name}")
        if word != "real":
            raise Error(f"{source}: {name} is marked {word}, want real")
        found[name] = digest
    return found


def read_record(lines):
    """The payload digests, the digest of the image and the [(tool, version)] of the lines of record.txt."""
    inputs, images, tools = [], [], {}
    for number, line in enumerate(lines, 1):
        where = f"record.txt: line {number}"
        if line.startswith("#"):
            continue
        word, _, rest = line.partition(" ")
        if word not in RECORD_LINES:
            raise Error(f"{where}: unknown word {word!r}")
        match = RECORD_LINES[word].fullmatch(rest)
        if not match:
            raise Error(f"{where} is not a {word} line")
        if word == "input":
            inputs.append((where, rest))
        elif word == "image":
            images.append(match.groups())
        elif word == "tool":
            if match[1] in tools or match[1] not in TOOLS:
                raise Error(f"{where}: an unknown or repeated tool {match[1]!r}")
            tools[match[1]] = match[2]
    if [name for name, _ in images] != [IMAGE]:
        raise Error(f"record.txt has not exactly one image line, for {IMAGE}")
    for tool in TOOLS:
        if tool not in tools:
            raise Error(f"record.txt has no tool line for {tool}")
    return read_payloads(inputs), images[0][1], sorted(tools.items())


def read_set(folder):
    """The digest of the image, the payload digests and the signing tools of a published set, after its checks."""
    content = {}
    for name in (*SUMMED, "SHA256SUMS"):
        path = os.path.join(folder, name)
        if not os.path.isfile(path):
            raise Error(f"{name}: missing in the set")
        with open(path, "rb") as handle:
            content[name] = handle.read()
    lines = {name: content[name].decode("utf-8").splitlines() for name in ("SHA256SUMS", "inputs.txt", "record.txt")}

    sums = {}
    for number, line in enumerate(lines["SHA256SUMS"], 1):
        match = SUM_LINE.fullmatch(line)
        if not match:
            raise Error(f"SHA256SUMS: line {number} is not '<SHA-256>  <name>'")
        if match[2] not in SUMMED or match[2] in sums:
            raise Error(f"SHA256SUMS: an unknown or repeated file {match[2]!r}")
        sums[match[2]] = match[1]
    digests = {name: hashlib.sha256(content[name]).hexdigest() for name in SUMMED}
    for name in SUMMED:
        if name not in sums:
            raise Error(f"SHA256SUMS does not list {name}")
        if sums[name] != digests[name]:
            raise Error(f"{name}: its SHA-256 is {digests[name]}, SHA256SUMS has {sums[name]}")

    payloads = read_payloads((f"inputs.txt: line {n}", line) for n, line in enumerate(lines["inputs.txt"], 1))
    recorded, image, tools = read_record(lines["record.txt"])
    for name in PAYLOADS:
        for source, found in (("inputs.txt", payloads), ("record.txt", recorded)):
            if name not in found:
                raise Error(f"{name}: no line in {source}")
        if payloads[name] != recorded[name]:
            raise Error(f"{name}: inputs.txt has {payloads[name]}, record.txt has {recorded[name]}")
    if image != digests[IMAGE]:
        raise Error(f"{IMAGE}: its SHA-256 is {digests[IMAGE]}, record.txt has {image}")
    return image, payloads, tools


def comment(key):
    """What the source reference of a pin needs said about it."""
    notes = []
    if "#" in key:
        notes.append("The pin that brings this component in.")
    if key in LOCAL_PATCHES:
        notes.append(f"Local patches are in {LOCAL_PATCHES[key]} of trusted-imx95.")
    return " ".join(notes)


def source_references(key, version, licence, locks):
    """The references and the properties that say where the pinned source of a component is."""
    source, _, name = key.partition("#")[0].partition(":")
    lock = locks[source]
    if name in DOWNLOADS:
        address, checksum = DOWNLOADS[name]
        reference = {
            "type": "distribution",
            "url": lock[address][0],
            "hashes": [{"alg": "SHA-256", "content": lock[checksum][0]}],
        }
    else:
        repository = lock[name.replace("commit", "repo").replace("COMMIT", "REPO")][0]
        reference = {"type": "vcs", "url": f"git+{repository}@{version}"}
    note = comment(key)
    if note:
        reference["comment"] = note
    if not cyclonedx.needs_source(licence):
        return [reference], []
    if name in DOWNLOADS:
        # The pinned archive is a binary one, so it is not named as the source.
        return [reference], [{"name": PROPERTY + "source", "value": f"{source} pins no address of the source"}]
    return [reference, {**reference, "type": "source-distribution"}], []


def pinned_component(who, key, table, values, locks):
    """The component of a pin without its name, digest and reference, and its licence."""
    row = table.get(key)
    if not row:
        raise Error(f"{who}: {key}: no row in {pins.TABLE}")
    value = values.get(key.partition("#")[0])
    if value is None:
        raise Error(f"{who}: {key}: the tree has no such pin")
    if row["value"] != value:
        raise Error(f"{who}: {key}: pinned at {value}, but its licence was read at {row['value']}")
    version = value.split()[0]
    references, properties = source_references(key, version, row["licence"], locks)
    component = {
        "description": row["component"],
        "version": version,
        "externalReferences": references,
        "properties": [{"name": PROPERTY + "pin", "value": key}, *properties],
    }
    return component, row["licence"]


def add_patches(component, root, wanted):
    """Records this repository's patches of the System Manager, whose joined SHA-256 is wanted."""
    folder = os.path.join(root, SM_PATCHES)
    names = sorted(name for name in os.listdir(folder) if name.endswith(".patch"))
    joined, patches = hashlib.sha256(), []
    for name in names:
        with open(os.path.join(folder, name), "rb") as handle:
            content = handle.read()
        joined.update(content)
        patches.append({"type": "unofficial", "diff": {"url": f"{SM_PATCHES}/{name}"}})
        value = f"{name} sha256:{hashlib.sha256(content).hexdigest()}"
        component["properties"].append({"name": PROPERTY + "patch", "value": value})
    if joined.hexdigest() != wanted:
        raise Error(f"{SM_PATCHES}: the patches have the SHA-256 {joined.hexdigest()}, {SM_LOCK} pins {wanted}")
    component["pedigree"] = {"patches": patches}


def check_digests(payloads, table, locks):
    """Refuses an enclave firmware container or a Cortex-M7 image that is not a pinned one."""
    if payloads["ele.bin"] not in locks[INPUTS].get("ele_container_sha256", []):
        raise Error(f"ele.bin: {payloads['ele.bin']} is not an ele_container_sha256 line of {INPUTS}")
    row = table.get(PAYLOAD_PINS["m7_image.bin"])
    if not row or payloads["m7_image.bin"] not in row["value"].split()[1:]:
        raise Error(f"m7_image.bin: no row in {pins.TABLE} for the digest {payloads['m7_image.bin']}")


def part_keys(table):
    """The rows of the parts linked into a payload, and the parts that must have a row."""
    keys = {key for key, row in table.items() if row["scope"] == "shipped" and row["artifact"] not in ELSEWHERE}
    keys.update(FTPM_PINS)
    for pin in (f"{pins.MANIFEST}:layer_meta_imx_commit", f"{SM_LOCK}:toolchain_version"):
        keys.update(f"{pin}#{part}" for part in pins.PARTS[pin])
    return sorted(keys - set(PAYLOAD_PINS.values()))


def convert(folder, root, epoch):
    """The Bom of a published set; root is the tree with the pins."""
    image, payloads, tools = read_set(folder)
    tree = pins.Pins(root)
    for source in (INPUTS, BSP, SM_LOCK, pins.MANIFEST):
        pins.read_lock(tree, source)
    table, errors = pins.read_rows(os.path.join(root, pins.TABLE))
    for error in tree.errors + errors:
        raise Error(error)
    locks = {source: pins.assignments(tree, source) for source in (INPUTS, BSP, SM_LOCK, pins.MANIFEST)}
    check_digests(payloads, table, locks)

    artifact = {"bom-ref": f"container:{IMAGE}", "type": "firmware", "name": IMAGE}
    bom = cyclonedx.Bom(artifact, image, epoch)
    for name in PAYLOADS:
        component, licence = pinned_component(name, PAYLOAD_PINS[name], table, tree.values, locks)
        component.update({"bom-ref": f"payload:{name}", "type": "firmware", "name": name})
        component["hashes"] = [{"alg": "SHA-256", "content": payloads[name]}]
        if name in UNPROVEN:
            component["properties"].append({"name": PROPERTY + "commit-source", "value": COMMIT_SOURCE})
        if name == "m33_image.bin":
            add_patches(component, root, locks[SM_LOCK]["sm_patch_sha256"][0])
        bom.add_component(component, licence)
        bom.add_dependency(artifact["bom-ref"], component["bom-ref"])
    for key in part_keys(table):
        component, licence = pinned_component("part", key, table, tree.values, locks)
        payload = ARTIFACTS.get(table[key]["artifact"])
        if not payload:
            raise Error(f"{key}: linked into {table[key]['artifact']!r}, which names no payload")
        component.update({"bom-ref": f"part:{key}", "type": "library", "name": component.pop("description")})
        bom.add_component(component, licence)
        bom.add_dependency(f"payload:{payload}", component["bom-ref"])
    for name, version in tools:
        role = [{"name": PROPERTY + "role", "value": "signing tool"}]
        tool = {"bom-ref": f"tool:{name}", "type": "application", "scope": "excluded", "name": name}
        bom.add_component({**tool, "version": version, "properties": role})
    return bom


def main(argv):
    """The command line."""
    parser = argparse.ArgumentParser(
        prog="boot-image-cyclonedx.py",
        description="Write the CycloneDX 1.6 SBOM of a boot container that make boot-image published. "
        "Run it in the checkout that built the set: the pins are those of this tree. "
        "SOURCE_DATE_EPOCH gives its timestamp. Exit 0 written, 1 error, 2 usage.",
    )
    parser.add_argument("--set", metavar="DIR", required=True, help="the published set, <BI_OUT>/current")
    parser.add_argument("--output", metavar="FILE", required=True, help="the SBOM to write, outside DIR; replaced")
    args = parser.parse_args(argv)
    # Only the directory is resolved: a link at the output path itself is refused.
    parent, name = os.path.split(args.output)
    folder, output = os.path.realpath(args.set), os.path.join(os.path.realpath(parent), name)
    if name in ("", ".", ".."):
        parser.error("--output is not a regular file")
    if os.path.islink(output):
        parser.error("--output is a symbolic link")
    if os.path.commonpath([folder, output]) == folder:
        parser.error("--output is inside --set, which is not changed")
    if os.path.exists(output) and not os.path.isfile(output):
        parser.error("--output is not a regular file")
    try:
        if os.path.exists(output):
            os.unlink(output)
        convert(folder, os.path.dirname(HERE), os.environ.get("SOURCE_DATE_EPOCH", "")).write(output)
    except (Error, OSError, UnicodeDecodeError) as err:
        print(f"boot-image-cyclonedx: {err}", file=sys.stderr)
        return 1
    print(f"boot-image-cyclonedx: wrote {args.output}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
