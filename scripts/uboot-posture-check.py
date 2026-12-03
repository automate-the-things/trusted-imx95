#!/usr/bin/env python3
"""uboot-posture-check.py [--defconfig] [--env FILE [--include-dir DIR]] [--strict] <config>

Reports the closed-device posture of a U-Boot build from its configuration:
for each setting that docs/boot-container/uboot-auth-survey.md sections 5.1 to
5.3 name as closing a way around AHAB authentication (stored environment,
prompt and autoboot, boot command and other boot paths), one line

    CLOSED|OPEN|UNKNOWN <item> got=<value> want=<value> (§5.x[, owner Q<k>])

and a last line `SUMMARY uboot-posture: <c> closed, <o> open, <u> unknown`.

<config> is a resolved U-Boot `.config`, where an absent bool symbol is off.
With --defconfig it is a defconfig: Kconfig defaults are not applied, a
`WARN unresolved: Kconfig defaults not applied` line is printed, and an absent
symbol is UNKNOWN, never off.

--env FILE reads a board default-environment file (board/<vendor>/<board>/
<board>.env). Its `#ifdef`, `#ifndef`, `#if defined(...)`, `#else` and
`#endif` lines are evaluated against <config>; an `#include <...>` is read
from the first --include-dir that holds it (U-Boot's include/ directory),
or reported with a WARN line; an active `#include` that is not read leaves
the environment unexamined in part, so none of its items is CLOSED (each
that would be is UNKNOWN). Three more items follow: the default of
`sec_boot`, whether `bootcmd` (from the environment, else CONFIG_BOOTCOMMAND)
reaches an unauthenticated boot path (bootflow, source, sysboot, bootefi,
pxe) before the AHAB path, and which variables boot with booti, bootz or
bootm on anything but ${cntr_addr}. The AHAB path is a command that
authenticates: `auth_cntr`, or booti, bootz or bootm on ${cntr_addr}. A
condition or assignment that only names sec_boot or ${cntr_addr} (such as
`test ${sec_boot} = yes`) authenticates nothing and is walked past.
Commands are split on `;`, newlines, `&&` and `||`; a command after `&&` or
`||` is taken as reached. A variable assigned under an unresolved #if keeps
every value it may hold: `run` and a ${var} command name walk each of them,
any one reaching an unauthenticated path first is OPEN, and the AHAB path is
CLOSED only when every value reaches it and nothing on the way is uncertain.

Exit 0 in report mode; with --strict, 1 when any item is OPEN or UNKNOWN.
Exit 2 on a usage error, a file that cannot be read, or a config line that is
neither `CONFIG_X=...`, `# CONFIG_X is not set`, a comment nor blank.

The script reports only: it writes no file, fetches nothing, and decides none
of the survey's owner questions.
"""

import argparse
import os
import re
import sys

PROG = "uboot-posture-check"

# Markers of a boot path that does not go through the AHAB container check,
# and of the AHAB path itself (uboot-auth-survey.md §5.3, [S3]).
UNAUTH_CMDS = ("bootflow", "source", "sysboot", "bootefi", "pxe")
AUTH_CMDS = ("auth_cntr",)
RAW_BOOT_CMDS = ("booti", "bootz", "bootm")
# Nothing after these runs: the board restarts or stops, booting nothing.
END_CMDS = ("reset", "poweroff")
CNTR_ADDR_RE = re.compile(r"\$\{?cntr_addr\}?")

