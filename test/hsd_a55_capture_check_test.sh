#!/usr/bin/env bash
# scripts/hsd-a55-capture-check.sh: the host side of the A55 detector capture
# (#283, slice 14 of docs/plans/26.md). Runs the check on synthetic capture
# directories built at run time: a good capture, a board record that differs,
# an all-absent capture, malformed inputs, an overlong kernel log, two enclave
# nodes, the capture manifest (absent is INFO; a fault, an item missing from
# it, no manifest at all, a captured item without its file and an unknown line
# are FAIL), board-record on the unit's own snapshots (a fresh log grown or
# wrapped since the unit ran and a case-switch level in the unit's snapshot
# only are ok; a field difference, a reset-reason slot included, and a unit
# snapshot that could not be read are FAIL; an absent one reads absent), the
# usage errors and hsd-a55-detect exiting 3 on the unit's snapshots (FAIL).
# The check builds hsd-a55-detect itself; the test builds
# its own copy only to write a board record as the unit writes it. No board.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd "$ROOT" || exit 1
CHK=$ROOT/scripts/hsd-a55-capture-check.sh
SRC=$ROOT/hsm-self-defence/a55
T=$TMP_ROOT
NODE=secure-enclave-0
DEV=sys/bus/platform/devices

if ! command -v cc >/dev/null 2>&1; then
	echo "FAIL hsd_a55_capture_check: no C compiler (cc) on PATH; the check cannot build the detector"
	exit 1
fi
cc -std=c99 -O1 -I"$SRC" -o "$T/detect" "$SRC/detector_main.c" "$SRC/reader.c" "$SRC/detector.c" || exit 1

SMP='[    0.512345] imx-sm-misc scmi_dev.5: '
# The items of a good capture, as its manifest names them.
ITEMS=(run/hsd-a55/kernel-log run/hsd-a55/dmsetup-status sys/class/watchdog/watchdog0/bootstatus
	sys/kernel/security/lockdown platform-devices ele-stats-dirs "$DEV/$NODE/ele_stats/timeout_count"
	"$DEV/$NODE/ele_stats/recovery_count" "$DEV/$NODE/ele_stats/circuit_breaker_state" gpio-lines kernel-config
	run/hsd-a55/record unit/run/hsd-a55/kernel-log unit/run/hsd-a55/dmsetup-status unit/run/hsd-a55/case-switch
	unit/hsd-a55-unit-state)
FIXED=(run/hsd-a55/kernel-log run/hsd-a55/dmsetup-status sys/class/watchdog/watchdog0/bootstatus
	sys/kernel/security/lockdown platform-devices ele-stats-dirs gpio-lines kernel-config run/hsd-a55/record
	unit/run/hsd-a55/kernel-log unit/run/hsd-a55/dmsetup-status unit/run/hsd-a55/case-switch)
US=unit/hsd-a55-unit-state
# ustate <cap> <line>...: the unit's state, as systemctl show answers.
ustate() {
	local c=$1
	shift
	mkdir -p "$c/unit"
	printf '%s\n' "$@" >"$c/$US"
}
# The state of a oneshot unit with RemainAfterExit that ran and exited 0.
UOK=(LoadState=loaded ActiveState=active SubState=exited Result=success ExecMainCode=1 ExecMainStatus=0)
# The --set lines of the inputs the board's unit read from its own snapshots.
USETS=(--set kernel-log=unit/run/hsd-a55/kernel-log --set dmsetup-status=unit/run/hsd-a55/dmsetup-status
	--set case-switch=unit/run/hsd-a55/case-switch)

