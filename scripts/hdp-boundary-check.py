#!/usr/bin/env python3
"""hdp-boundary-check.py <tree>

The hsm-device-protocol row of docs/SPEC.md as a fail-closed check of a
repository tree. The row is the device side of go-xkms's hsm-device-protocol:
go-xkms defines the wire protocol and implements xkmsd, and this repository
never does (SPEC Boundaries, the owner's decision; #24). The check
decides whether a tree keeps that boundary and states the row's facts; it
talks to no board and to no xkmsd.

Checks, each one line of output:

- B1 row: the SPEC row `hsm-device-protocol` exists and states its facts: go-xkms
  defines the protocol, the two 1 GbE ports and the 10 GbE card on the
  Slim-SAS connector (UM12527 section 1.2 Table 1, section 2.18), the card is
  not in the kit and its documentation is missing, go-xkms #1521 owns the open
  questions, and the HSM is an xkmsd node.
- B2 missing: docs/references/README.md lists UM12527 and lists the 10 GbE
  expansion card documentation as missing, for the hsm-device-protocol row.
- B3 no-protocol: no file in the tree defines a wire protocol (protocol schema
  files: .proto, .thrift, .capnp, .fbs, .avsc, .asn1, OpenAPI or AsyncAPI
  documents) or implements xkmsd (Go sources, go.mod, a cmd/xkmsd directory).
- B4 owner: every document under docs/hsm-device-protocol/ names go-xkms
  #1521, the issue where go-xkms owns the protocol. B1 and B4 take go-xkms#1573,
  the open issue for the same work, in its place.
- B5 release: every image recipe of xkmsd or go-xkms fetches a tagged go-xkms
  release (a `tag=` in the go-xkms entry of SRC_URI, comments and other
  variables not counted, no `branch=`, no AUTOREV), as
  docs/hsm-device-protocol/xkmsd-node.md section 2 requires. An entry that
  cannot be resolved is a fault. With no recipe the check holds and says the
  recipe is missing.
- B6 version: public-surface/surfaces.lock exists, names no key twice, and its
  hdp_device_side_release and hdp_device_side_commit are the go-xkms tag and
  the SRCREV that every image recipe of xkmsd or go-xkms pins. Both are `none`
  when there is no recipe, or when a recipe names no tag or no SRCREV. When
  public-surface/freeze.lock is in the tree, it is a regular file reached
  through no link, its first section holds one line `pin go-xkms <MAJOR>`, and
  the tag of every recipe is a release of that MAJOR; no recipe or no tag is a
  fault.

Exit status: 0 when all six checks hold, 1 when one of them does not, 2 when
the tree cannot be read or a document, recipe, list or freeze record the
check reads is not UTF-8 text (a YAML or JSON file that is not UTF-8 text is a B3 fault).
"""

import json
import os
import re
import sys

# Skipped by path from the tree root, never by directory name (a tracked
# scripts/out/wire.proto must still be seen): .git, the pinned tools `make tools`
# installs (.tools/), the artefacts of `make sm-build` (/out/) and the upstream
# go-xkms checkout, module cache and build directories that
# scripts/xkms/xkmsd-build.sh keeps (gobase_rel there). All are gitignored at the
# root. A .go file or go.mod anywhere else, build/ included, still fails B3.
SKIP_PATHS = {".git", ".tools", "out", "build/go-xkms"}
PROTOCOL_SUFFIXES = (".proto", ".thrift", ".capnp", ".fbs", ".avsc", ".asn1")
PROTOCOL_NAME = re.compile(r"^(openapi|asyncapi|swagger)[^/]*\.(ya?ml|json)$", re.IGNORECASE)
DOCUMENT_SUFFIXES = (".yaml", ".yml", ".json")
API_KEYS = ("openapi", "asyncapi", "swagger")
API_KEY_LINE = re.compile(r"^[\"']?(openapi|asyncapi|swagger)[\"']?[ \t]*:", re.MULTILINE)
HEADING = re.compile(r"^(#{1,6})\s+(.*?)\s*#*\s*$")
RECIPE_NAME = re.compile(r"^(xkmsd|go-xkms)[^/]*\.bb(append)?$")

