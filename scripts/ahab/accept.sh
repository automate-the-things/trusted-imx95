#!/usr/bin/env bash
# accept.sh [--stage <2.1|2.2|2.3>] <image> <policy file> [<manifest>]: the
# three host acceptance stages of docs/boot-container/architecture.md
# ("Release acceptance"), in order, stopping at the first rejection:
#   2.1  the signature verifier: nxpimage ahab verify (structure, payload
#        digests, signature against the SRK table inside the image), and every
#        container signed (an unsigned container passes nxpimage verify);
#   2.2  the trust anchor: each container against the anchor of its role and
#        each OEM container's image entries against the manifest
#        (scripts/ahab/policy-check.sh: manifest, vendor pin, srk_table_hash,
#        pqc_srk_table_hash);
#   2.3  revocation and the version floors (policy-check.sh: used_srk_id,
#        srk_revoke_mask, fuse_version, sw_version), and the used SRK index
#        not revoked by the policy's own revoke mask.
# One line per stage: "stage 2.x: PASS" or "stage 2.x: REJECT <class>: <reason>",
# class one of structure, digest, signature, anchor, contents, policy; then
# "accept: OK" only when all three passed. Exit 0 on acceptance, 1 on any
# rejection, 2 on a usage error or a missing image, policy file or manifest.
# --stage runs one stage alone and prints no "accept:" verdict.
# Never touches a board, fuse or key.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
# num <text> <max>: policy-check.sh's policy number parser.
# shellcheck source=scripts/ahab/policy-num.sh
. "$here/policy-num.sh"
FAMILY=mimx9596
REVISION=b0

usage() {
	echo "accept: $*" >&2
	echo "usage: accept.sh [--stage <2.1|2.2|2.3>] <image> <policy file> [<manifest>]" >&2
	echo "--stage is diagnostic: it runs one stage alone, and its exit 0 is not acceptance; only a run of all stages accepts." >&2
	exit 2
}

only=
if [ "${1:-}" = --stage ]; then
	case "${2:-}" in 2.1 | 2.2 | 2.3) only=$2 ;; *) usage "unknown stage: ${2:-}" ;; esac
	shift 2
