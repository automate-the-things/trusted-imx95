#!/usr/bin/env python3
"""hsm-self-defence-check.py <root>: the hsm-self-defence row holds as written.

The row is blocked (owner rulings 1243 and 1244, #26). This check proves the
tree keeps it that way: docs/SPEC.md states the row as written and leaves it
planned, ROADMAP.md marks it blocked on the owner with the A55 side proposed,
docs/references/README.md lists it under the missing documents, and nothing in
the tree builds it beyond the A55 service files #183 put in hsm-self-defence/.
Prints one "ok"/"FAIL" line per check; exits 0 when all hold, 1 when one
fails, 2 on a usage error.
"""
import glob
import os
import re
import sys

TARGET = re.compile(r"^([A-Za-z0-9_.%/-]+)\s*:(?!=)")

ROW = "hsm-self-defence"
OPENING = "Later (owner rulings 1243 and 1244, #26): it stays blocked."
# What the row says, phrase by phrase (docs/SPEC.md, Features).
PHRASES = [
    "The HSM device side of the tamper response",
    "trusted-firmware's `hsm-self-defence` row enforces on the Cortex-M7",
    "go-xkms's `hsm-self-defence` row names",
    "NXP's System Manager, whose configuration is this repository's (`system-manager-config`)",
    "the EdgeLock secure enclave: power domains, PHYs, key zeroisation and shutdown",
    "Whether the Cortex-A55 tamper detector, the NPU model and the IMA log are built in this repository is not decided, and is an open question for the owner",
    "gives the EdgeLock tamper pins; the one that does is missing",
]
# The only make targets and scripts a blocked row may carry: this check.
ALLOWED_TARGETS = {"hsm-self-defence-check", "integration-test-hsm-self-defence"}
ALLOWED_SCRIPTS = {"hsm-self-defence-check.py"}
# ROADMAP.md's words for the A55 side (main, #183): proposed, not decided.
ROADMAP_A55 = "A55 side proposed, pending owner approval"
# The A55 HSM service tree #183 put on main: exactly these files, no others.
TREE_FILES = [
    "a55/detector.c",
    "a55/detector.h",
    "a55/detector_test.c",
    "a55/quarantine.c",
    "a55/quarantine.h",
    "a55/quarantine_test.c",
    "a55/tamper_event.c",
    "a55/tamper_event.h",
    "a55/tamper_event_test.c",
]


class Report:
    def __init__(self):
        self.n = 0
        self.failed = 0

    def check(self, ok, what, why=""):
        self.n += 1
        if ok:
            print(f"ok {self.n} {what}")
        else:
            self.failed += 1
            print(f"FAIL {self.n} {what}: {why}")


def read(root, rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8") as f:
            return f.read().splitlines()
    except OSError as e:
        return e


def table_rows(lines, name):
    out = []
    for line in lines:
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.lstrip().startswith("|") and cells and cells[0] == name:
            out.append(cells)
    return out


INCLUDE = re.compile(r"^\s*(-|s?)include\s+(.*)$")
# Make's rule: an odd run of backslashes before a newline, the newline and the
# next line's leading whitespace become one space.
CONTINUATION = re.compile(r"(?<!\\)((?:\\\\)*)\\\r?\n[ \t]*")
ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_.-]*)\s*(?:::=|:=|\?=|=)\s*(.*)$")
VARREF = re.compile(r"\$(?:\(([A-Za-z_][A-Za-z0-9_.-]*)\)|\{([A-Za-z_][A-Za-z0-9_.-]*)\})")
BUILD_SUFFIXES = (".bb", ".bbappend", ".inc", ".mk", ".sh")


def make_includes(root, rel, seen, variables, unresolved):
    """rel and every makefile it pulls in with include/-include, recursively.
    Plain VAR := value / VAR = value lines with a literal value, made earlier,
    are expanded in an operand; one that still holds a Make expression is
    appended to unresolved as (file, operand)."""
    if rel in seen:
        return
    path = os.path.join(root, rel)
    if not os.path.isfile(path):
        return
    seen.add(rel)
    with open(path, encoding="utf-8", errors="replace") as f:
        text = CONTINUATION.sub(lambda c: c.group(1) + " ", f.read())
    for line in text.splitlines():
        line = line.split("#", 1)[0]
        a = ASSIGN.match(line)
        if a:
            if "$" in a.group(2):
                variables.pop(a.group(1), None)
            else:
                variables[a.group(1)] = a.group(2).strip()
            continue
        m = INCLUDE.match(line)
        if not m:
            continue
        optional = m.group(1) != ""
        operand = VARREF.sub(lambda v: variables.get(v.group(1) or v.group(2), v.group(0)),
                             m.group(2).strip())
        if "$" in operand:
            unresolved.append((rel, operand))
            continue
        for word in operand.split():
            hits = sorted(glob.glob(os.path.join(root, word)))
            if not hits and not optional:
                unresolved.append((rel, word + " (matches no file)"))
            for hit in hits:
                make_includes(root, os.path.relpath(hit, root), seen, variables, unresolved)


