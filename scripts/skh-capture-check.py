#!/usr/bin/env python3
"""Check a capture of the secure-key-handling board steps, on the host.

Usage: skh-capture-check.py [--rule FILE] CAPTURE_DIR

CAPTURE_DIR holds the files that the board steps of
docs/secure-key-handling/board-validation.md write: B1 and B2 always, B3, B4,
K1 and K2 only when they were run. No enclave is needed: the check reads the
files only, and runs openssl on the host for K1.
Each check prints one line, PASS, FAIL, SKIP or UNKNOWN; the exit status is 0
when no check is FAIL or UNKNOWN, 1 otherwise, and 2 on a usage error.

The enclave node's name, owner, group and mode are read from the image's access
rule (platform-image/recipes-security/enclave-access/), never restated here.
The attestation is judged by the key-free checks of
docs/device-lifecycle/evidence-bundle.md, "Checks a verifier makes"; the
attestation signature itself is not verified. The K1 signature is: an ECDSA
P-384 signature with SHA-384 over k1-msg.bin, checked with `openssl dgst
-sha384 -verify` against the public key the enclave returned (RM00284 Rev. 4.5,
sections 3.4 and 3.21); a host without openssl fails K1, it does not skip it.
Each client trace is passed through scripts/skh-policy-check.py.

B4 and K1 stay blocked even when their files pass every content check: they
were to run only after B3 showed no counter split configured, and no B3 result
can show that (NO_UNCONFIGURED_REPLY). Their checks still run in full, then
fail as blocked, until the owner decides what evidence stands in for B3.
Each capture file is checked by lstat and read once, bounded; the bytes of
that one read serve every check, and a file whose identity changes between
the first lstat and the read, or between checks, is refused.
"""

import base64
import errno
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

PROG = "skh-capture-check"
ROOT = Path(__file__).resolve().parent.parent
RULE = ROOT / "platform-image/recipes-security/enclave-access/files/90-enclave-access.rules"
POLICY_CHECK = ROOT / "scripts/skh-policy-check.py"

# Every file the procedure names, by step. B1 and B2 are required; B3, B4, K1
# and K2 are run only with the owner's answer, and each is all or nothing.
REQUIRED = (
    "b1-node.txt",
    "b1-unit.txt",
    "b2-challenge.hex",
    "b2-response-version.txt",
    "b2-info.bin",
    "b2-sig.bin",
    "b2-trace.jsonl",
)
OPTIONAL_STEPS = {
    "B3": ("b3-split.txt",),
    "B4": ("b4-sig.bin", "b4-trace.jsonl"),
    "K1": ("k1-sig.bin", "k1-pub.bin", "k1-msg.bin", "k1-trace.jsonl"),
    "K2": ("k2-trace.jsonl",),
}
NAMED = REQUIRED + tuple(name for names in OPTIONAL_STEPS.values() for name in names)

