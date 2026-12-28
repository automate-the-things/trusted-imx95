#!/usr/bin/env bash
# sm-grants-check.sh <patched cfg> <allowlist>   check the M7 LM's grants
# sm-grants-check.sh --print <cfg>               print them, normalised
#
# The M7 LM (LMn name="M7") block of the patched System Manager configuration
# must grant exactly what the reviewed allowlist (system-manager/m7-grants.txt)
# lists: a grant the list lacks is UNLISTED, a listed grant the file lacks is
# STALE. Normalisation: comments and blank lines dropped, backslash
# continuations joined, whitespace collapsed, sorted (C locale), so the order of
# the file does not matter. The LM header line itself is not a grant.
# With --ap-s or --ap-ns first, the same check runs on the section of the secure
# (AP-S) or the non-secure (AP-NS) A55 agent instead: the lines after its
# SCMI_AGENTn line (inside the LM named "AP") up to the next SCMI_AGENT line or
# LM header, against system-manager/ap-s-grants.txt or ap-ns-grants.txt.
# The agent header line is not a grant and is not listed. A define line (DFMT0:,
# DFMT1:, OWNER:, ACCESS:, EXEC:, DATA:) is a grant of the agent it applies to:
# the file puts an agent's defines before its SCMI_AGENT line, so the defines
# met before that line (since the agent before it) are listed, and the defines
# that end the section (the next agent's) are not.
# Before either comparison, a line of LM "AP" that gives the A55 a right over the
# Cortex-M7 is REFUSED, also when the list holds it: M7MIX, M7P, CPU_M7P, PD_M7,
# WDOG5, MU5_A and MU_ELE5; LMM_1, but for AP-NS at get or notify; and an OCRAM
# line that overlaps the M7's memory or whose range cannot be read.
# sm-grants-check.sh --secure-window <cfg> <base> <end>  refuses any DDR grant
# that is not the AP-S agent's and overlaps the A55 secure window (end
# inclusive), and any DDR line whose range it cannot read. A configuration
# with no DDR grant of any agent but AP-S fails too: an empty match is never OK.
# Host side only.
set -euo pipefail

die() {
	echo "sm-grants-check: $*" >&2
	exit 1
}

