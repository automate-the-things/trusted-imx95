#!/usr/bin/env python3
"""uboot-posture-check.py [--defconfig] [--env FILE [--include-dir DIR]] [--strict] <config>

Reports the closed-device posture of a U-Boot build from its configuration:
for each setting that closes a way around AHAB authentication (stored
environment, prompt and autoboot, boot command and other boot paths: the
"Product U-Boot" section of docs/boot-container/architecture.md, owner
questions 69 to 72 in docs/owner-questions.md), one line

    CLOSED|OPEN|UNKNOWN <item> got=<value> want=<value> (§5.x[, owner Q<k>])

where §5.1 is the stored environment, §5.2 the prompt and autoboot and §5.3
the boot paths, and owner Q<k> is owner question 68+k (the table in
docs/boot-container/uboot-posture.md gives both).

and a last line `SUMMARY uboot-posture: <c> closed, <o> open, <u> unknown`.

<config> is a resolved U-Boot `.config`, where an absent bool symbol is off.
With --defconfig it is a defconfig: Kconfig defaults are not applied, a
`WARN unresolved: Kconfig defaults not applied` line is printed, and an absent
symbol is UNKNOWN, never off.

--env FILE reads a board default-environment file (board/<vendor>/<board>/
<board>.env). Its `#ifdef`, `#ifndef`, `#if defined(...)`, `#else` and
`#endif` lines are evaluated against <config> when they test CONFIG_
symbols the environment files neither #define nor #undef (any other
condition is unresolved: both branches are read); an `#include <...>` is read
from the first --include-dir that holds it (U-Boot's include/ directory),
or reported with a WARN line; an active `#include` that is not read leaves
the environment unexamined in part, so none of its items is CLOSED (each
that would be is UNKNOWN), and so does a name `#define`d in it or a
`CONFIG_` symbol used in a variable name or value, as the preprocessor
replaces it with text not followed. Three more items follow: the default of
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

The script reports only: it writes no file, fetches nothing, and decides
neither owner question 70 nor 71 (docs/owner-questions.md).
"""

import argparse
import os
import re
import sys

PROG = "uboot-posture-check"

# Markers of a boot path that does not go through the AHAB container check,
# and of the AHAB path itself (§5.3: boot-container architecture.md, Product
# U-Boot; owner question 72).
UNAUTH_CMDS = ("bootflow", "source", "sysboot", "bootefi", "pxe")
AUTH_CMDS = ("auth_cntr",)
RAW_BOOT_CMDS = ("booti", "bootz", "bootm")
# Commands that start code with no AHAB check: a jump to an address, an
# ELF, VxWorks, x86 or Android image, a host-driven download that can boot
# what it receives, or a remote core started from memory.
JUMP_CMDS = ("go", "bootelf", "bootvx", "zboot", "boota", "bootaux", "fastboot", "sdp")
# These boot the image they load when `autostart` is yes.
AUTOSTART_CMDS = ("tftpboot", "tftp", "dhcp", "bootp", "rarpboot", "nfs", "wget",
                  "diskboot", "ideboot", "usbboot", "scsiboot", "nboot")
# These run a command chosen at run time (a menu entry).
RUNS_ANY = ("bootmenu",)
# Nothing after these runs: the board restarts or stops, booting nothing.
END_CMDS = ("reset", "poweroff")
# Commands that write no environment variable.
NO_ENV_WRITE = ("echo", "test", "itest", "true", "false", "sleep", "printenv",
                "saveenv", "exit")
# Variables load and network commands set themselves.
LOAD_OUTPUTS = ("filesize", "fileaddr", "bootfile", "ipaddr", "serverip", "gatewayip",
                "netmask", "hostname", "rootpath", "dnsip", "dnsip2", "domain")
# Command names whose abbreviation is a hand-off, a run or a setter: U-Boot
# runs a command named by a unique prefix of its name.
CONTROL_CMDS = (UNAUTH_CMDS + AUTH_CMDS + RAW_BOOT_CMDS + JUMP_CMDS + AUTOSTART_CMDS
                + RUNS_ANY + ("run", "boot", "bootd", "setenv", "env", "cpu", "rproc"))
# U-Boot commands whose full name is a prefix of a CONTROL_CMDS name: an
# exact name is run as itself.
PREFIX_CMDS = ("usb", "ide", "scsi", "cp")
CNTR_ADDR_RE = re.compile(r"\$\{?cntr_addr\}?")

