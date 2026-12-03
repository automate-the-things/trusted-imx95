#!/usr/bin/env python3
"""Check offline that secure-key-handling/ele-lib.lock names the secure-enclave
library the platform image's BSP layers build (docs/secure-key-handling/ele-lib-pins.md).

In-tree checks (always; alone with --tree-only):
  lock-form              ele-lib.lock parses as scripts/ele-lib-build.sh's parse_lock
                         and --check-lock read it
  release                ELE_BRANCH lf-<ver> is manifest.lock's layer_meta_imx_ref
                         refs/tags/rel_imx_<ver>
  header-meta-imx        each commit prefix the lock's header comment gives after the
  header-meta-freescale  word meta-imx (meta-freescale) starts manifest.lock's
                         layer_meta_imx_commit (layer_meta_freescale_commit)
  layer-overrides        nothing under platform-image/ overrides imx-secure-enclave

Recipe checks (each layer checkout enables its own):
  bbappend-count, srcrev, srcbranch, repo   --meta-imx DIR
  plat                                      --meta-freescale DIR
  (repo and srcrev/srcbranch read meta-freescale's base recipe as well when it is
  given, with meta-imx's bbappend applied on top, as BitBake does.)

The recipe reader resolves only =, ?= and := assignments and ${VAR} expansion of
variables set in the files it reads. Any other construct on a variable a check
needs exits 2 and names it.

Output: PASS|FAIL|INFO <check>: <detail> lines, then SUMMARY ele-lib-pins: PASS|FAIL.
Exit 0 on pass, 1 on any FAIL, 2 on a usage error or input it cannot read.
"""

import argparse
import os
import re
import sys

LOCK = "secure-key-handling/ele-lib.lock"
MANIFEST = "platform-image/manifest.lock"
LAYER_TREE = "platform-image"
LOCK_NAMES = ("ELE_REPO", "ELE_BRANCH", "ELE_COMMIT", "ELE_ARCHIVE_SHA256",
              "ELE_PLAT", "TOOLCHAIN_LOCK")
MANIFEST_KEYS = ("layer_meta_imx_ref", "layer_meta_imx_commit",
                 "layer_meta_freescale_commit")
RECIPE = "imx-secure-enclave"
DEFAULT_RECIPE_FILE = RECIPE + "_git.bb"
MACHINE_OVERRIDES = ("mx95", "mx9-nxp-bsp")
OVERRIDE_VARS = ("SRCREV", "SRCBRANCH", "SRC_URI", "PV", "PLAT", "PREFERRED_VERSION")

LAYER_WORD = re.compile(r"(?<![\w-])(meta-imx|meta-freescale)(?![\w-])")
# A commit prefix: 7 to 40 lower-case hex digits with at least one decimal
# digit, so an English word spelt in hex letters is not taken for one.
HEX = re.compile(r"(?<![0-9A-Za-z])(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}(?![0-9A-Za-z])")
RECIPE_WORD = re.compile(r"(?<!\w)" + re.escape(RECIPE) + r"(?![\w-])")
# BitBake's older PREFERRED_VERSION_<pn> form puts the recipe name after an
# underscore, a word character RECIPE_WORD's lookbehind rejects.
PREFERRED_SUFFIX = re.compile(r"^PREFERRED_VERSION_" + re.escape(RECIPE) + r"(?![\w-])")
# A recipe file BitBake takes for the library: <pn>.bb or <pn>_<version>.bb.
REPLACEMENT_BB = re.compile(re.escape(RECIPE) + r"(?:_[^/]*)?\.bb")
# PROVIDES or RPROVIDES (any override or operation) naming the library makes
# another recipe a candidate for it; PREFERRED_(R)PROVIDER_<pn> picks one.
PROVIDES_LHS = re.compile(r"^R?PROVIDES(?![A-Za-z0-9_])")
PROVIDER_SUFFIX = re.compile(r"^PREFERRED_R?PROVIDER_" + re.escape(RECIPE) + r"(?![\w-])")

ASSIGN = re.compile(
    r"""^\s*(?:export\s+)?(?P<name>[A-Za-z0-9_${}/.+~-]+?)"""
    r"""(?P<ovr>(?::[A-Za-z0-9_${}.~+-]+)*)(?:\[(?P<flag>[^\]]*)\])?"""
    r"""\s*(?P<op>\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)\s*"""
    r"""(?P<q>["'])(?P<val>.*)(?P=q)\s*$""")
# BitBake's function header: python and fakeroot in either order, a name of
# word characters and . - + { } $ :.
FUNC = re.compile(r"^\s*(?:(?:python(?=[\s(])|fakeroot(?=\s))\s*)*[\w.+${}:-]*\s*\(\s*\)\s*\{\s*$")
DEF = re.compile(r"^def\s+\w+\s*\(")
# A FUNC line that opens a Python function (a shell function sets no variable).
PYFUNC = re.compile(r"\s*(?:fakeroot\s+)*python(?=[\s(])")
INCLUDE = re.compile(r"^\s*(require|include|include_all)\s+(\S.*?)\s*$")
DIRECTIVE = re.compile(r"^\s*(inherit|inherit_defer|addtask|deltask|addhandler|"
                       r"EXPORT_FUNCTIONS|addpylib)(\s|$)")
VAR_REF = re.compile(r"\$\{([A-Za-z0-9_+./~-]+)\}")
LHS = re.compile(r"^\s*(?:export\s+)?(\S+?)\s*(?:\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)")

# A configuration file (a .conf, a class, anything under conf/ or classes*/,
# and every layer file one of them includes) is read for every recipe, the
# library's included. A pin variable set there with no override, under any
# override but another recipe's pn-<name> (SRCREV:fsl, which the distro's
# DISTROOVERRIDES enables, beats the recipe's plain SRCREV), or under a
# suffix (SRCREV_<name> for a named fetcher, SRCREV_FORMAT) can move the pin.
CONF_PIN_VARS = ("SRCREV", "SRCBRANCH", "BRANCH", "SRC_URI", "PV", "PLAT")
CONF_PREFERRED = ("PREFERRED_VERSION", "PREFERRED_PROVIDER", "PREFERRED_RPROVIDER",
                  "PREFERRED_PROVIDERS")
