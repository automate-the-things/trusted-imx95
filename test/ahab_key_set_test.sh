#!/usr/bin/env bash
# scripts/ahab/key-set.py (row enclave-key-parameters, #764): the SRK type,
# curve and hash of a set of SRK public keys, on keys generated here with the
# pinned SPSDK venv (no key is committed).
#   (a) ECDSA P-256 (one key and four), P-384 and P-521 sets print srk_type,
#       curve, hash_type and prehash, in that order, and nothing else;
#   (b) a mixed P-256 + P-384 set is refused by name;
#   (c) an RSA key, and an ML-DSA key without --pqc (which names --pqc), are
#       refused;
#   (d) a private key, PEM or DER, is refused, also inside a public set;
#   (e) a missing file, a directory and a file that holds no key are refused;
#   (f) no argument, or an option, is a usage error (exit 2);
#   (g) four P-384 and four ML-DSA keys after --pqc print the four lines and
#       pqc_srk_type and pqc_param, for ML-DSA-65 and ML-DSA-87;
#   (h) a hybrid set is refused for each cause: a classical set that is not
#       P-384, an ML-DSA key before --pqc, a key after it that is not ML-DSA
#       (ECDSA, round-3 Dilithium, a raw key), ML-DSA-44, mixed parameter
#       sets, a private key in either list, an unreadable file;
#   (i) --pqc twice, or without a key on each side, is a usage error (exit 2).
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
# genall <type>:<name>...: gen for each, four at a time; each has its own files
genall() {
	local spec pid pids=()
	for spec in "$@"; do
		(gen "${spec%%:*}" "${spec#*:}" && [ -s "$k/${spec#*:}.pub" ]) &
		pids+=("$!")
		if [ "${#pids[@]}" -eq 4 ]; then
			for pid in "${pids[@]}"; do wait "$pid" || fail "key generation failed"; done
			pids=()
		fi
	done
	for pid in "${pids[@]}"; do wait "$pid" || fail "key generation failed"; done
}
genall secp256r1:p256a secp256r1:p256b secp256r1:p256c secp256r1:p256d \
	secp384r1:p384 secp384r1:p384b secp384r1:p384c secp384r1:p384d \
	secp521r1:p521 rsa2048:rsa mldsa65:mldsa mldsa65:mldsab \
	mldsa65:mldsac mldsa65:mldsad mldsa87:mldsa87 mldsa44:mldsa44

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
refused "(c) an ML-DSA key without --pqc is refused and names --pqc" "$k/mldsa.pub" "ML-DSA" "--pqc" -- "$k/mldsa.pub"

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

# (g)
p384=("$k/p384.pub" "$k/p384b.pub" "$k/p384c.pub" "$k/p384d.pub")
mldsa=("$k/mldsa.pub" "$k/mldsab.pub" "$k/mldsac.pub" "$k/mldsad.pub")
# hybrid <name> <parameter set> <ML-DSA key>...: the four P-384 keys and these
hybrid() {
	local name=$1 param=$2 want
	shift 2
	want=$(printf '%s\n' srk_type=ecdsa curve=secp384r1 hash_type=sha384 prehash=sha384 \
		pqc_srk_type=ml-dsa "pqc_param=$param")
	ks "${p384[@]}" --pqc "$@"
	if [ "$RC" -eq 0 ] && [ "$OUT" = "$want" ] && [ -z "$ERR" ]; then
		pass "$name"
	else
		fail "$name (rc=$RC stdout=[$OUT] stderr=[$ERR])"
	fi
}
hybrid "(g) four P-384 and four ML-DSA-65 keys print six lines" mldsa65 "${mldsa[@]}"
hybrid "(g) an ML-DSA-87 table prints mldsa87" mldsa87 "$k/mldsa87.pub"

# (h) No tool of the venv writes a round-3 Dilithium key: the files are made
# from an ML-DSA-65 key of the same length, under the round-3 algorithm
# identifier (dil), the draft ML-DSA identifier (draft) and none (raw).
"$venv/bin/python" -I -c '
import sys
from asn1crypto import core, pem
src, out = sys.argv[1:]
raw = pem.unarmor(open(src, "rb").read())[2][-1952:]  # the key ends the file
class Alg(core.Sequence):
    _fields = [("algorithm", core.ObjectIdentifier)]
