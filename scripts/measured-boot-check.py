#!/usr/bin/env python3
"""Check a captured TCG event log and a quote against the captured PCR values.

Usage: measured-boot-check.py CAPTURE_DIR

CAPTURE_DIR holds six files:

  eventlog.bin    the kernel's binary_bios_measurements, byte for byte
  pcr-values.txt  tpm2_pcrread, one heading for each bank
  quote.msg       the TPM's attestation structure of the quote, byte for byte
  quote.sig       the plain signature over quote.msg: DER for ECDSA, the bare
                  signature value for RSA; not the TPM's signature structure
  quote-key.pem   the public part of the quote's key, one PEM "PUBLIC KEY"
  nonce.bin       the nonce the quote was asked for, raw bytes

Six checks, one line each, in this order, each starting PASS, FAIL or UNKNOWN:

  log-format  the first record is the header event with the algorithm list;
              every later record is a TCG_PCR_EVENT2 with exactly one digest for
              each listed algorithm; the last record ends at the file's end
  log-replay  for every bank of the header, extending the reset value with each
              event's digest in log order gives the captured value of every PCR
              the log names. A PCR of 0 to 16 that no event names must hold the
              reset value, except PCR 10: the kernel's IMA may extend it outside
              this log, and the PASS line says when it is not at reset
  quote-registers  the PCR digest in the quote is the digest of the captured
              values of the quote's own selection, in selection order
  quote-selection  every PCR the log extends is in the quote's selection, in at
              least one bank of the log's header; the PASS line names a bank of
              the header in which the quote leaves one out
  quote-nonce  the quote's qualifying data equals nonce.bin
  quote-signature  openssl accepts quote.sig over quote.msg under quote-key.pem.
              A file that holds a private key is FAIL. Whose key it is, and
              whether a TPM holds it, is not judged

EV_NO_ACTION events are parsed and not replayed: they extend no PCR. log-replay
is UNKNOWN when no event extends a PCR, when the log holds a startup-locality
event (it changes the start value of PCR 0), when pcr-values.txt lacks a bank of
the header or a PCR the check needs, and when this Python has no hash for a bank.

No file names the hash of the quote. It is the hash of the signing scheme, and
it is taken from the length of the PCR digest in quote.msg: 32 bytes is SHA-256,
48 is SHA-384, 64 is SHA-512, any other length is UNKNOWN. A quote made with
another hash of one of these lengths does not pass. EC and RSA keys are read: an
EC signature is ECDSA, an RSA one is RSASSA-PKCS1-v1_5. RSA-PSS is not supported:
such a signature is FAIL under an RSA key, and no second scheme is tried. With no
openssl on PATH, quote-signature is UNKNOWN.

The algorithm list comes from the log; this script requires no algorithm. It
appraises no digest: what a measurement means is the verifier's to judge.

A missing, empty, truncated or unparsable input makes a check UNKNOWN, never
PASS. A whole record that breaks the header's algorithm list is FAIL. Exit
status: 0 when every check is PASS, 1 otherwise, 2 on a usage error.

The log format is that of the TCG PC Client Platform Firmware Profile
Specification, Level 00 Version 1.05 Revision 23, section 10 (event logging):
the TCG_PCClientPCREvent and TCG_PCR_EVENT2 structures, the Specification ID
Version event and the Startup Locality event. Integers are little-endian.

The quote format is that of the TCG Trusted Platform Module Library, Part 2:
Structures, Family 2.0 Revision 01.59, section 10.12 (attestation structures):
TPMS_ATTEST with TPMS_QUOTE_INFO. Integers are big-endian.
Standard library only; run with python3 -I.
"""

import base64
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from collections import namedtuple
from pathlib import Path

PROG = "measured-boot-check"

FILES = {
    "log": "eventlog.bin",
    "pcr_values": "pcr-values.txt",
    "quote": "quote.msg",
    "signature": "quote.sig",
    "key": "quote-key.pem",
    "nonce": "nonce.bin",
}

EV_NO_ACTION = 0x00000003
SPEC_ID_SIGNATURE = b"Spec ID Event03\0"
STARTUP_LOCALITY_SIGNATURE = b"StartupLocality\0"
SHA1_SIZE = 20

