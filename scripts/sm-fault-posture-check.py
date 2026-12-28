#!/usr/bin/env python3
"""Report the fault reactions, watchdog owners and safety types of a System
Manager board configuration against the closing values (offline).

Usage: sm-fault-posture-check.py [--lock FILE] [--strict] CONFIG

Reads one imx-sm configtool file (for example the patched
configs/other/mx95frdm-pro.cfg) and prints, item by item, whether it stands
at the closing value of docs/system-manager-config/architecture.md (Fault
reactions) and owner questions 241, 242 and 272 in docs/owner-questions.md:

  CLOSED|OPEN|UNKNOWN|INFO <item> got=<value> want=<value> (<file>:<line>; <citation>)

then a SUMMARY line. Report only when run by hand: it writes nothing and
fetches nothing. scripts/sm-build.sh build runs it with --strict and stops
on a nonzero exit.
It reads the file the way the configtool does (configs/configtool.pl
load_file, do_substitutions, param and the generate_lmm fault list): it
follows `include` lines, cuts every line at `#`, expands `NAME:` macros in
line order, takes the first FAULT_ word of any line as a fault of the
current LM, and reads reaction=, lm=, name= and safe= as param() does. A
setting it cannot pin down (given twice, inside another word, from an LM
line that is unreadable or defined twice, a second fault on one line) is
UNKNOWN. Exit 0 in report mode; with --strict, exit 1 when any item is OPEN
or UNKNOWN. Exit 2 on a usage error, a missing or unreadable file or
include, a macro that would rewrite the configtool's filename=/line= tag or
is not a plain word, a file or include that is
not a regular file, macros still expanding after ten passes, or a file
with no LMn line.

Syntax read from nxp-imx/imx-sm at eec232878ab7dd460f5a8f3767d39dc7e9412efa
(system-manager/sm.lock sm_commit), cited by line, no text copied:
  - sm/doc/config.md 711-757: the configtool commands; LMn (727-736) opens an
    LM section and takes name= and safe=; safe= is LMM_SAFE_TYPE_<VAL> with
    NSEENV the default (733); DOMn (725-726) opens a domain section that ends
    at the next DOMn or LMn.
  - sm/doc/config.md 789 and 809-810: FAULT_a resources take reaction=
    (LMM_REACT_<VAL>) and lm= (the LM the reaction affects, by default the
    LM the fault is listed under).
  - sm/doc/config.md 412-428: the reactions (LMM_REACT_SYS_RESET to
    LMM_REACT_NONE); the lowercase names below are the <VAL> part.
  - sm/doc/config.md 690-708: `NAME:` lines define a macro, not a resource.
  - configs/other/mx95frdm-pro.cfg 428-434 (as patched by
    system-manager/patches/): the FAULT_ line shape `FAULT_<name> OWNER,
    reaction=<r>`.
"""

import argparse
import os
import re
import stat
import sys

# The <VAL> parts of LMM_REACT_<VAL> (sm/doc/config.md 412-428).
REACTIONS = (
    "sys_reset",
    "sys_shutdown",
    "grp_reset",
    "grp_shutdown",
    "lm_reset",
    "lm_shutdown",
    "board",
    "fusa",
    "none",
)
SYSTEM_REACTIONS = ("sys_reset", "sys_shutdown")
LM_REACTIONS = ("lm_reset", "lm_shutdown")

# Safety types: LMM_SAFE_TYPE_<VAL>, NSEENV when safe= is absent
# (sm/doc/config.md 733).
DEFAULT_SAFE = "nseenv"
SEENV = "seenv"

ARCH = "architecture.md Fault reactions"
Q_M7 = f"{ARCH}, owner question 241"
Q_SYSTEM = f"{ARCH}, owner question 272"
Q_AP_WDOG = "owner question 242"