# mark <cap> <item> [<outcome> [<why>]]: the item's manifest line becomes
# "<outcome> <item> [<why>]"; with no outcome the item is taken out.
mark() {
	local c=$1 item=$2 o f d
	: >"$c/manifest.new"
	while read -r o f d; do
		[ "$f" = "$item" ] || printf '%s %s%s\n' "$o" "$f" "${d:+ $d}" >>"$c/manifest.new"
	done <"$c/capture-manifest"
	if [ "$#" -gt 2 ]; then printf '%s %s%s\n' "$3" "$item" "${4:+ $4}" >>"$c/manifest.new"; fi
	mv "$c/manifest.new" "$c/capture-manifest"
}
# put <cap> <relpath> <text>: one captured file.
put() {
	mkdir -p "$(dirname "$1/$2")"
	printf '%b' "$3" >"$1/$2"
}
# boardrec <cap>: the board's record, as its unit writes it: reader defaults
# but for the kernel log, dmsetup status and case switch, its own snapshots.
boardrec() {
	"$T/detect" --root "$1" "${USETS[@]}" --out "$T/rec.tmp" 2>/dev/null || return 1
	mkdir -p "$1/run/hsd-a55"
	mv "$T/rec.tmp" "$1/run/hsd-a55/record"
}
# good <cap>: what make hsd-a55-capture writes for a good board, with the
# board's record equal to the host's of the unit's snapshots. The case-switch
# level is only in the unit's snapshot, as on a board.
good() {
	local c=$1 p='[    0.512345] imx-sm-misc scmi_dev.5: '
	local log="[    0.1] Booting Linux\n${p}SYS Boot reason: wdog3, origin: 2, errid: -1\n${p}LM Boot reason: sw, origin: 7, errid: 0\n"
	put "$c" run/hsd-a55/kernel-log "$log"
	put "$c" run/hsd-a55/dmsetup-status 'rootfs: 0 2097152 verity V\n'
	put "$c" unit/run/hsd-a55/kernel-log "$log"
	put "$c" unit/run/hsd-a55/dmsetup-status 'rootfs: 0 2097152 verity V\n'
	put "$c" unit/run/hsd-a55/case-switch '1\n'
	put "$c" sys/class/watchdog/watchdog0/bootstatus '32\n'
	put "$c" sys/kernel/security/lockdown 'none [integrity] confidentiality\n'
	put "$c" platform-devices "$NODE\nsoc-bus\n"
	put "$c" ele-stats-dirs "/$DEV/$NODE/ele_stats\n"
	put "$c" "$DEV/$NODE/ele_stats/timeout_count" '3\n'
	put "$c" "$DEV/$NODE/ele_stats/recovery_count" '1\n'
	put "$c" "$DEV/$NODE/ele_stats/circuit_breaker_state" 'closed\n'
	put "$c" gpio-lines 'gpiochip0 - 2 lines:\n\tline   0:  "case-open"  input\n'
	put "$c" kernel-config 'CONFIG_GPIO_SIM=y\n'
	ustate "$c" "${UOK[@]}"
	local f
	: >"$c/capture-manifest"
	for f in "${ITEMS[@]}"; do printf 'captured %s\n' "$f" >>"$c/capture-manifest"; done
	boardrec "$c"
}
# judge <cap>: runs the check on <cap>.
judge() { run env HSD_A55_CAPTURE="$1" bash "$CHK"; }
# as_nobody <cmd...>: (root only) runs the command as uid and gid 65534 with no
# supplementary groups. It never falls back to root: if python3 is missing or
# the drop is refused, the command does not run and the caller's check fails.
as_nobody() {
	python3 -I -c 'import os,sys; os.setgroups([]); os.setgid(65534); os.setuid(65534); os.execvp(sys.argv[1], sys.argv[1:])' "$@"
}
# items: the number of item lines of the last run.
items() {
	local line n=0
	while IFS= read -r line; do
		case $line in 'ok   '* | 'FAIL '* | 'INFO '*) n=$((n + 1)) ;; esac
	done <<<"$OUT"
	echo "$n"
}

# --- a good capture -----------------------------------------------------------
good "$T/good" || exit 1
judge "$T/good"
check "check: a good capture exits 0" 0 "no item FAIL" \
	"ok   capture: every step answered" \
	"ok   reset-reason: sys_boot=wdog3,origin=2,errid=-1 lm_boot=sw,origin=7,errid=0" \
	"ok   reset-reason-grant:" \
	"ok   watchdog-bootstatus: bootstatus=32" \
	"ok   ele-stats-path: $DEV/$NODE/ele_stats" \
	"ok   ele-stats-text: timeout_count=3 recovery_count=1 circuit_breaker_state=closed" \
	"ok   verity-and-lockdown: verity targets=1 corrupted=0, lockdown integrity" \
	"ok   case-switch-line: a GPIO line is named case-open" \
	"ok   set-paths: --set ele-timeout-count=$DEV/$NODE/ele_stats/timeout_count" \
	"ok   kernel-log-size:" \
	"ok   gpio-sim: CONFIG_GPIO_SIM=y" \
	"ok   unit-result: the unit ran and exited 0" \
	"ok   board-record: the board's record equals the host's from the unit's snapshots"
