#!/usr/bin/env python3
"""secure-world-bootlog-check.py: check a captured boot log against secure-world/bsp.lock.

Offline and read only: it reads a console capture (or dmesg output) of one board
boot and, optionally, a captured runtime listing, and checks that the running
BL31 and OP-TEE are the ones secure-world/bsp.lock pins, that OP-TEE did not
print its insecure-configuration warning, that the Linux optee driver probed,
and that /dev/tee0, /dev/teepriv0 and a PKCS#11 slot of OP-TEE's TA are there.
What each check proves, and where each pattern comes from, is in
docs/secure-world/board-check.md.

Output: one line per check, "PASS|FAIL|INFO|SKIP <check>: <detail>", then
"SUMMARY secure-world-bootlog: PASS|FAIL", naming the skipped checks. A check
whose input is absent is SKIP, never PASS. Exit 0 when no check fails, 1 when
one does, 2 on a usage error or an unreadable or malformed input.

The runtime file is a shell transcript: each command on its own line after a
prompt ending in "$ " or "# " (for example "$ ls -l /dev/tee0 /dev/teepriv0"),
followed by its output. Sections: ls, pkcs11-tool, xtest.

--driver-only checks a kernel log alone (the capture's dmesg.txt): the optee
driver probed with no failure line (optee-driver), and its 'optee: revision'
line is the lock's OP-TEE revision, with a non-zero build id naming
OPTEE_COMMIT (optee-driver-revision; no such line, or a line with no or a
zero build id, is a FAIL). No firmware or
runtime check runs; an empty log exits 2.
"""

import argparse
import re
import sys

LOCK_NAMES = ("LF_RELEASE", "TFA_TAG", "TFA_COMMIT", "OPTEE_COMMIT")

# The OP-TEE revision (CFG_OPTEE_REVISION_MAJOR.MINOR) of each pinned
# OPTEE_COMMIT: the recipe meta-imx-bsp/dynamic-layers/meta-arm/
# recipes-security/optee/optee-os_4.10.0.imx.bb at META_IMX_COMMIT pins this
# commit. A new pin needs its revision added here, or the check fails.
OPTEE_REVISIONS = {"99f40897dd1fc28b4c792773b167e3db629db2ff": (4, 10)}

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
# TF-A bl31/bl31_main.c:133: the version string, v<VERSION>(<BUILD_TYPE>):<BUILD_STRING>
# (Makefile:147-150; BUILD_STRING is `git describe --always --dirty --tags`).
BL31_RE = re.compile(r"BL31:\s+v(\d+\.\d+(?:\.\d+)?)\((\w+)\):(\S+)")
# OP-TEE core trace lines: <level letter>/TC: (core) and <level>/TA: (TAs).
OPTEE_TRACE_RE = re.compile(r"(?<![A-Za-z])([EIDF])/T[CA]:")
# Core traces only: a TA's log level is set apart from the core's, so a TA's
# I/TA line says nothing about whether the core could print its warning.
OPTEE_CORE_TRACE_RE = re.compile(r"(?<![A-Za-z])([EIDF])/TC:")
OPTEE_VERSION_RE = re.compile(r"[EIDF]/TC:.*OP-TEE version:\s+(\S+)")
INSECURE_RE = re.compile(r"configuration might be insecure")
# Linux drivers/tee/optee/smc_abi.c: "optee: " messages (pr_fmt with KBUILD_MODNAME).
LINUX_REV_RE = re.compile(r"\boptee: revision (\d+)\.(\d+)(?: \(([0-9a-fA-F]+)\))?")
LINUX_INIT_RE = re.compile(r"\boptee: initialized driver")
LINUX_FAIL_RE = re.compile(r"\boptee\b.*(?:\bmismatch\b|\bprobe\b.*\bfailed\b|failed with error)")
PROMPT_RE = re.compile(r"^(?:\S*[#$]\s+)(ls|pkcs11-tool|xtest|tpm2_getrandom|tpm2_getcap)\b")
# The capture script (scripts/secure-world-board-capture.sh) ends each command's
# output with this line.
STATUS_RE = re.compile(r"^exit status: (\d+)$")
TPM_READS = ("tpm2_getrandom", "tpm2_getcap")
SLOT_RE = re.compile(r"^Slot\s+\d+\s+\(0x[0-9a-fA-F]+\):\s*(.*)$")
PKCS11_TA_UUID = "fd02c9da-306c-48c7-a49c-bbd827ae86ee"
XTEST_RE = re.compile(r"(\d+) (subtests?|test cases?) of which (\d+) failed")


