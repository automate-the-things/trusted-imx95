#!/usr/bin/env python3
"""Decode the EdgeLock enclave (ELE) event words in a captured U-Boot
`ahab_status` console log.

Offline and read only: the tool reads a console capture, it never talks to a
board. See docs/boot-container/ele-events.md.

Exit status: 0 decoded; 1 a check asked for with --expect-none or --strict
failed, or U-Boot reported a get-events error; 2 the input could not be read
or holds no complete `ahab_status` output.

--check-source compares the code tables (scripts/ele-event-codes.txt) with
U-Boot's ele_ahab.c at the pinned commit: 0 equal, 1 different, 2 unreadable.
"""

import argparse
import difflib
import hashlib
import os
import tarfile
import re
import sys

# The code tables are data, in scripts/ele-event-codes.txt, copied from NXP's
# U-Boot fork at the commit boot-container/inputs.lock pins (uboot_commit);
# its "source" lines name the commit. load_codes() fills the dicts below from
# it; --check-source diffs it with ele_ahab.c at the pin (make
# ele-event-codes-check). The stage names and the groups below are this
# project's reading (docs/boot-container/ele-events.md, "Output"), not
# U-Boot's, so they stay here.
CODES_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                          "ele-event-codes.txt")
CODE_TABLES = ("ipc", "status", "cmd", "ind", "lifecycle")
SOURCE_KEYS = ("repo", "branch", "commit", "file")
TABLE_SOURCE = {}

# Bits 31..24: the messaging unit the request came through (table ipc).
MU = {}

# Bits 23..16: the command that produced the event (table cmd).
COMMANDS = {}

# The boot stage a command stands for (docs/boot-container/ele-events.md,
# "Output", the Command bullet).
STAGES = {
    0x02: "enclave firmware",
    0x87: "container header",
    0x88: "image",
    0x89: "release",
}

# Bits 15..8: the indication, why the command failed (table ind).
INDICATIONS = {}

# Secure boot groups of the indications (docs/boot-container/ele-events.md,
# "Output", the Indication group bullet). A known code in none of these
# groups is "other".
GROUPS = {
    "signature-key": (0xF0, 0xF9, 0xFA, 0xFC, 0xEF, 0xD0),
    "content": (0xF1, 0xF7, 0xFB, 0xC3, 0xC4, 0xC5, 0xC6, 0xE0, 0xB9),
    "rollback": (0xF8, 0xCE, 0xFE),
    "policy": (0xF2, 0xF3, 0xFD, 0xCD, 0xEE, 0xBB),
}

# Bits 7..0: the status (table status).
STATUS = {}

# The i.MX 95 life-cycle encoding (the CONFIG_IMX95 branch of
# display_life_cycle). U-Boot masks the fuse word with 0x3ff before printing,
# which hides 0x400 (bricked); this tool masks with 0x7ff so that a value
# carrying bit 10 is still decoded.
LIFECYCLE_MASK = 0x7FF
LIFECYCLES = {}

TABLE_DICTS = {"ipc": MU, "status": STATUS, "cmd": COMMANDS, "ind": INDICATIONS,
               "lifecycle": LIFECYCLES}

# U-Boot asks the enclave for at most this many events (AHAB_MAX_EVENTS).
MAX_EVENTS = 8

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
LIFECYCLE_RE = re.compile(r"Lifecycle:\s*0x([0-9A-Fa-f]{1,8})\b")
EVENT_RE = re.compile(r"^\s*0x([0-9A-Fa-f]{8})\s*$")
NO_EVENTS_RE = re.compile(r"No Events Found!")
ERROR_RE = re.compile(r"Get ELE EVENTS error\s*(-?\d+)")
PROMPT_RE = re.compile(r"^\s*(=>|u-boot=>)")


class InputError(Exception):
    pass


