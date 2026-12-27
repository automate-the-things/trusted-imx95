#!/usr/bin/env python3
"""tamper-event-vectors-check.py NOTE [--header H] [--source C]

An independent oracle for the tamper-event record contract of the A55 tamper
response design note, written from the note's text alone. It reads the note's
tables (Fields, Event codes, Validation order and rejections, Test vectors and
the state machine's transition table), recomputes with zlib the CRC-32 of each
test vector that is not rejected on its size, classifies every vector by the
note's check order, and compares the result, the state after and the last
sequence with what the note says. Given
the parser's header (--header) and source (--source), it also compares their
constants and reject-name strings with the note's tables.

Every path is an argument; there are no defaults.

Output: one line per check, "OK|FAIL|INFO <check> (<note heading:line> or
<file:line>)", then "SUMMARY tamper-event-vectors: <n> ok, <f> fail, <i> info".
Exit 0 when nothing fails, 1 on any FAIL, 2 on a usage error or an unreadable
file. It reads only: it writes nothing and fetches nothing.
"""
import argparse
import os
import re
import sys
import zlib

H_CONTRACT = "The tamper-event message contract"
H_FIELDS = "Fields"
H_CODES = "Event codes"
H_ORDER = "Validation order and rejections"
H_VECTORS = "Test vectors"
H_STATES = "The service's state machine"

FIELD_NAMES = ("magic", "version", "length", "event code", "source", "flags",
               "sequence", "reserved", "crc32")
# One oracle rule per reject name of the note's Validation order table; the
# classification applies them in the order that table gives.
RULES = ("short", "bad-magic", "bad-version", "long", "bad-length", "bad-crc",
         "bad-source", "source-code-mismatch", "bad-reserved", "bad-sequence",
         "replay")
UNKNOWN_ROW = "unknown code"


class Report:
    def __init__(self):
        self.n = {"OK": 0, "FAIL": 0, "INFO": 0}

    def add(self, kind, check, where):
        self.n[kind] += 1
        print(f"{kind} {check} ({where})")

    def ok(self, check, where):
        self.add("OK", check, where)

    def fail(self, check, where):
        self.add("FAIL", check, where)

    def info(self, check, where):
        self.add("INFO", check, where)

    def check(self, cond, ok_text, fail_text, where):
        if cond:
            self.ok(ok_text, where)
        else:
            self.fail(fail_text, where)
        return cond

    def summary(self):
        n = self.n
        print(f"SUMMARY tamper-event-vectors: {n['OK']} ok, {n['FAIL']} fail, {n['INFO']} info")
        return 1 if n["FAIL"] else 0


def cells(line):
    s = line.strip()
    if s.startswith("|"):
        s = s[1:]
    if s.endswith("|"):
        s = s[:-1]
    return [c.strip() for c in s.split("|")]


def hexbytes(cell):
    toks = cell.replace("`", " ").split()
    if not toks or not all(re.fullmatch(r"[0-9a-fA-F]{2}", t) for t in toks):
        return None
    return bytes(int(t, 16) for t in toks)


def hexvals(text):
    return [int(v, 16) for v in re.findall(r"0x([0-9a-fA-F]+)", text)]


class Note:
    def __init__(self, text):
        self.lines = text.splitlines()

    def section(self, title, within=None):
        """(heading index, end index) of the heading titled exactly so."""
        lo, hi = within if within else (0, len(self.lines))
        for i in range(lo, hi):
            m = re.match(r"^(#+) (.*?)\s*$", self.lines[i])
            if m and m.group(2) == title:
                level, end = len(m.group(1)), hi
                for j in range(i + 1, hi):
                    m2 = re.match(r"^(#+) ", self.lines[j])
                    if m2 and len(m2.group(1)) <= level:
                        end = j
                        break
                return (i, end)
        return None

    def text(self, lo, hi):
        return " ".join(self.lines[lo:hi])

    def tables(self, span):
        """Each table in the span: (first line index, [(line number, cells)])."""
        out, cur = [], None
        for i in range(span[0] + 1, span[1]):
            if self.lines[i].lstrip().startswith("|"):
                if cur is None:
                    cur = (i, [])
                    out.append(cur)
                cur[1].append((i + 1, cells(self.lines[i])))
            else:
                cur = None
        return out


