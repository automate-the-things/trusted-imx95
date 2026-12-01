#!/usr/bin/env python3
"""Check captured tpm2-tools output from the board's firmware TPM, offline.

ROADMAP "ftpm", item (c). The coordinator captures, read only, on the debug
image: `tpm2_getcap properties-fixed`, `tpm2_getcap pcrs`, `tpm2_readpublic`
of the EK at its persistent handle, and the same read after a plain reboot
(docs/ftpm/board-check.md). This script reads those files and runs no TPM
command.

Output: one line per check, `PASS|FAIL|INFO|SKIP <check>: <detail>`, then
`SUMMARY ftpm-board: PASS|FAIL|INCOMPLETE`. Exit 0 on pass (every check run
and passed), 1 on fail, 2 on a usage error or input it cannot parse, 3 when
nothing failed but a check was skipped (no --ek-after-reboot capture).

Sources (file:line at the pinned commits; docs/ftpm/board-check.md has the
full list): optee_ftpm a09269b reference/include/VendorString.h and sub.mk:12;
ms-tpm-20-ref 98b60a4 TPMCmd/tpm/src/support/PropertyCap.c; tpm2-tools 5.7
(meta-security c0d1d62) tools/tpm2_getcap.c, lib/pcr.c, tools/tpm2_readpublic.c
and lib/tpm2_util.c; TCG EK Credential Profile 2.0 V2.5 R2 (B.3.3, B.3.4,
2.2.1.8), TCG TPM v2.0 Provisioning Guidance V1.0 R1.0 (7.8, Table 2) and the
TCG Registry of Reserved TPM 2.0 Handles and Localities V1.1 R1.00 (Table 11).
"""

import argparse
import hashlib
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_RECIPE = os.path.join(
    ROOT, "platform-image", "recipes-security", "optee", "optee-ftpm_4.10.0.bb")

# What each pinned optee_ftpm revision reports. Keyed by the recipe's
# SRCREV_ftpm; a recipe bump without a row here stops the check (exit 2).
# optee_ftpm forces its own VendorString.h ahead of ms-tpm-20-ref's (sub.mk:12,
# same include guard), so the reference's default strings never apply.
PINS = {
    "a09269b15de635e1816fe832e26adfbfb44c5455": {
        "tag": "4.10.0",
        "mstpm": "98b60a44aba79b15fcce1c0d1e46cf5918400f6a",
        "manufacturer": "MSFT",                  # VendorString.h:43
        "vendor": ("SSE ", "fTPM", "", ""),      # VendorString.h:59-62
        "firmware": (0x20180710, 0x00105300),    # VendorString.h:79, :84
    },
}

FAMILY_2_0 = 0x322E3000       # ms-tpm-20-ref TpmTypes.h:291 (SPEC_FAMILY)
PCR_COUNT = 24                # ms-tpm-20-ref TpmProfile.h:125
EK_RANGE = (0x81010000, 0x810100FF)   # TCG handle registry, Table 11
EK_HANDLE_RSA = 0x81010001    # TCG Provisioning Guidance 7.8, Table 2

# TCG EK Credential Profile V2.5 R2, B.3.3 (L-1) and B.3.4 (L-2); the same
# templates as tpm2-tools 5.7 tools/tpm2_createek.c:25-32, :136, :140.
ALG_RSA, ALG_ECC, ALG_SHA256, ALG_AES, ALG_CFB, ALG_NULL = 0x1, 0x23, 0xB, 0x6, 0x43, 0x10
ECC_NIST_P256 = 0x3
# fixedTPM, fixedParent, sensitiveDataOrigin, adminWithPolicy, restricted, decrypt
EK_ATTRIBUTES = (1 << 1) | (1 << 4) | (1 << 5) | (1 << 7) | (1 << 16) | (1 << 17)
TPM_CC_POLICY_SECRET = 0x151
TPM_RH_ENDORSEMENT = 0x4000000B


def policy_a():
    """PolicySecret(TPM_RH_ENDORSEMENT) with an empty policyRef, SHA-256."""
    step = hashlib.sha256(bytes(32) + TPM_CC_POLICY_SECRET.to_bytes(4, "big")
                          + TPM_RH_ENDORSEMENT.to_bytes(4, "big")).digest()
    return hashlib.sha256(step).hexdigest()


