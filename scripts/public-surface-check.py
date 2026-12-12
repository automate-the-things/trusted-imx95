#!/usr/bin/env python3
"""public-surface-check: the public surface list of this repository holds.

Reads <tree>/public-surface/surfaces.lock (key=value lines, parsed, never
sourced) and checks it:

  L1 surfaces     the four surfaces (device side of hsm-device-protocol, the
                  evidence bundle, the provisioning record, the update
                  interface) are each listed with a version; `none` is
                  accepted for the update interface only; no key is unknown
                  or repeated; the bundle's format and version equal FORMAT
                  and VERSION of scripts/device-lifecycle-capture-check.py,
                  read as text and never imported
  L2 vendor pins  both vendor formats (boot container, enclave messages) name
                  at least one <file>:<key>; each file exists and holds the
                  key with a value; neither format has a version key
  G1 goldens      test/fixtures/golden/evidence-bundle/v<evidence_bundle_version>/
                  and test/fixtures/golden/station-record/v<station_record_version>/
                  each exist and are not empty

Exit 0 when no check fails, 1 when one does, 2 when the tree is unreadable.

Callers: make public-surface-check, test/public_surface_check_test.sh,
test/integration/public_surface_stability_test.sh.
"""
import os
import re
import sys

USAGE = "usage: public-surface-check.py <tree>"
LIST_PATH = "public-surface/surfaces.lock"
READER_PATH = "scripts/device-lifecycle-capture-check.py"
GOLDEN_DIR = "test/fixtures/golden/evidence-bundle"
RECORD_GOLDEN_DIR = "test/fixtures/golden/station-record"
KEYS = (
    "hdp_device_side_release",
    "hdp_device_side_commit",
    "evidence_bundle_format",
    "evidence_bundle_version",
    "station_record_version",
    "update_interface_version",
    "vendor_pin_boot_container",
    "vendor_pin_enclave_messages",
)
VENDOR_KEYS = ("vendor_pin_boot_container", "vendor_pin_enclave_messages")
NONE_OK = ("update_interface_version",)
SURFACES = (
    ("hsm-device-protocol device side", ("hdp_device_side_release", "hdp_device_side_commit")),
    ("evidence bundle", ("evidence_bundle_format", "evidence_bundle_version")),
    ("provisioning record", ("station_record_version",)),
    ("update interface", ("update_interface_version",)),
)
LINE = re.compile(r"^([A-Za-z0-9_]+)=(.*)$")
COMMIT = re.compile(r"^[0-9a-f]{40}$")
NUMBER = re.compile(r"^[1-9][0-9]*$")


def read(tree, rel):
    with open(os.path.join(tree, rel), encoding="utf-8") as fh:
        return fh.read()


