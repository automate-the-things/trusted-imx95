#!/usr/bin/env python3
"""Report the fault reactions, watchdog owners and safety types of a System
Manager board configuration against the fault-recovery survey (offline).

Usage: sm-fault-posture-check.py [--lock FILE] [--strict] CONFIG

Reads one imx-sm configtool file (for example the patched
configs/other/mx95frdm-pro.cfg) and prints, item by item, whether it stands
at the value docs/system-manager-config/fault-recovery-survey.md section 7
reads as the secure setting:

  CLOSED|OPEN|UNKNOWN|INFO <item> got=<value> want=<value> (<file>:<line>; fault-recovery-survey §<n>)

then a SUMMARY line. Report only: it writes nothing, fetches nothing and
does not follow `include` lines. Exit 0 in report mode; with --strict, exit 1
when any item is OPEN or UNKNOWN. Exit 2 on a usage error, a missing or
unreadable file, or a file with no LMn line.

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

SURVEY = "fault-recovery-survey"

# The items, one row each: (item, closing reactions, survey section, reason).
# The closing values are the survey's (fault-recovery-survey.md section 7 and
# the section 10 questions); an item the survey gives no closing value is
# INFO and is not listed here.
M7_ITEMS = (
    ("FAULT_M7_LOCKUP", SYSTEM_REACTIONS, "§7, §10 Q1",
     "an M7-only reaction leaves the A55 running with no tamper responder"),
    ("FAULT_M7_RESET", SYSTEM_REACTIONS, "§7, §10 Q1",
     "an M7-only reaction leaves the A55 running with no tamper responder"),
    ("FAULT_WDOG5", SYSTEM_REACTIONS, "§7, §10 Q1",
     "an M7-only reaction leaves the A55 running with no tamper responder"),
    ("FAULT_SW1", SYSTEM_REACTIONS, "§7, §10 Q1",
     "any reaction that targets only the M7 LM is rejected"),
)
SYSTEM_ITEMS = (
    ("FAULT_DRAM", ("sys_reset",), "§5.3, §7",
     "an LM-level reset cannot clean up a shared memory fault"),
    ("FAULT_MAIN_NOC", ("sys_reset",), "§5.3, §7",
     "an LM-level reset cannot clean up a shared bus fault"),
    ("FAULT_MEGA_NOC", ("sys_reset",), "§5.3, §7",
     "an LM-level reset cannot clean up a shared bus fault"),
    ("FAULT_CENTRAL_NOC", ("sys_reset",), "§5.3, §7",
     "an LM-level reset cannot clean up a shared bus fault"),
)
AP_WDOG_ITEMS = (
    ("FAULT_WDOG3", "§7, §10 Q2",
     "an A55 watchdog timeout resets the AP LM; the M7 keeps running"),
    ("FAULT_WDOG4", "§7, §10 Q2",
     "an A55 watchdog timeout resets the AP LM; the M7 keeps running"),
)
SEENV_ITEM = ("S-EENV", "§3, §7",
              "only the M7 receives and clears fusa faults")
WDOG_OWNER_SECTION = "§4"
OTHER_FAULT_SECTION = "§5.3"
M7_LM_NAME = "M7"
AP_LM_NAME = "AP"

FAULT_RE = re.compile(r"^(FAULT_[A-Z0-9_]+)(?:\s+(.*))?$")
WDOG_RE = re.compile(r"^WDOG([0-9]+)(?:\s+(.*))?$")
LM_RE = re.compile(r"^LM([0-9]+)(?:\s+(.*))?$")
DOM_RE = re.compile(r"^DOM([0-9]+)\b")
KV_RE = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)=("[^"]*"|[^\s"]+)$')
WORD_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


class Lm:
    def __init__(self, index, name, safe, safe_given, line):
        self.index = index
        self.name = name
        self.safe = safe
        self.safe_given = safe_given
        self.line = line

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


def strip_comment(text):
    """Drop a # comment, leaving # inside double quotes alone."""
    quoted = False
    for i, ch in enumerate(text):
        if ch == '"':
            quoted = not quoted
        elif ch == "#" and not quoted:
            return text[:i]
    return text


def logical_lines(raw):
    """Yield (first line number, text): comments dropped, backslash
    continuations joined, blank lines skipped."""
    buf = []
    start = 0
    for n, line in enumerate(raw.splitlines(), 1):
        text = strip_comment(line).rstrip()
        if not buf:
            start = n
        if text.endswith("\\"):
            buf.append(text[:-1])
            continue
        buf.append(text)
        joined = " ".join(part.strip() for part in buf).strip()
        buf = []
        if joined:
            yield start, joined
    if buf:
        joined = " ".join(part.strip() for part in buf).strip()
        if joined:
            yield start, joined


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


def parse(raw):
    """Return (lms by index, faults, wdogs)."""
    lms = {}
    faults = []
    wdogs = []
    section = None  # the current Lm, or None before any LMn / in a DOMn
    for n, text in logical_lines(raw):
        head = text.split(None, 1)[0]
        if head.endswith(":"):
            continue  # a macro definition, not a resource line
        m = LM_RE.match(text)
        if m:
            fields = split_fields(m.group(2))
            words, pairs = fields if fields else ([], {})
            safe = pairs.get("safe")
            lm = Lm(int(m.group(1)), pairs.get("name"),
                    (safe or DEFAULT_SAFE).lower(), safe is not None, n)
            lms[lm.index] = lm
            section = lm
            continue
        if DOM_RE.match(text):
            section = None
            continue
        if head.startswith("FAULT_"):
            m = FAULT_RE.match(text)
            fields = split_fields(m.group(2)) if m else None
            if not m or fields is None:
                faults.append(Fault(head, n, section, error="unreadable line"))
                continue
            words, pairs = fields
            reaction = pairs.get("reaction")
            lm = pairs.get("lm")
            error = None
            if reaction is None:
                error = "no reaction="
            elif reaction.lower() not in REACTIONS:
                error = f"reaction={reaction} is not a known reaction"
            elif lm is not None and not lm.isdigit():
                error = f"lm={lm} is not an LM index"
            elif set(pairs) - {"reaction", "lm"}:
                error = "unexpected key " + ",".join(sorted(set(pairs) - {"reaction", "lm"}))
            faults.append(Fault(m.group(1), n, section,
                                reaction.lower() if reaction else None,
                                int(lm) if lm is not None and lm.isdigit() else None,
                                error))
            continue
        if head.startswith("WDOG"):
            m = WDOG_RE.match(text)
            fields = split_fields(m.group(2)) if m else None
            if not m or fields is None or not fields[0]:
                wdogs.append(Wdog(head, n, section, error="unreadable line"))
            elif section is None:
                wdogs.append(Wdog(head, n, section, error="not in an LM section"))
            else:
                wdogs.append(Wdog(head, n, section))
    return lms, faults, wdogs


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
            f"{verdict} {item} got={got} want={want} ({where}; {SURVEY} {section})")


def target_of(fault, lms):
    """Resolve the LM an LM-level reaction acts on. Returns (Lm or None,
    source text)."""
    if fault.lm is not None:
        return lms.get(fault.lm), f"lm={fault.lm}"
    return fault.section, "section"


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
    if len(seenv) == 1 and seenv[0].name == M7_LM_NAME:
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
        "docs/system-manager-config/fault-recovery-survey.md (report only, offline).")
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
        with open(args.config, encoding="utf-8") as fh:
            raw = fh.read()
    except (OSError, UnicodeDecodeError) as err:
        print(f"sm-fault-posture: {err}", file=sys.stderr)
        return 2
    lms, faults, wdogs = parse(raw)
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