CHALLENGE_LEN = 16  # bytes, attestation API versions 2 and 3 (RM00284 Rev. 4.5, §3.12)
ATTEST_SIG_LEN = 96
ATTEST_INFO_MAX = 512  # ELE_ATTEST_INFO_MAX of the client
RESPONSE_VERSIONS = ("2", "3")
SIGN_LEN = 64  # P-256 r||s, the size the backend accepts
P384_LEN = 48  # bytes per coordinate and per signature half (RM00284 Rev. 4.5, §3.4, §3.21)
K1_SIG_LEN = 2 * P384_LEN  # r||s
K1_PUB_LEN = 2 * P384_LEN  # X||Y
# SubjectPublicKeyInfo of an uncompressed P-384 point, up to the 0x04 of the
# point: id-ecPublicKey with the named curve secp384r1 (RFC 5480).
P384_SPKI_PREFIX = bytes.fromhex("3076301006072a8648ce3d020106052b81040022036200") + b"\x04"
UNSUPPORTED_EXIT = 4  # an unlisted key parameter, refused before any HSM call
# The most bytes ele_client signs (ELE_MSG_MAX of ele_cli_args.h): a larger
# message is refused before any enclave call, so K1 never verifies one.
ELE_MSG_MAX = 65536
# The most bytes read of any other B4, K1 or K2 file: each is a few lines or
# under a hundred bytes.
SNAPSHOT_MAX = 1 << 20
# The most bytes read of b3-split.txt: one counter_split=<a>:<b> line.
B3_MAX = 256
# The records of one successful probe run (ele_client_cli.c, trace_probe):
# generate the volatile key, sign, recover its public key, once each and in
# that order. A failed step ends the run, so a retry is a second run.
PROBE_OPS = ("key_generate", "sign", "pub_key_recovery")
# Why no capture can show that no counter split is configured: the pinned
# library's hsm_dev_mono_counter.h says the all-zero query fails when no split
# is configured, so no success reply reports one, and a zero enclave
# allocation in a reply that succeeded does not show the partition
# unconfigured. B4 and K1 wait for an owner decision on what may stand in.
NO_UNCONFIGURED_REPLY = ("no B3 result shows that no counter split is configured: the all-zero query fails "
                         "when none is (hsm_dev_mono_counter.h of the pinned library), and a zero enclave "
                         "allocation does not show the partition unconfigured")
UNIT_STATE = {"LoadState": "loaded", "ActiveState": "active", "SubState": "running"}
LS_LINE = re.compile(r"([a-zA-Z-])([rwxsStT-]{9})([.+@]?)")
RULE_KEY = re.compile(r'([A-Z]+)(==|\+=|=)"([^"]*)"')
SPLIT_LINE = re.compile(r"counter_split=([0-9]+:[0-9]+)")

# Per run of main: the (st_dev, st_ino, st_size, st_mtime_ns, st_ctime_ns) of
# each input as regular_inputs first saw it, and the one snapshot of each
# input read_snapshot took, keyed by (capture, name).
IDENTITY = {}
SNAPSHOTS = {}


class UsageError(Exception):
    pass


class Failed(Exception):
    pass


class Unknown(Exception):
    pass


class Skipped(Exception):
    pass


def read_bytes(capture, name):
    path = capture / name
    try:
        return path.read_bytes()
    except OSError as err:
        raise Failed(f"{name}: {err.strerror or err}") from err


def text_lines(capture, name):
    return decode_lines(name, read_bytes(capture, name))


def decode_lines(name, data):
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as err:
        raise Failed(f"{name}: not UTF-8 text") from err
    return [line for line in text.splitlines() if line.strip()]


def present(capture, name):
    return (capture / name).is_file() and not (capture / name).is_symlink()


def check_files(capture):
    entries = sorted(os.listdir(capture))
    unnamed = [e for e in entries if e not in NAMED]
    not_files = [e for e in entries if e in NAMED and not present(capture, e)]
    missing = [n for n in REQUIRED if n not in entries]
    partial = []
    for step, names in OPTIONAL_STEPS.items():
        have = [n for n in names if n in entries]
        if have and len(have) != len(names):
            partial.append(f"{step} ({', '.join(n for n in names if n not in entries)} missing)")
    parts = []
    if unnamed:
        parts.append("not named by the procedure: " + ", ".join(unnamed))
    if not_files:
        parts.append("not a regular file: " + ", ".join(not_files))
    if missing:
        parts.append("missing: " + ", ".join(missing))
    if partial:
        parts.append("step captured in part: " + ", ".join(partial))
    if parts:
        raise Failed("; ".join(parts))
    steps = ["B1", "B2"] + [s for s, names in OPTIONAL_STEPS.items() if names[0] in entries]
    return "the files of " + ", ".join(steps) + " and no other"


