#!/usr/bin/env python3
"""Host check of a capture of the device-lifecycle board step D3.

docs/device-lifecycle/board-validation.md has the operator run the evidence
collector on the board with ELE_ATTEST_CMD bound to the enclave client and a
nonce chosen on the host, then copy six files into one capture directory:

    d3-nonce.hex     the nonce chosen on the host, 32 hex digits
    d3-args.txt      response_version=, ek_handle= and ek_template= lines,
                     the values passed to the collector
    d3-bundle.json   the bundle the collector wrote
    d3-ek.tss        the EK public area read a second time at the same handle
    fuses-before.txt the read-only fuse reading before the first step
    fuses-after.txt  the same reading after the last step

This script judges that directory on a host: one line per check, then a
summary; exit 0 only when no check fails, 1 when one does, 2 on a usage error.
An exception a check does not expect is that check's FAIL line, naming only the
exception's type; the other checks still run.
It verifies no signature and holds no root: the bundle's checks are those of
docs/device-lifecycle/evidence-bundle.md, a proposal, and the verifier is
go-xkms's endorse-01. It never touches a board, a TPM or an enclave.
"""
import base64
import itertools
import json
import os
import re
import sys
from pathlib import Path

PROG = "device-lifecycle-capture-check"

FUSES = ("fuses-before.txt", "fuses-after.txt")
NONCE_FILE, ARGS_FILE, BUNDLE_FILE = "d3-nonce.hex", "d3-args.txt", "d3-bundle.json"
NAMED = (NONCE_FILE, ARGS_FILE, BUNDLE_FILE, "d3-ek.tss") + FUSES

FORMAT = "trusted-imx95/endorse-evidence"
VERSION = 1
BINDING = "session"
TOP_KEYS = {"format", "version", "ele_attestation", "ftpm_ek", "binding"}
ELE_KEYS = {"response_version", "signed", "signature", "verifier_nonce"}
EK_KEYS = {"public", "template"}
ARG_KEYS = ("response_version", "ek_handle", "ek_template")

NONCE_LEN = 16  # bytes, response versions 2 and 3 (RM00284 Rev. 4.5, §3.12)
SIG_LEN = 96
SIGNED_MAX = 512  # ELE_ATTEST_INFO_MAX of the client
RESPONSE_VERSIONS = (2, 3)
EK_TYPES = {b"\x00\x01": "RSA", b"\x00\x23": "ECC"}
B64URL = re.compile(r"[A-Za-z0-9_-]*")
HANDLE = re.compile(r"0x81[0-9a-fA-F]{6}")  # the persistent range the collector accepts
TEMPLATE = re.compile(r"[A-Za-z0-9._-]{1,64}")


class UsageError(Exception):
    pass


class Failed(Exception):
    pass


def read_bytes(capture, name):
    try:
        return (capture / name).read_bytes()
    except OSError as err:
        raise Failed(f"{name}: {err.strerror or err}") from err


def text_lines(capture, name):
    try:
        text = read_bytes(capture, name).decode("utf-8")
    except UnicodeDecodeError as err:
        raise Failed(f"{name}: not UTF-8 text") from err
    return [line.strip() for line in text.splitlines() if line.strip()]


def present(capture, name):
    return (capture / name).is_file() and not (capture / name).is_symlink()


