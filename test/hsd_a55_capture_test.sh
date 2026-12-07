#!/usr/bin/env bash
# scripts/hsd-a55-capture.sh: the board side of the A55 detector capture
# (#283, slice 14 of docs/plans/26.md). No board and no real ssh: a fake ssh on
# PATH runs each remote step against a synthetic board tree built at run time
# (fake dmesg, dmsetup and gpioinfo beside it) and keeps every remote script it
# is fed, so the test can prove each one only reads. A mutant of the capture
# that adds one write step must fail the read-only check.
# The single-quoted strings are remote sh source and patterns, expanded later or never.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd "$ROOT" || exit 1
CAPS=$ROOT/scripts/hsd-a55-capture.sh
T=$TMP_ROOT
NODE=secure-enclave-0
rnd() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }

# --- the fake board: a root tree and the commands that are not files --------
# board <dir>: a good board under <dir>/root, its command answers in <dir>.
board() {
	local b=$1 r=$1/root p='[    0.512345] imx-sm-misc scmi_dev.5: '
	mkdir -p "$r/sys/class/watchdog/watchdog0" "$r/sys/kernel/security" "$r/proc" "$r/run/hsd-a55" \
		"$r/sys/bus/platform/devices/$NODE/ele_stats" "$r/sys/bus/platform/devices/soc-bus" "$b/bin"
	printf '%s\n' "[    0.100000] Booting Linux $(rnd)" "${p}SYS Boot reason: wdog3, origin: 2, errid: -1" >"$b/dmesg"
	printf 'rootfs: 0 2097152 verity V\n' >"$b/dmsetup"
	printf 'gpiochip0 - 2 lines:\n\tline   0:  "case-open"  input\n\tline   1:  unnamed  input\n' >"$b/gpioinfo"
	printf '32\n' >"$r/sys/class/watchdog/watchdog0/bootstatus"
	printf 'none [integrity] confidentiality\n' >"$r/sys/kernel/security/lockdown"
	printf '3\n' >"$r/sys/bus/platform/devices/$NODE/ele_stats/timeout_count"
	printf '1\n' >"$r/sys/bus/platform/devices/$NODE/ele_stats/recovery_count"
	printf '0\n' >"$r/sys/bus/platform/devices/$NODE/ele_stats/circuit_breaker_state"
	printf 'CONFIG_GPIO_SIM=m\n# %s\n' "$(rnd)" | gzip -c >"$r/proc/config.gz"
	printf 'detector.version=2\n' >"$r/run/hsd-a55/record"
	# The board's commands answer from their file, or fail when it is gone.
	local c
	for c in dmesg dmsetup gpioinfo; do
		printf '#!/bin/sh\n[ -f "$FAKE_BOARD/%s" ] || exit 1\ncat "$FAKE_BOARD/%s"\n' "$c" "$c" >"$b/bin/$c"
		chmod +x "$b/bin/$c"
	done
}

# The fake ssh: refuses any remote command in its arguments (the capture
# sends sh -s only), keeps the script it is fed in FAKE_LOG, one line per
# step, and runs it under sh with every absolute path moved into the board's
# root. FAKE_SSH_DOWN makes it fail as ssh does when the host is unreachable.
mkdir -p "$T/sshbin"
cat >"$T/sshbin/ssh" <<'EOF'
#!/usr/bin/env bash
[ -z "${FAKE_SSH_DOWN:-}" ] || exit 255
seen=
for a in "$@"; do
	if [ "$a" = -- ]; then seen=1; continue; fi