expect "check: one line per item (13)" test "$(items)" -eq 13

# --- the board's record differs from the host's -------------------------------
cp -R "$T/good" "$T/differs"
rec=$(<"$T/good/run/hsd-a55/record")
put "$T/differs" run/hsd-a55/record "${rec/watchdog.bootstatus=32/watchdog.bootstatus=0}\n"
judge "$T/differs"
check "check: a differing board record fails" 1 "FAIL board-record: differs from the host's record at: watchdog.bootstatus" "1 item(s) FAIL"
put "$T/differs" run/hsd-a55/record "$(<"$T/good/run/hsd-a55/record")\nextra.key=1\n"
judge "$T/differs"
check "check: an extra key in the board record fails" 1 "FAIL board-record: differs from the host's record at: extra.key"

# --- every input absent: every item INFO, but no record is a FAIL -------------
# The unit's state is never absent: here it ran and exited 0, and left no
# record, which is a FAIL.
mkdir -p "$T/empty"
for f in "${FIXED[@]}"; do printf 'absent %s\n' "$f" >>"$T/empty/capture-manifest"; done
ustate "$T/empty" "${UOK[@]}"
printf 'captured %s\n' "$US" >>"$T/empty/capture-manifest"
judge "$T/empty"
check "check: an all-absent capture is INFO but for the record, exit 1" 1 "1 item(s) FAIL" \
	"ok   unit-result:" \
	"FAIL board-record: no record on the board: the unit succeeded but left no record" \
	"INFO capture: absent: run/hsd-a55/kernel-log; run/hsd-a55/dmsetup-status;" \
	"INFO reset-reason: no reset-reason line" \
	"INFO reset-reason-grant:" \
	"INFO watchdog-bootstatus:" \
	"INFO ele-stats-path: no ele_stats group" \
	"INFO ele-stats-text: absent: timeout_count recovery_count circuit_breaker_state" \
	"INFO verity-and-lockdown: verity absent, lockdown absent" \
	"INFO case-switch-line: no GPIO line names captured" \
	"INFO set-paths:" \
	"INFO kernel-log-size: no kernel log captured" \
	"INFO gpio-sim: no kernel configuration captured"
expect "check: an all-absent capture, one line per item (13)" test "$(items)" -eq 13
expect "check: no record is never INFO" test "${OUT/INFO board-record/}" = "$OUT"

# --- no case-open line, no gpio-sim --------------------------------------------
cp -R "$T/good" "$T/plain"
put "$T/plain" gpio-lines 'gpiochip0 - 1 lines:\n\tline   0:  "case-opener"  input\n'
put "$T/plain" kernel-config '# CONFIG_GPIO_SIM is not set\n'
judge "$T/plain"
check "check: no case-open line and no gpio-sim are INFO" 0 \
	"INFO case-switch-line: no GPIO line is named case-open" "INFO gpio-sim: CONFIG_GPIO_SIM is not set"

# --- malformed inputs fail their item -------------------------------------------
cp -R "$T/good" "$T/bad"
rm -f "$T/bad/run/hsd-a55/record"
mark "$T/bad" run/hsd-a55/record absent
put "$T/bad" run/hsd-a55/kernel-log 'x: SYS Boot reason: wdog3, origin: two, errid: -1\n'
put "$T/bad" sys/class/watchdog/watchdog0/bootstatus '0x20\n'
put "$T/bad" "$DEV/$NODE/ele_stats/circuit_breaker_state" '0\n'
put "$T/bad" sys/kernel/security/lockdown '[none] [integrity]\n'
judge "$T/bad"
check "check: malformed inputs fail" 1 "FAIL reset-reason: malformed: sys_boot" \
	"FAIL watchdog-bootstatus:" "FAIL ele-stats-text: malformed: circuit_breaker_state" \
	"FAIL verity-and-lockdown: verity present, lockdown malformed" "5 item(s) FAIL" \
	"FAIL board-record: no record on the board: the unit succeeded but left no record"

# --- a kernel log over HSD_KERNEL_LOG_MAX --------------------------------------
cp -R "$T/good" "$T/long"
head -c 262145 /dev/zero | tr '\0' 'a' >"$T/long/run/hsd-a55/kernel-log"
judge "$T/long"
check "check: a kernel log over the bound fails" 1 "FAIL kernel-log-size: 262145 bytes, over HSD_KERNEL_LOG_MAX (262144)"
head -c 262144 /dev/zero | tr '\0' 'a' >"$T/long/run/hsd-a55/kernel-log"
judge "$T/long"
check "check: a kernel log at the bound is ok" 0 "ok   kernel-log-size: 262144 of 262144 bytes"

