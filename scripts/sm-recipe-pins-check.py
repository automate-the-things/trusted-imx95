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
                          [--strict-delta]
  sm-recipe-pins-check.py --tree-only [--root DIR] [--strict-delta]

Output: lines "PASS|FAIL|INFO <check>: <detail>", then
"SUMMARY sm-recipe-pins: PASS|FAIL". Exit 0 on pass, 1 on any FAIL, 2 on a
usage error or input the script cannot parse (named file:line).
"""

import argparse
import fnmatch
import glob
import hashlib
import os
import re
import sys

PN = "imx-system-manager"
# Paths at meta-imx rel_imx_6.18.37_2.1.0 (2eb758f), as sm-build-survey.md
# section 5 names them (docs/system-manager-config/recipe-pins.md cites lines).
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
VARREF = re.compile(r"\$\{([^${}@]+)\}")
SHA1 = re.compile(r"^[0-9a-f]{40}$")


class InputError(Exception):
    """Input the script cannot parse or resolve: exit 2."""


class Report:
    def __init__(self):
        self.failed = False
        self.seen = set()

    def add(self, status, check, detail):
        line = "%s %s: %s" % (status, check, detail)
        if line in self.seen:
            return
        self.seen.add(line)
        print(line)
        if status == "FAIL":
            self.failed = True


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


def unquote(val):
    val = val.strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in "\"'":
        return val[1:-1], True
    return val, False


class Store:
    """A BitBake datastore subset: plain assignments in parse order, override
    and :append forms kept only to refuse them when a needed variable has one."""

    def __init__(self, const=None):
        self.const = dict(const or {})
        self.ops = {}
        self.weak = {}
        self.qualified = {}

    def copy(self):
        s = Store(self.const)
        s.ops = {k: list(v) for k, v in self.ops.items()}
        s.weak = dict(self.weak)
        s.qualified = {k: list(v) for k, v in self.qualified.items()}
        return s

    def assign(self, name, op, val, where):
        base, _, suffix = name.partition(":")
        if suffix:
            self.qualified.setdefault(base, []).append((suffix, where))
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
    """Parses files into a Store, following require/include inside the
    given trees and recording the ones outside them."""

    def __init__(self, trees, report):
        self.trees = trees
        self.report = report
        self.roots = trees.layer_roots()

    def resolve(self, target, here):
        if os.path.isabs(target):
            cands = [target]
        else:
            cands = [os.path.join(os.path.dirname(here), target)]
            cands += [os.path.join(r, target) for r in self.roots]
        for c in cands:
            if os.path.isfile(c) and self.trees.inside(c):
                return c
        return None

    def parse(self, path, store, layerdir=None, depth=0):
        if depth > 20:
            raise InputError("%s: include depth over 20" % self.trees.show(path))
        for kind, n, text in logical_lines(path):
            where = "%s:%d" % (self.trees.show(path), n)
            if kind == "func":
                continue
            m = INCLUDE.match(text)
            if m:
                try:
                    target = store.expand(m.group(2), where, ("include",))
                except InputError:
                    target = None
                found = self.resolve(target, path) if target else None
                if found:
                    self.parse(found, store, layerdir, depth + 1)
                else:
                    self.report.add("INFO", "parse", "%s (%s at %s) is not in the given "
                                    "trees; not read" % (m.group(2), m.group(1), where))
                continue
            m = re.match(r"^unset\s+(\S+)$", text)
            if m:
                store.ops.setdefault(m.group(1), []).append(("unset", "", where))
                continue
            m = ASSIGN.match(text)
            if not m or m.group("flag"):
                continue
            val, quoted = unquote(m.group("val"))
            if not quoted:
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


def check_layer_override(report, trees, root):
    """FAIL on any line of platform-image/ that pins the System Manager
    differently; INFO every line that touches the recipe."""
    bad = 0
    bbappends = []
    for path in layer_files(root):
        shown = trees.show(path)
        recipe = is_sm_recipe_file(path) or os.path.basename(os.path.dirname(path)) == PN
        if recipe and path.endswith(".bbappend"):
            bbappends.append(path)
        for kind, n, text in logical_lines(path):
            where = "%s:%d" % (shown, n)
            m = ASSIGN.match(text) if kind == "stmt" else None
            if not m:
                if recipe or PN in text:
                    report.add("INFO", "layer-override", "%s touches %s: %s" % (where, PN, text))
                continue
            name, op = m.group("name"), m.group("op")
            base, _, suffix = name.partition(":")
            quals = suffix.split(":") if suffix else []
            pn_scoped = "pn-" + PN in quals
            if base in GLOBAL_SM_VARS:
                report.add("FAIL", "layer-override", "%s sets %s for %s (%s); the layer never "
                           "sets it" % (where, base, PN, text))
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
                    if not additive or (ops and ops not in (["append"], ["prepend"])):
                        verdict = "sets SRC_URI as a replacement"
                    elif any(not i.startswith("file://") for i in items):
                        verdict = "adds a SRC_URI item that is not file://"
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
                   "SYSTEM_MANAGER_MONITOR_MODE for %s" % (LAYER_DIR, PN, PN))
    return bbappends


def bbappend_patches(trees, path):
    """[(file:line, patch path)] for every file:// patch a bbappend adds."""
    here = os.path.dirname(path)
    dirs = []
    adds = []
    for kind, n, text in logical_lines(path):
        m = ASSIGN.match(text) if kind == "stmt" else None
        if not m:
            continue
        base = m.group("name").partition(":")[0]
        val, _ = unquote(m.group("val"))
        where = "%s:%d" % (trees.show(path), n)
        if base == "FILESEXTRAPATHS":
            for d in val.split(":"):
                d = d.replace("${THISDIR}", here)
                if d and "${" not in d:
                    dirs.append(d)
        elif base == "SRC_URI":
            for item in val.split():
                if not item.startswith("file://"):
                    continue
                name, _, params = item[len("file://"):].partition(";")
                if "apply=no" in params.split(";"):
                    continue
                if name.endswith((".patch", ".diff")) or "apply=yes" in params.split(";"):
                    adds.append((where, name))
    dirs += [os.path.join(here, "files"), os.path.join(here, PN)]
    out = []
    for where, name in adds:
        found = next((os.path.join(d, name) for d in dirs
                      if os.path.isfile(os.path.join(d, name))), None)
        if not found:
            raise InputError("%s: file://%s is not beside the bbappend (%s)"
                             % (where, name, ", ".join(trees.show(d) for d in dirs)))
        out.append((where, found))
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