def read_rule(rule):
    """KERNEL, OWNER, GROUP and MODE of the access rule's one line."""
    try:
        text = rule.read_text(encoding="utf-8")
    except OSError as err:
        raise Unknown(f"access rule {rule}: {err.strerror or err}") from err
    found = None
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        keys = {k: v for k, op, v in RULE_KEY.findall(line) if k in ("KERNEL", "OWNER", "GROUP", "MODE")}
        if "KERNEL" in keys:
            if found is not None:
                raise Unknown(f"access rule {rule.name}: more than one KERNEL line")
            found = keys
    if found is None or set(found) != {"KERNEL", "OWNER", "GROUP", "MODE"}:
        raise Unknown(f"access rule {rule.name}: no line sets KERNEL, OWNER, GROUP and MODE")
    if not re.fullmatch(r"0?[0-7]{3}", found["MODE"]):
        raise Unknown(f"access rule {rule.name}: MODE {found['MODE']} is not octal")
    return found


def mode_string(octal):
    bits = int(octal, 8)
    out = ""
    for shift in (6, 3, 0):
        part = (bits >> shift) & 7
        out += ("r" if part & 4 else "-") + ("w" if part & 2 else "-") + ("x" if part & 1 else "-")
    return out


def rule_label(rule):
    """The rule's path as the evidence names it: relative to the repository when it is in it."""
    try:
        return str(rule.resolve().relative_to(ROOT.resolve()))
    except ValueError:
        return str(rule)


def check_node(capture, rule):
    want = read_rule(rule)
    lines = text_lines(capture, "b1-node.txt")
    if len(lines) != 1:
        raise Failed(f"b1-node.txt: {len(lines)} lines, one ls -l line expected")
    fields = lines[0].split()
    m = LS_LINE.fullmatch(fields[0]) if fields else None
    if m is None or len(fields) < 5:
        raise Failed("b1-node.txt: not an ls -l line")
    node = "/dev/" + want["KERNEL"]
    faults = []
    if fields[-1] != node:
        faults.append(f"names {fields[-1]}, the access rule names {node}")
    if m.group(1) != "c":
        faults.append("not a character device")
    if m.group(2) != mode_string(want["MODE"]):
        faults.append(f"mode {m.group(2)}, the access rule sets {mode_string(want['MODE'])}")
    if m.group(3) == "+":
        faults.append("an access control list widens the mode")
    if fields[2] != want["OWNER"]:
        faults.append(f"owner {fields[2]}, the access rule sets {want['OWNER']}")
    if fields[3] != want["GROUP"]:
        faults.append(f"group {fields[3]}, the access rule sets {want['GROUP']}")
    judged = f"judged against the access rule {rule_label(rule)}"
    if faults:
        raise Failed(f"{node}: " + "; ".join(faults) + f"; {judged}")
    return f"{node} is a character device, {want['OWNER']}:{want['GROUP']} mode {want['MODE']}; {judged}"


def check_unit(capture):
    props = {}
    for line in text_lines(capture, "b1-unit.txt"):
        key, sep, value = line.partition("=")
        if not sep:
            raise Failed(f"b1-unit.txt: {line!r} is not a systemctl show line")
        if key in props:
            raise Failed(f"b1-unit.txt: {key} appears twice")
        props[key] = value
    unit = props.get("Id", "")
    if not unit.endswith(".service"):
        raise Failed("b1-unit.txt: no Id of a service unit")
    wrong = [f"{k}={props.get(k, '(absent)')}" for k, v in UNIT_STATE.items() if props.get(k) != v]
    if wrong:
        raise Failed(f"{unit}: " + ", ".join(wrong))
    return f"{unit} is loaded, active and running"