# The items, one row each: (item, closing reactions, citation, reason).
# The closing values are those of docs/system-manager-config/architecture.md
# (Fault reactions) and owner questions 241, 242 and 272 in
# docs/owner-questions.md; an item with no closing value is INFO and is not
# listed here.
M7_ITEMS = (
    ("FAULT_M7_LOCKUP", SYSTEM_REACTIONS, Q_M7,
     "an M7-only reaction leaves the A55 running with no tamper responder"),
    ("FAULT_M7_RESET", SYSTEM_REACTIONS, Q_M7,
     "an M7-only reaction leaves the A55 running with no tamper responder"),
    ("FAULT_WDOG5", SYSTEM_REACTIONS, Q_M7,
     "an M7-only reaction leaves the A55 running with no tamper responder"),
    ("FAULT_SW1", SYSTEM_REACTIONS, Q_M7,
     "any reaction that targets only the M7 LM is rejected"),
)
SYSTEM_ITEMS = (
    ("FAULT_DRAM", ("sys_reset",), Q_SYSTEM,
     "an LM-level reset cannot clean up a shared memory fault"),
    ("FAULT_MAIN_NOC", ("sys_reset",), Q_SYSTEM,
     "an LM-level reset cannot clean up a shared bus fault"),
    ("FAULT_MEGA_NOC", ("sys_reset",), Q_SYSTEM,
     "an LM-level reset cannot clean up a shared bus fault"),
    ("FAULT_CENTRAL_NOC", ("sys_reset",), Q_SYSTEM,
     "an LM-level reset cannot clean up a shared bus fault"),
)
AP_WDOG_ITEMS = (
    ("FAULT_WDOG3", Q_AP_WDOG,
     "an A55 watchdog timeout resets the AP LM; the M7 keeps running"),
    ("FAULT_WDOG4", Q_AP_WDOG,
     "an A55 watchdog timeout resets the AP LM; the M7 keeps running"),
)
SEENV_ITEM = ("S-EENV", ARCH,
              "only the M7 receives and clears fusa faults")
WDOG_OWNER_SECTION = ARCH
OTHER_FAULT_SECTION = ARCH
M7_LM_NAME = "M7"
AP_LM_NAME = "AP"

FAULT_RE = re.compile(r"^(FAULT_[A-Z0-9_]+)(?:\s+(.*))?$")
WDOG_RE = re.compile(r"^WDOG([0-9]+)(?:\s+(.*))?$")
LM_RE = re.compile(r"^LM([0-9]+)(?:\s+(.*))?$")
DOM_RE = re.compile(r"^DOM([0-9]+)\b")
KV_RE = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|[^\s"]+)$')
WORD_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
# The configtool's own forms (configs/configtool.pl at sm_commit): an LM line
# is `^LM(\d*)\b`, a fault is any `DEV_SM_FAULT_<x>` word once FAULT_ words
# are prefixed, param() reads `key=[\w\-./"|]+`, macro substitution stops
# with an error on its tenth pass.
LM_LINE_RE = re.compile(r"^LM(\d*)\b", re.A)
FAULT_WORD_RE = re.compile(r"\bDEV_SM_FAULT_(\w*)\b", re.A)
PARAM_VALUE = r'[\w\-./"|]+'
MAX_PASSES = 10
MAX_INCLUDE_DEPTH = 16


class Lm:
    def __init__(self, index, name, safe, safe_given, line, error=None):
        self.index = index
        self.name = name
        self.safe = safe
        self.safe_given = safe_given
        self.line = line
        self.error = error

    def label(self):
        return f"LM{self.index}:{self.name or '?'}"


class Fault:
    """One FAULT_ line: name, reaction, lm= target, section LM, line."""

    def __init__(self, name, line, section, reaction=None, lm=None, error=None):
        self.name = name
        self.line = line
        self.section = section
        self.reaction = reaction
        self.lm = lm
        self.error = error


class Wdog:
    def __init__(self, name, line, section, error=None):
        self.name = name
        self.line = line
        self.section = section
        self.error = error


class ConfigError(Exception):
    """The file cannot be read the way the configtool reads it."""


class LineError(Exception):
    """One line gives a setting in a form the checker cannot pin down."""


class Line:
    """One configtool line: text (with the filename=/line= tag the configtool
    appends), the tag itself, the text before macro expansion, and where it
    came from (a line number, or 'include <path>:<n>' for an included file)."""

    def __init__(self, text, tag, loc, alt):
        self.text = text
        self.tag = tag
        self.alt = alt
        self.raw = text[:-len(tag)] if text.endswith(tag) else text
        self.loc = loc


def normalize(text):
    """The configtool's per-line clean-up after loading: commas and tabs to
    spaces, outer spaces stripped, runs of spaces made one."""
    return re.sub(r"\s+", " ", text.replace(",", " ").replace("\t", " ")).strip()


def read_regular(path):
    """The bytes of a regular file. The type is checked before the open, so that
    no device is opened, and again on the descriptor, which does not block."""
    if stat.S_ISREG(os.stat(path).st_mode):
        with open(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOCTTY), "rb") as fh:
            if stat.S_ISREG(os.fstat(fh.fileno()).st_mode):
                return fh.read()
    raise ConfigError(f"{path}: not a regular file")