done
[ -n "$seen" ] || { echo "fake ssh: no --" >&2; exit 254; }
[ "${*: -2}" = "sh -s" ] || { echo "fake ssh: remote command is not sh -s: $*" >&2; exit 254; }
script=$(cat)
printf '%s\n' "$script" >>"$FAKE_LOG"
r=$FAKE_BOARD/root
script=${script// \// $r/}
out=$(PATH="$FAKE_BOARD/bin:$PATH" sh -c "$script")
rc=$?
[ -z "$out" ] || printf '%s\n' "${out//$r\//\/}"
exit "$rc"
EOF
chmod +x "$T/sshbin/ssh"

# capture <name> <board> [script]: runs the capture into $T/<name>/cap.
capture() {
	local name=$1 b=$2 s=${3:-$CAPS}
	mkdir -p "$T/$name"
	: >"$T/$name/log"
	RC=0
	OUT=$(PATH="$T/sshbin:$PATH" FAKE_BOARD=$b FAKE_LOG=$T/$name/log HSD_A55_TARGET_HOST=root@board.test \
		HSD_A55_CAPTURE=$T/$name/cap bash "$s" 2>&1) || RC=$?
}

# The read-only rule: every remote script is one of these, and none holds a
# redirection, a pipe into a writer or a command that changes the board.
ALLOWED=(
	'dmesg'
	'dmsetup status'
	'cat /sys/class/watchdog/watchdog0/bootstatus'
	'cat /sys/kernel/security/lockdown'
	'ls -1 /sys/bus/platform/devices/'
	'ls -d /sys/bus/platform/devices/*/ele_stats'
	'gpioinfo || cat /sys/kernel/debug/gpio'
	'gzip -dc /proc/config.gz'
	'cat /run/hsd-a55/record'
)
WRITERS='(^|[^a-z])(rm|mv|cp|dd|tee|touch|mkdir|mount|umount|chmod|chown|ln|echo|printf|gpioset|gpioget|systemctl|modprobe|insmod|rmmod|reboot|install|sed|truncate)([^a-z]|$)'
# readonly_log <log>: 0 when every logged step is allowed and none writes.
readonly_log() {
	local line a ok
	while IFS= read -r line; do
		ok=
		for a in "${ALLOWED[@]}"; do [ "$line" = "$a" ] && ok=1; done
		[[ $line =~ ^cat\ /sys/bus/platform/devices/[A-Za-z0-9_.:@-]+/ele_stats/(timeout_count|recovery_count|circuit_breaker_state)$ ]] && ok=1
		if [ -z "$ok" ] || [[ $line == *'>'* ]] || [[ $line =~ $WRITERS ]]; then
			echo "not a read: $line"
			return 1
		fi
	done <"$1"
	return 0
}

# same <capfile> <boardfile>: the captured file equals the board's.
same() { cmp -s "$T/$1" "$2"; }

# --- a good board ------------------------------------------------------------
board "$T/b1"
capture good "$T/b1"
check "capture: a good board exits 0" 0 "wrote the capture"
C=$T/good/cap
R=$T/b1/root
expect "capture: kernel log at the reader's path" cmp -s "$C/run/hsd-a55/kernel-log" "$T/b1/dmesg"
expect "capture: dmsetup status at the reader's path" cmp -s "$C/run/hsd-a55/dmsetup-status" "$T/b1/dmsetup"
expect "capture: watchdog bootstatus at the reader's path" cmp -s "$C/sys/class/watchdog/watchdog0/bootstatus" "$R/sys/class/watchdog/watchdog0/bootstatus"
expect "capture: lockdown at the reader's path" cmp -s "$C/sys/kernel/security/lockdown" "$R/sys/kernel/security/lockdown"
for c in timeout_count recovery_count circuit_breaker_state; do
	expect "capture: $c under the enclave node" cmp -s "$C/sys/bus/platform/devices/$NODE/ele_stats/$c" "$R/sys/bus/platform/devices/$NODE/ele_stats/$c"
done
expect "capture: the platform device names" test "$(<"$C/platform-devices")" = "$(printf '%s\n%s' "$NODE" soc-bus)"
expect "capture: the GPIO line names" cmp -s "$C/gpio-lines" "$T/b1/gpioinfo"
expect "capture: the kernel configuration, decompressed" test "$(gzip -dc "$R/proc/config.gz")" = "$(<"$C/kernel-config")"
expect "capture: the board's record" cmp -s "$C/run/hsd-a55/record" "$R/run/hsd-a55/record"
expect "capture: nothing left out" test ! -s "$C/capture-missing"
expect "capture: no .part file left" test -z "$(find "$C" -name '*.part')"
if readonly_log "$T/good/log" >"$T/good/why"; then
	pass "capture: every remote step only reads"
else
	fail "capture: every remote step only reads" "$(<"$T/good/why")"
fi
expect "capture: every step was sent" test "$(wc -l <"$T/good/log")" -ge 12

# --- failing and missing inputs are recorded, not fatal ----------------------
board "$T/b2"
rm -f "$T/b2/dmesg" "$T/b2/gpioinfo" "$T/b2/root/run/hsd-a55/record" "$T/b2/root/sys/kernel/security/lockdown"
rm -rf "$T/b2/root/sys/bus/platform/devices/$NODE"
capture missing "$T/b2"
check "capture: missing inputs still exit 0" 0 "left out" "wrote the capture"
C=$T/missing/cap
for f in run/hsd-a55/kernel-log run/hsd-a55/record sys/kernel/security/lockdown gpio-lines ele-stats-dirs; do
	expect "capture: missing $f is not written" test ! -e "$C/$f"
	if [[ $(<"$C/capture-missing") == *"$f: "* ]]; then
		pass "capture: missing $f is recorded"
	else
		fail "capture: missing $f is recorded" "$(<"$C/capture-missing")"
	fi
done
expect "capture: the inputs that answered are written" test -s "$C/sys/class/watchdog/watchdog0/bootstatus"
expect "capture: no .part file left after failures" test -z "$(find "$C" -name '*.part')"
expect "capture: missing inputs send no write either" readonly_log "$T/missing/log"

# --- an enclave node name that is not a plain sysfs name is skipped ----------
board "$T/b3"
mkdir -p "$T/b3/root/sys/bus/platform/devices/bad name/ele_stats"
capture oddname "$T/b3"
check "capture: an odd node name does not stop the capture" 0 "wrote the capture"
expect "capture: the odd node is skipped" test ! -e "$T/oddname/cap/sys/bus/platform/devices/bad name"
expect "capture: the odd node is recorded" test -s "$T/oddname/cap/capture-missing"
expect "capture: the odd node reaches no command" readonly_log "$T/oddname/log"

# --- refusals ------------------------------------------------------------------
RC=0
OUT=$(PATH="$T/sshbin:$PATH" HSD_A55_TARGET_HOST="" HSD_A55_CAPTURE=$T/r1 bash "$CAPS" 2>&1) || RC=$?
check "capture: no host is refused" 2 "set HSD_A55_TARGET_HOST"
for h in -oProxyCommand=x 'root@a b'; do
	RC=0
	OUT=$(PATH="$T/sshbin:$PATH" HSD_A55_TARGET_HOST=$h HSD_A55_CAPTURE=$T/r1 bash "$CAPS" 2>&1) || RC=$?
	check "capture: host '$h' is refused" 2 "not an option, no spaces"
done
mkdir -p "$T/full"
printf 'old\n' >"$T/full/x"
RC=0
OUT=$(PATH="$T/sshbin:$PATH" HSD_A55_TARGET_HOST=root@board.test HSD_A55_CAPTURE=$T/full bash "$CAPS" 2>&1) || RC=$?
check "capture: a non-empty capture directory is refused" 2 "is not empty"
RC=0
OUT=$(PATH="$T/sshbin:$PATH" HSD_A55_TARGET_HOST=root@board.test bash "$CAPS" 2>&1) || RC=$?
check "capture: no capture directory is refused" 2 "set HSD_A55_CAPTURE"

# --- an unreachable host ------------------------------------------------------
RC=0
OUT=$(PATH="$T/sshbin:$PATH" FAKE_SSH_DOWN=1 HSD_A55_TARGET_HOST=root@board.test HSD_A55_CAPTURE=$T/down/cap \
	bash "$CAPS" 2>&1) || RC=$?
check "capture: an unreachable host exits 1" 1 "nothing captured"

# --- a mutant that writes on the board must fail the read-only check ----------
text=$(<"$CAPS")
needle='grab kernel-config "gzip -dc /proc/config.gz"'
if [[ $text == *"$needle"* ]]; then
	printf '%s\n' "${text/"$needle"/"$needle"$'\n'"grab x \"touch /run/hsd-a55/x; cat /run/hsd-a55/record\""}" >"$T/mutant.sh"
	capture mutant "$T/b1" "$T/mutant.sh"
	if readonly_log "$T/mutant/log" >/dev/null; then
		fail "capture: a mutant with a write step fails the read-only check" "the write step passed"
	else
		pass "capture: a mutant with a write step fails the read-only check"
	fi
else
	fail "capture: mutant needle in the capture script" "needle not found: $needle"
fi

finish
