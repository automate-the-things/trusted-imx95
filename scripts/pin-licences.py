#!/usr/bin/env python3
"""scripts/pin-licences.py: every pinned dependency has one reviewed licence row.

Reads the pins from the lock files, the requirements files, the tool pins, the
Dockerfile, the workflows, the xkmsd recipe and the build host script, and joins
them with sbom/pin-licences.txt.
Offline, standard library only. docs/sbom/README.md.

Usage: pin-licences.py --check | --list [<tree root>]
Exit 0: every pin has its row. Exit 1: each error, on standard error. Exit 2: usage.
"""

import os
import re
import sys

TABLE = "sbom/pin-licences.txt"
DOCKERFILE = "build/docker/devcontainer/Dockerfile"
TOOL_PINS = "scripts/tool-pins.sh"
WORKFLOWS = ".github/workflows"
MANIFEST = "platform-image/manifest.lock"
REQUIREMENTS = ("scripts/ahab/requirements.txt", "scripts/ahab/build-requirements.txt")
XKMSD = "platform-image/recipes-security/xkmsd/xkmsd_git.bb"
HOSTTOOLS = "scripts/platform-image-hosttools.sh"

FIELDS = ("key", "component", "value", "licence", "path", "scope", "artifact")
SCOPES = ("shipped", "build", "test", "environment")
UNREAD = "UNREAD"
NOASSERTION = "NOASSERTION"

# LOCKS: for each lock file the keys that are a pin, each with the keys whose
# values complete it, and the keys that are no pin of their own: they describe
# a pin or set an option. A key in neither list is an error.
LOCKS = {
    "boot-container/inputs.lock": (
        {
            "meta_imx_commit": (),
            "uboot_commit": (),
            "ele_version": ("ele_container_sha256",),
            "m7_commit": ("m7_sha256",),
        },
        "m7_repo uboot_repo uboot_branch uboot_archive_url uboot_archive_sha256 ele_installer_url ele_installer_sha256",
    ),
    "secure-world/bsp.lock": (
        {
            "MANIFEST_COMMIT": (),
            "META_IMX_COMMIT": (),
            "TFA_COMMIT": (),
            "OPTEE_COMMIT": (),
            "FTPM_COMMIT": (),
            "MSTPM_COMMIT": (),
            "TOOLCHAIN_VERSION": ("TOOLCHAIN_SHA256",),
        },
        "LF_RELEASE MANIFEST_REPO META_IMX_REPO TFA_REPO TFA_TAG TFA_PLAT OPTEE_REPO OPTEE_PLATFORM "
        "BL32_BASE BL32_SIZE BL31_BASE BL31_SIZE SM_SECURE_BASE SM_SECURE_END FTPM_REPO MSTPM_REPO TOOLCHAIN_URL",
    ),
    "system-manager/sm.lock": (
        {"sm_commit": (), "toolchain_version": ("toolchain_sha256",)},
        "sm_repo sm_tag sm_config sm_config_file sm_config_sha256 sm_patch_sha256 sm_patched_config_sha256 "
        "sm_monitor_mode toolchain_url",
    ),
    "secure-key-handling/ele-lib.lock": (
        {"ELE_COMMIT": ()},
        "ELE_REPO ELE_BRANCH ELE_ARCHIVE_SHA256 ELE_PLAT TOOLCHAIN_LOCK",
    ),
    MANIFEST: (
        {"manifest_commit": (), "kernel_commit": ()},
        "manifest_repo manifest_tag manifest_file machine kernel_repo kernel_ref kernel_defconfig",
    ),
}
# PARTS: what a pin brings into the firmware that has no pin of its own. Each part needs its row too.
PARTS = {
    f"{MANIFEST}:layer_meta_imx_commit": (
        "imx-oei",
        "lpddr5_dmem_qb_v202409.bin",
        "lpddr5_dmem_v202409.bin",
        "lpddr5_imem_qb_v202409.bin",
        "lpddr5_imem_v202409.bin",
    ),
    "system-manager/sm.lock:toolchain_version": ("libgcc", "newlib"),
}
REPEATABLE = {"m7_sha256", "ele_container_sha256"}
# OPTIONAL: a pin the lock may lack, but only together with the keys that complete it.
OPTIONAL = {"m7_commit"}

