#!/usr/bin/env python3
"""Check a captured set of read-only tpm2-tools outputs from the board's fTPM.

Usage: ftpm-capture-check.py [--recipe FILE] [--nv reefs|rpmb]
                             [--measured-boot off|on] CAPTURE_DIR

CAPTURE_DIR holds these files, each the output of one read-only command
(docs/ftpm/README.md, "Checking a capture"):

  properties-fixed.txt  tpm2_getcap properties-fixed
  pcrs.txt              tpm2_getcap pcrs
  ek-before.pub         tpm2_readpublic -c <EK handle> -f tss -o ek-before.pub
  ek-after.pub          the same command after a reboot, -o ek-after.pub
  device.txt            ls -l /dev/tpm0 /dev/tpmrm0
  units.txt             systemctl is-active trusted-imx95-tpm.target
                          tee-supplicant@teepriv0.service
  pcr-values.txt        tpm2_pcrread sha256
  fuses-before.txt      a read-only fuse read, before the first boot command
  fuses-after.txt       the same read, after the last one
  nv-level.txt          cat /usr/share/trusted-imx95/ftpm-nv-level
  measured-boot-level.txt
                        cat /usr/share/trusted-imx95/ftpm-measured-boot, on an
                          image that carries that file

One line for each check, in this order, each starting PASS, FAIL or UNKNOWN:

  tpm-identity      the TPM that answers reports the manufacturer and vendor
                    strings of the optee_ftpm revision the recipe pins
  firmware-version  it reports that revision's firmware version
  sha256-bank       a SHA-256 PCR bank is allocated (at least one PCR selected)
  ek-stable         the EK public area is byte-for-byte the same after the reboot
  device-node       /dev/tpm0 and /dev/tpmrm0 are both character devices
  tpm-target        trusted-imx95-tpm.target and tee-supplicant@teepriv0.service
                    are both active
  pcr-unextended    SHA-256 PCRs 0 to 16 hold the reset value (32 zero bytes):
                    no boot stage extends them (docs/ftpm/measured-boot.md)
  pcr-measured      in place of pcr-unextended with --measured-boot on: at
                    least one of SHA-256 PCRs 0 to 16 is extended; whether the
                    values are right is for make measured-boot-check
  fuses-unchanged   the fuse words read after the run are byte-for-byte those
                    read before it; both reads must be 'word <n>: 0x<8 hex
                    digits>' lines, <n> counting up from 0, with '#' comment
                    lines first; a read that does not parse makes the check
                    UNKNOWN naming the file, and no message prints a fuse value
  nv-protection     nv-level.txt is exactly the line ftpm-nv-level prints for
                    the expected selection (--nv, default reefs) and one
                    newline: the image's statement of its fTPM NV protection
                    level, not an appraised result; the other selection's line
                    is FAIL, anything else UNKNOWN
  measured-boot-level
                    measured-boot-level.txt is exactly the image's statement
                    for the expected selection (--measured-boot, default off)
                    and one newline; the other selection's line is FAIL,
                    anything else UNKNOWN. With off, a capture without the file
                    gets no line for this check; with on, it is UNKNOWN

A missing, empty, truncated or unparsable input makes a check UNKNOWN, never
PASS. Exit status: 0 when every check is PASS, 1 otherwise, 2 on a usage error.

The pin is read from the optee-ftpm recipe (default: the one recipe matching
platform-image/recipes-security/optee/optee-ftpm_*.bb in this tree): its version
(PV, else the file name) and SRCREV_ftpm. What a revision reports is recorded in
PINNED_REPORTS below, keyed by that commit and the version tagged on it; a recipe
pin with no record fails both pin-dependent checks until the new revision's
values are read and recorded. Standard library only; run with python3 -I.
"""

import hashlib
import os
import re
import sys
from pathlib import Path

PROG = "ftpm-capture-check"

# What the optee_ftpm TA reports, per pinned revision, read from that revision's
# source. optee_ftpm's sub.mk force-includes reference/include/VendorString.h
# (cppflags "-include"), so its values, not ms-tpm-20-ref's own header, set
# TPM_PT_MANUFACTURER, TPM_PT_VENDOR_STRING_1..4 and
# TPM_PT_FIRMWARE_VERSION_1..2. VENDOR_STRING_3 and _4 are not defined there,
# so the TPM reports zero for them. The firmware version is a date and time
# constant of that header, not the optee_ftpm release number.
PINNED_REPORTS = {
    "a09269b15de635e1816fe832e26adfbfb44c5455": {
        "version": "4.10.0",
        "manufacturer": b"MSFT",
        "vendor": (b"SSE ", b"fTPM", b"\0\0\0\0", b"\0\0\0\0"),
        "firmware": (0x20180710, 0x00105300),
    },
}

