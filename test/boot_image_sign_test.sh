#!/usr/bin/env bash
# test/boot_image_sign_test.sh: scripts/ahab/boot-image-sign.sh, the boot image
# signed with an external signer and accepted against a policy file
# (docs/boot-container/signing-pipeline.md, "External signer"). The signer is
# scripts/ahab/test-hsm.py on the loopback interface (an ephemeral port, its own
# directory); every key is a throwaway one made here, outside the clone, and
# removed on exit. The inputs are fixtures the input check takes as real: a
# platform-image build output whose recorded revisions equal the locks, and a
# lock copy that pins the fixture Cortex-M7 image and the fixture ELE container
# (a V1 the test signs with its own throwaway vendor keys). No board, no fuse.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT=$ROOT/scripts/ahab/boot-image-sign.sh
AHAB=$ROOT/scripts/ahab
case "$TMP_ROOT/" in "$ROOT"/*)
	echo "TMP_ROOT is inside the clone; set TMPDIR outside it" >&2
	exit 1
	;;
esac
venv=$("$AHAB/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
py=$venv/bin/python

hsm_pid=
cleanup() {
	[ -z "$hsm_pid" ] || kill "$hsm_pid" 2>/dev/null || true
	[ -z "$hsm_pid" ] || wait "$hsm_pid" 2>/dev/null || true
	rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

# --- throwaway keys: an OEM set (srk*, srk0 held by the test HSM) and a vendor
# set (vnd*, signs the fixture V1 only) ---
keys=$TMP_ROOT/keys
mkdir -m 700 "$keys"
for k in srk0 srk1 srk2 srk3 vnd0 vnd1 vnd2 vnd3; do
	"$venv/bin/nxpcrypto" key generate -k secp384r1 -o "$keys/$k.pem" >/dev/null 2>&1
done
pubs="$keys/srk0.pub $keys/srk1.pub $keys/srk2.pub $keys/srk3.pub"

# --- the fixture V1: an ELE container signed with the vendor set ---
head -c 8192 /dev/urandom >"$keys/ele-fw.bin"
cat >"$keys/v1.yaml" <<'EOF'
family: mimx9596
revision: b0
target_memory: standard
output: ele.bin
containers:
  - container:
      srk_set: nxp
      used_srk_id: 0
      srk_revoke_mask: '0x00'
      fuse_version: 0
      sw_version: 0
      signer: type=file;file_path=vnd0.pem
      images:
        - image_path: ele-fw.bin
          load_address: '0x00000000'
          entry_point: '0x00000000'
          image_type: ele
          core_id: ele
          hash_type: sha384
      srk_table:
        srk_array: [vnd0.pub, vnd1.pub, vnd2.pub, vnd3.pub]
EOF
(cd "$keys" && "$nxpimage" ahab export -c v1.yaml --no-fuse-scripts) >"$TMP_ROOT/v1.log" 2>&1
vnd_hash=$(cd "$keys" && "$py" -I "$AHAB/srk-hash.py" --srk-set nxp v1.yaml)
fx=$TMP_ROOT/fx
mkdir "$fx"
mv "$keys/ele.bin" "$fx/ele.bin"

# --- the other inputs, real by the input check ---
pi=$fx/pi
mkdir "$pi"
for f in u-boot.bin u-boot-spl.bin oei.bin; do head -c 4096 /dev/urandom >"$pi/$f"; done
(cd "$pi" && sha256sum u-boot.bin u-boot-spl.bin oei.bin >SHA256SUMS)
lock=$fx/inputs.lock
cp "$ROOT/boot-container/inputs.lock" "$lock"
uboot_pin=
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in uboot_commit=*) uboot_pin=${line#*=} ;; esac
done <"$lock"
{
	echo "distro=fixture"
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in machine=* | manifest_commit=* | layer_*_commit=*) echo "$line" ;; esac
	done <"$ROOT/platform-image/manifest.lock"
	echo "uboot_commit=$uboot_pin"
	echo "platform_image_dirty=no"
} >"$pi/build-info.txt"
for f in m7.bin sm.bin bl31.bin tee.bin; do head -c 4096 /dev/urandom >"$fx/$f"; done
echo "m7_sha256=$(sha256sum "$fx/m7.bin" | cut -d' ' -f1)" >>"$lock"
echo "ele_container_sha256=$(sha256sum "$fx/ele.bin" | cut -d' ' -f1)" >>"$lock"
real=(--platform-image "$pi" --m7 "$fx/m7.bin" --ele "$fx/ele.bin" --accept-ele-licence
	--system-manager "$fx/sm.bin" --bl31 "$fx/bl31.bin" --tee "$fx/tee.bin" --lock "$lock")
run "$ROOT/scripts/boot-image-inputs.sh" --check --require-real "${real[@]}"
check "fixtures: the input check takes all eight inputs as real" 0 "ele.bin real" "m7_image.bin real" "u-boot.bin real"

# --- the reference policy: a TEST fixture written from an image the test signs
# with its own copy of srk0 (the policy names payload digests, not signatures) ---
ref=$TMP_ROOT/ref
mkdir -m 700 "$ref"
"$ROOT/scripts/boot-image-inputs.sh" --collect "$ref/in" --require-real "${real[@]}" >/dev/null
for f in ele.bin oei.bin m33_image.bin m7_image.bin spl.bin bl31.bin u-boot.bin tee.bin; do cp "$ref/in/$f" "$ref/$f"; done
cp "$keys"/srk[0-3].pub "$keys/srk0.pem" "$ref/"
"$py" -I - "$AHAB/boot-image.yaml" "$ref/ref.yaml" <<'PY'
import sys

import yaml

conf = yaml.safe_load(open(sys.argv[1]))
conf["containers"][0] = {"binary_container": {"path": "ele.bin"}}
for c in conf["containers"][1:]:
    c["container"]["signer"] = "type=file;file_path=srk0.pem"
    c["container"]["srk_table"] = {"srk_array": ["srk0.pub", "srk1.pub", "srk2.pub", "srk3.pub"]}
conf["output"] = "ref.bin"
yaml.safe_dump(conf, open(sys.argv[2], "w"), sort_keys=False)
PY
(cd "$ref" && "$nxpimage" ahab export -c ref.yaml --no-fuse-scripts) >"$TMP_ROOT/ref.log" 2>&1
srk_hash=$(cd "$ref" && "$py" -I "$AHAB/srk-hash.py" --srk-set oem ref.yaml)
policy=$TMP_ROOT/policy.txt
run "$AHAB/boot-image.sh" policy "$ref/ref.bin" "$srk_hash" "$vnd_hash" "$policy"
check "fixtures: the reference policy is written" 0 "TEST fixture"
rm -rf "$ref"

# --- the test HSM: srk0 on 127.0.0.1, an ephemeral port ---
hsm=$TMP_ROOT/hsm
mkdir -m 700 "$hsm"
mv "$keys/srk0.pem" "$hsm/srk0.pem"
"$py" -I "$AHAB/test-hsm.py" "$hsm/srk0.pem" "$hsm/port" "$hsm/hsm.log" 2>"$hsm/hsm.err" &
hsm_pid=$!
for _ in $(seq 1 100); do
	[ -s "$hsm/port" ] && break
	kill -0 "$hsm_pid" 2>/dev/null || break
	sleep 0.1
done
port=$(tr -d '[:space:]' <"$hsm/port")
expect "test HSM: listens on an ephemeral loopback port" [ -n "$port" ]
signer="type=proxy;host=127.0.0.1;port=$port;url_prefix=api;prehash=sha384"

# sign <out dir> [VAR=value...] -- [extra input options]: one run of the script
# with the good settings, overridden by the VAR=value words.
sign() {
	local out=$1 envs=()
	shift
	while [ $# -gt 0 ] && [ "$1" != -- ]; do
		envs+=("$1")
		shift
	done
	[ $# -eq 0 ] || shift
	run env BI_SIGNER="$signer" BI_SRK_PUBKEYS="$pubs" BI_POLICY="$policy" BI_OUT="$out" \
		SM_OUT="$TMP_ROOT/no-sm" SW_OUT="$TMP_ROOT/no-sw" "${envs[@]}" "$SCRIPT" "$@"
}
nothing_in() { [ ! -e "$1" ]; }

# --- the good run ---
sign "$TMP_ROOT/out" -- "${real[@]}"
check "sign: the image is signed through the test HSM and accepted" 0 \
	"inputs: real" "export: O1 and O2 signed through the proxy signature provider" \
	"stage 2.1: PASS" "stage 2.2: PASS" "stage 2.3: PASS" "accept: OK" "SRK table hash: $srk_hash" "boot-image-sign: OK"
out=$TMP_ROOT/out
has_all() { local f; for f in "$@"; do [ -s "$f" ] || return 1; done; }
expect "sign: BI_OUT holds the image, the SRK table hash, inputs.txt, record.txt and SHA256SUMS" \
	has_all "$out/boot-image.bin" "$out/srk-table-hash.txt" "$out/inputs.txt" "$out/record.txt" "$out/SHA256SUMS"
# shellcheck disable=SC2016 # $1 expands in the inner shell
expect "sign: SHA256SUMS holds every output" sh -c 'cd "$1" && sha256sum -c SHA256SUMS >/dev/null' _ "$out"
expect "sign: srk-table-hash.txt is the hash of the four public keys" [ "$(tr -d '[:space:]' <"$out/srk-table-hash.txt")" = "$srk_hash" ]
n=0
while read -r w _; do [ "$w" != input ] || n=$((n + 1)); done <"$out/record.txt"
expect "sign: record.txt has a digest line for each of the eight inputs" [ "$n" -eq 8 ]
rec=$(cat "$out/record.txt")
rec_has() { local w; for w in "$@"; do [ "${rec/"$w"/}" != "$rec" ] || return 1; done; }
expect "sign: record.txt names the tool versions, the policy and the image digests" \
	rec_has "tool nxpimage" "policy " "image boot-image.bin " "srk_table_hash $srk_hash"
expect "sign: record.txt has no STAND-IN" [ "${rec/STAND-IN/}" = "$rec" ]
expect "sign: record.txt does not carry the signer's address" [ "${rec/$port/}" = "$rec" ]
n=0
while IFS= read -r l; do [[ "$l" != "sign sha384 "* ]] || n=$((n + 1)); done <"$hsm/hsm.log"
expect "sign: the test HSM signed the two OEM containers (SHA-384 digests)" [ "$n" -eq 2 ]
run "$AHAB/accept.sh" "$out/boot-image.bin" "$policy" "$AHAB/boot-image-manifest.yaml"
check "sign: accept.sh accepts the image in BI_OUT" 0 "accept: OK"
leak=0
for f in "$out"/*; do
	if grep -q -a 'PRIVATE KEY' "$f"; then leak=1; fi
	case "$f" in *.bcf) leak=1 ;; esac
done
expect "sign: BI_OUT holds no private key and no fuse script" [ "$leak" -eq 0 ]
run "$ROOT/scripts/ahab/boot-image.sh" verify "$out/boot-image.bin"
check "sign: nxpimage ahab verify accepts the image" 0 "verify: OK"

# --- refusals: nothing signed, nothing written ---
sign "$TMP_ROOT/o1" BI_SIGNER= -- "${real[@]}"
check "refuse: an unset BI_SIGNER" nonzero "BI_SIGNER is not set"
expect "refuse: an unset BI_SIGNER writes nothing" nothing_in "$TMP_ROOT/o1"
sign "$TMP_ROOT/o2" BI_POLICY= -- "${real[@]}"
check "refuse: an unset BI_POLICY (no default policy)" nonzero "BI_POLICY is not set"
sign "$TMP_ROOT/o3" BI_POLICY="$TMP_ROOT/no-such-policy.txt" -- "${real[@]}"
check "refuse: a run without a policy file" nonzero "no such (or unreadable) policy file"
expect "refuse: a run without a policy file writes nothing" nothing_in "$TMP_ROOT/o3"
sign "$TMP_ROOT/o4" BI_SIGNER="$hsm/srk0.pem" -- "${real[@]}"
check "refuse: a private key path as BI_SIGNER" nonzero "BI_SIGNER names a file"
sign "$TMP_ROOT/o5" BI_SIGNER="type=file;file_path=$hsm/srk0.pem" -- "${real[@]}"
check "refuse: a type=file signature provider" nonzero "type=file provider"
sign "$TMP_ROOT/o6" BI_SIGNER="type=custom;key=$hsm/srk0.pem" -- "${real[@]}"
check "refuse: a signature provider naming a private key file" nonzero "a private key file is never given to the build"
sign "$TMP_ROOT/o7" BI_SRK_PUBKEYS="$hsm/srk0.pem $keys/srk1.pub $keys/srk2.pub $keys/srk3.pub" -- "${real[@]}"
check "refuse: a private key among the SRK public keys" nonzero "only public keys are given to the build"
expect "refuse: a private key path writes nothing" nothing_in "$TMP_ROOT/o7"
sign "$TMP_ROOT/o8" BI_SRK_PUBKEYS="$keys/srk0.pub $keys/srk1.pub $keys/srk2.pub" -- "${real[@]}"
check "refuse: three SRK public keys" nonzero "want the four SRK public keys"
noele=()
for a in "${real[@]}"; do [ "$a" != "$fx/ele.bin" ] && [ "$a" != --ele ] && noele+=("$a"); done
sign "$TMP_ROOT/o9" -- "${noele[@]}"
check "refuse: a stand-in ELE container" nonzero "STAND-IN inputs: ele.bin" "nothing signed"
expect "refuse: a stand-in writes nothing" nothing_in "$TMP_ROOT/o9"
sign "$TMP_ROOT/o10" -- --collect "$TMP_ROOT/x" "${real[@]}"
check "refuse: --collect among the input options" nonzero "give only INPUT OPTIONS"

sign "$TMP_ROOT/o12" BI_SRK_PUBKEYS= -- "${real[@]}"
check "refuse: an unset BI_SRK_PUBKEYS" nonzero "BI_SRK_PUBKEYS is not set: no SRK public keys, nothing signed"
expect "refuse: an unset BI_SRK_PUBKEYS writes nothing" nothing_in "$TMP_ROOT/o12"
sign "$TMP_ROOT/o13" BI_OUT= -- "${real[@]}"
check "refuse: an unset BI_OUT" nonzero "BI_OUT is not set"
expect "refuse: an unset BI_OUT writes nothing" nothing_in "$TMP_ROOT/o13"

# --- the deny-listed public test SRKs, derived here as test/srk_denylist_test.sh
# derives them (okp-fixed-keys.py, into this test's temp directory only) ---
okp=$TMP_ROOT/okp
mkdir -m 700 "$okp"
"$py" -I "$AHAB/okp-fixed-keys.py" "$okp" >/dev/null || fail "okp-fixed-keys.py failed"
sign "$TMP_ROOT/o14" BI_SRK_PUBKEYS="$okp/srk0.pub $okp/srk1.pub $okp/srk2.pub $okp/srk3.pub" -- "${real[@]}"
check "refuse: the deny-listed public test SRKs" nonzero "srk-denylist: REFUSED" \
	"the SRK table holds a deny-listed public test SRK: nothing signed"
expect "refuse: the deny-listed public test SRKs write nothing" nothing_in "$TMP_ROOT/o14"
rm -rf "$okp"

# --- the private key guard fails closed. Throwaway keys, made here ---
gen=$TMP_ROOT/gen
mkdir -m 700 "$gen"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$gen/nested.pem" 2>/dev/null
openssl pkey -in "$gen/nested.pem" -outform DER -out "$gen/pkcs8.der" 2>/dev/null
ssh-keygen -q -t ed25519 -N '' -C '' -f "$gen/id_ed25519" >/dev/null
head -c 512 /dev/urandom >"$gen/blob.bin"
# A mktemp shim plants one file in the work directory the script makes (only
# when boot-image-sign.sh itself is the caller), so the scans run on the real
# script path.
shim=$TMP_ROOT/shim
mkdir "$shim"
cat >"$shim/mktemp" <<'EOF'
#!/bin/sh
d=$("$PLANT_MKTEMP" "$@") || exit 1
case "$(tr '\000' ' ' <"/proc/$PPID/cmdline" 2>/dev/null)" in
*boot-image-sign.sh*)
	mkdir -p "$d/$PLANT_DIR"
	cp "$PLANT_SRC" "$d/$PLANT_DIR/"
	[ -z "${PLANT_MODE:-}" ] || chmod "$PLANT_MODE" "$d/$PLANT_DIR/${PLANT_SRC##*/}"
	;;
