#!/usr/bin/env python3
"""sm-recipe-pins-check.py: check offline that the platform image's System
Manager recipe builds what system-manager/sm.lock pins, and report the
patches of system-manager/patches/ the image route does not carry.

The repository has two routes to the Cortex-M33 System Manager firmware:
`make system-manager` (scripts/sm-build.sh, pinned by system-manager/sm.lock)
and the platform image, which builds meta-imx's imx-system-manager recipe at
platform-image/manifest.lock's layer_meta_imx_commit. This script reads the
recipe, its include, the machine conf and the layer confs as text (a small
subset of BitBake's syntax, see docs/system-manager-config/recipe-pins.md),
and never runs bitbake. It writes nothing.

Usage:
  sm-recipe-pins-check.py --meta-imx DIR [--meta-freescale DIR] [--root DIR]
                          [--strict-delta] [--strict]
  sm-recipe-pins-check.py --tree-only [--root DIR] [--strict-delta] [--strict]

Output: lines "PASS|FAIL|UNKNOWN|INFO <check>: <detail>", then
"SUMMARY sm-recipe-pins: PASS|UNKNOWN|FAIL". UNKNOWN is a file not read or a
form not resolved. Exit 0 on PASS or UNKNOWN (1 on UNKNOWN with --strict), 1 on
any FAIL, 2 on a usage error or input the script cannot parse (named
file:line).
"""

import argparse
import fnmatch
import glob
import hashlib
import os
import re
import shlex
import sys
import urllib.parse

PN = "imx-system-manager"
# Paths at meta-imx rel_imx_6.18.37_2.1.0 (2eb758f), as
# docs/system-manager-config/recipe-pins.md (Citations) names them, with lines.
RECIPE_DIR = "meta-imx-bsp/recipes-bsp/imx-system-manager"
MACHINE_DIR = "meta-imx-bsp/conf/machine"
# The image's distro conf, in this repository.
DISTRO_CONF = "platform-image/conf/distro/trusted-imx95.conf"
LAYER_DIR = "platform-image"
SM_LOCK = "system-manager/sm.lock"
SM_PATCHES = "system-manager/patches"
MANIFEST_LOCK = "platform-image/manifest.lock"
SM_BUILD = "scripts/sm-build.sh"
LOCK_KEYS = ("sm_tag", "sm_commit", "sm_config", "sm_config_file", "sm_monitor_mode")
MANIFEST_KEYS = ("manifest_tag", "machine")

# Variables no file of the layer sets in any form: each changes what the
# image's System Manager is built from or which recipe builds it.
GLOBAL_SM_VARS = (
    "SYSTEM_MANAGER_CONFIG",
    "SYSTEM_MANAGER_MONITOR_MODE",
    "IMX_SYSTEM_MANAGER_SRC",
    "PREFERRED_VERSION_" + PN,
    "PREFERRED_PROVIDER_" + PN,
    "PREFERRED_PROVIDER_virtual/" + PN,
)
# Variables an imx-system-manager bbappend (or a :pn- override) never sets.
PIN_VARS = ("SRCREV", "SRCBRANCH", "PV", "SRC_URI")

ASSIGN = re.compile(
    r"^(?:export\s+)?(?P<name>[A-Za-z0-9_${}/.+\-~:]+?)(?P<flag>\[[^\]]*\])?\s*"
    r"(?P<op>\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)\s*(?P<val>.*)$")
INCLUDE = re.compile(r"^(require|include|include_all)\s+(\S+)\s*$")
FUNC = re.compile(r"^(?:(?:python|fakeroot)\s+)*(?:[\w${}.:+-]+\s*)?\(\s*\)\s*\{\s*$")
# Anonymous python: bitbake runs it while parsing the recipe, so it can set
# any variable; the check never evaluates python.
# BitBake's own function header form: python and fakeroot in any order,
# python( with no space, an optional __anonymous name.
ANON_PY = re.compile(r"^(?:fakeroot\s+)*python(?=[\s(])\s*(?:fakeroot\s+)*(?:__anonymous\s*)?"
                     r"\(\s*\)\s*\{\s*$")
INHERIT_STMT = re.compile(r"^(inherit|inherit_defer)\s+(.+?)\s*$")
# addhandler registers a python event handler that runs while BitBake parses.
ADDHANDLER = re.compile(r"^addhandler\s+(.+?)\s*$")
# Statements that set no variable value BitBake reads at parse time.
INERT = re.compile(r"^(?:(?:addtask|deltask|addpylib|EXPORT_FUNCTIONS)\s+\S.*|export\s+[\w.+-]+"
                   r"|unset\s+[\w.+-]+\[[^\]]*\])$")
# The task statements; BitBake expands their arguments as it reads them.
TASK_STMT = re.compile(r"^(addtask|deltask|addpylib)\s+(.+?)\s*$")
# A function header for do_patch in any form (its body, an :append or
# :prepend, an override, the old _append syntax): BitBake applies the
# SRC_URI patches in do_patch, so any of them changes what it applies.
PATCH_FUNC = re.compile(r"^(?:(?:python|fakeroot)\s+)*do_patch(?:[:_][\w${}.:+-]*)?\s*\(\s*\)\s*\{\s*$")
# do_patch flags that skip the task (any non-empty string is true to
# BitBake, "0" too) or run functions before it.
PATCH_FLAGS = ("noexec", "prefuncs")
# The task that runs make and the functions it runs make through: a body,
# an :append or :prepend of one decides make's command line (oe_runmake
# passes its own arguments after EXTRA_OEMAKE, and make takes the last).
MAKE_TASKS = ("do_compile", "oe_runmake", "oe_runmake_call")
MAKE_FUNC = re.compile(r"^(?:(?:python|fakeroot)\s+)*(do_compile|oe_runmake|oe_runmake_call)"
                       r"(?:[:_][\w${}.:+-]*)?\s*\(\s*\)\s*\{\s*$")
# Variables that reach make through its environment: make reads its flags
# and command-line assignments from these, and M or CONFIG from the
# environment under -e.
MAKE_ENV_FLAGS = ("MAKEFLAGS", "MFLAGS", "GNUMAKEFLAGS", "MAKEOVERRIDES")
MAKE_ENV_VARS = MAKE_ENV_FLAGS + ("M", "CONFIG")


def make_route(kind, text):
    """Why a line changes how make is run for the recipe outside
    EXTRA_OEMAKE, or None: a body or flag of the make task, a deltask or
    EXPORT_FUNCTIONS of it, a MAKEFLAGS of any kind, an export of M or
    CONFIG."""
    if kind == "func":
        m = MAKE_FUNC.match(text)
        return "defines or extends %s, which decides make's command line" % m.group(1) if m else None
    m = re.match(r"^(deltask|EXPORT_FUNCTIONS)\s+(.+?)\s*$", text)
    if m:
        tasks = [t if t.startswith("do_") or m.group(1) == "EXPORT_FUNCTIONS" else "do_" + t
                 for t in m.group(2).split()]
        hit = [t for t in tasks if t in MAKE_TASKS or "${" in t]
        return "%s %s, which decides whether and how make runs" % (m.group(1), hit[0]) if hit else None
    m = re.match(r"^unset\s+([^\s\[\]]+)", text)
    if m and m.group(1).partition(":")[0] in MAKE_TASKS + MAKE_ENV_VARS:
        return "unsets %s" % m.group(1)
    m = re.match(r"^export\s+([\w.+-]+)\s*$", text)
    if m and m.group(1) in MAKE_ENV_VARS:
        return "exports %s to make's environment" % m.group(1)
    m = ASSIGN.match(text)
    if not m:
        return None
    base = m.group("name").partition(":")[0]
    flag = (m.group("flag") or "")[1:-1].strip()
    if base in MAKE_TASKS and flag:
        return "sets %s[%s], which decides whether and how make runs" % (base, flag)
    if base in MAKE_ENV_FLAGS:
        return "sets %s, which make reads from its environment" % base
    if base in MAKE_ENV_VARS and (text.startswith("export") or flag == "export"):
        return "exports %s to make's environment" % base
    return None
# A reference whose name is itself an expansion: ${${X}}, ${A${B}}.
COMPUTED_REF = re.compile(r"\$\{[^}]*\$\{")
# Variables that decide which copy of a file:// patch BitBake fetches.
SEARCH_VARS = ("FILESEXTRAPATHS", "FILESPATH")
# The old override syntax for SRC_URI (SRC_URI_append and the like), and
# for any variable (group 1).
OLD_SRC_URI = re.compile(r"^SRC_URI_(?:append|prepend|remove)(?:_|$)")
OLD_OVERRIDE = re.compile(r"^([A-Za-z0-9_]+?)_(?:append|prepend|remove)(?:_.*)?$")


def pin_var(base):
    """True for a variable that pins the System Manager source."""
    return base in PIN_VARS or base.startswith("SRCREV_")
VARREF = re.compile(r"\$\{([^${}@]+)\}")
SHA1 = re.compile(r"^[0-9a-f]{40}$")
FEP = "FILESEXTRAPATHS"
# The value FILESEXTRAPATHS had before a bbappend: MARK in the joined text,
# PRIOR in the split search path.
MARK = "\0"
PRIOR = object()
# The apply= values OE's oe.types.boolean reads as yes and as no (any other
# value is an error).
APPLY_TRUE = ("yes", "y", "true", "t", "1")
APPLY_FALSE = ("no", "n", "false", "f", "0")
# SRC_URI parameters with which OE's patch step skips a patch by date,
# revision or version, or applies it in another directory or at another
# strip level.
PATCH_CONDS = ("mindate", "maxdate", "minrev", "maxrev", "rev", "notrev", "minver", "maxver",
               "patchdir", "striplevel", "pnum")
# The extensions OE's patch step decompresses a patch from.
COMPRESSED = (".gz", ".bz2", ".xz", ".Z")


class InputError(Exception):
    """Input the script cannot parse or resolve: exit 2."""


class Missing(str):
    """Why a class is not read, when no given tree holds it."""


class Report:
    """FAIL: a check failed. UNKNOWN: a value the checks rely on is not
    established (a file not read, a form not resolved); the run then does not
    certify a PASS, and --strict makes it a failure."""

    def __init__(self):
        self.failed = False
        self.unknown = False
        self.seen = set()

    def add(self, status, check, detail):
        line = "%s %s: %s" % (status, check, detail)
        if line in self.seen:
            return
        self.seen.add(line)
        print(line)
        if status == "FAIL":
            self.failed = True
        elif status == "UNKNOWN":
            self.unknown = True

    def summary(self):
        return "FAIL" if self.failed else "UNKNOWN" if self.unknown else "PASS"


class Trees:
    """The given trees, for display names and include lookups."""

    def __init__(self):
        self.trees = []  # (label, abs root)

    def add(self, label, root):
        self.trees.append((label, os.path.realpath(root)))

    def show(self, path):
        real = os.path.realpath(path)
        for label, root in self.trees:
            if real == root or real.startswith(root + os.sep):
                rel = os.path.relpath(real, root)
                return rel if label == "repo" else "%s:%s" % (label, rel)
        return path

    def inside(self, path):
        real = os.path.realpath(path)
        return any(real.startswith(root + os.sep) for _, root in self.trees)

    def layer_roots(self):
        """Every directory holding conf/layer.conf in the given trees."""
        roots = []
        for _, root in self.trees:
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = sorted(d for d in dirnames if d != ".git")
                if os.path.basename(dirpath) == "conf" and "layer.conf" in filenames:
                    roots.append(os.path.dirname(dirpath))
        return roots


def read_lock(path, keys):
    """key=value lines as scripts/sm-build.sh reads them: blank and # lines
    skipped, never sourced, a duplicate key an error."""
    if not os.path.isfile(path):
        raise InputError("%s: no such file" % path)
    pins = {}
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if line == "" or line.startswith("#"):
                continue
            m = re.match(r"^([a-z0-9_]+)=(.+)$", line)
            if not m:
                raise InputError("%s:%d: not key=value: %s" % (path, n, line))
            if m.group(1) in pins:
                raise InputError("%s:%d: duplicate key %s" % (path, n, m.group(1)))
            pins[m.group(1)] = m.group(2)
    for k in keys:
        if k not in pins:
            raise InputError("%s: %s is missing" % (path, k))
    return pins


