"""key-set.py: print the SRK type, curve and hash of a set of SRK public keys.

Run with the pinned SPSDK venv's python (scripts/ahab/spsdk-venv.sh), as
`python -I key-set.py <public key>...`, one argument per SRK public key file
(PEM or DER). It reads the keys with SPSDK, signs nothing and writes nothing,
and prints four `name=value` lines, always in this order:

  srk_type=ecdsa      the SRK record's signing algorithm: SPSDK's
                      AHABSignAlgorithm label (ECDSA) in lower case, as
                      rm-layout-check.py names it; SPSDK sets it from the
                      keys of the container's srk_table srk_array
  curve=secp384r1     the curve, as SPSDK's EccCurve value and the -k
                      argument of `nxpcrypto key generate`
  hash_type=sha384    the value of each image entry's hash_type (and of
                      srk_table hash_algorithm) in the AHAB configuration
  prehash=sha384      the prehash= value of the signature provider string
                      (signer: type=proxy;...;prehash=<hash>)

ECDSA P-256 gives sha256, P-384 sha384 and P-521 sha512, the hash SPSDK
picks for an SRK record of that curve by default. Only ECDSA sets on those
three curves are held. It fails closed (exit 1, nothing on stdout, one
stderr line naming the cause and the file) on a key it cannot read, a
private key, an RSA key, an ML-DSA (or Dilithium) key, whose SRK sets
belong to the pq-ahab row, any other key type or curve, and a set whose
keys differ in type or curve. No argument, or an option, is a usage error
(exit 2).
"""

import sys

from spsdk.crypto.keys import (
    EccCurve,
    PrivateKey,
    PublicKey,
    PublicKeyDilithium,
    PublicKeyEcc,
    PublicKeyMLDSA,
    PublicKeyRsa,
    SPSDKKeyPassphraseMissing,
    SPSDKWrongKeyPassphrase,
)

USAGE = "usage: key-set.py <public key>..."
# Curve: the hash of its SRK records, image hashes and signature prehash.
HASHES = {
    EccCurve.SECP256R1: "sha256",
    EccCurve.SECP384R1: "sha384",
    EccCurve.SECP521R1: "sha512",
}


class Refused(Exception):
    """A key or a set this tool does not hold; the message names the cause."""


def is_private(data: bytes) -> bool:
    """True when data holds a private key, plain or passphrase-protected."""
    if b"PRIVATE KEY-----" in data:
        return True
    try:
        PrivateKey.parse(data)
    except (SPSDKKeyPassphraseMissing, SPSDKWrongKeyPassphrase):
        return True
    except Exception:  # noqa: BLE001 - anything SPSDK cannot parse as private
        return False
    return True


def key_curve(path: str) -> EccCurve:
    """The curve of the ECDSA public key in path, or Refused naming why not."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as e:
        raise Refused("cannot read %s: %s" % (path, e.strerror or e)) from None
    if is_private(data):
        raise Refused("%s is a private key: an SRK set is public keys only" % path)
    try:
        key = PublicKey.parse(data)
    except Exception:  # noqa: BLE001 - every parse failure is one refusal
        raise Refused("cannot read %s: not a public key SPSDK can parse" % path) from None
    if isinstance(key, PublicKeyRsa):
        raise Refused("%s is an RSA key: only ECDSA SRK sets are held" % path)
    if isinstance(key, (PublicKeyMLDSA, PublicKeyDilithium)):
        raise Refused("%s is an ML-DSA key: ML-DSA SRK sets belong to the pq-ahab row" % path)
    if not isinstance(key, PublicKeyEcc):
        raise Refused("%s is a %s key: only ECDSA SRK sets are held" % (path, type(key).__name__))
    if key.curve not in HASHES:
        raise Refused(
            "%s is an ECDSA key on %s: only secp256r1, secp384r1 and secp521r1 are held"
            % (path, key.curve.value)
        )
    return key.curve


def main() -> int:
    paths = sys.argv[1:]
    if not paths or any(p.startswith("-") for p in paths):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        curves = [(p, key_curve(p)) for p in paths]
    except Refused as e:
        print("key-set.py: %s" % e, file=sys.stderr)
        return 1
    first_path, curve = curves[0]
    for path, other in curves[1:]:
        if other != curve:
            print(
                "key-set.py: mixed set: %s is %s, %s is %s: all SRKs of a set share one type and curve"
                % (first_path, curve.value, path, other.value),
                file=sys.stderr,
            )
            return 1
    hash_name = HASHES[curve]
    print("srk_type=ecdsa")
    print("curve=%s" % curve.value)
    print("hash_type=%s" % hash_name)
    print("prehash=%s" % hash_name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
