"""test-hsm.py: a TEST stand-in for the HSM that holds the AHAB signing key.

AN14471's model for the custody of the signing keys (AN14471 §3.1, §3.6): the
private key stays in the HSM; the build sends what is to be signed and gets a
signature back. go-xkms is that custody on the real path. This script is a
throwaway stand-in, for scripts/ahab/hsm-sign-test.sh only: it serves SPSDK's
`proxy` signature provider protocol (API 2.0: GET <prefix>/sign,
/signature_length, /verify_public_key) on 127.0.0.1 for ONE private key it
reads from its own directory, which the build never sees.

    python -I test-hsm.py <key.pem> <port-file> <log-file>

It binds an ephemeral port on 127.0.0.1, writes the port to <port-file> once
it listens, and appends one line per request to <log-file>. The key is ECDSA
P-256 or P-384, or ML-DSA-65 or ML-DSA-87; any other key is refused at start.
Run it with the pinned SPSDK venv's python (it uses the `cryptography` package
that venv pins and, for an ML-DSA key, SPSDK's key class). Not a production
signer.

An ECDSA key signs only a pre-hashed digest of its curve's hash ("prehashed":
"sha256", 32 bytes, for P-256; "prehashed": "sha384", 48 bytes, for P-384), so
it never sees the container.

An ML-DSA key signs only the whole data ("prehashed": null). What the `proxy`
provider of the pinned SPSDK 3.15.0 sends does not depend on the key type, only
on its `prehash` option: without it, the whole data and "prehashed": null; with
prehash=<hash>, the digest and "prehashed": "<hash>". An ML-DSA signer's
provider string therefore has no `prehash`, and the signer is sent the signed
part of the container. SPSDK's ML-DSA signature of data is not ML-DSA over the
data itself: its key class hashes the data and signs that digest as the ML-DSA
message (empty context). For a container the hash is the one the SRK record
names: SHA-384 for ML-DSA-65, SHA-512 for ML-DSA-87. This signer signs that
digest; a check of its signature must name the hash, as the key class's own
default is SHA-384 for both.
"""

import hashlib
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils

# The curves a key may be on, each with the hash its digests must be of.
CURVE_HASH = {
    "secp256r1": ("sha256", hashes.SHA256),
    "secp384r1": ("sha384", hashes.SHA384),
}
# The ML-DSA parameter sets, by the key's NIST level: the name `nxpcrypto key
# generate -k` takes, and the hash of the digest that is signed. As in the pinned
# SPSDK 3.15.0: spsdk/image/ahab/ahab_srk.py (_get_mldsa_parameters) writes that
# hash into the SRK record, spsdk/image/ahab/ahab_sign_block.py verifies a
# container signature with the record's hash. Level 2 (ML-DSA-44) has no record.
MLDSA_LEVEL = {3: ("mldsa65", "sha384"), 5: ("mldsa87", "sha512")}
PREFIX = "/api"


def load_key(path):
    with open(path, "rb") as f:
        key = serialization.load_pem_private_key(f.read(), password=None)
    if isinstance(key, ec.EllipticCurvePrivateKey):
        if key.curve.name in CURVE_HASH:
            return EcdsaSigner(key)
    else:
        # Imported only here: an ECDSA signer does not need SPSDK.
        from spsdk.crypto.keys import PrivateKey, PrivateKeyMLDSA

        key = PrivateKey.load(path)
        if isinstance(key, PrivateKeyMLDSA) and key.level in MLDSA_LEVEL:
            return MlDsaSigner(key)
    raise SystemExit(
        "test-hsm: the key must be an ECDSA P-256 or P-384 private key"
        " or an ML-DSA-65 or ML-DSA-87 private key"
    )


class Refused(Exception):
    """A sign request the key does not serve: the log's reason, the client's."""

    def __init__(self, reason, error):
        super().__init__(reason)
        self.reason = reason
        self.error = error