# One row per closing setting of §5.1-5.3 (boot-container architecture.md,
# Product U-Boot; measured in docs/boot-container/uboot-posture.md):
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
        word = cmd_name(seg.split()[0]) if seg.split() else ""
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
    path. CLOSED only when every branch reaches the AHAB path. A setenv in
    the command is followed: a ${var} command name it sets to an
    unauthenticated command is OPEN."""
    cmds = [[cmd_name(w[0])] + w[1:] for w in (c.split() for c in split_commands(text)) if w]
    hits, past, _env = first_path_text(text, {}, [], set())
    if (unauth_in(text) or any(h[0] == "unauth" for h in hits)
            or any(w[0] in RAW_BOOT_CMDS and not authenticates(w) for w in cmds)):
        return "OPEN"
    if any(w[0] == "run" or "$" in w[0] for w in cmds) or unsupported(text):
        return "UNKNOWN"
    return "CLOSED" if hits and ends(past) else "UNKNOWN"


# ---- the default environment -------------------------------------------

def split_raw(text):
    """Split a hush command string on ;, newlines, &&, ||, | and & outside
    quotes: [(piece, conditional, unsupported)] for the stripped, non-empty
    pieces, keywords still attached. A backslash quotes the next character,
    in double quotes too (so \\" neither opens nor closes a string); single
    quotes quote everything to the next single quote. A piece after && or ||
    is conditional: it may be skipped. A piece on either side of a single |
    or &, or with a backtick substitution, is unsupported: the walk does not
    follow pipelines, background jobs or command substitution."""
    segs, cur, quote, cond, odd = [], [], None, False, False
    i = 0
    while i < len(text):
        ch = text[i]
        if quote == "'":
            cur.append(ch)
            if ch == quote:
                quote = None
        elif ch == "\\" and i + 1 < len(text):
            cur.append(text[i:i + 2])
            i += 1
        elif quote:
            cur.append(ch)
            if ch == quote:
                quote = None
            elif ch == "`":
                odd = True
        elif ch in "\"'":
            quote = ch
            cur.append(ch)
        elif ch == "`":
            odd = True
            cur.append(ch)
        elif ch in ";\n&|":
            pair = text[i:i + 2] in ("&&", "||")
            single = ch in "&|" and not pair
            segs.append(("".join(cur), cond, odd or single))
            cur, odd = [], single
            cond = ch in "&|"
            if pair:
                i += 1
        else:
            cur.append(ch)
        i += 1
    segs.append(("".join(cur), cond, odd))
    return [(s.strip(), c, u) for s, c, u in segs if s.strip()]


KEYWORD_RE = re.compile(r"^(if|then|else|elif|fi|for|while|until|do|done)\b\s*(.*)$", re.S)
# A ! (exit status inverted), a { } group or a ( ) subshell: the commands in
# it run in text order, so the marker is dropped like a keyword out of place.
GROUP_RE = re.compile(r"^([!{}](?=\s|$)|[()])\s*(.*)$", re.S)
# Syntax the walk does not follow: case, select, function definitions,
# break and continue (a loop left part way), [[ ]] tests.
UNSUPPORTED_RE = re.compile(r"^(?:(?:case|esac|select|function|break|continue)\b"
                            r"|\[\[|[^\s\"'=();|&]+\s*\(\s*\))")


def tokens(text):
    """[('kw', keyword) | ('for', header) | ('cmd', command) | ('ccmd',
    command) | ('unsup', text)] in text order: each piece of split_raw with
    the hush keywords and group markers that start it split off. A 'ccmd'
    follows && or || and may be skipped. 'for' carries the `name in words`
    of a for loop. 'unsup' marks syntax the walk does not follow
    (UNSUPPORTED_RE, a pipeline, a background job, a backtick); the command
    of a pipeline or backtick piece is kept after it."""
    out = []
    for seg, cond, odd in split_raw(text):
        if odd:
            out.append(("unsup", seg))
        while seg:
            m = KEYWORD_RE.match(seg) or GROUP_RE.match(seg)
            if not m:
                break
            seg = m.group(2).strip()
            if m.group(1) == "for":
                out.append(("for", seg))
                seg = ""
            else:
                out.append(("kw", m.group(1)))
        if seg and UNSUPPORTED_RE.match(seg):
            out.append(("unsup", seg))
        elif seg:
            out.append(("ccmd" if cond else "cmd", seg))
    return out


def unsupported(text):
    """True when a command string uses syntax the walk does not follow."""
    return any(k == "unsup" for k, _v in tokens(text))


def for_assign(header, env, certain):
    """`env` with the variable of a for loop `header` (`name in words`) set
    to one of its words. A word with a $ expansion, or no `in` list (the
    positional parameters), may hold anything."""
    words = shell_words(header)
    if not words or not LOCAL_SET_RE.fullmatch(words[0][0] + "="):
        return env_reload(env)
    if len(words) > 1 and words[1][0] == "in" and not any(d for _w, d in words[2:]):
        alts = [(w, True) for w, _d in words[2:]] or None
    else:
        alts = [(None, False)]
    return env_assign(env, words[0][0], alts, certain)


def split_commands(text):
    """The commands of a hush command string in text order, keywords
    dropped. A command after && or || is taken as reached: which side runs
    depends on an exit status this script cannot know."""
    return [v for k, v in tokens(text) if k in ("cmd", "ccmd")]


def parse_hush(text):
    """The command string as a tree: ('cmd', command), ('cmd', command, True)
    for one after && or || that may be skipped, ('if', [(condition,
    body)], else-body or None) with one (condition, body) for the if and each
    elif, ('loop', condition, body, None) for while/until, ('loop',
    commands before do (none), body, header) for a for loop, and ('unsup',
    text) for syntax the walk does not follow. A keyword out of place is
    dropped; its commands stay in text order."""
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
            elif kind == "ccmd":
                items.append(("cmd", val, True))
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
            elif kind == "unsup":
                items.append(("unsup", val))
            elif kind == "for" or val in ("while", "until"):
                cond, i = block(i, {"do"})
                body, i = block(i + 1, {"done"})
                items.append(("loop", cond, body, val if kind == "for" else None))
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


def touched(sym, defines):
    """True when an environment file #defines or #undefs `sym` (its value
    there is not tracked)."""
    return any(name == sym for name, _ in defines)


def cond_value(expr, look, defines):
    """eval_cond, but None when the expression names a symbol an environment
    file #defines or #undefs."""
    if any(touched(w, defines) for w in re.findall(r"[A-Za-z_]\w*", expr)):
        return None
    return eval_cond(expr, look)


