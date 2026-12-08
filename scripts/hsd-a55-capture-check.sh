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
# It reads the capture's manifest (capture-manifest: "captured|absent|fault
# <item> [<why>]" per line, a fault line winning). INFO is only for what the
# board said is absent. An item recorded as a fault, missing from the manifest
# (or no manifest at all), recorded captured without its file, or recorded
# absent with a file is "FAIL <item>: could not read (<why>)", and every
# validation item that reads it is "FAIL <check>: could not read <item>
# (<why>)", never INFO. A manifest line it does not recognise is a FAIL.
# The unit's state (unit/hsd-a55-unit-state) is never absent: recorded
# absent, it could not be read.
#
# unit-result: the detector unit's state, as systemctl show answered it on
# the board. ok only when the unit loaded, ran and stayed (a oneshot with
# RemainAfterExit: ActiveState=active, SubState=exited, Result=success,
# ExecMainCode=1, ExecMainStatus=0). A unit that failed (ActiveState=failed,
# a Result other than success, a non-zero exit) or did not run to its end is
# a FAIL naming the fields; a state that could not be read, does not parse
# or names a unit that is not loaded is "FAIL unit-result: could not read".
#
# host-read and board-read: a reader fault is never absent. hsd-a55-detect
# exiting 3 on the capture (an input it could not read) or any field with
# state=unreadable, in the host's record or the board's, is a FAIL.
#
# board-record: the board's record was written when its unit ran, from the
# unit's own snapshots in /run/hsd-a55/; the fresh kernel log of the capture
# may have grown or wrapped since, and the capture holds no case-switch level
# of its own. So board-record judges a second host record, with the reader's
# defaults but for the kernel log, dmsetup status and case switch, which are
# the unit's snapshots (unit/run/hsd-a55/<name>, by --set), and compares it
# with the board's exactly, field for field: any difference is a FAIL. A
# snapshot the board said is absent is read as absent, as the board's
# detector read it (the line names it). A snapshot that could not be read (a
# fault, not in the manifest, captured without its file, absent with a file)
# is "FAIL board-record: could not read <item> (<why>)", never INFO or ok.
# No record on the board is a FAIL, never INFO: after a unit that failed or
# did not run, and after a unit that succeeded but left no record.
# Every other check reads the fresh capture.
#
#   HSD_A55_CAPTURE  the capture directory (required)
#   CC               the C compiler (default cc)
#
# Exit 0 when no line is FAIL, 1 when one is (unit-result and board-record
# included), 2 on a usage or build error.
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

# The manifest: one outcome per item, a fault line winning.
declare -A M=() MW=()
badline=
if [ -f "$cap/capture-manifest" ]; then
	while read -r o f w; do
		case $o in
		captured | absent | fault) ;;
		*) o= ;;
		esac
		if [ -z "$o" ] || [ -z "$f" ]; then
			badline=1
			continue
		fi
		if [ "${M[$f]-}" = fault ]; then continue; fi
		M[$f]=$o
		MW[$f]=$w
	done <"$cap/capture-manifest"
fi
# The items the capture must account for: the fixed ones, and the counters of
# every node its ele-stats-dirs names or its tree holds.
EXPECTED=(run/hsd-a55/kernel-log run/hsd-a55/dmsetup-status sys/class/watchdog/watchdog0/bootstatus
	sys/kernel/security/lockdown platform-devices ele-stats-dirs gpio-lines kernel-config run/hsd-a55/record
	unit/run/hsd-a55/kernel-log unit/run/hsd-a55/dmsetup-status unit/run/hsd-a55/case-switch
	unit/hsd-a55-unit-state)