class EcdsaSigner:
    """Signs a pre-hashed digest of the curve's hash."""

    def __init__(self, key):
        self.key = key
        self.public_key = key.public_key()
        # Raw r||s: two integers of the curve's size (32 bytes on P-256, 48 on P-384).
        self.sig_len = 2 * ((key.curve.key_size + 7) // 8)
        self.hash_name, self.hash_cls = CURVE_HASH[key.curve.name]

    def sign(self, req):
        """The signature and the log line of one sign request."""
        if req.get("prehashed") != self.hash_name:
            raise Refused(
                "not a pre-hashed %s digest" % self.hash_name,
                "only pre-hashed %s digests are signed" % self.hash_name,
            )
        digest = hex_data(req)
        if len(digest) != self.hash_cls.digest_size:
            raise Refused(
                "digest of %d bytes" % len(digest),
                "the digest must be %d bytes" % self.hash_cls.digest_size,
            )
        sig = self.key.sign(digest, ec.ECDSA(utils.Prehashed(self.hash_cls())))
        return sig, "sign %s %s" % (self.hash_name, digest.hex())


class MlDsaSigner:
    """Signs the whole data with SPSDK's ML-DSA key class (see the header)."""

    def __init__(self, key):
        self.key = key
        self.public_key = key.key.public_key()
        self.sig_len = key.signature_size
        self.param, self.hash_name = MLDSA_LEVEL[key.level]

    def sign(self, req):
        """The signature and the log line of one sign request."""
        if req.get("prehashed") is not None:
            raise Refused(
                "a pre-hashed digest for an ML-DSA key",
                "an ML-DSA key signs the whole data, not a pre-hashed digest",
            )
        data = hex_data(req)
        if not data:
            raise Refused("no data for an ML-DSA key", "the data must be non-empty hex")
        line = "sign ml-dsa %s %s" % (self.param, hashlib.sha256(data).hexdigest())
        return self.key.sign(hashlib.new(self.hash_name, data).digest(), prehashed=True), line


def hex_data(req):
    """The request's data; empty when it is not hex."""
    try:
        return bytes.fromhex(str(req.get("data", "")))
    except ValueError:
        return b""


def make_handler(signer, log_path):
    pub_pem = signer.public_key.public_bytes(
        serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
    )

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):  # quiet: the log file is the record
            pass

        def record(self, line):
            with open(log_path, "a", encoding="utf-8") as f:
                f.write(line + "\n")

        def reply(self, code, body):
            data = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def body(self):
            n = int(self.headers.get("Content-Length") or 0)
            try:
                return json.loads(self.rfile.read(n) or b"{}")
            except ValueError:
                return None

        def do_GET(self):  # noqa: N802 (http.server's name)
            req = self.body()
            path = self.path.split("?", 1)[0]
            if req is None:
                self.record("bad-request %s: body is not JSON" % path)
                return self.reply(400, {"error": "body is not JSON"})
            if path == PREFIX + "/signature_length":
                self.record("signature_length %d" % signer.sig_len)
                return self.reply(200, {"data": signer.sig_len})
            if path == PREFIX + "/verify_public_key":
                given = str(req.get("data", "")).encode()
                try:
                    match = serialization.load_pem_public_key(given).public_bytes(
                        serialization.Encoding.PEM,
                        serialization.PublicFormat.SubjectPublicKeyInfo,
                    ) == pub_pem
                except ValueError:
                    match = False
                self.record("verify_public_key %s" % ("match" if match else "mismatch"))
                return self.reply(200, {"data": match})
            if path == PREFIX + "/sign":
                try:
                    sig, line = signer.sign(req)
                except Refused as e:
                    self.record("refused sign: %s" % e.reason)
                    return self.reply(400, {"error": e.error})
                self.record(line)
                return self.reply(200, {"data": sig.hex()})
            self.record("unknown %s" % path)
            return self.reply(404, {"error": "unknown endpoint"})

    return Handler


def main(argv):
    if len(argv) != 4:
        raise SystemExit("usage: test-hsm.py <key.pem> <port-file> <log-file>")
    signer = load_key(argv[1])
    server = HTTPServer(("127.0.0.1", 0), make_handler(signer, argv[3]))
    tmp = argv[2] + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write("%d\n" % server.server_address[1])
    os.replace(tmp, argv[2])
    server.serve_forever()


if __name__ == "__main__":
    main(sys.argv)