CONF_EXTS = (".conf", ".bbclass")
CONF_DIRS = ("conf", "classes", "classes-global", "classes-recipe")
UNSET = re.compile(r"^\s*unset\s+(\S+)\s*$")
# The datastore calls a class or an inline ${@...} can make: the first argument
# is the variable (renameVar's second is too, so any renameVar is a hit).
SETVAR = re.compile(r"\b(setVar|appendVar|prependVar|delVar|renameVar|setVarFlag|"
                    r"setVarFlags|appendVarFlag|prependVarFlag|delVarFlag|delVarFlags)"
                    r"\s*\(\s*(['\"]?)([^'\",)\s]*)(['\"]?)")
WRITE_WORD = re.compile(r"\b(setVar|appendVar|prependVar|delVar|renameVar|setVarFlag|"
                        r"setVarFlags|appendVarFlag|prependVarFlag|delVarFlag|delVarFlags)\b")
# Python that reaches a method or code by a name the check cannot read:
# getattr(d, "set" + "Var"), exec of a built string, an import by name, a
# namespace dictionary.
DYNAMIC = re.compile(r"\b(?:exec|eval|compile|getattr|setattr|delattr|globals|locals|vars|"
                     r"__import__)\s*\(|\b(?:importlib|methodcaller|__dict__|__getattribute__|"
                     r"__setattr__|__setitem__|__builtins__)\b")


class InputError(Exception):
    """Input the check cannot read without guessing: exit 2."""


def word(name):
    return re.compile(r"(?<![\w])" + re.escape(name) + r"(?![\w])")


def inline_python(text):
    """The Python of each ${@...} in <text>, which BitBake runs when it
    expands the text; an unclosed one runs to the end of the text."""
    out, i = [], text.find("${@")
    while i >= 0:
        depth, j = 0, i + 1
        while j < len(text):
            if text[j] == "{":
                depth += 1
            elif text[j] == "}":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        out.append(text[i + 3:j])
        i = text.find("${@", j)
    return out


def datastore_writes(text):
    """(call, shown, name, known) for each datastore write in Python <text>.
    known is True when <name> is the whole target name; False when only its
    head is (a concatenation, a % format, an escape or an expansion follows
    it); None when nothing of it is (a name held in a variable, an f-string or
    other prefixed literal, any renameVar, a write method taken without a
    call by name, as in sv = d.setVar)."""
    out = []
    for w in WRITE_WORD.finditer(text):
        call = w.group(1)
        s = SETVAR.match(text, w.start())
        if not s:
            out.append((call, f"{call} (not called by name)", "", None))
            continue
        _, q, name, q2 = s.groups()
        shown = f"{call}({q}{name}{q2})"
        cut = re.search(r"[\\${}%]", name)
        if call == "renameVar" or not q or q != q2:
            out.append((call, shown, name, None))
        elif cut:
            out.append((call, shown, name[:cut.start()], False))
        elif not text[s.end():].lstrip().startswith((",", ")")):
            out.append((call, shown, name, False))
        else:
            out.append((call, shown, name, True))
    return out


def dynamic_code(text):
    """The first construct in Python <text> that reaches a method or code by
    a name the check cannot read (see DYNAMIC), or None."""
    m = DYNAMIC.search(text)
    return m.group(0).rstrip("( ") if m else None


# --- in-tree files -----------------------------------------------------------

def parse_lock(path):
    """ele-lib-build.sh's parse_lock and --check-lock rules; returns the values
    and the header comment as (line number, text) pairs."""
    if not os.path.isfile(path):
        raise InputError(f"{LOCK} is not a file")
    with open(path, encoding="utf-8") as f:
        lines = f.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    values, header, in_header = {}, [], True
    for n, line in enumerate(lines, 1):
        if line == "" or line.startswith("#"):
            if in_header and line.startswith("#"):
                header.append((n, line[1:].strip()))
            continue
        in_header = False
        m = re.fullmatch(r"([A-Z0-9_]+)=(.*)", line)
        if not m:
            raise InputError(f"{LOCK}:{n}: malformed line")
        name, value = m.group(1), m.group(2)
        if name not in LOCK_NAMES:
            raise InputError(f"{LOCK}:{n}: unknown name {name}")
        if name in values:
            raise InputError(f"{LOCK}:{n}: {name} appears twice")
        if value == "UNREAD":
            raise InputError(f"{LOCK}:{n}: {name} is UNREAD")
        if value == "":
            raise InputError(f"{LOCK}:{n}: {name} is empty")
        values[name] = value
    for name in LOCK_NAMES:
        if name not in values:
            raise InputError(f"{LOCK}: {name} is missing")
    shapes = (("ELE_COMMIT", r"[0-9a-f]{40}", "is not 40 hex digits"),
              ("ELE_ARCHIVE_SHA256", r"[0-9a-f]{64}", "is not 64 hex digits"),
              ("ELE_REPO", r"https://[A-Za-z0-9./_-]+", "is not an https URL"),
              ("ELE_PLAT", r"[a-z0-9]+", "is not a platform name"))
    for name, pattern, why in shapes:
        if not re.fullmatch(pattern, values[name]):
            raise InputError(f"{LOCK}: {name} {why}")
    tc = values["TOOLCHAIN_LOCK"]
    if tc.startswith("/") or ".." in tc:
        raise InputError(f"{LOCK}: TOOLCHAIN_LOCK is not a path inside the tree")
    return values, header


