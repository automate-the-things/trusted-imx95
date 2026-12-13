#!/usr/bin/env python3
"""platform-image-rootfs-audit.py: an offline audit of a built root file system.

Reads the rootfs archive the platform-image build writes (IMAGE_FSTYPES "tar"
in platform-image/recipes-core/images/trusted-imx95-image.bb) without
extracting it: member metadata for every entry, the first bytes of each
regular file, and the whole of the few small files a check needs.

Output, one line each: "PASS|FAIL|INFO <check>: <detail>", then
"SUMMARY rootfs-audit: PASS|FAIL". Exit 0 when no check fails, 1 when one
does, 2 on a usage error or an archive that cannot be read.

docs/platform-image/rootfs-audit.md says what each check proves.
"""

import argparse
import fnmatch
import lzma
import os
import posixpath
import re
import shutil
import subprocess
import sys
import tarfile
import zlib

# Bytes read from the start of every regular file (check d).
HEAD_BYTES = 8192
# Files read whole (accounts, sshd configuration, the xkmsd unit) are small;
# a larger one is read only up to its first HEAD_BYTES.
SMALL_MAX = 1 << 20
# Lines a check prints for one kind of finding before it summarises the rest.
LIST_MAX = 100
# The unit the image installs (platform-image/recipes-security/xkmsd/xkmsd_git.bb,
# do_install), compared with --repo.
REPO_UNIT = "platform-image/recipes-security/xkmsd/files/xkmsd.service"
# The recipe whose SYSTEMD_AUTO_ENABLE says whether the image enables that unit
# (check h). Read from --repo, or from the checkout this script lives in.
REPO_RECIPE = "platform-image/recipes-security/xkmsd/xkmsd_git.bb"
# The development xkmsd profile (check h), debug image only: the recipe, the
# configuration it installs, its provisioning step, and its drop-in, which may
# set exactly DEV_DROPIN_SETS (start xkmsd on that configuration after the
# provisioning step) and nothing else.
DEV_RECIPE = "platform-image/recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb"
DEV_CONFIG = "etc/xkms/xkmsd-dev.yaml"
DEV_PROVISION = "usr/libexec/xkmsd-dev-provision"
DEV_DROPIN = "50-xkmsd-dev.conf"
# The system unit directory packages install units into (in UNIT_DIRS), and
# the one path the recipe installs the drop-in at: the same name elsewhere is
# an ordinary drop-in.
SYSTEM_UNIT_DIR = "usr/lib/systemd/system"
DEV_DROPIN_PATH = f"{SYSTEM_UNIT_DIR}/xkmsd.service.d/{DEV_DROPIN}"
DEV_DROPIN_SETS = [("Service", "ExecStart", ""),
                   ("Service", "ExecStart", "/usr/bin/xkmsd --config /etc/xkms/xkmsd-dev.yaml"),
                   ("Service", "ExecStartPre",
                    "/usr/libexec/xkmsd-dev-provision /usr/bin/xkmsd /etc/xkms/xkmsd-dev.yaml /var/lib/xkms")]
SCRIPT_REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# systemd unit types (systemd.unit(5)); the archive keeps these files whole.
UNIT_SUFFIXES = (".service", ".socket", ".target", ".path", ".timer", ".mount", ".automount",
                 ".swap", ".slice", ".scope", ".device")
# SYSTEMD_AUTO_ENABLE (bare, :${PN} or :xkmsd) with any plain assignment
# operator; poky's systemd.bbclass default is "enable" when the recipe sets none.
AUTO_ENABLE_RE = re.compile(
    r'^[ \t]*SYSTEMD_AUTO_ENABLE(?::\$\{PN\}|:xkmsd)?[ \t]*(?:\?\?=|\?=|:=|=)[ \t]*"([^"]*)"',
    re.M)

# Check a. Setuid and setgid regular files allowed in the image, path ->
# reason. Empty on purpose: booting the production image (systemd from
# packagegroup-core-boot, xkmsd, tee-supplicant) needs no setuid or setgid
# program, and xkmsd's unit sets NoNewPrivileges=yes and RestrictSUIDSGID=yes
# (owner question 147), so none of them could raise xkmsd's
# privileges anyway. By owner decision 1873, queue item 463, a file the boot
# does not need leaves the image and only the rest is allowed here, one by one
# with its reason. The seven files a real build carried (finding 1 of
# docs/platform-image/real-build-checks.md) are all unneeded: the image recipe
# clears their bits (trusted_imx95_clear_suid in trusted-imx95-image.bb), and
# docs/platform-image/rootfs-audit.md gives the reason for each.
SETUID_ALLOW = {}

# Directories searched for tool names (checks c and g).
BIN_DIRS = ("bin", "sbin", "usr/bin", "usr/sbin", "usr/local/bin", "usr/local/sbin")

# Check c. owner question 146: "no gdb, no strace, no imx-test, no
# package manager" in the production image; trusted-imx95-image-debug.bb adds
# gdb, strace, imx-test and tpm2-tools to the debug image only (its
# IMAGE_INSTALL:append lines and IMAGE_FEATURES "tools-debug
# package-management"). ltrace, tcpdump and a compiler are the same class of
# tool (tracing, packet capture, building code on the device).
DEBUG_TOOLS = {
    "gdb": "debugger",
    "gdbserver": "remote debugger",
    "strace": "system-call tracer",
    "ltrace": "library-call tracer",
    "tcpdump": "packet capture",
    "tpm2": "tpm2-tools",
    "opkg": "package manager",
    "opkg-cl": "package manager",
    "rpm": "package manager",
    "dpkg": "package manager",
    "apt": "package manager",
    "apt-get": "package manager",
    "dnf": "package manager",
    "yum": "package manager",
    "apk": "package manager",
    "cc": "compiler",
    "c++": "compiler",
    "tcc": "compiler",
}
# gcc, g++, clang, clang++, with a target prefix or a version suffix.
COMPILER_RE = re.compile(r"^(?:[\w.]+-)*(?:gcc|g\+\+|clang|clang\+\+)(?:-[0-9.]+)?$")
# Shells present are reported (owner question 146: "no bash" in the
# production image); which shell boot needs is the owner's call (#14).
SHELLS = ("sh", "ash", "bash", "dash", "zsh", "ksh", "mksh", "busybox")
# Shells that do not log in (check b).
NOLOGIN = ("/sbin/nologin", "/usr/sbin/nologin", "/bin/false", "/usr/bin/false", "/bin/sync")

# Check d. The PEM private-key header ("BEGIN <type>PRIVATE KEY" between two
# runs of five dashes; <type> is "OPENSSH " for an OpenSSH key), built from
# parts so that this file holds no header literal.
_DASHES = re.escape(b"-" * 5)
KEY_HEADER_RE = re.compile(
    b"^" + _DASHES + b"BEGIN ([A-Z0-9 ]*)" + b"PRIV" + b"ATE " + b"KEY" + _DASHES, re.M)

# Check g: the sshd options the check reads. A keyword (compared in lower
# case, as sshd compares keywords) is turned into a neutral internal name
# when the file is parsed; ChallengeResponseAuthentication is the old
# spelling of KbdInteractiveAuthentication.
SSHD_KEYWORDS = {
    "passwordauthentication": "opt_typed",
    "kbdinteractiveauthentication": "opt_kbd",
    "challengeresponseauthentication": "opt_kbd",
    "usepam": "opt_pam",
    "permitrootlogin": "opt_root",
}
# Internal name -> (keyword as the report prints it, OpenSSH's built-in
# default (sshd_config(5)), the values sshd accepts (servconf.c multistate
# tables, compared case-insensitively) each mapped to the literal the report
# prints). sshd refuses any other value; the report then prints SSHD_BAD.
SSHD_OPTIONS = {
    "opt_typed": ("PasswordAuthentication", "yes", {"yes": "yes", "no": "no"}),
    "opt_kbd": ("KbdInteractiveAuthentication", "yes", {"yes": "yes", "no": "no"}),
    "opt_pam": ("UsePAM", "no", {"yes": "yes", "no": "no"}),
    "opt_root": ("PermitRootLogin", "prohibit-password",
                 {"yes": "yes", "prohibit-password": "prohibit-password",
                  "without-password": "without-password",
                  "forced-commands-only": "forced-commands-only", "no": "no"}),
}
SSHD_BAD = "(unsupported)"
SSHD_MAX_DEPTH = 16  # servconf.c SERVCONF_MAX_DEPTH
# Inclusions read in all before the audit stops reading sshd's files and
# fails: each Include is read wherever it stands, so files that include one
# another more than once grow exponentially within SSHD_MAX_DEPTH.
SSHD_MAX_LOADS = 4096