fi
{ [ $# -eq 2 ] || [ $# -eq 3 ]; } || usage "wrong number of arguments"
image=$1
policy=$2
manifest=${3:-}
[ -f "$image" ] && [ -r "$image" ] || usage "no such image: $image"
[ -f "$policy" ] && [ -r "$policy" ] || usage "no such (or unreadable) policy file: $policy"
if [ $# -eq 3 ]; then
	[ -f "$manifest" ] && [ -r "$manifest" ] || usage "no such (or unreadable) manifest: $manifest"
fi
image=$(realpath "$image")

venv=$("$here/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) usage "the work directory $work is inside the clone; set TMPDIR outside it" ;; esac

echo "accept: $("$nxpimage" --version 2>/dev/null || echo "nxpimage, version unknown")"

# reject <stage> <class> <reason> [<evidence file>]: the stage's REJECT line,
# the evidence on stderr, exit 1.
reject() {
	echo "stage $1: REJECT $2: $3"
	if [ -n "${4:-}" ] && [ -s "$4" ]; then
		echo "accept: evidence for stage $1:" >&2
		while IFS= read -r l; do echo "  $l" >&2; done <"$4"
	fi
	exit 1
}

# firstlines <file> <pattern>...: the distinct lines of <file> holding any
# <pattern>, trimmed, at most 5.
firstlines() {
	local f=$1 l n=0 seen=$'\n' p hit
	shift
	while IFS= read -r l; do
		l=${l#"${l%%[![:space:]]*}"}
		hit=1
		for p in "$@"; do [[ "$l" == *"$p"* ]] && hit=0; done
		[ "$hit" = 0 ] || continue
		[[ "$seen" == *$'\n'"$l"$'\n'* ]] && continue
		seen+="$l"$'\n'
		echo "$l"
		n=$((n + 1))
		[ "$n" -lt 5 ] || break
	done <"$f"
}

stage21() {
	local log=$work/verify.log ev=$work/verify.ev
	if (cd "$work" && "$nxpimage" ahab verify -f "$FAMILY" -r "$REVISION" -b "$image") >"$log" 2>&1; then
		:
	else
		firstlines "$log" "Signature verification FAILED" >"$ev"
		[ ! -s "$ev" ] || reject 2.1 signature "nxpimage ahab verify: a signature does not verify against the SRK table in the image" "$ev"
		firstlines "$log" "Image hash(Error)" >"$ev"
		[ ! -s "$ev" ] || reject 2.1 digest "nxpimage ahab verify: a payload does not match its image hash" "$ev"
		firstlines "$log" "(Error)" "Error:" "rror:" >"$ev"
		reject 2.1 structure "nxpimage ahab verify failed" "$ev"
	fi
	# nxpimage verify passes a container with srk_set none: every container
	# must carry a signature made with an SRK of its own table.
	if ! "$venv/bin/python" -I -c '
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
d = open(sys.argv[1], "rb").read()
try:
    o = AHABImage.find_offset_of_ahab(d, True)
    img = AHABImage.parse(d[o:], FamilyRevision(sys.argv[2], sys.argv[3]))
except Exception as e:
    sys.exit("S cannot be parsed: %s" % e)
if not img.ahab_containers:
    sys.exit("S no container")
for k, c in enumerate(img.ahab_containers):
    st = c.flag_srk_set.name.lower()
    sb = c.signature_block
    if st not in ("nxp", "oem") or sb is None or sb.srk_assets is None or sb.signature is None:
        sys.exit("U container %d is unsigned (srk_set %s)" % (k, st))
' "$image" "$FAMILY" "$REVISION" >"$work/signed.log" 2>&1; then
		local m
		m=$(tail -n 1 "$work/signed.log")
		case "$m" in
		"U "*) reject 2.1 signature "${m#U }" ;;
		"S "*) reject 2.1 structure "${m#S }" ;;
		*) reject 2.1 structure "the containers cannot be read: $m" ;;
		esac
	fi
	echo "stage 2.1: PASS"
}

# The policy check runs once for stages 2.2 and 2.3.
pc_run=
pc_rc=0
policycheck() {
	[ -z "$pc_run" ] || return 0
	pc_run=1
	local args=("$image" "$policy")
	[ -z "$manifest" ] || args+=("$manifest")
	"$here/policy-check.sh" "${args[@]}" >"$work/policy.log" 2>&1 || pc_rc=$?
}

# early <stage>: policy-check.sh stopped before comparing any field (the
# policy file, the manifest or the container set); classify its reason.
early() {
	local l prev='' why='' ctx=''
	while IFS= read -r l; do
		case "$l" in
		"policy-check: "*) why=${l#policy-check: } ctx=$prev ;;
		"policy: "*) ;;
		*) prev=$l ;;
		esac
	done <"$work/policy.log"
	[ -n "$why" ] || why="policy-check.sh failed without a reason"
	tail -n 5 "$work/policy.log" >"$work/policy.ev"
	case "$why" in
	*"does not satisfy the container manifest"*)
		case "$ctx" in
		*"differs from the pin"* | *"srk_set"*) reject "$1" anchor "$ctx" "$work/policy.ev" ;;
		*"sha256 pin"* | *"policy file or environment"*) reject "$1" policy "$ctx" "$work/policy.ev" ;;
		*) reject "$1" contents "${ctx:-$why}" "$work/policy.ev" ;;
		esac
		;;
	*"no OEM container"* | *"SRK table hash"*) reject "$1" anchor "$why" "$work/policy.ev" ;;
	*"policy key"* | *"policy line"* | *"policy file"* | *" is not "*) reject "$1" policy "$why" "$work/policy.ev" ;;
	*) reject "$1" structure "$why" "$work/policy.ev" ;;
	esac
}