def read_env(path, look, include_dirs, warns, unread, depth=0, env=None, base_certain=True,
             defines=None):
    """Return {name: (value, certain, alternatives)} from a .env file.
    `value` and `certain` are those of the last assignment read; an
    assignment under an unresolved #if is uncertain. `alternatives` lists
    every (value, certain) the variable may hold: an uncertain assignment
    adds one, a certain one replaces them all. An #include is read into the
    same `env` where it stands, so its assignments and += appends act on the
    values set before it, and under an unresolved #if (`base_certain`
    False) every assignment in it is uncertain. Each active #include that
    is not read is appended to `unread`, and each active #define or #undef
    to `defines` as (name, "path:line"). An #ifdef or #ifndef on a symbol
    other than CONFIG_, or a condition on a symbol in `defines`, is
    unresolved: both branches are read, as uncertain."""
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
    if defines is None:
        defines = []
    stack = []
    taking, certain = True, base_certain
    for n, line in lines:
        s = line.strip()
        if s.startswith("#"):
            d = re.match(r"#\s*(\w+)\s*(.*)$", s)
            directive, arg = (d.group(1), d.group(2).strip()) if d else ("", "")
            if directive in ("ifdef", "ifndef", "if"):
                if directive == "if":
                    val = cond_value(arg, look, defines)
                else:
                    # Only CONFIG_ symbols are known: any other may be
                    # defined by a header the scan does not read, and one
                    # the environment files #define or #undef is not
                    # tracked, so both branches are read.
                    sym = arg.split()[0] if arg.split() else ""
                    if sym.startswith("CONFIG_") and not touched(sym, defines):
                        val = look.defined(sym[len("CONFIG_"):])
                    else:
                        val = None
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
                    nval = cond_value(arg, look, defines)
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
                    read_env(found, look, include_dirs, warns, unread, depth + 1, env, certain,
                             defines)
                else:
                    warns.append(f"WARN env: {path}:{n}: #include <{name}> not read")
                    unread.append(f"{path}:{n}")
            elif directive in ("define", "undef") and taking:
                d = re.match(r"[A-Za-z_]\w*", arg)
                if d:
                    defines.append((d.group(0), f"{path}:{n}"))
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


def macro_uses(env, defines, warns, unread):
    """The .env file goes through the C preprocessor: a name #defined in it,
    or a CONFIG_ symbol of config.h, is replaced wherever it stands as a
    word of a variable name or value (`#define START source` makes
    `bootcmd=START ${loadaddr}` source first). What it becomes is not
    followed, so each such use leaves the environment unexamined in part
    and is appended to `unread` (no env item is CLOSED)."""
    where = dict(defines)
    for var, (_, _, alts) in sorted(env.items()):
        texts = [var] + [a for a, _ in alts]
        for word in sorted({w for t in texts for w in re.findall(r"[A-Za-z_]\w*", t)}):
            if word in where:
                warns.append(f"WARN env: {where[word]}: macro {word} is used in "
                             f"{var}, its expansion not followed")
                unread.append(where[word])
            elif word.startswith("CONFIG_"):
                warns.append(f"WARN env: {word} is used in {var}, its expansion not followed")
                unread.append(word)


def expand_head(seg, env, seen):
    """The segment with a ${var} command name replaced by each value the
    variable may hold: [(segment, certain, var or None)]. A variable in
    `seen` is not expanded again. A value not followed (None) leaves the
    segment unexpanded and uncertain: its command name is unresolved."""
    m = re.match(r"^\$\{?(\w+)\}?(.*)$", seg, re.S)
    alts = env_lookup(env, m.group(1)) if m and m.group(1) not in seen else None
    if alts is None:
        return [(seg, True, None)]
    return [(seg, False, None) if v is None else (v.strip() + m.group(2), c, m.group(1))
            for v, c in alts]