def check_image_delta(report, trees, root, bbappends, strict, recipe, unresolved, gate):
    """Credit a system-manager patch only when a bbappend that BitBake reads
    (gate: BBFILES, BBFILES_DYNAMIC, BBMASK) and that applies to the
    recipe BitBake selects adds it. recipe is that recipe's path, or None
    when the selection is not known (unresolved says why); then only a
    bbappend whose version is % (any version) is credited."""
    version = recipe_version(recipe) if recipe else None
    carried = {}
    for bba in bbappends:
        want = bbappend_version(bba)
        excluded = gate.why_not(bba)
        if excluded is not None:
            why = "BitBake never reads %s: %s" % (trees.show(bba), excluded)
        elif want is None:
            why = ("its name is not %s_<version>.bbappend, so BitBake applies it to no %s_*.bb "
                   "recipe" % (PN, PN))
        elif version is not None:
            why = None if applies(bba, version) else (
                "it applies to version %s, not the selected recipe %s"
                % (want, trees.show(recipe)))
        else:
            why = None if want == "%" else (
                "it applies only to version %s, and the selected recipe is not known (%s)"
                % (want, unresolved))
        for where, p in bbappend_patches(trees, bba):
            if why is None:
                carried.setdefault(sha256(p), []).append((where, p))
            else:
                report.add("INFO", "image-delta", "%s (added at %s) is not credited: %s"
                           % (trees.show(p), where, why))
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
                       "%s is not carried by the image route: no patch a %s bbappend that "
                       "applies to the selected recipe adds has its SHA-256 %s; PROPOSED, "
                       "pending owner approval (#13)" % (name, PN, h[:16]))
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


