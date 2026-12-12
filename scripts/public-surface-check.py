#!/usr/bin/env python3
"""Check a tree's list of public surfaces (docs/public-surface-stability/).

public-surface/surfaces.lock lists every public surface of the repository with
its version, and the pins of the vendor formats, which are pinned and never
versioned here. Checks:

  L1 surfaces: the four surfaces are each listed with a version of their form,
     the word none is accepted for the update interface only, and no key is
     unknown.
  L2 vendor pins: the boot container and the enclave's messages each name at
     least one <file>:<key> pin, each file is in the tree and holds the key with
     a value, and neither format is given a version.
  G1 goldens: test/golden/evidence-bundle/v<evidence_bundle_version>/ is a
     directory holding at least one case directory and nothing else. Whether
     the current tools read and write each case is test/public_surface_golden_test.sh.

Usage: public-surface-check.py <tree>. Exit 0 when no check fails, 1 when one
fails, 2 when the tree or the list cannot be read.
"""
import os
import re
import sys

LIST = "public-surface/surfaces.lock"
KEY = re.compile(r"[A-Za-z][A-Za-z0-9_]*")
RELEASE = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?")
SURFACES = (
    ("the device side of hsm-device-protocol", (
        ("hdp_device_side_release", RELEASE, "a go-xkms release tag (v<major>.<minor>.<patch>)"),
        ("hdp_device_side_commit", re.compile(r"[0-9a-f]{40}"), "a 40-digit commit"),
    )),
    ("the evidence bundle", (
        ("evidence_bundle_format", re.compile(r"[a-z0-9][a-z0-9./-]*"), "a format name"),
        ("evidence_bundle_version", re.compile(r"[1-9][0-9]*"), "a positive whole number"),
    )),
    ("the provisioning record", (
        ("station_record_version", re.compile(r"[1-9][0-9]*"), "a positive whole number"),
    )),
    ("the update interface", (
        ("update_interface_version", re.compile(r"none|[1-9][0-9]*(\.[0-9]+)*"), "a version or none"),
    )),
)
NONE_ALLOWED = {"update_interface_version"}
VENDOR = (
    ("the boot container", "vendor_pin_boot_container", ("boot_container",)),
    ("the enclave's messages", "vendor_pin_enclave_messages", ("enclave_messages", "enclave_message")),
)
KNOWN = {key for _, keys in SURFACES for key, _, _ in keys} | {key for _, key, _ in VENDOR}
GOLDEN_ROOT = "test/golden"
# The surfaces with goldens: the key holding the version, the folder of
# test/golden/ whose v<version>/ holds the cases, and the form of a case: a
# directory (a capture) or a regular <case>.json file (a record).
GOLDENS = (
    ("the evidence bundle", "evidence_bundle_version", "evidence-bundle", "dir"),
    ("the provisioning record", "station_record_version", "station-record", "json"),
)
CASE_FORM = {"dir": "a case directory", "json": "a case file <case>.json"}


def is_case(path, form):
    """Whether path is a golden case of the given form; a symlink never is."""
    if os.path.islink(path):
        return False
    if form == "dir":
        return os.path.isdir(path)
    return os.path.isfile(path) and path.endswith(".json") and len(os.path.basename(path)) > len(".json")


def load_list(tree):
    """The list's entries and the faults of its lines; None when there is no list.

    An unreadable list raises OSError (exit 2); a missing one is a fault."""
    path = os.path.join(tree, LIST)
    if not os.path.lexists(path):
        return None, [f"{LIST} is missing: no surface is listed"]
    if os.path.islink(path) or not os.path.isfile(path):
        return None, [f"{LIST} is not a regular file"]
    with open(path, "rb") as handle:
        data = handle.read()
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return None, [f"{LIST} is not UTF-8 text"]
    entries, faults = {}, []
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        key, value = key.strip(), value.strip()
        if not sep or not KEY.fullmatch(key):
            faults.append(f"{LIST}:{number} is not a key=value line")
            continue
        if key in entries:
            faults.append(f"{LIST}:{number} lists {key} a second time")
            continue
        entries[key] = value
    return entries, faults


def vendor_version_keys(entries):
    """Keys that give a vendor format a version, which this repository never does."""
    found = []
    for key in entries:
        low = key.lower()
        if "version" not in low:
            continue
        names = [name for name, _, words in VENDOR if any(word in low for word in words)]
        if names:
            found.append((names[0], key))
        elif low.startswith("vendor_"):
            found.append(("a vendor format", key))
    return found