class InputError(Exception):
    """Input the checker cannot read or parse: exit 2."""


def chars(raw):
    """The four ASCII bytes of a TPM_PT string property, big-endian."""
    return raw.to_bytes(4, "big").decode("latin-1").rstrip("\x00")


def raw_of(text):
    return int.from_bytes(text.encode("ascii").ljust(4, b"\x00"), "big")


def read(path):
    try:
        with open(path, encoding="utf-8") as fh:
            return fh.read()
    except (OSError, UnicodeDecodeError) as err:
        raise InputError(f"{path}: {err}") from err


KEY_RE = re.compile(r"^([A-Za-z0-9_][A-Za-z0-9_ -]*):(?: (.*))?$")
SUB_RE = re.compile(r"^  ([A-Za-z0-9_-]+): ?(.*)$")
BANK_RE = re.compile(r"^  - ([a-z0-9_]+): \[([0-9, ]*)\]$")


def parse_map(path, text, nested=False):
    """Two-level `key:` / `  sub: value` YAML as tpm2-tools prints it.

    With nested=True (properties-fixed), a line indented four spaces or more
    inside a property's block is a display value nested under one of its
    fields: it is skipped, never stored, so it cannot stand in for the
    property's two-space `raw:`. tpm2-tools 5.7 prints none
    (tools/tpm2_getcap.c:259-267, 320-513); another version may.
    """
    out, current = {}, None
    for n, line in enumerate(text.splitlines(), 1):
        if not line.strip():
            continue
        if nested and current is not None and line.startswith("    "):
            continue
        sub = SUB_RE.match(line)
        if sub and current is not None:
            out[current][sub.group(1)] = sub.group(2).strip()
            continue
        top = KEY_RE.match(line)
        if not top:
            raise InputError(f"{path}:{n}: not tpm2-tools YAML: {line[:60]!r}")
        key, value = top.group(1), top.group(2)
        if value is None or value == "":
            out[key], current = {}, key
        else:
            out[key], current = value.strip(), None
    if not out:
        raise InputError(f"{path}: empty")
    return out


def hexint(path, value):
    try:
        return int(value, 16) if str(value).lower().startswith("0x") else int(value)
    except (TypeError, ValueError) as err:
        raise InputError(f"{path}: not a number: {value!r}") from err


def parse_fixed(path):
    props = parse_map(path, read(path), nested=True)
    if "TPM2_PT_FAMILY_INDICATOR" not in props and "TPM2_PT_MANUFACTURER" not in props:
        raise InputError(f"{path}: not `tpm2_getcap properties-fixed` output")
    raws = {}
    for key, value in props.items():
        if isinstance(value, dict) and "raw" in value:
            raws[key] = hexint(path, value["raw"])
    return raws


def parse_pcrs(path):
    lines = [l for l in read(path).splitlines() if l.strip()]
    if not lines or lines[0] != "selected-pcrs:":
        raise InputError(f"{path}: not `tpm2_getcap pcrs` output")
    banks = {}
    for n, line in enumerate(lines[1:], 2):
        m = BANK_RE.match(line)
        if not m:
            raise InputError(f"{path}:{n}: not a PCR bank line: {line[:60]!r}")
        banks[m.group(1)] = {int(p) for p in m.group(2).replace(",", " ").split()}
    return banks


def parse_ek(path):
    """None when the capture holds no public area (the EK is missing)."""
    text = read(path)
    body = [l for l in text.splitlines()
            if l.strip() and not l.startswith(("ERROR", "WARNING", "WARN"))]
    if not body:
        return None
    ek = parse_map(path, "\n".join(body))
    if "name" not in ek or "type" not in ek:
        raise InputError(f"{path}: not `tpm2_readpublic` output")
    for value in ek.values():
        if isinstance(value, dict) and "raw" in value:
            hexint(path, value["raw"])
    return ek


def parse_handles(path):
    handles = set()
    for n, line in enumerate(read(path).splitlines(), 1):
        if not line.strip():
            continue
        m = re.match(r"^- (0x[0-9A-Fa-f]+)$", line)
        if not m:
            raise InputError(f"{path}:{n}: not `tpm2_getcap handles-persistent` output")
        handles.add(int(m.group(1), 16))
    return handles