class AppendGate:
    """Which bbappends BitBake reads: a bbappend counts only when its own
    layer.conf's BBFILES (or a BBFILES_DYNAMIC entry whose collection a read
    layer.conf declares) matches it and no BBMASK entry of the confs read
    (conf, then every layer.conf) masks it."""

    def __init__(self, trees, parser, conf):
        self.trees, self.parser, self.cache = trees, parser, {}
        self.collections = set()
        stores = [conf] if conf is not None else []
        for lr in parser.roots:
            try:
                _, st = layer_info(trees, parser, self.cache, os.path.join(lr, "conf", "x"))
                cols, _ = st.get("BBFILE_COLLECTIONS")
            except InputError:
                continue
            self.collections.update((cols or "").split())
            stores.append(st)
        self.masks = []
        for st in stores:
            val, where = st.get("BBMASK")
            for m in (val or "").split():
                try:
                    self.masks.append((re.compile(m), m, where))
                except re.error as e:
                    raise InputError("%s: BBMASK entry %s is not a regular expression (%s)"
                                     % (where, m, e))

    def why_not(self, path):
        """None when BitBake reads the bbappend, else why it does not."""
        real = os.path.realpath(path)
        for rx, m, where in self.masks:
            if rx.search(real):
                return "BBMASK entry %s (%s) masks it" % (m, where)
        lr, st = layer_info(self.trees, self.parser, self.cache, path)
        if lr is None:
            return "no conf/layer.conf above it"
        conf = self.trees.show(os.path.join(lr, "conf", "layer.conf"))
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
            return "its BBFILES_DYNAMIC entry (%s) needs collection %s %s BBLAYERS, and the " \
                "layer.conf files read say otherwise" % (dyn_where, col,
                                                        "out of" if neg else "in")
        return "no BBFILES entry of %s matches it" % conf


def check_selection(report, trees, parser, conf_store, root, srcrev_recipe, have_fsl):
    """Returns (the recipe BitBake selects, None), or (None, why it is not known)."""
    if not have_fsl:
        report.add("INFO", "recipe-selection", "not run: needs --meta-freescale too")
        return None, "recipe-selection needs --meta-freescale"
    cache = {}
    collections = set()
    for lr in parser.roots:
        try:
            _, st = layer_info(trees, parser, cache, os.path.join(lr, "conf", "x"))
            cols, _ = st.get("BBFILE_COLLECTIONS")
            collections.update((cols or "").split())
        except InputError:
            continue
    cands = []
    missing = []
    for label, troot in trees.trees:
        top = os.path.join(troot, LAYER_DIR) if label == "repo" else troot
        for dirpath, dirnames, filenames in os.walk(top):
            dirnames[:] = sorted(d for d in dirnames if d != ".git")
            for f in sorted(filenames):
                if re.match(r"^%s_[^/]+\.bb$" % re.escape(PN), f):
                    cands.append(os.path.join(dirpath, f))
    entries = []  # (path, pv, priority, condition)
    for c in cands:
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
            report.add("INFO", "recipe-selection", "%s is not parsed (its dynamic layer's "
                       "collection is absent)" % trees.show(c))
            continue
        if cond is None:
            report.add("INFO", "recipe-selection", "%s matches no BBFILES entry of %s; "
                       "not parsed" % (trees.show(c), conf))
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
        report.add("INFO", "recipe-selection", "selection not settled: %s" % "; ".join(missing))
        return None, "recipe selection not settled"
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
        report.add("INFO", "recipe-selection", "selection not settled: it depends on %s"
                   % (", ".join("collection " + u.lstrip("!") for u in unknown)
                      or "recipes of equal priority and version"))
        return None, "recipe selection not settled"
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
    return chosen, None


def bbappend_version(path):
    """The version part of imx-system-manager_<version>.bbappend, else None."""
    m = re.match(r"^%s_(.+)\.bbappend$" % re.escape(PN), os.path.basename(path))
    return m.group(1) if m else None


def recipe_version(path):
    """The version part of imx-system-manager_<version>.bb: BitBake matches a
    bbappend against the recipe's file name, not its PV variable."""
    return os.path.basename(path)[len(PN) + 1:-len(".bb")]


