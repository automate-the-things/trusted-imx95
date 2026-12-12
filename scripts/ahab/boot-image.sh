#!/usr/bin/env bash
# boot-image.sh: assemble the i.MX 95 B0 boot image on a throwaway test PKI,
# verify every container and tamper-test every signed payload
# (docs/boot-container/boot-image.md; PROVISIONAL).
#
#   boot-image.sh [--inputs DIR] [--out DIR] [--policy-out FILE]
#       --inputs  a directory written by scripts/boot-image-inputs.sh --collect
#                 (ele.bin, oei.bin, m33_image.bin, m7_image.bin, spl.bin, bl31.bin,
#                 u-boot.bin, tee.bin, inputs.txt). Default: collect one into the work
#                 directory with that script's defaults (stand-ins where an
#                 input is not built).
#       --out     the BI_OUT the set is published to: boot-image.bin, inputs.txt
#                 and SHA256SUMS in OUT/current/, a link to a version directory,
#                 published by one rename as make boot-image publishes
#                 (bi-out-publish.sh; default out/boot-image, git-ignored).
#                 Never a key.
#       --policy-out  also copy the policy file the whole-image check used (the
#                 test-PKI SRK table hash and values read from the image) to FILE.
#   boot-image.sh verify <image>
#       nxpimage ahab verify of <image>: "verify: OK" and exit 0, or
#       "verify: FAILED" and exit 1.
#   boot-image.sh policy <image> <OEM SRK hash> <vendor SRK hash> <policy out>
#       a TEST fixture (test/boot_image_sign_test.sh): the policy file of a V1,
#       O1, O2 image, values read from it. Never the policy of a release.
#
# The build generates two sets of four ECDSA test SRKs in a mktemp -d
# directory outside the clone, on the curve AHAB_TEST_CURVE names (secp256r1 or
# secp384r1, default secp384r1; any other value is refused before a key is
# made); every image entry's hash_type in the work copy of boot-image.yaml is
# the key set's hash, as scripts/ahab/key-set.py reads it from the eight public
# SRKs (sha256 for P-256, sha384 for P-384). The sets are a vendor set for V1
# (the NXP container stand-in) and an OEM set for O1 and O2. The build refuses
# to sign when a key of either table or its hash is on scripts/ahab/srk-denylist.txt (no override) or the two tables are
# the same, signs V1, O1, O2 (boot-image.yaml), runs nxpimage ahab verify on the
# image and checks that V1 authenticates as NXP's and O1 and O2 as OEM, that the
# payloads nxpimage ahab parse extracts are the inputs byte for byte, runs
# scripts/ahab/policy-check.sh on the whole image against boot-image-manifest.yaml
# (it must print policy: OK) and scripts/ahab/rm-layout-check.py against
# boot-image-rm-profile.txt with both SRK hashes (rm-layout: OK), then flips one byte
# in each signed payload, each container header and each signature block and
# requires verification to fail every time. The work directory is deleted on
# exit. The export writes no .bcf fuse script (--no-fuse-scripts); one found
# after it fails the run.
# No board, no fuse, no life cycle, no block device.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
FAMILY=mimx9596
REVISION=b0
CONTAINERS=3
# The signed payloads, in image order (the order of boot-image.yaml).
PAYLOADS="ele.bin oei.bin m33_image.bin m7_image.bin spl.bin bl31.bin u-boot.bin tee.bin"

die() {
	echo "boot-image: $*" >&2
	exit 1
}

# The test PKI's curve: AHAB_TEST_CURVE, default secp384r1.
curve=${AHAB_TEST_CURVE:-secp384r1}
[[ "$curve" =~ ^secp(256|384)r1$ ]] ||
	die "AHAB_TEST_CURVE=$curve: the test PKI's curve is secp256r1 or secp384r1; no key made"