ROW_FACTS = (
    ("go-xkms defines the protocol", "which go-xkms defines"),
    ("the two 1 GbE ports", "two 1 GbE ports"),
    ("the 10 GbE card on the Slim-SAS connector", "10 GbE expansion card on the Slim-SAS connector"),
    ("the UM12527 citation", "UM12527 §1.2 Table 1, §2.18"),
    ("the card is not in the kit", "not in the board kit"),
    ("the card's documentation is missing", "documentation is missing"),
    ("go-xkms #1521 owns the open questions", "go-xkms #1521"),
    ("the HSM is an xkmsd node", "rulings 1243 and 1244"),
    ("the protocol is never defined here", "never defines"),
)

# Facts whose reference must sit in the same sentence or bullet as the statement
# itself: (what, reference, statement pattern).
ROW_SENTENCES = (
    ("the HSM is an xkmsd node", "rulings 1243 and 1244", re.compile(r"\bHSM is an xkmsd node\b", re.IGNORECASE)),
    ("go-xkms #1521 owns the open questions", "go-xkms #1521", re.compile(r"\bopen questions\b", re.IGNORECASE)),
)
# A sentence ends at ., ! or ? followed by whitespace, whatever the next character is
# (a sentence may start with go-xkms or a digit). Dots with no whitespace after them
# (v0.64.2, 1.2) and the abbreviations e.g. and i.e. do not end one.
SENTENCE_END = re.compile(r"(?<!e\.g\.)(?<!i\.e\.)(?<=[.!?])\s+|\n|<br\s*/?>")


# The open go-xkms issue for the same work counts as go-xkms #1521.
SUCCESSOR = re.compile(r"go-xkms ?#1573\b")


def owner_issue(text):
    return SUCCESSOR.sub("go-xkms #1521", text)


class NotText(OSError):
    """A file that is not UTF-8 text: the tree cannot be read (exit 2)."""