def logical_lines(path):
    """(kind, line number, text) for each statement: continuations joined,
    comments and blank lines dropped, shell and python function bodies
    reduced to their first line (kind "func")."""
    with open(path, encoding="utf-8", errors="replace") as f:
        raw = f.read().split("\n")
    out = []
    i = 0
    in_func = in_def = False
    while i < len(raw):
        start = i + 1
        text = raw[i]
        while text.endswith("\\") and i + 1 < len(raw):
            i += 1
            text = text[:-1] + raw[i]
        i += 1
        if in_func:
            if text.rstrip() == "}":
                in_func = False
            continue
        if in_def:
            if text.strip() == "" or text[:1].isspace():
                continue
            in_def = False
        stripped = text.strip()
        if stripped == "" or stripped.startswith("#"):
            continue
        if FUNC.match(stripped):
            in_func = True
            out.append(("func", start, stripped))
            continue
        if stripped.startswith("def "):
            in_def = True
            out.append(("func", start, stripped))
            continue
        out.append(("stmt", start, stripped))
    return out


# A def header BitBake can compile without running python: a name and plain
# parameters, each with at most a literal default or a dotted-name
# annotation. Defaults, annotations and decorators run when BitBake parses
# the file (it executes each def statement), so any other header runs python.
_LITERAL = r"(?:None|True|False|-?\d+(?:\.\d+)?|'[^'\\]*'|\"[^\"\\]*\")"
_PARAM = (r"\s*(?:/|\*|\*{0,2}\s*\w+\s*(?::\s*[\w.]+\s*)?(?:=\s*%s\s*)?)\s*" % _LITERAL)
PLAIN_DEF = re.compile(r"^def\s+\w+\s*\((?:%s(?:,%s)*,?)?\s*\)\s*(?:->\s*[\w.]+\s*)?:"
                       % (_PARAM, _PARAM))
# Variables BitBake itself reads as lists of python functions to run while it
# parses (anonymous functions, event handlers): any assignment to one can
# make it run python, so a name of this form is held to the same rule.
BB_INTERNAL = re.compile(r"^__")


def parse_time_python(kind, text):
    """Why BitBake runs python while it parses this logical line (kind and
    text as logical_lines gives them), or None. The check never evaluates
    python, so each of these can set any variable unseen: an anonymous
    python function, a def whose header holds code, a decorator, addhandler,
    inline python (${@...}) in a := value (flags too: X[f] := expands at
    once), in a variable or flag name, or in any statement other than an
    assignment (include, inherit, addtask, deltask, addpylib and the like
    expand their arguments as they are read), and an assignment to one of
    BitBake's internal __ variables."""
    if kind == "func":
        if ANON_PY.match(text):
            return "anonymous python"
        if text.startswith("def ") and not PLAIN_DEF.match(text):
            return "a def whose header holds python BitBake runs as it reads the def"
        return None
    if text.startswith("@"):
        return "a python decorator, which BitBake runs as it reads the def"
    m = ADDHANDLER.match(text)
    if m:
        return "addhandler %s" % m.group(1)
    am = ASSIGN.match(text)
    if am and BB_INTERNAL.match(am.group("name")):
        return "an assignment to BitBake's internal %s, which names python it runs" \
            % am.group("name").partition(":")[0]
    if "${@" not in text:
        return None
    if not am:
        return "inline python in a statement BitBake expands as it reads it"
    if am.group("op") == ":=":
        return "inline python in a := assignment"
    if "${@" in am.group("name") + (am.group("flag") or ""):
        return "inline python in a variable or flag name"
    return None


def immediate_text(text):
    """The text of a statement line (as logical_lines gives it) BitBake
    expands while it reads the line, so inline python a variable it refers
    to holds runs then: the arguments of include, require, inherit and the
    task statements, a := value (on a flag or an override-qualified name
    too), and a variable name that holds an expansion. "" for the rest."""
    m = INCLUDE.match(text) or INHERIT_STMT.match(text) or TASK_STMT.match(text)
    if m:
        return m.group(2)
    am = ASSIGN.match(text)
    if not am:
        return ""
    got = am.group("name") if "${" in am.group("name") else ""
    if am.group("op") == ":=":
        got += " " + am.group("val")
    return got


def unquote(val):
    val = val.strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
        return val[1:-1], True
    return val, False


class Store:
    """A BitBake datastore subset: plain assignments in parse order, override
    and :append forms kept only to refuse them when a needed variable has one;
    each :remove is also kept with its value (removes)."""

    def __init__(self, const=None):
        self.const = dict(const or {})
        self.ops = {}
        self.weak = {}
        self.qualified = {}
        self.removes = {}  # name -> [(override suffix, raw value, file:line)]
        self.anon = []  # file:line of each anonymous python function read
        self.inherited = set()  # class files read (BitBake reads each once)
        self.deferred = []  # (class name, file:line) for inherit_defer
        self.deferring = False  # reading the deferred classes
        self.late = []  # file:line of each SEARCH_VARS operation read while deferring
        self.search = []  # file:line of each SEARCH_VARS operation read
        self.top = None  # the file the caller handed the parser (recipe, bbappend, conf)
        self.tops = []  # every file the caller handed the parser, in parse order
        self.blind = []  # (why, top, deferring) for each text the parser could not read
        # (name, raw op, raw value, file:line, top, deferring) for every
        # operation on SRC_URI, in any form, in parse order.
        self.srcuri = []
        # name -> every value an assignment in force gives it, in any form
        # (override-qualified, ??=, :append too): what expanding ${name}
        # can reach, for python_source.
        self.raws = {}
        # (file:line, why) for each statement that deletes, skips or
        # replaces do_patch, the task that applies the SRC_URI patches.
        self.patchtask = []
        # "file:line why (text)" for each line that gives make arguments
        # outside EXTRA_OEMAKE (make_route).
        self.makeroute = []

    def copy(self):
        s = Store(self.const)
        s.ops = {k: list(v) for k, v in self.ops.items()}
        s.weak = dict(self.weak)
        s.qualified = {k: list(v) for k, v in self.qualified.items()}
        s.removes = {k: list(v) for k, v in self.removes.items()}
        s.anon = list(self.anon)
        s.inherited = set(self.inherited)
        s.deferred = list(self.deferred)
        s.late = list(self.late)
        s.search = list(self.search)
        s.top = self.top
        s.tops = list(self.tops)
        s.blind = list(self.blind)
        s.srcuri = list(self.srcuri)
        s.raws = {k: list(v) for k, v in self.raws.items()}
        s.patchtask = list(self.patchtask)
        s.makeroute = list(self.makeroute)
        return s

    def keep_raw(self, name, op, val):
        """Records val as a value expanding ${name} can reach: a plain = or
        := replaces the values of the plain forms before it (the
        override-qualified ones stay), ?= counts only when nothing is set,
        and an unset (Parser.parse) drops every value."""
        base, _, suffix = name.partition(":")
        vals = self.raws.setdefault(base, [])
        if not suffix and op in ("=", ":="):
            vals[:] = [qv for qv in vals if qv[0]]
        if not suffix and op == "?=" and self.ops.get(base):
            return
        vals.append((suffix, val))

    def python_source(self, text):
        """The variable through which expanding text now runs inline python
        (${@...}): a variable text refers to, at any depth, one of whose
        values holds it. A reference whose name is itself an expansion can
        name any variable, so then any variable holding python counts. None
        when no python is reached."""
        todo, done, computed = [text], set(), False
        while todo:
            t = todo.pop()
            computed = computed or bool(COMPUTED_REF.search(t))
            for ref in VARREF.findall(t):
                if ref in done:
                    continue
                done.add(ref)
                for _, v in self.raws.get(ref, ()):
                    if "${@" in v:
                        return ref
                    todo.append(v)
        if computed:
            for name in sorted(self.raws):
                if any("${@" in v for _, v in self.raws[name]):
                    return name
        return None

    def record(self, name, op, val, where):
        """Keeps every operation on SRC_URI (plain, override-qualified,
        unset, and the old _append/_prepend/_remove names) for
        final_src_uri."""
        base = name.partition(":")[0]
        if base == "SRC_URI" or OLD_SRC_URI.match(base):
            self.srcuri.append((name, op, val, where, self.top, self.deferring))

    def touch(self, name, where):
        """Records an operation on name (any form) for the patch search."""
        if name.partition(":")[0].partition("_prepend")[0].partition("_append")[0] \
                in SEARCH_VARS:
            self.search.append((name, where))
            if self.deferring:
                self.late.append((name, where))

    def assign(self, name, op, val, where):
        self.touch(name, where)
        self.record(name, op, val, where)
        self.keep_raw(name, op, val)
        # The parser records python that runs at parse time (a := value
        # holding ${@...} among it) before it calls this.
        base, _, suffix = name.partition(":")
        if suffix:
            self.qualified.setdefault(base, []).append((suffix, where))
            if "remove" in suffix.split(":"):
                self.removes.setdefault(base, []).append((suffix, val, where))
            return
        if op == "??=":
            self.weak[base] = (val, where)
            return
        if op == "?=":
            if self.ops.get(base):
                return
            op = "="
        if op == ":=":
            try:
                val = self.expand(val, where, (base,))
            except InputError as e:
                self.ops.setdefault(base, []).append(("err", str(e), where))
                return
            op = "="
        self.ops.setdefault(base, []).append((op, val, where))

    def has(self, name):
        return name in self.const or bool(self.ops.get(name)) or name in self.weak \
            or name in self.qualified

    def get(self, name, seen=()):
        """(expanded value or None, file:line that set it)."""
        if name in self.const:
            return self.const[name], "the machine name"
        if name in self.qualified:
            suffix, where = self.qualified[name][0]
            raise InputError("%s: %s:%s is an override-qualified assignment the check "
                             "needs and cannot resolve" % (where, name, suffix))
        ops = self.ops.get(name)
        if not ops:
            if name in self.weak:
                val, where = self.weak[name]
                return self.expand(val, where, seen + (name,)), where
            return None, None
        val, where = None, None
        for op, raw, w in ops:
            if op == "err":
                raise InputError(raw)
            if op == "unset":
                val, where = None, w
            elif op == "=":
                val, where = raw, w
            elif op == "+=":
                val = (val or "") + " " + raw
            elif op == "=+":
                val = raw + " " + (val or "")
            elif op == ".=":
                val = (val or "") + raw
            elif op == "=.":
                val = raw + (val or "")
            where = where or w
        if val is None:
            return None, where
        return self.expand(val, where, seen + (name,)), where

    def expand(self, val, where, seen=()):
        if "${@" in val:
            raise InputError("%s: inline python (${@...}) in %s; the check never "
                             "evaluates it" % (where, seen[-1] if seen else "a value"))

        def sub(m):
            ref = m.group(1)
            if ref in seen:
                raise InputError("%s: ${%s} refers to itself" % (where, ref))
            got, _ = self.get(ref, seen)
            if got is None:
                raise InputError("%s: ${%s} is not set in the files read" % (where, ref))
            return got
        for _ in range(32):
            new = VARREF.sub(sub, val)
            if new == val:
                break
            val = new
        if "${" in val:
            raise InputError("%s: cannot expand %s" % (where, val))
        return val