# --- two enclave nodes ------------------------------------------------------------
cp -R "$T/good" "$T/two"
put "$T/two" ele-stats-dirs "/$DEV/other-0/ele_stats\n/$DEV/$NODE/ele_stats\n"
for c in timeout_count recovery_count circuit_breaker_state; do
	put "$T/two" "$DEV/other-0/ele_stats/$c" '0\n'
	mark "$T/two" "$DEV/other-0/ele_stats/$c" captured
done
judge "$T/two"
check "check: two ele_stats groups fail" 1 "FAIL ele-stats-path: more than one ele_stats group: other-0 $NODE" \
	"INFO ele-stats-text: absent:"

# --- absent is INFO; a fault, a missing manifest entry or no manifest is FAIL --
cp -R "$T/good" "$T/absent1"
rm -f "$T/absent1/sys/kernel/security/lockdown"
mark "$T/absent1" sys/kernel/security/lockdown absent
boardrec "$T/absent1"
judge "$T/absent1"
check "check: an absent input is INFO, exit 0" 0 "no item FAIL" \
	"INFO capture: absent: sys/kernel/security/lockdown" \
	"INFO verity-and-lockdown: verity present, lockdown absent"

cp -R "$T/good" "$T/fault1"
rm -f "$T/fault1/run/hsd-a55/dmsetup-status"
mark "$T/fault1" run/hsd-a55/dmsetup-status fault "exited 1"
judge "$T/fault1"
check "check: a fault is FAIL, exit 1" 1 "FAIL run/hsd-a55/dmsetup-status: could not read (exited 1)" \
	"FAIL capture: could not read: run/hsd-a55/dmsetup-status" \
	"FAIL verity-and-lockdown: could not read run/hsd-a55/dmsetup-status (exited 1)"
expect "check: a fault is never INFO" test "${OUT/INFO verity-and-lockdown/}" = "$OUT"

cp -R "$T/good" "$T/fault2"
rm -f "$T/fault2/run/hsd-a55/kernel-log" "$T/fault2/run/hsd-a55/record"
mark "$T/fault2" run/hsd-a55/kernel-log fault "ssh exited 255"
mark "$T/fault2" run/hsd-a55/record fault "ssh exited 255"
judge "$T/fault2"
check "check: an unread kernel log and record are FAIL" 1 \
	"FAIL run/hsd-a55/kernel-log: could not read (ssh exited 255)" \
	"FAIL reset-reason: could not read run/hsd-a55/kernel-log (ssh exited 255)" \
	"FAIL kernel-log-size: could not read run/hsd-a55/kernel-log (ssh exited 255)" \
	"FAIL board-record: could not read run/hsd-a55/record (ssh exited 255)"

cp -R "$T/good" "$T/unlisted"
mark "$T/unlisted" sys/class/watchdog/watchdog0/bootstatus
judge "$T/unlisted"
check "check: an item missing from the manifest is FAIL" 1 \
	"FAIL sys/class/watchdog/watchdog0/bootstatus: could not read (not in the manifest)"
rm -f "$T/unlisted/sys/class/watchdog/watchdog0/bootstatus"
judge "$T/unlisted"
check "check: an unlisted, unwritten item is FAIL, never INFO" 1 \
	"FAIL watchdog-bootstatus: could not read sys/class/watchdog/watchdog0/bootstatus (not in the manifest)"

cp -R "$T/good" "$T/nomanifest"
rm -f "$T/nomanifest/capture-manifest"
judge "$T/nomanifest"
check "check: no manifest is FAIL" 1 "FAIL run/hsd-a55/kernel-log: could not read (not in the manifest)" \
	"FAIL run/hsd-a55/record: could not read (not in the manifest)"

cp -R "$T/good" "$T/nofile"
rm -f "$T/nofile/kernel-config"
judge "$T/nofile"
check "check: an item recorded captured without its file is FAIL" 1 \
	"FAIL kernel-config: could not read (recorded captured, no file)" \
	"FAIL gpio-sim: could not read kernel-config (recorded captured, no file)"

