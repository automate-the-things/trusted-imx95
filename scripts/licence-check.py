#!/usr/bin/env python3
"""scripts/licence-check.py: every dependency has a licence that docs/licence-allowlist allows.

Runs scripts/licence-inventory.py on the tree and compares each entry with the
list. What cannot be read or is not on the list fails. Offline, standard library
only. docs/sbom/README.md.

Usage: licence-check.py [<tree root>]
Exit 0: every entry is allowed. Exit 1: each entry that is not, sorted, on standard output (name, version,
licence, scope, source and reason, separated by tabs), and every other error on standard error. Exit 2: usage.
"""

import os
import re
import subprocess
import sys
from typing import NamedTuple

ALLOWLIST = "docs/licence-allowlist"
INVENTORY = "licence-inventory.py"
OPERATORS = ("AND", "OR", "WITH")
# These stand for a missing licence. Neither an allow line nor an exception admits them.
NO_LICENCE = ("NONE", "NOASSERTION", "CLOSED", "UNREAD", "pending")
IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]*\+?")
TOKEN = re.compile(r"[()]|[^\s()]+")
EXCEPT_FIELDS = ("dependency", "licence expression", "scope", "where linked", "approval", "reason")


class Entry(NamedTuple):
    """One line of the inventory."""

    name: str
    version: str
    licence: str
    scope: str
    source: str
    artifact: str


class Allowlist(NamedTuple):
    """The allowed identifiers, and the line number of each exception by (dependency, expression)."""

    allowed: set
    exceptions: dict


def parse_expression(text):
    """Every identifier of an SPDX expression, in order; ValueError when the text is not one."""
    identifiers = []
    depth = 0
    # The token before this one: "" at the start, an operator, a parenthesis, "id" or "exception".
    before = ""
    for token in TOKEN.findall(text):
        operand = before in ("id", "exception", ")")
        if token == "(":
            if operand or before == "WITH":
                raise ValueError("a parenthesis is out of place")
            depth += 1
            before = token
        elif token == ")":
            if not operand or depth == 0:
                raise ValueError("a parenthesis is out of place")
            depth -= 1
            before = token
        elif token in OPERATORS:
            if not operand or (token == "WITH" and before != "id"):
                raise ValueError(f"{token} is out of place")
            before = token
        elif operand or not IDENTIFIER.fullmatch(token):
            raise ValueError(f"{token!r} is out of place")
        else:
            identifiers.append(token)
            before = "exception" if before == "WITH" else "id"
    if depth or before not in ("id", "exception", ")"):
        raise ValueError("the expression is not complete")
    return identifiers


def allow_error(fields):
    """What is wrong with the fields of an allow line, or an empty text."""
    if len(fields) != 2:
        return "an allow line is the word, one space and one identifier"
    if fields[1] in NO_LICENCE:
        return f"{fields[1]} stands for a missing licence and cannot be allowed"
    if fields[1] in OPERATORS or not IDENTIFIER.fullmatch(fields[1]):
        return f"{fields[1]!r} is not a licence identifier"
    return ""


def except_error(fields):
    """What is wrong with the fields of an except line, or an empty text."""
    if len(fields) != len(EXCEPT_FIELDS) + 1:
        return f"an except line has {len(EXCEPT_FIELDS)} fields after the word, separated by tabs, not {len(fields) - 1}"
    empty = [name for name, field in zip(EXCEPT_FIELDS, fields[1:]) if not field.strip()]
    if empty:
        return f"empty field: {', '.join(empty)}"
    try:
        words = [word for word in parse_expression(fields[2]) if word in NO_LICENCE]
    except ValueError as err:
        return f"the licence expression does not parse: {err}"
    return f"{words[0]} stands for a missing licence and cannot be excepted" if words else ""