def parse_recipe(path):
    revs = dict(re.findall(r'^SRCREV_(ftpm|mstpm) = "([0-9a-f]{40})"$', read(path), re.M))
    if set(revs) != {"ftpm", "mstpm"}:
        raise InputError(f"{path}: no SRCREV_ftpm and SRCREV_mstpm")
    pin = PINS.get(revs["ftpm"])
    if pin is None:
        raise InputError(f"{path}: optee_ftpm {revs['ftpm']} has no expected properties "
                         "in this checker; add its row from the pinned sources")
    if pin["mstpm"] != revs["mstpm"]:
        raise InputError(f"{path}: ms-tpm-20-ref {revs['mstpm']} is not the "
                         f"{pin['mstpm']} this checker's row was read at")
    return revs["ftpm"], pin


class Report:
    def __init__(self):
        self.failed, self.skipped = [], []

    def line(self, verdict, check, detail):
        print(f"{verdict} {check}: {detail}")
        if verdict == "FAIL":
            self.failed.append(check)
        elif verdict == "SKIP":
            self.skipped.append(check)


def check_fixed(rep, raws, pin):
    family = raws.get("TPM2_PT_FAMILY_INDICATOR")
    if family == FAMILY_2_0:
        rep.line("PASS", "family", "TPM2_PT_FAMILY_INDICATOR is 2.0")
    else:
        got = "absent" if family is None else f"{chars(family)!r} (0x{family:X})"
        rep.line("FAIL", "family", f"TPM2_PT_FAMILY_INDICATOR is {got}, not 2.0")

    keys = ["TPM2_PT_MANUFACTURER"] + [f"TPM2_PT_VENDOR_STRING_{i}" for i in range(1, 5)]
    want = [pin["manufacturer"]] + list(pin["vendor"])
    got = [raws.get(k) for k in keys]
    if got == [raw_of(w) for w in want]:
        rep.line("PASS", "manufacturer", f"{want[0]!r}, vendor {''.join(want[1:])!r}: "
                 f"the optee_ftpm {pin['tag']} TA")
    else:
        seen = ["absent" if g is None else repr(chars(g)) for g in got]
        rep.line("FAIL", "manufacturer", f"answered by manufacturer {seen[0]}, vendor "
                 f"{' '.join(seen[1:])}; the optee_ftpm {pin['tag']} TA reports "
                 f"{want[0]!r}, vendor {''.join(want[1:])!r}")

    fw = (raws.get("TPM2_PT_FIRMWARE_VERSION_1"), raws.get("TPM2_PT_FIRMWARE_VERSION_2"))
    exp = pin["firmware"]
    if fw == exp:
        rep.line("PASS", "firmware", f"0x{exp[0]:08X}.0x{exp[1]:08X}, optee_ftpm {pin['tag']}")
    else:
        seen = ".".join("absent" if v is None else f"0x{v:08X}" for v in fw)
        rep.line("FAIL", "firmware", f"{seen} is not optee_ftpm {pin['tag']}'s "
                 f"0x{exp[0]:08X}.0x{exp[1]:08X} (another TA build, or NV "
                 "manufactured by one)")
    count = raws.get("TPM2_PT_PCR_COUNT")
    if count is not None:
        rep.line("INFO", "pcr-count", f"TPM2_PT_PCR_COUNT {count}")


def check_pcrs(rep, banks):
    want = set(range(PCR_COUNT))
    pcrs = banks.get("sha256")
    if pcrs == want:
        rep.line("PASS", "pcr-sha256", f"sha256 bank allocated, PCRs 0-{PCR_COUNT - 1}")
    elif pcrs is None:
        rep.line("FAIL", "pcr-sha256", "no sha256 bank in the capture")
    elif not pcrs:
        rep.line("FAIL", "pcr-sha256", "sha256 bank present but no PCR allocated")
    else:
        missing = sorted(want - pcrs)
        extra = sorted(pcrs - want)
        rep.line("FAIL", "pcr-sha256", f"sha256 bank has {len(pcrs)} of {PCR_COUNT} PCRs"
                 + (f", missing {','.join(map(str, missing))}" if missing else "")
                 + (f", unexpected {','.join(map(str, extra))}" if extra else ""))
    for alg in sorted(banks):
        if alg != "sha256":
            rep.line("INFO", f"pcr-{alg}", f"{alg} bank, {len(banks[alg])} PCRs")


