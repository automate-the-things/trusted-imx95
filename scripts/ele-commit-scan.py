#!/usr/bin/env python3
"""ele-commit-scan.py: find every path that sends the enclave's anti-rollback
commit request, in a U-Boot source tree, in U-Boot default-environment files
and in this repository, and say whether any of them runs without an operator.

Report only (#359; docs/boot-container/ele-commit-path.md). The script reads
files; it writes nothing and fetches nothing.

Findings, one line each:
  DEFINE   a definition, prototype or command entry of a name, or the message
           id inside the function that sends it;
  MANUAL   a send only an operator reaches: a call from the command handler, or
           the command in an environment variable nothing automatic runs;
  AUTO     a send on a path that runs without an operator: any other C caller,
           or the command reached from bootcmd, preboot or altbootcmd;
  UNKNOWN  a place the scanner cannot judge: a macro body, no enclosing
           function, a variable whose value is not known, a boot script the
           environment does not hold, an include not read, the depth limit;
  REPO     a use in this repository's files: reported, not judged;
  INFO     a mention in a comment of this repository's files.

Exit 0 in report mode; with --strict, 1 when any finding is AUTO or UNKNOWN;
2 on a usage error or a missing or unreadable input.
"""

import argparse
import bisect
import collections
import os
import re
import subprocess
import sys

# The names, read in U-Boot at boot-container/inputs.lock's uboot_commit
# (bb41975aeb4cbd153b49c9fd62da1d64cd65968d, archive SHA-256 checked) by this
# scanner run on the tree; the library call in imx-secure-enclave at
# secure-key-handling/ele-lib.lock's ELE_COMMIT (463845060a79dd9a6d39db3b3d8dff
# 60225b9dfd). docs/boot-container/ele-commit-path.md has the full read.
# Columns: name, kind, role, citation. Roles: command (the operator's command),
# handler (its C handler: a call from it is MANUAL), sender (the C function that
# builds and sends the message: the message id inside it is part of its
# definition), message (the message id), library (the enclave user library).
NAMES = (
    ("ahab_commit", "command", "command",
     "uboot-imx bb41975a arch/arm/mach-imx/ele_ahab.c:819 (U_BOOT_CMD)"),
    ("do_ahab_commit", "C function", "handler",
     "uboot-imx bb41975a arch/arm/mach-imx/ele_ahab.c:752"),
    ("ele_commit", "C function", "sender",
     "uboot-imx bb41975a drivers/misc/imx_ele/ele_api.c:703; prototype "
     "arch/arm/include/asm/mach-imx/ele_api.h:198"),
    ("ELE_COMMIT_REQ", "message id", "message",
     "uboot-imx bb41975a arch/arm/include/asm/mach-imx/ele_api.h:36"),
    ("hsm_commit", "library call", "library",
     "imx-secure-enclave 46384506 include/hsm/internal/hsm_commit.h:47; "
     "src/common/hsm_api/hsm_commit.c:16"),
)
ROLE = {row[0]: row[2] for row in NAMES}
COMMAND = next(row[0] for row in NAMES if row[2] == "command")
FUNCTION_ROLES = ("handler", "sender", "library")
REGISTRARS = ("U_BOOT_CMD", "U_BOOT_SUBCMD")

REPO_DIRS = ("scripts/", "platform-image/", "boot-container/",
             "secure-key-handling/", "system-manager/", "secure-world/")
REPO_FILES = ("Makefile",)
SELF = "scripts/ele-commit-scan.py"
ENV_ROOTS = ("bootcmd", "preboot", "altbootcmd")
MAX_DEPTH = 32
MAX_INCLUDE = 8
# Values one variable can hold before a conditional `+=` stops being followed.
MAX_VALUES = 64
# Readings of `${x} args...` (x's value followed by the args) per value.
EXPAND_LIMIT = 256
C_EXT = (".c", ".h")
C_LIKE = (".c", ".h", ".cc", ".cpp", ".go", ".rs")
SCRIPT_LOADERS = ("source", "sysboot", "pxe")
KEYWORDS = ("if", "then", "else", "elif", "fi", "do", "done", "while",
            "until", "!")
# Shell forms the scan does not model: reserved words at a command's start,
# and characters that open a group, a subshell or a function body.
RESERVED = ("case", "esac", "function", "select", "in")
GROUP = "{}()"
GROUP_WORDS = tuple(GROUP)
BLANKS = " \t"
# Characters a backslash escapes inside double quotes.
DQ_ESCAPES = "$\"\\`"
# env subcommands that replace variables wholesale, that only read, and that
# set one named variable to a value the scan does not follow.
ENV_RELOADS = ("import", "default", "load", "select")
ENV_READS = ("print", "exists", "save", "erase", "info", "export", "grep",
             "flags", "callbacks", "delete")
ENV_UNFOLLOWED = ("ask", "edit")
UNFOLLOWED_SETTERS = ("setexpr", "askenv", "editenv")
# Commands that write no variable; any other command may set its literal
# arguments (fdt get value, part uuid, ...) and the variables loads set.
NO_ENV_WRITE = ("echo", "test", "itest", "true", "false", "sleep", "printenv",
                "saveenv", "exit", "reset", "poweroff")
