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

hsm_pids=
cleanup() {
	local p
	for p in $hsm_pids; do kill "$p" 2>/dev/null || true; done
	for p in $hsm_pids; do wait "$p" 2>/dev/null || true; done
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

# rnd <bytes> <file>: four zero bytes, then <bytes>-4 random bytes. SPSDK
# "nxpimage ahab verify" reads a fourth container slot at 0xC000, where the
# first payload of a three-container image sits; a payload whose byte 3 is
# 0x82 or 0x87 looks like a container tag there and fails the verify.
rnd() {
	{ printf '\0\0\0\0'; head -c $(($1 - 4)) /dev/urandom; } >"$2"
}

# --- the fixture V1: an ELE container signed with the vendor set ---
rnd 8192 "$keys/ele-fw.bin"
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
for f in u-boot.bin u-boot-spl.bin; do rnd 4096 "$pi/$f"; done
parts=$TMP_ROOT/oei-parts
mkdir "$parts"
rnd 2049 "$parts/oei-m33-ddr.bin"
rnd 513 "$parts/fx_imem.bin"
rnd 258 "$parts/fx_dmem.bin"
rnd 511 "$parts/fx_imem_qb.bin"
rnd 130 "$parts/fx_dmem_qb.bin"
joined_oei "$pi/oei.bin" "$parts/oei-m33-ddr.bin" "$parts/fx_imem.bin" "$parts/fx_dmem.bin" \
	"$parts/fx_imem_qb.bin" "$parts/fx_dmem_qb.bin" >"$TMP_ROOT/oei-lines"
(cd "$pi" && sha256sum u-boot.bin u-boot-spl.bin oei.bin >SHA256SUMS)
lock=$fx/inputs.lock
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in m7_*=*) ;; *) echo "$line" ;; esac
done <"$ROOT/boot-container/inputs.lock" >"$lock"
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
	echo "uboot_ftpm_nv=reefs"
	echo "platform_image_dirty=no"
	cat "$TMP_ROOT/oei-lines"
} >"$pi/build-info.txt"
for f in m7.bin sm.bin bl31.bin tee.bin; do rnd 4096 "$fx/$f"; done
{
	printf 'm7_repo=https://example.invalid/trusted-firmware\nm7_commit=1111111111111111111111111111111111111111\n'
	echo "m7_sha256=$(sha256sum "$fx/m7.bin" | cut -d' ' -f1)"
	echo "ele_container_sha256=$(sha256sum "$fx/ele.bin" | cut -d' ' -f1)"
} >>"$lock"
real=(--platform-image "$pi" --m7 "$fx/m7.bin" --ele "$fx/ele.bin" --accept-ele-licence
	--system-manager "$fx/sm.bin" --bl31 "$fx/bl31.bin" --tee "$fx/tee.bin" --lock "$lock")
run "$ROOT/scripts/boot-image-inputs.sh" --check --require-real "${real[@]}"
check "fixtures: the input check takes all eight inputs as real" 0 "ele.bin real" "m7_image.bin real" "u-boot.bin real"

# --- the reference policy: a TEST fixture written from an image the test signs
# with its own copy of srk0 (the policy names payload digests, not signatures) ---
# ref_policy <key dir> <hash_type> <policy file>: the policy of the image signed
# with <key dir>/srk0.pem over <key dir>/srk[0-3].pub, its O1 and O2 image
# entries hashed with <hash_type>; sets ref_srk_hash, leaves run's OUT.
ref_policy() {
	local kd=$1 ht=$2 ref=$TMP_ROOT/ref f
	mkdir -m 700 "$ref"
	"$ROOT/scripts/boot-image-inputs.sh" --collect "$ref/in" --require-real "${real[@]}" >/dev/null
	for f in ele.bin oei.bin m33_image.bin m7_image.bin spl.bin bl31.bin u-boot.bin tee.bin; do cp "$ref/in/$f" "$ref/$f"; done
	cp "$kd"/srk[0-3].pub "$kd/srk0.pem" "$ref/"
	"$py" -I - "$AHAB/boot-image.yaml" "$ref/ref.yaml" "$ht" <<'PY'
import sys

import yaml

conf = yaml.safe_load(open(sys.argv[1]))
conf["containers"][0] = {"binary_container": {"path": "ele.bin"}}
for c in conf["containers"][1:]:
    c["container"]["signer"] = "type=file;file_path=srk0.pem"
    c["container"]["srk_table"] = {"srk_array": ["srk0.pub", "srk1.pub", "srk2.pub", "srk3.pub"]}
    for img in c["container"]["images"]:
        img["hash_type"] = sys.argv[3]
conf["output"] = "ref.bin"
yaml.safe_dump(conf, open(sys.argv[2], "w"), sort_keys=False)
PY
	(cd "$ref" && "$nxpimage" ahab export -c ref.yaml --no-fuse-scripts) >"$TMP_ROOT/ref.log" 2>&1
	ref_srk_hash=$(cd "$ref" && "$py" -I "$AHAB/srk-hash.py" --srk-set oem ref.yaml)
	run "$AHAB/boot-image.sh" policy "$ref/ref.bin" "$ref_srk_hash" "$vnd_hash" "$3"
	rm -rf "$ref"
}
policy=$TMP_ROOT/policy.txt
ref_policy "$keys" sha384 "$policy"
srk_hash=$ref_srk_hash
check "fixtures: the reference policy is written" 0 "TEST fixture"