class InputError(Exception):
    pass


def read_text(path, what):
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError as err:
        raise InputError(f"{what}: {err}") from err
    return [ANSI.sub("", line).rstrip("\r") for line in text.splitlines()]


def read_lock(path):
    pins = {}
    for n, line in enumerate(read_text(path, "lock"), 1):
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        name, value = line.split("=", 1)
        if name in LOCK_NAMES:
            if name in pins:
                raise InputError(f"lock {path}:{n}: {name} appears twice")
            pins[name] = value
    for name in LOCK_NAMES:
        if name not in pins:
            raise InputError(f"lock {path}: no {name}")
    for name in ("TFA_COMMIT", "OPTEE_COMMIT"):
        if not re.fullmatch(r"[0-9a-f]{40}", pins[name]):
            raise InputError(f"lock {path}: {name} is not 40 hex digits")
    return pins


def names_commit(describe, commit):
    """True when a `git describe --always` string ends in a prefix of commit."""
    m = re.search(r"(?:^|-g)([0-9a-f]{7,40})$", describe)
    return bool(m) and commit.startswith(m.group(1))


def build_id_matches(build_id, commit):
    """The driver prints the build id zero-padded; compare it as a number."""
    value = int(build_id, 16)
    return any(value == int(commit[:k], 16) for k in range(7, 17))


def check_bl31(log, pins, out):
    found = [m for line in log for m in [BL31_RE.search(line)] if m]
    if not found:
        out("FAIL", "bl31-version", "no BL31 version banner in the log")
        return
    bad = []
    for m in found:
        version, build_type, build = m.groups()
        if build.endswith("-dirty"):
            bad.append(f"{build} (built from a modified tree)")
        elif build != pins["TFA_TAG"] and not names_commit(build, pins["TFA_COMMIT"]):
            bad.append(f"{build} (v{version})")
    if bad:
        out("FAIL", "bl31-version",
            f"BL31 build {', '.join(bad)} is not TFA_TAG {pins['TFA_TAG']} "
            f"or TFA_COMMIT {pins['TFA_COMMIT'][:12]}")
        return
    version, build_type, build = found[0].groups()
    out("PASS", "bl31-version", f"BL31 v{version}({build_type}):{build} matches the lock")


def driver_revision(line, commit, revision):
    """One Linux 'optee: revision X.Y (<build id>)' line against the lock.

    None when the line is not one; else (ok, text): ok False for another
    revision or a build id of another commit, True for a non-zero build id
    of OPTEE_COMMIT, None for the lock's revision with no (or a zero) build
    id, which names no commit (--driver-only fails it; the console check
    needs another line naming OPTEE_COMMIT)."""
    m = LINUX_REV_RE.search(line)
    if not m:
        return None
    major, minor, build_id = int(m.group(1)), int(m.group(2)), m.group(3)
    if (major, minor) != revision:
        return False, f"driver revision {major}.{minor}"
    if build_id and int(build_id, 16):
        if not build_id_matches(build_id, commit):
            return False, f"driver build id {build_id}"
        return True, f"driver revision {major}.{minor} ({build_id})"
    why = f"build id {build_id}" if build_id else "no build id"
    return None, f"driver revision {major}.{minor} names no commit ({why})"


def check_optee_version(log, pins, out):
    commit = pins["OPTEE_COMMIT"]
    revision = OPTEE_REVISIONS.get(commit)
    if revision is None:
        out("FAIL", "optee-version",
            f"no OP-TEE revision recorded in this script for OPTEE_COMMIT {commit}")
        return
    named, bad = [], []
    for line in log:
        m = OPTEE_VERSION_RE.search(line)
        if m:
            describe = m.group(1)
            if describe.endswith("-dev"):
                bad.append(f"core {describe} (built from a modified tree)")
            elif describe == pins["LF_RELEASE"] or names_commit(describe, commit):
                named.append(f"core {describe}")
            else:
                bad.append(f"core {describe}")
        driver = driver_revision(line, commit, revision)
        if driver and driver[0] is False:
            bad.append(driver[1])
        elif driver and driver[0]:
            named.append(driver[1])
    want = f"revision {revision[0]}.{revision[1]}, commit {commit[:12]}"
    if bad:
        out("FAIL", "optee-version", f"{', '.join(bad)}: not OPTEE_COMMIT ({want})")
    elif not named:
        out("FAIL", "optee-version",
            f"no OP-TEE version line or driver build id names OPTEE_COMMIT ({want})")
    else:
        out("PASS", "optee-version", f"{', '.join(named)} matches the lock")


