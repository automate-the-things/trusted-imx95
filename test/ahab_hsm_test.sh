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
#       any other curve is refused by name before a key is made.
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
	"nxpimage, version 3.14.1" "holds srk0 (the build holds public keys only)" \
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

# (f)
changed=$(find "$ROOT" -path "$ROOT/.git" -prune -o -newer "$stamp" -print)
if [ -z "$changed" ]; then pass "(f) the runs wrote nothing inside the clone"; else
	fail "(f) the runs wrote inside the clone" "$changed"; fi

finish
