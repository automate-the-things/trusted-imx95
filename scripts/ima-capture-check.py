#!/usr/bin/env python3
"""Check a capture of a board's IMA state against this repository (#284).

make ima-capture-check IMA_CAPTURE=<dir> IMA_MANIFEST=<manifest.txt>

The capture directory holds the files of FILES, read on a booted image; the
manifest is `scripts/ima-log-check.py manifest <rootfs dir>` of the same build.
One line per check, numbered as the board validation list of ima.md in the
row's documents: PASS, FAIL or UNKNOWN. A file that is missing, empty or does
not parse makes its check UNKNOWN, never PASS. Exit 0 only when every check
passes, 1 otherwise, 2 on a usage error. Host side only: no board, no TPM.

The expected values are this repository's, never retyped here: the IMA lines
of platform-image/kernel-required.txt, IMA_REFUSING of
scripts/hsm-self-defence-check.py and the rules of the image's ima-policy.
The lists are judged by scripts/ima-log-check.py, run as a program.

Check 8 compares fuse-word reads a person takes at the boot loader prompt
before and after the run (fuses-before.txt, fuses-after.txt): both must parse
and be equal. No message prints a fuse value; this program reads no fuse.
"""

import importlib.util
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

PROG = "ima-capture-check"
ROOT = Path(__file__).resolve().parent.parent
KERNEL_REQUIRED = ROOT / "platform-image" / "kernel-required.txt"
POLICY = ROOT / "platform-image" / "recipes-security" / "ima" / "files" / "ima-policy"
ROW_CHECK = ROOT / "scripts" / "hsm-self-defence-check.py"
LOG_CHECK = ROOT / "scripts" / "ima-log-check.py"

# The capture directory: one file per entry, the contract with the capture
# step. Key, file name, first board validation item it serves (dmesg also
# serves item 3).
FILES = {
    "config": ("config", 1),
    "dmesg": ("dmesg", 2),
    "policy": ("policy", 3),
    "ascii": ("ascii_runtime_measurements", 4),
    "binary": ("binary_runtime_measurements", 4),
    "pcr10-sha1": ("pcr10-sha1", 4),
    "pcr10-sha256": ("pcr10-sha256", 5),
    "count": ("count", 4),
    "violations": ("violations", 6),
    "uptime": ("uptime", 6),
    "boot-time": ("boot-time", 6),
    "edited-run": ("edited-run", 7),
    "fuses-before": ("fuses-before.txt", 8),
    "fuses-after": ("fuses-after.txt", 8),
}
FUSE_WORD = re.compile(r"word ([0-9]+): 0x[0-9a-f]{8}", re.ASCII)
FUSE_FORM = "word <n>: 0x<8 hex digits>"

# ima_init() in security/integrity/ima/ima_init.c of the pinned linux-imx
# (ima.md, "Init order") logs this when IMA finds no TPM.
BYPASS = "No TPM chip found, activating TPM-bypass!"
KERNEL_IMA_TPM = re.compile(r"\b(?:ima|tpm)", re.IGNORECASE)
# PID 1's line after it wrote the policy (systemd src/core/ima-setup.c). PID 1
# does this before journald runs, so the line is in the kernel log. The pinned
# systemd source could not be read where this check was written, so the text is
# unconfirmed: a dmesg without it makes the check UNKNOWN, not FAIL.
POLICY_PATH = "/etc/ima/ima-policy"
POLICY_LOADED = "loaded the IMA custom policy " + POLICY_PATH
# One hook, two names: a policy may say FILE_MMAP, the kernel reads it back as
# MMAP_CHECK. No other name is treated as an alias here.
MMAP_ALIAS, MMAP_HOOK = "func=FILE_MMAP", "func=MMAP_CHECK"
REQUIRED = ("/usr/bin/xkmsd", "/etc/xkms/xkmsd.yaml")
LAST_LINE = re.compile(r": (OK|FAIL) \((?:\d+ failed, )?(\d+) entries, replay ([0-9a-f]+)\)$")
CONFIG_SET = re.compile(r"^CONFIG_(\w+)=(.*)$")
CONFIG_UNSET = re.compile(r"^# CONFIG_(\w+) is not set$")


class UsageError(Exception):
    """Bad environment or arguments: exit 2."""


