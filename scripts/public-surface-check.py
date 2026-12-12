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

The rules that bind from the version 1 release-candidate freeze, which bind
once public-surface/freeze.lock is in the tree (before it, each check prints
pre-freeze beside its result):

  F1 no removal: every surface a release section of the record lists is still
     in the list, and the record is well formed.
  F2 majors: each surface's major is the one every section records (the
     leading number of the go-xkms release, of the update interface's version;
     the whole bundle format, bundle version and record version).
  F3 golden digests: every golden the record lists is a regular file with the
     recorded sha256, so a golden of an earlier release is never edited or
     removed.

Usage: public-surface-check.py [--freeze-record <release>] <tree>. Exit 0 when
no check fails, 1 when one fails, 2 when the tree, the list or the record cannot
be read. With --freeze-record, a tree whose checks all pass gets the record
section of the release printed on stdout (nothing is written); the freeze
commit adds it as public-surface/freeze.lock, a later release of the same
major appends its section, and a new major replaces the file.


Callers: make public-surface-check, test/public_surface_check_test.sh,
test/integration/public_surface_stability_test.sh.
"""
import hashlib
import os
import re
import sys

USAGE = "usage: public-surface-check.py [--freeze-record <release>] <tree>"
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
FREEZE = "public-surface/freeze.lock"
PRE_FREEZE = f" (pre-freeze: no {FREEZE})"
RELEASE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
SHA256 = re.compile(r"[0-9a-f]{64}")
SURFACE_KEYS = [key for _, keys in SURFACES for key in keys]
KEY = re.compile(r"[A-Za-z0-9_]+")
# Every file under it is a golden the freeze record digests (F3).
GOLDEN_ROOT = "test/fixtures/golden"
CHECKS = 6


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


def major(key, value):
    """The part of a surface's version that no change within a major version
    may alter, or None for a key without one (the go-xkms commit moves with
    every release of the same major)."""
    if key == "hdp_device_side_commit":
        return None
    if key == "hdp_device_side_release":
        match = re.match(r"v([0-9]+)\.", value)
        return match.group(1) if match else value
    if key == "update_interface_version":
        return value.split(".")[0]
    return value


def golden_path_fault(rel):
    parts = rel.split("/")
    if not rel.startswith(GOLDEN_ROOT + "/") or ".." in parts or "" in parts:
        return f"names {rel}, which is not a path under {GOLDEN_ROOT}/"
    return None


def load_freeze(tree):
    """The release sections of the freeze record and the faults of its lines;
    sections is None before the freeze (no record in the tree).

    Each section is (release, line, surfaces {key: value}, goldens {path:
    sha256}). An unreadable record raises OSError (exit 2)."""
    path = os.path.join(tree, FREEZE)
    if not os.path.lexists(path):
        return None, []
    if os.path.islink(path) or not os.path.isfile(path):
        return [], [f"{FREEZE} is not a regular file"]
    with open(path, "rb") as handle:
        data = handle.read()
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return [], [f"{FREEZE} is not UTF-8 text"]
    sections, faults, seen = [], [], set()
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        words = line.split()
        where = f"{FREEZE}:{number}"
        if words[0] == "release" and len(words) == 2 and RELEASE_NAME.fullmatch(words[1]):
            if words[1] in seen:
                faults.append(f"{where} records release {words[1]} a second time")
            seen.add(words[1])
            sections.append((words[1], number, {}, {}))
            continue
        if words[0] not in ("surface", "golden") or len(words) != 3:
            faults.append(f"{where} is not a release, surface or golden line")
            continue
        if not sections:
            faults.append(f"{where} comes before any release line")
            continue
        _, _, surfaces, goldens = sections[-1]
        if words[0] == "surface":
            key, value = words[1], words[2]
            if not KEY.fullmatch(key):
                faults.append(f"{where} names no surface key")
            elif key in surfaces:
                faults.append(f"{where} records {key} a second time in its release")
            else:
                surfaces[key] = value
            continue
        digest, rel = words[1], words[2]
        fault = golden_path_fault(rel)
        if not SHA256.fullmatch(digest):
            faults.append(f"{where} holds no sha256 for {rel}")
        elif fault:
            faults.append(f"{where} {fault}")
        elif rel in goldens:
            faults.append(f"{where} records {rel} a second time in its release")
        else:
            goldens[rel] = digest
    if not sections and not faults:
        faults.append(f"{FREEZE} records no release")
    for release, number, surfaces, _ in sections:
        if not surfaces:
            faults.append(f"{FREEZE}:{number}: release {release} records no surface")
    return sections, faults


def f1_no_removal(sections, freeze_faults, entries):
    faults = list(freeze_faults)
    for release, _, surfaces, _ in sections or []:
        for key in surfaces:
            if key not in entries:
                faults.append(f"{key}, recorded at the freeze of {release}, is gone from {LIST_PATH}: "
                              "no surface is removed within a major version")
    return faults


def f2_majors(sections, entries):
    faults = []
    for release, _, surfaces, _ in sections or []:
        for key, recorded in surfaces.items():
            if key not in entries or major(key, recorded) is None:
                continue
            if major(key, entries[key]) != major(key, recorded):
                faults.append(f"{key}={entries[key]} is not of the major of {key}={recorded}, recorded at the "
                              f"freeze of {release}: an incompatible change needs a new major version, "
                              f"which replaces {FREEZE}")
    return faults


def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 16), b""):
            digest.update(block)
    return digest.hexdigest()


def f3_golden_digests(tree, sections):
    faults, recorded = [], {}
    for release, _, _, goldens in sections or []:
        for rel, digest in goldens.items():
            first = recorded.setdefault(rel, (digest, release))
            if first[0] != digest:
                faults.append(f"{FREEZE} records two digests for {rel} ({first[1]} and {release})")
    for rel, (digest, release) in sorted(recorded.items()):
        path = os.path.join(tree, rel)
        if not os.path.lexists(path):
            faults.append(f"{rel}, a golden of release {release}, is gone: a golden of an earlier release is never removed")
        elif os.path.islink(path) or not os.path.isfile(path):
            faults.append(f"{rel}, a golden of release {release}, is not a regular file")
        elif sha256_of(path) != digest:
            faults.append(f"{rel}, a golden of release {release}, is edited (its sha256 is not {digest}): "
                          "a golden of an earlier release is never edited")
    return faults


def golden_files(tree):
    """Every regular file under test/fixtures/golden/ (tree-relative, sorted) and the
    symlinks found there, which no record may hold."""
    files, links = [], []
    root = os.path.join(tree, GOLDEN_ROOT)
    if os.path.islink(root):
        return files, [GOLDEN_ROOT]
    for here, dirs, names in os.walk(root, onerror=raise_error):
        for name in sorted(dirs + names):
            path = os.path.join(here, name)
            rel = os.path.relpath(path, tree).replace(os.sep, "/")
            if os.path.islink(path):
                links.append(rel)
            elif name in names and os.path.isfile(path):
                files.append(rel)
    return sorted(files), sorted(links)


def raise_error(err):
    raise err


def freeze_record(tree, entries, release):
    """The record section of the release for the tree, or the reason there is none."""
    files, links = golden_files(tree)
    if links:
        return None, f"{', '.join(links)} under {GOLDEN_ROOT}/ is a symlink: a golden is a regular file"
    lines = [f"# A section of {FREEZE}: scripts/public-surface-check.py --freeze-record {release}",
             f"release {release}"]
    lines += [f"surface {key} {entries[key]}" for key in SURFACE_KEYS if key in entries]
    lines += [f"golden {sha256_of(os.path.join(tree, rel))} {rel}" for rel in files]
    return lines, None


def usage():
    print(USAGE, file=sys.stderr)
    return 2


def listed(entries):
    """The list's surfaces as {key: value}, the first line of a key."""
    values = {}
    for _, key, value in entries:
        if key is not None:
            values.setdefault(key, value)
    return values