def load(path, top, depth=0):
    """Read a configuration as the configtool's load_file does: a `#` cuts
    the rest of the line (inside quotes too), a line ending in a backslash
    continues on the next, and an `include <file>` line (relative to the
    including file) is read in its place. Raises ConfigError for a file that
    cannot be read, which stops the configtool too."""
    if depth > MAX_INCLUDE_DEPTH:
        raise ConfigError(f"{path}: includes nested deeper than {MAX_INCLUDE_DEPTH}")
    try:
        physical = read_regular(path).decode("utf-8").split("\n")
    except (OSError, UnicodeDecodeError) as err:
        raise ConfigError(str(err)) from err
    if physical and physical[-1] == "":
        physical.pop()
    lines = []
    buf = ""
    start = None
    for n, line in enumerate(physical, 1):
        line = re.sub(r"#.*", "", line.replace("\r", "", 1))
        if line.endswith("\\"):
            start = n if start is None else start
            buf += line[:-1] + " "
            continue
        if line.startswith("include"):
            parts = line.split(" ", 1)
            if len(parts) < 2 or not parts[1]:
                raise ConfigError(f"{path}:{n}: include names no file")
            lines.extend(load((os.path.dirname(path) or ".") + "/" + parts[1], top, depth + 1))
            continue
        first = start if start is not None else n
        tag = " " + normalize(f" filename={path} line={n}")
        text = normalize(buf + line + tag)
        buf = ""
        start = None
        if not text or text.startswith("filename="):
            continue
        loc = str(first) if path == top else f"include {path}:{first}"
        lines.append(Line(text, tag, loc,
                          normalize(f"filename={os.path.abspath(path)} line={n}")))
    return lines


def expand(lines):
    """Apply the configtool's macro substitution (do_substitutions): a line
    whose first word ends in ':' defines a macro; every later line that is
    not a MIX line has each earlier macro name (whole word, latest
    definition first) replaced by its text, pass after pass until a pass
    replaces nothing (an error after MAX_PASSES). Returns the lines that are
    not macro definitions, their tags removed."""
    # A macro named after any word of a tag (the path as given or absolute,
    # filename, line, a line number) would rewrite the tag on every line
    # that holds it; which path the build passes is not known here.
    tag_words = set(re.findall(r"\w+", " ".join(f"{ln.tag} {ln.alt}" for ln in lines), re.A))
    for k in range(1, MAX_PASSES + 1):
        subs = 0
        macros = []
        for ln in lines:
            if re.match(r"MIX\b", ln.text, re.A):
                continue
            first = ln.text.split(" ", 1)[0]
            if first.endswith(":"):
                body = re.sub(r" filename=.+$", "", ln.text)
                name, _, rest = body.partition(" ")
                name = name[:-1]
                if not re.fullmatch(r"\w+", name, re.A):
                    raise ConfigError(f"line {ln.loc}: macro name {name!r} is not a plain word")
                if name in tag_words:
                    raise ConfigError(f"line {ln.loc}: macro {name} would rewrite the "
                                      f"configtool's filename=/line= tag")
                rx = re.compile(rf"\b{name}\b", re.A)
                macros.insert(0, (rx, rest))
                continue
            for rx, rest in macros:
                if rx.search(ln.text):
                    subs += 1
                ln.text = rx.sub(lambda _m, r=rest: r, ln.text)
        if subs == 0:
            break
        if k == MAX_PASSES:
            raise ConfigError(f"macros still expanding after {MAX_PASSES} passes")
    kept = []
    for ln in lines:
        if re.match(r"\w+:", ln.text, re.A):
            continue  # a macro definition, dropped by the configtool
        if not ln.text.endswith(ln.tag):
            raise ConfigError(f"line {ln.loc}: a macro rewrote the configtool's filename=/line= tag")
        words = ln.text[:-len(ln.tag)].split()
        seen = set()
        words = [w for w in words if not (w in seen or seen.add(w))]
        ln.text = re.sub(r"\b(FAULT_\w+)\b", r"DEV_SM_\1", " ".join(words), flags=re.A)
        kept.append(ln)
    return kept


