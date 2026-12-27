"""Independent check of the container signatures of an AHAB signed message or container.

Usage: python -I msg-sig-check.py <message.bin> <signer public key PEM> [<ML-DSA signer public key>]

Never uses SPSDK's container or message parser: the offsets come from the
container header and the signature block of the file itself. With two arguments
it does not use SPSDK at all: the signature is checked with the `cryptography`
package (OpenSSL) against the given public key. The third argument, for a
container with two SRK tables (a hybrid set: ECDSA, then ML-DSA), adds the check
of the ML-DSA signature; only then is SPSDK's ML-DSA key class imported, to read
that key. Added because `nxpimage signed-msg verify` of the pinned SPSDK did not
reject a flipped signature byte (docs/oem-key-provisioning/key-exchange-msg.md).

Layout read (little endian), as written by SPSDK 3.15.0 for a container v2
(IMX95RM §13.5):
  container header: byte 12..13 = signature block offset
  signature block (at that offset): +1..+2 = its length, +6..+7 = SRK table
    array offset in the block, +8..+9 = signature offset in the block
  SRK table array: +3 = tag 0x5a, +4 = number of SRK tables, from +8 on each
    table (+1..+2 = its length, four records from +4 on) and the SRK data after
    it (+1..+2 = its length)
  SRK record: +0 = tag 0xe1, +1..+2 = its length, +3 = algorithm (0xd2 ML-DSA),
    +4 = hash
  signature (at block + signature offset): 8-byte header (+1..+2 = its length,
    +3 = tag 0xd8), then r || s
  second signature, with two SRK tables: where the first one ends, the same
    header, then the ML-DSA signature
The signed data of both signatures are the bytes from 0 up to the first
signature (block start plus signature offset), the whole message before it. The
ML-DSA message is the digest of those bytes, not the bytes: with the hash the
used SRK's record in the second table names (SPSDK 3.15.0 writes SHA-384 for
ML-DSA-65 and SHA-512 for ML-DSA-87).

Exit codes: 0 every signature valid; 1 a signature invalid, each one named; 2
message or key unusable, two SRK tables without the third argument, or the third
argument with one SRK table.
"""

import hashlib
import struct
import sys

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils

SIG_HEADER = 8
TAG_SRK_ARRAY = 0x5A
TAG_SRK_RECORD = 0xE1
TAG_SIGNATURE = 0xD8
ALG_MLDSA = 0xD2
RECORD_HASH = {0: "sha256", 1: "sha384", 2: "sha512", 4: "sha3_256", 5: "sha3_384", 6: "sha3_512"}
USAGE = "usage: msg-sig-check.py <message.bin> <signer public key PEM> [<ML-DSA signer public key>]"


def srk_tables(data, block):
    """The number of SRK tables the container's SRK table array states."""
    (srk_off,) = struct.unpack_from("<H", data, block + 6)
    tag, count = struct.unpack_from("<BB", data, block + srk_off + 3)
    if srk_off == 0 or tag != TAG_SRK_ARRAY:
        raise ValueError("no SRK table array in the signature block")
    return count


def mldsa_hash(data, block):
    """The hash the used SRK's record in the second SRK table names."""
    (srk_off,) = struct.unpack_from("<H", data, block + 6)
    at = block + srk_off + 8
    for _ in range(2):  # the first table, then its SRK data
        at += struct.unpack_from("<H", data, at + 1)[0]
    at += 4
    used = (data[4] >> 4) & 3  # container flags, bits 5:4
    for _ in range(used):
        at += struct.unpack_from("<H", data, at + 1)[0]
    tag, _, alg, hash_id = struct.unpack_from("<BHBB", data, at)
    if tag != TAG_SRK_RECORD or alg != ALG_MLDSA:
        raise ValueError("the second SRK table holds no ML-DSA record for the used SRK")
    if hash_id not in RECORD_HASH:
        raise ValueError(f"the ML-DSA SRK record names an unknown hash ({hash_id})")
    return RECORD_HASH[hash_id]


def second_signature(data, block, first, first_len):
    """(offset, bytes) of the second signature, which starts where the first ends."""
    (length,) = struct.unpack_from("<H", data, first + 1)
    if data[first + 3] != TAG_SIGNATURE or length != SIG_HEADER + first_len:
        raise ValueError("the first signature is not an ECDSA signature of the key's curve")
    at = first + length
    (length, tag) = struct.unpack_from("<HB", data, at + 1)
    (block_len,) = struct.unpack_from("<H", data, block + 1)
    if tag != TAG_SIGNATURE or length <= SIG_HEADER:
        raise ValueError("no second signature after the first")
    if at + length > min(block + block_len, len(data)):
        raise ValueError("second signature outside the signature block")
    return at + SIG_HEADER, data[at + SIG_HEADER : at + length]


def load_mldsa(path):
    """The ML-DSA public key in path, read with SPSDK's key class."""
    from spsdk.crypto.keys import PublicKey, PublicKeyMLDSA
    from spsdk.exceptions import SPSDKError

    try:
        key = PublicKey.load(path)
    except SPSDKError as e:
        raise ValueError(f"{path}: not a public key SPSDK can read") from e
    if not isinstance(key, PublicKeyMLDSA):
        raise ValueError(f"{path}: not an ML-DSA public key")
    return key.key


def main(argv):
    if len(argv) not in (3, 4):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        data = open(argv[1], "rb").read()
        pub = serialization.load_pem_public_key(open(argv[2], "rb").read())
        if not isinstance(pub, ec.EllipticCurvePublicKey):
            raise ValueError("not an EC key")
        size = (pub.curve.key_size + 7) // 8
        (block,) = struct.unpack_from("<H", data, 12)
        (sig_off,) = struct.unpack_from("<H", data, block + 8)
        signed_end = block + sig_off
        raw = data[signed_end + SIG_HEADER : signed_end + SIG_HEADER + 2 * size]
        if len(raw) != 2 * size:
            raise ValueError("signature outside the message")
        tables = srk_tables(data, block)
        if tables not in (1, 2):
            raise ValueError(f"{tables} SRK tables, want one or two")
        if tables == 2 and len(argv) == 3:
            raise ValueError("two SRK tables: give the ML-DSA signer public key as well")
        if tables == 1 and len(argv) == 4:
            raise ValueError("one SRK table: there is no signature for the ML-DSA signer public key")
        if tables == 2:
            pqc_pub = load_mldsa(argv[3])
            pqc_digest = hashlib.new(mldsa_hash(data, block), data[:signed_end]).digest()
            pqc_at, pqc_raw = second_signature(data, block, signed_end, 2 * size)
    except (OSError, ValueError, struct.error) as e:
        print(f"msg-sig-check: {e}", file=sys.stderr)
        return 2
    r = int.from_bytes(raw[:size], "big")
    s = int.from_bytes(raw[size:], "big")
    algo = {256: hashes.SHA256(), 384: hashes.SHA384(), 521: hashes.SHA512()}[pub.curve.key_size]
    invalid = []
    try:
        pub.verify(utils.encode_dss_signature(r, s), data[:signed_end], ec.ECDSA(algo))
    except InvalidSignature:
        invalid.append("ECDSA")
    where = f"signature at offset {signed_end + SIG_HEADER}"
    if tables == 2:
        try:
            pqc_pub.verify(pqc_raw, pqc_digest)
        except InvalidSignature:
            invalid.append("ML-DSA")
        where += f"; ML-DSA signature at offset {pqc_at}"
    for name in invalid:
        print(f"msg-sig-check: invalid signature ({name})")
    if invalid:
        return 1
    print(f"msg-sig-check: valid; {where}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
