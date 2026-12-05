#!/usr/bin/env python3
"""The deny-list of public test SRKs (scripts/ahab/srk-denylist.txt).

scripts/ahab/okp-fixed-keys.py derives four P-384 test SRKs from a public
label: anyone can recompute their private keys. Their public keys and the
SRK table hash of the four must never be signed with or reach a device's SRK
fuses. This tool reads public data only and writes nothing.

Usage:
  srk-denylist.py check [--srk-hash HEX] [PEM ...]
      Each PEM is a public key or a certificate. Exit 0 when no key and no
      hash is on the deny-list ("srk-denylist: OK"), 1 when one is
      ("srk-denylist: REFUSED ..."), 2 on unreadable input. There is no
      override.
  srk-denylist.py derive DIR
      Print the "pubkey-sha256" lines of DIR/srk0.pub .. DIR/srk3.pub (used by
      scripts/ahab/srk-denylist-regen.sh to rebuild the list).

A deny-list line is "<kind> <hex> <note...>": kind "pubkey-sha256" is the
SHA-256 of the DER SubjectPublicKeyInfo of one key, kind "srk-table-hash" is
the SHA-512 SRK table hash srk-hash.py prints for the four keys. Hex compares
case-insensitively. "#" starts a comment line.
"""

import hashlib
import os
import sys

LIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "srk-denylist.txt")
KINDS = {"pubkey-sha256": 64, "srk-table-hash": 128}


def load(path=LIST):
    """The deny-list as {kind: {hex: note}}; ValueError when it is malformed."""
    out = {kind: {} for kind in KINDS}
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split(None, 2)
            if len(parts) < 2 or parts[0] not in KINDS:
                raise ValueError(f"{path}:{n}: want '<kind> <hex> [note]', kind one of {sorted(KINDS)}")
            kind, value = parts[0], parts[1].upper()
            if len(value) != KINDS[kind] or any(c not in "0123456789ABCDEF" for c in value):
                raise ValueError(f"{path}:{n}: {kind} needs {KINDS[kind]} hex digits")
            out[kind][value] = parts[2] if len(parts) > 2 else ""
    if not out["pubkey-sha256"] or not out["srk-table-hash"]:
        raise ValueError(f"{path}: the deny-list holds no key or no SRK table hash")
    return out


def normalise_hash(value):
    """An SRK table hash as 128 upper-case hex digits.

    Leading and trailing whitespace and one optional 0x/0X prefix are removed;
    anything else that is not exactly 128 hex digits (a ':'-split fuse-word
    form, inner spaces, a short or long value, a non-string) raises ValueError,
    so a malformed hash is refused rather than looked up and passed.
    """
    if not isinstance(value, str):
        raise ValueError("an SRK table hash must be a string of 128 hex digits")
    text = value.strip()
    if text[:2] in ("0x", "0X"):
        text = text[2:]
    want = KINDS["srk-table-hash"]
    if len(text) != want or any(c not in "0123456789abcdefABCDEF" for c in text):
        raise ValueError(f"an SRK table hash must be exactly {want} hex digits (an optional 0x prefix aside)")
    return text.upper()


def denied_hash(value, denylist):
    """The note of a deny-listed SRK table hash, or None.

    Raises ValueError when value is not exactly 128 hex digits (normalise_hash):
    callers refuse it.
    """
    return denylist["srk-table-hash"].get(normalise_hash(value))


def spki_sha256(pem):
    """SHA-256 of the DER SubjectPublicKeyInfo of a PEM public key or certificate."""
    from cryptography import x509
    from cryptography.hazmat.primitives import serialization

    if b"PRIVATE KEY" in pem:
        raise ValueError("a private key; give the public key")
    if b"-----BEGIN CERTIFICATE-----" in pem:
        key = x509.load_pem_x509_certificate(pem).public_key()
    else:
        key = serialization.load_pem_public_key(pem)
    der = key.public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
    return hashlib.sha256(der).hexdigest().upper()


def check(argv):
    srk_hash = None
    if argv[:1] == ["--srk-hash"]:
        if len(argv) < 2:
            print("srk-denylist: --srk-hash needs a value", file=sys.stderr)
            return 2
        srk_hash, argv = argv[1], argv[2:]
    if srk_hash is None and not argv:
        print("usage: srk-denylist.py check [--srk-hash HEX] [PEM ...]", file=sys.stderr)
        return 2
    try:
        denylist = load()
    except (OSError, ValueError) as err:
        print(f"srk-denylist: cannot read the deny-list: {err}", file=sys.stderr)
        return 2
    refused = []
    if srk_hash is not None:
        try:
            note = denied_hash(srk_hash, denylist)
        except ValueError as err:
            refused.append(f"SRK table hash {srk_hash!r} is malformed: {err}")
        else:
            if note is not None:
                refused.append(f"SRK table hash {srk_hash} is deny-listed ({note})")
    for path in argv:
        try:
            with open(path, "rb") as fh:
                digest = spki_sha256(fh.read())
        except (OSError, ValueError) as err:
            print(f"srk-denylist: {path}: {err}", file=sys.stderr)
            return 2
        note = denylist["pubkey-sha256"].get(digest)
        if note is not None:
            refused.append(f"{path} is a deny-listed public test SRK ({note})")
    for line in refused:
        print(f"srk-denylist: REFUSED {line}: its private key is public; never sign with it or fuse it")
    if refused:
        return 1
    print("srk-denylist: OK, no deny-listed SRK")
    return 0


def derive(argv):
    if len(argv) != 1 or not os.path.isdir(argv[0]):
        print("usage: srk-denylist.py derive DIR", file=sys.stderr)
        return 2
    for i in range(4):
        with open(os.path.join(argv[0], f"srk{i}.pub"), "rb") as fh:
            print(f"pubkey-sha256 {spki_sha256(fh.read())} okp-fixed-keys.py srk{i}")
    return 0


def main(argv):
    if len(argv) >= 2 and argv[1] == "check":
        return check(argv[2:])
    if len(argv) >= 2 and argv[1] == "derive":
        return derive(argv[2:])
    print("usage: srk-denylist.py check [--srk-hash HEX] [PEM ...] | derive DIR", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