# NAMED: for each file that is no list of pins, its pins with the assignments that make up the value.
NAMED = {
    XKMSD: {
        "SRCREV": ("XKMS_TAG", "SRCREV"),
        "XKMS_GO_VERSION": ("XKMS_GO_VERSION", "SRC_URI[go.sha256sum]"),
    },
    HOSTTOOLS: {"version": ("version", "sha256")},
}
# The assignments whose value must be a digest or a commit.
HEX_VALUE = {
    "SRCREV": re.compile(r"[0-9a-f]{40}"),
    "SRC_URI[go.sha256sum]": re.compile(r"[0-9a-f]{64}"),
    "sha256": re.compile(r"[0-9a-f]{64}"),
}
SHELL_DEFAULT = re.compile(r"\$\{\w+:-([^{}]*)\}")

# Tool pins that are no pin here: the base images are read from the Dockerfile,
# the snapshot is a date and the last two are lists of tool names.
TOOL_NO_PIN = {"ALPINE_VERSION", "SW_PYTHON_VERSION", "SW_DEBIAN_SNAPSHOT", "PINNED_TOOLS", "SOURCE_TOOLS"}
TOOL_SUFFIX = re.compile(r"(.+)_(REPO|URL|SHA256|HOLD|DIGEST|COMMIT|SUM)")
LAYER_SUFFIX = re.compile(r"(layer_.+)_(repo|path|ref)")
ASSIGN = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)")
WHEEL = re.compile(r"([A-Za-z0-9][A-Za-z0-9._-]*)==([^@\s]+)@sha256:([0-9a-f]{64})")
REQUIREMENT = re.compile(r"([A-Za-z0-9][A-Za-z0-9._-]*)==([^\s;\\]+)(?:\s*;[^\\]*)?\s*\\?")
HASH_LINE = re.compile(r"\s+--hash=sha256:[0-9a-f]{64}\s*\\?")
USES = re.compile(r"\s*(?:-\s+)?uses:\s*([^\s#]+)\s*(?:#.*)?")
IMAGE_ARG = re.compile(r"ARG\s+(\w+_IMAGE)=(\S+)\s*", re.IGNORECASE)
FROM = re.compile(r"FROM\s+(?:--\S+\s+)*(\S+)(?:\s+AS\s+(\S+))?\s*", re.IGNORECASE)
EXPRESSION = re.compile(r"[A-Za-z0-9.+() -]+")

# BitBake: an assignment, the start of a shell or python function, and the start of a python def.
RECIPE_ASSIGN = re.compile(
    r"(?:export\s+)?(?P<var>[A-Za-z0-9_${}/.+~-]+?)(?P<override>(?::[A-Za-z0-9_${}/.+~-]+)*)"
    r"(?:\[(?P<flag>[^\]]+)\])?\s*(?P<operator>\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)\s*(?P<value>.*)"
)
RECIPE_FUNCTION = re.compile(r"(?:(?:python|fakeroot)\s+)*[A-Za-z0-9_${}.:+-]*\s*\(\s*\)\s*\{")
RECIPE_DEF = re.compile(r"def\s+\w+.*:")
RECIPE_UNSET = re.compile(r"unset\s+(\S+)")


def recipe_statements(lines):
    """The logical lines of a recipe, without comments and without the bodies of functions."""
    statements, buffer, function, define = [], "", False, False
    for line in (raw.rstrip() for raw in lines):
        if function:
            function = line != "}"
            continue
        if define and (not line or line[0] in " \t#"):
            continue
        define = False
        buffer += line.removesuffix("\\")
        if line.endswith("\\"):
            continue
        line, buffer = buffer, ""
        if RECIPE_FUNCTION.fullmatch(line):
            function = True
        elif RECIPE_DEF.fullmatch(line):
            define = True
        elif line.strip() and not line.lstrip().startswith("#"):
            statements.append(line.strip())
    if buffer.strip():
        statements.append(buffer.strip())
    return statements