def find_table(note, r, span, heading, first_cols):
    """The table under heading whose header starts with first_cols: (index,
    header line number, rows), rows being (line number, cells) of the data."""
    want = [c.lower() for c in first_cols]
    for idx, rows in note.tables(span):
        head = [c.lower() for c in rows[0][1]]
        if head[:len(want)] != want:
            continue
        if len(rows) < 2 or not all(re.fullmatch(r":?-+:?", c) for c in rows[1][1]):
            r.fail(f"{heading}: table has no separator row", f"{heading}:{rows[0][0]}")
            return None
        good = []
        for ln, c in rows[2:]:
            if len(c) != len(head):
                r.fail(f"{heading}: row has {len(c)} cells, the header {len(head)}", f"{heading}:{ln}")
            else:
                good.append((ln, c))
        return idx, rows[0][0], good
    r.fail(f"{heading}: no table with columns {' | '.join(first_cols)}", f"{heading}:{span[0] + 1}")
    return None


def need_section(note, r, title, within, parent):
    s = note.section(title, within)
    if s is None:
        where = f"{parent}:{within[0] + 1}" if within else "note"
        r.fail(f"section '{title}' is missing", where)
    return s


class Oracle:
    """The contract as the note's text gives it."""

    def __init__(self):
        self.fields = {}
        self.size = self.min_len = self.version = None
        self.magic = None
        self.crc_span = None
        self.sources = set()
        self.mismatch = None
        self.order = []
        self.codes = {}
        self.states = []
        self.trans = {}

    def get(self, buf, name):
        off, size = self.fields[name][:2]
        return int.from_bytes(bytes(buf[off:off + size]), "little")

    def crc_ok(self, buf):
        a, b = self.crc_span
        if len(buf) < self.fields["crc32"][0] + 4:
            return False
        return zlib.crc32(bytes(buf[a:b + 1])) == self.get(buf, "crc32")

    def classify(self, buf, last):
        """The first reject name in the note's order, or None (accepted)."""
        for name in self.order:
            if name == "short":
                bad = len(buf) < self.min_len
            elif name == "bad-magic":
                off, size = self.fields["magic"][:2]
                bad = bytes(buf[off:off + size]) != self.magic
            elif name == "bad-version":
                if self.get(buf, "version") != self.version:
                    return name
                # The version-1 size test runs right after the version check.
                if len(buf) < self.size:
                    return "short"
                bad = False
                if len(buf) > self.size:
                    return "long"
            elif name == "long":
                bad = self.get(buf, "version") == self.version and len(buf) > self.size
            elif name == "bad-length":
                bad = self.get(buf, "length") != self.size
            elif name == "bad-crc":
                bad = not self.crc_ok(buf)
            elif name == "bad-source":
                bad = self.get(buf, "source") not in self.sources
            elif name == "source-code-mismatch":
                src, code = self.mismatch
                bad = self.get(buf, "source") == src and self.get(buf, "event code") != code
            elif name == "bad-reserved":
                bad = self.get(buf, "flags") != 0 or self.get(buf, "reserved") != 0
            elif name == "bad-sequence":
                bad = self.get(buf, "sequence") == 0
            elif name == "replay":
                bad = self.get(buf, "sequence") <= last
            else:
                continue
            if bad:
                return name
        return None

    def step(self, state, last, buf):
        """(result, state after, last after) of one delivery."""
        res = self.classify(buf, last)
        if res is not None:
            return res, state, last
        name = self.codes.get(self.get(buf, "event code"), UNKNOWN_ROW)
        nxt = self.trans.get(name, {}).get(state)
        return None, nxt, self.get(buf, "sequence")