class Usage(Exception):
    """A usage error or an unreadable archive: exit 2."""


class Member:
    """One archive entry: kind is dir, reg (regular file or hard link), sym or other."""

    def __init__(self, ti, kind):
        self.kind = kind
        self.mode = ti.mode
        self.uid = ti.uid
        self.gid = ti.gid
        self.linkname = ti.linkname
        self.head = b""
        self.data = None


def norm(name):
    """Archive member name -> path relative to the root, no leading ./ or /."""
    while name.startswith("./"):
        name = name[2:]
    name = name.strip("/")
    return "" if name == "." else name


def show(path):
    """A path for output, control and non-ASCII characters escaped."""
    return ("/" + path).encode("unicode_escape", "backslashreplace").decode("ascii")


def want_whole(name):
    if name in ("etc/passwd", "etc/shadow", "etc/group"):
        return True
    if name.startswith("etc/ssh/"):
        return True
    # Every unit file (check h reads what each starts), every .conf file: a
    # systemd drop-in, in a unit's own directory or a shared one, or the
    # file such a drop-in links to, and every systemd preset file.
    base = posixpath.basename(name)
    return base.endswith(UNIT_SUFFIXES + (".conf", ".preset"))


def open_archive(path):
    """Returns (tarfile in stream mode, zstd process or None)."""
    if not os.path.isfile(path) or not os.access(path, os.R_OK):
        raise Usage(f"{path}: not a readable file")
    if path.endswith(".zst"):
        zstd = shutil.which("zstd")
        if zstd is None:
            raise Usage(f"{path}: zstd is not on PATH; it is needed to read a .tar.zst archive")
        proc = subprocess.Popen([zstd, "-dc", "--", path], stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL)
        return tarfile.open(fileobj=proc.stdout, mode="r|"), proc
    return tarfile.open(path, mode="r|*"), None


def read_archive(path):
    """Streams the archive once; returns {path: Member}."""
    members = {}
    proc = None
    try:
        tf, proc = open_archive(path)
        with tf:
            for ti in tf:
                name = norm(ti.name)
                if ti.isdir():
                    kind = "dir"
                elif ti.issym():
                    kind = "sym"
                elif ti.isreg() or ti.islnk():
                    kind = "reg"
                else:
                    kind = "other"
                m = Member(ti, kind)
                if ti.isreg():
                    fh = tf.extractfile(ti)
                    if want_whole(name) and ti.size <= SMALL_MAX:
                        m.data = fh.read()
                        m.head = m.data[:HEAD_BYTES]
                    else:
                        m.head = fh.read(HEAD_BYTES)
                elif ti.islnk():
                    target = members.get(norm(ti.linkname))
                    if target is not None:
                        m.head, m.data = target.head, target.data
                members[name] = m
        if proc is not None:
            # Drain what follows the end-of-archive blocks, so zstd ends on
            # its own and not on a broken pipe.
            while proc.stdout.read(1 << 16):
                pass
    except (tarfile.TarError, OSError, EOFError, ValueError, zlib.error, lzma.LZMAError) as err:
        raise Usage(f"{path}: not a readable tar archive: {err}") from err
    finally:
        if proc is not None:
            proc.stdout.close()
            rc = proc.wait()
            if rc != 0:
                raise Usage(f"{path}: zstd -dc exited {rc}")
    if not members:
        raise Usage(f"{path}: the archive has no member")
    return members


def resolve(members, path):
    """Follows symbolic links inside the archive; returns the final path or None on a loop."""
    parts = [p for p in path.split("/") if p not in ("", ".")]
    out = []
    hops = 0
    while parts:
        p = parts.pop(0)
        if p == "..":
            if out:
                out.pop()
            continue
        m = members.get("/".join(out + [p]))
        if m is not None and m.kind == "sym":
            hops += 1
            if hops > 40:
                return None
            if m.linkname.startswith("/"):
                out = []
            parts = [x for x in m.linkname.split("/") if x not in ("", ".")] + parts
            continue
        out.append(p)
    return "/".join(out)


def walk(members, path):
    """Resolves path inside the archive as the kernel does, symbolic links
    followed (relative and absolute targets, chains, at most 40 links).
    Returns (final path, error, every member the walk went through: each
    directory and link it entered, the final member last). A component that
    is not in the archive, a non-directory in the middle or a loop is an
    error, and the final path is None."""
    parts = [p for p in path.split("/") if p not in ("", ".")]
    out, seen, hops = [], [], 0
    while parts:
        p = parts.pop(0)
        if p == "..":
            if out:
                out.pop()
            continue
        cur = "/".join(out + [p])
        m = members.get(cur)
        if m is None:
            return None, f"{show(cur)} is not in the archive", seen
        seen.append(cur)
        if m.kind == "sym":
            hops += 1
            if hops > 40:
                return None, f"{show(path)}: more than 40 symbolic links (a loop)", seen
            if m.linkname.startswith("/"):
                out = []
            parts = [x for x in m.linkname.split("/") if x not in ("", ".")] + parts
            continue
        if parts and m.kind != "dir":
            return None, f"{show(cur)} is not a directory", seen
        out.append(p)
    return "/".join(out), None, seen


def absent(members, path):
    """True only when nothing is at path: the walk to it stops at a name of
    path itself (not of a link's target) that the directory it resolved to
    so far does not hold. A member at the path of any kind, a link on the
    way that dangles or loops, or a non-directory on the way is not absence.
    path is relative to the root and has no "..".
    """
    parts = [p for p in path.split("/") if p not in ("", ".")]
    parent = ""
    for i, p in enumerate(parts):
        final, err, _ = walk(members, "/".join(parts[:i + 1]))
        if err is not None:
            here = f"{parent}/{p}" if parent else p
            return here not in members and (parent == "" or members[parent].kind == "dir")
        parent = final
    return False


def lookup(members, path):
    """The regular file at path, symbolic links followed, or None."""
    real = resolve(members, path)
    m = members.get(real) if real is not None else None
    return m if m is not None and m.kind == "reg" else None


def text(members, path):
    m = lookup(members, path)
    if m is None or m.data is None:
        return None
    return m.data.decode("utf-8", "replace")


def file_text(members, path):
    """The file at path as (text, None); (None, None) when nothing is at
    path; (None, why) when something is there whose contents the audit does
    not know: a link that resolves to nothing or loops, something that is not
    a regular file, or a regular file whose bytes were not kept (larger than
    SMALL_MAX, a hard link to a file not kept, or reached through a link to a
    name want_whole() does not keep)."""
    final, err, seen = walk(members, path)
    if final is None:
        if not any(members[s].kind == "sym" for s in seen):
            return None, None
        return None, err
    m = members[final]
    if m.kind != "reg":
        return None, f"{show(final)} is not a regular file"
    if m.data is None:
        return None, (f"{show(final)} not read (larger than {SMALL_MAX} bytes, a hard link to a file "
                      "not kept, or reached through a link to a name the audit does not keep)")
    return m.data.decode("utf-8", "replace"), None


class Report:
    def __init__(self):
        self.failed = False
        self.check_failed = False

    def start(self):
        self.check_failed = False

    def line(self, status, check, detail):
        if status == "FAIL":
            self.failed = True
            self.check_failed = True
        print(f"{status} {check}: {detail}")

    def many(self, status, check, details):
        details = list(details)
        for d in details[:LIST_MAX]:
            self.line(status, check, d)
        if len(details) > LIST_MAX:
            self.line(status, check, f"... and {len(details) - LIST_MAX} more")

    def passed(self, check, detail):
        if not self.check_failed:
            self.line("PASS", check, detail)


ID_RE = re.compile(r"[0-9]+\Z")


def parse_id(field):
    """A uid or gid field as the C library reads it: ASCII decimal digits,
    leading zeros allowed (00 is uid 0). Anything else, a sign included, or
    a value past the largest valid id, is None (malformed)."""
    if not ID_RE.match(field):
        return None
    value = int(field, 10)
    return value if value < 0xFFFFFFFF else None


def field_class(field, pointer=False):
    """The class of a passwd, shadow or group password field, always one of
    the literals "x" (with pointer: passwd's pointer to etc/shadow), "empty"
    (no password), "locked" (starts with * or !) or "hash" (a usable
    password hash). Nothing of the field itself is returned."""
    if pointer and field == "x":
        return "x"
    if field == "":
        return "empty"
    if field[0] in "*!":
        return "locked"
    return "hash"