def recipe_values(lines, name):
    """The values that a recipe assigns to a variable or to <variable>[<flag>], and the first line that leaves
    the value open: one with an override, an operator other than = and :=, a ${...} name, or an unset."""
    wanted, _, flag = name.rstrip("]").partition("[")
    values, unclear = [], ""
    for line in recipe_statements(lines):
        unset = RECIPE_UNSET.fullmatch(line)
        match = RECIPE_ASSIGN.fullmatch(line)
        if unset:
            target = unset[1]
            variable = re.split(r"[:\[]", target)[0]
            open_value = "${" in variable or (variable == wanted and ("[" not in target or target == name))
        elif match:
            named = match["var"] == wanted and (match["flag"] or "") == flag
            if named:
                values.append(match["value"])
            open_value = "${" in match["var"] or (
                named and (bool(match["override"]) or match["operator"] not in ("=", ":="))
            )
        else:
            continue
        if open_value and not unclear:
            unclear = line
    return values, unclear


class Pins:
    """The pins read so far, and the errors met."""

    def __init__(self, root):
        self.root = root
        self.values = {}
        self.errors = []

    def error(self, source, key, text):
        """Records an error of one key, or of a whole file when key is empty."""
        self.errors.append(f"{source}:{key}: {text}" if key else f"{source}: {text}")

    def add(self, source, key, value):
        """Records one pin."""
        name = f"{source}:{key}"
        if not value.strip():
            self.error(source, key, "the pin has no value")
        elif name in self.values:
            self.error(source, key, "pinned twice")
        else:
            self.values[name] = value

    def lines(self, source):
        """The numbered lines of a source file; an error and none when unreadable."""
        try:
            with open(os.path.join(self.root, source), encoding="utf-8") as handle:
                return list(enumerate(handle.read().splitlines(), 1))
        except (OSError, UnicodeDecodeError) as err:
            self.error(source, "", f"cannot be read: {getattr(err, 'strerror', None) or err}")
            return []


def assignments(pins, source):
    """The KEY=value lines of a file as {key: [values]}; a PYWHEEL line is a key that repeats."""
    found = {}
    for number, line in pins.lines(source):
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        match = ASSIGN.fullmatch(text)
        if not match:
            pins.error(source, "", f"line {number} is not KEY=value")
            continue
        value = match[2].strip()
        if len(value) > 1 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        found.setdefault(match[1], []).append(value)
    return found


def read_lock(pins, source):
    """The pins of one lock file."""
    named, other = LOCKS[source]
    found = assignments(pins, source)
    if not found:
        return
    described = set(other.split())
    joined = {part for parts in named.values() for part in parts}
    for key, values in found.items():
        if source == "secure-world/bsp.lock" and key == "PYWHEEL":
            read_wheels(pins, source, values)
            continue
        if len(values) > 1 and key not in REPEATABLE:
            pins.error(source, key, "set twice")
        layer = LAYER_SUFFIX.fullmatch(key) if source == MANIFEST else None
        if source == MANIFEST and re.fullmatch(r"layer_.+_commit", key):
            pins.add(source, key, values[0])
        elif layer and f"{layer[1]}_commit" in found:
            continue
        elif key not in named and key not in described and key not in joined:
            pins.error(source, key, "unknown key: neither a pin nor a key that describes one")
    for key, parts in named.items():
        if key not in found:
            if key not in OPTIONAL or any(part in found for part in parts):
                pins.error(source, key, "the pin is missing")
            continue
        missing = [part for part in parts if part not in found]
        for part in missing:
            pins.error(source, part, f"missing; it completes the pin {key}")
        if not missing:
            values = sorted(found[key])
            for part in parts:
                values += sorted(found[part])
            pins.add(source, key, " ".join(values))


def read_wheels(pins, source, values):
    """The PYWHEEL lines of a lock file."""
    for value in values:
        match = WHEEL.fullmatch(value)
        if match:
            pins.add(source, f"PYWHEEL {match[1].lower()}", f"{match[2]} {match[3]}")
        else:
            pins.error(source, "PYWHEEL", f"not <name>==<version>@sha256:<digest>: {value}")


def read_requirements(pins, source):
    """One pin per requirement."""
    for number, line in pins.lines(source):
        if not line.strip() or line.lstrip().startswith("#") or HASH_LINE.fullmatch(line):
            continue
        match = REQUIREMENT.fullmatch(line)
        if match:
            pins.add(source, match[1].lower(), match[2])
        else:
            pins.error(source, "", f"line {number} is not <name>==<version> or its hash")