class Unknown(Exception):
    """An input is missing, empty or does not parse: the check is UNKNOWN."""


class Failed(Exception):
    """The capture contradicts the repository: the check is FAIL."""


def name(key):
    return FILES[key][0]


def present(capture, key):
    return (capture / name(key)).exists()


def read_bytes(capture, key):
    try:
        data = (capture / name(key)).read_bytes()
    except FileNotFoundError:
        raise Unknown(f"{name(key)} is missing") from None
    except OSError as err:
        raise Unknown(f"{name(key)} cannot be read: {err.strerror}") from None
    if not data.strip():
        raise Unknown(f"{name(key)} is empty")
    return data


def read_text(capture, key):
    data = read_bytes(capture, key)
    if not data.endswith(b"\n"):
        raise Unknown(f"{name(key)} does not end with a newline (truncated)")
    return data.decode("utf-8", "replace").splitlines()


def read_number(capture, key):
    words = read_text(capture, key)[0].split()
    if not words or not words[0].isdigit():
        raise Unknown(f"{name(key)} does not start with a whole number")
    return int(words[0])


def read_hex(capture, key, size):
    word = read_text(capture, key)[0].strip().lower()
    if word.startswith("0x"):
        word = word[2:]
    if len(word) != 2 * size or any(c not in "0123456789abcdef" for c in word):
        raise Unknown(f"{name(key)} is not {size} bytes of hex")
    return word


def repo_lines(path):
    try:
        return path.read_text(encoding="utf-8").splitlines()
    except OSError as err:
        raise Unknown(f"{path.relative_to(ROOT)} cannot be read: {err.strerror}") from None


def ima_required():
    """The IMA* symbol=value lines of kernel-required.txt."""
    want = {}
    for line in repo_lines(KERNEL_REQUIRED):
        sym, sep, value = line.strip().partition("=")
        if sep and sym.startswith("IMA") and not sym.startswith("#"):
            want[sym] = value
    if not want:
        raise Unknown(f"{KERNEL_REQUIRED.relative_to(ROOT)} has no IMA line")
    return want