venv=$("$here/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
nxpcrypto=$venv/bin/nxpcrypto
py=$venv/bin/python
# shellcheck source=scripts/ahab/bi-out-publish.sh
. "$here/bi-out-publish.sh"

umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"; bi_out_cleanup' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) die "the work directory $work is inside the clone; set TMPDIR outside it" ;; esac

# verify <image> [log]: 0 when nxpimage ahab verify accepts the image.
verify() {
	local log=${2:-$work/verify.log}
	[ -f "$1" ] || die "verify: no such file: $1"
	if (cd "$work" && "$nxpimage" ahab verify -f "$FAMILY" -r "$REVISION" -b "$1") >"$log" 2>&1; then
		return 0
	fi
	return 1
}

# count_in <file> <substring>: the number of lines holding <substring>.
count_in() {
	local n=0 l
	while IFS= read -r l; do [[ "$l" != *"$2"* ]] || n=$((n + 1)); done <"$1"
	echo "$n"
}

# write_policy <image> <config> <SRK hash file> <policy out> <layout out>
# <V1 as parsed> <vendor SRK hash>: the policy file of a V1, O1, O2 image,
# values read from the image (step 2b below), and its container layout.
write_policy() {
	"$py" -I - "$@" <<'PY'
import hashlib
import sys

import yaml
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision

image, cfg, hash_file, policy, layout, nxp_bin, nxp_srk = sys.argv[1:8]
data = open(image, "rb").read()
off = AHABImage.find_offset_of_ahab(data, True)
img = AHABImage.parse(data[off:], FamilyRevision("mimx9596", "b0"))
conf = yaml.safe_load(open(cfg))["containers"]
# (policy name, container, image, "yaml" or "parse")
entries = [("OEI", 1, 0, "parse"), ("SYSMGR", 1, 1, "parse"), ("M7", 1, 2, "yaml"), ("SPL", 1, 3, "parse"),
           ("ATF", 2, 0, "parse"), ("UBOOT", 2, 1, "parse"), ("TEE", 2, 2, "yaml")]
lines = [
    "SRK_TABLE_HASH=" + "".join(open(hash_file).read().split()),
    "USED_SRK_ID=0",
    "SRK_REVOKE_MASK=0",
    "FUSE_VERSION_MIN=0",
    "SW_VERSION_MIN=0",
]
for name, k, j, src in entries:
    c = img.ahab_containers[k]
    i = c.image_array[j]
    seg = data[off + i.image_offset:off + i.image_offset + i.image_size]
    if src == "yaml":
        y = conf[k]["container"]["images"][j]
        load, entry = int(str(y["load_address"]), 16), int(str(y["entry_point"]), 16)
    else:
        load, entry = int(i.load_address), int(i.entry_point)
    lines.append("%s_IMAGE_SHA256=%s" % (name, hashlib.sha256(seg).hexdigest()))
    lines.append("%s_LOAD_ADDRESS=0x%x" % (name, load))
    lines.append("%s_ENTRY_POINT=0x%x" % (name, entry))
# V1's record: the throwaway vendor test PKI only, not a value for any device.
lines += ["NXP_CONTAINER_SHA256=" + hashlib.sha256(open(nxp_bin, "rb").read()).hexdigest(),
          "NXP_SRK_TABLE_HASH=" + nxp_srk, "NXP_USED_SRK_ID=0", "NXP_SRK_REVOKE_MASK=0", "NXP_FUSE_VERSION=0", "NXP_SW_VERSION=0"]
open(policy, "w").write("\n".join(lines) + "\n")
out = []
for k, c in enumerate(img.ahab_containers):
    h = off + c.get_container_offset(k)
    hl = c._signature_block_offset
    out.append("C %d %d %d %d %d" % (k, h, hl, h + hl, c.signature_block.length))
open(layout, "w").write("\n".join(out) + "\n")
PY
}

# boot-image.sh policy <image> <OEM SRK hash> <vendor SRK hash> <policy out>:
# a TEST fixture for test/boot_image_sign_test.sh: the policy file of a V1,
# O1, O2 image (laid out as boot-image.yaml), with its values read from that
# image and the two SRK table hashes given. Never the policy of a release: that
# is a reviewed file (docs/boot-container/signing-pipeline.md).
if [ "${1:-}" = policy ]; then
	[ $# -eq 5 ] || die "usage: boot-image.sh policy <image> <OEM SRK hash> <vendor SRK hash> <policy out>"
	[[ "$3" =~ ^[0-9A-Fa-f]{64}([0-9A-Fa-f]{64})?$ ]] && [[ "$4" =~ ^[0-9A-Fa-f]{64}([0-9A-Fa-f]{64})?$ ]] ||
		die "policy: an SRK table hash is not 64 or 128 hex digits"
	mkdir "$work/parsed"
	"$nxpimage" ahab parse -f "$FAMILY" -r "$REVISION" -b "$(realpath "$2")" -o "$work/parsed" >"$work/parse.log" 2>&1 ||
		{ tail -n 5 "$work/parse.log" >&2; die "nxpimage ahab parse failed"; }
	[ -s "$work/parsed/ahab_nxp_containers_0.bin" ] || die "policy: the image has no vendor container V1"
	printf '%s\n' "$3" >"$work/hash.txt"
	write_policy "$(realpath "$2")" "$here/boot-image.yaml" "$work/hash.txt" "$5" "$work/layout.txt" \
		"$work/parsed/ahab_nxp_containers_0.bin" "$4" || die "cannot write the policy file from the image"
	echo "policy: $5 (TEST fixture)"
	exit 0
fi

if [ "${1:-}" = verify ]; then
	[ $# -eq 2 ] || die "usage: boot-image.sh verify <image>"
	if verify "$(realpath "$2")"; then
		echo "verify: OK ($2)"
		exit 0
	fi
	tail -n 3 "$work/verify.log" >&2
	echo "verify: FAILED ($2)"
	exit 1
fi

inputs=
policy_out=
out=$root/out/boot-image
while [ $# -gt 0 ]; do
	case "$1" in
	--inputs)
		[ $# -ge 2 ] || die "--inputs needs a directory"
		inputs=$2
		shift
		;;
	--out)
		[ $# -ge 2 ] || die "--out needs a directory"
		out=$2
		shift
		;;
	--policy-out)
		[ $# -ge 2 ] || die "--policy-out needs a file"
		policy_out=$2
		shift
		;;
	*) die "usage: boot-image.sh [--inputs DIR] [--out DIR] [--policy-out FILE] | verify <image>" ;;
	esac
	shift
done

if [ -z "$inputs" ]; then
	inputs=$work/inputs
	"$root/scripts/boot-image-inputs.sh" --collect "$inputs" >/dev/null
fi
for f in $PAYLOADS inputs.txt; do
	[ -s "$inputs/$f" ] || die "the inputs directory has no $f: $inputs"
done

"$nxpimage" --version 2>/dev/null
cp "$here/boot-image.yaml" "$work/"
# Before anything is signed: every container block sets fuse_version and
# sw_version itself. nxpimage takes 0 for a missing one, which would put an
# unintended anti-rollback version into a signed container.
"$py" -I - "$work/boot-image.yaml" <<'PY' || die "boot-image.yaml: a container block lacks a version key, nothing signed"
import sys, yaml
conf = yaml.safe_load(open(sys.argv[1]))
bad = 0
for n, block in enumerate(conf.get("containers") or []):
    c = (block or {}).get("container") or {}
    for key in ("fuse_version", "sw_version"):
        if key not in c:
            print("boot-image.sh: container block %d of boot-image.yaml has no %s" % (n, key), file=sys.stderr)
            bad = 1
sys.exit(bad)
PY
for f in $PAYLOADS; do cp "$inputs/$f" "$work/$f"; done

# Before anything is signed: every payload copied for signing must be the one
# inputs.txt recorded ("name real|STAND-IN sha256"), one entry per payload and
# no other. A payload changed after collection is refused.
declare -A recorded=()
while read -r name label digest extra; do
	[ -n "$name" ] || continue
	[ -z "$extra" ] || die "inputs.txt: malformed line for $name"
	case " $PAYLOADS " in *" $name "*) ;; *) die "inputs.txt names $name, which is not a payload" ;; esac
	[ -z "${recorded[$name]+set}" ] || die "inputs.txt lists $name twice"
	case "$label" in real | STAND-IN) ;; *) die "inputs.txt: $name has label $label, want real or STAND-IN" ;; esac
	[[ "$digest" =~ ^[0-9a-f]{64}$ ]] || die "inputs.txt: $name has no SHA-256"
	recorded[$name]=$digest