def check_attestation(capture):
    hex_lines = text_lines(capture, "b2-challenge.hex")
    if len(hex_lines) != 1 or not re.fullmatch(r"[0-9a-fA-F]+", hex_lines[0].strip()):
        raise Failed("b2-challenge.hex: not one line of hex")
    challenge = bytes.fromhex(hex_lines[0].strip()) if len(hex_lines[0].strip()) % 2 == 0 else b""
    if len(challenge) != CHALLENGE_LEN:
        raise Failed(f"the challenge is not {CHALLENGE_LEN} bytes")
    version = text_lines(capture, "b2-response-version.txt")
    if len(version) != 1 or version[0].strip() not in RESPONSE_VERSIONS:
        raise Failed("the response version is not 2 or 3")
    sig = read_bytes(capture, "b2-sig.bin")
    if len(sig) != ATTEST_SIG_LEN:
        raise Failed(f"the signature is {len(sig)} bytes, not {ATTEST_SIG_LEN}")
    info = read_bytes(capture, "b2-info.bin")
    if not info or len(info) > ATTEST_INFO_MAX:
        raise Failed(f"the signed region is {len(info)} bytes, not 1 to {ATTEST_INFO_MAX}")
    count, start = 0, 0
    while True:
        at = info.find(challenge, start)
        if at < 0:
            break
        count, start = count + 1, at + 1
    if count != 1:
        raise Failed(f"the challenge occurs {count} times in the signed region, not once")
    return (f"version {version[0].strip()}, a {len(info)}-byte signed region holding the challenge once, "
            f"a {ATTEST_SIG_LEN}-byte signature (not verified here)")


def trace_records(name, data):
    """The JSON objects of a trace snapshot, one per line; other lines are
    skipped (skh-policy-check.py refuses them)."""
    import json

    records = []
    for line in decode_lines(name, data):
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if isinstance(rec, dict):
            records.append(rec)
    return records


def probe_records(name, records):
    """The key_id of one probe run of ele_client_bv that succeeded to its end.
    The probe writes exactly a key_generate, a sign and a pub_key_recovery
    record, once each and in that order, and stops at its first failure, so a
    failed record, a repeat, a missing step or another order is a trace it
    cannot write. Each record exits the JSON integer 0 and names the same
    integer key_id; a step whose output write failed records that exit. The
    generate keeps the key in RAM: claimed not-committed, no flag requested or
    acknowledged, no warning, no counter split."""
    import json

    ops = tuple(rec.get("op") for rec in records)
    if ops != PROBE_OPS:
        raise Failed(f"{name}: records " + (", ".join(json.dumps(op) for op in ops) or "none")
                     + "; one probe run writes exactly " + ", ".join(PROBE_OPS)
                     + ", once each and in that order")
    ids = set()
    for rec in records:
        op = rec["op"]
        code = rec.get("exit")
        if type(code) is not int or code != 0:
            raise Failed(f"{name}: the {op} record exit {json.dumps(code)}, expected the integer 0 "
                         "(a probe run that failed proves nothing)")
        if type(rec.get("key_id")) is not int:
            raise Failed(f"{name}: the {op} record key_id {json.dumps(rec.get('key_id'))}, "
                         "expected an integer")
        ids.add(rec["key_id"])
    if len(ids) != 1:
        raise Failed(f"{name}: the records name keys " + ", ".join(str(i) for i in sorted(ids))
                     + "; one probe run uses one key")
    gen, faults = records[0], []
    if gen.get("claimed") != "not-committed":
        faults.append(f"claimed {json.dumps(gen.get('claimed'))}, expected \"not-committed\" "
                      "(the probe's key stays in RAM)")
    for field in ("request_flags", "ack_flags", "warnings"):
        if field not in gen:
            faults.append(f"no {field}, expected the explicit empty list")
        elif type(gen[field]) is not list or gen[field] != []:
            faults.append(f"{field} {json.dumps(gen[field])}, expected []")
    if gen.get("counter_split", None) is not False:
        faults.append(f"counter_split {json.dumps(gen.get('counter_split'))}, expected false")
    if faults:
        raise Failed(f"{name}: the key_generate record has " + "; ".join(faults))
    return ids.pop()


