#!/usr/bin/env python3
"""Write a synthetic measured-boot capture for the measured-boot-check tests.

Usage: measured-boot-fixture.py [option...] DIR

Writes DIR/eventlog.bin (a crypto-agile event log), DIR/pcr-values.txt (the PCR
values its replay gives, as tpm2_pcrread prints them), and a quote over those
values: DIR/quote.msg, DIR/quote.sig, DIR/quote-key.pem and DIR/nonce.bin. It also
writes DIR/stages.txt, a list of boot stages with one event stage, stage-1 and so
on, for each different event that extends a PCR. DIR is made when it does not
exist. Options, each repeatable; events are logged in argument order:

  --alg NAME|ID:SIZE     an algorithm of the header: sha1, sha256, sha384 or
                         sha512, or an identifier and a digest size for one no
                         hash exists for (filler digests, no bank in the PCR
                         values). Default: sha256
  --event PCR:TYPE:TEXT  an event; its digests are the hashes of TEXT. Type 3
                         (EV_NO_ACTION) is logged and extends nothing
  --data EVENT:TEXT      the data of event EVENT (from 1) is TEXT, where \\0 is a
                         NUL byte; its digests stay the hashes of its own text
  --startup-locality N   a startup-locality event of locality N
  --omit EVENT:NAME      leave algorithm NAME out of event EVENT (from 1); its
                         PCR is still extended in that bank
  --extend PCR:TEXT      extend a PCR after the events, with no event logged
  --select NAME:PCR,...  a selection of the quote, in argument order; NAME: alone
                         selects no PCR. Default: PCR 0 to 23 of every --alg bank
                         that has a hash

Options of the quote, each given once:

  --quote-hash NAME      the hash of the PCR digest and the signature. Default:
                         sha256
  --key FILE             the private key that signs. Default: an EC P-256 key
                         made for this capture with openssl and not kept
  --unsigned             write no quote.sig and no quote-key.pem; needs no openssl

The replay here is written apart from the one of scripts/measured-boot-check.py,
so that the two check each other. Standard library only; run with python3 -I.
"""

import hashlib
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

IDS = {"sha1": 0x0004, "sha256": 0x000B, "sha384": 0x000C, "sha512": 0x000D}
EV_NO_ACTION = 3


def record(pcr, kind, digests, data):
    out = struct.pack("<III", pcr, kind, len(digests))
    for ident, digest in digests:
        out += struct.pack("<H", ident) + digest
    return out + struct.pack("<I", len(data)) + data


def header(algs):
    body = b"Spec ID Event03\0" + struct.pack("<IBBBBI", 0, 0, 2, 105, 2, len(algs))
    for _, ident, size in algs:
        body += struct.pack("<HH", ident, size)
    body += b"\0"
    return struct.pack("<II20sI", 0, EV_NO_ACTION, b"", len(body)) + body


def attestation(selections, values, name, nonce):
    """A TPMS_ATTEST of the quote type; values is {bank name: [PCR value, ...]}."""
    out = struct.pack(">IHH", 0xFF544347, 0x8018, 34) + b"\x00\x0b" + b"\x5a" * 32
    out += struct.pack(">H", len(nonce)) + nonce
    out += struct.pack(">QIIBQ", 123456, 7, 0, 1, 0x20260101)
    out += struct.pack(">I", len(selections))
    quoted = b""
    for bank, pcrs in selections:
        out += struct.pack(">HB", IDS[bank], 3) + sum(1 << p for p in pcrs).to_bytes(3, "little")
        for pcr in sorted(pcrs):
            quoted += values[bank][pcr]
    digest = hashlib.new(name, quoted).digest()
    return out + struct.pack(">H", len(digest)) + digest