# A key of the run-time environment: after a command that may replace the
# whole environment (env import, env default, ...), every variable not set
# since may hold a value this script does not follow.
ANY_VAR = "*"
# A key of an environment in which a variable unset before an assignment
# that may not run may still be unset (it expands to nothing), not unknown.
UNSET_EMPTY = "\0"
# Commands that set the variable named by their first argument to a value
# this script does not follow.
UNFOLLOWED_SETTERS = ("setexpr", "askenv", "editenv")
# env subcommands that may replace any variable.
ENV_RELOADS = ("import", "default", "load", "select")
# env subcommands that write no variable.
ENV_READS = ("print", "exists", "save", "erase", "info", "export", "grep")
# A hush `name=value` word: a shell variable, looked up like the environment.
LOCAL_SET_RE = re.compile(r"([A-Za-z_]\w*)=(.*)", re.S)
# A command name that starts with an expansion.
HEAD_RE = re.compile(r"\$\{?(\w+)\}?(.*)", re.S)


def env_lookup(env, name):
    """The (value, certain) alternatives a variable may hold at run time, a
    value None being one not followed; None when it is unset."""
    if name in env:
        return env[name][2]
    if ANY_VAR in env:
        return [(None, False)]
    return None


def dedupe(alts):
    out = []
    for a in alts:
        if a not in out:
            out.append(a)
    return out


def env_assign(env, name, alts, certain):
    """A copy of `env` with `name` set at run time to the alternatives
    `alts` (None: unset). When the assignment is uncertain the variable may
    also keep the values it held, and an unset one may hold anything."""
    new = dict(env)
    if certain:
        if alts is None:
            new.pop(name, None)
        else:
            new[name] = (alts[0][0] or "", all(c for _v, c in alts), alts)
        return new
    old = env_lookup(env, name) or [("" if UNSET_EMPTY in env else None, False)]
    alts = dedupe([(v, False) for v, _c in old + (alts or [(None, False)])])
    new[name] = (alts[0][0] or "", False, alts)
    return new


def env_reload(env):
    """A copy of `env` after a command that may replace any variable."""
    new = {n: (v, False, dedupe([(a, False) for a, _c in alts] + [(None, False)]))
           for n, (v, _c, alts) in env.items()}
    new[ANY_VAR] = ("", False, [(None, False)])
    return new


def env_merge(a, b):
    """The run-time environment after either of two paths (None: no path)."""
    if a is None or a is b:
        return b
    if b is None:
        return a
    out = {}
    for name in sorted(set(a) | set(b)):
        if a.get(name) == b.get(name):
            out[name] = a[name]
            continue
        alts = dedupe([(v, False) for v, _c in
                       (env_lookup(a, name) or [(None, False)])
                       + (env_lookup(b, name) or [(None, False)])])
        out[name] = (alts[0][0] or "", False, alts)
    return out


def shell_words(seg):
    """The words of one command with hush quoting removed: [(word,
    dynamic)], dynamic when the word has a $ expansion outside single
    quotes (its value is only known at run time)."""
    words, cur, dyn, quote, started = [], [], False, None, False
    i = 0
    while i < len(seg):
        ch = seg[i]
        if quote:
            if ch == quote:
                quote = None
            elif quote == '"' and ch == "\\" and seg[i + 1:i + 2] in ('"', "\\", "$", "`"):
                i += 1
                cur.append(seg[i])
            else:
                dyn = dyn or (ch == "$" and quote == '"')
                cur.append(ch)
        elif ch in "\"'":
            quote, started = ch, True
        elif ch == "\\" and i + 1 < len(seg):
            i += 1
            cur.append(seg[i])
            started = True
        elif ch.isspace():
            if started:
                words.append(("".join(cur), dyn))
            cur, dyn, started = [], False, False
        else:
            dyn = dyn or ch == "$"
            cur.append(ch)
            started = True
        i += 1
    if started:
        words.append(("".join(cur), dyn))
    return words


def env_effect(words, env, certain):
    """The run-time environment after one command of shell_words `words`.
    setenv, env set and env delete are followed; a value with a $
    expansion, and setexpr, askenv, env ask and env edit, give the variable
    a value not followed; env import, default, load and select, or a name
    that is itself an expansion, may change any variable. Any other command
    (bar the few that write nothing) may set the variables its literal
    arguments name, and the ones a load or network command sets: their
    values are not followed after it."""
    if not words:
        return env
    cmd, args = cmd_name(words[0][0]), words[1:]
    if cmd == "env" and args:
        sub, args = cmd_name(args[0][0]), args[1:]
        if sub in ENV_RELOADS:
            return env_reload(env)
        if sub in ENV_READS:
            return env
        cmd = {"set": "setenv", "delete": "delete", "ask": "askenv",
               "edit": "editenv"}.get(sub, "")
        if not cmd:
            # A subcommand not modelled, or an abbreviation (env im runs
            # env import): any variable may change.
            return env_reload(env)
    cmd = cmd.split(".")[0]
    if cmd in NO_ENV_WRITE:
        return env
    if cmd not in ("setenv", "delete") + UNFOLLOWED_SETTERS:
        return env_unknown(args, env)
    flags = [w for w, _d in args if w.startswith("-")]
    args = [a for a in args if not a[0].startswith("-")]
    if cmd == "setenv" and "-e" in flags:
        return env  # a UEFI variable, not the U-Boot environment
    names = args if cmd == "delete" else args[:1]
    if not names or any(d for _w, d in names):
        return env_reload(env) if names else env
    for name, _d in names:
        if cmd == "delete" or (cmd == "setenv" and len(args) == 1):
            alts = None
        elif cmd == "setenv" and not any(d for _w, d in args[1:]):
            alts = [(" ".join(w for w, _d in args[1:]), True)]
        else:
            alts = [(None, False)]
        env = env_assign(env, name, alts, certain)
    return env


