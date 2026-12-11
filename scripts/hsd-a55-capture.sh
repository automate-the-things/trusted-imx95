#!/usr/bin/env bash
# Board side of the A55 detector capture (#283, slice 14 of docs/plans/26.md).
# It reads the detector's inputs from a booted image over ssh into a capture
# directory on this host, each under the reader's relative path, for
# scripts/hsd-a55-capture-check.sh to judge (make hsd-a55-capture-check). See
# "Capturing a board" in a55-detector.md of the row's documents.
#
#   HSD_A55_TARGET_HOST      ssh destination of a booted image, as root
#                            (required, no default; refused when empty, an
#                            option or spaced)
#   HSD_A55_CAPTURE          the capture directory: new, or existing and empty
#   HSD_A55_TARGET_SSH_OPTS  extra ssh options (for example "-i key -p 2222")
#
# Read-only: every remote step is one fixed command that only reads (cat, ls,
# dmesg, dmsetup status, gpioinfo, gzip -dc of /proc/config.gz, systemctl show)
# behind an explicit existence test (`test -e`, `test -d`, `command -v`; none
# for the unit's state, which is never absent), fed to `sh -s`
# on standard input (the image has no bash). Nothing is installed, written,
# mounted, requested or restarted on the board: no GPIO line is requested
# (gpioinfo lists names only), so the case-switch level is read only from
# the unit's own snapshot, a file.
#
# The fresh reads keep the reader's relative paths (run/hsd-a55/kernel-log is
# a dmesg of now, run/hsd-a55/dmsetup-status a dmsetup status of now). The
# snapshots the detector's unit took when it ran are three more items, each
# one `cat` behind `test -e`, under their own subtree:
#   unit/run/hsd-a55/kernel-log      /run/hsd-a55/kernel-log
#   unit/run/hsd-a55/dmsetup-status  /run/hsd-a55/dmsetup-status
#   unit/run/hsd-a55/case-switch     /run/hsd-a55/case-switch
# scripts/hsd-a55-capture-check.sh compares the board's record with the
# host's record of these, so a log that wrapped or grew since the unit ran
# cannot make that compare differ. Absent where the unit did not run, or
# where its collector found the input not there (no case-open line).
#
# The unit's result is one more item, unit/hsd-a55-unit-state: the answer of
#   systemctl show -p LoadState -p ActiveState -p SubState -p Result
#     -p ExecMainCode -p ExecMainStatus trusted-imx95-hsd-a55.service
# (Key=value lines), which scripts/hsd-a55-capture-check.sh judges as
# unit-result. It only queries: no unit is started, stopped or restarted. It
# is never absent: a query that fails (ssh 255, any non-zero exit, 3
# included, nothing printed) or answers LoadState other than loaded is a
# fault, with no file.
#
# Each item is one ssh call and ends as one line of capture-manifest:
#   captured <item>          the file holds the command's output
#   absent <item>            the existence test on the board said the file or
#                            tool is not there (the step exits 3, prints
#                            nothing; ele-stats-dirs prints its no-group
#                            answer instead, below)
#   fault <item> <why>       could not read: ssh exited 255, the command exited
#                            non-zero (an I/O error included), it printed
#                            nothing where output was due, or the answer is not
#                            one of the above
# Absent is never inferred from a failure or an empty answer. A fault writes
# no file and one stderr line "hsd-a55-capture: FAIL <item>: could not read
# (<why>)"; the capture goes on. An item may be listed twice when a captured
# answer holds an unexpected line (ele-stats-dirs): the fault line wins.
# Exit 0 when no item is a fault, 1 when one is (or no step reached the host),
# 2 on a usage error.
set -u

PROG=hsd-a55-capture
DEVICES=/sys/bus/platform/devices
COUNTERS=(timeout_count recovery_count circuit_breaker_state)
# The status of a remote step whose existence test failed. None of the
# commands run here exits 3 (they exit 0, 1, 2, 127 or ssh's 255), and an
# exit 3 with output is a fault all the same.
ABSENT_RC=3

die() {
	echo "$PROG: $*" >&2
	exit 2
}

host=${HSD_A55_TARGET_HOST:-}
case $host in
'' | -* | *[[:space:]]*) die "set HSD_A55_TARGET_HOST to the ssh destination of a booted image (not an option, no spaces)" ;;
esac
cap=${HSD_A55_CAPTURE:-}
[ -n "$cap" ] || die "set HSD_A55_CAPTURE to a new or empty directory"
if [ -e "$cap" ] || [ -L "$cap" ]; then
	if ! [ -d "$cap" ] || [ -L "$cap" ]; then die "HSD_A55_CAPTURE=$cap is not a directory"; fi
	[ -z "$(ls -A "$cap")" ] || die "HSD_A55_CAPTURE=$cap is not empty: a capture is never mixed with an older one"