def check_driver_revision(log, pins, out):
    """--driver-only: the driver's revision line(s) alone. Every revision line
    must be the lock's revision with a non-zero build id naming OPTEE_COMMIT:
    no build id, or a zero one, names no commit and fails."""
    commit = pins["OPTEE_COMMIT"]
    revision = OPTEE_REVISIONS.get(commit)
    if revision is None:
        out("FAIL", "optee-driver-revision",
            f"no OP-TEE revision recorded in this script for OPTEE_COMMIT {commit}")
        return
    found = [r for r in (driver_revision(line, commit, revision) for line in log) if r]
    bad = [text for ok, text in found if ok is False]
    unnamed = [text for ok, text in found if ok is None]
    want = f"revision {revision[0]}.{revision[1]}, commit {commit[:12]}"
    if not found:
        out("FAIL", "optee-driver-revision",
            f"no 'optee: revision' line: the driver printed no OP-TEE revision ({want})")
    elif bad:
        out("FAIL", "optee-driver-revision", f"{', '.join(bad)}: not OPTEE_COMMIT ({want})")
    elif unnamed:
        out("FAIL", "optee-driver-revision",
            f"{', '.join(unnamed)}: a non-zero build id naming OPTEE_COMMIT is required ({want})")
    else:
        out("PASS", "optee-driver-revision",
            f"{', '.join(text for _, text in found)} matches the lock")


def check_optee_insecure(log, out):
    warnings = sum(1 for line in log if INSECURE_RE.search(line))
    levels = [m.group(1) for line in log for m in [OPTEE_CORE_TRACE_RE.search(line)] if m]
    if warnings:
        out("FAIL", "optee-insecure",
            f"OP-TEE printed its insecure-configuration warning {warnings} time(s)")
    elif not any(level in "IDF" for level in levels):
        out("SKIP", "optee-insecure",
            "OP-TEE printed no info-level core line (core log level below 2; "
            "TA lines do not count), so the warning could not print either")
    else:
        out("PASS", "optee-insecure",
            "OP-TEE printed info-level core lines and no insecure-configuration warning")


def check_optee_debug(log, out):
    levels = [m.group(1) for line in log for m in [OPTEE_TRACE_RE.search(line)] if m]
    debug = sum(1 for level in levels if level in "DF")
    out("INFO", "optee-debug-markers",
        f"{debug} debug or flow-level OP-TEE line(s) (D/, F/) of {len(levels)} OP-TEE line(s)")


def check_driver(log, out):
    failures = [line.strip() for line in log if LINUX_FAIL_RE.search(line)]
    probed = any(LINUX_INIT_RE.search(line) for line in log)
    if failures:
        out("FAIL", "optee-driver", f"the optee driver reports: {failures[0]}")
    elif not probed:
        out("FAIL", "optee-driver", "no 'optee: initialized driver' line: the driver did not probe")
    else:
        out("PASS", "optee-driver", "the Linux optee driver probed")


def sections(runtime):
    found, name = {}, None
    for line in runtime:
        m = PROMPT_RE.match(line)
        if m:
            name = m.group(1)
            found.setdefault(name, [])
        elif name:
            found[name].append(line)
    return found


def check_devices(lines, out):
    if lines is None:
        out("SKIP", "tee-devices", "no 'ls -l /dev/tee0 /dev/teepriv0' section in the runtime file")
        return
    bad = []
    for dev in ("/dev/tee0", "/dev/teepriv0"):
        entry = [line.split() for line in lines if line.split()[-1:] == [dev]]
        if not entry:
            bad.append(f"{dev} not listed")
        elif not entry[0][0].startswith("c"):
            bad.append(f"{dev} is not a character device ({entry[0][0]})")
    if bad:
        out("FAIL", "tee-devices", "; ".join(bad))
    else:
        out("PASS", "tee-devices", "/dev/tee0 and /dev/teepriv0 are character devices")


def check_pkcs11(lines, out):
    if lines is None:
        out("SKIP", "pkcs11-slot", "no 'pkcs11-tool --list-slots' section in the runtime file")
        return
    slots, current = [], None
    for line in lines:
        m = SLOT_RE.match(line.strip())
        if m:
            current = [m.group(1)]
            slots.append(current)
        elif current is not None and re.match(r"\s*token (model|manufacturer)\s*:", line):
            current.append(line.split(":", 1)[1].strip())
    ours = [s for s in slots if any("OP-TEE" in f or PKCS11_TA_UUID in f for f in s)]
    if ours:
        out("PASS", "pkcs11-slot",
            f"{len(ours)} of {len(slots)} slot(s) name OP-TEE's PKCS#11 TA ({ours[0][0]})")
    else:
        out("FAIL", "pkcs11-slot", f"no slot of {len(slots)} names OP-TEE's PKCS#11 TA")