done <"$inputs/inputs.txt"
for f in $PAYLOADS; do
	[ -n "${recorded[$f]+set}" ] || die "inputs.txt has no entry for $f"
	got=$(sha256sum "$work/$f" | cut -d' ' -f1)
	[ "$got" = "${recorded[$f]}" ] ||
		die "the payload $f is $got, inputs.txt records ${recorded[$f]}: changed since collection, nothing signed"
done
for key in srk0 srk1 srk2 srk3 vnd0 vnd1 vnd2 vnd3; do
	# Writes $key.pem (the private key) and $key.pub, both in $work only: srk*
	# is the OEM set (O1, O2), vnd* the vendor set V1 is signed with.
	"$nxpcrypto" key generate -k "$curve" -o "$work/$key.pem" >/dev/null 2>"$work/keygen.log" ||
		{ cat "$work/keygen.log" >&2; die "nxpcrypto key generate failed for $key"; }
	[ -s "$work/$key.pub" ] || die "nxpcrypto wrote no $key.pub"
done
# The hash follows the key set: scripts/ahab/key-set.py on the eight public SRKs
# (one curve for both sets), its stdout read as name=value lines, never
# evaluated. Every image entry's hash_type in the work copy is set to it.
keyset=$("$py" -I "$here/key-set.py" "$work"/srk[0-3].pub "$work"/vnd[0-3].pub) ||
	die "key-set.py refused the test SRK sets: nothing signed"
