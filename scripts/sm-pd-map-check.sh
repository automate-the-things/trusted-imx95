#!/usr/bin/env bash
# sm-pd-map-check.sh <map> <patched cfg>   check the power-domain slice map
# sm-pd-map-check.sh --print <map>         print it as a table
#
# The map (system-manager/power-domains.txt) has one line per i.MX 95 power-
# domain slice, nine whitespace-separated columns:
#   rm_index rm_name sm_pd default blocks resets isolation owner cite
# The check fails unless:
#   - every line has nine columns (COLUMNS);
#   - rm_index runs 0-22, each index once (MISSING, DUPLICATE, INDEX), and each
#     row's rm_name, sm_pd and default match the fixed list below (NAME, PD,
#     DEFAULT): IMX95RM §19.3.1 (names) and §19.3.10 (index, boot state),
#     and imx-sm's DEV_SM_PD_* (devices/MIMX95/sm/dev_sm_power.h);
#   - every PD_* the cfg or a *-grants.txt beside the map names, and every
#     PD_* the cfg gives an agent through its includes and defines, is the
#     sm_pd of exactly one row (UNMAPPED);
#   - each owner is M7, AP-S, AP-NS or SM and is the agent the cfg itself
#     gives the slice to (OWNER, see "Owners from the cfg" below);
#   - each owner also agrees with the grants files beside the map (OWNER):
#     <agent>-grants.txt is the agent's list (m7 is M7, ap-s is AP-S). A list
#     "names" a slice when one of its lines starts with the slice's PD_x, or
#     with x itself granted OWNER. A named slice must be owned by that list's
#     agent; a slice owned by an agent that has a list must be named in it, and
#     an M7 slice by a PD_x line with start=1 and stop=2 (the M7 LM powers its
#     own domain up and down);
#   - each row's cite is a bare section cite, IMX95RM§<section>[,§<section>...],
#     with no revision and no page (CITE).
# The resets and isolation columns (IMX95RM §19.1.1) are free text for the
# reader and are not parsed; `unknown` in the isolation column says the map
# does not place a control in one slice (docs/system-manager-config/power-domain-map.md).
#
# Owners from the cfg. The cfg is read the way configs/configtool.pl of the
# pinned imx-sm reads it (load_file, do_substitutions, get_perms): `#` to the
# end of a line is dropped, a trailing `\` joins the next line, commas are
# blanks, `include <file>` is replaced by that file (path from the including
# file's directory; a missing one stops the check), and a `NAME: text` line
# defines NAME, expanded recursively in every later line (the device files
# define the resources, e.g. `NETC0: PD_NETC, ...`; the always-on slices are
# defined empty, so no line can grant them). Then:
#   - a line of an SCMI_AGENT block (up to the next SCMI_AGENT or LM line)
#     whose expansion holds pd=<p>, or else api=<p>, with <p> not none, gives
#     that agent every PD_x of the expansion: the agent's SCMI power-domain
#     rights. A define is replaced wherever its name stands as a whole word,
#     inside key=value tokens too (pd=NO_PD), and a pd=/api= value that is
#     not a permission after that stops the check;
#   - a `PD_x ... start=/stop=` line of an LM block (the LM powers x when it
#     starts or stops) gives x to the LM's first SCMI agent, if it has one;
#   - a slice no agent gets is SM's, and a slice two agents get fails.
# No grants file beside the map is an error: an owner checked against nothing
# proves nothing. Host side only.
set -euo pipefail

die() {
	echo "sm-pd-map-check: $*" >&2
	exit 1
}

