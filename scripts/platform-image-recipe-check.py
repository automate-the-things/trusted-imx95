#!/usr/bin/env python3
"""platform-image-recipe-check: the layer's own recipes fetch only what they
name, pinned, with a licence (offline; docs/platform-image/recipe-check.md).

Reads the .bb and .bbappend files the BBFILES globs of the layer's
conf/layer.conf select, and the files they require or include from the layer,
as text. It never runs bitbake, never fetches and sets no licence policy.

Checks, one output line each, `PASS|FAIL|INFO <check> <file>: <detail>`:
  local-file        every file:// entry is in the recipe's search path
  unused-file       a file under a recipe's files/ or ${BPN}/ that no SRC_URI
                    names (INFO only)
  require           every require resolves (include: INFO when it does not)
  git-pin           git:// entries: protocol=https, a 40-hex SRCREV, no AUTOREV
  archive-checksum  no http://; every https:// archive has a sha256sum
  licence           every .bb has LICENSE and, unless CLOSED, LIC_FILES_CHKSUM
                    with md5= or sha256=; no bbappend changes LICENSE
The last line is `SUMMARY platform-image-recipe-check: PASS|FAIL`.

Exit status: 0 on PASS, 1 on any FAIL, 2 on a usage error or on input the
check cannot read (inline python in a value a rule reads, an :remove of
SRC_URI, a fetcher it does not know); the message names the file:line.
"""

import argparse
import glob
import os
import re
import sys

TOOL = "platform-image-recipe-check"

# require paths that are not in this layer and are known to come from another
# layer of the build (OE-core here). A require of any other missing path fails.
UPSTREAM_REQUIRES = ("recipes-core/images/core-image-minimal.bb",)

# OE-core's FILESPATH bases next to the recipe, in order: meta/classes-global/
# base.bbclass line 75 at the manifest.lock commit (see the doc). The override
# subdirectories base_set_filespath adds are not searched.
FILESPATH_BASES = ("${BP}", "${BPN}", "files")

# OE-core's SPECIAL_PKGSUFFIX (bitbake.conf), pruned from PN to give BPN.
SPECIAL_PKGSUFFIX = ("-native", "-cross", "-initial", "-intermediate",
                     "-crosssdk", "-cross-canadian")

# Variables a rule reads. A conditional override, an :remove or inline python
# on the first group cannot be read; on the second it is reported as INFO.
STRICT_VAR = re.compile(r"^(SRC_URI|SRCREV(_[A-Za-z0-9_-]+)?|FILESEXTRAPATHS)$")
LICENCE_VAR = re.compile(r"^(LICENSE|LIC_FILES_CHKSUM)$")
# The search path local-file builds itself from OE-core's defaults: a recipe
# that sets or unsets it searches elsewhere, which the check does not follow.
FILESPATH_VAR = ("FILESPATH",)
# The directories a layer holds its classes in. A class held in this layer
# is the layer's own text, which the check does not read.
CLASS_DIRS = ("classes-recipe", "classes-global", "classes")
# A python block naming one of these could change what a rule reads.
PY_WATCH = re.compile(r"SRC_URI|SRCREV|LICENSE|LIC_FILES_CHKSUM|FILESEXTRAPATHS|FILESPATH|AUTOREV")

ASSIGN_RE = re.compile(
    r"^(?:export\s+)?(?P<var>[A-Za-z0-9_${}/.+-]+?)"
    r"(?P<ovr>(?::[A-Za-z0-9_${}-]+)*)"
    r"(?:\[(?P<flag>[^\]]+)\])?"
    r"\s*(?P<op>\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)\s*"
    r"(?P<q>[\"'])(?P<val>.*)(?P=q)\s*$")
FUNC_RE = re.compile(r"^(?P<kw>(?:(?:python|fakeroot)\s+)*)(?P<name>[A-Za-z0-9_${}.:+-]*)\s*\(\s*\)\s*\{\s*$")
DEF_RE = re.compile(r"^def\s+(?P<name>\w+)\s*\(")
# DataSmart calls that change the recipe's data. In python a rule cannot read
# (a function, a def, inline ${@...}) each one must name its variable as one
# plain string literal, recorded in Recipe.py_writes; any other form (a
# computed name, an alias of the method) stops the check.
PY_WRITE = re.compile(r"\b(setVar|setVarFlag|setVarFlags|appendVar|appendVarFlag|prependVar|"
                      r"prependVarFlag|delVar|delVarFlag|delVarFlags|renameVar|expandVarref)\b")
PY_WRITE_LITERAL = re.compile(r"\s*\(\s*(?P<q>[\"'])(?P<var>[A-Za-z0-9_-]+)(?::[A-Za-z0-9_:-]+)?(?P=q)\s*[,)]")
# Python that reaches the data, or other code, by a name built at run time.
PY_DYNAMIC = re.compile(r"\b(getattr|setattr|delattr|exec|eval|compile|__import__|importlib|globals|locals|"
                        r"vars|exec_flat_python_func|better_exec|better_eval)\b|\b__\w+__\b|\.dict\b")
