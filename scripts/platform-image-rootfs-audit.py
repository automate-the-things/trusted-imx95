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
SCRIPT_REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# SYSTEMD_AUTO_ENABLE (bare, :${PN} or :xkmsd) with any plain assignment
# operator; poky's systemd.bbclass default is "enable" when the recipe sets none.
AUTO_ENABLE_RE = re.compile(
    r'^[ \t]*SYSTEMD_AUTO_ENABLE(?::\$\{PN\}|:xkmsd)?[ \t]*(?:\?\?=|\?=|:=|=)[ \t]*"([^"]*)"',
    re.M)

# Check a. Setuid and setgid regular files allowed in the image, path ->
# reason. Empty on purpose: booting the production image (systemd from
# packagegroup-core-boot, xkmsd, tee-supplicant) needs no setuid or setgid
# program, and xkmsd's unit sets NoNewPrivileges=yes and RestrictSUIDSGID=yes
# (hardening-survey section 8), so none of them could raise xkmsd's
# privileges anyway. An entry needs the owner's decision (#14) and a reason.
SETUID_ALLOW = {}

# Directories searched for tool names (checks c and g).
BIN_DIRS = ("bin", "sbin", "usr/bin", "usr/sbin", "usr/local/bin", "usr/local/sbin")

# Check c. hardening-survey section 7: "no gdb, no strace, no imx-test, no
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
# Shells present are reported (hardening-survey section 7: "no bash" in the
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

# Check g: OpenSSH's built-in defaults (sshd_config(5)).
SSHD_DEFAULTS = {
    "passwordauthentication": "yes",
    "permitrootlogin": "prohibit-password",
    "kbdinteractiveauthentication": "yes",
    "usepam": "no",
}
SSHD_ALIASES = {"challengeresponseauthentication": "kbdinteractiveauthentication"}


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
    return posixpath.basename(name) == "xkmsd.service" or "/xkmsd.service.d/" in name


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


def resolve(members, path, trail=None):
    """Follows symbolic links inside the archive; returns the final path or None on a loop.

    With trail (a list), every archive path the walk passes through, each
    directory and each link on the way, is appended to it in order.
    """
    parts = [p for p in path.split("/") if p not in ("", ".")]
    out = []
    hops = 0
    while parts:
        p = parts.pop(0)
        if p == "..":
            if out:
                out.pop()
            continue
        here = "/".join(out + [p])
        m = members.get(here)
        if trail is not None and m is not None:
            trail.append(here)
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


class Accounts:
    """etc/passwd, etc/shadow and etc/group, parsed."""

    def __init__(self, members):
        self.passwd_text = text(members, "etc/passwd")
        self.group_text = text(members, "etc/group")
        shadow_text = text(members, "etc/shadow")
        self.users = []  # (line number, fields)
        self.malformed = []
        for n, line in enumerate((self.passwd_text or "").splitlines(), 1):
            if not line.strip():
                continue
            f = line.split(":")
            if len(f) != 7 or not f[2].isdigit():
                self.malformed.append(n)
                continue
            self.users.append(f)
        self.shadow = {}
        for line in (shadow_text or "").splitlines():
            f = line.split(":")
            if len(f) >= 2:
                self.shadow.setdefault(f[0], f[1])
        self.uids = {int(f[2]) for f in self.users}
        self.gids = set()
        for line in (self.group_text or "").splitlines():
            f = line.split(":")
            if len(f) >= 3 and f[2].isdigit():
                self.gids.add(int(f[2]))

    def password(self, user):
        """(state, field): state is empty, locked or usable."""
        field = user[1]
        if field == "x":
            if user[0] not in self.shadow:
                return "locked", "x without a shadow entry"
            field = self.shadow[user[0]]
        if field == "":
            return "empty", field
        if field[0] in "*!":
            return "locked", field
        return "usable", field


def check_setuid(rep, members):
    # Check a. hardening-survey section 8: xkmsd's sandbox sets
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
    c = "accounts"
    rep.start()
    if acc.passwd_text is None:
        rep.line("FAIL", c, "no /etc/passwd in the archive")
        return
    for n in acc.malformed:
        rep.line("FAIL", c, f"/etc/passwd line {n} is malformed")
    for u in acc.users:
        state, _ = acc.password(u)
        if state == "empty":
            rep.line("FAIL", c, f"{u[0]} has an empty password field: it logs in with no password")
        elif state == "usable" and u[0] == "root":
            rep.line("FAIL" if profile == "production" else "INFO", c,
                     f"root has a usable password ({profile} profile)")
        elif state == "usable":
            rep.line("INFO", c, f"{u[0]} has a usable password")
        if u[2] == "0" and u[0] != "root":
            rep.line("FAIL", c, f"{u[0]} has uid 0: a second root account")
    for u in acc.users:
        if u[6] and u[6] not in NOLOGIN:
            rep.line("INFO", c, f"login shell {u[0]}: {u[6]}")
    rep.passed(c, f"{len(acc.users)} accounts: no empty password, no second uid 0"
               + (", root password locked" if profile == "production" else ""))


