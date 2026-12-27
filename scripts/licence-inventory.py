#!/usr/bin/env python3
"""scripts/licence-inventory.py: every dependency the tree resolves, with its licence.

Prints one sorted line per dependency: name, version, licence expression, scope,
source files and the artifact it is linked into, separated by tabs. The pins and
their licences come from scripts/pin-licences.py, the own recipes from their
LICENSE line. It compares nothing with a policy. Offline, standard library only.
docs/sbom/README.md.

Usage: licence-inventory.py [<tree root>]
Exit 0: the list. Exit 1: each error, on standard error, and no list. Exit 2: usage.
"""

import glob
import importlib.util
import os
import re
import sys
from typing import NamedTuple

# Loading the neighbour writes no __pycache__ into the tree.
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    "pin_licences", os.path.join(os.path.dirname(os.path.abspath(__file__)), "pin-licences.py")
)
pin_licences = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pin_licences)

RECIPES = "platform-image/recipes-*/**/*.bb"
LINUX_IMAGE = "Linux image"
# These recipes only assemble an image from packages and install no code of their own.
IMAGE_RECIPES = (
    "platform-image/recipes-core/images/trusted-imx95-image.bb",
    "platform-image/recipes-core/images/trusted-imx95-image-debug.bb",
)
# This recipe installs nothing in an image: optee-os links what it deploys into its own binary.
OTHER_ARTIFACTS = {"platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb": "OP-TEE BL32"}
# The recipe that is listed through its pin, and the key of that pin.
PINNED_RECIPE = pin_licences.XKMSD
PINNED_KEY = f"{PINNED_RECIPE}:SRCREV"
# Any assignment to LICENSE, also one for a single package or with an operator such as :append.
LICENSE = re.compile(r"LICENSE(?::[^\s=]+)?\s*(?:\?\?|[?:+.])?=\s*(.*?)\s*")
# BitBake skips the task for any value of the flag that is not empty.
NO_INSTALL = re.compile(r"do_install\[noexec\]\s*(?:\?\?|[?:+.])?=")
QUOTED = re.compile(r"\"([^\"]*)\"|'([^']*)'")

# The licence column of a source that the inventory cannot read yet.
PENDING = "pending"


class Entry(NamedTuple):
    """One line of the inventory."""

    name: str
    version: str
    licence: str
    scope: str
    source: str
    artifact: str


PENDING_ENTRIES = (
    Entry("Go modules and Go runtime of xkmsd", "-", PENDING, "shipped", PINNED_RECIPE, LINUX_IMAGE),
    Entry("packages of the Linux images", "-", PENDING, "shipped", pin_licences.MANIFEST, LINUX_IMAGE),
)


class InventoryError(Exception):
    """The inventory is incomplete; errors holds every reason."""

    def __init__(self, errors):
        super().__init__("; ".join(errors))
        self.errors = errors


def pin_entries(root):
    """The entries of the pins, the licence of the pinned recipe's row, and the errors."""
    pins = pin_licences.read_pins(root)
    rows, errors = pin_licences.read_rows(os.path.join(root, pin_licences.TABLE))
    errors = pins.errors + errors + pin_licences.join(pins.values, rows)
    entries = [
        Entry(row["component"], row["value"], row["licence"], row["scope"], key.partition(":")[0], row["artifact"])
        for key, row in rows.items()
        if row
    ]
    return entries, (rows.get(PINNED_KEY) or {}).get("licence"), errors


def recipe_licence(lines):
    """The licence that the lines of a recipe state, and what is wrong with it."""
    values = [match[1] for line in lines if (match := LICENSE.fullmatch(line))]
    if len(values) != 1:
        return "", "LICENSE is set more than once" if values else "no LICENSE line"
    quoted = QUOTED.fullmatch(values[0])
    licence = (quoted[1] or quoted[2] or "").strip() if quoted else ""
    if not pin_licences.EXPRESSION.fullmatch(licence):
        return "", f"LICENSE is not an SPDX expression: {values[0]}"
    return licence, ""


def recipe_entries(root, pinned_licence):
    """The entries of the own recipes, and the errors."""
    entries, errors = [], []
    recipes = sorted(glob.glob(RECIPES, root_dir=root, recursive=True))
    for source in recipes:
        if source in IMAGE_RECIPES:
            continue
        try:
            with open(os.path.join(root, source), encoding="utf-8") as handle:
                lines = handle.read().splitlines()
        except (OSError, UnicodeDecodeError) as err:
            errors.append(f"{source}: cannot be read: {getattr(err, 'strerror', None) or err}")
            continue
        if source not in OTHER_ARTIFACTS and any(NO_INSTALL.match(line) for line in lines):
            errors.append(f"{source}: sets do_install[noexec], and OTHER_ARTIFACTS does not name its artifact")
        licence, error = recipe_licence(lines)
        if error:
            errors.append(f"{source}: {error}")
        elif source == PINNED_RECIPE:
            if pinned_licence is not None and licence != pinned_licence:
                errors.append(f"{source}: LICENSE is {licence}, but the row {PINNED_KEY} says {pinned_licence}")
        else:
            name, _, version = os.path.basename(source)[: -len(".bb")].partition("_")
            artifact = OTHER_ARTIFACTS.get(source, LINUX_IMAGE)
            entries.append(Entry(name, version or "-", licence, "shipped", source, artifact))
    if not entries and not errors:
        errors.append(f"{RECIPES}: yields no entry")
    for source in (*IMAGE_RECIPES, *OTHER_ARTIFACTS):
        if source not in recipes:
            errors.append(f"{source}: named in licence-inventory.py, but there is no such recipe")
    return entries, errors


def merge(entries):
    """Equal entries of several source files as one entry that names each file."""
    sources = {}
    for entry in entries:
        sources.setdefault(entry._replace(source=""), set()).add(entry.source)
    return sorted(entry._replace(source=",".join(sorted(files))) for entry, files in sources.items())


def inventory(root):
    """Every resolved dependency of the tree as a sorted list of Entry; InventoryError when one is missing."""
    entries, pinned_licence, errors = pin_entries(root)
    recipes, recipe_errors = recipe_entries(root, pinned_licence)
    entries += recipes
    errors += recipe_errors
    for entry in entries:
        if not entry.licence or (entry.licence == "-" and entry.scope != "environment"):
            error = f"{entry.source}: {entry.name} has no licence"
            errors.append(error)
    if errors:
        raise InventoryError(errors)
    return merge(entries + list(PENDING_ENTRIES))


def main(argv):
    """The command line."""
    if len(argv) > 2 or (len(argv) == 2 and (not argv[1] or argv[1].startswith("-"))):
        print("usage: licence-inventory.py [<tree root>]", file=sys.stderr)
        return 2
    root = argv[1] if len(argv) == 2 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    try:
        entries = inventory(root)
    except InventoryError as err:
        for error in err.errors:
            print(f"licence-inventory: {error}", file=sys.stderr)
        return 1
    # Sorted as the printed lines, so that the order is that of sort in the C locale.
    for line in sorted("\t".join(entry) for entry in entries):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
