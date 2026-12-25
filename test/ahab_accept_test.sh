#!/usr/bin/env bash
# make ahab-accept-test: scripts/ahab/accept.sh against every fixture of the
# negative-fixture matrix (docs/boot-container/architecture.md, "Negative
# fixtures"), each built here from a throwaway test PKI in a temp directory,
# and the stage and class each is rejected at, or its acceptance.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

ACCEPT="$ROOT/scripts/ahab/accept.sh"
venv=$("$ROOT/scripts/ahab/spsdk-venv.sh")
pki="$TMP_ROOT/pki"
mkdir -p "$pki"

# Three key sets: srk0-3 the approved OEM set, srk4-7 the stand-in vendor set,
# srk8-11 a set outside the approved one. pqc0-3 are the approved ML-DSA set of
# the hybrid fixtures, pqc4-7 another one.
pids=()
for i in 0 1 2 3 4 5 6 7 8 9 10 11; do
	"$venv/bin/nxpcrypto" key generate -k secp384r1 -o "$pki/srk$i.pem" >/dev/null 2>"$pki/keygen$i.log" &
	pids+=("$!")
done
pqc_pids=()
for i in 0 1 2 3 4 5 6 7; do
	"$venv/bin/nxpcrypto" key generate -k mldsa65 -o "$pki/pqc$i.pem" >/dev/null 2>"$pki/keygen-pqc$i.log" &
	pqc_pids+=("$!")
done
for i in 0 1 2 3 4 5 6 7 8 9 10 11; do
	wait "${pids[i]}" || { tail -n 3 "$pki/keygen$i.log"; fail "nxpcrypto key generate failed for srk$i"; finish; exit 1; }
done
for i in 0 1 2 3 4 5 6 7; do
	wait "${pqc_pids[i]}" || { tail -n 3 "$pki/keygen-pqc$i.log"; fail "nxpcrypto key generate failed for pqc$i"; finish; exit 1; }
done
# rnd <bytes> <file>: four zero bytes, then <bytes>-4 random bytes. SPSDK
# "nxpimage ahab verify" reads a fourth container slot at 0xC000, where the
# first payload of a three-container image sits; a payload whose byte 3 is
# 0x82 or 0x87 looks like a container tag there and fails the verify.
rnd() {
	{ printf '\0\0\0\0'; head -c $(($1 - 4)) /dev/urandom; } >"$2"
}
for f in one m7 spl bl31 vend vend2; do rnd 4096 "$pki/$f.bin"; done