def env_unknown(args, env):
    """The run-time environment after a command this script does not model:
    each variable a literal argument names, and each load or network
    output, may hold a value not followed."""
    names = LOAD_OUTPUTS + tuple(w for w, d in args if not d and not w.startswith("-"))
    for name in dedupe(list(names)):
        env = env_assign(env, name, [(None, False)], False)
    return env


def hush_locals(words, env, certain):
    """Leading hush `name=value` words: (the words left, the run-time
    environment with each name set). A value with a $ expansion is not
    followed."""
    while words:
        m = LOCAL_SET_RE.fullmatch(words[0][0])
        if not m:
            break
        alts = [(None, False)] if words[0][1] else [(m.group(2), True)]
        env = env_assign(env, m.group(1), alts, certain)
        words = words[1:]
    return words, env


def abbreviates(name):
    """True when `name` is a proper prefix of a hand-off, run or setter
    command name: U-Boot may run that command."""
    return (name not in CONTROL_CMDS + PREFIX_CMDS
            and any(c.startswith(name) for c in CONTROL_CMDS))


def autostarts(env):
    """True when `autostart` may be yes (U-Boot reads y, t or 1 as yes),
    None when its value is not followed, False otherwise."""
    alts = env_lookup(env, "autostart") or []
    if any(v is not None and v.strip()[:1] in ("y", "Y", "t", "T", "1") for v, _c in alts):
        return True
    return None if any(v is None for v, _c in alts) else False


def handoff(plain, env):
    """For a command's words: True when it starts code with no AHAB check,
    None when it may (its `autostart` is not followed), False otherwise.
    Names are matched as U-Boot looks them up: up to the first dot, and a
    subcommand by any prefix of its name (cpu 1 rel, rproc sta.x)."""
    cmd = cmd_name(plain[0])
    subs = [cmd_name(w) for w in plain[1:]]
    if cmd in UNAUTH_CMDS + JUMP_CMDS:
        return True
    if cmd in RAW_BOOT_CMDS:
        return not authenticates(plain)
    if cmd == "cpu" and any(s and "release".startswith(s) for s in subs):
        return True
    if cmd == "rproc" and subs[:1] and subs[0] and "start".startswith(subs[0]):
        return True
    if cmd in AUTOSTART_CMDS:
        return autostarts(env)
    return False


def cmd_name(word):
    """A command word as U-Boot looks it up: the part before the first dot
    (go.l runs go, auth_cntr.x runs auth_cntr)."""
    return word.split(".", 1)[0]


def named(words):
    """shell_words with a literal command name cut at its first dot."""
    if not words or words[0][1]:
        return words
    return [(cmd_name(words[0][0]), False)] + list(words[1:])


class Failed:
    """The run-past state after an authentication (auth_cntr, or a
    booti/bootz/bootm of ${cntr_addr}): only its failure runs past it, and
    what runs there is walked like any other command. `cert` is the
    certainty of running past, as for a plain state."""

    __slots__ = ("cert",)

    def __init__(self, cert):
        self.cert = bool(cert)

    def __eq__(self, other):
        return isinstance(other, Failed) and other.cert == self.cert

    def __hash__(self):
        return hash(("Failed", self.cert))

    def __repr__(self):
        return f"Failed({self.cert})"


def certainty(p):
    """The certainty of a run-past state that is not None."""
    return p.cert if isinstance(p, Failed) else p


def holds(p, cert):
    """State `p` with certainty `cert` added; a Failed state stays one."""
    if isinstance(p, Failed):
        return Failed(p.cert and cert)
    return p and cert


def after_failure(p):
    """State `p` reached only after an authentication failed."""
    return p if p is None else Failed(certainty(p))


def ends(past):
    """True when no alternative runs past the boot command, but after an
    authentication failed (U-Boot then stops at its prompt)."""
    return past is None or (isinstance(past, Failed) and past.cert)


def merge(a, b):
    """Two run-past states: None (no alternative runs past), Failed (only
    after an authentication failed), or the certainty."""
    if a is None:
        return b
    if b is None:
        return a
    if isinstance(a, Failed) and isinstance(b, Failed):
        return Failed(a.cert and b.cert)
    return certainty(a) and certainty(b)