class Parser:
    """Parses files into a Store, following require/include/include_all and
    inherit/inherit_defer inside the given trees. A file it cannot find or
    choose, and a statement it does not interpret, is an UNKNOWN: BitBake
    may read text the check never sees."""

    def __init__(self, trees, report):
        self.trees = trees
        self.report = report
        self.roots = trees.layer_roots()

    def unknown(self, msg, store=None):
        self.report.add("UNKNOWN", "parse", msg)
        if store is not None:
            store.blind.append((msg, store.top, store.deferring))

    def pick(self, cands, what):
        """(path, None) for the one file BitBake reads among same-named files
        in different layers, (None, why) when they differ (the BBPATH order
        that picks one is not established), (None, None) when there is none."""
        found = [c for c in cands if os.path.isfile(c) and self.trees.inside(c)]
        if not found:
            return None, None
        if len({sha256(p) for p in found}) > 1:
            return None, ("%s and %s are different copies of %s, and which one BitBake reads "
                          "depends on the BBPATH order, which the check does not establish"
                          % (self.trees.show(found[0]), self.trees.show(found[1]), what))
        return found[0], None

    def resolve(self, target, here, kind="include"):
        """([files BitBake reads], None), or (None, why not established).
        include and require look in the including file's directory, then
        along BBPATH; include_all reads the file from every BBPATH entry."""
        if os.path.isabs(target):
            if os.path.isfile(target) and self.trees.inside(target):
                return [target], None
            return None, "not in the given trees"
        cands = [os.path.join(r, target) for r in self.roots]
        if kind == "include_all":
            found = [c for c in cands if os.path.isfile(c)]
            if len(found) > 1:
                return None, ("include_all reads each of %s in the BBPATH order, which the check "
                              "does not establish" % ", ".join(self.trees.show(f) for f in found))
            return (found, None) if found else (None, "not in the given trees")
        local = os.path.join(os.path.dirname(here), target)
        if os.path.isfile(local) and self.trees.inside(local):
            return [local], None
        found, why = self.pick(cands, target)
        if found:
            return [found], None
        return None, why or "not in the given trees"

    def resolve_class(self, name, classtype):
        """(class file BitBake reads, None) or (None, why): classes-<type>/
        along BBPATH first, then classes/, as BitBake's inherit looks."""
        if os.path.isabs(name):
            if os.path.isfile(name) and self.trees.inside(name):
                return name, None
            return None, "not in the given trees"
        rels = [name] if name.endswith(".bbclass") else [
            os.path.join(d, name + ".bbclass") for d in ("classes-" + classtype, "classes")]
        for rel in rels:
            found, why = self.pick([os.path.join(r, rel) for r in self.roots], rel)
            if found or why:
                return found, why
        return None, Missing("no %s in the given trees" % " or ".join(rels))

    def inherit(self, names, where, store, depth, defer, classtype):
        try:
            names = store.expand(names, where, ("inherit",))
        except InputError as e:
            self.unknown("%s: the class list is not resolved (%s); its classes are not read and "
                         "can set any variable" % (where, e), store)
            return
        try:
            later, _ = store.get("BB_DEFER_BBCLASSES")
        except InputError as e:
            self.unknown("%s: BB_DEFER_BBCLASSES is not resolved (%s), so when BitBake reads %s "
                         "is not established" % (where, e, names), store)
            later = None
        later = (later or "").split()
        for name in names.split():
            if defer or name in later:
                store.deferred.append((name, where))
            else:
                self.load_class(name, where, store, depth, classtype)

    def load_class(self, name, where, store, depth, classtype, optional=False):
        found, why = self.resolve_class(name, classtype)
        if found is None:
            if not optional or not isinstance(why, Missing):
                self.unknown("%s: inherit %s is not read: %s; the class can set any variable"
                             % (where, name, why), store)
            return
        real = os.path.realpath(found)
        if real in store.inherited:
            return
        store.inherited.add(real)
        self.parse(found, store, None, depth + 1, classtype)

    def global_inherits(self, store):
        """The classes BitBake inherits into every recipe after the
        configuration: base (oe-core's when no given tree has one), then
        INHERIT."""
        self.load_class("base", "the base class", store, 0, "global", optional=True)
        try:
            names, where = store.get("INHERIT")
        except InputError as e:
            self.unknown("INHERIT is not resolved (%s); the global classes it names are not read "
                         "and can set any variable" % e, store)
            return
        for name in (names or "").split():
            self.load_class(name, where, store, 0, "global")

    def finalize(self, store):
        """Reads the deferred classes, as BitBake does after the recipe and
        every bbappend."""
        store.deferring = True
        for _ in range(64):
            if not store.deferred:
                break
            pending, store.deferred = store.deferred, []
            for name, where in pending:
                self.load_class(name, where, store, 0, "recipe")
        store.deferring = False
        if store.deferred:
            raise InputError("inherit_defer chain longer than 64 rounds")

    def parse(self, path, store, layerdir=None, depth=0, classtype="recipe"):
        if depth > 20:
            raise InputError("%s: include depth over 20" % self.trees.show(path))
        if depth == 0:
            store.top = path
            store.tops.append(path)
        for kind, n, text in logical_lines(path):
            where = "%s:%d" % (self.trees.show(path), n)
            # A make task a bbappend sets, itself or through a file it
            # requires, includes or inherits, or any MAKEFLAGS or exported M
            # or CONFIG, can give make arguments EXTRA_OEMAKE does not show.
            route = make_route(kind, text)
            if route and (store.top.endswith(".bbappend")
                          or not route.startswith(("defines", "sets do_", "sets oe_", "deltask",
                                                   "EXPORT_FUNCTIONS", "unsets do_",
                                                   "unsets oe_"))):
                store.makeroute.append("%s %s (%s)" % (where, route, text))
            # Before any form is skipped (flags, functions, statements read
            # as inert): python BitBake runs as it parses can set anything.
            why = parse_time_python(kind, text)
            if not why and kind != "func":
                via = store.python_source(immediate_text(text))
                if via:
                    why = ("inline python reached through ${%s}, which BitBake expands as it "
                           "reads the line" % via)
            if why:
                store.anon.append(where if kind == "func" and ANON_PY.match(text)
                                  else "%s (%s)" % (where, why))
            if kind == "func":
                if PATCH_FUNC.match(text):
                    store.patchtask.append("%s: %s defines do_patch or runs code in it, so what "
                                           "the task applies is not established" % (where, text))
                continue
            m = INCLUDE.match(text)
            if m:
                found = None
                try:
                    target = store.expand(m.group(2), where, ("include",))
                    found, why = self.resolve(target, path, m.group(1))
                except InputError as e:
                    why = str(e)
                if found:
                    for f in found:
                        self.parse(f, store, layerdir, depth + 1, classtype)
                else:
                    self.unknown("%s (%s at %s) is not read: %s; it can set any variable"
                                 % (m.group(2), m.group(1), where, why), store)
                continue
            m = INHERIT_STMT.match(text)
            if m:
                self.inherit(m.group(2), where, store, depth, m.group(1) == "inherit_defer",
                             classtype)
                continue
            if ADDHANDLER.match(text) or text.startswith("@"):
                continue
            m = re.match(r"^unset\s+([^\s\[\]]+)$", text)
            if m:
                store.touch(m.group(1), where)
                store.record(m.group(1), "unset", "", where)
                store.ops.setdefault(m.group(1), []).append(("unset", "", where))
                if ":" not in m.group(1):
                    store.raws.pop(m.group(1), None)
                if m.group(1).partition(":")[0] == "do_patch":
                    store.patchtask.append("%s: unset do_patch removes the task's function"
                                           % where)
                continue
            m = TASK_STMT.match(text)
            if m and m.group(1) == "deltask":
                try:
                    tasks = store.expand(m.group(2), where, ("deltask",)).split()
                except InputError as e:
                    store.patchtask.append("%s: the task list of deltask is not resolved (%s), "
                                           "so whether it deletes do_patch is not established"
                                           % (where, e))
                    continue
                # BitBake names a task given without do_ as do_<name>.
                if any((t if t.startswith("do_") else "do_" + t) == "do_patch" for t in tasks):
                    store.patchtask.append("%s: deltask deletes do_patch, the task that applies "
                                           "the patches" % where)
                continue
            m = re.match(r"^EXPORT_FUNCTIONS\s+(.+?)\s*$", text)
            if m and "do_patch" in m.group(1).split():
                store.patchtask.append("%s: EXPORT_FUNCTIONS exports do_patch, so the class's "
                                       "function replaces the task's body" % where)
                continue
            if INERT.match(text):
                continue
            m = ASSIGN.match(text)
            if not m:
                self.unknown("%s: a statement the check does not interpret (%s); it may set a "
                             "variable" % (where, text), store)
                continue
            if "${" in m.group("name").partition(":")[0]:
                self.unknown("%s: the variable name is an expansion BitBake resolves after "
                             "parsing, which the check does not (%s)" % (where, text), store)
                continue
            if m.group("flag"):
                flag = m.group("flag")[1:-1].strip()
                if m.group("name").partition(":")[0] == "do_patch" and flag in PATCH_FLAGS:
                    store.patchtask.append("%s: do_patch[%s] is set (%s), so whether BitBake "
                                           "runs do_patch as the task that applies the "
                                           "patches is not established" % (where, flag, text))
                continue
            val, quoted = unquote(m.group("val"))
            if not quoted:
                store.record(m.group("name"), "err", "%s: unquoted value: %s" % (where, text),
                             where)
                store.ops.setdefault(m.group("name"), []).append(
                    ("err", "%s: unquoted value: %s" % (where, text), where))
                continue
            if layerdir:
                val = val.replace("${LAYERDIR}", layerdir)
            store.assign(m.group("name"), m.group("op"), val, where)


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def is_sm_recipe_file(path):
    return re.match(r"^%s(_[^/]*)?\.(bb|bbappend)$" % re.escape(PN), os.path.basename(path)) \
        is not None


def layer_files(root):
    base = os.path.join(root, LAYER_DIR)
    found = []
    for dirpath, dirnames, filenames in os.walk(base):
        dirnames.sort()
        for f in sorted(filenames):
            if f.endswith((".bb", ".bbappend", ".inc", ".bbclass", ".conf", ".conf.template")):
                found.append(os.path.join(dirpath, f))
    return found


def check_lock(report, sm, manifest):
    ok = True
    cfg = sm["sm_config"] + ".cfg"
    if os.path.basename(sm["sm_config_file"]) != cfg:
        report.add("FAIL", "lock", "sm_config_file %s does not end in %s" % (sm["sm_config_file"], cfg))
        ok = False
    if sm["sm_tag"] != manifest["manifest_tag"]:
        report.add("FAIL", "lock", "sm_tag %s is not manifest.lock's manifest_tag %s"
                   % (sm["sm_tag"], manifest["manifest_tag"]))
        ok = False
    if not SHA1.match(sm["sm_commit"]):
        report.add("FAIL", "lock", "sm_commit %s is not a 40-hex commit" % sm["sm_commit"])
        ok = False
    if ok:
        report.add("PASS", "lock", "sm.lock parses (key=value, no duplicate key); sm_config_file "
                   "%s ends in %s; sm_tag %s equals manifest_tag" % (sm["sm_config_file"], cfg, sm["sm_tag"]))


def own_recipe_file(path):
    return is_sm_recipe_file(path) or os.path.basename(os.path.dirname(path)) == PN


def layer_scope(report, trees, parser, conf, root):
    """The real paths of every file BitBake reads into the recipe from the
    layer: its recipe files, what they include and inherit, and the classes
    a configuration file of the layer INHERITs (BitBake inherits those into
    every recipe), followed through the given trees. A file that cannot be
    found or chosen is an UNKNOWN."""
    def unknown(msg):
        report.add("UNKNOWN", "layer-override", msg)

    todo = []
    for path in layer_files(root):
        if own_recipe_file(path):
            todo.append((path, "recipe"))
        elif path.endswith((".conf", ".conf.template")):
            for kind, n, text in logical_lines(path):
                m = ASSIGN.match(text) if kind == "stmt" else None
                if not m or m.group("flag"):
                    continue
                base, _, suffix = m.group("name").partition(":")
                if base != "INHERIT" or "remove" in suffix.split(":"):
                    continue
                where = "%s:%d" % (trees.show(path), n)
                try:
                    names = conf.expand(unquote(m.group("val"))[0], where, ("INHERIT",)).split()
                except InputError as e:
                    unknown("%s: INHERIT is not resolved (%s); BitBake inherits the classes it "
                            "names into %s and the check does not read them" % (where, e, PN))
                    continue
                for name in names:
                    found, why = parser.resolve_class(name, "global")
                    if found:
                        todo.append((found, "global"))
                    else:
                        unknown("%s: INHERIT %s is not read: %s; BitBake inherits it into %s"
                                % (where, name, why, PN))
    scope = set()
    while todo:
        path, ctype = todo.pop(0)
        real = os.path.realpath(path)
        if real in scope:
            continue
        scope.add(real)
        for kind, n, text in logical_lines(path):
            if kind != "stmt":
                continue
            where = "%s:%d" % (trees.show(path), n)
            m = INCLUDE.match(text)
            if m:
                found = None
                try:
                    found, why = parser.resolve(conf.expand(m.group(2), where, ("include",)),
                                                path, m.group(1))
                except InputError as e:
                    why = str(e)
                for f in found or ():
                    todo.append((f, ctype))
                if not found:
                    unknown("%s: %s %s is not read: %s; BitBake reads it into %s"
                            % (where, m.group(1), m.group(2), why, PN))
                continue
            m = INHERIT_STMT.match(text)
            if not m:
                continue
            try:
                names = conf.expand(m.group(2), where, ("inherit",)).split()
            except InputError as e:
                unknown("%s: the class list is not resolved (%s); BitBake reads the classes "
                        "into %s" % (where, e, PN))
                continue
            for name in names:
                found, why = parser.resolve_class(name, ctype)
                if found:
                    todo.append((found, ctype))
                else:
                    unknown("%s: inherit %s is not read: %s; BitBake reads it into %s"
                            % (where, name, why, PN))
    return scope