PY_IMPORT = re.compile(r"^\s*(?:from\s+(?P<from>[\w.]+)\s+import\b|import\s+(?P<names>[\w., \t]+))", re.M)
DIRECTIVE_RE = re.compile(
    r"^(inherit|inherit_defer|addtask|deltask|addhandler|EXPORT_FUNCTIONS|export|addpylib)\b")
# The most files one recipe may load through require/include: a chain that
# includes each file twice grows as 2^depth, and the check stops (exit 2).
MAX_LOADS = 512
REQUIRE_RE = re.compile(r"^(require|include|include_all)\s+(\S.*?)\s*$")
UNSET_RE = re.compile(r"^unset\s+(\S+)\s*$")
# An unset operand: a variable, or one of its flags (bitbake/lib/bb/parse/
# parse_py/ConfHandler.py, __unset_regexp__ and __unset_flag_regexp__). A
# name holding ${...} or an override does not match: it cannot be read.
UNSET_TARGET_RE = re.compile(r"^(?P<var>[A-Za-z0-9_/.+~-]+)(?:\[(?P<flag>[A-Za-z0-9_.+-]+)\])?$")
VAR_REF = re.compile(r"\$\{([A-Za-z0-9_+.:-]+)\}")
HEX40 = re.compile(r"^[0-9a-f]{40}$")
HEX64 = re.compile(r"^[0-9a-f]{64}$")
HEX32 = re.compile(r"^[0-9a-f]{32}$")
KNOWN_SCHEMES = ("file", "git", "gitsm", "https", "http")


class Unreadable(Exception):
    """Input the check cannot read; exit 2 naming where."""

    def __init__(self, where, why):
        super().__init__(f"{where}: {why}")
        self.where = where
        self.why = why


class Assign:
    def __init__(self, var, overrides, flag, op, value, where):
        self.var = var
        self.overrides = overrides
        self.flag = flag
        self.op = op
        self.value = value
        self.where = where


class Recipe:
    def __init__(self, path, layer):
        self.path = path
        self.layer = layer
        self.rel = os.path.relpath(path, layer)
        self.is_append = path.endswith(".bbappend")
        base = os.path.basename(path)
        stem = base[:-len(".bbappend")] if self.is_append else base[:-len(".bb")]
        parts = stem.split("_")
        pn = parts[0]
        # bitbake's vars_from_file: name_version; a bbappend's % matches any
        # version, so its PV is unknown. bitbake.conf's PV default is 1.0.
        pv = parts[1] if len(parts) > 1 else "1.0"
        if "%" in pv:
            pv = None
        bpn = pn
        if bpn.startswith("nativesdk-"):
            bpn = bpn[len("nativesdk-"):]
        for suffix in SPECIAL_PKGSUFFIX:
            if bpn.endswith(suffix):
                bpn = bpn[:-len(suffix)]
                break
        self.names = {"PN": pn, "PV": pv, "BPN": bpn}
        self.assigns = []
        self.requires = []  # (kind, path text, where, resolved path or None, from_dir)
        self.upstream = []  # upstream requires (path text, where)
        self.infos = []  # (check, detail)
        self.parsed = []
        self.loads = 0
        self.py_writes = []  # (variable, where, what): literal names python writes

    def where(self, path, line):
        return f"{os.path.relpath(path, self.layer)}:{line}"


def logical_lines(text):
    """Joins backslash continuations; yields (first line number, text)."""
    out = []
    buf = None
    start = 0
    for number, raw in enumerate(text.split("\n"), 1):
        if buf is None:
            buf = ""
            start = number
        if raw.endswith("\\"):
            buf += raw[:-1]
            continue
        buf += raw
        out.append((start, buf))
        buf = None
    if buf is not None:
        out.append((start, buf))
    return out


def read_text(path, where):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except (OSError, UnicodeDecodeError) as exc:
        raise Unreadable(where, f"cannot read {path}: {exc}") from exc


def simple_expand(recipe, text, thisdir):
    """Parse-time expansion of the names bitbake knows while parsing a file."""
    text = text.replace("${THISDIR}", thisdir).replace("${LAYERDIR}", recipe.layer)
    return text


