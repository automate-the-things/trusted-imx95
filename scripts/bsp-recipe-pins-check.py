#!/usr/bin/env python3
"""bsp-recipe-pins-check: do the standalone secure-world pins name the
firmware the platform image builds?

secure-world/bsp.lock pins TF-A (TFA_COMMIT) and OP-TEE (OPTEE_COMMIT) for
`make secure-world`; boot-container/inputs.lock pins U-Boot and the ELE
firmware for the boot image. The platform image builds the same components
from meta-imx's recipes at layer_meta_imx_commit (platform-image/manifest.lock).
This script checks, offline, that both routes name the same sources.

In-tree checks (always run; alone with --tree-only):
  meta-imx-commit   META_IMX_COMMIT = meta_imx_commit = layer_meta_imx_commit
  manifest-tag      LF_RELEASE = manifest_tag
  manifest-commit   MANIFEST_COMMIT = manifest_commit
  tfa-tag           TFA_TAG = LF_RELEASE
  ftpm-srcrev       optee-ftpm's SRCREV_ftpm line = FTPM_COMMIT
  mstpm-srcrev      optee-ftpm's SRCREV_mstpm line = MSTPM_COMMIT
  layer-overrides   no file under platform-image/ overrides the source or
                    version of imx-atf, optee-os(-tadevkit), u-boot-imx or
                    firmware-ele-imx (each line that touches them is INFO);
                    code, unset, computed names and provider swaps that may
                    do so fail closed

Recipe checks (with --meta-imx DIR): the recipe each lock comment names is
read at that path in DIR, with its require/include chain inside DIR, and
  tfa-srcrev        TFA_COMMIT = imx-atf SRCREV
  optee-srcrev      OPTEE_COMMIT = optee-os SRCREV
  uboot-srcrev      uboot_commit = u-boot-imx-common SRCREV
  uboot-srcbranch   uboot_branch = u-boot-imx-common SRCBRANCH
  ele-version       ele_version = firmware-ele-imx PV
  ele-installer     file name of ele_installer_url = <PN>-<PV>-<IMX_SRCREV_ABBREV>.bin
  ele-sha256        ele_installer_sha256 = SRC_URI[sha256sum]

Only plain =, ?= and := assignments and ${VAR} expansion of variables set in
the files read are resolved. Any other construct on a variable a check needs
(an override, +=, .=, ${@...}, a require outside DIR that a later plain
assignment does not supersede, code that names it or may write a variable
whose name it cannot read) exits 2 naming it; the script never guesses.

Output: PASS|FAIL|INFO <check>: <detail> lines, then
SUMMARY bsp-recipe-pins: PASS|FAIL. Exit 0 on pass, 1 on any FAIL, 2 on a
usage error or input it cannot parse. Documented in
docs/secure-world/recipe-pins.md.
"""

import argparse
import ast
import os
import re
import sys
import textwrap

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ROOT = os.path.dirname(HERE)

BSP_LOCK = "secure-world/bsp.lock"
INPUTS_LOCK = "boot-container/inputs.lock"
MANIFEST_LOCK = "platform-image/manifest.lock"
LAYER = "platform-image"

# The recipes whose source or version this layer never overrides. The
# tadevkit is built from the same OP-TEE tree the TAs are signed against.
FAMILY = ("optee-os-tadevkit", "firmware-ele-imx", "u-boot-imx", "optee-os", "imx-atf")

# Each component: the lock whose comment names its recipe, and the recipe
# file name pattern the comment carries.
COMPONENTS = (
    ("imx-atf", BSP_LOCK, r"imx-atf_[^/\s]+?\.bb"),
    ("optee-os", BSP_LOCK, r"optee-os_[^/\s]+?\.bb"),
    ("u-boot-imx", INPUTS_LOCK, r"u-boot-imx-common_[^/\s]+?\.inc"),
    ("firmware-ele-imx", INPUTS_LOCK, r"firmware-ele-imx_[^/\s]+?\.bb"),
)

SHA1 = re.compile(r"^[0-9a-f]{40}$")

ASSIGN = re.compile(
    r"^(?:export\s+)?(?P<name>[A-Za-z0-9_${}/~+-]+(?::[A-Za-z0-9_${}/~+.-]+)*)"
    r"(?P<flag>\[[^\]]+\])?\s*(?P<op>\?\?=|\?=|:=|\+=|=\+|\.=|=\.|=)\s*(?P<val>.*)$"
)
FUNC = re.compile(r"^(?:python\s+|fakeroot\s+)*[A-Za-z0-9_${}:.-]*\s*\(\s*\)\s*\{\s*$|^python\s*\{\s*$")
KEYWORD = re.compile(r"^(inherit|inherit_defer|addtask|deltask|addhandler|EXPORT_FUNCTIONS|addpylib)\b")
INCLUDE = re.compile(r"^(require|include)\s+(\S+)\s*$")
EXPORT_ONLY = re.compile(r"^export\s+[A-Za-z0-9_]+\s*$")
UNSET = re.compile(r"^unset\s+(\S+)")
REF = re.compile(r"\$\{([^}]*)\}")
PYCODE = re.compile(r"^(?:fakeroot\s+)?python\b|^def\s")
INHERIT = re.compile(r"^(?:inherit|inherit_defer)\s+(.*)$")