MODE_VAR = "SYSTEM_MANAGER_MONITOR_MODE"


def distro_mode_fault(m, text, sm, earlier):
    """Why the distro conf's SYSTEM_MANAGER_MONITOR_MODE line is not the one
    it may hold, a plain `= "<sm_monitor_mode>"`; None when it is."""
    if earlier:
        return "sets %s a second time (first at %s)" % (MODE_VAR, earlier[0])
    if re.match(r"^export\s", text):
        return "exports %s" % MODE_VAR
    if m.group("name") != MODE_VAR or m.group("flag"):
        return "sets %s through an override or a flag" % MODE_VAR
    if m.group("op") != "=":
        return "sets %s with %s, not a plain =" % (MODE_VAR, m.group("op"))
    val, quoted = unquote(m.group("val"))
    if not quoted or val != sm["sm_monitor_mode"]:
        return "sets %s to %s, not sm_monitor_mode \"%s\"" % (
            MODE_VAR, m.group("val").strip(), sm["sm_monitor_mode"])
    return None


def check_layer_override(report, trees, root, parser, conf, sm):
    """FAIL on any line of platform-image/ that pins the System Manager
    differently, with every file the recipe reads from it (includes,
    inherited classes, classes its configuration INHERITs) held to the
    recipe's rules; INFO every line that touches the recipe. The one
    exception is the distro conf's single plain SYSTEM_MANAGER_MONITOR_MODE
    assignment equal to sm_monitor_mode (docs/plans/379.md H1)."""
    bad = 0
    bbappends = []
    distro = os.path.realpath(os.path.join(root, DISTRO_CONF))
    mode_lines = []
    scope = layer_scope(report, trees, parser, conf, root)
    files = layer_files(root)
    listed = {os.path.realpath(p) for p in files}
    files += sorted(p for p in scope if p not in listed)
    for path in files:
        shown = trees.show(path)
        recipe = own_recipe_file(path) or os.path.realpath(path) in scope
        if own_recipe_file(path) and path.endswith(".bbappend"):
            bbappends.append(path)
        for kind, n, text in logical_lines(path):
            where = "%s:%d" % (shown, n)
            why = parse_time_python(kind, text) if recipe else None
            if why and kind == "func" and ANON_PY.match(text):
                report.add("FAIL", "layer-override", "%s anonymous python for %s (%s); bitbake "
                           "runs it at parse time and it can set any pin, and the check does "
                           "not evaluate python" % (where, PN, text))
                bad += 1
                continue
            if why:
                report.add("FAIL", "layer-override", "%s python that runs at parse time for %s "
                           "(%s: %s); it can set any pin, and the check does not evaluate "
                           "python" % (where, PN, why, text))
                bad += 1
                continue
            route = make_route(kind, text)
            if route and (recipe or "pn-" + PN in text):
                report.add("FAIL", "layer-override", "%s %s for %s (%s); make takes its "
                           "arguments from the recipe's EXTRA_OEMAKE only" % (where, route, PN, text))
                bad += 1
                continue
            m = ASSIGN.match(text) if kind == "stmt" else None
            um = re.match(r"^unset\s+([^\s\[\]]+)$", text) if kind == "stmt" else None
            ubase = um.group(1).partition(":")[0] if um else None
            if ubase and (ubase in GLOBAL_SM_VARS or ((recipe or "pn-" + PN in um.group(1))
                                                      and pin_var(ubase))):
                report.add("FAIL", "layer-override", "%s unsets %s for %s (%s); the image "
                           "would not build sm.lock's pins" % (where, ubase, PN, text))
                bad += 1
                continue
            om = OLD_OVERRIDE.match(m.group("name").partition(":")[0]) if m else None
            if om and (recipe or PN in text) and (pin_var(om.group(1))
                                                  or om.group(1) in GLOBAL_SM_VARS):
                report.add("FAIL", "layer-override", "%s uses the old override syntax on a pin "
                           "for %s (%s); the check does not resolve it" % (where, PN, text))
                bad += 1
                continue
            if not m:
                if recipe or PN in text:
                    report.add("INFO", "layer-override", "%s touches %s: %s" % (where, PN, text))
                continue
            name, op = m.group("name"), m.group("op")
            base, _, suffix = name.partition(":")
            quals = suffix.split(":") if suffix else []
            pn_scoped = "pn-" + PN in quals
            if base == MODE_VAR and distro and os.path.realpath(path) == distro:
                why = distro_mode_fault(m, text, sm, mode_lines)
                mode_lines.append(where)
                if why:
                    report.add("FAIL", "layer-override", "%s %s (%s); the distro conf sets it "
                               "once, plainly, to sm_monitor_mode" % (where, why, text))
                    bad += 1
                else:
                    report.add("PASS", "layer-override", "%s sets %s to sm_monitor_mode %s, the "
                               "one assignment of it the layer makes" % (where, MODE_VAR,
                                                                        sm["sm_monitor_mode"]))
                continue
            if base in GLOBAL_SM_VARS:
                report.add("FAIL", "layer-override", "%s sets %s for %s (%s); the layer never "
                           "sets it" % (where, base, PN, text))
                bad += 1
                continue
            if base == "EXTRA_OEMAKE" and (recipe or pn_scoped) and re.search(
                    r"(?:^|[\s\"'])(?:M|CONFIG)\s*(?::{1,3}|[?+!])?=|\$\{", m.group("val")):
                report.add("FAIL", "layer-override", "%s passes M= or CONFIG= to make for %s (%s); "
                           "make takes them from the locked SYSTEM_MANAGER_* variables only"
                           % (where, PN, text))
                bad += 1
                continue
            pin = base in PIN_VARS or base.startswith("SRCREV_")
            if pin and (recipe or pn_scoped):
                verdict = None
                if base == "SRC_URI":
                    ops = [q for q in quals if q != "pn-" + PN]
                    val, _ = unquote(m.group("val"))
                    items = val.split()
                    additive = op in ("+=", "=+", ".=", "=.") or (
                        op == "=" and ops in (["append"], ["prepend"]))
                    # An :append, .= or =+ on an :append runs into the last
                    # item; a :prepend, =. or += on a :prepend into the first.
                    joined = False
                    if val and (op == ".=" or (op in ("=", "=+") and ops == ["append"])):
                        joined = not val[0].isspace()
                    elif val and (op == "=." or (op in ("=", "+=") and ops == ["prepend"])):
                        joined = not val[-1].isspace()
                    if not additive or (ops and ops not in (["append"], ["prepend"])):
                        verdict = "sets SRC_URI as a replacement"
                    elif ops and quals[0] != ops[0]:
                        verdict = "sets SRC_URI through an override variable"
                    elif joined:
                        verdict = "joins text onto an existing SRC_URI item"
                    elif any(not i.startswith("file://") for i in items):
                        verdict = "adds a SRC_URI item that is not file://"
                    elif any("${" in i for i in items):
                        # file://${X} can expand to several items, one of
                        # them not file://.
                        verdict = ("adds a SRC_URI item that holds an expansion, which the "
                                   "check does not resolve here and which can add an item "
                                   "that is not file://")
                else:
                    verdict = "sets %s" % base
                if verdict:
                    report.add("FAIL", "layer-override", "%s %s for %s (%s); the image would not "
                               "build sm.lock's pins" % (where, verdict, PN, text))
                    bad += 1
                    continue
            if recipe or pn_scoped or PN in text:
                report.add("INFO", "layer-override", "%s touches %s: %s" % (where, PN, text))
    if not bad:
        report.add("PASS", "layer-override", "no file under %s/ sets SRCREV, SRCBRANCH, a "
                   "replacement SRC_URI, PV, PREFERRED_VERSION_%s, SYSTEM_MANAGER_CONFIG or "
                   "SYSTEM_MANAGER_MONITOR_MODE (but the distro conf's one plain assignment "
                   "of sm_monitor_mode) for %s, and no %s file of it, nor a file it "
                   "includes or inherits or a class its configuration INHERITs, holds python "
                   "that runs at parse time" % (LAYER_DIR, PN, PN, PN))
    return bbappends


def fep_tokens(trees, parser, store, path):
    """FILESEXTRAPATHS as the bbappend leaves it: (None, None) when it never
    sets it, (tokens, None) with the value split the way base_set_filespath
    splits it, PRIOR standing for the value it had before the bbappend (the
    recipe's, the configuration's and other bbappends'), or (None, why) for
    a form the check does not resolve. := and = replace, .= =. += =+ apply
    in place, :prepend and :append (and the old _prepend and _append) apply
    after every other operation, the last :prepend first. The files the
    bbappend includes are read in place, in parse order, with THISDIR their
    own directory; a file it cannot read, a class that sets either variable,
    FILESPATH itself and an unset leave the value unresolved."""
    st = {"base": [MARK], "pre": [], "post": [], "touched": False}
    why = fep_walk(trees, parser, store, path, st, 0)
    if why is not None:
        return None, why
    if not st["touched"]:
        return None, None
    value = "".join(st["pre"] + st["base"] + st["post"]).replace("__default:", "")
    return [PRIOR if MARK in t else t for t in value.split(":") if t != ""], None


def search_var(name):
    """(SEARCH_VARS member or None, override suffix) for a variable name;
    the old _prepend and _append forms read as :prepend and :append."""
    var, _, suffix = name.partition(":")
    for sv in SEARCH_VARS:
        if var == sv:
            return sv, suffix
        if var in (sv + "_prepend", sv + "_append"):
            return sv, ":".join([var[len(sv) + 1:]] + ([suffix] if suffix else []))
    return None, suffix


def fep_walk(trees, parser, store, path, st, depth):
    """Applies path's FILESEXTRAPATHS operations to st, following its
    includes; None, or why the value is not resolved."""
    if depth > 20:
        return "%s: include depth over 20" % trees.show(path)
    here = os.path.dirname(path)
    for kind, n, text in logical_lines(path):
        if kind != "stmt":
            continue
        where = "%s:%d" % (trees.show(path), n)
        m = INCLUDE.match(text)
        if m:
            found = None
            try:
                found, why = parser.resolve(store.expand(m.group(2), where, ("include",)), path,
                                            m.group(1))
            except InputError as e:
                why = str(e)
            if not found:
                return ("%s: %s %s is not read (%s), and it can set FILESEXTRAPATHS or FILESPATH"
                        % (where, m.group(1), m.group(2), why))
            for f in found:
                why = fep_walk(trees, parser, store, f, st, depth + 1)
                if why is not None:
                    return why
            continue
        m = INHERIT_STMT.match(text)
        if m:
            try:
                names = store.expand(m.group(2), where, ("inherit",)).split()
            except InputError as e:
                return ("%s: the class list is not resolved (%s), and a class can set "
                        "FILESEXTRAPATHS or FILESPATH" % (where, e))
            for name in names:
                found, why = parser.resolve_class(name, "recipe")
                if not found:
                    return ("%s: inherit %s is not read (%s), and it can set FILESEXTRAPATHS or "
                            "FILESPATH" % (where, name, why))
                scratch = {"base": [MARK], "pre": [], "post": [], "touched": False}
                why = fep_walk(trees, parser, store, found, scratch, depth + 1)
                if why is not None:
                    return why
                if scratch["touched"]:
                    return ("%s: class %s sets FILESEXTRAPATHS; where its operations fall (once "
                            "per recipe, deferred or not) is not resolved"
                            % (where, trees.show(found)))
            continue
        m = re.match(r"^unset\s+([^\s\[\]]+)$", text)
        if m and search_var(m.group(1))[0]:
            return "%s: %s: an unset of the search path the check does not resolve" % (where, text)
        m = ASSIGN.match(text) if kind == "stmt" else None
        if not m or m.group("flag"):
            continue
        name = m.group("name")
        var, suffix = search_var(name)
        if var is None:
            continue
        op = m.group("op")
        if var != FEP:
            return ("%s: %s %s sets the search path itself, which the check does not resolve"
                    % (where, name, op))
        st["touched"] = True
        val, _ = unquote(m.group("val"))
        if "${THISDIR}" in val:
            # THISDIR is the directory of the file BitBake is reading (FILE)
            # only while that file is read: := expands it there, every other
            # operator keeps the reference and BitBake expands it later, when
            # FILE names another file (the recipe), so this file's directory
            # is not the one searched.
            if op != ":=":
                return ("%s: %s %s %s: ${THISDIR} in a deferred assignment expands when "
                        "BitBake reads the value, not in this file, and the check does not "
                        "establish the directory it names then" % (where, name, op, val))
            moved = [v for v in ("THISDIR", "FILE") if store.has(v)]
            if moved:
                return ("%s: %s is set in the files read, so ${THISDIR} is not established "
                        "as this file's directory" % (where, moved[0]))
            val = val.replace("${THISDIR}", here)
        if "${" in val:
            return "%s: %s %s %s: the check does not expand it" % (where, name, op, val)
        base = st["base"]
        if suffix in ("prepend", "append") and op in ("=", ":="):
            if suffix == "prepend":
                st["pre"].insert(0, val)
            else:
                st["post"].append(val)
        elif suffix:
            return ("%s: %s %s: an override-qualified, :remove or combined form the "
                    "check does not resolve" % (where, name, op))
        elif op in ("=", ":="):
            st["base"] = [val]
        elif op == ".=":
            base.append(val)
        elif op == "=.":
            base.insert(0, val)
        elif op == "+=":
            base += [" ", val]
        elif op == "=+":
            st["base"] = [val, " "] + base
        elif MARK in base:
            return ("%s: %s %s takes effect only if FILESEXTRAPATHS is not set before "
                    "the bbappend, which the check does not establish" % (where, name, op))
    return None