def read_text(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError as err:
        raise InputError(f"log: {err}") from err
    if not text.strip():
        raise InputError(f"log: {path} is empty")
    return [ANSI.sub("", line).rstrip("\r") for line in text.splitlines()]


def parse_hex(token, what):
    try:
        value = int(token, 16)
    except ValueError:
        raise InputError(f"{what}: '{token}' is not a hex number") from None
    if not 0 <= value <= 0xFFFFFFFF:
        raise InputError(f"{what}: '{token}' is not a 32-bit value")
    return value


def read_words(lifecycle, words, stdin):
    """Build one run from a life-cycle value and event words given directly.

    A word '-' reads whitespace-separated words from standard input. A
    life cycle '-' reads everything from standard input: the first token is
    the life-cycle value, the rest are event words.
    """
    if lifecycle == "-" and "-" in words:
        raise InputError("standard input given twice")
    tokens = []
    if lifecycle == "-":
        tokens = stdin.read().split()
        if not tokens:
            raise InputError("life cycle: standard input is empty")
        lifecycle = tokens.pop(0)
    for word in words:
        if word == "-":
            tokens.extend(stdin.read().split())
        else:
            tokens.append(word)
    events = [parse_hex(token, "event word") for token in tokens]
    return {"lifecycle": parse_hex(lifecycle, "life cycle"), "events": events,
            "empty": not events, "error": None, "closed": True,
            "source": "no event words given"}


def read_lock_value(path, key):
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.startswith(key + "="):
                    return line.split("=", 1)[1].strip()
    except OSError:
        return None
    return None


def read_lock_commit(path):
    return read_lock_value(path, "uboot_commit")


def parse_codes(path):
    """Read a code-table file: (source dict, [(table, code, name), ...]).

    Fails closed (InputError) on an unknown table, a bad code, a repeated
    code in a table, a missing source key or a table with no rows.
    """
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as err:
        raise InputError(f"codes: {err}") from err
    source, rows, seen = {}, [], set()
    for number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 2)
        if len(parts) < 3:
            raise InputError(f"codes: {path}:{number}: expected 3 fields")
        kind, first, rest = parts
        if kind == "source":
            if first not in SOURCE_KEYS or first in source:
                raise InputError(f"codes: {path}:{number}: bad source key '{first}'")
            source[first] = rest
            continue
        if kind not in CODE_TABLES:
            raise InputError(f"codes: {path}:{number}: unknown table '{kind}'")
        if not re.fullmatch(r"0x[0-9A-Fa-f]{1,8}", first):
            raise InputError(f"codes: {path}:{number}: '{first}' is not a hex code")
        code = int(first, 16)
        if (kind, code) in seen:
            raise InputError(f"codes: {path}:{number}: {kind} {first} repeated")
        seen.add((kind, code))
        rows.append((kind, code, rest))
    missing = [k for k in SOURCE_KEYS if k not in source]
    if missing:
        raise InputError(f"codes: {path}: source {', '.join(missing)} missing")
    empty = [t for t in CODE_TABLES if not any(r[0] == t for r in rows)]
    if empty:
        raise InputError(f"codes: {path}: no rows for {', '.join(empty)}")
    return source, rows


def load_codes(path):
    """Fill TABLE_SOURCE and the code dicts from a code-table file."""
    source, rows = parse_codes(path)
    TABLE_SOURCE.clear()
    TABLE_SOURCE.update(source)
    for table in TABLE_DICTS.values():
        table.clear()
    for kind, code, name in rows:
        TABLE_DICTS[kind][code] = name
    return source, rows


STR_ARRAY_RE = re.compile(r"static\s+char\s*\*\s*ele_(ipc|status|cmd|ind)_str\[\]\s*=\s*\{(.*?)\};",
                          re.S)
STR_ENTRY_RE = re.compile(r'"(?:IPC|STA|CMD|IND) = (.+?) \((0x[0-9A-Fa-f]+)\)\\n"')
STR_INVALID_RE = re.compile(r'"(?:IPC|STA|CMD|IND) = INVALID\\n"')
LC_CASE_RE = re.compile(r'case\s+(0x[0-9A-Fa-f]+)\s*:\s*printf\("(.*?)\\n\\n"\);')