def check_debug_tools(rep, members, profile):
    # Check c. hardening-survey section 7: no debug tools and no package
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
    # Check e. hardening-survey section 7 mounts the root read-only, but the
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
    if acc.passwd_text is None or acc.group_text is None:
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


def sshd_options(members, rep, c):
    """Effective sshd options: the first global value wins, Include expanded.

    Match conditions are not evaluated: every keyword set after a Match line
    (in that file or an Include read inside it) is returned in the second
    value as (path, key, value), to be treated as one that may apply to some
    connection.
    """
    opts = {}
    cond = []
    seen = set()
    in_match = False

    def load(path, depth):
        nonlocal in_match
        body = text(members, path)
        if body is None or depth > 8 or path in seen:
            return
        seen.add(path)
        for line in body.splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            kv = re.split(r"\s*=\s*|\s+", line, maxsplit=1)
            key = kv[0].lower()
            val = kv[1] if len(kv) > 1 else ""
            key = SSHD_ALIASES.get(key, key)
            if key == "match":
                if not in_match:
                    rep.line("INFO", c, f"{show(path)}: Match block conditions not evaluated; "
                             "their settings are taken as applying")
                in_match = True
                continue
            if key == "include":
                for pat in val.split():
                    pat = norm(pat if pat.startswith("/") else "etc/ssh/" + pat)
                    for inc in sorted(n for n in members if fnmatch.fnmatchcase(n, pat)):
                        load(inc, depth + 1)
                continue
            first = val.split()[0].lower() if val.split() else ""
            if in_match:
                cond.append((path, key, first))
            else:
                opts.setdefault(key, first)

    if text(members, "etc/ssh/sshd_config") is None:
        rep.line("INFO", c, "no /etc/ssh/sshd_config: OpenSSH's defaults apply")
    else:
        load("etc/ssh/sshd_config", 0)
    for k, v in SSHD_DEFAULTS.items():
        opts.setdefault(k, v)
    return opts, cond


def check_sshd(rep, members):
    # Check g. The production image installs no ssh server
    # (trusted-imx95-image.bb IMAGE_INSTALL); if one is there, it does not
    # accept passwords, and root does not log in with one.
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
    rep.line("INFO", c, f"{show(sshd[0])} present")
    o, cond = sshd_options(members, rep, c)
    # A Match block may set an option for some connection: any value it sets
    # counts as possible (UsePAM is not allowed in Match; the global one holds).
    can = {k: {v} for k, v in o.items()}
    for path, k, v in cond:
        can.setdefault(k, set()).add(v)
        if (k in ("passwordauthentication", "kbdinteractiveauthentication", "permitrootlogin")
                and v == "yes"):
            rep.line("INFO", c, f"{show(path)}: a Match block sets {k} yes")
    password = "yes" in can["passwordauthentication"]
    pam_kbd = "yes" in can["kbdinteractiveauthentication"] and "yes" in can["usepam"]
    if password:
        rep.line("FAIL", c, "PasswordAuthentication yes: password authentication is permitted")
    if pam_kbd:
        rep.line("FAIL", c, "KbdInteractiveAuthentication yes with UsePAM yes: password login through PAM is permitted")
    if "yes" in can["permitrootlogin"] and (password or pam_kbd):
        rep.line("FAIL", c, "PermitRootLogin yes: root logs in with a password")
    rep.line("INFO", c, f"PermitRootLogin {o['permitrootlogin']}, PasswordAuthentication "
             f"{o['passwordauthentication']}, KbdInteractiveAuthentication "
             f"{o['kbdinteractiveauthentication']}, UsePAM {o['usepam']}")
    rep.passed(c, "sshd accepts no password")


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


