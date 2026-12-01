#!/usr/bin/env python3
"""vendor-cite-check.py [--root DIR]

Every NXP document the docs cite is in the references index
(docs/references/README.md), and every revision they cite is the index's.

The docs are every Markdown file under docs/, plus README.md and ROADMAP.md.
A citation is a document ID (the ID table below) in the text of a line outside
fenced code; inline code, link targets and bare URLs are not citations (a URL
or path that holds the ID names a file, it does not cite the document), except
that a code span holding just an ID cites it when a revision follows. Link
text, emphasis and those code spans are read without their delimiters, so
[ID](x.md) Rev. 7, **ID** Rev. 7 and `ID` Rev. 7 are revision citations. The
Markdown rules are scripts/check-doc-links.py's, imported as
scripts/docs-check.py imports them.

The index is every ID in a table of docs/references/README.md and every ID in
its "Missing documents" and "Cited, not held" sections. The index gives an ID a
revision when a `Rev. N` (or `Rev N`) follows the ID in the same table row,
list item or paragraph, before the next ID. Revisions compare with trailing
`.0` parts dropped: Rev. 7 and Rev 7.0 are the same.

Checks, one output line each (PASS, FAIL or INFO <check>: <detail>):

- indexed: every cited ID is in the index. A miss FAILs, naming the ID and
  each file:line that cites it.
- revision: every ID cited with a revision cites the index's revision. In
  prose the ID's revision is the first `Rev. <N>` (or `Rev <N>`) after it in
  its paragraph, list item or quote, before the next ID, whatever comes
  between (`<ID>, Title, Rev. <N>`, `<ID> is held as Rev. <N>`); `Rev. <N>
  of [the] <ID>` names the ID after it. Tables: see revisions(); a row (in a
  doc or the index) whose revision field cannot be paired one to one with
  the IDs before it FAILs. A mismatch FAILs, naming file:line and both
  revisions; an index that gives one ID two revisions FAILs. An ID the index
  gives no revision for, cited with one, is INFO.
- unused: an index entry no doc cites is INFO, never FAIL.
- self: the index file is not scanned as a citer of itself.

The last line is `SUMMARY vendor-cite: PASS|FAIL`. Output names files and
lines, never the text around a citation. Exit status: 0 when every check
passes, 1 when one fails, 2 on a usage error or a missing index.
"""

import argparse
import bisect
import importlib.util
import os
import re
import sys

sys.dont_write_bytecode = True  # the import below leaves no __pycache__ in the tree
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("check_doc_links", os.path.join(HERE, "check-doc-links.py"))
links = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(links)

# The NXP document IDs, one table: (what, pattern). A match is the document's ID.
ID_TABLE = (
    ("reference manual, RM + 5 digits", r"\bRM\d{5}\b"),
    ("application note, AN + 5 digits", r"\bAN\d{5}\b"),
    ("user manual, UM + 5 digits", r"\bUM\d{5}\b"),
    ("user guide, UG + 5 digits", r"\bUG\d{5}\b"),
    ("i.MX 95 reference manual", r"\bIMX95RM\b"),
    ("i.MX 95 data sheet", r"\bIMX95CEC\b"),
    ("i.MX 95 Security Reference Manual, by its name", r"\bSecurity Reference Manual\b"),
)
ID = re.compile("|".join(f"(?:{p})" for _, p in ID_TABLE))
# A revision after an ID: `Rev. 7`, `Rev 7`, `Rev.7`, `Rev. 4.5`.
REV = re.compile(r"\bRev\.?\s*(\d+(?:\.\d+)*)")
ID_ONLY = re.compile(r"(?:" + ID.pattern + r")")
# What prose() leaves of the backticks around a code span that holds one ID.
CODE_MARK = "\x00"
# A revision named before its ID: `Rev. 7 of the IMX95RM`. The revision is
# group 1, the ID group 2; blanks and code marks prose() leaves may come between.
REV_OF = re.compile(REV.pattern + r"[\s" + CODE_MARK + r"]+of\s+(?:the\s+)?(?:NXP\s+)?[\s" + CODE_MARK + r"]*("
                    + ID.pattern + r")")
