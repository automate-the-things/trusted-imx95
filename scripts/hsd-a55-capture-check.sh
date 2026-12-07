#!/usr/bin/env bash
# Host side of the A55 detector capture (#283, slice 14 of docs/plans/26.md).
# It builds hsd-a55-detect on this host from hsm-self-defence/a55/detector_main.c,
# hsm-self-defence/a55/reader.c and hsm-self-defence/a55/detector.c, runs it with
# --root on a capture of scripts/hsd-a55-capture.sh and prints one line per item
# of the board validation list ("Capturing a board" in a55-detector.md of the
# row's documents):
#
#   ok   <item>: <what the capture shows>
#   FAIL <item>: <why>
#   INFO <item>: <what is not there to judge>
#
#   HSD_A55_CAPTURE  the capture directory (required)
#   CC               the C compiler (default cc)
#
# Exit 0 when no line is FAIL, 1 when one is, 2 on a usage or build error.
# Host-side only: nothing here reaches a board.
set -u

PROG=hsd-a55-capture-check
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# Each source by its full path (make hsm-self-defence-check).
HDR=$ROOT/hsm-self-defence/a55/detector.h
SOURCES=("$ROOT/hsm-self-defence/a55/detector_main.c" "$ROOT/hsm-self-defence/a55/reader.c"
	"$ROOT/hsm-self-defence/a55/detector.c")
COUNTERS=(timeout_count recovery_count circuit_breaker_state)
INPUTS=(ele-timeout-count ele-recovery-count ele-circuit-breaker-state)
SLOTS=(sys_boot sys_shutdown lm_boot lm_shutdown)

die() {
	echo "$PROG: $*" >&2
	exit 2
}

cap=${HSD_A55_CAPTURE:-}
[ -n "$cap" ] || die "set HSD_A55_CAPTURE to a capture directory of make hsd-a55-capture"
if ! [ -d "$cap" ] || [ -L "$cap" ]; then die "HSD_A55_CAPTURE=$cap is not a directory"; fi
cap=$(cd "$cap" && pwd -P) || die "cannot enter HSD_A55_CAPTURE"

# The kernel log bound, from the detector's own header.
logmax=
while IFS= read -r line; do
	if [[ $line =~ ^#define[[:space:]]+HSD_KERNEL_LOG_MAX[[:space:]]+([0-9]+)u?[[:space:]]*$ ]]; then
		logmax=${BASH_REMATCH[1]}
	fi
done <"$HDR"
[ -n "$logmax" ] || die "no HSD_KERNEL_LOG_MAX in $HDR"

work=$(mktemp -d) || die "no temp directory"
trap 'rm -rf "$work"' EXIT
cc=${CC:-cc}
command -v "$cc" >/dev/null 2>&1 || die "no C compiler ($cc) on PATH"
if ! "$cc" -std=c99 -Wall -Wextra -Werror -O1 -I"$(dirname "$HDR")" -o "$work/hsd-a55-detect" \
	"${SOURCES[@]}" >"$work/cc.log" 2>&1; then
	cat "$work/cc.log" >&2
	die "hsd-a55-detect did not build"
fi

# The enclave nodes the capture holds counters for.
nodes=()
if [ -d "$cap/sys/bus/platform/devices" ]; then
	for d in "$cap"/sys/bus/platform/devices/*/ele_stats; do
		if ! [ -d "$d" ] || [ -L "$d" ]; then continue; fi
		d=${d%/ele_stats}
		nodes+=("${d##*/}")
	done
fi
sets=()
if [ "${#nodes[@]}" -eq 1 ]; then
	for i in 0 1 2; do
		sets+=(--set "${INPUTS[$i]}=sys/bus/platform/devices/${nodes[0]}/ele_stats/${COUNTERS[$i]}")
	done
fi

# detect OUT [--set ...]: the record of the capture; dies unless written.
detect() {
	local out=$1 rc=0
	shift
	"$work/hsd-a55-detect" --root "$cap" "$@" --out "$out" 2>"$work/detect.err" || rc=$?
	[ "$rc" -eq 0 ] || die "hsd-a55-detect exited $rc: $(<"$work/detect.err")"
}
# The record the check judges (the counters at the node the capture found),
# and the record the board's unit would write with the reader's defaults.
detect "$work/record" ${sets[@]+"${sets[@]}"}
detect "$work/record-default"

declare -A R=()
while IFS='=' read -r k v; do R[$k]=$v; done <"$work/record"
st() { printf '%s' "${R[$1.state]:-absent}"; }

FAILS=0
say() {
	printf '%-4s %s: %s\n' "$1" "$2" "$3"
	[ "$1" != FAIL ] || FAILS=$((FAILS + 1))
}

# capture: what the capture itself left out.
if [ -s "$cap/capture-missing" ]; then
	left=
	while IFS= read -r line; do left+="${left:+; }${line%%:*}"; done <"$cap/capture-missing"
	say INFO capture "left out: $left"
else
	say ok capture "every step answered"
fi

# reset-reason: the SM's lines against the grammar.
bad='' got=''
for s in "${SLOTS[@]}"; do
	case $(st "sm.$s") in
	malformed) bad+=" $s" ;;
	present) got+=" $s=${R[sm.$s.reason]},origin=${R[sm.$s.origin]},errid=${R[sm.$s.errid]}" ;;
	esac
done
if [ -n "$bad" ]; then
	say FAIL reset-reason "malformed:$bad"
elif [ -n "$got" ]; then
	say ok reset-reason "${got# }"
