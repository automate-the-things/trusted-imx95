#!/usr/bin/env python3
"""Every NXP document the docs cite is in the references index, at its revision.

Usage: references-check.py [--list] [ROOT]

--list also prints each revision citation that matches the index (OK lines).

The index is docs/references/README.md. Its indexed IDs are the NXP-style
document IDs in its tables above "## Missing documents", each with the
revision its table cell gives (the "Rev. <x>" after the ID), and every ID
named anywhere in the "## Missing documents" section (no revision).

The scan covers README.md and every UTF-8 file under docs/, except the index
itself. It reports, one line per finding:

  FAIL <file>:<line>: <ID> is cited but not in the index
  FAIL <file>:<line>: <ID> Rev. <x> is cited, the index has Rev. <y>
  FAIL <file>:<line>: <ID> Rev. <x> is cited, the index gives no revision
  INFO <index>: <ID> is indexed but no doc cites it

and exits 0 only when there is no FAIL.

What counts as a citation:
- An ID shape: AN, UG, UM or RM followed by four or five digits (AN14579,
  UG10210, UM12527, RM00284), or IMX<digits>[letters]RM/CEC/IEC/AEC
  (IMX95RM, IMX95CEC). Upper case only.
- IDs in URLs and inline code count: a link to UG10163.pdf names the
  document. IDs inside fenced code blocks (``` or ~~~) do not: a code block
  is code or output, not a citation.
- A revision ("Rev. 7", "Rev 4.5", "Rev. 1.0") belongs to the nearest ID
  before it in the same table row or the same paragraph or list item (lines
  joined until a blank line, a heading, a table row or a new list item). A
  revision with no ID before it there is not checked. Revisions compare with
  trailing ".0" parts dropped (Rev. 1.0 is Rev. 1). A revision cited for an
  ID that the index lists only under "Missing documents" is not checked. A
  revision cited for an ID whose index row gives no revision fails: such a
  document is cited by section only.
"""
import os
import re
import sys

INDEX = "docs/references/README.md"
MISSING = "## Missing documents"
ID = re.compile(r"\b((?:AN|UG|UM|RM)\d{4,5}|IMX\d+[A-Z]*?(?:RM|CEC|IEC|AEC))\b")
REV = re.compile(r"\bRev\.?\s*(\d+(?:\.\d+)*)")
FENCE = re.compile(r"^\s*(```|~~~)")
ITEM = re.compile(r"^\s*(?:[-*+]|\d+\.)\s")


def norm(rev):
    parts = rev.split(".")
    while len(parts) > 1 and parts[-1] == "0":
        parts.pop()
    return ".".join(parts)


def blocks(lines):
    """Yield blocks as lists of (line number, text), outside fenced code."""
    cur = []
    fenced = False
    for n, line in enumerate(lines, 1):
        if FENCE.match(line):
            fenced = not fenced
            if cur:
                yield cur
            cur = []
            continue
        if fenced:
            continue
        s = line.strip()
        if not s or s.startswith("#") or s.startswith("|") or ITEM.match(line):
            if cur:
                yield cur
            cur = []
            if s.startswith("#") or s.startswith("|"):
                yield [(n, line)]
                continue
            if not s:
                continue
        cur.append((n, line))
    if cur:
        yield cur


def cites(block):
    """Return ([(line, id)], [(line, id, rev)]) for one block."""
    text = ""
    starts = []
    for n, line in block:
        starts.append((len(text), n))
        text += line.rstrip("\n") + " "

    def line_at(pos):
        num = starts[0][1]
        for off, n in starts:
            if off > pos:
                break
            num = n
        return num

    ids = [(m.start(), m.end(), m.group(1)) for m in ID.finditer(text)]
    found = [(line_at(s), i) for s, _, i in ids]
    revs = []
    for m in REV.finditer(text):
        before = [i for _, e, i in ids if e <= m.start()]
        if before:
            revs.append((line_at(m.start()), before[-1], m.group(1)))
    return found, revs


def read_index(path):
    """Return ({id: set of normalised revisions}, {ids in Missing documents})."""
    with open(path, encoding="utf-8") as f:
        lines = f.readlines()
    held = {}
    missing = set()
    in_missing = False
    for block in blocks(lines):
        first = block[0][1].strip()
        if first.startswith("## "):
            in_missing = first == MISSING
            continue
        found, revs = cites(block)
        if in_missing:
            missing.update(i for _, i in found)
            continue
        if not first.startswith("|"):
            continue
        # Each cell on its own: a revision belongs to an ID in its cell.
        for cell in first.strip("|").split("|"):
            cfound, crevs = cites([(block[0][0], cell)])
            for _, i in cfound:
                held.setdefault(i, set())
            for _, i, r in crevs:
                held[i].add(norm(r))
    return held, missing


def doc_files(root):
    found = []
    if os.path.isfile(os.path.join(root, "README.md")):
        found.append("README.md")
    for dirpath, dirnames, filenames in os.walk(os.path.join(root, "docs")):
        dirnames.sort()
        for f in sorted(filenames):
            rel = os.path.relpath(os.path.join(dirpath, f), root)
            if rel != INDEX:
                found.append(rel)
    return found


def main(argv):
    listing = "--list" in argv
    argv = [a for a in argv if a != "--list"]
    root = argv[0] if argv else "."
    index = os.path.join(root, INDEX)
    if not os.path.isfile(index):
        print(f"references-check: FAIL, no {INDEX} under {root}")
        return 1
    held, missing = read_index(index)
    fails = []
    cited = set()
    checked = 0
    for rel in doc_files(root):
        try:
            with open(os.path.join(root, rel), encoding="utf-8") as f:
                lines = f.readlines()
        except (UnicodeDecodeError, OSError):
            continue
        for block in blocks(lines):
            found, revs = cites(block)
            for n, i in found:
                cited.add(i)
                line = f"FAIL {rel}:{n}: {i} is cited but not in the index"
                if i not in held and i not in missing and line not in fails:
                    fails.append(line)
            for n, i, r in revs:
                want = held.get(i)
                if want is None:
                    continue
                checked += 1
                if not want:
                    fails.append(f"FAIL {rel}:{n}: {i} Rev. {r} is cited, the index gives no revision")
                    continue
                if listing and norm(r) in want:
                    print(f"OK   {rel}:{n}: {i} Rev. {r}")
                if norm(r) not in want:
                    has = ", ".join("Rev. " + w for w in sorted(want))
                    fails.append(f"FAIL {rel}:{n}: {i} Rev. {r} is cited, the index has {has}")
    for i in sorted(set(held) | missing):
        if i not in cited:
            print(f"INFO {INDEX}: {i} is indexed but no doc cites it")
    for line in fails:
        print(line)
    if fails:
        print(f"references-check: FAIL, {len(fails)} finding(s) against {INDEX}")
        return 1
    print(f"references-check: PASS (every cited document ID is in {INDEX}; {checked} revision citations match it)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