# An emphasis or bracket run that opens or closes a word: **ID**, _ID_, [ID].
DELIM = re.compile(r"(?<![A-Za-z0-9])[*_\[\]]+(?=\S)|(?<=\S)[*_\[\]]+(?![A-Za-z0-9])")
URL = re.compile(r"<?\b[a-zA-Z][a-zA-Z0-9+.-]*://[^\s>)]*>?")
# A fence line: a run of 3 or more backticks or tildes, the run as group 1 and
# the rest (the info string, or nothing on a closing fence) as group 2. A
# backtick fence's info string holds no backtick (CommonMark).
FENCE = re.compile(r"^\s*(`{3,}(?=[^`]*$)|~{3,})(.*)$")
LIST_ITEM = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s")
QUOTE = re.compile(r"^\s*(?:>\s?)+")
CELL_SEP = re.compile(r"(?<!\\)\|")
# The revision of an ID in a table row whose revision field does not pair
# one to one with the IDs before it; never a real revision (REV needs digits).
UNPAIRED = "?"
UNPAIRED_TEXT = ("in a table row whose revision field does not pair one to one with its IDs; "
                 "give each ID its revision in its own cell")
INDEX = os.path.join("docs", "references", "README.md")
INDEX_SECTIONS = ("missing documents", "cited, not held")


def norm(rev):
    """A revision with trailing .0 parts dropped: 7.0 -> 7, 4.50 stays 4.50."""
    parts = rev.split(".")
    while len(parts) > 1 and parts[-1] == "0":
        parts.pop()
    return ".".join(parts)


def blank(text, start, end):
    return text[:start] + " " * (end - start) + text[end:]


def prose(line):
    """The line as the ID and revision patterns read it, columns kept.

    Inline code is blanked, except a span that holds one ID and nothing
    else: its backticks become CODE_MARK, so `IMX95RM` Rev. 7 reads as
    IMX95RM Rev. 7 (a citation only when a revision follows, see
    citations). A link reference definition's destination is blanked; an
    inline or reference link keeps its text and loses its brackets and
    target, so [IMX95RM](x.md) Rev. 7 reads as IMX95RM Rev. 7. Bare URLs
    are blanked. Emphasis and bracket runs (* _ [ ]) that open or close a
    word are blanked, so **IMX95RM**, Rev. 7 reads as IMX95RM, Rev. 7;
    a `_` inside a word stays. Blanking keeps the columns, so each ID keeps
    its offset and its line."""
    def code(m):
        n = len(m.group(1))
        inner = m.group(0)[n:-n]
        if ID_ONLY.fullmatch(inner.strip()):
            return CODE_MARK * n + inner + CODE_MARK * n
        return " " * len(m.group(0))
    text = links.CODE_SPAN.sub(code, line)
    d = links.REF_DEF.match(text)
    if d:
        g = 2 if d.group(2) is not None else 3
        text = blank(text, d.start(g), d.end(g))
    for m in links.LINK.finditer(text):
        text = blank(text, m.start(), text.index("[", m.start()) + 1)
        text = blank(text, text.index("]", m.start()), m.end())
    for m in links.REF_USE.finditer(text):
        text = blank(text, m.start(), m.start(1))
        text = blank(text, m.end(1), m.end())
    for m in URL.finditer(text):
        text = blank(text, m.start(), m.end())
    for m in DELIM.finditer(text):
        text = blank(text, m.start(), m.end())
    return text


def units(path):
    """The logical units outside fenced code, as (kind, segments).

    kind is "table" for a table row and "text" for a heading, a list item
    with its continuation lines, or a paragraph with its wrapped lines;
    segments are the (lineno, prose) of the unit's lines. A blank line, a
    fence, a heading, a table row or a new list item ends the unit before
    it; a blockquote's `>` markers are blanked so a quoted citation joins
    the same way. Fenced code ends only at a fence of the opening's character
    at least as long, with nothing after it (CommonMark): a `~~~` or a
    shorter run inside a backtick block is code, not its end; a fence never
    closed runs to the end of the file."""
    with open(path, encoding="utf-8") as fh:
        lines = fh.read().splitlines()
    out, cur, fence = [], None, None  # fence: the opening run inside fenced code
    for lineno, line in enumerate(lines, 1):
        f = FENCE.match(line)
        if fence is None:
            if f:
                fence, cur = f.group(1), None
                continue
        else:
            run = f.group(1) if f else ""
            if run[:1] == fence[0] and len(run) >= len(fence) and not f.group(2).strip():
                fence = None
            continue
        text = prose(QUOTE.sub(lambda m: " " * len(m.group(0)), line))
        if not text.strip():
            cur = None
        elif text.lstrip().startswith("|"):
            out.append(("table", [(lineno, text)]))
            cur = None
        elif heading(text):
            out.append(("text", [(lineno, text)]))
            cur = None
        elif cur is None or LIST_ITEM.match(text):
            cur = [(lineno, text)]
            out.append(("text", cur))
        else:
            cur.append((lineno, text))
    return out