def parse_fields(note, r, o, span, contract):
    t = find_table(note, r, span, H_FIELDS, ["Offset", "Size", "Field"])
    m = re.search(r"Version 1 is (\d+) bytes", note.text(*contract))
    if m:
        o.size = int(m.group(1))
    else:
        r.fail("contract: no 'Version 1 is <n> bytes' sentence", f"{H_CONTRACT}:{contract[0] + 1}")
    if t is None:
        return False
    rows = []
    for ln, c in t[2]:
        if not (c[0].isdigit() and c[1].isdigit()):
            r.fail(f"Fields: row unreadable: '{c[2]}'", f"{H_FIELDS}:{ln}")
            continue
        rows.append((int(c[0]), int(c[1]), c[2], c[3] if len(c) > 3 else "", ln))
        o.fields[c[2]] = rows[-1][:2] + rows[-1][3:]
    missing = [f for f in FIELD_NAMES if f not in o.fields]
    if missing:
        r.fail(f"Fields: no row for {', '.join(missing)}", f"{H_FIELDS}:{t[1]}")
        return False
    at, gaps = 0, []
    for off, size, name, _, ln in sorted(rows):
        if off != at:
            gaps.append(f"{name} at offset {off}, expected {at} (line {ln})")
        at = off + size
    where = f"{H_FIELDS}:{t[1]}"
    if gaps:
        r.fail("Fields: not contiguous from offset 0: " + "; ".join(gaps), where)
    elif o.size is not None:
        r.check(at == o.size, f"Fields: {len(rows)} fields contiguous from offset 0, {at} bytes, the record length",
                f"Fields: {len(rows)} fields end at {at}, the record length is {o.size}", where)
    ok = not gaps and o.size is not None
    # The values the oracle takes from the table.
    mv = o.fields["magic"]
    o.magic = hexbytes(re.findall(r"`([^`]*)`", mv[2])[0]) if "`" in mv[2] else None
    if o.magic is None or len(o.magic) != mv[1]:
        r.fail("Fields: magic value unreadable", f"{H_FIELDS}:{mv[3]}")
        ok = False
    for name in ("version", "length"):
        vals = hexvals(o.fields[name][2])
        if not vals:
            r.fail(f"Fields: {name} value unreadable", f"{H_FIELDS}:{o.fields[name][3]}")
            ok = False
        elif name == "version":
            o.version = vals[0]
        elif o.size is not None:
            r.check(vals[0] == o.size, f"Fields: the length value 0x{vals[0]:04x} is the record length",
                    f"Fields: the length value 0x{vals[0]:04x} is not the record length {o.size}",
                    f"{H_FIELDS}:{o.fields[name][3]}")
    o.sources = set(hexvals(o.fields["source"][2]))
    if not o.sources:
        r.fail("Fields: source values unreadable", f"{H_FIELDS}:{o.fields['source'][3]}")
        ok = False
    cv, cln = o.fields["crc32"][2], o.fields["crc32"][3]
    m = re.search(r"bytes (\d+) to (\d+)", cv)
    rule = "0xedb88320" in cv and "0xffffffff" in cv and "reflected" in cv
    if not m:
        r.fail("Fields: the CRC's byte range unreadable", f"{H_FIELDS}:{cln}")
        return False
    o.crc_span = (int(m.group(1)), int(m.group(2)))
    r.check(rule and o.crc_span == (0, o.fields["crc32"][0] - 1),
            f"Fields: CRC-32 is the reflected 0xedb88320 rule zlib computes, over bytes 0 to {o.crc_span[1]}",
            f"Fields: CRC rule or range ({o.crc_span[0]} to {o.crc_span[1]}) is not the zlib CRC-32 of the bytes before it",
            f"{H_FIELDS}:{cln}")
    return ok


def parse_codes(note, r, o, span):
    t = find_table(note, r, span, H_CODES, ["Code", "Name"])
    if t is None:
        return False
    for ln, c in t[2]:
        v = hexvals(c[0])
        if len(v) != 1 or not re.fullmatch(r"[A-Z_]+", c[1]):
            r.fail(f"Event codes: row unreadable: '{c[0]} | {c[1]}'", f"{H_CODES}:{ln}")
            continue
        o.codes[v[0]] = c[1]
    return bool(o.codes)