def read_allowlist(path):
    """The allowlist, and its errors with their line numbers. The allowlist is None when the file cannot be read."""
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
    except (OSError, UnicodeDecodeError) as err:
        return None, [f"{ALLOWLIST}: cannot be read: {getattr(err, 'strerror', None) or err}"]
    allowlist, errors = Allowlist(set(), {}), []
    for number, line in enumerate(lines, 1):
        if not line.strip() or line.startswith("#"):
            continue
        word = re.split(r"\s", line)[0]
        if word == "allow":
            fields = line.split(" ")
            error = allow_error(fields)
            if not error and fields[1] in allowlist.allowed:
                error = "duplicate line"
            if not error:
                allowlist.allowed.add(fields[1])
        elif word == "except":
            fields = line.split("\t")
            error = except_error(fields)
            if not error and tuple(fields[1:3]) in allowlist.exceptions:
                error = "duplicate line"
            if not error:
                allowlist.exceptions[tuple(fields[1:3])] = number
        else:
            error = f"unknown word {word!r}"
        if error:
            errors.append(f"{ALLOWLIST} line {number}: {error}")
    return allowlist, errors


def judge(entry, allowlist):
    """Why the entry fails, or an empty text when it passes."""
    if not entry.licence.strip():
        return "empty licence"
    if entry.licence == "pending":
        return "pending: the inventory cannot read this source yet"
    try:
        identifiers = parse_expression(entry.licence)
    except ValueError as err:
        return f"the licence expression does not parse: {err}"
    words = [word for word in dict.fromkeys(identifiers) if word in NO_LICENCE]
    if words:
        return f"{', '.join(words)}: no licence is known"
    unlisted = [name for name in dict.fromkeys(identifiers) if name not in allowlist.allowed]
    if unlisted and (entry.name, entry.licence) not in allowlist.exceptions:
        return f"not on the allowlist: {', '.join(unlisted)}"
    return ""


def read_inventory(root):
    """The entries that the inventory program prints for the tree, and the errors."""
    program = os.path.join(os.path.dirname(os.path.abspath(__file__)), INVENTORY)
    result = subprocess.run([sys.executable, program, root], capture_output=True, check=False)
    output = result.stdout.decode("utf-8", "replace")
    errors = result.stderr.decode("utf-8", "replace").splitlines()
    if result.returncode != 0:
        return [], errors + [f"{INVENTORY} failed with exit code {result.returncode}"]
    if not output.strip():
        return [], errors + [f"{INVENTORY} printed no entry"]
    entries = []
    for line in output.removesuffix("\n").split("\n"):
        fields = line.split("\t")
        if len(fields) == len(Entry._fields):
            entries.append(Entry(*fields))
        else:
            errors.append(f"{INVENTORY} printed a line with {len(fields)} fields, not {len(Entry._fields)}: {line!r}")
    return entries, errors


def main(argv):
    """The command line."""
    if len(argv) > 2 or (len(argv) == 2 and (not argv[1] or argv[1].startswith("-"))):
        print("usage: licence-check.py [<tree root>]", file=sys.stderr)
        return 2
    root = argv[1] if len(argv) == 2 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    allowlist, errors = read_allowlist(os.path.join(root, ALLOWLIST))
    entries, inventory_errors = read_inventory(root)
    errors += inventory_errors
    # A base image or an archive of tools has no single licence, so it is not compared.
    compared = [entry for entry in entries if entry.scope != "environment"]
    failures = []
    if allowlist is not None and entries:
        failures = [(entry, reason) for entry in compared if (reason := judge(entry, allowlist))]
        present = {(entry.name, entry.licence) for entry in compared}
        for (name, licence), number in allowlist.exceptions.items():
            if (name, licence) not in present:
                errors.append(f"{ALLOWLIST} line {number}: the exception of {name} ({licence}) matches no entry")
    for line in sorted("\t".join((*entry[:5], reason)) for entry, reason in failures):
        print(line)
    sys.stdout.flush()
    for error in errors:
        print(f"licence-check: {error}", file=sys.stderr)
    if failures or errors:
        print(f"licence-check: FAIL ({len(failures)} of {len(compared)} entries, {len(errors)} errors)", file=sys.stderr)
        return 1
    print(f"licence-check: OK ({len(compared)} entries)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