def parse_file(recipe, path, active, where_from=None):
    """Parses one file into the recipe. BitBake evaluates every require or
    include where it stands, a file included twice twice: so does this.
    active is the chain of files being parsed; a file in it again is an
    inclusion loop, which BitBake cannot finish either, and stops the check,
    as does a recipe that loads more than MAX_LOADS files in all."""
    real = os.path.realpath(path)
    if real in active:
        raise Unreadable(where_from or recipe.where(path, 0),
                         f"{os.path.relpath(path, recipe.layer)} includes itself (an include loop)")
    recipe.loads += 1
    if recipe.loads > MAX_LOADS:
        raise Unreadable(where_from or recipe.where(path, 0),
                         f"more than {MAX_LOADS} require/include loads in all; the check reads no more")
    active = active + (real,)
    recipe.parsed.append(path)
    thisdir = os.path.dirname(os.path.abspath(path))
    lines = logical_lines(read_text(path, recipe.where(path, 0)))
    i = 0
    while i < len(lines):
        number, line = lines[i]
        i += 1
        where = recipe.where(path, number)
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        func = FUNC_RE.match(line)
        if func:
            body = []
            while i < len(lines) and lines[i][1].rstrip() != "}":
                body.append(lines[i][1])
                i += 1
            i += 1
            if "python" in func.group("kw").split():
                name = func.group("name") or "()"
                check_python(recipe, "\n".join(body), where, f"python function {name}")
                recipe.infos.append(("parse", f"python function {name} at {where} not read (it names no variable a rule reads)"))
            continue
        if DEF_RE.match(line):
            # A def is a helper any python in the recipe may call: its body
            # gets the same checks as a python function's.
            body = [line]
            while i < len(lines) and (not lines[i][1].strip() or lines[i][1][0] in " \t"):
                body.append(lines[i][1])
                i += 1
            name = DEF_RE.match(line).group("name")
            check_python(recipe, "\n".join(body), where, f"python def {name}")
            recipe.infos.append(("parse", f"python def {name} at {where} not read (it names no variable a rule reads)"))
            continue
        req = REQUIRE_RE.match(stripped)
        if req:
            kind, text = req.group(1), req.group(2)
            if "${@" in text:
                raise Unreadable(where, f"inline python in the {kind} path")
            text = simple_expand(recipe, text, thisdir)
            text = expand(recipe, text, where, "the " + kind + " path")
            resolved = None
            if "${" not in text:
                for base in ([text] if os.path.isabs(text) else [os.path.join(thisdir, text), os.path.join(recipe.layer, text)]):
                    if os.path.isfile(base):
                        resolved = base
                        break
            recipe.requires.append((kind, text, where, resolved))
            if resolved:
                parse_file(recipe, resolved, active, where)
            continue
        unset = UNSET_RE.match(stripped)
        if unset:
            # Applied, as BitBake applies it: unset VAR drops the value and
            # every flag, unset VAR[flag] that flag. What cannot be read
            # (a ${...} name, an override) or would drop a variable a rule
            # reads stops the check.
            target = UNSET_TARGET_RE.match(unset.group(1))
            if target is None:
                raise Unreadable(where, f"unset {unset.group(1)}: the check cannot tell what it removes")
            var, flag = target.group("var"), target.group("flag")
            if flag is None and (STRICT_VAR.match(var) or LICENCE_VAR.match(var) or var in FILESPATH_VAR):
                raise Unreadable(where, f"unset {var}")
            recipe.assigns.append(Assign(var, [], flag, "unset", "", where))
            continue
        m = ASSIGN_RE.match(stripped)
        if m:
            var = m.group("var")
            overrides = [o for o in m.group("ovr").split(":") if o]
            flag = m.group("flag")
            value = m.group("val")
            if "${" in var:
                # BitBake renames such a key when it finalizes the data, so
                # it may set any variable, one a rule reads included.
                raise Unreadable(where, f"{var}: the check cannot tell which variable a ${{...}} name sets")
            strict = STRICT_VAR.match(var)
            if strict and flag is None and overrides not in ([], ["append"], ["prepend"]):
                raise Unreadable(where, f"{var}:{':'.join(overrides)}: the check reads no override or :remove of {var}")
            if strict and flag is not None and overrides:
                raise Unreadable(where, f"{var}:{':'.join(overrides)}[{flag}]: the check reads no flag of an override")
            if (strict or LICENCE_VAR.match(var)) and "${@" in value:
                raise Unreadable(where, f"inline python ${{@...}} in {var}")
            if "${@" in value:
                check_python(recipe, value, where, f"inline python in {var}")
                recipe.infos.append(("parse", f"${{@...}} in {var} at {where} not read (no rule reads {var})"))
            if LICENCE_VAR.match(var) and overrides not in ([], ["append"], ["prepend"]) and not recipe.is_append:
                # A conditional LICENSE (or LIC_FILES_CHKSUM) replaces the
                # value the licence rule reads whenever its condition holds.
                raise Unreadable(where, f"{var}:{':'.join(overrides)}: the check reads no override or :remove of {var}")
            if var in FILESPATH_VAR and flag is None:
                raise Unreadable(where, f"{var}: the check searches OE-core's default bases and reads no {var} a recipe sets")
            recipe.assigns.append(Assign(var, overrides, flag, m.group("op"),
                                         simple_expand(recipe, value, thisdir), where))
            continue
        directive = DIRECTIVE_RE.match(stripped)
        if directive:
            if directive.group(1) in ("inherit", "inherit_defer"):
                check_inherit(recipe, stripped.split()[1:], where)
            if directive.group(1) == "addpylib":
                raise Unreadable(where, "addpylib: the check reads no python library")
            continue
        raise Unreadable(where, f"a line the check cannot read: {stripped[:80]}")