class Info(core.Sequence):
    _fields = [("algorithm", Alg), ("public_key", core.OctetBitString)]
def write(name, data):
    open(out + "/" + name, "wb").write(data)
for name, oid in (("dil", "1.3.6.1.4.1.2.267.7.6.5"), ("draft", "1.3.6.1.4.1.2.267.12.6.5")):
    der = Info({"algorithm": {"algorithm": oid}, "public_key": raw}).dump()
    write(name + ".der", der)
    write(name + ".pub", pem.armor("PUBLIC KEY", der))
write("raw.pub", raw)
' "$k/mldsa.pub" "$k"
refused "(h) a P-256 classical set is refused with --pqc" "$k/p256a.pub" "secp384r1" -- \
	"$k/p256a.pub" "$k/p256b.pub" --pqc "${mldsa[@]}"
refused "(h) a P-521 classical set is refused with --pqc" "$k/p521.pub" "secp384r1" -- \
	"$k/p521.pub" --pqc "${mldsa[@]}"
refused "(h) an ML-DSA key before --pqc is refused" "$k/mldsa.pub" "ML-DSA" "--pqc" -- \
	"$k/p384.pub" "$k/mldsa.pub" --pqc "$k/mldsab.pub"
refused "(h) an ECDSA key after --pqc is refused" "$k/p384b.pub" "not an ML-DSA key" -- \
	"${p384[@]}" --pqc "$k/mldsa.pub" "$k/p384b.pub"
for f in dil.pub dil.der; do
	refused "(h) a round-3 Dilithium key is refused ($f)" "$k/$f" "round-3 Dilithium" -- "${p384[@]}" --pqc "$k/$f"
done
for f in raw.pub draft.pub; do
	refused "(h) a key that does not name ML-DSA is refused ($f)" "$k/$f" "does not name ML-DSA" -- \
		"${p384[@]}" --pqc "$k/$f"
done
refused "(h) an ML-DSA-44 key is refused" "$k/mldsa44.pub" "only mldsa65 and mldsa87" -- \
	"${p384[@]}" --pqc "$k/mldsa44.pub"
refused "(h) mixed parameter sets are refused" "mixed set" "$k/mldsa.pub" "$k/mldsa87.pub" "parameter set" -- \
	"${p384[@]}" --pqc "$k/mldsa.pub" "$k/mldsa87.pub"
refused "(h) an ML-DSA private key after --pqc is refused" "$k/mldsab.pem" "private key" -- \
	"${p384[@]}" --pqc "$k/mldsa.pub" "$k/mldsab.pem"
refused "(h) an ECDSA private key before --pqc is refused" "$k/p384b.pem" "private key" -- \
	"$k/p384.pub" "$k/p384b.pem" --pqc "${mldsa[@]}"
refused "(h) a missing file after --pqc is refused" "cannot read" "$k/absent.pub" -- \
	"${p384[@]}" --pqc "$k/mldsa.pub" "$k/absent.pub"
refused "(h) a file that holds no key is refused after --pqc" "cannot read" "$k/junk.pub" -- \
	"${p384[@]}" --pqc "$k/junk.pub"

# (i)
usage() { # usage <name> <args>...
	local name=$1
	shift
	ks "$@"
	if [ "$RC" -eq 2 ] && [ -z "$OUT" ] && [[ "$ERR" == *"usage: key-set.py"* ]]; then
		pass "$name"
	else
		fail "$name (rc=$RC, want 2; stdout=[$OUT] stderr=[$ERR])"
	fi
}
usage "(i) --pqc twice is a usage error" "$k/p384.pub" --pqc "$k/mldsa.pub" --pqc "$k/mldsab.pub"
usage "(i) --pqc with no key after it is a usage error" "$k/p384.pub" --pqc
usage "(i) --pqc with no key before it is a usage error" --pqc "$k/mldsa.pub"

finish
