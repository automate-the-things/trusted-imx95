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

Three more checks run only when the tree holds a freeze record,
<tree>/public-surface/freeze.lock (parsed, never sourced). Without one, each
line above ends with `pre-freeze`:

  F1 no removal   the record is well formed, its first section holds the
                  go-xkms release line, and every surface of that section is
                  in the list
  F2 majors       every surface of the first section has the major the list
                  has now; the go-xkms release and commit are not compared here:
                  B6 of scripts/hdp-boundary-check.py holds the release line
  F3 golden digests
                  every golden of every section is a regular file of the tree
                  with the recorded digest; a golden the record does not name
                  is no fault

`--freeze-record <release> <tree>` prints one section of a freeze record for
the tree to standard output and writes no file: the release name, the listed
value of each surface, the go-xkms release line (the MAJOR of
hdp_device_side_release), and the SHA-256 of every file under
test/fixtures/golden/, sorted by path. When L1 or G1 fails, the go-xkms release
is not vMAJOR.MINOR.PATCH with an optional pre-release suffix or is below v1.0.0
and no candidate v1.0.0-rc.N, or a golden entry cannot be recorded, it prints
the faults to standard error and nothing to standard output.

Exit 0 when no check fails or the section is printed, 1 when a check fails or
the tree cannot be recorded, 2 on a usage error or when the tree, the list or
the freeze record cannot be read.

