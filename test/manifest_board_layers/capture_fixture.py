#!/usr/bin/env python3
"""Synthetic captures for the tests of scripts/manifest-evidence-capture-check.py.

    capture_fixture.py build OUT_DIR    write every case to OUT_DIR/<case>/;
                                        OUT_DIR must not exist
    capture_fixture.py check DIR        rebuild every case and compare DIR with it,
                                        byte for byte, no file more or less
    capture_fixture.py quote NONCE_HEX  write quote.msg, quote.sig and quote.pcrs, a
                                        quote over the nonce, to the current directory

Every byte comes from the constants below. No key and no board data: signature
fields are a counter pattern, key fields are fixed bytes of the right shape, and
ak.pub, event-log.bin, ima-list.bin and ek-cert.der are opaque text.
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

SHA256 = 0x000B
ECDSA = 0x0018
REGISTERS = tuple(range(11))  # more than one list of eight values in quote.pcrs
FUSE_TEXT = "".join(f"word {n}: 0x{n * 0x11111111:08x}\n" for n in range(4)).encode()


def counter(size):
    return bytes(n % 256 for n in range(size))


def tpm2b(data):
    return struct.pack(">H", len(data)) + data


def b64(data):
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def bundle(nonce):
    # The shape of an ECC P-256 public area: type, name algorithm, attributes, no
    # policy, no symmetric algorithm, scheme or KDF, the curve, and a point of fixed bytes.
    ek = (struct.pack(">HHIHHHHH", 0x0023, SHA256, 0x00030072, 0, 0x0010, 0x0010, 0x0003, 0x0010)
          + tpm2b(b"\x11" * 32) + tpm2b(b"\x22" * 32))
    doc = {
        "format": "trusted-imx95/endorse-evidence",
        "version": 1,
        "ele_attestation": {
            "response_version": 3,
            "signed": b64(b"\xa5" * 40 + nonce + b"\xa5" * 40),
            "signature": b64(counter(96)),
            "verifier_nonce": b64(nonce),
        },
        "ftpm_ek": {"public": b64(tpm2b(ek)), "template": "test-template"},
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
        **quote(NONCE),
    }
    for name in ("ak.pub", "event-log.bin", "ima-list.bin", "ek-cert.der"):
        good[name] = f"synthetic {name}: opaque bytes, no real structure\n".encode("ascii")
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