# The detector unit's state (systemctl show): an explicit query, never absent.
US=unit/hsd-a55-unit-state
cnodes=("${nodes[@]+"${nodes[@]}"}")
if [ "${M[ele-stats-dirs]-}" = captured ] && [ -f "$cap/ele-stats-dirs" ]; then
	while IFS= read -r d; do
		n=${d#/sys/bus/platform/devices/}
		n=${n%/ele_stats}
		if [[ $n =~ ^[A-Za-z0-9_.:@-]+$ ]] && [ "$d" = "/sys/bus/platform/devices/$n/ele_stats" ] &&
			[[ " ${cnodes[*]+"${cnodes[*]}"} " != *" $n "* ]]; then
			cnodes+=("$n")
		fi
	done <"$cap/ele-stats-dirs"
fi
CFILES=(ele-stats-dirs)
for n in "${cnodes[@]+"${cnodes[@]}"}"; do
	for c in "${COUNTERS[@]}"; do CFILES+=("sys/bus/platform/devices/$n/ele_stats/$c"); done
done
EXPECTED+=("${CFILES[@]:1}")
# unread ITEM: prints why ITEM could not be read and returns 0; returns 1
# when it was captured (its file is there) or absent (no file). The unit's
# state is never absent: recorded absent, it could not be read.
unread() {
	case ${M[$1]-missing} in
	captured)
		if [ -f "$cap/$1" ] && ! [ -L "$cap/$1" ]; then return 1; fi
		printf 'recorded captured, no file'
		;;
	absent)
		if [ "$1" = "$US" ]; then
			printf 'recorded absent, but the query is never absent'
			return 0
		fi
		if ! [ -e "$cap/$1" ] && ! [ -L "$cap/$1" ]; then return 1; fi
		printf 'recorded absent, but a file is there'
		;;
	fault) printf '%s' "${MW[$1]:-no reason given}" ;;
	*) printf 'not in the manifest' ;;
	esac
}

# detect OUT [--set ...]: the record of the capture; dies unless written.
# Exit 3 (the record written, but an input of the capture was a fault: its
# fields unreadable) is kept in DRC[OUT] and judged FAIL below, never absent.
declare -A DRC=()
detect() {
	local out=$1 rc=0
	shift
	"$work/hsd-a55-detect" --root "$cap" "$@" --out "$out" 2>"$out.err" || rc=$?
	case $rc in
	0 | 3) DRC[$out]=$rc ;;
	*) die "hsd-a55-detect exited $rc: $(<"$out.err")" ;;
	esac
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

# gate CHECK MESSAGE ITEM...: INFO MESSAGE when every ITEM was captured or
# absent, else FAIL CHECK naming the first item that could not be read.
gate() {
	local item=$1 msg=$2 f w
	shift 2
	for f in "$@"; do
		if w=$(unread "$f"); then
			say FAIL "$item" "could not read $f ($w)"
			return
		fi
	done
	say INFO "$item" "$msg"
}

# capture: each item the capture could not read, then the summary.
absents='' faulted=''
for f in "${EXPECTED[@]}"; do
	if w=$(unread "$f"); then
		say FAIL "$f" "could not read ($w)"
		faulted+="${faulted:+; }$f"
	elif [ "${M[$f]}" = absent ]; then
		absents+="${absents:+; }$f"
	fi
done
[ -z "$badline" ] || say FAIL capture-manifest "a line that is not captured, absent or fault"
if [ -n "$faulted" ]; then
	say FAIL capture "could not read: $faulted"
elif [ -n "$absents" ]; then
	say INFO capture "absent: $absents"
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
	gate reset-reason "no reset-reason line in the kernel log" run/hsd-a55/kernel-log
fi

# reset-reason-grant: whether the A55 sees the SM's reason at all.
if [ -n "$got" ] || [ -n "$bad" ]; then
	say ok reset-reason-grant "the kernel log carries the SM's reset-reason lines"
else
	gate reset-reason-grant "no SM reset-reason line: the driver did not print one, or the agent has no read grant" \
		run/hsd-a55/kernel-log
fi

# watchdog-bootstatus.
case $(st watchdog) in
present) say ok watchdog-bootstatus "bootstatus=${R[watchdog.bootstatus]}" ;;
malformed) say FAIL watchdog-bootstatus "the bootstatus text is not a decimal" ;;
*) gate watchdog-bootstatus "no watchdog0 bootstatus file" sys/class/watchdog/watchdog0/bootstatus ;;
esac

# ele-stats-path: the node that replaces the reader's placeholder.
case ${#nodes[@]} in
0) gate ele-stats-path "no ele_stats group under sys/bus/platform/devices" "${CFILES[@]}" ;;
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
	gate ele-stats-text "absent:$none" "${CFILES[@]}"
