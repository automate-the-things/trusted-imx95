#!/usr/bin/env bash
# make ahab-hsm-test (row boot-container, #202): the Cortex-M7 AHAB container
# signed through SPSDK's proxy signature provider by a test HSM that holds the
# private key, after AN14471's custody model (AN14471 §3.1, §3.6).
#   (a) the run signs through the HSM, holds no private key in the build
#       directory, and the container it hands back verifies;
#   (b) that container with one payload byte flipped is rejected;
#   (c) an HSM holding a key other than the used SRK fails the run;
#   (d) no HSM fails the run: there is no fallback to a key file;
#   (e) the test HSM signs only a pre-hashed digest of its key's curve hash
#       (SHA-256 on P-256, SHA-384 on P-384), never raw data, and refuses a
#       key on any other curve;
#   (f) the run leaves no new or changed file in the clone;
#   (g) the export runs with --no-fuse-scripts, and a fuse script found after
#       it fails the run;
#   (h) AHAB_TEST_CURVE secp256r1 and secp384r1: the run signs through the HSM
#       with the key set's hash (SHA-256, SHA-384) and the container verifies;
#       any other curve is refused by name before a key is made;
#   (i) the test HSM on an ML-DSA key signs the whole data the pinned SPSDK's
#       own proxy client sends, over its parameter set's digest (SHA-384 for
#       ML-DSA-65, SHA-512 for ML-DSA-87) and no other, refuses a pre-hashed
#       digest and logs why, and refuses an ML-DSA-44 or RSA key at start;
#   (j) AHAB_TEST_PQC=mldsa65 and mldsa87: a hybrid container is signed through two test
#       HSMs, one request each, and msg-sig-check.py accepts both signatures;
#       one flipped byte in either is named; no second HSM, or one on another
#       key, fails the export; a setting the run does not hold is refused before
#       a key is made, and a table without four keys before anything is signed.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

HSMSIGN="$ROOT/scripts/ahab/hsm-sign-test.sh"
SIGN="$ROOT/scripts/ahab/sign-test.sh"
out="$TMP_ROOT/out"
mkdir -p "$out"
stamp="$TMP_ROOT/stamp"
touch "$stamp"

# (a)
run env AHAB_OUT_DIR="$out" make -C "$ROOT" --no-print-directory ahab-hsm-test
check "(a) make ahab-hsm-test signs the Cortex-M7 container through the test HSM" 0 \
	"nxpimage, version 3.15.0" "holds srk0 (the build holds public keys only)" \
	"custody: no private key in the build directory (before export)" \
	"custody: no private key in the build directory (after export)" \
	"test HSM: signed a SHA-384 digest" "verify: OK (HSM-signed Cortex-M7 container)" "ahab-hsm-test: OK"
bin="$out/m7-container.bin"
if [ -s "$bin" ]; then
	run "$SIGN" verify "$bin"
	check "(a) the handed-back HSM-signed container passes nxpimage ahab verify" 0 "verify: OK"
	# (b) The payload is the image's last bytes; its hash is in the signed image array.
	cp "$bin" "$TMP_ROOT/flip.bin"
	last=$(($(stat -c %s "$bin") - 1))
	v=$(od -An -tu1 -j"$last" -N1 "$bin" | tr -d ' ')
	# shellcheck disable=SC2059 # the format is the byte itself, as an octal escape
	printf "$(printf '\\%03o' $((v ^ 0xff)))" | dd of="$TMP_ROOT/flip.bin" bs=1 seek="$last" conv=notrunc status=none
	run "$SIGN" verify "$TMP_ROOT/flip.bin"
	check "(b) the HSM-signed container with one payload byte flipped is rejected" nonzero "verify: FAILED"
else
	fail "(a) the run handed back no container in AHAB_OUT_DIR"
fi