esac
echo "$d"
EOF
chmod 755 "$shim/mktemp"
plant_mktemp=$(command -v mktemp)
# planted <out dir> <file> <dir in the work directory> [mode]: a run with <file> planted.
planted() {
	sign "$1" PATH="$shim:$PATH" PLANT_MKTEMP="$plant_mktemp" PLANT_SRC="$2" PLANT_DIR="$3" PLANT_MODE="${4:-}" -- "${real[@]}"
}
planted "$TMP_ROOT/o15" "$gen/nested.pem" deep/.hidden
check "refuse: a PEM private key nested in the work directory" nonzero \
	"the work directory holds a private key (deep/.hidden/nested.pem)" \
	"before export: the work directory failed the private key check: nothing signed"
expect "refuse: a nested PEM key writes nothing" nothing_in "$TMP_ROOT/o15"
planted "$TMP_ROOT/o16" "$gen/id_ed25519" ssh
check "refuse: an OpenSSH private key in the work directory" nonzero \
	"the work directory holds a private key (ssh/id_ed25519)" "failed the private key check"
expect "refuse: an OpenSSH key writes nothing" nothing_in "$TMP_ROOT/o16"
planted "$TMP_ROOT/o17" "$gen/pkcs8.der" der
check "refuse: a DER PKCS#8 private key in the work directory" nonzero \
	"the work directory holds a private key (der/pkcs8.der)" "failed the private key check"