def field_raw(path, ek, key):
    value = ek.get(key)
    if isinstance(value, dict):
        return hexint(path, value.get("raw"))
    return None


def check_ek(rep, path, ek, handle, kind, handles):
    if not EK_RANGE[0] <= handle <= EK_RANGE[1]:
        rep.line("FAIL", "ek-handle", f"0x{handle:08X} is outside the endorsement primary "
                 f"key range 0x{EK_RANGE[0]:08X}-0x{EK_RANGE[1]:08X}")
    elif handles is None:
        rep.line("PASS", "ek-handle", f"0x{handle:08X} is in the endorsement primary key range")
    elif handle in handles:
        rep.line("PASS", "ek-handle", f"0x{handle:08X} is listed persistent")
    else:
        rep.line("FAIL", "ek-handle", f"0x{handle:08X} is not in the persistent handles")
    if ek is None:
        rep.line("FAIL", "ek-present", f"no public area read at 0x{handle:08X}: the EK is "
                 "missing (tpm2_createek writes NV and needs the coordinator's go-ahead)")
        return
    rep.line("PASS", "ek-present", f"public area at 0x{handle:08X}, name {ek['name'][:12]}...")

    faults = []

    def want(key, value, label):
        got = field_raw(path, ek, key)
        if got != value:
            shown = "absent" if got is None else f"0x{got:x}"
            faults.append(f"{label} {shown}, want 0x{value:x}")

    want("type", ALG_RSA if kind == "rsa" else ALG_ECC, "type")
    want("name-alg", ALG_SHA256, "name-alg")
    want("attributes", EK_ATTRIBUTES, "attributes")
    want("sym-alg", ALG_AES, "sym-alg")
    want("sym-mode", ALG_CFB, "sym-mode")
    if ek.get("sym-keybits") != "128":
        faults.append(f"sym-keybits {ek.get('sym-keybits')}, want 128")
    want("scheme", ALG_NULL, "scheme")
    if kind == "rsa":
        if ek.get("bits") != "2048":
            faults.append(f"bits {ek.get('bits')}, want 2048")
        if ek.get("exponent") != "65537":
            faults.append(f"exponent {ek.get('exponent')}, want 65537")
        if len(str(ek.get("rsa", ""))) != 512:
            faults.append("rsa modulus is not 256 bytes")
    else:
        want("curve-id", ECC_NIST_P256, "curve-id")
        want("kdfa-alg", ALG_NULL, "kdfa-alg")
        for axis in ("x", "y"):
            if len(str(ek.get(axis, ""))) != 64:
                faults.append(f"ecc {axis} is not 32 bytes")
    if str(ek.get("authorization policy", "")).lower() != policy_a():
        faults.append("authorization policy is not PolicySecret(TPM_RH_ENDORSEMENT)")
    if not str(ek["name"]).lower().startswith("000b") or len(ek["name"]) != 68:
        faults.append("name is not a sha256 name")
    template = "L-1 RSA 2048" if kind == "rsa" else "L-2 ECC NIST P256"
    if faults:
        rep.line("FAIL", "ek-template", f"not the EK template {template}: " + "; ".join(faults))
    else:
        rep.line("PASS", "ek-template", f"EK template {template}")


def check_persistence(rep, ek, after):
    if after is None:
        rep.line("FAIL", "ek-persistence", "no EK after the reboot: NV lost or reset")
        return
    if ek is None:
        rep.line("FAIL", "ek-persistence", "no EK before the reboot to compare")
        return
    diff = sorted(k for k in set(ek) | set(after) if ek.get(k) != after.get(k))
    if diff:
        rep.line("FAIL", "ek-persistence", f"EK differs after the reboot ({', '.join(diff)}): "
                 "NV lost or reset")
    else:
        rep.line("PASS", "ek-persistence", "EK name and public area identical after the reboot")