# grants <cfg>: the normalised grant lines of the M7 LM block, or of the section
# of the A55 agent $sect, sorted.
grants() {
	local l acc="" in=0 lm=0 seen=0 out=() pre=() held=() bs=$'\\'
	[ -r "$1" ] && [ -f "$1" ] || die "cannot read ${1##*/}"
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		if [[ $l =~ ^LM[0-9]+[[:space:]] ]]; then
			in=0 lm=0 pre=() held=()
			if [ -z "$sect" ] && [[ $l == *'name="M7"'* ]]; then in=1 seen=1; fi
			if [ -n "$sect" ] && [[ $l == *'name="AP"'* ]]; then lm=1; fi
			acc=""
			continue
		fi
		if [ -n "$sect" ] && [ "$lm" = 1 ] && [[ $l =~ ^[[:space:]]*SCMI_AGENT[0-9]+[[:space:]] ]]; then
			in=0 acc=""
			# Defines that closed the section above (see held) open this agent's.
			[ "${#held[@]}" -eq 0 ] || pre+=("${held[@]}")
			held=()
			if [[ $l == *"name=\"$sect\""* ]]; then
				in=1 seen=1
				[ "${#pre[@]}" -eq 0 ] || out+=("${pre[@]}")
			fi
			pre=()
			continue # the agent header line itself is not a grant
		fi
		# A define line (DFMT0:, OWNER:, EXEC: ...) sets what the lines after it
		# mean, and the file puts an agent's defines before its SCMI_AGENT line.
		# Defines met before the agent's header are its own (grants); defines that
		# end the section, with no resource line after them, are the next
		# agent's and are not. A define in the middle of the section stays in it.
		if [ -n "$sect" ] && [ "$lm" = 1 ] && [[ $l =~ ^[[:space:]]*[A-Za-z][A-Za-z0-9_]*:([[:space:]]|$) ]]; then
			l=$(printf '%s' "$l" | tr -s '[:space:]' ' ')
			l=${l# }
			l=${l% }
			if [ "$in" = 1 ]; then held+=("$l"); else pre+=("$l"); fi
			continue
		fi
		[ "$in" = 1 ] || continue
		l=$(printf '%s' "$l" | tr -s '[:space:]' ' ')
		l=${l# }
		l=${l% }
		if [[ $l == *"$bs" ]]; then
			l=${l%"$bs"}
			acc+="$l "
			continue
		fi
		l="$acc$l"
		acc=""
		l=$(printf '%s' "$l" | tr -s '[:space:]' ' ')
		l=${l# }
		l=${l% }
		if [ -n "$l" ]; then
			[ "${#held[@]}" -eq 0 ] || out+=("${held[@]}")
			held=()
			out+=("$l")
		fi
	done <"$1"
	# Defines at the very end of the file, with no agent after them, stay the agent's.
	[ "${#held[@]}" -eq 0 ] || out+=("${held[@]}")
	if [ "$seen" != 1 ]; then
		if [ -n "$sect" ]; then die "no $sect agent block in LM AP of ${1##*/}"; fi
		die "no M7 LM block in ${1##*/}"
	fi
	[ -z "$acc" ] || { l=$(printf '%s' "$acc" | tr -s ' '); l=${l% }; [ -z "$l" ] || out+=("$l"); }
	[ "${#out[@]}" -gt 0 ] || return 0
	printf '%s\n' "${out[@]}" | LC_ALL=C sort
}

# allow <file>: the allowlist, normalised the same way (comments, blanks).
allow() {
	local l out=()
	[ -r "$1" ] && [ -f "$1" ] || die "no allowlist ${1##*/}"
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		l=$(printf '%s' "$l" | tr -s '[:space:]' ' ')
		l=${l# }
		l=${l% }
		[ -z "$l" ] || out+=("$l")
	done <"$1"
	[ "${#out[@]}" -gt 0 ] || die "allowlist ${1##*/} is empty"
	printf '%s\n' "${out[@]}" | LC_ALL=C sort
}

# num <text>: a 0x hex or decimal number with an optional K, M or G suffix, as
# a decimal; empty when the text is not one.
num() {
	local v=$1 mul=1
	case "$v" in
	*K) mul=1024 v=${v%K} ;;
	*M) mul=$((1024 * 1024)) v=${v%M} ;;
	*G) mul=$((1024 * 1024 * 1024)) v=${v%G} ;;
	esac
	if [[ $v =~ ^0x[0-9A-Fa-f]{1,16}$ ]] || [[ $v =~ ^[0-9]{1,18}$ ]]; then
		[[ $v == 0x* ]] || v=$((10#$v))
		echo $((v * mul))
	fi
}

# range <memory line>: its first and last address in decimal (begin= with end= or
# size=); empty when the range cannot be read.
range() {
	local l=$1 b="" e="" s
	if [[ $l =~ (^|[ ,])begin=([^ ,]+) ]]; then b=$(num "${BASH_REMATCH[2]}"); fi
	if [[ $l =~ (^|[ ,])end=([^ ,]+) ]]; then
		e=$(num "${BASH_REMATCH[2]}")
		if [[ $l =~ (^|[ ,])size= ]]; then e=""; fi
	elif [[ $l =~ (^|[ ,])size=([^ ,]+) ]] && [ -n "$b" ]; then
		s=$(num "${BASH_REMATCH[2]}")
		if [ -n "$s" ] && [ "$s" -gt 0 ]; then e=$((b + s - 1)); fi
	fi
	[ -n "$b" ] && [ -n "$e" ] && [ "$e" -ge "$b" ] || return 0
	echo "$b $e"
}

# The M7's memory as an OCRAM line could name it, first and last address.
m7_mem_first=$((0x20380000))
m7_mem_last=$((0x2047FFFF))

# m7_right <agent> <line>: succeeds when the line of LM "AP" gives that agent
# ("" before the first one) a right over the M7. A name counts anywhere in the
# line, because the configuration tool reads every word of it.
m7_right() {
	local agent=$1 l=$2 w b e words=()
	read -ra words <<<"${l//[,:=]/ }"
	for w in "${words[@]}"; do
		w=${w#DEV_SM_}
		case $w in
		M7MIX | M7P | CPU_M7P | PD_M7 | WDOG5 | MU5_A | MU_ELE5) return 0 ;;
		OCRAM)
			read -r b e <<<"$(range "$l")"
			[ -n "$b" ] || return 0
			# A key given twice: which one the tool takes is not guessed.
			[[ ! $l =~ (begin=.*begin=|end=.*end=|size=.*size=) ]] || return 0
			if [ "$b" -le "$m7_mem_last" ] && [ "$e" -ge "$m7_mem_first" ]; then return 0; fi
			;;
		esac
		if [[ $w =~ ^LMM_0*1$ ]]; then
			[ "$agent" = AP-NS ] && [[ $l =~ ^LMM_1\ (GET|NOTIFY)$ ]] || return 0
		fi
	done
	return 1
}

# refused <cfg>: prints each line of LM "AP" that gives the A55 a right over the
# M7, and fails when there is one. No list is read here.
refused() {
	local l acc="" lm=0 agent="" bad=0 bs=$'\\' words=()
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l%%#*}
		l=${l//[[:space:]]/ }
		l=${l%"${l##*[! ]}"}
		if [[ $l == *"$bs" ]]; then
			acc+="${l%"$bs"} "
			continue
		fi
		read -ra words <<<"$acc$l"
		l="${words[*]}"
		acc=""
		if [[ $l =~ ^LM[0-9]+\  ]]; then
			lm=0 agent=""
			if [[ $l == *'name="AP"'* ]]; then lm=1; fi
			continue
		fi
		[ "$lm" = 1 ] || continue
		if [[ $l =~ ^SCMI_AGENT[0-9]+\  ]]; then
			agent=other
			if [[ $l =~ name=\"([^\"]*)\" ]]; then agent=${BASH_REMATCH[1]}; fi
			continue
		fi
		if m7_right "$agent" "$l"; then
			echo "grants: REFUSED ${agent:-LM AP}: $l"
			bad=1
		fi
	done < <(cat "$1" && echo)
	[ "$bad" = 0 ]
}

# window <cfg> <base> <end>: every DDR grant of the configuration that is not the
# AP-S agent's (any other agent of LM "AP", such as AP-NS, any other LM, or a
# line before the first LM) and that overlaps the secure window [base, end]
# (end inclusive) fails. A DDR line whose range cannot be read fails closed:
# a grant the check cannot place is never taken as outside the window.
window() {
	local cfg=$1 l acc="" lm="" agent="" n=0 bad=0 checked=0 b e ws we bs=$'\\'
	[ -r "$cfg" ] && [ -f "$cfg" ] || die "cannot read ${cfg##*/}"
	ws=$(num "$2")
	we=$(num "$3")
	[ -n "$ws" ] && [ -n "$we" ] && [ "$ws" -le "$we" ] || die "bad secure window '$2' to '$3'"
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		l=${l%%#*}
		l=$(printf '%s' "$l" | tr -s '[:space:]' ' ')
		l=${l# }
		l=${l% }
		if [[ $l == *"$bs" ]]; then
			acc+="${l%"$bs"} "
			continue
		fi
		l="$acc$l"
		acc=""
		# A DOMn header (ELE, ISP, V2X) sets the domain id of the memory
		# lines under it, as an LMn header does (imx-sm eec2328
		# configs/configtool.pl:2776-2796), and each such line becomes a
		# TRDC MRC region for that domain (configtool.pl:2993, 3311-3330):
		# a grant, checked like an LM's.
		if [[ $l =~ ^(LM|DOM)[0-9]+\  ]]; then
			lm=$l agent=""
			continue
		fi
		if [[ $l =~ ^SCMI_AGENT[0-9]+\  ]]; then
			agent=$l
			continue
		fi
		[[ $l =~ ^DDR([ ,]|$) ]] || continue
		# The AP-S agent's own DDR grants are the secure window itself.
		if [[ $lm == *'name="AP"'* ]] && [[ $agent == *'name="AP-S"'* ]]; then continue; fi
		checked=$((checked + 1))
		read -r b e <<<"$(range "$l")"
		if [ -z "$b" ]; then
			echo "window: UNPARSABLE ${cfg##*/}:$n: $l"
			bad=1
			continue
		fi
		if [ "$b" -le "$we" ] && [ "$e" -ge "$ws" ]; then
			echo "window: OVERLAP ${cfg##*/}:$n: ${lm:-(no LM)} ${agent:+$agent }grants $l, inside the secure window $2 to $3"
			bad=1
		fi
	done <"$cfg"
	[ -z "$acc" ] || { echo "window: UNPARSABLE ${cfg##*/}: a continuation runs off the end"; bad=1; }
	# An empty match proves nothing: a configuration with no DDR grant of any
	# agent but AP-S (a renamed key, a reformatted file, the wrong file) fails.
	if [ "$checked" = 0 ]; then
		echo "window: NO GRANTS ${cfg##*/}: no DDR grant of any agent but AP-S, so nothing was checked against $2 to $3"
		bad=1
	fi
	if [ "$bad" = 1 ]; then
		echo "window: FAILED"
		exit 1
	fi
	echo "secure-window: OK $cfg $2..$3 ($checked non-AP-S DDR grants checked)"
}

if [ "${1:-}" = "--secure-window" ]; then
	[ $# -eq 4 ] || die "usage: --secure-window <cfg> <base> <end>"
	window "$2" "$3" "$4"
	exit 0
fi
# The A55 agent whose section is read; empty for the M7 LM block.
sect=""
case "${1:-}" in
--ap-s) sect=AP-S ;;
--ap-ns) sect=AP-NS ;;
esac
[ -z "$sect" ] || shift
if [ "${1:-}" = "--print" ]; then
	[ $# -eq 2 ] || die "usage: [--ap-s | --ap-ns] --print <cfg>"
	grants "$2"
	exit 0
fi
[ $# -eq 2 ] || die "usage: sm-grants-check.sh [--ap-s | --ap-ns] <patched cfg> <allowlist> | [--ap-s | --ap-ns] --print <cfg>"

have=$(grants "$1")
want=$(allow "$2")
bad=0
if [ -n "$sect" ]; then refused "$1" || bad=1; fi
while IFS= read -r l; do
	[ -n "$l" ] || continue
	echo "grants: UNLISTED $l"
	bad=1
done < <(LC_ALL=C comm -23 <(printf '%s\n' "$have") <(printf '%s\n' "$want"))
while IFS= read -r l; do
	[ -n "$l" ] || continue
	echo "grants: STALE $l"
	bad=1
done < <(LC_ALL=C comm -13 <(printf '%s\n' "$have") <(printf '%s\n' "$want"))
if [ "$bad" = 1 ]; then
	echo "grants: FAILED"
	exit 1
fi
echo "grants: OK ($(printf '%s\n' "$want" | wc -l) lines)"