FILES = {
    "properties": "properties-fixed.txt",
    "pcrs": "pcrs.txt",
    "ek_before": "ek-before.pub",
    "ek_after": "ek-after.pub",
    "device": "device.txt",
    "units": "units.txt",
    "pcr_values": "pcr-values.txt",
    "fuses_before": "fuses-before.txt",
    "fuses_after": "fuses-after.txt",
    "nv_level": "nv-level.txt",
    "measured_boot_level": "measured-boot-level.txt",
}

# The line ftpm-nv-level (platform-image/recipes-security/optee/optee-ftpm/)
# prints for each TRUSTED_IMX95_FTPM_NV selection, byte for byte; the image
# carries it as /usr/share/trusted-imx95/ftpm-nv-level (docs/ftpm/README.md,
# "NV storage"). The first key is the default of --nv.
NV_LEVELS = {
    "reefs": "ftpm-nv-level: REE FS, no rollback protection",
    "rpmb": "ftpm-nv-level: RPMB",
}

# The image's statement of whether its boot stages are measured, one line per
# --measured-boot value; the first key is the default. An image built before
# /usr/share/trusted-imx95/ftpm-measured-boot was added gives a capture without it.
MEASURED_BOOT_LEVELS = {
    "off": "ftpm-measured-boot: off",
    "on": "ftpm-measured-boot: on",
}

# The device nodes and units the device-node and tpm-target checks expect, in
# the order of the capture commands' arguments.
DEVICE_NODES = ("/dev/tpm0", "/dev/tpmrm0")
TPM_UNITS = ("trusted-imx95-tpm.target", "tee-supplicant@teepriv0.service")
# The PCRs kept for boot measurements: no stage extends them on an image that does
# not measure its boot (docs/ftpm/measured-boot.md, "Summary").
BOOT_PCRS = range(17)
PCR_VALUE_LINE = re.compile(r"^\s+(\d+)\s*:\s*(\S+)$")

RECIPE_GLOB = "optee-ftpm_*.bb"
RECIPE_DIR = Path("platform-image", "recipes-security", "optee")

# TPM_ALG_ID of the key types an EK may have: RSA and ECC.
EK_TYPES = {0x0001: "RSA", 0x0023: "ECC"}

PROP_KEY = re.compile(r"^(TPM2_PT_[A-Z0-9_]+):$")
PROP_FIELD = re.compile(r"^\s+(raw|value):(.*)$")
BANK_LINE = re.compile(r"^\s+-\s+([a-z0-9_]+):\s*\[([0-9,\s]*)\]$")


class UsageError(Exception):
    pass


class Unknown(Exception):
    """An input is missing, empty, truncated or does not parse."""


def read_text(capture, key):
    path = capture / FILES[key]
    try:
        data = path.read_bytes()
    except FileNotFoundError:
        raise Unknown(f"{FILES[key]} is missing") from None
    except OSError as err:
        raise Unknown(f"{FILES[key]} cannot be read: {err.strerror}") from None
    if not data.strip():
        raise Unknown(f"{FILES[key]} is empty")
    if not data.endswith(b"\n"):
        raise Unknown(f"{FILES[key]} does not end with a newline (truncated)")
    try:
        return data.decode("ascii")
    except UnicodeDecodeError:
        raise Unknown(f"{FILES[key]} is not ASCII text") from None


def parse_properties(text):
    """Map each TPM2_PT_* name to its raw value, from tpm2_getcap's YAML."""
    props = {}
    current = None
    for n, line in enumerate(text.split("\n")[:-1], 1):
        if not line.strip():
            continue
        m = PROP_KEY.match(line)
        if m:
            if current is not None and current not in props:
                raise Unknown(f"{FILES['properties']}:{n - 1}: {current} has no raw value")
            current = m.group(1)
            if current in props:
                raise Unknown(f"{FILES['properties']}:{n}: {current} appears twice")
            continue
        m = PROP_FIELD.match(line)
        if not m or current is None:
            raise Unknown(f"{FILES['properties']}:{n}: not a tpm2_getcap property line")
        if m.group(1) == "raw":
            if current in props:
                raise Unknown(f"{FILES['properties']}:{n}: {current} has two raw values")
            try:
                raw = int(m.group(2).strip(), 0)
            except ValueError:
                raise Unknown(f"{FILES['properties']}:{n}: {current} raw value does not parse") from None
            if not 0 <= raw <= 0xFFFFFFFF:
                raise Unknown(f"{FILES['properties']}:{n}: {current} raw value is not 32 bits")
            props[current] = raw
    if current is None:
        raise Unknown(f"{FILES['properties']} holds no property")
    if current not in props:
        raise Unknown(f"{FILES['properties']}: {current} has no raw value (truncated)")
    return props