# (c)
run "$HSMSIGN" --hsm-key 1
check "(c) an HSM holding srk1 cannot sign a container whose used SRK is srk0" nonzero \
	"holds srk1" "nxpimage ahab export failed"
if [[ "$OUT" == *"ahab-hsm-test: OK"* ]]; then fail "(c) the wrong-key run reported OK"; fi

# (d)
run "$HSMSIGN" --no-hsm
check "(d) with no HSM the export fails; nothing falls back to a key file" nonzero \
	"none started" "custody: no private key in the build directory (before export)" "nxpimage ahab export failed"

# (e) Start the test HSM directly on a key of each curve and send it raw data,
# then digests: it signs only a digest of its key's curve hash (SHA-256 on
# P-256, SHA-384 on P-384), and refuses a key on any other curve at start.
venv=$("$ROOT/scripts/ahab/spsdk-venv.sh")
hsm="$TMP_ROOT/hsm"
mkdir -p "$hsm"
# hsm_start <curve>: a fresh key on <curve> in $hsm/<curve> and the test HSM on
# it; sets pid, and port (empty when it does not listen within 10 s).
hsm_start() {
	local d="$hsm/$1"
	mkdir -p "$d"
	"$venv/bin/nxpcrypto" key generate -k "$1" -o "$d/k.pem" >/dev/null 2>&1
	"$venv/bin/python" -I "$ROOT/scripts/ahab/test-hsm.py" "$d/k.pem" "$d/port" "$d/log" 2>/dev/null &
	pid=$!
	port=
	for _ in $(seq 1 100); do [ -s "$d/port" ] && break; sleep 0.1; done
	if [ -s "$d/port" ]; then port=$(tr -d '[:space:]' <"$d/port"); fi
}
hsm_stop() {
	kill "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
}
req() {
	"$venv/bin/python" -I -c '
import json, sys, requests
r = requests.get("http://127.0.0.1:%s/api/sign" % sys.argv[1], json=json.loads(sys.argv[2]), timeout=10)
print(r.status_code, r.text)' "$port" "$1"
}
d48=$(printf '%096d' 0)
d32=$(printf '%064d' 1)

hsm_start secp384r1
if [ -n "$port" ]; then
	run req '{"data": "00112233", "prehashed": null}'
	check "(e) the test HSM refuses to sign raw data" 0 "400" "only pre-hashed sha384 digests are signed"
	run req '{"data": "0011", "prehashed": "sha384"}'
	check "(e) the test HSM refuses a digest that is not 48 bytes" 0 "400" "the digest must be 48 bytes"
	run req "{\"data\": \"$d48\", \"prehashed\": \"sha384\"}"
	check "(e) the test HSM signs a 48-byte SHA-384 digest" 0 "200" '"data"'
	run req "{\"data\": \"$d32\", \"prehashed\": \"sha256\"}"
	check "(e) the test HSM on a P-384 key refuses a pre-hashed sha256 digest" 0 "400" \
		"only pre-hashed sha384 digests are signed"
else
	fail "(e) the test HSM did not listen within 10 s"
fi
hsm_stop

hsm_start secp256r1
if [ -n "$port" ]; then
	run req "{\"data\": \"$d32\", \"prehashed\": \"sha256\"}"
	check "(e) the test HSM on a P-256 key signs a 32-byte SHA-256 digest" 0 "200" '"data"'
	run "$venv/bin/python" -I -c '
import json, sys
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, utils
with open(sys.argv[1], "rb") as f:
    pub = serialization.load_pem_private_key(f.read(), password=None).public_key()