def param(text, key):
    """The configtool's param(): the value of the first key= in the line,
    or None. Raises LineError when key= is given more than once, inside
    another word, or with a value the configtool would not read whole."""
    hits = list(re.finditer(rf"\b{key}=", text, re.A))
    if not hits:
        return None
    if len(hits) > 1:
        raise LineError(f"{key}= given more than once")
    at = hits[0].start()
    if at and text[at - 1] != " ":
        raise LineError(f"{key}= inside another word")
    m = re.compile(rf"{key}=({PARAM_VALUE})(?: |$)", re.A).match(text, at)
    if not m:
        raise LineError(f"{key}= has no value the configtool reads")
    return m.group(1)


def split_fields(rest):
    """Split 'OWNER, reaction=x, lm=1' into words and key=value pairs.
    Returns (words, pairs) or None when a field is not readable."""
    words = []
    pairs = {}
    for field in (rest or "").split(","):
        for tok in field.split():
            m = KV_RE.match(tok)
            if m:
                if m.group(1) in pairs:
                    return None
                pairs[m.group(1)] = m.group(2).strip('"')
            elif WORD_RE.match(tok):
                words.append(tok)
            else:
                return None
    return words, pairs


def parse(lines):
    """Return (lms by index, faults, wdogs) from expanded lines, read as the
    configtool's generate_lmm reads them: an LMn line opens an LM section,
    the first FAULT_ word of any line is a fault of the current LM, with
    reaction= and lm= read by param()."""
    lms = {}
    faults = []
    wdogs = []
    section = None  # the current Lm, or None before any LMn / in a DOMn
    for ln in lines:
        text = ln.text
        m = LM_LINE_RE.match(text)
        if m and not m.group(1):
            section = None  # `LM` with no index: the configtool's LM handle is empty
        elif m:
            index = int(m.group(1))
            error = None
            try:
                name, safe = param(text, "name"), param(text, "safe")
            except LineError as err:
                name, safe, error = None, None, str(err)
            if index in lms:
                error = lms[index].error = f"LM{index} defined twice"
            lm = Lm(index, name.strip('"') if name else None,
                    (safe or DEFAULT_SAFE).lower(), safe is not None, ln.loc, error)
            lms[index] = lm
            section = lm
        elif DOM_RE.match(text):
            section = None
        found = list(FAULT_WORD_RE.finditer(text))
        for later in found[1:]:
            faults.append(Fault("FAULT_" + later.group(1), ln.loc, section,
                                error=f"after FAULT_{found[0].group(1)} on one line; "
                                "the configtool reads only the first"))
        if found:
            faults.append(read_fault("FAULT_" + found[0].group(1), ln, section))
        head = ln.raw.split(" ", 1)[0]
        if head.startswith("WDOG"):
            m = WDOG_RE.match(ln.raw)
            fields = split_fields(m.group(2)) if m else None
            if not m or fields is None or not fields[0]:
                wdogs.append(Wdog(head, ln.loc, section, error="unreadable line"))
            elif section is None:
                wdogs.append(Wdog(head, ln.loc, section, error="not in an LM section"))
            else:
                wdogs.append(Wdog(head, ln.loc, section))
    return lms, faults, wdogs


def read_fault(name, ln, section):
    """One fault: every word of its expanded line must be a plain word or
    key=value, reaction= a known reaction, lm= an LM index, and the line in
    an LM section (configtool reads faults there only)."""
    if section is None:
        return Fault(name, ln.loc, section, error="not in an LM section")
    if any(not (WORD_RE.match(w) or KV_RE.match(w)) for w in ln.text.split(" ")):
        return Fault(name, ln.loc, section, error="unreadable line")
    try:
        reaction, lm = param(ln.text, "reaction"), param(ln.text, "lm")
    except LineError as err:
        return Fault(name, ln.loc, section, error=str(err))
    error = None
    if reaction is None:
        error = "no reaction="
    elif reaction.lower() not in REACTIONS:
        error = f"reaction={reaction} is not a known reaction"
    elif lm is not None and not lm.isdigit():
        error = f"lm={lm} is not an LM index"
    return Fault(name, ln.loc, section, reaction.lower() if reaction else None,
                 int(lm) if lm is not None and lm.isdigit() else None, error)