cp -R "$T/good" "$T/oddline"
printf 'fault ele-stats-dirs an unexpected line\nmaybe gpio-lines\n' >>"$T/oddline/capture-manifest"
judge "$T/oddline"
check "check: a fault line wins over captured; an unknown line is FAIL" 1 \
	"FAIL ele-stats-dirs: could not read (an unexpected line)" \
	"FAIL capture-manifest: a line that is not captured, absent or fault"

# --- board-record reads the unit's own snapshots --------------------------------
# The record was written when the unit ran, from its snapshots; the fresh log
# captured later may have grown or wrapped. The old check compared the board's
# record with the host's record of the fresh capture: the preconditions show
# that record differs, so each of these was a false FAIL there.
# grownrec <cap>: the host's record of the fresh capture (the old compare).
grownrec() { "$T/detect" --root "$1" --out "$T/fresh-host" 2>/dev/null; }
cp -R "$T/good" "$T/grown"
printf '%s\n' "[  100.200000] usb 1-1: new high-speed USB device" "${SMP}LM Shutdown reason: sw, origin: 7, errid: 0" \
	>>"$T/grown/run/hsd-a55/kernel-log"
grownrec "$T/grown"
expect "check: the grown log changes the host's record of the fresh capture (precondition)" \
	test "$(<"$T/fresh-host")" != "$(<"$T/grown/run/hsd-a55/record")"
judge "$T/grown"
check "check: a fresh log grown since the unit ran is ok" 0 "no item FAIL" \
	"ok   board-record: the board's record equals the host's from the unit's snapshots"

# A wrapped fresh log: the early lines, with the SYS Boot reason, are gone.
cp -R "$T/good" "$T/wrapped"
put "$T/wrapped" run/hsd-a55/kernel-log "${SMP}LM Boot reason: sw, origin: 7, errid: 0\n[  900.1] later\n"
grownrec "$T/wrapped"
fresh=$(<"$T/fresh-host")
expect "check: the wrapped log loses sys_boot from the host's record of the fresh capture (precondition)" \
	test "${fresh/sm.sys_boot.state=present/}" = "$fresh"
judge "$T/wrapped"
check "check: a wrapped fresh log with the unit's log intact is ok (the old false FAIL)" 0 "no item FAIL" \
	"ok   board-record: the board's record equals the host's from the unit's snapshots"

# The case-switch level is only in the unit's snapshot.
rec=$(<"$T/good/run/hsd-a55/record")
expect "check: the board's record holds the unit's case-switch level (precondition)" \
	test "${rec/case_switch.level=1/}" != "$rec"
grownrec "$T/good"
fresh=$(<"$T/fresh-host")
expect "check: the host's record of the fresh capture has no case-switch level (precondition)" \
	test "${fresh/case_switch.state=absent/}" != "$fresh"
judge "$T/good"
check "check: a case-switch level in the unit's snapshot only is ok" 0 "ok   board-record:"

cp -R "$T/good" "$T/grownbig"
head -c 262200 /dev/zero | tr '\0' 'a' >>"$T/grownbig/run/hsd-a55/kernel-log"
judge "$T/grownbig"
check "check: a board record of a log under the bound, captured over it, is ok" 1 \
	"FAIL kernel-log-size:" "ok   board-record:"

# A real difference is a FAIL; no reset-reason slot is excused any more.
cp -R "$T/good" "$T/smdiff"
put "$T/smdiff" run/hsd-a55/record "${rec/sm.sys_boot.reason=wdog3/sm.sys_boot.reason=sw}\n"
judge "$T/smdiff"
check "check: a reset reason that differs fails" 1 \
	"FAIL board-record: differs from the host's record at: sm.sys_boot.reason"
cp -R "$T/good" "$T/slotgrown"
printf '%s\n' "${SMP}LM Shutdown reason: sw, origin: 7, errid: 0" >>"$T/slotgrown/unit/run/hsd-a55/kernel-log"
judge "$T/slotgrown"
check "check: a slot absent from the board's record but in the unit's log fails" 1 \
	"FAIL board-record: differs from the host's record at:" "sm.lm_shutdown.state"
cp -R "$T/grown" "$T/grownwd"
put "$T/grownwd" run/hsd-a55/record "${rec/watchdog.bootstatus=32/watchdog.bootstatus=0}\n"
judge "$T/grownwd"
check "check: a grown fresh log does not hide a field that differs" 1 \
	"FAIL board-record: differs from the host's record at: watchdog.bootstatus"