def check_units(rep, members, repo, auto_enable):
    # Check h. docs/SPEC.md, `platform-image`: the board runs xkmsd; its unit
    # is platform-image/recipes-security/xkmsd/files/xkmsd.service, which
    # carries the hardening-survey section 8 sandbox. The image's copy is
    # that file unchanged (with --repo), with no drop-in, and enabled exactly
    # when xkmsd_git.bb's SYSTEMD_AUTO_ENABLE says "enable" (the recipe ships
    # it "disable" until an enclave backend exists: the daemon refuses to start
    # without one).
    c = "units"
    rep.start()
    wants = re.compile(r"^etc/systemd/system/[^/]+\.(?:wants|requires)/[^/]+$")
    enabled = sorted(n for n, m in members.items() if m.kind == "sym" and wants.match(n))
    for n in enabled:
        rep.line("INFO", c, f"enabled: {n[len('etc/systemd/system/'):]} -> {members[n].linkname}")
    mask = members.get("etc/systemd/system/xkmsd.service")
    if mask is not None and mask.kind == "sym" and mask.linkname == "/dev/null":
        rep.line("FAIL", c, "xkmsd.service is masked")
    links = [n for n in enabled if posixpath.basename(n) == "xkmsd.service"]
    recipe = f'{REPO_RECIPE} sets SYSTEMD_AUTO_ENABLE "{auto_enable}"'
    if auto_enable == "enable" and not links:
        rep.line("FAIL", c, f"xkmsd.service is not enabled (no etc/systemd/system/*.wants/ link); {recipe}")
    if auto_enable == "disable":
        for n in links:
            rep.line("FAIL", c, f"xkmsd.service is enabled ({show(n)}); {recipe}")
    unit_path = None
    for p in ("etc/systemd/system/xkmsd.service", "usr/lib/systemd/system/xkmsd.service",
              "lib/systemd/system/xkmsd.service"):
        if lookup(members, p) is not None:
            unit_path = p
            break
    dropins = sorted(n for n, m in members.items() if m.kind != "dir"
                     and re.match(r"^(?:etc|run|usr/lib|lib)/systemd/system/xkmsd\.service\.d/", n))
    if unit_path is None:
        rep.line("FAIL", c, "no xkmsd.service unit file in the archive")
    elif repo is None:
        rep.line("INFO", c, f"{show(unit_path)} not compared (no --repo)")
    else:
        ours = lookup(members, unit_path)
        with open(os.path.join(repo, REPO_UNIT), "rb") as fh:
            want = fh.read()
        if ours.data != want:
            rep.line("FAIL", c, f"{show(unit_path)} differs from {REPO_UNIT}")
    for n in dropins:
        rep.line("FAIL" if repo is not None else "INFO", c, f"{show(n)}: a drop-in changes xkmsd.service")
    state = "enabled" if links else "installed, not enabled"
    rep.passed(c, f"xkmsd.service {state} as {recipe} ({len(enabled)} enabled units)"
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
    # Symbolic links are followed, at the top and below /etc/xkms: the target,
    # every directory above it and every directory and link passed through on
    # the way (an intermediate link's directory too) must be root's alone, and
    # a link that does not resolve inside the archive fails.
    c = "xkmsd-perms"
    rep.start()
    targets = []
    seen = set()
    links = []
    passed = set()

    def add(real):
        if real in seen:
            return
        seen.add(real)
        targets.append(real)
        if members[real].kind != "dir":
            return
        for n in sorted(x for x in members if x.startswith(real + "/")):
            if members[n].kind == "sym":
                follow(n, f"{show(n)} -> {members[n].linkname} does not resolve inside the archive")
            elif n not in seen:
                seen.add(n)
                targets.append(n)

    def follow(p, missing):
        # Every directory and link the walk passes through counts: whoever
        # can replace one of them redirects the path.
        trail = []
        real = resolve(members, p, trail)
        for t in trail:
            if members[t].kind == "sym":
                if t not in links:
                    links.append(t)
            else:
                passed.add(t)
        if real is None or real not in members:
            rep.line("FAIL", c, missing)
            return
        add(real)

    for p in ("usr/bin/xkmsd", "etc/xkms"):
        follow(p, f"{show(p)} is not in the archive")
    for n in links:
        if members[n].uid != 0:
            rep.line("FAIL", c, f"{show(n)} writable by others than root: owned by uid {members[n].uid}")
    parents = set(passed)
    for n in targets + links + ["usr/bin/xkmsd", "etc/xkms"]:
        parts = n.split("/")
        parents.update("/".join(parts[:i]) for i in range(1, len(parts)))
    for n in targets + sorted(p for p in parents - seen if p in members and members[p].kind != "sym"):
        why = writable_by_others(members[n])
        if why:
            rep.line("FAIL", c, f"{show(n)} writable by others than root: {', '.join(why)}")
    rep.passed(c, f"{len(targets)} xkmsd paths writable by root only")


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
                    help="debug turns debug tools and a root password into INFO (default production)")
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
    check_sshd(rep, members)
    check_units(rep, members, args.repo, auto_enable)
    check_xkmsd_perms(rep, members)
    print(f"SUMMARY rootfs-audit: {'FAIL' if rep.failed else 'PASS'}")
    return 1 if rep.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