def check_inherit(recipe, classes, where):
    """Stops the check on an inherit it cannot follow: a class name holding
    ${...} (it may name any class) or a class held in this layer, whose
    SRC_URI, SRCREV or LICENSE the check would not read."""
    for name in classes:
        if "${" in name:
            raise Unreadable(where, f"inherit {name}: the check cannot tell which class a ${{...}} name inherits")
        for d in CLASS_DIRS:
            if os.path.isfile(os.path.join(recipe.layer, d, name + ".bbclass")):
                raise Unreadable(where, f"inherit {name}: {d}/{name}.bbclass is in this layer and the check reads no class")


def check_python(recipe, text, where, what):
    """Stops the check on python whose effect on what a rule reads it cannot
    establish: python that names a variable a rule reads (PY_WATCH), changes
    the data through a name other than one plain string literal, reaches the
    data or other code by a name built at run time (PY_DYNAMIC), or imports a
    module from this layer's lib/ (OE-core puts every layer's lib/ on the
    python path), which the check does not read. The literal names it writes
    are recorded: one a checked value reaches stops the check later
    (reject_override)."""
    hit = PY_WATCH.search(text)
    if hit:
        raise Unreadable(where, f"{what} names {hit.group(0)}; the check cannot read what it does")
    hit = PY_DYNAMIC.search(text)
    if hit:
        raise Unreadable(where, f"{what} uses {hit.group(0)}; the check cannot tell what it reaches")
    for call in PY_WRITE.finditer(text):
        lit = PY_WRITE_LITERAL.match(text, call.end())
        if call.group(1) in ("renameVar", "expandVarref") or not lit:
            raise Unreadable(where, f"{what} calls {call.group(1)} on a variable the check cannot name")
        recipe.py_writes.append((lit.group("var"), where, what))
    for imp in PY_IMPORT.finditer(text):
        names = [imp.group("from")] if imp.group("from") else imp.group("names").split(",")
        for name in names:
            top = name.strip().split()[0].split(".")[0] if name.strip() else ""
            lib = os.path.join(recipe.layer, "lib", top)
            if top and (os.path.isdir(lib) or os.path.isfile(lib + ".py")):
                raise Unreadable(where, f"{what} imports {top} from the layer's lib/; the check reads no python library")


class Prefix:
    """The recipe as BitBake sees it at one assignment: only the assignments
    before it, for := (immediate expansion)."""

    def __init__(self, recipe, upto):
        self.names = recipe.names
        self.infos = recipe.infos
        self.assigns = recipe.assigns[:upto]
        # Python runs after the parse; a write it makes anywhere is kept.
        self.py_writes = recipe.py_writes


def immediate(recipe, idx, a, context):
    """a.value expanded at assignment idx, as := does: from the values set
    before it. A reference not set yet stays literal, as in BitBake, and is
    expanded (and reported) later with the rest of the value."""
    return expand(Prefix(recipe, idx), a.value, a.where, context, unexpanded=set())


def segments(recipe, var):
    """The (text, Assign) pieces of var's value in this recipe, or None when
    the recipe never sets it. Overrides other than append/prepend are left out.
    A := piece is already expanded from the values set before it. The pieces
    join with no added separator; += and =+ carry their own space."""
    base = None
    weak = None
    pre = []
    app = []
    for idx, a in enumerate(recipe.assigns):
        if a.var != var or a.flag is not None:
            continue
        if a.op == "unset":
            base, weak, pre, app = None, None, [], []
            continue
        value = immediate(recipe, idx, a, var) if a.op == ":=" else a.value
        if not a.overrides:
            seg = (value, a)
            if a.op in ("=", ":="):
                base = [seg]
            elif a.op == "?=":
                if base is None:
                    base = [seg]
            elif a.op == "??=":
                weak = [seg]
            elif a.op in ("+=", ".="):
                # BitBake reads the current value without the weak default.
                sep = " " if a.op == "+=" else ""
                base = (base or []) + [(sep + value, a)]
            else:  # =+ and =.
                sep = " " if a.op == "=+" else ""
                base = [(value + sep, a)] + (base or [])
        elif a.overrides == ["append"]:
            app.append((value, a))
        elif a.overrides == ["prepend"]:
            pre.insert(0, (value, a))
    if base is None:
        base = weak
    if base is None and not pre and not app:
        return None
    return pre + (base or []) + app


def plain_value(recipe, var):
    segs = segments(recipe, var)
    if segs is None:
        return None
    return "".join(t for t, _ in segs)