# Variables besides SRCREV*, SRC_URI and PREFERRED_VERSION* that choose the
# source a recipe builds or its version.
SOURCE_VARS = ("SRCBRANCH", "PV", "SRCPV", "S", "UNPACKDIR", "EXTERNALSRC", "EXTERNALSRC_BUILD")

# The context of a configuration file or class: it applies to every recipe.
GLOBAL = "every recipe"

# Calls a ${@...} expression in the layer may make: datastore reads, messages,
# the bb.utils / oe.utils selectors and string methods. Anything else may
# change a variable and fails the layer check.
READ_CALLS = frozenset(
    (
        "getVar getVarFlag fatal note warn contains contains_any conditional vartrue "
        "split strip rstrip lstrip replace join startswith endswith lower upper format str int len bool"
    ).split()
)

# Datastore calls that write, and calls that run or reach code by name.
MUTATOR = re.compile(r"^(?:set|append|prepend|del|rename)Var")
DYNAMIC = frozenset(("exec", "eval", "compile", "getattr", "setattr", "delattr", "__import__", "globals", "locals", "vars"))


class ParseError(Exception):
    """Input the script cannot resolve without guessing: exit 2."""


class Report:
    def __init__(self):
        self.failed = False

    def line(self, kind, check, detail):
        if kind == "FAIL":
            self.failed = True
        print(f"{kind} {check}: {detail}")

    def compare(self, check, what, want, got):
        if want == got:
            self.line("PASS", check, f"{what}: {got}")
        else:
            self.line("FAIL", check, f"{what}: lock has {want}, recipe has {got}")


# ---------------------------------------------------------------- locks


def read_lock(root, rel):
    """Return (values, comment lines) of a key=value lock file."""
    path = os.path.join(root, rel)
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except OSError as e:
        raise ParseError(f"cannot read {rel}: {e.strerror}") from e
    values, comments = {}, []
    for n, raw in enumerate(lines, 1):
        s = raw.strip()
        if not s:
            comments.append("")
            continue
        if s.startswith("#"):
            comments.append(s[1:].strip())
            continue
        if "=" not in s:
            raise ParseError(f"{rel}:{n}: not a key=value line")
        key, val = s.split("=", 1)
        values.setdefault(key, []).append(val)
    return values, comments


def one(values, rel, key):
    got = values.get(key)
    if not got:
        raise ParseError(f"{rel} has no {key}")
    if len(got) != 1:
        raise ParseError(f"{rel} sets {key} {len(got)} times")
    return got[0]


def comment_paths(comments, pattern):
    """The recipe paths a lock's comments name; a path broken after a '/'
    continues on the next comment line."""
    text = ""
    for c in comments:
        if text.endswith("/") and c:
            text += c
        else:
            text += "\n" + c
    found = []
    for m in re.finditer(r"[A-Za-z0-9_./+%-]*?" + pattern, text):
        p = m.group(0).lstrip("./")
        if p not in found:
            found.append(p)
    return found


# ------------------------------------------------------------ recipe text


def logical_lines(path):
    """(line number, text) with backslash continuations joined."""
    with open(path, encoding="utf-8") as f:
        raw = f.read().splitlines()
    out, buf, start = [], None, 0
    for n, line in enumerate(raw, 1):
        if buf is None:
            buf, start = "", n
        if line.endswith("\\"):
            buf += line[:-1] + " "
            continue
        buf += line
        out.append((start, buf))
        buf = None
    if buf is not None:
        out.append((start, buf))
    return out


def unquote(val, where):
    val = val.strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
        return val[1:-1]
    raise ParseError(f"{where}: value {val!r} is not quoted")


def inline_exprs(text):
    """The source of every ${@...} expression in text, None for one whose
    braces do not close."""
    out, i = [], 0
    while True:
        j = text.find("${@", i)
        if j < 0:
            return out
        depth, k = 1, j + 3
        while k < len(text) and depth:
            depth += {"{": 1, "}": -1}.get(text[k], 0)
            k += 1
        out.append(None if depth else text[j + 3 : k - 1])
        i = k


def call_name(node):
    f = node.func
    if isinstance(f, ast.Attribute):
        return f.attr
    if isinstance(f, ast.Name):
        return f.id
    return None


def inline_why(expr):
    """None when a ${@...} expression only reads (every call is in
    READ_CALLS, no private attribute), else why it may write."""
    if expr is None:
        return "has a ${@...} expression whose braces do not close"
    try:
        tree = ast.parse(expr.strip(), mode="eval")
    except SyntaxError:
        return "has a ${@...} expression this check cannot parse"
    for node in ast.walk(tree):
        if isinstance(node, ast.Call):
            name = call_name(node)
            if name not in READ_CALLS:
                return f"has a ${{@...}} expression that calls {name or 'a computed function'}"
        if isinstance(node, ast.Attribute) and node.attr.startswith("_"):
            return f"has a ${{@...}} expression that reads {node.attr}"
    return None


def py_writes(src):
    """(literal variable names, any) Python source may set through the
    datastore; any is True when a write's name is not a literal, when code is
    run or reached by name, or when the source does not parse."""
    try:
        tree = ast.parse(textwrap.dedent(src))
    except SyntaxError:
        return set(), True
    names, anyvar = set(), False
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        name = call_name(node)
        if name is None or name in DYNAMIC:
            anyvar = True
        elif MUTATOR.match(name):
            a = node.args[0] if node.args else None
            if isinstance(a, ast.Constant) and isinstance(a.value, str):
                names.add(re.split(r"[:\[]", a.value)[0])
            else:
                anyvar = True
    return names, anyvar