# The fixed list: rm_index -> "rm_name sm_pd default".
FIXED=(
	"ANA PD_ANA on"
	"AON PD_AON on"
	"BBSM PD_BBSM on"
	"CAMERA PD_CAMERA off"
	"CCMSRCGPC PD_CCMSRCGPC on"
	"A55C0 PD_A55C0 off"
	"A55C1 PD_A55C1 off"
	"A55C2 PD_A55C2 off"
	"A55C3 PD_A55C3 off"
	"A55C4 PD_A55C4 off"
	"A55C5 PD_A55C5 off"
	"A55P PD_A55P off"
	"DRAM PD_DDR on"
	"DISPLAY PD_DISPLAY off"
	"GPU PD_GPU off"
	"HSIO_TOP PD_HSIO_TOP on"
	"HSIO_WAON PD_HSIO_WAON on"
	"M7 PD_M7 off"
	"NETC PD_NETC off"
	"NOC PD_NOC on"
	"NPU PD_NPU on"
	"VPU PD_VPU off"
	"WAKEUP PD_WAKEUP on"
)

# rows <map>: the map's data lines, comments and blank lines dropped,
# whitespace collapsed, as "<line number> <line>".
rows() {
	local l n=0
	[ -r "$1" ] && [ -f "$1" ] || die "cannot read ${1##*/}"
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		l=${l%%#*}
		l=$(printf '%s' "$l" | tr -s '[:space:]' ' ')
		l=${l# }
		l=${l% }
		[ -z "$l" ] || echo "$n $l"
	done <"$1"
}

# pds <file>: every PD_* token of the file, comments dropped, one per line.
pds() {
	local l t
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		while [[ $l =~ (^|[^A-Za-z0-9_])(PD_[A-Za-z0-9_]+)(.*)$ ]]; do
			t=${BASH_REMATCH[2]}
			l=${BASH_REMATCH[3]}
			echo "$t"
		done
	done <"$1"
}

# names <grants file> <sm_pd>: the list names the slice (see the header).
names() {
	local l bare=${2#PD_} -
	local -a w
	set -f
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		# shellcheck disable=SC2206 # split on blanks; globbing is off (set -f)
		w=($l)
		[ "${#w[@]}" -gt 0 ] || continue
		[ "${w[0]}" != "$2" ] || return 0
		if [ "${w[0]}" = "$bare" ] && [[ ${w[1]:-} == OWNER || ${w[1]:-} == OWNER,* ]]; then return 0; fi
	done <"$1"
	return 1
}

# m7_powers <grants file> <sm_pd>: a "<sm_pd> ... start=1 ... stop=2" line.
m7_powers() {
	local l x start stop -
	local -a w
	set -f
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		# shellcheck disable=SC2206 # split on blanks and commas; globbing is off (set -f)
		w=(${l//,/ })
		[ "${w[0]:-}" = "$2" ] || continue
		start=0 stop=0
		for x in "${w[@]:1}"; do
			[ "$x" != start=1 ] || start=1
			[ "$x" != stop=2 ] || stop=1
		done
		[ "$start$stop" != 11 ] || return 0
	done <"$1"
	return 1
}

# cfg_lines <file> [depth]: the cfg's lines as configtool reads them (see the
# header), includes replaced, one space between words, empty lines dropped.
# shellcheck disable=SC2094 # the recursive call reads the included file, not $f
cfg_lines() {
	local f=$1 depth=${2:-0} l line="" w -
	set -f
	[ "$depth" -le 8 ] || die "includes nested deeper than 8 at ${f##*/}"
	[ -r "$f" ] && [ -f "$f" ] || die "cannot read ${f##*/} (included or given)"
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		l=${l%$'\r'}
		if [[ $l == *\\ ]]; then
			line+="${l%\\} "
			continue
		fi
		line+=$l
		# shellcheck disable=SC2206 # split on blanks; globbing is off (set -f)
		w=(${line//,/ })
		line=""
		[ "${#w[@]}" -gt 0 ] || continue
		if [ "${w[0]}" = include ]; then
			[ "${#w[@]}" -eq 2 ] || die "${f##*/}: include takes one file"
			cfg_lines "$(dirname "$f")/${w[1]}" $((depth + 1))
			continue
		fi
		printf '%s\n' "${w[*]}"
	done <"$f"
}

# expand_line <words...>: sets exp[] to the words with every define replaced
# wherever its name stands as a whole word, inside key=value tokens too
# (pd=NO_PD), again and again until nothing changes: configtool's
# do_substitutions. A define that never stops expanding stops the check.
declare -A defs=()
exp=()
expand_line() {
	local s=" $* " out rest name changed n=0 -
	set -f
	while :; do
		out="" rest=$s changed=0
		while [[ $rest =~ ^([^A-Za-z0-9_]*)([A-Za-z0-9_]+)(.*)$ ]]; do
			out+=${BASH_REMATCH[1]}
			name=${BASH_REMATCH[2]}
			rest=${BASH_REMATCH[3]}
			if [ -n "${defs[$name]+set}" ]; then
				out+=${defs[$name]}
				changed=1
			else
				out+=$name
			fi
		done
		s=$out$rest
		[ "$changed" = 1 ] || break
		n=$((n + 1))
		[ "$n" -le 32 ] || die "a define in '$*' never stops expanding: the owners are not established"
	done
	read -ra exp <<<"$s"
}

# cfg_owners <cfg>: fills cfg_owner[PD_x] with the agents the cfg gives the
# slice to (see the header), space separated.
declare -A cfg_owner=()
give() {
	case " ${cfg_owner[$1]:-} " in
	*" $2 "*) ;;
	*) cfg_owner[$1]+="$2 " ;;
	esac
}

# revoke <PD_x> <agent>: take the agent out of the owners of the domain.
revoke() {
	local cur=" ${cfg_owner[$1]:-} "
	cur=${cur// $2 / }
	cur=${cur# }
	[ -z "${cur% }" ] && cur=""
	cfg_owner[$1]=$cur
}
cfg_owners() {
	local lines lm="" agent="" first x p
	local -a w
	local -A lm_first=() lm_pds=()
	lines=$(cfg_lines "$1")
	while read -ra w; do
		first=${w[0]}
		if [[ $first == *: ]]; then
			defs[${first%:}]="${w[*]:1}"
			continue
		fi
		if [[ $first =~ ^LM[0-9]*$ ]]; then
			lm=$first agent=""
			continue
		fi
		if [[ $first =~ ^SCMI_AGENT[0-9]*$ ]]; then
			agent=$first
			for x in "${w[@]:1}"; do
				if [[ $x == name=* ]]; then
					agent=${x#name=}
					agent=${agent//\"/}
				fi
			done
			[ -n "${lm_first[lm:$lm]+set}" ] || lm_first[lm:$lm]=$agent
			continue
		fi
		if [[ $first == PD_* ]]; then
			for x in "${w[@]:1}"; do
				if [[ $x == start=* || $x == stop=* ]]; then
					lm_pds[lm:$lm]+="$first "
					break
				fi
			done
		fi
		[ -n "$agent" ] || continue
		expand_line "${w[@]}"
		# api= sets every protocol's permission, pd= the power domain one;
		# configtool expands api= into the protocol permissions in token
		# order and reads the first pd= of the line, so the first pd= or api=
		# decides (a trailing comma is a separator, not part of the value).
		p=""
		for x in "${exp[@]}"; do
			case $x in
			pd=* | api=*)
				p=${x#*=}
				p=${p%,}
				break
				;;
			esac
		done
		# A value that is not a permission (an undefined name, a define that
		# expands to something else) is not read as a grant or a revocation.
		case $p in
		"" | none | notify | get | set | priv | all) ;;
		*) die "${1##*/}: '$p' as a pd= or api= value is not a permission: the owners are not established" ;;
		esac
		# A later none revokes an earlier grant (later assignment wins).
		if [ -n "$p" ] && [ "$p" = none ]; then
			for x in "${exp[@]}"; do
				[[ ! $x =~ ^PD_[A-Za-z0-9_]+$ ]] || revoke "$x" "$agent"
			done
			continue
		fi
		[ -n "$p" ] || continue
		for x in "${exp[@]}"; do
			[[ ! $x =~ ^PD_[A-Za-z0-9_]+$ ]] || give "$x" "$agent"
		done
	done <<<"$lines"
	for x in "${!lm_pds[@]}"; do
		[ -n "${lm_first[$x]+set}" ] || continue
		read -ra w <<<"${lm_pds[$x]}"
		for p in "${w[@]}"; do give "$p" "${lm_first[$x]}"; done
	done
}

if [ "${1:-}" = "--print" ]; then
	[ $# -eq 2 ] || die "usage: --print <map>"
	table=$(
		echo "rm_index rm_name sm_pd default blocks resets isolation owner cite"
		rows "$2" | cut -d' ' -f2-
	)
	# Pad each column to its widest cell (no `column`: not in every image).
	w=()
	while read -ra col; do
		for i in "${!col[@]}"; do
			[ "${#col[$i]}" -le "${w[$i]:-0}" ] || w[i]=${#col[$i]}
		done
	done <<<"$table"
	while read -ra col; do
		line=""
		for i in "${!col[@]}"; do
			line+=$(printf '%-*s ' "${w[$i]}" "${col[$i]}")
		done
		printf '%s\n' "${line% }"
	done <<<"$table"
	exit 0
fi
[ $# -eq 2 ] || die "usage: sm-pd-map-check.sh <map> <patched cfg> | --print <map>"
map=$1 cfg=$2
[ -r "$cfg" ] && [ -f "$cfg" ] || die "cannot read ${cfg##*/}"
dir=$(cd "$(dirname "$map")" && pwd -P)
grants=()
for g in "$dir"/*-grants.txt; do
	[ -f "$g" ] && grants+=("$g")
done
[ "${#grants[@]}" -gt 0 ] || die "no *-grants.txt beside ${map##*/}: the owners cannot be checked"
# agent_of <grants file>: m7-grants.txt is M7, ap-s-grants.txt is AP-S.
agent_of() {
	local b=${1##*/}
	b=${b%-grants.txt}
	printf '%s\n' "${b^^}"
}

data=$(rows "$map")
[ -n "$data" ] || die "${map##*/} has no rows"
bad=0
declare -A seen_idx=() pd_rows=() owner_of=()
while read -r n rest; do
	where="${map##*/}:$n"
	read -ra col <<<"$rest"
	if [ "${#col[@]}" -eq 8 ] && ! [[ ${col[7]} == IMX95RM* ]]; then
		echo "pd-map: CITE $where: the row has no cite"
		bad=1
		continue
	fi
	if [ "${#col[@]}" -ne 9 ]; then
		echo "pd-map: COLUMNS $where: ${#col[@]} columns, want 9 (rm_index rm_name sm_pd default blocks resets isolation owner cite)"
		bad=1
		continue
	fi
	idx=${col[0]} name=${col[1]} pd=${col[2]} def=${col[3]} owner=${col[7]} cite=${col[8]}
	if ! [[ $idx =~ ^(0|[1-9][0-9]?)$ ]] || [ "$idx" -ge "${#FIXED[@]}" ]; then
		echo "pd-map: INDEX $where: rm_index '$idx' is not 0-$((${#FIXED[@]} - 1))"
		bad=1
		continue
	fi
	if [ -n "${seen_idx[$idx]+set}" ]; then
		echo "pd-map: DUPLICATE $where: rm_index $idx is also on line ${seen_idx[$idx]}"
		bad=1
	else
		seen_idx[$idx]=$n
	fi
	read -r want_name want_pd want_def <<<"${FIXED[$idx]}"
	[ "$name" = "$want_name" ] || { echo "pd-map: NAME $where: slice $idx is $want_name, not $name"; bad=1; }
	[ "$pd" = "$want_pd" ] || { echo "pd-map: PD $where: slice $idx is $want_pd in imx-sm, not $pd"; bad=1; }
	[ "$def" = "$want_def" ] || { echo "pd-map: DEFAULT $where: $want_name is $want_def when the M33 boots, not $def"; bad=1; }
	pd_rows[$pd]+="$n "
	case $owner in
	M7 | AP-S | AP-NS | SM) owner_of[$pd]=$owner ;;
	*)
		echo "pd-map: OWNER $where: owner '$owner' is not M7, AP-S, AP-NS or SM"
		bad=1
		;;
	esac
	cite_re='^IMX95RM§[0-9]+(\.[0-9]+)*(,§[0-9]+(\.[0-9]+)*)*$'
	[[ $cite =~ $cite_re ]] || { echo "pd-map: CITE $where: cite '$cite' is not IMX95RM§<section>[,§<section>...]"; bad=1; }
done <<<"$data"

for i in "${!FIXED[@]}"; do
	[ -n "${seen_idx[$i]+set}" ] || { echo "pd-map: MISSING slice $i (${FIXED[$i]%% *}) has no row"; bad=1; }
done
for pd in "${!pd_rows[@]}"; do
	read -ra on <<<"${pd_rows[$pd]}"
	[ "${#on[@]}" -le 1 ] || { echo "pd-map: DUPLICATE $pd is mapped on lines ${on[*]}"; bad=1; }
done

# Every PD_* of the cfg and of the grants files is mapped, exactly once.
while IFS= read -r pd; do
	[ -n "$pd" ] || continue
	[ -n "${pd_rows[$pd]+set}" ] || { echo "pd-map: UNMAPPED $pd (named in ${cfg##*/} or a grants file) has no row"; bad=1; }
done < <({ pds "$cfg"; for g in "${grants[@]}"; do pds "$g"; done; } | LC_ALL=C sort -u)

# The owners are the ones the cfg gives the slices to.
cfg_owners "$cfg"
# A slice the cfg gives an agent through an included file or a define is
# mapped too: the scan above reads only the top-level cfg.
while IFS= read -r pd; do
	[ -n "$pd" ] || continue
	[ -n "${pd_rows[$pd]+set}" ] || { echo "pd-map: UNMAPPED $pd (${cfg##*/} or a file it includes gives it to ${cfg_owner[$pd]% }) has no row"; bad=1; }
done < <(printf '%s\n' "${!cfg_owner[@]}" | LC_ALL=C sort)
mapfile -t mapped < <(printf '%s\n' "${!owner_of[@]}" | LC_ALL=C sort)
for pd in "${mapped[@]}"; do
	[ -n "$pd" ] || continue
	owner=${owner_of[$pd]}
	read -ra by <<<"${cfg_owner[$pd]:-}"
	if [ "${#by[@]}" -gt 1 ]; then
		echo "pd-map: OWNER $pd: ${cfg##*/} gives it to more than one agent (${by[*]})"
		bad=1
	elif [ "${#by[@]}" -eq 0 ]; then
		[ "$owner" = SM ] || { echo "pd-map: OWNER $pd is $owner in the map, but ${cfg##*/} gives it to no agent (SM)"; bad=1; }
	elif [ "$owner" != "${by[0]}" ]; then
		echo "pd-map: OWNER $pd is $owner in the map, but ${cfg##*/} gives it to ${by[0]}"
		bad=1
	fi
done

# The owners agree with the grants files.
for g in "${grants[@]}"; do
	agent=$(agent_of "$g")
	for pd in "${!owner_of[@]}"; do
		owner=${owner_of[$pd]}
		if names "$g" "$pd"; then
			[ "$owner" = "$agent" ] || { echo "pd-map: OWNER $pd is $owner in the map, but ${g##*/} grants it to $agent"; bad=1; }
		elif [ "$owner" = "$agent" ]; then
			echo "pd-map: OWNER $pd is $owner in the map, but ${g##*/} does not name it"
			bad=1
		fi
		if [ "$owner" = M7 ] && [ "$agent" = M7 ] && ! m7_powers "$g" "$pd"; then
			echo "pd-map: OWNER $pd is M7 in the map, but ${g##*/} has no '$pd ... start=1, stop=2' line"
			bad=1
		fi
	done
done

if [ "$bad" = 1 ]; then
	echo "pd-map: FAILED"
	exit 1
fi
echo "pd-map: OK (${#seen_idx[@]} slices, owners checked against ${cfg##*/} and ${#grants[@]} grants files)"