LOAD_OUTPUTS = ("filesize", "fileaddr", "bootfile", "ipaddr", "serverip",
                "gatewayip", "netmask", "hostname", "rootpath", "dnsip",
                "dnsip2", "domain")
LOCAL_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", re.S)
CMD_NAME_RE = re.compile(r"[A-Za-z0-9_.-]+")
CONTROL_CMDS = (("run", "boot", "bootd", "bootflow", "setenv", "env", COMMAND)
                + UNFOLLOWED_SETTERS + SCRIPT_LOADERS)
CONFIG_ENV = {"CONFIG_BOOTCOMMAND": "bootcmd", "CONFIG_PREBOOT": "preboot"}


def word_re(names):
    alt = "|".join(re.escape(n) for n in names)
    return re.compile(r"(?<![A-Za-z0-9_])(" + alt + r")(?![A-Za-z0-9_])")


NAME_RE = word_re([row[0] for row in NAMES])
COMMAND_RE = word_re([COMMAND])
DEFINE_RE = re.compile(r"#\s*define\s+([A-Za-z_][A-Za-z0-9_]*)")
IDENT_END_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*$")
ATTR_END_RE = re.compile(r"\s(__[A-Za-z0-9_]*)\s*$")
TAG_RE = re.compile(r"\b(enum|struct|union)\s+$")
INCLUDE_RE = re.compile(r'#\s*include\s*[<"]([^>"]+)[>"]')
COND_RE = re.compile(r"#\s*(if|ifdef|ifndef|endif)\b")
ASSIGN_RE = re.compile(r"([A-Za-z0-9_.:/@-]+)(\+?)=(.*)$")
VAR_RE = re.compile(r"\$\{([A-Za-z0-9_.:@-]+)\}|\$([A-Za-z0-9_]+)")
CONFIG_RE = re.compile(r'(CONFIG_[A-Z0-9_]+)="((?:\\.|[^"\\])*)"')


class InputError(Exception):
    """A missing or unreadable input: exit 2."""


def read_text(path):
    try:
        with open(path, "rb") as fh:
            data = fh.read()
    except OSError as err:
        raise InputError(f"{path}: {err.strerror}") from err
    return data.decode("utf-8", errors="replace")


def blank(chars, start, end):
    for k in range(start, end):
        if chars[k] != "\n":
            chars[k] = " "


# ---------------------------------------------------------------- C sources

def c_mask(text):
    """Blank comments and the insides of string and character literals.

    Returns (code, comments, strings): code keeps every offset and newline;
    comments and strings are (start, end) spans in text.
    """
    chars = list(text)
    comments, strings = [], []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            comments.append((i, j))
            blank(chars, i, j)
            i = j
        elif text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            comments.append((i, j))
            blank(chars, i, j)
            i = j
        elif c in "\"'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            strings.append((i, j))
            blank(chars, i + 1, max(i + 1, j - 1))
            i = j
        else:
            i += 1
    return "".join(chars), comments, strings


def c_directives(code):
    """Preprocessor directives: (start, end, #define match or None)."""
    spans = []
    end = -1
    for m in re.finditer(r"(?m)^[ \t]*#", code):
        if m.start() < end:
            continue
        j = m.start()
        while True:
            e = code.find("\n", j)
            if e < 0:
                e = len(code)
                break
            if code[e - 1:e] == "\\" or code[e - 2:e] == "\\\r":
                j = e + 1
                continue
            break
        spans.append((m.start(), e, DEFINE_RE.match(code, m.end() - 1)))
        end = e
    return spans


def function_name(header):
    """The name a top-level brace block defines, or None (an initializer,
    a struct, an enum, a macro invocation with a body)."""
    h = header.rstrip()
    while True:
        m = ATTR_END_RE.search(h)
        if m and not h.endswith(")"):
            h = h[:m.start()].rstrip()
            continue
        if not h.endswith(")"):
            return None
        depth = 0
        k = len(h) - 1
        while k >= 0:
            if h[k] == ")":
                depth += 1
            elif h[k] == "(":
                depth -= 1
                if depth == 0:
                    break
            k -= 1
        if k < 0:
            return None
        m = IDENT_END_RE.search(h[:k])
        if not m:
            return None
        name = m.group(1)
        if name.startswith("__"):
            h = h[:m.start()].rstrip()
            continue
        if "=" in h[:m.start()]:
            return None
        return name


def c_blocks(flat):
    """Top-level brace blocks: (open, close, function name or None)."""
    blocks = []
    depth, head, start, func = 0, 0, 0, None
    for m in re.finditer(r"[{};]", flat):
        c, i = m.group(), m.start()
        if c == "{":
            if depth == 0:
                func = function_name(flat[head:i])
                start = i
            depth += 1
        elif c == "}":
            if depth > 0:
                depth -= 1
                if depth == 0:
                    blocks.append((start, i, func))
                    head = i + 1
        elif depth == 0:
            head = i + 1
    if depth > 0:
        blocks.append((start, len(flat), func))
    return blocks


