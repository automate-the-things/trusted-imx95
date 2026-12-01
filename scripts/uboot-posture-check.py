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
        return ("OPEN" if unauth_in(got) else "CLOSED"), got
    raise ValueError(kind)


# ---- the default environment -------------------------------------------

def split_commands(text):
    """Split a hush command string on ; and newlines outside quotes, and
    drop the if/then/else/elif/while/do keywords that start a segment."""
    segs, cur, quote = [], [], None
    for ch in text:
        if quote:
            cur.append(ch)
            if ch == quote:
                quote = None
        elif ch in "\"'":
            quote = ch
            cur.append(ch)
        elif ch in ";\n":
            segs.append("".join(cur))
            cur = []
        else:
            cur.append(ch)
    segs.append("".join(cur))
    out = []
    for seg in segs:
        seg = seg.strip()
        while True:
            m = re.match(r"^(if|then|else|elif|while|until|do)\b\s*(.*)$", seg)
            if not m:
                break
            seg = m.group(2)
        if seg and seg not in ("fi", "done"):
            out.append(seg)
    return out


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


def read_env(path, look, include_dirs, warns, unread, depth=0):
    """Return {name: (value, certain)} from a .env file. Each active
    #include that is not read is appended to `unread`."""
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except (OSError, UnicodeDecodeError) as err:
        raise UsageError(str(err)) from err
    # Drop /* */ comments, keeping their newlines so line numbers hold.
    text = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), text, flags=re.S)
    # Join backslash continuations; each joined line keeps its first number.
    lines, buf, start = [], "", None
    for n, line in enumerate(text.splitlines(), 1):
        if start is None:
            start = n
        if line.endswith("\\"):
            buf += line[:-1] + " "
            continue
        lines.append((start, buf + line))
        buf, start = "", None
    if buf:
        lines.append((start, buf))
    env = {}
    # Each frame: [taking, certain, any_branch_taken, parent_taking, parent_certain].
    stack = []
    taking, certain = True, True
    last = None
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
                    for k, v in read_env(found, look, include_dirs, warns, unread,
                                         depth + 1).items():
                        env[k] = (v[0], v[1] and certain)
                else:
                    warns.append(f"WARN env: {path}:{n}: #include <{name}> not read")
                    unread.append(f"{path}:{n}")
            last = None
            continue
        if not s:
            last = None
            continue
        if line[:1] in (" ", "\t"):
            if last and taking:
                value, cert = env[last]
                env[last] = (value + " " + s, cert)
            continue
        m = re.match(r"^([A-Za-z0-9_.\-]+)(\+?=)(.*)$", s)
        if not m:
            raise UsageError(f"{path}:{n}: not an environment line: {s[:60]}")
        if not taking:
            last = None
            continue
        name, op, value = m.groups()
        if op == "+=" and name in env:
            value = env[name][0] + value
        env[name] = (value, certain)
        last = name
    if stack:
        raise UsageError(f"{path}: #if without #endif")
    return env


def expand_head(seg, env):
    """Replace a ${var} command name by the variable's one-word default."""
    m = re.match(r"^\$\{?(\w+)\}?(.*)$", seg)
    if m and m.group(1) in env:
        value = env[m.group(1)][0].strip()
        if value and len(value.split()) == 1:
            return value + m.group(2)
    return seg


def first_path(name, env, chain, seen):
    """Walk the variable's commands in text order and `run` into others.
    Returns ('unauth', cmd, chain), ('ahab', cmd, chain) or None."""
    if name not in env or name in seen:
        return None
    seen = seen | {name}
    chain = chain + [name]
    return first_path_text(env[name][0], env, chain, seen)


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


def first_path_text(text, env, chain, seen):
    for seg in split_commands(text):
        seg = expand_head(seg, env)
        words = seg.split()
        if authenticates(words):
            return ("ahab", seg, chain)
        if words and words[0] in UNAUTH_CMDS:
            return ("unauth", words[0], chain)
        if words and words[0] == "run":
            for var in words[1:]:
                hit = first_path(var.strip("${}"), env, chain, seen)
                if hit:
                    return hit
    return None


def raw_boots(env):
    """Variables that boot an image with booti/bootz/bootm off ${cntr_addr}.
    A variable whose whole value is the bare command (an alias such as
    kboot=booti) boots nothing itself; the variables that use it are listed."""
    out = []
    for name in sorted(env):
        if env[name][0].strip() in RAW_BOOT_CMDS:
            continue
        for seg in split_commands(env[name][0]):
            words = expand_head(seg, env).split()
            if words and words[0] in RAW_BOOT_CMDS:
                target = words[1] if len(words) > 1 else ""
                if not CNTR_ADDR_RE.fullmatch(target):
                    out.append(name)
                    break
    return out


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
        value, cert = env["sec_boot"]
        state = "UNKNOWN" if not cert else ("CLOSED" if value == "yes" else "OPEN")
        rows.append((state, "env:sec_boot", value, "yes", "5.1", 2))
    else:
        rows.append(("UNKNOWN", "env:sec_boot", "unset", "yes", "5.1", 2))

    if "bootcmd" in env:
        hit = first_path("bootcmd", env, [], set())
        uncertain = not env["bootcmd"][1]
    else:
        cmd = look.value("BOOTCOMMAND")
        hit = (first_path_text(cmd, env, ["CONFIG_BOOTCOMMAND"], set())
               if cmd not in (None, "n") else None)
        uncertain = cmd in (None, "n")
    if hit is None:
        rows.append(("UNKNOWN", "env:bootcmd-order", "no-boot-path-found",
                     "AHAB-path-first", "5.3", 4))
    else:
        kind, cmd, chain = hit
        got = ("ahab-first" if kind == "ahab" else cmd + "-first") + "(" + ">".join(chain) + ")"
        state = "CLOSED" if kind == "ahab" else "OPEN"
        if uncertain and state == "CLOSED":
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