def check_xtest(lines, out):
    if lines is None:
        out("SKIP", "xtest", "not captured")
        return
    found = [m.group(0) for line in lines for m in [XTEST_RE.search(line)] if m]
    if found:
        out("INFO", "xtest", "; ".join(found))
    else:
        out("INFO", "xtest", "section captured, no summary line in it")


def check_ftpm(runtime, out):
    if not any(name in runtime for name in TPM_READS):
        out("SKIP", "ftpm-device", "no TPM part in the runtime file")
        return
    bad = []
    entry = [line.split() for line in runtime.get("ls", []) if line.split()[-1:] == ["/dev/tpmrm0"]]
    if not entry:
        bad.append("/dev/tpmrm0 not listed")
    elif not entry[0][0].startswith("c"):
        bad.append(f"/dev/tpmrm0 is not a character device ({entry[0][0]})")
    for name in TPM_READS:
        lines = runtime.get(name)
        status = [m.group(1) for line in lines or [] for m in [STATUS_RE.match(line.strip())] if m]
        if lines is None:
            bad.append(f"no {name} section")
        elif not status:
            bad.append(f"{name}: no exit status recorded")
        elif status[-1] != "0":
            bad.append(f"{name} exited {status[-1]}")
    if bad:
        out("FAIL", "ftpm-device", "; ".join(bad))
    else:
        out("PASS", "ftpm-device",
            "/dev/tpmrm0 is a character device; tpm2_getrandom and tpm2_getcap exited 0")


def main(argv):
    parser = argparse.ArgumentParser(
        prog="secure-world-bootlog-check.py",
        description="Check a captured board boot log (and runtime listing) against "
        "secure-world/bsp.lock. Offline and read only.")
    parser.add_argument("--lock", default="secure-world/bsp.lock",
                        help="the lock file (default: secure-world/bsp.lock)")
    parser.add_argument("--log", required=True,
                        help="a console capture or dmesg output of one boot")
    parser.add_argument("--runtime",
                        help="captured 'ls -l /dev/tee0 /dev/teepriv0', "
                        "'pkcs11-tool --list-slots', optional 'xtest -l 0', 'tpm2_getrandom' and "
                        "'tpm2_getcap' transcript")
    parser.add_argument("--driver-only", action="store_true",
                        help="check only the Linux optee driver's lines (the probe and the "
                        "revision) of a kernel log such as the capture's dmesg.txt; "
                        "no firmware or runtime check runs")
    args = parser.parse_args(argv)
    if args.driver_only and args.runtime:
        parser.error("--driver-only takes no --runtime file")
    try:
        pins = read_lock(args.lock)
        log = read_text(args.log, "log")
        if args.driver_only and not any(line.strip() for line in log):
            raise InputError(f"log: {args.log} is empty")
        runtime = sections(read_text(args.runtime, "runtime")) if args.runtime else {}
    except InputError as err:
        print(f"secure-world-bootlog-check: {err}", file=sys.stderr)
        return 2

    results = []

    def out(verdict, name, detail):
        results.append((verdict, name))
        print(f"{verdict} {name}: {detail}")

    if args.driver_only:
        check_driver(log, out)
        check_driver_revision(log, pins, out)
    else:
        check_bl31(log, pins, out)
        check_optee_version(log, pins, out)
        check_optee_insecure(log, out)
        check_optee_debug(log, out)
        check_driver(log, out)
        if not args.runtime:
            for name in ("tee-devices", "pkcs11-slot"):
                out("SKIP", name, "no --runtime file")
            out("SKIP", "xtest", "not captured")
            out("SKIP", "ftpm-device", "no --runtime file")
        else:
            check_devices(runtime.get("ls"), out)
            check_pkcs11(runtime.get("pkcs11-tool"), out)
            check_xtest(runtime.get("xtest"), out)
            check_ftpm(runtime, out)

    failed = any(v == "FAIL" for v, _ in results)
    skipped = [n for v, n in results if v == "SKIP"]
    line = f"SUMMARY secure-world-bootlog: {'FAIL' if failed else 'PASS'}"
    if skipped:
        line += f"; skipped: {', '.join(skipped)}"
    print(line)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