def in_span(spans, starts, pos):
    k = bisect.bisect_right(starts, pos) - 1
    if k >= 0 and spans[k][0] <= pos < spans[k][1] + 1:
        return spans[k]
    return None


def called(code, end):
    """True when the name ending at end is followed by '(': a call, or at
    file scope a prototype or a definition."""
    rest = code[end:end + 256].lstrip()
    return rest.startswith("(")


def declares(flat, pos, end):
    """True when the name at flat[pos:end] is the name a file-scope
    declaration declares (`extern const u8 NAME;`, `int NAME = 1;`): a type
    word or '*' right before it, no '=' earlier in its statement, and '=',
    ';' or '[' right after it."""
    start = max(flat.rfind(c, 0, pos) for c in ";{}") + 1
    before = flat[start:pos]
    if "=" in before:
        return False
    before = before.rstrip()
    if not before or not (before[-1].isalnum() or before[-1] in "_*"):
        return False
    return flat[end:end + 256].lstrip()[:1] in ("=", ";", "[")


def registration(flat, pos):
    """True when pos is an argument of a U-Boot command registration macro
    (U_BOOT_CMD..., U_BOOT_SUBCMD...): the innermost open '(' before pos in
    the same statement belongs to one."""
    depth = 0
    k = pos - 1
    while k >= 0:
        c = flat[k]
        if c == ")":
            depth += 1
        elif c == "(":
            if depth == 0:
                m = IDENT_END_RE.search(flat, max(0, k - 64), k)
                return bool(m) and m.group(1).startswith(REGISTRARS)
            depth -= 1
        elif c in ";{}" and depth == 0:
            return False
        k -= 1
    return False


def c_findings(rel, text, comment_kind=None, plain_kind=None):
    """Findings of one C file. With plain_kind (the repository scan), every
    use outside a comment is plain_kind; comment mentions are comment_kind
    (None drops them)."""
    code, comments, strings = c_mask(text)
    hits = [(m.start(), m.group(1)) for m in NAME_RE.finditer(code)]
    for s, e in strings:
        hits += [(m.start(), COMMAND) for m in COMMAND_RE.finditer(text, s, e)]
    out = []
    if comment_kind:
        for s, e in comments:
            for m in NAME_RE.finditer(text, s, e):
                out.append((comment_kind, m.group(1), rel,
                            text.count("\n", 0, m.start()) + 1, ""))
    if plain_kind:
        for pos, name in hits:
            tag = TAG_RE.search(code, max(0, pos - 16), pos)
            out.append((plain_kind, name, rel, text.count("\n", 0, pos) + 1,
                        f"as {tag.group(1)} tag" if tag else ""))
        return out
    directives = c_directives(code)
    flat = list(code)
    for s, e, _ in directives:
        blank(flat, s, e)
    flat = "".join(flat)
    blocks = c_blocks(flat)
    dstarts = [d[0] for d in directives]
    bstarts = [b[0] for b in blocks]
    for pos, name in sorted(hits):
        line = text.count("\n", 0, pos) + 1
        d = in_span(directives, dstarts, pos)
        if d:
            dm = d[2]
            if dm and dm.start(1) == pos:
                out.append(("DEFINE", name, rel, line, ""))
            elif dm:
                out.append(("UNKNOWN", name, rel, line, f"in macro {dm.group(1)}"))
            continue
        b = in_span(blocks, bstarts, pos)
        outside = b is None or pos == b[1] + 1
        if outside and registration(flat, pos):
            out.append(("DEFINE", name, rel, line, ""))
            continue
        if (ROLE[name] in FUNCTION_ROLES and (outside or b[2] is not None)
                and not called(code, pos + len(name))):
            # The address of a commit function: whatever holds it can call
            # it from anywhere, so the caller is not known.
            where = "outside a function" if outside else f"in {b[2]}"
            out.append(("UNKNOWN", name, rel, line, f"address taken {where}"))
            continue
        if outside:
            # A prototype or a definition of a function, or the declaration
            # of the name itself, defines it. Any other file-scope use (an
            # alias such as `x = ELE_COMMIT_REQ;`, an initialiser, a string)
            # feeds code the scan does not follow: UNKNOWN.
            if (ROLE[name] in FUNCTION_ROLES
                    or declares(flat, pos, pos + len(name))):
                out.append(("DEFINE", name, rel, line, ""))
            else:
                out.append(("UNKNOWN", name, rel, line, "outside a function"))
            continue
        func = b[2]
        if func is None:
            out.append(("UNKNOWN", name, rel, line, "outside a function"))
        elif ROLE[name] == "message" and ROLE.get(func) == "sender":
            out.append(("DEFINE", name, rel, line, f"in {func}"))
        elif ROLE.get(func) == "handler":
            out.append(("MANUAL", name, rel, line, f"in {func}"))
        else:
            out.append(("AUTO", name, rel, line, f"in {func}"))
    return out


def scan_uboot(root):
    if not os.path.isdir(root):
        raise InputError(f"{root}: no such directory")
    out = []
    for top, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d != ".git")
        for f in sorted(files):
            if not f.endswith(C_EXT):
                continue
            path = os.path.join(top, f)
            text = read_text(path)
            if NAME_RE.search(text):
                out += c_findings(os.path.relpath(path, root), text)
    return out