class Recipe:
    """The ordered assignments of a recipe and of the files it requires
    inside the meta-imx tree. Every assignment is recorded; a construct this
    check does not resolve is an error only when a variable it resolves
    depends on it."""

    def __init__(self, top, path):
        self.top = os.path.realpath(top)
        self.path = path
        self.events = []
        self.files = []
        self._read(os.path.realpath(path), [])

    def rel(self, path):
        return os.path.relpath(path, self.top)

    def _find_include(self, cur, target):
        cands = [os.path.join(os.path.dirname(cur), target), os.path.join(self.top, target)]
        for d in sorted(os.listdir(self.top)):
            if os.path.isdir(os.path.join(self.top, d)) and not d.startswith("."):
                cands.append(os.path.join(self.top, d, target))
        for c in cands:
            r = os.path.realpath(c)
            if os.path.isfile(r) and (r + os.sep).startswith(self.top + os.sep):
                return r
        return None

    def _read(self, path, stack):
        if path in stack:
            raise ParseError(f"{self.rel(path)}: require cycle")
        if len(stack) > 20:
            raise ParseError(f"{self.rel(path)}: require nesting deeper than 20")
        self.files.append(self.rel(path))
        lines = logical_lines(path)
        i = 0
        while i < len(lines):
            n, text = lines[i]
            where = f"{self.rel(path)}:{n}"
            s = text.strip()
            i += 1
            if not s or s.startswith("#"):
                continue
            m = INCLUDE.match(s)
            if m:
                found = None
                if "${" not in m.group(2):
                    found = self._find_include(path, m.group(2))
                if found is None:
                    self.events.append(("taint", f"'{s}' at {where} (not read: outside the meta-imx tree or not a plain path)"))
                else:
                    self._read(found, stack + [path])
                continue
            if KEYWORD.match(s) or EXPORT_ONLY.match(s):
                continue
            if FUNC.match(s) or (s.startswith("def ") and s.endswith(":")):
                body = []
                if s.startswith("def "):
                    while i < len(lines) and (not lines[i][1].strip() or lines[i][1][0] in " \t"):
                        body.append(lines[i][1])
                        i += 1
                else:
                    while i < len(lines) and lines[i][1].rstrip() != "}":
                        body.append(lines[i][1])
                        i += 1
                    i += 1
                body = "\n".join(body)
                if PYCODE.match(s):
                    names, anyvar = py_writes(body)
                else:
                    names, anyvar = self._inline_writes(body)
                self.events.append(("code", body, where, names, anyvar))
                continue
            m = UNSET.match(s)
            if m:
                self.events.append(("unset", m.group(1), where))
                continue
            m = ASSIGN.match(s)
            if not m:
                raise ParseError(f"{where}: unrecognised construct {s[:60]!r}")
            name = m.group("name")
            base = name.split(":")[0]
            key = base + (m.group("flag") or "")
            if "${@" in m.group("val"):
                names, anyvar = self._inline_writes(m.group("val"))
                self.events.append(("code", m.group("val"), where, names, anyvar))
            self.events.append(("assign", key, name[len(base):], m.group("op"), m.group("val"), where))

    @staticmethod
    def _inline_writes(text):
        names, anyvar = set(), False
        for expr in inline_exprs(text):
            if expr is None:
                anyvar = True
                continue
            n, a = py_writes(expr.strip())
            names |= n
            anyvar = anyvar or a
        return names, anyvar

    def resolve(self, key, upto=None, chain=()):
        """(value, where) of key after the first `upto` events, or (None, None)."""
        chain = chain + (key,)
        upto = len(self.events) if upto is None else upto
        val, where, taint, immediate = None, None, None, False
        for idx, ev in enumerate(self.events[:upto]):
            if ev[0] == "taint":
                taint = ev[1]
                continue
            if ev[0] == "code":
                if f"'{key}'" in ev[1] or f'"{key}"' in ev[1] or key.split("[")[0] in ev[3]:
                    raise ParseError(f"{ev[2]}: code names {key}; a value set in code is not resolved by this check")
                if ev[4]:
                    raise ParseError(f"{ev[2]}: code may set a variable whose name this check cannot read, {key} included")
                continue
            if ev[0] == "unset":
                if ev[1] == key:
                    raise ParseError(f"{ev[2]}: 'unset {key}' is not resolved by this check")
                continue
            _, k, overrides, op, raw, w = ev
            if k != key:
                continue
            if overrides:
                raise ParseError(f"{w}: '{key}{overrides}' (an override) is not resolved by this check")
            if op not in ("=", "?=", ":="):
                raise ParseError(f"{w}: '{key} {op}' is not resolved by this check (plain =, ?= and := only)")
            v = unquote(raw, w)
            if op == ":=":
                v = self._expand(v, w, idx, chain)
            if op in ("=", ":="):
                val, where, taint, immediate = v, w, None, op == ":="
            elif val is None and taint is None:  # ?=
                val, where = v, w
        if taint is not None:
            raise ParseError(f"{key} may be set by {taint}; no later plain assignment decides it")
        if val is None:
            return None, None
        if not immediate:
            val = self._expand(val, where, upto, chain)
        return val, where

    def _expand(self, val, where, upto, chain):
        if "${@" in val:
            raise ParseError(f"{where}: a ${{@...}} python expression in {chain[-1]} is not resolved by this check")

        def sub(m):
            name = m.group(1)
            if name in chain:
                raise ParseError(f"{where}: ${{{name}}} refers to itself")
            if not re.fullmatch(r"[A-Za-z0-9_-]+", name):
                raise ParseError(f"{where}: ${{{name}}} is not resolved by this check")
            got, _ = self.resolve(name, upto, chain)
            if got is None:
                raise ParseError(f"{where}: ${{{name}}} in {chain[-1]} is not set in {', '.join(self.files)}")
            return got

        return REF.sub(sub, val)