srk_type=''
set_curve=''
hash_type=''
while IFS='=' read -r name value; do
	case "$name" in
	srk_type) srk_type=$value ;;
	curve) set_curve=$value ;;
	hash_type) hash_type=$value ;;
	prehash) ;;
	*) die "key-set.py printed an unknown line ($name): nothing signed" ;;
	esac
done <<<"$keyset"
[ "$srk_type" = ecdsa ] && [ "$set_curve" = "$curve" ] && [[ "$hash_type" =~ ^sha(256|384)$ ]] ||
	die "key-set.py gave '$srk_type $set_curve $hash_type' for a $curve test PKI: nothing signed"
hashed=0
while IFS= read -r l; do
	if [[ "$l" =~ ^([[:space:]]+)hash_type: ]]; then
		printf '%shash_type: %s\n' "${BASH_REMATCH[1]}" "$hash_type"
		hashed=$((hashed + 1))
	else
		printf '%s\n' "$l"
	fi
done <"$work/boot-image.yaml" >"$work/boot-image.yaml.hashed"
[ "$hashed" -ge 1 ] || die "boot-image.yaml has no hash_type line"
mv "$work/boot-image.yaml.hashed" "$work/boot-image.yaml"
# Before anything is signed: no key of either SRK table and neither table hash may
# be a public test SRK (scripts/ahab/srk-denylist.txt, the keys
# okp-fixed-keys.py derives from a public label). There is no override. Each hash
# is selected by the containers' srk_set, never by position (srk-hash.py): the
# OEM hash is the one table of the srk_set oem containers (O1, O2), the vendor
# hash the one table of the srk_set nxp containers (V1). No container of a set,
# or two tables in one set, fails here; the two hashes differ.
nxp_srk_hash=$(cd "$work" && "$py" -I "$here/srk-hash.py" --srk-set nxp boot-image.yaml) ||
	die "no vendor SRK table hash, nothing signed"
srk_hash=$(cd "$work" && "$py" -I "$here/srk-hash.py" --srk-set oem boot-image.yaml) ||
	die "no OEM SRK table hash, nothing signed"
[ -n "$srk_hash" ] && [ -n "$nxp_srk_hash" ] || die "no SRK table hash"
[ "$srk_hash" != "$nxp_srk_hash" ] || die "the vendor and OEM SRK tables are the same: nothing signed"
"$py" -I "$here/srk-denylist.py" check --srk-hash "$srk_hash" "$work"/srk[0-3].pub >"$work/denylist.log" 2>&1 ||
	{ cat "$work/denylist.log" >&2; die "the SRK table holds a deny-listed public test SRK: nothing signed"; }
"$py" -I "$here/srk-denylist.py" check --srk-hash "$nxp_srk_hash" "$work"/vnd[0-3].pub >"$work/denylist.log" 2>&1 ||
	{ cat "$work/denylist.log" >&2; die "the vendor SRK table holds a deny-listed public test SRK: nothing signed"; }

(cd "$work" && "$nxpimage" ahab export -c boot-image.yaml --no-fuse-scripts) >"$work/export.log" 2>&1 ||
	{ tail -n 5 "$work/export.log" >&2; die "nxpimage ahab export failed"; }