def applies(bbappend, pv):
    want = bbappend_version(bbappend)
    if want is None:
        return False
    return fnmatch.fnmatchcase(pv, want.replace("%", "*"))


def recipe_checks(report, trees, args, sm, manifest, root):
    meta_imx = os.path.realpath(args.meta_imx)
    parser = Parser(trees, report)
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
    note = ("; sm.lock's comment and docs/system-manager-config/sm-build-survey.md name a file "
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
    conf = Store({"MACHINE": manifest["machine"]})
    if os.path.isfile(machine_conf):
        parser.parse(machine_conf, conf)
    distro = os.path.join(root, DISTRO_CONF)
    if os.path.isfile(distro):
        parser.parse(distro, conf)
    else:
        report.add("INFO", "parse", "no distro conf %s; not read" % DISTRO_CONF)
    gate = AppendGate(trees, parser, conf)
    recipe = recipes[0] if len(recipes) == 1 else None
    if recipe:
        store = conf.copy()
        parser.parse(recipe, store)
        pv = os.path.basename(recipe)[len(PN) + 1:-3]
        for label, troot in trees.trees:
            top = os.path.join(troot, LAYER_DIR) if label == "repo" else troot
            for dirpath, dirnames, filenames in os.walk(top):
                dirnames[:] = sorted(d for d in dirnames if d != ".git")
                for f in sorted(filenames):
                    p = os.path.join(dirpath, f)
                    if not (f.endswith(".bbappend") and is_sm_recipe_file(p)
                            and applies(p, pv)):
                        continue
                    excluded = gate.why_not(p)
                    if excluded is not None:
                        report.add("INFO", "parse", "bbappend %s not applied: %s"
                                   % (trees.show(p), excluded))
                    else:
                        report.add("INFO", "parse", "bbappend %s applied after %s"
                                   % (trees.show(p), trees.show(recipe)))
                        parser.parse(p, store)
        srcrev, where = store.get("SRCREV")
        if srcrev == sm["sm_commit"]:
            report.add("PASS", "srcrev", "SRCREV %s (%s) equals sm_commit" % (srcrev, where))
        else:
            report.add("FAIL", "srcrev", "SRCREV %s (%s) is not sm_commit %s"
                       % (srcrev, where, sm["sm_commit"]))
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
        cfg_store = store
    else:
        report.add("INFO", "srcrev", "not run: no single meta-imx recipe")
        cfg_store = conf
    if os.path.isfile(machine_conf):
        cfg, cwhere = cfg_store.get("SYSTEM_MANAGER_CONFIG")
        if cfg == sm["sm_config"]:
            report.add("PASS", "config", "SYSTEM_MANAGER_CONFIG %s (%s) equals sm_config"
                       % (cfg, cwhere))
        else:
            report.add("FAIL", "config", "SYSTEM_MANAGER_CONFIG %s (%s) is not sm_config %s"
                       % (cfg, cwhere, sm["sm_config"]))
    selected, unresolved = check_selection(report, trees, parser, conf, root, recipe,
                                           bool(args.meta_freescale))
    return selected, unresolved, gate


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
        bbappends = check_layer_override(report, trees, root)
        if args.meta_imx:
            selected, unresolved, gate = recipe_checks(report, trees, args, sm, manifest, root)
        else:
            report.add("INFO", "recipe", "srcrev, branch, config, monitor-mode, recipe-path and "
                       "recipe-selection not run (--tree-only)")
            selected, unresolved = None, "--tree-only"
            parser = Parser(trees, report)
            conf = Store()
            distro = os.path.join(root, DISTRO_CONF)
            if os.path.isfile(distro):
                parser.parse(distro, conf)
            gate = AppendGate(trees, parser, conf)
        check_image_delta(report, trees, root, bbappends, args.strict_delta, selected,
                          unresolved, gate)
    except (InputError, OSError) as e:
        print("sm-recipe-pins: %s" % e, file=sys.stderr)
        return 2
    print("SUMMARY sm-recipe-pins: %s" % ("FAIL" if report.failed else "PASS"))
    return 1 if report.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