def l1_surfaces(entries, line_faults):
    faults = list(line_faults)
    if entries is None:
        return faults
    for surface, keys in SURFACES:
        for key, form, what in keys:
            if key not in entries:
                faults.append(f"{surface} is not listed with its version: no {key}")
                continue
            value = entries[key]
            if not value:
                faults.append(f"{surface}: {key} has no value")
            elif value == "none" and key not in NONE_ALLOWED:
                faults.append(f"{surface}: {key} is none; only the update interface may list none")
            elif not form.fullmatch(value):
                faults.append(f"{surface}: {key}={value} is not {what}")
    vendor = {key for _, key in vendor_version_keys(entries)}
    for key in entries:
        if key not in KNOWN and key not in vendor:
            faults.append(f"{key} is not a key of the list (unknown surface or pin)")
    return faults


def pin_value(text, key):
    """The value of the first `key=value` or `key==value` line, or None."""
    pattern = re.compile(r"^[ \t]*" + re.escape(key) + r"[ \t]*==?[ \t]*([^\s\\]*)", re.MULTILINE)
    match = pattern.search(text)
    return None if match is None else match.group(1)


def check_pin(tree, name, pin):
    rel, sep, key = pin.rpartition(":")
    if not sep or not rel or not KEY.fullmatch(key):
        return f"{name}: pin {pin!r} is not <file>:<key>"
    parts = rel.split("/")
    if rel.startswith("/") or ".." in parts or "" in parts:
        return f"{name}: pin {pin!r} names a file outside the tree"
    path = os.path.join(tree, rel)
    if os.path.islink(path) or not os.path.isfile(path):
        return f"{name}: pin {pin}: {rel} is not a file in the tree"
    with open(path, "rb") as handle:
        data = handle.read()
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return f"{name}: pin {pin}: {rel} is not UTF-8 text"
    value = pin_value(text, key)
    if value is None:
        return f"{name}: pin {pin}: {rel} has no {key} line"
    if not value or value == "UNREAD":
        return f"{name}: pin {pin}: {rel} holds {key} with no value"
    return None


def l2_vendor_pins(tree, entries):
    if entries is None:
        return [f"{LIST} is not readable as a list: no vendor format is pinned"]
    faults = []
    for name, key in vendor_version_keys(entries):
        faults.append(f"{key} gives {name} a version: a vendor format is pinned, not versioned here")
    for name, key, _ in VENDOR:
        pins = entries.get(key, "").split()
        if not pins:
            faults.append(f"{name} names no pin: no {key} with <file>:<key> values")
            continue
        for pin in pins:
            fault = check_pin(tree, name, pin)
            if fault:
                faults.append(fault)
    return faults


def g1_goldens(tree, entries):
    """Each surface of GOLDENS has golden cases of the version the list names."""
    if entries is None:
        return [f"{LIST} is not readable as a list: no golden directory is named"]
    faults = []
    for surface, key, folder, form in GOLDENS:
        version = entries.get(key, "")
        if not re.fullmatch(r"[1-9][0-9]*", version):
            faults.append(f"{surface}: {key} names no version, so no golden directory can be named")
            continue
        rel = f"{GOLDEN_ROOT}/{folder}/v{version}"
        path = os.path.join(tree, rel)
        if not os.path.lexists(path):
            faults.append(f"{surface}: {rel}/ is missing: no golden of version {version}")
            continue
        if os.path.islink(path) or not os.path.isdir(path):
            faults.append(f"{surface}: {rel} is not a directory")
            continue
        entries_here = sorted(os.listdir(path))
        stray = [name for name in entries_here if not is_case(os.path.join(path, name), form)]
        if stray:
            faults.append(f"{surface}: {rel}/ holds {', '.join(stray)}, not {CASE_FORM[form]}")
        if len(entries_here) == len(stray):
            faults.append(f"{surface}: {rel}/ holds no golden case")
    return faults


def main(argv):
    if len(argv) != 2:
        print("usage: public-surface-check.py <tree>", file=sys.stderr)
        return 2
    tree = argv[1]
    if not os.path.isdir(tree):
        print(f"public-surface-check: {tree}: not a readable directory", file=sys.stderr)
        return 2
    try:
        entries, line_faults = load_list(tree)
        results = [
            ("L1 surfaces: each public surface listed with its version", l1_surfaces(entries, line_faults)),
            ("L2 vendor pins: the vendor formats pinned, not versioned here", l2_vendor_pins(tree, entries)),
            ("G1 goldens: each listed version has its golden cases", g1_goldens(tree, entries)),
        ]
    except OSError as err:
        print(f"public-surface-check: {err}", file=sys.stderr)
        return 2
    failed = 0
    for title, faults in results:
        if faults:
            failed += 1
            print(f"FAIL {title}")
            for fault in faults:
                print(f"  - {fault}")
        else:
            print(f"ok {title}")
    if failed:
        print(f"public-surface-check: {failed} of {len(results)} checks fail")
        return 1
    print(f"public-surface-check: OK ({len(results)} checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