# One row per item of uboot-auth-survey.md §5.1-5.3:
# (item, kind, symbols, want, display, section, owner question or None).
# kind: "eq" one symbol equal to want; "all" every symbol equal to want;
# "any" one symbol equal to want; "none_prefix" no symbol with the prefix set;
# "nonempty" the string symbol set and not empty; "bootcmd" the boot command
# names no unauthenticated boot path.
ITEMS = (
    ("ENV_IS_IN_*", "none_prefix", ("ENV_IS_IN_",), None,
     "none(ENV_IS_NOWHERE-only)", "5.1", 2),
    ("ENV_WRITEABLE_LIST", "eq", ("ENV_WRITEABLE_LIST",), "y", "y", "5.1", 2),
    ("ENV_FLAGS_LIST_STATIC", "nonempty", ("ENV_FLAGS_LIST_STATIC",), None,
     "non-empty", "5.1", 2),
    ("ENV_APPEND", "eq", ("ENV_APPEND",), "y", "y", "5.1", 2),
    ("ENV_ACCESS_IGNORE_FORCE", "eq", ("ENV_ACCESS_IGNORE_FORCE",), "y", "y",
     "5.1", 2),
    ("ENV_OVERWRITE", "eq", ("ENV_OVERWRITE",), "n", "n", "5.1", 2),
    ("APPEND_BOOTARGS", "eq", ("APPEND_BOOTARGS",), "n", "n", "5.1", 1),
    ("CMDLINE", "eq", ("CMDLINE",), "n", "n", "5.2", 3),
    ("BOOTDELAY", "eq", ("BOOTDELAY",), "-2", "-2", "5.2", 3),
    ("AUTOBOOT_KEYED+AUTOBOOT_ENCRYPTION", "all",
     ("AUTOBOOT_KEYED", "AUTOBOOT_ENCRYPTION"), "y", "y+y", "5.2", 3),
    ("SILENT_CONSOLE|DISABLE_CONSOLE", "any",
     ("SILENT_CONSOLE", "DISABLE_CONSOLE"), "y", "one-y", "5.2", 3),
    ("BOOTCOMMAND", "bootcmd", ("BOOTCOMMAND",), None,
     "authenticated-path-only", "5.3", 4),
    ("BOOTMETH_EXTLINUX", "eq", ("BOOTMETH_EXTLINUX",), "n", "n", "5.3", 4),
    ("BOOTMETH_EFILOADER", "eq", ("BOOTMETH_EFILOADER",), "n", "n", "5.3", 4),
    ("BOOTMETH_SCRIPT", "eq", ("BOOTMETH_SCRIPT",), "n", "n", "5.3", 4),
    ("LEGACY_IMAGE_FORMAT", "eq", ("LEGACY_IMAGE_FORMAT",), "n", "n", "5.3", 4),
    ("CMD_FASTBOOT", "eq", ("CMD_FASTBOOT",), "n", "n", "5.3", 4),
    ("CMD_USB_SDP", "eq", ("CMD_USB_SDP",), "n", "n", "5.3", 4),
    ("CMD_USB_MASS_STORAGE", "eq", ("CMD_USB_MASS_STORAGE",), "n", "n", "5.3", 4),
    ("CMD_DFU", "eq", ("CMD_DFU",), "n", "n", "5.3", 4),
    ("CMD_FUSE", "eq", ("CMD_FUSE",), "n", "n", "5.3", 4),
    ("CMD_MEMORY", "eq", ("CMD_MEMORY",), "n", "n", "5.3", 4),
    ("CMD_GO", "eq", ("CMD_GO",), "n", "n", "5.3", 4),
)

CONFIG_RE = re.compile(r"^CONFIG_([A-Za-z0-9_]+)=(.*)$")
NOT_SET_RE = re.compile(r"^# CONFIG_([A-Za-z0-9_]+) is not set$")


class UsageError(Exception):
    """A file that cannot be read or parsed: exit 2."""


def unquote(value):
    if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
        return re.sub(r"\\(.)", r"\1", value[1:-1])
    return value


def read_config(path):
    """Return {symbol: value}; `# CONFIG_X is not set` gives 'n'."""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except (OSError, UnicodeDecodeError) as err:
        raise UsageError(str(err)) from err
    config = {}
    for n, line in enumerate(lines, 1):
        stripped = line.strip()
        m = CONFIG_RE.match(stripped)
        if m:
            config[m.group(1)] = unquote(m.group(2))
            continue
        m = NOT_SET_RE.match(stripped)
        if m:
            config[m.group(1)] = "n"
            continue
        if not stripped or stripped.startswith("#"):
            continue
        raise UsageError(f"{path}:{n}: not a config line: {stripped[:60]}")
    return config


def show(value):
    if value == "" or re.search(r"\s", value):
        return '"' + value.replace('"', '\\"') + '"'
    return value