def read_tools(pins):
    """The tools and the raised Go modules: each <NAME>_VERSION, with the commit when there is one."""
    found = assignments(pins, TOOL_PINS)
    for key, values in found.items():
        if len(values) > 1:
            pins.error(TOOL_PINS, key, "set twice")
        if key in TOOL_NO_PIN:
            continue
        if key.endswith("_VERSION"):
            commit = found.get(key[: -len("VERSION")] + "COMMIT", [])
            pins.add(TOOL_PINS, key, " ".join(values[:1] + commit[:1]))
            continue
        match = TOOL_SUFFIX.fullmatch(key)
        if not match or f"{match[1]}_VERSION" not in found:
            pins.error(TOOL_PINS, key, "unknown key: neither a pin nor a key that describes one")


def read_images(pins):
    """The base images: each <NAME>_IMAGE argument, and an image a FROM line names itself."""
    names = set()
    for _, line in pins.lines(DOCKERFILE):
        match = IMAGE_ARG.fullmatch(line)
        if match:
            pins.add(DOCKERFILE, match[1], match[2])
            continue
        match = FROM.fullmatch(line)
        if not match:
            continue
        image, stage = match[1], match[2]
        variable = re.fullmatch(r"\$\{?(\w+)\}?", image)
        if variable:
            if f"{DOCKERFILE}:{variable[1]}" not in pins.values:
                pins.error(DOCKERFILE, variable[1], "a FROM line uses it, and no ARG line pins it")
        elif image not in names and image != "scratch":
            pins.add(DOCKERFILE, f"FROM {re.split('[:@]', image)[0]}", image)
        if stage:
            names.add(stage)


def read_actions(pins):
    """The remote actions, one pin per action over all workflows."""
    try:
        names = sorted(n for n in os.listdir(os.path.join(pins.root, WORKFLOWS)) if n.endswith((".yml", ".yaml")))
    except OSError as err:
        pins.error(WORKFLOWS, "", f"cannot be read: {err.strerror}")
        return
    seen = {}
    for name in names:
        source = f"{WORKFLOWS}/{name}"
        for _, line in pins.lines(source):
            match = USES.fullmatch(line)
            if not match:
                continue
            spec = match[1].strip("'\"")
            if spec.startswith(("./", "docker://")):
                continue
            action, _, ref = spec.partition("@")
            if action not in seen:
                seen[action] = (ref, source)
                pins.add(WORKFLOWS, action, ref)
            elif seen[action][0] != ref:
                pins.error(source, action, f"pinned at {ref}, and at {seen[action][0]} in {seen[action][1]}")


def read_named(pins, source):
    """The pins of a file that is no list of pins: only the assignments NAMED gives are read."""
    lines = pins.lines(source)
    if not lines:
        return
    found = {}
    for name in dict.fromkeys(name for names in NAMED[source].values() for name in names):
        if source.endswith(".bb"):
            values, unclear = recipe_values([line for _, line in lines], name)
        else:
            assign = re.compile(r"\s*(?:(?:export|readonly|local|declare)\s+)?" + re.escape(name) + r"\+?=\s*(.*?)\s*")
            values, unclear = [match[1] for _, line in lines if (match := assign.fullmatch(line))], ""
        if len(values) > 1:
            pins.error(source, name, "set twice")
            continue
        if unclear:
            pins.error(source, name, f"the value cannot be read because of the line: {unclear}")
            continue
        if not values:
            pins.error(source, name, "the assignment is missing")
            continue
        value = values[0].strip("'\"")
        default = SHELL_DEFAULT.fullmatch(value)
        value = default[1] if default else value
        if name in HEX_VALUE and not HEX_VALUE[name].fullmatch(value):
            pins.error(source, name, f"not a full lower-case digest or commit: {value!r}")
        elif not value or re.search(r"[\s$]", value):
            pins.error(source, name, f"not a plain value: {value!r}")
        else:
            found[name] = value
    for key, names in NAMED[source].items():
        if all(name in found for name in names):
            pins.add(source, key, " ".join(found[name] for name in names))