def lines_of(content):
    """(line number, line) for every line of content that is not blank."""
    for n, line in enumerate((content or "").splitlines(), 1):
        if line.strip():
            yield n, line


def split_entry(line, count=None, pointer=False):
    """A colon-separated account line as (first field, class of the second
    field, [the fields after it]). The second field, a password or hash, is
    split off on its own and only its field_class literal is kept. count is
    the number of fields after the second (None: any). None when the line
    has fewer than two fields or not count after the second."""
    first, sep, rest = line.partition(":")
    if not sep:
        return None
    second, sep, rest = rest.partition(":")
    kind = field_class(second, pointer)
    del second
    after = rest.split(":") if sep else []
    if count is not None and len(after) != count:
        return None
    return first, kind, after


class Accounts:
    """etc/passwd, etc/shadow and etc/group, parsed. The second field of each
    line (a password, a hash or the x that points to etc/shadow) is split off
    on its own, reduced to one of the literals of field_class and dropped:
    no attribute, list or message keeps it or anything derived from it. A
    malformed line is reported by file and line number only."""

    def __init__(self, members):
        # unread: {shown path: why} for each of the three files that is in
        # the archive but whose contents are not known (file_text). An
        # unread etc/shadow leaves the class of every x entry unknown, never
        # "locked".
        self.unread = {}
        entry_text, why = file_text(members, "etc/passwd")
        if why is not None:
            self.unread["/etc/passwd"] = why
        groups_text, why = file_text(members, "etc/group")
        if why is not None:
            self.unread["/etc/group"] = why
        shadow_text, why = file_text(members, "etc/shadow")
        if why is not None:
            self.unread["/etc/shadow"] = why
        self.have_entries = entry_text is not None
        self.have_groups = groups_text is not None
        self.malformed = []  # (file, line number), for the report
        shadow_kinds = {}  # account name -> field_class literal, from etc/shadow
        for n, line in lines_of(shadow_text):
            entry = split_entry(line)
            if entry is None:
                self.malformed.append(("/etc/shadow", n))
                continue
            shadow_kinds.setdefault(entry[0], entry[1])
        self.entries = []  # (name, uid, gid, field_class literal, shell)
        for n, line in lines_of(entry_text):
            entry = split_entry(line, 5, pointer=True)
            uid = parse_id(entry[2][0]) if entry is not None else None
            gid = parse_id(entry[2][1]) if entry is not None else None
            if uid is None or gid is None:
                self.malformed.append(("/etc/passwd", n))
                continue
            name, kind, rest = entry
            if kind == "x":
                kind = "unknown" if "/etc/shadow" in self.unread else shadow_kinds.get(name, "locked")
            self.entries.append((name, uid, gid, kind, rest[4]))
        self.uids = {u[1] for u in self.entries}
        self.gids = set()
        for n, line in lines_of(groups_text):
            entry = split_entry(line, 2)
            gid = parse_id(entry[2][0]) if entry is not None else None
            if gid is None:
                self.malformed.append(("/etc/group", n))
                continue
            self.gids.add(gid)


def check_setuid(rep, members):
    # Check a. owner question 147: xkmsd's sandbox sets
    # NoNewPrivileges=yes and RestrictSUIDSGID=yes; section 7: nothing beyond
    # what boot needs. Any setuid or setgid file is a way to root for every
    # other process, so each one is listed and only SETUID_ALLOW passes.
    c = "setuid"
    rep.start()
    found = sorted(n for n, m in members.items() if m.kind == "reg" and m.mode & 0o6000)
    for n in found:
        m = members[n]
        bits = "+".join(b for b, v in (("setuid", 0o4000), ("setgid", 0o2000)) if m.mode & v)
        what = f"{show(n)} {bits} mode {m.mode:04o} uid {m.uid} gid {m.gid}"
        if n in SETUID_ALLOW:
            rep.line("INFO", c, f"{what}, allowed: {SETUID_ALLOW[n]}")
        else:
            rep.line("FAIL", c, f"{what}, not in the allow-list")
    rep.passed(c, f"no setuid or setgid file outside the allow-list ({len(found)} found)")


def check_accounts(rep, acc, profile):
    # Check b. A key-custody device has no password-less account and no
    # second root; the production image leaves root login at OE-core's default
    # with no image feature that relaxes it (trusted-imx95-image.bb header),
    # and the debug image leaves debug-tweaks out (trusted-imx95-image-debug.bb).
    # A uid is compared as a number (00 is 0); a line whose uid or gid is
    # not a decimal number is malformed. Only an account name, a file and
    # line number, and the literal class of a password field are reported,
    # never the field (Accounts keeps nothing of it).
    c = "accounts"
    rep.start()
    for where, why in sorted(acc.unread.items()):
        rep.line("FAIL", c, f"{where}: {why}: the accounts and password fields it holds are unknown")
    if not acc.have_entries:
        if "/etc/passwd" not in acc.unread:
            rep.line("FAIL", c, "no /etc/passwd in the archive")
        return
    for where, n in acc.malformed:
        rep.line("FAIL", c, f"{where} line {n} is malformed")
    for name, uid, _gid, kind, _shell in acc.entries:
        who = show(name)[1:]
        if kind == "empty":
            rep.line("FAIL", c, f"{who} has an empty password field: it logs in with no password")
        elif kind == "hash" and name == "root":
            rep.line("FAIL" if profile == "production" else "INFO", c,
                     f"root has a usable password hash ({profile} profile)")
        elif kind == "hash":
            rep.line("INFO", c, f"{who} has a usable password hash")
        if uid == 0 and name != "root":
            rep.line("FAIL", c, f"{who} has uid 0: a second root account")
    for name, _uid, _gid, _kind, shell in acc.entries:
        if shell and shell not in NOLOGIN:
            rep.line("INFO", c, f"login shell {show(name)[1:]}: {show(shell)[1:]}")
    rep.passed(c, f"{len(acc.entries)} accounts: no empty password, no second uid 0"
               + (", root password locked" if profile == "production" else ""))


def check_debug_tools(rep, members, profile):
    # Check c. owner question 146: no debug tools and no package
    # manager in the production image; they belong to the debug image
    # (trusted-imx95-image-debug.bb), which never holds production keys.
    c = "debug-tools"
    rep.start()
    status = "FAIL" if profile == "production" else "INFO"
    count = 0
    for n in sorted(members):
        m = members[n]
        if m.kind == "dir":
            parts = n.split("/")
            # imx-test's install directory (its meta-imx recipe is not read
            # here; unit_tests and imx-test are the names it is known by).
            if parts[-1] == "imx-test" or n == "unit_tests":
                rep.line(status, c, f"{show(n)}/ (imx-test, NXP test suite)")
                count += 1
            continue
        d, base = posixpath.split(n)
        if d not in BIN_DIRS:
            continue
        what = DEBUG_TOOLS.get(base)
        if what is None and base.startswith("tpm2_"):
            what = "tpm2-tools"
        if what is None and base.startswith("imx-test"):
            what = "imx-test, NXP test suite"
        if what is None and COMPILER_RE.match(base):
            what = "compiler"
        if what is not None:
            rep.line(status, c, f"{show(n)} ({what})")
            count += 1
        elif base in SHELLS:
            rep.line("INFO", c, f"shell present: {show(n)}")
    if profile == "debug" and count:
        rep.line("INFO", c, f"{count} debug or admin tools allowed in the debug profile")
    rep.passed(c, f"no debug tool, package manager or compiler ({profile} profile)")


def check_private_keys(rep, members):
    # Check d. Keys on this device live in the enclave (docs/SPEC.md, the
    # secure-key-handling row); a PEM or OpenSSH private key in the image is
    # a key outside it, readable by anyone who reads the image. The contents
    # are never printed. Binary files (a NUL in their first bytes) are
    # skipped: ssh-keygen carries the OpenSSH header as a string constant.
    c = "private-keys"
    rep.start()
    scanned = 0
    for n in sorted(members):
        m = members[n]
        if m.kind != "reg" or not m.head:
            continue
        head = m.head
        if b"\0" in head:
            continue
        scanned += 1
        found = KEY_HEADER_RE.search(head.lstrip(b"\xef\xbb\xbf"))
        if found:
            kind = "OpenSSH" if found.group(1) == b"OPENSSH " else "PEM"
            rep.line("FAIL", c, f"{show(n)}: {kind} private-key header")
    rep.passed(c, f"no private-key header in {scanned} text files")