# ------------------------------------------------------- environment files

class Assign:
    """One value of a variable, with the line of each part of it."""

    def __init__(self, label, line, via=""):
        self.label = label
        self.parts = []
        self.value = ""
        self.via = via
        self.first = line

    def add(self, text, line, sep=""):
        if self.value and sep:
            self.value += sep
        self.parts.append((len(self.value), line))
        self.value += text

    def copy(self):
        c = Assign(self.label, self.first, self.via)
        c.parts = list(self.parts)
        c.value = self.value
        return c

    def loc(self, off):
        line = self.first
        for start, ln in self.parts:
            if start <= off:
                line = ln
        return line


def env_logical_lines(text):
    """Join backslash-continued lines: yields (parts) of (text, line)."""
    phys = text.split("\n")
    i = 0
    while i < len(phys):
        parts = [(phys[i].rstrip("\r"), i + 1)]
        while parts[-1][0].endswith("\\") and i + 1 < len(phys):
            parts[-1] = (parts[-1][0][:-1], parts[-1][1])
            i += 1
            parts.append((phys[i].rstrip("\r"), i + 1))
        i += 1
        yield parts


def label_of(path, uboot):
    if uboot:
        rel = os.path.relpath(path, uboot)
        if not rel.startswith(".."):
            return rel
    return path


def read_env(path, uboot, env, findings, depth=0, defines=None, cond=False):
    """Add the assignments of one environment file (and its includes) to env.

    Preprocessor conditionals are not evaluated: every branch is kept, so a
    variable can hold more than one value and each is followed. A `+=`
    appends to every value; under a conditional (or in a file included under
    one, `cond`) each value without the append is kept as well. Each name a
    `#define` gives is appended to `defines` as (name, label, line).
    """
    if not os.path.isfile(path):
        raise InputError(f"{path}: no such file")
    label = label_of(path, uboot)
    cur = []
    level = 0
    for parts in env_logical_lines(read_text(path)):
        first, line = parts[0]
        stripped = first.strip()
        if not stripped and len(parts) == 1:
            cur = []
            continue
        if stripped.startswith("#"):
            c = COND_RE.match(stripped)
            if c:
                level = level + 1 if c.group(1) != "endif" else max(0, level - 1)
            m = INCLUDE_RE.match(stripped)
            if m:
                read_include(m.group(1), path, line, label, uboot, env,
                             findings, depth, defines, cond or level > 0)
                continue
            d = DEFINE_RE.match(stripped)
            if d and defines is not None:
                defines.append((d.group(1), label, line))
            if any(COMMAND_RE.search(t) for t, _ in parts):
                # A macro the preprocessor can expand into any value.
                findings.append(("UNKNOWN", COMMAND, label, line,
                                 "(in a preprocessor directive)"))
            continue
        if first[:1] in (" ", "\t"):
            for a in cur:
                a.add(first.strip(), line, " ")
                for text, ln in parts[1:]:
                    a.add(text, ln)
            continue
        m = ASSIGN_RE.match(first)
        if not m:
            cur = []
            if any(COMMAND_RE.search(t) for t, _ in parts):
                findings.append(("UNKNOWN", COMMAND, label, line,
                                 "(line not parsed)"))
            continue
        name, plus, rest = m.groups()
        if plus and env.get(name):
            cur = env[name]
            if cond or level > 0:
                if 2 * len(cur) > MAX_VALUES:
                    findings.append(("UNKNOWN", COMMAND, label, line,
                                     f"via {name}(too many values)"))
                else:
                    cur = [a.copy() for a in env[name]]
                    env[name] += cur
            cur = list(cur)
        else:
            cur = [Assign(label, line)]
            env.setdefault(name, []).append(cur[0])
        for a in cur:
            a.add(rest, line)
            for text, ln in parts[1:]:
                a.add(text, ln)


def read_include(name, path, line, label, uboot, env, findings, depth, defines=None,
                 cond=False):
    dirs = [os.path.dirname(path)]
    if uboot:
        dirs.append(os.path.join(uboot, "include"))
    for d in dirs:
        cand = os.path.join(d, name)
        if os.path.isfile(cand) and depth < MAX_INCLUDE:
            read_env(cand, uboot, env, findings, depth + 1, defines, cond)
            return
    why = "depth limit" if depth >= MAX_INCLUDE else "not read"
    findings.append(("UNKNOWN", COMMAND, label, line, f"via #include<{name}>({why})"))


def macro_findings(env, defines):
    """UNKNOWN for each word of a variable name or value that the
    preprocessor replaces: a name #defined in an environment file, or a
    CONFIG_ symbol. What it becomes (`#define R run` makes `bootcmd=R next`
    run next) is not followed."""
    where = {}
    for name, label, line in defines:
        where.setdefault(name, (label, line))
    out = []
    for var, assigns in env.items():
        for a in assigns:
            for word in sorted(set(re.findall(r"[A-Za-z_]\w*", f"{var} {a.value}"))):
                if word in where:
                    label, line = where[word]
                    out.append(("UNKNOWN", COMMAND, label, line,
                                f"via {var}(macro {word} not followed)"))
                elif word.startswith("CONFIG_"):
                    out.append(("UNKNOWN", COMMAND, a.label, a.first,
                                f"via {var}(macro {word} not followed)"))
    return out