def compiling_files(root):
    """The build files that name the A55 sources: the Makefile and what it
    includes, every script under scripts/ but this checker, and the BitBake
    recipes, appends, includes and scripts under platform-image/."""
    files = set()
    unresolved = []
    make_includes(root, "Makefile", files, {"CURDIR": root}, unresolved)

    def fail(e):
        raise e

    for sub, keep in (("scripts", lambda f: f != "hsm-self-defence-check.py"),
                      ("platform-image", lambda f: f.endswith(BUILD_SUFFIXES))):
        top = os.path.join(root, sub)
        if not os.path.isdir(top):
            continue
        for d, _, fs in os.walk(top, onerror=fail):
            for f in fs:
                p = os.path.join(d, f)
                if keep(f) and os.path.isfile(p):
                    files.add(os.path.relpath(p, root))
    names = [ROW + "/"] + [os.path.basename(t) for t in TREE_FILES]
    hits = []
    for rel in sorted(files):
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as f:
            text = f.read()
        if any(n in text for n in names):
            hits.append(rel)
    return hits, unresolved


def main(argv):
    if len(argv) != 2 or not os.path.isdir(argv[1]):
        print("usage: hsm-self-defence-check.py <root>", file=sys.stderr)
        return 2
    root = argv[1]
    r = Report()

    spec = read(root, "docs/SPEC.md")
    if isinstance(spec, OSError):
        r.check(False, "docs/SPEC.md", f"unreadable ({spec.strerror})")
        rows = []
    else:
        rows = table_rows(spec, ROW)
        r.check(len(rows) == 1, "SPEC.md: one hsm-self-defence row", f"found {len(rows)}")
    if len(rows) == 1:
        cells = rows[0]
        if len(cells) != 4:
            r.check(False, "SPEC.md: the row has four cells", f"found {len(cells)}")
        else:
            _, status, req, folder = cells
            r.check(status == "planned", "SPEC.md: the row stays planned", f"status is '{status}'")
            r.check(req.startswith(OPENING), "SPEC.md: the row stays blocked (rulings 1243 and 1244)",
                    f"requirements do not open with '{OPENING}'")
            for p in PHRASES:
                r.check(p in req, f"SPEC.md: the row says '{p}'", "phrase missing")
            r.check(folder == "none", "SPEC.md: the row has no feature folder", f"folder is '{folder}'")

    roadmap = read(root, "ROADMAP.md")
    if isinstance(roadmap, OSError):
        r.check(False, "ROADMAP.md", f"unreadable ({roadmap.strerror})")
    else:
        lines = [l for l in roadmap if l.startswith(f"- **{ROW}**")]
        line = lines[0] if len(lines) == 1 else ""
        r.check(len(lines) == 1, "ROADMAP.md: one hsm-self-defence line", f"found {len(lines)}")
        r.check("blocked: owner approval" in line, "ROADMAP.md: blocked on owner approval", "not marked blocked")
        r.check(ROADMAP_A55 in line, "ROADMAP.md: the A55 side is proposed, pending owner approval",
                f"does not say '{ROADMAP_A55}'")

    refs = read(root, "docs/references/README.md")
    if isinstance(refs, OSError):
        r.check(False, "docs/references/README.md", f"unreadable ({refs.strerror})")
    else:
        for doc in ("IMX95RM, i.MX 95 Applications Processor Reference Manual",
                    "i.MX 95 Security Reference Manual"):
            rows = table_rows(refs, doc)
            ok = len(rows) == 1 and len(rows[0]) > 1 and ROW in rows[0][1]
            r.check(ok, f"references: '{doc}' is missing for hsm-self-defence", "row absent or does not name it")

    mk = read(root, "Makefile")
    if isinstance(mk, OSError):
        r.check(False, "Makefile", f"unreadable ({mk.strerror})")
    else:
        targets = sorted({m.group(1) for m in map(TARGET.match, mk) if m and ROW in m.group(1)})
        extra = [t for t in targets if t not in ALLOWED_TARGETS]
        r.check(not extra, "Makefile: no target builds hsm-self-defence", "targets " + ", ".join(extra))
    scripts = os.path.join(root, "scripts")
    extra = sorted(f for f in (os.listdir(scripts) if os.path.isdir(scripts) else [])
                   if f.startswith(ROW) and f not in ALLOWED_SCRIPTS)
    r.check(not extra, "scripts/: no hsm-self-defence build script", "found " + ", ".join(extra))
    try:
        hits, unresolved = compiling_files(root)
        r.check(not unresolved, "build files: an include the checker cannot resolve",
                ", ".join(f"{f} includes '{w}'" for f, w in unresolved))
        r.check(not hits, "build files: nothing compiles the hsm-self-defence A55 sources",
                "named by " + ", ".join(hits))
    except OSError as e:
        r.check(False, "build files: nothing compiles the hsm-self-defence A55 sources",
                f"unreadable ({e})")
    tree = os.path.join(root, ROW)
    have = sorted(os.path.relpath(os.path.join(d, f), tree)
                  for d, _, fs in os.walk(tree) for f in fs)
    missing = [f for f in TREE_FILES if f not in have]
    extra = [f for f in have if f not in TREE_FILES]
    r.check(not missing, "hsm-self-defence/: the files #183 introduced are present",
            "missing " + ", ".join(missing))
    r.check(not extra, "hsm-self-defence/: nothing beyond the files #183 introduced",
            "found " + ", ".join(extra))

    if r.failed:
        print(f"hsm-self-defence-check: FAIL ({r.failed} of {r.n} checks)")
        return 1
    print(f"hsm-self-defence-check: OK (blocked as written, {r.n} checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