def check_world_writable(rep, members):
    # Check e. owner question 146: the root is read-only, but the
    # same tree is the source of any overlay or copy; a world-writable file
    # or a world-writable directory without the sticky bit lets any process
    # replace what another runs or reads.
    c = "world-writable"
    rep.start()
    bad = []
    for n in sorted(members):
        m = members[n]
        if m.kind == "reg" and m.mode & 0o002:
            bad.append(f"{show(n)} file mode {m.mode:04o}")
        elif m.kind == "dir" and m.mode & 0o002 and not m.mode & 0o1000:
            bad.append(f"{show(n)} directory mode {m.mode:04o} without the sticky bit")
    rep.many("FAIL", c, bad)
    rep.passed(c, "no world-writable file, no world-writable directory without the sticky bit")


def check_ownership(rep, members, acc):
    # Check f. A file owned by a uid or gid with no account is owned by
    # whichever account later takes that number; the image's accounts come
    # from base-passwd and the recipes' useradd lines (xkmsd_git.bb).
    c = "ownership"
    rep.start()
    if not acc.have_entries or not acc.have_groups:
        rep.line("FAIL", c, "no /etc/passwd or /etc/group to resolve owners against")
        return
    bad = []
    for n in sorted(members):
        m = members[n]
        if m.uid not in acc.uids:
            bad.append(f"{show(n)} owner uid {m.uid} has no passwd entry")
        if m.gid not in acc.gids:
            bad.append(f"{show(n)} group gid {m.gid} has no group entry")
    rep.many("FAIL", c, bad)
    rep.passed(c, f"every owner and group of {len(members)} members has an entry")


def ssh_split(s):
    """Splits an sshd_config argument string as OpenSSH's argv_split() with
    terminate_on_comment does: words separated by spaces and tabs, '' and ""
    quotes removed, a backslash escaping a quote, a backslash or (outside
    quotes) a space, a word starting with # ending the line. None when a
    quote is not closed (sshd refuses the line)."""
    out, i, n = [], 0, len(s)
    while i < n:
        if s[i] in " \t":
            i += 1
            continue
        if s[i] == "#":
            break
        word, quote = [], None
        while i < n:
            ch = s[i]
            if ch == "\\" and i + 1 < n and (s[i + 1] in "'\"\\" or (quote is None and s[i + 1] == " ")):
                word.append(s[i + 1])
                i += 2
                continue
            if quote is None and ch in " \t":
                break
            if quote is None and ch in "'\"":
                quote = ch
            elif quote is not None and ch == quote:
                quote = None
            else:
                word.append(ch)
            i += 1
        if quote is not None:
            return None
        out.append("".join(word))
    return out


def archive_glob(members, pattern):
    """glob(3) over the archive, as sshd expands an Include: each component is
    matched against the names in one directory (links followed), a wildcard
    never matches a / or a leading dot, and the matches come sorted."""
    paths = [""]
    for comp in [p for p in pattern.split("/") if p]:
        nxt = []
        for base in paths:
            if not any(ch in comp for ch in "*?["):
                nxt.append(f"{base}/{comp}" if base else comp)
                continue
            real, err, _ = walk(members, base)
            d = members.get(real) if err is None else None
            if real != "" and (d is None or d.kind != "dir"):
                continue
            prefix = real + "/" if real else ""
            names = {n[len(prefix):].split("/", 1)[0] for n in members if n and n.startswith(prefix)}
            for name in sorted(names):
                if fnmatch.fnmatchcase(name, comp) and (comp.startswith(".") or not name.startswith(".")):
                    nxt.append(f"{base}/{name}" if base else name)
        paths = nxt
    return sorted(p for p in paths if walk(members, p)[1] is None)


def sshd_value(k, args):
    """The literal the report prints for the arguments of the option with
    internal name k: one of the values of SSHD_OPTIONS[k], or SSHD_BAD for
    anything sshd refuses. Nothing read from the file is returned."""
    if len(args) != 1:
        return SSHD_BAD
    return SSHD_OPTIONS[k][2].get(args[0].lower(), SSHD_BAD)


def sshd_options(members, rep, c, top="etc/ssh/sshd_config"):
    """Effective global sshd options, read as OpenSSH's servconf.c reads
    them: keywords case-insensitive and ended by a space, a tab or one =,
    arguments split and unquoted as ssh_split(), the first value of a
    keyword wins, Include globs expanded in order where the Include stands.
    Each Include is read again wherever it stands (sshd caches a file's
    text, not its effect), in the context it stands in: a file included
    inside a Match block belongs to that block. A Match ends at the end of
    the file it stands in (sshd restores the includer's Match state).
    Lines in a Match block set no global value, and a block that sets a
    password option to anything but no fails. A line or file sshd would
    refuse (an Include loop or nesting past SSHD_MAX_DEPTH among them), a
    file that was not read, an Include path this audit cannot resolve, and
    more than SSHD_MAX_LOADS inclusions in all, fail.
    Returns {internal name of SSHD_KEYWORDS: (arguments, where)}, with
    OpenSSH's default for an option no file sets."""
    opts = {}
    stack = []
    state = {"loads": 0, "noted": False}

    def load(path, depth, match):
        # match: where the Match block enclosing this inclusion starts, or
        # None when it stands in global context.
        if depth > SSHD_MAX_DEPTH:
            rep.line("FAIL", c, f"{show(path)}: Include nested deeper than {SSHD_MAX_DEPTH}; sshd refuses it")
            return
        if path in stack:
            rep.line("FAIL", c, f"{show(path)}: includes itself (an Include loop); sshd refuses it")
            return
        state["loads"] += 1
        if state["loads"] > SSHD_MAX_LOADS:
            if state["loads"] == SSHD_MAX_LOADS + 1:
                rep.line("FAIL", c, f"{show(path)}: more than {SSHD_MAX_LOADS} inclusions in all; "
                         "the options of the rest are unknown")
            return
        body = text(members, path)
        if body is None:
            rep.line("FAIL", c, f"{show(path)}: not read (not a regular file in the archive, or a file "
                     f"outside /etc/ssh or larger than {SMALL_MAX} bytes): its options are unknown")
            return
        stack.append(path)
        try:
            lines(path, body, depth, match)
        finally:
            stack.pop()

    def lines(path, body, depth, match):
        for num, raw in enumerate(body.splitlines(), 1):
            where = f"{show(path)} line {num}"
            line = raw.rstrip(" \t\r\n\f")
            km = re.match(r"[ \t]*([^ \t\"=]*)", line)
            kw, rest = km.group(1), line[km.end():]
            if kw.startswith("#") or not line.strip(" \t"):
                continue
            if not kw or rest.startswith('"'):
                rep.line("FAIL", c, f"{where}: a keyword sshd does not read this way: {line.strip()!r}")
                continue
            rest = rest.lstrip(" \t")
            if rest.startswith("="):
                rest = rest[1:].lstrip(" \t")
            args = ssh_split(rest)
            if args is None:
                rep.line("FAIL", c, f"{where}: {kw}: a quote is not closed; sshd refuses the file")
                continue
            if not args:
                rep.line("FAIL", c, f"{where}: {kw} without an argument; sshd refuses the file")
                continue
            low = kw.lower()
            if low == "match":
                if not state["noted"]:
                    state["noted"] = True
                    rep.line("INFO", c, f"{where}: Match blocks are not evaluated; "
                             "a password option set in one must be no")
                match = where
                continue
            if low == "include":
                for pat in args:
                    if pat.startswith("~"):
                        rep.line("FAIL", c, f"{where}: an Include path starting with ~ is not resolved: "
                                 "the options it sets are unknown")
                        continue
                    for inc in archive_glob(members, norm(pat if pat.startswith("/") else "etc/ssh/" + pat)):
                        load(inc, depth + 1, match)
                continue
            k = SSHD_KEYWORDS.get(low)
            if k is None:
                continue
            if match:
                shown = sshd_value(k, args)
                if k in ("opt_typed", "opt_kbd") and shown != "no":
                    rep.line("FAIL", c, f"{where}: {SSHD_OPTIONS[k][0]} {shown} in the Match block of "
                             f"{match}: password login may be permitted for the connections it matches")
                continue
            opts.setdefault(k, (args, where))

    if resolve(members, top) not in members:
        rep.line("INFO", c, f"no {show(top)}: OpenSSH's defaults apply")
    else:
        load(top, 0, None)
    for k, (_label, default, _values) in SSHD_OPTIONS.items():
        opts.setdefault(k, ([default], "OpenSSH's default"))
    return opts


