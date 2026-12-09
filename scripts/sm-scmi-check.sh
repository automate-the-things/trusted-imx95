#!/usr/bin/env bash
# sm-scmi-check.sh [--print|--sources] <imx-sm tree> <config> [<manifest>]
#
# The SCMI permissions the System Manager gives agent 0, the Cortex-M7, as a
# checked manifest (system-manager/m7-scmi.txt). The generated header
# <tree>/configs/<config>/config_scmi.h (written by `make cfg`, read the way
# scripts/sm-perf-check.sh reads it) holds the M7 agent's record: one
# `.<field>Perms[<identifier>] = SM_SCMI_PERM_<permission>` line per grant.
# Every grant that is not NONE becomes one manifest line:
#
#   <SCMI protocol> <identifier name> <numeric identifier> <permission>
#
# The number is the identifier's value on the wire, resolved from the
# `#define` lines of the tree the build compiles: devices/<device>/sm/
# dev_sm_*.h, devices/<device>/drivers/fsl_*.h and boards/<board>/sm/
# brd_sm_*.h, with <device> and <board> read from configs/<config>/config.mak.
# A literal index (lmmPerms[2]) is its own name and number; a scalar grant
# (sysPerms, fusaPerms) has "-" for both.
#
# Default mode compares the list with <manifest> and fails on a line the
# manifest does not list, a manifest line the header lacks, a changed number
# or a changed permission. Order, blank lines and # comments in the manifest
# do not matter. --print writes the manifest to stdout. --sources prints, per
# identifier, the file and line of each definition its number rests on.
#
# Fails closed: an unreadable header, config.mak or definition directory, no
# M7 record, a permission line it cannot parse, an unknown field, an
# identifier it cannot resolve to a number, one defined twice with
# different values, a protocol and identifier granted twice, by two fields
# or by one, or two identifier names of one field (an alias #define, or a
# literal index and a name) that resolve to the same number. Host side only;
# no vendor text is committed.
set -euo pipefail

die() {
	echo "sm-scmi-check: $*" >&2
	exit 1
}
usage="usage: sm-scmi-check.sh [--print|--sources] <imx-sm tree> <config> [<manifest>]"