expect "refuse: a DER key writes nothing" nothing_in "$TMP_ROOT/o17"
if [ "$(id -u)" -eq 0 ]; then
	echo "skip refuse: unreadable files (run as root, a mode 000 file is still readable; CI runs as uid 10001)"
else
	planted "$TMP_ROOT/o18" "$gen/blob.bin" u 000
	check "refuse: an unreadable file in the work directory" nonzero \
		"cannot read " "u/blob.bin: not checked" "failed the private key check"
	expect "refuse: an unreadable work file writes nothing" nothing_in "$TMP_ROOT/o18"
	cp "$keys/srk3.pub" "$gen/srk3-unreadable.pub"
	chmod 000 "$gen/srk3-unreadable.pub"
	sign "$TMP_ROOT/o19" BI_SRK_PUBKEYS="$keys/srk0.pub $keys/srk1.pub $keys/srk2.pub $gen/srk3-unreadable.pub" -- "${real[@]}"
	check "refuse: an unreadable SRK public key file" nonzero \
		"cannot read $gen/srk3-unreadable.pub: not checked" "only public keys are given to the build"
	expect "refuse: an unreadable SRK public key writes nothing" nothing_in "$TMP_ROOT/o19"
	chmod 000 "$gen/blob.bin"
	sign "$TMP_ROOT/o20" BI_SIGNER="$signer;cert=$gen/blob.bin" -- "${real[@]}"
	check "refuse: a signature provider naming an unreadable file" nonzero \
		"cannot read $gen/blob.bin: not checked" "a private key file is never given to the build"
	expect "refuse: an unreadable signer file writes nothing" nothing_in "$TMP_ROOT/o20"
fi
rm -rf "$gen"

# --- a policy whose SRK_TABLE_HASH differs: rejected at stage 2.2 ---
other=$TMP_ROOT/policy-other.txt
while IFS= read -r l; do
	case "$l" in SRK_TABLE_HASH=*) echo "SRK_TABLE_HASH=$(printf '%0128d' 7)" ;; *) echo "$l" ;; esac
done <"$policy" >"$other"
sign "$TMP_ROOT/o11" BI_POLICY="$other" -- "${real[@]}"
check "reject: a policy with another SRK_TABLE_HASH fails at stage 2.2" nonzero "stage 2.1: PASS" "stage 2.2: REJECT anchor" "nothing written"
expect "reject: the rejected image is not written" nothing_in "$TMP_ROOT/o11"

# --- make boot-image ---
run make -s -n -C "$ROOT" boot-image BI_OUT="$TMP_ROOT/mk"
check "make: boot-image runs boot-image-sign.sh with the BI_ inputs" 0 "scripts/ahab/boot-image-sign.sh" "--platform-image \"\$BI_PLATFORM_IMAGE\"" "--ele \"\$BI_ELE\""

finish