cp -R "$T/good" "$T/unitdiff"
put "$T/unitdiff" unit/run/hsd-a55/dmsetup-status 'rootfs: 0 2097152 verity C\n'
judge "$T/unitdiff"
check "check: a unit snapshot the board's record does not match fails" 1 \
	"FAIL board-record: differs from the host's record at: verity.corrupted"

# A snapshot the board said is absent reads absent, as the board's detector
# read it (no case-open line: the collector leaves no case-switch file).
cp -R "$T/good" "$T/noswitch"
rm -f "$T/noswitch/unit/run/hsd-a55/case-switch"
mark "$T/noswitch" unit/run/hsd-a55/case-switch absent
boardrec "$T/noswitch"
judge "$T/noswitch"
check "check: an absent unit case-switch is compared as absent" 0 "no item FAIL" \
	"ok   board-record: the board's record equals the host's from the unit's snapshots (absent on the board: case-switch)"
put "$T/noswitch" run/hsd-a55/record "$rec\n"
judge "$T/noswitch"
check "check: a board record with a level the absent snapshot cannot give fails" 1 \
	"FAIL board-record: differs from the host's record at:" "case_switch.level"

# A unit snapshot that could not be read: FAIL, never INFO or ok.
for n in kernel-log dmsetup-status case-switch; do
	cp -R "$T/good" "$T/ufault-$n"
	rm -f "$T/ufault-$n/unit/run/hsd-a55/$n"
	mark "$T/ufault-$n" "unit/run/hsd-a55/$n" fault "ssh exited 255"
	judge "$T/ufault-$n"
	check "check: a faulted unit $n fails board-record" 1 \
		"FAIL unit/run/hsd-a55/$n: could not read (ssh exited 255)" \
		"FAIL board-record: could not read unit/run/hsd-a55/$n (ssh exited 255)"
	expect "check: a faulted unit $n is never ok or INFO for board-record" \
		test "${OUT/ok   board-record/}${OUT/INFO board-record/}" = "$OUT$OUT"
done
cp -R "$T/good" "$T/umissing"
mark "$T/umissing" unit/run/hsd-a55/case-switch
judge "$T/umissing"
check "check: a unit snapshot missing from the manifest fails board-record" 1 \
	"FAIL board-record: could not read unit/run/hsd-a55/case-switch (not in the manifest)"
cp -R "$T/good" "$T/unofile"
rm -f "$T/unofile/unit/run/hsd-a55/kernel-log"
judge "$T/unofile"
check "check: a unit snapshot recorded captured without its file fails board-record" 1 \
	"FAIL board-record: could not read unit/run/hsd-a55/kernel-log (recorded captured, no file)"

# --- a reader fault is never absent ------------------------------------------------
# The board's detector could not read an input: its record says unreadable.
cp -R "$T/good" "$T/boardfault"
rec=$(<"$T/good/run/hsd-a55/record")
rec=${rec/watchdog.state=present/watchdog.state=unreadable}
put "$T/boardfault" run/hsd-a55/record "${rec/$'\n'watchdog.bootstatus=32/}\n"
expect "check: the board fault record has no watchdog value (precondition)" \
	test "$(<"$T/boardfault/run/hsd-a55/record")" = "${rec/$'\n'watchdog.bootstatus=32/}"
expect "check: the good record has a watchdog value (precondition)" \
	test "$rec" != "${rec/$'\n'watchdog.bootstatus=32/}"
judge "$T/boardfault"
check "check: an unreadable field in the board's record fails" 1 \
	"FAIL board-read: the board's detector could not read: watchdog"

# The host's reader cannot read an input of the capture (a symlink): exit 3.
cp -R "$T/good" "$T/hostfault"
mv "$T/hostfault/sys/kernel/security/lockdown" "$T/hostfault/sys/kernel/security/lockdown.real"
ln -s lockdown.real "$T/hostfault/sys/kernel/security/lockdown"
judge "$T/hostfault"
check "check: a capture input the host cannot read fails" 1 \
	"FAIL host-read: hsd-a55-detect exited 3 on the capture, unreadable: lockdown (inputs: lockdown=symlink)"

# --- usage and build errors -------------------------------------------------------
run env -u HSD_A55_CAPTURE bash "$CHK"
check "check: no capture is a usage error" 2 "set HSD_A55_CAPTURE"
run env HSD_A55_CAPTURE="$T/none" bash "$CHK"
check "check: a missing capture directory is a usage error" 2 "is not a directory"
run env HSD_A55_CAPTURE="$T/good" CC="$T/no-such-cc" bash "$CHK"
check "check: no compiler is an error" 2 "no C compiler"

