"""key-set.py: print the SRK type, curve and hash of a set of SRK public keys.

Run with the pinned SPSDK venv's python (scripts/ahab/spsdk-venv.sh), as
`python -I key-set.py <public key>... [--pqc <public key>...]`, one argument
per SRK public key file (PEM or DER). It reads the keys with SPSDK, signs
nothing and writes nothing, and prints four `name=value` lines, always in this
order:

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

With --pqc the set is hybrid: the keys before it are the ECDSA P-384 SRK
table and the keys after it the ML-DSA SRK table. Two more lines follow:

  pqc_srk_type=ml-dsa the signing algorithm of the second table's records, as
                      rm-layout-check.py names it
  pqc_param=mldsa65   the ML-DSA parameter set, as the -k argument of
                      `nxpcrypto key generate`

ECDSA P-256 gives sha256, P-384 sha384 and P-521 sha512, the hash SPSDK
picks for an SRK record of that curve by default. Only ECDSA sets on those
three curves are held, and ML-DSA-65 and ML-DSA-87 after --pqc. It fails
closed (exit 1, nothing on stdout, one stderr line naming the cause and the
file) on a key it cannot read, a private key, an RSA key, an ML-DSA key before
--pqc, any other key type or curve, and a set whose keys differ in type or
curve; with --pqc also on a classical set that is not P-384, a key after --pqc
whose file does not name ML-DSA (FIPS 204) as its algorithm (a round-3
Dilithium key, a raw key), and ML-DSA keys of different parameter sets. No key,
--pqc twice or without a key on each side, or another option is a usage error
(exit 2).
"""

import sys

from asn1crypto import core as asn1
from asn1crypto import pem as asn1_pem
from spsdk.crypto.keys import (
    EccCurve,
    PrivateKey,
    PublicKey,
    PublicKeyEcc,
    PublicKeyMLDSA,
    PublicKeyRsa,
    SPSDKKeyPassphraseMissing,
    SPSDKWrongKeyPassphrase,
)

USAGE = "usage: key-set.py <public key>... [--pqc <public key>...]"
# Curve: the hash of its SRK records, image hashes and signature prehash.
HASHES = {
    EccCurve.SECP256R1: "sha256",
    EccCurve.SECP384R1: "sha384",
    EccCurve.SECP521R1: "sha512",
}
# NIST level, as SPSDK gives it: the parameter set. These are the levels the
# pinned SPSDK takes in an SRK record for mimx9596 b0; it refuses level 2.
PQC_PARAMS = {3: "mldsa65", 5: "mldsa87"}
# ML-DSA-44, -65 and -87 (FIPS 204), and the arcs of round-3 Dilithium and its
# AES variant. A raw round-3 key has the length of an ML-DSA key and SPSDK
# reads it as one, so only the algorithm the file names tells them apart.
ML_DSA_OIDS = {
    "2.16.840.1.101.3.4.3.17",
    "2.16.840.1.101.3.4.3.18",
    "2.16.840.1.101.3.4.3.19",
}
DILITHIUM_ARCS = ("1.3.6.1.4.1.2.267.7.", "1.3.6.1.4.1.2.267.11.")


class Algorithm(asn1.Sequence):
    """AlgorithmIdentifier; asn1crypto's own holds no post-quantum algorithm."""

    _fields = [
        ("algorithm", asn1.ObjectIdentifier),
        ("parameters", asn1.Any, {"optional": True}),
    ]


class PublicKeyInfo(asn1.Sequence):
    """SubjectPublicKeyInfo (RFC 5280)."""

    _fields = [("algorithm", Algorithm), ("public_key", asn1.BitString)]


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


