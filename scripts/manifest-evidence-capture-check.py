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
    fuses-unchanged   the two fuse readings are byte-equal

Exit 0 when every check passes, 1 when one fails, 2 on a usage error or a path
that is not a directory. A check that cannot judge its input fails.

What it does not judge: no signature is verified and no root is held, so a PASS
does not say who made the evidence. args.txt, ak.pub, event-log.raw,
ima-list.raw and ek-cert.der are judged by the files check only; in particular
args.txt is not compared with the bundle's response version.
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
RULES = Path(__file__).resolve().parent / "device-lifecycle-capture-check.py"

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


def load_rules():
    """The bundle rules of device-lifecycle-capture-check.py, so the two checks cannot drift."""
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("bundle_rules", RULES)
    rules = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(rules)
    return rules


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