def parse_manifest(path):
    if not os.path.isfile(path):
        raise InputError(f"{MANIFEST} is not a file")
    found = {}
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f.read().split("\n"), 1):
            if line.strip() == "" or line.startswith("#"):
                continue
            m = re.fullmatch(r"([A-Za-z0-9_]+)=(.*)", line)
            if not m:
                raise InputError(f"{MANIFEST}:{n}: malformed line")
            if m.group(1) in MANIFEST_KEYS:
                if m.group(1) in found:
                    raise InputError(f"{MANIFEST}:{n}: {m.group(1)} appears twice")
                found[m.group(1)] = m.group(2)
    for key in MANIFEST_KEYS:
        if key not in found:
            raise InputError(f"{MANIFEST}: {key} is missing")
    for key in ("layer_meta_imx_commit", "layer_meta_freescale_commit"):
        if not re.fullmatch(r"[0-9a-f]{40}", found[key]):
            raise InputError(f"{MANIFEST}: {key} is not 40 hex digits")
    return found


def header_prefixes(header):
    """{layer: [(line, prefix)]}: the first commit prefix after each mention of
    meta-imx or meta-freescale, before the next mention of either."""
    text = "\n".join(t for _, t in header)
    out = {"meta-imx": [], "meta-freescale": []}
    mentions = list(LAYER_WORD.finditer(text))
    for i, m in enumerate(mentions):
        end = mentions[i + 1].start() if i + 1 < len(mentions) else len(text)
        h = HEX.search(text, m.end(), end)
        if h:
            line = header[text.count("\n", 0, h.start())][0]
            out[m.group(1)].append((line, h.group(0)))
    return out


def walk(top):
    for d, dirs, files in os.walk(top):
        dirs[:] = sorted(x for x in dirs if x != ".git")
        for f in sorted(files):
            yield os.path.join(d, f)


def logical_lines(raw):
    """(first line number, text) for each logical line: a line ending in a
    backslash continues on the next, as BitBake reads it."""
    out, i = [], 0
    while i < len(raw):
        start, line = i + 1, raw[i]
        while line.endswith("\\") and i + 1 < len(raw):
            i += 1
            line = line[:-1] + raw[i]
        i += 1
        out.append((start, line))
    return out


def other_recipe(suffix):
    """True when an override or suffix names another recipe's pn-<name>."""
    return suffix.startswith("pn-") and suffix != "pn-" + RECIPE


def conf_pin(lhs):
    """Why a configuration-file assignment to <lhs> can move the library's
    pin, or None when it cannot. A name the check cannot establish (an
    expansion in it) is a hit: it fails closed."""
    name = lhs.split("[", 1)[0]
    if "$" in name or "%" in name or "{" in name:
        head = re.split(r"[${%]", name, maxsplit=1)[0]
        if any(v.startswith(head) or head.startswith(v)
               for v in CONF_PIN_VARS + CONF_PREFERRED):
            return "names a pin variable through an expansion the check does not resolve"
        return None
    base, *ovrs = name.split(":")
    if any(other_recipe(o) for o in ovrs):
        return None
    for v in CONF_PIN_VARS:
        if base == v or base.startswith(v + "_"):
            return None if other_recipe(base[len(v) + 1:]) else "sets a pin variable"
    if base == "PREFERRED_VERSION":
        # BitBake reads it with pn-<pn> and <pn> in OVERRIDES: bare or under
        # any override, it applies to the library.
        return "sets PREFERRED_VERSION"
    m = re.fullmatch(r"PREFERRED_(?:VERSION|R?PROVIDER)_(?:pn-)?(.+)", base)
    if m and m.group(1) == RECIPE:
        return "prefers a version or provider of the library"
    return None


# Variables that decide which recipe and append files BitBake parses. A mask
# can drop the library's bbappend (BitBake then builds meta-freescale's older
# base values) or its recipe; BBFILES_DYNAMIC, and a BBFILES or BBPATH entry
# outside the layer, reach files the check does not read; a BBFILES that
# replaces or removes entries can drop another layer's bbappend.
FILESET_VARS = ("BBMASK", "BBFILES_DYNAMIC", "BBFILES", "BBPATH")
FILESET_ENTRY = {"BBFILES": re.compile(r"\$\{LAYERDIR\}/[^${}\s]*"),
                 "BBPATH": re.compile(r"\$\{(?:LAYERDIR|TOPDIR)\}")}
ASSIGN_OP = re.compile(r"\s*(\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)(.*)$")


def conf_fileset(lhs, assign=None):
    """Why a configuration-file write to <lhs> can change which recipe or
    append files BitBake parses for the library, or None when it cannot.
    <assign> is the line's text after <lhs> (the operator and the value);
    None for an unset or a datastore call, whose value the check does not
    read. What the check cannot establish is a hit: it fails closed."""
    name = lhs.split("[", 1)[0]
    if "$" in name or "%" in name or "{" in name:
        head = re.split(r"[${%]", name, maxsplit=1)[0]
        if any(v.startswith(head) or head.startswith(v) for v in FILESET_VARS):
            return ("names a recipe-file variable (BBMASK, BBFILES, BBFILES_DYNAMIC, "
                    "BBPATH) through an expansion the check does not resolve")
        return None
    base, *ovrs = name.split(":")
    if base not in FILESET_VARS:
        return None
    if base == "BBMASK":
        return ("a mask can drop the library's bbappend or recipe from the files "
                "BitBake parses; the check does not resolve masks")
    if base == "BBFILES_DYNAMIC":
        return "adds recipe and append files from other layers, which the check does not read"
    m = ASSIGN_OP.match(assign) if assign is not None and "[" not in lhs else None
    v = m and re.fullmatch(r"\s*(?:\"([^\"]*)\"|'([^']*)')\s*", m.group(2))
    if not v:
        return f"sets {base} to a value the check does not read"
    op, value = m.group(1), v.group(1) if v.group(1) is not None else v.group(2)
    if base == "BBFILES":
        adds = op in ("+=", "=+", ".=", "=.") and not ovrs or \
            op == "=" and ovrs in (["append"], ["prepend"])
        if not adds and not (op in ("?=", "??=") and not ovrs and not value.strip()):
            return ("replaces or removes BBFILES entries, which can drop another layer's "
                    "bbappend of the library")
    for e in re.split(r"[\s:]+" if base == "BBPATH" else r"\s+", value):
        if e and (not FILESET_ENTRY[base].fullmatch(e) or ".." in e.split("/")):
            return (f"{base} entry {e} is not inside the layer (${{LAYERDIR}}"
                    f"{' or ${TOPDIR}' if base == 'BBPATH' else '/...'}): BitBake reads "
                    f"files there the check does not")
    return None


