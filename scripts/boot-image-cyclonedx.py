#!/usr/bin/env python3
"""scripts/boot-image-cyclonedx.py: the CycloneDX SBOM of a signed boot container.

Reads a set that `make boot-image` published and writes one CycloneDX 1.6 JSON
file with its eight payloads. The pins and licences are those of the tree this
script is in. Offline, standard library only. docs/sbom/README.md.

Usage: SOURCE_DATE_EPOCH=<seconds> boot-image-cyclonedx.py --set DIR --output FILE
Exit 0: FILE is written. Exit 1: an error, and nothing is at FILE. Exit 2: usage.
"""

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