def need(props, name):
    if name not in props:
        raise Unknown(f"{FILES['properties']} lacks {name}")
    return props[name]


def show(raw4):
    return repr(raw4.decode("latin-1"))


def recipe_path(arg):
    if arg is not None:
        return Path(arg)
    root = Path(__file__).resolve().parent.parent / RECIPE_DIR
    found = sorted(root.glob(RECIPE_GLOB))
    if len(found) != 1:
        raise Unknown(f"{len(found)} recipes match {RECIPE_DIR / RECIPE_GLOB}, not one")
    return found[0]


def read_pin(arg):
    """Return (version, srcrev, record or None) from the optee-ftpm recipe."""
    path = recipe_path(arg)
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as err:
        raise Unknown(f"recipe {path.name} cannot be read: {err}") from None
    pv = re.findall(r'^PV\s*=\s*"([^"]+)"\s*$', text, re.M)
    if len(pv) > 1:
        raise Unknown(f"recipe {path.name} sets PV {len(pv)} times")
    if pv:
        version = pv[0]
    else:
        m = re.fullmatch(r"optee-ftpm_([^_]+)\.bb", path.name)
        if not m:
            raise Unknown(f"recipe {path.name}: no PV and no version in the file name")
        version = m.group(1)
    rev = re.findall(r'^SRCREV_ftpm\s*=\s*"([^"]*)"\s*$', text, re.M)
    if len(rev) != 1 or not re.fullmatch(r"[0-9a-f]{40}", rev[0]):
        raise Unknown(f"recipe {path.name}: no single 40-hex SRCREV_ftpm")
    record = PINNED_REPORTS.get(rev[0])
    if record is not None and record["version"] != version:
        record = None
    return version, rev[0], record


def pin_record(pin):
    version, rev, record = pin
    if record is None:
        raise Failed(f"the recipe pins optee_ftpm {version} at {rev}, and no reading of "
                     "that revision's VendorString.h is recorded in this checker")
    return record


class Failed(Exception):
    pass


def check_identity(capture, pin):
    record = pin_record(pin)
    props = parse_properties(read_text(capture, "properties"))
    got = {"TPM2_PT_MANUFACTURER": need(props, "TPM2_PT_MANUFACTURER")}
    for i in range(4):
        name = f"TPM2_PT_VENDOR_STRING_{i + 1}"
        got[name] = need(props, name)
    want = {"TPM2_PT_MANUFACTURER": record["manufacturer"]}
    for i, s in enumerate(record["vendor"]):
        want[f"TPM2_PT_VENDOR_STRING_{i + 1}"] = s
    bad = [f"{name} {show(got[name].to_bytes(4, 'big'))}, want {show(want[name])}"
           for name in want if got[name].to_bytes(4, "big") != want[name]]
    if bad:
        raise Failed("not the pinned fTPM TA: " + "; ".join(bad))
    return (f"manufacturer {show(record['manufacturer'])}, vendor "
            f"{show(record['vendor'][0])} {show(record['vendor'][1])}, "
            f"as optee_ftpm {pin[0]} reports")


def check_firmware(capture, pin):
    record = pin_record(pin)
    props = parse_properties(read_text(capture, "properties"))
    got = (need(props, "TPM2_PT_FIRMWARE_VERSION_1"), need(props, "TPM2_PT_FIRMWARE_VERSION_2"))
    want = record["firmware"]
    text = "0x%08X 0x%08X" % got
    if got != want:
        raise Failed(f"firmware version {text}, want 0x%08X 0x%08X (optee_ftpm {pin[0]})" % want)
    return f"firmware version {text}, as optee_ftpm {pin[0]} reports"


