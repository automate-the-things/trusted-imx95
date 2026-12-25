"""Test helper for scripts/ahab/key-import-test.sh: two independent steps that do
not use SPSDK (the `cryptography` package only). Test keys only; nothing here
is a production derivation.

  key-import-check.py derive <own private key PEM> <peer public key PEM>
      Print a 32-byte test value as 64 hex digits: HKDF-SHA256 over the ECDH
      shared secret of the two P-256 keys. A throwaway stand-in for an
      OEM_IMPORT_MK_SK agreed with a device key; it is NOT the derivation of any
      real device.

  key-import-check.py check <blob> <MK_SK hex file> <raw key file>
      Check a key_import TLV blob built by SPSDK 3.15.0 (RFC 3394 wrapping,
      CMAC): derive OEM_IMPORT_WRAP_SK and OEM_IMPORT_CMAC_SK from the MK_SK
      (HKDF-SHA256, zero salt, the info strings the SPSDK source uses), check the
      trailing 16-byte CMAC over everything before it, and unwrap the wrapped key
      and compare it with the raw key. The blob's last 16 bytes are the CMAC
      value, the 16 bytes before them are not part of it but the tag and length
      bytes of the signature TLV are; the wrapped key is the TLV before that.

  key-import-check.py kat <vectors JSON>
      Run the three primitives `check` uses (HKDF-SHA256, AES key unwrap,
      AES-CMAC) and the P-256 ECDH the key chain's enclave double uses on
      published known-answer vectors (test/fixtures/okp-kat: RFC 5869
      Appendix A.1, RFC 3394 section 4, RFC 4493 section 4, RFC 5903 section
      8.1) and print one ok/FAIL line per vector.

Exit codes of `check`: 0 valid, 1 CMAC or key mismatch, 2 blob or input unusable.
Exit codes of `kat`: 0 every vector matches, 1 a vector differs, 2 file unusable.
"""

import json
import sys

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import cmac, hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers import algorithms
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.keywrap import InvalidUnwrap, aes_key_unwrap

SIG_LEN = 16
# The identifier octets of the blob's last two items. SPSDK 3.15.0
# spsdk/image/ahab/tlv.py, KeyImportTLV: KiEncryptedPrk (the wrapped key) has
# TAG 21 and KiSignature (the CMAC) TAG 30, both via Ki: application class,
# primitive, so each identifier octet is 0x40 | TAG.
WRAPPED_TAG = 0x40 | 21
SIG_TAG = 0x40 | 30
# The HKDF info strings of OEM_IMPORT_WRAP_SK and OEM_IMPORT_CMAC_SK, as the
# SPSDK source uses them.
WRAP_INFO = b"oemelefwkeyimportwrap256"
CMAC_INFO = b"oemelefwkeyimportcmac256"


def hkdf_sha256(ikm, salt, info, length):
    """HKDF-SHA256 (RFC 5869): the general form the known-answer test drives."""
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=info).derive(ikm)


def hkdf(ikm, info):
    """The import path's HKDF: zero 32-byte salt, 32-byte output."""
    return hkdf_sha256(ikm, bytes(32), info, 32)


def unwrap(kek, wrapped):
    """AES key unwrap (RFC 3394); raises InvalidUnwrap on an integrity failure."""
    return aes_key_unwrap(kek, wrapped)


def cmac_tag(key, msg):
    """AES-CMAC (RFC 4493): the 16-byte tag of msg under key."""
    c = cmac.CMAC(algorithms.AES(key))
    c.update(msg)
    return c.finalize()


def cmac_ok(key, msg, tag):
    """True when tag is the AES-CMAC of msg under key (constant-time compare)."""
    c = cmac.CMAC(algorithms.AES(key))
    c.update(msg)
    try:
        c.verify(tag)
    except InvalidSignature:
        return False
    return True


def derive(own_path, peer_path):
    own = serialization.load_pem_private_key(open(own_path, "rb").read(), password=None)
    peer = serialization.load_pem_public_key(open(peer_path, "rb").read())
    if not isinstance(own.curve, ec.SECP256R1) or not isinstance(peer.curve, ec.SECP256R1):
        raise ValueError("P-256 keys expected")
    secret = own.exchange(ec.ECDH(), peer)
    print(hkdf(secret, b"okp-test-mk-sk").hex())