def read(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except UnicodeDecodeError as err:
        raise NotText(f"{path}: not UTF-8 text") from err


def spec_row(text, name):
    """The cells of the Features table row named name, or None."""
    for line in text.splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if cells and cells[0] == name:
            return cells
    return None


def b1_row(tree):
    row = spec_row(read(os.path.join(tree, "docs", "SPEC.md")), "hsm-device-protocol")
    if row is None or len(row) < 3:
        return ["docs/SPEC.md has no hsm-device-protocol row"]
    requirements = owner_issue(row[2])
    faults = [f"the row does not state {what} ({needle!r})" for what, needle in ROW_FACTS if needle not in requirements]
    sentences = SENTENCE_END.split(requirements)
    for what, needle, statement in ROW_SENTENCES:
        if needle in requirements and not any(needle in s and statement.search(s) for s in sentences):
            faults.append(f"the row cites {needle!r} but not in the sentence that states {what}")
    return faults


def missing_section(text):
    """The lines of the "Missing documents" section, from its heading to the next
    heading of the same or a higher level, or None when there is no such heading."""
    section = None
    level = 0
    for line in text.splitlines():
        heading = HEADING.match(line)
        if section is None:
            if heading and heading.group(2).strip().lower() == "missing documents":
                section, level = [], len(heading.group(1))
        elif heading and len(heading.group(1)) <= level:
            break
        else:
            section.append(line)
    return section


def b2_missing(tree):
    text = read(os.path.join(tree, "docs", "references", "README.md"))
    faults = []
    if "UM12527" not in text:
        faults.append("docs/references/README.md does not list UM12527")
    section = missing_section(text)
    if section is None:
        faults.append("docs/references/README.md has no Missing documents section")
        return faults
    listed = [ln for ln in section if ln.startswith("| 10 GbE expansion card documentation |")]
    if not listed:
        faults.append("the Missing documents section of docs/references/README.md does not list the 10 GbE expansion card documentation as missing")
    elif "hsm-device-protocol" not in listed[0]:
        faults.append("the 10 GbE card documentation entry does not name the hsm-device-protocol row")
    return faults


def unreadable(err):
    # os.walk drops a directory it cannot read unless given onerror: raise, so a
    # check never reports success over a subtree it did not inspect (exit 2).
    raise err


def skipped(tree, top, d):
    rel = os.path.relpath(os.path.join(top, d), tree)
    return rel.replace(os.sep, "/") in SKIP_PATHS


def refuse_dir_symlinks(tree, top, dirs):
    # os.walk does not follow a directory symlink, so the subtree behind it would
    # go uninspected while the check reports success: refuse it (exit 2).
    for d in dirs:
        path = os.path.join(top, d)
        if os.path.islink(path):
            rel = os.path.relpath(path, tree).replace(os.sep, "/")
            raise OSError(f"{rel} is a directory symlink: the check does not follow it, so it would not inspect it")


def walk(tree):
    for top, dirs, files in os.walk(tree, onerror=unreadable):
        dirs[:] = sorted(d for d in dirs if not skipped(tree, top, d))
        refuse_dir_symlinks(tree, top, dirs)
        for name in sorted(files):
            yield os.path.relpath(os.path.join(top, name), tree), name
        for d in dirs:
            rel = os.path.relpath(os.path.join(top, d), tree)
            if rel.replace(os.sep, "/").endswith("cmd/xkmsd"):
                yield rel + "/", d


def declares_protocol(path, lower):
    """A fault text when the YAML or JSON file at path declares an OpenAPI,
    AsyncAPI or Swagger document by a top-level key, whatever its name; None
    otherwise. An unparsable JSON file is a fault, never skipped."""
    try:
        text = read(path)
    except NotText:
        return "is not UTF-8 text and cannot be inspected"
    if lower.endswith(".json"):
        try:
            doc = json.loads(text)
        except ValueError:
            return "is not parsable JSON and cannot be inspected"
        if isinstance(doc, dict) and any(k in doc for k in API_KEYS):
            return "declares an API document"
        return None
    if API_KEY_LINE.search(text):
        return "declares an API document"
    return None


def b3_no_protocol(tree):
    faults = []
    for rel, name in walk(tree):
        lower = name.lower()
        if lower.endswith(PROTOCOL_SUFFIXES) or PROTOCOL_NAME.match(name):
            faults.append(f"{rel} defines a wire protocol: go-xkms owns it (go-xkms #1521)")
        elif lower.endswith(".go") or name == "go.mod" or rel.endswith("/"):
            faults.append(f"{rel} implements xkmsd: go-xkms owns xkmsd")
        elif lower.endswith(DOCUMENT_SUFFIXES):
            what = declares_protocol(os.path.join(tree, rel), lower)
            if what:
                faults.append(f"{rel} {what} (an openapi, asyncapi or swagger top-level key): go-xkms owns the wire protocol (go-xkms #1521)")
    return faults


def b4_owner(tree):
    folder = os.path.join(tree, "docs", "hsm-device-protocol")
    if not os.path.isdir(folder):
        raise FileNotFoundError(f"{folder} is not a directory")
    docs = []
    if os.path.islink(folder):
        raise OSError("docs/hsm-device-protocol is a directory symlink: the check does not follow it, so it would not inspect it")
    for top, dirs, files in os.walk(folder, onerror=unreadable):
        dirs.sort()
        refuse_dir_symlinks(tree, top, dirs)
        docs.extend(os.path.join(top, n) for n in sorted(files) if n.endswith(".md"))
    if not docs:
        return ["docs/hsm-device-protocol/ holds no document"]
    faults = []
    for path in docs:
        if "go-xkms #1521" not in owner_issue(read(path)):
            rel = os.path.relpath(path, tree).replace(os.sep, "/")
            faults.append(f"{rel} does not name go-xkms #1521 (or go-xkms#1573)")
    return faults


def strip_comment(line):
    """The line without a trailing # comment (a # inside quotes is text)."""
    quote = None
    for i, ch in enumerate(line):
        if quote:
            if ch == quote:
                quote = None
        elif ch in "\"'":
            quote = ch
        elif ch == "#":
            return line[:i]
    return line


def recipe_statements(text):
    """The recipe's logical lines: comments stripped, continuations joined."""
    lines = [ln for ln in text.splitlines() if not ln.lstrip().startswith("#")]
    joined = re.sub(r"\\[ \t]*\n", " ", "\n".join(lines) + "\n")
    return [strip_comment(ln).strip() for ln in joined.splitlines() if strip_comment(ln).strip()]


ASSIGN = r"^(?:export\s+)?{var}((?::[A-Za-z0-9_.${{}}-]+)*)\s*(?:\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)\s*(?:\"(.*)\"|'(.*)')\s*$"


def assignments(statements, var):
    """The values assigned to var (a :remove assignment is not a fetch)."""
    pattern = re.compile(ASSIGN.format(var=var))
    values = []
    for stmt in statements:
        m = pattern.match(stmt)
        if m and ":remove" not in m.group(1):
            values.append(m.group(2) if m.group(2) is not None else m.group(3))
    return values


def b5_recipe(rel, text):
    """The faults of one xkmsd recipe: its go-xkms fetch entry must carry tag=."""
    statements = recipe_statements(text)
    entries = [e for value in assignments(statements, "SRC_URI") for e in value.split()]
    fetch = [e for e in entries if "go-xkms" in e]
    faults = []
    if not fetch:
        why = "a variable indirection" if any(e.startswith("${") for e in entries) else "no go-xkms fetch entry"
        faults.append(f"{rel} has no go-xkms fetch entry in SRC_URI that can be resolved ({why})")
    for entry in fetch:
        if "${" in entry:
            faults.append(f"{rel} go-xkms fetch entry uses a variable indirection, which cannot be resolved: {entry}")
            continue
        params = dict(p.partition("=")[::2] for p in entry.split(";")[1:])
        if not params.get("tag"):
            faults.append(f"{rel} does not fetch a tagged go-xkms release (no tag= in the go-xkms SRC_URI entry)")
        if params.get("branch"):
            faults.append(f"{rel} follows a branch, not a tagged go-xkms release")
    if any("AUTOREV" in v for v in assignments(statements, "SRCREV")):
        faults.append(f"{rel} follows a branch, not a tagged go-xkms release (SRCREV is AUTOREV)")
    return faults


def b5_release(tree):
    faults, recipes = [], []
    for rel, name in walk(tree):
        if RECIPE_NAME.match(name):
            recipes.append(rel)
            faults.extend(b5_recipe(rel, read(os.path.join(tree, rel))))
    return faults, recipes


SURFACE_LIST = "public-surface/surfaces.lock"


def surface_list(tree):
    """The list's key=value lines as text (# comments and blank lines ignored)."""
    values, dupes = {}, []
    for ln in read(os.path.join(tree, SURFACE_LIST)).splitlines():
        ln = ln.strip()
        if not ln or ln.startswith("#") or "=" not in ln:
            continue
        key, _, value = ln.partition("=")
        key, value = key.strip(), value.strip()
        if key in values:
            dupes.append(key)
        values[key] = value
    return values, dupes


def recipe_pin(text):
    """(tag, SRCREV) of one recipe's go-xkms pin; the word none when it names no tag."""
    statements = recipe_statements(text)
    entries = [e for value in assignments(statements, "SRC_URI") for e in value.split()]
    tags = []
    for entry in entries:
        if "go-xkms" not in entry or "${" in entry:
            continue
        params = dict(p.partition("=")[::2] for p in entry.split(";")[1:])
        if params.get("tag"):
            tags.append(params["tag"])
    revs = assignments(statements, "SRCREV")
    if not tags or not revs:
        return "none", "none"
    return tags[0], revs[-1]


FREEZE_RECORD = "public-surface/freeze.lock"
PIN_LINE = re.compile(r"pin go-xkms ([1-9][0-9]*)")
RELEASE_TAG = re.compile(r"v(0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?")


def recorded_major(tree):
    """(MAJOR, faults) of the go-xkms line in the first section of the freeze record; (None, []) without a record."""
    path = os.path.join(tree, FREEZE_RECORD)
    try:
        os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        return None, []
    if not os.path.isfile(path) or os.path.realpath(path) != os.path.join(os.path.realpath(tree), FREEZE_RECORD):
        return None, [f"{FREEZE_RECORD} is not a regular file of the tree"]
    sections, majors, faults = 0, [], []
    for number, line in enumerate(read(path).split("\n"), 1):
        if line.startswith("#") or not line.strip():
            continue
        if line.partition(" ")[0] == "release":
            sections += 1
        if sections > 1:
            break
        if line.split()[0] != "pin":
            continue
        found = PIN_LINE.fullmatch(line)
        if found is None:
            faults.append(f"{FREEZE_RECORD} line {number}: malformed pin line")
        elif not sections:
            faults.append(f"{FREEZE_RECORD} line {number}: pin line before the first release line")
        else:
            majors.append(found.group(1))
    if len(majors) > 1:
        faults.append(f"{FREEZE_RECORD}: the first section has more than one pin line of go-xkms")
    elif not majors and not faults:
        faults.append(f"{FREEZE_RECORD}: the first section has no pin line of go-xkms")
    return (None, faults) if faults else (majors[0], [])


def release_line(tree, pins):
    """With a freeze record, the faults of the pins that are not on its go-xkms MAJOR."""
    major, faults = recorded_major(tree)
    if major is None:
        return faults
    for rel, tag, _ in pins:
        found = RELEASE_TAG.fullmatch(tag)
        if found is None:
            faults.append(f"{rel} pins tag {tag}, which has no MAJOR; {FREEZE_RECORD} holds go-xkms {major}")
        elif found.group(1) != major:
            faults.append(f"{rel} pins tag {tag}, which leaves go-xkms {major}, the MAJOR {FREEZE_RECORD} holds")
    return faults


def b6_version(tree):
    """The list must hold the go-xkms release and commit the xkmsd recipes pin, on the MAJOR of a freeze record."""
    if not os.path.isfile(os.path.join(tree, SURFACE_LIST)):
        return [f"{SURFACE_LIST} is missing: the public surfaces have no list to hold the go-xkms pin"]
    values, dupes = surface_list(tree)
    faults = [f"{SURFACE_LIST} names {key} more than once" for key in dupes]
    pins = []
    for rel, name in walk(tree):
        if RECIPE_NAME.match(name):
            pins.append((rel, *recipe_pin(read(os.path.join(tree, rel)))))
    if not pins:
        pins = [("the tree (no xkmsd recipe)", "none", "none")]
    for rel, tag, rev in pins:
        for key, want, what in (("hdp_device_side_release", tag, "tag"), ("hdp_device_side_commit", rev, "SRCREV")):
            have = values.get(key)
            if have is None:
                faults.append(f"{SURFACE_LIST} has no {key}")
            elif have != want:
                faults.append(f"{SURFACE_LIST} {key} is {have}, {rel} pins {what} {want}: change the tag, SRCREV, PV and the list in one commit")
    return faults + release_line(tree, pins)


def main(argv):
    if len(argv) != 2:
        print("usage: hdp-boundary-check.py <tree>", file=sys.stderr)
        return 2
    tree = argv[1]
    failed = 0
    try:
        b5, recipes = b5_release(tree)
        note = "" if recipes else " (no xkmsd recipe yet: missing, go-xkms has no tagged release to pin)"
        results = [
            ("B1 row: the SPEC row states its facts", b1_row(tree)),
            ("B2 missing: UM12527 listed, the 10 GbE card documentation listed as missing", b2_missing(tree)),
            ("B3 no-protocol: no wire protocol or xkmsd in the tree", b3_no_protocol(tree)),
            ("B4 owner: every device-side document names go-xkms #1521", b4_owner(tree)),
            ("B5 release: xkmsd recipes fetch a tagged go-xkms release" + note, b5),
            ("B6 version: the surface list holds the go-xkms release and commit the recipe pins", b6_version(tree)),
        ]
    except OSError as err:
        print(f"hdp-boundary-check: {err}", file=sys.stderr)
        return 2
    for title, faults in results:
        if faults:
            failed += 1
            print(f"FAIL {title}")
            for fault in faults:
                print(f"  - {fault}")
        else:
            print(f"ok {title}")
    if failed:
        print(f"hdp-boundary-check: {failed} of {len(results)} checks break the hsm-device-protocol row")
        return 1
    print(f"hdp-boundary-check: OK ({len(results)} checks keep the hsm-device-protocol row)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