def read_pins(root):
    """Every pin of the tree: a Pins object with {"<source file>:<key>": value} and the errors."""
    pins = Pins(root)
    readers = [(source, lambda s=source: read_lock(pins, s)) for source in LOCKS]
    readers += [(source, lambda s=source: read_requirements(pins, s)) for source in REQUIREMENTS]
    readers += [(source, lambda s=source: read_named(pins, s)) for source in NAMED]
    readers += [
        (TOOL_PINS, lambda: read_tools(pins)),
        (DOCKERFILE, lambda: read_images(pins)),
        (WORKFLOWS, lambda: read_actions(pins)),
    ]
    for source, read in readers:
        pins_before, errors_before = len(pins.values), len(pins.errors)
        read()
        if len(pins.values) == pins_before and len(pins.errors) == errors_before:
            pins.error(source, "", "yields no pin")
    return pins


def row_errors(row):
    """What is wrong with one row's values."""
    licence, path, scope = row["licence"], row["path"], row["scope"]
    if scope not in SCOPES:
        yield f"unknown scope {scope!r}; one of {', '.join(SCOPES)}"
    if not licence:
        yield "empty licence"
    elif licence == "-":
        if scope != "environment":
            yield "licence '-' is for scope environment only"
    elif not EXPRESSION.fullmatch(licence):
        yield f"licence {licence!r} is not an SPDX expression"
    words = re.split(r"[ ()]+", licence)
    if UNREAD in words:
        yield f"licence {UNREAD}: nobody has read the licence of this pin"
    if NOASSERTION in words and licence != NOASSERTION:
        yield f"{NOASSERTION} stands alone, never in an expression"
    if licence == NOASSERTION and path != "-":
        yield f"licence {NOASSERTION} says that the tree has no licence file, so its path is '-'"
    if path == "-" and licence != NOASSERTION and scope != "environment":
        yield f"licence path '-' is for scope environment and for licence {NOASSERTION} only"
    for field in ("component", "value", "path", "artifact"):
        if not row[field].strip():
            yield f"empty {field}"


def read_rows(path):
    """The rows of the table as {key: row}, and the errors."""
    rows, errors = {}, []
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except (OSError, UnicodeDecodeError) as err:
        return rows, [f"{TABLE}: cannot be read: {getattr(err, 'strerror', None) or err}"]
    for number, line in enumerate(lines, 1):
        if not line.strip() or line.startswith("#"):
            continue
        fields = line.split("\t")
        key = fields[0]
        where = f"{key}: {TABLE} line {number}"
        if key in rows:
            errors.append(f"{where}: duplicate row")
            continue
        # A bad row still counts as the pin's row, so that one mistake gives one error.
        rows[key] = dict(zip(FIELDS, fields)) if len(fields) == len(FIELDS) else None
        if rows[key] is None:
            errors.append(f"{where}: {len(fields)} fields, not {len(FIELDS)}")
        else:
            errors += [f"{where}: {text}" for text in row_errors(rows[key])]
    if not rows:
        errors.append(f"{TABLE}: holds no row")
    return rows, errors


def join(pins, rows):
    """The errors between the pins, with their parts, and the rows."""
    wanted = dict(pins)
    for pin, parts in PARTS.items():
        if pin in pins:
            wanted.update({f"{pin}#{part}": pins[pin] for part in parts})
    errors = [f"{key}: pinned at {wanted[key]}, but has no row in {TABLE}" for key in wanted if key not in rows]
    for key, row in rows.items():
        if key.partition("#")[0] not in pins:
            errors.append(f"{key}: {TABLE} has a row, but the tree has no such pin")
        elif key not in wanted:
            errors.append(f"{key}: {TABLE} has a row, but PARTS in the script names no such part")
        elif row and row["value"] != wanted[key]:
            errors.append(f"{key}: pinned at {wanted[key]}, but its licence was read at {row['value']}")
    return errors


def main(argv):
    """The command line."""
    if len(argv) not in (2, 3) or argv[1] not in ("--check", "--list"):
        print("usage: pin-licences.py --check | --list [<tree root>]", file=sys.stderr)
        return 2
    root = argv[2] if len(argv) == 3 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    pins = read_pins(root)
    rows, errors = read_rows(os.path.join(root, TABLE))
    errors = pins.errors + errors + join(pins.values, rows)
    if errors:
        for error in errors:
            print(f"pin-licences: {error}", file=sys.stderr)
        return 1
    if argv[1] == "--list":
        for key in sorted(rows):
            print("\t".join(rows[key][field] for field in FIELDS))
    else:
        print(f"pin-licences: OK ({len(pins.values)} pins, {len(rows)} rows)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