def config_files(top, paths):
    """The configuration files among <paths> (see CONF_EXTS, CONF_DIRS) and the
    layer files they include, and a hit for each include path the check
    cannot resolve."""
    conf, hits = set(), []
    for path in paths:
        parts = os.path.relpath(path, top).split(os.sep)
        if path.endswith(CONF_EXTS) or any(p in CONF_DIRS for p in parts[:-1]):
            conf.add(path)
    queue = sorted(conf)
    while queue:
        path = queue.pop(0)
        rel = os.path.relpath(path, os.path.dirname(top))
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = logical_lines(f.read().split("\n"))
        for n, line in lines:
            m = INCLUDE.match(line)
            if not m or line.lstrip().startswith("#"):
                continue
            for p in m.group(2).split():
                if "$" in p:
                    hits.append(f"{rel}:{n}: {m.group(1)} {p} is not resolved; "
                                f"a configuration file it names can set the pin")
                    continue
                for cand in (p, os.path.join(top, p), os.path.join(os.path.dirname(path), p)):
                    cand = os.path.normpath(cand)
                    inside = cand.startswith(os.path.normpath(top) + os.sep)
                    if inside and os.path.isfile(cand) and cand not in conf:
                        conf.add(cand)
                        queue.append(cand)
    return conf, hits


def conf_hits(rel, n, line, in_python=False):
    """The hits on one logical line of a configuration file; <in_python> when
    the line is in a Python function or def."""
    out = []
    m = LHS.match(line)
    u = UNSET.match(line)
    lhs = m.group(1) if m else (u.group(1) if u else None)
    if lhs:
        why = conf_pin(lhs) or conf_fileset(lhs, line[m.end(1):] if m else None)
        if why:
            out.append(f"{rel}:{n}: {'sets' if m else 'unsets'} {lhs} in a configuration "
                       f"file ({why})")
        elif m and lhs.split(":")[0] == "PREFERRED_PROVIDERS" and (
                RECIPE_WORD.search(line[m.end():]) or "$" in line[m.end():]):
            out.append(f"{rel}:{n}: sets {lhs} naming {RECIPE} in a configuration file")
    for call, shown, name, known in datastore_writes(line):
        if call == "renameVar":
            why = "renames a variable"
        elif known is None:
            why = "on a name the check does not resolve"
        elif known is False:
            # "SRCREV:" + o, "PREFERRED_VERSION_%s" % pn: only the head is known.
            why = conf_pin(name + "${") or conf_fileset(name + "${")
        else:
            why = conf_pin(name) or conf_fileset(name)
        if why:
            out.append(f"{rel}:{n}: {shown} in a configuration file ({why})")
    for py in inline_python(line) + ([line] if in_python else []):
        dyn = dynamic_code(py)
        if dyn:
            out.append(f"{rel}:{n}: {dyn} in configuration-file Python (it reaches a "
                       f"method or code by a name the check does not resolve)")
            break
    return out


def layer_overrides(root):
    """Every line under platform-image/ that sets an override variable for the
    recipe, every imx-secure-enclave*.bbappend there, every replacement
    recipe (imx-secure-enclave.bb or imx-secure-enclave_<version>.bb, which
    the layer's priority puts ahead of meta-freescale's), every line that
    makes another recipe provide the library or prefers a provider for it,
    and every pin assignment in a configuration file that can reach the
    library (conf_pin, conf_hits)."""
    top = os.path.join(root, LAYER_TREE)
    if not os.path.isdir(top):
        raise InputError(f"{LAYER_TREE}/ is not a directory")
    paths = list(walk(top))
    conf, hits = config_files(top, paths)
    for path in paths:
        rel = os.path.relpath(path, root)
        base = os.path.basename(path)
        is_append = may_append(base)
        is_recipe = bool(REPLACEMENT_BB.fullmatch(base))
        is_conf = path in conf
        if is_append:
            hits.append(f"{rel}: an {RECIPE} bbappend")
        if is_recipe:
            hits.append(f"{rel}: a replacement {RECIPE} recipe")
        with open(path, encoding="utf-8", errors="replace") as f:
            py = None   # "func" or "def" inside a Python function
            for n, line in logical_lines(f.read().split("\n")):
                if py == "def" and line != "" and line[:1] not in " \t":
                    py = None
                if py == "func" and line.rstrip() == "}":
                    py = None
                    continue
                if py is None and DEF.match(line):
                    py = "def"
                elif py is None and FUNC.match(line) and PYFUNC.match(line):
                    py = "func"
                if line.lstrip().startswith("#"):
                    continue
                found = conf_hits(rel, n, line, py is not None) if is_conf else []
                hits.extend(found)
                m = LHS.match(line)
                if found or not m:
                    continue
                lhs = m.group(1)
                var = next((v for v in OVERRIDE_VARS
                            if re.match(re.escape(v) + r"(?![A-Za-z0-9])", lhs)), None)
                if var and (is_append or is_recipe or RECIPE_WORD.search(lhs)
                            or PREFERRED_SUFFIX.match(lhs)):
                    hits.append(f"{rel}:{n}: sets {lhs}")
                elif PROVIDES_LHS.match(lhs) and RECIPE in re.split(
                        r"[\s\"']+", line[m.end():]):
                    hits.append(f"{rel}:{n}: {lhs} names {RECIPE}")
                elif lhs.split(":")[0] == "PN" and (RECIPE_WORD.search(line[m.end():])
                                                     or "$" in line[m.end():]):
                    # A recipe that names itself the library replaces it, whatever
                    # its file name; a PN the check cannot expand fails closed.
                    hits.append(f"{rel}:{n}: sets {lhs} to {RECIPE} or to a value the "
                                f"check does not resolve")
                elif PROVIDER_SUFFIX.match(lhs):
                    hits.append(f"{rel}:{n}: sets {lhs}")
    return hits, len(paths)


