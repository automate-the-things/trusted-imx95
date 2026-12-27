#!/usr/bin/env python3
"""Report the posture of a TF-A BL31 build from its resolved make variables.

Reads an imx-atf (TF-A) source tree's makefiles, offline, and resolves the
variables that decide the BL31 build's debug, logging, assertion, crash
reporting, SDEI, instrumentation and hardening posture for the command line
scripts/secure-world-build.sh passes. It writes nothing, runs no make and
fetches nothing. Documented in docs/secure-world/tfa-posture.md (#352).

Output: one line per item,
  CLOSED|OPEN|UNKNOWN|INFO <item> got=<value> want=<value> (<file>:<line>[; <doc> <section>])
then
  SUMMARY tfa-posture: <c> closed, <o> open, <u> unknown, <i> info

Exit 0 in report mode; with --strict, 1 when any item is OPEN or UNKNOWN.
Exit 2 on usage errors, a missing tree or included makefile, or an
unreadable file.
"""

import argparse
import os
import re
import sys

# The items. Each row: (item, closing value or None for INFO, reason, source).
# A closing value is a literal the resolved value must equal, or "<=N": the
# value must be one decimal number no greater than N. The closing values come
# from the documents that give one: build.md's bl31.bin row (a release build),
# architecture.md's TF-A release settings (DEBUG=0, LOG_LEVEL 20 or lower,
# ENABLE_ASSERTIONS=1, HARDEN_SLS=1, SEPARATE_CODE_AND_RODATA=1, SDEI off, and
# ENABLE_STACK_PROTECTOR=strong, an open finding until the port supplies a
# canary source) and tfa-posture.md §4 (SDEI). No document gives one for the
# other rows, so they are INFO (value reported, no verdict).
# Where the pinned tree sets each (imx-atf af9eb2c1748ee3abc0ead7dc76e462f50c573036,
# read for #352; release build, the command line below):
#   DEBUG                          make_helpers/defaults.mk:73 (:= 0)
#   LOG_LEVEL                      Makefile:136-144 (40 when DEBUG is not 0, else 20)
#   ENABLE_ASSERTIONS              Makefile:54 (:= ${DEBUG})
#   HARDEN_SLS                     make_helpers/defaults.mk:177 (:= 0)
#   SEPARATE_CODE_AND_RODATA       make_helpers/defaults.mk:255 (:= 0)
#   CRASH_REPORTING                bl31/bl31.mk:218-220 (ifndef, := $(DEBUG))
#   SDEI_SUPPORT                   make_helpers/defaults.mk:236 (:= 0)
#   ENABLE_RUNTIME_INSTRUMENTATION make_helpers/defaults.mk:101 (:= 0)
#   ENABLE_PMF                     defaults.mk:95, then Makefile:55 (:= ${ENABLE_RUNTIME_INSTRUMENTATION})
#   ENABLE_STACK_PROTECTOR         defaults.mk:104 (:= 0), lib/stack_protector/stack_protector.mk:10-12 (0 -> none)
#   BRANCH_PROTECTION              make_helpers/defaults.mk:49 (:= 0)
#   SPD                            command line (opteed); services/spd/opteed/opteed.mk is included
# No NXP i.MX 95 platform switch is added: plat/imx/imx9/imx95/platform.mk has
# none tied to a
# debug console, a SiP call or a test path (the M7, LMM and SiP sources are
# listed unconditionally, platform.mk:19-47).
RELEASE = "architecture.md TF-A release settings"
ITEMS = [
    ("DEBUG", "0",
     "build.md and secure-world-build.sh call BL31 a release build",
     "build.md bl31.bin row"),
    ("LOG_LEVEL", "<=20", "console log level", RELEASE),
    ("ENABLE_ASSERTIONS", "1", "runtime assertions in the release build", RELEASE),
    ("HARDEN_SLS", "1", "straight-line speculation hardening", RELEASE),
    ("SEPARATE_CODE_AND_RODATA", "1", "code and read-only data in separate pages",
     RELEASE),
    ("CRASH_REPORTING", None,
     "register dump on the console; no document gives a value", ""),
    ("SDEI_SUPPORT", "0",
     "SDEI not known to be needed; leaving it out removes the TFV-11 class",
     "tfa-posture.md §4"),
    ("ENABLE_RUNTIME_INSTRUMENTATION", None, "no document gives a value", ""),
    ("ENABLE_PMF", None, "no document gives a value", ""),
    ("ENABLE_STACK_PROTECTOR", "strong",
     "open until the i.MX 95 port supplies a canary source", RELEASE),
    ("BRANCH_PROTECTION", None, "no document gives a value", ""),
    ("SPD", None, "the secure payload dispatcher", ""),
]


def meets(got, want):
    """Whether a resolved value meets its closing value. "<=N" wants one
    decimal number no greater than N; anything else (an empty, a list, a
    non-number) does not meet it."""
    if want.startswith("<="):
        return re.fullmatch(r"[0-9]+", got) is not None and int(got) <= int(want[2:])
    return got == want


# The files read, in the include order make follows from the top-level
# Makefile (af9eb2c Makefile:25-27, 33, 40, 44, 255, 272, then the later
# includes; make's MAKEFILE_LIST in docs/secure-world/tfa-posture.md). Every
# other include is skipped and listed by --list-files.
READ_FIXED = {
    "Makefile",
    "make_helpers/build_macros.mk",  # define bodies (add_define, assert_*)
    "make_helpers/defaults.mk",
    "lib/stack_protector/stack_protector.mk",
    "bl31/bl31.mk",
}
PLAT_HELPERS = "make_helpers/plat_helpers.mk"

# Group 1: the modifiers make reads before an assignment, in any order
# (override, export, private); group 2 is kept empty so the groups below
# keep their numbers.
MODS = r"((?:(?:override|export|private)\s+)*)"
ASSIGN = re.compile(
    "^" + MODS + r"()([^\s:#=+?!]+|\S*\$[({]\S*?)\s*"
    r"(:::=|::=|:=|\?=|\+=|!=|=)\s?(.*)$")
# define NAME [op] / undefine NAME, with the same modifiers. A define with
# no operator is a recursive (=) assignment of its body.
DEFINE = re.compile(
    "^" + MODS + r"(define|undefine)\s+(.*?)\s*(:::=|::=|:=|\?=|\+=|!=|=)?$")


# The origin of a variable a line not knowable may have set with override:
# a later plain assignment may or may not take effect, so it reads UNKNOWN.
MAYBE_OVERRIDE = "maybe override"


def overrides(mods):
    """True when the modifiers (group 1 of ASSIGN/DEFINE) carry override."""
    return "override" in (mods or "").split()
COND = re.compile(r"^(ifeq|ifneq|ifdef|ifndef)\b\s*(.*)$")
INCLUDE = re.compile(r"^(-?include|sinclude)\s+(.+)$")


class Unknown(Exception):
    """A value the resolver cannot know; carries the reason."""


class Fatal(Exception):
    """Exit 2."""


class Var:
    """A variable. For an UNKNOWN one, body is the text a reference to it may
    expand if it is recursive ("" when it is surely simple, None when that
    text is not knowable): an $(eval ...) in it runs when it is expanded."""

    def __init__(self, value, flavor, origin, where, unknown=None, body=""):
        self.value, self.flavor, self.origin = value, flavor, origin
        self.where, self.unknown, self.body = where, unknown, body


