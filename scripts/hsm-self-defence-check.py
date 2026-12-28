#!/usr/bin/env python3
"""hsm-self-defence-check.py <root>: the hsm-self-defence row matches the tree.

The Cortex-A55 tamper detector and the IMA log are built here; the parts that
face the Cortex-M7 are not. The check reads state, not sentences:

- docs/SPEC.md has one row for the feature: four cells, a status word, a
  Requirements cell that says, in any words, that the Cortex-M7 parts are not
  built here, and a Detail cell that links the feature folder.
- ROADMAP.md has one line for it, in a section that agrees with that status.
- docs/references/README.md lists the row's documents for it.
- Nothing builds hsm-self-defence/ beyond the detector: no build file names
  tamper_event, quarantine or any other source under it, and the folder holds
  no other file.
- The IMA log is measurement only: ima.cfg sets no IMA appraisal or EVM option
  and ima-policy has no rule but measure and dont_measure.

Prints one "ok"/"FAIL" line per check; exits 0 when all hold, 1 when one
fails, 2 on a usage error.
"""
import fnmatch
import glob
import os
import re
import sys

TARGET = re.compile(r"^([A-Za-z0-9_.%/-]+)\s*:(?!=)")

ROW = "hsm-self-defence"
# Each status a feature may have, and the ROADMAP.md sections that agree with it.
SECTIONS = {
    "shipped": ("Complete",),
    "in progress": ("Now", "Next"),
    "planned": ("Later",),
    "future": ("Future",),
}
# A status word that leads one of the parts of a ROADMAP.md line.
LINE_STATUS = re.compile(r"(" + "|".join(SECTIONS) + r")\b")
FOLDER = re.compile(r"\]\((?:\./)?" + re.escape(ROW) + r"/[^)]*\)")
# The Cortex-M7 statement, read clause by clause: what names the M7 side, what
# says it is not built here, and what says the opposite.
CLAUSE_END = re.compile(r"(?<=[.!?])\s+|;\s+")
M7_SIDE = re.compile(r"\bM7\b|\btrusted-firmware\b")
NOT_BUILT = re.compile(
    r"\bblocked\b|\brefuse[sd]?\b|\boutside this repository\b"
    r"|\b(?:is|are) not\s*(?:[.,]|$)"
    r"|\b(?:not|never|no|none|nothing|neither|no longer)\b[^,]*?\b(?:buil[dt]s?|compiled|implemented|shipped)\b",
    re.IGNORECASE)
IS_BUILT = re.compile(
    r"\b(?:not|never|no longer)\s+(?:blocked|refused)\b"
    r"|\b(?:is|are)\s+(?:now\s+|also\s+)?(?:built|compiled|implemented|shipped)\b"
    r"(?!\s+(?:by|in)\s+(?:trusted-firmware|go-xkms))",
    re.IGNORECASE)
# The only make targets and scripts the row's name may carry: this check.
ALLOWED_TARGETS = {"hsm-self-defence-check", "integration-test-hsm-self-defence"}
ALLOWED_SCRIPTS = {"hsm-self-defence-check.py"}
# The A55 HSM service tree #183 put on main, and the detector's files (#283):
# exactly these files, plus any further detector or reader file.
TREE_FILES = [
    "a55/detector.c",
    "a55/detector.h",
    "a55/detector-collect.sh",
    "a55/detector_main.c",
    "a55/detector_test.c",
    "a55/quarantine.c",
    "a55/quarantine.h",
    "a55/quarantine_test.c",
    "a55/reader.c",
    "a55/reader.h",
    "a55/reader_test.c",
    "a55/tamper_event.c",
    "a55/tamper_event.h",
    "a55/tamper_event_test.c",
]
# The detector (#283) and its input reader (#291): build files may name them.
DETECTOR = ("a55/detector*", "a55/reader*")
# What a build file may not name: the blocked A55 sources, and any path under
# hsm-self-defence/ but the detector's or the reader's.
BLOCKED = re.compile(r"tamper_event|quarantine|" + re.escape(ROW) + r"/(?!a55/(?:detector|reader))")

