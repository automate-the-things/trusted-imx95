#!/usr/bin/env bash
# scripts/ahab/key-set.py (row enclave-key-parameters, #764): the SRK type,
# curve and hash of a set of SRK public keys, on keys generated here with the
# pinned SPSDK venv (no key is committed).
#   (a) ECDSA P-256 (one key and four), P-384 and P-521 sets print srk_type,
#       curve, hash_type and prehash, in that order, and nothing else;
#   (b) a mixed P-256 + P-384 set is refused by name;
#   (c) an RSA key and an ML-DSA key (which names pq-ahab) are refused;
#   (d) a private key, PEM or DER, is refused, also inside a public set;
#   (e) a missing file, a directory and a file that holds no key are refused;
#   (f) no argument, or an option, is a usage error (exit 2).
# Every refusal exits 1 with nothing on stdout and a stderr line naming the file.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

venv=$("$ROOT/scripts/ahab/spsdk-venv.sh")
KS="$ROOT/scripts/ahab/key-set.py"
k="$TMP_ROOT/keys"
mkdir -p "$k"

gen() { # gen <nxpcrypto key type> <name>: writes <name>.pem (private) and <name>.pub
	"$venv/bin/nxpcrypto" key generate -k "$1" -o "$k/$2.pem" >/dev/null 2>&1 ||
		fail "nxpcrypto key generate -k $1 failed"
}
gen secp256r1 p256a
gen secp256r1 p256b
gen secp256r1 p256c
gen secp256r1 p256d
gen secp384r1 p384
gen secp521r1 p521
gen rsa2048 rsa
gen mldsa65 mldsa

# ks <args>...: OUT holds stdout only, ERR stderr, RC the exit code.
ks() {
	RC=0
	OUT=$("$venv/bin/python" -I "$KS" "$@" 2>"$TMP_ROOT/err") || RC=$?
	ERR=$(<"$TMP_ROOT/err")
}

# derives <name> <curve> <hash> <key>...
derives() {
	local name=$1 curve=$2 hash=$3 want
	shift 3
	want=$(printf 'srk_type=ecdsa\ncurve=%s\nhash_type=%s\nprehash=%s' "$curve" "$hash" "$hash")
	ks "$@"
	if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ] && [ -z "$ERR" ]; then
		pass "$name"
	else
		fail "$name (rc=$RC stdout=[$OUT] stderr=[$ERR])"
	fi
}

# refused <name> <stderr text>... -- <key>...: exit 1, no stdout, stderr holds each text
refused() {
	local name=$1 s texts=()
	shift
	while [ "$1" != "--" ]; do
		texts+=("$1")
		shift
	done
	shift
	ks "$@"
	if [ "$RC" -ne 1 ] || [ -n "$OUT" ]; then
		fail "$name (rc=$RC, want 1; stdout=[$OUT], want none)"
		return 0
	fi
	for s in "${texts[@]}"; do
		if [[ "$ERR" != *"$s"* ]]; then
			fail "$name (stderr lacks [$s]: [$ERR])"
			return 0
		fi
	done
	pass "$name"
}

# (a)
derives "(a) one P-256 key: ecdsa, secp256r1, sha256" secp256r1 sha256 "$k/p256a.pub"
derives "(a) four P-256 keys: ecdsa, secp256r1, sha256" secp256r1 sha256 \
	"$k/p256a.pub" "$k/p256b.pub" "$k/p256c.pub" "$k/p256d.pub"
derives "(a) one P-384 key: ecdsa, secp384r1, sha384" secp384r1 sha384 "$k/p384.pub"
derives "(a) one P-521 key: ecdsa, secp521r1, sha512" secp521r1 sha512 "$k/p521.pub"

# (b)
refused "(b) a mixed P-256 + P-384 set is refused" "mixed set" "$k/p256a.pub" "$k/p384.pub" -- \
	"$k/p256a.pub" "$k/p256b.pub" "$k/p384.pub"

# (c)
refused "(c) an RSA key is refused by name" "$k/rsa.pub" "RSA key" -- "$k/p256a.pub" "$k/rsa.pub"
refused "(c) an ML-DSA key is refused and names pq-ahab" "$k/mldsa.pub" "ML-DSA" "pq-ahab" -- "$k/mldsa.pub"

# (d)
refused "(d) a PEM private key is refused" "$k/p256a.pem" "private key" -- "$k/p256a.pem"
refused "(d) a private key inside a public set is refused" "$k/p384.pem" "private key" -- \
	"$k/p384.pub" "$k/p384.pem"
"$venv/bin/python" -I -c '
import sys
from cryptography.hazmat.primitives import serialization as s
key = s.load_pem_private_key(open(sys.argv[1], "rb").read(), None)
open(sys.argv[2], "wb").write(key.private_bytes(s.Encoding.DER, s.PrivateFormat.PKCS8, s.NoEncryption()))
' "$k/p256b.pem" "$k/p256b.der"
refused "(d) a DER private key is refused" "$k/p256b.der" "private key" -- "$k/p256b.der"

# (e)
refused "(e) a missing file is refused" "cannot read" "$k/absent.pub" -- "$k/p256a.pub" "$k/absent.pub"
refused "(e) a directory is refused" "cannot read" "$k" -- "$k"
printf 'not a key\n' >"$k/junk.pub"
refused "(e) a file that holds no key is refused" "cannot read" "$k/junk.pub" -- "$k/junk.pub"

# (f)
ks
if [ "$RC" -eq 2 ] && [ -z "$OUT" ] && [[ "$ERR" == *"usage: key-set.py"* ]]; then
	pass "(f) no argument is a usage error"
else
	fail "(f) no argument (rc=$RC, want 2)"
fi
ks --help
if [ "$RC" -eq 2 ] && [ -z "$OUT" ]; then
	pass "(f) an option is a usage error"
else
	fail "(f) an option (rc=$RC, want 2)"
fi

finish
