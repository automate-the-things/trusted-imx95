#!/usr/bin/env bash
# hsm-sign-test.sh: sign the Cortex-M7 AHAB container with a key the build never
# holds, after AN14471's model for the custody of the signing keys (AN14471
# §3.1, §3.6; docs/boot-container/signing-pipeline.md, "HSM custody test").
#
#   hsm-sign-test.sh [--hsm-key <0..3>] [--no-hsm] [--pqc-hsm-key <0..3>] [--no-pqc-hsm]
#
# Four throwaway ECDSA test SRKs on the curve AHAB_TEST_CURVE names (secp256r1
# or secp384r1, default secp384r1; any other value is refused before a key is
# made) are generated in an "HSM" directory
# (mktemp -d, outside the clone). scripts/ahab/test-hsm.py, a TEST stand-in for
# the HSM, holds one private key (srk<--hsm-key>, default srk0) and serves
# SPSDK's `proxy` signature provider on 127.0.0.1. The build directory (another
# mktemp -d) receives only the four public SRKs and m7-container.yaml with its
# signer set to that proxy. The image entry's hash_type and the proxy's prehash
# are the key set's hash, as scripts/ahab/key-set.py reads it from the four
# public SRKs (SHA-256 for P-256, SHA-384 for P-384): the HSM sees a digest,
# never the container. Before the export, the four public SRKs and the SRK
# table hash are checked against scripts/ahab/srk-denylist.txt (the public test
# SRKs of okp-fixed-keys.py); a deny-listed one stops the run with nothing
# signed, with no override, in every mode. The run then requires that
#   - nxpimage ahab export signs the container through the HSM (its log holds
#     a sign request of the key set's hash) and nxpimage ahab verify accepts it;
#   - no private key is in the build directory, before or after the export.
# --hsm-key 1 makes the HSM hold a key that is not the container's used SRK
# (used_srk_id 0); --no-hsm starts no HSM. Both must fail: there is no
# fallback to a key file. AHAB_OUT_DIR, if set, receives m7-container.bin.
#
# AHAB_TEST_PQC=mldsa65 makes the container hybrid: four throwaway ML-DSA test
# SRKs of that key type fill a second SRK table and a second test HSM, on ML-DSA
# SRK 0, makes the second signature. It needs the secp384r1 curve; anything else
# is refused before a key is made. So is mldsa87: SPSDK writes SHA-512 into an
# ML-DSA-87 SRK record and checks the signature over that digest, and test-hsm.py
# signs the SHA-384 digest whatever the key. key-set.py checks the hybrid set,
# and each table must hold four keys. The second signer's provider
# string has no prehash: that HSM is sent the signed bytes of the container
# (test-hsm.py says why). The run then also requires that the second HSM logged
# a sign request and that msg-sig-check.py accepts both signatures against the
# two SRK 0 public keys, which AHAB_OUT_DIR receives as well (srk0.pub,
# pqc-srk0.pub). --pqc-hsm-key and --no-pqc-hsm are --hsm-key and --no-hsm for
# the second HSM. The deny-list holds ECDSA keys only, so the ML-DSA SRKs are not
# checked against it. Unset, the run is the classical one above.
#
# The SPSDK venv comes from spsdk-venv.sh (pinned 3.15.0). No real key, no real
# HSM, no fuse: the export writes no .bcf fuse script (--no-fuse-scripts), and
# one found after it fails the run.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
FAMILY=mimx9596
REVISION=b0

die() {
	echo "hsm-sign-test: $*" >&2
	exit 1
}

# The test PKI's curve: AHAB_TEST_CURVE, default secp384r1.
curve=${AHAB_TEST_CURVE:-secp384r1}
[[ "$curve" =~ ^secp(256|384)r1$ ]] ||
	die "AHAB_TEST_CURVE=$curve: the test PKI's curve is secp256r1 or secp384r1; no key made"

# The ML-DSA key type of a hybrid set's second SRK table; empty: a classical set.
pqc=${AHAB_TEST_PQC:-}
if [ -n "$pqc" ]; then
	[ "$pqc" != mldsa87 ] ||
		die "AHAB_TEST_PQC=mldsa87: an ML-DSA-87 container is signed over a SHA-512 digest, the test HSM signs SHA-384 only; no key made"
	[ "$pqc" = mldsa65 ] || die "AHAB_TEST_PQC=$pqc: the test PKI's ML-DSA key type is mldsa65; no key made"
	[ "$curve" = secp384r1 ] ||
		die "AHAB_TEST_PQC=$pqc needs AHAB_TEST_CURVE=secp384r1, not $curve; no key made"