def override_copies(dirs, name):
    """Copies of name in a subdirectory of a search directory: BitBake looks
    in <dir>/<override>/ for every FILESOVERRIDES entry before any <dir>/."""
    out = []
    for d in dirs:
        out += sorted(glob.glob(os.path.join(glob.escape(d), "*", glob.escape(name))))
    return [p for p in out if os.path.isfile(p)]


def locate(trees, name, contributors):
    """(path of the copy of file://name BitBake fetches, None), or (None, why
    it is not established). contributors: [(bbappend, tokens, why)] for every
    bbappend BitBake reads for the recipe that sets FILESEXTRAPATHS."""
    bad = [why for _, _, why in contributors if why]
    if bad:
        return None, bad[0]
    if not contributors:
        return None, ("no bbappend BitBake reads sets FILESEXTRAPATHS, so BitBake looks for it "
                      "in the recipe's directory, which the check does not read")
    if len(contributors) == 1:
        tokens = contributors[0][1]
        known = []
        found = None
        for t in tokens:
            if t is PRIOR:
                break
            known.append(t)
            if os.path.isfile(os.path.join(t, name)):
                found = os.path.join(t, name)
                break
        if found is None:
            return None, ("no directory %s's FILESEXTRAPATHS names ahead of %s holds it"
                          % (trees.show(contributors[0][0]),
                             "the value it had before (the recipe's and the configuration's, "
                             "which the check does not read)" if PRIOR in tokens
                             else "the recipe's directory, which the check does not read"))
        copies = [found] + override_copies([t for t in tokens if t is not PRIOR], name)
    else:
        for bba, tokens, _ in contributors:
            if PRIOR in tokens[:-1] or tokens[-1:] != [PRIOR]:
                return None, ("%s sets FILESEXTRAPATHS other than by :prepend while %d "
                              "bbappends set it, and the order BitBake parses them in is not "
                              "established" % (trees.show(bba), len(contributors)))
        dirs = [t for _, tokens, _ in contributors for t in tokens if t is not PRIOR]
        copies = [os.path.join(d, name) for d in dirs if os.path.isfile(os.path.join(d, name))]
        if not copies:
            return None, "no directory the FILESEXTRAPATHS of %s names holds it" % ", ".join(
                trees.show(b) for b, _, _ in contributors)
        copies += override_copies(dirs, name)
    differ = [p for p in copies if sha256(p) != sha256(copies[0])]
    if differ:
        return None, ("%s and %s are different copies and which one BitBake fetches depends on "
                      "%s" % (trees.show(copies[0]), trees.show(differ[0]),
                              "FILESOVERRIDES" if len(contributors) == 1
                              else "the order it parses the bbappends in"))
    return copies[0], None


def url_parts(item):
    """(scheme, path, {parameter: value}) of a SRC_URI word as BitBake's
    decodeurl splits it (scheme None for a word that is no URL; the last of
    a repeated parameter wins). Raises InputError for a parameter with no
    value, which BitBake rejects."""
    scheme, sep, rest = item.partition("://")
    if not sep:
        return None, item, {}
    path, _, params = rest.partition(";")
    parm = {}
    for p in params.split(";"):
        if not p:
            continue
        if "=" not in p:
            raise InputError("its parameter %s has no value, which BitBake rejects" % p)
        key, _, value = p.partition("=")
        parm[key] = value
    return scheme, urllib.parse.unquote(path), parm


def patch_applies(path, parm):
    """(True, None) when OE's patch step applies the fetched file as a
    patch unchanged, (False, None) when it does not apply it, or (None, why)
    when the check cannot tell or cannot compare what it applies: an apply=
    value that is not a boolean, a parameter that makes the patch step skip
    it by date, revision or version or apply it in another directory or at
    another strip level, and a compressed patch."""
    base, ext = os.path.splitext(path)
    packed = ext in COMPRESSED
    if packed:
        ext = os.path.splitext(base)[1]
    if "apply" in parm:
        value = parm["apply"].lower()
        if value in APPLY_FALSE:
            return False, None
        if value not in APPLY_TRUE:
            return None, ("apply=%s is not a value BitBake reads as yes or no" % parm["apply"])
    elif ext not in (".patch", ".diff"):
        return False, None
    conds = [k for k in PATCH_CONDS if k in parm
             and not (k in ("striplevel", "pnum") and parm[k] == "1")]
    if conds:
        return None, ("its %s parameter decides whether or how BitBake applies it, which the "
                      "check does not evaluate" % ", ".join(k + "=" for k in conds))
    if packed:
        return None, ("BitBake applies it decompressed, and the check compares only the bytes "
                      "of an uncompressed patch")
    return True, None


def bbappend_patches(trees, path, contributors, store):
    """[(file:line, patch path or None, SRC_URI word, None or why it is not
    counted)] for every patch BitBake applies that a bbappend adds, in its
    own text or in a file it requires, includes or inherits (the SRC_URI
    operations the parser recorded with the bbappend as their top file).
    Each value is expanded before its words and their parameters are read,
    as BitBake does; contributors as for locate."""
    here = os.path.dirname(path)
    real = os.path.realpath(path)
    if not any(os.path.realpath(t) == real for t in store.tops):
        return [(trees.show(path), None, "SRC_URI", "the check did not parse the bbappend "
                 "for the recipe, so the patches it adds are not known")]
    out = []
    for name, op, raw, where, top, late in store.srcuri:
        if late or top is None or os.path.realpath(top) != real:
            continue
        base, _, suffix = name.partition(":")
        if base != "SRC_URI" or op in ("err", "unset") or "remove" in suffix.split(":"):
            continue
        try:
            words = store.expand(raw, where, ("SRC_URI",)).split()
        except InputError as e:
            out.append((where, None, raw.strip(), "the SRC_URI value does not expand, so the "
                        "patches it adds are not known: %s" % e))
            continue
        for item in words:
            try:
                scheme, name, parm = url_parts(item)
            except InputError as e:
                out.append((where, None, item, str(e)))
                continue
            if scheme is None:
                continue
            applies, why = patch_applies(name, parm)
            if why is not None:
                out.append((where, None, item, why))
                continue
            if not applies:
                continue
            if scheme != "file":
                out.append((where, None, item, "BitBake fetches it over %s://, not from a file "
                            "the check can hash" % scheme))
                continue
            dirs = [d for _, tokens, _ in contributors for d in tokens or () if d is not PRIOR]
            dirs += [os.path.join(here, "files"), os.path.join(here, PN)]
            if all(why is None for _, _, why in contributors) \
                    and not any(os.path.isfile(os.path.join(d, name)) for d in dirs) \
                    and not override_copies(dirs, name):
                raise InputError("%s: file://%s is in no directory the bbappends name (%s)"
                                 % (where, name, ", ".join(trees.show(d) for d in dirs)))
            found, why = locate(trees, name, contributors)
            out.append((where, found, item, None if why is None else
                        "the copy BitBake fetches is not established: %s" % why))
    return out


def patch_targets(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return [line[6:].split("\t")[0].strip() for line in f if line.startswith("+++ b/")]


def image_only_reason(root, path):
    """One line on why an image-only patch has no system-manager/ twin."""
    targets = patch_targets(path)
    if any(t.endswith("makefiles/build_info.mak") for t in targets):
        sm_build = os.path.join(root, SM_BUILD)
        mak = shim = None
        if os.path.isfile(sm_build):
            with open(sm_build, encoding="utf-8") as f:
                for n, line in enumerate(f, 1):
                    if mak is None and "build_info.mak" in line:
                        mak = n
                    if shim is None and "shim/date" in line:
                        shim = n
        if mak and shim:
            return ("it fixes the build date for bitbake; the standalone build pins it "
                    "differently, with a `date` shim that answers at SOURCE_DATE_EPOCH "
                    "(%s:%d, the shim at line %d)" % (SM_BUILD, mak, shim))
        return "it fixes the build date; %s holds no build_info.mak counterpart" % SM_BUILD
    return "no standalone counterpart is recorded for it (it changes %s)" % (
        ", ".join(targets) or "no file")


def check_image_delta(report, trees, root, bbappends, strict, pv, gate, removed, parser, store,
                      final):
    """pv: the version of the recipe the image builds (the meta-imx recipe's
    file name), or None when it is not known; a bbappend's patches count as
    carried only when BitBake reads the bbappend (gate: BBFILES,
    BBFILES_DYNAMIC, BBMASK), it applies to that recipe, and no SRC_URI:remove
    BitBake applies to the recipe takes the patch out (removed: (item ->
    file:line, None), or (None, why the removals are not known)), and the patch
    is a word of the final SRC_URI whatever order BitBake parses the
    bbappends in (final: (words, None) or (None, why not established), as
    final_src_uri returns)."""
    gone, unknown = removed
    words, final_why = final
    carried = {}
    read = []

    def reads(bba):
        stem = os.path.basename(bba)[:-len(".bbappend")]
        return gate.why_not(bba) is None and (stem == PN + "_%" or (
            pv is not None and applies(bba, pv)))
    for bba in bbappends:
        excluded = gate.why_not(bba)
        if excluded is not None:
            report.add("INFO", "image-delta", "%s: the patches it adds are not counted as "
                       "carried: BitBake never reads it: %s" % (trees.show(bba), excluded))
            continue
        stem = os.path.basename(bba)[:-len(".bbappend")]
        if stem != PN + "_%" and (pv is None or not applies(bba, pv)):
            why = ("it applies to no %s recipe of version %s" % (PN, pv) if pv is not None else
                   "the version of the recipe the image builds is not known (--tree-only, or "
                   "no single meta-imx recipe), so whether it applies is not established")
            report.add("INFO", "image-delta", "%s: the patches it adds are not counted as "
                       "carried: %s" % (trees.show(bba), why))
            continue
        read.append(bba)
    # Every bbappend BitBake reads for the recipe, in any tree, can move the
    # search path, not only the layer's.
    contributors = []
    for bba in sorted(set(read) | {p for p in sm_bbappends(trees) if reads(p)}):
        tokens, why = fep_tokens(trees, parser, store, bba)
        if tokens is not None or why is not None:
            contributors.append((bba, tokens, why))
    fp = [w for name, w in store.search if search_var(name)[0] == "FILESPATH"]
    if fp:
        contributors.append((None, None, "FILESPATH is set at %s, which replaces the search "
                             "path the check resolves" % fp[0]))
    if store.late:
        contributors.append((None, None, "%s sets %s after every bbappend (a deferred class), "
                             "which the check does not resolve" % (store.late[0][1],
                                                                    store.late[0][0])))
    for bba in read:
        for where, p, word, why in bbappend_patches(trees, bba, contributors, store):
            if why is not None:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "%s" % (word, where, why))
                continue
            if store.patchtask:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "%s" % (trees.show(p), where, store.patchtask[0]))
                continue
            if unknown is not None:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "a SRC_URI:remove the check cannot resolve may take it out (%s)"
                           % (trees.show(p), where, unknown))
                continue
            if word in gone:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "SRC_URI:remove at %s takes %s out" % (trees.show(p), where,
                                                                 gone[word], word))
                continue
            if words is None:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "whether it is in the final SRC_URI is not established: %s"
                           % (trees.show(p), where, final_why))
                continue
            if word not in words:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "%s is not in the final SRC_URI (a later assignment or unset "
                           "replaces it, or an :append or .= joins onto it)"
                           % (trees.show(p), where, word))
                continue
            order = src_uri_order(store, bba)
            if order is not None:
                report.add("INFO", "image-delta", "%s (added at %s) is not counted as carried: "
                           "whether it is in the final SRC_URI is not established: %s"
                           % (trees.show(p), where, order))
                continue
            carried.setdefault(sha256(p), []).append((where, p))
    ours = sorted(glob.glob(os.path.join(root, SM_PATCHES, "*.patch")))
    hashes = set()
    for p in ours:
        h = sha256(p)
        hashes.add(h)
        name = trees.show(p)
        if h in carried:
            where, q = carried[h][0]
            report.add("PASS", "image-delta", "%s is carried by the image route as %s (added "
                       "at %s, same SHA-256)" % (name, trees.show(q), where))
        else:
            report.add("FAIL" if strict else "INFO", "image-delta",
                       "%s is not carried by the image route: no patch the %s bbappend adds "
                       "has its SHA-256 %s"
                       % (name, PN, h[:16]))
    for h, adds in sorted(carried.items()):
        if h in hashes:
            continue
        for where, q in adds:
            report.add("INFO", "image-delta", "%s (added at %s) is image-only: %s"
                       % (trees.show(q), where, image_only_reason(root, q)))