# --- unit-result: a failed detector unit is a FAIL, never "INFO no record" ----
# Each case asserts the exit status and the line. ucap <name> <line>...: a
# good capture whose unit state is <line>... (none: the good state).
ucap() {
	local n=$1
	shift
	cp -R "$T/good" "$T/$n"
	[ "$#" -eq 0 ] || ustate "$T/$n" "$@"
}
UFAILED=(LoadState=loaded ActiveState=failed SubState=failed Result=exit-code ExecMainCode=1 ExecMainStatus=3)
# A unit that ran and exited 0, with its record: ok, exit 0.
ucap ur-ok
judge "$T/ur-ok"
check "unit-result: a unit that succeeded, with a record, exits 0" 0 "no item FAIL" \
	"ok   unit-result: the unit ran and exited 0 (ActiveState=active SubState=exited Result=success)" \
	"ok   board-record: the board's record equals the host's from the unit's snapshots"
# The unit failed (Result=exit-code, ExecMainStatus=3), its record still there.
ucap ur-failed "${UFAILED[@]}"
judge "$T/ur-failed"
check "unit-result: a failed unit exits 1" 1 "1 item(s) FAIL" \
	"FAIL unit-result: the unit failed: ActiveState=failed SubState=failed Result=exit-code ExecMainStatus=3"
# The unit failed and left no record: both FAIL, never INFO.
ucap ur-failed-norec "${UFAILED[@]}"
rm -f "$T/ur-failed-norec/run/hsd-a55/record"
mark "$T/ur-failed-norec" run/hsd-a55/record absent
judge "$T/ur-failed-norec"
check "unit-result: a failed unit with no record exits 1" 1 "2 item(s) FAIL" \
	"FAIL unit-result: the unit failed: ActiveState=failed SubState=failed Result=exit-code ExecMainStatus=3" \
	"FAIL board-record: no record on the board: the detector's unit did not succeed (unit-result)"
expect "unit-result: a failed unit with no record is never INFO" test "${OUT/INFO board-record/}" = "$OUT"
# A unit killed by a signal: Result=signal, ExecMainCode=2 (killed).
ucap ur-signal LoadState=loaded ActiveState=failed SubState=failed Result=signal ExecMainCode=2 ExecMainStatus=9
judge "$T/ur-signal"
check "unit-result: a unit killed by a signal exits 1" 1 \
	"FAIL unit-result: the unit failed: ActiveState=failed SubState=failed Result=signal ExecMainCode=2 ExecMainStatus=9"
# A unit that exited non-zero but reports success elsewhere is still failed.
ucap ur-status LoadState=loaded ActiveState=active SubState=exited Result=success ExecMainCode=1 ExecMainStatus=1
judge "$T/ur-status"
check "unit-result: a non-zero ExecMainStatus exits 1" 1 "FAIL unit-result: the unit failed: ExecMainStatus=1"
# A unit that did not run (inactive, dead) and left no record.
ucap ur-norun LoadState=loaded ActiveState=inactive SubState=dead Result=success ExecMainCode=0 ExecMainStatus=0
rm -f "$T/ur-norun/run/hsd-a55/record"
mark "$T/ur-norun" run/hsd-a55/record absent
judge "$T/ur-norun"
check "unit-result: a unit that did not run exits 1" 1 "2 item(s) FAIL" \
	"FAIL unit-result: the unit did not run to its end: ActiveState=inactive SubState=dead ExecMainCode=0" \
	"FAIL board-record: no record on the board: the detector's unit did not succeed (unit-result)"
# The unit succeeded but left no record.
ucap ur-ok-norec
rm -f "$T/ur-ok-norec/run/hsd-a55/record"
mark "$T/ur-ok-norec" run/hsd-a55/record absent
judge "$T/ur-ok-norec"
check "unit-result: a unit that succeeded but left no record exits 1" 1 "1 item(s) FAIL" \
	"ok   unit-result:" "FAIL board-record: no record on the board: the unit succeeded but left no record"
# The unit state query faulted: could not read, never INFO.
ucap ur-fault
rm -f "$T/ur-fault/$US"
mark "$T/ur-fault" "$US" fault "ssh exited 255"
judge "$T/ur-fault"
check "unit-result: a faulted unit state query exits 1" 1 \
	"FAIL $US: could not read (ssh exited 255)" \
	"FAIL unit-result: could not read $US (ssh exited 255)"