else
	mkdir -p "$cap" || die "cannot create HSD_A55_CAPTURE=$cap"
fi
sshopts=()
if [ -n "${HSD_A55_TARGET_SSH_OPTS:-}" ]; then read -r -a sshopts <<<"$HSD_A55_TARGET_SSH_OPTS"; fi

# rssh SCRIPT: run SCRIPT in `sh -s` on the target; its output on stdout,
# its status returned (255 when ssh itself fails).
rssh() {
	printf '%s\n' "$1" | ssh -o BatchMode=yes -o ConnectTimeout=15 ${sshopts[@]+"${sshopts[@]}"} -- "$host" sh -s
}

manifest=$cap/capture-manifest
: >"$manifest" || die "cannot write $manifest"
answered=0
faults=0
# note OUTCOME ITEM [WHY]: one manifest line; a fault also goes to stderr.
note() {
	printf '%s %s%s\n' "$1" "$2" "${3:+ $3}" >>"$manifest"
	if [ "$1" = fault ]; then
		echo "$PROG: FAIL $2: could not read ($3)" >&2
		faults=$((faults + 1))
	fi
}
# grab ITEM SCRIPT [never-absent [CHECK]]: ITEM (a path relative to the
# capture) holds SCRIPT's output when it is captured. Returns 0 only then.
# With never-absent (a query with no existence test), an exit 3 is a fault
# like any other. CHECK FILE, when given, judges an answer: it returns
# ABSENT_RC when the answer is the board's printed word that the item is not
# there (absent), or prints why and returns another non-zero status when the
# answer is not one to keep (a fault).
grab() {
	local rc=0 crc=0 why
	if ! mkdir -p "$(dirname "$cap/$1")"; then
		note fault "$1" "cannot create its directory here"
		return 1
	fi
	rssh "$2" >"$cap/$1.part" || rc=$?
	[ "$rc" -eq 255 ] || answered=1
	if [ "$rc" -eq 0 ] && [ -s "$cap/$1.part" ]; then
		if [ -n "${4:-}" ]; then why=$("$4" "$cap/$1.part") || crc=$?; fi
		if [ "$crc" -eq "$ABSENT_RC" ]; then
			rm -f "$cap/$1.part"
			note absent "$1"
			return 1
		elif [ "$crc" -ne 0 ]; then
			: # the answer is not one to keep: a fault, below
		elif mv "$cap/$1.part" "$cap/$1"; then
			note captured "$1"
			return 0
		else
			why="cannot move it into the capture"
		fi
	elif [ "$rc" -eq "$ABSENT_RC" ] && ! [ -s "$cap/$1.part" ] && [ "${3:-}" != never-absent ]; then
		rm -f "$cap/$1.part"
		note absent "$1"
		return 1
	else
		case $rc in
		0) why="printed nothing" ;;
		255) why="ssh exited 255" ;;
		"$ABSENT_RC") if [ -s "$cap/$1.part" ]; then why="exited $ABSENT_RC with output"; else why="exited $ABSENT_RC"; fi ;;
		*) why="exited $rc" ;;
		esac
	fi
	rm -f "$cap/$1.part"
	note fault "$1" "$why"
	return 1
}
# The remote step of a file (test -e, then cat) and of a tool (command -v).
file_step() { printf 'if test -e %s; then cat %s; else exit %s; fi' "$1" "$1" "$ABSENT_RC"; }
# shellcheck disable=SC2016 # remote sh source, expanded on the board
tool_step() { printf 'if p=$(command -v %s); then %s; else exit %s; fi' "$1" "$2" "$ABSENT_RC"; }

# --- the reader's inputs, at the reader's relative paths --------------------
grab run/hsd-a55/kernel-log "$(tool_step dmesg dmesg)"
grab run/hsd-a55/dmsetup-status "$(tool_step dmsetup "dmsetup status")"
grab sys/class/watchdog/watchdog0/bootstatus "$(file_step /sys/class/watchdog/watchdog0/bootstatus)"
grab sys/kernel/security/lockdown "$(file_step /sys/kernel/security/lockdown)"