def vkey(v):
    return [(0, int(t), "") if t.isdigit() else (1, 0, t) for t in re.findall(r"\d+|[A-Za-z]+", v)]


def glob_match(pattern, path):
    """BitBake's BBFILES glob: * never crosses a /."""
    pp, sp = pattern.split("/"), path.split("/")
    return len(pp) == len(sp) and all(fnmatch.fnmatchcase(s, p) for p, s in zip(pp, sp))


def recipe_pv(trees, path, parser):
    store = Store()
    parser.parse(path, store)
    parser.finalize(store)
    pv, where = store.get("PV") if store.has("PV") else (None, None)
    if pv:
        return pv, where
    stem = os.path.basename(path)[:-3]
    return (stem.split("_", 1)[1] if "_" in stem else "1.0"), "the file name"


def layer_info(trees, parser, cache, path):
    """(layer root, Store) for the layer holding path, or (None, None)."""
    d = os.path.dirname(os.path.realpath(path))
    while trees.inside(d) or any(d == r for _, r in trees.trees):
        conf = os.path.join(d, "conf", "layer.conf")
        if os.path.isfile(conf):
            if d not in cache:
                store = Store()
                parser.parse(conf, store, layerdir=d)
                cache[d] = store
            return d, cache[d]
        if any(d == r for _, r in trees.trees):
            break
        d = os.path.dirname(d)
    return None, None


class ReadGate:
    """Which recipes and bbappends BitBake reads. BBMASK comes from the confs
    read (every layer.conf of the given trees, then the machine and distro
    confs): an entry is a regular expression searched in the file's path, as
    BitBake does, and a match masks the recipe or bbappend. A bbappend counts
    only when its own layer.conf's BBFILES, or a BBFILES_DYNAMIC entry whose
    collection a layer.conf read declares, matches it."""

    def __init__(self, trees, parser, conf):
        self.trees, self.parser, self.cache = trees, parser, {}
        self.collections = set()
        for lr in parser.roots:
            try:
                _, st = layer_info(trees, parser, self.cache, os.path.join(lr, "conf", "x"))
                cols, _ = st.get("BBFILE_COLLECTIONS")
            except InputError as e:
                # Its collections are not known, so a BBFILES_DYNAMIC entry
                # that names one cannot be decided either way.
                self.parser.unknown("the collections of %s are not known: %s"
                                    % (trees.show(os.path.join(lr, "conf", "layer.conf")), e))
                continue
            self.collections.update((cols or "").split())
        val, where = conf.get("BBMASK")
        self.masks = []
        for m in (val or "").split():
            try:
                self.masks.append((re.compile(m), m, where))
            except re.error as e:
                raise InputError("%s: BBMASK entry %s is not a regular expression (%s)"
                                 % (where, m, e))

    def masked(self, path):
        """None, or which BBMASK entry masks path."""
        real = os.path.realpath(path)
        for rx, m, where in self.masks:
            if rx.search(real):
                return "BBMASK entry %s (BBMASK set at %s) masks it" % (m, where)
        return None

    def why_not(self, bbappend):
        """None when BitBake reads the bbappend, else why it does not."""
        why = self.masked(bbappend)
        if why is not None:
            return why
        real = os.path.realpath(bbappend)
        lr, st = layer_info(self.trees, self.parser, self.cache, bbappend)
        if lr is None:
            return "no conf/layer.conf above it"
        files, _ = st.get("BBFILES")
        if any(glob_match(p, real) for p in (files or "").split()):
            return None
        dyn, dyn_where = st.get("BBFILES_DYNAMIC")
        for e in (dyn or "").split():
            col, _, pat = e.partition(":")
            if not glob_match(pat, real):
                continue
            neg = col.startswith("!")
            col = col.lstrip("!")
            if (col in self.collections) != neg:
                return None
            return ("its BBFILES_DYNAMIC entry (%s) needs collection %s %s BBLAYERS, and the "
                    "layer.conf files read say otherwise" % (dyn_where, col,
                                                            "out of" if neg else "in"))
        return "no BBFILES entry of %s matches it" % self.trees.show(
            os.path.join(lr, "conf", "layer.conf"))


def sm_bbappends(trees):
    """Every imx-system-manager bbappend of the given trees (the repository's
    under platform-image/ only)."""
    for label, troot in trees.trees:
        top = os.path.join(troot, LAYER_DIR) if label == "repo" else troot
        for dirpath, dirnames, filenames in os.walk(top):
            dirnames[:] = sorted(d for d in dirnames if d != ".git")
            for f in sorted(filenames):
                p = os.path.join(dirpath, f)
                if f.endswith(".bbappend") and is_sm_recipe_file(p):
                    yield p


def src_uri_removed(store):
    """({SRC_URI word: file:line of the :remove}, None) for every
    SRC_URI:remove in the store that can apply to the recipe (one scoped to
    another recipe's pn- override does not), or (None, why) when one cannot
    be expanded. BitBake drops every word of the final SRC_URI equal to a
    removed word."""
    gone = {}
    for suffix, val, where in store.removes.get("SRC_URI", []):
        quals = suffix.split(":")
        if any(q.startswith("pn-") and q != "pn-" + PN for q in quals):
            continue
        try:
            words = store.expand(val, where, ("SRC_URI",)).split()
        except InputError as e:
            return None, str(e)
        for w in words:
            gone.setdefault(w, where)
    return gone, None


# The recipe's own SRC_URI when the check did not read the recipe
# (--tree-only): one opaque word no file:// item can equal.
RECIPE_WORD = "\x00recipe-src-uri\x00"


def is_top_bbappend(top):
    return (top or "").endswith(".bbappend")


def qualified_text(kind, op, raw):
    """The text an :append or :prepend operation adds, or None for an
    operator the check does not resolve on it. BitBake joins an :append to
    the value with no space, and a :prepend likewise."""
    if op == "=":
        return raw
    if op == "+=":
        return " " + raw
    if op == "=+":
        return raw + " "
    return None


def joins(kind, text):
    """True when an :append or :prepend text runs into the neighbouring
    word instead of adding words of its own."""
    if not text:
        return False
    return not (text[0].isspace() if kind == "append" else text[-1].isspace())


def final_src_uri(store, recipe_read):
    """(set of the words of the recipe's final SRC_URI, None), or (None, why
    it is not established). The final SRC_URI is the plain operations in
    parse order (a ??= default stands when nothing else is set), then every
    :prepend and :append (scoped to this recipe or to none), then every
    :remove (any :remove that can apply counts). recipe_read: the recipe
    itself is in the store; when it is not, operations read before it are
    replaced by it and its value is an opaque word. Python that runs at parse
    time, text the parser could not read in the recipe, a bbappend or a
    deferred class, an override-qualified form other than :append, :prepend,
    :remove and pn-<recipe>, an :=, the old _append syntax, and a value that
    does not expand all leave it not established."""
    if store.anon:
        return None, ("python that runs at parse time (%s) can set SRC_URI, and the check does "
                      "not evaluate python" % store.anon[0])
    for why, top, late in store.blind:
        if late or is_top_bbappend(top) or (top or "").endswith(".bb"):
            return None, "text the check does not read can set SRC_URI: %s" % why
    val = None if recipe_read else RECIPE_WORD
    weak = None
    quals_ops = []  # (append or prepend, text) in parse order
    removes = []  # (raw value, file:line)
    for name, op, raw, where, top, late in store.srcuri:
        base, _, suffix = name.partition(":")
        if base != "SRC_URI":
            return None, ("%s: %s uses the old override syntax, which the check does not "
                          "resolve" % (where, name))
        if op == "err":
            return None, raw
        quals = suffix.split(":") if suffix else []
        if any(q.startswith("pn-") and q != "pn-" + PN for q in quals):
            continue
        scoped = quals
        quals = [q for q in quals if q != "pn-" + PN]
        if "remove" in quals:
            if op == "unset":
                return None, "%s: unset %s, which the check does not resolve" % (where, name)
            removes.append((raw, where))
            continue
        if scoped and not quals:
            return None, ("%s: %s replaces SRC_URI for the recipe through OVERRIDES, which the "
                          "check does not resolve" % (where, name))
        if quals in (["append"], ["prepend"]) and scoped[0] != quals[0]:
            # SRC_URI:pn-<recipe>:append sets the override variable itself.
            return None, ("%s: %s appends to an override variable that then replaces "
                          "SRC_URI, which the check does not resolve" % (where, name))
        if quals in (["append"], ["prepend"]):
            text = qualified_text(quals[0], op, raw)
            if text is None:
                return None, ("%s: %s %s, an operator on an :%s the check does not resolve"
                              % (where, name, op, quals[0]))
            quals_ops.append((quals[0], text))
            continue
        if quals:
            return None, ("%s: %s is an override-qualified form whose effect depends on "
                          "OVERRIDES, which the check does not resolve" % (where, name))
        if not recipe_read and not late and not is_top_bbappend(top):
            continue  # read before the recipe, whose SRC_URI replaces it
        prev = val if val is not None else weak
        if op == "unset":
            val, weak = None, None
        elif op == "=":
            val = raw
        elif op == ":=":
            return None, ("%s: SRC_URI := expands at once, which the check does not resolve"
                          % where)
        elif op == "?=":
            if prev is None:
                val = raw
        elif op == "??=":
            weak = raw
        elif op == "+=":
            val = (prev or "") + " " + raw
        elif op == ".=":
            val = (prev or "") + raw
        elif op == "=+":
            val = raw + " " + (prev or "")
        elif op == "=.":
            val = raw + (prev or "")
        else:
            return None, "%s: SRC_URI %s, which the check does not resolve" % (where, op)
    if val is None:
        val = weak or ""
    for kind, text in quals_ops:
        val = val + text if kind == "append" else text + val
    try:
        words = store.expand(val, "the final SRC_URI", ("SRC_URI",)).split()
        gone = set()
        for raw, where in removes:
            gone.update(store.expand(raw, where, ("SRC_URI",)).split())
    except InputError as e:
        return None, "it does not expand: %s" % e
    return {w for w in words if w not in gone}, None