expect "unit-result: a faulted query is never INFO or ok" \
	test "${OUT/INFO unit-result/}${OUT/ok   unit-result/}" = "$OUT$OUT"
# The unit state item missing from the manifest.
ucap ur-missing
mark "$T/ur-missing" "$US"
judge "$T/ur-missing"
check "unit-result: a unit state missing from the manifest exits 1" 1 \
	"FAIL unit-result: could not read $US (not in the manifest)"
# Recorded absent: the query is never absent.
ucap ur-absent
rm -f "$T/ur-absent/$US"
mark "$T/ur-absent" "$US" absent
judge "$T/ur-absent"
check "unit-result: a unit state recorded absent exits 1" 1 \
	"FAIL $US: could not read (recorded absent, but the query is never absent)" \
	"FAIL unit-result: could not read $US (recorded absent, but the query is never absent)"
# Recorded captured, no file.
ucap ur-nofile
rm -f "$T/ur-nofile/$US"
judge "$T/ur-nofile"
check "unit-result: a unit state captured without its file exits 1" 1 \
	"FAIL unit-result: could not read $US (recorded captured, no file)"
# A unit that is not loaded.
ucap ur-notfound LoadState=not-found ActiveState=inactive SubState=dead Result=success ExecMainCode=0 ExecMainStatus=0
judge "$T/ur-notfound"
check "unit-result: a unit that is not loaded exits 1" 1 \
	"FAIL unit-result: could not read $US (the unit is not loaded: LoadState=not-found)"
# Unparseable: a field missing, an unknown line, a repeated field, a value
# that is not a decimal.
ucap ur-nofield LoadState=loaded ActiveState=active SubState=exited Result=success ExecMainCode=1
judge "$T/ur-nofield"
check "unit-result: a missing field exits 1" 1 "FAIL unit-result: could not read $US (unparseable: no ExecMainStatus)"
ucap ur-oddline "${UOK[@]}" "Hello there"
judge "$T/ur-oddline"
check "unit-result: an unknown line exits 1" 1 \
	"FAIL unit-result: could not read $US (unparseable: the line 'Hello there')"
ucap ur-twice "${UOK[@]}" Result=exit-code
judge "$T/ur-twice"
check "unit-result: a repeated field exits 1" 1 \
	"FAIL unit-result: could not read $US (unparseable: the line 'Result=exit-code')"
ucap ur-nodec LoadState=loaded ActiveState=active SubState=exited Result=success ExecMainCode=1 ExecMainStatus=x
judge "$T/ur-nodec"
check "unit-result: a status that is not a decimal exits 1" 1 \
	"FAIL unit-result: could not read $US (unparseable: ExecMainStatus=x is not a decimal)"

# --- board-record: the detector exits 3 on the unit's snapshots -----------------
# A host fault, not the board's: a unit snapshot captured as a regular file
# (so the manifest and the file agree) that the host's reader cannot open
# (mode 000), so hsd-a55-detect exits 3 on the unit's snapshots. root opens
# a mode-000 file anyway, so as root the check runs as uid 65534 (as_nobody)
# over a copy that uid can search and read, and sees the same EACCES.
cp -R "$T/good" "$T/udetect3"
if [ "$(id -u)" -eq 0 ]; then
	chmod o+x "$T"
	chmod -R o+rX "$T/udetect3"
fi
chmod 000 "$T/udetect3/unit/run/hsd-a55/case-switch"
expect "check: the unit case-switch is a captured regular file (precondition)" \
	test -f "$T/udetect3/unit/run/hsd-a55/case-switch"
if [ "$(id -u)" -eq 0 ]; then
	run as_nobody env HSD_A55_CAPTURE="$T/udetect3" bash "$CHK"
else
	judge "$T/udetect3"
fi
check "check: detector exit 3 on the unit's snapshots fails board-record" 1 \
	"FAIL board-record: hsd-a55-detect exited 3 on the unit's snapshots, unreadable: case_switch (inputs: case-switch=unreadable)"
expect "check: detector exit 3 on the unit's snapshots is never ok board-record" \
	test "${OUT/ok   board-record/}" = "$OUT"
chmod 600 "$T/udetect3/unit/run/hsd-a55/case-switch"

finish