# <script>.<interpreter tag>[.opt-<level>].pyc: the names Python writes in __pycache__.
BYTE_CODE = re.compile(r"(.+?)\.[^.]+(?:\.opt-[^.]+)?\.pyc")


def m7_not_built(text):
    """Whether text says the Cortex-M7 parts are not built here: one clause
    that names them says so, and none says they are built. In a clause the
    first statement after the name counts, then any before it."""
    said = False
    for clause in CLAUSE_END.split(text):
        name = M7_SIDE.search(clause)
        if not name:
            continue
        no = NOT_BUILT.search(clause, name.end())
        yes = IS_BUILT.search(clause, name.end())
        if yes and (not no or yes.start() <= no.start()):
            return False
        said = said or bool(no or NOT_BUILT.search(clause[:name.start()]))
    return said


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
    # The first cell is the name itself, or the name followed by ", Rev. <n>" (the references
    # index writes each document with its revision in one cell); any other trailing text is no match.
    rev = re.compile(re.escape(name) + r", Rev\. [0-9][0-9A-Za-z.]*")
    out = []
    for line in lines:
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if line.lstrip().startswith("|") and cells and (cells[0] == name or rev.fullmatch(cells[0])):
            out.append(cells)
    return out


INCLUDE = re.compile(r"^\s*(-|s?)include\s+(.*)$")
# Make's rule: an odd run of backslashes before a newline, the newline and the
# next line's leading whitespace become one space.
CONTINUATION = re.compile(r"(?<!\\)((?:\\\\)*)\\\r?\n[ \t]*")
ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_.-]*)\s*(?:::=|:=|\?=|=)\s*(.*)$")
VARREF = re.compile(r"\$(?:\(([A-Za-z_][A-Za-z0-9_.-]*)\)|\{([A-Za-z_][A-Za-z0-9_.-]*)\})")
BUILD_SUFFIXES = (".bb", ".bbappend", ".bbclass", ".conf", ".inc", ".mk", ".service", ".sh")
# The IMA log (#284) is measurement only: its kernel fragment turns on no
# appraisal or EVM option, and its policy has only measure rules.
IMA_CFG = "platform-image/recipes-kernel/linux/files/ima.cfg"
IMA_POLICY = "platform-image/recipes-security/ima/files/ima-policy"
IMA_REFUSING = re.compile(r"^\s*(CONFIG_(?:IMA_APPRAISE\w*|IMA_ARCH_POLICY|EVM\w*))\s*=\s*(?!n\s*$)")
IMA_ACTIONS = {"measure", "dont_measure"}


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


def searched_text(root, rel):
    """The content of a build file as BLOCKED searches it. Byte-code holds the
    path of its script, and with it the path of the clone, which may match
    BLOCKED. So in a file of __pycache__ named after a script beside that
    directory, the exact path of that script is taken out; the rest stays."""
    with open(os.path.join(root, rel), "rb") as f:
        data = f.read()
    directory, name = os.path.split(rel)
    m = BYTE_CODE.fullmatch(name)
    if m and os.path.basename(directory) == "__pycache__":
        script = os.path.join(os.path.dirname(directory), m.group(1) + ".py")
        if os.path.isfile(os.path.join(root, script)):
            paths = {os.path.join(base, script) for base in (root, os.path.abspath(root), os.path.realpath(root))}
            # The longest first: a relative path may be the end of an absolute one.
            for path in sorted(paths, key=len, reverse=True):
                data = data.replace(os.fsencode(path), b"\n")
    return data.decode("utf-8", errors="replace")


def compiling_files(root):
    """The build files that name the A55 sources: the Makefile and what it
    includes, every file under scripts/ but this checker, and the BitBake
    recipes, appends, classes, configuration files, includes, scripts and
    systemd units under platform-image/."""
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
    hits = []
    for rel in sorted(files):
        if BLOCKED.search(searched_text(root, rel)):
            hits.append(rel)
    return hits, unresolved