# --------------------------------------------------------- git HEAD of DIR


def git_head(top):
    """The commit .git/HEAD of top resolves to, '' if top is no git tree."""
    git = os.path.join(top, ".git")
    if os.path.isfile(git):
        with open(git, encoding="utf-8") as f:
            line = f.read().strip()
        if not line.startswith("gitdir:"):
            raise ParseError(f"{git}: not a gitdir file")
        git = os.path.join(top, line.split(":", 1)[1].strip())
    if not os.path.isdir(git):
        return ""
    common = git
    cfile = os.path.join(git, "commondir")
    if os.path.isfile(cfile):
        with open(cfile, encoding="utf-8") as f:
            common = os.path.join(git, f.read().strip())
    with open(os.path.join(git, "HEAD"), encoding="utf-8") as f:
        head = f.read().strip()
    for _ in range(5):
        if SHA1.match(head):
            return head
        if not head.startswith("ref: "):
            raise ParseError(f"{git}/HEAD: cannot read {head[:40]!r}")
        ref = head[5:].strip()
        for d in (git, common):
            p = os.path.join(d, ref)
            if os.path.isfile(p):
                with open(p, encoding="utf-8") as f:
                    head = f.read().strip()
                break
        else:
            head = ""
            packed = os.path.join(common, "packed-refs")
            if os.path.isfile(packed):
                with open(packed, encoding="utf-8") as f:
                    for line in f:
                        parts = line.split()
                        if len(parts) == 2 and parts[1] == ref:
                            head = parts[0]
            if not head:
                raise ParseError(f"{git}: HEAD names {ref}, which does not resolve")
    raise ParseError(f"{git}/HEAD: symbolic refs nest too deep")


# ---------------------------------------------------------- in-tree checks


def check_tree(root, rep, bsp, inputs, manifest):
    b = lambda k: one(bsp, BSP_LOCK, k)  # noqa: E731
    i = lambda k: one(inputs, INPUTS_LOCK, k)  # noqa: E731
    m = lambda k: one(manifest, MANIFEST_LOCK, k)  # noqa: E731

    commits = {
        f"META_IMX_COMMIT ({BSP_LOCK})": b("META_IMX_COMMIT"),
        f"meta_imx_commit ({INPUTS_LOCK})": i("meta_imx_commit"),
        f"layer_meta_imx_commit ({MANIFEST_LOCK})": m("layer_meta_imx_commit"),
    }
    if len(set(commits.values())) == 1:
        rep.line("PASS", "meta-imx-commit", "META_IMX_COMMIT = meta_imx_commit = layer_meta_imx_commit = " + b("META_IMX_COMMIT"))
    else:
        rep.line("FAIL", "meta-imx-commit", "the three locks name different meta-imx commits: " + ", ".join(f"{k} {v}" for k, v in commits.items()))

    pairs = (
        ("manifest-tag", "LF_RELEASE", b("LF_RELEASE"), "manifest_tag", m("manifest_tag")),
        ("manifest-commit", "MANIFEST_COMMIT", b("MANIFEST_COMMIT"), "manifest_commit", m("manifest_commit")),
        ("tfa-tag", "TFA_TAG", b("TFA_TAG"), "LF_RELEASE", b("LF_RELEASE")),
    )
    for check, ka, va, kb, vb in pairs:
        if va == vb:
            rep.line("PASS", check, f"{ka} = {kb} = {va}")
        else:
            rep.line("FAIL", check, f"{ka} is {va}, {kb} is {vb}")

    check_ftpm(root, rep, b("FTPM_COMMIT"), b("MSTPM_COMMIT"))
    check_layer(root, rep)