def read_lock(path):
    values = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, _, value = line.partition("=")
            values[key.strip()] = value.strip()
    return values


class Report:
    def __init__(self, path):
        self.path = path
        self.lines = []
        self.counts = {"CLOSED": 0, "OPEN": 0, "UNKNOWN": 0, "INFO": 0}

    def add(self, verdict, item, got, want, line, section):
        where = f"{self.path}:{line}" if line else f"{self.path}: line absent"
        self.counts[verdict] += 1
        self.lines.append(
            f"{verdict} {item} got={got} want={want} ({where}; {section})")


def target_of(fault, lms):
    """Resolve the LM an LM-level reaction acts on. Returns (Lm or None,
    source text); None also when that LM's line is not readable."""
    if fault.lm is not None:
        lm, source = lms.get(fault.lm), f"lm={fault.lm}"
    else:
        lm, source = fault.section, "section"
    if lm is not None and lm.error:
        return None, f"{source}, LM{lm.index} unreadable: {lm.error}"
    return lm, source


def describe(fault, lms):
    if fault.reaction in SYSTEM_REACTIONS or fault.reaction in ("fusa", "none", "board"):
        return fault.reaction
    lm, source = target_of(fault, lms)
    name = lm.label() if lm else (f"LM{fault.lm}:undefined" if fault.lm is not None else "no-LM")
    return f"{fault.reaction}->{name}(from {source})"


def check_fault(rep, lms, item, fault, closing, section, dup):
    want = "|".join(closing)
    if fault.error:
        rep.add("UNKNOWN", item + dup, f"unreadable({fault.error})", want, fault.line, section)
        return
    got = describe(fault, lms)
    rep.add("CLOSED" if fault.reaction in closing else "OPEN", item + dup, got, want,
            fault.line, section)


def check_ap_wdog(rep, lms, item, fault, section, dup):
    want = f"lm_reset->{AP_LM_NAME}|sys_reset|sys_shutdown"
    if fault.error:
        rep.add("UNKNOWN", item + dup, f"unreadable({fault.error})", want, fault.line, section)
        return
    got = describe(fault, lms)
    if fault.reaction in SYSTEM_REACTIONS:
        verdict = "CLOSED"
    elif fault.reaction == "lm_reset":
        lm, _ = target_of(fault, lms)
        if lm is None:
            verdict = "UNKNOWN"
        else:
            verdict = "CLOSED" if lm.name == AP_LM_NAME else "OPEN"
    else:
        verdict = "OPEN"
    rep.add(verdict, item + dup, got, want, fault.line, section)