def check_sshd(rep, members, profile):
    # Check g. The production image installs no ssh server
    # (trusted-imx95-image.bb IMAGE_INSTALL): in the production profile an
    # OpenSSH server fails. The debug image installs one, key-only
    # (trusted-imx95-image-debug.bb). In either profile a server that is
    # there does not accept passwords, and root does not log in with one. Only an explicit
    # no turns a password option off; a value sshd does not support fails.
    # Every option value the report prints is a literal of SSHD_OPTIONS or
    # SSHD_BAD chosen by sshd_value(), never text read from the image.
    c = "sshd"
    rep.start()
    sshd = [d + "/sshd" for d in BIN_DIRS if lookup(members, d + "/sshd") is not None]
    for d in BIN_DIRS:
        if lookup(members, d + "/dropbear") is not None:
            rep.line("INFO", c, f"{show(d + '/dropbear')} present; its options are not read")
            break
    if not sshd:
        rep.passed(c, "no OpenSSH server in the archive")
        return
    if profile == "production":
        rep.line("FAIL", c, f"{show(sshd[0])} present: the production image installs no ssh server")
    else:
        rep.line("INFO", c, f"{show(sshd[0])} present ({profile} profile)")
    # sshd_config_readonly is the file sshd reads on a read-only root
    # (OE-core's read_only_rootfs_hook sets SSHD_OPTS to -f it in
    # /etc/default/ssh): when the archive holds it, it is read the same way.
    tops = ["etc/ssh/sshd_config"]
    if resolve(members, "etc/ssh/sshd_config_readonly") in members:
        tops.append("etc/ssh/sshd_config_readonly")
    for top in tops:
        sshd_config_check(rep, c, members, top)
    rep.passed(c, "sshd accepts no password")


def sshd_config_check(rep, c, members, top):
    # The password rules of check g on one sshd configuration file, top. A
    # line about a file other than sshd_config names it at its end.
    o = sshd_options(members, rep, c, top)
    tag = f" ({show(top)})" if top != "etc/ssh/sshd_config" else ""
    v = {}
    for k, (label, _default, values) in SSHD_OPTIONS.items():
        args, where = o[k]
        v[k] = sshd_value(k, args)
        if v[k] == SSHD_BAD:
            rep.line("FAIL", c, f"{label} ({where}): not a value sshd supports "
                     f"({', '.join(values)})")
    typed = v["opt_typed"] != "no"
    pam_kbd = v["opt_kbd"] != "no" and v["opt_pam"] != "no"
    if typed:
        rep.line("FAIL", c, f"PasswordAuthentication {v['opt_typed']}: password authentication is permitted{tag}")
    if pam_kbd:
        rep.line("FAIL", c, f"KbdInteractiveAuthentication {v['opt_kbd']} with UsePAM "
                 f"{v['opt_pam']}: password login through PAM is permitted{tag}")
    if v["opt_root"] == "yes" and (typed or pam_kbd):
        rep.line("FAIL", c, f"PermitRootLogin yes: root logs in with a password{tag}")
    rep.line("INFO", c, f"PermitRootLogin {v['opt_root']}, PasswordAuthentication "
             f"{v['opt_typed']}, KbdInteractiveAuthentication "
             f"{v['opt_kbd']}, UsePAM {v['opt_pam']}{tag}")



def recipe_auto_enable(repo):
    # The xkmsd recipe's SYSTEMD_AUTO_ENABLE: "enable" or "disable"; the last
    # assignment wins, as in BitBake when none is conditional.
    path = os.path.join(repo, REPO_RECIPE)
    try:
        with open(path, encoding="utf-8") as fh:
            body = fh.read()
    except (OSError, UnicodeDecodeError) as err:
        raise Usage(f"{path}: cannot read the xkmsd recipe ({err.__class__.__name__})") from None
    values = AUTO_ENABLE_RE.findall(body)
    value = values[-1].strip() if values else "enable"
    if value not in ("enable", "disable"):
        raise Usage(f"{path}: SYSTEMD_AUTO_ENABLE \"{value}\" is neither enable nor disable")
    return value


# systemd's unit search path for the system manager, highest precedence
# first (systemd.unit(5), "Unit File Load Path"; /lib/systemd/system where
# /usr is not merged).
UNIT_DIRS = (
    "etc/systemd/system.control", "run/systemd/system.control", "run/systemd/transient",
    "run/systemd/generator.early", "etc/systemd/system", "etc/systemd/system.attached",
    "run/systemd/system", "run/systemd/system.attached", "run/systemd/generator",
    "usr/local/lib/systemd/system", SYSTEM_UNIT_DIR, "lib/systemd/system",
    "run/systemd/generator.late",
)
# What a drop-in may set for xkmsd.service and only be reported: its
# description and its timeouts (systemd ships a service.d/ drop-in setting
# TimeoutStopFailureMode). Any other setting, the sandbox's included, fails.
UNIT_DROPIN_SAFE = {
    ("Unit", "Description"), ("Unit", "Documentation"),
    ("Service", "TimeoutSec"), ("Service", "TimeoutStartSec"), ("Service", "TimeoutStopSec"),
    ("Service", "TimeoutAbortSec"), ("Service", "TimeoutStopFailureMode"), ("Service", "RestartSec"),
}
UNIT_KEY_RE = re.compile(r"[A-Za-z0-9_-]+\Z")
# The directories of systemd's dependency links (systemd.unit(5)).
UNIT_LINK_DIR_RE = re.compile(r"\.(?:wants|requires|upholds)\Z")
# What makes one unit start or enable another: the [Unit] dependencies that
# start the units they name (systemd.unit(5): Wants=, Requires=, BindsTo=,
# Upholds=, OnFailure=, OnSuccess=), the unit a trigger unit activates
# (systemd.socket(5) Service=, systemd.path(5) and systemd.timer(5) Unit=),
# and [Install] Also=, which enabling the unit (a preset at first boot
# among the ways) enables too.
UNIT_PULL_KEYS = {("Unit", k) for k in ("Wants", "Requires", "BindsTo", "Upholds", "OnFailure", "OnSuccess")} | {
    ("Socket", "Service"), ("Path", "Unit"), ("Timer", "Unit"), ("Install", "Also")}
# Trigger units: one activates the service of its own name unless it names
# another (systemd.socket(5), systemd.path(5), systemd.timer(5)).
UNIT_TRIGGERS = (".socket", ".path", ".timer")
# systemd.preset(5) directories, in precedence order.
PRESET_DIRS = ("etc/systemd/system-preset", "run/systemd/system-preset",
               "usr/local/lib/systemd/system-preset", "usr/lib/systemd/system-preset",
               "lib/systemd/system-preset")


def sd_entry(members, path):
    """How systemd sees the unit or drop-in file at path: ("absent", None),
    ("masked", None) for a link to /dev/null or an empty file, ("file",
    member) for a regular file (links followed inside the archive) whose
    contents were kept, or ("bad", why) for anything else."""
    parent, _, base = path.rpartition("/")
    real_parent, err, _ = walk(members, parent)
    if err is not None or members[real_parent].kind != "dir":
        return "absent", None
    m = members.get(f"{real_parent}/{base}" if real_parent else base)
    if m is None:
        return "absent", None
    if m.kind == "sym" and m.linkname == "/dev/null":
        return "masked", None
    final, err, _ = walk(members, path)
    if err is not None:
        return "bad", err
    m = members[final]
    if m.kind != "reg":
        return "bad", f"{show(final)} is not a regular file"
    if m.data is None:
        return "bad", f"{show(final)} not read (larger than {SMALL_MAX} bytes, or not a unit or .conf name)"
    if not m.data:
        return "masked", None
    return "file", m


def dropin_dir_names(unit):
    """The name-specific drop-in directories systemd reads for unit in one
    unit directory, most specific first: unit.d, then one per dash prefix
    (a-b-.service.d, a-.service.d). The type's own (service.d) is not one:
    unit_dropins searches it after every name-specific directory."""
    stem, _, kind = unit.rpartition(".")
    names = [unit + ".d"]
    parts = stem.split("-")
    for i in range(len(parts) - 1, 0, -1):
        names.append("-".join(parts[:i]) + f"-.{kind}.d")
    return names


