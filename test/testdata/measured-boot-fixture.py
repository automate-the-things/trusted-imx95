#!/usr/bin/env python3
"""Write a synthetic measured-boot capture for the measured-boot-check tests.

Usage: measured-boot-fixture.py [option...] DIR

Writes DIR/eventlog.bin (a crypto-agile event log) and DIR/pcr-values.txt (the
PCR values its replay gives, as tpm2_pcrread prints them). DIR is made when it
does not exist. Options, each repeatable; events are logged in argument order:

  --alg NAME|ID:SIZE     an algorithm of the header: sha1, sha256, sha384 or
                         sha512, or an identifier and a digest size for one no
                         hash exists for (filler digests, no bank in the PCR
                         values). Default: sha256
  --event PCR:TYPE:TEXT  an event; its digests are the hashes of TEXT. Type 3
                         (EV_NO_ACTION) is logged and extends nothing
  --startup-locality N   a startup-locality event of locality N
  --omit EVENT:NAME      leave algorithm NAME out of event EVENT (from 1); its
                         PCR is still extended in that bank
  --extend PCR:TEXT      extend a PCR after the events, with no event logged

The replay here is written apart from the one of scripts/measured-boot-check.py,
so that the two check each other. Standard library only; run with python3 -I.
"""

import hashlib
import struct
import sys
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


def main(argv):
    algs, events, omit, extends = [], [], set(), []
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
        elif a == "--startup-locality":
            events.append((0, EV_NO_ACTION, b"StartupLocality\0" + bytes([int(next(args))])))
        elif a == "--omit":
            number, name = next(args).split(":")
            omit.add((int(number), name))
        elif a == "--extend":
            pcr, text = next(args).split(":", 1)
            extends.append((int(pcr), text.encode()))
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
        log += record(pcr, kind, digests, data)

    text = ""
    measured = [(pcr, data) for pcr, kind, data in events if kind != EV_NO_ACTION] + extends
    for name, _, size in algs:
        if name is None:
            continue
        text += f"  {name}:\n"
        for pcr in range(24):
            value = bytes(size) if pcr < 17 or pcr == 23 else b"\xff" * size
            for extended, data in measured:
                if extended == pcr:
                    value = hashlib.new(name, value + hashlib.new(name, data).digest()).digest()
            text += f"    {pcr:<2}: 0x{value.hex().upper()}\n"

    target.mkdir(parents=True, exist_ok=True)
    (target / "eventlog.bin").write_bytes(log)
    (target / "pcr-values.txt").write_text(text)


if __name__ == "__main__":
    main(sys.argv[1:])