def load_list(tree):
    """Entries of the list as (line, key, value); a malformed line has key None."""
    entries = []
    for number, raw in enumerate(read(tree, LIST_PATH).splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        found = LINE.match(line)
        if found is None:
            entries.append((number, None, line))
        else:
            entries.append((number, found.group(1), found.group(2).strip()))
    return entries


def reader_constant(tree, name):
    """The value of `NAME = <literal>` in the bundle reader, read as text."""
    pattern = re.compile(r"^" + name + r"\s*=\s*(.+?)\s*(?:#.*)?$", re.M)
    found = pattern.search(read(tree, READER_PATH))
    if found is None:
        return None
    return found.group(1).strip().strip("\"'")


def l1_surfaces(tree, entries):
    faults = []
    values = {}
    for number, key, value in entries:
        if key is None:
            faults.append(f"line {number}: not a key=value line")
        elif key not in KEYS:
            faults.append(f"line {number}: unknown key {key}")
        elif key in values:
            faults.append(f"line {number}: key {key} listed twice")
        else:
            values[key] = value
    for name, keys in SURFACES:
        for key in keys:
            value = values.get(key)
            if value is None or value == "":
                faults.append(f"{name}: {key} has no version")
            elif value == "none" and key not in NONE_OK:
                faults.append(f"{name}: {key} may not be none")
    commit = values.get("hdp_device_side_commit")
    if commit and not COMMIT.match(commit):
        faults.append("hdp_device_side_commit is not a 40-digit commit")
    for key in ("evidence_bundle_version", "station_record_version"):
        value = values.get(key)
        if value and not NUMBER.match(value):
            faults.append(f"{key} is not a whole number")
    update = values.get("update_interface_version")
    if update and update != "none" and not NUMBER.match(update):
        faults.append("update_interface_version is neither none nor a whole number")
    for key, constant in (("evidence_bundle_format", "FORMAT"), ("evidence_bundle_version", "VERSION")):
        listed = values.get(key)
        if not listed:
            continue
        actual = reader_constant(tree, constant)
        if actual is None:
            faults.append(f"{READER_PATH} holds no {constant}")
        elif actual != listed:
            faults.append(f"{key} {listed} differs from {constant} {actual} of {READER_PATH}")
    return faults


def pin_value(tree, rel, key):
    """The value of key in a pinned file, or None; raises OSError when the file is unreadable."""
    text = read(tree, rel)
    if rel.endswith(".txt"):
        pattern = re.compile(r"^" + re.escape(key) + r"==([^\s\\]+)", re.M)
    else:
        pattern = re.compile(r"^" + re.escape(key) + r"=(\S+)\s*$", re.M)
    found = pattern.search(text)
    return found.group(1) if found else None


def l2_vendor_pins(tree, entries):
    faults = []
    values = {key: value for _, key, value in entries if key is not None}
    for key in values:
        if key.startswith("vendor_") and key not in VENDOR_KEYS:
            faults.append(f"{key}: a vendor format is pinned, never versioned here")
    for key in VENDOR_KEYS:
        pins = values.get(key, "").split()
        if not pins:
            faults.append(f"{key} names no <file>:<key>")
        for pin in pins:
            rel, sep, name = pin.rpartition(":")
            if not sep or not rel or not name:
                faults.append(f"{key}: {pin} is not <file>:<key>")
                continue
            if os.path.isabs(rel) or ".." in rel.split("/"):
                faults.append(f"{key}: {rel} is outside the tree")
                continue
            try:
                found = pin_value(tree, rel, name)
            except OSError:
                faults.append(f"{key}: {rel} is missing or unreadable")
                continue
            if found is None:
                faults.append(f"{key}: {rel} holds no {name} with a value")
    return faults


def g1_goldens(tree, entries):
    """The golden evidence bundles and station records of the listed versions exist and are not empty."""
    values = {key: value for _, key, value in entries if key is not None}
    errs = []
    for key, base in (
        ("evidence_bundle_version", GOLDEN_DIR),
        ("station_record_version", RECORD_GOLDEN_DIR),
    ):
        version = values.get(key, "")
        if not NUMBER.match(version):
            continue  # L1 already faults a missing or malformed version
        rel = f"{base}/v{version}"
        path = os.path.join(tree, rel)
        if not os.path.isdir(path):
            errs.append(f"{rel} is missing")
        elif not os.listdir(path):
            errs.append(f"{rel} is empty")
    return errs


def main(argv):
    if len(argv) != 2:
        print(USAGE, file=sys.stderr)
        return 2
    tree = argv[1]
    if not os.path.isdir(tree):
        print(f"public-surface-check: {tree}: not a readable directory", file=sys.stderr)
        return 2
    try:
        entries = load_list(tree)
    except OSError as err:
        if os.path.isfile(os.path.join(tree, LIST_PATH)):
            print(f"public-surface-check: {err}", file=sys.stderr)
            return 2
        print(f"FAIL L1 surfaces: no {LIST_PATH}")
        print("public-surface-check: 1 of 3 checks fail")
        return 1
    try:
        results = [
            ("L1 surfaces: each surface listed with its version, the bundle equal to its reader", l1_surfaces(tree, entries)),
            ("L2 vendor pins: both vendor formats pinned, none versioned", l2_vendor_pins(tree, entries)),
            ("G1 goldens: the golden evidence bundles and station records of the listed versions are committed", g1_goldens(tree, entries)),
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
    print(f"public-surface-check: OK ({len(results)} checks keep the public surface list)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