def read_defconfig(path, uboot, env, findings):
    """bootcmd and preboot from a defconfig's CONFIG_BOOTCOMMAND and
    CONFIG_PREBOOT. Kconfig drops each backslash of a string value and keeps
    the character after it. A line naming one of them whose value is not a
    quoted string is UNKNOWN."""
    if not os.path.isfile(path):
        raise InputError(f"{path}: no such file")
    label = label_of(path, uboot)
    for n, text in enumerate(read_text(path).split("\n"), 1):
        line = text.strip()
        m = CONFIG_RE.match(line)
        if m and m.group(1) in CONFIG_ENV:
            a = Assign(label, n)
            a.add(re.sub(r"\\(.)", r"\1", m.group(2)), n)
            env.setdefault(CONFIG_ENV[m.group(1)], []).append(a)
            continue
        name = line.split("=", 1)[0]
        if name in CONFIG_ENV and "=" in line:
            findings.append(("UNKNOWN", COMMAND, label, n,
                             f"via {CONFIG_ENV[name]}(value not parsed)"))



def lex(text):
    """The commands of a value as hush reads them: a list of (words, syntax).

    A command ends at ; && || or a newline outside quotes; a single | or &
    (a pipe, a background job) ends one too. words are (offset, raw, text):
    text is the word with quotes and backslashes removed as hush removes
    them (ahab_\\commit and ahab_"commit" are ahab_commit). syntax is the
    (offset, form) of each shell form the scan does not model: { } ( )
    outside ${...} (a group, a subshell, a function definition), $(...) or
    `...` (a command substitution), a pipe and a background job.
    """
    cmds, words, syntax = [], [], []
    start, buf = None, []
    i, n = 0, len(text)

    def end_word(end):
        nonlocal start, buf
        if start is not None:
            words.append((start, text[start:end], "".join(buf)))
        start, buf = None, []

    def end_command():
        nonlocal words, syntax
        cmds.append((words, syntax))
        words, syntax = [], []

    def dollar(k):
        """Copy the expansion at text[k] ('$') into buf; the next offset."""
        if text.startswith("${", k):
            j = text.find("}", k + 2)
            if j < 0:
                syntax.append((k, "${"))
                j = n - 1
            buf.append(text[k:j + 1])
            return j + 1
        if text.startswith("$(", k):
            syntax.append((k, "$("))
        buf.append("$")
        return k + 1

    while i < n:
        c = text[i]
        if c in BLANKS:
            end_word(i)
            i += 1
            continue
        if c in "\n;" or text.startswith(("&&", "||"), i):
            end_word(i)
            end_command()
            i += 1 if c in "\n;" else 2
            continue
        if c in "|&":
            end_word(i)
            syntax.append((i, c))
            end_command()
            i += 1
            continue
        if start is None:
            start = i
        if c == "\\":
            # An escaped newline joins lines; any other escaped character
            # stands for itself.
            if i + 1 < n and text[i + 1] != "\n":
                buf.append(text[i + 1])
            i += 2
        elif c == "'":
            j = text.find("'", i + 1)
            j = n if j < 0 else j
            buf.append(text[i + 1:j])
            i = j + 1
        elif c == '"':
            i += 1
            while i < n and text[i] != '"':
                d = text[i]
                if d == "\\" and i + 1 < n:
                    e = text[i + 1]
                    if e in DQ_ESCAPES:
                        buf.append(e)
                    elif e != "\n":
                        buf.append(d + e)
                    i += 2
                    continue
                if d == "$":
                    i = dollar(i)
                    continue
                if d == "`":
                    syntax.append((i, d))
                buf.append(d)
                i += 1
            i += 1
        elif c == "$":
            i = dollar(i)
        else:
            if c in GROUP or c == "`":
                syntax.append((i, c))
            buf.append(c)
            i += 1
    end_word(n)
    end_command()
    return cmds


def command_words(words):
    """The words of one command from its name on, without leading keywords,
    group words ({ } ( ) alone) and hush name=value local assignments; and
    the locals as (offset, name, value)."""
    words = list(words)
    while words and (words[0][2] in KEYWORDS or words[0][2] in GROUP_WORDS):
        words.pop(0)
    local = []
    while words and LOCAL_RE.fullmatch(words[0][2]):
        m = LOCAL_RE.fullmatch(words[0][2])
        local.append((words[0][0], m.group(1), m.group(2)))
        words.pop(0)
    return words, local


def abbreviates(name):
    """True when U-Boot would run name as a unique prefix of a command the
    scan follows (it runs any unambiguous abbreviation)."""
    return (bool(CMD_NAME_RE.fullmatch(name)) and name not in CONTROL_CMDS
            and any(c.startswith(name) for c in CONTROL_CMDS))