def was_unset(recipe, var):
    """Whether the recipe unsets var itself (not only a flag of it)."""
    return any(a.var == var and a.op == "unset" and a.flag is None for a in recipe.assigns)


def known_value(recipe, var):
    """var's value: the recipe's own, else the default bitbake.conf derives
    from the file name (PN, PV, BPN), unless the recipe unset var, which
    drops that default too."""
    value = plain_value(recipe, var)
    if value is None and not was_unset(recipe, var):
        value = recipe.names.get(var)
    return value


def flag_value(recipe, var, flag):
    """var[flag]'s value after every assignment, as an Assign that carries the
    last assignment's location; None when the recipe never sets it. Each
    operator keeps BitBake's meaning (bitbake/lib/bb/parse/ast.py, DataNode):
    ?= sets only an unset flag, := expands at once, += =+ .= =. join the
    current value, and ??= on a flag is a plain set."""
    value = None
    last = None
    for idx, a in enumerate(recipe.assigns):
        if a.var == var and a.op == "unset" and a.flag in (None, flag):
            # unset VAR drops every flag of VAR; unset VAR[flag] this one.
            value, last = None, None
            continue
        if a.var != var or a.flag != flag or a.overrides:
            continue
        if a.op == "?=":
            if value is not None:
                continue
            value = a.value
        elif a.op == ":=":
            value = immediate(recipe, idx, a, f"{var}[{flag}]")
        elif a.op == "+=":
            value = f"{value or ''} {a.value}"
        elif a.op == "=+":
            value = f"{a.value} {value or ''}"
        elif a.op == ".=":
            value = f"{value or ''}{a.value}"
        elif a.op == "=.":
            value = f"{a.value}{value or ''}"
        else:  # = and ??=
            value = a.value
        last = a
    if last is None:
        return None
    return Assign(var, [], flag, "=", value, last.where)


def reject_override(recipe, var, where, context):
    """Stops the check when var, reached while expanding a value a rule reads,
    carries an override other than :append or :prepend (a conditional
    override, an :remove, or an :append or :prepend under a condition).
    BitBake applies it when its condition holds; the check would read the
    plain value instead, so whatever the value expands to cannot be read."""
    for a in recipe.assigns:
        if a.var == var and a.flag is None and a.op != "unset" and a.overrides not in ([], ["append"], ["prepend"]):
            raise Unreadable(a.where, f"{var}:{':'.join(a.overrides)}: {var} reaches {context} (at {where}) "
                                      f"and the check reads no override or :remove of it")
    for name, at, what in recipe.py_writes:
        if name == var:
            raise Unreadable(at, f"{what} changes {var}, which reaches {context} (at {where}); "
                                 f"the check runs no python")


def expand(recipe, text, where, context, depth=0, unexpanded=None):
    """Expands ${NAME} from the file name and the recipe's own plain values;
    leaves any other reference and records an INFO line for it."""
    if "${@" in text:
        raise Unreadable(where, f"inline python ${{@...}} reaches {context}")
    record = unexpanded is None
    if record:
        unexpanded = set()

    def sub(match):
        name = match.group(1)
        value = None
        if depth < 10 and not name.startswith("THISDIR"):
            reject_override(recipe, name, where, context)
            value = known_value(recipe, name)
            if value is None and name == "BP" and not was_unset(recipe, name):
                reject_override(recipe, "BPN", where, context)
                reject_override(recipe, "PV", where, context)
                bpn = known_value(recipe, "BPN")
                pv = known_value(recipe, "PV")
                value = f"{bpn}-{pv}" if bpn is not None and pv is not None else None
        if value is None:
            unexpanded.add(name)
            return match.group(0)
        return expand(recipe, value, where, context, depth + 1, unexpanded)

    out = VAR_REF.sub(sub, text)
    if record:
        for name in sorted(unexpanded):
            info = ("expand", f"${{{name}}} in {context} at {where} left unexpanded (not set in the recipe)")
            if info not in recipe.infos:
                recipe.infos.append(info)
    return out


def split_entry(entry):
    url, _, rest = entry.partition(";")
    params = {}
    for p in rest.split(";") if rest else []:
        k, _, v = p.partition("=")
        params[k] = v
    scheme, sep, body = url.partition("://")
    if not sep:
        scheme, body = "", url
    return scheme, body, params


def joined(recipe, var, sep, expanded=True):
    """[(item, Assign)] of var's value (expanded unless told not to) split on
    sep (None: white space). The pieces are joined first, as BitBake joins
    them, so a piece with no separator runs into its neighbour's item; each
    item carries the assignment its first character came from."""
    text = ""
    spans = []  # (start, end, Assign)
    for piece, a in segments(recipe, var) or []:
        start = len(text)
        text += expand(recipe, piece, a.where, var) if expanded else piece
        spans.append((start, len(text), a))
    out = []
    pattern = r"\S+" if sep is None else "[^" + re.escape(sep) + "]+"
    for m in re.finditer(pattern, text):
        owner = next(a for s, e, a in spans if s <= m.start() < e)
        out.append((m.group(0), owner))
    return out