def unique_keys(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError(f"key {key!r} appears twice")
        out[key] = value
    return out


def b64(value, field):
    """Strict unpadded base64url, as evidence-bundle.md gives the byte fields."""
    if not isinstance(value, str) or not B64URL.fullmatch(value) or len(value) % 4 == 1:
        raise Failed(f"{field} is not unpadded base64url")
    data = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    if base64.urlsafe_b64encode(data).decode("ascii").rstrip("=") != value:
        raise Failed(f"{field} is not canonical unpadded base64url")
    return data


# load_bundle, judge_bundle and judge_nonce take bytes and the name to report them by:
# scripts/manifest-evidence-capture-check.py loads this file and applies the same
# rules to the bundle of its own capture, which it reads itself.
def load_bundle(data, bundle_file=BUNDLE_FILE):
    try:
        bundle = json.loads(data.decode("utf-8"), object_pairs_hook=unique_keys)
    except (UnicodeDecodeError, ValueError) as err:
        raise Failed(f"{bundle_file} is not a JSON object: {err}") from err
    if not isinstance(bundle, dict):
        raise Failed(f"{bundle_file} is not a JSON object")
    return bundle


def load_args(capture):
    args = {}
    for line in text_lines(capture, "d3-args.txt"):
        key, sep, value = line.partition("=")
        if not sep or key not in ARG_KEYS:
            raise Failed(f"d3-args.txt: {line!r} is not a response_version=, ek_handle= or ek_template= line")
        if key in args:
            raise Failed(f"d3-args.txt: {key} appears twice")
        args[key] = value
    missing = [k for k in ARG_KEYS if k not in args]
    if missing:
        raise Failed("d3-args.txt: no " + ", ".join(missing))
    return args


def section(bundle, key, keys):
    part = bundle.get(key)
    if not isinstance(part, dict):
        raise Failed(f"{key} is not an object")
    if set(part) != keys:
        raise Failed(f"{key} keys {sorted(part)}, expected {sorted(keys)}")
    return part


def check_files(capture):
    entries = sorted(os.listdir(capture))
    parts = []
    unnamed = [e for e in entries if e not in NAMED]
    if unnamed:
        parts.append("not named by the procedure: " + ", ".join(unnamed))
    not_files = [e for e in entries if e in NAMED and not present(capture, e)]
    if not_files:
        parts.append("not a regular file: " + ", ".join(not_files))
    missing = [n for n in NAMED if n not in entries]
    if missing:
        parts.append("missing: " + ", ".join(missing))
    if parts:
        raise Failed("; ".join(parts))
    return "the files of D3 and the two fuse readings, no other"


def judge_bundle(data, bundle_file, passed_version=None):
    """The bundle's own rules. passed_version, if given, returns the version d3-args.txt passed."""
    bundle = load_bundle(data, bundle_file)
    if set(bundle) != TOP_KEYS:
        raise Failed(f"keys {sorted(bundle)}, expected {sorted(TOP_KEYS)}")
    if bundle["format"] != FORMAT:
        raise Failed(f"format {json.dumps(bundle['format'])}, expected {json.dumps(FORMAT)}")
    if type(bundle["version"]) is not int or bundle["version"] != VERSION:
        raise Failed(f"version {json.dumps(bundle['version'])}, expected the integer {VERSION}")
    if bundle["binding"] != BINDING:
        raise Failed(f"binding {json.dumps(bundle['binding'])}, expected {json.dumps(BINDING)}")
    ele = section(bundle, "ele_attestation", ELE_KEYS)
    section(bundle, "ftpm_ek", EK_KEYS)
    version = ele["response_version"]
    if type(version) is not int or version not in RESPONSE_VERSIONS:
        raise Failed(f"response version {json.dumps(version)}, expected the integer 2 or 3")
    if passed_version:
        passed = passed_version()
        if passed != str(version):
            raise Failed(f"response version {version}, d3-args.txt passed {passed!r}")
    sig = b64(ele["signature"], "ele_attestation.signature")
    if len(sig) != SIG_LEN:
        raise Failed(f"the signature is {len(sig)} bytes, not {SIG_LEN}")
    signed = b64(ele["signed"], "ele_attestation.signed")
    if not signed or len(signed) > SIGNED_MAX:
        raise Failed(f"the signed region is {len(signed)} bytes, not 1 to {SIGNED_MAX}")
    return (f"the keys, format, version and binding of evidence-bundle.md; response version {version}, "
            f"a {len(signed)}-byte signed region, a {SIG_LEN}-byte signature (not verified here)")


def check_bundle(capture):
    return judge_bundle(read_bytes(capture, BUNDLE_FILE), BUNDLE_FILE,
                        lambda: load_args(capture)["response_version"])


def judge_nonce(nonce, nonce_file, data, bundle_file):
    """The bundle in data carries the nonce, and its signed region holds it once."""
    ele = load_bundle(data, bundle_file).get("ele_attestation")
    if not isinstance(ele, dict):
        raise Failed("the bundle has no ele_attestation object")
    carried = b64(ele.get("verifier_nonce"), "ele_attestation.verifier_nonce")
    if carried != nonce:
        raise Failed(f"verifier_nonce is not the nonce of {nonce_file}")
    signed = b64(ele.get("signed"), "ele_attestation.signed")
    count, start = 0, 0
    while True:
        at = signed.find(nonce, start)
        if at < 0:
            break
        count, start = count + 1, at + 1
    if count != 1:
        raise Failed(f"the nonce occurs {count} times in the signed region, not once")
    return f"{len(nonce)} bytes, the nonce of {nonce_file}, once in the signed region"


def check_nonce(capture):
    lines = text_lines(capture, NONCE_FILE)
    if len(lines) != 1 or not re.fullmatch(r"[0-9a-fA-F]+", lines[0]) or len(lines[0]) % 2:
        raise Failed(f"{NONCE_FILE}: not one line of hex")
    nonce = bytes.fromhex(lines[0])
    if len(nonce) != NONCE_LEN:
        raise Failed(f"{NONCE_FILE}: {len(nonce)} bytes, not {NONCE_LEN}")
    return judge_nonce(nonce, NONCE_FILE, read_bytes(capture, BUNDLE_FILE), BUNDLE_FILE)


def check_ek(capture):
    ek = load_bundle(read_bytes(capture, BUNDLE_FILE)).get("ftpm_ek")
    if not isinstance(ek, dict):
        raise Failed("the bundle has no ftpm_ek object")
    public = b64(ek.get("public"), "ftpm_ek.public")
    if public != read_bytes(capture, "d3-ek.tss"):
        raise Failed("ftpm_ek.public is not the EK of d3-ek.tss")
    if len(public) < 4 or int.from_bytes(public[:2], "big") != len(public) - 2:
        raise Failed("ftpm_ek.public is not a TPM2B_PUBLIC: its size field is not the remaining length")
    kind = EK_TYPES.get(public[2:4])
    if kind is None:
        raise Failed(f"ftpm_ek.public type 0x{public[2:4].hex()}, not RSA (0x0001) or ECC (0x0023)")
    args = load_args(capture)
    if not HANDLE.fullmatch(args["ek_handle"]):
        raise Failed(f"d3-args.txt: ek_handle {args['ek_handle']!r} is not a persistent handle 0x81000000 to 0x81FFFFFF")
    if not TEMPLATE.fullmatch(args["ek_template"]):
        raise Failed(f"d3-args.txt: ek_template {args['ek_template']!r} is not one the collector takes")
    if ek.get("template") != args["ek_template"]:
        raise Failed(f"ftpm_ek.template {json.dumps(ek.get('template'))}, d3-args.txt passed {args['ek_template']!r}")
    return (f"an {kind} TPM2B_PUBLIC equal to d3-ek.tss; handle {args['ek_handle']} and template "
            f"{args['ek_template']} as d3-args.txt passed them")


def fuse_reading(capture, name):
    if not present(capture, name):
        raise Failed(f"{name}: missing or not a regular file")
    data = read_bytes(capture, name)
    if not data:
        raise Failed(f"{name}: empty")
    if not data.isascii():
        raise Failed(f"{name}: not ASCII text")
    if not data.endswith(b"\n"):
        raise Failed(f"{name}: the last line has no newline")
    return data


def check_fuses(capture):
    """The two readings are byte-equal. No fuse layout is parsed and no value printed."""
    before, after = (fuse_reading(capture, name) for name in FUSES)
    if before != after:
        pairs = enumerate(itertools.zip_longest(before.split(b"\n"), after.split(b"\n")), 1)
        line = next(n for n, (old, new) in pairs if old != new)
        raise Failed(f"{FUSES[1]} differs from {FUSES[0]} at line {line}")
    lines = before.count(b"\n")
    return f"{FUSES[0]} and {FUSES[1]} are equal, {lines} lines (not parsed)"


def parse_args(argv):
    args = list(argv[1:])
    if len(args) != 1 or args[0].startswith("-"):
        raise UsageError("one capture directory expected")
    return Path(args[0])


def main(argv):
    try:
        capture = parse_args(argv)
    except UsageError as err:
        print(f"{PROG}: {err}", file=sys.stderr)
        print(f"usage: {PROG} CAPTURE_DIR", file=sys.stderr)
        return 2
    if not capture.is_dir():
        print(f"{PROG}: {os.fsdecode(capture)} is not a directory", file=sys.stderr)
        return 2
    checks = (
        ("files", check_files),
        ("bundle", check_bundle),
        ("nonce", check_nonce),
        ("ek", check_ek),
        ("fuses-unchanged", check_fuses),
    )
    ok = True
    for name, fn in checks:
        try:
            status, detail = "PASS", fn(capture)
        except Failed as err:
            status, detail = "FAIL", str(err)
        except Exception as err:
            # Fail closed with a line: no traceback, and nothing of the file's content.
            status, detail = "FAIL", f"unexpected {type(err).__name__}"
        ok = ok and status == "PASS"
        print(f"{status} {name}: {detail}")
    print(f"SUMMARY {PROG}: {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