def policy_check(name, data, op, want=0):
    """Pass the trace snapshot `data` through skh-policy-check.py on its
    standard input, never the path, so the policy and the checks after it
    judge the same bytes; require an `op` record whose exit is the JSON
    integer `want`; an exit-4 record must send no flag."""
    import json

    proc = subprocess.run([sys.executable, "-I", str(POLICY_CHECK), "/dev/stdin"], input=data,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    out = proc.stdout.decode("utf-8", "replace").strip().splitlines()
    if proc.returncode != 0:
        raise Failed(f"{name}: skh-policy-check exit {proc.returncode}: " + (out[-1] if out else "no output"))
    found = False
    for rec in trace_records(name, data):
        if rec.get("op") != op:
            continue
        if "exit" not in rec:
            raise Failed(f"{name}: {op} record has no exit, expected the integer {want}")
        code = rec["exit"]
        # A JSON integer only: bool is a subclass of int, and 0.0 == 0.
        if type(code) is not int:
            raise Failed(f"{name}: {op} record exit {json.dumps(code)} is a "
                         f"{type(code).__name__}, expected the integer {want}")
        if code != want:
            continue
        if want == UNSUPPORTED_EXIT and rec.get("request_flags", []) != []:
            raise Failed(f"{name}: {op} record exit {want} sent flags {json.dumps(rec['request_flags'])}, "
                         "expected none")
        found = True
    if not found:
        raise Failed(f"{name}: no {op} record that exited {want}")
    return f"{name} keeps the row and records {op}"


def check_trace(capture):
    details = [policy_check("b2-trace.jsonl", read_bytes(capture, "b2-trace.jsonl"), "attest")]
    if captured(capture, OPTIONAL_STEPS["B4"]):
        regular_inputs(capture, "B4 not judged", OPTIONAL_STEPS["B4"])
        trace = read_snapshot(capture, "b4-trace.jsonl")
        details.append(policy_check("b4-trace.jsonl", trace, "sign"))
        key_id = probe_records("b4-trace.jsonl", trace_records("b4-trace.jsonl", trace))
        details.append(f"b4-trace.jsonl holds one successful probe run of key {key_id}")
    return "; ".join(details)


def split_reading(capture):
    """The <a>:<b> of b3-split.txt, from its one bounded snapshot: B3, B4 and
    K1 judge the same bytes, read once."""
    regular_inputs(capture, "B3 not judged", OPTIONAL_STEPS["B3"])
    data = read_snapshot(capture, "b3-split.txt", B3_MAX, ", one counter_split line")
    lines = [line.strip() for line in decode_lines("b3-split.txt", data)]
    if len(lines) != 1:
        raise Failed(f"b3-split.txt: {len(lines)} lines, one expected")
    if lines[0] == "counter_split=unconfigured":
        raise Failed("b3-split.txt reads counter_split=unconfigured, which no B3 reply shows: " + NO_UNCONFIGURED_REPLY)
    m = SPLIT_LINE.fullmatch(lines[0])
    if m is None:
        raise Failed("b3-split.txt: not counter_split=<n>:<n>")
    return m.group(1)


def check_split(capture):
    if not captured(capture, OPTIONAL_STEPS["B3"]):
        raise Skipped("B3 not captured (owner question Q5)")
    return f"read as {split_reading(capture)} (recorded; the split is provisioning's to judge)"


def probe_gate(capture, step):
    """B4 and K1 stay blocked: they were to run only after B3 showed no split
    configured, and no B3 result can show that (NO_UNCONFIGURED_REPLY). A
    B3 reading of a configured split contradicts the probe's own record."""
    if not captured(capture, OPTIONAL_STEPS["B3"]):
        why = "b3-split.txt not captured"
    else:
        try:
            split = split_reading(capture)
        except Failed as err:
            why = f"b3-split.txt not usable ({err})"
        else:
            raise Failed(f"{step}: B3 read the configured split {split}, and the probe's key_generate record "
                         "reports counter_split false: the evidence disagrees, and a probe runs only where no "
                         "split is configured")
    raise Failed(f"{step} blocked: {why}; {NO_UNCONFIGURED_REPLY}; {step} waits for an owner decision")


def check_signature(capture):
    names = OPTIONAL_STEPS["B4"]
    if not captured(capture, names):
        raise Skipped("B4 not captured (owner question Q6)")
    regular_inputs(capture, "B4 not judged", names)
    sig = read_snapshot(capture, "b4-sig.bin")
    if len(sig) != SIGN_LEN:
        raise Failed(f"b4-sig.bin is {len(sig)} bytes, not {SIGN_LEN}")
    # The signature counts only from a probe run that succeeded to its end:
    # a run whose write or close failed records that exit.
    trace = read_snapshot(capture, "b4-trace.jsonl")
    probe_records("b4-trace.jsonl", trace_records("b4-trace.jsonl", trace))
    probe_gate(capture, "B4")


def der_integer(value):
    """A DER INTEGER of an unsigned big-endian value."""
    value = value.lstrip(b"\x00") or b"\x00"
    if value[0] & 0x80:
        value = b"\x00" + value
    return b"\x02" + bytes([len(value)]) + value


def ecdsa_der(sig):
    """r||s as the DER SEQUENCE of two INTEGERs that openssl reads."""
    half = len(sig) // 2
    body = der_integer(sig[:half]) + der_integer(sig[half:])
    return b"\x30" + bytes([len(body)]) + body  # at most 102 bytes: short form


def p384_pem(xy):
    """X||Y as a PEM SubjectPublicKeyInfo of the uncompressed P-384 point."""
    b64 = base64.b64encode(P384_SPKI_PREFIX + xy).decode("ascii")
    lines = [b64[i:i + 64] for i in range(0, len(b64), 64)]
    return ("-----BEGIN PUBLIC KEY-----\n" + "\n".join(lines) + "\n-----END PUBLIC KEY-----\n").encode("ascii")


def openssl_verify(sig, xy, msg):
    """Verify r||s over msg as ECDSA P-384 with SHA-384; the converted files
    live in a temporary directory only."""
    openssl = shutil.which("openssl")
    if openssl is None:
        raise Failed("openssl not found on this host: K1 needs it to verify the signature")
    # TMPDIR as given, with no fall back to another directory: an unusable
    # TMPDIR fails K1 here, and the other checks and the summary still run.
    tmpdir = os.environ.get("TMPDIR") or None
    try:
        with tempfile.TemporaryDirectory(prefix="skh-k1-", dir=tmpdir) as tmp:
            files = {"pub.pem": p384_pem(xy), "sig.der": ecdsa_der(sig), "msg.bin": msg}
            for fname, data in files.items():
                with open(os.path.join(tmp, fname), "wb") as fh:
                    fh.write(data)
            try:
                proc = subprocess.run(
                    [openssl, "dgst", "-sha384", "-verify", os.path.join(tmp, "pub.pem"),
                     "-signature", os.path.join(tmp, "sig.der"), os.path.join(tmp, "msg.bin")],
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
            except OSError as err:
                raise Failed(f"openssl did not run: {err.strerror or err}") from err
    except OSError as err:
        raise Failed(f"the temporary files for openssl could not be written: {err.strerror or err}") from err
    out = proc.stdout.decode("utf-8", "replace").strip().splitlines()
    if proc.returncode != 0:
        raise Failed(f"k1-sig.bin does not verify over k1-msg.bin as ECDSA P-384 with SHA-384: "
                     f"openssl exit {proc.returncode}: " + (out[0] if out else "no output"))


def captured(capture, names):
    """True when any file of a step exists, whatever its type."""
    return any(os.path.lexists(capture / name) for name in names)


def file_identity(st):
    """What names one version of a file: a replacement by another regular
    file, or a write to this one, changes at least one of these."""
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)


def regular_inputs(capture, what, names):
    """Refuse a step before any of its inputs is opened unless each is a
    regular file and not a symbolic link: lstat opens nothing, so a FIFO or a
    device in the capture cannot block the checker. The first lstat of each
    file records its identity (IDENTITY); a later lstat, or the fstat of the
    one read, that finds another file or another version fails."""
    faults = []
    for name in names:
        try:
            st = os.lstat(capture / name)
        except FileNotFoundError:
            faults.append(f"{name} missing")
            continue
        except OSError as err:
            faults.append(f"{name}: {err.strerror or err}")
            continue
        if not stat.S_ISREG(st.st_mode):
            faults.append(f"{name} is not a regular file")
            continue
        seen = IDENTITY.setdefault((capture, name), file_identity(st))
        if seen != file_identity(st):
            faults.append(f"{name} was replaced or changed after the first check")
    if faults:
        raise Failed(f"{what}, nothing opened: " + "; ".join(faults))


def read_snapshot(capture, name, limit=SNAPSHOT_MAX, why=""):
    """The one read of a B3, B4, K1 or K2 file, after regular_inputs: opened
    with O_NOFOLLOW and O_NONBLOCK and judged by fstat on that descriptor, so
    an entry replaced by a symbolic link, a FIFO or another regular file after
    the lstat is refused, never followed and never waited on. At most `limit`
    bytes are read; a longer file fails. The result, bytes or the failure, is
    kept (SNAPSHOTS): every check that needs the file judges these bytes, and
    no check opens the path again."""
    key = (capture, name)
    if key not in SNAPSHOTS:
        try:
            SNAPSHOTS[key] = read_once(capture, name, limit, why)
        except Failed as err:
            SNAPSHOTS[key] = err
    got = SNAPSHOTS[key]
    if isinstance(got, Failed):
        raise Failed(str(got))
    return got


def read_once(capture, name, limit, why):
    flags = (os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
             | getattr(os, "O_CLOEXEC", 0) | getattr(os, "O_NOCTTY", 0))
    try:
        fd = os.open(capture / name, flags)
    except OSError as err:
        if err.errno == errno.ELOOP:
            raise Failed(f"{name} is not a regular file when opened (a symbolic link); not read") from err
        raise Failed(f"{name}: {err.strerror or err}") from err
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise Failed(f"{name} is not a regular file when opened; not read")
        seen = IDENTITY.get((capture, name))
        if seen is None or seen != file_identity(st):
            raise Failed(f"{name} when opened is not the file the first check found (replaced or "
                         "changed); not read")
        chunks, total = [], 0
        while True:
            chunk = os.read(fd, min(1 << 16, limit + 1 - total))
            if not chunk:
                if file_identity(os.fstat(fd)) != seen:
                    raise Failed(f"{name} changed while it was read; not judged")
                return b"".join(chunks)
            chunks.append(chunk)
            total += len(chunk)
            if total > limit:
                raise Failed(f"{name} is larger than {limit} bytes{why}")
    except OSError as err:
        raise Failed(f"{name}: {err.strerror or err}") from err
    finally:
        os.close(fd)


def check_k1(capture):
    names = OPTIONAL_STEPS["K1"]
    if not captured(capture, names):
        raise Skipped("K1 not captured (physical board; owner question Q6)")
    regular_inputs(capture, "K1 not judged", names)
    sig = read_snapshot(capture, "k1-sig.bin")
    if len(sig) != K1_SIG_LEN:
        raise Failed(f"k1-sig.bin is {len(sig)} bytes, not {K1_SIG_LEN}")
    xy = read_snapshot(capture, "k1-pub.bin")
    if len(xy) != K1_PUB_LEN:
        raise Failed(f"k1-pub.bin is {len(xy)} bytes, not {K1_PUB_LEN}")
    msg = read_snapshot(capture, "k1-msg.bin", ELE_MSG_MAX,
                        ", the most ele_client signs (ELE_MSG_MAX); not verified")
    trace = read_snapshot(capture, "k1-trace.jsonl")
    policy_check("k1-trace.jsonl", trace, "sign")
    policy_check("k1-trace.jsonl", trace, "pub_key_recovery")
    probe_records("k1-trace.jsonl", trace_records("k1-trace.jsonl", trace))
    openssl_verify(sig, xy, msg)
    # Every content check passed; K1 still waits for B3 evidence that no
    # result can give.
    probe_gate(capture, "K1")


def check_k2(capture):
    """The client's trace of the refused generate (ele_trace.c): one
    key_generate record, exit 4, no flag sent or acknowledged, no key
    returned, not committed."""
    import json

    names = OPTIONAL_STEPS["K2"]
    if not captured(capture, names):
        raise Skipped("K2 not captured (physical board)")
    regular_inputs(capture, "K2 not judged", names)
    trace = read_snapshot(capture, "k2-trace.jsonl")
    detail = policy_check("k2-trace.jsonl", trace, "key_generate", want=UNSUPPORTED_EXIT)
    # The refusal reaches no enclave call: any other record is a request
    # that went further.
    records = trace_records("k2-trace.jsonl", trace)
    if len(records) != 1:
        raise Failed(f"k2-trace.jsonl: {len(records)} operation records, expected only the one "
                     f"key_generate refused with exit {UNSUPPORTED_EXIT}")
    rec = records[0]
    faults = []
    for field in ("request_flags", "ack_flags"):
        if field not in rec:
            faults.append(f"no {field}, expected the explicit empty list")
        elif rec[field] != []:
            faults.append(f"{field} {json.dumps(rec[field])}, expected []")
    # Both come from the enclave's acknowledgement (ele_trace.c), which the
    # exit-4 refusal never receives: a warning or a split is a reply that
    # contradicts the refusal.
    if "warnings" not in rec:
        faults.append("no warnings, expected the explicit empty list")
    elif type(rec["warnings"]) is not list or rec["warnings"] != []:
        faults.append(f"warnings {json.dumps(rec['warnings'])}, expected [] (no enclave reply)")
    if rec.get("counter_split", None) is not False:
        faults.append(f"counter_split {json.dumps(rec.get('counter_split'))}, expected false (no enclave reply)")
    if "key_id" in rec:
        faults.append(f"key_id {json.dumps(rec['key_id'])}, a refused generate returns no key")
    if rec.get("claimed") != "not-committed":
        faults.append(f"claimed {json.dumps(rec.get('claimed'))}, expected \"not-committed\"")
    if faults:
        raise Failed("k2-trace.jsonl: the key_generate record has " + "; ".join(faults))
    return detail + (f" refused with exit {UNSUPPORTED_EXIT}, no flag sent or acknowledged, no warning, "
                     "no counter split, no key, not committed")


def parse_args(argv):
    rule = RULE
    args = list(argv[1:])
    if len(args) == 3 and args[0] == "--rule":
        rule = Path(args[1])
        args = args[2:]
    if len(args) != 1 or args[0].startswith("-"):
        raise UsageError("one capture directory expected")
    return rule, Path(args[0])


def main(argv):
    try:
        rule, capture = parse_args(argv)
    except UsageError as err:
        print(f"{PROG}: {err}", file=sys.stderr)
        print(f"usage: {PROG} [--rule FILE] CAPTURE_DIR", file=sys.stderr)
        return 2
    if not capture.is_dir():
        print(f"{PROG}: {os.fsdecode(capture)} is not a directory", file=sys.stderr)
        return 2
    IDENTITY.clear()
    SNAPSHOTS.clear()
    checks = (
        ("files", check_files),
        ("enclave-node", lambda c: check_node(c, rule)),
        ("daemon-unit", check_unit),
        ("attestation", check_attestation),
        ("trace", check_trace),
        ("counter-split", check_split),
        ("signature", check_signature),
        ("k1-signature", check_k1),
        ("k2-unsupported", check_k2),
    )
    ok = True
    for name, fn in checks:
        try:
            status, detail = "PASS", fn(capture)
        except Skipped as err:
            status, detail = "SKIP", str(err)
        except Failed as err:
            status, detail = "FAIL", str(err)
        except Unknown as err:
            status, detail = "UNKNOWN", str(err)
        ok = ok and status in ("PASS", "SKIP")
        print(f"{status} {name}: {detail}")
    print(f"SUMMARY {PROG}: {'PASS' if ok else 'FAIL'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