def main(argv):
    args, release = argv[1:], None
    if args[:1] == ["--freeze-record"]:
        if len(args) != 3:
            return usage()
        release, args = args[1], args[2:]
        if not RELEASE_NAME.fullmatch(release):
            print(f"public-surface-check: {release!r} is not a release name ([A-Za-z0-9][A-Za-z0-9._+-]*)",
                  file=sys.stderr)
            return 2
    if len(args) != 1:
        return usage()
    tree = args[0]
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
        print(f"public-surface-check: 1 of {CHECKS} checks fail")
        return 1
    try:
        sections, freeze_faults = load_freeze(tree)
        results = [
            ("L1 surfaces: each surface listed with its version, the bundle equal to its reader", l1_surfaces(tree, entries)),
            ("L2 vendor pins: both vendor formats pinned, none versioned", l2_vendor_pins(tree, entries)),
            ("G1 goldens: the golden evidence bundles and station records of the listed versions are committed", g1_goldens(tree, entries)),
            ("F1 no removal: every surface of the freeze record is still listed",
             f1_no_removal(sections, freeze_faults, listed(entries))),
            ("F2 majors: each surface keeps the major the freeze record holds", f2_majors(sections, listed(entries))),
            ("F3 golden digests: every golden of the freeze record is unchanged", f3_golden_digests(tree, sections)),
        ]
        record, refusal = None, None
        if release is not None and not any(faults for _, faults in results):
            record, refusal = freeze_record(tree, listed(entries), release)
    except OSError as err:
        print(f"public-surface-check: {err}", file=sys.stderr)
        return 2
    out = sys.stdout if release is None else sys.stderr
    note = PRE_FREEZE if sections is None else ""
    failed = 0
    for title, faults in results:
        if faults:
            failed += 1
            print(f"FAIL {title}{note}", file=out)
            for fault in faults:
                print(f"  - {fault}", file=out)
        else:
            print(f"ok {title}{note}", file=out)
    if failed:
        what = "no freeze record: " if release is not None else ""
        print(f"public-surface-check: {what}{failed} of {len(results)} checks fail", file=out)
        return 1
    if release is not None:
        if refusal:
            print(f"public-surface-check: no freeze record: {refusal}", file=out)
            return 1
        print("\n".join(record))
        return 0
    print(f"public-surface-check: OK ({len(results)} checks keep the public surface list)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