def src_uri_order(store, bba):
    """None, or why whether the SRC_URI words bba adds survive depends on
    the order BitBake parses the bbappends in, which the check does not
    establish: another bbappend replaces SRC_URI, or joins text onto a
    neighbouring word, instead of adding words of its own."""
    me = os.path.realpath(bba)
    for name, op, raw, where, top, late in store.srcuri:
        if late or not is_top_bbappend(top) or os.path.realpath(top) == me:
            continue
        base, _, suffix = name.partition(":")
        quals = [q for q in suffix.split(":") if q != "pn-" + PN] if suffix else []
        if base != "SRC_URI" or any(q.startswith("pn-") for q in quals) or "remove" in quals:
            continue
        if not quals:
            if op in ("+=", "=+"):
                continue
            return ("%s: SRC_URI %s in another bbappend replaces or joins onto SRC_URI, and "
                    "whether it comes before or after %s depends on the bbappend order"
                    % (where, op, os.path.basename(bba)))
        if quals in (["append"], ["prepend"]):
            text = qualified_text(quals[0], op, raw)
            if text is not None and not joins(quals[0], text):
                continue
            return ("%s: %s %s in another bbappend joins onto the neighbouring SRC_URI word, "
                    "and which word that is depends on the bbappend order" % (where, name, op))
    return None


def check_selection(report, trees, parser, conf_store, root, srcrev_recipe, have_fsl, gate):
    if not have_fsl:
        report.add("UNKNOWN", "recipe-selection", "not run: needs --meta-freescale too, so "
                   "which recipe BitBake selects is not established")
        return
    cache = {}
    collections = set()
    missing = []
    for lr in parser.roots:
        try:
            _, st = layer_info(trees, parser, cache, os.path.join(lr, "conf", "x"))
            cols, _ = st.get("BBFILE_COLLECTIONS")
            collections.update((cols or "").split())
        except InputError as e:
            missing.append("the collections of %s are not known (%s)"
                           % (trees.show(os.path.join(lr, "conf", "layer.conf")), e))
    cands = []
    for label, troot in trees.trees:
        top = os.path.join(troot, LAYER_DIR) if label == "repo" else troot
        for dirpath, dirnames, filenames in os.walk(top):
            dirnames[:] = sorted(d for d in dirnames if d != ".git")
            for f in sorted(filenames):
                if re.match(r"^%s_[^/]+\.bb$" % re.escape(PN), f):
                    cands.append(os.path.join(dirpath, f))
    entries = []  # (path, pv, priority, condition)
    for c in cands:
        masked = gate.masked(c)
        if masked is not None:
            # A configuration file the check does not read can set BBMASK
            # again, so a recipe left out is not certified absent.
            report.add("UNKNOWN", "recipe-selection", "%s is left out as not parsed: %s; a "
                       "configuration file the check does not read can change that"
                       % (trees.show(c), masked))
            continue
        pv, pv_where = recipe_pv(trees, c, parser)
        lr, st = layer_info(trees, parser, cache, c)
        if lr is None:
            missing.append("no conf/layer.conf above %s" % trees.show(c))
            continue
        conf = trees.show(os.path.join(lr, "conf", "layer.conf"))
        cols, _ = st.get("BBFILE_COLLECTIONS")
        prio = prio_where = coll = None
        for col in (cols or "").split():
            pat, _ = st.get("BBFILE_PATTERN_" + col)
            if pat is not None and re.match(pat, os.path.realpath(c)):
                p, prio_where = st.get("BBFILE_PRIORITY_" + col)
                if p is None or not p.strip().isdigit():
                    missing.append("BBFILE_PRIORITY_%s in %s is not a plain number" % (col, conf))
                else:
                    prio, coll = int(p), col
                break
        if prio is None:
            missing.append("no collection of %s matches %s" % (conf, trees.show(c)))
            continue
        files, _ = st.get("BBFILES")
        real = os.path.realpath(c)
        cond = None
        if any(glob_match(p, real) for p in (files or "").split()):
            cond = True
        else:
            dyn, dyn_where = st.get("BBFILES_DYNAMIC")
            for e in (dyn or "").split():
                col, _, pat = e.partition(":")
                if glob_match(pat, real):
                    neg = col.startswith("!")
                    col = col.lstrip("!")
                    if col in collections:
                        cond = (col in collections) != neg
                    else:
                        cond = ("!" if neg else "") + col
                    break
        if cond is False:
            report.add("UNKNOWN", "recipe-selection", "%s is left out as not parsed (its "
                       "BBFILES_DYNAMIC entry excludes it, %s); a configuration file the check "
                       "does not read can change that" % (trees.show(c), dyn_where))
            continue
        if cond is None:
            report.add("UNKNOWN", "recipe-selection", "%s matches no BBFILES entry of %s and "
                       "is left out as not parsed; a configuration file the check does not "
                       "read can add one" % (trees.show(c), conf))
            continue
        how = "parsed" if cond is True else (
            "parsed only when collection %s is in BBLAYERS (BBFILES_DYNAMIC, %s); no "
            "layer.conf of the given trees declares it" % (cond.lstrip("!"), dyn_where)
            if not cond.startswith("!") else
            "parsed only when collection %s is not in BBLAYERS" % cond.lstrip("!"))
        report.add("INFO", "recipe-selection", "%s PV %s (%s), collection %s priority %d (%s); %s"
                   % (trees.show(c), pv, pv_where, coll, prio, prio_where, how))
        entries.append((c, pv, prio, cond))
    var = "PREFERRED_VERSION_" + PN
    pref, pref_where = conf_store.get(var)
    if pref is None:
        for lr in parser.roots:
            _, st = layer_info(trees, parser, cache, os.path.join(lr, "conf", "x"))
            v, w = st.get(var)
            if v is not None:
                pref, pref_where = v, w
    if pref is None:
        report.add("INFO", "recipe-selection", "no %s in the machine, distro and layer confs "
                   "read" % var)
    else:
        report.add("INFO", "recipe-selection", "%s = %s (%s)" % (var, pref, pref_where))
    if missing:
        report.add("UNKNOWN", "recipe-selection", "selection not settled: %s"
                   % "; ".join(missing))
        return
    unknown = sorted({e[3] for e in entries if e[3] is not True})
    outcomes = {}
    for mask in range(1 << len(unknown)):
        present = {u for i, u in enumerate(unknown) if mask >> i & 1}
        active = [e for e in entries if e[3] is True or e[3] in present]
        if pref is not None:
            pat = pref.strip()
            active = [e for e in active if (fnmatch.fnmatchcase(e[1], pat.replace("%", "*")))]
        if not active:
            outcomes.setdefault(None, []).append(present)
            continue
        best = max(active, key=lambda e: (e[2], vkey(e[1])))
        ties = [e for e in active if (e[2], vkey(e[1])) == (best[2], vkey(best[1]))]
        outcomes.setdefault(best[0] if len(ties) == 1 else "tie", []).append(present)
    if len(outcomes) != 1 or None in outcomes or "tie" in outcomes:
        report.add("UNKNOWN", "recipe-selection", "selection not settled: it depends on %s"
                   % (", ".join("collection " + u.lstrip("!") for u in unknown)
                      or "recipes of equal priority and version"))
        return
    chosen = next(iter(outcomes))
    why = "%s, then the highest PV" % ("PREFERRED_VERSION" if pref else "the highest layer priority")
    scope = " whether or not %s is in BBLAYERS" % ", ".join(u.lstrip("!") for u in unknown) \
        if unknown else ""
    if srcrev_recipe and os.path.realpath(chosen) == os.path.realpath(srcrev_recipe):
        report.add("INFO", "recipe-selection", "bitbake selects %s (%s)%s; the recipe the "
                   "srcrev check read" % (trees.show(chosen), why, scope))
    else:
        report.add("FAIL", "recipe-selection", "bitbake selects %s (%s)%s, not the meta-imx "
                   "recipe %s whose SRCREV the srcrev check read" % (
                       trees.show(chosen), why, scope,
                       trees.show(srcrev_recipe) if srcrev_recipe else "(none)"))


def applies(bbappend, pv):
    stem = os.path.basename(bbappend)[:-len(".bbappend")]
    if stem == PN:
        return False
    want = stem[len(PN) + 1:]
    return fnmatch.fnmatchcase(pv, want.replace("%", "*"))


def read_confs(report, trees, parser, root, machine_conf):
    """The conf store: every layer.conf of the given trees, read as if all
    were in BBLAYERS, then the machine conf (when given and present) and the
    image's distro conf."""
    conf = Store({"MACHINE": os.path.basename(machine_conf)[:-len(".conf")]}
                 if machine_conf else None)
    # bitbake reads every layer.conf of BBLAYERS before the machine and distro
    # confs, so a plain assignment there beats a recipe's ?= or ??= default.
    for lr in parser.roots:
        parser.parse(os.path.join(lr, "conf", "layer.conf"), conf, layerdir=lr)
    if machine_conf and os.path.isfile(machine_conf):
        parser.parse(machine_conf, conf)
    distro = os.path.join(root, DISTRO_CONF)
    if os.path.isfile(distro):
        parser.parse(distro, conf)
    else:
        report.add("UNKNOWN", "parse", "no distro conf %s; not read" % DISTRO_CONF)
    parser.global_inherits(conf)
    return conf


def fetched_rev(store):
    """(revision, file:line, what names it) BitBake fetches for the recipe's
    one git SRC_URI item: its rev= parameter, else SRCREV_<name> when the
    item has a name= other than default and that is set, else SRCREV, as the
    fetcher looks them up. InputError when that is not established."""
    words, why = final_src_uri(store, True)
    if words is None:
        raise InputError("the final SRC_URI is not established: %s" % why)
    gits = []
    for word in sorted(words):
        for item in store.expand(word, "SRC_URI").split():
            if re.match(r"^(?:git|gitsm)://", item):
                gits.append(item)
    if len(gits) != 1:
        raise InputError("SRC_URI holds %d git items, not one" % len(gits))
    params = {}
    for p in gits[0].split(";")[1:]:
        key, _, val = p.partition("=")
        params[key] = val
    if "rev" in params:
        return params["rev"], "SRC_URI", "the git item's rev="
    if "tag" in params:
        raise InputError("the git item names tag=%s, which the check does not resolve to a "
                         "commit" % params["tag"])
    name = params.get("name", "default")
    if name != "default":
        if not re.match(r"^[\w.+-]+$", name):
            raise InputError("the git item's name=%s is not one name" % name)
        rev, where = store.get("SRCREV_" + name)
        if rev is not None:
            return rev, where, "SRCREV_" + name
    rev, where = store.get("SRCREV")
    return rev, where, "SRCREV"


def report_anon(report, store):
    """FAIL each place the store's files run python while BitBake parses."""
    for where in store.anon:
        report.add("FAIL", "parse", "anonymous python at %s runs when bitbake parses the "
                   "recipe and can change SRCREV, SYSTEM_MANAGER_CONFIG or "
                   "SYSTEM_MANAGER_MONITOR_MODE; the check does not evaluate python, so "
                   "it cannot vouch for the values above" % where)


# make takes the last command-line assignment of a variable, so the M= and
# CONFIG= that reach make in EXTRA_OEMAKE decide the monitor mode and the
# configuration, whatever SYSTEM_MANAGER_MONITOR_MODE and
# SYSTEM_MANAGER_CONFIG say.
MAKE_ARGS = (("M", "monitor-mode", "sm_monitor_mode"), ("CONFIG", "config", "sm_config"))
# A make command-line argument is a variable definition when it parses as a
# makefile assignment: a name (no whitespace, ':', '#' or '='), then one of
# make's assignment operators, then the value (leading whitespace dropped).
MAKE_ARG = re.compile(r"^\s*([^\s:#=]+?)\s*(:::=|::=|:=|\?=|\+=|!=|=)\s*(.*)$", re.S)


