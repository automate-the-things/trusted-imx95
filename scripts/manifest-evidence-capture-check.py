#!/usr/bin/env python3
"""Host check of a capture of the attestation-manifest layers.

usage: manifest-evidence-capture-check CAPTURE_DIR

The capture directory (docs/plans/762.md, "The capture directory") holds the
evidence of every manifest layer for one verifier nonce, in exactly these files:

    nonce.hex         the verifier's nonce, 32 lowercase hex digits
    args.txt          the collector's arguments as it ran
    bundle.json       the enclave attestation and the EK public area
    quote.msg         the TPM quote's attestation structure (TPMS_ATTEST)
    quote.sig         the quote's signature (TPMT_SIGNATURE)
    quote.pcrs        the values of the quoted registers
    ak.pub            the public area of the key that signed the quote
    event-log.raw     the TCG event log
    ima-list.raw      the IMA measurement list
    ek-cert.der       the EK certificate
    fuses-before.txt  the fuse reading before the run
    fuses-after.txt   the fuse reading after the run

One line per check, then a summary:

    files             exactly these files, each regular, not empty, under its cap
    nonce             nonce.hex is 32 lowercase hex digits
    hardware-nonce    bundle.json passes the bundle rules of
                      device-lifecycle-capture-check.py and carries the nonce
    quote-nonce       quote.msg is one TPM quote and was taken over the nonce
    quote-registers   the quote's digest is the hash of the values in quote.pcrs
    quote-key         ak.pub is one TPM2B_PUBLIC of a signing key: sign set, decrypt
                      clear
    event-log         event-log.raw is the crypto-agile header event (Spec ID
                      Event03), then at least one crypto-agile event, each with one
                      digest per algorithm of the header, of that algorithm's length
    ima-list          ima-list.raw is at least one IMA entry, each for register 10
                      with a template ima-log-check.py knows
    ek-certificate    ek-cert.der is one DER certificate and its subject public key
                      is the key of ftpm_ek.public in bundle.json
    fuses-unchanged   the two fuse readings are byte-equal

Exit 0 when every check passes, 1 when one fails, 2 on a usage error or a path
that is not a directory. A check that cannot judge its input fails.

What it does not judge: no signature is verified and no root is held, so a PASS
does not say who made the evidence.
- ak.pub: not compared with quote.sig, and not tied to the EK.
- event-log.raw and ima-list.raw: neither is replayed against the quoted
  registers, no digest is recomputed, and no event is matched to a boot stage. A
  list cut between two entries still parses.
- ek-cert.der: no issuer is judged and nothing ties the certificate to the
  enclave's report. Names, dates and extensions are not judged beyond their DER form.
- args.txt: judged by the files check only; in particular args.txt is not compared
  with the bundle's response version.
It never touches a board, a TPM or an enclave.
"""
import hashlib
import importlib.util
import os
import re
import stat
import struct
import sys
from pathlib import Path

PROG = "manifest-evidence-capture-check"
SCRIPTS = Path(__file__).resolve().parent

KIB, MIB = 1 << 10, 1 << 20
FUSES = ("fuses-before.txt", "fuses-after.txt")
# Every file of a capture and its size cap in bytes. No check reads past the cap.
CAPS = {
    "nonce.hex": 64,
    "args.txt": 16 * KIB,
    "bundle.json": 64 * KIB,
    "quote.msg": 4 * KIB,
    "quote.sig": 4 * KIB,
    "quote.pcrs": 64 * KIB,
    "ak.pub": 4 * KIB,
    "event-log.raw": 16 * MIB,
    "ima-list.raw": 64 * MIB,
    "ek-cert.der": 64 * KIB,
    FUSES[0]: MIB,
    FUSES[1]: MIB,
}