def main(argv):
    if len(argv) != 2 or not os.path.isdir(argv[1]):
        print("usage: hsm-self-defence-check.py <root>", file=sys.stderr)
        return 2
    root = argv[1]
    r = Report()
    status = None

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
            r.check(status in SECTIONS, "SPEC.md: the row's status is a status word", f"status is '{status}'")
            r.check(m7_not_built(req), "SPEC.md: the row says the Cortex-M7 parts are not built here",
                    "no sentence says so, or one says they are built")
            r.check(FOLDER.search(folder), "SPEC.md: the row links hsm-self-defence/", f"detail is '{folder}'")

    roadmap = read(root, "ROADMAP.md")
    if isinstance(roadmap, OSError):
        r.check(False, "ROADMAP.md", f"unreadable ({roadmap.strerror})")
    else:
        idx = [i for i, l in enumerate(roadmap) if l.startswith(f"- **{ROW}**")]
        r.check(len(idx) == 1, "ROADMAP.md: one hsm-self-defence line", f"found {len(idx)}")
        if len(idx) == 1 and status in SECTIONS:
            heads = [l[3:].strip() for l in roadmap[:idx[0]] if l.startswith("## ")]
            section = heads[-1] if heads else "no section"
            r.check(section in SECTIONS[status], "ROADMAP.md: the line's section agrees with the SPEC.md status",
                    f"it is under '{section}', the status is '{status}'")
            words = [m.group(1) for m in map(LINE_STATUS.match, roadmap[idx[0]].split(" — ")[2:]) if m]
            r.check(all(w == status for w in words), "ROADMAP.md: the line's status word agrees with SPEC.md",
                    f"it says '{', '.join(words)}', the status is '{status}'")

    refs = read(root, "docs/references/README.md")
    if isinstance(refs, OSError):
        r.check(False, "docs/references/README.md", f"unreadable ({refs.strerror})")
    else:
        for doc in ("IMX95RM, i.MX 95 Applications Processor Reference Manual",
                    "i.MX 95 Security Reference Manual"):
            rows = table_rows(refs, doc)
            ok = len(rows) == 1 and len(rows[0]) > 1 and ROW in rows[0][1]
            r.check(ok, f"references: '{doc}' is listed for hsm-self-defence", "row absent or does not name it")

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
        r.check(not hits, "build files: nothing compiles the hsm-self-defence A55 sources but the detector",
                "named by " + ", ".join(hits))
    except OSError as e:
        r.check(False, "build files: nothing compiles the hsm-self-defence A55 sources",
                f"unreadable ({e})")
    cfg = read(root, IMA_CFG)
    if isinstance(cfg, OSError):
        r.check(False, f"{IMA_CFG}: the IMA fragment", f"unreadable ({cfg.strerror})")
    else:
        on = [m.group(1) for m in map(IMA_REFUSING.match, cfg) if m]
        r.check(not on, "ima.cfg: no IMA appraisal or EVM option is set (measurement only)",
                "sets " + ", ".join(on))
    pol = read(root, IMA_POLICY)
    if isinstance(pol, OSError):
        r.check(False, f"{IMA_POLICY}: the IMA policy", f"unreadable ({pol.strerror})")
    else:
        rules = [l.split("#", 1)[0].split() for l in pol]
        bad = [" ".join(w) for w in rules if w and w[0] not in IMA_ACTIONS]
        r.check(not bad, "ima-policy: only measure rules, no appraise rule (measurement only)",
                "rule " + "; ".join(bad))
    tree = os.path.join(root, ROW)
    have = sorted(os.path.relpath(os.path.join(d, f), tree)
                  for d, _, fs in os.walk(tree) for f in fs)
    missing = [f for f in TREE_FILES if f not in have]
    extra = [f for f in have if f not in TREE_FILES
             and not any(fnmatch.fnmatchcase(f, g) for g in DETECTOR)]
    r.check(not missing, "hsm-self-defence/: the files #183 and the detector introduced are present",
            "missing " + ", ".join(missing))
    r.check(not extra, "hsm-self-defence/: nothing beyond the files #183 introduced and the detector's",
            "found " + ", ".join(extra))

    if r.failed:
        print(f"hsm-self-defence-check: FAIL ({r.failed} of {r.n} checks)")
        return 1
    print(f"hsm-self-defence-check: OK ({r.n} checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
