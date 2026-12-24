#!/usr/bin/env python3
"""Synthetic captures for the tests of scripts/manifest-evidence-capture-check.py.

    capture_fixture.py build OUT_DIR    write every case to OUT_DIR/<case>/;
                                        OUT_DIR must not exist
    capture_fixture.py check DIR        rebuild every case and compare DIR with it,
                                        byte for byte, no file more or less
    capture_fixture.py quote NONCE_HEX  write quote.msg, quote.sig and quote.pcrs, a
                                        quote over the nonce, to the current directory

Every byte comes from the constants below. No key and no board data: signature
fields, the certificate's among them, are a counter pattern, and key fields are
fixed bytes of the right shape. The event log is synthetic: no boot stage wrote it,
and neither it nor the IMA list replays to the quoted registers.
The stored cases are test/fixtures/manifest-evidence/. To rebuild them, remove
that directory and run build with it as OUT_DIR.
"""
import base64
import hashlib
import json
import re
import struct
import sys
import tempfile
from pathlib import Path

NONCE = bytes(range(0x10))
OTHER_NONCE = bytes(range(0xF0, 0x100))

SHA1 = 0x0004
SHA256 = 0x000B
ECDSA = 0x0018
REGISTERS = tuple(range(11))  # more than one list of eight values in quote.pcrs
# Points of fixed bytes, not on the curve: no private key belongs to them.
EK_POINT = (b"\x11" * 32, b"\x22" * 32)
AK_POINT = (b"\x55" * 32, b"\x66" * 32)
OTHER_POINT = (b"\x77" * 32, b"\x88" * 32)
FUSE_TEXT = "".join(f"word {n}: 0x{n * 0x11111111:08x}\n" for n in range(4)).encode()


def counter(size):
    return bytes(n % 256 for n in range(size))


def tpm2b(data):
    return struct.pack(">H", len(data)) + data


def b64(data):
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def public_area(attributes, parameters, point):
    """A TPM2B_PUBLIC of an ECC P-256 key: SHA-256 names, no policy, no KDF."""
    return tpm2b(struct.pack(">HHIH", 0x0023, SHA256, attributes, 0) + parameters
                 + struct.pack(">HH", 0x0003, 0x0010) + tpm2b(point[0]) + tpm2b(point[1]))


# A restricted decryption key with AES-128-CFB, and a restricted ECDSA key with SHA-256.
EK_PUBLIC = public_area(0x00030072, struct.pack(">HHHH", 0x0006, 128, 0x0043, 0x0010), EK_POINT)
AK_PUBLIC = public_area(0x00050072, struct.pack(">HHH", 0x0010, ECDSA, SHA256), AK_POINT)


def event_log():
    """A crypto-agile log with SHA-1 and SHA-256 digests: the header event and three events."""
    spec = (b"Spec ID Event03\0" + struct.pack("<IBBBB", 0, 0, 2, 0, 2)  # class, version 2.0, errata, uintn size
            + struct.pack("<IHHHH", 2, SHA1, 20, SHA256, 32) + b"\0")  # algorithms, no vendor information
    log = struct.pack("<II20sI", 0, 3, b"", len(spec)) + spec  # EV_NO_ACTION
    # EV_S_CRTM_VERSION, EV_POST_CODE, EV_SEPARATOR
    for register, kind, data in ((0, 8, b"synthetic version"), (0, 1, b"synthetic stage"), (4, 4, bytes(4))):
        log += struct.pack("<III", register, kind, 2)
        log += struct.pack("<H", SHA1) + hashlib.sha1(data).digest()
        log += struct.pack("<H", SHA256) + hashlib.sha256(data).digest()
        log += struct.pack("<I", len(data)) + data
    return log


def ima_entry(template, *fields):
    data = b"".join(struct.pack("<I", len(f)) + f for f in fields)
    return (struct.pack("<I", 10) + hashlib.sha1(data).digest() + struct.pack("<I", len(template)) + template
            + struct.pack("<I", len(data)) + data)