mode=check
case ${1:-} in
--print | --sources)
	mode=${1#--}
	shift
	;;
esac
if [ "$mode" = check ]; then
	[ $# -eq 3 ] || die "$usage"
else
	[ $# -eq 2 ] || die "$usage"
fi
tree=$1 config=$2 manifest=${3:-}
[[ $config =~ ^[A-Za-z0-9._-]+$ ]] || die "bad config name: $config"
cdir=$tree/configs/$config
hdr=$cdir/config_scmi.h
[ -f "$hdr" ] && [ -r "$hdr" ] || die "cannot read config_scmi.h in configs/$config"
[ -f "$cdir/config.mak" ] && [ -r "$cdir/config.mak" ] || die "cannot read config.mak in configs/$config"

# SCMI protocol of each permission field (imx-sm sm/rpc/scmi/rpc_scmi_config.h,
# the agent configuration structure; each field is read by that protocol's
# rpc_scmi_<protocol>.c).
declare -A proto=(
	[basePerms]=base [pdPerms]=power [sysPerms]=system [perfPerms]=perf
	[clkPerms]=clock [sensorPerms]=sensor [rstPerms]=reset [voltPerms]=voltage
	[lmmPerms]=lmm [gprPerms]=bbm [rtcPerms]=bbm [buttonPerms]=bbm
	[cpuPerms]=cpu [perlpiPerms]=cpu [pinPerms]=pinctrl [daisyPerms]=pinctrl
	[ctrlPerms]=misc [faultPerms]=fusa [fusaPerms]=fusa
)

# The device and the board the configuration builds for.
device="" board=""
while IFS= read -r l || [ -n "$l" ]; do
	if [[ $l =~ ^[[:space:]]*BOARD[[:space:]]*[?:]?=[[:space:]]*([A-Za-z0-9_.-]+)[[:space:]]*$ ]]; then
		board=${BASH_REMATCH[1]}
	elif [[ $l =~ ^[[:space:]]*include[[:space:]]+\./devices/([A-Za-z0-9_.-]+)/sm/Makefile[[:space:]]*$ ]]; then
		device=${BASH_REMATCH[1]}
	fi
done <"$cdir/config.mak"
[ -n "$device" ] || die "no devices/<device>/sm/Makefile include in configs/$config/config.mak"
[ -n "$board" ] || die "no BOARD in configs/$config/config.mak"
for d in "devices/$device/sm" "devices/$device/drivers" "boards/$board/sm"; do
	[ -d "$tree/$d" ] || die "cannot read $d"
done

# Object-like #define lines of the definition files.
declare -A def=() src=() twice=()
shopt -s nullglob
files=("$tree/devices/$device/sm"/dev_sm_*.h "$tree/devices/$device/drivers"/fsl_*.h "$tree/boards/$board/sm"/brd_sm_*.h)
shopt -u nullglob
[ ${#files[@]} -gt 0 ] || die "no definition files under devices/$device or boards/$board"
re_def='^[[:space:]]*#[[:space:]]*define[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)[[:space:]]+(.*)$'
for f in "${files[@]}"; do
	rel=${f#"$tree"/}
	n=0
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		[[ $l =~ $re_def ]] || continue
		name=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
		v=${v%%/\**}
		v=${v%%//*}
		v=${v#"${v%%[![:space:]]*}"}
		v=${v%"${v##*[![:space:]]}"}
		if [ -n "${def[$name]+x}" ]; then
			[ "${def[$name]}" = "$v" ] || twice[$name]="${src[$name]} and $rel:$n"
			continue
		fi
		def[$name]=$v
		src[$name]=$rel:$n
	done <"$f"
done

# resolve <name> <depth>: sets $val to the identifier's number and appends
# the definitions used to $used, each at most once. The cache returns both
# the number and the definitions it rests on, so a name resolved before
# (for an earlier identifier, or twice within one) is cited again in full.
declare -A cache=() rests=()

# use <entries>: appends each " NAME=file:line" entry not yet in $used.
use() {
	local e es
	read -r -a es <<<"$1"
	for e in "${es[@]}"; do
		[[ "$used " == *" $e "* ]] || used+=" $e"
	done
}
val="" used=""
resolve() {
	local name=$1 depth=$2 rest out tok inner mine e es
	[ "$depth" -lt 32 ] || die "cannot resolve $name: definitions nest too deep"
	if [ -n "${cache[$name]+x}" ]; then
		val=${cache[$name]}
		use "${rests[$name]}"
		return
	fi
	[ -z "${twice[$name]+x}" ] || die "$name is defined twice with different values: ${twice[$name]}"
	[ -n "${def[$name]+x}" ] || die "cannot resolve $name: no #define of it in the definition files"
	mine=" $name=${src[$name]}"
	use "$mine"
	rest=${def[$name]} out=""
	while [ -n "$rest" ]; do
		if [[ $rest =~ ^[[:space:]]+(.*)$ ]]; then
			rest=${BASH_REMATCH[1]}
		elif [[ $rest =~ ^(0[xX][0-9A-Fa-f]+|[0-9]+)[uUlL]*(.*)$ ]]; then
			out+=${BASH_REMATCH[1]}
			rest=${BASH_REMATCH[2]}
		elif [[ $rest =~ ^([A-Za-z_][A-Za-z0-9_]*)(.*)$ ]]; then
			tok=${BASH_REMATCH[1]}
			rest=${BASH_REMATCH[2]}
			resolve "$tok" $((depth + 1))
			inner=$val
			out+="($inner)"
			read -r -a es <<<"${rests[$tok]}"
			for e in "${es[@]}"; do
				[[ "$mine " == *" $e "* ]] || mine+=" $e"
			done
		elif [[ $rest =~ ^([-+*/%()<>|&~^])(.*)$ ]]; then
			out+=${BASH_REMATCH[1]}
			rest=${BASH_REMATCH[2]}
		else
			die "cannot resolve $name: unsupported text in its definition at ${src[$name]}"
		fi
	done
	[ -n "$out" ] || die "cannot resolve $name: empty definition at ${src[$name]}"
	val=$((out)) || die "cannot resolve $name: bad expression at ${src[$name]}"
	cache[$name]=$val
	rests[$name]=$mine
}

# The M7 agent's record: after its "SCMI AGENT0 Config (M7)" banner, from
# `#define SM_SCMI_AGNT0_CONFIG` to the brace that closes it.
re_banner='^/\*[[:space:]]+SCMI[[:space:]]+AGENT0[[:space:]]+Config[[:space:]]+\(M7\)'
re_begin='^#define[[:space:]]+SM_SCMI_AGNT0_CONFIG([[:space:]]|\\|$)'
re_end='^[[:space:]]*}[[:space:]]*$'
re_perm='^[[:space:]]*\.([A-Za-z]+Perms)(\[([A-Za-z0-9_]+)\])?[[:space:]]*=[[:space:]]*SM_SCMI_PERM_([A-Z_]+)[[:space:]]*,?[[:space:]]*\\?[[:space:]]*$'
re_name='^[[:space:]]*\.name[[:space:]]*=[[:space:]]*"M7"'
state=0 banners=0 named=0
lines=() sources=()
declare -A granted=() gnum=()
# onenum <field> <identifier> <number>: a field indexes one object space, so
# two identifier names of one field that resolve to one number (an alias
# #define, or a literal index and a name) grant one wire object twice, once
# behind a name the manifest lists. Fields that share a protocol index
# different spaces (rtcPerms and buttonPerms are both bbm), so the key is the
# field and the number, never the protocol and the number.
onenum() {
	local nkey="$1 $3"
	[ -z "${gnum[$nkey]+x}" ] || die "the M7 record grants $1 number $3 twice (${gnum[$nkey]} and $2)"
	gnum[$nkey]=$2
}
while IFS= read -r l || [ -n "$l" ]; do
	if [[ $l =~ $re_banner ]]; then
		banners=$((banners + 1))
		[ "$state" = 0 ] && state=1
		continue
	fi
	case $state in
	1) [[ $l =~ $re_begin ]] && state=2 ;;
	2)
		if [[ $l =~ $re_end ]]; then
			state=3
		elif [[ $l =~ $re_name ]]; then
			named=1
		elif [[ $l =~ Perms ]]; then
			[[ $l =~ $re_perm ]] || die "cannot parse the M7 permission line: ${l#"${l%%[![:space:]]*}"}"
			field=${BASH_REMATCH[1]} id=${BASH_REMATCH[3]} perm=${BASH_REMATCH[4]}
			[ -n "${proto[$field]+x}" ] || die "unknown permission field $field in the M7 record"
			[ "$perm" != NONE ] || continue
			# m7-scmi.txt has one line per protocol and identifier: a
			# second grant of one key, by another field of the protocol
			# or by the same field, would pass against that one line.
			gkey="${proto[$field]} ${id:--}"
			[ -z "${granted[$gkey]+x}" ] || die "the M7 record grants $gkey twice (${granted[$gkey]} and $field); m7-scmi.txt has one line per protocol and identifier"
			granted[$gkey]=$field
			if [ -z "$id" ]; then
				lines+=("${proto[$field]} - - $perm")
				sources+=("${proto[$field]} -")
			elif [[ $id =~ ^[0-9]+$ ]]; then
				val=$((10#$id))
				onenum "$field" "$id" "$val"
				lines+=("${proto[$field]} $id $((10#$id)) $perm")
				sources+=("${proto[$field]} $id literal")
			else
				used=""
				resolve "$id" 0
				onenum "$field" "$id" "$val"
				lines+=("${proto[$field]} $id $val $perm")
				sources+=("${proto[$field]} $id$used")
			fi
		fi
		;;
	esac
done <"$hdr"
[ "$banners" -gt 0 ] || die "no M7 agent record (SCMI AGENT0 Config (M7)) in config_scmi.h"
[ "$banners" -eq 1 ] || die "$banners M7 agent banners in config_scmi.h, want exactly 1"
[ "$state" -ge 2 ] || die "no SM_SCMI_AGNT0_CONFIG after the M7 banner in config_scmi.h"
[ "$state" = 3 ] || die "the M7 agent record in config_scmi.h does not close"
[ "$named" = 1 ] || die "SM_SCMI_AGNT0_CONFIG in config_scmi.h is not named \"M7\""
[ ${#lines[@]} -gt 0 ] || die "the M7 agent record in config_scmi.h grants nothing"

if [ "$mode" = print ]; then
	echo "# system-manager/m7-scmi.txt: the SCMI permissions of agent 0, the Cortex-M7,"
	echo "# in the System Manager configuration $config. Written by"
	echo "# scripts/sm-scmi-check.sh --print from the generated config_scmi.h and the"
	echo "# pinned tree's #define lines; every build checks it (scripts/sm-build.sh)."
	echo "# The M7 firmware may request only what is listed here."
	echo "#"
	echo "# <SCMI protocol> <identifier> <number> <permission>"
	printf '%s\n' "${lines[@]}"
	exit 0
fi
if [ "$mode" = sources ]; then
	printf '%s\n' "${sources[@]}"
	exit 0
fi

[ -f "$manifest" ] && [ -r "$manifest" ] || die "cannot read ${manifest##*/}"
declare -A want=()
n=0
while IFS= read -r l || [ -n "$l" ]; do
	n=$((n + 1))
	case $l in '' | '#'*) continue ;; esac
	read -r p name num perm extra <<<"$l" || true
	[ -n "${perm:-}" ] && [ -z "${extra:-}" ] || die "${manifest##*/} line $n: want <protocol> <identifier> <number> <permission>"
	[ -z "${want[$p $name]+x}" ] || die "${manifest##*/} line $n: $p $name is listed twice"
	want[$p $name]="$num $perm"
done <"$manifest"

errs=0
declare -A seen=()
for l in "${lines[@]}"; do
	read -r p name num perm <<<"$l"
	seen[$p $name]=1
	if [ -z "${want[$p $name]+x}" ]; then
		echo "sm-scmi-check: unlisted: $l" >&2
		errs=$((errs + 1))
		continue
	fi
	read -r wnum wperm <<<"${want[$p $name]}"
	if [ "$wnum" != "$num" ]; then
		echo "sm-scmi-check: the number of $p $name is $num, manifest $wnum" >&2
		errs=$((errs + 1))
	fi
	if [ "$wperm" != "$perm" ]; then
		echo "sm-scmi-check: the permission of $p $name is $perm, manifest $wperm" >&2
		errs=$((errs + 1))
	fi
done
for k in "${!want[@]}"; do
	if [ -z "${seen[$k]+x}" ]; then
		echo "sm-scmi-check: missing: $k ${want[$k]}" >&2
		errs=$((errs + 1))
	fi
done
[ "$errs" = 0 ] || die "FAIL: the M7 agent's SCMI permissions in config_scmi.h differ from ${manifest##*/} ($errs difference(s)); regenerate with --print only after review"
echo "sm-scmi-check: OK, ${#lines[@]} SCMI permissions of the M7 agent match ${manifest##*/}"