def check_sha256_bank(capture):
    text = read_text(capture, "pcrs")
    lines = [(n, line) for n, line in enumerate(text.split("\n")[:-1], 1) if line.strip()]
    if lines[0][1] != "selected-pcrs:":
        raise Unknown(f"{FILES['pcrs']}:{lines[0][0]}: no selected-pcrs: header")
    banks = {}
    for n, line in lines[1:]:
        m = BANK_LINE.match(line)
        if not m:
            raise Unknown(f"{FILES['pcrs']}:{n}: not a tpm2_getcap pcrs bank line")
        bank, body = m.group(1), m.group(2).strip()
        if bank in banks:
            raise Unknown(f"{FILES['pcrs']}:{n}: bank {bank} appears twice")
        pcrs = []
        if body:
            for item in body.split(","):
                item = item.strip()
                if not item.isdigit() or int(item) > 31 or int(item) in pcrs:
                    raise Unknown(f"{FILES['pcrs']}:{n}: bank {bank} has a bad PCR list")
                pcrs.append(int(item))
        banks[bank] = pcrs
    if not banks:
        raise Unknown(f"{FILES['pcrs']} lists no bank (truncated)")
    if not banks.get("sha256"):
        listed = ", ".join(f"{b} ({len(p)} PCRs)" for b, p in banks.items())
        raise Failed(f"no SHA-256 PCR bank is allocated; banks: {listed}")
    return f"sha256 bank allocated, {len(banks['sha256'])} PCRs selected"


def read_tpm2b_public(capture, key):
    name = FILES[key]
    try:
        data = (capture / name).read_bytes()
    except FileNotFoundError:
        raise Unknown(f"{name} is missing") from None
    except OSError as err:
        raise Unknown(f"{name} cannot be read: {err.strerror}") from None
    if not data:
        raise Unknown(f"{name} is empty")
    if len(data) < 4:
        raise Unknown(f"{name} is {len(data)} bytes, shorter than a TPM2B_PUBLIC")
    size = int.from_bytes(data[:2], "big")
    if size != len(data) - 2:
        raise Unknown(f"{name}: TPM2B_PUBLIC size {size} but {len(data) - 2} bytes follow (truncated or not tss format)")
    alg = int.from_bytes(data[2:4], "big")
    if alg not in EK_TYPES:
        raise Unknown(f"{name}: key type 0x{alg:04X} is neither RSA nor ECC")
    return data


def check_ek(capture):
    before = read_tpm2b_public(capture, "ek_before")
    after = read_tpm2b_public(capture, "ek_after")
    if before != after:
        raise Failed(f"the EK public area differs after the reboot ({len(before)} bytes before, "
                     f"{len(after)} after; SHA-256 {hashlib.sha256(before).hexdigest()} "
                     f"then {hashlib.sha256(after).hexdigest()})")
    kind = EK_TYPES[int.from_bytes(before[2:4], "big")]
    return (f"{kind} EK public area identical before and after the reboot "
            f"({len(before)} bytes, SHA-256 {hashlib.sha256(before).hexdigest()})")


def text_lines(capture, key):
    """The numbered non-blank lines of a capture file."""
    text = read_text(capture, key)
    return [(n, line) for n, line in enumerate(text.split("\n")[:-1], 1) if line.strip()]


def check_device_node(capture):
    lines = text_lines(capture, "device")
    found = {}
    for n, line in lines:
        fields = line.split()
        if len(fields) < 2 or not re.fullmatch(r"[a-zA-Z-][rwxsStT-]{9}[.+@]?", fields[0]):
            raise Unknown(f"{FILES['device']}:{n}: not an ls -l line")
        node = fields[-1]
        if node in found:
            raise Unknown(f"{FILES['device']}:{n}: {node} appears twice")
        found[node] = fields[0]
    missing = [node for node in DEVICE_NODES if node not in found]
    other = [node for node in found if node not in DEVICE_NODES]
    if missing or other:
        parts = []
        if missing:
            parts.append("missing " + ", ".join(missing))
        if other:
            parts.append("unexpected " + ", ".join(other))
        raise Failed("; ".join(parts))
    wrong = [f"{node} ({found[node][0]})" for node in DEVICE_NODES if found[node][0] != "c"]
    if wrong:
        raise Failed("not a character device: " + ", ".join(wrong))
    return "/dev/tpm0 and /dev/tpmrm0 are character devices"