def setter_events(w0, words, off0):
    """reload / unset events of one command that may write variables."""
    args = [t for _, _, t in words[1:]]
    names = [(off, t) for off, _, t in words[1:] if not t.startswith("-")]
    head = w0.split(".")[0]
    if head == "env":
        sub = args[0].split(".", 1)[0] if args else ""
        if sub == "set":
            head, args, names = "setenv", args[1:], names[1:]
        elif sub == "delete" and any("$" in n for _, n in names[1:]):
            # Deletes variables the scan cannot name.
            return [("reload", "env delete ${...}", off0)]
        elif sub in ENV_READS:
            return []
        elif sub in ENV_UNFOLLOWED:
            head, names = "askenv", names[1:]
        else:
            # import, default, load, select, or a subcommand not modelled.
            return [("reload", f"env {sub}".rstrip(), off0)]
    if head == "setenv":
        if "-e" in args:
            return [("reload", "setenv -e", off0)]
        if names and "$" in names[0][1]:
            return [("reload", "setenv ${...}", off0)]
        return []
    if head in UNFOLLOWED_SETTERS:
        if not names:
            return []
        if "$" in names[0][1]:
            return [("reload", f"{head} ${{...}}", off0)]
        return [("unset", names[0][1], names[0][0])]
    if head in NO_ENV_WRITE or head in CONTROL_CMDS:
        return []
    ev = [("unset", n, off0) for n in LOAD_OUTPUTS]
    return ev + [("unset", n, off) for off, n in names
                 if "$" not in n and CMD_NAME_RE.fullmatch(n)]


def expansions(env, var, rest):
    """The command texts `${var} rest...` runs: each value of var followed
    by the raw words of rest."""
    tail = " ".join(raw for _, raw, _ in rest)
    return [f"{v.value} {tail}" for v in env.get(var, ())]


def analyse(text, env=None, budget=None):
    """Events of one value: (event, name, offset). With env, a command whose
    name is a whole expansion (${x} args...) is also read as each value of x
    followed by its arguments; its events take the command's offset. budget
    caps those readings (a value can expand into itself); past it the
    command is cmdq.

    hit: the command at a command position; run: a literal run target;
    runx: a run target given as an expansion; cmdx: an expansion at a command
    position; ref: any other expansion; loader: a command that runs a script
    the environment does not hold; boot: boot or bootd (runs bootcmd);
    cmdq: a command name the scan cannot establish (part expansion, or an
    abbreviation); reload: a command after which no variable is known (env
    import and the like); unset: a variable set to a value not followed;
    syntax: a shell form the scan does not model (one per command).
    """
    ev = []
    if budget is None:
        budget = [EXPAND_LIMIT]
    for words, syntax in lex(text):
        words, _ = command_words(words)
        if not syntax and words and words[0][2] in RESERVED:
            syntax = [(words[0][0], words[0][2])]
        if syntax:
            ev.append(("syntax", syntax[0][1], syntax[0][0]))
        for off, raw, _ in words:
            for m in VAR_RE.finditer(raw):
                ev.append(("ref", m.group(1) or m.group(2), off))
        if not words:
            continue
        if words[0][2] == "for":
            # The loop variable takes each listed word, values the scan
            # does not follow: `c=echo; for c in ahab_commit; do ${c} 1;
            # done` runs ahab_commit.
            if len(words) > 1:
                ev.append(("unset", words[1][2], words[1][0]))
            continue
        off0, w0 = words[0][0], words[0][2]
        if "$" not in w0:
            # U-Boot looks a command name up to its first dot
            # (ahab_commit.x runs ahab_commit).
            w0 = w0.split(".", 1)[0]
        args = [t for _, _, t in words[1:]]
        if w0 == COMMAND:
            ev.append(("hit", COMMAND, off0))
        elif VAR_RE.fullmatch(w0):
            m = VAR_RE.fullmatch(w0)
            var = m.group(1) or m.group(2)
            ev.append(("cmdx", var, off0))
            if env is not None and len(words) > 1:
                # hush runs the expanded words followed by the rest of the
                # command: an empty ${prefix} in `${prefix} ahab_commit 1`
                # leaves ahab_commit as the command name.
                for text in expansions(env, var, words[1:]):
                    if budget[0] <= 0:
                        ev.append(("cmdq", w0, off0))
                        break
                    budget[0] -= 1
                    ev += [(k, n, off0) for k, n, _ in analyse(text, env, budget)]
        elif "$" in w0 or abbreviates(w0):
            ev.append(("cmdq", w0, off0))
        elif w0 == "run":
            for off, _, w in words[1:]:
                m = VAR_RE.fullmatch(w)
                if m:
                    ev.append(("runx", m.group(1) or m.group(2), off))
                else:
                    ev.append(("run", w, off))
        elif w0 in ("boot", "bootd"):
            ev.append(("boot", "bootcmd", off0))
        elif w0 in SCRIPT_LOADERS:
            ev.append(("loader", w0, off0))
        elif w0 == "bootflow" and args and (
                "boot".startswith(args[0].split(".", 1)[0] or "-")
                or any(a.startswith("-") and "b" in a for a in args[1:])):
            ev.append(("loader", w0, off0))
        else:
            ev += setter_events(w0, words, off0)
    return ev