# TPM 2.0 Library Specification, Part 2: Structures.
TPM_GENERATED = 0xFF544347
ST_ATTEST_QUOTE = 0x8018
HASHES = {  # TPM_ALG_ID: hashlib name
    0x0004: "sha1",
    0x000B: "sha256",
    0x000C: "sha384",
    0x000D: "sha512",
    0x0027: "sha3_256",
    0x0028: "sha3_384",
    0x0029: "sha3_512",
}
# Of a PCR selection: 16 is TPM2_NUM_PCR_BANKS of tpm2-tss, and 4 the bitmap bytes of its
# structures. 3 is TPM2_PT_PCR_SELECT_MIN of a TPM of 24 registers, which refuses a shorter one.
MAX_BANKS, BITMAP_MIN, BITMAP_MAX = 16, 3, 4
ALG_RSA, ALG_ECC, ALG_NULL = 0x0001, 0x0023, 0x0010
ATTR_DECRYPT, ATTR_SIGN = 1 << 17, 1 << 18
CURVES = {0x0003: "P-256", 0x0004: "P-384", 0x0005: "P-521"}  # TPM_ECC_CURVE
COORDINATE = {"P-256": 32, "P-384": 48, "P-521": 66}  # bytes
# The bytes that follow the algorithm identifier in the parameters of a public area.
SYMMETRIC = {ALG_NULL: 0, 0x0003: 4, 0x0006: 4, 0x0013: 4, 0x0026: 4}  # TDES, AES, SM4, Camellia: key bits, mode
SCHEMES = {  # RSASSA, RSAPSS, OAEP, ECDSA, ECDH, SM2, ECSCHNORR, ECMQV: a hash; ECDAA: a hash and a count
    ALG_NULL: 0, 0x0015: 0,  # RSAES
    0x0014: 2, 0x0016: 2, 0x0017: 2, 0x0018: 2, 0x0019: 2, 0x001B: 2, 0x001C: 2, 0x001D: 2, 0x001A: 4,
}
KDFS = {ALG_NULL: 0, 0x0007: 2, 0x0020: 2, 0x0021: 2, 0x0022: 2}  # MGF1, KDF1 (56A), KDF2, KDF1 (108): a hash

# TCG PC Client Platform Firmware Profile Specification, crypto-agile log entry format.
EV_NO_ACTION = 0x00000003
SPEC_ID = b"Spec ID Event03\0"

# DER tags (ITU-T X.690) and the object identifiers of RFC 3279 and RFC 5480.
INTEGER, BIT_STRING, OID, SEQUENCE = 0x02, 0x03, 0x06, 0x30
OID_RSA = bytes.fromhex("2a864886f70d010101")
OID_EC = bytes.fromhex("2a8648ce3d0201")
OID_CURVES = {
    bytes.fromhex("2a8648ce3d030107"): "P-256",
    bytes.fromhex("2b81040022"): "P-384",
    bytes.fromhex("2b81040023"): "P-521",
}
SIGNATURES = {0x0014: 1, 0x0016: 1, 0x0018: 2}  # RSASSA, RSAPSS, ECDSA: sized fields after the hash


class Failed(Exception):
    pass


def problem(info, name):
    """What is wrong with the file by its stat result, or None."""
    if not stat.S_ISREG(info.st_mode):
        return "not a regular file"
    if info.st_size == 0:
        return "empty"
    if info.st_size > CAPS[name]:
        return f"over the cap of {CAPS[name]} bytes"
    return None