# A fuse script is for a real device's fuses: the export writes none
# (--no-fuse-scripts), and one found anyway fails the run. It is never run.
for f in "$work"/*.bcf; do
	[ ! -e "$f" ] || die "nxpimage ahab export left a fuse script ($(basename "$f")) despite --no-fuse-scripts: nothing written"
done
image=$work/boot-image.bin
[ -s "$image" ] || die "nxpimage ahab export wrote no boot-image.bin"

# 1. Every container verifies.
verify "$image" || { tail -n 5 "$work/verify.log" >&2; die "verify FAILED for the assembled image"; }
[ "$(count_in "$work/verify.log" "Overall  result: Succeeded")" -eq 1 ] || die "verify did not report an overall success"
n=$(count_in "$work/verify.log" "Container authenticity(Succeeded): nxp, Signed by NXP keys")
[ "$n" -eq 1 ] || die "$n containers authenticate against the vendor test SRK, want 1 (V1)"
n=$(count_in "$work/verify.log" "Container authenticity(Succeeded): oem, Signed by OEM keys")
[ "$n" -eq $((CONTAINERS - 1)) ] || die "$n containers authenticate against the OEM test SRK, want $((CONTAINERS - 1)) (O1, O2)"
n=$(count_in "$work/verify.log" "Signature #0(Succeeded)")
[ "$n" -eq "$CONTAINERS" ] || die "$n container signatures verify, want $CONTAINERS"
echo "verify: OK, $CONTAINERS of $CONTAINERS containers authenticate (V1 vendor test SRK, O1 O2 OEM test SRK)"

# 2. The payloads parsed back out of the image are the inputs, byte for byte.
mkdir "$work/parsed"
"$nxpimage" ahab parse -f "$FAMILY" -r "$REVISION" -b "$image" -o "$work/parsed" >"$work/parse.log" 2>&1 ||
	{ tail -n 5 "$work/parse.log" >&2; die "nxpimage ahab parse failed"; }
rm -f "$work"/parsed/*.bcf
# V1 is parsed as one whole vendor container (ahab_nxp_containers_0.bin), with
# ele.bin inside it; O1 and O2 as one file per entry.
nxp_bin=$work/parsed/ahab_nxp_containers_0.bin
[ -s "$nxp_bin" ] || die "nxpimage ahab parse wrote no $(basename "$nxp_bin") for V1"
"$py" -I - "$nxp_bin" "$inputs/ele.bin" <<'PY' || die "V1 as parsed does not carry the input ele.bin"
import sys
sys.exit(0 if open(sys.argv[2], "rb").read() in open(sys.argv[1], "rb").read() else 1)
PY
parsed=("$work"/parsed/container*_image*.bin)
[ "${#parsed[@]}" -eq 7 ] || die "nxpimage ahab parse wrote ${#parsed[@]} O1/O2 payloads, want 7"
i=0
for f in ${PAYLOADS#ele.bin }; do
	# SPSDK pads OEI, the System Manager, SPL, BL31, U-Boot and tee entries to its 1 KiB
	# alignment (the U-Boot padding is not all zero bytes): the input must be
	# the prefix of the parsed payload.
	"$py" -I - "${parsed[$i]}" "$inputs/$f" <<'PY' ||
import sys
got = open(sys.argv[1], "rb").read()
want = open(sys.argv[2], "rb").read()
sys.exit(0 if got[: len(want)] == want else 1)
PY
		die "the payload ${parsed[$i]##*/} differs from the input $f"
	i=$((i + 1))
done
echo "parse: OK, 8 payloads equal their inputs (ele.bin inside V1, 7 O1/O2 entries)"

# The SRK table hash belongs to this test PKI only: it is the OEM table's (O1,
# container 1), none for the vendor container. The export writes no hash file
# with --no-fuse-scripts: the hash is the one computed from boot-image.yaml
# before signing.
hash_file=$work/srk-table-hash.txt
printf '%s\n' "$srk_hash" >"$hash_file"

# 2b. The whole image against its own manifest (scripts/ahab/policy-check.sh,
# scripts/ahab/boot-image-manifest.yaml). The policy file holds the test-PKI
# hash and values read from the image: each _IMAGE_SHA256 is the sha256 of the
# payload as parsed (SPSDK pads it, so it is not the inputs.txt digest; step 2
# tied the parse to the input). The M7 and tee addresses are boot-image.yaml's;
# the OEI, System Manager, SPL, BL31 and U-Boot entries are SPSDK shorthands that
# carry no address in boot-image.yaml, so theirs are read from the parse. The NXP_*
# values are V1's: NXP_CONTAINER_SHA256 the sha256 of V1 as parsed, NXP_SRK_TABLE_HASH
# the vendor test SRK table hash, after the OEM lines. layout.txt
# holds one "C <k> <header offset> <header length> <signature offset>
# <signature length>" line per container, from the parse, for the tamper step.
policy=$work/policy.txt
write_policy "$image" "$work/boot-image.yaml" "$hash_file" "$policy" "$work/layout.txt" "$nxp_bin" "$nxp_srk_hash" ||
	die "cannot write the policy file from the image"