def setenv_values(env):
    """Values a variable gets from setenv, env set or a hush name=value
    inside another value. A value set this way may itself set variables
    (setenv a 'setenv b ...'), so each new value is scanned too, until no
    new value turns up. A command name is matched as U-Boot looks it up,
    up to the first dot (setenv.x runs setenv). A command named by a whole
    expansion (${x} setenv ...) is read as each value of x, known now or
    found later, followed by its arguments. False when those readings hit
    EXPAND_LIMIT (a value may expand into itself without end)."""
    work = collections.deque((name, a) for name, assigns in env.items()
                             for a in assigns)
    seen = {(name, a.value) for name, a in work}
    heads = collections.defaultdict(list)
    budget = [EXPAND_LIMIT]

    def expand(name, a, off, rest, v):
        b = Assign(a.label, a.loc(off), via=f"expansion in {name}")
        b.add(f"{v.value} {rest}", b.first)
        if ("\0" + name, b.value) in seen:
            return
        budget[0] -= 1
        if budget[0] < 0:
            return
        seen.add(("\0" + name, b.value))
        work.append((name, b))

    def found(var, b):
        if (var, b.value) in seen:
            return
        seen.add((var, b.value))
        env.setdefault(var, []).append(b)
        work.append((var, b))
        for head in list(heads[var]):
            expand(*head, b)

    while work:
        name, a = work.popleft()
        for words, _ in lex(a.value):
            words, local = command_words(words)
            for off, var, value in local:
                b = Assign(a.label, a.loc(off), via=f"local in {name}")
                b.add(value, b.first)
                found(var, b)
            m = VAR_RE.fullmatch(words[0][2]) if len(words) > 1 else None
            if m:
                var = m.group(1) or m.group(2)
                site = (name, a, words[0][0], " ".join(r for _, r, _ in words[1:]))
                heads[var].append(site)
                for v in list(env.get(var, ())):
                    expand(*site, v)
                continue
            w = [t for _, _, t in words]
            head = w[0].split(".")[0] if w else ""
            sub = [x.split(".", 1)[0] for x in w[1:2]]
            if head == "env" and sub == ["delete"]:
                # A deleted variable expands to nothing.
                for off, _, t in words[2:]:
                    if not t.startswith("-") and "$" not in t:
                        b = Assign(a.label, a.loc(off), via=f"env delete in {name}")
                        found(t, b)
                continue
            if head == "env" and sub == ["set"]:
                words, w, head = words[1:], ["setenv"] + w[2:], "setenv"
            if head != "setenv" or "-e" in w:
                continue
            while len(w) > 1 and w[1].startswith("-"):
                words, w = words[:1] + words[2:], w[:1] + w[2:]
            if len(w) == 2 and "$" not in w[1]:
                # setenv with no value deletes the variable: it expands to
                # nothing.
                found(w[1], Assign(a.label, a.loc(words[1][0]),
                                   via=f"setenv in {name}"))
                continue
            if len(w) < 3 or "$" in w[1]:
                continue
            b = Assign(a.label, a.loc(words[2][0]), via=f"setenv in {name}")
            b.add(" ".join(w[2:]), b.first)
            found(w[1], b)
    return budget[0] >= 0


def scan_env(env):
    """AUTO / MANUAL / UNKNOWN findings of the default environment."""
    out = []
    if not setenv_values(env):
        out.append(("UNKNOWN", COMMAND, "-", 0, "via setenv(expansion limit)"))
    reached = {}
    limited = False
    lookups = []
    reloads = []
    unset = set()
    queue = collections.deque((r, (r,)) for r in ENV_ROOTS if r in env)
    if "bootcmd" not in env:
        out.append(("UNKNOWN", COMMAND, "-", 0, "via bootcmd(not defined)"))
    while queue:
        var, chain = queue.popleft()
        if var in reached:
            continue
        reached[var] = chain
        path = ">".join(chain)
        for a in env[var]:
            if len(chain) > MAX_DEPTH:
                out.append(("UNKNOWN", COMMAND, a.label, a.first,
                            f"via {path}(depth limit)"))
                limited = True
                continue
            for kind, name, off in analyse(a.value, env):
                line = a.loc(off)
                if kind == "hit":
                    out.append(("AUTO", COMMAND, a.label, line, f"via {path}"))
                elif kind == "loader":
                    out.append(("UNKNOWN", COMMAND, a.label, line,
                                f"via {path}>{name}(script not held)"))
                elif kind == "cmdq":
                    out.append(("UNKNOWN", COMMAND, a.label, line,
                                f"via {path}>{name}(command not known)"))
                elif kind == "syntax":
                    out.append(("UNKNOWN", COMMAND, a.label, line,
                                f"via {path}>{name}(shell syntax not modelled)"))
                elif kind == "reload":
                    # Every variable may hold anything after this; the
                    # autoboot roots are looked up after it too.
                    reloads.append(name)
                    out.append(("UNKNOWN", COMMAND, a.label, line,
                                f"via {path}>{name}(environment reloaded)"))
                elif kind == "unset":
                    unset.add(name)
                elif kind in ("run", "cmdx", "boot", "ref", "runx"):
                    targets = [name]
                    if kind == "runx" and name in env:
                        targets = [t for v in env[name]
                                   for words, _ in lex(v.value)
                                   for _, _, t in words] + [name]
                    for t in targets:
                        shown = t if kind in ("run", "boot") else "${" + t + "}"
                        if t in env:
                            if t not in reached:
                                queue.append((t, chain + (t,)))
                            if kind != "ref":
                                lookups.append((t, a.label, line, f"{path}>{shown}"))
                        elif kind != "ref":
                            out.append(("UNKNOWN", COMMAND, a.label, line,
                                        f"via {path}>{shown}(value not known)"))
    for t, label, line, where in lookups:
        if reloads:
            out.append(("UNKNOWN", COMMAND, label, line,
                        f"via {where}(value not known after {reloads[0]})"))
        elif t in unset:
            out.append(("UNKNOWN", COMMAND, label, line,
                        f"via {where}(value not followed)"))
    for var, assigns in env.items():
        if var in reached:
            continue
        for a in assigns:
            for kind, _, off in analyse(a.value, env):
                if kind == "hit" and limited:
                    # Past the depth limit "not reached" is not "manual".
                    out.append(("UNKNOWN", COMMAND, a.label, a.loc(off),
                                f"via {var}(not reached, depth limit hit)"))
                elif kind == "hit":
                    out.append(("MANUAL", COMMAND, a.label, a.loc(off), f"via {var}"))
    return out