# --- the test HSM: srk0 on 127.0.0.1, an ephemeral port ---
hsm=$TMP_ROOT/hsm
mkdir -m 700 "$hsm"
mv "$keys/srk0.pem" "$hsm/srk0.pem"
# start_hsm <dir>: test-hsm.py on <dir>/srk0.pem; sets port once it listens
start_hsm() {
	local pid
	"$py" -I "$AHAB/test-hsm.py" "$1/srk0.pem" "$1/port" "$1/hsm.log" 2>"$1/hsm.err" &
	pid=$!
	hsm_pids="$hsm_pids $pid"
	for _ in $(seq 1 100); do
		[ -s "$1/port" ] && break
		kill -0 "$pid" 2>/dev/null || break
		sleep 0.1
	done
	port=$(tr -d '[:space:]' <"$1/port")
}
start_hsm "$hsm"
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
# readers read BI_OUT/current/, a link to the version directory
out=$TMP_ROOT/out/current
# is_current <link>: a relative link to a version directory v.* beside it
is_current() {
	local t
	[ -L "$1" ] && t=$(readlink "$1") || return 1
	case "$t" in */*) return 1 ;; v.*) [ -d "$1" ] ;; *) return 1 ;; esac
}
expect "sign: a new BI_OUT holds current, a relative link to a version directory v.*" is_current "$out"
has_all() { local f; for f in "$@"; do [ -s "$f" ] || return 1; done; }
# sums_ok <dir>: the SHA256SUMS in dir matches every file it lists.
sums_ok() { (cd "$1" && sha256sum -c SHA256SUMS >/dev/null); }
expect "sign: BI_OUT holds the image, the SRK table hash, inputs.txt, record.txt and SHA256SUMS" \
	has_all "$out/boot-image.bin" "$out/srk-table-hash.txt" "$out/inputs.txt" "$out/record.txt" "$out/SHA256SUMS"
expect "sign: SHA256SUMS holds every output" sums_ok "$out"
expect "sign: srk-table-hash.txt is the hash of the four public keys" [ "$(tr -d '[:space:]' <"$out/srk-table-hash.txt")" = "$srk_hash" ]
n=0
while read -r w _; do [ "$w" != input ] || n=$((n + 1)); done <"$out/record.txt"
expect "sign: record.txt has a digest line for each of the eight inputs" [ "$n" -eq 8 ]
rec=$(cat "$out/record.txt")
rec_has() { local w; for w in "$@"; do [ "${rec/"$w"/}" != "$rec" ] || return 1; done; }
expect "sign: record.txt names the tool versions, the policy and the image digests" \
	rec_has "tool nxpimage" "policy " "image boot-image.bin " "srk_table_hash $srk_hash"
expect "sign: record.txt has no STAND-IN" [ "${rec/STAND-IN/}" = "$rec" ]
# no_address <text> <port>: the text holds no form of the signer's address; the
# digits of the port alone can also stand inside a digest.
no_address() {
	local re="port=$2|:$2([^0-9]|\$)"
	[[ "$1" != *127.0.0.1* ]] && [[ ! "$1" =~ $re ]]
}
has_address() { ! no_address "$@"; }
expect "sign: record.txt does not carry the signer's address" no_address "$rec" "$port"
for w in "$signer" "host 127.0.0.1" "port=$port" "localhost:$port" "http://localhost:$port/api"; do
	expect "sign: a record with '${w/"$port"/<port>}' carries the signer's address" \
		has_address "$rec"$'\n'"signer $w"$'\n'"end" "$port"
done
expect "sign: the digits of the port inside a digest are not the signer's address" \
	no_address "$rec"$'\n'"input x ab${port}cd" "$port"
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
expect "sign: record.txt names the SRK type and the hash of the key set" \
	rec_has "srk_type ecdsa secp384r1" "hash_type sha384"

# layout <image> <dir>: rm-layout-check.py's reading of O1 and O2 (containers 1
# and 2, one header slot apart): per container "c<k> <hash of each entry>
# <coordinate size of the SRK record used>", and each container from its
# header on written to <dir>/c<k>.bin for msg-sig-check.py.
layout() {
	mkdir -p "$2"
	run "$py" -I - "$AHAB/rm-layout-check.py" "$1" "$2" <<'PY'
import runpy
import struct
import sys

rm = runpy.run_path(sys.argv[1])
d = open(sys.argv[2], "rb").read()
for k in (1, 2):
    start = k * rm["SLOT"]
    w2, w3 = struct.unpack_from("<2I", d, start + 8)
    n, sigoff = w2 >> 24, w3 & 0xFFFF
    flags = struct.unpack_from("<I", d, start + 4)[0]
    sel = (flags >> 4) & 0x3
    names = set()
    for i in range(n):
        fl = struct.unpack_from("<I", d, start + rm["ARRAY_START"] + rm["ENTRY_SIZE"] * i + 24)[0]
        names.add(rm["HASHES"][(fl >> 8) & 0xF][0])
    sb = start + sigoff
    srk = struct.unpack_from("<H", d, sb + 6)[0]
    q = sb + srk + 8 + 4
    for _ in range(sel):
        q += struct.unpack_from("<H", d, q + 1)[0]
    coord = rm["ECDSA_COORD"][d[q + 5]]
    print("c%d %s %d" % (k, " ".join(sorted(names)), coord))
    open("%s/c%d.bin" % (sys.argv[3], k), "wb").write(d[start:])
PY
}
layout "$out/boot-image.bin" "$TMP_ROOT/c384"
check "sign: a P-384 set: O1 and O2 hash with SHA-384, 48-byte coordinates" 0 "c1 sha384 48" "c2 sha384 48"
run "$py" -I "$AHAB/msg-sig-check.py" "$TMP_ROOT/c384/c1.bin" "$keys/srk0.pub"
check "sign: msg-sig-check.py accepts the signature of O1 (P-384)" 0

# --- a P-256 SRK set: the hash, the signature and its coordinates follow the
# keys. Its own reference policy and its own test HSM ---
k256=$TMP_ROOT/k256
mkdir -m 700 "$k256"
for k in srk0 srk1 srk2 srk3; do
	"$venv/bin/nxpcrypto" key generate -k secp256r1 -o "$k256/$k.pem" >/dev/null 2>&1
done
rm -f "$k256"/srk[1-3].pem
pubs256="$k256/srk0.pub $k256/srk1.pub $k256/srk2.pub $k256/srk3.pub"
policy256=$TMP_ROOT/policy-p256.txt
ref_policy "$k256" sha256 "$policy256"
srk_hash256=$ref_srk_hash
check "fixtures: the P-256 reference policy is written" 0 "TEST fixture"
hsm256=$TMP_ROOT/hsm256
mkdir -m 700 "$hsm256"
mv "$k256/srk0.pem" "$hsm256/srk0.pem"
start_hsm "$hsm256"
expect "test HSM: the P-256 signer listens on an ephemeral loopback port" [ -n "$port" ]
signer256="type=proxy;host=127.0.0.1;port=$port;url_prefix=api;prehash=sha256"
sign "$TMP_ROOT/p256" BI_SIGNER="$signer256" BI_SRK_PUBKEYS="$pubs256" BI_POLICY="$policy256" -- "${real[@]}"
check "sign: a P-256 set is signed with SHA-256 and accepted" 0 \
	"key set: srk_type=ecdsa curve=secp256r1 hash_type=sha256" "accept: OK" "SRK table hash: $srk_hash256" "boot-image-sign: OK"
img256=$TMP_ROOT/p256/current/boot-image.bin
run python3 -I "$AHAB/rm-layout-check.py" "$img256" --profile "$AHAB/boot-image-rm-profile.txt" \
	--srk-hash "$srk_hash256" --nxp-srk-hash "$vnd_hash"
check "sign: rm-layout-check.py passes the P-256 image" 0 "rm-layout: OK"
layout "$img256" "$TMP_ROOT/c256"
check "sign: a P-256 set: O1 and O2 hash with SHA-256, 32-byte coordinates" 0 "c1 sha256 32" "c2 sha256 32"
for c in 1 2; do
	run "$py" -I "$AHAB/msg-sig-check.py" "$TMP_ROOT/c256/c$c.bin" "$k256/srk0.pub"
	check "sign: msg-sig-check.py accepts the signature of O$c (P-256)" 0
done
rec=$(cat "$TMP_ROOT/p256/current/record.txt")
expect "sign: the P-256 record.txt names the SRK type and SHA-256" rec_has "srk_type ecdsa secp256r1" "hash_type sha256"
n=0
while IFS= read -r l; do [[ "$l" != "sign sha256 "* ]] || n=$((n + 1)); done <"$hsm256/hsm.log"
expect "sign: the P-256 test HSM signed the two OEM containers (SHA-256 digests)" [ "$n" -eq 2 ]
rm -rf "$TMP_ROOT/c384" "$TMP_ROOT/c256" "$TMP_ROOT/p256"

# --- the key set refuses: nothing signed, nothing written ---
nsig() { local l c=0; while IFS= read -r l; do [[ "$l" != "sign "* ]] || c=$((c + 1)); done <"$1"; echo "$c"; }
before=$(($(nsig "$hsm/hsm.log") + $(nsig "$hsm256/hsm.log")))
sign "$TMP_ROOT/o50" BI_SRK_PUBKEYS="$k256/srk0.pub $k256/srk1.pub $k256/srk2.pub $keys/srk3.pub" -- "${real[@]}"
check "refuse: a mixed P-256/P-384 SRK set" nonzero "mixed set" "key-set.py refused the SRK set: nothing signed"
expect "refuse: a mixed SRK set writes nothing" nothing_in "$TMP_ROOT/o50"
sign "$TMP_ROOT/o51" BI_SIGNER="${signer%prehash=sha384}prehash=sha256" -- "${real[@]}"
check "refuse: a signer prehash other than the SRK set's" nonzero \
	"BI_SIGNER prehash=sha256 is not the SRK set's prehash=sha384 (secp384r1): nothing signed"
expect "refuse: a signer prehash other than the set's writes nothing" nothing_in "$TMP_ROOT/o51"
sign "$TMP_ROOT/o52" BI_SIGNER="$signer" BI_SRK_PUBKEYS="$pubs256" BI_POLICY="$policy256" -- "${real[@]}"
check "refuse: a P-256 set with a prehash=sha384 signer" nonzero \
	"BI_SIGNER prehash=sha384 is not the SRK set's prehash=sha256 (secp256r1): nothing signed"
expect "refuse: a P-256 set with a SHA-384 signer writes nothing" nothing_in "$TMP_ROOT/o52"
expect "refuse: the key set refusals send nothing to a signer" \
	[ "$(($(nsig "$hsm/hsm.log") + $(nsig "$hsm256/hsm.log")))" -eq "$before" ]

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
# A mktemp shim plants one file (a link is planted as the link itself) in the
# work directory the script makes (only when boot-image-sign.sh itself is the
# caller, and only its "mktemp -d" with no template: not the staging directory
# of BI_OUT), so the scans run on the real script path.
shim=$TMP_ROOT/shim
mkdir "$shim"
cat >"$shim/mktemp" <<'EOF'
#!/bin/sh
d=$("$PLANT_MKTEMP" "$@") || exit 1
case "$*/$(tr '\000' ' ' <"/proc/$PPID/cmdline" 2>/dev/null)" in
-d/*boot-image-sign.sh*)
	mkdir -p "$d/$PLANT_DIR"
	cp -P "$PLANT_SRC" "$d/$PLANT_DIR/"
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

# --- the signer check: only ENOENT means "not a path"; any other stat error
# (ELOOP, ENOTDIR, ...) fails the run ---
ln -s "$gen/loop" "$gen/loop"
head -c 64 /dev/urandom >"$gen/plain.bin"
sign "$TMP_ROOT/o21" BI_SIGNER="$signer;cert=$gen/loop" -- "${real[@]}"
check "refuse: a signature provider naming a link loop (ELOOP)" nonzero \
	"cannot read $gen/loop: not checked" "a private key file is never given to the build"
expect "refuse: a link loop in the signer writes nothing" nothing_in "$TMP_ROOT/o21"
sign "$TMP_ROOT/o22" BI_SIGNER="$signer;cert=$gen/plain.bin/x" -- "${real[@]}"
check "refuse: a signature provider naming a path through a file (ENOTDIR)" nonzero \
	"cannot read $gen/plain.bin/x: not checked" "a private key file is never given to the build"
expect "refuse: a path through a file in the signer writes nothing" nothing_in "$TMP_ROOT/o22"
sign "$TMP_ROOT/o23" BI_SIGNER="$signer;cert=$gen/no-such-file" -- "${real[@]}"
signer_passed() { [ "${OUT/never given to the build/}" = "$OUT" ] && [ "${OUT/inputs: real/}" != "$OUT" ]; }
expect "signer: a field naming a missing path (ENOENT) passes the check" signer_passed

# --- one test per key form, every key made here (none is committed) ---
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$gen/rsa8.pem" 2>/dev/null
openssl pkey -in "$gen/rsa8.pem" -traditional -out "$gen/rsa.pem" 2>/dev/null
openssl pkey -in "$gen/rsa8.pem" -traditional -outform DER -out "$gen/rsa.der" 2>/dev/null
openssl ec -in "$gen/nested.pem" -out "$gen/ec.pem" 2>/dev/null
openssl ec -in "$gen/nested.pem" -outform DER -out "$gen/ec.der" 2>/dev/null
kp=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
KP=$kp openssl pkcs8 -topk8 -v2 aes-256-cbc -in "$gen/nested.pem" -passout env:KP -out "$gen/enc.pem" 2>/dev/null
# pem_kind <file> <word>: the first line is a PEM header "BEGIN <word> ..."
pem_kind() { local l; IFS= read -r l <"$1" && [[ "$l" == "-----BEGIN $2 "* ]]; }
expect "keys: enc.pem is an encrypted PKCS#8 PEM key" pem_kind "$gen/enc.pem" ENCRYPTED
expect "keys: rsa.pem is a PKCS#1 RSA PEM key" pem_kind "$gen/rsa.pem" RSA
expect "keys: ec.pem is a SEC1 EC PEM key" pem_kind "$gen/ec.pem" EC
expect "keys: rsa.der is a DER RSA key" openssl rsa -inform DER -in "$gen/rsa.der" -noout
expect "keys: ec.der is a DER EC key" openssl ec -inform DER -in "$gen/ec.der" -noout
# refused_plant <case> <out dir> <file> <dir in the work directory> <reported path>
refused_plant() {
	planted "$2" "$3" "$4"
	check "refuse: $1 in the work directory" nonzero \
		"the work directory holds a private key ($5)" "before export: the work directory failed the private key check"
	expect "refuse: $1 writes nothing" nothing_in "$2"
}
refused_plant "an encrypted PEM private key" "$TMP_ROOT/o24" "$gen/enc.pem" k k/enc.pem
refused_plant "an RSA PEM private key (PKCS#1)" "$TMP_ROOT/o25" "$gen/rsa.pem" k k/rsa.pem
refused_plant "an EC PEM private key (SEC1)" "$TMP_ROOT/o26" "$gen/ec.pem" k k/ec.pem
refused_plant "a DER PKCS#1 RSA private key" "$TMP_ROOT/o27" "$gen/rsa.der" k k/rsa.der
refused_plant "a DER SEC1 EC private key" "$TMP_ROOT/o28" "$gen/ec.der" k k/ec.der

# --- links in the work directory: a link to a file is followed and scanned; a
# link to a directory and a dangling link are refused ---
lnk=$TMP_ROOT/lnk
mkdir "$lnk"
ln -s "$gen" "$lnk/dir.lnk"
ln -s "$keys/srk1.pub" "$lnk/pub.lnk"
ln -s "$gen/rsa.pem" "$lnk/key.lnk"
ln -s "$gen/no-such-file" "$lnk/dangling.lnk"
planted "$TMP_ROOT/o29" "$lnk/dir.lnk" l
check "refuse: a link to a directory in the work directory" nonzero \
	"l/dir.lnk is a link to a directory: not checked" "failed the private key check"
expect "refuse: a link to a directory writes nothing" nothing_in "$TMP_ROOT/o29"
planted "$TMP_ROOT/o30" "$lnk/key.lnk" l
check "refuse: a link to a private key file is followed and scanned" nonzero \
	"the work directory holds a private key (l/key.lnk)" "failed the private key check"
expect "refuse: a link to a private key writes nothing" nothing_in "$TMP_ROOT/o30"
planted "$TMP_ROOT/o31" "$lnk/dangling.lnk" l
check "refuse: a dangling link in the work directory" nonzero \
	"l/dangling.lnk is a dangling or looping link: not checked" "failed the private key check"
expect "refuse: a dangling link writes nothing" nothing_in "$TMP_ROOT/o31"
planted "$TMP_ROOT/o32" "$lnk/pub.lnk" l
check "sign: a link to a public key file is followed, scanned and passes" 0 "accept: OK" "boot-image-sign: OK"
expect "sign: a run with a link to a public key writes every output" \
	has_all "$TMP_ROOT/o32/current/boot-image.bin" "$TMP_ROOT/o32/current/srk-table-hash.txt" "$TMP_ROOT/o32/current/inputs.txt" \
	"$TMP_ROOT/o32/current/record.txt" "$TMP_ROOT/o32/current/SHA256SUMS"
expect "sign: the planted link is not published to BI_OUT" nothing_in "$TMP_ROOT/o32/l"
expect "sign: the planted link is not in the published set" nothing_in "$TMP_ROOT/o32/current/l"
rm -rf "$lnk" "$TMP_ROOT/o32"
rm -rf "$gen"

# --- a policy whose SRK_TABLE_HASH differs: rejected at stage 2.2 ---
other=$TMP_ROOT/policy-other.txt
while IFS= read -r l; do
	case "$l" in SRK_TABLE_HASH=*) echo "SRK_TABLE_HASH=$(printf '%0128d' 7)" ;; *) echo "$l" ;; esac
done <"$policy" >"$other"
sign "$TMP_ROOT/o11" BI_POLICY="$other" -- "${real[@]}"
check "reject: a policy with another SRK_TABLE_HASH fails at stage 2.2" nonzero "stage 2.1: PASS" "stage 2.2: REJECT anchor" "nothing written"
expect "reject: the rejected image is not written" nothing_in "$TMP_ROOT/o11"

# --- the outputs are published by rename: a copy that fails part-way leaves no
# partial set and no staging directory. A cp shim fails (after writing a few
# bytes, as a full disk would) on the copy of record.txt into the staging
# directory of BI_OUT; every other cp is the real one ---
cpshim=$TMP_ROOT/cpshim
mkdir "$cpshim"
cat >"$cpshim/cp" <<'EOF'
#!/bin/sh
for last; do :; done
case "$last" in
"${BI_OUT%/}".tmp.*/record.txt | "${BI_OUT%/}"/v.*/record.txt)
	printf 'part' >"$last"
	exit 1
	;;
