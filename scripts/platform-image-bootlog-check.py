#!/usr/bin/env python3
"""Check a captured serial console log of one boot of the platform image.

Row #204, slice 13 (docs/plans/204.md). The log is read as text; the board is
never touched. The checks, in boot order (the stage list printed names how far
the boot got, so a boot that stops early names where):

  kernel     "Linux version <release>" equals the kernel release of the build
             in OUT (see build_release below for where it is read from).
  cmdline    "Kernel command line:" is present; on --route media it holds "ro"
             and a root= naming the partition the wks labels root.
  root       --route media: "VFS: Mounted root (...) readonly", the ext4 mount
             just before it (when the kernel names the filesystem UUID) is the
             root partition's filesystem, and the root is never re-mounted
             read-write. --route ram: the kernel runs init from the initramfs
             ("Run /init as init process") and mounts no block root.
  systemd    systemd starts ("systemd <n> running in system mode").
  multi-user systemd reaches the multi-user target.
  units      no unit failed, other than those docs/platform-image/board-boot.md
             tolerates for the route given.

Only the last boot in the log counts: everything before the last
"Linux version" line (U-Boot, an earlier boot) is skipped. Carriage returns
and ANSI colour codes are removed and lines are searched, not anchored, so
interleaved console noise is tolerated; noise alone never passes, since every
stage needs its own line.

Exit 0 PASS, 1 FAIL, 2 usage error or an unreadable input.
"""

import argparse
import glob
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
# The policy is fixed: the image's own wks and the tolerated units listed in
# board-boot.md, at their repository paths; no option replaces either.
WKS = os.path.join(REPO, "platform-image", "files", "wic", "trusted-imx95.wks.in")
BOARD_BOOT = os.path.join(REPO, "docs", "platform-image", "board-boot.md")

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][A-Za-z0-9]")
LINUX_RE = re.compile(r"Linux version (\S+)")
CMDLINE_RE = re.compile(r"Kernel command line:\s*(.*)$")
VFS_ROOT_RE = re.compile(r"VFS: Mounted root \((\S+) filesystem\)\s*(readonly)?\s*on device")
EXT4_MOUNT_RE = re.compile(
    r"EXT4-fs \(([^)]+)\): mounted filesystem\s*([0-9a-fA-F-]{36})?\s*(r/w|ro)?\b")
EXT4_REMOUNT_RE = re.compile(r"EXT4-fs \(([^)]+)\): re-mounted\b(.*)$")
RUN_INIT_RE = re.compile(r"Run (\S+) as init process")
SYSTEMD_RE = re.compile(r"systemd\[1\]: systemd \d+\S* running in system mode|"
                        r"systemd \d+\S* running in system mode")
MULTI_USER_RE = re.compile(r"Reached target (?:multi-user\.target - )?Multi-User System")
# systemd's console status line for a job that did not succeed, by unit type
# and job result: "[FAILED] Failed to mount data.mount - Data." and the like.
# The detailed "Failed with result" line goes to the journal and is often not
# on the console, so each of these counts on its own.
FAILED_STATUS_RE = re.compile(
    r"(?:Failed to (?:start|stop|reload|restart|mount|unmount|remount|listen on|activate swap|"
    r"deactivate swap|set up automount|unset automount)|"
    r"Failed (?:stopping|unmounting|deactivating swap)|Reload failed for|"
    r"Dependency failed for|Assertion failed for|"
    r"Timed out (?:starting|stopping|reloading|mounting|unmounting|activating swap|deactivating swap|"
    r"waiting for device)|"
    r"Cannot (?:start|stop|reload) frozen unit|Hard concurrency limit hit for slice of unit) (.+?)\.?\s*$")
# The status lines that carry text after the unit name.
FAILED_STATUS_MID_RE = re.compile(
    r"(?:Stopped (?P<stopped>.+?) with error|Starting of (?P<unsupported>.+?) unsupported|"
    r"Unit (?P<once>.+?) has been started before and cannot be started again)\.?\s*$")
FAILED_RESULT_RE = re.compile(r"(\S+\.(?:service|mount|socket|swap|path|timer|device|target|scope|slice|automount)): "
                              r"(?:Failed with result|Unit entered failed state)")