class Lookup:
    """Symbol values; an absent symbol is off (.config) or unknown (defconfig)."""

    def __init__(self, config, resolved):
        self.config = config
        self.resolved = resolved

    def bool(self, sym):
        """'y', 'n' or None (unknown)."""
        if sym in self.config:
            return "y" if self.config[sym] in ("y", "m") else "n"
        return "n" if self.resolved else None

    def value(self, sym):
        """The raw value, or None when absent."""
        return self.config.get(sym)

    def defined(self, sym):
        """C-preprocessor `defined(CONFIG_X)`: True, False or None."""
        if sym in self.config:
            return self.config[sym] != "n"
        return False if self.resolved else None


def unauth_in(text):
    """The first unauthenticated boot command named in a command string."""
    for seg in split_commands(text):
        word = seg.split()[0] if seg.split() else ""
        if word in UNAUTH_CMDS:
            return word
    return None


def judge(item, look):
    """Return (state, got) for one table row."""
    _name, kind, syms, want, _disp, _sec, _q = item
    if kind == "eq" and want in ("y", "n"):
        got = look.bool(syms[0])
        if got is None:
            return "UNKNOWN", "absent"
        return ("CLOSED" if got == want else "OPEN"), got
    if kind == "eq":
        got = look.value(syms[0])
        if got is None:
            return "UNKNOWN", "unset"
        return ("CLOSED" if got == want else "OPEN"), got
    if kind in ("all", "any"):
        vals = [look.bool(s) for s in syms]
        got = "+".join("absent" if v is None else v for v in vals)
        hits = [v == want for v in vals if v is not None]
        if kind == "all":
            if any(v is not None and v != want for v in vals):
                return "OPEN", got
            return ("CLOSED" if len(hits) == len(vals) else "UNKNOWN"), got
        if any(hits):
            return "CLOSED", got
        return ("UNKNOWN" if None in vals else "OPEN"), got
    if kind == "none_prefix":
        on = sorted(s for s, v in look.config.items()
                    if s.startswith(syms[0]) and v in ("y", "m"))
        if on:
            return "OPEN", ",".join(on)
        return ("CLOSED" if look.resolved else "UNKNOWN"), "none"
    if kind == "nonempty":
        got = look.value(syms[0])
        if got is None:
            return ("OPEN" if look.resolved else "UNKNOWN"), "unset"
        return ("CLOSED" if got not in ("", "n") else "OPEN"), got
    if kind == "bootcmd":
        got = look.value(syms[0])
        if got is None or got == "n":
            return "UNKNOWN", "unset"
        return bootcommand_state(got), got
    raise ValueError(kind)


def bootcommand_state(text):
    """The boot command read from the configuration alone. OPEN when it names
    an unauthenticated boot command or boots with booti/bootz/bootm off
    anything but ${cntr_addr}. UNKNOWN when it runs another variable (`run`,
    or a ${var} command name: the value is in the environment, judged by the
    --env items), or when a branch of it may end without reaching the AHAB
    path. CLOSED only when every branch reaches the AHAB path."""
    cmds = [c.split() for c in split_commands(text)]
    if unauth_in(text) or any(w[0] in RAW_BOOT_CMDS and not authenticates(w) for w in cmds):
        return "OPEN"
    if any(w[0] == "run" or w[0].startswith("$") for w in cmds):
        return "UNKNOWN"
    hits, past = first_path_text(text, {}, [], set())
    return "CLOSED" if hits and past is None else "UNKNOWN"


# ---- the default environment -------------------------------------------

def split_raw(text):
    """Split a hush command string on ;, newlines, && and || outside quotes:
    the stripped, non-empty pieces, keywords still attached."""
    segs, cur, quote = [], [], None
    i = 0
    while i < len(text):
        ch = text[i]
        if quote:
            cur.append(ch)
            if ch == quote:
                quote = None
        elif ch in "\"'":
            quote = ch
            cur.append(ch)
        elif ch in ";\n" or text[i:i + 2] in ("&&", "||"):
            segs.append("".join(cur))
            cur = []
            if ch in "&|":
                i += 1
        else:
            cur.append(ch)
        i += 1
    segs.append("".join(cur))
    return [s.strip() for s in segs if s.strip()]


KEYWORD_RE = re.compile(r"^(if|then|else|elif|fi|while|until|do|done)\b\s*(.*)$", re.S)