def joined(segments):
    """(text, line_at): the unit's lines joined by a space, and a function
    giving the source line number of an offset in that text."""
    starts, parts, pos = [], [], 0
    for _, text in segments:
        starts.append(pos)
        parts.append(text)
        pos += len(text) + 1

    def line_at(offset):
        return segments[bisect.bisect_right(starts, offset) - 1][0]
    return " ".join(parts), line_at


def revisions(kind, text):
    """{offset of an ID: its revision} in one unit.

    In prose (a paragraph, list item or quote, however its lines wrap) an
    ID's revision is the first `Rev N` after it before the next ID, whatever
    comes between: `IMX95RM, the reference manual, is held as Rev. 7`. A
    `Rev N of [the] ID` gives its revision to the ID after it and to no ID
    before. So no revision that follows an ID in its unit goes unchecked; a
    paragraph that names an ID and then another document's revision FAILs
    until that revision moves to a unit of its own. In a table row (or an index unit) an
    ID's revision is the first `Rev N` after it in its own cell, before the
    next ID; the title may come between. An ID whose cell gives it none
    takes one from the revision field after it, the run of cells with no ID
    before the next ID cell: the k-th such ID since the previous revision
    field takes the field's k-th revision, when the counts agree, so
    `| A and B | Rev. 2; Rev. 1 |` gives A Rev. 2 and B Rev. 1, and
    `| A | Rev. 1 | B | Rev. 8 |` gives A Rev. 1 and B Rev. 8. When the counts
    differ (`| A and B | Rev. 2 |`) each of those IDs gets UNPAIRED, which
    FAILs: no revision in a row goes unchecked."""
    if kind != "table":
        revs, before = {}, set()
        for r in REV_OF.finditer(text):
            revs[r.start(2)] = r.group(1)
            before.add(r.start())
        found = list(ID.finditer(text))
        for i, m in enumerate(found):
            stop = found[i + 1].start() if i + 1 < len(found) else len(text)
            if m.start() in revs:
                continue
            r = next((r for r in REV.finditer(text, m.end(), stop) if r.start() not in before), None)
            if r:
                revs[m.start()] = r.group(1)
        return revs
    cells, start = [], 0
    for sep in CELL_SEP.finditer(text):
        cells.append((start, sep.start()))
        start = sep.end()
    cells.append((start, len(text)))
    revs, waiting, field = {}, [], []

    def settle():
        # One group: the IDs since the last revision field, and that field.
        if waiting and len(waiting) == len(field):
            revs.update(zip(waiting, field))
        elif waiting and field:
            revs.update((w, UNPAIRED) for w in waiting)
        waiting.clear()
        field.clear()

    for a, b in cells:
        found = list(ID.finditer(text, a, b))
        if not found:
            field.extend(r.group(1) for r in REV.finditer(text, a, b))
            continue
        if field:
            settle()
        for i, m in enumerate(found):
            stop = found[i + 1].start() if i + 1 < len(found) else b
            r = REV.search(text, m.end(), stop)
            if r:
                revs[m.start()] = r.group(1)
            else:
                waiting.append(m.start())
    settle()
    return revs


def doc_files(root):
    """The docs, relative to root: README.md, ROADMAP.md, docs/**/*.md."""
    found = [n for n in ("README.md", "ROADMAP.md") if os.path.isfile(os.path.join(root, n))]
    for dirpath, dirnames, filenames in os.walk(os.path.join(root, "docs")):
        dirnames.sort()
        for f in sorted(filenames):
            if f.endswith(".md"):
                found.append(os.path.relpath(os.path.join(dirpath, f), root))
    return found


def heading(line):
    """(level, title) of an ATX heading, or None."""
    m = links.HEADING.match(line)
    if not m:
        return None
    return len(line) - len(line.lstrip("#")), m.group(1).strip().lower()


def index_units(path):
    """(first lineno, text) of each index unit: a table row, a list item with
    its continuation lines, or a paragraph, when it is a table row or sits in
    an index section."""
    found, section = [], None
    for kind, segments in units(path):
        lineno, first = segments[0]
        h = heading(first) if kind == "text" and len(segments) == 1 else None
        if h:
            level, title = h
            if section and level <= section:
                section = None
            if title in INDEX_SECTIONS and section is None:
                section = level
        elif kind == "table" or section is not None:
            found.append((lineno, joined(segments)[0]))
    return found