# TPM_ALG_ID -> (the bank's name in tpm2_pcrread, hashlib's name, digest size).
# This names the banks a log may list. It requires none of them.
ALGORITHMS = {
    0x0004: ("sha1", "sha1", 20),
    0x000B: ("sha256", "sha256", 32),
    0x000C: ("sha384", "sha384", 48),
    0x000D: ("sha512", "sha512", 64),
    0x0012: ("sm3_256", "sm3", 32),
    0x0027: ("sha3_256", "sha3_256", 32),
    0x0028: ("sha3_384", "sha3_384", 48),
    0x0029: ("sha3_512", "sha3_512", 64),
}

# PCRs that must hold the reset value when no event names them, and the one of
# them that IMA may extend outside this log.
STATIC_PCRS = range(17)
IMA_PCR = 10
# PCRs that a TPM start sets to all ones; every other PCR starts at zero.
ONES_PCRS = range(17, 23)

TPM_GENERATED = 0xFF544347
TPM_ST_ATTEST_QUOTE = 0x8018
# The length of a quote's PCR digest -> the hash of its signing scheme.
QUOTE_HASHES = {32: "sha256", 48: "sha384", 64: "sha512"}

DER_INTEGER, DER_BIT_STRING, DER_OID, DER_SEQUENCE = 0x02, 0x03, 0x06, 0x30
OID_EC = bytes.fromhex("2a8648ce3d0201")
OID_RSA = bytes.fromhex("2a864886f70d010101")
PUBLIC_KEY_PEM = re.compile(rb"\s*-----BEGIN PUBLIC KEY-----\s([A-Za-z0-9+/=\s]+)-----END PUBLIC KEY-----\s*")

BANK_HEADING = re.compile(r"^\s*([a-z][a-z0-9_]*):\s*$")
PCR_VALUE_LINE = re.compile(r"^\s+(\d{1,2})\s*:\s*0x((?:[0-9A-Fa-f]{2})+)$")

# algorithms: {algorithm identifier: digest size}, in header order.
Log = namedtuple("Log", "algorithms events")
# digests: {algorithm identifier: digest}.
Event = namedtuple("Event", "number pcr type digests data")
# selection: [(algorithm identifier, [PCR, ...])], in the message's order.
Quote = namedtuple("Quote", "message nonce selection digest")
# size: the length of an RSA signature; None for an EC key.
PublicKey = namedtuple("PublicKey", "type size")


class UsageError(Exception):
    pass


class Unknown(Exception):
    """An input is missing, empty, truncated or does not parse."""


class Failed(Exception):
    """The inputs parse and break the check."""


class Reader:
    """Bytes read in order. No read goes past the end."""

    def __init__(self, data, name, order="little"):
        self.data, self.name, self.order, self.pos = data, name, order, 0

    def left(self):
        return len(self.data) - self.pos

    def take(self, size, what):
        if size > self.left():
            raise Unknown(f"{self.name}: {what} needs {size} bytes at offset {self.pos}, {self.left()} remain")
        self.pos += size
        return self.data[self.pos - size:self.pos]

    def number(self, size, what):
        return int.from_bytes(self.take(size, what), self.order)


def read_bytes(capture, key):
    try:
        data = (capture / FILES[key]).read_bytes()
    except FileNotFoundError:
        raise Unknown(f"{FILES[key]} is missing") from None
    except OSError as err:
        raise Unknown(f"{FILES[key]} cannot be read: {err.strerror}") from None
    if not data:
        raise Unknown(f"{FILES[key]} is empty")
    return data


def bank_name(alg):
    return ALGORITHMS[alg][0] if alg in ALGORITHMS else f"algorithm 0x{alg:04x}"