def unit_names(members, unit):
    """Every name systemd knows unit by, each of which has drop-ins: unit,
    each unit name its unit file's links pass through, and each link
    directly in a unit directory that leads to one of those names (an alias,
    as Alias= installs). Taken as a closure both ways, so an alias of an
    alias counts; a name may be counted that systemd would not (its drop-ins
    are audited too), none is missed."""
    kind = "." + unit.rpartition(".")[2]
    real_dirs = set()
    for d in UNIT_DIRS:
        real, err, _ = walk(members, d)
        if err is None and members[real].kind == "dir":
            real_dirs.add(real)
    edges = []
    for n, m in members.items():
        base = posixpath.basename(n)
        if m.kind != "sym" or posixpath.dirname(n) not in real_dirs or not base.endswith(kind):
            continue
        final, _, seen = walk(members, n)
        ends = {posixpath.basename(members[s].linkname.rstrip("/")) for s in seen if members[s].kind == "sym"}
        ends.add(posixpath.basename(m.linkname.rstrip("/")))
        if final:
            ends.add(posixpath.basename(final))
        edges.append((base, {e for e in ends if e.endswith(kind) and e != base}))
    names, grew = {unit}, True
    while grew:
        grew = False
        for base, ends in edges:
            if base in names and not ends <= names:
                names |= ends
                grew = True
            elif base not in names and ends & names:
                names.add(base)
                grew = True
    return names


def unit_dropins(members, unit):
    """The drop-ins systemd applies to unit, in the order it applies them:
    [(path, state, member or why)] with state file or bad. Directories are
    taken in systemd's priority order: for each name of the unit
    (unit_names), each unit directory in search-path order with the name's
    own directories (dropin_dir_names); then, after every name-specific
    one, the type's own (service.d) in search-path order. A .conf name
    found first hides the same name later, so a name-specific drop-in hides
    a type-wide one wherever each lies; a link to /dev/null or an empty
    file masks it. Between two names of one unit systemd's order is not
    fixed, so a same-named drop-in under another name is kept as well (both
    are audited). The survivors sort by name."""
    kind = unit.rpartition(".")[2]
    names = unit_names(members, unit)
    dirs = [(name, f"{d}/{x}") for name in [unit] + sorted(names - {unit})
            for d in UNIT_DIRS for x in dropin_dir_names(name)]
    dirs += [(None, f"{d}/{kind}.d") for d in UNIT_DIRS]
    found, also = {}, []
    for group, dpath in dirs:
        real, err, _ = walk(members, dpath)
        if err is not None or members[real].kind != "dir":
            continue
        prefix = real + "/"
        for n in sorted(members):
            if not n.startswith(prefix) or "/" in n[len(prefix):]:
                continue
            base = n[len(prefix):]
            if not base.endswith(".conf"):
                continue
            state, got = sd_entry(members, f"{dpath}/{base}")
            entry = (f"{dpath}/{base}", state, got)
            if base not in found:
                found[base] = (group, entry)
            elif group is not None and found[base][0] not in (None, group) and state != "masked":
                also.append((base, entry))
    kept = [(b, e) for b, (_, e) in found.items() if e[1] != "masked"] + also
    return [e for _, e in sorted(kept, key=lambda x: (x[0], x[1][0]))]


def unit_assignments(data, strict=True):
    """[(line number, section, key, value)] for every assignment in a unit
    file, as systemd parses it: # and ; start a comment, a trailing
    backslash continues the value on the next line (joined with a space).
    Raises ValueError naming the line for what systemd would not take as a
    section or an assignment. With strict false, such a line is skipped as
    systemd skips it (it logs one and reads on), and bytes that are not
    UTF-8 are replaced."""
    try:
        lines = data.decode("utf-8").splitlines()
    except UnicodeDecodeError as err:
        if strict:
            raise ValueError("not UTF-8") from err
        lines = data.decode("utf-8", "replace").splitlines()
    out, section, cur = [], None, None
    for n, raw in enumerate(lines, 1):
        s = raw.strip()
        if cur is not None:
            if s[:1] in ("#", ";"):
                continue
            more = s.endswith("\\")
            cur[3] += " " + (s[:-1] if more else s)
            if not more:
                cur = None
            continue
        if not s or s[0] in "#;":
            continue
        if s[0] == "[":
            if len(s) < 3 or s[-1] != "]":
                if strict:
                    raise ValueError(f"line {n}: a section header that is not closed")
                continue
            section = s[1:-1]
            continue
        key, eq, value = s.partition("=")
        key = key.strip()
        more = s.endswith("\\")
        entry = [n, section, key, value[:-1] if more else value]
        why = None
        if not eq or not UNIT_KEY_RE.match(key):
            why = f"line {n}: neither a section nor an assignment"
        elif section is None:
            why = f"line {n}: an assignment before any section"
        if why is None:
            out.append(entry)
        elif strict:
            raise ValueError(why)
        cur = entry if more else None
    return [(n, section, key, value.strip()) for n, section, key, value in out]


def dir_children(members):
    """{directory: [member directly in it]} over the archive."""
    out = {}
    for n in members:
        if n:
            out.setdefault(posixpath.dirname(n), []).append(n)
    return out


def real_dir(members, path):
    """path resolved inside the archive when it is a directory, else None."""
    real, err, _ = walk(members, path)
    if err is not None or members[real].kind != "dir":
        return None
    return real


def dependency_links(members, children):
    """[(path through its unit directory, member)] for every dependency link
    systemd reads at boot: a symbolic link directly in a *.wants/,
    *.requires/ or *.upholds/ directory directly in a unit directory, each
    directory followed when it is a link (a directory reached twice is read
    once). systemd ignores a link to /dev/null, and so does this."""
    out, done = [], set()
    for d in UNIT_DIRS:
        real = real_dir(members, d)
        if real is None:
            continue
        for sub in sorted(children.get(real, ())):
            base = posixpath.basename(sub)
            wants = real_dir(members, sub) if UNIT_LINK_DIR_RE.search(base) else None
            if wants is None or wants in done:
                continue
            done.add(wants)
            for n in sorted(children.get(wants, ())):
                m = members[n]
                target = posixpath.normpath(posixpath.join("/" + wants, m.linkname)) if m.kind == "sym" else ""
                if m.kind == "sym" and target != "/dev/null":
                    out.append((f"{d}/{base}/{posixpath.basename(n)}", n))
    return out


def link_names(members, n):
    """Every unit name the dependency link n can stand for: its own name
    (the one systemd starts), the name of each link it passes through and
    the name it ends at."""
    final, _, seen = walk(members, n)
    names = {posixpath.basename(n)}
    names |= {posixpath.basename(members[s].linkname.rstrip("/")) for s in seen if members[s].kind == "sym"}
    if final:
        names.add(posixpath.basename(final))
    return names


def sd_unescape(s):
    """systemd-escape(1) --unescape: "-" is "/" and "\\xNN" the byte NN."""
    raw, out, i = s.encode(), bytearray(), 0
    while i < len(raw):
        if raw[i:i + 2] == b"\\x" and re.fullmatch(rb"[0-9A-Fa-f]{2}", raw[i + 2:i + 4]):
            out.append(int(raw[i + 2:i + 4], 16))
            i += 4
        else:
            out.append(0x2F if raw[i] == 0x2D else raw[i])
            i += 1
    return out.decode("utf-8", "replace")


def name_specifiers(unit):
    """The systemd.unit(5) specifiers that a unit called unit expands from
    its own name: %n %N %p %P %j %J, and %i %I %f unless unit is a template
    (foo@.service), whose instance is any string. unit None (a drop-in of a
    whole type or of a dash prefix, which applies to units of many names)
    expands none of them."""
    if unit is None:
        return {}
    stem = unit.rpartition(".")[0]
    prefix, at, instance = stem.partition("@")
    last = prefix.rpartition("-")[2]
    spec = {"p": prefix, "P": sd_unescape(prefix), "j": last, "J": sd_unescape(last)}
    if not (at and not instance):
        spec.update(n=unit, N=stem, i=instance, I=sd_unescape(instance),
                    f="/" + sd_unescape(instance or prefix))
    return spec


def specifier_word(word, unit):
    """(regex, expanded) for one word of a dependency value read in the unit
    called unit (see name_specifiers). A specifier this does not expand (one
    of the host, the boot, the user or a directory, any name specifier when
    the name is not known, or one systemd does not define) matches any
    string in the regex, and expanded is then None."""
    spec = name_specifiers(unit)
    pattern, text, i = [], [], 0
    while i < len(word):
        ch, i = word[i], i + 1
        if ch == "%":
            key, i = word[i:i + 1], i + 1
            if key == "%":
                ch = "%"
            elif key in spec:
                ch = spec[key]
            else:
                pattern.append(".*")
                text = None
                continue
        pattern.append(re.escape(ch))
        if text is not None:
            text.append(ch)
    return "".join(pattern), None if text is None else "".join(text)