def tokens(text):
    """[('kw', keyword) | ('cmd', command)] in text order: each piece of
    split_raw with the hush keywords that start it split off."""
    out = []
    for seg in split_raw(text):
        while True:
            m = KEYWORD_RE.match(seg)
            if not m:
                break
            out.append(("kw", m.group(1)))
            seg = m.group(2).strip()
        if seg:
            out.append(("cmd", seg))
    return out


def split_commands(text):
    """The commands of a hush command string in text order, keywords
    dropped. A command after && or || is taken as reached: which side runs
    depends on an exit status this script cannot know."""
    return [v for k, v in tokens(text) if k == "cmd"]


def parse_hush(text):
    """The command string as a tree: ('cmd', command), ('if', [(condition,
    body)], else-body or None) with one (condition, body) for the if and each
    elif, and ('loop', condition, body) for while/until. A keyword out of
    place is dropped; its commands stay in text order."""
    toks = tokens(text)

    def block(i, stops):
        items = []
        while i < len(toks):
            kind, val = toks[i]
            if kind == "kw" and val in stops:
                return items, i
            i += 1
            if kind == "cmd":
                items.append(("cmd", val))
            elif val == "if":
                clauses, els = [], None
                cond, i = block(i, {"then"})
                body, i = block(i + 1, {"elif", "else", "fi"})
                clauses.append((cond, body))
                while i < len(toks) and toks[i] == ("kw", "elif"):
                    cond, i = block(i + 1, {"then"})
                    body, i = block(i + 1, {"elif", "else", "fi"})
                    clauses.append((cond, body))
                if i < len(toks) and toks[i] == ("kw", "else"):
                    els, i = block(i + 1, {"fi"})
                items.append(("if", clauses, els))
                i += 1
            elif val in ("while", "until"):
                cond, i = block(i, {"do"})
                body, i = block(i + 1, {"done"})
                items.append(("loop", cond, body))
                i += 1
        return items, i

    return block(0, set())[0]


def eval_cond(expr, look):
    """Evaluate a #if expression of defined()/IS_ENABLED(), !, &&, || and
    parentheses, in three values: True, False or None (unknown). An
    expression outside that grammar is None."""
    tokens = re.findall(r"(?:defined|IS_ENABLED)\s*\(\s*CONFIG_\w+\s*\)"
                        r"|defined\s+CONFIG_\w+|&&|\|\||!|\(|\)|\S+", expr)
    pos = [0]

    def peek():
        return tokens[pos[0]] if pos[0] < len(tokens) else None

    def take():
        pos[0] += 1
        return tokens[pos[0] - 1]

    def atom():
        tok = peek()
        if tok is None:
            raise ValueError(expr)
        take()
        if tok == "!":
            val = atom()
            return None if val is None else not val
        if tok == "(":
            val = disj()
            if take() != ")":
                raise ValueError(expr)
            return val
        m = re.match(r"(?:defined|IS_ENABLED)\W+CONFIG_(\w+)", tok)
        if not m:
            raise ValueError(expr)
        return look.defined(m.group(1))

    def conj():
        val = atom()
        while peek() == "&&":
            take()
            rhs = atom()
            val = False if False in (val, rhs) else (None if None in (val, rhs) else True)
        return val

    def disj():
        val = conj()
        while peek() == "||":
            take()
            rhs = conj()
            val = True if True in (val, rhs) else (None if None in (val, rhs) else False)
        return val

    try:
        val = disj()
        if peek() is not None:
            return None
        return val
    except (ValueError, IndexError):
        return None