def read_public(path: str) -> bytes:
    """The bytes of path, or Refused when unreadable or a private key."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as e:
        raise Refused("cannot read %s: %s" % (path, e.strerror or e)) from None
    if is_private(data):
        raise Refused("%s is a private key: an SRK set is public keys only" % path)
    return data


def parse_public(path: str, data: bytes) -> PublicKey:
    """The public key SPSDK reads in data, or Refused."""
    try:
        return PublicKey.parse(data)
    except Exception:  # noqa: BLE001 - every parse failure is one refusal
        raise Refused("cannot read %s: not a public key SPSDK can parse" % path) from None


def algorithm_oid(data: bytes) -> str:
    """The algorithm a PEM or DER public key file names, "" when it names none."""
    try:
        if asn1_pem.detect(data):
            data = asn1_pem.unarmor(data)[2]
        info = PublicKeyInfo.load(data, strict=True)
        return info["algorithm"]["algorithm"].dotted
    except Exception:  # noqa: BLE001 - not a SubjectPublicKeyInfo
        return ""


def key_curve(path: str) -> EccCurve:
    """The curve of the ECDSA public key in path, or Refused naming why not."""
    key = parse_public(path, read_public(path))
    if isinstance(key, PublicKeyRsa):
        raise Refused("%s is an RSA key: only ECDSA SRK sets are held" % path)
    if isinstance(key, PublicKeyMLDSA):
        raise Refused("%s is an ML-DSA key: the ML-DSA keys of a hybrid set go after --pqc" % path)
    if not isinstance(key, PublicKeyEcc):
        raise Refused("%s is a %s key: only ECDSA SRK sets are held" % (path, type(key).__name__))
    if key.curve not in HASHES:
        raise Refused(
            "%s is an ECDSA key on %s: only secp256r1, secp384r1 and secp521r1 are held"
            % (path, key.curve.value)
        )
    return key.curve


def key_pqc_param(path: str) -> str:
    """The parameter set of the ML-DSA public key in path, or Refused naming why not."""
    data = read_public(path)
    oid = algorithm_oid(data)
    if oid.startswith(DILITHIUM_ARCS):
        raise Refused("%s is a round-3 Dilithium key, not ML-DSA (FIPS 204)" % path)
    key = parse_public(path, data)
    if not isinstance(key, PublicKeyMLDSA):
        raise Refused(
            "%s is not an ML-DSA key (%s): only ML-DSA keys go after --pqc"
            % (path, type(key).__name__)
        )
    if oid not in ML_DSA_OIDS:
        raise Refused(
            "%s does not name ML-DSA (FIPS 204) as its algorithm: give the key as PEM or DER"
            " SubjectPublicKeyInfo" % path
        )
    if key.level not in PQC_PARAMS:
        raise Refused(
            "%s is an ML-DSA key of NIST level %d: only %s are held"
            % (path, key.level, " and ".join(PQC_PARAMS.values()))
        )
    return PQC_PARAMS[key.level]


def common(values: list[tuple[str, str]], what: str) -> str:
    """The one value every (path, value) shares, or Refused naming two that differ."""
    first_path, first = values[0]
    for path, other in values[1:]:
        if other != first:
            raise Refused(
                "mixed set: %s is %s, %s is %s: all SRKs of a set share one type and %s"
                % (first_path, first, path, other, what)
            )
    return first


def main() -> int:
    paths, pqc_paths = sys.argv[1:], []
    hybrid = "--pqc" in paths
    if hybrid:
        at = paths.index("--pqc")
        paths, pqc_paths = paths[:at], paths[at + 1 :]
    if (
        not paths
        or (hybrid and not pqc_paths)
        or any(p.startswith("-") for p in paths + pqc_paths)
    ):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        curve = EccCurve(common([(p, key_curve(p).value) for p in paths], "curve"))
        if hybrid and curve != EccCurve.SECP384R1:
            raise Refused(
                "%s is on %s: the classical keys of a hybrid set (--pqc) are secp384r1"
                % (paths[0], curve.value)
            )
        if hybrid:
            pqc_param = common([(p, key_pqc_param(p)) for p in pqc_paths], "parameter set")
    except Refused as e:
        print("key-set.py: %s" % e, file=sys.stderr)
        return 1
    hash_name = HASHES[curve]
    print("srk_type=ecdsa")
    print("curve=%s" % curve.value)
    print("hash_type=%s" % hash_name)
    print("prehash=%s" % hash_name)
    if hybrid:
        print("pqc_srk_type=ml-dsa")
        print("pqc_param=%s" % pqc_param)
    return 0


if __name__ == "__main__":
    sys.exit(main())