Callers: make public-surface-check, test/public_surface_check_test.sh,
test/integration/public_surface_stability_test.sh.
"""
import hashlib
import os
import re
import sys
import unicodedata
from typing import NamedTuple

USAGE = """usage: public-surface-check.py <tree>
       public-surface-check.py --freeze-record <release> <tree>"""
LIST_PATH = "public-surface/surfaces.lock"
FREEZE_PATH = "public-surface/freeze.lock"
READER_PATH = "scripts/device-lifecycle-capture-check.py"
GOLDEN_ROOT = "test/fixtures/golden"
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
# F2 does not compare the device side of hsm-device-protocol: B6 of
# scripts/hdp-boundary-check.py holds the pin to the MAJOR of the record's pin line.
MAJOR_SKIP = ("hdp_device_side_release", "hdp_device_side_commit")
LINE = re.compile(r"^([A-Za-z0-9_]+)=(.*)$")
COMMIT = re.compile(r"^[0-9a-f]{40}$")
NUMBER = re.compile(r"^[1-9][0-9]*$")
KEY = re.compile(r"[A-Za-z0-9_]+")
DIGEST = re.compile(r"[0-9a-f]{64}")
PIN_NAME = "go-xkms"
RELEASE = re.compile(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?")
CANDIDATE = re.compile(r"v1\.0\.0-rc\.(0|[1-9][0-9]*)")


class Section(NamedTuple):
    """One release of the freeze record."""

    release: str
    surfaces: dict  # key: value
    goldens: list  # (sha256, path)
    pins: dict  # name: MAJOR


class Freeze(NamedTuple):
    """A freeze record: its sections, and the faults of its lines."""

    sections: list
    faults: list


def read(tree, rel):
    """The text of a file of the tree; raises OSError when it is unreadable or not UTF-8."""
    with open(os.path.join(tree, rel), encoding="utf-8") as fh:
        try:
            return fh.read()
        except UnicodeDecodeError as err:
            raise OSError(f"{rel}: not UTF-8") from err


def has_control(text):
    return any(unicodedata.category(char) == "Cc" for char in text)


def release_ok(name):
    """A release name is not empty and holds no whitespace, control character or undecodable byte."""
    return bool(name) and not has_control(name) and not any(char.isspace() or "\ud800" <= char <= "\udfff" for char in name)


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


def golden_path_fault(rel):
    """Why a golden path of the record is refused, or None."""
    if os.path.isabs(rel):
        return "is absolute"
    parts = rel.split("/")
    if ".." in parts:
        return "holds .."
    if not rel.startswith(GOLDEN_ROOT + "/"):
        return f"is not under {GOLDEN_ROOT}/"
    if "" in parts or "." in parts or has_control(rel):
        return "is malformed"
    return None


def load_freeze(tree):
    """The freeze record of the tree, or None when it holds none; raises OSError when it cannot be read as a file of the tree."""
    try:
        os.lstat(os.path.join(tree, FREEZE_PATH))
    except (FileNotFoundError, NotADirectoryError):
        return None
    if not os.path.isfile(os.path.join(tree, FREEZE_PATH)) or not in_tree(tree, FREEZE_PATH):
        raise OSError(f"{FREEZE_PATH} is not a regular file of the tree")
    sections = []
    faults = []
    # Split on newlines only: a value or a path may hold another line separator.
    for number, line in enumerate(read(tree, FREEZE_PATH).split("\n"), 1):
        if not line.strip() or line.startswith("#"):
            continue
        where = f"{FREEZE_PATH} line {number}"
        kind, _, rest = line.partition(" ")
        if kind not in ("release", "surface", "pin", "golden"):
            faults.append(f"{where}: not a release, surface, pin or golden line")
            continue
        if kind == "release":
            if not release_ok(rest):
                faults.append(f"{where}: malformed release line")
            sections.append(Section(rest, {}, [], {}))
            continue
        if not sections:
            faults.append(f"{where}: {kind} line before the first release line")
            continue
        first, _, second = rest.partition(" ")
        if kind == "surface":
            if not KEY.fullmatch(first) or not second or second != second.strip():
                faults.append(f"{where}: malformed surface line")
            elif first in VENDOR_KEYS:
                faults.append(f"{where}: {first} is a vendor pin, not a surface")
            elif first in sections[-1].surfaces:
                faults.append(f"{where}: surface {first} recorded twice in one section")
            else:
                sections[-1].surfaces[first] = second
        elif kind == "pin":
            if not first or not NUMBER.fullmatch(second):
                faults.append(f"{where}: malformed pin line")
            elif first != PIN_NAME:
                faults.append(f"{where}: the pin is not of {PIN_NAME}")
            elif first in sections[-1].pins:
                faults.append(f"{where}: pin {first} recorded twice in one section")
            else:
                sections[-1].pins[first] = second
        elif not DIGEST.fullmatch(first):
            faults.append(f"{where}: the digest is not 64 lowercase hex digits")
        else:
            fault = golden_path_fault(second)
            if fault:
                faults.append(f"{where}: the golden path {fault}")
            else:
                sections[-1].goldens.append((first, second))
    if not sections:
        faults.append(f"{FREEZE_PATH} holds no release section")
    else:
        if not sections[0].surfaces:
            faults.append(f"{FREEZE_PATH}: the first section has no surface line")
        if PIN_NAME not in sections[0].pins:
            faults.append(f"{FREEZE_PATH}: the first section has no pin line of {PIN_NAME}")
        if not sections[0].goldens:
            faults.append(f"{FREEZE_PATH}: the first section has no golden line")
    return Freeze(sections, faults)


def f1_no_removal(entries, freeze):
    """The record is well formed, and every surface of its first section is in the list."""
    listed = {key for _, key, _ in entries}
    faults = list(freeze.faults)
    for section in freeze.sections[:1]:
        for key in section.surfaces:
            if key not in listed:
                faults.append(f"{key} is recorded for {section.release} and gone from the list")
    return faults


def f2_majors(entries, freeze):
    """Every surface of the first section has the major the list has now."""
    # The versions are whole numbers, so the number is the major; `none` equals
    # only `none`, and the bundle's format is compared as a whole.
    values = {key: value for _, key, value in entries if key is not None}
    faults = []
    for section in freeze.sections[:1]:
        for key, recorded in section.surfaces.items():
            if key in MAJOR_SKIP or key not in values:
                continue  # F1 already faults a key gone from the list
            if values[key] != recorded:
                faults.append(f"{key} is {values[key]}, recorded as {recorded} for {section.release}")
    return faults


def in_tree(tree, rel):
    """Whether rel is reached in the tree through no symbolic link."""
    return os.path.realpath(os.path.join(tree, rel)) == os.path.join(os.path.realpath(tree), rel)


def digest(tree, rel):
    with open(os.path.join(tree, rel), "rb") as fh:
        return hashlib.sha256(fh.read()).hexdigest()


def f3_golden_digests(tree, freeze):
    """Every golden of every section is a regular file of the tree with its digest."""
    faults = []
    for section in freeze.sections:
        for recorded, rel in section.goldens:
            if not os.path.lexists(os.path.join(tree, rel)):
                faults.append(f"{rel}, recorded for {section.release}, is missing")
            elif not os.path.isfile(os.path.join(tree, rel)) or not in_tree(tree, rel):
                faults.append(f"{rel}, recorded for {section.release}, is not a regular file of the tree")
            elif digest(tree, rel) != recorded:
                faults.append(f"{rel} differs from the digest recorded for {section.release}")
    return faults


def golden_files(tree):
    """The files under the golden directory, sorted by path, and the entries that cannot be recorded."""

    def stop(err):
        raise err

    if not in_tree(tree, GOLDEN_ROOT):
        return [], [f"{GOLDEN_ROOT} is reached through a symbolic link"]
    files = []
    faults = []
    empty = []
    for base, dirs, names in os.walk(os.path.join(tree, GOLDEN_ROOT), onerror=stop):
        for name in dirs + names:
            path = os.path.join(base, name)
            rel = os.path.relpath(path, tree)
            if has_control(name):
                faults.append(f"{ascii(rel)} has a control character in its name")
            elif any("\ud800" <= char <= "\udfff" for char in name):
                faults.append(f"{ascii(rel)} has a name that is not UTF-8")
            elif os.path.islink(path):
                faults.append(f"{rel} is a symbolic link")
            elif name in names:
                if os.path.isfile(path):
                    files.append(rel)
                else:
                    faults.append(f"{rel} is not a regular file")
            elif not os.listdir(path):
                empty.append(f"{rel} is an empty directory")
    if not files and not faults:
        faults.append(f"{GOLDEN_ROOT} holds no file")
    return sorted(files), sorted(faults + empty)


def pin_major(release):
    """The MAJOR of a go-xkms release, and the faults that keep it out of a record."""
    found = RELEASE.fullmatch(release)
    if found is None:
        return "", [f"hdp_device_side_release {release} is not vMAJOR.MINOR.PATCH with an optional pre-release suffix"]
    major, minor, patch, suffix = found.groups()
    before_one = major == "0" or ((major, minor, patch) == ("1", "0", "0") and suffix)
    if before_one and not CANDIDATE.fullmatch(release):
        return "", [f"hdp_device_side_release {release} is below v1.0.0 and is no candidate v1.0.0-rc.N"]
    return major, []


def freeze_record(tree, release):
    """One section of a freeze record for the tree as text, and the faults that refuse it."""
    try:
        entries = load_list(tree)
    except OSError:
        if os.path.isfile(os.path.join(tree, LIST_PATH)):
            raise
        return "", [f"no {LIST_PATH}"]
    faults = l1_surfaces(tree, entries) + g1_goldens(tree, entries)
    if faults:
        return "", faults
    values = {key: value for _, key, value in entries}
    major, faults = pin_major(values["hdp_device_side_release"])
    if faults:
        return "", faults
    files, faults = golden_files(tree)
    if faults:
        return "", faults
    lines = [f"release {release}"]
    lines += [f"surface {key} {values[key]}" for _, keys in SURFACES for key in keys]
    lines.append(f"pin {PIN_NAME} {major}")
    lines += [f"golden {digest(tree, rel)} {rel}" for rel in files]
    return "\n".join(lines) + "\n", []


def print_record(tree, release):
    text, faults = freeze_record(tree, release)
    if faults:
        print("public-surface-check: the tree cannot be recorded", file=sys.stderr)
        for fault in faults:
            print(f"  - {fault}", file=sys.stderr)
        return 1
    sys.stdout.buffer.write(text.encode("utf-8"))
    return 0


def run_checks(tree):
    freeze = load_freeze(tree)
    total, mark = (3, " - pre-freeze") if freeze is None else (6, "")
    try:
        entries = load_list(tree)
    except OSError:
        if os.path.isfile(os.path.join(tree, LIST_PATH)):
            raise
        print(f"FAIL L1 surfaces: no {LIST_PATH}{mark}")
        print(f"public-surface-check: 1 of {total} checks fail")
        return 1
    results = [
        ("L1 surfaces: each surface listed with its version, the bundle equal to its reader", l1_surfaces(tree, entries)),
        ("L2 vendor pins: both vendor formats pinned, none versioned", l2_vendor_pins(tree, entries)),
        ("G1 goldens: the golden evidence bundles and station records of the listed versions are committed", g1_goldens(tree, entries)),
    ]
    if freeze is not None:
        results += [
            ("F1 no removal: the freeze record is well formed, each of its surfaces listed", f1_no_removal(entries, freeze)),
            ("F2 majors: each recorded surface keeps its major", f2_majors(entries, freeze)),
            ("F3 golden digests: each recorded golden is in the tree, unchanged", f3_golden_digests(tree, freeze)),
        ]
    failed = 0
    for title, faults in results:
        print(f"{'FAIL' if faults else 'ok'} {title}{mark}")
        for fault in faults:
            print(f"  - {fault}")
        failed += bool(faults)
    if failed:
        print(f"public-surface-check: {failed} of {total} checks fail")
        return 1
    print(f"public-surface-check: OK ({total} checks keep the public surface list)")
    return 0


def main(argv):
    record = argv[1:2] == ["--freeze-record"]
    if len(argv) != (4 if record else 2):
        print(USAGE, file=sys.stderr)
        return 2
    if record and not release_ok(argv[2]):
        print("public-surface-check: the release name is empty, or holds whitespace or a control character", file=sys.stderr)
        print(USAGE, file=sys.stderr)
        return 2
    tree = argv[-1]
    if not os.path.isdir(tree):
        print(f"public-surface-check: {tree}: not a readable directory", file=sys.stderr)
        return 2
    try:
        return print_record(tree, argv[2]) if record else run_checks(tree)
    except OSError as err:
        print(f"public-surface-check: {err}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