# --- the BitBake subset reader -----------------------------------------------

class Stmt:
    def __init__(self, where, name, overrides, flag, op, value):
        self.where, self.name, self.overrides = where, name, overrides
        self.flag, self.op, self.value = flag, op, value


class Recipe:
    """Statements of a recipe and its appends, in parse order."""

    def __init__(self, allowed_overrides=()):
        self.stmts = []
        self.opaque = []   # (where, what): text the reader does not resolve
        self.allowed = tuple(allowed_overrides)

    def read(self, path, layer_dir, label):
        layer_real = os.path.realpath(layer_dir)
        rel = os.path.relpath(path, layer_dir)
        with open(path, encoding="utf-8", errors="replace") as f:
            raw = f.read().split("\n")
        i = 0
        while i < len(raw):
            start, line = i + 1, raw[i]
            while line.endswith("\\") and i + 1 < len(raw):
                i += 1
                line = line[:-1] + raw[i]
            i += 1
            where = f"{label}:{rel}:{start}"
            s = line.strip()
            if s == "" or s.startswith("#"):
                continue
            if FUNC.match(line):
                body = [line]
                while i < len(raw) and raw[i].rstrip() != "}":
                    body.append(raw[i])
                    i += 1
                i += 1
                # A shell function sets no BitBake variable; a Python one can,
                # and so can a ${@...} BitBake expands in a shell function.
                text = "\n".join(body)
                if PYFUNC.match(line):
                    self.opaque.append((where, "a Python function", text, [text]))
                else:
                    self._inline(where, "a shell function", text)
                continue
            if DEF.match(line):
                body = [line]
                while i < len(raw) and (raw[i] == "" or raw[i][:1] in " \t"):
                    body.append(raw[i])
                    i += 1
                text = "\n".join(body)
                self.opaque.append((where, "a Python def", text, [text]))
                continue
            m = INCLUDE.match(line)
            if m:
                self._include(m.group(1), m.group(2), path, layer_dir, layer_real,
                              label, where)
                continue
            if DIRECTIVE.match(line):
                # inherit ${@...} runs Python as the recipe is parsed.
                self._inline(where, "a directive", line)
                continue
            m = ASSIGN.match(line)
            if m:
                ovr = tuple(x for x in m.group("ovr").split(":") if x)
                self.stmts.append(Stmt(where, m.group("name"), ovr, m.group("flag"),
                                       m.group("op"), m.group("val")))
                # Any variable's ${@...} (in its value, flag or name) can write
                # the datastore when BitBake expands it (at once for :=).
                self._inline(where, f"the line setting {m.group('name')}", line)
                continue
            # Text the reader does not parse may be Python BitBake runs.
            self.opaque.append((where, "a line the reader does not parse", line, [line]))

    def _inline(self, where, what, text):
        """Records the ${@...} Python in <text> for _check_opaque's datastore
        checks; the text itself is not opaque (it may mention a variable)."""
        pys = inline_python(text)
        if pys:
            self.opaque.append((where, f"a ${{@...}} in {what}", None, pys))

    def _include(self, kind, arg, cur, layer_dir, layer_real, label, where):
        if kind == "include_all":
            raise InputError(f"{where}: include_all is not resolved")
        target = self.expand_text(arg, where, f"{kind} {arg}")
        if os.path.isabs(target):
            cands = [target]
        else:
            cands = [os.path.join(os.path.dirname(cur), target),
                     os.path.join(layer_dir, target)]
        for c in cands:
            real = os.path.realpath(c)
            if (real == layer_real or real.startswith(layer_real + os.sep)) \
                    and os.path.isfile(real):
                self.read(real, layer_real, label)
                return
        raise InputError(f"{where}: {kind} {arg} is outside {label} DIR or missing; "
                         f"the check reads no file outside DIR")

    def _check_opaque(self, name):
        """Fails closed on recipe text the reader does not resolve that can
        set <name>: a Python function, def or unparsed line naming it, and in
        any Python the recipe runs (functions, defs, every ${@...}) a datastore
        write on <name> (bare, under an override or suffixed <name>_...) or on
        a target name the check cannot establish, and a method or code reached
        by a name the check cannot read."""
        pat = word(name)
        for where, what, text, pys in self.opaque:
            if text is not None and pat.search(text):
                raise InputError(f"{where}: {name} appears in {what}; "
                                 f"the check resolves only =, ?= and :=")
            for py in pys:
                dyn = dynamic_code(py)
                if dyn:
                    raise InputError(f"{where}: {what} uses {dyn}, which reaches a method "
                                     f"or code by a name the check does not resolve")
                for _, shown, target, known in datastore_writes(py):
                    if known is not True:
                        raise InputError(f"{where}: {shown} in {what} writes a variable "
                                         f"whose name the check does not resolve; it may "
                                         f"be {name}, and the check does not guess")
                    base = target.split(":", 1)[0]
                    if base == name or base.startswith(name + "_"):
                        raise InputError(f"{where}: {shown} in {what} sets {target}; "
                                         f"the check resolves only =, ?= and :=")

    def raw(self, name, upto=None, overrides_ok=False):
        """(value, Stmt, override) before stmts[upto], or (None, None, None)."""
        self._check_opaque(name)
        stmts = self.stmts if upto is None else self.stmts[:upto]
        for s in stmts:
            # BitBake expands a ${...} in a variable name when it finalises
            # the recipe: SRC${X} may be SRCREV.
            if s.flag is None and "$" in s.name and name.startswith(s.name.split("$", 1)[0]):
                raise InputError(f"{s.where}: {s.name} is a variable name the check does "
                                 f"not resolve; it may be {name}, and the check does "
                                 f"not guess")
        plain, by_ovr = None, {}
        for idx, s in enumerate(stmts):
            if s.name != name or s.flag is not None:
                continue
            if s.op not in ("=", "?=", ":="):
                raise InputError(f"{s.where}: {name} {s.op} \"...\"; the check "
                                 f"resolves only =, ?= and :=")
            if "${@" in s.value:
                raise InputError(f"{s.where}: {name} uses ${{@...}} (inline Python); "
                                 f"the check does not evaluate it")
            if s.overrides:
                if not (overrides_ok and len(s.overrides) == 1
                        and s.overrides[0] in self.allowed):
                    raise InputError(f"{s.where}: {name}:{':'.join(s.overrides)} is an "
                                     f"override the check does not resolve")
                key = s.overrides[0]
            else:
                key = None
            cur = plain if key is None else by_ovr.get(key)
            if s.op == "?=" and cur is not None:
                continue
            value = s.value
            if s.op == ":=":
                value = self.expand_text(value, s.where, name, upto=idx)
            entry = (value, s)
            if key is None:
                plain = entry
            else:
                by_ovr[key] = entry
        if len(by_ovr) > 1:
            raise InputError(f"{name} is set for {', '.join(sorted(by_ovr))}; "
                             f"the lock comment names neither alone")
        if by_ovr:
            key, (value, s) = next(iter(by_ovr.items()))
            return value, s, key
        if plain:
            return plain[0], plain[1], None
        return None, None, None

    def expand_text(self, text, where, what, upto=None, depth=0):
        if depth > 20:
            raise InputError(f"{where}: {what}: ${{...}} expansion does not end")
        if "${@" in text:
            raise InputError(f"{where}: {what} uses ${{@...}} (inline Python); "
                             f"the check does not evaluate it")

        def sub(m):
            value, s, _ = self.raw(m.group(1), upto)
            if value is None:
                raise InputError(f"{where}: {what} refers to ${{{m.group(1)}}}, "
                                 f"which no file read sets")
            return self.expand_text(value, s.where, m.group(1), upto, depth + 1)

        out = VAR_REF.sub(sub, text)
        if "${" in out:
            raise InputError(f"{where}: {what} has a ${{...}} the check does not resolve")
        return out

    def get(self, name, overrides_ok=False):
        """(expanded value, where, override used) or (None, None, None)."""
        value, s, key = self.raw(name, overrides_ok=overrides_ok)
        if value is None:
            return None, None, None
        return self.expand_text(value, s.where, name), s, key