def ima_list():
    """A list as the kernel's legacy binary file holds it (SHA-1 template digests): three entries."""
    return (ima_entry(b"ima-ng", b"sha256:\0" + bytes(32), b"boot_aggregate\0")
            + ima_entry(b"ima-ng", b"sha256:\0" + b"\x99" * 32, b"/usr/bin/synthetic\0")
            + ima_entry(b"ima-sig", b"sha256:\0" + b"\xaa" * 32, b"/usr/lib/synthetic.so\0", b""))


def der(tag, *parts):
    body = b"".join(parts)
    if len(body) < 0x80:
        return bytes([tag, len(body)]) + body
    size = len(body).to_bytes((len(body).bit_length() + 7) // 8, "big")
    return bytes([tag, 0x80 | len(size)]) + size + body


def ecc_key_info(point):
    """The SubjectPublicKeyInfo of a P-256 point: id-ecPublicKey, prime256v1, uncompressed."""
    return der(0x30, der(0x30, bytes.fromhex("06072a8648ce3d0201"), bytes.fromhex("06082a8648ce3d030107")),
               der(0x03, b"\0\x04", *point))


def certificate(key_info):
    """An X.509 version 3 certificate for the key; its signature is a counter pattern."""
    algorithm = der(0x30, bytes.fromhex("06082a8648ce3d040302"))  # ecdsa-with-SHA256

    def name(text):
        return der(0x30, der(0x31, der(0x30, bytes.fromhex("0603550403"), der(0x0C, text))))  # commonName

    tbs = der(0x30, der(0xA0, b"\x02\x01\x02"), b"\x02\x01\x01", algorithm, name(b"synthetic issuer"),
              der(0x30, der(0x17, b"260101000000Z"), der(0x17, b"270101000000Z")), name(b"synthetic EK"), key_info,
              der(0xA3, der(0x30, bytes.fromhex("300c0603551d130101ff04023000"))))  # basicConstraints: not a CA
    return der(0x30, tbs, algorithm, der(0x03, b"\0", counter(64)))


def bundle(nonce):
    doc = {
        "format": "trusted-imx95/endorse-evidence",
        "version": 1,
        "ele_attestation": {
            "response_version": 3,
            "signed": b64(b"\xa5" * 40 + nonce + b"\xa5" * 40),
            "signature": b64(counter(96)),
            "verifier_nonce": b64(nonce),
        },
        "ftpm_ek": {"public": b64(EK_PUBLIC), "template": "test-template"},
        "binding": "session",
    }
    return (json.dumps(doc, sort_keys=True, separators=(",", ":")) + "\n").encode("ascii")


def quote(nonce):
    """The three files of a quote over the nonce, in the forms the check reads."""
    values = [bytes([0x40 + n]) * 32 for n in REGISTERS]
    bitmap = sum(1 << n for n in REGISTERS).to_bytes(3, "little")
    msg = (struct.pack(">IH", 0xFF544347, 0x8018)
           + tpm2b(struct.pack(">H", SHA256) + b"\x33" * 32)  # qualifiedSigner
           + tpm2b(nonce)  # extraData
           + struct.pack(">QIIB", 1000, 1, 0, 1)  # clockInfo
           + struct.pack(">Q", 1)  # firmwareVersion
           + struct.pack(">IHB", 1, SHA256, len(bitmap)) + bitmap
           + tpm2b(hashlib.sha256(b"".join(values)).digest()))
    sig = struct.pack(">HH", ECDSA, SHA256) + tpm2b(counter(32)) + tpm2b(counter(32))
    lists = [values[n:n + 8] for n in range(0, len(values), 8)]
    pcrs = struct.pack("<I", 1) + struct.pack("<HB4sx", SHA256, len(bitmap), bitmap) + bytes(8 * 15)
    pcrs += struct.pack("<I", len(lists))
    for part in lists:
        pcrs += struct.pack("<I", len(part))
        pcrs += b"".join(struct.pack("<H64s", len(v), v) for v in part) + bytes(66 * (8 - len(part)))
    return {"quote.msg": msg, "quote.sig": sig, "quote.pcrs": pcrs}


def cases():
    """Every stored case: its name and its files."""
    good = {
        "nonce.hex": NONCE.hex().encode("ascii") + b"\n",
        "args.txt": b"response_version=3\nek_handle=0x81010001\nek_template=test-template\n"
                    b"quote_key=test-key.ctx\npcrs=sha256:0,1,2,3,4,5,6,7,8,9,10\nek_cert=test-ek-cert.der\n",
        "bundle.json": bundle(NONCE),
        "fuses-before.txt": FUSE_TEXT,
        "fuses-after.txt": FUSE_TEXT,
        "ak.pub": AK_PUBLIC,
        "event-log.raw": event_log(),
        "ima-list.raw": ima_list(),
        "ek-cert.der": certificate(ecc_key_info(EK_POINT)),
        **quote(NONCE),
    }
    pcrs = bytearray(good["quote.pcrs"])
    at = pcrs.index(b"\x40" * 32)  # the value of register 0
    pcrs[at] ^= 1
    return {
        "good": good,
        "quote-other-nonce": {**good, **quote(OTHER_NONCE)},
        "attestation-other-nonce": {**good, "bundle.json": bundle(OTHER_NONCE)},
        "registers-altered": {**good, "quote.pcrs": bytes(pcrs)},
        "quote-truncated": {**good, "quote.msg": good["quote.msg"][:-8]},
        "file-missing": {name: data for name, data in good.items() if name != "args.txt"},
        "file-extra": {**good, "extra.txt": b"not a file of the capture\n"},
        "fuses-differ": {**good, "fuses-after.txt": FUSE_TEXT.replace(b"0x22222222", b"0x22222223")},
        "log-truncated": {**good, "event-log.raw": good["event-log.raw"][:-8]},
        "list-trailing": {**good, "ima-list.raw": good["ima-list.raw"] + b"\n"},
        "certificate-other-key": {**good, "ek-cert.der": certificate(ecc_key_info(OTHER_POINT))},
        "quote-key-not-signing": {**good, "ak.pub": EK_PUBLIC},
    }


def build(out):
    out.mkdir(parents=True)
    for case, files in cases().items():
        (out / case).mkdir()
        for name, data in files.items():
            (out / case / name).write_bytes(data)


def tree(root):
    """Every path under root: a regular file's bytes, None for anything else."""
    return {str(p.relative_to(root)): p.read_bytes() if p.is_file() and not p.is_symlink() else None
            for p in root.rglob("*")}


def check(stored):
    with tempfile.TemporaryDirectory() as tmp:
        build(Path(tmp) / "cases")
        want, have = tree(Path(tmp) / "cases"), tree(stored)
    wrong = [f"missing: {p}" for p in want.keys() - have.keys()]
    wrong += [f"not built here: {p}" for p in have.keys() - want.keys()]
    wrong += [f"differs: {p}" for p in want.keys() & have.keys() if want[p] != have[p]]
    for line in sorted(wrong):
        print(line)
    return 1 if wrong else 0


def main(argv):
    command, arg = argv[1:] if len(argv) == 3 else (None, None)
    if command == "build":
        build(Path(arg))
        return 0
    if command == "check":
        return check(Path(arg))
    if command == "quote" and re.fullmatch(r"[0-9a-fA-F]{32}", arg):
        for name, data in quote(bytes.fromhex(arg)).items():
            Path(name).write_bytes(data)
        return 0
    print("usage: capture_fixture.py build OUT_DIR | check DIR | quote NONCE_HEX (32 hex digits)", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