fi

usage="usage: hsm-sign-test.sh [--hsm-key <0..3>] [--no-hsm] [--pqc-hsm-key <0..3>] [--no-pqc-hsm]"
hsm_key=0
start_hsm=1
pqc_hsm_key=0
start_pqc_hsm=1
while [ $# -gt 0 ]; do
	case "$1" in
	--hsm-key)
		[ $# -ge 2 ] && [[ "$2" =~ ^[0-3]$ ]] || die "--hsm-key takes 0, 1, 2 or 3"
		hsm_key=$2
		shift 2
		;;
	--no-hsm)
		start_hsm=0
		shift
		;;
	--pqc-hsm-key)
		[ -n "$pqc" ] || die "--pqc-hsm-key needs AHAB_TEST_PQC"
		[ $# -ge 2 ] && [[ "$2" =~ ^[0-3]$ ]] || die "--pqc-hsm-key takes 0, 1, 2 or 3"
		pqc_hsm_key=$2
		shift 2
		;;
	--no-pqc-hsm)
		[ -n "$pqc" ] || die "--no-pqc-hsm needs AHAB_TEST_PQC"
		start_pqc_hsm=0
		shift
		;;
	*) die "$usage" ;;
	esac
done

venv=$("$here/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
nxpcrypto=$venv/bin/nxpcrypto
"$nxpimage" --version 2>/dev/null

umask 077
work=$(mktemp -d)
hsm=$(mktemp -d)
hsm_pids=()
cleanup() {
	local p
	for p in ${hsm_pids[@]+"${hsm_pids[@]}"}; do
		kill "$p" 2>/dev/null || true
		wait "$p" 2>/dev/null || true
	done
	rm -rf "$work" "$hsm"
}
trap cleanup EXIT
for d in "$work" "$hsm"; do
	case "$(cd "$d" && pwd -P)/" in "$root"/*) die "the work directory $d is inside the clone; set TMPDIR outside it" ;; esac
done

# no_private_key <dir> <when>: fail when any file under <dir> holds a PEM private key.
no_private_key() {
	local f
	for f in "$1"/* "$1"/.[!.]*; do
		[ -f "$f" ] || continue
		if grep -q -a -E 'BEGIN (EC |ENCRYPTED )?PRIVATE KEY' "$f"; then
			die "$2: the build directory holds a private key ($(basename "$f"))"
		fi
	done
	echo "custody: no private key in the build directory ($2)"
}

# make_srks <key type> <name>: four test SRKs <name>0..3 in the HSM directory,
# their public keys, and nothing else, moved to the build directory.
make_srks() {
	local i pubs
	for i in 0 1 2 3; do
		"$nxpcrypto" key generate -k "$1" -o "$hsm/$2$i.pem" >/dev/null 2>"$hsm/keygen.log" ||
			{ cat "$hsm/keygen.log" >&2; die "nxpcrypto key generate failed for $2$i"; }
		[ -s "$hsm/$2$i.pub" ] || die "nxpcrypto wrote no $2$i.pub"
	done
	pubs=("$hsm/$2"*.pub)
	[ "${#pubs[@]}" = 4 ] || die "the $2 set has ${#pubs[@]} public keys, an SRK table holds four: nothing signed"
	mv "${pubs[@]}" "$work/"
}
make_srks "$curve" srk
keyset_args=("$work"/srk[0-3].pub)
if [ -n "$pqc" ]; then
	make_srks "$pqc" pqc-srk
	keyset_args+=(--pqc "$work"/pqc-srk[0-3].pub)
fi

# The hash follows the key set: scripts/ahab/key-set.py on the public SRKs,
# its stdout read as name=value lines, never evaluated.
keyset=$("$venv/bin/python" -I "$here/key-set.py" "${keyset_args[@]}") ||
	die "key-set.py refused the test SRK set: nothing signed"
srk_type=''
set_curve=''
hash_type=''
prehash=''
pqc_srk_type=''
pqc_param=''
while IFS='=' read -r name value; do
	case "$name" in
	srk_type) srk_type=$value ;;
	curve) set_curve=$value ;;
	hash_type) hash_type=$value ;;
	prehash) prehash=$value ;;
	pqc_srk_type) pqc_srk_type=$value ;;
	pqc_param) pqc_param=$value ;;
	*) die "key-set.py printed an unknown line ($name): nothing signed" ;;
	esac
done <<<"$keyset"
[ "$srk_type" = ecdsa ] && [ "$set_curve" = "$curve" ] && [[ "$hash_type" =~ ^sha(256|384)$ ]] &&
	[ "$prehash" = "$hash_type" ] ||
	die "key-set.py gave '$srk_type $set_curve $hash_type $prehash' for a $curve test PKI: nothing signed"
[ "$pqc_srk_type $pqc_param" = "${pqc:+ml-dsa} $pqc" ] ||
	die "key-set.py gave '$pqc_srk_type $pqc_param' for the second SRK table, want '${pqc:+ml-dsa} $pqc': nothing signed"
hash_bits=${hash_type#sha}

# start_signer <label> <key name> <file prefix> <start: 1 or 0>: the test HSM on
# <key name>, or none; sets port.
start_signer() {
	local label=$1 key=$2 f=$hsm/$3 pid
	if [ "$4" = 1 ]; then
		"$venv/bin/python" -I "$here/test-hsm.py" "$hsm/$key.pem" "${f}port" "${f}hsm.log" 2>"${f}hsm.err" &
		pid=$!
		hsm_pids+=("$pid")
		for _ in $(seq 1 300); do
			[ -s "${f}port" ] && break
			kill -0 "$pid" 2>/dev/null || { cat "${f}hsm.err" >&2; die "the $label exited before it listened"; }
			sleep 0.1
		done
		[ -s "${f}port" ] || die "the $label did not listen within 30 s"
		port=$(tr -d '[:space:]' <"${f}port")
		echo "$label: 127.0.0.1:$port holds $key (the build holds public keys only)"
	else
		# A port nothing listens on: bind an ephemeral port, then close it.
		port=$("$venv/bin/python" -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
		echo "$label: none started (127.0.0.1:$port is closed)"
	fi
	[[ "$port" =~ ^[0-9]+$ ]] || die "no port for the $label"
}
port=
start_signer "test HSM" "srk$hsm_key" "" "$start_hsm"
signer="type=proxy;host=127.0.0.1;port=$port;url_prefix=api;prehash=$prehash"
if [ -n "$pqc" ]; then
	start_signer "ML-DSA test HSM" "pqc-srk$pqc_hsm_key" pqc- "$start_pqc_hsm"
	pqc_signer="type=proxy;host=127.0.0.1;port=$port;url_prefix=api"
fi

# m7-container.yaml with the file signer replaced by the HSM proxy, and the
# image entry's hash_type set to the key set's hash. A hybrid set adds the second
# signer and the second SRK table, signer_#2 and srk_table_#2 in the pinned
# SPSDK's template (nxpimage ahab get-template -f mimx9596 -r b0).
replaced=0
hashed=0
tables=0
while IFS= read -r l; do
	if [[ "$l" =~ ^([[:space:]]+)signer:\ type=file\; ]]; then
		printf '%ssigner: %s\n' "${BASH_REMATCH[1]}" "$signer"
		[ -z "$pqc" ] || printf '%ssigner_#2: %s\n' "${BASH_REMATCH[1]}" "$pqc_signer"
		replaced=$((replaced + 1))
	elif [[ "$l" =~ ^([[:space:]]+)hash_type: ]]; then
		printf '%shash_type: %s\n' "${BASH_REMATCH[1]}" "$hash_type"
		hashed=$((hashed + 1))
	elif [ -n "$pqc" ] && [[ "$l" =~ ^([[:space:]]+)srk_array:$ ]]; then
		printf '%ssrk_table_#2:\n' "${BASH_REMATCH[1]}"
		printf '%s  srk_array:\n' "${BASH_REMATCH[1]}"
		for i in 0 1 2 3; do printf '%s    - pqc-srk%s.pub\n' "${BASH_REMATCH[1]}" "$i"; done
		printf '%s\n' "$l"
		tables=$((tables + 1))
	else
		printf '%s\n' "$l"
	fi
done <"$here/m7-container.yaml" >"$work/m7-container.yaml"
[ "$replaced" = 1 ] || die "m7-container.yaml has $replaced file signer lines, expected 1"
[ "$hashed" -ge 1 ] || die "m7-container.yaml has no hash_type line"
[ -z "$pqc" ] || [ "$tables" = 1 ] || die "m7-container.yaml has $tables srk_array lines, expected 1"
head -c 4096 /dev/urandom >"$work/payload.bin"

no_private_key "$work" "before export"
# Before anything is signed: no key of the SRK table and not the table hash may
# be a public test SRK (scripts/ahab/srk-denylist.txt, the keys
# okp-fixed-keys.py derives from a public label). There is no override.
# srk-hash.py would build the proxy signer (and need a listening HSM), so the
# hash is computed from a copy of m7-container.yaml without its signer lines:
# the SRK table comes from the four public keys alone, and the hash is checked
# in every mode, --no-hsm included. It is the hash of the ECDSA table.
while IFS= read -r l; do
	[[ "$l" =~ ^[[:space:]]+signer(_#2)?: ]] || printf '%s\n' "$l"
done <"$work/m7-container.yaml" >"$work/srk-hash.yaml"
srk_hash=$(cd "$work" && "$venv/bin/python" -I "$here/srk-hash.py" srk-hash.yaml) || die "srk-hash.py failed"
rm -f "$work/srk-hash.yaml"
"$venv/bin/python" -I "$here/srk-denylist.py" check --srk-hash "$srk_hash" "$work"/srk[0-3].pub >"$work/denylist.log" 2>&1 ||
	{ cat "$work/denylist.log" >&2; die "the SRK table holds a deny-listed public test SRK: nothing signed"; }
if ! (cd "$work" && "$nxpimage" ahab export -c m7-container.yaml --no-fuse-scripts) >"$work/export.log" 2>&1; then
	tail -n 3 "$work/export.log" >&2
	die "nxpimage ahab export failed: the container was not signed through the HSM"
fi
# A fuse script is for a real device's fuses: the export writes none
# (--no-fuse-scripts), and one found anyway fails the run. It is never run.
for f in "$work"/*.bcf; do
	[ ! -e "$f" ] || die "nxpimage ahab export left a fuse script ($(basename "$f")) despite --no-fuse-scripts: nothing handed back"
done
[ -s "$work/m7-container.bin" ] || die "nxpimage ahab export wrote no m7-container.bin"
no_private_key "$work" "after export"
# The HSM log line is "sign <hash> <digest hex>", the digest as long as the hash.
if [ ! -s "$hsm/hsm.log" ] || ! grep -q "^sign $hash_type [0-9a-f]\{$((hash_bits / 4))\}\$" "$hsm/hsm.log"; then
	die "the test HSM received no SHA-$hash_bits sign request"
fi
echo "test HSM: signed a SHA-$hash_bits digest ($(grep -c "^sign $hash_type " "$hsm/hsm.log") request(s))"
if [ -n "$pqc" ]; then
	# Its log line is "sign ml-dsa <key type> <sha256 of the bytes it was sent>".
	if [ ! -s "$hsm/pqc-hsm.log" ] || ! grep -q "^sign ml-dsa $pqc [0-9a-f]\{64\}\$" "$hsm/pqc-hsm.log"; then
		die "the ML-DSA test HSM received no $pqc sign request"
	fi
	echo "ML-DSA test HSM: signed with $pqc ($(grep -c "^sign ml-dsa $pqc " "$hsm/pqc-hsm.log") request(s))"
fi

if ! (cd "$work" && "$nxpimage" ahab verify -f "$FAMILY" -r "$REVISION" -b m7-container.bin) >"$work/verify.log" 2>&1; then
	tail -n 3 "$work/verify.log" >&2
	echo "verify: FAILED"
	die "the HSM-signed container does not verify"
fi
echo "verify: OK (HSM-signed Cortex-M7 container)"
if [ -n "$pqc" ]; then
	"$venv/bin/python" -I "$here/msg-sig-check.py" "$work/m7-container.bin" "$work/srk0.pub" "$work/pqc-srk0.pub" ||
		die "msg-sig-check.py did not accept both signatures of the hybrid container"
fi

if [ -n "${AHAB_OUT_DIR:-}" ]; then
	mkdir -p "$AHAB_OUT_DIR"
	cp "$work/m7-container.bin" "$AHAB_OUT_DIR/m7-container.bin"
	echo "container: $AHAB_OUT_DIR/m7-container.bin"
	[ -z "$pqc" ] || cp "$work/srk0.pub" "$work/pqc-srk0.pub" "$AHAB_OUT_DIR/"
fi
echo "ahab-hsm-test: OK"