def specifier_pulls(names, value, units):
    """[why] for every word of value holding a specifier that names, or may
    name, one of names when read in any of units."""
    out = []
    for word in value.split():
        if "%" not in word:
            continue
        for unit in units:
            pattern, expanded = specifier_word(word, unit)
            if expanded is not None and expanded in names:
                why = f"{word} names it ({expanded})"
            elif expanded is None and any(re.fullmatch(pattern, nm, re.S) for nm in names):
                why = f"{word} holds a specifier the audit does not expand: what it starts is unknown"
            else:
                continue
            if why not in out:
                out.append(why)
    return out


def unit_pulls(members, children, names):
    """[why] for every unit file or drop-in in a unit directory that can
    start or enable a unit of names: an assignment of UNIT_PULL_KEYS that
    names one, a trigger unit (UNIT_TRIGGERS) of the name of one, and a file
    whose contents are unknown. The files of names themselves are left out:
    check h audits their drop-ins, and a unit does not start itself. A word
    holding a specifier is expanded in the unit the file belongs to (the
    name it is listed under and the name of the unit file it links to; the
    unit of a drop-in directory, none for a type or dash-prefix one), and
    one that may name a unit of names through a specifier not expanded fails
    closed (specifier_pulls)."""
    out, done = [], set()
    files = []
    for d in UNIT_DIRS:
        real = real_dir(members, d)
        if real is None:
            continue
        for sub in sorted(children.get(real, ())):
            base = posixpath.basename(sub)
            shown = f"{d}/{base}"
            if base.endswith(UNIT_SUFFIXES):
                if base in names:
                    continue
                stem, _, kind = base.rpartition(".")
                if "." + kind in UNIT_TRIGGERS and stem + ".service" in names:
                    if sd_entry(members, shown)[0] != "masked":
                        out.append(f"{show(shown)} activates the service of its name")
                files.append((shown, base))
            elif base.endswith(".d") and base[:-2] not in names:
                dropins = real_dir(members, sub)
                if dropins is None:
                    continue
                unit = base[:-2]
                stem = unit.rpartition(".")[0]
                if not stem or stem.endswith("-"):
                    unit = None
                for n in sorted(children.get(dropins, ())):
                    if n.endswith(".conf"):
                        files.append((f"{shown}/{posixpath.basename(n)}", unit))
    said = set()
    for path, unit in files:
        state, got = sd_entry(members, path)
        if state in ("absent", "masked"):
            continue
        if state == "bad":
            out.append(f"{show(path)}: {got}: what it starts is unknown")
            continue
        final = walk(members, path)[0]
        first = final not in done
        done.add(final)
        units = [unit]
        target = posixpath.basename(final) if final else ""
        if unit is not None and target != unit and target.endswith(UNIT_SUFFIXES) and path.rpartition("/")[2] == unit:
            units.append(target)
        for n, section, key, value in unit_assignments(got.data, strict=False):
            if (section, key) not in UNIT_PULL_KEYS:
                continue
            where = f"{show(path)} line {n}: [{show(section)[1:]}] {key}="
            if first and names & set(value.split()):
                out.append(f"{where} names it")
            for why in specifier_pulls(names, value, units):
                if (final, n, key, why) not in said:
                    said.add((final, n, key, why))
                    out.append(f"{where} {why}")
    return out


def preset_enables(members, children, names):
    """[why] for each unit of names systemd's first-boot preset would enable
    (systemd.preset(5)): the *.preset files of PRESET_DIRS, a same-named
    file in an earlier directory hiding a later one, a /dev/null link or an
    empty file masking it, are read in file-name order; the first enable,
    disable or ignore line whose glob matches the name decides, and systemd
    enables a name no line matches. A preset file that was not read fails."""
    files, out, rules = {}, [], []
    for d in PRESET_DIRS:
        real = real_dir(members, d)
        if real is None:
            continue
        for n in children.get(real, ()):
            base = posixpath.basename(n)
            if base.endswith(".preset"):
                files.setdefault(base, f"{d}/{base}")
    for base in sorted(files):
        path = files[base]
        state, got = sd_entry(members, path)
        if state == "bad":
            out.append(f"{show(path)}: {got}: its rules are unknown")
            continue
        if state != "file":
            continue
        for num, raw in enumerate(got.data.decode("utf-8", "replace").splitlines(), 1):
            words = raw.split()
            if len(words) >= 2 and words[0] in ("enable", "disable", "ignore"):
                rules.append((words[0], words[1], f"{show(path)} line {num}"))
    for name in sorted(names):
        rule = next((r for r in rules if fnmatch.fnmatchcase(name, r[1])), None)
        if rule is None:
            out.append(f"no preset rule matches {name}, which systemd then enables")
        elif rule[0] == "enable":
            out.append(f"{rule[2]}: enable {rule[1]} matches {name}")
    return out


def check_units(rep, members, repo, auto_enable, profile="production"):
    # Check h. docs/SPEC.md, `platform-image`: the board runs xkmsd; its unit
    # is platform-image/recipes-security/xkmsd/files/xkmsd.service, which
    # carries the owner question 147 sandbox. The effective unit is
    # built as systemd builds it: the first unit file found on the unit
    # search path, then every drop-in from xkmsd.service.d/ (and those of the
    # unit's other names) and the shared service.d/ in systemd's precedence
    # order (unit_dropins). The unit is the repository's
    # file unchanged (with --repo), no drop-in sets anything but a timeout or
    # a description, and the unit is enabled exactly when xkmsd_git.bb's
    # SYSTEMD_AUTO_ENABLE says "enable" (the recipe ships it "disable" until
    # an enclave backend exists: the daemon refuses to start without one).
    # Enabled means a dependency link (dependency_links) whose name, or a
    # name it passes through, is one of the unit's names (unit_names, its
    # aliases among them). With "disable", whatever else can start or
    # enable it at boot fails too: another unit or drop-in that pulls it in
    # (unit_pulls) and a first-boot preset that enables it (preset_enables).
    #
    # The development profile (DEV_RECIPE) is the debug image's alone. With
    # --profile debug the unit must be enabled whatever xkmsd_git.bb says,
    # DEV_CONFIG must be a regular file, and the drop-in at DEV_DROPIN_PATH
    # (the recipe's one path) must set exactly DEV_DROPIN_SETS (it is
    # reported, not failed); any other drop-in setting, a DEV_DROPIN of the
    # same content elsewhere included, fails as in production. With
    # --profile production anything at DEV_CONFIG fails unless it is absent
    # (absent): a dangling or looping link too; the drop-in fails as any other.
    # DEV_PROVISION, the drop-in's provisioning step, is held the same way: an
    # executable regular file in debug, absent in production. In debug it
    # must also be what DEV_RECIPE installs, root-owned mode 0755: the
    # ExecStartPre runs it as the xkmsd user, which a root-only mode (0700)
    # leaves unable to run it, and a mode that lets others write it hands
    # them the step. Its path and links are held by check_xkmsd_perms.
    c = "units"
    debug = profile == "debug"
    final, err, _ = walk(members, DEV_CONFIG)
    dev_config = err is None and members[final].kind == "reg"
    pfinal, perr, _ = walk(members, DEV_PROVISION)
    dev_provision = perr is None and members[pfinal].kind == "reg" and members[pfinal].mode & 0o111 != 0
    rep.start()
    children = dir_children(members)
    names = unit_names(members, "xkmsd.service")
    enabled = dependency_links(members, children)
    for shown, n in enabled:
        shown = shown[len("etc/systemd/system/"):] if shown.startswith("etc/systemd/system/") else show(shown)
        rep.line("INFO", c, f"enabled: {shown} -> {show(members[n].linkname)[1:]}")
    links = [shown for shown, n in enabled if link_names(members, n) & names]
    recipe = f'{REPO_RECIPE} sets SYSTEMD_AUTO_ENABLE "{auto_enable}"'
    if debug:
        recipe = f"the debug profile runs the development profile ({DEV_RECIPE})"
        if not dev_config:
            rep.line("FAIL", c, f"no {show(DEV_CONFIG)} regular file: the debug image runs xkmsd on it; {recipe}")
    elif not absent(members, DEV_CONFIG):
        # Anything at the path fails, resolved or not: a dangling or looping
        # link is named with the reason the walk stopped.
        why = f" ({err})" if err is not None else ""
        rep.line("FAIL", c, f"{show(DEV_CONFIG)} is the development configuration: never on a production image{why}")
    if debug:
        if not dev_provision:
            rep.line("FAIL", c, f"no {show(DEV_PROVISION)} executable regular file: the debug image runs it "
                     f"before xkmsd; {recipe}")
        elif members[pfinal].uid != 0 or members[pfinal].mode & 0o7777 != 0o755:
            pm = members[pfinal]
            rep.line("FAIL", c, f"{show(DEV_PROVISION)} is uid {pm.uid} mode {pm.mode & 0o7777:04o}, not root-owned "
                     f"0755 as {DEV_RECIPE} installs it: the xkmsd user runs it before xkmsd")
    elif not absent(members, DEV_PROVISION):
        why = f" ({perr})" if perr is not None else ""
        rep.line("FAIL", c, f"{show(DEV_PROVISION)} is the development provisioning step: never on a production "
                 f"image{why}")
    if (debug or auto_enable == "enable") and not links:
        rep.line("FAIL", c, f"xkmsd.service is not enabled (no etc/systemd/system/*.wants/ link); {recipe}")
    if auto_enable == "disable" and not debug:
        for shown in links:
            rep.line("FAIL", c, f"xkmsd.service is enabled ({show(shown)}); {recipe}")
        for why in unit_pulls(members, children, names):
            rep.line("FAIL", c, f"xkmsd.service may be started: {why}; {recipe}")
        for why in preset_enables(members, children, names):
            rep.line("FAIL", c, f"xkmsd.service may be enabled at first boot: {why}; {recipe}")
    unit_path, unit = None, None
    for d in UNIT_DIRS:
        state, got = sd_entry(members, f"{d}/xkmsd.service")
        if state == "absent":
            continue
        unit_path = f"{d}/xkmsd.service"
        if state == "masked":
            rep.line("FAIL", c, f"xkmsd.service is masked ({show(unit_path)})")
        elif state == "bad":
            rep.line("FAIL", c, f"{show(unit_path)}: {got}")
        else:
            unit = got
        break
    if unit_path is None:
        rep.line("FAIL", c, "no xkmsd.service unit file in the archive")
    elif unit is not None and repo is None:
        rep.line("INFO", c, f"{show(unit_path)} not compared (no --repo)")
    elif unit is not None:
        with open(os.path.join(repo, REPO_UNIT), "rb") as fh:
            want = fh.read()
        if unit.data != want:
            rep.line("FAIL", c, f"{show(unit_path)} differs from {REPO_UNIT}")
    dropins = unit_dropins(members, "xkmsd.service")
    dev_dropin = False
    for path, state, got in dropins:
        if state == "bad":
            rep.line("FAIL", c, f"{show(path)}: {got}; a drop-in xkmsd.service would read")
            continue
        try:
            sets = unit_assignments(got.data)
        except ValueError as err:
            rep.line("FAIL", c, f"{show(path)}: {err}; a drop-in xkmsd.service would read")
            continue
        if debug and path == DEV_DROPIN_PATH and [s[1:] for s in sets] == DEV_DROPIN_SETS:
            dev_dropin = True
            rep.line("INFO", c, f"{show(path)} starts xkmsd.service on /{DEV_CONFIG} (development profile)")
            continue
        for n, section, key, _value in sets:
            where = f"{show(path)} line {n}: [{show(section)[1:]}] {key}="
            if (section, key) in UNIT_DROPIN_SAFE:
                rep.line("INFO", c, f"{where} applies to xkmsd.service")
            else:
                rep.line("FAIL", c, f"{where}: a drop-in changes xkmsd.service")
    if debug and not dev_dropin:
        rep.line("FAIL", c, f"no {DEV_DROPIN} drop-in that starts xkmsd.service on /{DEV_CONFIG}; {recipe}")
    state = "enabled" if links else "installed, not enabled"
    rep.passed(c, f"xkmsd.service {state} as {recipe} ({len(enabled)} enabled units, "
               f"{len(dropins)} drop-ins)"
               + (f", identical to {REPO_UNIT}" if repo is not None else ""))