esac
exec "$CP_REAL" "$@"
EOF
chmod 755 "$cpshim/cp"
cp_real=$(command -v cp)
# no_stage <BI_OUT>: no staging directory beside it, no stray link in it and
# no version directory in it but the one current names
no_stage() {
	local g cur
	cur=$(readlink "$1/current" 2>/dev/null) || cur=
	for g in "$1".tmp.* "$1"/.tmp.* "$1"/.current "$1"/v.*/.current; do [ ! -e "$g" ] && [ ! -L "$g" ] || return 1; done
	for g in "$1"/v.*; do [ ! -e "$g" ] || [ "$g" = "$1/$cur" ] || return 1; done
}
expect "publish: the good run leaves no staging directory" no_stage "$TMP_ROOT/out"
sign "$TMP_ROOT/o40" PATH="$cpshim:$PATH" CP_REAL="$cp_real" -- "${real[@]}"
check "publish: a copy failing part-way into a new BI_OUT fails the run" nonzero \
	"accept: OK" "cannot write the outputs: nothing written to $TMP_ROOT/o40"
expect "publish: a failed copy creates no BI_OUT" nothing_in "$TMP_ROOT/o40"
expect "publish: a failed copy into a new BI_OUT leaves no staging directory" no_stage "$TMP_ROOT/o40"
# an existing BI_OUT: the old set, as a listing of every file with its digest
cp -a "$TMP_ROOT/out" "$TMP_ROOT/o41"
mkdir "$TMP_ROOT/o41/inputs" && echo keep >"$TMP_ROOT/o41/inputs/keep"
snap() { (cd "$1" && find . -print | LC_ALL=C sort && find . -type f -exec sha256sum {} + | LC_ALL=C sort && readlink current); }
old_set=$(snap "$TMP_ROOT/o41")
old_ver=$(readlink "$TMP_ROOT/o41/current")
sign "$TMP_ROOT/o41" PATH="$cpshim:$PATH" CP_REAL="$cp_real" -- "${real[@]}"
check "publish: a copy failing part-way into an existing BI_OUT fails the run" nonzero \
	"cannot write the outputs: nothing written to $TMP_ROOT/o41"