def find_wrapped(blob):
    """The wrapped key: the value of the TLV just before the signature TLV.

    Walk the (tag, length, value) items from the start; short and long (0x81)
    length forms as SPSDK writes them.
    """
    items = []
    i = 0
    while i < len(blob):
        start = i
        i += 1
        n = blob[i]
        i += 1
        if n == 0x81:
            n = blob[i]
            i += 1
        elif n > 0x81:
            raise ValueError("unsupported length form")
        items.append((start, i, blob[i : i + n]))
        i += n
    if i != len(blob) or len(items) < 2:
        raise ValueError("blob is not a sequence of TLVs")
    return items


def check(blob_path, mksk_path, raw_path):
    blob = open(blob_path, "rb").read()
    mksk = bytes.fromhex(open(mksk_path).read().strip().removeprefix("0x"))
    raw = open(raw_path, "rb").read()
    items = find_wrapped(blob)
    sig_start, sig_value_start, sig = items[-1]
    wrapped = items[-2][2]
    if blob[sig_start] != SIG_TAG or blob[items[-2][0]] != WRAPPED_TAG:
        raise ValueError("last two TLVs are not the wrapped key and the signature")
    if len(sig) != SIG_LEN:
        raise ValueError("signature TLV is not 16 bytes")
    wrap_sk = hkdf(mksk, WRAP_INFO)
    cmac_sk = hkdf(mksk, CMAC_INFO)
    if not cmac_ok(cmac_sk, blob[:-SIG_LEN], sig):
        print("key-import-check: CMAC mismatch")
        return 1
    try:
        plain = unwrap(wrap_sk, wrapped)
    except InvalidUnwrap:
        print("key-import-check: unwrap failed")
        return 1
    if plain != raw:
        print("key-import-check: unwrapped key differs from the raw key")
        return 1
    print("key-import-check: CMAC valid, wrapped key unwraps to the raw key")
    return 0


def p256_point(x, y):
    """The P-256 public key at (x, y); raises ValueError off the curve."""
    return ec.EllipticCurvePublicNumbers(int.from_bytes(x, "big"), int.from_bytes(y, "big"), ec.SECP256R1()).public_key()


def ecdh_p256_ok(v):
    """ECDH on P-256 (RFC 5903 section 8.1 layout): each private key gives its
    public point and both sides agree on the shared x coordinate."""
    h = bytes.fromhex
    try:
        i = ec.derive_private_key(int.from_bytes(h(v["i"]), "big"), ec.SECP256R1())
        r = ec.derive_private_key(int.from_bytes(h(v["r"]), "big"), ec.SECP256R1())
        gi = p256_point(h(v["gix"]), h(v["giy"]))
        gr = p256_point(h(v["grx"]), h(v["gry"]))
    except ValueError:
        return False
    want = h(v["girx"])
    return (
        i.public_key().public_numbers() == gi.public_numbers()
        and r.public_key().public_numbers() == gr.public_numbers()
        and i.exchange(ec.ECDH(), gr) == want
        and r.exchange(ec.ECDH(), gi) == want
    )


def kat_one(v):
    """Run one known-answer vector; True when the primitive gives the expected bytes."""
    h = bytes.fromhex
    kind = v["primitive"]
    if kind == "hkdf-sha256":
        return hkdf_sha256(h(v["ikm"]), h(v["salt"]), h(v["info"]), v["length"]) == h(v["okm"])
    if kind == "aes-key-unwrap":
        try:
            return unwrap(h(v["kek"]), h(v["wrapped"])) == h(v["key_data"])
        except InvalidUnwrap:
            return False
    if kind == "aes-cmac":
        tag = h(v["tag"])
        return cmac_tag(h(v["key"]), h(v["message"])) == tag and cmac_ok(h(v["key"]), h(v["message"]), tag)
    if kind == "ecdh-p256":
        return ecdh_p256_ok(v)
    raise ValueError(f"unknown primitive {kind!r}")


def kat(path):
    vectors = json.load(open(path))["vectors"]
    if not vectors:
        raise ValueError("no vectors")
    failed = 0
    for v in vectors:
        good = kat_one(v)
        print(f"{'ok' if good else 'FAIL'} {v['name']} ({v['source']})")
        failed += not good
    return 1 if failed else 0


def main(argv):
    try:
        if len(argv) == 4 and argv[1] == "derive":
            derive(argv[2], argv[3])
            return 0
        if len(argv) == 5 and argv[1] == "check":
            return check(argv[2], argv[3], argv[4])
        if len(argv) == 3 and argv[1] == "kat":
            return kat(argv[2])
    except (OSError, ValueError, IndexError, KeyError, TypeError) as e:
        print(f"key-import-check: {e}", file=sys.stderr)
        return 2
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