sig = bytes.fromhex(json.loads(sys.argv[2].split(" ", 1)[1])["data"])
pub.verify(sig, bytes.fromhex(sys.argv[3]), ec.ECDSA(utils.Prehashed(hashes.SHA256())))
print("signature verifies")' "$hsm/secp256r1/k.pem" "$OUT" "$d32"
	check "(e) the P-256 signature verifies against the key's public part" 0 "signature verifies"
	if [[ "$(<"$hsm/secp256r1/log")" == *"sign sha256 $d32"* ]]; then
		pass "(e) the test HSM logs the P-256 signature as sign sha256 <digest>"
	else
		fail "(e) the test HSM logs the P-256 signature as sign sha256 <digest>" "$(<"$hsm/secp256r1/log")"
	fi
	run req "{\"data\": \"$d48\", \"prehashed\": \"sha256\"}"
	check "(e) the test HSM on a P-256 key refuses a 48-byte digest" 0 "400" "the digest must be 32 bytes"
	run req "{\"data\": \"$d48\", \"prehashed\": \"sha384\"}"
	check "(e) the test HSM on a P-256 key refuses a pre-hashed sha384 digest" 0 "400" \
		"only pre-hashed sha256 digests are signed"
else
	fail "(e) the test HSM on a P-256 key did not listen within 10 s"
fi
hsm_stop

mkdir -p "$hsm/secp521r1"
"$venv/bin/nxpcrypto" key generate -k secp521r1 -o "$hsm/secp521r1/k.pem" >/dev/null 2>&1
run timeout 10 "$venv/bin/python" -I "$ROOT/scripts/ahab/test-hsm.py" \
	"$hsm/secp521r1/k.pem" "$hsm/secp521r1/port" "$hsm/secp521r1/log"
check "(e) the test HSM refuses a P-521 key at start" nonzero \
	"the key must be an ECDSA P-256 or P-384 private key"
expect "(e) the test HSM on a P-521 key never listens" [ ! -e "$hsm/secp521r1/port" ]