def check_tpm_target(capture):
    lines = text_lines(capture, "units")
    states = [line.strip() for _, line in lines]
    for (n, _), state in zip(lines, states):
        if not re.fullmatch(r"[a-z-]+", state):
            raise Unknown(f"{FILES['units']}:{n}: not a systemctl is-active state")
    if len(states) != len(TPM_UNITS):
        raise Unknown(f"{FILES['units']} has {len(states)} states, want {len(TPM_UNITS)}")
    bad = [f"{unit} is {state}" for unit, state in zip(TPM_UNITS, states) if state != "active"]
    if bad:
        raise Failed("; ".join(bad))
    return "trusted-imx95-tpm.target and tee-supplicant@teepriv0.service are active"


def read_boot_pcrs(capture):
    """Return the boot PCRs of pcr-values.txt that do not hold the reset value."""
    lines = text_lines(capture, "pcr_values")
    if lines[0][1].strip() != "sha256:":
        raise Unknown(f"{FILES['pcr_values']}:{lines[0][0]}: no sha256: heading")
    values = {}
    for n, line in lines[1:]:
        m = PCR_VALUE_LINE.match(line)
        if not m:
            raise Unknown(f"{FILES['pcr_values']}:{n}: not a tpm2_pcrread value line")
        pcr, value = int(m.group(1)), m.group(2)
        if not re.fullmatch(r"0x[0-9A-Fa-f]{64}", value):
            raise Unknown(f"{FILES['pcr_values']}:{n}: PCR {pcr} has a bad SHA-256 value")
        if pcr in values:
            raise Unknown(f"{FILES['pcr_values']}:{n}: PCR {pcr} appears twice")
        values[pcr] = int(value, 16)
    missing = [str(p) for p in BOOT_PCRS if p not in values]
    if missing:
        raise Unknown(f"{FILES['pcr_values']} lacks PCR {', '.join(missing)}")
    return [str(p) for p in BOOT_PCRS if values[p] != 0]


def check_pcr_unextended(capture):
    extended = read_boot_pcrs(capture)
    if extended:
        raise Failed(f"PCR {', '.join(extended)} extended; docs/ftpm/measured-boot.md says no stage extends them")
    return "PCRs 0 to 16 hold the reset value"


def check_pcr_measured(capture):
    extended = read_boot_pcrs(capture)
    if not extended:
        raise Failed("PCRs 0 to 16 all hold the reset value: no boot measurement reached the fTPM")
    return f"PCR {', '.join(extended)} extended; make measured-boot-check judges the values"


FUSE_WORD_LINE = re.compile(r"word (0|[1-9][0-9]*): 0x[0-9a-f]{8}")


def parse_fuse_words(capture, key):
    """Parse one fuse read: '#' comment lines first, then one 'word <n>: 0x<8 hex
    digits>' line per word with <n> counting up from 0. Returns the number of
    words; raises Unknown naming the file and line, never the line's text."""
    name = FILES[key]
    words = 0
    for number, line in enumerate(read_text(capture, key).split("\n")[:-1], 1):
        if words == 0 and line.startswith("#"):
            continue
        match = FUSE_WORD_LINE.fullmatch(line)
        if not match:
            raise Unknown(f"{name} line {number} is not a fuse word line (word <n>: 0x<8 hex digits>)")
        if int(match.group(1)) != words:
            raise Unknown(f"{name} line {number} is not fuse word {words}: the word index skips or repeats")
        words += 1
    if words == 0:
        raise Unknown(f"{name} holds no fuse word line (word <n>: 0x<8 hex digits>)")
    return words


def check_fuses_unchanged(capture):
    # Both reads must parse before they are compared, so the same failed read
    # in both files is UNKNOWN, never PASS; no message prints a fuse value.
    parse_fuse_words(capture, "fuses_before")
    parse_fuse_words(capture, "fuses_after")
    before = read_text(capture, "fuses_before")
    after = read_text(capture, "fuses_after")
    if before != after:
        a, b = before.split("\n"), after.split("\n")
        line = next((n for n, (x, y) in enumerate(zip(a, b), 1) if x != y), min(len(a), len(b)))
        raise Failed(f"{FILES['fuses_after']} differs from {FILES['fuses_before']} at line {line}: "
                     f"a fuse word changed during the run")
    lines = before.count("\n")
    return f"the fuse words read after the run equal those read before ({lines} lines)"