# img <kind> <file>: one image entry; a kind is m7 (Cortex-M7 executable),
# spl (A55 data at the SPL address) or a55 (A55 data).
img() {
	local core=cortex-a55 type=data load=0x90000000 entry=0x90000000
	case "$1" in
	m7) core=cortex-m7-1 type=executable load=0x00000000 entry=0x303C0000 ;;
	spl) load=0x20480000 entry=0x20480000 ;;
	esac
	printf '        - image_path: %s\n          load_address: '\''%s'\''\n          entry_point: '\''%s'\''\n          image_type: %s\n          core_id: %s\n          hash_type: sha384\n' \
		"$2" "$load" "$entry" "$type" "$core"
}
# cont <srk_set> <srk base> <used_srk_id> <revoke mask> <fuse> <sw> <kind:file>...: one container block.
# PQC=<first ML-DSA key> makes it hybrid: a second SRK table of the four ML-DSA
# keys from that one, and a second signature with the key at <used_srk_id>.
cont() {
	local set=$1 base=$2 id=$3 mask=$4 fuse=$5 sw=$6 s
	shift 6
	echo "  - container:"
	echo "      srk_set: $set"
	echo "      used_srk_id: $id"
	echo "      srk_revoke_mask: '$mask'"
	echo "      fuse_version: $fuse"
	echo "      sw_version: $sw"
	[ "$set" = none ] || echo "      signer: type=file;file_path=srk$((base + id)).pem"
	[ -z "${PQC:-}" ] || echo "      signer_#2: type=file;file_path=pqc$((PQC + id)).pem"
	echo "      images:"
	for s in "$@"; do img "${s%%:*}" "${s#*:}"; done
	if [ "$set" != none ]; then
		echo "      srk_table:"
		echo "        srk_array:"
		for s in 0 1 2 3; do echo "          - srk$((base + s)).pub"; done
		if [ -n "${PQC:-}" ]; then
			echo "        srk_table_#2:"
			echo "          srk_array:"
			for s in 0 1 2 3; do echo "            - pqc$((PQC + s)).pub"; done
		fi
	fi
}
# export_bin <name> <container block file>...: nxpimage ahab export of the
# blocks into $pki/<name>.bin, in the background (pid in jobs[<name>]).
declare -A jobs=()
export_bin() {
	local name=$1 b
	shift
	mkdir "$pki/$name.d"
	cp "$pki"/*.pem "$pki"/*.pub "$pki"/*.bin "$pki/$name.d/" 2>/dev/null || true
	{
		echo "family: mimx9596"
		echo "revision: b0"
		echo "target_memory: standard"
		echo "output: $name.out"
		echo "containers:"
		for b in "$@"; do cat "$pki/$b.blk"; done
	} >"$pki/$name.d/c.yaml"
	(cd "$pki/$name.d" && "$venv/bin/nxpimage" ahab export --no-fuse-scripts -c c.yaml) >"$pki/$name.log" 2>&1 &
	jobs[$name]=$!
}
# The container blocks. sgl: a valid single OEM container at fuse 1, sw 1.
blk() { local n=$1; shift; cont "$@" >"$pki/$n.blk"; }
blk sgl oem 0 0 0x00 1 1 a55:one.bin
blk sgl-none none 0 0 0x00 1 1 a55:one.bin
# N7 is signed with SRK 1 and revokes nothing itself (nxpimage refuses a
# container whose mask revokes its own key); the policy revokes index 1.
blk sgl-revoked oem 0 1 0x00 1 1 a55:one.bin
blk sgl-low oem 0 0 0x00 0 1 a55:one.bin
blk sgl-mask oem 0 0 0x08 1 1 a55:one.bin
blk v1 nxp 4 0 0x00 0 0 a55:vend.bin
blk v1-other nxp 4 0 0x00 0 0 a55:vend2.bin
blk o1 oem 0 0 0x00 0 0 m7:m7.bin spl:spl.bin
blk o1-a55 oem 0 0 0x00 0 0 spl:spl.bin
blk o2 oem 0 0 0x00 0 0 a55:bl31.bin
blk o1-rogue oem 8 0 0x00 0 0 m7:m7.bin spl:spl.bin
blk o2-rogue oem 8 0 0x00 0 0 a55:bl31.bin
# The hybrid containers are signed with SRK 1 of both tables, so that a check
# that always takes the first key of a table fails on them.
PQC=0 blk o1-hyb oem 0 1 0x00 0 0 m7:m7.bin spl:spl.bin
PQC=0 blk o2-hyb oem 0 1 0x00 0 0 a55:bl31.bin
PQC=4 blk o1-hyb-other oem 0 1 0x00 0 0 m7:m7.bin spl:spl.bin
PQC=4 blk o2-hyb-other oem 0 1 0x00 0 0 a55:bl31.bin

collect() {
	local n
	for n in "${!jobs[@]}"; do
		if wait "${jobs[$n]}" && [ -s "$pki/$n.d/$n.out" ]; then
			cp "$pki/$n.d/$n.out" "$pki/$n.bin"
		else
			tail -n 5 "$pki/$n.log"
			fail "nxpimage ahab export failed for $n"
		fi
	done
	jobs=()
}

# Every export signs afresh (ECDSA), so the stand-in vendor containers are
# signed once and carried byte for byte into each image that holds them.
export_bin n6 sgl
export_bin n1 sgl-none
export_bin n7 sgl-revoked
export_bin n8 sgl-low
export_bin n9 sgl-mask
export_bin v1c v1
export_bin v2c v1-other
collect
printf '  - binary_container:\n      path: v1c.bin\n' >"$pki/vb.blk"
printf '  - binary_container:\n      path: v2c.bin\n' >"$pki/vb-other.blk"
export_bin p1 vb o1 o2
export_bin n2 vb o1-rogue o2-rogue
export_bin n10 vb-other o1 o2
export_bin n11 vb o1
export_bin n12 vb o1-a55 o2
export_bin n13 vb o2 o1
export_bin p2 vb o1-hyb o2-hyb
export_bin n17 vb o1-hyb-other o2-hyb-other
collect
[ "$FAILS" = 0 ] || { finish; exit 1; }
bcf=$(find "$pki" -name '*.bcf')
if [ -z "$bcf" ]; then
	pass "no export wrote a fuse script"
else
	fail "an export wrote a fuse script" "$bcf"
fi

# pqchash <bin> <container>: the hash of the container's second SRK table.
pqchash() {
	"$venv/bin/python" -I -c '
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
d = open(sys.argv[1], "rb").read()
o = AHABImage.find_offset_of_ahab(d, True)
c = AHABImage.parse(d[o:], FamilyRevision("mimx9596", "b0")).ahab_containers[int(sys.argv[2])]
print(c.signature_block.srk_assets.compute_srk_hash(1).hex().upper())
' "$1" "$2"
}
# rec <bin> <container>: "<srk table hash> <used_srk_id> <mask> <fuse> <sw>" of one container.
rec() {
	"$venv/bin/python" -I -c '
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
d = open(sys.argv[1], "rb").read()
o = AHABImage.find_offset_of_ahab(d, True)
c = AHABImage.parse(d[o:], FamilyRevision("mimx9596", "b0")).ahab_containers[int(sys.argv[2])]
print(c.signature_block.srk_assets.compute_srk_hash().hex().upper(), int(str(c.flag_used_srk_id), 0), int(str(c.flag_srk_revoke_mask), 0), int(str(c.fuse_version), 0), int(str(c.sw_version), 0))
' "$1" "$2"
}
sha() { local s; s=$(sha256sum "$1"); echo "${s%% *}"; }

# The approved records: the OEM set's hash from the single container, the
# vendor record and the pinned vendor container digest from P1.
read -r OEM_HASH _ <<<"$(rec "$pki/n6.bin" 0)"
read -r NXP_HASH NXP_ID NXP_MASK NXP_FUSE NXP_SW <<<"$(rec "$pki/p1.bin" 0)"
mkdir "$pki/p1.parsed"
(cd "$pki" && "$venv/bin/nxpimage" ahab parse -f mimx9596 -r b0 -b p1.bin -o p1.parsed) >"$pki/p1.plog" 2>&1 ||
	{ tail -n 5 "$pki/p1.plog"; fail "nxpimage ahab parse failed for p1"; finish; exit 1; }
[ -f "$pki/p1.parsed/ahab_nxp_containers_0.bin" ] || { fail "nxpimage ahab parse extracted no vendor container from p1"; finish; exit 1; }
NXP_PIN=$(sha "$pki/p1.parsed/ahab_nxp_containers_0.bin")

# mkpol <file> <used id> <mask> <fuse min> <sw min>: a policy for the OEM set.
mkpol() {
	{
		echo "# test policy, written at run time"
		echo "SRK_TABLE_HASH=$OEM_HASH"
		echo "USED_SRK_ID=$2"
		echo "SRK_REVOKE_MASK=$3"
		echo "FUSE_VERSION_MIN=$4"
		echo "SW_VERSION_MIN=$5"
		echo "NXP_SRK_TABLE_HASH=$NXP_HASH"
		echo "NXP_USED_SRK_ID=$NXP_ID"
		echo "NXP_SRK_REVOKE_MASK=$NXP_MASK"
		echo "NXP_FUSE_VERSION=$NXP_FUSE"
		echo "NXP_SW_VERSION=$NXP_SW"
		echo "NXP_CONTAINER_SHA256=$NXP_PIN"
	} >"$1"
}
mkpol "$pki/sgl.policy" 0 0x0 1 1
mkpol "$pki/revoked.policy" 1 0x2 1 1
mkpol "$pki/p1.policy" 0 0x0 0 0
# The hybrid image's policy, with and without the hash of its ML-DSA table, and
# the classical image's with it.
PQC_HASH=$(pqchash "$pki/p2.bin" 1)
mkpol "$pki/p2-nokey.policy" 1 0x0 0 0
for p in p2-nokey:p2 p1:p1-key; do
	{ cat "$pki/${p%:*}.policy"; echo "PQC_SRK_TABLE_HASH=$PQC_HASH"; } >"$pki/${p#*:}.policy"
done
# The P1 policy with an anchor for a second SRK table, and with a NUL byte.
{ cat "$pki/p1.policy"; printf 'PQC_SRK_TABLE_HASH='; printf 'A%.0s' {1..128}; echo; } >"$pki/p1-pqc.policy"
{ cat "$pki/p1.policy"; printf '# \0\n'; } >"$pki/p1-nul.policy"
# Zero-padded numbers, as policy-check.sh reads them: revoking index 1, and not.
mkpol "$pki/revoked-hexpad.policy" 0x00001 0x00002 1 1
mkpol "$pki/revoked-decpad.policy" 00001 00002 1 1
mkpol "$pki/kept-hexpad.policy" 0x00001 0x00000 1 1
mkpol "$pki/kept-decpad.policy" 00001 00000 1 1
# messy <policy> <file>: the policy with CRLF line ends, spaces and tabs around
# keys and values and no newline at the end.
messy() {
	local l text=
	while IFS= read -r l; do
		case "$l" in *=*) l="  ${l%%=*}"$'\t'"=  ${l#*=} " ;; esac
		text+=$l$'\r\n'
	done <"$1"
	printf '%s' "${text%$'\r\n'}" >"$2"
}
messy "$pki/kept-hexpad.policy" "$pki/kept-messy.policy"
messy "$pki/revoked.policy" "$pki/revoked-messy.policy"
{ cat "$pki/sgl.policy"; echo "USED_SRK_ID=0"; } >"$pki/dup.policy"

# Manifests: one OEM container; and the device layout V1, O1, O2.
entry() { # <kind> <file>
	local core=cortex-a55 type=data load=0x90000000 entry=0x90000000
	case "$1" in
	m7) core=cortex-m7-1 type=executable load=0x00000000 entry=0x303C0000 ;;
	spl) load=0x20480000 entry=0x20480000 ;;
	esac
	printf '      - core_id: %s\n        image_type: %s\n        sha256: %s\n        load_address: "%s"\n        entry_point: "%s"\n' \
		"$core" "$type" "$(sha "$pki/$2")" "$load" "$entry"
}
{
	echo "containers:"
	echo "  - role: oem"
	echo "    images:"
	entry a55 one.bin
} >"$pki/sgl.yaml"
{
	echo "containers:"
	printf '  - role: nxp\n    sha256: policy\n'
	echo "  - role: oem"
	echo "    images:"
	entry m7 m7.bin
	entry spl spl.bin
	echo "  - role: oem"
	echo "    images:"
	entry a55 bl31.bin
} >"$pki/p1.yaml"

# Byte-level fixtures from the single container (offsets read from it: the
# first image entry at byte 16, the signature block offset at byte 12, the
# signature record offset at +8 in the block).
u8() { od -An -tu1 -j"$2" -N1 "$1" | tr -d ' '; }
u16() { echo $(($(u8 "$1" "$2") + 256 * $(u8 "$1" $(($2 + 1))))); }
u32() { echo $(($(u16 "$1" "$2") + 65536 * $(u16 "$1" $(($2 + 2))))); }
setbyte() {
	# shellcheck disable=SC2059 # the format is the byte itself, as an octal escape
	printf "$(printf '\\%03o' "$3")" | dd of="$1" bs=1 seek="$2" conv=notrunc status=none
}
good="$pki/n6.bin"
poff=$(u32 "$good" 16)
psize=$(u32 "$good" 20)
sb=$(u16 "$good" 12)
so=$(u16 "$good" $((sb + 8)))
digest=$(dd if="$good" bs=1 skip="$poff" count="$psize" status=none | sha384sum)
digest=${digest%% *}
hoff=-1
for ((o = 16; o <= 16 + 128 - 48; o++)); do
	if [ "$(dd if="$good" bs=1 skip="$o" count=48 status=none | od -An -tx1 | tr -d ' \n')" = "$digest" ]; then
		hoff=$o
		break
	fi
done
if [ "$hoff" -lt 0 ] || [ "$(u8 "$good" $((sb + so + 3)))" != 216 ]; then
	fail "the image hash or the signature record (tag 0xd8) is not where the container says"
	finish
	exit 1
fi
# N3: one payload byte changed, its digest left as signed.
cp "$good" "$pki/n3.bin"
setbyte "$pki/n3.bin" "$poff" $(($(u8 "$good" "$poff") ^ 0x01))
# N4: one bit flipped inside the signature data only.
cp "$good" "$pki/n4.bin"
setbyte "$pki/n4.bin" $((sb + so + 24)) $(($(u8 "$good" $((sb + so + 24))) ^ 0x01))
# N5: N3 with the image hash in the header recomputed to match.
cp "$pki/n3.bin" "$pki/n5.bin"
nd=$(dd if="$pki/n5.bin" bs=1 skip="$poff" count="$psize" status=none | sha384sum)
nd=${nd%% *}
for ((i = 0; i < 96; i += 2)); do setbyte "$pki/n5.bin" $((hoff + i / 2)) $((16#${nd:i:2})); done

# N14: one byte of O1's ML-DSA signature changed. sig2 <bin> <container>: the
# offset of its second signature record, which follows the first (container k at
# 0x4000 * k; a record holds its length at byte 1 and its tag 0xd8 at byte 3).
sig2() {
	local c=$((0x4000 * $2)) s
	s=$((c + $(u16 "$1" $((c + 12)))))
	s=$((s + $(u16 "$1" $((s + 8)))))
	s=$((s + $(u16 "$1" $((s + 1)))))
	[ "$(u8 "$1" $((c + 3)))" = 135 ] && [ "$(u8 "$1" $((s + 3)))" = 216 ] && [ "$(u16 "$1" $((s + 1)))" -gt 3000 ] || return 1
	echo "$s"
}
if ! s1=$(sig2 "$pki/p2.bin" 1) || ! s2=$(sig2 "$pki/p2.bin" 2); then
	fail "the ML-DSA signature record of O1 or O2 is not where the container says"
	finish
	exit 1
fi
cp "$pki/p2.bin" "$pki/n15.bin"
cp "$pki/p1.bin" "$pki/n16.bin"
cp "$pki/p2.bin" "$pki/n14.bin"
setbyte "$pki/n14.bin" $((s1 + 108)) $(($(u8 "$pki/p2.bin" $((s1 + 108))) ^ 0x01))
# The same change in O2, and O1 with no readable second signature record.
cp "$pki/p2.bin" "$pki/n14-o2.bin"
setbyte "$pki/n14-o2.bin" $((s2 + 108)) $(($(u8 "$pki/p2.bin" $((s2 + 108))) ^ 0x01))
cp "$pki/p2.bin" "$pki/onesig.bin"
setbyte "$pki/onesig.bin" $((s1 + 3)) 0

# A copy of the scripts with a stand-in for "nxpimage ahab verify", so that the
# checks accept.sh runs after it at 2.1 are the ones under test.
own="$TMP_ROOT/own"
mkdir -p "$own/scripts" "$TMP_ROOT/ownvenv/bin"
cp -R "$ROOT/scripts/ahab" "$own/scripts/ahab"
printf '#!/usr/bin/env bash\nexec "%s" "$@"\n' "$venv/bin/python" >"$TMP_ROOT/ownvenv/bin/python"
# shellcheck disable=SC2016 # the written script expands them, not this one
printf '#!/usr/bin/env bash\n[ "${1:-} ${2:-}" != "ahab verify" ] || exit 0\nexec "%s" "$@"\n' "$venv/bin/nxpimage" >"$TMP_ROOT/ownvenv/bin/nxpimage"
printf '#!/usr/bin/env bash\necho "%s"\n' "$TMP_ROOT/ownvenv" >"$own/scripts/ahab/spsdk-venv.sh"
chmod +x "$TMP_ROOT/ownvenv/bin/python" "$TMP_ROOT/ownvenv/bin/nxpimage" "$own/scripts/ahab/spsdk-venv.sh"

# acc <name> <rc> <bin> <policy> <manifest> <substring>...: accept.sh's verdict.
# The cases are independent, so two run at a time, each with its own work
# directory; accs waits for them and prints and counts their results in order.
naccs=0
acc() {
	[ $((naccs - $(find "$pki" -name 'acc*.fails' | wc -l))) -lt 2 ] || wait -n || true
	# shellcheck disable=SC2030 # the case's own count, handed over in a file
	(
		FAILS=0
		acc_one "$@"
		echo "$FAILS" >"$pki/acc$naccs.fails"
	) >"$pki/acc$naccs.txt" 2>&1 &
	naccs=$((naccs + 1))
}
accs() {
	local i
	wait
	for ((i = 0; i < naccs; i++)); do
		cat "$pki/acc$i.txt"
		if [ -s "$pki/acc$i.fails" ]; then
			# shellcheck disable=SC2031 # the parent's count is the one meant
			FAILS=$((FAILS + $(<"$pki/acc$i.fails")))
		else
			fail "acceptance case $i ended without a result"
		fi
	done
}
acc_one() {
	local name=$1 rc=$2 bin=$3 pol=$4 man=$5
	shift 5
	run "$ACCEPT" "$pki/$bin.bin" "$pki/$pol.policy" "$pki/$man.yaml"
	case "$OUT" in *Traceback*) fail "$name: traceback in the output"; return 0 ;; esac
	if [ "$rc" != 0 ]; then
		case "$OUT" in *"accept: OK"*) fail "$name: accept: OK printed for a rejected image" "$OUT"; return 0 ;; esac
	fi
	check "$name" "$rc" "$@"
}
P21="stage 2.1: PASS"
P22="stage 2.2: PASS"
P23="stage 2.3: PASS"

acc "N6: a valid OEM container at the floor is accepted" 0 n6 sgl sgl "$P21" "$P22" "$P23" "accept: OK"
acc "P1: the released image V1, O1, O2 is accepted" 0 p1 p1 p1 "$P21" "$P22" "$P23" "accept: OK"
acc "N1: an unsigned container is rejected at 2.1" 1 n1 sgl sgl "stage 2.1: REJECT signature: container 0 is unsigned"
acc "N3: a payload changed after signing is rejected at 2.1" 1 n3 sgl sgl "stage 2.1: REJECT digest:"
acc "N4: a flipped signature bit is rejected at 2.1 as a signature failure" 1 n4 sgl sgl "stage 2.1: REJECT signature:"
acc "N5: payload and header digest changed is rejected at 2.1 as a signature failure" 1 n5 sgl sgl "stage 2.1: REJECT signature:"
acc "N2: a key outside the approved SRK set is rejected at 2.2" 1 n2 p1 p1 "$P21" "stage 2.2: REJECT anchor: srk_table_hash"
acc "N10: another vendor container than the pinned one is rejected at 2.2" 1 n10 p1 p1 "$P21" "stage 2.2: REJECT anchor:" "differs from the pin"
acc "N11: an OEM container removed is rejected at 2.2" 1 n11 p1 p1 "$P21" "stage 2.2: REJECT contents:"
acc "N12: O1 without the Cortex-M7 image is rejected at 2.2 as contents" 1 n12 p1 p1 "$P21" "stage 2.2: REJECT contents:"
acc "N13: O1 and O2 swapped are rejected at 2.2 as contents" 1 n13 p1 p1 "$P21" "stage 2.2: REJECT contents:"
acc "N7: an approved key whose index the policy revokes is rejected at 2.3" 1 n7 revoked sgl "$P21" "$P22" "stage 2.3: REJECT policy: used_srk_id 1 is revoked"
acc "N7: a zero-padded hex policy revoking the used index is rejected at 2.3" 1 n7 revoked-hexpad sgl "$P21" "$P22" "stage 2.3: REJECT policy: used_srk_id 1 is revoked"
acc "N7: a zero-padded decimal policy revoking the used index is rejected at 2.3" 1 n7 revoked-decpad sgl "$P21" "$P22" "stage 2.3: REJECT policy: used_srk_id 1 is revoked"
acc "N7: a zero-padded hex policy not revoking the used index passes 2.3" 0 n7 kept-hexpad sgl "$P21" "$P22" "$P23" "accept: OK"
acc "N7: a zero-padded decimal policy not revoking the used index passes 2.3" 0 n7 kept-decpad sgl "$P21" "$P22" "$P23" "accept: OK"
acc "N7: a policy with CRLF, spaces and no final newline passes 2.3" 0 n7 kept-messy sgl "$P21" "$P22" "$P23" "accept: OK"
acc "N7: the same policy revoking the used index is rejected at 2.3" 1 n7 revoked-messy sgl "$P21" "$P22" "stage 2.3: REJECT policy: used_srk_id 1 is revoked"
acc "N8: fuse_version below the floor is rejected at 2.3" 1 n8 sgl sgl "$P21" "$P22" "stage 2.3: REJECT policy:" "fuse_version MISMATCH"
acc "N9: a revoke mask other than the policy's is rejected at 2.3" 1 n9 sgl sgl "$P21" "$P22" "stage 2.3: REJECT policy:" "srk_revoke_mask MISMATCH"
acc "P2: the hybrid image under a policy naming both hashes is accepted" 0 p2 p2 p1 "$P21" "$P22" "$P23" "accept: OK"
acc "N14: a changed ML-DSA signature byte is rejected at 2.1 as a signature failure" 1 n14 p2 p1 "stage 2.1: REJECT signature:"
acc "N15: a hybrid image under a policy without the ML-DSA table's hash is rejected at 2.2" 1 n15 p2-nokey p1 "$P21" "stage 2.2: REJECT anchor: pqc_srk_table_hash" "policy none"
acc "N16: a classical image under a policy with that hash is rejected at 2.2" 1 n16 p1-key p1 "$P21" "stage 2.2: REJECT anchor: pqc_srk_table_hash" "container none"
acc "N17: another ML-DSA table, correctly signed, is rejected at 2.2" 1 n17 p2 p1 "$P21" "stage 2.2: REJECT anchor: pqc_srk_table_hash"
ACCEPT="$own/scripts/ahab/accept.sh" acc "N14 is rejected by the check of msg-sig-check.py too" 1 n14 p2 p1 "stage 2.1: REJECT signature: msg-sig-check.py: a signature of container 1" "invalid signature (ML-DSA)"
ACCEPT="$own/scripts/ahab/accept.sh" acc "so is the same change in O2" 1 n14-o2 p2 p1 "stage 2.1: REJECT signature: msg-sig-check.py: a signature of container 2" "invalid signature (ML-DSA)"
acc "two SRK tables without a second signature are rejected at 2.1 as unsigned" 1 onesig p2 p1 "stage 2.1: REJECT signature: container 1 is unsigned"
acc "a classical image under a policy with PQC_SRK_TABLE_HASH is rejected at 2.2" 1 p1 p1-pqc p1 "$P21" "stage 2.2: REJECT anchor: pqc_srk_table_hash"
acc "a policy file with a NUL byte is rejected at 2.2 as policy" 1 p1 p1-nul p1 "$P21" "stage 2.2: REJECT policy: the policy file holds a NUL byte"
accs

# One stage alone: each later-stage fixture passes the stages before its own.
run "$ACCEPT" --stage 2.3 "$pki/n2.bin" "$pki/p1.policy" "$pki/p1.yaml"
check "--stage 2.3 alone passes N2 (its anchor is 2.2's)" 0 "$P23"
case "$OUT" in *"accept: OK"*) fail "--stage prints no accept verdict" ;; *) pass "--stage prints no accept verdict" ;; esac
run "$ACCEPT" --stage 2.3 "$pki/n15.bin" "$pki/p2-nokey.policy" "$pki/p1.yaml"
check "--stage 2.3 alone passes N15 (its anchor is 2.2's)" 0 "$P23"
run "$ACCEPT" --stage 2.2 "$pki/p1.bin" "$pki/p1-pqc.policy" "$pki/p1.yaml"
check "--stage 2.2 alone rejects a missing second SRK table as anchor" 1 "stage 2.2: REJECT anchor: pqc_srk_table_hash"
run "$ACCEPT" --stage 2.3 "$pki/p1.bin" "$pki/p1-pqc.policy" "$pki/p1.yaml"
check "--stage 2.3 alone passes a missing second SRK table (its anchor is 2.2's)" 0 "$P23"
run "$ACCEPT" --stage 2.2 "$pki/n8.bin" "$pki/sgl.policy" "$pki/sgl.yaml"
check "--stage 2.2 alone passes N8 (its floor is 2.3's)" 0 "$P22"
run "$ACCEPT" --stage 2.2 "$pki/n1.bin" "$pki/sgl.policy" "$pki/sgl.yaml"
check "--stage 2.2 alone rejects the unsigned N1 as anchor" 1 "stage 2.2: REJECT anchor:"
run "$ACCEPT" --stage 2.4 "$pki/n6.bin" "$pki/sgl.policy" "$pki/sgl.yaml"
check "an unknown stage is a usage error" 2 "unknown stage"

# Stage 2.3 reads the policy file itself: with a policy-check.sh that lets a
# repeated key through, it still refuses the file.
fx=$TMP_ROOT/fx/scripts/ahab
mkdir -p "$fx"
for f in "$ROOT"/scripts/ahab/*; do [ ! -f "$f" ] || cp -p "$f" "$fx/"; done
printf '#!/usr/bin/env bash\necho "policy: 1 container(s) to check"\necho "policy: OK"\n' >"$fx/policy-check.sh"
run "$fx/accept.sh" --stage 2.3 "$pki/n6.bin" "$pki/sgl.policy" "$pki/sgl.yaml"
check "stage 2.3 passes a policy file it can read" 0 "$P23"
run "$fx/accept.sh" --stage 2.3 "$pki/n6.bin" "$pki/dup.policy" "$pki/sgl.yaml"
check "stage 2.3 rejects a policy file it cannot read" 1 "stage 2.3: REJECT policy: repeated policy key: USED_SRK_ID" "accept: evidence for stage 2.3:"

# Missing inputs: no stage runs.
run "$ACCEPT" "$pki/n6.bin" "$pki/none.policy" "$pki/sgl.yaml"
check "a missing policy file fails before any stage" 2 "no such (or unreadable) policy file"
run "$ACCEPT" "$pki/n6.bin" "$pki/sgl.policy" "$pki/none.yaml"
check "a missing manifest fails before any stage" 2 "no such (or unreadable) manifest"
case "$OUT" in *"stage 2."*) fail "a missing manifest still ran a stage" ;; *) pass "a missing manifest runs no stage" ;; esac
run "$ACCEPT" "$pki/n6.bin"
check "too few arguments is a usage error" 2 "usage: accept.sh"
check "the usage says --stage is diagnostic" 2 "its exit 0 is not acceptance; only a run of all stages accepts"

finish