# The RAM route: the kernel loaded an initramfs, and nothing hands the boot to
# a block root afterwards, by a kernel or a userspace mount or a root switch.
INITRAMFS_RE = re.compile(r"Unpacking initramfs|Trying to unpack rootfs image as initramfs|Freeing initrd memory")
BLOCK_MOUNT_RE = re.compile(r"EXT[234]-fs \([^)]+\): mounted filesystem|XFS \([^)]+\): Mounting|"
                            r"F2FS-fs \([^)]+\): Mounted|BTRFS info \(device [^)]+\)|"
                            r"(?:erofs|EROFS): \(device [^)]+\): mounted|VFS: Mounted root")
HANDOFF_RE = re.compile(r"Switching root|switch_root|pivot_root|sysroot\.mount|/sysroot\b|"
                        r"initrd-root-fs\.target|initrd-switch-root|Running in (?:initrd|initial RAM disk)")
UNIT_RE = re.compile(r"^(\S+\.(?:service|mount|socket|swap|path|timer|device|target|scope|slice|automount))(?=\s|$)")
TOLERATED_HEAD_RE = re.compile(r"^#+\s*Tolerated failed units, route (ram|media)\s*$")
TOLERATED_ITEM_RE = re.compile(r"^\s*[-*]\s+`([^`]+)`")
ROUTES = ("ram", "media")


class InputError(Exception):
    """A usage error or an unreadable input: exit 2."""