def parse_uboot_tables(text):
    """Parse the code tables out of U-Boot's ele_ahab.c text, in source order.

    Fails closed (InputError) when an array or the CONFIG_IMX95 branch of
    display_life_cycle is missing, or an entry is not in the expected form.
    """
    rows = []
    arrays = {m.group(1): m.group(2) for m in STR_ARRAY_RE.finditer(text)}
    for kind in ("ipc", "status", "cmd", "ind"):
        if kind not in arrays:
            raise InputError(f"source: no ele_{kind}_str array")
        for item in re.findall(r'"[^"]*"|NULL', arrays[kind]):
            if item == "NULL" or STR_INVALID_RE.fullmatch(item):
                continue
            m = STR_ENTRY_RE.fullmatch(item)
            if not m:
                raise InputError(f"source: ele_{kind}_str entry {item} not understood")
            rows.append((kind, int(m.group(2), 16), m.group(1)))
    lines = text.splitlines()
    start = next((i for i, l in enumerate(lines)
                  if l.startswith("#if") and "CONFIG_IMX95" in l), None)
    if start is None:
        raise InputError("source: no #if ... CONFIG_IMX95 branch")
    func = next((i for i in range(start, len(lines))
                 if re.match(r"static void display_life_cycle\(", lines[i])), None)
    if func is None:
        raise InputError("source: no display_life_cycle after the CONFIG_IMX95 #if")
    end = next((i for i in range(func + 1, len(lines)) if lines[i] == "}"), None)
    if end is None or any(lines[i].startswith(("#else", "#elif", "#endif"))
                          for i in range(start + 1, func)):
        raise InputError("source: the CONFIG_IMX95 display_life_cycle is not where expected")
    body = "\n".join(lines[func:end])
    cases = LC_CASE_RE.findall(body)
    if not cases or len(cases) != len(re.findall(r"\bcase\b", body)):
        raise InputError("source: display_life_cycle cases not understood")
    rows.extend(("lifecycle", int(code, 16), name) for code, name in cases)
    return rows


def read_uboot_source(path, member, lock):
    """ele_ahab.c text from a file, a U-Boot tree or the pinned .tar.gz.

    An archive must have the SHA-256 the lock pins (uboot_archive_sha256).
    """
    if os.path.isdir(path):
        path = os.path.join(path, member)
    elif path.endswith((".tar.gz", ".tgz")):
        want = read_lock_value(lock, "uboot_archive_sha256")
        if not want:
            raise InputError(f"source: no uboot_archive_sha256 in {lock}")
        digest = hashlib.sha256()
        try:
            with open(path, "rb") as fh:
                for block in iter(lambda: fh.read(1 << 20), b""):
                    digest.update(block)
        except OSError as err:
            raise InputError(f"source: {err}") from err
        if digest.hexdigest() != want:
            raise InputError(f"source: {path} SHA-256 {digest.hexdigest()} is not "
                             f"the pinned {want}")
        try:
            with tarfile.open(path, "r:gz") as tar:
                for info in tar:
                    if info.isfile() and info.name.split("/", 1)[-1] == member:
                        return tar.extractfile(info).read().decode("utf-8", "replace")
        except (OSError, tarfile.TarError) as err:
            raise InputError(f"source: {path}: {err}") from err
        raise InputError(f"source: {path} holds no {member}")
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            return fh.read()
    except OSError as err:
        raise InputError(f"source: {err}") from err


def check_source(codes_path, source_path, lock):
    """Diff the code-table file with ele_ahab.c; 0 equal, 1 different."""
    source, rows = parse_codes(codes_path)
    pinned = read_lock_commit(lock)
    if pinned != source["commit"]:
        # The archive is the lock's, not the table's: a diff against it would
        # mislead, so stop before reading it.
        print(f"SUMMARY ele-event-codes: FAIL; source commit {source['commit']} "
              f"is not the lock's uboot_commit {pinned}")
        return 1
    problems = []
    found = parse_uboot_tables(read_uboot_source(source_path, source["file"], lock))
    have = [f"{k} 0x{c:X} {n}" for k, c, n in rows]
    want = [f"{k} 0x{c:X} {n}" for k, c, n in found]
    diff = list(difflib.unified_diff(want, have, "ele_ahab.c", codes_path, lineterm="", n=0))
    for line in diff:
        print(f"DIFF {line}")
    if diff:
        problems.append(f"{codes_path} differs from {source['file']} "
                        f"({sum(1 for d in diff if d[:1] in '+-' and d[:3] not in ('+++', '---'))} lines)")
    if problems:
        print("SUMMARY ele-event-codes: FAIL; " + "; ".join(problems))
        return 1
    print(f"SUMMARY ele-event-codes: OK; {len(rows)} codes equal {source['file']} "
          f"at {source['commit'][:12]}")
    return 0


def parse_runs(lines):
    """Split the log into `ahab_status` runs, each starting at a Lifecycle line."""
    runs = []
    run = None
    for line in lines:
        m = LIFECYCLE_RE.search(line)
        if m:
            run = {"lifecycle": int(m.group(1), 16), "events": [],
                   "empty": False, "error": None, "closed": False}
            runs.append(run)
            continue
        if run is None or run["closed"]:
            continue
        if PROMPT_RE.match(line):
            run["closed"] = True
            continue
        if NO_EVENTS_RE.search(line):
            run["empty"] = True
            continue
        m = ERROR_RE.search(line)
        if m:
            run["error"] = int(m.group(1))
            continue
        m = EVENT_RE.match(line)
        if m:
            run["events"].append(int(m.group(1), 16))
    return runs