expect "publish: a failure before the publish leaves the old set byte-identical" [ "$(snap "$TMP_ROOT/o41")" = "$old_set" ]
expect "publish: a failed copy leaves the old SHA256SUMS whole and matching" sums_ok "$TMP_ROOT/o41/current"
expect "publish: a failed copy into an existing BI_OUT leaves no staging directory" no_stage "$TMP_ROOT/o41"
# the publish is one rename of the link: a mv shim records any per-file move
mvshim=$TMP_ROOT/mvshim
mkdir "$mvshim"
cat >"$mvshim/mv" <<'EOF'
#!/bin/sh
echo "mv $*" >>"$MV_LOG"
exec "$MV_REAL" "$@"
EOF
chmod 755 "$mvshim/mv"
sign "$TMP_ROOT/o41" PATH="$mvshim:$PATH" MV_REAL="$(command -v mv)" MV_LOG="$TMP_ROOT/mv.log" -- "${real[@]}"
check "publish: a run into an existing BI_OUT replaces the outputs" 0 "boot-image-sign: OK" "image: $TMP_ROOT/o41/current/boot-image.bin"
expect "publish: no file is moved in one by one" nothing_in "$TMP_ROOT/mv.log"
expect "publish: current names a new version directory" is_current "$TMP_ROOT/o41/current"
expect "publish: the link target changed" [ "$(readlink "$TMP_ROOT/o41/current")" != "$old_ver" ]
expect "publish: the old version directory is gone after the rename" nothing_in "$TMP_ROOT/o41/$old_ver"
expect "publish: the rest of BI_OUT is kept" [ "$(cat "$TMP_ROOT/o41/inputs/keep")" = keep ]
expect "publish: the replaced image is the new one" [ "$(sha256sum <"$TMP_ROOT/o41/current/boot-image.bin")" != "$(sha256sum <"$TMP_ROOT/out/current/boot-image.bin")" ]
expect "publish: the replaced SHA256SUMS matches the four outputs it lists" sums_ok "$TMP_ROOT/o41/current"
expect "publish: a run into an existing BI_OUT leaves no staging directory" no_stage "$TMP_ROOT/o41"
rm -rf "$TMP_ROOT/o41"
# an existing BI_OUT holding the flat set of the layout before current: the
# new set is published under current, then the flat set goes
mkdir "$TMP_ROOT/o42"
cp "$TMP_ROOT/out/current/"* "$TMP_ROOT/o42/"
sign "$TMP_ROOT/o42" -- "${real[@]}"
check "publish: a run into a BI_OUT with a flat old set succeeds" 0 "boot-image-sign: OK"
expect "publish: the flat old set is replaced by current" is_current "$TMP_ROOT/o42/current"
expect "publish: the flat old image is removed" nothing_in "$TMP_ROOT/o42/boot-image.bin"
expect "publish: the flat old SHA256SUMS is removed" nothing_in "$TMP_ROOT/o42/SHA256SUMS"
rm -rf "$TMP_ROOT/o42"
# --- the EXIT trap never removes the published set. The window covered: after
# the rename of the new link over BI_OUT/current, before the script clears its
# staging state. An rm shim (acting only when boot-image-sign.sh is its parent)
# runs the first command after the rename, the removal of the old version
# directory, then sends TERM to the script: no sleep, no race ---
rmshim=$TMP_ROOT/rmshim
mkdir "$rmshim"
cat >"$rmshim/rm" <<'EOF'
#!/bin/sh
"$RM_REAL" "$@"
rc=$?
case "$*/$(tr '\000' ' ' <"/proc/$PPID/cmdline" 2>/dev/null)" in
"-rf $RM_KILL_AT/"*boot-image-sign.sh*) kill -TERM "$PPID" ;;
esac
exit "$rc"
EOF
chmod 755 "$rmshim/rm"
cp -a "$TMP_ROOT/out" "$TMP_ROOT/o43"
old_ver=$(readlink "$TMP_ROOT/o43/current")
sign "$TMP_ROOT/o43" PATH="$rmshim:$PATH" RM_REAL="$(command -v rm)" RM_KILL_AT="$TMP_ROOT/o43/$old_ver" -- "${real[@]}"
check "trap: a TERM right after the publishing rename fails the run" nonzero
expect "trap: current still names a version directory after the TERM" is_current "$TMP_ROOT/o43/current"
expect "trap: current names the new version directory" [ "$(readlink "$TMP_ROOT/o43/current")" != "$old_ver" ]
expect "trap: the published set holds all five files" has_all "$TMP_ROOT/o43/current/boot-image.bin" \
	"$TMP_ROOT/o43/current/srk-table-hash.txt" "$TMP_ROOT/o43/current/inputs.txt" "$TMP_ROOT/o43/current/record.txt" "$TMP_ROOT/o43/current/SHA256SUMS"