def ima_refusing():
    """IMA_REFUSING of the row check, loaded from its file, not retyped."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("row_check", ROW_CHECK)
    mod = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(mod)
        return mod.IMA_REFUSING
    except (KeyboardInterrupt, GeneratorExit):
        raise
    except BaseException as err:  # any import fault is UNKNOWN, never a traceback
        # SystemExit too: a row check exiting at import must not end the
        # checker with its code (0 would pass with no verdict lines).
        raise Unknown(
            f"IMA_REFUSING of {ROW_CHECK.relative_to(ROOT)}: {type(err).__name__}: {err}"
        ) from None


def check_config(capture, extra):
    want = ima_required()
    refusing = ima_refusing()
    if not isinstance(refusing, re.Pattern):
        raise Unknown(
            f"IMA_REFUSING of {ROW_CHECK.relative_to(ROOT)} is a "
            f"{type(refusing).__name__}, not a compiled pattern"
        )
    if refusing.groups < 1:
        raise Unknown(f"IMA_REFUSING of {ROW_CHECK.relative_to(ROOT)} has no capture group")
    lines = read_text(capture, "config")
    have = {}
    for line in lines:
        m = CONFIG_SET.match(line.strip())
        if m:
            have[m.group(1)] = m.group(2)
            continue
        m = CONFIG_UNSET.match(line.strip())
        if m:
            have[m.group(1)] = "n"
    if not have:
        raise Unknown("config has no CONFIG_ line (not a kernel configuration)")
    bad = [f"{s}={have.get(s, 'n')}, want {v}" for s, v in want.items() if have.get(s, "n") != v]
    on = [m.group(1) for m in map(refusing.match, lines) if m]
    if on:
        bad.append("set: " + ", ".join(on))
    if bad:
        raise Failed("; ".join(bad))
    return f"{len(want)} IMA values as kernel-required.txt, no appraisal or EVM option set"


def check_dmesg(capture, extra):
    lines = read_text(capture, "dmesg")
    if any(BYPASS in line for line in lines):
        return f"'{BYPASS}'"
    extra.extend("  " + line for line in lines if KERNEL_IMA_TPM.search(line))
    raise Failed(f"no '{BYPASS}'; the kernel's IMA and TPM lines follow")


def same_hook(rule):
    """The rule with the mmap hook under the name the kernel prints."""
    return " ".join(MMAP_HOOK if w == MMAP_ALIAS else w for w in rule.split())


def check_policy(capture, extra):
    want = [" ".join(w) for w in (l.split("#", 1)[0].split() for l in repo_lines(POLICY)) if w]
    got = [" ".join(l.split()) for l in read_text(capture, "policy") if l.strip()]
    if [same_hook(r) for r in got] != [same_hook(r) for r in want]:
        extra.extend(f"  want: {r}" for r in want)
        extra.extend(f"  got:  {r}" for r in got)
        raise Failed(f"{len(got)} rules read back, not the {len(want)} rules of ima-policy in order")
    if not any(POLICY_LOADED in line for line in read_text(capture, "dmesg")):
        raise Unknown(f"policy as ima-policy, but dmesg has no '{POLICY_LOADED}' "
                      "(the line's text is unconfirmed)")
    return f"{len(want)} rules as ima-policy; dmesg: '{POLICY_LOADED}'"


def log_check(capture, extra, label, args):
    """Run ima-log-check.py check; its output goes to extra. Returns (rc, last line match)."""
    cmd = [sys.executable, "-I", str(LOG_CHECK), "check"] + args
    run = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    lines = run.stdout.decode("utf-8", "replace").splitlines()
    extra.extend(f"  {label}: {line}" for line in lines)
    last = LAST_LINE.search(lines[-1]) if lines else None
    if run.returncode not in (0, 1) or last is None:
        raise Unknown(f"{label}: ima-log-check exited {run.returncode} without a verdict")
    return run.returncode, last


def check_lists(capture, extra, manifest):
    count = read_number(capture, "count")
    pcr = []
    if present(capture, "pcr10-sha1"):
        pcr = ["--pcr10", read_hex(capture, "pcr10-sha1", 20)]
    results = {}
    for key, fmt in (("ascii", "ascii"), ("binary", "binary")):
        read_bytes(capture, key)
        args = ["--log", str(capture / name(key)), "--format", fmt, "--manifest", str(manifest),
                "--expect-bypass"]
        for path in REQUIRED:
            args += ["--require", path]
        results[fmt] = log_check(capture, extra, fmt, args + pcr)
    failed = [fmt for fmt, (rc, _) in results.items() if rc]
    if failed:
        raise Failed(" and ".join(failed) + " list failed ima-log-check")
    (_, a), (_, b) = results["ascii"], results["binary"]
    lengths = {int(a.group(2)), int(b.group(2)), count}
    if len(lengths) != 1:
        raise Unknown(f"lengths differ: ascii {a.group(2)}, binary {b.group(2)}, count {count} "
                      "(the list grew while it was read: capture again)")
    if a.group(3) != b.group(3):
        raise Failed(f"replays differ: ascii {a.group(3)}, binary {b.group(3)}")
    with_pcr = ", PCR 10 (sha1) checked" if pcr else ", no pcr10-sha1"
    return f"both lists: {count} entries, replay {a.group(3)}{with_pcr}"


def check_pcr10_sha256(capture, extra):
    value = read_hex(capture, "pcr10-sha256", 32)
    if value != "00" * 32:
        raise Failed(f"PCR 10 (sha256) is {value}, not the reset value")
    return "PCR 10 (sha256) holds the reset value"


def check_service(capture, extra):
    violations = read_number(capture, "violations")
    if violations:
        raise Failed(f"violations {violations}, not 0")
    count = read_number(capture, "count")
    try:
        uptime = float(read_text(capture, "uptime")[0].split()[0])
    except (IndexError, ValueError):
        raise Unknown("uptime does not start with a number of seconds") from None
    boot = next((l.strip() for l in read_text(capture, "boot-time") if l.strip()), "")
    return f"violations 0; count {count}; uptime {uptime:g} s; boot-time: {boot}"


def check_edited_run(capture, extra):
    fields = {}
    for line in read_text(capture, "edited-run"):
        key, sep, value = line.partition("=")
        if sep:
            fields[key.strip()] = value.strip()
    path, digest, status = fields.get("path", ""), fields.get("sha256", "").lower(), fields.get("status", "")
    if not path.startswith("/") or len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest) \
            or not status.lstrip("-").isdigit():
        raise Unknown("edited-run lacks path=/<path>, sha256=<hex> or status=<number>")
    if int(status) != 0:
        raise Failed(f"{path} exited {status}: the edited program did not run")
    read_bytes(capture, "ascii")
    with tempfile.TemporaryDirectory() as tmp:
        one = Path(tmp) / "edited.manifest"
        one.write_text(f"sha256:{digest} {path}\n", encoding="utf-8")
        lines = []
        log_check(capture, lines, "ascii", ["--log", str(capture / name("ascii")), "--format", "ascii",
                                            "--manifest", str(one), "--require", path])
    if any(l.endswith(f"note: required {path}: sha256 matches the manifest") for l in lines):
        return f"{path} ran (status 0) and the list holds it with sha256 {digest}"
    miss = [l.strip() for l in lines if f"fail: required {path}" in l]
    raise Failed(miss[0].partition(": ")[2] if miss else f"the list does not hold {path}")


def parse_fuse_words(capture, key):
    """The fuse words of a fuse read file, in order. Leading lines starting
    with # are comments; every other line is `word <n>: 0x<8 hex digits>`
    with n = 0, 1, 2, ... A refusal names the file and line, never its text
    or a value."""
    words = []
    for number, line in enumerate(read_text(capture, key), 1):
        if not words and line.startswith("#"):
            continue
        match = FUSE_WORD.fullmatch(line)
        if not match:
            raise Unknown(f"{name(key)} line {number} is not a fuse word line ({FUSE_FORM})")
        if int(match.group(1)) != len(words):
            raise Unknown(f"{name(key)} line {number} is not word {len(words)} ({FUSE_FORM})")
        words.append(line)
    if not words:
        raise Unknown(f"{name(key)} holds no fuse word line ({FUSE_FORM})")
    return words


def check_fuses_unchanged(capture, extra):
    before = parse_fuse_words(capture, "fuses-before")
    after = parse_fuse_words(capture, "fuses-after")
    for index, (old, new) in enumerate(zip(before, after)):
        if old != new:
            raise Failed(f"fuse word {index} read after the run differs from the one read before")
    if len(after) != len(before):
        raise Failed(f"{len(after)} fuse words read after the run, {len(before)} before")
    return f"the {len(before)} fuse words read after the run equal those read before"


def parse_env(argv, env):
    if argv:
        raise UsageError("takes no arguments")
    capture, manifest = env.get("IMA_CAPTURE", ""), env.get("IMA_MANIFEST", "")
    if not capture or not manifest:
        raise UsageError("set IMA_CAPTURE=<dir> and IMA_MANIFEST=<manifest.txt>")
    if not os.path.isdir(capture):
        raise UsageError(f"IMA_CAPTURE {capture} is not a directory")
    if not os.path.isfile(manifest):
        raise UsageError(f"IMA_MANIFEST {manifest} is not a file")
    return Path(capture), Path(manifest)


def main(argv, env):
    try:
        capture, manifest = parse_env(argv, env)
    except UsageError as err:
        print(f"{PROG}: {err}", file=sys.stderr)
        print(f"usage: IMA_CAPTURE=<dir> IMA_MANIFEST=<manifest.txt> {PROG}.py", file=sys.stderr)
        return 2
    checks = (
        (1, "config", check_config),
        (2, "dmesg", check_dmesg),
        (3, "policy", check_policy),
        (4, "lists", lambda c, e: check_lists(c, e, manifest)),
        (5, "pcr10-sha256", check_pcr10_sha256),
        (6, "service", check_service),
        (7, "edited-run", check_edited_run),
        (8, "fuses-unchanged", check_fuses_unchanged),
    )
    ok = True
    for n, label, fn in checks:
        extra = []
        try:
            status, detail = "PASS", fn(capture, extra)
        except Failed as err:
            status, detail = "FAIL", str(err)
        except Unknown as err:
            status, detail = "UNKNOWN", str(err)
        ok = ok and status == "PASS"
        print(f"{status} {n} {label}: {detail}")
        for line in extra:
            print(line)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:], os.environ))