def read_env(path, look, include_dirs, warns, unread, depth=0, env=None, base_certain=True):
    """Return {name: (value, certain, alternatives)} from a .env file.
    `value` and `certain` are those of the last assignment read; an
    assignment under an unresolved #if is uncertain. `alternatives` lists
    every (value, certain) the variable may hold: an uncertain assignment
    adds one, a certain one replaces them all. An #include is read into the
    same `env` where it stands, so its assignments and += appends act on the
    values set before it, and under an unresolved #if (`base_certain`
    False) every assignment in it is uncertain. Each active #include that
    is not read is appended to `unread`."""
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as err:
        raise UsageError(str(err)) from err
    # Drop /* */ comments, keeping their newlines so line numbers hold.
    text = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), text, flags=re.S)
    # Join backslash continuations; each joined line keeps its first number.
    raw, buf, start = [], "", None
    for n, line in enumerate(text.splitlines(), 1):
        if start is None:
            start = n
        if line.endswith("\\"):
            buf += line[:-1] + " "
            continue
        raw.append((start, buf + line))
        buf, start = "", None
    if buf:
        raw.append((start, buf))
    # Join an indented line onto the assignment it continues; one that follows
    # a directive or a blank line continues nothing and is dropped.
    lines, joinable = [], False
    for n, line in raw:
        s = line.strip()
        if line[:1] in (" ", "\t") and s and not s.startswith("#"):
            if joinable:
                lines[-1] = (lines[-1][0], lines[-1][1].rstrip() + " " + s)
            continue
        lines.append((n, line))
        joinable = bool(s) and not s.startswith("#")
    if env is None:
        env = {}
    stack = []
    taking, certain = True, base_certain
    for n, line in lines:
        s = line.strip()
        if s.startswith("#"):
            d = re.match(r"#\s*(\w+)\s*(.*)$", s)
            directive, arg = (d.group(1), d.group(2).strip()) if d else ("", "")
            if directive in ("ifdef", "ifndef", "if"):
                if directive == "if":
                    val = eval_cond(arg, look)
                else:
                    sym = arg[len("CONFIG_"):] if arg.startswith("CONFIG_") else None
                    val = look.defined(sym) if sym else False
                    if directive == "ifndef" and val is not None:
                        val = not val
                if val is None:
                    warns.append(f"WARN env: {path}:{n}: '{s[:60]}' unresolved, both branches read")
                stack.append([taking, certain, val])
                taking = stack[-1][0] and val is not False
                certain = stack[-1][1] and val is not None
            elif directive in ("else", "elif"):
                if not stack:
                    raise UsageError(f"{path}:{n}: #{directive} without #if")
                ptaking, pcertain, val = stack[-1]
                if directive == "elif" and val is not True:
                    nval = eval_cond(arg, look)
                    if val is None or nval is None:
                        stack[-1][2] = None
                        taking, certain = ptaking and nval is not False, False
                    else:
                        stack[-1][2] = nval
                        taking, certain = ptaking and nval, pcertain
                elif directive == "elif":
                    taking = False
                else:
                    taking = ptaking and val is not True
                    certain = pcertain and val is not None
            elif directive == "endif":
                if not stack:
                    raise UsageError(f"{path}:{n}: #endif without #if")
                taking, certain, _ = stack.pop()
            elif directive == "include" and taking:
                name = arg.strip("<>\"")
                found = next((os.path.join(d, name) for d in include_dirs
                              if os.path.isfile(os.path.join(d, name))), None)
                if found and depth < 8:
                    read_env(found, look, include_dirs, warns, unread, depth + 1, env, certain)
                else:
                    warns.append(f"WARN env: {path}:{n}: #include <{name}> not read")
                    unread.append(f"{path}:{n}")
            continue
        if not s:
            continue
        m = re.match(r"^([A-Za-z0-9_.\-]+)(\+?=)(.*)$", s)
        if not m:
            raise UsageError(f"{path}:{n}: not an environment line: {s[:60]}")
        if not taking:
            continue
        name, op, value = m.groups()
        if op == "+=" and name in env:
            old, ocert, alts = env[name]
            if certain:
                # Appended to whichever value the variable holds.
                env[name] = (old + value, ocert, [(a + value, c) for a, c in alts])
            else:
                env[name] = (old + value, False, alts + [(a + value, False) for a, _ in alts])
        elif certain or name not in env:
            env[name] = (value, certain, [(value, certain)])
        else:
            env[name] = (value, False, env[name][2] + [(value, False)])
    if stack:
        raise UsageError(f"{path}: #if without #endif")
    return env


def expand_head(seg, env, seen):
    """The segment with a ${var} command name replaced by each value the
    variable may hold: [(segment, certain, var or None)]. A variable in
    `seen` is not expanded again."""
    m = re.match(r"^\$\{?(\w+)\}?(.*)$", seg, re.S)
    if m and m.group(1) in env and m.group(1) not in seen:
        return [(v.strip() + m.group(2), c, m.group(1)) for v, c in env[m.group(1)][2]]
    return [(seg, True, None)]


def merge(a, b):
    """Two run-past states: None (no alternative runs past) or the certainty."""
    if a is None:
        return b
    if b is None:
        return a
    return a and b