def check_ftpm(root, rep, ftpm, mstpm):
    """The rule test/platform_image_ftpm_test.sh applies, on the value BitBake
    builds: the optee-ftpm recipe's effective SRCREV_<name> (its last plain
    assignment, through the files it requires) is the bsp.lock commit, and
    nothing else in the layer sets it. A construct that could change the value
    and that this check does not resolve (an override, +=, an unread include,
    code naming the variable) is a FAIL, never a PASS."""
    found = []
    for dirpath, dirnames, filenames in os.walk(os.path.join(root, LAYER)):
        dirnames.sort()
        found += [os.path.join(dirpath, f) for f in sorted(filenames) if re.fullmatch(r"optee-ftpm_.+\.bb", f)]
    if len(found) != 1:
        rep.line("FAIL", "ftpm-srcrev", f"want one optee-ftpm_*.bb under {LAYER}/, found {len(found)}")
        return
    rel = os.path.relpath(found[0], root)
    try:
        recipe = Recipe(os.path.join(root, LAYER), found[0])
    except ParseError as e:
        for check in ("ftpm-srcrev", "mstpm-srcrev"):
            rep.line("FAIL", check, f"{rel}: {e}; cannot resolve its revisions")
        return
    own = {os.path.join(LAYER, f) for f in recipe.files}
    others = ftpm_setters(root, own)
    for check, var, lockkey, want in (("ftpm-srcrev", "SRCREV_ftpm", "FTPM_COMMIT", ftpm), ("mstpm-srcrev", "SRCREV_mstpm", "MSTPM_COMMIT", mstpm)):
        try:
            got, where = recipe.resolve(var)
        except ParseError as e:
            rep.line("FAIL", check, f"{rel}: {e}; cannot show {var} is {lockkey} ({BSP_LOCK})")
            continue
        bad = [w for w, name in others if name == var or name is None]
        if got is None:
            rep.line("FAIL", check, f"{rel} sets no {var} ({lockkey} of {BSP_LOCK} is {want})")
        elif got != want:
            rep.line("FAIL", check, f"{var} in {rel} is {got} ({where}), {lockkey} ({BSP_LOCK}) is {want}")
        elif bad:
            rep.line("FAIL", check, f"{var} in {rel} = {want} ({where}), but {', '.join(bad)} may set it for optee-ftpm")
        else:
            rep.line("PASS", check, f"{var} in {rel} = {lockkey} ({BSP_LOCK}) = {want} ({where}, the effective value)")


def ftpm_setters(root, own):
    """(file:line, variable) of every line under the layer, outside the
    optee-ftpm recipe and the files it requires, that may set its SRCREV_ftpm
    or SRCREV_mstpm: an optee-ftpm bbappend's SRCREV* (variable None: any of
    them), a SRCREV_ftpm / SRCREV_mstpm assignment or unset in any other file,
    and, in an optee-ftpm bbappend or a configuration file or class, Python
    code, a ${@...} expression that may write, an unset of SRCREV* or a
    variable name built from ${...} (variable None)."""
    hits = []
    layer = os.path.join(root, LAYER)
    for dirpath, dirnames, filenames in os.walk(layer):
        dirnames.sort()
        for f in sorted(filenames):
            path = os.path.join(dirpath, f)
            rel = os.path.relpath(path, root)
            # Configuration templates count: scripts/platform-image-build.sh
            # copies conf/*.conf.template into the build's conf/ (#309).
            if rel in own or not re.search(r"\.(bb|bbappend|inc|conf|bbclass)(\.template|\.sample)?$", f):
                continue
            append = f.endswith(".bbappend") and bool(append_targets(f, ("optee-ftpm",)))
            wide = append or is_global(f)
            for n, text in logical_lines(path):
                s = text.strip()
                if not s or s.startswith("#"):
                    continue
                if wide and (PYCODE.match(s) or s.startswith("addhandler") or any(inline_why(e) for e in inline_exprs(s))):
                    hits.append((f"{rel}:{n}", None))
                    continue
                m = UNSET.match(s)
                if m:
                    var = m.group(1)
                    if var in ("SRCREV_ftpm", "SRCREV_mstpm"):
                        hits.append((f"{rel}:{n}", var))
                    elif wide and (var == "SRCREV" or var.startswith("SRCREV_") or "${" in var):
                        hits.append((f"{rel}:{n}", None))
                    continue
                m = ASSIGN.match(s)
                if not m:
                    continue
                name = m.group("name")
                base = re.sub(r"_pn-.*$", "", name.split(":")[0])
                for_ftpm = re.search(r"(^|[:_])pn-optee-ftpm($|[:_])", name) is not None
                if base in ("SRCREV_ftpm", "SRCREV_mstpm"):
                    hits.append((f"{rel}:{n}", base))
                elif (append or for_ftpm) and (base == "SRCREV" or base.startswith("SRCREV_")):
                    hits.append((f"{rel}:{n}", None))
                elif wide and "${" in base:
                    hits.append((f"{rel}:{n}", None))
    return hits


def family_of(name):
    for f in FAMILY:
        if name == f:
            return f
    return None


def touched_recipe(name):
    """The family recipe a variable name targets through pn-<recipe> or
    PREFERRED_VERSION_<recipe>, else None."""
    alt = "|".join(re.escape(f) for f in FAMILY)
    m = re.search(r"(?:^|[:_])pn-(" + alt + r")(?=$|:)", name)
    if m:
        return m.group(1)
    m = re.match(r"PREFERRED_VERSION_(" + alt + r")(?=$|:)", name)
    if m:
        return m.group(1)
    return None


def override_kind(name, flag, op, val):
    """Why an assignment in a family recipe's context overrides its source or
    version, or None when it does not."""
    base = name.split(":")[0]
    overrides = name.split(":")[1:]
    base = re.sub(r"_pn-.*$", "", base)
    if base == "SRCREV" or base.startswith("SRCREV_"):
        return "sets " + base
    if base in SOURCE_VARS or base.startswith("PREFERRED_VERSION"):
        return "sets " + base
    if base == "SRC_URI":
        if flag:
            return "sets SRC_URI" + flag
        if "remove" in overrides:
            return "removes SRC_URI entries"
        adding = op in ("+=", "=+") or "append" in overrides or "prepend" in overrides
        if not adding:
            return "replaces SRC_URI"
        words = val.strip().strip("\"'").split()
        bad = [w for w in words if not w.startswith("file://")]
        if bad:
            return "adds a non-local SRC_URI entry " + bad[0]
    return None


