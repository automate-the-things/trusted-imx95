#!/usr/bin/env bash
# scripts/hsd-a55-capture-check.sh: the host side of the A55 detector capture
# (#283, slice 14 of docs/plans/26.md). Runs the check on synthetic capture
# directories built at run time: a good capture, a board record that differs,
# an empty capture, malformed inputs, an overlong kernel log, two enclave nodes
# and the usage errors. The check builds hsd-a55-detect itself; the test builds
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
	put "$c" "$DEV/$NODE/ele_stats/circuit_breaker_state" '0\n'
	put "$c" gpio-lines 'gpiochip0 - 2 lines:\n\tline   0:  "case-open"  input\n'
	put "$c" kernel-config 'CONFIG_GPIO_SIM=y\n'
	: >"$c/capture-missing"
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
	"ok   ele-stats-text: timeout_count=3 recovery_count=1 circuit_breaker_state=0" \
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

# --- an empty capture: every item INFO, no FAIL -------------------------------
mkdir -p "$T/empty"
printf '%s\n' "run/hsd-a55/kernel-log: \`dmesg\` exited 255 or printed nothing" >"$T/empty/capture-missing"
judge "$T/empty"
check "check: an empty capture exits 0" 0 "no item FAIL" \
	"INFO capture: left out: run/hsd-a55/kernel-log" \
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
expect "check: an empty capture, one line per item (12)" test "$(items)" -eq 12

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
put "$T/bad" run/hsd-a55/kernel-log 'x: SYS Boot reason: wdog3, origin: two, errid: -1\n'
put "$T/bad" sys/class/watchdog/watchdog0/bootstatus '0x20\n'
put "$T/bad" "$DEV/$NODE/ele_stats/circuit_breaker_state" 'closed\n'
put "$T/bad" sys/kernel/security/lockdown '[none] [integrity]\n'
judge "$T/bad"
check "check: malformed inputs fail" 1 "FAIL reset-reason: malformed: sys_boot" \
	"FAIL watchdog-bootstatus:" "FAIL ele-stats-text: malformed: circuit_breaker_state" \
	"FAIL verity-and-lockdown: verity present, lockdown malformed" "4 item(s) FAIL" \
	"INFO board-record: no record on the board"

# --- a kernel log over HSD_KERNEL_LOG_MAX --------------------------------------
cp -R "$T/good" "$T/long"
rm -f "$T/long/run/hsd-a55/record"
head -c 262145 /dev/zero | tr '\0' 'a' >"$T/long/run/hsd-a55/kernel-log"
judge "$T/long"
check "check: a kernel log over the bound fails" 1 "FAIL kernel-log-size: 262145 bytes, over HSD_KERNEL_LOG_MAX (262144)"
head -c 262144 /dev/zero | tr '\0' 'a' >"$T/long/run/hsd-a55/kernel-log"
judge "$T/long"
check "check: a kernel log at the bound is ok" 0 "ok   kernel-log-size: 262144 of 262144 bytes"

# --- two enclave nodes ------------------------------------------------------------
cp -R "$T/good" "$T/two"
put "$T/two" "$DEV/other-0/ele_stats/timeout_count" '0\n'
judge "$T/two"
check "check: two ele_stats groups fail" 1 "FAIL ele-stats-path: more than one ele_stats group: other-0 $NODE" \
	"INFO ele-stats-text: absent:"

# --- usage and build errors -------------------------------------------------------
run env -u HSD_A55_CAPTURE bash "$CHK"
check "check: no capture is a usage error" 2 "set HSD_A55_CAPTURE"
run env HSD_A55_CAPTURE="$T/none" bash "$CHK"
check "check: a missing capture directory is a usage error" 2 "is not a directory"
run env HSD_A55_CAPTURE="$T/good" CC="$T/no-such-cc" bash "$CHK"
check "check: no compiler is an error" 2 "no C compiler"

finish