def group_of(ind):
    for name, codes in GROUPS.items():
        if ind in codes:
            return name
    return "other" if ind in INDICATIONS else "unknown"


def name_or_raw(table, code):
    name = table.get(code)
    return name if name else f"UNKNOWN(0x{code:02X})"


def decode_event(word):
    mu = (word >> 24) & 0xFF
    cmd = (word >> 16) & 0xFF
    ind = (word >> 8) & 0xFF
    sta = word & 0xFF
    unknown = []
    for field, table, code in (("mu", MU, mu), ("cmd", COMMANDS, cmd),
                               ("ind", INDICATIONS, ind), ("status", STATUS, sta)):
        if code not in table:
            unknown.append(f"{field}=0x{code:02X}")
    cmd_text = name_or_raw(COMMANDS, cmd)
    if cmd in STAGES:
        cmd_text += f" ({STAGES[cmd]})"
    group = group_of(ind)
    text = (f"0x{word:08X} mu=0x{mu:02X} {name_or_raw(MU, mu)}"
            f" | cmd=0x{cmd:02X} {cmd_text}"
            f" | ind=0x{ind:02X} {name_or_raw(INDICATIONS, ind)} [{group}]"
            f" | status=0x{sta:02X} {name_or_raw(STATUS, sta)}")
    return text, group, unknown


def decode_lifecycle(raw):
    value = raw & LIFECYCLE_MASK
    name = LIFECYCLES.get(value)
    if name:
        return value, name, True
    return value, f"UNKNOWN(0x{value:03X})", False