# Assignment operators whose value make expands as it reads the line.
IMMEDIATE = (":=", "::=", ":::=", "!=")


def combine(a, b):
    """Two Var bodies joined; None (not knowable) wins."""
    if a is None or b is None:
        return None
    return "\n".join(t for t in (a, b) if t)


class Resolver:
    def __init__(self, tree, cmdline):
        self.tree = tree
        self.vars = {}
        self.files = []
        for name, value in cmdline:
            self.vars[name] = Var(value, "simple", "command line", "command line")
        self.read = set(READ_FIXED)
        # Set when a $(eval/call ...) may have set a name not knowable: an
        # unset variable then reads as UNKNOWN, not as empty.
        self.wild = None
        self.call_override, self.call_bodies = set(), {}
        self.reading = 0

    # --- expansion ---------------------------------------------------------
    def expand(self, text, depth=0):
        if depth > 30:
            raise Unknown("recursive expansion too deep")
        out, i = [], 0
        while i < len(text):
            c = text[i]
            if c != "$":
                out.append(c)
                i += 1
                continue
            if i + 1 >= len(text):
                i += 1
                continue
            n = text[i + 1]
            if n == "$":
                out.append("$")
                i += 2
                continue
            if n not in "({":
                raise Unknown("automatic or one-letter variable $" + n)
            close = ")" if n == "(" else "}"
            j, level = i + 2, 1
            while j < len(text) and level:
                if text[j] == n:
                    level += 1
                elif text[j] == close:
                    level -= 1
                j += 1
            if level:
                raise Unknown("unbalanced reference")
            inner = text[i + 2:j - 1]
            if re.search(r"[\s,]", inner) and not re.fullmatch(r"[^\s,$]+", inner):
                fn = inner.split(None, 1)[0].split(",", 1)[0]
                if fn == "wildcard":
                    out.append(self.wildcard(inner.split(None, 1)[1], depth))
                    i = j
                    continue
                raise Unknown("$(%s ...)" % fn)
            name = self.expand(inner, depth + 1) if "$" in inner else inner
            out.append(self.reference(name, depth + 1))
            i = j
        return "".join(out)

    @staticmethod
    def subst_ref(name):
        """(variable, pattern, replacement) when name, already expanded, is
        a substitution reference VAR:A=B, as make reads it (src/expand.c
        variable_expand_string): the variable is the text before the first
        colon, A runs to the first = after it, B is the rest. A colon with
        no = after it is part of a plain variable name: None."""
        colon = name.find(":")
        if colon < 0:
            return None
        eq = name.find("=", colon + 1)
        if eq < 0:
            return None
        return name[:colon], name[colon + 1:eq], name[eq + 1:]

    def reference(self, name, depth=0):
        """The expansion of $(name): a variable, or a substitution reference
        $(VAR:A=B) / $(VAR:%A=%B), which make expands as
        $(patsubst %A,%B,$(VAR)) (A without a % matches a word's suffix)."""
        sub = self.subst_ref(name)
        if sub is None:
            return self.value(name, depth)
        var, pat, rep = sub
        if "\\" in pat or "\\" in rep:
            # make reads \% as a literal %: not modelled here.
            raise Unknown("substitution reference with a backslash $(%s)" % name)
        return self.patsubst(self.value(var, depth), pat, rep)

    @staticmethod
    def patsubst(value, pat, rep):
        """make's patsubst_expand_pat (src/function.c) on the words of
        value. Only the first % of the pattern and of the replacement is a
        wildcard; a pattern without one gets a leading % on both, so it
        matches a suffix. A word that does not match is kept. Each word is
        followed by one space, except a matched word whose replacement has
        no % and is empty, which leaves nothing; the last space is cut."""
        if "%" not in pat:
            pat, rep = "%" + pat, "%" + rep
        pre, _, post = pat.partition("%")
        has_pct = "%" in rep
        rpre, _, rpost = rep.partition("%")
        out, spaced = "", False
        for word in value.split():
            if len(word) >= len(pre) + len(post) and word.startswith(pre) and word.endswith(post):
                stem = word[len(pre):len(word) - len(post)]
                out += rpre + stem + rpost if has_pct else rep
                if not has_pct and not rep:
                    continue
            else:
                out += word
            out += " "
            spaced = True
        return out[:-1] if spaced else out

    def wildcard(self, arg, depth):
        """$(wildcard ...) of plain paths only: the ones that exist."""
        words = self.expand(arg, depth + 1).split()
        if any(c in w for w in words for c in "*?["):
            raise Unknown("$(wildcard ...) with a pattern")
        return " ".join(w for w in words if os.path.exists(os.path.join(self.tree, w)))

    def value(self, name, depth=0):
        v = self.vars.get(name)
        if v is None:
            if self.wild:
                raise Unknown(self.wild)
            return ""
        if v.unknown:
            raise Unknown(v.unknown)
        if v.flavor == "recursive":
            return self.expand(v.value, depth + 1)
        return v.value

    # --- assignments -------------------------------------------------------
    def assign(self, name, op, text, override, where, uncertain):
        """Apply one assignment. make expands an immediate value (:=, ::=,
        :::=, the command of !=, and += onto a simple variable) as it reads
        the line, before it weighs the variable's origin, so every
        $(eval ...) and $(call ...) the value reaches runs even when the
        assignment itself is ignored: self.immediate reads them. Where it is
        not certain the value is expanded, what they set is UNKNOWN."""
        cur = self.vars.get(name)
        expands = op in IMMEDIATE or (op == "+=" and cur is not None
                                      and (cur.unknown or cur.flavor == "simple"))
        if cur is not None and cur.origin in ("command line", "override") and not override:
            if expands:
                self.immediate(text, where, True)
            return
        origin = "override" if override else "file"
        if cur is not None and cur.origin == MAYBE_OVERRIDE and not override:
            origin = MAYBE_OVERRIDE
            if not uncertain:
                if expands:
                    self.immediate(text, where, True)
                self.vars[name] = Var(None, "simple", origin, where, self.after_override(where, cur, name),
                                      self.body_after(cur, op, text))
                return
        if cur is None and self.wild and op in ("?=", "+="):
            if op == "+=":
                self.immediate(text, where, True)
            self.vars[name] = Var(None, "simple", origin, where, "%s: %s" % (where, self.wild), None)
            return
        if uncertain:
            if op == "?=" and cur is not None and not cur.unknown:
                return
            if expands:
                self.immediate(text, where, True)
            self.vars[name] = Var(None, "simple", origin, where,
                                  where + ": assigned under a condition not evaluated",
                                  self.body_after(cur, op, text))
            return
        if op == "?=":
            if cur is not None:
                return
            op = "="
        if op == "+=":
            if cur is None:
                op = "="
            elif cur.unknown:
                # Its flavor is not known: if simple, text is expanded now.
                self.immediate(text, where, True)
                cur.body = combine(cur.body, text)
                return
            elif cur.flavor == "simple":
                try:
                    add = self.expand(text)
                except Unknown as e:
                    self.immediate(text, where, False)
                    self.vars[name] = Var(None, "simple", origin, where, "%s: %s" % (where, e))
                    return
                cur.value = (cur.value + " " + add) if cur.value else add
                cur.where, cur.origin = where, origin
                return
            else:
                cur.value = (cur.value + " " + text) if cur.value else text
                cur.where, cur.origin = where, origin
                return
        if op == "!=":
            self.immediate(text, where, False)
            self.vars[name] = Var(None, "simple", origin, where, where + ": shell assignment")
            return
        if op in (":=", "::=", ":::="):
            try:
                self.vars[name] = Var(self.expand(text), "simple", origin, where)
            except Unknown as e:
                self.immediate(text, where, False)
                self.vars[name] = Var(None, "simple", origin, where, "%s: %s" % (where, e))
            return
        self.vars[name] = Var(text, "recursive", origin, where)

    @staticmethod
    def held(cur):
        """The text a reference to cur may expand: its value when it is
        recursive, its body when UNKNOWN, "" when simple or unset."""
        if cur is None:
            return ""
        if cur.unknown:
            return cur.body
        return cur.value if cur.flavor == "recursive" else ""

    def body_after(self, cur, op, text):
        """The body of a variable an assignment may or may not have set."""
        return combine(self.held(cur), "" if op in IMMEDIATE else text)

    def poison(self, names, where, why, force=(), bodies=None):
        """Make names UNKNOWN. A command-line variable is kept unless the
        line may set it with override: force is the set of names the line
        sets with override, or True when what it sets cannot be known (any
        name, with or without override). A name in the set takes the
        override origin, as make gives it; with True, a command-line or
        override variable takes the override origin and any other
        MAYBE_OVERRIDE, so a later plain assignment or undefine leaves it
        UNKNOWN instead of known again. bodies maps a name to the text it
        may now hold as a recursive variable (Var.body); a name not in it
        may hold any text."""
        bodies = bodies or {}
        for name in names:
            body = bodies.get(name)
            cur = self.vars.get(name)
            keeps = cur is not None and cur.origin in ("command line", "override")
            if name in (force if force is not True else ()) or (force is True and keeps):
                origin = "override"
            elif force is True or (cur is not None and cur.origin == MAYBE_OVERRIDE):
                origin = MAYBE_OVERRIDE
            elif cur is not None and cur.origin == "command line":
                continue
            else:
                origin = cur.origin if keeps else "file"
            if cur is not None and cur.unknown:
                # Already UNKNOWN: keep the first cause, not a later line
                # that is unknowable only because of it.
                cur.origin = origin
                cur.body = combine(cur.body, body)
                continue
            self.vars[name] = Var(None, "simple", origin, where, "%s: %s" % (where, why),
                                  combine(self.held(cur), body))

    # --- $(eval ...) and $(call ...) ---------------------------------------
    def define(self, d):
        """Apply a define at its endef. define sets a variable like an
        assignment does, with the body as the value and the header's
        operator (none is =): define X ?= sets X only when unset, += appends,
        := and ::= expand the body now, != runs it in a shell (UNKNOWN), and
        a later define replaces an earlier assignment and the reverse. Under
        a condition not evaluated the variable is UNKNOWN; under a false one,
        or with a name not knowable, nothing is set."""
        if d["act"] is False or d["name"] is None:
            return
        self.assign(d["name"], d["op"], "\n".join(d["body"]), d["override"], d["where"], d["act"] is None)

    def undefine(self, name, override, where, uncertain):
        """undefine NAME: the variable is unset again, so ifdef is false and
        it reads empty. A command-line or override variable is kept unless
        the undefine carries override; under a condition not evaluated, or
        after a line that may have set it with override, the variable is
        UNKNOWN."""
        cur = self.vars.get(name)
        if cur is None:
            return
        if cur.origin in ("command line", "override") and not override:
            return
        if cur.origin == MAYBE_OVERRIDE and not override and not uncertain:
            self.vars[name] = Var(None, "simple", MAYBE_OVERRIDE, where, self.after_override(where, cur, name),
                                  self.held(cur))
            return
        if uncertain:
            origin = "override" if override else (MAYBE_OVERRIDE if cur.origin == MAYBE_OVERRIDE else "file")
            self.vars[name] = Var(None, "simple", origin, where,
                                  where + ": undefined under a condition not evaluated", self.held(cur))
            return
        del self.vars[name]

    @staticmethod
    def after_override(where, cur, name):
        return "%s: a plain assignment after %s, which may set %s with override" % (where, cur.where, name)

    def call_targets(self, fn, args, seen=frozenset()):
        """Names define fn's body assigns when called with args.

        args are the call's arguments, already expanded (None for one that
        cannot be expanded). A computed target such as $(1) := 1 is bound
        to its argument and expanded; so is the name of a define or
        undefine line. The body is fn's value as a variable: a define and
        a plain assignment set the same variable, the later one wins.
        Returns the set of names, "skipped" when fn is not set in a file
        read here, or None when a target cannot be known. A name assigned
        with override (written in the body or carried in by an argument) is
        added to self.call_override too: it replaces a command-line value."""
        if fn in seen:
            return set()
        var = self.vars.get(fn)
        if var is None:
            return "skipped"
        if var.unknown:
            self.unknowable = "%s: %s" % (fn, var.unknown)
            return None
        body = var.value.split("\n")
        seen = seen | {fn}
        targets = set()
        for line in body:
            md = DEFINE.match(line.strip())
            if md:
                name = self.bind(md.group(3), args)
                if name is None or not name.strip():
                    self.unknowable = "%s: %s %s" % (fn, md.group(2), md.group(3))
                    return None
                # A define body is not read here: what it holds is not known.
                targets.update(self.note(self.bound_targets(name, md.group(1)), "=", None))
                continue
            evals = [a.strip() for a in self.fn_args(line, "eval")]
            for a in evals:
                # An $(eval TEXT) in the body sets what TEXT expands to: only
                # an assignment or one $(call ...) is read here.
                if ASSIGN.match(a) or "$" not in a:
                    continue
                if self.whole_reference(a) and re.match(r"\$[({]call\s", a):
                    continue
                self.unknowable = "%s: $(eval %s)" % (fn, a)
                return None
            bare = line.strip()
            if re.fullmatch(r"\$[({][^\s,$(){}]+[)}]", bare):
                # A body line that is one variable reference: its value
                # becomes makefile text when the call is evaluated.
                expanded = self.bind(bare, args)
                if expanded is None:
                    self.unknowable = "%s: %s" % (fn, bare)
                    return None
                for text in expanded.split("\n"):
                    m = ASSIGN.match(text.strip())
                    if m:
                        if "$" in m.group(3):
                            self.unknowable = "%s: %s" % (fn, bare)
                            return None
                        targets.update(self.note(self.bound_targets(m.group(3), m.group(1)),
                                                 m.group(4), m.group(5)))
            texts = [line.strip()] + evals
            for text in texts:
                m = ASSIGN.match(text)
                if m:
                    name = self.bind(m.group(3), args)
                    if name is None or not name.strip():
                        self.unknowable = "%s: %s" % (fn, m.group(3))
                        return None
                    targets.update(self.note(self.bound_targets(name, m.group(1)), m.group(4), m.group(5)))
            for sub, raw in self.calls(line):
                name = self.bind(sub, args)
                subargs = [self.bind(a, args) for a in raw]
                for cand in [name.strip()] if name is not None else self.candidates(sub):
                    more = self.call_targets(cand, subargs, seen)
                    if more is None:
                        self.unknowable = self.unknowable or "%s: $(call %s ...)" % (fn, sub)
                        return None
                    if more != "skipped":
                        targets |= more
        return targets

    def bound_targets(self, name, mods):
        """The variable names of a bound assignment or define target. A
        modifier word in the bound name ($(1) := 1 called with override X)
        is a modifier, as make reads it; a name set with override goes to
        self.call_override."""
        words = name.split()
        names = [w for w in words if w not in ("override", "export", "private")]
        if overrides(mods) or "override" in words:
            self.call_override.update(names)
        return names

    def note(self, names, op, rhs):
        """Record in self.call_bodies what names may hold after a call sets
        them with op: nothing more for an immediate operator (the variable
        is simple), rhs for a recursive one (None: not known)."""
        for n in names:
            self.call_bodies[n] = combine(self.call_bodies.get(n, ""), "" if op in IMMEDIATE else rhs)
        return names

    def candidates(self, text):
        """The variables a computed function name may name: every one whose
        name fits text's literal parts ($(X)_RULE: every variable ending in
        _RULE, set by define or by assignment). A name set nowhere calls
        nothing."""
        pat, i = "", 0
        while i < len(text):
            if text[i] == "$" and i + 1 < len(text) and text[i + 1] in "({":
                j, level = i + 2, 1
                while j < len(text) and level:
                    if text[j] in "({":
                        level += 1
                    elif text[j] in ")}":
                        level -= 1
                    j += 1
                pat, i = pat + ".*", j
            elif text[i] == "$":
                pat, i = pat + ".*", i + 2
            else:
                pat, i = pat + re.escape(text[i]), i + 1
        return sorted(d for d in self.vars if re.fullmatch(pat, d.strip()))

    def bind(self, text, args):
        """text with $(1)..$(9) bound to args, then expanded; None if not knowable."""
        unknown = []

        def arg(m):
            k = int(m.group(1) or m.group(2) or m.group(3))
            if k == 0 or k > len(args):
                return ""
            if args[k - 1] is None:
                unknown.append(k)
                return ""
            return args[k - 1].replace("$", "$$")

        out = re.sub(r"\$\((\d)\)|\$\{(\d)\}|\$(\d)", arg, text)
        if unknown:
            return None
        try:
            return self.expand(out)
        except Unknown:
            return None

    @staticmethod
    def fn_args(text, fn):
        """The argument text of every $(fn ...) / ${fn ...} in text."""
        out = []
        for m in re.finditer(r"\$[({]" + re.escape(fn) + r"\s", text):
            j, level = m.end(), 1
            while j < len(text) and level:
                if text[j] in "({":
                    level += 1
                elif text[j] in ")}":
                    level -= 1
                j += 1
            if not level:
                out.append(text[m.end():j - 1])
        return out

    def calls(self, text):
        """(fn, [raw args]) for every $(call fn,args...) in text, nested ones included."""
        out = []
        for inner in self.fn_args(text, "call"):
            parts, depth, cur = [], 0, ""
            for c in inner:
                if c in "({":
                    depth += 1
                elif c in ")}":
                    depth -= 1
                if c == "," and depth == 0:
                    parts.append(cur)
                    cur = ""
                else:
                    cur += c
            parts.append(cur)
            out.append((parts[0].strip(), parts[1:]))
        return out

    def eval_line(self, text, where, uncertain=False, depth=0):
        """A top-level $(eval ...)/$(call ...) line: apply or poison what it may set.

        A line that is one $(eval TEXT), with no $(call ...) in TEXT, is
        read as make reads it: TEXT is expanded and the result is read as
        makefile lines, so POSTURE = SDEI_SUPPORT := 1 then
        $(eval $(POSTURE)) assigns SDEI_SUPPORT. When TEXT cannot be
        expanded, or expands to a line not read here, what it sets is not
        knowable. Any other $(eval ...) whose argument is neither one
        $(call ...) nor an assignment to a literal name is not knowable
        either.

        A call's targets are bound to its arguments, so a helper variable
        set through a macro ($(eval $(call set_one,FEATURE))) is poisoned
        too, not only the items. When a target cannot be known, every item,
        every word on the line and every variable set so far is poisoned,
        and from here on an unset variable reads as UNKNOWN."""
        items = {row[0] for row in ITEMS}
        words = set(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", text))
        top = re.match(r"\$[({]eval\s", text)
        if top and not self.fn_args(text, "call"):
            arg = text[top.end():-1]
            try:
                if depth > 10:
                    raise Unknown("$(eval ...) nested too deep")
                self.eval_text(self.expand(arg), where, uncertain, depth)
            except Unknown as e:
                self.not_knowable(items | words, where,
                                  "$(eval %s) not resolvable (%s)" % (arg.strip(), e), arg.strip())
            return
        for arg in self.fn_args(text, "eval"):
            a = arg.strip()
            m = ASSIGN.match(a)
            if m and "$" not in m.group(3):
                continue
            if self.whole_reference(a) and re.match(r"\$[({]call\s", a):
                continue
            self.not_knowable(items | words, where, "$(eval %s) sets a name not knowable" % a, a)
            return
        why = "$(eval/call ...)" if "eval" in text or "call" in text else "function line"
        hit = set()
        self.call_override = set()
        self.call_bodies = {}
        for m in re.finditer(MODS + r"([A-Za-z_][A-Za-z0-9_]*)\s*(:::=|::=|:=|\?=|\+=|!=|=)", text):
            hit.add(m.group(2))
            self.note([m.group(2)], m.group(3), text)
            if overrides(m.group(1)):
                self.call_override.add(m.group(2))
        for raw_fn, raw in self.calls(text):
            args = []
            for a in raw:
                try:
                    args.append(self.expand(a))
                except Unknown:
                    args.append(None)
            try:
                fns = [self.expand(raw_fn).strip()]
            except Unknown:
                fns = self.candidates(raw_fn)
            self.unknowable = None
            for fn in fns:
                targets = self.call_targets(fn, args)
                if targets is None:
                    why = "%s sets a name not knowable (%s)" % (why, self.unknowable)
                    self.not_knowable(items | words, where, why, "%s: %s" % (raw_fn, self.unknowable))
                    return
                if targets == "skipped":
                    # Defined in a file not read here: its body is not known,
                    # but a name it sets from an argument is on this line,
                    # and the body may set it with override.
                    hit |= words
                    self.call_override |= words
                    self.note(words, "=", None)
                else:
                    hit |= targets
        self.poison(sorted(hit), where, why, self.call_override, self.call_bodies)

    def not_knowable(self, names, where, why, what):
        """A line sets names not knowable: poison names, every item and every
        variable set so far, command-line ones included (what it sets may
        carry override); from here on an unset variable reads UNKNOWN."""
        items = {row[0] for row in ITEMS}
        self.poison(sorted(set(names) | items | set(self.vars)), where, why, True)
        self.files.append("not knowable %s (%s)" % (what, where))
        self.wild = self.wild or "%s: %s" % (where, why)

    def immediate(self, text, where, uncertain, own=True):
        """Text make expands as it reads the line: an immediate value, a
        condition, an include, a rule's targets and prerequisites, an
        export, vpath or $(info ...) line, a recipe (when it runs). Every
        $(eval ...) and $(call ...) it reaches runs then, in make's order
        (see reach), written in it or
        held by a recursive variable it references: each is read as
        eval_line reads a line, so what it sets is applied, or UNKNOWN when
        it is not certain to run (uncertain, or inside another function).
        When what the text may run is not knowable, the line is not
        knowable. Text that expands here reached none. own=False: the
        $(eval ...) and $(call ...) written in text itself are read by the
        caller."""
        try:
            self.expand(text)
            return
        except Unknown:
            pass
        words = set(re.findall(r"[A-Za-z_][A-Za-z0-9_]*", text))
        if self.reading > 20:
            self.not_knowable(words, where, "expansion side effects nested too deep", text.strip())
            return
        self.reading += 1
        try:
            why = self.reach(text, own, lambda piece, sure: self.eval_line(piece, where, uncertain or not sure))
        finally:
            self.reading -= 1
        if why:
            self.not_knowable(words, where, why, text.strip())

    def reach(self, text, own, run):
        """Walk text as make expands it and call run(reference, sure) for
        each $(eval ...) and $(call ...) reference the expansion runs, in the
        order make runs them; sure when it runs whenever text is expanded
        (not inside another function's arguments, not in the body of an
        UNKNOWN variable). A reference is run as it is reached, so what an
        earlier one sets is what a later reference reads.

        make expands left to right, and a reference's own arguments or
        computed name before the reference: references are visited in the
        order they end. A variable is expanded every time it is referenced,
        so a repeated reference runs its side effects again. Returns None,
        or why when expanding text may run text not knowable: a computed
        function name, an UNKNOWN variable whose body is not known, or more
        references than are followed here."""
        budget = [5000]

        def follow(name, sure, active):
            v = self.vars.get(name)
            if v is None or name in active:
                return None
            if v.unknown:
                if v.body is None:
                    return "$(%s) may expand text not knowable (%s)" % (name, v.unknown)
                return walk(v.body, False, True, True, active | {name})
            if v.flavor == "recursive":
                return walk(v.value, sure, False, True, active | {name})
            return None

        def walk(t, sure, loose, keep, active):
            if loose:
                # Text that may be read with one $ level removed: any $$
                # may be a $ by then.
                while "$$" in t:
                    t = t.replace("$$", "$")
            masked = t.replace("$$", "\0\0")
            spans = self.refs(masked)
            order = [(end, start, depth, True) for start, end, depth in spans]
            for m in re.finditer(r"\$([^({$\0])", masked):
                depth = sum(1 for s, e, _ in spans if s < m.start() and m.end() <= e)
                order.append((m.end(), m.start(), depth, False))
            order.sort()
            for end, start, depth, paren in order:
                budget[0] -= 1
                if budget[0] < 0:
                    return "expansion side effects too many to follow"
                here = sure and depth == 0
                if not paren:
                    names = [masked[start + 1]]
                else:
                    inner = masked[start + 2:end - 1]
                    if re.search(r"[\s,]", inner) and not re.fullmatch(r"[^\s,$]+", inner):
                        fn = re.split(r"[\s,]", inner, maxsplit=1)[0]
                        if "$" in fn or "\0" in fn:
                            return "a computed function name in %s" % t[start:end]
                        if fn in ("eval", "call") and keep:
                            run(t[start:end], here)
                        continue
                    name = inner.replace("\0", "$")
                    if "$" in name:
                        try:
                            names = [self.expand(name)]
                        except Unknown:
                            if any(c == ":" and not any(s <= k < e for s, e, _ in self.refs(inner))
                                   for k, c in enumerate(inner)):
                                return "a computed substitution reference in %s" % t[start:end]
                            names = self.candidates(name)
                    else:
                        names = [name]
                    # $(VAR:A=B) expands VAR.
                    names = [self.subst_ref(n)[0] if self.subst_ref(n) else n for n in names]
                for n in names:
                    why = follow(n, here, active)
                    if why:
                        return why
            return None

        return walk(text, True, False, own, frozenset())

    @staticmethod
    def refs(text):
        """(start, end, depth) of every $(...) / ${...} in text, nested ones
        included; depth counts the references around it."""
        out, stack, i = [], [], 0
        while i < len(text):
            c = text[i]
            if c == "$" and i + 1 < len(text) and text[i + 1] in "({":
                stack.append([i, text[i + 1], 0])
                i += 2
                continue
            if stack:
                top = stack[-1]
                close = ")" if top[1] == "(" else "}"
                if c == top[1]:
                    top[2] += 1
                elif c == close:
                    if top[2]:
                        top[2] -= 1
                    else:
                        stack.pop()
                        out.append((top[0], i + 1, len(stack)))
            i += 1
        return out

    @classmethod
    def target_value(cls, line):
        """True when line, its references left out, has an = (a
        target-specific assignment, whose value may be expanded later)."""
        masked = line.replace("$$", "\0\0")
        cut = "".join(masked[i] for i in range(len(masked))
                      if not any(s <= i < e for s, e, d in cls.refs(masked) if d == 0))
        return "=" in cut

    def eval_text(self, body, where, uncertain, depth):
        """Read the expansion of an $(eval ...) argument as makefile lines.

        Assignments are applied; a nested $(eval ...) line is read the same
        way; a rule and its recipe set nothing. A conditional, include,
        define or any other line raises Unknown: what it sets is not read."""
        for line in body.replace("\\\n", " ").split("\n"):
            if line.startswith("\t"):
                # A recipe is expanded when it runs, if it runs.
                self.immediate(line.strip(), where, True)
                continue
            kept = re.sub(r"(?<!\\)#.*$", "", line).lstrip()
            stripped = kept.rstrip()
            if not stripped:
                continue
            word = stripped.split(None, 1)[0]
            if COND.match(stripped) or INCLUDE.match(stripped) or word in (
                    "else", "endif", "define", "endef", "undefine", "unexport", "vpath"):
                raise Unknown("$(eval ...) text has a %s line" % word)
            m = ASSIGN.match(kept)
            if m:
                name = self.expand(m.group(3)) if "$" in m.group(3) else m.group(3)
                if not name.strip() or len(name.split()) != 1:
                    raise Unknown("$(eval ...) assigns a computed name %r" % name)
                self.assign(name.strip(), m.group(4), m.group(5).lstrip(), overrides(m.group(1)), where, uncertain)
                continue
            if self.whole_reference(stripped):
                fn = re.match(r"\$[({](\w+)", stripped)
                if fn and fn.group(1) in ("info", "warning", "error"):
                    self.immediate(stripped, where, uncertain)
                    continue
                self.eval_line(stripped, where, uncertain, depth + 1)
                self.immediate(stripped, where, uncertain, own=False)
                continue
            if ":" in stripped and "=" not in stripped:
                # A rule: its targets and prerequisites are expanded now.
                self.immediate(stripped, where, uncertain)
                continue
            raise Unknown("$(eval ...) text %r is not read here" % stripped)

    # --- conditionals ------------------------------------------------------
    def split_args(self, rest):
        """The two operands of ifeq/ifneq, cut as GNU make 4.4 cuts them
        (src/read.c conditional_line). In (A,B) the blanks before the comma
        and after it are dropped, but A keeps its leading blanks and B its
        trailing ones: ifeq ( 0,0) and ifeq (0,0 ) are false. A quoted
        operand keeps everything between its quotes: ifneq "0" "0 " is
        true. Only parentheses nest, as in make. Text after the closing
        paren or quote is ignored (make only warns of it); a missing
        delimiter is the error make stops on."""
        if not rest or rest[0] not in "(\"'":
            raise Fatal("bad conditional: " + rest)
        quote = None if rest[0] == "(" else rest[0]
        i, count = 1, 0
        while i < len(rest):
            c = rest[i]
            if quote is not None:
                if c == quote:
                    break
            elif c == "(":
                count += 1
            elif c == ")":
                count -= 1
            elif c == "," and count <= 0:
                break
            i += 1
        if i >= len(rest):
            raise Fatal("bad conditional: " + rest)
        first = rest[1:i] if quote is not None else rest[1:i].rstrip(" \t")
        i += 1
        while i < len(rest) and rest[i] in " \t":
            i += 1
        if quote is not None:
            if i >= len(rest) or rest[i] not in "\"'":
                raise Fatal("bad conditional: " + rest)
            quote = rest[i]
            i += 1
        start, count = i, 0
        while i < len(rest):
            c = rest[i]
            if quote is not None:
                if c == quote:
                    break
            elif c == "(":
                count += 1
            elif c == ")":
                if count <= 0:
                    break
                count -= 1
            i += 1
        if i >= len(rest):
            raise Fatal("bad conditional: " + rest)
        return first, rest[start:i]

    def evaluate(self, kind, rest):
        """True, False or None (unknown). The operands are compared exactly
        as they expand, whitespace included, as make compares them."""
        try:
            if kind in ("ifdef", "ifndef"):
                # make reads the expanded name as one word; more is the
                # syntax error it stops on, so nothing after it is known.
                words = self.expand(rest.strip()).split()
                if len(words) > 1:
                    raise Unknown("%s names more than one word" % kind)
                v = self.vars.get(words[0]) if words else None
                if (v is not None and v.unknown) or (v is None and self.wild):
                    return None
                defined = v is not None and v.value != ""
                return defined if kind == "ifdef" else not defined
            a, b = self.split_args(rest)
            same = self.expand(a) == self.expand(b)
            return same if kind == "ifeq" else not same
        except Unknown:
            return None

    # --- files -------------------------------------------------------------
    def logical_lines(self, path):
        try:
            with open(path, encoding="utf-8") as fh:
                raw = fh.read().split("\n")
        except OSError as e:
            raise Fatal("cannot read %s: %s" % (path, e.strerror))
        buf, start = "", None
        for no, line in enumerate(raw, 1):
            if start is None:
                start = no
            # make folds a backslash-newline and the blanks on both sides
            # of it into one space: "0 \" then "    1" reads as "0 1".
            part = line.lstrip() if buf else line
            if part.endswith("\\") and not part.endswith("\\\\"):
                buf += part[:-1].rstrip() + " "
                continue
            buf += part
            yield start, buf
            buf, start = "", None

    def include(self, rel, where, optional, uncertain=False):
        path = os.path.join(self.tree, rel)
        if not os.path.isfile(path):
            if optional or uncertain:
                return
            raise Fatal("included file missing: %s (%s)" % (rel, where))
        if uncertain and rel == PLAT_HELPERS:
            self.files.append("not evaluated include " + rel + " (" + where + ")")
            self.poison([r[0] for r in ITEMS], where, "include %s under a condition not evaluated" % rel)
            return
        if rel == PLAT_HELPERS:
            self.files.append("mirrored " + rel)
            self.plat_helpers(where)
            return
        if rel not in self.read:
            self.files.append("skipped " + rel + " (" + where + ")")
            return
        self.parse(rel, uncertain)

    def plat_helpers(self, where):
        # plat_helpers.mk:26,31-32 search plat/ for <PLAT>/platform.mk (and
        # platform_defaults.mk) with $(call rwildcard); mirrored here.
        plat = self.value("PLAT")
        found = {"platform.mk": [], "platform_defaults.mk": []}
        for root, _dirs, names in os.walk(os.path.join(self.tree, "plat")):
            if os.path.basename(root) == plat:
                for want, hits in found.items():
                    if want in names:
                        hits.append(os.path.relpath(os.path.join(root, want), self.tree))
        if len(found["platform.mk"]) != 1:
            raise Fatal("platform %r: %d platform.mk found (%s)"
                        % (plat, len(found["platform.mk"]), where))
        self.vars["PLAT_MAKEFILE_FULL"] = Var(found["platform.mk"][0], "simple", "file", where)
        self.vars["PLAT_DEFAULTS_MAKEFILE_FULL"] = Var(
            " ".join(sorted(found["platform_defaults.mk"])), "simple", "file", where)
        self.read.add(found["platform.mk"][0])
        self.read.update(found["platform_defaults.mk"])
        spd = self.value("SPD")
        if spd and spd != "none":
            self.read.add("services/spd/%s/%s.mk" % (spd, spd))
        self.read.add("lib/xlat_tables_v2/xlat_tables.mk")

    def parse(self, rel, uncertain=False):
        """Read one makefile. uncertain: it is included under a condition
        not evaluated, so everything it assigns is UNKNOWN."""
        self.files.append(("read under a condition not evaluated " if uncertain else "read ") + rel)
        # frames: [state, taken]; state True/False/None. An uncertain file
        # starts inside one not-evaluated frame, so every line in it is.
        stack = [[None, None]] if uncertain else []
        base = len(stack)
        in_define, in_rule = None, False
        for no, line in self.logical_lines(os.path.join(self.tree, rel)):
            where = "%s:%d" % (rel, no)
            if in_define is not None:
                # As make reads a define body: a line not starting with a
                # tab whose first word is define nests, endef closes one.
                first = line.split(None, 1)[0] if line.strip() and not line.startswith("\t") else ""
                if first == "define":
                    in_define["depth"] += 1
                elif first == "endef":
                    in_define["depth"] -= 1
                    if not in_define["depth"]:
                        self.define(in_define)
                        in_define = None
                        continue
                in_define["body"].append(line)
                continue
            if in_rule and line.startswith("\t"):
                # A recipe is expanded when it runs, if it runs.
                if self.active(stack) is not False:
                    self.immediate(line.strip(), where, True)
                continue
            kept = re.sub(r"(?<!\\)#.*$", "", line).lstrip()
            stripped = kept.rstrip()
            if not stripped:
                continue
            in_rule = False
            m = COND.match(stripped)
            word = stripped.split(None, 1)[0]
            if m:
                parent = self.active(stack)
                if parent is not False:
                    self.immediate(m.group(2), where, parent is None)
                state = self.evaluate(m.group(1), m.group(2)) if parent is not False else False
                stack.append([state, state])
                continue
            if word == "else":
                if len(stack) <= base:
                    raise Fatal("else without if at " + where)
                frame = stack[-1]
                rest = stripped[4:].strip()
                parent = self.active(stack[:-1])
                if parent is False or frame[1] is True:
                    state = False
                else:
                    m = COND.match(rest)
                    if m:
                        self.immediate(m.group(2), where, parent is None or frame[1] is None)
                    state = self.evaluate(m.group(1), m.group(2)) if m else True
                    if frame[1] is None and state is not False:
                        state = None
                frame[0] = state
                frame[1] = True if (frame[1] is True or state is True) else (
                    None if (frame[1] is None or state is None) else False)
                continue
            if word == "endif":
                if len(stack) <= base:
                    raise Fatal("endif without if at " + where)
                stack.pop()
                continue
            act = self.active(stack)
            md = DEFINE.match(stripped)
            if md:
                kind, raw, op = md.group(2), md.group(3), md.group(4)
                if kind == "define":
                    in_define = {"depth": 1, "body": [], "where": where, "act": act, "name": None,
                                 "override": overrides(md.group(1)), "op": op or "="}
                elif op:
                    raw += op
                if act is False:
                    continue
                try:
                    name = self.expand(raw) if "$" in raw else raw
                except Unknown as e:
                    self.not_knowable(set(), where, "%s of a computed name (%s)" % (kind, e), kind + " " + raw)
                    continue
                if len(name.split()) != 1:
                    self.not_knowable(set(), where, "%s of %r" % (kind, name), kind + " " + raw)
                    continue
                if kind == "define":
                    in_define["name"] = name.strip()
                else:
                    self.undefine(name.strip(), overrides(md.group(1)), where, act is None)
                continue
            if act is False:
                continue
            m = INCLUDE.match(stripped)
            if m:
                # Under a condition not evaluated the include is still
                # read, with every assignment in it UNKNOWN: skipping it
                # would keep an earlier value the file may change.
                try:
                    names = self.expand(m.group(2)).split()
                except Unknown as e:
                    self.immediate(m.group(2), where, act is None)
                    self.files.append("not resolvable include %s (%s)" % (m.group(2), where))
                    self.poison([r[0] for r in ITEMS], where,
                                "include %s not resolvable (%s)" % (m.group(2), e), True)
                    continue
                for name in names:
                    self.include(os.path.normpath(name), where, m.group(1) != "include", act is None)
                continue
            m = ASSIGN.match(kept)
            if m:
                name = m.group(3)
                if "$" in name:
                    try:
                        name = self.expand(name)
                    except Unknown as e:
                        # The name it sets is not knowable: it may be a
                        # helper a later condition reads, not only an item.
                        self.not_knowable(set(), where, "computed name (%s)" % e, name)
                        continue
                self.assign(name, m.group(4), m.group(5).lstrip(), overrides(m.group(1)), where, act is None)
                continue
            if self.whole_reference(stripped):
                fn = re.match(r"\$[({](\w+)", stripped)
                if fn and fn.group(1) in ("info", "warning", "error"):
                    self.immediate(stripped, where, act is None)
                    continue
                self.eval_line(stripped, where, act is None)
                self.immediate(stripped, where, act is None, own=False)
                continue
            # Any other line (export, unexport, vpath, a rule's targets and
            # prerequisites, a line of references) is expanded as it is
            # read; a target-specific value may not be.
            self.immediate(stripped, where, act is None or self.target_value(stripped))
            if re.match(r"^(export|unexport|vpath)\b", stripped):
                continue
            if ":" in stripped:
                in_rule = True
        if in_define is not None:
            raise Fatal("missing endef for the define at " + in_define["where"])
        if len(stack) > base:
            raise Fatal("unterminated conditional in " + rel)

    @staticmethod
    def whole_reference(text):
        """True when the line is one $(...) or ${...} and nothing else."""
        if len(text) < 3 or text[0] != "$" or text[1] not in "({":
            return False
        level = 0
        for k, c in enumerate(text[1:], 1):
            if c in "({":
                level += 1
            elif c in ")}":
                level -= 1
                if level == 0:
                    return k == len(text) - 1
        return False

    @staticmethod
    def active(stack):
        state = True
        for frame in stack:
            if frame[0] is False:
                return False
            if frame[0] is None:
                state = None
        return state


def read_lock(path):
    keys = {}
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                if k in ("TFA_PLAT", "BL32_BASE", "BL32_SIZE"):
                    keys[k] = v
    except OSError as e:
        raise Fatal("cannot read lock %s: %s" % (path, e.strerror))
    missing = [k for k in ("TFA_PLAT", "BL32_BASE", "BL32_SIZE") if k not in keys]
    if missing:
        raise Fatal("lock %s lacks %s" % (path, " ".join(missing)))
    return keys


# --- make's own database (#377 slice 2) ---
# `make -p -n bl31` prints the variables make itself resolved, under a
# "# Variables" heading, each after a comment that names its origin
# ("# makefile (from 'x.mk', line N)", "# command line", "# default", ...).
# A simple variable is printed as `NAME := value`, its value already expanded;
# a recursive one as `NAME = text`, its text unexpanded. The section ends at
# the next heading. The first "# Variables" line is GNU make 4.x's global
# variable set; the sections after it hold pattern-specific values
# ("%.o :" then "# NAME := value") and, under "# Files", target-specific
# ones ("bl31: NAME := value"). Those values are not judged: an assignment
# there to a judged name makes that item not met (read_make_db returns them),
# so the gate never reports OK for a value it did not see. Recipe lines
# (a leading tab) are not assignments and are skipped.
DB_HEADER = "# Make data base, printed on "
DB_VARIABLES = "# Variables"
DB_END = ("# Pattern-specific Variable Values", "# Directories", "# Implicit Rules",
          "# Files", "# VPATH Search Paths", "# finished make data base")
DB_ASSIGN = re.compile(r"(?:(?:override|export|unexport|private)\s+)*"
                       r"([A-Za-z_][A-Za-z0-9_]*)\s*(::=|:::=|:=|=)\s?(.*)")
DB_DEFINE = re.compile(r"(?:(?:override|export|unexport|private)\s+)*define\s+"
                       r"([A-Za-z_][A-Za-z0-9_]*)\s*(?:=|:=|::=)?\s*")
DB_SCOPED = re.compile(r"(?:#\s*)?(?:[^\s:#=][^:=]*?\s*:\s*)?"
                       r"(?:(?:override|export|unexport|private)\s+)*"
                       r"([A-Za-z_][A-Za-z0-9_]*)\s*(?:\+=|\?=|!=|:::=|::=|:=|=)")
DB_FINISHED = "# finished make data base"
DB_REF = re.compile(r"\$(?:\(([A-Za-z_][A-Za-z0-9_]*)\)|\{([A-Za-z_][A-Za-z0-9_]*)\})")


def read_make_db(path):
    """({name: (recursive, text, origin)} of the Variables section of a make
    database, {name: [line, ...]} of the pattern-specific and target-specific
    assignments printed after it). Raises Fatal when the file cannot be read
    or is not one."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read().splitlines()
    except OSError as e:
        raise Fatal("cannot read make database %s: %s" % (path, e.strerror))
    if not any(l.startswith(DB_HEADER) for l in lines) or DB_VARIABLES not in lines:
        raise Fatal("%s: not a make database (no %r header or %r section; want "
                    "the output of make -p -n bl31)" % (path, DB_HEADER.strip(), DB_VARIABLES))
    db, origin = {}, "origin not printed"
    i = lines.index(DB_VARIABLES) + 1
    while i < len(lines):
        line = lines[i]
        i += 1
        if line.startswith(DB_END):
            break
        if line.startswith("#"):
            origin = line[1:].strip()
            continue
        m = DB_DEFINE.fullmatch(line)
        if m:
            body = []
            while i < len(lines) and lines[i] != "endef":
                body.append(lines[i])
                i += 1
            i += 1
            db[m.group(1)] = (True, "\n".join(body), origin)
            continue
        m = DB_ASSIGN.fullmatch(line)
        if m:
            db[m.group(1)] = (m.group(2) == "=", m.group(3), origin)
    scoped = {}
    for n, line in enumerate(lines[i:], i + 1):
        if line.startswith(DB_FINISHED):
            break
        m = None if line.startswith("\t") else DB_SCOPED.match(line)
        if m:
            scoped.setdefault(m.group(1), []).append("line %d: %s" % (n, line.strip()))
    return db, scoped


def db_value(db, name, depth=0):
    """The value of NAME in a make database: a simple variable's printed value;
    a recursive one's text with $(VAR), ${VAR} and $$ expanded from the same
    database (an undefined VAR is empty, as in make). Any other $ (a function
    call, an automatic variable) raises Unknown."""
    if depth > 20:
        raise Unknown("%s: references nest deeper than 20" % name)
    if name not in db:
        return ""
    recursive, text, _ = db[name]
    if not recursive:
        return text
    out, pos = [], 0
    while True:
        j = text.find("$", pos)
        if j < 0:
            out.append(text[pos:])
            return "".join(out)
        out.append(text[pos:j])
        if text.startswith("$$", j):
            out.append("$")
            pos = j + 2
            continue
        m = DB_REF.match(text, j)
        if not m:
            raise Unknown("%s = %s: an expansion this checker does not evaluate" % (name, text))
        out.append(db_value(db, m.group(1) or m.group(2), depth + 1))
        pos = m.end()


def judge_make_db(path, open_names):
    """Print every item of ITEMS judged on a make database; return the exit
    code: 0 every item met or open, 1 an item not met."""
    db, scoped = read_make_db(path)
    counts = {"met": 0, "open": 0, "not met": 0, "info": 0}
    posture = []
    for item, want, _reason, doc in ITEMS:
        ent = db.get(item)
        known = ent is not None
        origin = ent[2] if known else "not in the database"
        got = "undefined"
        if known:
            try:
                got = db_value(db, item).strip()
            except Unknown as e:
                got, known, origin = "?", False, "%s; %s" % (origin, e)
        if item in scoped:
            origin = "target-specific value not judged: %s; %s" % (
                "; ".join(scoped[item]), origin)
        if want is None:
            verdict, key = "INFO", "info"
        elif item in scoped:
            verdict, key = "FAIL", "not met"
        elif known and meets(got, want):
            verdict, key = "OK", "met"
        elif item in open_names:
            verdict, key = "INFO open", "open"
        else:
            verdict, key = "FAIL", "not met"
        counts[key] += 1
        if want is not None:
            posture.append("%s=%s%s" % (item, got, "(open)" if key == "open" else ""))
        print("%s %s got=%s want=%s (%s)" % (verdict, item, got,
                                              want if want is not None else "-",
                                              origin + ("; " + doc if doc else "")))
    print("SUMMARY tfa-posture make-db: %d met, %d open, %d not met, %d info"
          % (counts["met"], counts["open"], counts["not met"], counts["info"]))
    print("tfa-posture: " + " ".join(posture))
    return 1 if counts["not met"] else 0

def main(argv):
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    p = argparse.ArgumentParser(
        description="Report a TF-A BL31 build's posture from its resolved make "
                    "variables (offline, read only).")
    p.add_argument("--tree", help="an imx-atf source tree (the makefile resolver)")
    p.add_argument("--make-db", metavar="FILE",
                   help="judge the variables of a `make -p -n bl31` database "
                        "instead: exit 0 every item met or open, 1 an item not "
                        "met, 2 not a make database")
    p.add_argument("--open", action="append", default=[], metavar="NAME",
                   help="with --make-db: print NAME as INFO open, not FAIL, "
                        "when it is not met (repeatable)")
    p.add_argument("--lock", default=os.path.join(here, "secure-world", "bsp.lock"),
                   help="bsp.lock to read TFA_PLAT, BL32_BASE and BL32_SIZE from")
    p.add_argument("--set", action="append", default=[], metavar="VAR=VALUE",
                   help="an extra command-line variable (repeatable)")
    p.add_argument("--strict", action="store_true",
                   help="exit 1 when any item is OPEN or UNKNOWN")
    p.add_argument("--list-files", action="store_true",
                   help="also print the makefiles read, mirrored and skipped")
    args = p.parse_args(argv)
    try:
        if args.tree and args.make_db:
            raise Fatal("--tree or --make-db, not both")
        if args.open and not args.make_db:
            raise Fatal("--open needs --make-db")
        if args.make_db:
            if args.set or args.strict or args.list_files:
                raise Fatal("--set, --strict and --list-files are for --tree")
            judged = {item for item, want, _r, _d in ITEMS if want is not None}
            for name in args.open:
                if name not in judged:
                    raise Fatal("--open %s: not an item with a closing value (%s)"
                                % (name, " ".join(sorted(judged))))
            return judge_make_db(args.make_db, set(args.open))
        if not args.tree:
            raise Fatal("wants --tree or --make-db")
        if not os.path.isfile(os.path.join(args.tree, "Makefile")):
            raise Fatal("no Makefile in tree %s" % args.tree)
        lock = read_lock(args.lock)
        # The command line of the bl31 step of scripts/secure-world-build.sh
        # (bl31_args): PLAT, SPD=opteed, BL32_BASE, BL32_SIZE; no DEBUG.
        cmdline = [("PLAT", lock["TFA_PLAT"]), ("SPD", "opteed"),
                   ("BL32_BASE", lock["BL32_BASE"]), ("BL32_SIZE", lock["BL32_SIZE"])]
        for s in args.set:
            if "=" not in s or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", s.split("=", 1)[0]):
                raise Fatal("--set wants VAR=VALUE, got %r" % s)
            cmdline.append(tuple(s.split("=", 1)))
        r = Resolver(args.tree, cmdline)
        r.parse("Makefile")
    except Fatal as e:
        print("tfa-posture-check: %s" % e, file=sys.stderr)
        return 2
    if args.list_files:
        for f in r.files:
            print("FILE " + f)
    counts = {"CLOSED": 0, "OPEN": 0, "UNKNOWN": 0, "INFO": 0}
    for item, want, _reason, doc in ITEMS:
        v = r.vars.get(item)
        where = v.where if v else "undefined"
        try:
            got = r.value(item).strip()
            verdict = "INFO" if want is None else ("CLOSED" if meets(got, want) else "OPEN")
        except Unknown as e:
            got, verdict, where = "?", "UNKNOWN", str(e)
        counts[verdict] += 1
        src = where + ("; " + doc if doc else "")
        print("%s %s got=%s want=%s (%s)" % (verdict, item, got,
                                              want if want is not None else "-", src))
    print("SUMMARY tfa-posture: %d closed, %d open, %d unknown, %d info"
          % (counts["CLOSED"], counts["OPEN"], counts["UNKNOWN"], counts["INFO"]))
    if args.strict and (counts["OPEN"] or counts["UNKNOWN"]):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