def parse_order(note, r, o, span):
    t = find_table(note, r, span, H_ORDER, ["Order", "Reject", "Condition"])
    if t is None:
        return False
    nums, ok = [], True
    for ln, c in t[2]:
        if not c[0].isdigit():
            r.fail(f"Validation order: row unreadable: '{c[0]}'", f"{H_ORDER}:{ln}")
            ok = False
            continue
        nums.append(int(c[0]))
        o.order.append(c[1])
        if c[1] == "short":
            m = re.search(r"fewer than (\d+) bytes, or, for version 1, fewer than (\d+)", c[2])
            if m:
                o.min_len = int(m.group(1))
                r.check(int(m.group(2)) == o.size, f"Validation order: short is below {o.min_len} bytes, or below {m.group(2)} for version 1",
                        f"Validation order: short's version-1 size {m.group(2)} is not the record length {o.size}", f"{H_ORDER}:{ln}")
            else:
                r.fail("Validation order: short's condition unreadable", f"{H_ORDER}:{ln}")
                ok = False
        if c[1] == "source-code-mismatch":
            m = re.search(r"source `?0x([0-9a-fA-F]+)`? with a code other than `?0x([0-9a-fA-F]+)", c[2])
            if m:
                o.mismatch = (int(m.group(1), 16), int(m.group(2), 16))
            else:
                r.fail("Validation order: source-code-mismatch's condition unreadable", f"{H_ORDER}:{ln}")
                ok = False
    where = f"{H_ORDER}:{t[1]}"
    r.check(nums == list(range(1, len(nums) + 1)), f"Validation order: {len(nums)} checks numbered 1 to {len(nums)}",
            f"Validation order: checks numbered {nums}, not 1 to {len(nums)}", where)
    unknown = [n for n in o.order if n not in RULES]
    absent = [n for n in RULES if n not in o.order]
    dup = sorted({n for n in o.order if o.order.count(n) > 1})
    r.check(not unknown and not absent and not dup,
            f"Validation order: the {len(RULES)} reject names the oracle knows, each once",
            "Validation order: reject names differ from the oracle's: " +
            "; ".join(x for x in (f"unknown {unknown}" if unknown else "", f"absent {absent}" if absent else "",
                                  f"twice {dup}" if dup else "") if x), where)
    m = re.search(r"runs right after check (\d+)", note.text(*span))
    if not m:
        r.fail("Validation order: no 'runs right after check <n>' rule for the version-1 size test", where)
        ok = False
    else:
        n = int(m.group(1))
        at = o.order[n - 1] if 0 < n <= len(o.order) else None
        r.check(at == "bad-version", f"Validation order: the version-1 size test runs right after check {n}, bad-version",
                f"Validation order: the version-1 size test follows check {n}, which is {at}, not bad-version", where)
    return ok and not unknown and o.min_len is not None and o.mismatch is not None


def parse_states(note, r, o, span):
    m = re.search(r"States: (.*)", note.text(span[0], span[0] + 4))
    o.states = re.findall(r"\*\*(\w+)\*\*", m.group(1)) if m else []
    if not o.states:
        r.fail("state machine: no 'States:' line", f"{H_STATES}:{span[0] + 1}")
        return False
    t = find_table(note, r, span, H_STATES, ["Event, accepted"])
    if t is None:
        return False
    head = cells(note.lines[t[1] - 1])
    froms = [h[len("From "):] if h.startswith("From ") else None for h in head[1:]]
    if None in froms or set(froms) != set(o.states):
        r.fail(f"state machine: columns {head[1:]} are not 'From' each of {o.states}", f"{H_STATES}:{t[1]}")
        return False
    for ln, c in t[2]:
        if any(s not in o.states for s in c[1:]):
            r.fail(f"state machine: row '{c[0]}' names a state not in {o.states}", f"{H_STATES}:{ln}")
            continue
        o.trans[c[0]] = dict(zip(froms, c[1:]))
    missing = [n for n in list(o.codes.values()) + [UNKNOWN_ROW] if n not in o.trans]
    r.check(not missing, f"state machine: a row for each of the {len(o.codes)} codes and for an unknown code",
            f"state machine: no row for {', '.join(missing)}", f"{H_STATES}:{t[1]}")
    return not missing


def parse_vectors(note, r, span):
    """[(id, kind, label, bytes, last column, line, start state, start last)]."""
    out = []
    for idx, rows in note.tables(span):
        head = rows[0][1]
        if head[:1] != ["Id"]:
            continue
        kind = {"Name": "V", "Reject": "R"}.get(head[1] if len(head) > 1 else "")
        if kind is None or len(head) != 4:
            r.fail(f"Test vectors: table header {head} is not Id | Name or Reject | Bytes | ...", f"{H_VECTORS}:{rows[0][0]}")
            continue
        m = None
        for k in range(idx - 1, max(span[0], idx - 6), -1):
            m = re.search(r"delivered in state (\w+) with last\s+sequence (\d+)", note.text(k, idx))
            if m:
                break
        if not m:
            r.fail("Test vectors: no 'delivered in state <s> with last sequence <n>' before the table", f"{H_VECTORS}:{rows[0][0]}")
            continue
        for ln, c in rows[2:]:
            buf = hexbytes(c[2]) if len(c) == 4 else None
            if buf is None or not re.fullmatch(kind + r"\d+", c[0]):
                r.fail(f"Test vectors: row unreadable: '{c[0]}'", f"{H_VECTORS}:{ln}")
                continue
            state, last = m.group(1), int(m.group(2))
            if kind == "R":
                ms = re.search(r"last sequence is (\d+)", c[3])
                st = re.search(r"state (\w+) after", c[3])
                last = int(ms.group(1)) if ms else last
                state = st.group(1) if st else state
            out.append((c[0], kind, c[1], buf, c[3], ln, state, last))
    return out