def parse_header(reader):
    """The header event's algorithm list, {algorithm identifier: digest size}."""
    pcr = reader.number(4, "the header's PCR index")
    kind = reader.number(4, "the header's event type")
    digest = reader.take(SHA1_SIZE, "the header's digest")
    size = reader.number(4, "the header's event size")
    data = Reader(reader.take(size, "the header's event data"), f"{FILES['log']} header event")
    if pcr != 0 or kind != EV_NO_ACTION or any(digest) or not data.data.startswith(SPEC_ID_SIGNATURE):
        raise Unknown(f"{FILES['log']}: the first record is not the header event of a crypto-agile log")
    data.take(len(SPEC_ID_SIGNATURE), "the signature")
    data.take(8, "the platform class and specification version")
    count = data.number(4, "the algorithm count")
    if count == 0:
        raise Unknown(f"{data.name}: the algorithm list is empty")
    if count * 4 > data.left():
        raise Unknown(f"{data.name}: {count} algorithms do not fit in the {data.left()} bytes that remain")
    algorithms = {}
    for _ in range(count):
        alg = data.number(2, "an algorithm identifier")
        length = data.number(2, "a digest size")
        if alg in algorithms:
            raise Unknown(f"{data.name}: {bank_name(alg)} is listed twice")
        if length == 0 or (alg in ALGORITHMS and length != ALGORITHMS[alg][2]):
            raise Unknown(f"{data.name}: {bank_name(alg)} has a digest size of {length}")
        algorithms[alg] = length
    data.take(data.number(1, "the vendor information size"), "the vendor information")
    if data.left():
        raise Unknown(f"{data.name}: {data.left()} bytes follow the vendor information")
    return algorithms


def parse_event(reader, number, algorithms):
    """One TCG_PCR_EVENT2 record."""
    where = f"event {number}"
    pcr = reader.number(4, f"{where}'s PCR index")
    kind = reader.number(4, f"{where}'s event type")
    count = reader.number(4, f"{where}'s digest count")
    if count > len(algorithms):
        raise Failed(f"{where} has {count} digests, the header lists {len(algorithms)} algorithms")
    digests = {}
    for _ in range(count):
        alg = reader.number(2, f"{where}'s algorithm identifier")
        if alg not in algorithms:
            raise Failed(f"{where} has a digest of {bank_name(alg)}, which the header does not list")
        if alg in digests:
            raise Failed(f"{where} has two {bank_name(alg)} digests")
        digests[alg] = reader.take(algorithms[alg], f"{where}'s {bank_name(alg)} digest")
    missing = [bank_name(a) for a in algorithms if a not in digests]
    if missing:
        raise Failed(f"{where} has no digest of {', '.join(missing)}, which the header lists")
    data = reader.take(reader.number(4, f"{where}'s event size"), f"{where}'s event data")
    return Event(number, pcr, kind, digests, data)


def parse_log(capture):
    """The header's algorithm list and every event after the header."""
    reader = Reader(read_bytes(capture, "log"), FILES["log"])
    algorithms = parse_header(reader)
    events = []
    while reader.left():
        events.append(parse_event(reader, len(events) + 1, algorithms))
    return Log(algorithms, events)


def reset_value(pcr, size):
    return (b"\xff" if pcr in ONES_PCRS else b"\0") * size


def replay(events, alg, size):
    """{PCR: value} of one bank for the PCRs the events extend; None when
    hashlib does not offer the bank's hash."""
    if alg not in ALGORITHMS:
        return None
    name = ALGORITHMS[alg][1]
    try:
        hashlib.new(name)
    except ValueError:
        return None
    values = {}
    for event in events:
        old = values.get(event.pcr, reset_value(event.pcr, size))
        values[event.pcr] = hashlib.new(name, old + event.digests[alg]).digest()
    return values


def read_registers(capture):
    """{bank name: {PCR: value}} from the text tpm2_pcrread prints."""
    name = FILES["pcr_values"]
    data = read_bytes(capture, "pcr_values")
    if not data.endswith(b"\n"):
        raise Unknown(f"{name} does not end with a newline (truncated)")
    try:
        text = data.decode("ascii")
    except UnicodeDecodeError:
        raise Unknown(f"{name} is not ASCII text") from None
    sizes = {bank: size for bank, _, size in ALGORITHMS.values()}
    banks = {}
    bank = None
    for n, line in enumerate(text.split("\n"), 1):
        if not line.strip():
            continue
        heading = BANK_HEADING.match(line)
        if heading:
            bank = heading.group(1)
            if bank in banks:
                raise Unknown(f"{name}:{n}: bank {bank} appears twice")
            banks[bank] = {}
            continue
        m = PCR_VALUE_LINE.match(line)
        if not m:
            raise Unknown(f"{name}:{n}: neither a bank heading nor a PCR value line")
        if bank is None:
            raise Unknown(f"{name}:{n}: a PCR value before any bank heading")
        pcr, value = int(m.group(1)), bytes.fromhex(m.group(2))
        if len(value) != sizes.get(bank, len(value)):
            raise Unknown(f"{name}:{n}: PCR {pcr} has {len(value)} bytes, a {bank} value has {sizes[bank]}")
        if pcr in banks[bank]:
            raise Unknown(f"{name}:{n}: PCR {pcr} of bank {bank} appears twice")
        banks[bank][pcr] = value
    if not banks:
        raise Unknown(f"{name} holds no bank")
    return banks


