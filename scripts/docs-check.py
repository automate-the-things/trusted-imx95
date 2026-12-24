#!/usr/bin/env python3
"""docs-check.py [repo-dir]
   docs-check.py --files FILE...

`make docs-check`: an offline check of the published documentation, every
Markdown file under docs/ (recursively), ROADMAP.md, README.md and the agent
guides AGENTS.md and CLAUDE.md. It reads the files on disk, so an
untracked file is checked as well, and it fetches nothing. It checks:

  links    every relative link, inline or reference-style, resolves inside
           the repository, a `#anchor` names a heading of the target
           Markdown file, and a reference link has a definition (the scanner
           and the rules of scripts/check-doc-links.py)
  hosts    no internal host name: a URL whose host is a single label (other
           than localhost), or any name under .internal, .local, .lan, .corp,
           .intranet, .localdomain or .home.arpa
  IPs      no IPv4 address literal, except the documentation ranges of
           RFC 5737 (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24). A
           number after a section sign (§3.2.6.3) is a section, not an
           address.
  paths    no /home/ path

The host, IP and path rules read every line, fenced code included. A finding
prints the path, the line and the rule, never the matched text, and the
script exits 1. ROADMAP.md and README.md must exist; an agent guide that
is absent is no error.

With --files it applies the host, IP and path rules, and no link rule, to the
files named, and prints nothing when they pass. It exits 1 on a finding, and 2
on a usage error or a file it cannot read.
"""

import importlib.util
import ipaddress
import os
import re
import sys

sys.dont_write_bytecode = True  # the import below leaves no __pycache__ in the tree
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("check_doc_links", os.path.join(HERE, "check-doc-links.py"))
links = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(links)

URL_HOST = re.compile(r"\b[a-zA-Z][a-zA-Z0-9+.-]*://(?:[^/\s@]*@)?([^/\s:?#)\]>\"']+)")
INTERNAL_SUFFIX = re.compile(
    r"(?<![\w.-])(?:[A-Za-z0-9-]+\.)+(?:internal|local|lan|corp|intranet|localdomain|home\.arpa)(?![\w-])",
    re.IGNORECASE)
IPV4 = re.compile(r"(?<![\w.§])(?<!§ )(\d{1,3}(?:\.\d{1,3}){3})(?![\w.]*\d)")
HOME = re.compile(r"(?<![\w.~-])/home/")
DOC_NETS = [ipaddress.ip_network(n) for n in ("192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24")]

# Checked where the tree has them.
AGENT_GUIDES = ("AGENTS.md", "CLAUDE.md")


def files(root):
    found = ["README.md", "ROADMAP.md"]
    found += [n for n in AGENT_GUIDES if os.path.isfile(os.path.join(root, n))]
    docs = os.path.join(root, "docs")
    for dirpath, dirnames, filenames in os.walk(docs):
        dirnames.sort()
        for f in sorted(filenames):
            if f.endswith(".md"):
                found.append(os.path.relpath(os.path.join(dirpath, f), root))
    return found


def hygiene(line):
    """The rules a line breaks: internal host, IP literal, /home path."""
    rules = []
    for m in URL_HOST.finditer(line):
        host = m.group(1).rstrip(".").lower()
        if "." not in host and host != "localhost" and not host.startswith("["):
            rules.append("a URL names an internal (single-label) host")
            break
    if INTERNAL_SUFFIX.search(line):
        rules.append("an internal host name")
    for m in IPV4.finditer(line):
        try:
            addr = ipaddress.ip_address(m.group(1))
        except ValueError:
            continue  # not an address (an octet over 255): a version or a number
        if not any(addr in n for n in DOC_NETS):
            rules.append("an IP address (use RFC 5737's documentation ranges)")
            break
    if HOME.search(line):
        rules.append("a /home path")
    return rules


def check_files(paths):
    """--files: the hygiene rules on the files named. Returns the exit code."""
    if not paths:
        print("usage: docs-check.py --files FILE...", file=sys.stderr)
        return 2
    rc = 0
    for path in paths:
        try:
            with open(path, encoding="utf-8") as fh:
                lines = fh.readlines()
        except (OSError, UnicodeDecodeError) as e:
            reason = "not UTF-8" if isinstance(e, UnicodeDecodeError) else e.strerror or str(e)
            print(f"{path}: cannot read: {reason}", file=sys.stderr)
            rc = 2
            continue
        for lineno, line in enumerate(lines, 1):
            for rule in hygiene(line):
                print(f"{path}:{lineno}: {rule}")
                rc = rc or 1
    return rc


def main():
    if sys.argv[1:2] == ["--files"]:
        return check_files(sys.argv[2:])
    root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else ".")
    bad = 0
    checked = files(root)
    for rel in checked:
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            print(f"{rel}: missing")
            bad = 1
            continue
        found = []
        with open(path, encoding="utf-8") as fh:
            for lineno, line in enumerate(fh, 1):
                found += [(lineno, rule) for rule in hygiene(line)]
        found += links.findings(root, path)
        for lineno, rule in sorted(found, key=lambda f: f[0]):
            print(f"{rel}:{lineno}: {rule}")
            bad = 1
    if bad:
        return 1
    print(f"docs-check: OK ({len(checked)} Markdown files: docs/, ROADMAP.md, README.md, agent guides)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
