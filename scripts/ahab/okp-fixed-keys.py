"""Deterministic throwaway inputs for the fixed oem-key-provisioning vectors.

Usage: python -I okp-fixed-keys.py <output directory>

Writes, from fixed public labels only (nothing secret, nothing random):
  srk0.pem .. srk3.pem   P-384 test SRK private keys (PEM, unencrypted)
  srk0.pub .. srk3.pub   their public keys (PEM)
  raw.bin                the 32-byte test key that key_import.tlv wraps
  mksk.hex               the 32-byte test OEM_IMPORT_MK_SK, 64 hex digits

Each value is HKDF-SHA256 (RFC 5869, zero 32-byte salt) of the public input
keying material LABEL with a per-value info string; a private scalar is that
output (47 bytes) plus one, which is below the P-384 group order. Anyone can recompute every
value from this file: these keys protect nothing and are test inputs only, so
the fixtures under test/fixtures/okp-msg carry public data alone and the test
derives MK_SK and the raw key at run time.

Uses the `cryptography` package only (no SPSDK). Exit codes: 0 written, 2 the
output directory is unusable.
"""

import os
import sys

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

LABEL = b"trusted-imx95 okp fixed test vectors v1"


def value(info, length):
    """HKDF-SHA256 of the public label with the given info string."""
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=bytes(32), info=info).derive(LABEL)


def srk(index):
    """The P-384 test SRK number index, from the label."""
    # 47 bytes plus one: in [1, 2^376], below the P-384 group order (about 2^384).
    scalar = int.from_bytes(value(b"srk%d" % index, 47), "big") + 1
    return ec.derive_private_key(scalar, ec.SECP384R1())


def write(path, data):
    with open(path, "wb") as f:
        f.write(data)


def main(argv):
    if len(argv) != 2:
        print("usage: okp-fixed-keys.py <output directory>", file=sys.stderr)
        return 2
    out = argv[1]
    if not os.path.isdir(out):
        print(f"okp-fixed-keys: {out} is not a directory", file=sys.stderr)
        return 2
    for i in range(4):
        key = srk(i)
        write(
            os.path.join(out, f"srk{i}.pem"),
            key.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            ),
        )
        write(
            os.path.join(out, f"srk{i}.pub"),
            key.public_key().public_bytes(
                serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
            ),
        )
    write(os.path.join(out, "raw.bin"), value(b"okp-test-import-key", 32))
    write(os.path.join(out, "mksk.hex"), (value(b"okp-test-mk-sk", 32).hex() + "\n").encode())
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