"$here/policy-check.sh" "$image" "$policy" "$here/boot-image-manifest.yaml" >"$work/policy.log" 2>&1 ||
	{ tail -n 5 "$work/policy.log" >&2; die "policy-check FAILED for the assembled image"; }
[ "$(tail -n 1 "$work/policy.log")" = "policy: OK" ] || die "policy-check did not end with policy: OK"
echo "policy: OK"
if [ -n "$policy_out" ]; then
	cp "$policy" "$policy_out"
fi

# 2c. The same image read byte by byte, without SPSDK, against the IMX95RM
# container layout and the profile's named known deviations (rm-layout-check.py,
# boot-image-rm-profile.txt; docs/boot-container/boot-image.md "Layout check"). The
# expected SRK table hashes, OEM for O1 and O2 and vendor for V1, are the ones
# computed from this configuration before signing (the deny-list step).
if ! python3 -I "$here/rm-layout-check.py" "$image" --profile "$here/boot-image-rm-profile.txt" \
	--srk-hash "$srk_hash" --nxp-srk-hash "$nxp_srk_hash" >"$work/rm-layout.log" 2>&1; then
	while IFS= read -r l; do [[ "$l" != FAIL* ]] || echo "$l" >&2; done <"$work/rm-layout.log"
	die "rm-layout-check FAILED for the assembled image"
fi
tail -n 1 "$work/rm-layout.log"

# 3. Tamper test: one flipped byte in each signed payload must fail verify.
for f in $PAYLOADS; do
	"$py" -I - "$image" "$work/$f" "$work/tampered.bin" <<'PY' || die "cannot place $f in the image"
import sys
image, payload, out = sys.argv[1:4]
d = bytearray(open(image, "rb").read())
p = open(payload, "rb").read()
off = d.find(p)
if off < 0 or d.find(p, off + 1) >= 0:
    sys.exit(1)
d[off + len(p) // 2] ^= 0xFF
open(out, "wb").write(d)
PY
	if verify "$work/tampered.bin" "$work/tamper.log"; then
		die "tamper: verify ACCEPTED an image with one flipped byte in $f"
	fi
	echo "tamper: $f, one flipped byte: verify FAILED as required"
done

# One flipped byte in each container header (past the 4-byte tag word) and in
# each signature block: offsets from the parse (layout.txt), not a byte scan.
while read -r tag k hoff _ soff slen; do
	[ "$tag" = C ] || continue
	for spec in "header:$((hoff + 20))" "signature block:$((soff + slen / 2))"; do
		what=${spec%%:*}
		at=${spec##*:}
		"$py" -I - "$image" "$work/tampered.bin" "$at" <<'PY' || die "cannot flip byte $at"
import sys
d = bytearray(open(sys.argv[1], "rb").read())
d[int(sys.argv[3])] ^= 0xFF
open(sys.argv[2], "wb").write(d)
PY
		if verify "$work/tampered.bin" "$work/tamper.log"; then
			die "tamper: verify ACCEPTED an image with one flipped byte in the $what of container $k"
		fi
		echo "tamper: container $k $what, one flipped byte: verify FAILED as required"
	done
done <"$work/layout.txt"

# The SRK table hash belongs to this test PKI only.
echo "SRK table hash (test PKI only): $(tr -d '[:space:]' <"$hash_file")"
echo "  This hash belongs to a throwaway test PKI. It is not a value for any device's fuses."

# The image, inputs.txt and SHA256SUMS are published as one set under
# $out/current by one rename, as make boot-image publishes (bi-out-publish.sh).
bi_out_stage "$out"
{
	cp "$image" "$bi_ver/boot-image.bin" &&
		cp "$inputs/inputs.txt" "$bi_ver/inputs.txt" &&
		(cd "$bi_ver" && sha256sum boot-image.bin inputs.txt >SHA256SUMS)
} || die "cannot write the outputs: nothing written to $out"
bi_out_publish
echo "image: $bi_out/current/boot-image.bin"
n=$(count_in "$bi_out/current/inputs.txt" STAND-IN)
if [ "$n" -gt 0 ]; then
	echo "STAND-IN payloads in this image: $n (see $bi_out/current/inputs.txt)"
fi
echo "boot-image-test: OK"