def make_args(store):
    """{make variable: [(value, where)]} for M and CONFIG in EXTRA_OEMAKE, in
    the order make reads them, each the value after that assignment. InputError
    when the value, or an argument make reads it from, is not established."""
    name = "EXTRA_OEMAKE"
    val, where = None, None
    if store.ops.get(name):
        for op, raw, w in store.ops[name]:
            if op == "err":
                raise InputError(raw)
            if op == "unset":
                val = None
            elif op == "=":
                val = raw
            elif op == "+=":
                val = (val or "") + " " + raw
            elif op == "=+":
                val = raw + " " + (val or "")
            elif op == ".=":
                val = (val or "") + raw
            elif op == "=.":
                val = raw + (val or "")
            where = w
    elif name in store.weak:
        val, where = store.weak[name]
    if val is None:
        raise InputError("EXTRA_OEMAKE is not set in the files read")
    for suffix, raw in store.raws.get(name, []):
        if not suffix:
            continue
        if suffix == "append":
            val += raw
        elif suffix == "prepend":
            val = raw + val
        else:
            raise InputError("EXTRA_OEMAKE:%s is not resolved" % suffix)
    if "${@" in val:
        raise InputError("EXTRA_OEMAKE holds inline python")
    # BitBake writes the expanded value into the task's shell script, so
    # expand all of it first (a reference can hold more than one argument)
    # and split it as the shell does.
    text = store.expand(val, where)
    if "$" in text or "`" in text:
        raise InputError("EXTRA_OEMAKE holds shell expansion after BitBake's: %s" % text)
    try:
        words = shlex.split(text)
    except ValueError as e:
        raise InputError("EXTRA_OEMAKE does not split as shell words (%s): %s" % (e, text))
    got = {}
    for word in words:
        if word.startswith("--eval") or (word.startswith("-") and not word.startswith("--")
                                         and "E" in word[1:]):
            raise InputError("EXTRA_OEMAKE passes make text to evaluate: %s" % word)
        if word.startswith("-") or "=" not in word:
            continue
        m = MAKE_ARG.match(word)
        if not m:
            raise InputError("EXTRA_OEMAKE passes make an argument the check does not "
                             "parse: %s" % word)
        var, op, value = m.groups()
        if var not in ("M", "CONFIG"):
            continue
        vals = got.setdefault(var, [])
        if op == "!=":
            raise InputError("EXTRA_OEMAKE sets %s from a shell command: %s" % (var, word))
        if op in ("+=", "?=") and not vals:
            raise InputError("EXTRA_OEMAKE passes %s, which takes %s from make's environment "
                             "when it is set there" % (word, var))
        if op == "+=":
            vals.append((vals[-1][0] + " " + value, where))
        elif op != "?=":
            vals.append((value, where))
    return got


def report_make_args(report, store, sm):
    """The M= and CONFIG= make gets equal the lock's, or the verdict is not PASS."""
    try:
        got = make_args(store)
    except InputError as e:
        for _, check, _ in MAKE_ARGS:
            report.add("UNKNOWN", check, "the arguments EXTRA_OEMAKE passes to make are not "
                       "established: %s" % e)
        return
    for var, check, key in MAKE_ARGS:
        vals = got.get(var)
        if not vals:
            report.add("FAIL", check, "EXTRA_OEMAKE passes make no %s=, so make does not "
                       "build %s %s" % (var, key, sm[key]))
        elif vals[-1][0] != sm[key]:
            report.add("FAIL", check, "make gets %s=%s, the last of %d %s= in EXTRA_OEMAKE, "
                       "not %s %s" % (var, vals[-1][0], len(vals), var, key, sm[key]))
        elif store.makeroute:
            # make can take M= or CONFIG= from a route EXTRA_OEMAKE does
            # not show: never a PASS.
            report.add("UNKNOWN", check, "make gets %s=%s from EXTRA_OEMAKE, but %s, so the %s= "
                       "make builds with is not established" % (var, vals[-1][0],
                                                               store.makeroute[0], var))
        else:
            report.add("PASS", check, "make gets %s=%s from EXTRA_OEMAKE, equal to %s"
                       % (var, vals[-1][0], key))


def recipe_checks(report, trees, args, sm, manifest, root, parser, conf, gate):
    """Returns the recipe's store (conf, the recipe, the bbappends BitBake
    applies to it), or None when there is no single meta-imx recipe."""
    meta_imx = os.path.realpath(args.meta_imx)
    report.add("INFO", "inputs", "meta-imx tree %s, read as layer_meta_imx_commit %s; the check "
               "does not verify the tree's commit" % (args.meta_imx, manifest.get(
                   "layer_meta_imx_commit", "(not in manifest.lock)")))
    if args.meta_freescale:
        report.add("INFO", "inputs", "meta-freescale tree %s, read as layer_meta_freescale_commit "
                   "%s" % (args.meta_freescale, manifest.get("layer_meta_freescale_commit",
                                                             "(not in manifest.lock)")))
    rdir = os.path.join(meta_imx, RECIPE_DIR)
    recipes = sorted(glob.glob(os.path.join(rdir, PN + "_*.bb")))
    machine_conf = os.path.join(meta_imx, MACHINE_DIR, manifest["machine"] + ".conf")
    note = ("; sm.lock's comment and docs/system-manager-config/recipe-pins.md (Citations) name a file "
            "that has moved")
    path_ok = True
    if len(recipes) != 1:
        report.add("FAIL", "recipe-path", "%s %s in meta-imx:%s%s" % (
            "no" if not recipes else "more than one", PN + "_*.bb", RECIPE_DIR, note))
        path_ok = False
    if not os.path.isfile(machine_conf):
        report.add("FAIL", "recipe-path", "no machine conf meta-imx:%s/%s.conf%s"
                   % (MACHINE_DIR, manifest["machine"], note))
        path_ok = False
    if path_ok:
        report.add("PASS", "recipe-path", "%s and %s exist" % (
            trees.show(recipes[0]), trees.show(machine_conf)))
    recipe = recipes[0] if len(recipes) == 1 else None
    store = None
    if recipe:
        store = conf.copy()
        parser.parse(recipe, store)
        pv = os.path.basename(recipe)[len(PN) + 1:-3]
        for p in sm_bbappends(trees):
            if not applies(p, pv):
                continue
            excluded = gate.why_not(p)
            if excluded is not None:
                report.add("UNKNOWN", "parse", "bbappend %s not applied: BitBake does not read "
                           "it: %s; a configuration file the check does not read can change "
                           "that" % (trees.show(p), excluded))
                continue
            report.add("INFO", "parse", "bbappend %s applied after %s"
                       % (trees.show(p), trees.show(recipe)))
            parser.parse(p, store)
        parser.finalize(store)
        # SRCREV itself must read (an InputError stops the check, exit 2);
        # the item's own revision that cannot be resolved is UNKNOWN.
        srcrev, where = store.get("SRCREV")
        what = "SRCREV"
        try:
            srcrev, where, what = fetched_rev(store)
        except InputError as e:
            what = None
            report.add("UNKNOWN", "srcrev", "SRCREV %s (%s), but the revision BitBake fetches "
                       "is not established: %s" % (srcrev, where, e))
        if what is None:
            pass
        elif srcrev == sm["sm_commit"]:
            report.add("PASS", "srcrev", "%s %s (%s) equals sm_commit" % (what, srcrev, where))
        else:
            report.add("FAIL", "srcrev", "%s %s (%s) is not sm_commit %s"
                       % (what, srcrev, where, sm["sm_commit"]))
        branch, bwhere = store.get("SRCBRANCH")
        if branch is None:
            uri, bwhere = store.get("SRC_URI")
            m = re.search(r";branch=([^;\s]+)", uri or "")
            branch = m.group(1) if m else "(none)"
        report.add("INFO", "branch", "%s (%s), beside sm_tag %s; not compared: a tag and a "
                   "branch can name one commit" % (branch, bwhere, sm["sm_tag"]))
        mode, mwhere = store.get("SYSTEM_MANAGER_MONITOR_MODE")
        if mode == sm["sm_monitor_mode"]:
            report.add("PASS", "monitor-mode", "SYSTEM_MANAGER_MONITOR_MODE %s (%s) equals "
                       "sm_monitor_mode" % (mode, mwhere))
        else:
            report.add("FAIL", "monitor-mode", "SYSTEM_MANAGER_MONITOR_MODE %s (%s) is not "
                       "sm_monitor_mode %s" % (mode, mwhere, sm["sm_monitor_mode"]))
        report_make_args(report, store, sm)
        report_anon(report, store)
        cfg_store = store
    else:
        report.add("UNKNOWN", "srcrev", "not run: no single meta-imx recipe, so SRCREV and "
                   "SYSTEM_MANAGER_MONITOR_MODE are not checked")
        cfg_store = conf
    if os.path.isfile(machine_conf):
        cfg, cwhere = cfg_store.get("SYSTEM_MANAGER_CONFIG")
        if cfg == sm["sm_config"]:
            report.add("PASS", "config", "SYSTEM_MANAGER_CONFIG %s (%s) equals sm_config"
                       % (cfg, cwhere))
        else:
            report.add("FAIL", "config", "SYSTEM_MANAGER_CONFIG %s (%s) is not sm_config %s"
                       % (cfg, cwhere, sm["sm_config"]))
    check_selection(report, trees, parser, conf, root, recipe, bool(args.meta_freescale), gate)
    return store


def main(argv):
    ap = argparse.ArgumentParser(
        prog="sm-recipe-pins-check.py",
        description="Check offline that the platform image's imx-system-manager recipe builds "
        "system-manager/sm.lock's pins, and report the system-manager patches it lacks.")
    ap.add_argument("--meta-imx", metavar="DIR", help="meta-imx at layer_meta_imx_commit")
    ap.add_argument("--meta-freescale", metavar="DIR",
                    help="meta-freescale at layer_meta_freescale_commit (recipe-selection)")
    ap.add_argument("--root", metavar="DIR",
                    default=os.path.dirname(os.path.dirname(os.path.realpath(__file__))),
                    help="the repository (default: this script's)")
    ap.add_argument("--tree-only", action="store_true", help="the in-tree checks only")
    ap.add_argument("--strict-delta", action="store_true",
                    help="a system-manager patch the image does not carry is a FAIL")
    ap.add_argument("--strict", action="store_true",
                    help="an UNKNOWN (a file not read, a form not resolved) exits 1 too")
    args = ap.parse_args(argv)
    if args.tree_only == bool(args.meta_imx):
        ap.error("give --meta-imx DIR or --tree-only (one of them)")
    if args.meta_freescale and not args.meta_imx:
        ap.error("--meta-freescale needs --meta-imx")
    for d in (args.root, args.meta_imx, args.meta_freescale):
        if d and not os.path.isdir(d):
            ap.error("not a directory: %s" % d)
    root = os.path.realpath(args.root)
    report = Report()
    try:
        trees = Trees()
        if args.meta_imx:
            trees.add("meta-imx", args.meta_imx)
        if args.meta_freescale:
            trees.add("meta-freescale", args.meta_freescale)
        trees.add("repo", root)
        sm = read_lock(os.path.join(root, SM_LOCK), LOCK_KEYS)
        manifest = read_lock(os.path.join(root, MANIFEST_LOCK), MANIFEST_KEYS)
        check_lock(report, sm, manifest)
        parser = Parser(trees, report)
        machine_conf = os.path.join(os.path.realpath(args.meta_imx), MACHINE_DIR,
                                    manifest["machine"] + ".conf") if args.meta_imx else None
        conf = read_confs(report, trees, parser, root, machine_conf)
        bbappends = check_layer_override(report, trees, root, parser, conf, sm)
        gate = ReadGate(trees, parser, conf)
        pv = store = None
        if args.meta_imx:
            recipes = glob.glob(os.path.join(args.meta_imx, RECIPE_DIR, PN + "_*.bb"))
            if len(recipes) == 1:
                pv = os.path.basename(recipes[0])[len(PN) + 1:-3]
            store = recipe_checks(report, trees, args, sm, manifest, root, parser, conf, gate)
        else:
            report.add("INFO", "recipe", "srcrev, branch, config, monitor-mode, recipe-path and "
                       "recipe-selection not run (--tree-only)")
        recipe_read = store is not None
        if store is None:
            # The recipe is not known: every bbappend BitBake reads may apply,
            # so each one's SRC_URI:remove counts.
            store = conf.copy()
            for p in sm_bbappends(trees):
                if gate.why_not(p) is None:
                    parser.parse(p, store)
            parser.finalize(store)
            report_anon(report, store)
        check_image_delta(report, trees, root, bbappends, args.strict_delta, pv, gate,
                          src_uri_removed(store), parser, store,
                          final_src_uri(store, recipe_read))
    except (InputError, OSError) as e:
        print("sm-recipe-pins: %s" % e, file=sys.stderr)
        return 2
    print("SUMMARY sm-recipe-pins: %s" % report.summary())
    return 1 if report.failed or (report.unknown and args.strict) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