def ids_line(r, vecs, where):
    msgs, counts = [], {}
    for kind in ("V", "R"):
        ns = [int(v[0][1:]) for v in vecs if v[1] == kind]
        counts[kind] = len(ns)
        if sorted(ns) != list(range(1, len(ns) + 1)):
            want = set(range(1, max(ns, default=0) + 1))
            gone = sorted(want - set(ns))
            msgs.append(f"{kind} ids {sorted(ns)}" + (f", missing {', '.join(kind + str(g) for g in gone)}" if gone else ""))
    nv, nr = counts["V"], counts["R"]
    r.check(not msgs and nv and nr,
            f"vectors: {nv + nr} counted, V1 to V{nv} accepted and R1 to R{nr} rejected",
            f"vectors: {nv + nr} counted, ids not consecutive: " + "; ".join(msgs or ["a table is empty"]), where)


def order_note(o, got, want):
    if got in o.order and want in o.order:
        i, j = o.order.index(got) + 1, o.order.index(want) + 1
        rel = "before" if i < j else "after"
        return f"; check {i} {got} comes {rel} check {j} {want}"
    return ""


def check_vectors(r, o, vecs):
    for vid, kind, label, buf, last_col, ln, state, last in vecs:
        where = f"{H_VECTORS}:{ln}"
        res, s2, l2 = o.step(state, last, buf)
        got = res or "accepted"
        want = "accepted" if kind == "V" else label
        r.check(got == want, f"{vid}: {got}", f"{vid}: result {got}, the note says {want}" + order_note(o, got, want), where)
        if kind == "V":
            code = o.get(buf, "event code")
            if code in o.codes:
                r.check(o.codes[code] == label, f"{vid}: code 0x{code:04x} is {label}",
                        f"{vid}: code 0x{code:04x} is {o.codes[code]}, the row says {label}", where)
            else:
                r.ok(f"{vid}: code 0x{code:04x} is unassigned ({label}), the {UNKNOWN_ROW} row applies", where)
            m = re.fullmatch(r"(\w+), last (\d+)(?: \(.*\))?", last_col)
            if not m:
                r.fail(f"{vid}: State after '{last_col}' unreadable", where)
                continue
            ws, wl = m.group(1), int(m.group(2))
            r.check((s2, l2) == (ws, wl), f"{vid}: state {ws}, last {wl}",
                    f"{vid}: state {s2}, last {l2}, the note says {ws}, last {wl}", where)
            continue
        if "CRC valid" in last_col:
            r.check(o.crc_ok(buf), f"{vid}: CRC valid, as the note says", f"{vid}: the note says CRC valid, it does not match", where)
        if label == "bad-crc" or "CRC not updated" in last_col:
            r.check(not o.crc_ok(buf), f"{vid}: CRC does not match, as the note says",
                    f"{vid}: the note says the CRC does not match, it does", where)
        m = re.search(r"\((\d+) bytes\)", last_col)
        if m:
            r.check(len(buf) == int(m.group(1)), f"{vid}: {len(buf)} bytes, as the note says",
                    f"{vid}: {len(buf)} bytes, the note says {m.group(1)}", where)
        r.check((s2, l2) == (state, last), f"{vid}: state {state}, last {last} unchanged",
                f"{vid}: state or last changed by a reject", where)