# mismatches <field regex>: the MISMATCH lines of policy-check.sh whose field
# (with or without the nxp_ prefix) matches.
mismatches() {
	local l f
	while IFS= read -r l; do
		case "$l" in "policy: "*" MISMATCH "*) ;; *) continue ;; esac
		f=${l#policy: }
		f=${f%% *}
		f=${f#nxp_}
		[[ "$f" =~ ^($1)$ ]] && echo "${l#policy: }"
	done <"$work/policy.log"
	return 0
}

# anchor_mismatches: the MISMATCH lines of the trust anchors, stage 2.2's.
anchor_mismatches() { mismatches 'srk_table_hash|pqc_srk_table_hash'; }

compared() {
	local l
	while IFS= read -r l; do
		case "$l" in "policy: "*" container(s) to check") return 0 ;; esac
	done <"$work/policy.log"
	return 1
}

stage22() {
	local m
	policycheck
	compared || early 2.2
	m=$(anchor_mismatches)
	if [ -n "$m" ]; then
		printf '%s\n' "$m" >"$work/policy.ev"
		reject 2.2 anchor "${m%%$'\n'*}" "$work/policy.ev"
	fi
	echo "stage 2.2: PASS"
}

# polval <key> <max>: the value of <key> in the policy file as a decimal
# number, read with policy-check.sh's own parser (num); fails when the key is
# absent or the value is not a number in 0..<max>.
polval() { # <key> <max>
	local line k v
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		line=${line#"${line%%[![:space:]]*}"}
		case "$line" in "" | "#"*) continue ;; esac
		k=${line%%=*}
		k=${k%"${k##*[![:space:]]}"}
		[ "$k" = "$1" ] || continue
		v=${line#*=}
		v=${v#"${v%%[![:space:]]*}"}
		v=${v%"${v##*[![:space:]]}"}
		num "$v" "$2"
		return
	done <"$policy"
	return 1
}

stage23() {
	local m why='' id mask pre
	policycheck
	compared || early 2.3
	# Revocation: the SRK index a container is signed with (equal to the
	# policy's, or policy-check.sh reports a used_srk_id mismatch below) must
	# not be revoked by the mask the policy approves for its role.
	for pre in "" NXP_; do
		# policy-check.sh accepted both values (compared above), so a value
		# its own parser cannot read here is an error, never a skipped check.
		if ! id=$(polval "${pre}USED_SRK_ID" 3) || ! mask=$(polval "${pre}SRK_REVOKE_MASK" 15); then
			printf '%s\n' "cannot read ${pre}USED_SRK_ID or ${pre}SRK_REVOKE_MASK from $policy" >"$work/policy.ev"
			reject 2.3 policy "${pre}USED_SRK_ID or ${pre}SRK_REVOKE_MASK cannot be read for the revocation check" "$work/policy.ev"
		fi
		if [ $(((mask >> id) & 1)) = 1 ]; then
			why+="${why:+; }${pre,,}used_srk_id $id is revoked by the policy's ${pre}SRK_REVOKE_MASK $(printf '0x%x' "$mask")"
		fi
	done
	m=$(mismatches 'used_srk_id|srk_revoke_mask|fuse_version|sw_version')
	if [ -n "$m" ]; then
		why+="${why:+; }${m//$'\n'/; }"
	fi
	if [ -n "$why" ]; then
		printf '%s\n' "$m" >"$work/policy.ev"
		reject 2.3 policy "$why" "$work/policy.ev"
	fi
	# Anything else policy-check.sh refused is a rejection too: never accept
	# on a failed check. Run alone, 2.3 leaves an anchor mismatch to 2.2.
	[ "$pc_rc" = 0 ] || [ -n "$(anchor_mismatches)" ] || { tail -n 5 "$work/policy.log" >"$work/policy.ev"; reject 2.3 policy "policy-check.sh failed" "$work/policy.ev"; }
	echo "stage 2.3: PASS"
}

case "$only" in
2.1) stage21 ;;
2.2) stage22 ;;
2.3) stage23 ;;
*)
	stage21
	stage22
	stage23
	echo "accept: OK"
	;;
esac