fi

# verity-and-lockdown.
vs=$(st verity) ls=$(st lockdown)
if [ "$vs" = malformed ] || [ "$ls" = malformed ]; then
	say FAIL verity-and-lockdown "verity $vs, lockdown $ls"
elif [ "$vs" = present ] && [ "$ls" = present ]; then
	say ok verity-and-lockdown "verity targets=${R[verity.targets]} corrupted=${R[verity.corrupted]}, lockdown ${R[lockdown.mode]}"
else
	gate verity-and-lockdown "verity $vs, lockdown $ls" run/hsd-a55/dmsetup-status sys/kernel/security/lockdown
fi

# case-switch-line: a GPIO line named case-open, before any overlay.
if ! [ -s "$cap/gpio-lines" ]; then
	gate case-switch-line "no GPIO line names captured" gpio-lines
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
	say ok set-paths "${sets[*]}; case-switch only as the unit's snapshot (no line is requested)"
else
	gate set-paths "no single ele_stats group; case-switch only as the unit's snapshot (no line is requested)" ele-stats-dirs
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
	gate kernel-log-size "no kernel log captured" run/hsd-a55/kernel-log
fi

# gpio-sim: whether the running kernel has the simulator a test double needs.
if ! [ -s "$cap/kernel-config" ]; then
	gate gpio-sim "no kernel configuration captured" kernel-config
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

# unreadable_fields RECORD: the fields of RECORD whose state is unreadable.
unreadable_fields() {
	local k v out=''
	while IFS='=' read -r k v; do
		if [[ $k == *.state && $v == unreadable ]]; then out+=" ${k%.state}"; fi
	done <"$1"
	printf '%s' "$out"
}
# fault_inputs ERR: the input=status words of the detector's summary whose
# status is a fault (any but ok and missing).
fault_inputs() {
	local -a w
	local x out=''
	read -ra w <"$1" || true
	for x in "${w[@]}"; do
		case $x in *=unreadable | *=symlink | *=not-regular | *=bad-path | *=no-root) out+=" $x" ;; esac
	done
	printf '%s' "$out"
}
# host-read: an input of the capture the host's reader could not read (exit
# 3, its fields unreadable) is a FAIL, never absent.
for f in "$work/record" "$work/record-default"; do
	u=$(unreadable_fields "$f")
	if [ "${DRC[$f]}" -ne 0 ] || [ -n "$u" ]; then
		say FAIL host-read "hsd-a55-detect exited ${DRC[$f]} on the capture, unreadable:${u:- (none)} (inputs:$(fault_inputs "$f.err"))"
		break
	fi
done
# board-read: a field the board's own detector could not read is a FAIL.
if [ -f "$cap/run/hsd-a55/record" ]; then
	u=$(unreadable_fields "$cap/run/hsd-a55/record")
	[ -z "$u" ] || say FAIL board-read "the board's detector could not read:$u"
fi

# unit-result: the detector's unit (a oneshot with RemainAfterExit) by its own
# state. ok only when it loaded, ran and stayed: ActiveState=active,
# SubState=exited, Result=success, ExecMainCode=1 (exited) and
# ExecMainStatus=0. Failed (ActiveState=failed, a Result other than success,
# or a non-zero exit) is a FAIL naming the fields; so is a unit that did not
# run to its end (inactive, activating). A state that could not be read (a
# fault, not in the manifest, recorded absent) or does not parse is "FAIL
# unit-result: could not read", never INFO. ures: ok, failed or unread.
declare -A U=() UWANT=([ActiveState]=active [SubState]=exited [Result]=success [ExecMainCode]=1 [ExecMainStatus]=0)
ures=unread ubad=
if uwhy=$(unread "$US"); then
	say FAIL unit-result "could not read $US ($uwhy)"