def parse_quote(capture):
    """quote.msg, read to its end as one attestation of the quote type."""
    name = FILES["quote"]
    message = read_bytes(capture, "quote")
    reader = Reader(message, name, "big")
    if reader.number(4, "the magic number") != TPM_GENERATED:
        raise Unknown(f"{name} is not a TPM attestation structure")
    kind = reader.number(2, "the attestation type")
    if kind != TPM_ST_ATTEST_QUOTE:
        raise Unknown(f"{name} is an attestation of type 0x{kind:04x}, not a quote")
    reader.take(reader.number(2, "the signer name's size"), "the signer name")
    nonce = reader.take(reader.number(2, "the qualifying data's size"), "the qualifying data")
    reader.take(16, "the clock and the reset counts")
    safe = reader.number(1, "the clock's safe flag")
    if safe > 1:
        raise Unknown(f"{name}: the clock's safe flag is {safe}, neither 0 nor 1")
    reader.take(8, "the firmware version")
    selection = []
    for _ in range(reader.number(4, "the selection count")):
        alg = reader.number(2, "a selection's algorithm identifier")
        bits = reader.take(reader.number(1, "a selection's size"), "a selection's PCR bits")
        selection.append((alg, [p for p in range(len(bits) * 8) if bits[p // 8] >> (p % 8) & 1]))
    digest = reader.take(reader.number(2, "the PCR digest's size"), "the PCR digest")
    if reader.left():
        raise Unknown(f"{name}: {reader.left()} bytes follow the PCR digest")
    return Quote(message, nonce, selection, digest)


def quote_hash(quote):
    """hashlib's and openssl's name of the hash of the quote's signing scheme."""
    if len(quote.digest) not in QUOTE_HASHES:
        raise Unknown(f"{FILES['quote']}: a PCR digest of {len(quote.digest)} bytes names no hash "
                      "(32, 48 and 64 are read)")
    return QUOTE_HASHES[len(quote.digest)]


def der_take(data, tag):
    """The content of the DER element data starts with, and the bytes after it.
    ValueError when there is no whole element of this tag."""
    if len(data) < 2 or data[0] != tag:
        raise ValueError
    size, start = data[1], 2
    if size & 0x80:
        start += size & 0x7F
        if not 2 < start <= min(6, len(data)):
            raise ValueError
        size = int.from_bytes(data[2:start], "big")
    if size > len(data) - start:
        raise ValueError
    return data[start:start + size], data[start + size:]


def is_private_der(data):
    """True when data starts as the DER private key forms do: a SEQUENCE whose
    first element is the one-byte version number."""
    try:
        return len(der_take(der_take(data, DER_SEQUENCE)[0], DER_INTEGER)[0]) == 1
    except ValueError:
        return False


def parse_public_key(data):
    """The type of the PEM public key in data. No message holds any of data."""
    name = FILES["key"]
    private = Failed(f"{name} holds a private key: the capture must hold the public part only")
    if b"PRIVATE KEY" in data.upper() or is_private_der(data):
        raise private
    pem = PUBLIC_KEY_PEM.fullmatch(data)
    if not pem:
        raise Unknown(f"{name} is not one PEM public key")
    try:
        der = base64.b64decode(b"".join(pem.group(1).split()), validate=True)
        if is_private_der(der):
            raise private
        body, after = der_take(der, DER_SEQUENCE)
        algorithm, body = der_take(body, DER_SEQUENCE)
        oid, _ = der_take(algorithm, DER_OID)
        bits, after_bits = der_take(body, DER_BIT_STRING)
        if after or after_bits or bits[:1] != b"\0":
            raise ValueError
        if oid == OID_EC:
            return PublicKey("EC", None)
        if oid == OID_RSA:
            modulus, _ = der_take(der_take(bits[1:], DER_SEQUENCE)[0], DER_INTEGER)
            return PublicKey("RSA", len(modulus.lstrip(b"\0")))
    except ValueError:
        raise Unknown(f"{name} does not parse as a public key") from None
    raise Unknown(f"{name} holds a key that is neither EC nor RSA (an RSA-PSS key is not supported)")


def check_signature_form(key, signature):
    """Unknown unless the signature has the plain form of the key's scheme."""
    name = FILES["signature"]
    if key.type == "RSA":
        if len(signature) != key.size:
            raise Unknown(f"{name} is {len(signature)} bytes, a signature of this RSA key has {key.size}")
        return
    try:
        body, after = der_take(signature, DER_SEQUENCE)
        _, body = der_take(body, DER_INTEGER)
        _, after_s = der_take(body, DER_INTEGER)
        if after or after_s:
            raise ValueError
    except ValueError:
        raise Unknown(f"{name} is not one DER ECDSA signature (the TPM's own signature structure "
                      "is not read)") from None


def openssl_verify(key, signature, message, digest):
    """True when openssl accepts the signature, False when it refuses it. Its
    output is not repeated: it may name what it read."""
    openssl = shutil.which("openssl")
    if openssl is None:
        raise Unknown("openssl is not on PATH, the signature was not verified")
    try:
        with tempfile.TemporaryDirectory(prefix="measured-boot-") as tmp:
            paths = [os.path.join(tmp, n) for n in ("key.pem", "quote.sig", "quote.msg")]
            for path, data in zip(paths, (key, signature, message)):
                Path(path).write_bytes(data)
            proc = subprocess.run(
                [openssl, "dgst", f"-{digest}", "-verify", paths[0], "-signature", paths[1], paths[2]],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    except OSError as err:
        raise Unknown(f"openssl did not run: {err.strerror or err}") from None
    if proc.returncode == 0:
        return True
    out = proc.stdout.lower()
    if b"verification failure" in out or b"error verifying data" in out:
        return False
    raise Unknown(f"openssl could not verify with {FILES['key']} (exit {proc.returncode})")


def pcr_list(pcrs):
    return "PCR " + ", ".join(str(p) for p in sorted(pcrs))


def check_log_format(capture):
    log = parse_log(capture)
    banks = ", ".join(bank_name(a) for a in log.algorithms)
    return f"a crypto-agile header ({banks}) and {len(log.events)} events, each with one digest for each algorithm"


def check_log_replay(capture):
    try:
        log = parse_log(capture)
    except (Failed, Unknown) as err:
        raise Unknown(f"the log does not parse, nothing was replayed: {err}") from None
    for event in log.events:
        if event.type == EV_NO_ACTION and event.data.startswith(STARTUP_LOCALITY_SIGNATURE):
            raise Unknown(f"event {event.number} is a startup-locality event: it changes the start value "
                          "of PCR 0, which this check does not compute")
    events = [e for e in log.events if e.type != EV_NO_ACTION]
    if not events:
        raise Unknown("no event of the log extends a PCR, there is nothing to replay")
    registers = read_registers(capture)
    named = {e.pcr for e in events}
    failed, unknown, notes = [], [], []
    for alg, size in log.algorithms.items():
        bank = bank_name(alg)
        values = replay(events, alg, size)
        if values is None:
            unknown.append(f"this Python has no hash for algorithm identifier 0x{alg:04x}")
            continue
        captured = registers.get(bank)
        if captured is None:
            unknown.append(f"{FILES['pcr_values']} has no {bank} bank")
            continue
        missing = [p for p in named | set(STATIC_PCRS) if p not in captured]
        if missing:
            unknown.append(f"the {bank} bank of {FILES['pcr_values']} lacks {pcr_list(missing)}")
        differ = [p for p, value in values.items() if p in captured and captured[p] != value]
        if differ:
            failed.append(f"{bank} {pcr_list(differ)}: the replay does not give the captured value")
        extended = [p for p in STATIC_PCRS
                    if p not in named and p in captured and captured[p] != reset_value(p, size)]
        if IMA_PCR in extended:
            extended.remove(IMA_PCR)
            notes.append(f"{bank} PCR {IMA_PCR} is not at reset and no event names it (IMA may extend it), not judged")
        if extended:
            failed.append(f"{bank} {pcr_list(extended)}: not at reset, and no event of the log names it")
    if failed:
        raise Failed("; ".join(failed + unknown))
    if unknown:
        raise Unknown("; ".join(unknown))
    listed = {bank_name(a) for a in log.algorithms}
    extra = [b for b, values in registers.items() if b not in listed and values]
    if extra:
        notes.append(f"captured and not listed by the log's header, not judged: {', '.join(extra)}")
    detail = f"{len(events)} events replay to the captured {pcr_list(named)} in {', '.join(bank_name(a) for a in log.algorithms)}"
    return "; ".join([detail] + notes)


def check_quote_registers(capture):
    quote = parse_quote(capture)
    name = quote_hash(quote)
    if not any(pcrs for _, pcrs in quote.selection):
        raise Unknown(f"{FILES['quote']} selects no PCR, there is nothing to compare")
    registers = read_registers(capture)
    values, selected = b"", []
    for alg, pcrs in quote.selection:
        bank = registers.get(bank_name(alg), {})
        missing = [p for p in pcrs if p not in bank]
        if missing:
            raise Unknown(f"{FILES['pcr_values']} lacks {bank_name(alg)} {pcr_list(missing)}, which the quote selects")
        values += b"".join(bank[p] for p in sorted(pcrs))
        if pcrs:
            selected.append(f"{bank_name(alg)} {pcr_list(pcrs)}")
    if hashlib.new(name, values).digest() != quote.digest:
        raise Failed(f"the quote's PCR digest is not the {name} digest of the captured {'; '.join(selected)}")
    return f"the quote's PCR digest is the {name} digest of the captured {'; '.join(selected)}"


def check_quote_selection(capture):
    quote = parse_quote(capture)
    try:
        log = parse_log(capture)
    except (Failed, Unknown) as err:
        raise Unknown(f"the log does not parse, its PCRs are not known: {err}") from None
    named = {e.pcr for e in log.events if e.type != EV_NO_ACTION}
    if not named:
        raise Unknown("no event of the log extends a PCR, there is nothing to select")
    selected = {alg: set() for alg in log.algorithms}
    for alg, pcrs in quote.selection:
        if alg in selected:
            selected[alg].update(pcrs)
    missing = named - set().union(*selected.values())
    if missing:
        raise Failed(f"the log extends {pcr_list(missing)}, which the quote selects in no bank of the log's header")
    notes = [f"not quoted in {bank_name(a)}: {pcr_list(named - pcrs)}" for a, pcrs in selected.items() if named - pcrs]
    return "; ".join([f"the quote selects every PCR the log extends: {pcr_list(named)}"] + notes)


def check_quote_nonce(capture):
    quote = parse_quote(capture)
    nonce = read_bytes(capture, "nonce")
    if quote.nonce != nonce:
        raise Failed(f"the quote's qualifying data is not {FILES['nonce']}")
    return f"the quote carries the {len(nonce)} bytes of {FILES['nonce']}"


def check_quote_signature(capture):
    pem = read_bytes(capture, "key")
    key = parse_public_key(pem)
    quote = parse_quote(capture)
    digest = quote_hash(quote)
    signature = read_bytes(capture, "signature")
    check_signature_form(key, signature)
    scheme = f"{'ECDSA' if key.type == 'EC' else 'RSASSA-PKCS1-v1_5'} with {digest}"
    if not openssl_verify(pem, signature, quote.message, digest):
        pss = " (RSA-PSS is not supported)" if key.type == "RSA" else ""
        raise Failed(f"{FILES['signature']} does not verify over {FILES['quote']} as {scheme} "
                     f"under the {key.type} key of {FILES['key']}{pss}")
    return (f"{FILES['signature']} verifies over {FILES['quote']} as {scheme} under the {key.type} key of "
            f"{FILES['key']}; whose key it is was not judged")


def parse_args(argv):
    for a in argv:
        if a.startswith("-"):
            raise UsageError(f"unknown option {a}")
    if len(argv) != 1 or not argv[0]:
        raise UsageError("give one capture directory")
    return Path(argv[0])


def main(argv):
    try:
        capture = parse_args(argv)
    except UsageError as err:
        print(f"{PROG}: {err}", file=sys.stderr)
        print(f"usage: {PROG} CAPTURE_DIR", file=sys.stderr)
        return 2
    if not os.path.isdir(capture):
        print(f"{PROG}: {capture} is not a directory", file=sys.stderr)
        return 2
    checks = (
        ("log-format", check_log_format),
        ("log-replay", check_log_replay),
        ("quote-registers", check_quote_registers),
        ("quote-selection", check_quote_selection),
        ("quote-nonce", check_quote_nonce),
        ("quote-signature", check_quote_signature),
    )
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