expect "trap: the published SHA256SUMS matches" sums_ok "$TMP_ROOT/o43/current"
expect "trap: a TERM after the publish leaves no staging directory" no_stage "$TMP_ROOT/o43"
rm -rf "$TMP_ROOT/o43"
# --- a failed removal of the old set fails the run; the new set stays published ---
if [ "$(id -u)" -eq 0 ]; then
	echo "skip publish: an old version directory that cannot be removed (run as root, a mode 555 directory is still writable; CI runs as uid 10001)"
else
	cp -a "$TMP_ROOT/out" "$TMP_ROOT/o44"
	old_ver=$(readlink "$TMP_ROOT/o44/current")
	mkdir "$TMP_ROOT/o44/$old_ver/ro" && echo keep >"$TMP_ROOT/o44/$old_ver/ro/keep" && chmod 555 "$TMP_ROOT/o44/$old_ver/ro"
	sign "$TMP_ROOT/o44" -- "${real[@]}"
	check "publish: an old version directory that cannot be removed fails the run" nonzero \
		"published $TMP_ROOT/o44/current, but cannot remove the old set $TMP_ROOT/o44/$old_ver"
	expect "publish: the new set is published although the old one stays" is_current "$TMP_ROOT/o44/current"
	expect "publish: current names the new version directory" [ "$(readlink "$TMP_ROOT/o44/current")" != "$old_ver" ]
	expect "publish: the new SHA256SUMS matches" sums_ok "$TMP_ROOT/o44/current"
	chmod 755 "$TMP_ROOT/o44/$old_ver/ro"
	rm -rf "$TMP_ROOT/o44"