else
	say INFO reset-reason "no reset-reason line in the kernel log"
fi

# reset-reason-grant: whether the A55 sees the SM's reason at all.
if [ -n "$got" ] || [ -n "$bad" ]; then
	say ok reset-reason-grant "the kernel log carries the SM's reset-reason lines"
else
	say INFO reset-reason-grant "no SM reset-reason line: the driver did not print one, or the agent has no read grant"
fi

# watchdog-bootstatus.
case $(st watchdog) in
present) say ok watchdog-bootstatus "bootstatus=${R[watchdog.bootstatus]}" ;;
malformed) say FAIL watchdog-bootstatus "the bootstatus text is not a decimal" ;;
*) say INFO watchdog-bootstatus "no watchdog0 bootstatus file" ;;
esac

# ele-stats-path: the node that replaces the reader's placeholder.
case ${#nodes[@]} in
0) say INFO ele-stats-path "no ele_stats group under sys/bus/platform/devices" ;;
1) say ok ele-stats-path "sys/bus/platform/devices/${nodes[0]}/ele_stats" ;;
*) say FAIL ele-stats-path "more than one ele_stats group: ${nodes[*]}" ;;
esac

# ele-stats-text: the three counters against the grammar.
bad='' got='' none=''
for c in "${COUNTERS[@]}"; do
	case $(st "ele.$c") in
	malformed) bad+=" $c" ;;
	present) got+=" $c=${R[ele.$c.value]}" ;;
	*) none+=" $c" ;;
	esac
done
if [ -n "$bad" ]; then
	say FAIL ele-stats-text "malformed:$bad"
elif [ -z "$none" ]; then
	say ok ele-stats-text "${got# }"
else
	say INFO ele-stats-text "absent:$none"
fi

# verity-and-lockdown.
vs=$(st verity) ls=$(st lockdown)
if [ "$vs" = malformed ] || [ "$ls" = malformed ]; then
	say FAIL verity-and-lockdown "verity $vs, lockdown $ls"
elif [ "$vs" = present ] && [ "$ls" = present ]; then
	say ok verity-and-lockdown "verity targets=${R[verity.targets]} corrupted=${R[verity.corrupted]}, lockdown ${R[lockdown.mode]}"
else
	say INFO verity-and-lockdown "verity $vs, lockdown $ls"
fi

# case-switch-line: a GPIO line named case-open, before any overlay.
if ! [ -s "$cap/gpio-lines" ]; then
	say INFO case-switch-line "no GPIO line names captured"
else
	found=
	while IFS= read -r line; do
		if [[ $line == *'"case-open"'* || $line =~ (^|[[:space:]])case-open([[:space:]]|$) ]]; then found=1; fi
	done <"$cap/gpio-lines"
	if [ -n "$found" ]; then
		say ok case-switch-line "a GPIO line is named case-open"
	else
		say INFO case-switch-line "no GPIO line is named case-open"
	fi
fi

# set-paths: the --set lines a boot unit would give hsd-a55-detect.
if [ "${#nodes[@]}" -eq 1 ]; then
	say ok set-paths "${sets[*]}; case-switch not captured (no line is requested)"
else
	say INFO set-paths "no single ele_stats group; case-switch not captured (no line is requested)"
fi

# kernel-log-size: the captured log against HSD_KERNEL_LOG_MAX.
if [ -f "$cap/run/hsd-a55/kernel-log" ]; then
	n=$(wc -c <"$cap/run/hsd-a55/kernel-log")
	n=${n//[[:space:]]/}
	if [ "$n" -le "$logmax" ]; then
		say ok kernel-log-size "$n of $logmax bytes"
	else
		say FAIL kernel-log-size "$n bytes, over HSD_KERNEL_LOG_MAX ($logmax): every reset-reason slot reads malformed"
	fi
else
	say INFO kernel-log-size "no kernel log captured"
fi

# gpio-sim: whether the running kernel has the simulator a test double needs.
if ! [ -s "$cap/kernel-config" ]; then
	say INFO gpio-sim "no kernel configuration captured"
else
	gs=
	while IFS= read -r line; do
		case $line in CONFIG_GPIO_SIM=y | CONFIG_GPIO_SIM=m) gs=$line ;; esac
	done <"$cap/kernel-config"
	if [ -n "$gs" ]; then
		say ok gpio-sim "$gs"
	else
		say INFO gpio-sim "CONFIG_GPIO_SIM is not set"
	fi
fi

# board-record: the board's own record against the host's, reader defaults.
if ! [ -f "$cap/run/hsd-a55/record" ]; then
	say INFO board-record "no record on the board (the detector's unit did not run)"
elif cmp -s "$cap/run/hsd-a55/record" "$work/record-default"; then
	say ok board-record "the board's record equals the host's"
else
	declare -A B=() H=()
	while IFS='=' read -r k v; do B[$k]=$v; done <"$cap/run/hsd-a55/record"
	while IFS='=' read -r k v; do H[$k]=$v; done <"$work/record-default"
	diffs=
	for k in "${!H[@]}" "${!B[@]}"; do
		if [ "${H[$k]-<none>}" != "${B[$k]-<none>}" ] && [[ " $diffs " != *" $k "* ]]; then diffs+=" $k"; fi
	done
	say FAIL board-record "differs from the host's record at:${diffs:- (line layout)}"
fi

if [ "$FAILS" -ne 0 ]; then
	echo "$PROG: $FAILS item(s) FAIL"
	exit 1
fi
echo "$PROG: no item FAIL"