def is_source_var(var):
    """Whether unsetting var may change a recipe's source or version."""
    return var == "SRC_URI" or override_kind(var, "", "=", "") is not None


def is_global(fname):
    """A configuration file, template or class: it may apply to every recipe."""
    return re.search(r"\.(conf|bbclass)(\.template|\.sample)?$|\.(template|sample)$", fname) is not None


def append_targets(fname, names):
    """The names among `names` whose recipes a bbappend file name applies to.
    As BitBake matches them, a '%' matches the rest of the recipe's file name,
    so 'optee%.bbappend' applies to every recipe whose file starts 'optee'."""
    stem = fname[: -len(".bbappend")]
    if "%" in stem:
        prefix = stem.split("%")[0]
        return [x for x in names if (x + "_").startswith(prefix) or prefix.startswith(x + "_")]
    return [x for x in names if stem.split("_")[0] == x]


def find_class(root, cls):
    for d in ("classes", "classes-recipe", "classes-global"):
        p = os.path.join(root, LAYER, d, cls + ".bbclass")
        if os.path.isfile(p):
            return p
    return None


def provider_why(base, val):
    """Why an assignment may put another recipe in a family recipe's place,
    or None."""
    words = val.strip().strip("\"'").split()
    m = re.fullmatch(r"PREFERRED_PROVIDER_(.+)", base)
    if m:
        prov = m.group(1)
        if (family_of(prov) or prov.startswith("virtual/")) and not (len(words) == 1 and family_of(words[0])):
            return f"makes {' '.join(words) or 'nothing'} the provider of {prov}, which a recipe of {', '.join(sorted(FAMILY))} may provide"
    if base in ("PROVIDES", "RPROVIDES"):
        hit = [w for w in words if family_of(w)]
        if hit:
            return f"lets this recipe provide {hit[0]}"
    return None


def scan_file(root, path, recipe, rep, seen):
    """INFO every line of path that touches a family recipe (all of it when
    recipe is a family recipe: a bbappend, a file it requires or a class it
    inherits), FAIL an override. recipe is GLOBAL for a configuration file or
    class, which applies to every recipe, and None for any other file. In a
    family or GLOBAL context, code this check does not read (Python, an event
    handler, a ${@...} expression that may write) fails, as do an unset of a
    source variable and a variable name built from ${...}."""
    if (path, recipe) in seen:
        return
    seen.add((path, recipe))
    rel = os.path.relpath(path, root)

    def fail(n, why):
        rep.line("FAIL", "layer-overrides", f"{rel}:{n} {why}")

    for n, text in logical_lines(path):
        s = text.strip()
        if not s or s.startswith("#"):
            continue
        shown = s if len(s) <= 120 else s[:117] + "..."
        if recipe:
            for expr in inline_exprs(s):
                why = inline_why(expr)
                if why:
                    fail(n, f"{why}; this check does not read what it sets for {recipe}")
            if PYCODE.match(s):
                fail(n, f"Python code runs in the context of {recipe} and may set its source variables; this check does not read code")
                continue
            if s.startswith("addhandler"):
                fail(n, f"adds an event handler that runs for {recipe}; this check does not read code")
                continue
        m = INCLUDE.match(s)
        if m and recipe:
            if recipe != GLOBAL:
                rep.line("INFO", "layer-overrides", f"{rel}:{n} ({recipe}): {s}")
            target = m.group(2)
            for cand in (os.path.join(os.path.dirname(path), target), os.path.join(root, LAYER, target)):
                if "${" not in target and os.path.isfile(cand):
                    scan_file(root, cand, recipe, rep, seen)
                    break
            else:
                if recipe == GLOBAL and "${" not in target:
                    rep.line("INFO", "layer-overrides", f"{rel}:{n}: {target} is not in {LAYER}/; not read")
                else:
                    fail(n, f"{target} is not in {LAYER}/; this check cannot read what it sets")
            continue
        m = INHERIT.match(s)
        if m and recipe:
            if recipe != GLOBAL:
                rep.line("INFO", "layer-overrides", f"{rel}:{n} ({recipe}): {shown}")
            for cls in m.group(1).split():
                found = None if "${" in cls else find_class(root, cls)
                if "${" in cls:
                    fail(n, f"inherits {cls}, a class name this check cannot read")
                elif found:
                    scan_file(root, found, recipe, rep, seen)
            continue
        m = UNSET.match(s)
        if m and recipe:
            var = m.group(1)
            if "${" in var or is_source_var(var):
                fail(n, f"unsets {var} for {recipe}")
            continue
        m = ASSIGN.match(s)
        if not m:
            continue
        name, flag, op = m.group("name"), m.group("flag") or "", m.group("op")
        base = name.split(":")[0]
        why = provider_why(base, m.group("val"))
        if why:
            fail(n, why)
        if recipe and "${" in base:
            fail(n, f"sets {base}, a variable name built from ${{...}} that may name a source variable of {recipe}")
            continue
        target = recipe or touched_recipe(name)
        if recipe == GLOBAL:
            # pn-<recipe> and PREFERRED_VERSION_<recipe> name one recipe.
            if touched_recipe(name):
                target = touched_recipe(name)
            elif re.search(r"(?:^|[:_])pn-", name) or base.startswith("PREFERRED_VERSION"):
                target = None
        if not target:
            continue
        why = override_kind(name, flag, op, m.group("val"))
        if target != GLOBAL:
            rep.line("INFO", "layer-overrides", f"{rel}:{n} ({target}): {shown}")
        if why:
            fail(n, f"{why} for {target}")


