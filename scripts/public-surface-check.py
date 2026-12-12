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
  G1 goldens: test/golden/evidence-bundle/v<evidence_bundle_version>/ holds at
     least one case directory and nothing else, and
     test/golden/station-record/v<station_record_version>/ at least one
     <case>.json file and nothing else. Whether the current tools read and
     write each case is test/public_surface_golden_test.sh.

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
"""
import hashlib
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
FREEZE = "public-surface/freeze.lock"
PRE_FREEZE = f" (pre-freeze: no {FREEZE})"
RELEASE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")
SHA256 = re.compile(r"[0-9a-f]{64}")
SURFACE_KEYS = [key for _, keys in SURFACES for key, _, _ in keys]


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
            if entries is None:
                faults.append(f"{LIST} is not readable as a list: {key} of release {release} is listed nowhere")
            elif key not in entries:
                faults.append(f"{key}, recorded at the freeze of {release}, is gone from {LIST}: "
                              "no surface is removed within a major version")
    return faults


def f2_majors(sections, entries):
    faults = []
    for release, _, surfaces, _ in sections or []:
        for key, recorded in surfaces.items():
            if entries is None or key not in entries or major(key, recorded) is None:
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
    """Every regular file under test/golden/ (tree-relative, sorted) and the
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
    print("usage: public-surface-check.py [--freeze-record <release>] <tree>", file=sys.stderr)
    return 2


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
        entries, line_faults = load_list(tree)
        sections, freeze_faults = load_freeze(tree)
        results = [
            ("L1 surfaces: each public surface listed with its version", l1_surfaces(entries, line_faults)),
            ("L2 vendor pins: the vendor formats pinned, not versioned here", l2_vendor_pins(tree, entries)),
            ("G1 goldens: each listed version has its golden cases", g1_goldens(tree, entries)),
            ("F1 no removal: every surface of the freeze record is still listed",
             f1_no_removal(sections, freeze_faults, entries)),
            ("F2 majors: each surface keeps the major the freeze record holds", f2_majors(sections, entries)),
            ("F3 golden digests: every golden of the freeze record is unchanged", f3_golden_digests(tree, sections)),
        ]
        record, refusal = None, None
        if release is not None and not any(faults for _, faults in results):
            record, refusal = freeze_record(tree, entries, release)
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
    print(f"public-surface-check: OK ({len(results)} checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