def coverage(note, r, o, vecs, span):
    where = f"{H_VECTORS}:{span[0] + 1}"
    seen = {o.get(v[3], "event code") for v in vecs if v[1] == "V" and len(v[3]) >= o.size}
    missing = [f"0x{c:04x}" for c in o.codes if c not in seen]
    unassigned = any(c not in o.codes for c in seen)
    r.check(not missing and unassigned, f"vectors: each of the {len(o.codes)} event codes and an unassigned code has an accepted vector",
            "vectors: no accepted vector for " + ", ".join(missing + ([] if unassigned else ["an unassigned code"])), where)
    used = {v[2] for v in vecs if v[1] == "R"}
    unused = [n for n in o.order if n not in used]
    text = note.text(*span)
    said = [n for n in unused if re.search(r"no vector[^.]*`" + re.escape(n) + "`", text)]
    if said:
        r.info(f"vectors: the note says no vector covers {', '.join(said)}", where)
    rest = [n for n in unused if n not in said]
    r.check(not rest, f"vectors: each of the {len(o.order)} reject names is used by a rejected vector" +
            (f", but {', '.join(said)}" if said else ""),
            f"vectors: reject names used by no vector: {', '.join(rest)}", where)


def sequence_claims(note, r, o, vecs, span):
    by_id = {v[0]: v for v in vecs}
    idx = next((i for i in range(span[0], span[1]) if note.lines[i].startswith("Sequence tests")), None)
    if idx is None:
        r.fail("sequence tests: no 'Sequence tests' paragraph", f"{H_VECTORS}:{span[0] + 1}")
        return
    end = next((i for i in range(idx, span[1]) if not note.lines[i].strip()), span[1])
    text, where = note.text(idx, end), f"{H_VECTORS}:{idx + 1}"
    claims = []
    for m in re.finditer(r"((?:V\d+ then )+V\d+) are all accepted", text):
        claims.append((m.group(1).split(" then "), None))
    for m in re.finditer(r"(V\d+) then (V\d+)(?::\s*V\d+)? is (?:also )?`([a-z-]+)`", text):
        claims.append(([m.group(1), m.group(2)], m.group(3)))
    if not claims:
        r.fail("sequence tests: no claim read from the paragraph", where)
    start = next((v for v in vecs if v[1] == "V"), None)
    for ids, want in claims:
        name = " then ".join(ids)
        if any(i not in by_id for i in ids) or start is None:
            r.fail(f"sequence {name}: names a vector the tables lack", where)
            continue
        state, last, results, states = start[6], start[7], [], []
        for i in ids:
            res, state2, last2 = o.step(state, last, by_id[i][3])
            results.append(res or "accepted")
            states.append(state2)
            state, last = state2, last2
        if want is None:
            r.check(all(x == "accepted" for x in results), f"sequence {name}: all accepted, last {last}",
                    f"sequence {name}: results {', '.join(results)}, the note says all accepted", where)
        else:
            r.check(results[:-1] == ["accepted"] * (len(ids) - 1) and results[-1] == want and states[-1] == states[-2],
                    f"sequence {name}: {ids[-1]} is {want}, state stays {states[-1]}",
                    f"sequence {name}: results {', '.join(results)}, the note says {ids[-1]} is {want}", where)


def c_lines(text):
    return text.splitlines()


def check_header(r, o, path, text):
    base = os.path.basename(path)
    lines = c_lines(text)
    defines = []
    for i, l in enumerate(lines):
        m = re.match(r"\s*#\s*define\s+(\w+)\s+(0x[0-9a-fA-F]+|\d+)[uUlL]*\s*$", l)
        if m:
            defines.append((m.group(1), int(m.group(2), 0), i + 1))
    for suffix, want, what in (("_SIZE", o.size, "record length"), ("_VERSION", o.version, "version")):
        ds = [d for d in defines if d[0].endswith(suffix)]
        if not ds:
            r.fail(f"header: no #define ending {suffix} for the {what}", base)
        for name, val, ln in ds:
            r.check(val == want, f"header: {name} {val} is the note's {what}",
                    f"header: {name} {val}, the note's {what} is {want}", f"{base}:{ln}")
    enums, cur = {}, None
    for i, l in enumerate(lines):
        m = re.match(r"\s*enum\s+(\w+)\s*\{", l)
        if m:
            cur = enums.setdefault(m.group(1), [])
            continue
        if cur is not None:
            if "}" in l:
                cur = None
                continue
            m = re.match(r"\s*([A-Z]\w*)\s*=\s*(0x[0-9a-fA-F]+|\d+)", l)
            if m:
                cur.append((m.group(1), int(m.group(2), 0), i + 1))
    for suffix, want, what in (("code", o.codes, "event code"), ("source", {s: f"source 0x{s:02x}" for s in o.sources}, "source")):
        names = [n for n in enums if n.endswith(suffix)]
        if len(names) != 1:
            r.fail(f"header: {len(names)} enums ending '{suffix}', expected one", base)
            continue
        items = enums[names[0]]
        for val, label in sorted(want.items()):
            hit = [e for e in items if e[1] == val]
            if hit:
                r.ok(f"header: {what} 0x{val:04x} ({label}) is {hit[0][0]}", f"{base}:{hit[0][2]}")
            else:
                r.fail(f"header: {what} 0x{val:04x} ({label}) has no enumerator in enum {names[0]}", base)
        for name, val, ln in items:
            if val not in want:
                r.fail(f"header: {name} = 0x{val:04x} is not one of the note's {what} values", f"{base}:{ln}")