def sign(target, name, key):
    """Signs target's quote.msg and writes the signature and the public key."""
    with tempfile.TemporaryDirectory() as tmp:
        if key is None:
            key = Path(tmp) / "key.pem"
            subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt",
                            "ec_paramgen_curve:P-256", "-out", key], check=True)
        subprocess.run(["openssl", "dgst", f"-{name}", "-sign", key, "-out", target / "quote.sig",
                        target / "quote.msg"], check=True)
        subprocess.run(["openssl", "pkey", "-in", key, "-pubout", "-out", target / "quote-key.pem"], check=True)


def main(argv):
    algs, events, omit, extends, logged = [], [], set(), [], {}
    selections, quote_hash, key, unsigned = [], "sha256", None, False
    args = iter(argv)
    target = None
    for a in args:
        if a == "--alg":
            name = next(args)
            if name in IDS:
                algs.append((name, IDS[name], hashlib.new(name).digest_size))
            else:
                ident, size = name.split(":")
                algs.append((None, int(ident, 0), int(size)))
        elif a == "--event":
            pcr, kind, text = next(args).split(":", 2)
            events.append((int(pcr), int(kind, 0), text.encode()))
        elif a == "--data":
            number, text = next(args).split(":", 1)
            logged[int(number)] = text.replace("\\0", "\0").encode()
        elif a == "--startup-locality":
            events.append((0, EV_NO_ACTION, b"StartupLocality\0" + bytes([int(next(args))])))
        elif a == "--omit":
            number, name = next(args).split(":")
            omit.add((int(number), name))
        elif a == "--extend":
            pcr, text = next(args).split(":", 1)
            extends.append((int(pcr), text.encode()))
        elif a == "--select":
            name, pcrs = next(args).split(":")
            selections.append((name, [int(p) for p in pcrs.split(",") if p]))
        elif a == "--quote-hash":
            quote_hash = next(args)
        elif a == "--key":
            key = Path(next(args))
        elif a == "--unsigned":
            unsigned = True
        elif a.startswith("-") or target is not None:
            sys.exit(f"measured-boot-fixture: unexpected argument {a}")
        else:
            target = Path(a)
    if target is None:
        sys.exit("measured-boot-fixture: give a directory")
    algs = algs or [("sha256", IDS["sha256"], 32)]

    log = header(algs)
    for number, (pcr, kind, data) in enumerate(events, 1):
        digests = [(ident, hashlib.new(name, data).digest() if name else b"\xa5" * size)
                   for name, ident, size in algs if (number, name) not in omit]
        log += record(pcr, kind, digests, logged.get(number, data))

    text = ""
    values = {}
    measured = [(pcr, data) for pcr, kind, data in events if kind != EV_NO_ACTION] + extends
    for name, _, size in algs:
        if name is None:
            continue
        text += f"  {name}:\n"
        values[name] = []
        for pcr in range(24):
            value = bytes(size) if pcr < 17 or pcr == 23 else b"\xff" * size
            for extended, data in measured:
                if extended == pcr:
                    value = hashlib.new(name, value + hashlib.new(name, data).digest()).digest()
            text += f"    {pcr:<2}: 0x{value.hex().upper()}\n"
            values[name].append(value)

    target.mkdir(parents=True, exist_ok=True)
    (target / "eventlog.bin").write_bytes(log)
    (target / "pcr-values.txt").write_text(text)
    cells = dict.fromkeys((pcr, kind, logged.get(number, data).decode().rstrip("\0"))
                          for number, (pcr, kind, data) in enumerate(events, 1) if kind != EV_NO_ACTION)
    (target / "stages.txt").write_text("# A synthetic list of stages.\n" + "".join(
        f"stage-{n}|event|{pcr}|0x{kind:08x}|{match}|Synthetic\n" for n, (pcr, kind, match) in enumerate(cells, 1)))
    nonce = hashlib.sha256(b"nonce").digest()
    (target / "nonce.bin").write_bytes(nonce)
    selections = selections or [(name, range(24)) for name in values]
    (target / "quote.msg").write_bytes(attestation(selections, values, quote_hash, nonce))
    if not unsigned:
        sign(target, quote_hash, key)


if __name__ == "__main__":
    main(sys.argv[1:])