def citations(kind, text):
    """(ID match, revision or None) for each ID of one unit. An ID that
    prose() kept from a code span is a citation only with a revision: a
    bare `AN12345` names a file or a symbol, `AN12345` Rev. 2 cites."""
    revs = revisions(kind, text)
    for m in ID.finditer(text):
        rev = revs.get(m.start())
        if rev is None and text[:m.start()].rstrip(" ").endswith(CODE_MARK):
            continue
        yield m, rev


def read_index(path):
    """{id: [(lineno, revision or None)]} from the index file, each entry's
    revision read as a table row's (see revisions)."""
    entries = {}
    for lineno, text in index_units(path):
        for m, rev in citations("table", text):
            entries.setdefault(m.group(0), []).append((lineno, rev))
    return entries


def cites(root, rel):
    """(id, lineno, revision or None) for each citation in a doc; lineno is
    the line the ID itself sits on, even when its revision wraps to a later
    line."""
    for kind, segments in units(os.path.join(root, rel)):
        text, line_at = joined(segments)
        for m, rev in citations(kind, text):
            yield m.group(0), line_at(m.start()), rev


def check(root):
    """The output lines and whether every check passed."""
    index_path = os.path.join(root, INDEX)
    index = read_index(index_path)
    out, ok = [], True
    cited = {}
    files = [f for f in doc_files(root) if os.path.normpath(f) != INDEX]
    for rel in files:
        for doc, lineno, rev in cites(root, rel):
            cited.setdefault(doc, []).append((rel, lineno, rev))

    misses = [d for d in sorted(cited) if d not in index]
    for d in misses:
        where = ", ".join(f"{rel}:{n}" for rel, n, _ in cited[d])
        out.append(f"FAIL indexed: {d} is not in {INDEX}; cited at {where}")
    if misses:
        ok = False
    else:
        out.append(f"PASS indexed: {len(cited)} cited IDs, all in {INDEX}")

    bad = 0
    for d in sorted(index):
        revs = {}
        for n, r in index[d]:
            if r == UNPAIRED:
                bad += 1
                out.append(f"FAIL revision: {INDEX}:{n} gives {d} {UNPAIRED_TEXT}")
            elif r is not None:
                revs.setdefault(norm(r), []).append((n, r))
        if len(revs) > 1:
            bad += 1
            given = "; ".join(f"Rev. {v[0][1]} at {INDEX}:{v[0][0]}" for v in revs.values())
            out.append(f"FAIL revision: the index gives {d} more than one revision: {given}")
            continue
        want = next(iter(revs.values()))[0][1] if revs else None
        for rel, n, rev in cited.get(d, []):
            if rev is None:
                continue
            if rev == UNPAIRED:
                bad += 1
                out.append(f"FAIL revision: {rel}:{n} cites {d} {UNPAIRED_TEXT}")
            elif want is None:
                out.append(f"INFO revision: {rel}:{n} cites {d} Rev. {rev}; the index gives {d} no revision")
            elif norm(rev) != norm(want):
                bad += 1
                out.append(f"FAIL revision: {rel}:{n} cites {d} Rev. {rev}; the index gives Rev. {want}")
    if bad:
        ok = False
    else:
        n = sum(1 for d in cited for _, _, r in cited[d] if r is not None)
        out.append(f"PASS revision: {n} revision citations agree with the index")

    unused = [d for d in sorted(index) if d not in cited]
    for d in unused:
        out.append(f"INFO unused: {d} is in the index at {INDEX}:{index[d][0][0]}; no doc cites it")
    out.append(f"PASS unused: {len(index) - len(unused)} of {len(index)} index entries are cited")
    out.append(f"PASS self: {INDEX} is the index and is not scanned as a citer ({len(files)} docs scanned)")
    out.append(f"SUMMARY vendor-cite: {'PASS' if ok else 'FAIL'}")
    return out, ok


def main(argv):
    repo = os.path.dirname(HERE)
    p = argparse.ArgumentParser(
        prog="vendor-cite-check.py",
        description="Check that every NXP document the docs cite is in docs/references/README.md "
        "and that every cited revision matches it. Exit 0 pass, 1 fail, 2 usage error or no index.")
    p.add_argument("--root", default=repo, metavar="DIR", help="the repository tree to check (default: this repository)")
    args = p.parse_args(argv)
    root = os.path.abspath(args.root)
    if not os.path.isfile(os.path.join(root, INDEX)):
        print(f"vendor-cite-check: {INDEX} not found under {args.root}", file=sys.stderr)
        return 2
    try:
        out, ok = check(root)
    except (OSError, UnicodeDecodeError) as err:
        print(f"vendor-cite-check: {err}", file=sys.stderr)
        return 2
    print("\n".join(out))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
