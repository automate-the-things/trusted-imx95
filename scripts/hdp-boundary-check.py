#!/usr/bin/env python3
"""hdp-boundary-check.py <tree>

The hsm-device-protocol row of docs/SPEC.md as a fail-closed check of a
repository tree. The row is the device side of go-xkms's hsm-device-protocol:
go-xkms defines the wire protocol and implements xkmsd, and this repository
never does (SPEC Boundaries; owner rulings 1243 and 1244, #24). The check
decides whether a tree keeps that boundary and states the row's facts; it
talks to no board and to no xkmsd.

Checks, each one line of output:

- B1 row: the SPEC row `hsm-device-protocol` exists and states its facts: go-xkms
  defines the protocol, the two 1 GbE ports and the 10 GbE card on the
  Slim-SAS connector (UM12527 section 1.2 Table 1, section 2.18), the card is
  not in the kit and its documentation is missing, go-xkms #1521 owns the open
  questions, and the HSM is an xkmsd node (rulings 1243 and 1244).
- B2 missing: docs/references/README.md lists UM12527 and lists the 10 GbE
  expansion card documentation as missing, for the hsm-device-protocol row.
- B3 no-protocol: no file in the tree defines a wire protocol (protocol schema
  files: .proto, .thrift, .capnp, .fbs, .avsc, .asn1, OpenAPI or AsyncAPI
  documents) or implements xkmsd (Go sources, go.mod, a cmd/xkmsd directory).
- B4 owner: every document under docs/hsm-device-protocol/ names go-xkms
  #1521, the issue where go-xkms owns the protocol.
- B5 release: every image recipe of xkmsd or go-xkms fetches a tagged go-xkms
  release (a `tag=` in the go-xkms entry of SRC_URI, comments and other
  variables not counted, no `branch=`, no AUTOREV), as
  docs/hsm-device-protocol/xkmsd-node.md section 2 proposes. With no recipe
  the check holds and says the recipe is missing. The policy is proposed and
  pending owner approval: a B5 violation prints a NOTICE and does not fail
  the run; B1 to B4 and B6 fail closed.
- B6 version: public-surface/surfaces.lock, the list of public surfaces (row
  public-surface-stability), names the go-xkms release and commit the xkmsd
  recipes pin: `hdp_device_side_release` is the tag of every go-xkms fetch
  entry, `hdp_device_side_commit` every SRCREV, and each is the word `none`
  when no recipe names one. A list that is missing, a key it lacks, and a tag
  or SRCREV that cannot be resolved (a variable or AUTOREV) fail. From the
  version 1 release-candidate freeze (public-surface/freeze.lock in the tree),
  every go-xkms tag the recipes pin has the major of the go-xkms release each
  release section of the record holds; before it, the line says pre-freeze.

Exit status: 0 when every check holds, 1 when one does not, 2 when the tree
cannot be read.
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


def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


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
    requirements = row[2]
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
    except UnicodeDecodeError:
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
        if "go-xkms #1521" not in read(path):
            rel = os.path.relpath(path, tree).replace(os.sep, "/")
            faults.append(f"{rel} does not name go-xkms #1521")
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
LIST_RELEASE = "hdp_device_side_release"
LIST_COMMIT = "hdp_device_side_commit"
# The record of the version 1 release-candidate freeze
# (docs/public-surface-stability/): from it, the pinned go-xkms release keeps
# the major each release section records.
FREEZE_RECORD = "public-surface/freeze.lock"


def go_major(tag):
    """The major of a go-xkms release tag (v<major>.<minor>.<patch>), or None."""
    match = re.match(r"v([0-9]+)\.", tag)
    return match.group(1) if match else None


def freeze_releases(tree):
    """(release, go-xkms release) for each release section of the freeze
    record, or a fault text when the record cannot be used; ([], None) before
    the freeze (no record)."""
    path = os.path.join(tree, FREEZE_RECORD)
    if not os.path.lexists(path):
        return [], None
    if os.path.islink(path) or not os.path.isfile(path):
        return [], f"{FREEZE_RECORD} is not a regular file"
    try:
        text = read(path)
    except UnicodeDecodeError:
        return [], f"{FREEZE_RECORD} is not UTF-8 text"
    recorded, release = [], None
    for line in text.splitlines():
        words = line.split()
        if len(words) == 2 and words[0] == "release":
            release = words[1]
        elif len(words) == 3 and words[:2] == ["surface", LIST_RELEASE]:
            recorded.append((release, words[2]))
    if not recorded:
        return [], f"{FREEZE_RECORD} records no {LIST_RELEASE}"
    return recorded, None


def surface_list(tree):
    """The values of each key of the surface list (a key listed twice keeps
    both), or a fault text when the list cannot be used."""
    path = os.path.join(tree, SURFACE_LIST)
    if not os.path.lexists(path):
        return None, f"{SURFACE_LIST} is missing: the device side's go-xkms release is listed nowhere"
    if os.path.islink(path) or not os.path.isfile(path):
        return None, f"{SURFACE_LIST} is not a regular file"
    try:
        text = read(path)
    except UnicodeDecodeError:
        return None, f"{SURFACE_LIST} is not UTF-8 text"
    values = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        values.setdefault(key.strip(), []).append(value.strip())
    return values, None


def b6_pins(tree):
    """What the xkmsd recipes pin: (tags, commits, faults). A go-xkms fetch
    entry with no tag= pins the tag `none`; a tree whose recipes set no SRCREV
    pins the commit `none`."""
    tags, commits, faults = [], [], []
    for rel, name in walk(tree):
        if not RECIPE_NAME.match(name):
            continue
        statements = recipe_statements(read(os.path.join(tree, rel)))
        entries = [e for value in assignments(statements, "SRC_URI") for e in value.split()]
        fetch = [e for e in entries if "go-xkms" in e]
        if not fetch and any(e.startswith("${") for e in entries):
            faults.append(f"{rel}: a variable in SRC_URI cannot be resolved, so its go-xkms release cannot be compared with the list")
        for entry in fetch:
            params = dict(p.partition("=")[::2] for p in entry.split(";")[1:])
            tag = params.get("tag") or "none"
            if "${" in entry:
                faults.append(f"{rel}: the go-xkms fetch entry holds a variable, so its release cannot be compared with the list: {entry}")
            else:
                tags.append((rel, tag))
        for value in assignments(statements, "SRCREV"):
            if "${" in value:
                faults.append(f"{rel}: SRCREV {value} cannot be resolved, so it cannot be compared with the list")
            else:
                commits.append((rel, value))
    return tags or [(None, "none")], commits or [(None, "none")], faults


def b6_version(tree):
    values, fault = surface_list(tree)
    if fault:
        return [fault]
    tags, commits, faults = b6_pins(tree)
    for key, pins, what in ((LIST_RELEASE, tags, "tag"), (LIST_COMMIT, commits, "SRCREV")):
        listed = values.get(key)
        if not listed:
            faults.append(f"{SURFACE_LIST} lists no {key}")
            continue
        for value in listed:
            for rel, pin in pins:
                if value != pin:
                    where = f"{rel} pins the go-xkms {what} {pin}" if rel else f"no xkmsd recipe names a go-xkms {what} ({pin})"
                    faults.append(f"{SURFACE_LIST} lists {key}={value}, but {where}")
    recorded, fault = freeze_releases(tree)
    if fault:
        faults.append(fault)
    for release, value in recorded:
        for rel, pin in tags:
            if go_major(value) is None or go_major(pin) != go_major(value):
                where = rel or "no xkmsd recipe"
                faults.append(f"{where} pins the go-xkms tag {pin}, not of the major of {value}, recorded at the freeze "
                              f"of {release} in {FREEZE_RECORD}: no incompatible change within a major version")
    return faults


def print_b5(b5, title):
    if b5:
        print(f"NOTICE B5 (proposed, pending owner approval): {title}")
        for fault in b5:
            print(f"  - {fault}")
    else:
        print(f"ok {title}")


def main(argv):
    if len(argv) != 2:
        print("usage: hdp-boundary-check.py <tree>", file=sys.stderr)
        return 2
    tree = argv[1]
    failed = 0
    try:
        results = [
            ("B1 row: the SPEC row states its facts", b1_row(tree)),
            ("B2 missing: UM12527 listed, the 10 GbE card documentation listed as missing", b2_missing(tree)),
            ("B3 no-protocol: no wire protocol or xkmsd in the tree", b3_no_protocol(tree)),
            ("B4 owner: every device-side document names go-xkms #1521", b4_owner(tree)),
            ("B6 version: the surface list names the go-xkms release and commit the recipes pin, "
             "of the major the freeze recorded"
             + ("" if os.path.lexists(os.path.join(tree, FREEZE_RECORD)) else f" (pre-freeze: no {FREEZE_RECORD})"),
             b6_version(tree)),
        ]
        b5, recipes = b5_release(tree)
    except OSError as err:
        print(f"hdp-boundary-check: {err}", file=sys.stderr)
        return 2
    note = "" if recipes else " (no xkmsd recipe yet: missing, go-xkms has no tagged release to pin)"
    # B5 is the tagged-release-only policy, proposed in xkmsd-node.md and not yet
    # approved by the owner: a violation is a notice, every other check fails closed.
    b5_title = "B5 release: xkmsd recipes fetch a tagged go-xkms release" + note
    # B5 prints in its place, between B4 and B6.
    for title, faults in results:
        if title.startswith("B6"):
            print_b5(b5, b5_title)
        if faults:
            failed += 1
            print(f"FAIL {title}")
            for fault in faults:
                print(f"  - {fault}")
        else:
            print(f"ok {title}")
    if failed:
        print(f"hdp-boundary-check: {failed} of {len(results)} enforced checks break the hsm-device-protocol row")
        return 1
    if b5:
        print(f"hdp-boundary-check: OK ({len(results)} enforced checks keep the hsm-device-protocol row; B5 is a notice, proposed and pending owner approval)")
        return 0
    print(f"hdp-boundary-check: OK ({len(results) + 1} checks keep the hsm-device-protocol row)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