def read_log(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError as err:
        raise InputError(f"log: {err}") from err
    if not text.strip():
        raise InputError(f"log: {path} is empty")
    lines = []
    for raw in text.replace("\r\n", "\n").split("\n"):
        # A lone CR rewrites the line on a terminal: keep each piece.
        for piece in raw.split("\r"):
            lines.append(ANSI.sub("", piece))
    return lines


def legitimize(name):
    """The package-name form of a version, as OE's legitimize_package_name."""
    return name.lower().replace("_", "-").replace("@", "+").replace(",", "+").replace("/", "-")


def build_release(out):
    """The kernel release of the build in OUT, and where it came from.

    build-info.txt records no kernel release today (scripts/platform-image-build.sh
    writes none), so a kernel_release= line there is taken first when a later
    build writes one, and otherwise the image package manifests (*.manifest),
    whose kernel base package OE names kernel-<release>. Absent or ambiguous:
    None, and the check fails closed.
    """
    if not os.path.isdir(out):
        raise InputError(f"out: {out} is not a directory")
    info = os.path.join(out, "build-info.txt")
    if os.path.isfile(info):
        try:
            with open(info, encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    if line.startswith("kernel_release="):
                        value = line.split("=", 1)[1].strip()
                        if value:
                            return value, "build-info.txt kernel_release", False
        except OSError as err:
            raise InputError(f"out: {err}") from err
    found = set()
    names = []
    for path in sorted(glob.glob(os.path.join(out, "*.manifest"))):
        names.append(os.path.basename(path))
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    fields = line.split()
                    m = re.fullmatch(r"kernel-(\d\S*)", fields[0]) if fields else None
                    if m:
                        found.add(m.group(1))
        except OSError as err:
            raise InputError(f"out: {err}") from err
    if len(found) == 1:
        return found.pop(), "package manifest kernel-<release> (" + ", ".join(names) + ")", True
    if len(found) > 1:
        return None, "the package manifests name more than one kernel: " + ", ".join(sorted(found)), True
    return None, "OUT records no kernel release (no kernel_release= in build-info.txt, " \
                 "no kernel-<release> package in a *.manifest)", True


def root_identity(wks):
    """The names a root= can give for the wks's root partition."""
    try:
        with open(wks, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError as err:
        raise InputError(f"wks: {err}") from err
    for line in lines:
        fields = line.split()
        if len(fields) < 2 or fields[0] != "part" or fields[1] != "/":
            continue
        opts = {}
        for i, f in enumerate(fields):
            if f.startswith("--") and i + 1 < len(fields) and not fields[i + 1].startswith("--"):
                opts[f[2:]] = fields[i + 1]
        if opts.get("label") != "root" and opts.get("part-name") != "root":
            raise InputError(f"wks: the / partition of {wks} is not labelled root")
        names = set()
        if opts.get("part-name"):
            names |= {"PARTLABEL=" + opts["part-name"], "/dev/disk/by-partlabel/" + opts["part-name"]}
        if opts.get("label"):
            names |= {"LABEL=" + opts["label"], "/dev/disk/by-label/" + opts["label"]}
        if opts.get("uuid"):
            u = opts["uuid"].lower()
            names |= {"PARTUUID=" + u, "/dev/disk/by-partuuid/" + u}
        fsuuid = opts.get("fsuuid", "").lower() or None
        if fsuuid:
            names |= {"UUID=" + fsuuid, "/dev/disk/by-uuid/" + fsuuid}
        return names, fsuuid
    raise InputError(f"wks: {wks} has no 'part /' line")


def tolerated_units(path, route):
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError as err:
        raise InputError(f"board-boot: {err}") from err
    units, inside, seen = set(), False, False
    for line in lines:
        head = TOLERATED_HEAD_RE.match(line)
        if head:
            inside = head.group(1) == route
            seen = seen or inside
            continue
        if line.startswith("#"):
            inside = False
            continue
        if inside:
            m = TOLERATED_ITEM_RE.match(line)
            if m:
                units.add(m.group(1))
    if not seen:
        raise InputError(f"board-boot: {path} has no 'Tolerated failed units, route {route}' heading")
    return units


def failed_units(lines):
    """Unit names systemd reported failed; an unnamed failure is kept as its text."""
    failed = []
    for line in lines:
        m = FAILED_RESULT_RE.search(line)
        if m:
            failed.append(m.group(1))
            continue
        m = FAILED_STATUS_RE.search(line) or FAILED_STATUS_MID_RE.search(line)
        if m:
            what = m.group(m.lastindex).strip()
            u = UNIT_RE.match(what)
            failed.append(u.group(1) if u else "unnamed: " + what)
    seen, out = set(), []
    for f in failed:
        if f not in seen:
            seen.add(f)
            out.append(f)
    return out


def find(lines, start, regex):
    for i in range(start, len(lines)):
        m = regex.search(lines[i])
        if m:
            return i, m
    return None, None


def ram_root_fails(boot, init):
    """Why the root of a RAM-route boot is not shown to stay in RAM.

    BOOT[INIT] is the kernel's 'Run /init as init process'. The absence of the
    kernel's 'VFS: Mounted root' alone proves nothing: an initramfs can mount a
    block filesystem itself and switch_root to it without that line. So the
    check asks for positive evidence: the kernel loaded an initramfs before
    /init, the first systemd after /init is the final one (it does not say it
    runs in an initrd, and it does not start a second time before the
    multi-user target), and no block filesystem is mounted and no root switch
    is seen anywhere in the boot.
    """
    fails = []
    if not any(INITRAMFS_RE.search(line) for line in boot[:init]):
        fails.append("stage root: no initramfs is loaded before /init ('Unpacking initramfs', "
                     "'Trying to unpack rootfs image as initramfs' or 'Freeing initrd memory')")
    for line in boot:
        m = BLOCK_MOUNT_RE.search(line)
        if m:
            fails.append(f"stage root: a block filesystem is mounted on --route ram ({m.group(0)})")
            break
    for line in boot[init:]:
        m = HANDOFF_RE.search(line)
        if m:
            fails.append(f"stage root: the boot hands the root over on --route ram ({m.group(0)})")
            break
    mu, _ = find(boot, init, MULTI_USER_RE)
    starts = [line for line in boot[init:mu] if SYSTEMD_RE.search(line)]
    if len(starts) > 1:
        fails.append(f"stage root: systemd starts {len(starts)} times before the multi-user target on --route ram "
                     "(a re-execution after a root switch)")
    return fails


def check(lines, route, release, release_from, legit, root_names, fsuuid, tolerated):
    """Returns (stages, failures): the stages recognised, in order, and why it fails."""
    stages, fails = [], []

    starts = [i for i, line in enumerate(lines) if LINUX_RE.search(line)]
    if not starts:
        fails.append("stage kernel: no 'Linux version' line; the log holds no kernel start")
        return stages, fails
    boot = lines[starts[-1]:]
    if len(starts) > 1:
        stages.append(f"NOTE {len(starts)} kernel starts in the log; the last is checked")
    seen = LINUX_RE.search(boot[0]).group(1)
    if release is None:
        fails.append(f"stage kernel: {release_from}")
    else:
        same = (legitimize(seen) == release) if legit else (seen == release)
        if not same:
            fails.append(f"stage kernel: release {seen}, the build's is {release} ({release_from})")
    stages.append(f"STAGE kernel: Linux {seen}")

    i, m = find(boot, 0, CMDLINE_RE)
    if m is None:
        fails.append("stage cmdline: no 'Kernel command line' line")
        return stages, fails
    args = m.group(1).split()
    stages.append("STAGE cmdline: " + " ".join(a for a in args if a.startswith("root=") or a in ("ro", "rw")))
    if route == "media":
        roots = [a[5:] for a in args if a.startswith("root=")]
        if not roots:
            fails.append("stage cmdline: no root= on the command line")
        else:
            r = roots[-1]
            if r.lower() not in {n.lower() for n in root_names}:
                fails.append(f"stage cmdline: root={r} is not the partition labelled root")
        ro_rw = [a for a in args if a in ("ro", "rw")]
        if not ro_rw or ro_rw[-1] != "ro":
            fails.append("stage cmdline: the command line does not mount the root read-only (no final 'ro')")

    if route == "media":
        j, m = find(boot, i, VFS_ROOT_RE)
        if m is None:
            fails.append("stage root: no 'VFS: Mounted root' line")
            return stages, fails
        if not m.group(2):
            fails.append("stage root: the root is mounted read-write")
        root_dev = None
        for k in range(j - 1, max(i, j - 20) - 1, -1):
            e = EXT4_MOUNT_RE.search(boot[k])
            if e:
                root_dev = e.group(1)
                if e.group(2) and fsuuid and e.group(2).lower() != fsuuid:
                    fails.append(f"stage root: the root filesystem {e.group(2)} on {root_dev} is not "
                                 f"the root partition's ({fsuuid})")
                if e.group(3) == "r/w":
                    fails.append(f"stage root: {root_dev} is mounted r/w")
                break
        if root_dev is None:
            stages.append("NOTE stage root: no ext4 mount line in the 20 lines before 'VFS: Mounted root'; "
                          "the root filesystem UUID and r/w cross-check is skipped")
        for k in range(j + 1, len(boot)):
            e = EXT4_REMOUNT_RE.search(boot[k])
            if e and (root_dev is None or e.group(1) == root_dev) and re.search(r"\br/w\b|\brw\b", e.group(2)):
                fails.append(f"stage root: {e.group(1)} is re-mounted read-write")
        stages.append(f"STAGE root: {m.group(1)} {'readonly' if m.group(2) else 'read-write'}"
                      + (f" on {root_dev}" if root_dev else ""))
        after = j
    else:
        j, m = find(boot, i, RUN_INIT_RE)
        if m is None:
            fails.append("stage root: the kernel never runs init from the initramfs ('Run /init as init process')")
            return stages, fails
        if m.group(1) != "/init":
            fails.append(f"stage root: the kernel runs {m.group(1)}, not the initramfs /init")
        fails.extend(ram_root_fails(boot, j))
        stages.append(f"STAGE root: in RAM, init {m.group(1)}")
        after = j

    j, m = find(boot, after, SYSTEMD_RE)
    if m is None:
        fails.append("stage systemd: systemd never starts")
        return stages, fails
    stages.append("STAGE systemd: running in system mode")

    k, m = find(boot, j, MULTI_USER_RE)
    if m is None:
        fails.append("stage multi-user: systemd never reaches the multi-user target")
        return stages, fails
    stages.append("STAGE multi-user: reached")

    failed = failed_units(boot)
    extra = [u for u in failed if u not in tolerated]
    for u in failed:
        stages.append(f"UNIT failed: {u}" + (" (tolerated on route " + route + ")" if u in tolerated else ""))
    if extra:
        fails.append("stage units: failed outside the route's list: " + ", ".join(extra))
    else:
        stages.append("STAGE units: no failed unit outside the route's list")
    return stages, fails


def main(argv):
    ap = argparse.ArgumentParser(
        description="Check a captured serial console log of one boot of the platform image "
                    "against the build in OUT. Exit 0 PASS, 1 FAIL, 2 usage or an unreadable input.")
    ap.add_argument("--log", required=True, help="the captured console log")
    ap.add_argument("--out", required=True, help="the build's output directory (make platform-image)")
    ap.add_argument("--route", required=True, choices=ROUTES,
                    help="ram: root in RAM (board step B1); media: the root partition (B3)")
    try:
        args = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    try:
        lines = read_log(args.log)
        release, release_from, legit = build_release(args.out)
        root_names, fsuuid = root_identity(WKS)
        tolerated = tolerated_units(BOARD_BOOT, args.route)
    except InputError as e:
        print(f"ERROR {e}", file=sys.stderr)
        return 2
    stages, fails = check(lines, args.route, release, release_from, legit, root_names, fsuuid, tolerated)
    for s in stages:
        print(s)
    if release is not None:
        print(f"BUILD kernel release {release} (from {release_from})")
    for f in fails:
        print(f"FAIL {f}")
    if fails:
        print(f"SUMMARY platform-image-bootlog-check: FAIL (route {args.route})")
        return 1
    print(f"SUMMARY platform-image-bootlog-check: PASS (route {args.route})")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