else
	while IFS= read -r line || [ -n "$line" ]; do
		k=${line%%=*}
		case $k in
		LoadState | ActiveState | SubState | Result | ExecMainCode | ExecMainStatus)
			if [ "$k" = "$line" ] || [ -n "${U[$k]+x}" ]; then ubad=${ubad:-"the line '$line'"}; fi
			U[$k]=${line#*=}
			;;
		*) ubad=${ubad:-"the line '$line'"} ;;
		esac
	done <"$cap/$US"
	for k in LoadState ActiveState SubState Result ExecMainCode ExecMainStatus; do
		[ -n "${U[$k]+x}" ] || ubad=${ubad:-"no $k"}
	done
	for k in ExecMainCode ExecMainStatus; do
		[[ ${U[$k]-0} =~ ^[0-9]+$ ]] || ubad=${ubad:-"$k=${U[$k]} is not a decimal"}
	done
	if [ -n "$ubad" ]; then
		say FAIL unit-result "could not read $US (unparseable: $ubad)"
	elif [ "${U[LoadState]}" != loaded ]; then
		say FAIL unit-result "could not read $US (the unit is not loaded: LoadState=${U[LoadState]})"
	else
		diffs=
		for k in ActiveState SubState Result ExecMainCode ExecMainStatus; do
			[ "${U[$k]}" = "${UWANT[$k]}" ] || diffs+=" $k=${U[$k]}"
		done
		if [ -z "$diffs" ]; then
			ures=ok
			say ok unit-result "the unit ran and exited 0 (ActiveState=active SubState=exited Result=success)"
		elif [ "${U[ActiveState]}" = failed ] || [ "${U[Result]}" != success ] || [ "${U[ExecMainStatus]}" != 0 ]; then
			ures=failed
			say FAIL unit-result "the unit failed:$diffs"
		else
			ures=failed
			say FAIL unit-result "the unit did not run to its end:$diffs"
		fi
	fi
fi

# board-record: the board's own record against the host's record of the
# unit's snapshots (the other inputs as captured, reader defaults), exactly.
# No record on the board is a FAIL whatever the unit's result: the unit
# failed or did not run, or it succeeded and left none.
if ! [ -f "$cap/run/hsd-a55/record" ]; then
	if rwhy=$(unread run/hsd-a55/record); then
		say FAIL board-record "could not read run/hsd-a55/record ($rwhy)"
	elif [ "$ures" = ok ]; then
		say FAIL board-record "no record on the board: the unit succeeded but left no record"
	else
		say FAIL board-record "no record on the board: the detector's unit did not succeed (unit-result)"
	fi
else
	usets=() unr='' uabs=''
	for n in kernel-log dmsetup-status case-switch; do
		if uwhy=$(unread "unit/run/hsd-a55/$n"); then
			unr="unit/run/hsd-a55/$n ($uwhy)"
			break
		fi
		[ "${M[unit/run/hsd-a55/$n]}" != absent ] || uabs+=" $n"
		usets+=(--set "$n=unit/run/hsd-a55/$n")
	done
	if [ -n "$unr" ]; then
		say FAIL board-record "could not read $unr"
	else
		detect "$work/record-unit" "${usets[@]}"
		u=$(unreadable_fields "$work/record-unit")
		if [ "${DRC[$work/record-unit]}" -ne 0 ] || [ -n "$u" ]; then
			say FAIL board-record "hsd-a55-detect exited ${DRC[$work/record-unit]} on the unit's snapshots, unreadable:${u:- (none)} (inputs:$(fault_inputs "$work/record-unit.err"))"
		elif cmp -s "$cap/run/hsd-a55/record" "$work/record-unit"; then
			say ok board-record "the board's record equals the host's from the unit's snapshots${uabs:+ (absent on the board:$uabs)}"
		else
			declare -A B=() H=()
			while IFS='=' read -r k v; do B[$k]=$v; done <"$cap/run/hsd-a55/record"
			while IFS='=' read -r k v; do H[$k]=$v; done <"$work/record-unit"
			diffs=
			for k in "${!H[@]}" "${!B[@]}"; do
				if [ "${H[$k]-<none>}" != "${B[$k]-<none>}" ] && [[ " $diffs " != *" $k "* ]]; then diffs+=" $k"; fi
			done
			say FAIL board-record "differs from the host's record at:${diffs:- (line layout)}"
		fi
	fi
fi

if [ "$FAILS" -ne 0 ]; then
	echo "$PROG: $FAILS item(s) FAIL"
	exit 1
fi
echo "$PROG: no item FAIL"