fi
# a flat set that cannot be removed (its SHA256SUMS a non-empty directory: rm -f
# fails for any user, root too)
mkdir "$TMP_ROOT/o45"
cp "$TMP_ROOT/out/current/"* "$TMP_ROOT/o45/"
rm "$TMP_ROOT/o45/SHA256SUMS"
mkdir "$TMP_ROOT/o45/SHA256SUMS" && echo keep >"$TMP_ROOT/o45/SHA256SUMS/keep"
sign "$TMP_ROOT/o45" -- "${real[@]}"
check "publish: a flat set that cannot be removed fails the run" nonzero \
	"published $TMP_ROOT/o45/current, but cannot remove the old flat set in $TMP_ROOT/o45"
expect "publish: the new set is published although the flat set stays" is_current "$TMP_ROOT/o45/current"
expect "publish: the new SHA256SUMS matches beside the flat set" sums_ok "$TMP_ROOT/o45/current"
rm -rf "$TMP_ROOT/o45"

# --- make boot-image ---
run make -s -n -C "$ROOT" boot-image BI_OUT="$TMP_ROOT/mk"
check "make: boot-image runs boot-image-sign.sh with the BI_ inputs" 0 "scripts/ahab/boot-image-sign.sh" "--platform-image \"\$BI_PLATFORM_IMAGE\"" "--ele \"\$BI_ELE\""

finish