def may_append(base):
    """Whether a file named <base> is a bbappend that names the library or can
    apply to a recipe of it: a % in the name matches any rest of the
    recipe's name, so imx-%.bbappend and %.bbappend apply to it too."""
    if not base.endswith(".bbappend"):
        return False
    return base.startswith(RECIPE) or ("%" in base and RECIPE.startswith(base[:base.index("%")]))


def append_applies(append_base, recipe_base):
    """BitBake's rule: a bbappend applies to the recipe of the same file name; a
    % in the append's name matches any rest of the recipe's name."""
    stem = append_base[:-len(".bbappend")] + ".bb"
    if "%" in stem:
        return recipe_base.startswith(stem[:stem.index("%")])
    return stem == recipe_base


def normalise_repo(url):
    """host (lower case), port when given, and path of a URL, without scheme,
    user, ;parameters (src_uri_checks reads those), trailing slash or .git."""
    url = url.split(";", 1)[0]
    m = re.fullmatch(r"[A-Za-z][A-Za-z0-9+.-]*://(?:[^@/]*@)?([^/:]+)(:\d+)?(/.*)?", url)
    if not m:
        return None
    path = (m.group(3) or "").rstrip("/")
    if path.endswith(".git"):
        path = path[:-4]
    return m.group(1).lower() + (m.group(2) or "") + path


# The git URL parameters the check resolves. Any other parameter (subpath=,
# destsuffix=, usehead=, bareclone=, nocheckout=, lfs=, user=, ...) changes
# what is fetched or where it lands in ways the check does not follow: FAIL.
GIT_PARAMS = ("protocol", "branch", "name", "rev", "tag", "nobranch")