def first_path(name, env, chain, seen, certain=True):
    """Walk every value the variable may hold, in text order, and `run` into
    others. Returns (hits, past): hits lists ('unauth'|'ahab', cmd, chain,
    certain) for the first boot path each alternative reaches; past is None
    when every alternative reaches one, else the certainty of running past."""
    if name not in env or name in seen:
        return [], certain
    hits, past = [], None
    for value, cert in env[name][2]:
        h, p = first_path_text(value, env, chain + [name], seen | {name}, certain and cert)
        hits += h
        past = merge(past, p)
    return hits, past


def authenticates(words):
    """True when the command authenticates a container: auth_cntr, or a
    booti/bootz/bootm of ${cntr_addr}. A command that only names sec_boot or
    ${cntr_addr} (a test, a setenv, a load) authenticates nothing."""
    if not words:
        return False
    if words[0] in AUTH_CMDS:
        return True
    return (words[0] in RAW_BOOT_CMDS and len(words) > 1
            and CNTR_ADDR_RE.fullmatch(words[1]) is not None)


def first_path_text(text, env, chain, seen, certain=True):
    """first_path for a command string: (hits, past). Each branch of an if
    is walked; the walk runs past the if when any branch, or a missing
    else, runs past it."""
    return walk_items(parse_hush(text), env, chain, seen, certain)


def walk_items(items, env, chain, seen, past):
    """first_path over a parse_hush tree, entered with `past`."""
    hits = []
    for item in items:
        if past is None:
            break
        if item[0] == "cmd":
            h, past = walk_command(item[1], env, chain, seen, past)
            hits += h
        elif item[0] == "if":
            p, out = past, None
            for cond, body in item[1]:
                h, p = walk_items(cond, env, chain, seen, p)
                hits += h
                if p is None:
                    break
                h, b = walk_items(body, env, chain, seen, p)
                hits += h
                out = merge(out, b)
            else:
                if item[2] is None:
                    out = merge(out, p)
                else:
                    h, e = walk_items(item[2], env, chain, seen, p)
                    hits += h
                    out = merge(out, e)
            past = out
        else:
            h, p = walk_items(item[1], env, chain, seen, past)
            hits += h
            if p is not None:
                hits += walk_items(item[2], env, chain, seen, p)[0]
            past = p
    return hits, past


def walk_command(seg, env, chain, seen, past):
    """first_path for one command reached with `past`: (hits, past)."""
    hits, nxt = [], None
    for s, cert, alias in expand_head(seg, env, seen):
        cert = past and cert
        words = s.split()
        if alias:
            h, p = first_path_text(s, env, chain, seen | {alias}, cert)
            hits += h
            nxt = merge(nxt, p)
        elif authenticates(words):
            hits.append(("ahab", s, chain, cert))
        elif words and words[0] in UNAUTH_CMDS:
            hits.append(("unauth", words[0], chain, cert))
        elif words and words[0] in END_CMDS:
            pass
        elif words and words[0] == "run":
            p = cert
            for var in words[1:]:
                if p is None:
                    break
                h, p = first_path(var.strip("${}"), env, chain, seen, p)
                hits += h
            nxt = merge(nxt, p)
        else:
            nxt = merge(nxt, cert)
    return hits, nxt


def raw_boot_in(value, env):
    """True when a command string boots with booti/bootz/bootm off ${cntr_addr},
    directly or through a ${var} alias of any value."""
    for seg in split_commands(value):
        for s, _cert, _alias in expand_head(seg, env, set()):
            words = s.split()
            if words and words[0] in RAW_BOOT_CMDS:
                if not CNTR_ADDR_RE.fullmatch(words[1] if len(words) > 1 else ""):
                    return True
    return False


def raw_boots(env):
    """Variables that, in any value they may hold, boot an image with
    booti/bootz/bootm off ${cntr_addr}. A value that is the bare command (an
    alias such as kboot=booti) boots nothing itself; the variables that use
    it are listed."""
    return [name for name in sorted(env)
            if any(v.strip() not in RAW_BOOT_CMDS and raw_boot_in(v, env)
                   for v, _c in env[name][2])]