# (i) The test HSM on an ML-DSA key, reached through the pinned SPSDK's own
# proxy client, built from the provider string as nxpimage builds it.
# mldsa_client <key type> <signature bytes> <hash> <other hash>: one signature of
# a message, checked with SPSDK's key class and, without it, as ML-DSA over the
# <hash> digest. A signature by the same key over the <other hash> digest must
# not pass as one over <hash>.
mldsa_client() {
	"$venv/bin/python" -I - "$port" "$hsm/$1/k.pub" "$hsm/other.pub" "$hsm/$1/k.pem" "$2" "$3" "$4" <<'EOF'
import hashlib, sys
from cryptography.exceptions import InvalidSignature
from requests import HTTPError
from spsdk.crypto.hash import EnumHashAlgorithm
from spsdk.crypto.keys import PrivateKey, PublicKey
from spsdk.crypto.signature_provider import SignatureProvider

port, pub, other, key, size, good, bad = sys.argv[1:]
good_alg, bad_alg = EnumHashAlgorithm.from_label(good), EnumHashAlgorithm.from_label(bad)
pub, other = PublicKey.load(pub), PublicKey.load(other)
url = "type=proxy;host=127.0.0.1;port=%s;url_prefix=api" % port
sp = SignatureProvider.create(url)
msg = bytes(range(256)) * 5
print("signature_length", "ok" if sp.signature_length == int(size) else sp.signature_length)
print("own public key", sp.verify_public_key(pub), "other", sp.verify_public_key(other))
sig = sp.get_signature(msg)
print("signature size", "ok" if len(sig) == int(size) else len(sig))
print("message verifies", pub.verify_signature(sig, msg, good_alg))
print("message verifies with the other hash", pub.verify_signature(sig, msg, bad_alg))
wrong = PrivateKey.load(key).sign(msg, bad_alg)
print("signature over the other digest verifies", pub.verify_signature(wrong, msg, good_alg))
print("changed message verifies", pub.verify_signature(sig, b"\xff" + msg[1:], good_alg))
print("other key verifies", other.verify_signature(sig, msg, good_alg))
pub.key.verify(sig, hashlib.new(good, msg).digest())
print("ML-DSA message is the", good, "digest")
try:
    pub.key.verify(sig, msg)
    print("ML-DSA message is the data")
except InvalidSignature:
    pass
print("request sha256", hashlib.sha256(msg).hexdigest())
try:
    SignatureProvider.create(url + ";prehash=sha384").get_signature(msg)
    print("prehash=sha384 signed")
except HTTPError as e:
    print("prehash=sha384 refused with", e.response.status_code)
EOF
}
"$venv/bin/nxpcrypto" key generate -k mldsa65 -o "$hsm/other.pem" >/dev/null 2>&1
for t in "mldsa65 3309 sha384 sha512" "mldsa87 4627 sha512 sha384"; do
	read -r param size good bad <<<"$t"
	hsm_start "$param"
	if [ -n "$port" ]; then
		run mldsa_client "$param" "$size" "$good" "$bad"
		check "(i) $param: SPSDK's proxy client gets a signature that verifies, and fails on a changed message" 0 \
			"signature_length ok" "own public key True other False" "signature size ok" \
			"message verifies True" "changed message verifies False" "other key verifies False" \
			"ML-DSA message is the $good digest"
		check "(i) $param: a signature over the $bad digest does not verify, and the HSM's is not one" 0 \
			"signature over the other digest verifies False" "message verifies with the other hash False"
		check "(i) $param: a client with prehash=sha384 gets no signature" 0 "prehash=sha384 refused with 400"
		expect "(i) $param: the signature is not over the data itself" [ "${OUT#*ML-DSA message is the data}" = "$OUT" ]
		sha=${OUT#*request sha256 }
		sha=${sha%%$'\n'*}
		# Every sign request so far: one signature, then the refused digest.
		expect "(i) $param: the log holds the one signature and the refusal with its reason" \
			[ "$(grep -E '^(sign|refused) ' "$hsm/$param/log")" = "sign ml-dsa $param $sha
refused sign: a pre-hashed digest for an ML-DSA key" ]
		run req "{\"data\": \"$d48\", \"prehashed\": \"sha384\"}"
		check "(i) $param: a pre-hashed sha384 digest is refused" 0 "400" "signs the whole data, not a pre-hashed digest"
		run req '{"data": "not hex", "prehashed": null}'
		check "(i) $param: data that is not hex is refused" 0 "400" "the data must be non-empty hex"
		expect "(i) $param: no refused request was signed" [ "$(grep -c '^sign ' "$hsm/$param/log")" = 1 ]
	else
		fail "(i) the test HSM on an $param key did not listen within 10 s"
	fi
	hsm_stop
done
for t in rsa3072 mldsa44; do
	mkdir -p "$hsm/$t"
	"$venv/bin/nxpcrypto" key generate -k "$t" -o "$hsm/$t/k.pem" >/dev/null 2>&1
	run timeout 30 "$venv/bin/python" -I "$ROOT/scripts/ahab/test-hsm.py" \
		"$hsm/$t/k.pem" "$hsm/$t/port" "$hsm/$t/log"
	check "(i) the test HSM refuses an $t key at start" nonzero "or an ML-DSA-65 or ML-DSA-87 private key"
	expect "(i) the test HSM on an $t key never listens" [ ! -e "$hsm/$t/port" ]
done

# (g) No export leaves a fuse script. An SPSDK shim runs the real nxpimage,
# records the arguments of each "ahab export", and after a real export puts a
# stand-in .bcf file (plain text, no fuse command) in the export's work
# directory: the run must pass --no-fuse-scripts and still fail on the file.
shim=$TMP_ROOT/fuse-shim
mkdir -p "$shim/bin"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$venv/bin/python" >"$shim/bin/python"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$venv/bin/nxpcrypto" >"$shim/bin/nxpcrypto"
{
	printf '#!/usr/bin/env bash\nset -euo pipefail\nreal=%q\nlog=%q\n' "$venv/bin/nxpimage" "$TMP_ROOT/export-args"
	cat <<'EOF'
if [ "${1:-} ${2:-}" = "ahab export" ]; then
	printf '%s\n' "$*" >>"$log"
	"$real" "$@"
	echo "shim stand-in, not a fuse script" >ahab_oem0_srk0_hash_nxpele.bcf
	exit 0
fi
exec "$real" "$@"
EOF
} >"$shim/bin/nxpimage"
chmod +x "$shim/bin/python" "$shim/bin/nxpcrypto" "$shim/bin/nxpimage"
run env SPSDK_VENV="$shim" AHAB_OUT_DIR="$TMP_ROOT/fuse-out" "$HSMSIGN"
check "(g) a fuse script left after the HSM-signed export fails the run" nonzero \
	"left a fuse script" "ahab_oem0_srk0_hash_nxpele.bcf"
if [ -s "$TMP_ROOT/export-args" ] && [[ "$(<"$TMP_ROOT/export-args")" == *" --no-fuse-scripts"* ]]; then
	pass "(g) nxpimage ahab export is called with --no-fuse-scripts"
else
	fail "(g) nxpimage ahab export is called with --no-fuse-scripts" "$(cat "$TMP_ROOT/export-args" 2>/dev/null || echo 'export not reached')"
fi
expect "(g) a run that found a fuse script hands back no container" [ ! -e "$TMP_ROOT/fuse-out" ]

# (h) The test PKI's curve is AHAB_TEST_CURVE: on each curve the HSM signs a
# digest of the key set's hash and the container it hands back verifies.
for curve in secp256r1 secp384r1; do
	case "$curve" in secp256r1) bits=256 ;; *) bits=384 ;; esac
	cout="$TMP_ROOT/curve-$curve"
	run env AHAB_TEST_CURVE="$curve" AHAB_OUT_DIR="$cout" "$HSMSIGN"
	check "(h) $curve: the run signs a SHA-$bits digest through the test HSM" 0 \
		"custody: no private key in the build directory (after export)" \
		"test HSM: signed a SHA-$bits digest" "verify: OK (HSM-signed Cortex-M7 container)" "ahab-hsm-test: OK"
	if [ -s "$cout/m7-container.bin" ]; then
		run "$SIGN" verify "$cout/m7-container.bin"
		check "(h) $curve: the handed-back HSM-signed container passes nxpimage ahab verify" 0 "verify: OK"
	else
		fail "(h) $curve: the run handed back no container in AHAB_OUT_DIR"
	fi