def src_uri_checks(value, where, lock, rep):
    """The repo, srcrev and srcbranch rules on the library's SRC_URI: exactly
    one entry, a git:// URL naming ELE_REPO's host and path over its scheme,
    on branch=ELE_BRANCH, with no parameter that selects another revision."""
    entries = value.split()
    gits = [u for u in entries if re.match(r"git://", u)]
    for u in entries:
        if u not in gits:
            rep.add("FAIL", "repo", f"SRC_URI at {where} has {u}, not a git:// URL: the "
                    f"lock pins one git commit, and a patch, archive, file or submodule "
                    f"fetch beside it changes the source the build compiles")
    if len(gits) != 1:
        rep.add("FAIL", "repo", f"SRC_URI at {where} has {len(gits)} git URLs, not one: "
                f"{' '.join(gits) or 'none'}")
        return
    url = gits[0]
    params, bad = {}, []
    for p in url.split(";")[1:]:
        if not p:
            continue
        k, eq, v = p.partition("=")
        if not eq:
            bad.append(f"{p} (no value)")
        elif k in params:
            bad.append(f"{k}= given twice")
        elif k not in GIT_PARAMS:
            bad.append(f"{p} (a parameter the check does not resolve)")
        params[k] = v
    for b in bad:
        rep.add("FAIL", "repo", f"SRC_URI at {where}: {b} in {url}")

    want = normalise_repo(lock["ELE_REPO"])
    got = normalise_repo(url)
    scheme = lock["ELE_REPO"].split("://", 1)[0].lower()
    proto = params.get("protocol", "git")
    if got != want:
        rep.add("FAIL", "repo", f"ELE_REPO {lock['ELE_REPO']} names {want}, SRC_URI at "
                f"{where} names {got} ({url})")
    elif proto != scheme:
        rep.add("FAIL", "repo", f"ELE_REPO {lock['ELE_REPO']} is fetched over {scheme}, "
                f"SRC_URI at {where} over protocol={proto} ({url})")
    elif not bad:
        rep.add("PASS", "repo", f"ELE_REPO {lock['ELE_REPO']} and SRC_URI at {where} name "
                f"{want} over {scheme}")

    if "name" in params:
        rep.add("FAIL", "srcrev", f"SRC_URI at {where} names its fetcher ({params['name']}): "
                f"BitBake takes the revision from SRCREV_<name>; the check compares "
                f"SRCREV only")
    if "tag" in params:
        rep.add("FAIL", "srcrev", f"SRC_URI at {where} has tag={params['tag']}: BitBake "
                f"resolves the tag at fetch time, not ELE_COMMIT {lock['ELE_COMMIT']}")
    if "rev" in params and params["rev"] != lock["ELE_COMMIT"]:
        rep.add("FAIL", "srcrev", f"SRC_URI at {where} has rev={params['rev']}: BitBake "
                f"fetches it in place of SRCREV; ELE_COMMIT is {lock['ELE_COMMIT']}")
    if "nobranch" in params:
        rep.add("FAIL", "srcbranch", f"SRC_URI at {where} has nobranch={params['nobranch']}: "
                f"BitBake does not check that the revision is on ELE_BRANCH "
                f"{lock['ELE_BRANCH']}")
    if "branch" not in params:
        rep.add("FAIL", "srcbranch", f"SRC_URI at {where} has no branch=: BitBake takes "
                f"its default branch, not ELE_BRANCH {lock['ELE_BRANCH']}")
    elif params["branch"] != lock["ELE_BRANCH"]:
        rep.add("FAIL", "srcbranch", f"ELE_BRANCH is {lock['ELE_BRANCH']}, SRC_URI at "
                f"{where} has branch={params['branch']}")


# --- the checks ----------------------------------------------------------------

class Report:
    def __init__(self):
        self.lines, self.failed = [], False

    def add(self, status, check, detail):
        self.lines.append(f"{status} {check}: {detail}")
        if status == "FAIL":
            self.failed = True


def tree_checks(root, rep):
    lock, header = parse_lock(os.path.join(root, LOCK))
    rep.add("PASS", "lock-form", f"{LOCK}: {len(LOCK_NAMES)} names, each once, "
            f"none empty or UNREAD, values well formed")
    man = parse_manifest(os.path.join(root, MANIFEST))

    b = re.fullmatch(r"lf-(\S+)", lock["ELE_BRANCH"])
    r = re.fullmatch(r"refs/tags/rel_imx_(\S+)", man["layer_meta_imx_ref"])
    if not b or not r:
        rep.add("FAIL", "release", f"ELE_BRANCH {lock['ELE_BRANCH']} or layer_meta_imx_ref "
                f"{man['layer_meta_imx_ref']} is not lf-<ver> / refs/tags/rel_imx_<ver>")
    elif b.group(1) == r.group(1):
        rep.add("PASS", "release", f"ELE_BRANCH {lock['ELE_BRANCH']} and layer_meta_imx_ref "
                f"{man['layer_meta_imx_ref']} name release {b.group(1)}")
    else:
        rep.add("FAIL", "release", f"ELE_BRANCH {lock['ELE_BRANCH']} names release "
                f"{b.group(1)}, layer_meta_imx_ref {man['layer_meta_imx_ref']} names "
                f"{r.group(1)}")

    prefixes = header_prefixes(header)
    for layer, key in (("meta-imx", "layer_meta_imx_commit"),
                       ("meta-freescale", "layer_meta_freescale_commit")):
        check, full = f"header-{layer}", man[key]
        found = prefixes[layer]
        if not found:
            rep.add("INFO", check, f"the {LOCK} header gives no commit prefix after {layer}")
            continue
        for line, p in found:
            if full.startswith(p):
                rep.add("PASS", check, f"{LOCK}:{line}: {p} is a prefix of {key} {full}")
            else:
                rep.add("FAIL", check, f"{LOCK}:{line}: the header names {p}, "
                        f"{MANIFEST} {key} is {full}")

    hits, count = layer_overrides(root)
    for h in hits:
        rep.add("FAIL", "layer-overrides", h)
    if not hits:
        rep.add("PASS", "layer-overrides", f"no file of {count} under {LAYER_TREE}/ "
                f"overrides {RECIPE}, replaces or provides it, or is an {RECIPE} "
                f"bbappend")
    return lock, header


def named_override(header):
    text = " ".join(t for _, t in header)
    named = [o for o in MACHINE_OVERRIDES if word(o).search(text)]
    return named if len(named) == 1 else list(MACHINE_OVERRIDES)


