#!/usr/bin/env bash
# scripts/hsd-a55-capture-check.sh: the host side of the A55 detector capture
# (#283, slice 14 of docs/plans/26.md). Runs the check on synthetic capture
# directories built at run time: a good capture, a board record that differs,
# an all-absent capture, malformed inputs, an overlong kernel log, two enclave
# nodes, the capture manifest (absent is INFO; a fault, an item missing from
# it, no manifest at all, a captured item without its file and an unknown line
# are FAIL), a board record of a shorter kernel log (ok) and the usage errors. The check builds hsd-a55-detect itself; the test builds
# its own copy only to write a board record equal to the host's. No board.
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
	run/hsd-a55/record)
FIXED=(run/hsd-a55/kernel-log run/hsd-a55/dmsetup-status sys/class/watchdog/watchdog0/bootstatus
	sys/kernel/security/lockdown platform-devices ele-stats-dirs gpio-lines kernel-config run/hsd-a55/record)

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
# good <cap>: what make hsd-a55-capture writes for a good board, with the
# board's record equal to the host's (reader defaults).
good() {
	local c=$1 p='[    0.512345] imx-sm-misc scmi_dev.5: '
	put "$c" run/hsd-a55/kernel-log "[    0.1] Booting Linux\n${p}SYS Boot reason: wdog3, origin: 2, errid: -1\n${p}LM Boot reason: sw, origin: 7, errid: 0\n"
	put "$c" run/hsd-a55/dmsetup-status 'rootfs: 0 2097152 verity V\n'
	put "$c" sys/class/watchdog/watchdog0/bootstatus '32\n'
	put "$c" sys/kernel/security/lockdown 'none [integrity] confidentiality\n'
	put "$c" platform-devices "$NODE\nsoc-bus\n"
	put "$c" ele-stats-dirs "/$DEV/$NODE/ele_stats\n"
	put "$c" "$DEV/$NODE/ele_stats/timeout_count" '3\n'
	put "$c" "$DEV/$NODE/ele_stats/recovery_count" '1\n'
	put "$c" "$DEV/$NODE/ele_stats/circuit_breaker_state" 'closed\n'
	put "$c" gpio-lines 'gpiochip0 - 2 lines:\n\tline   0:  "case-open"  input\n'
	put "$c" kernel-config 'CONFIG_GPIO_SIM=y\n'
	local f
	: >"$c/capture-manifest"
	for f in "${ITEMS[@]}"; do printf 'captured %s\n' "$f" >>"$c/capture-manifest"; done
	"$T/detect" --root "$c" --out "$T/rec.tmp" 2>/dev/null || return 1
	mkdir -p "$c/run/hsd-a55"
	mv "$T/rec.tmp" "$c/run/hsd-a55/record"
}
# judge <cap>: runs the check on <cap>.
judge() { run env HSD_A55_CAPTURE="$1" bash "$CHK"; }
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
	"ok   board-record: the board's record equals the host's"
expect "check: one line per item (12)" test "$(items)" -eq 12

# --- the board's record differs from the host's -------------------------------
cp -R "$T/good" "$T/differs"
rec=$(<"$T/good/run/hsd-a55/record")
put "$T/differs" run/hsd-a55/record "${rec/watchdog.bootstatus=32/watchdog.bootstatus=0}\n"
judge "$T/differs"
check "check: a differing board record fails" 1 "FAIL board-record: differs from the host's record at: watchdog.bootstatus" "1 item(s) FAIL"
put "$T/differs" run/hsd-a55/record "$(<"$T/good/run/hsd-a55/record")\nextra.key=1\n"
judge "$T/differs"
check "check: an extra key in the board record fails" 1 "FAIL board-record: differs from the host's record at: extra.key"

# --- every input absent: every item INFO, no FAIL ----------------------------
mkdir -p "$T/empty"
for f in "${FIXED[@]}"; do printf 'absent %s\n' "$f" >>"$T/empty/capture-manifest"; done
judge "$T/empty"
check "check: an all-absent capture exits 0" 0 "no item FAIL" \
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
	"INFO gpio-sim: no kernel configuration captured" \
	"INFO board-record: no record on the board"
expect "check: an all-absent capture, one line per item (12)" test "$(items)" -eq 12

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
	"FAIL verity-and-lockdown: verity present, lockdown malformed" "4 item(s) FAIL" \
	"INFO board-record: no record on the board"

# --- a kernel log over HSD_KERNEL_LOG_MAX --------------------------------------
cp -R "$T/good" "$T/long"
rm -f "$T/long/run/hsd-a55/record"
mark "$T/long" run/hsd-a55/record absent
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
rm -f "$T/absent1/sys/kernel/security/lockdown" "$T/absent1/run/hsd-a55/record"
mark "$T/absent1" sys/kernel/security/lockdown absent
mark "$T/absent1" run/hsd-a55/record absent
judge "$T/absent1"
check "check: an absent input is INFO, exit 0" 0 "no item FAIL" \
	"INFO capture: absent: sys/kernel/security/lockdown; run/hsd-a55/record" \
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

# --- the board's record saw a shorter kernel log ----------------------------------
# The record was written when the unit ran; the log captured later is longer.
cp -R "$T/good" "$T/grown"
printf '%s\n' "[  100.200000] usb 1-1: new high-speed USB device" "${SMP}LM Shutdown reason: sw, origin: 7, errid: 0" \
	>>"$T/grown/run/hsd-a55/kernel-log"
"$T/detect" --root "$T/grown" --out "$T/grown-host" 2>/dev/null
expect "check: the grown log changes the host's record (precondition)" \
	test "$(<"$T/grown-host")" != "$(<"$T/grown/run/hsd-a55/record")"
judge "$T/grown"
check "check: a board record of a shorter log is ok" 0 "no item FAIL" "ok   board-record:" "sm.lm_shutdown"

cp -R "$T/good" "$T/grownbig"
head -c 262200 /dev/zero | tr '\0' 'a' >>"$T/grownbig/run/hsd-a55/kernel-log"
judge "$T/grownbig"
check "check: a board record of a log under the bound, captured over it, is ok" 1 \
	"FAIL kernel-log-size:" "ok   board-record:"

cp -R "$T/good" "$T/smdiff"
rec=$(<"$T/good/run/hsd-a55/record")
put "$T/smdiff" run/hsd-a55/record "${rec/sm.sys_boot.reason=wdog3/sm.sys_boot.reason=sw}\n"
judge "$T/smdiff"
check "check: a reset reason the log cannot have grown into fails" 1 \
	"FAIL board-record: differs from the host's record at: sm.sys_boot.reason"
cp -R "$T/grown" "$T/grownwd"
rec=$(<"$T/good/run/hsd-a55/record")
put "$T/grownwd" run/hsd-a55/record "${rec/watchdog.bootstatus=32/watchdog.bootstatus=0}\n"
judge "$T/grownwd"
check "check: a grown log does not hide a field that differs" 1 \
	"FAIL board-record: differs from the host's record at: watchdog.bootstatus"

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

finish