# --- the enclave node: the names under the platform bus and the counters ----
grab platform-devices "if test -d $DEVICES; then ls -1 $DEVICES/; else exit $ABSENT_RC; fi"
# The counters of every node with an ele_stats group. The step reads only a
# platform directory it can read and search (else it exits 1, a fault: an
# unreadable directory hides its groups, it never shows there are none) and
# lists the groups; when none matches it prints the directory alone, the
# no-group answer. Absent rests on that printed answer alone: an exit with
# nothing printed is a fault (never-absent), and the answer with any other
# line is a fault. A name that is not a plain sysfs name is never put in a
# command or a path; it is a fault of ele-stats-dirs.
# shellcheck disable=SC2016 # remote sh source, expanded on the board
ELE_STEP='if test -d '"$DEVICES"' && test -r '"$DEVICES"' && test -x '"$DEVICES"'; then set -- '"$DEVICES"'/*/ele_stats; if test -e "$1"; then ls -d "$@"; else ls -d '"$DEVICES"'; fi; else exit 1; fi'
# no_group FILE: ABSENT_RC when FILE is the no-group answer alone; a fault
# when that answer comes with any other line.
no_group() {
	local line lines=0 said=0
	while IFS= read -r line || [ -n "$line" ]; do
		lines=$((lines + 1))
		[ "$line" != "$DEVICES" ] || said=1
	done <"$1"
	[ "$said" -eq 1 ] || return 0
	[ "$lines" -ne 1 ] || return "$ABSENT_RC"
	printf 'the no-group answer with other output'
	return 1
}
if grab ele-stats-dirs "$ELE_STEP" never-absent no_group; then
	while IFS= read -r d; do
		node=${d#"$DEVICES/"}
		node=${node%/ele_stats}
		if ! [[ $node =~ ^[A-Za-z0-9_.:@-]+$ ]] || [ "$node" = . ] || [ "$node" = .. ] ||
			[ "$d" != "$DEVICES/$node/ele_stats" ]; then
			note fault ele-stats-dirs "an unexpected line"
			continue
		fi
		for c in "${COUNTERS[@]}"; do
			grab "sys/bus/platform/devices/$node/ele_stats/$c" "$(file_step "$DEVICES/$node/ele_stats/$c")"
		done
	done <"$cap/ele-stats-dirs"
fi

# --- the GPIO line names, the kernel configuration, the board's record ------
# gpioinfo lists the lines without requesting any; debugfs where it is absent.
grab gpio-lines "if p=\$(command -v gpioinfo); then gpioinfo; elif test -e /sys/kernel/debug/gpio; then cat /sys/kernel/debug/gpio; else exit $ABSENT_RC; fi"
grab kernel-config "if test -e /proc/config.gz; then gzip -dc /proc/config.gz; else exit $ABSENT_RC; fi"
# Absent where the detector's unit did not run on this boot.
grab run/hsd-a55/record "$(file_step /run/hsd-a55/record)"

# --- the unit's own snapshots, the inputs its record was written from -------
for n in kernel-log dmsetup-status case-switch; do
	grab "unit/run/hsd-a55/$n" "$(file_step "/run/hsd-a55/$n")"
done

# --- the unit's result, by an explicit query ----------------------------------
# One `systemctl show` of the detector's unit, no existence test: never
# absent. A query that fails (ssh 255, any non-zero exit, 3 included, nothing
# printed) or names a unit that is not loaded is a fault.
UNIT=trusted-imx95-hsd-a55.service
UNIT_STATE=unit/hsd-a55-unit-state
# loaded FILE: the answer names a loaded unit (one LoadState=loaded line).
loaded() {
	local line load=
	while IFS= read -r line; do
		case $line in LoadState=*) load=${line#LoadState=} ;; esac
	done <"$1"
	[ "$load" = loaded ] && return 0
	printf 'the unit is not loaded: LoadState=%s' "${load:-none}"
	return 1
}
grab "$UNIT_STATE" "systemctl show -p LoadState -p ActiveState -p SubState -p Result -p ExecMainCode -p ExecMainStatus $UNIT" \
	never-absent loaded

if [ "$answered" -eq 0 ]; then
	echo "$PROG: no step reached $host; nothing captured" >&2
	exit 1
fi
echo "$PROG: wrote the capture to $cap; judge it with make hsd-a55-capture-check HSD_A55_CAPTURE=$cap"
if [ "$faults" -ne 0 ]; then
	echo "$PROG: $faults item(s) could not be read (the fault lines of $manifest)" >&2
	exit 1
fi