def evaluate(path, lms, faults, wdogs):
    rep = Report(path)
    by_name = {}
    for fault in faults:
        by_name.setdefault(fault.name, []).append(fault)

    def each(name):
        found = by_name.get(name, [])
        for i, fault in enumerate(found, 1):
            yield fault, (f"[{i}/{len(found)}]" if len(found) > 1 else "")

    for item, closing, section, _reason in M7_ITEMS + SYSTEM_ITEMS:
        if item not in by_name:
            rep.add("OPEN", item, "absent", "|".join(closing), None, section)
        for fault, dup in each(item):
            check_fault(rep, lms, item, fault, closing, section, dup)

    seenv = [lm for lm in sorted(lms.values(), key=lambda x: x.index) if lm.safe == SEENV]
    got = ",".join(lm.label() for lm in seenv) or "none"
    want = f"one-LM:{M7_LM_NAME}"
    unreadable = [lm for lm in sorted(lms.values(), key=lambda x: x.index) if lm.error]
    if unreadable:
        verdict = "UNKNOWN"
        got = "unreadable(" + ";".join(f"LM{lm.index}: {lm.error}" for lm in unreadable) + ")"
        seenv = unreadable
    elif len(seenv) == 1 and seenv[0].name == M7_LM_NAME:
        verdict = "CLOSED"
    else:
        verdict = "OPEN"
    line = ",".join(str(lm.line) for lm in seenv) or None
    rep.add(verdict, SEENV_ITEM[0], got, want, line, SEENV_ITEM[1])
    for lm in sorted(lms.values(), key=lambda x: x.index):
        safe = lm.safe if lm.safe_given else f"{lm.safe}(default)"
        rep.add("INFO", f"{lm.label()}.safe", safe, "-", lm.line, SEENV_ITEM[1])

    for item, section, _reason in AP_WDOG_ITEMS:
        if item not in by_name:
            rep.add("OPEN", item, "absent", f"lm_reset->{AP_LM_NAME}|sys_reset|sys_shutdown",
                    None, section)
        for fault, dup in each(item):
            check_ap_wdog(rep, lms, item, fault, section, dup)

    for n in range(1, 6):
        name = f"WDOG{n}"
        found = [w for w in wdogs if w.name == name and not w.error]
        if not found:
            rep.add("INFO", f"{name}.owner", "absent", "-", None, WDOG_OWNER_SECTION)
        for i, wdog in enumerate(found, 1):
            dup = f"[{i}/{len(found)}]" if len(found) > 1 else ""
            rep.add("INFO", f"{name}.owner{dup}", wdog.section.label(), "-", wdog.line,
                    WDOG_OWNER_SECTION)
    for wdog in wdogs:
        if wdog.error:
            rep.add("UNKNOWN", wdog.name, f"unreadable({wdog.error})", "-", wdog.line,
                    WDOG_OWNER_SECTION)
        elif not re.match(r"^WDOG[1-5]$", wdog.name):
            rep.add("INFO", f"{wdog.name}.owner", wdog.section.label(), "-", wdog.line,
                    WDOG_OWNER_SECTION)

    checked = {item for item, *_ in M7_ITEMS + SYSTEM_ITEMS + AP_WDOG_ITEMS}
    for fault in faults:
        if fault.name in checked:
            continue
        if fault.error:
            rep.add("UNKNOWN", fault.name, f"unreadable({fault.error})", "-", fault.line,
                    OTHER_FAULT_SECTION)
            continue
        listed = fault.section.label() if fault.section else "no-LM"
        rep.add("INFO", fault.name, f"{describe(fault, lms)}@{listed}", "-", fault.line,
                OTHER_FAULT_SECTION)
    return rep


def default_lock():
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.join(os.path.dirname(here), "system-manager", "sm.lock")


def main(argv):
    ap = argparse.ArgumentParser(
        prog="sm-fault-posture-check.py",
        description="Report the fault reactions, watchdog owners and safety types of "
        "an imx-sm board configuration against "
        "docs/system-manager-config/architecture.md (Fault reactions) and owner questions "
        "241, 242 and 272 (offline; report only when run by hand: "
        "scripts/sm-build.sh build runs it with --strict and stops on a nonzero exit).")
    ap.add_argument("config", help="the configtool .cfg file to read")
    ap.add_argument("--lock", help="sm.lock to read sm_commit and sm_config from "
                    "(default: system-manager/sm.lock in this repository)")
    ap.add_argument("--strict", action="store_true",
                    help="exit 1 when any item is OPEN or UNKNOWN")
    args = ap.parse_args(argv[1:])

    lock = {}
    lock_path = args.lock or default_lock()
    try:
        lock = read_lock(lock_path)
    except OSError as err:
        if args.lock:
            print(f"sm-fault-posture: {err}", file=sys.stderr)
            return 2
    try:
        lms, faults, wdogs = parse(expand(load(args.config, args.config)))
    except ConfigError as err:
        print(f"sm-fault-posture: {args.config}: {err}", file=sys.stderr)
        return 2
    if not lms:
        print(f"sm-fault-posture: {args.config}: no LMn line", file=sys.stderr)
        return 2

    rep = evaluate(args.config, lms, faults, wdogs)
    print(f"sm-fault-posture: {args.config} (sm_commit {lock.get('sm_commit', 'unknown')}, "
          f"config {lock.get('sm_config', 'unknown')})")
    for line in rep.lines:
        print(line)
    c = rep.counts
    print(f"SUMMARY sm-fault-posture: {c['CLOSED']} closed, {c['OPEN']} open, "
          f"{c['UNKNOWN']} unknown, {c['INFO']} info")
    if args.strict and (c["OPEN"] or c["UNKNOWN"]):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