def check_layer(root, rep):
    layer = os.path.join(root, LAYER)
    if not os.path.isdir(layer):
        raise ParseError(f"no {LAYER}/ under {root}")
    before = rep.failed
    rep.failed = False
    seen = set()
    for dirpath, dirnames, filenames in os.walk(layer):
        dirnames.sort()
        for f in sorted(filenames):
            path = os.path.join(dirpath, f)
            if f.endswith(".bbappend"):
                for fam in append_targets(f, FAMILY):
                    scan_file(root, path, fam, rep, seen)
            elif f.endswith(".bb") and family_of(f[: -len(".bb")].split("_")[0]):
                rep.line("FAIL", "layer-overrides", f"{os.path.relpath(path, root)} is a recipe named {f.split('_')[0].removesuffix('.bb')}; it may replace meta-imx's")
    for dirpath, dirnames, filenames in os.walk(layer):
        dirnames.sort()
        for f in sorted(filenames):
            path = os.path.join(dirpath, f)
            if any(p == path for p, _ in seen):
                continue
            if is_global(f):
                scan_file(root, path, GLOBAL, rep, seen)
            elif re.search(r"\.(bb|bbappend|inc)$", f):
                scan_file(root, path, None, rep, seen)
    if not rep.failed:
        rep.line("PASS", "layer-overrides", f"no file under {LAYER}/ overrides the source or version of " + ", ".join(sorted(FAMILY)))
    rep.failed = rep.failed or before


# ----------------------------------------------------------- recipe checks


def locate(top, path):
    """A lock comment's recipe path in DIR: as given, or, for a path that
    starts at recipes-*, inside exactly one top-level layer directory."""
    direct = os.path.join(top, path)
    if os.path.isfile(direct):
        return direct
    if path.split("/")[0].startswith("recipes-"):
        hits = [os.path.join(top, d, path) for d in sorted(os.listdir(top)) if os.path.isfile(os.path.join(top, d, path))]
        if len(hits) > 1:
            raise ParseError(f"{path} is in {len(hits)} layers of the meta-imx tree; the lock comment is ambiguous")
        if hits:
            return hits[0]
    return None


def check_recipes(top, rep, bsp, inputs, comments, commit):
    b = lambda k: one(bsp, BSP_LOCK, k)  # noqa: E731
    i = lambda k: one(inputs, INPUTS_LOCK, k)  # noqa: E731
    pinned = b("META_IMX_COMMIT")
    head = git_head(top)
    if commit is not None:
        if head and head != commit:
            rep.line("FAIL", "meta-imx-head", f"--meta-imx-commit {commit}, but the tree's HEAD is {head}")
        elif commit != pinned:
            rep.line("FAIL", "meta-imx-head", f"--meta-imx-commit {commit} is not META_IMX_COMMIT {pinned}")
        else:
            rep.line("PASS", "meta-imx-head", f"the tree is at META_IMX_COMMIT {pinned}" + ("" if head else " (as stated; not a git tree)"))
    elif head:
        state = "META_IMX_COMMIT" if head == pinned else f"not META_IMX_COMMIT {pinned}; give --meta-imx-commit to require it"
        rep.line("INFO", "meta-imx-head", f"the tree's HEAD is {head} ({state})")
    else:
        rep.line("INFO", "meta-imx-head", "not a git tree; its commit is taken as META_IMX_COMMIT unchecked")

    recipes = {}
    for comp, lock, pattern in COMPONENTS:
        paths = comment_paths(comments[lock], pattern)
        if len(paths) != 1:
            raise ParseError(f"{lock}'s comments name {len(paths)} {comp} recipe paths ({', '.join(paths) or 'none'}); want one")
        found = locate(top, paths[0])
        if found is None:
            rep.line("FAIL", "recipe-path", f"{comp}: {paths[0]}, named in {lock}'s comment, is not in the meta-imx tree; the lock comment names a moved or renamed file")
            continue
        rep.line("PASS", "recipe-path", f"{comp}: {os.path.relpath(found, top)}")
        recipes[comp] = found

    if "imx-atf" in recipes:
        r = Recipe(top, recipes["imx-atf"])
        val, where = r.resolve("SRCREV")
        rep.compare("tfa-srcrev", f"TFA_COMMIT ({BSP_LOCK}) vs imx-atf SRCREV ({where})", b("TFA_COMMIT"), val)
        val, where = r.resolve("SRCBRANCH")
        rep.line("INFO", "tfa-srcbranch", f"imx-atf SRCBRANCH is {val} ({where}); bsp.lock pins the commit, not the branch")
    if "optee-os" in recipes:
        r = Recipe(top, recipes["optee-os"])
        val, where = r.resolve("SRCREV")
        rep.compare("optee-srcrev", f"OPTEE_COMMIT ({BSP_LOCK}) vs optee-os SRCREV ({where})", b("OPTEE_COMMIT"), val)
        val, where = r.resolve("SRCBRANCH")
        rep.line("INFO", "optee-srcbranch", f"optee-os SRCBRANCH is {val} ({where}); bsp.lock pins the commit, not the branch")
        rep.line("INFO", "optee-files", "read " + ", ".join(r.files))
    if "u-boot-imx" in recipes:
        r = Recipe(top, recipes["u-boot-imx"])
        val, where = r.resolve("SRCREV")
        rep.compare("uboot-srcrev", f"uboot_commit ({INPUTS_LOCK}) vs SRCREV ({where})", i("uboot_commit"), val)
        val, where = r.resolve("SRCBRANCH")
        rep.compare("uboot-srcbranch", f"uboot_branch ({INPUTS_LOCK}) vs SRCBRANCH ({where})", i("uboot_branch"), val)
    if "firmware-ele-imx" in recipes:
        path = recipes["firmware-ele-imx"]
        m = re.fullmatch(r"(.+?)_(.+)\.bb", os.path.basename(path))
        pn, file_pv = m.group(1), m.group(2)
        r = Recipe(top, path)
        pv, where = r.resolve("PV")
        if pv is None:
            pv, where = file_pv, f"{os.path.relpath(path, top)} file name"
        rep.compare("ele-version", f"ele_version ({INPUTS_LOCK}) vs PV ({where})", i("ele_version"), pv)
        abbrev, awhere = r.resolve("IMX_SRCREV_ABBREV")
        name = i("ele_installer_url").rsplit("/", 1)[-1]
        if abbrev is None:
            rep.line("FAIL", "ele-installer", f"the recipe sets no IMX_SRCREV_ABBREV; cannot match {name}")
        else:
            rep.compare("ele-installer", f"ele_installer_url file name ({INPUTS_LOCK}) vs ${{PN}}-${{PV}}-${{IMX_SRCREV_ABBREV}}.bin ({awhere})", name, f"{pn}-{pv}-{abbrev}.bin")
        sha, swhere = r.resolve("SRC_URI[sha256sum]")
        if sha is None:
            rep.line("FAIL", "ele-sha256", f"the recipe sets no SRC_URI[sha256sum]: the fetched installer is not held to ele_installer_sha256 ({INPUTS_LOCK})")
        else:
            rep.compare("ele-sha256", f"ele_installer_sha256 ({INPUTS_LOCK}) vs SRC_URI[sha256sum] ({swhere})", i("ele_installer_sha256"), sha)