done
run env AHAB_TEST_CURVE=secp521r1 "$HSMSIGN"
check "(h) AHAB_TEST_CURVE=secp521r1 is refused by name" nonzero "AHAB_TEST_CURVE=secp521r1"
if [[ "$OUT" == *"test HSM:"* ]]; then fail "(h) the refused curve started a test HSM" "$OUT"; fi

# (j) A hybrid set. The runs do not depend on each other: they run side by side,
# each output kept in a file, and are judged one after the other below.
hy="$TMP_ROOT/hybrid"
mkdir -p "$hy/five/bin"
# bg <name> <command>...: the command in the background; saved <name>: its rc and output.
bg() {
	local n=$1
	shift
	{
		rc=0
		"$@" >"$hy/$n.log" 2>&1 || rc=$?
		echo "$rc" >"$hy/$n.rc"
	} &
}
saved() { cat "$hy/$1.log"; return "$(<"$hy/$1.rc")"; }
# A key tool that leaves a fifth ML-DSA public key beside the four.
cp "$shim/bin/python" "$hy/five/bin/python"
printf '#!/usr/bin/env bash\nexec %q "$@"\n' "$venv/bin/nxpimage" >"$hy/five/bin/nxpimage"
cat >"$hy/five/bin/nxpcrypto" <<EOF
#!/usr/bin/env bash
"$venv/bin/nxpcrypto" "\$@" || exit
f=\${@: -1}
case "\$f" in */pqc-srk3.pem) cp "\${f%3.pem}3.pub" "\${f%3.pem}4.pub" ;; esac
EOF
chmod +x "$hy/five/bin/"*
bg ok env AHAB_TEST_PQC=mldsa65 AHAB_OUT_DIR="$hy/out" "$HSMSIGN"
bg none env AHAB_TEST_PQC=mldsa65 AHAB_OUT_DIR="$hy/none-out" "$HSMSIGN" --no-pqc-hsm
bg wrong env AHAB_TEST_PQC=mldsa65 AHAB_OUT_DIR="$hy/wrong-out" "$HSMSIGN" --pqc-hsm-key 1
bg five env AHAB_TEST_PQC=mldsa65 SPSDK_VENV="$hy/five" "$HSMSIGN"
bg ok87 env AHAB_TEST_PQC=mldsa87 AHAB_OUT_DIR="$hy/out87" "$HSMSIGN"
wait