def main(argv):
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(
        prog="ele-event-decode.py",
        description="Decode EdgeLock enclave event words and a life-cycle value: "
        "from a captured U-Boot 'ahab_status' console log (--log), or given as "
        "arguments or on standard input (--lifecycle). Offline and read only.")
    parser.add_argument("--log",
                        help="a console capture holding 'ahab_status' output")
    parser.add_argument("--lifecycle", metavar="VALUE",
                        help="the life-cycle value (hex); the event words follow as "
                        "arguments, or '-' reads them from standard input")
    parser.add_argument("words", nargs="*", metavar="WORD",
                        help="event words (hex), with --lifecycle; '-' reads "
                        "whitespace-separated words from standard input")
    parser.add_argument("--lock",
                        default=os.path.join(here, "..", "boot-container", "inputs.lock"),
                        help="lock file whose uboot_commit the tables must match "
                        "(default: boot-container/inputs.lock)")
    parser.add_argument("--check-source", metavar="PATH",
                        help="diff the code tables with U-Boot's ele_ahab.c: the "
                        "file, a U-Boot tree, or the pinned .tar.gz (SHA-256 "
                        "checked against --lock); no decoding")
    parser.add_argument("--lock-value", metavar="KEY",
                        help="print the value of KEY in --lock as the decoder "
                        "reads it (surrounding blanks and a CR stripped) and "
                        "exit; exit 2 when the key is missing or empty. make "
                        "ele-event-codes-check reads its pins with it")
    parser.add_argument("--expect-none", action="store_true",
                        help="fail unless the last run reports no events")
    parser.add_argument("--strict", action="store_true",
                        help="fail on any event and on any code the tables do not know")
    args = parser.parse_args(argv)

    if args.lock_value is not None:
        if (args.check_source is not None or args.log is not None
                or args.lifecycle is not None or args.words
                or args.expect_none or args.strict):
            print("ele-event-decode: --lock-value takes only --lock", file=sys.stderr)
            return 2
        if not re.fullmatch(r"[A-Za-z0-9_]+", args.lock_value):
            print(f"ele-event-decode: --lock-value {args.lock_value!r} is not a "
                  "lock key (letters, digits, '_')", file=sys.stderr)
            return 2
        value = read_lock_value(args.lock, args.lock_value)
        if not value:
            print(f"ele-event-decode: no {args.lock_value} value in {args.lock} "
                  "(missing, empty or unreadable)", file=sys.stderr)
            return 2
        print(value)
        return 0

    if args.check_source is not None:
        if args.log is not None or args.lifecycle is not None or args.words:
            print("ele-event-decode: --check-source takes no log, life cycle or words",
                  file=sys.stderr)
            return 2
        try:
            return check_source(CODES_FILE, args.check_source, args.lock)
        except InputError as err:
            print(f"ele-event-decode: {err}", file=sys.stderr)
            return 2
    try:
        load_codes(CODES_FILE)
    except InputError as err:
        print(f"ele-event-decode: {err}", file=sys.stderr)
        return 2

    if (args.log is None) == (args.lifecycle is None):
        print("ele-event-decode: give either --log or --lifecycle", file=sys.stderr)
        return 2
    if args.log is not None and args.words:
        print("ele-event-decode: event words go with --lifecycle, not --log",
              file=sys.stderr)
        return 2

    lines = None
    if args.log is not None:
        try:
            lines = read_text(args.log)
        except InputError as err:
            print(f"ele-event-decode: {err}", file=sys.stderr)
            return 2
    else:
        try:
            given = read_words(args.lifecycle, args.words, sys.stdin)
        except InputError as err:
            print(f"ele-event-decode: {err}", file=sys.stderr)
            return 2

    drift = None
    pinned = read_lock_commit(args.lock)
    if pinned is None:
        print(f"WARN tables: cannot read uboot_commit from {args.lock}")
    elif pinned != TABLE_SOURCE["commit"]:
        drift = (f"tables taken from U-Boot {TABLE_SOURCE['commit'][:12]}, "
                 f"the lock pins {pinned[:12]}")
        print(f"WARN tables: taken from U-Boot {TABLE_SOURCE['commit'][:12]}, "
              f"the lock pins {pinned[:12]}; check the tables against it")

    runs = parse_runs(lines) if lines is not None else [given]
    if not runs:
        print("ele-event-decode: no 'ahab_status' output (no Lifecycle line) in the log",
              file=sys.stderr)
        return 2

    failures = []
    unknown_all = []
    for number, run in enumerate(runs, 1):
        value, name, known = decode_lifecycle(run["lifecycle"])
        print(f"LIFECYCLE run {number}: raw=0x{run['lifecycle']:08X} "
              f"value=0x{value:03X} {name}")
        if not known:
            unknown_all.append(f"run {number} lifecycle=0x{value:03X}")
            if value == 0:
                print(f"NOTE run {number}: U-Boot masks the life cycle with 0x3ff; "
                      "a printed 0 can hide 0x400 (BRICKED)")
        if run["error"] is not None:
            print(f"ERROR run {number}: U-Boot reported get-events error {run['error']}")
        elif run["empty"] and not run["events"]:
            why = (run["source"] if "source" in run
                   else "U-Boot printed 'No Events Found!'")
            print(f"EVENTS run {number}: none ({why})")
        elif run["events"]:
            for index, word in enumerate(run["events"], 1):
                text, _, unknown = decode_event(word)
                print(f"EVENT run {number} #{index}: {text}")
                unknown_all.extend(f"run {number} #{index} {u}" for u in unknown)
            if len(run["events"]) > MAX_EVENTS:
                print(f"NOTE run {number}: {len(run['events'])} event words, more than "
                      f"U-Boot's {MAX_EVENTS}; the capture may mix output")
        else:
            print(f"INCOMPLETE run {number}: no event words, no 'No Events Found!' "
                  "and no error line")

    # The enclave keeps events since the last power cycle, so the last run is
    # the full picture; the verdict is taken from it.
    last = runs[-1]
    if last["error"] is not None:
        failures.append(f"get-events error {last['error']}")
    elif not last["events"] and not last["empty"]:
        print(f"SUMMARY ele-event-decode: INCOMPLETE; run {len(runs)} of {len(runs)} "
              "has no events section", file=sys.stdout)
        return 2
    if args.expect_none and last["events"]:
        failures.append(f"{len(last['events'])} event(s) where none were expected")
    if args.strict and last["events"]:
        failures.append(f"{len(last['events'])} event(s) under --strict")
    if args.strict and drift:
        failures.append(drift)
    if args.strict and unknown_all:
        failures.append("unknown codes: " + ", ".join(unknown_all))

    _, lc_name, _ = decode_lifecycle(last["lifecycle"])
    if last["error"] is not None:
        events = "error"
    elif last["events"]:
        events = str(len(last["events"]))
    else:
        events = "none"
    line = (f"SUMMARY ele-event-decode: {'FAIL' if failures else 'OK'}; "
            f"runs={len(runs)}; lifecycle={lc_name}; events={events}; "
            f"unknown={len(unknown_all)}")
    if failures:
        line += "; " + "; ".join(failures)
    print(line)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