def recipe_checks(lock, header, meta_imx, meta_freescale, rep):
    allowed = named_override(header)
    recipe_base, base_files = DEFAULT_RECIPE_FILE, []
    if meta_freescale:
        recipes = [p for p in walk(meta_freescale)
                   if re.fullmatch(re.escape(RECIPE) + r"_[^/]*\.bb", os.path.basename(p))]
        if len(recipes) != 1:
            raise InputError(f"meta-freescale has {len(recipes)} {RECIPE}_*.bb recipes, "
                             f"not one: " + ", ".join(os.path.relpath(p, meta_freescale)
                                                       for p in recipes))
        base_files = recipes
        recipe_base = os.path.basename(recipes[0])
        # BitBake applies every bbappend of the recipe, in any layer; the
        # check reads meta-imx's only.
        for p in walk(meta_freescale):
            base = os.path.basename(p)
            if base.endswith(".bbappend") and append_applies(base, recipe_base):
                rep.add("FAIL", "bbappend-count", f"meta-freescale has a bbappend of "
                        f"{recipe_base}, which the check does not read: "
                        f"{os.path.relpath(p, meta_freescale)}")

    appends = []
    if meta_imx:
        # A recipe of the library in meta-imx (a higher-priority layer) can be
        # built in place of meta-freescale's, which the check reads as the base.
        replaced = [os.path.relpath(p, meta_imx) for p in walk(meta_imx)
                    if REPLACEMENT_BB.fullmatch(os.path.basename(p))]
        if replaced:
            raise InputError(f"meta-imx has an {RECIPE} recipe the check does not read as "
                             f"the base (it reads meta-freescale's): " + ", ".join(replaced))
        candidates = [p for p in walk(meta_imx) if may_append(os.path.basename(p))]
        appends = [p for p in candidates if append_applies(os.path.basename(p), recipe_base)]
        names = ", ".join(os.path.relpath(p, meta_imx) for p in appends) or "none"
        for p in candidates:
            if p not in appends:
                rep.add("INFO", "bbappend-count", f"not counted, applies to another recipe "
                        f"than {recipe_base}: {os.path.relpath(p, meta_imx)}")
        rep.add("PASS" if len(appends) == 1 else "FAIL", "bbappend-count",
                f"{len(appends)} bbappend(s) apply to {recipe_base} in meta-imx: {names}")

    rec = Recipe(allowed)
    for p in base_files:
        rec.read(p, meta_freescale, "meta-freescale")
    for p in appends:
        rec.read(p, meta_imx, "meta-imx")
    weak_note = "" if meta_freescale else \
        " (a ?= default: the base recipe's value wins; give --meta-freescale)"

    if meta_imx:
        for check, var, pin in (("srcrev", "SRCREV", "ELE_COMMIT"),
                                ("srcbranch", "SRCBRANCH", "ELE_BRANCH")):
            if not appends:
                rep.add("FAIL", check, f"meta-imx has no {RECIPE} bbappend to read {var} from")
                continue
            value, s, _ = rec.get(var)
            if value is None:
                rep.add("FAIL", check, f"{var} is not set in the files read")
                continue
            note = weak_note if s.op == "?=" else ""
            if value == lock[pin]:
                rep.add("PASS", check, f"{pin} {lock[pin]} = {var} at {s.where}{note}")
            else:
                rep.add("FAIL", check, f"{pin} is {lock[pin]}, {var} at {s.where} is "
                        f"{value}{note}")

        # BitBake takes a fetcher's revision from SRCREV_<name> (name "default"
        # when SRC_URI gives none) before SRCREV; the check resolves SRCREV only.
        for s in rec.stmts:
            if s.name.startswith("SRCREV_"):
                rep.add("FAIL", "srcrev", f"{s.name} at {s.where} may select the revision "
                        f"BitBake fetches; the check compares SRCREV only")

        value, s, _ = rec.get("SRC_URI")
        if value is None and meta_freescale:
            # Both layers were read and neither names the repository (a class
            # or an unread include may set it): the pin is not established.
            rep.add("FAIL", "repo", "SRC_URI is not set in the files read (the meta-imx "
                    "bbappend and the meta-freescale recipe and its includes); the "
                    "repository the image builds is not established")
        elif value is None:
            rep.add("INFO", "repo", "SRC_URI is not set in the meta-imx bbappend; give "
                    "--meta-freescale to read the base recipe's")
        else:
            src_uri_checks(value, s.where, lock, rep)

    if meta_freescale:
        value, s, key = rec.get("PLAT", overrides_ok=True)
        if value is None:
            rep.add("FAIL", "plat", "PLAT is not set in the files read")
        else:
            how = (f"PLAT:{key}" if key else
                   f"plain PLAT, no PLAT:{'/'.join(allowed)} override")
            if value == lock["ELE_PLAT"]:
                rep.add("PASS", "plat", f"ELE_PLAT {lock['ELE_PLAT']} = {how} at {s.where}")
            else:
                rep.add("FAIL", "plat", f"ELE_PLAT is {lock['ELE_PLAT']}, {how} at {s.where} "
                        f"is {value}")


def main(argv):
    default_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(
        prog="ele-lib-pins-check.py",
        description="Check offline that secure-key-handling/ele-lib.lock names the "
                    "secure-enclave library the platform image's BSP layers build.",
        epilog="Exit 0 on pass, 1 on any FAIL, 2 on a usage error or unreadable input.")
    ap.add_argument("--root", default=default_root, metavar="DIR",
                    help="the repository tree (default: this repository)")
    ap.add_argument("--tree-only", action="store_true",
                    help="run only the in-tree checks")
    ap.add_argument("--meta-imx", metavar="DIR",
                    help="a meta-imx checkout at manifest.lock's layer_meta_imx_commit")
    ap.add_argument("--meta-freescale", metavar="DIR",
                    help="a meta-freescale checkout at layer_meta_freescale_commit")
    args = ap.parse_args(argv)

    rep = Report()
    try:
        if args.tree_only and (args.meta_imx or args.meta_freescale):
            raise InputError("--tree-only takes no layer checkout")
        for opt, d in (("--root", args.root), ("--meta-imx", args.meta_imx),
                       ("--meta-freescale", args.meta_freescale)):
            if d is not None and not os.path.isdir(d):
                raise InputError(f"{opt} {d} is not a directory")
        lock, header = tree_checks(args.root, rep)
        if args.meta_imx or args.meta_freescale:
            recipe_checks(lock, header, args.meta_imx, args.meta_freescale, rep)
    except InputError as e:
        for line in rep.lines:
            print(line)
        print(f"ele-lib-pins-check: {e}", file=sys.stderr)
        return 2
    except OSError as e:
        print(f"ele-lib-pins-check: {e}", file=sys.stderr)
        return 2
    for line in rep.lines:
        print(line)
    print(f"SUMMARY ele-lib-pins: {'FAIL' if rep.failed else 'PASS'}")
    return 1 if rep.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
