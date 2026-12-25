#!/usr/bin/env python3
"""doc-hygiene-check: the public docs hold design and how-to text only.

Usage: doc-hygiene-check.py <root>

Fails, naming file and line, on:
  - any file under docs/ whose name ends in -survey.md;
  - process wording in README.md, ROADMAP.md, the agent guides AGENTS.md and
    CLAUDE.md, and docs/**/*.md (docs/SPEC.md and docs/plans/ excepted,
    the row plans being written under the plan-before-lane process): the words "ruling", "Tenant", "lane " and "owner item", and
    "owner decision" or "queue item" with a number after it;
  - an internal host, an IP literal outside the documentation ranges, or a
    /home/ path in the same files (the rules of scripts/docs-check.py).

A root page that is absent is no error. A process phrase split over two lines
of a paragraph is found, on the line where it starts.

Vendor documents are cited by document, revision and section only; this check
cannot judge paraphrase, so it guards the wording that marks process notes.
Standard library only; offline.
"""
import importlib.util
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("docs_check", os.path.join(HERE, "docs-check.py"))
docs_check = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(docs_check)

# The process words and why each is matched as it is.
PROCESS_WORDS = [
    (re.compile(r"\bruling", re.IGNORECASE), "process wording: ruling"),
    (re.compile(r"\bTenant\b"), "process wording: Tenant"),
    (re.compile(r"\blane ", re.IGNORECASE), "process wording: lane"),
    (re.compile(r"\bowner\s+items?\b", re.IGNORECASE), "process wording: owner item"),
    # Only with a number: "an owner decision" in a sentence is plain text.
    (re.compile(r"\bowner\s+decisions?\s+#?\d", re.IGNORECASE), "process wording: owner decision number"),
    (re.compile(r"\bqueue\s+items?\s+#?\d", re.IGNORECASE), "process wording: queue item number"),
]
# The published pages outside docs/.
ROOT_PAGES = ("README.md", "ROADMAP.md") + docs_check.AGENT_GUIDES
# The owner's text: its words are not this check's to change.
WORD_EXEMPT = {os.path.join("docs", "SPEC.md")}
# Row plans are written under the plan-before-lane process; the vendor-text
# and link checks still apply to them.
WORD_EXEMPT_DIRS = (os.path.join("docs", "plans") + os.sep,)


def word_exempt(rel):
    """True when <rel> is exempt from the process-wording check."""
    return rel in WORD_EXEMPT or rel.startswith(WORD_EXEMPT_DIRS)


def doc_files(root):
    """Every file under <root>/docs, as paths relative to root, sorted."""
    out = []
    for d, dirs, names in os.walk(os.path.join(root, "docs")):
        dirs.sort()
        for n in sorted(names):
            out.append(os.path.relpath(os.path.join(d, n), root))
    return out


def root_pages(root):
    """The ROOT_PAGES that <root> has."""
    return [n for n in ROOT_PAGES if os.path.isfile(os.path.join(root, n))]


def findings(root):
    """(path, line number or 0, rule) for every breach in the root pages and under <root>/docs."""
    found = []
    for rel in root_pages(root) + doc_files(root):
        if rel.endswith("-survey.md"):
            found.append((rel, 0, "a survey note (*-survey.md) in the public docs"))
        if not rel.endswith(".md"):
            continue
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
        for i, line in enumerate(lines, 1):
            if not word_exempt(rel):
                # The next line of the paragraph, joined, shows a phrase split over the two.
                after = lines[i].lstrip(" \t>") if i < len(lines) else ""
                joined = f"{line.rstrip()} {after}" if after else line
                for rx, rule in PROCESS_WORDS:
                    if rx.search(line) or any(m.start() < len(line.rstrip()) for m in rx.finditer(joined)):
                        found.append((rel, i, rule))
            for rule in docs_check.hygiene(line):
                found.append((rel, i, rule))
    return found


def main(argv):
    if len(argv) != 2 or not os.path.isdir(argv[1]):
        print("usage: doc-hygiene-check.py <root>", file=sys.stderr)
        return 2
    root = argv[1]
    if not os.path.isdir(os.path.join(root, "docs")):
        print(f"doc-hygiene-check: {root} has no docs/ directory", file=sys.stderr)
        return 2
    found = findings(root)
    for rel, line, rule in found:
        print(f"{rel}:{line}: {rule}" if line else f"{rel}: {rule}")
    if found:
        print(f"doc-hygiene-check: FAIL, {len(found)} finding(s)")
        return 1
    print(f"doc-hygiene-check: OK ({len(doc_files(root))} files under docs/, {len(root_pages(root))} at the root)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