# ------------------------------------------------------ this repository

def scan_repo(root):
    if not os.path.isdir(root):
        raise InputError(f"{root}: no such directory")
    try:
        res = subprocess.run(
            ["git", "-C", root, "ls-files", "-z", "--", *REPO_DIRS, *REPO_FILES],
            capture_output=True, check=True)
    except (OSError, subprocess.CalledProcessError) as err:
        raise InputError(f"{root}: git ls-files failed: {err}") from err
    out = []
    for rel in sorted(res.stdout.decode("utf-8", "replace").split("\0")):
        if not rel or rel == SELF or rel.startswith(("docs/", "test/")):
            continue
        path = os.path.join(root, rel)
        if not os.path.isfile(path):
            continue
        text = read_text(path)
        if "\0" in text or not NAME_RE.search(text):
            continue
        if rel.endswith(C_LIKE):
            out += c_findings(rel, text, comment_kind="INFO", plain_kind="REPO")
            continue
        for n, line in enumerate(text.split("\n"), 1):
            hash_at = hash_comment(line)
            for m in NAME_RE.finditer(line):
                kind = "INFO" if 0 <= hash_at < m.start() else "REPO"
                out.append((kind, m.group(1), rel, n, ""))
    return out


def hash_comment(line):
    """Offset of a shell or Python comment's '#', or -1."""
    q = None
    for i, c in enumerate(line):
        if q:
            if c == q:
                q = None
        elif c in "\"'":
            q = c
        elif c == "#" and (i == 0 or line[i - 1] in " \t;"):
            return i
    return -1


# ------------------------------------------------------------------ main

def main(argv):
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(
        prog="ele-commit-scan.py",
        description="Find every path that sends the enclave's anti-rollback "
        "commit (ELE_COMMIT_REQ) and say whether any runs without an "
        "operator. Report only: reads files, writes and fetches nothing.",
        epilog="Exit 0 in report mode; --strict exits 1 on any AUTO or "
        "UNKNOWN; 2 on a usage error or a missing or unreadable input.")
    ap.add_argument("--uboot", metavar="DIR", help="a U-Boot source tree")
    ap.add_argument("--env", metavar="FILE", action="append", default=[],
                    help="a U-Boot default-environment file (.env form); "
                    "repeatable")
    ap.add_argument("--defconfig", metavar="FILE",
                    help="a U-Boot defconfig: its CONFIG_BOOTCOMMAND and "
                    "CONFIG_PREBOOT give bootcmd and preboot")
    ap.add_argument("--repo", metavar="DIR", default=here,
                    help="the repository to scan (default: this one)")
    ap.add_argument("--strict", action="store_true",
                    help="exit 1 when any finding is AUTO or UNKNOWN")
    args = ap.parse_args(argv[1:])
    findings = []
    try:
        if args.uboot:
            findings += scan_uboot(args.uboot)
        if args.env or args.defconfig:
            env = {}
            env_findings = []
            defines = []
            for f in args.env:
                read_env(f, args.uboot, env, env_findings, defines=defines)
            if args.defconfig:
                read_defconfig(args.defconfig, args.uboot, env, env_findings)
            findings += env_findings + macro_findings(env, defines) + scan_env(env)
        findings += scan_repo(args.repo)
    except InputError as err:
        print(f"ele-commit-scan: {err}", file=sys.stderr)
        return 2
    count = collections.Counter(f[0] for f in findings)
    for kind, name, rel, line, extra in findings:
        print(f"{kind} {name} {rel}:{line}" + (f" {extra}" if extra else ""))
    print(f"SUMMARY ele-commit: {count['DEFINE']} defines, {count['MANUAL']} "
          f"manual, {count['AUTO']} automatic, {count['UNKNOWN']} unknown, "
          f"{count['REPO']} repo, {count['INFO']} info")
    if args.strict and (count["AUTO"] or count["UNKNOWN"]):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