def check_source(r, o, path, text, others):
    base = os.path.basename(path)
    lits = {}
    for i, l in enumerate(c_lines(text)):
        for m in re.finditer(r'"((?:[^"\\]|\\.)*)"', l):
            lits.setdefault(m.group(1), i + 1)
    for name in o.order:
        if name in lits:
            r.ok(f"source: reject name '{name}'", f"{base}:{lits[name]}")
        elif name == "replay":
            loc = None
            for p, t in [(path, text)] + others:
                for i, l in enumerate(c_lines(t)):
                    if re.search(r"\breplay", l, re.I):
                        loc = f"{os.path.basename(p)}:{i + 1}"
                        break
                if loc:
                    break
            r.info("source: 'replay' is not a parser string; the note puts that check in the service",
                   loc or f"{base}: not named in the given files")
        else:
            r.fail(f"source: reject name '{name}' has no string literal", base)
    extra = sorted(k for k in lits if re.fullmatch(r"[a-z]+(-[a-z]+)*", k) and k not in o.order)
    if extra:
        r.info(f"source: other name-like string literals: {', '.join(extra)}", base)


def read(path, what):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except (OSError, UnicodeDecodeError) as e:
        print(f"tamper-event-vectors-check: cannot read {what} {path}: {e}", file=sys.stderr)
        sys.exit(2)


def main(argv):
    ap = argparse.ArgumentParser(
        prog="tamper-event-vectors-check.py",
        description="Check the tamper-event contract's test vectors in a design note with an "
                    "oracle written from the note's text; with --header and --source, compare "
                    "a parser's constants and reject names with the note's tables. Offline, read-only.",
        epilog="Exit 0: nothing fails; 1: a FAIL; 2: usage error or unreadable file.")
    ap.add_argument("note", metavar="NOTE", help="the design note (markdown)")
    ap.add_argument("--header", metavar="H", help="the parser's C header")
    ap.add_argument("--source", metavar="C", help="the parser's C source")
    a = ap.parse_args(argv)
    note = Note(read(a.note, "note"))
    htext = read(a.header, "header") if a.header else None
    stext = read(a.source, "source") if a.source else None

    r, o = Report(), Oracle()
    contract = need_section(note, r, H_CONTRACT, None, "note")
    states = need_section(note, r, H_STATES, None, "note")
    ready = contract is not None and states is not None
    if contract is not None:
        spans = {h: need_section(note, r, h, contract, H_CONTRACT) for h in (H_FIELDS, H_CODES, H_ORDER, H_VECTORS)}
        ready = ready and None not in spans.values()
        f_ok = spans[H_FIELDS] is not None and parse_fields(note, r, o, spans[H_FIELDS], contract)
        c_ok = spans[H_CODES] is not None and parse_codes(note, r, o, spans[H_CODES])
        o_ok = spans[H_ORDER] is not None and parse_order(note, r, o, spans[H_ORDER])
        s_ok = states is not None and c_ok and parse_states(note, r, o, states)
        ready = ready and f_ok and c_ok and o_ok and s_ok
    if ready:
        vspan = spans[H_VECTORS]
        vecs = parse_vectors(note, r, vspan)
        ids_line(r, vecs, f"{H_VECTORS}:{vspan[0] + 1}")
        check_vectors(r, o, vecs)
        coverage(note, r, o, vecs, vspan)
        sequence_claims(note, r, o, vecs, vspan)
    else:
        r.fail("vectors: not checked, the note's contract could not be read", "note")
    if ready and htext is not None:
        check_header(r, o, a.header, htext)
    if ready and stext is not None:
        check_source(r, o, a.source, stext, [(a.header, htext)] if htext is not None else [])
    return r.summary()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