def env_items(env, look, incomplete=False):
    """The three --env items: (state, item, got, want, section, owner Q).
    With `incomplete` (an active #include was not read) no item is CLOSED:
    the unread file may set sec_boot, change bootcmd or hold a raw boot."""
    rows = env_items_read(env, look)
    if incomplete:
        rows = [("UNKNOWN" if r[0] == "CLOSED" else r[0],) + r[1:] for r in rows]
    return rows


def env_items_read(env, look):
    """The three --env items from the environment as read."""
    rows = []
    if "sec_boot" in env:
        value, cert = env["sec_boot"][:2]
        state = "UNKNOWN" if not cert else ("CLOSED" if value == "yes" else "OPEN")
        rows.append((state, "env:sec_boot", value, "yes", "5.1", 2))
    else:
        rows.append(("UNKNOWN", "env:sec_boot", "unset", "yes", "5.1", 2))

    if "bootcmd" in env:
        hits, past = first_path("bootcmd", env, [], set())
    else:
        cmd = look.value("BOOTCOMMAND")
        hits, past = (first_path_text(cmd, env, ["CONFIG_BOOTCOMMAND"], set())
                      if cmd not in (None, "n") else ([], False))
    # Any alternative that reaches an unauthenticated path first is OPEN; the
    # AHAB path is CLOSED only when every alternative reaches it and nothing
    # on the way was uncertain.
    unauth = [h for h in hits if h[0] == "unauth"]
    if not hits:
        rows.append(("UNKNOWN", "env:bootcmd-order", "no-boot-path-found",
                     "AHAB-path-first", "5.3", 4))
    else:
        kind, cmd, chain, _cert = unauth[0] if unauth else hits[0]
        got = ("ahab-first" if kind == "ahab" else cmd + "-first") + "(" + ">".join(chain) + ")"
        if unauth:
            state = "OPEN"
        elif past is None and all(h[3] for h in hits):
            state = "CLOSED"
        else:
            state = "UNKNOWN"
        rows.append((state, "env:bootcmd-order", got, "AHAB-path-first", "5.3", 4))

    raw = raw_boots(env)
    rows.append(("OPEN" if raw else "CLOSED", "env:raw-boot",
                 ",".join(raw) if raw else "none", "none", "5.3", 4))
    return rows


def line(state, item, got, want, section, q):
    ref = f"§{section}" + (f", owner Q{q}" if q else "")
    return f"{state} {item} got={show(got)} want={want} ({ref})"


def main(argv):
    ap = argparse.ArgumentParser(
        prog="uboot-posture-check.py",
        description="Report a U-Boot build's closed-device posture "
                    "(uboot-auth-survey.md §5.1-5.3) from its configuration.")
    ap.add_argument("config", help="a resolved U-Boot .config (or a defconfig with --defconfig)")
    ap.add_argument("--defconfig", action="store_true",
                    help="the file is a defconfig: Kconfig defaults are not applied; absent is UNKNOWN")
    ap.add_argument("--env", metavar="FILE", help="the board's default-environment .env file")
    ap.add_argument("--include-dir", metavar="DIR", action="append", default=[],
                    help="where an #include <...> of the .env file is read from (repeatable)")
    ap.add_argument("--strict", action="store_true", help="exit 1 when any item is OPEN or UNKNOWN")
    args = ap.parse_args(argv[1:])

    try:
        config = read_config(args.config)
        look = Lookup(config, resolved=not args.defconfig)
        warns, unread = [], []
        env = read_env(args.env, look, args.include_dir, warns, unread) if args.env else None
    except UsageError as err:
        print(f"{PROG}: {err}", file=sys.stderr)
        return 2

    if args.defconfig:
        print("WARN unresolved: Kconfig defaults not applied")
    for w in warns:
        print(w)
    rows = []
    for item in ITEMS:
        state, got = judge(item, look)
        rows.append((state, item[0], got, item[4], item[5], item[6]))
    if env is not None:
        rows.extend(env_items(env, look, incomplete=bool(unread)))
    counts = {"CLOSED": 0, "OPEN": 0, "UNKNOWN": 0}
    for row in rows:
        counts[row[0]] += 1
        print(line(*row))
    print(f"SUMMARY uboot-posture: {counts['CLOSED']} closed, {counts['OPEN']} open, "
          f"{counts['UNKNOWN']} unknown")
    if args.strict and (counts["OPEN"] or counts["UNKNOWN"]):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