def first_path(name, env, chain, seen, certain=True):
    """Walk every value the variable may hold, in text order, and `run` into
    others. Returns (hits, past, env): hits lists ('unauth'|'ahab', cmd,
    chain, certain) for the first boot path each alternative reaches; past
    is None when every alternative reaches one, else the certainty of
    running past; env is the run-time environment after it. A value not
    followed may run anything: the walk runs past it, uncertain."""
    alts = env_lookup(env, name)
    if alts is None or name in seen:
        return [], certain, env
    hits, past, out = [], None, None
    for value, cert in alts:
        if value is None:
            p, e = False, env
        else:
            h, p, e = first_path_text(value, env, chain + [name], seen | {name},
                                      holds(certain, cert))
            hits += h
        if p is not None:
            past, out = merge(past, p), env_merge(out, e)
    return hits, past, (env if out is None else out)


def authenticates(words):
    """True when the command authenticates a container: auth_cntr, or a
    booti/bootz/bootm of ${cntr_addr}. A command that only names sec_boot or
    ${cntr_addr} (a test, a setenv, a load) authenticates nothing."""
    if not words:
        return False
    cmd = cmd_name(words[0])
    if cmd in AUTH_CMDS:
        return True
    return (cmd in RAW_BOOT_CMDS and len(words) > 1
            and CNTR_ADDR_RE.fullmatch(words[1]) is not None)


def first_path_text(text, env, chain, seen, certain=True):
    """first_path for a command string: (hits, past, env). Each branch of an
    if is walked; the walk runs past the if when any branch, or a missing
    else, runs past it."""
    return walk_items(parse_hush(text), env, chain, seen, certain)


def walk_items(items, env, chain, seen, past):
    """first_path over a parse_hush tree, entered with `past` and the
    run-time environment `env`: (hits, past, env). A command after && or ||
    may be skipped: the walk also runs past it with what held before it."""
    hits = []
    for item in items:
        if past is None:
            break
        if item[0] == "cmd":
            h, p, e = walk_command(item[1], env, chain, seen, past)
            hits += h
            if len(item) > 2:
                e = env if p is None else env_merge(env, e)
                p = merge(p, past)
            past, env = p, e
        elif item[0] == "if":
            p, pe, out, oute = past, env, None, None
            for cond, body in item[1]:
                h, p, pe = walk_items(cond, pe, chain, seen, p)
                hits += h
                if p is None:
                    break
                h, b, be = walk_items(body, pe, chain, seen, p)
                hits += h
                if b is not None:
                    out, oute = merge(out, b), env_merge(oute, be)
            else:
                if item[2] is None:
                    out, oute = merge(out, p), env_merge(oute, pe)
                else:
                    h, e, ee = walk_items(item[2], pe, chain, seen, p)
                    hits += h
                    if e is not None:
                        out, oute = merge(out, e), env_merge(oute, ee)
            past, env = out, (env if oute is None else oute)
        elif item[0] == "unsup":
            past, env = False, env_reload(env)
        else:
            h, past, env = walk_loop(item, env, chain, seen, past)
            hits += h
    return hits, past, env


def walk_loop(item, env, chain, seen, past):
    """walk_items for a ('loop', condition, body, header) item: (hits,
    past, env). The loop may end at every test of its condition (a for
    loop: before each word, its list may be empty), so the walk runs past
    the loop with what held there; the body runs again with what its last
    pass left, until no new value or certainty appears. Eight passes
    without that end may change anything."""
    _kind, cond, body, header = item
    hits, out, oute = [], None, None
    for _round in range(8):
        h, p, ce = walk_items(cond, env, chain, seen, past)
        hits += h
        if p is None:
            break
        out, oute = merge(out, p), env_merge(oute, ce)
        if header is not None:
            ce = for_assign(header, ce, True)
        h, b, be = walk_items(body, ce, chain, seen, p)
        hits += h
        if b is None:
            break
        nxt, nenv = merge(past, b), env_merge(env, be)
        if nxt == past and nenv == env:
            break
        past, env = nxt, nenv
    else:
        out, oute = (None if out is None else False), env_reload(oute)
    return hits, out, (env if oute is None else oute)


def walk_command(seg, env, chain, seen, past):
    """first_path for one command reached with `past`: (hits, past, env).
    Every hand-off (handoff) is an unauthenticated hit. A command name, or
    a `run` target, that is an expansion nothing resolves, an abbreviation
    of a hand-off, run or setter, or a menu may run anything: the walk runs
    past it, uncertain, and no variable is known after it. boot and bootd
    run bootcmd. An authentication is no hand-off: it may fail and return,
    so the walk runs past it in a Failed state, and a fallback after it
    (||, ;, an else, the next run target) is walked; past a Failed state
    every command stays in one."""
    if isinstance(past, Failed):
        hits, p, e = walk_command(seg, env, chain, seen, past.cert)
        return hits, after_failure(p), e
    hits, nxt, out = [], None, None
    for s, cert, alias in expand_head(seg, env, seen):
        cert = past and cert
        words, e = hush_locals(shell_words(s), env, cert)
        words = named(words)
        plain = [w for w, _d in words]
        p = cert
        if alias:
            h, p, e = first_path_text(s, env, chain, seen | {alias}, cert)
            hits += h
        elif not plain:
            pass
        elif authenticates(plain):
            hits.append(("ahab", s, chain, cert))
            p = Failed(cert)
        elif handoff(plain, e):
            hits.append(("unauth", plain[0], chain, cert))
            p = None
        elif plain[0] in END_CMDS:
            p = None
        elif words[0][1] or abbreviates(plain[0]) or plain[0] in RUNS_ANY:
            p, e = False, env_reload(e)
        elif plain[0] == "run":
            for var, dyn in words[1:]:
                if p is None:
                    break
                if dyn:
                    p = False
                    continue
                h, p, e = first_path(var, e, chain, seen, p)
                hits += h
        elif plain[0] in ("boot", "bootd"):
            if "bootcmd" in seen or env_lookup(e, "bootcmd") is None:
                p = False
            else:
                h, p, e = first_path("bootcmd", e, chain, seen, p)
                hits += h
        else:
            if handoff(plain, e) is None:
                p = False
            e = env_effect(words, e, cert)
        if p is not None:
            nxt, out = merge(nxt, p), env_merge(out, e)
    return hits, nxt, (env if out is None else out)