def main(argv):
    ap = argparse.ArgumentParser(
        prog="bsp-recipe-pins-check.py",
        description="Check that secure-world/bsp.lock and boot-container/inputs.lock name the TF-A, OP-TEE, "
        "U-Boot and ELE firmware the platform image's meta-imx recipes build, and that platform-image/ "
        "overrides none of them (offline). Exit 0 pass, 1 FAIL, 2 usage or unparseable input.",
    )
    ap.add_argument("--meta-imx", metavar="DIR", help="a meta-imx checkout or export at the pinned commit")
    ap.add_argument("--root", metavar="DIR", default=DEFAULT_ROOT, help="the repository (default: this script's)")
    ap.add_argument("--meta-imx-commit", metavar="SHA", help="the commit DIR is at; must equal DIR's .git/HEAD when DIR is a git tree, and META_IMX_COMMIT")
    ap.add_argument("--tree-only", action="store_true", help="run only the in-tree checks (no meta-imx tree)")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 0 if e.code == 0 else 2
    if args.tree_only == bool(args.meta_imx):
        print("bsp-recipe-pins-check: give exactly one of --meta-imx DIR and --tree-only", file=sys.stderr)
        return 2
    if args.meta_imx_commit is not None and not args.meta_imx:
        print("bsp-recipe-pins-check: --meta-imx-commit needs --meta-imx", file=sys.stderr)
        return 2
    if args.meta_imx_commit is not None and not SHA1.match(args.meta_imx_commit):
        print("bsp-recipe-pins-check: --meta-imx-commit takes a 40-hex commit", file=sys.stderr)
        return 2
    if args.meta_imx and not os.path.isdir(args.meta_imx):
        print(f"bsp-recipe-pins-check: --meta-imx {args.meta_imx} is not a directory", file=sys.stderr)
        return 2
    if not os.path.isdir(args.root):
        print(f"bsp-recipe-pins-check: --root {args.root} is not a directory", file=sys.stderr)
        return 2
    rep = Report()
    try:
        bsp, bsp_comments = read_lock(args.root, BSP_LOCK)
        inputs, inputs_comments = read_lock(args.root, INPUTS_LOCK)
        manifest, _ = read_lock(args.root, MANIFEST_LOCK)
        check_tree(args.root, rep, bsp, inputs, manifest)
        if args.meta_imx:
            check_recipes(args.meta_imx, rep, bsp, inputs, {BSP_LOCK: bsp_comments, INPUTS_LOCK: inputs_comments}, args.meta_imx_commit)
    except ParseError as e:
        sys.stdout.flush()
        print(f"ERROR bsp-recipe-pins: {e}", file=sys.stderr)
        return 2
    except (OSError, UnicodeDecodeError) as e:
        sys.stdout.flush()
        print(f"ERROR bsp-recipe-pins: {e}", file=sys.stderr)
        return 2
    print("SUMMARY bsp-recipe-pins: " + ("FAIL" if rep.failed else "PASS"))
    return 1 if rep.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