def read_file(capture, name):
    """The content of a capture file: a regular file, not a link, not empty, under its cap."""
    try:
        # O_NONBLOCK: opening a FIFO must not wait for a writer.
        fd = os.open(capture / name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except FileNotFoundError as err:
        raise Failed(f"{name}: missing") from err
    except OSError as err:
        raise Failed(f"{name}: not a readable regular file") from err
    with open(fd, "rb") as f:
        wrong = problem(os.fstat(fd), name)
        if wrong:
            raise Failed(f"{name}: {wrong}")
        return f.read(CAPS[name])


class Capture:
    """A capture directory whose files are each opened at most once, so all checks judge the same bytes."""

    def __init__(self, path):
        self.path, self.seen = path, {}

    def read(self, name):
        if name not in self.seen:
            try:
                self.seen[name] = read_file(self.path, name), None
            except Failed as err:
                self.seen[name] = None, str(err)
        data, wrong = self.seen[name]
        if wrong:
            raise Failed(wrong)
        return data


def read_nonce(capture):
    match = re.fullmatch(rb"([0-9a-f]{32})\n?", capture.read("nonce.hex"))
    if not match:
        raise Failed("nonce.hex: not 32 lowercase hex digits")
    return bytes.fromhex(match[1].decode("ascii"))


class Reader:
    """Reads fields in order; a field past the end, or bytes after the last one, fail."""

    def __init__(self, name, data):
        self.name, self.data, self.at = name, data, 0

    def take(self, size, field):
        if size > len(self.data) - self.at:
            raise Failed(f"{self.name}: ends inside {field}")
        self.at += size
        return self.data[self.at - size:self.at]

    def uint(self, size, field, order="big"):
        return int.from_bytes(self.take(size, field), order)

    def sized(self, field):
        """A TPM2B: a 2-byte big-endian size, then that many bytes."""
        return self.take(self.uint(2, field), field)

    def end(self):
        if self.at != len(self.data):
            raise Failed(f"{self.name}: {len(self.data) - self.at} bytes after its end")


def bank_count(name, count):
    if count > MAX_BANKS:
        raise Failed(f"{name}: {count} banks, more than {MAX_BANKS}")
    return count


def bitmap_size(name, size):
    if not BITMAP_MIN <= size <= BITMAP_MAX:
        raise Failed(f"{name}: a selection of {size} bytes, not {BITMAP_MIN} to {BITMAP_MAX}")
    return size


def selected(name, bank, bitmap):
    """The (bank, register) pairs of one TPMS_PCR_SELECTION, in the order they are hashed."""
    if bank not in HASHES:
        raise Failed(f"{name}: register bank 0x{bank:04x} is not a hash algorithm known here")
    return [(bank, 8 * i + bit) for i, byte in enumerate(bitmap) for bit in range(8) if byte >> bit & 1]


def parse_quote(data):
    """quote.msg as one TPMS_ATTEST of a quote: its extraData, its selection, its pcrDigest."""
    r = Reader("quote.msg", data)
    magic = r.uint(4, "magic")
    if magic != TPM_GENERATED:
        raise Failed(f"quote.msg: magic 0x{magic:08x}, not 0x{TPM_GENERATED:08x}")
    kind = r.uint(2, "type")
    if kind != ST_ATTEST_QUOTE:
        raise Failed(f"quote.msg: type 0x{kind:04x}, not a quote (0x{ST_ATTEST_QUOTE:04x})")
    r.sized("qualifiedSigner")
    extra = r.sized("extraData")
    r.take(8 + 4 + 4, "clockInfo")
    if r.uint(1, "clockInfo") > 1:
        raise Failed("quote.msg: clockInfo.safe is not 0 or 1")
    r.take(8, "firmwareVersion")
    registers = []
    for _ in range(bank_count("quote.msg", r.uint(4, "pcrSelect"))):
        bank = r.uint(2, "pcrSelect")
        size = bitmap_size("quote.msg", r.uint(1, "pcrSelect"))
        registers += selected("quote.msg", bank, r.take(size, "pcrSelect"))
    digest = r.sized("pcrDigest")
    r.end()
    return extra, registers, digest


def signature_hash(data):
    """The hash algorithm quote.sig, one TPMT_SIGNATURE, names. The signature is not verified."""
    r = Reader("quote.sig", data)
    scheme = r.uint(2, "sigAlg")
    if scheme not in SIGNATURES:
        raise Failed(f"quote.sig: scheme 0x{scheme:04x}, not RSASSA, RSAPSS or ECDSA")
    alg = r.uint(2, "hash")
    if alg not in HASHES:
        raise Failed(f"quote.sig: hash 0x{alg:04x} is not a hash algorithm known here")
    for _ in range(SIGNATURES[scheme]):
        r.sized("signature")
    r.end()
    return alg


def parse_pcrs(data):
    """quote.pcrs: the registers it names and their values, both in file order.

    The layout is the default ("serialized") form of tpm2_quote's -o file, C
    structures written as they lie in memory, integers little-endian:

        the selection   u32 count, then 16 entries of 8 bytes: u16 hash
                        algorithm, u8 bitmap size, 4 bitmap bytes, 1 pad byte
        the values      u32 number of lists, then each list: u32 count, then
                        8 entries of 66 bytes: u16 size, 64 value bytes

    Entries past a count are not judged. Files that tpm2_quote of tpm2-tools 5.7
    wrote with a software TPM are stored in test/testdata/manifest-evidence-quote/
    and pass the check.
    """
    r = Reader("quote.pcrs", data)
    count = bank_count("quote.pcrs", r.uint(4, "the selection", "little"))
    registers = []
    for i in range(MAX_BANKS):
        bank, size, bitmap = struct.unpack("<HB4sx", r.take(8, "the selection"))
        if i >= count:
            continue
        registers += selected("quote.pcrs", bank, bitmap[:bitmap_size("quote.pcrs", size)])
    values = []
    for _ in range(r.uint(4, "the number of lists", "little")):
        used = r.uint(4, "a list of values", "little")
        if not 1 <= used <= 8:
            raise Failed(f"quote.pcrs: a list of {used} values, not 1 to 8")
        for i in range(8):
            size, value = struct.unpack("<H64s", r.take(66, "a list of values"))
            if i >= used:
                continue
            if size > 64:
                raise Failed(f"quote.pcrs: a value of {size} bytes, more than 64")
            values.append(value[:size])
    r.end()
    return registers, values


def parse_public(name, data):
    """One TPM2B_PUBLIC of an RSA or ECC key: its attributes and its key.

    The key is ("RSA", modulus, exponent) or ("ECC", curve, x, y), numbers as int,
    so that it compares with the key of a certificate.
    """
    outer = Reader(name, data)
    r = Reader(name, outer.sized("the public area"))
    outer.end()

    def algorithm(field, sizes):
        alg = r.uint(2, field)
        if alg not in sizes:
            raise Failed(f"{name}: {field} 0x{alg:04x} is not one known here")
        r.take(sizes[alg], field)

    kind = r.uint(2, "type")
    if kind not in (ALG_RSA, ALG_ECC):
        raise Failed(f"{name}: type 0x{kind:04x}, not RSA (0x0001) or ECC (0x0023)")
    r.uint(2, "nameAlg")
    attributes = r.uint(4, "objectAttributes")
    r.sized("authPolicy")
    algorithm("symmetric", SYMMETRIC)
    algorithm("scheme", SCHEMES)
    if kind == ALG_RSA:
        bits = r.uint(2, "keyBits")
        exponent = r.uint(4, "exponent") or 65537
        modulus = int.from_bytes(r.sized("modulus"), "big")
        if not bits or modulus.bit_length() != bits:
            raise Failed(f"{name}: a modulus of {modulus.bit_length()} bits, keyBits is {bits}")
        key = ("RSA", modulus, exponent)
    else:
        curve = CURVES.get(r.uint(2, "curveID"))
        if curve is None:
            raise Failed(f"{name}: the curve is not P-256, P-384 or P-521")
        algorithm("kdf", KDFS)
        point = [r.sized(field) for field in ("x", "y")]
        if any(not 1 <= len(v) <= COORDINATE[curve] for v in point):
            raise Failed(f"{name}: a coordinate is not 1 to {COORDINATE[curve]} bytes")
        key = ("ECC", curve, *(int.from_bytes(v, "big") for v in point))
    r.end()
    return attributes, key


def parse_event_log(data):
    """event-log.raw as one crypto-agile log: its algorithms and the number of events after the header."""
    r = Reader("event-log.raw", data)

    def uint(size, field):
        return r.uint(size, field, "little")

    register, kind = uint(4, "the header event"), uint(4, "the header event")
    digest = r.take(20, "the header event")
    spec = Reader("event-log.raw, header event", r.take(uint(4, "the header event"), "the header event"))
    if register != 0 or kind != EV_NO_ACTION or any(digest):
        raise Failed("event-log.raw: the first event is not an EV_NO_ACTION event of register 0 with a zero digest")
    if spec.take(len(SPEC_ID), "the signature") != SPEC_ID:
        raise Failed("event-log.raw: the first event has no Spec ID Event03 signature")
    spec.take(4 + 4, "the platform class and version")
    sizes = {}
    for _ in range(spec.uint(4, "the algorithm list", "little")):
        alg, size = (spec.uint(2, "the algorithm list", "little") for _ in range(2))
        if alg not in HASHES or alg in sizes:
            raise Failed(f"event-log.raw: header algorithm 0x{alg:04x} is listed twice or not known here")
        if size != hashlib.new(HASHES[alg]).digest_size:
            raise Failed(f"event-log.raw: the header gives {HASHES[alg]} digests of {size} bytes")
        sizes[alg] = size
    spec.take(spec.uint(1, "the vendor information"), "the vendor information")
    spec.end()
    if not sizes:
        raise Failed("event-log.raw: the header lists no algorithm")
    count = 0
    while r.at < len(data):
        count += 1
        event = f"event {count}"
        r.take(4 + 4, event)  # register, event type
        if uint(4, event) != len(sizes):
            raise Failed(f"event-log.raw: {event} has not one digest per algorithm of the header")
        seen = set()
        for _ in sizes:
            alg = uint(2, event)
            if alg not in sizes or alg in seen:
                raise Failed(f"event-log.raw: {event}: digest algorithm 0x{alg:04x} is repeated or not in the header")
            seen.add(alg)
            r.take(sizes[alg], event)
        r.take(uint(4, event), event)
    if not count:
        raise Failed("event-log.raw: no event after the header")
    return [HASHES[alg] for alg in sizes], count


class Der(Reader):
    """Reads DER elements in order: one-byte tags, definite lengths in their shortest form."""

    def element(self, field):
        tag = self.uint(1, field)
        if tag & 0x1F == 0x1F:
            raise Failed(f"{self.name}: {field} has a tag of more than one byte")
        size = self.uint(1, field)
        if size == 0x80:
            raise Failed(f"{self.name}: {field} has an indefinite length")
        if size > 0x80:
            octets = self.take(size & 0x7F, field)
            size = int.from_bytes(octets, "big")
            if octets[0] == 0 or size < 0x80:
                raise Failed(f"{self.name}: {field} has a length that is not in its shortest form")
        value = self.take(size, field)
        if tag == INTEGER and (not value or len(value) > 1 and value[0] in (0, 0xFF)
                               and value[0] >> 7 == value[1] >> 7):
            raise Failed(f"{self.name}: {field} has an integer that is not in its shortest form")
        return tag, value

    def value(self, tag, field):
        got, value = self.element(field)
        if got != tag:
            raise Failed(f"{self.name}: {field} has the tag 0x{got:02x}, not 0x{tag:02x}")
        return value

    def inner(self, tag, field):
        return Der(self.name, self.value(tag, field))

    def natural(self, field):
        value = self.value(INTEGER, field)
        if value[0] & 0x80:
            raise Failed(f"{self.name}: {field} is negative")
        return int.from_bytes(value, "big")

    def octets(self, field):
        """A BIT STRING of whole bytes, at least one."""
        value = self.value(BIT_STRING, field)
        if len(value) < 2 or value[0] != 0:
            raise Failed(f"{self.name}: {field} is not a bit string of whole bytes")
        return value[1:]


def subject_key(spki):
    """The key of a SubjectPublicKeyInfo, in the form of parse_public."""
    name = spki.name
    algorithm = spki.inner(SEQUENCE, "the key's algorithm")
    octets = spki.octets("the subject public key")
    spki.end()
    oid = algorithm.value(OID, "the key's algorithm")
    if oid == OID_RSA:
        if algorithm.value(0x05, "the RSA parameters"):
            raise Failed(f"{name}: the RSA parameters are not NULL")
        outer = Der(name, octets)
        numbers = outer.inner(SEQUENCE, "the RSA key")
        outer.end()
        key = ("RSA", numbers.natural("the modulus"), numbers.natural("the exponent"))
        numbers.end()
    elif oid == OID_EC:
        curve = OID_CURVES.get(algorithm.value(OID, "the curve"))
        if curve is None:
            raise Failed(f"{name}: the curve is not P-256, P-384 or P-521")
        size = COORDINATE[curve]
        if len(octets) != 1 + 2 * size or octets[0] != 4:
            raise Failed(f"{name}: the subject public key is not an uncompressed point of {curve}")
        key = ("ECC", curve, int.from_bytes(octets[1:1 + size], "big"), int.from_bytes(octets[1 + size:], "big"))
    else:
        raise Failed(f"{name}: the subject public key is not an RSA or EC key")
    algorithm.end()
    return key


def certificate_key(data):
    """The subject public key of ek-cert.der, one X.509 certificate (RFC 5280, section 4.1)."""
    name = "ek-cert.der"
    # Every element first, whatever its place: an encoding error in a field that is
    # not read below (a name, a date, an extension) fails too.
    pending = [data]
    while pending:
        r = Der(name, pending.pop())
        while r.at < len(r.data):
            tag, value = r.element("an element")
            if tag & 0x20:
                pending.append(value)
    outer = Der(name, data)
    certificate = outer.inner(SEQUENCE, "the certificate")
    outer.end()
    tbs = certificate.inner(SEQUENCE, "the signed part")
    algorithm = certificate.value(SEQUENCE, "the signature algorithm")
    certificate.octets("the signature")
    certificate.end()
    version = 0
    if tbs.data[:1] == b"\xa0":
        explicit = tbs.inner(0xA0, "the version")
        version = explicit.natural("the version")
        explicit.end()
        if version not in (1, 2):
            raise Failed(f"{name}: the version field is {version}, not 1 or 2")
    tbs.value(INTEGER, "the serial number")
    if tbs.value(SEQUENCE, "the signature algorithm") != algorithm:
        raise Failed(f"{name}: the two signature algorithms differ")
    for field in ("the issuer", "the validity", "the subject"):
        tbs.value(SEQUENCE, field)
    key = subject_key(tbs.inner(SEQUENCE, "the subject public key"))
    # The optional fields, each at most once and in this order: the two unique
    # identifiers from version 2 (field value 1), the extensions in version 3.
    optional = [(0x81, 1), (0x82, 1), (0xA3, 2)]
    while tbs.at < len(tbs.data):
        tag, _ = tbs.element("an optional field")
        while optional and optional[0][0] != tag:
            optional.pop(0)
        if not optional or version < optional.pop(0)[1]:
            raise Failed(f"{name}: a field with the tag 0x{tag:02x} is not allowed after the subject public key")
    return key


def check_files(capture):
    entries = sorted(os.listdir(capture.path))
    parts = []
    # ascii(): a file name must not be able to write a line of its own.
    unnamed = [ascii(e) for e in entries if e not in CAPS]
    if unnamed:
        parts.append("not a file of the capture: " + ", ".join(unnamed))
    missing = [n for n in CAPS if n not in entries]
    if missing:
        parts.append("missing: " + ", ".join(missing))
    for name in CAPS:
        wrong = name in entries and problem(os.lstat(capture.path / name), name)
        if wrong:
            parts.append(f"{name}: {wrong}")
    if parts:
        raise Failed("; ".join(parts))
    return f"the {len(CAPS)} files of the capture, no other"


def check_nonce(capture):
    return f"{len(read_nonce(capture))} bytes"


def load_script(name):
    """A script beside this one as a module, so that its rules are called and not copied."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), SCRIPTS / f"{name}.py")
    script = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(script)
    return script


def load_rules():
    """The bundle rules of device-lifecycle-capture-check.py."""
    return load_script("device-lifecycle-capture-check")


def check_hardware_nonce(capture):
    nonce, data = read_nonce(capture), capture.read("bundle.json")
    rules = load_rules()
    try:
        bundle = rules.judge_bundle(data, "bundle.json")
        carried = rules.judge_nonce(nonce, "nonce.hex", data, "bundle.json")
    except rules.Failed as err:
        raise Failed(str(err)) from err
    return f"{carried}; {bundle}"


def check_quote_nonce(capture):
    nonce = read_nonce(capture)
    extra, _, _ = parse_quote(capture.read("quote.msg"))
    if extra != nonce:
        raise Failed("the extraData of quote.msg is not the nonce of nonce.hex")
    return "quote.msg is one TPM quote over the nonce of nonce.hex (signature not verified here)"


def check_quote_registers(capture):
    _, registers, digest = parse_quote(capture.read("quote.msg"))
    alg = signature_hash(capture.read("quote.sig"))
    named, values = parse_pcrs(capture.read("quote.pcrs"))
    if not registers:
        raise Failed("quote.msg: the quote selects no register")
    if named != registers:
        raise Failed("quote.pcrs: its selection is not the selection of quote.msg")
    if len(values) != len(registers):
        raise Failed(f"quote.pcrs: {len(values)} values for {len(registers)} registers")
    for (bank, index), value in zip(registers, values):
        if len(value) != hashlib.new(HASHES[bank]).digest_size:
            raise Failed(f"quote.pcrs: register {index} of {HASHES[bank]} has {len(value)} bytes")
    if hashlib.new(HASHES[alg], b"".join(values)).digest() != digest:
        raise Failed(f"the pcrDigest of quote.msg is not the {HASHES[alg]} of the values in quote.pcrs")
    return f"the pcrDigest of quote.msg is the {HASHES[alg]} of the {len(values)} values in quote.pcrs"


def describe(key):
    return f"RSA-{key[1].bit_length()}" if key[0] == "RSA" else f"ECC {key[1]}"


def check_quote_key(capture):
    attributes, key = parse_public("ak.pub", capture.read("ak.pub"))
    if not attributes & ATTR_SIGN or attributes & ATTR_DECRYPT:
        raise Failed(f"ak.pub: not a signing key: objectAttributes 0x{attributes:08x}, want sign set, decrypt clear")
    return f"ak.pub is one TPM2B_PUBLIC of an {describe(key)} signing key"


def check_event_log(capture):
    algorithms, count = parse_event_log(capture.read("event-log.raw"))
    return f"the crypto-agile header and {count} events with {', '.join(algorithms)} digests (not replayed here)"


def check_ima_list(capture):
    """The kernel's legacy binary list, whose template digests are SHA-1 (the IMA page of the documentation)."""
    data = capture.read("ima-list.raw")
    parser = load_script("ima-log-check")
    try:
        entries = parser.parse_binary(data, "sha1")
    except parser.ParseError as err:
        # The parser may repeat a name of any length from the list: one short ASCII line.
        raise Failed(f"ima-list.raw: {ascii(str(err))[1:-1][:200]}") from err
    if not entries:
        raise Failed("ima-list.raw: no entry")
    return f"{len(entries)} entries for register {parser.PCR} (not replayed here)"


def check_ek_certificate(capture):
    key, data = certificate_key(capture.read("ek-cert.der")), capture.read("bundle.json")
    rules = load_rules()
    try:
        ek = rules.load_bundle(data, "bundle.json").get("ftpm_ek")
        if not isinstance(ek, dict):
            raise Failed("the bundle has no ftpm_ek object")
        public = rules.b64(ek.get("public"), "ftpm_ek.public")
    except rules.Failed as err:
        raise Failed(str(err)) from err
    if parse_public("ftpm_ek.public", public)[1] != key:
        raise Failed("the subject public key of ek-cert.der is not the key of ftpm_ek.public")
    return f"ek-cert.der is one certificate for the {describe(key)} key of ftpm_ek.public (issuer and signature not judged)"


def check_fuses(capture):
    """Byte-equal. No fuse layout is parsed and no value printed."""
    before, after = (capture.read(name) for name in FUSES)
    if before != after:
        raise Failed(f"{FUSES[1]} differs from {FUSES[0]}")
    return f"{FUSES[0]} and {FUSES[1]} are equal (not parsed)"


CHECKS = (
    ("files", check_files),
    ("nonce", check_nonce),
    ("hardware-nonce", check_hardware_nonce),
    ("quote-nonce", check_quote_nonce),
    ("quote-registers", check_quote_registers),
    ("quote-key", check_quote_key),
    ("event-log", check_event_log),
    ("ima-list", check_ima_list),
    ("ek-certificate", check_ek_certificate),
    ("fuses-unchanged", check_fuses),
)


def main(argv):
    args = argv[1:]
    if args in (["-h"], ["--help"]):
        print(__doc__, end="")
        return 0
    if len(args) != 1 or args[0].startswith("-"):
        print(f"{PROG}: one capture directory expected", file=sys.stderr)
        print(f"usage: {PROG} CAPTURE_DIR", file=sys.stderr)
        return 2
    capture = Path(args[0])
    if not os.path.isdir(capture):
        print(f"{PROG}: {capture} is not a directory", file=sys.stderr)
        return 2
    capture = Capture(capture)
    ok = True
    for name, fn in CHECKS:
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