def commands(value, env, seen=frozenset()):
    """Every command a command string may run, its ${var} command name
    expanded with each value the variable may hold, through aliases:
    shell_words lists with leading hush assignments dropped, or None for a
    command whose name is an expansion not followed. An unset variable
    expands to nothing: the next word is the command name. A string with
    syntax the walk does not follow (unsupported) also gives None."""
    if unsupported(value):
        yield None
    for seg in split_commands(value):
        words, _e = hush_locals(shell_words(seg), env, False)
        if not words:
            continue
        m = HEAD_RE.fullmatch(words[0][0]) if words[0][1] else None
        if m is None:
            yield named(words)
            continue
        name, glued = m.groups()
        if name in seen:
            yield None
            continue
        tail = glued + " " + " ".join(w for w, _d in words[1:])
        for v, _c in env_lookup(env, name) or [("", True)]:
            if v is None:
                yield None
            else:
                yield from commands(v.strip() + tail, env, seen | {name})


def raw_boot_in(value, env):
    """'raw' when a command string starts code with no AHAB check (a
    booti/bootz/bootm off anything but ${cntr_addr}, a JUMP_CMDS command,
    cpu release, rproc start, or a load with autostart yes), directly or
    through a ${var} command name of any value; 'unknown' when a command
    name is an expansion whose value is not followed, or an abbreviation of
    a hand-off; None otherwise."""
    state = None
    for words in commands(value, env):
        if words is None or words[0][1] or abbreviates(words[0][0]):
            state = state or "unknown"
            continue
        plain = [w for w, _d in words]
        got = False if plain[0] in UNAUTH_CMDS else handoff(plain, env)
        if got:
            return "raw"
        if got is None:
            state = state or "unknown"
    return state


def wide_env(env):
    """`env` with every value a run-time writer anywhere in it may give a
    variable (an assignment that may or may not run), read again until no
    new value appears; eight rounds without that end may change anything.
    A command whose name is an expansion not followed may change anything."""
    wide = dict(env)
    wide[UNSET_EMPTY] = ("", True, [])
    for _round in range(8):
        new = wide
        for name in sorted(wide):
            for v, _c in wide[name][2]:
                for kind, seg in tokens(v or ""):
                    if kind == "for":
                        new = for_assign(seg, new, False)
                    elif kind in ("cmd", "ccmd"):
                        _w, new = hush_locals(shell_words(seg), new, False)
                for words in commands(v or "", wide):
                    if words is None or words[0][1] or abbreviates(words[0][0]):
                        new = env_reload(new)
                    else:
                        new = env_effect(words, new, False)
        if new == wide:
            return wide
        wide = new
    return env_reload(wide)


def bare_alias(value):
    """True when a value is one literal command word naming a raw boot or
    jump command (kboot=booti, kboot=go.l): an alias that boots nothing
    itself. A value with any argument (booti.x ${loadaddr}), more than one
    command, or syntax the walk does not follow is not an alias."""
    if unsupported(value):
        return False
    segs = split_commands(value)
    if len(segs) != 1:
        return False
    words = shell_words(segs[0])
    return (len(words) == 1 and not words[0][1]
            and cmd_name(words[0][0]) in RAW_BOOT_CMDS + JUMP_CMDS)


def raw_boots(env):
    """(raw, unknown): the variables that, in any value they may hold at run
    time (wide_env), start code with no AHAB check, and the others with a
    command name whose value is not followed. A value that is the bare
    command (an alias such as kboot=booti or kboot=go.l, bare_alias) boots
    nothing itself; the variables that use it are listed. A value with
    arguments (rescue=booti.x ${loadaddr}) is read as any other."""
    wide = wide_env(env)
    raw, unknown = [], []
    for name in sorted(n for n in wide if n not in (ANY_VAR, UNSET_EMPTY)):
        states = {raw_boot_in(v, wide) for v, _c in wide[name][2]
                  if v is not None and not bare_alias(v)}
        if "raw" in states:
            raw.append(name)
        elif "unknown" in states:
            unknown.append(name)
    return raw, unknown


