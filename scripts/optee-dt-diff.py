#!/usr/bin/env python3
"""optee-dt-diff: which OP-TEE settings differ between two builds?

usage: optee-dt-diff.py BEFORE AFTER

BEFORE and AFTER are two generated OP-TEE configurations (conf.mk): one
NAME=value line per setting; blank lines and lines starting with # are
ignored, and the last line of a name counts, as make reads it. The script
compares them and prints one line per setting that differs, by name:

  CHANGED <name>: <before> -> <after>
  LOST <name>=<value>     set in BEFORE only
  ADDED <name>=<value>    set in AFTER only

then SUMMARY optee-dt-diff: <n> changed, <n> lost, <n> added. A setting that
is n in one file and absent from the other is listed too: the script does not
judge which differences matter.

Exit 0 when both files were read and compared, whatever differs; 2 on a usage
error, or a file that cannot be read, holds no setting or holds a line that is
not a setting. Documented in docs/ftpm/measured-boot.md.
"""

import re
import sys

SETTING = re.compile(r"([A-Za-z_][A-Za-z0-9_-]*)=(.*)")


class InputError(Exception):
    """A configuration this script cannot read."""


def read_conf(path):
    """The settings of the conf.mk at path, name to value."""
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError) as e:
        raise InputError(f"{path}: cannot read it: {e}") from e
    settings = {}
    for number, line in enumerate(lines, 1):
        if not line.strip() or line.startswith("#"):
            continue
        m = SETTING.fullmatch(line)
        if not m:
            raise InputError(f"{path}:{number}: not NAME=value: {line}")
        settings[m.group(1)] = m.group(2).strip()
    if not settings:
        raise InputError(f"{path}: no setting in it")
    return settings


def differences(before, after):
    """The output lines, and the number of changed, lost and added settings."""
    lines = []
    changed = lost = added = 0
    for name in sorted(before.keys() | after.keys()):
        if name not in after:
            lost += 1
            lines.append(f"LOST {name}={before[name]}")
        elif name not in before:
            added += 1
            lines.append(f"ADDED {name}={after[name]}")
        elif before[name] != after[name]:
            changed += 1
            lines.append(f"CHANGED {name}: {before[name]} -> {after[name]}")
    return lines, changed, lost, added


def main(argv):
    if len(argv) == 2 and argv[1] in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    if len(argv) != 3:
        print("usage: optee-dt-diff.py BEFORE AFTER", file=sys.stderr)
        return 2
    try:
        before, after = read_conf(argv[1]), read_conf(argv[2])
    except InputError as e:
        print(f"optee-dt-diff: {e}", file=sys.stderr)
        return 2
    lines, changed, lost, added = differences(before, after)
    for line in lines:
        print(line)
    print(f"SUMMARY optee-dt-diff: {changed} changed, {lost} lost, {added} added")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