def src_entries(recipe):
    """[(entry, Assign)] of SRC_URI, expanded and joined before it is split."""
    return joined(recipe, "SRC_URI", None)


class Checker:
    def __init__(self, layer):
        self.layer = layer
        self.lines = []
        self.failed = False
        self.referenced = set()

    def emit(self, status, check, rel, detail):
        if status == "FAIL":
            self.failed = True
        self.lines.append(f"{status} {check} {rel}: {detail}")

    def show(self, path):
        return os.path.relpath(path, self.layer)

    def search_dirs(self, recipe):
        dirs = []
        for d, _ in joined(recipe, "FILESEXTRAPATHS", ":"):
            d = d.strip()
            if d and d != "__default":
                dirs.append(os.path.normpath(d))
        if not recipe.is_append:
            here = os.path.dirname(recipe.path)
            for b in FILESPATH_BASES:
                d = expand(recipe, b, recipe.rel, "the FILESPATH base " + b)
                dirs.append(os.path.normpath(os.path.join(here, d)))
        return dirs

    def check_local_file(self, recipe, entries):
        files = [(e, a) for e, a in entries if split_entry(e)[0] == "file"]
        if not files:
            return
        dirs = self.search_dirs(recipe)
        shown = ", ".join(self.show(d) for d in dirs) or "(none)"
        bad = 0
        for entry, a in files:
            _, name, _ = split_entry(entry)
            found = None
            candidates = [name] if os.path.isabs(name) else [os.path.join(d, name) for d in dirs if "${" not in d]
            for c in candidates:
                hits = glob.glob(c) if any(ch in name for ch in "*?[") else ([c] if os.path.exists(c) else [])
                if hits:
                    found = hits
                    break
            if found is None:
                bad += 1
                why = f" (${{...}} left unexpanded in {name})" if "${" in name else ""
                self.emit("FAIL", "local-file", recipe.rel,
                          f"file://{name} (SRC_URI, {a.where}) is in none of: {shown}{why}")
                continue
            for hit in found:
                self.referenced.add(os.path.realpath(hit))
        if not bad:
            self.emit("PASS", "local-file", recipe.rel,
                      f"{len(files)} file:// entr{'y' if len(files) == 1 else 'ies'} found in: {shown}")

    def check_require(self, recipe):
        if not recipe.requires:
            return
        bad = 0
        for kind, text, where, resolved in recipe.requires:
            if resolved:
                continue
            if text in UPSTREAM_REQUIRES:
                recipe.upstream.append((text, where))
                self.emit("INFO", "require", recipe.rel,
                          f"{kind} {text} ({where}) is not in this layer; it is on the script's upstream list")
            elif kind == "require":
                bad += 1
                self.emit("FAIL", "require", recipe.rel,
                          f"require {text} ({where}) resolves neither next to the recipe nor from the layer root")
            else:
                self.emit("INFO", "require", recipe.rel,
                          f"{kind} {text} ({where}) does not resolve; bitbake skips a missing include")
        if not bad:
            n = len(recipe.requires)
            self.emit("PASS", "require", recipe.rel,
                      f"{n} require/include line{'s' if n != 1 else ''} resolved or upstream")

    def autorev(self, recipe):
        return [a for a in recipe.assigns if "AUTOREV" in a.value or "AUTOREV" in a.var]

    def check_git_pin(self, recipe, entries):
        gits = [(e, a) for e, a in entries if split_entry(e)[0] in ("git", "gitsm")]
        auto = self.autorev(recipe)
        if not gits and not auto:
            return
        bad = 0
        for a in auto:
            bad += 1
            self.emit("FAIL", "git-pin", recipe.rel, f"AUTOREV at {a.where} ({a.var}): an unpinned revision")
        for entry, a in gits:
            scheme, body, params = split_entry(entry)
            url = f"{scheme}://{body}"
            if params.get("protocol") != "https":
                bad += 1
                got = params.get("protocol")
                self.emit("FAIL", "git-pin", recipe.rel,
                          f"{url} ({a.where}) has {'protocol=' + got if got else 'no protocol='}, want protocol=https")
            name = params.get("name")
            # An entry without name= is named "default", and BitBake reads
            # SRCREV_default before SRCREV for it: both, when set, must pin.
            names = [f"SRCREV_{name}"] if name else ["SRCREV_default", "SRCREV"]
            found = [(v, segments(recipe, v)) for v in names]
            found = [(v, s) for v, s in found if s is not None]
            if not found:
                bad += 1
                self.emit("FAIL", "git-pin", recipe.rel, f"{url} ({a.where}): {names[-1]} is not set in the recipe")
            pins = []
            for var, segs in found:
                last = segs[-1][1]
                rev = expand(recipe, "".join(t for t, _ in segs), last.where, var).strip()
                pins.append((var, rev, last.where))
                if not HEX40.match(rev):
                    bad += 1
                    self.emit("FAIL", "git-pin", recipe.rel,
                              f"{url} ({a.where}): {var} = \"{rev}\" ({last.where}) is not 40 lowercase hex digits")
            var = names[-1]
            # The fetcher takes a rev= parameter in place of SRCREV (and,
            # depending on the BitBake release, refuses one that differs from
            # it). Only a rev= that is 40 hex digits and the same as every
            # SRCREV it would stand for is known not to move.
            if "rev" in params:
                got = params["rev"]
                if not HEX40.match(got):
                    bad += 1
                    self.emit("FAIL", "git-pin", recipe.rel,
                              f"{url} ({a.where}) has rev={got}, which the fetcher takes in place of {var}: "
                              f"not 40 lowercase hex digits")
                for pvar, prev, pwhere in pins:
                    if HEX40.match(got) and prev != got:
                        bad += 1
                        self.emit("FAIL", "git-pin", recipe.rel,
                                  f"{url} ({a.where}) has rev={got}, which differs from {pvar} = \"{prev}\" ({pwhere})")
            if "tag" in params:
                self.emit("INFO", "git-pin", recipe.rel,
                          f"{url} has tag={params['tag']}; a tag can move, so the revision is {var}'s, which must pin")
            if params.get("nobranch") == "1" or "branch" in params:
                which = "nobranch=1" if params.get("nobranch") == "1" else f"branch={params['branch']}"
                self.emit("INFO", "git-pin", recipe.rel, f"{url} has {which}; the revision is {var}'s")
        if not bad:
            self.emit("PASS", "git-pin", recipe.rel,
                      f"{len(gits)} git entr{'y' if len(gits) == 1 else 'ies'} with protocol=https and a 40-hex SRCREV")

    def check_archive(self, recipe, entries):
        nets = [(e, a) for e, a in entries if split_entry(e)[0] in ("http", "https")]
        if not nets:
            return
        bad = 0
        for entry, a in nets:
            scheme, body, params = split_entry(entry)
            url = f"{scheme}://{body}"
            if scheme == "http":
                bad += 1
                self.emit("FAIL", "archive-checksum", recipe.rel, f"{url} ({a.where}) is http://, want https://")
                continue
            name = params.get("name")
            flag = f"{name}.sha256sum" if name else "sha256sum"
            fa = flag_value(recipe, "SRC_URI", flag)
            if fa is None:
                bad += 1
                self.emit("FAIL", "archive-checksum", recipe.rel, f"{url} ({a.where}) has no SRC_URI[{flag}]")
                continue
            digest = expand(recipe, fa.value, fa.where, f"SRC_URI[{flag}]").strip()
            if not HEX64.match(digest):
                bad += 1
                self.emit("FAIL", "archive-checksum", recipe.rel,
                          f"SRC_URI[{flag}] ({fa.where}) is not 64 lowercase hex digits")
        if not bad:
            self.emit("PASS", "archive-checksum", recipe.rel,
                      f"{len(nets)} https:// archive{'s' if len(nets) != 1 else ''} with a sha256sum")

    def check_licence(self, recipe, entries):
        if recipe.is_append:
            changes = [a for a in recipe.assigns if a.var == "LICENSE"]
            for a in changes:
                self.emit("FAIL", "licence", recipe.rel, f"the bbappend changes LICENSE ({a.where})")
            for a in recipe.assigns:
                if a.var == "LIC_FILES_CHKSUM":
                    self.emit("INFO", "licence", recipe.rel, f"the bbappend sets LIC_FILES_CHKSUM ({a.where})")
            if not changes:
                self.emit("PASS", "licence", recipe.rel, "leaves LICENSE to the recipe it appends")
            return
        has_src = segments(recipe, "SRC_URI") is not None
        lic = plain_value(recipe, "LICENSE")
        if not has_src and lic is None and recipe.upstream:
            self.emit("INFO", "licence", recipe.rel,
                      f"sets no SRC_URI and no LICENSE; inherited from {recipe.upstream[0][0]}")
            return
        if lic is None or not lic.strip():
            self.emit("FAIL", "licence", recipe.rel, "no LICENSE")
            return
        lic_where = segments(recipe, "LICENSE")[-1][1].where
        lic = expand(recipe, lic, lic_where, "LICENSE").strip()
        if lic == "CLOSED":
            self.emit("PASS", "licence", recipe.rel, "LICENSE = \"CLOSED\"")
            return
        segs = segments(recipe, "LIC_FILES_CHKSUM")
        if segs is None:
            self.emit("FAIL", "licence", recipe.rel, f"LICENSE = \"{lic}\" ({lic_where}) but no LIC_FILES_CHKSUM")
            return
        bad = 0
        count = 0
        for entry, a in joined(recipe, "LIC_FILES_CHKSUM", None):
            count += 1
            _, body, params = split_entry(entry)
            md5 = params.get("md5")
            sha = params.get("sha256")
            if not ((md5 and HEX32.match(md5)) or (sha and HEX64.match(sha))):
                bad += 1
                self.emit("FAIL", "licence", recipe.rel,
                          f"LIC_FILES_CHKSUM entry {body} ({a.where}) has no md5= or sha256= checksum")
        if not count:
            bad += 1
            self.emit("FAIL", "licence", recipe.rel, f"LICENSE = \"{lic}\" ({lic_where}) but LIC_FILES_CHKSUM is empty")
        if not bad:
            self.emit("PASS", "licence", recipe.rel,
                      f"LICENSE = \"{lic}\", {count} LIC_FILES_CHKSUM entr{'y' if count == 1 else 'ies'} with a checksum")

    def check_unused(self, recipes):
        dirs = []
        for r in recipes:
            here = os.path.dirname(r.path)
            for b in ("files", r.names["BPN"]):
                d = os.path.realpath(os.path.join(here, b))
                if os.path.isdir(d) and d not in dirs:
                    dirs.append(d)
        for d in sorted(dirs):
            unused = []
            total = 0
            for root, _, names in os.walk(d):
                for n in sorted(names):
                    p = os.path.realpath(os.path.join(root, n))
                    total += 1
                    named = any(p == ref or p.startswith(ref + os.sep) for ref in self.referenced)
                    if not named:
                        unused.append(p)
            for p in unused:
                self.emit("INFO", "unused-file", self.show(p), "no SRC_URI in the layer names it")
            if not unused:
                self.emit("PASS", "unused-file", self.show(d), f"{total} file{'s' if total != 1 else ''}, each named by a SRC_URI")