run saved ok
check "(j) a hybrid container is signed through two test HSMs and both signatures verify" 0 \
	"ML-DSA test HSM: 127.0.0.1:" "holds pqc-srk0 (the build holds public keys only)" \
	"custody: no private key in the build directory (after export)" \
	"test HSM: signed a SHA-384 digest (1 request(s))" "ML-DSA test HSM: signed with mldsa65 (1 request(s))" \
	"verify: OK (HSM-signed Cortex-M7 container)" "msg-sig-check: valid; signature at offset " "ahab-hsm-test: OK"
at=${OUT#*valid; signature at offset }
ecdsa_at=${at%%;*}
at=${at#*ML-DSA signature at offset }
mldsa_at=${at%%$'\n'*}
# flip <offset> <out> [<container>]: <container>, by default the ML-DSA-65 one,
# with the byte at <offset> inverted.
flip() {
	local v
	cp "${3:-$hy/out/m7-container.bin}" "$2"
	v=$(od -An -tu1 -j"$1" -N1 "$2" | tr -d ' ')
	# shellcheck disable=SC2059 # the format is the byte itself, as an octal escape
	printf "$(printf '\\%03o' $((v ^ 0xff)))" | dd of="$2" bs=1 seek="$1" conv=notrunc status=none
}
sigcheck() { "$venv/bin/python" -I "$ROOT/scripts/ahab/msg-sig-check.py" "$@"; }
if [ -s "$hy/out/m7-container.bin" ] && [[ "$ecdsa_at" =~ ^[0-9]+$ && "$mldsa_at" =~ ^[0-9]+$ ]]; then
	pubs=("$hy/out/srk0.pub" "$hy/out/pqc-srk0.pub")
	flip $((ecdsa_at + 5)) "$hy/flip-ecdsa.bin"
	flip $((mldsa_at + 5)) "$hy/flip-mldsa.bin"
	bg verify-ecdsa "$SIGN" verify "$hy/flip-ecdsa.bin"
	bg verify-mldsa "$SIGN" verify "$hy/flip-mldsa.bin"
	run sigcheck "$hy/flip-mldsa.bin" "${pubs[@]}"
	check "(j) a flipped ML-DSA signature byte is named by msg-sig-check.py" 1 "invalid signature (ML-DSA)"
	expect "(j) with the ML-DSA byte flipped, ECDSA is not named" [ "${OUT#*(ECDSA)}" = "$OUT" ]
	run sigcheck "$hy/flip-ecdsa.bin" "${pubs[@]}"
	check "(j) a flipped ECDSA signature byte is named by msg-sig-check.py" 1 "invalid signature (ECDSA)"
	expect "(j) with the ECDSA byte flipped, ML-DSA is not named" [ "${OUT#*(ML-DSA)}" = "$OUT" ]
	run sigcheck "$hy/out/m7-container.bin" "${pubs[0]}"
	check "(j) two SRK tables without the ML-DSA key are unusable" 2 "two SRK tables"
	run sigcheck "$hy/out/m7-container.bin" "${pubs[0]}" "${pubs[0]}"
	check "(j) an ECDSA key as the third argument is unusable" 2 "not an ML-DSA public key"
	run sigcheck "$bin" "${pubs[@]}"
	check "(j) the ML-DSA key with a one-table container is unusable" 2 "one SRK table"
	run sigcheck "$bin" "${pubs[0]}"
	check "(j) a one-table container under another key is an invalid ECDSA signature" 1 "invalid signature (ECDSA)"
	wait
	# What the pinned nxpimage ahab verify does with each altered copy.
	for n in ecdsa mldsa; do
		run saved "verify-$n"
		check "(j) nxpimage ahab verify rejects the copy with the $n signature altered" nonzero "verify: FAILED"
	done
else
	fail "(j) the hybrid run handed back no container and signature offsets" "$OUT"
fi
run saved none
check "(j) with no ML-DSA HSM the export fails" nonzero "ML-DSA test HSM: none started" "nxpimage ahab export failed"
run saved wrong
check "(j) an ML-DSA HSM holding pqc-srk1 cannot sign for ML-DSA SRK 0" nonzero \
	"holds pqc-srk1" "nxpimage ahab export failed"
expect "(j) the failed hybrid runs hand back nothing" [ ! -e "$hy/none-out" -a ! -e "$hy/wrong-out" ]
run saved five
check "(j) five ML-DSA public keys are refused before anything is signed" nonzero \
	"the pqc-srk set has 5 public keys" "nothing signed"
run saved ok87
check "(j) mldsa87: a hybrid container is signed through two test HSMs and both signatures verify" 0 \
	"custody: no private key in the build directory (after export)" \
	"ML-DSA test HSM: signed with mldsa87 (1 request(s))" "verify: OK (HSM-signed Cortex-M7 container)" \
	"msg-sig-check: valid; signature at offset " "ahab-hsm-test: OK"
at=${OUT#*ML-DSA signature at offset }
at=${at%%$'\n'*}
if [ -s "$hy/out87/m7-container.bin" ] && [[ "$at" =~ ^[0-9]+$ ]]; then
	flip $((at + 5)) "$hy/flip-87.bin" "$hy/out87/m7-container.bin"
	run "$SIGN" verify "$hy/flip-87.bin"
	check "(j) mldsa87: nxpimage ahab verify rejects a flipped ML-DSA signature byte" nonzero "verify: FAILED"
	run sigcheck "$hy/flip-87.bin" "$hy/out87/srk0.pub" "$hy/out87/pqc-srk0.pub"
	check "(j) mldsa87: msg-sig-check.py names the flipped ML-DSA signature" 1 "invalid signature (ML-DSA)"
else
	fail "(j) mldsa87: the hybrid run handed back no container and signature offset" "$OUT"
fi
run env AHAB_TEST_PQC=mldsa65 AHAB_TEST_CURVE=secp256r1 "$HSMSIGN"
check "(j) a hybrid set on secp256r1 is refused before a key is made" nonzero "needs AHAB_TEST_CURVE=secp384r1" "no key made"
run env AHAB_TEST_PQC=rsa3072 "$HSMSIGN"
check "(j) AHAB_TEST_PQC=rsa3072 is refused by name before a key is made" nonzero "AHAB_TEST_PQC=rsa3072" "no key made"
run "$HSMSIGN" --no-pqc-hsm
check "(j) --no-pqc-hsm without AHAB_TEST_PQC is refused" nonzero "--no-pqc-hsm needs AHAB_TEST_PQC"

# (f)
changed=$(find "$ROOT" -path "$ROOT/.git" -prune -o -newer "$stamp" -print)
if [ -z "$changed" ]; then pass "(f) the runs wrote nothing inside the clone"; else
	fail "(f) the runs wrote inside the clone" "$changed"; fi

finish