def env_items(env, look, incomplete=False):
    """The three --env items: (state, item, got, want, section, owner Q).
    With `incomplete` (an active #include was not read, or a macro is used
    in the environment) no item is CLOSED:
    the unread file may set sec_boot, change bootcmd or hold a raw boot."""
    rows = env_items_read(env, look)
    if incomplete:
        rows = [("UNKNOWN" if r[0] == "CLOSED" else r[0],) + r[1:] for r in rows]
    return rows


def preboot_path(env, look):
    """first_path of the preboot command (CONFIG_USE_PREBOOT), which U-Boot
    runs before the boot command: (hits, past, env). past is the state the
    boot command starts in: an authentication that failed in preboot only
    ends preboot, the boot command still runs. When CONFIG_USE_PREBOOT is
    not known, preboot may or may not run: both are merged."""
    use = look.bool("USE_PREBOOT")
    if use == "n":
        return [], True, env
    if "preboot" in env:
        hits, past, out = first_path("preboot", env, [], set())
    else:
        cmd = look.value("PREBOOT")
        if cmd in (None, "n", ""):
            return [], True, env
        hits, past, out = first_path_text(cmd, env, ["CONFIG_PREBOOT"], set())
    if isinstance(past, Failed):
        past = past.cert
    if use is None:
        past, out = merge(True, past), env_merge(env, out)
    return hits, past, out


def boot_path(env, look):
    """first_path of what autoboot runs: preboot, then bootcmd (or
    CONFIG_BOOTCOMMAND) in the environment preboot leaves, and altbootcmd in
    its place when CONFIG_BOOTCOUNT_LIMIT may be on. After a command that
    may replace any variable (env import), bootcmd and altbootcmd may hold
    a value not followed. (hits, past, preboot hits)."""
    pre_hits, start, env = preboot_path(env, look)
    if start is None:
        return pre_hits, None, pre_hits
    if "bootcmd" in env:
        hits, past, _env = first_path("bootcmd", env, [], set(), start)
    else:
        cmd = look.value("BOOTCOMMAND")
        reloaded = env_lookup(env, "bootcmd") is not None
        hits, past, _env = (first_path_text(cmd, env, ["CONFIG_BOOTCOMMAND"], set(),
                                            holds(start, not reloaded))
                            if cmd not in (None, "n") else ([], False, env))
        if reloaded:
            past = merge(past, False)
    if look.bool("BOOTCOUNT_LIMIT") != "n" and env_lookup(env, "altbootcmd") is not None:
        alt_hits, alt_past, _env = first_path("altbootcmd", env, [], set(), start)
        hits, past = hits + alt_hits, merge(past, alt_past)
    return pre_hits + hits, past, pre_hits


def env_items_read(env, look):
    """The three --env items from the environment as read. A preboot that
    reaches an unauthenticated path, or changes sec_boot, leaves the
    sec_boot and raw-boot items UNKNOWN rather than CLOSED: what it runs
    may change either."""
    hits, past, pre_hits = boot_path(env, look)
    pre_open = any(h[0] == "unauth" for h in pre_hits)
    _h, _p, pre_env = preboot_path(env, look)
    rows = []
    if "sec_boot" in env:
        value, cert = env["sec_boot"][:2]
        state = "UNKNOWN" if not cert else ("CLOSED" if value == "yes" else "OPEN")
        if state == "CLOSED" and (pre_open or pre_env.get("sec_boot") != env["sec_boot"]):
            state, value = "UNKNOWN", value + "(preboot)"
        rows.append((state, "env:sec_boot", value, "yes", "5.1", 2))
    else:
        rows.append(("UNKNOWN", "env:sec_boot", "unset", "yes", "5.1", 2))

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
        elif ends(past) and all(h[3] for h in hits):
            state = "CLOSED"
        else:
            state = "UNKNOWN"
        rows.append((state, "env:bootcmd-order", got, "AHAB-path-first", "5.3", 4))

    raw, unknown = raw_boots(env)
    if raw:
        rows.append(("OPEN", "env:raw-boot", ",".join(raw), "none", "5.3", 4))
    elif pre_open:
        rows.append(("UNKNOWN", "env:raw-boot", "preboot-runs-unauthenticated",
                     "none", "5.3", 4))
    else:
        rows.append(("UNKNOWN" if unknown else "CLOSED", "env:raw-boot",
                     ",".join(unknown) if unknown else "none", "none", "5.3", 4))
    return rows


def line(state, item, got, want, section, q):
    ref = f"§{section}" + (f", owner Q{q}" if q else "")
    return f"{state} {item} got={show(got)} want={want} ({ref})"


def main(argv):
    ap = argparse.ArgumentParser(
        prog="uboot-posture-check.py",
        description="Report a U-Boot build's closed-device posture "
                    "(boot-container architecture.md, Product U-Boot) from its "
                    "configuration.")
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
        warns, unread, defines = [], [], []
        env = (read_env(args.env, look, args.include_dir, warns, unread, defines=defines)
               if args.env else None)
        if env is not None:
            macro_uses(env, defines, warns, unread)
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