def layer_bbfiles(layer):
    conf = os.path.join(layer, "conf", "layer.conf")
    if not os.path.isfile(conf):
        raise Unreadable(conf, "no conf/layer.conf in the layer")
    holder = Recipe(os.path.join(layer, "conf", "layer.bb"), layer)
    holder.names = {}
    parse_file(holder, conf, ())
    segs = segments(holder, "BBFILES")
    if not segs:
        raise Unreadable("conf/layer.conf", "sets no BBFILES")
    patterns = []
    for p, a in joined(holder, "BBFILES", None, expanded=False):
        if "${" in p:
            raise Unreadable(a.where, f"BBFILES glob {p} names a variable other than LAYERDIR")
        patterns.append(p)
    files = []
    for p in patterns:
        for f in sorted(glob.glob(p)):
            if f.endswith((".bb", ".bbappend")) and f not in files:
                files.append(f)
    return sorted(files)


def run(layer):
    layer = os.path.abspath(layer)
    if not os.path.isdir(layer):
        raise Unreadable(layer, "not a directory")
    recipes = []
    for path in layer_bbfiles(layer):
        r = Recipe(path, layer)
        parse_file(r, path, ())
        recipes.append(r)
    if not recipes:
        raise Unreadable("conf/layer.conf", "the BBFILES globs select no recipe")
    chk = Checker(layer)
    for r in sorted(recipes, key=lambda x: x.rel):
        entries = src_entries(r)
        for entry, a in entries:
            scheme = split_entry(entry)[0]
            if scheme not in KNOWN_SCHEMES:
                raise Unreadable(a.where, f"SRC_URI entry {entry}: the check does not read the {scheme or 'scheme-less'} fetcher")
        chk.check_local_file(r, entries)
        chk.check_require(r)
        chk.check_git_pin(r, entries)
        chk.check_archive(r, entries)
        chk.check_licence(r, entries)
        for check, detail in r.infos:
            chk.emit("INFO", check, r.rel, detail)
    chk.check_unused(recipes)
    return chk


def main(argv=None):
    default_layer = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "platform-image")
    ap = argparse.ArgumentParser(
        prog=TOOL,
        description="Check offline that the layer's own recipes fetch only what they name, pinned, "
                    "with a licence (docs/platform-image/recipe-check.md). Reads recipe text only; "
                    "never runs bitbake. Exit 0 PASS, 1 FAIL, 2 usage error or unreadable input.")
    ap.add_argument("--layer", default=default_layer,
                    help="the layer directory (default: platform-image/ of this repository)")
    args = ap.parse_args(argv)
    try:
        chk = run(args.layer)
    except Unreadable as exc:
        print(f"{TOOL}: cannot read {exc.where}: {exc.why}", file=sys.stderr)
        return 2
    for line in chk.lines:
        print(line)
    print(f"SUMMARY {TOOL}: {'FAIL' if chk.failed else 'PASS'}")
    return 1 if chk.failed else 0


if __name__ == "__main__":
    sys.exit(main())