def check_nv_protection(capture, nv):
    # The file states the selection the image was built with: PASS only on
    # exactly the expected line and one newline, FAIL on the other selection's
    # line, UNKNOWN on anything else (more than one line, other text).
    text = read_text(capture, "nv_level")
    expected = NV_LEVELS[nv]
    if text == expected + "\n":
        return f"{FILES['nv_level']} states {expected!r}, the {nv} level (the image's statement, not an appraised result)"
    for level, line in NV_LEVELS.items():
        if level != nv and text == line + "\n":
            raise Failed(f"{FILES['nv_level']} states the {level} level ({line!r}), expected the {nv} level ({expected!r})")
    if text.count("\n") > 1:
        raise Unknown(f"{FILES['nv_level']} holds more than one line")
    raise Unknown(f"{FILES['nv_level']} is not an ftpm-nv-level line")


def check_measured_boot_level(capture, level):
    name = FILES["measured_boot_level"]
    text = read_text(capture, "measured_boot_level")
    for stated, line in MEASURED_BOOT_LEVELS.items():
        if text == line + "\n":
            if stated != level:
                raise Failed(f"{name} states {line!r}, expected {MEASURED_BOOT_LEVELS[level]!r} "
                             f"(--measured-boot {level})")
            return f"{name} states {line!r} (the image's statement, not an appraised result)"
    if text.count("\n") > 1:
        raise Unknown(f"{name} holds more than one line")
    raise Unknown(f"{name} is not an ftpm-measured-boot line")


def parse_args(argv):
    recipe = None
    nv = next(iter(NV_LEVELS))
    measured_boot = next(iter(MEASURED_BOOT_LEVELS))
    rest = []
    args = iter(argv)
    for a in args:
        if a == "--recipe":
            recipe = next(args, None)
            if not recipe:
                raise UsageError("--recipe needs a file")
        elif a == "--nv":
            nv = next(args, None)
            if nv not in NV_LEVELS:
                raise UsageError("--nv needs " + " or ".join(NV_LEVELS))
        elif a == "--measured-boot":
            measured_boot = next(args, None)
            if measured_boot not in MEASURED_BOOT_LEVELS:
                raise UsageError("--measured-boot needs " + " or ".join(MEASURED_BOOT_LEVELS))
        elif a.startswith("-") and a != "-":
            raise UsageError(f"unknown option {a}")
        else:
            rest.append(a)
    if len(rest) != 1:
        raise UsageError("give one capture directory")
    return recipe, Path(rest[0]), nv, measured_boot


def main(argv):
    try:
        recipe, capture, nv, measured_boot = parse_args(argv)
    except UsageError as err:
        print(f"{PROG}: {err}", file=sys.stderr)
        print(f"usage: {PROG} [--recipe FILE] [--nv reefs|rpmb] [--measured-boot off|on] CAPTURE_DIR",
              file=sys.stderr)
        return 2
    if not capture.is_dir():
        print(f"{PROG}: {os.fsdecode(capture)} is not a directory", file=sys.stderr)
        return 2
    try:
        pin = read_pin(recipe)
        pin_error = None
    except Unknown as err:
        pin, pin_error = None, err

    def pinned(fn):
        def run(c):
            if pin_error is not None:
                raise pin_error
            return fn(c, pin)
        return run

    checks = (
        ("tpm-identity", pinned(check_identity)),
        ("firmware-version", pinned(check_firmware)),
        ("sha256-bank", check_sha256_bank),
        ("ek-stable", check_ek),
        ("device-node", check_device_node),
        ("tpm-target", check_tpm_target),
        ("pcr-unextended", check_pcr_unextended),
        ("fuses-unchanged", check_fuses_unchanged),
        ("nv-protection", lambda c: check_nv_protection(c, nv)),
    )
    if measured_boot == "on":
        replaced = {"pcr-unextended": ("pcr-measured", check_pcr_measured)}
        checks = tuple(replaced.get(check[0], check) for check in checks)
    # Without the option a capture that lacks the statement is judged as before.
    if measured_boot == "on" or os.path.lexists(capture / FILES["measured_boot_level"]):
        checks += (("measured-boot-level", lambda c: check_measured_boot_level(c, measured_boot)),)
    ok = True
    for name, fn in checks:
        try:
            status, detail = "PASS", fn(capture)
        except Failed as err:
            status, detail = "FAIL", str(err)
        except Unknown as err:
            status, detail = "UNKNOWN", str(err)
        ok = ok and status == "PASS"
        print(f"{status} {name}: {detail}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