def print_expected(srcrev, pin):
    print(f"optee_ftpm {srcrev} tag {pin['tag']} ms-tpm-20-ref {pin['mstpm']}")
    print(f"TPM2_PT_FAMILY_INDICATOR 0x{FAMILY_2_0:X}")
    print(f"TPM2_PT_MANUFACTURER 0x{raw_of(pin['manufacturer']):X} {pin['manufacturer']}")
    for i, s in enumerate(pin["vendor"], 1):
        print(f"TPM2_PT_VENDOR_STRING_{i} 0x{raw_of(s):X} {s}")
    print(f"TPM2_PT_FIRMWARE_VERSION_1 0x{pin['firmware'][0]:X}")
    print(f"TPM2_PT_FIRMWARE_VERSION_2 0x{pin['firmware'][1]:X}")
    print(f"pcrs {PCR_COUNT}")
    print(f"ek-attributes 0x{EK_ATTRIBUTES:x}")
    print(f"ek-policy {policy_a()}")


def build_parser():
    p = argparse.ArgumentParser(
        prog="ftpm-board-check.py",
        description="Check captured tpm2-tools output from the fTPM (ROADMAP ftpm (c)); "
                    "reads files only, runs no TPM command.")
    p.add_argument("--getcap-fixed", metavar="FILE", help="tpm2_getcap properties-fixed")
    p.add_argument("--getcap-pcrs", metavar="FILE", help="tpm2_getcap pcrs")
    p.add_argument("--ek", metavar="FILE", help="tpm2_readpublic -c <EK handle>")
    p.add_argument("--ek-after-reboot", metavar="FILE",
                   help="the same tpm2_readpublic after a plain reboot")
    p.add_argument("--getcap-handles", metavar="FILE",
                   help="optional: tpm2_getcap handles-persistent")
    p.add_argument("--ek-handle", default=f"0x{EK_HANDLE_RSA:08X}",
                   help="the EK's persistent handle (default %(default)s)")
    p.add_argument("--ek-type", choices=("rsa", "ecc"), default="rsa",
                   help="the EK template, L-1 rsa or L-2 ecc (default %(default)s)")
    p.add_argument("--recipe", default=DEFAULT_RECIPE, metavar="FILE",
                   help="the optee-ftpm recipe with the pinned SRCREVs")
    p.add_argument("--print-expected", action="store_true",
                   help="print the expected values for --recipe and exit")
    return p


def main(argv):
    parser = build_parser()
    try:
        args = parser.parse_args(argv)
    except SystemExit as stop:
        return 0 if stop.code == 0 else 2
    try:
        srcrev, pin = parse_recipe(args.recipe)
        if args.print_expected:
            print_expected(srcrev, pin)
            return 0
        missing = [f"--{n.replace('_', '-')}" for n in ("getcap_fixed", "getcap_pcrs", "ek")
                   if getattr(args, n) is None]
        if missing:
            print(f"ftpm-board-check: {' '.join(missing)} required", file=sys.stderr)
            return 2
        try:
            handle = int(args.ek_handle, 16)
        except ValueError:
            print(f"ftpm-board-check: --ek-handle {args.ek_handle!r} is not hex", file=sys.stderr)
            return 2
        raws = parse_fixed(args.getcap_fixed)
        banks = parse_pcrs(args.getcap_pcrs)
        ek = parse_ek(args.ek)
        after = parse_ek(args.ek_after_reboot) if args.ek_after_reboot else None
        handles = parse_handles(args.getcap_handles) if args.getcap_handles else None
    except InputError as err:
        print(f"ftpm-board-check: {err}", file=sys.stderr)
        return 2

    rep = Report()
    rep.line("INFO", "pin", f"optee_ftpm {pin['tag']} at {srcrev[:12]}, "
             f"ms-tpm-20-ref {pin['mstpm'][:12]}")
    check_fixed(rep, raws, pin)
    check_pcrs(rep, banks)
    check_ek(rep, args.ek, ek, handle, args.ek_type, handles)
    if args.ek_after_reboot:
        check_persistence(rep, ek, after)
    else:
        rep.line("SKIP", "ek-persistence", "no --ek-after-reboot capture; not proven")
    # A skipped check is not proven, so the run is not a pass: INCOMPLETE,
    # exit 3. A FAIL outranks it (exit 1).
    verdict = "FAIL" if rep.failed else "INCOMPLETE" if rep.skipped else "PASS"
    notes = []
    if rep.failed:
        notes.append("failed: " + ", ".join(rep.failed))
    if rep.skipped:
        notes.append("skipped: " + ", ".join(rep.skipped))
    print(f"SUMMARY ftpm-board: {verdict}" + (f" ({'; '.join(notes)})" if notes else ""))
    return 1 if rep.failed else 3 if rep.skipped else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