def writable_by_others(m):
    why = []
    if m.uid != 0:
        why.append(f"owned by uid {m.uid}")
    if m.mode & 0o020:
        why.append(f"group-writable (gid {m.gid})")
    if m.mode & 0o002:
        why.append("world-writable")
    return why


def check_xkmsd_perms(rep, members):
    # Check i. xkmsd_git.bb do_install: /usr/bin/xkmsd 0755 and /etc/xkms
    # 0750 root:xkmsd with xkmsd.yaml 0640 root:xkmsd. Whoever can write the
    # binary or its configuration runs code or changes policy as xkmsd.
    # Whoever can write a directory on the way to them, or a link they are
    # reached through, can swap them; so every path the daemon's open would
    # go through is held to the same rule: the archive root, each parent
    # directory, each symbolic link (followed inside the archive, chains and
    # absolute targets included) and what it points to. Everything under
    # /etc/xkms, and under any directory a link there points to, is checked
    # the same way. A link whose target is not in the archive fails. The
    # development provisioning step (DEV_PROVISION), when the image has it,
    # is held to the same rule: xkmsd runs it before every start.
    c = "xkmsd-perms"
    rep.start()
    judged = {}

    def judge(n):
        if n in judged:
            return
        m = members[n]
        why = writable_by_others(m) if m.kind != "sym" else (
            [f"owned by uid {m.uid}"] if m.uid != 0 else [])
        judged[n] = why
        if why:
            rep.line("FAIL", c, f"{show(n)} writable by others than root: {', '.join(why)}")

    if "" not in members:
        rep.line("FAIL", c, "the archive has no entry for its root directory: its owner and mode are unknown")
    else:
        judge("")
    queue = ["usr/bin/xkmsd", "etc/xkms"]
    if not absent(members, DEV_PROVISION):
        queue.append(DEV_PROVISION)
    done = set()
    while queue:
        p = queue.pop(0)
        final, err, seen = walk(members, p)
        for n in seen:
            judge(n)
        if err is not None:
            rep.line("FAIL", c, err if err.startswith(show(p) + " ") else f"{show(p)}: {err}")
            continue
        if final in done:
            continue
        done.add(final)
        m = members.get(final)
        if m is None or m.kind != "dir":
            continue
        prefix = final + "/" if final else ""
        for n in sorted(n for n in members if n and n.startswith(prefix)):
            judge(n)
            if members[n].kind == "sym":
                queue.append(n)
    rep.passed(c, f"{len(judged)} xkmsd paths writable by root only")


def main(argv):
    ap = argparse.ArgumentParser(
        prog="platform-image-rootfs-audit.py",
        description="Offline audit of a platform-image rootfs archive "
                    "(<target>-<machine>.rootfs.tar*): setuid files, accounts, debug tools, "
                    "private keys, world-writable paths, owners, sshd, enabled units, xkmsd "
                    "permissions. Exit 0 pass, 1 fail, 2 usage or unreadable input.")
    ap.add_argument("--tar", required=True, metavar="FILE",
                    help=".tar, .tar.gz, .tar.xz, .tar.bz2, or .tar.zst (needs zstd on PATH)")
    ap.add_argument("--profile", choices=("production", "debug"), default="production",
                    help="debug turns debug tools and a root password into INFO and requires the "
                    "development xkmsd profile (default production)")
    ap.add_argument("--repo", metavar="DIR",
                    help="repository checkout: compare the image's xkmsd.service with " + REPO_UNIT
                    + " and read SYSTEMD_AUTO_ENABLE from " + REPO_RECIPE
                    + " (default: the checkout holding this script)")
    args = ap.parse_args(argv[1:])
    try:
        if args.repo is not None and not os.path.isfile(os.path.join(args.repo, REPO_UNIT)):
            raise Usage(f"--repo {args.repo}: no {REPO_UNIT}")
        auto_enable = recipe_auto_enable(args.repo if args.repo is not None else SCRIPT_REPO)
        members = read_archive(args.tar)
    except Usage as err:
        print(f"platform-image-rootfs-audit: {err}", file=sys.stderr)
        return 2
    rep = Report()
    rep.line("INFO", "archive", f"{os.path.basename(args.tar)}: {len(members)} members, "
             f"profile {args.profile}")
    acc = Accounts(members)
    check_setuid(rep, members)
    check_accounts(rep, acc, args.profile)
    check_debug_tools(rep, members, args.profile)
    check_private_keys(rep, members)
    check_world_writable(rep, members)
    check_ownership(rep, members, acc)
    check_sshd(rep, members, args.profile)
    check_units(rep, members, args.repo, auto_enable, args.profile)
    check_xkmsd_perms(rep, members)
    print(f"SUMMARY rootfs-audit: {'FAIL' if rep.failed else 'PASS'}")
    return 1 if rep.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
