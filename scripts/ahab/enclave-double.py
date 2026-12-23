"""Host-only enclave double for scripts/ahab/key-chain-test.sh.

Plays the device side of the OEM key import on the host, with the
`cryptography` package only (no SPSDK import), so the chain built by the
pinned SPSDK is checked by code that does not share SPSDK's implementation.
It matches SPSDK with itself, not the vendor's specification of the enclave,
and proves nothing about a device. Test keys only.

  enclave-double.py <own private key PEM> <key_exchange_req message>
                    <OEM public key PEM> <key_import blob> <expected SHA-256 file>

Steps, each refusing with "enclave-double: refused at <step>":
  message  the signed message carries the ECDH HKDF SHA256 KEY IMPORT
           algorithm, a salt flag the double can serve (bit 1, the SRK
           hash salt, is refused: the double holds no SRK hash) and a zero
           user fixed info digest (a non-zero one is refused: SPSDK derives
           with the plaintext fixed info, which the message does not carry)
  digest   the message's peer public key digest is SHA-256 of the given OEM
           public key's X and Y; checked before any derivation
  tlv      the blob's last two items carry the wrapped-key and signature tags
           (key-import-check.py WRAPPED_TAG, SIG_TAG)
  cmac     derive the master key (ECDH, then HKDF-SHA256), the wrap and CMAC
           keys from it, and check the blob's trailing CMAC
  unwrap   AES key unwrap (RFC 3394) of the wrapped key
  key      the unwrapped key's SHA-256 equals the expected one

Exit codes: 0 accepted, 1 refused, 2 input unusable. Prints no key, master key
or shared secret.

The layout and constants follow the SPSDK 3.15.0 source by file:
spsdk/image/ahab/signed_msg.py (MessageKeyExchange: payload layout, the
derivation and its salts), spsdk/crypto/hkdf.py (HKDF-SHA256) and
spsdk/crypto/keys.py (PublicKeyEcc.key_hash: SHA-256 over X then Y).
"""

import hashlib
import hmac
import importlib.util
import os
import struct
import sys

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.keywrap import InvalidUnwrap

# The helper next to this file; no bytecode cache is written into the clone.
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    "key_import_check", os.path.join(os.path.dirname(os.path.abspath(__file__)), "key-import-check.py")
)
kic = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(kic)

# Signed message (container version 2): the u16 at byte 12 is the signature
# block offset; the key exchange payload is the PAYLOAD_LEN bytes before it.
BLOCK_OFFSET_AT = 12
PAYLOAD_LEN = 108
ALGORITHM_AT = 8  # u32, in the payload
SALT_FLAGS_AT = 14  # u16, in the payload
PEER_DIGEST_FROM_END = 64  # input_peer_public_key_digest, 32 bytes
FIXED_INFO_FROM_END = 32  # SHA-256 of input_user_fixed_info, or zero, 32 bytes
ECDH_HKDF_SHA256_KEY_IMPORT = 0x09020109
SALT_PEER_DIGEST = 0x01
SALT_SRKH = 0x02
WRAP_INFO = b"oemelefwkeyimportwrap256"
CMAC_INFO = b"oemelefwkeyimportcmac256"


class Refused(Exception):
    pass


def p256_xy(pub):
    if not isinstance(pub.curve, ec.SECP256R1):
        raise ValueError("P-256 key expected")
    n = pub.public_numbers()
    return n.x.to_bytes(32, "big") + n.y.to_bytes(32, "big")


def parse_message(msg):
    if len(msg) < BLOCK_OFFSET_AT + 2:
        raise ValueError("message too short")
    (block,) = struct.unpack_from("<H", msg, BLOCK_OFFSET_AT)
    if block < PAYLOAD_LEN or block > len(msg):
        raise ValueError("signature block offset out of range")
    payload = msg[block - PAYLOAD_LEN : block]
    (alg,) = struct.unpack_from("<I", payload, ALGORITHM_AT)
    (salt_flags,) = struct.unpack_from("<H", payload, SALT_FLAGS_AT)
    peer = payload[PAYLOAD_LEN - PEER_DIGEST_FROM_END : PAYLOAD_LEN - PEER_DIGEST_FROM_END + 32]
    info = payload[PAYLOAD_LEN - FIXED_INFO_FROM_END :]
    return alg, salt_flags, peer, info


def accept(own_path, msg_path, oem_path, blob_path, want_path):
    own = serialization.load_pem_private_key(open(own_path, "rb").read(), password=None)
    oem = serialization.load_pem_public_key(open(oem_path, "rb").read())
    msg = open(msg_path, "rb").read()
    blob = open(blob_path, "rb").read()
    want = bytes.fromhex(open(want_path).read().split()[0])
    if not isinstance(own, ec.EllipticCurvePrivateKey) or not isinstance(own.curve, ec.SECP256R1):
        raise ValueError("P-256 private key expected")

    alg, salt_flags, peer_digest, fixed_info = parse_message(msg)
    if alg != ECDH_HKDF_SHA256_KEY_IMPORT or salt_flags & ~SALT_PEER_DIGEST or any(fixed_info):
        raise Refused("message")
    if not hmac.compare_digest(peer_digest, hashlib.sha256(p256_xy(oem)).digest()):
        raise Refused("digest")

    items = kic.find_wrapped(blob)
    sig = items[-1][2]
    wrapped = items[-2][2]
    if blob[items[-1][0]] != kic.SIG_TAG or blob[items[-2][0]] != kic.WRAPPED_TAG:
        raise Refused("tlv")
    if len(sig) != kic.SIG_LEN:
        raise ValueError("signature TLV is not 16 bytes")

    shared = own.exchange(ec.ECDH(), oem)
    salt = peer_digest if salt_flags & SALT_PEER_DIGEST else bytes(32)
    mk = kic.hkdf_sha256(shared, salt, b"", 32)
    wrap_sk = kic.hkdf(mk, WRAP_INFO)
    cmac_sk = kic.hkdf(mk, CMAC_INFO)

    if not kic.cmac_ok(cmac_sk, blob[: -kic.SIG_LEN], sig):
        raise Refused("cmac")
    try:
        key = kic.unwrap(wrap_sk, wrapped)
    except InvalidUnwrap:
        raise Refused("unwrap") from None
    if not hmac.compare_digest(hashlib.sha256(key).digest(), want):
        raise Refused("key")


def main(argv):
    if len(argv) != 6:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        accept(*argv[1:])
    except Refused as r:
        print(f"enclave-double: refused at {r}")
        return 1
    except (OSError, ValueError, IndexError, TypeError, struct.error) as e:
        print(f"enclave-double: {e}", file=sys.stderr)
        return 2
    print("enclave-double: accepted, the unwrapped key matches")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
