#!/usr/bin/env bash
# scripts/hsd-a55-capture.sh: the board side of the A55 detector capture
# (#283, slice 14 of docs/plans/26.md). No board and no real ssh: a fake ssh on
# PATH runs each remote step against a synthetic board tree built at run time
# (fake dmesg, dmsetup and gpioinfo beside it, and only sh, cat, ls and gzip of
# this host) and keeps every remote script it is fed, so the test can prove
# each one only reads. A mutant of the capture that adds one write step must
# fail the read-only check.
#
# Every item ends in the capture manifest as captured, absent (an explicit
# existence test on the board says the file or tool is not there) or fault
# (ssh exit 255, any other non-zero exit, an I/O error, nothing printed where
# output was due, an answer the capture does not recognise). A fault is never
# absent: the capture exits 1 with one stderr line per fault. A mutant that
# reads a failed command as absent must fail the fault cases. The unit's own
# snapshots (/run/hsd-a55/kernel-log, dmsetup-status, case-switch) are items
# of their own under unit/, each covered captured, absent and as faults (ssh
# 255, a read that exits 1, an empty file), apart from the fresh reads. The
# unit's state (one `systemctl show`, the only systemctl step allowed) is
# captured, and is a fault, never absent, on ssh 255, an exit 1, an exit 3
# with nothing printed, an empty answer, no systemctl, or a unit that is not
# loaded. ele-stats-dirs is absent only on its printed no-group answer: a
# platform directory it cannot read (mode 000, skipped as root), an exit 3
# with nothing printed, or that answer with other output is a fault.
# The single-quoted strings are remote sh source and patterns, expanded later or never.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

cd "$ROOT" || exit 1
CAPS=$ROOT/scripts/hsd-a55-capture.sh
T=$TMP_ROOT
NODE=secure-enclave-0
DEV=sys/bus/platform/devices
rnd() { od -An -N8 -tx1 /dev/urandom | tr -d ' \n'; }

# The items of a good board, as the manifest names them: the unit's own
# snapshots under unit/, apart from the fresh reads.
SNAPS=(kernel-log dmsetup-status case-switch)
UNIT=(unit/run/hsd-a55/kernel-log unit/run/hsd-a55/dmsetup-status unit/run/hsd-a55/case-switch)
FIXED=(run/hsd-a55/kernel-log run/hsd-a55/dmsetup-status sys/class/watchdog/watchdog0/bootstatus
	sys/kernel/security/lockdown platform-devices ele-stats-dirs gpio-lines kernel-config run/hsd-a55/record
	"${UNIT[@]}" unit/hsd-a55-unit-state)
COUNTERS=(timeout_count recovery_count circuit_breaker_state)

# tools: the only commands of this host a fake board runs, besides its own.
mkdir -p "$T/tools"
for t in sh cat ls gzip; do ln -s "$(command -v "$t")" "$T/tools/$t"; done

# --- the fake board: a root tree and the commands that are not files --------
# board <dir>: a good board under <dir>/root, its command answers in <dir>.
board() {
	local b=$1 r=$1/root p='[    0.512345] imx-sm-misc scmi_dev.5: '
	mkdir -p "$r/sys/class/watchdog/watchdog0" "$r/sys/kernel/security" "$r/proc" "$r/run/hsd-a55" \
		"$r/$DEV/$NODE/ele_stats" "$r/$DEV/soc-bus" "$b/bin"
	printf '%s\n' "[    0.100000] Booting Linux $(rnd)" "${p}SYS Boot reason: wdog3, origin: 2, errid: -1" >"$b/dmesg"
	printf 'rootfs: 0 2097152 verity V\n' >"$b/dmsetup"
	printf 'gpiochip0 - 2 lines:\n\tline   0:  "case-open"  input\n\tline   1:  unnamed  input\n' >"$b/gpioinfo"
	printf '32\n' >"$r/sys/class/watchdog/watchdog0/bootstatus"
	printf 'none [integrity] confidentiality\n' >"$r/sys/kernel/security/lockdown"
	printf '3\n' >"$r/$DEV/$NODE/ele_stats/timeout_count"
	printf '1\n' >"$r/$DEV/$NODE/ele_stats/recovery_count"
	printf '0\n' >"$r/$DEV/$NODE/ele_stats/circuit_breaker_state"
	printf 'CONFIG_GPIO_SIM=m\n# %s\n' "$(rnd)" | gzip -c >"$r/proc/config.gz"
	printf 'detector.version=2\n' >"$r/run/hsd-a55/record"
	# The unit's own snapshots, taken when it ran: an earlier log than dmesg's.
	printf '%s\n' "[    0.100000] Booting Linux unit $(rnd)" >"$r/run/hsd-a55/kernel-log"
	printf 'rootfs: 0 2097152 verity V\n' >"$r/run/hsd-a55/dmsetup-status"
	printf '1\n' >"$r/run/hsd-a55/case-switch"
	# The board's commands answer from their file, or fail when it is gone.
	local c
	for c in dmesg dmsetup gpioinfo; do
		printf '#!/bin/sh\n[ -f "$FAKE_BOARD/%s" ] || exit 1\ncat "$FAKE_BOARD/%s"\n' "$c" "$c" >"$b/bin/$c"
		chmod +x "$b/bin/$c"
	done
	# The unit's state, as systemctl show answers for a oneshot unit that ran
	# and stayed (RemainAfterExit). The fake answers show only.
	printf '%s\n' LoadState=loaded ActiveState=active SubState=exited Result=success ExecMainCode=1 \
		ExecMainStatus=0 >"$b/systemctl"
	printf '#!/bin/sh\n[ "$1" = show ] || exit 1\n[ -f "$FAKE_BOARD/systemctl" ] || exit 1\ncat "$FAKE_BOARD/systemctl"\n' \
		>"$b/bin/systemctl"
	chmod +x "$b/bin/systemctl"
}

# The fake ssh: refuses any remote command in its arguments (the capture
# sends sh -s only), keeps the script it is fed in FAKE_LOG, one line per
# step, and runs it under sh with every absolute path moved into the board's
# root and a PATH of the board's commands and the tools only. FAKE_SSH_DOWN
# makes it fail as ssh does when the host is unreachable; FAKE_SSH_FAIL_ON
# makes it fail so on each step whose script holds that text.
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
if [ -n "${FAKE_SSH_FAIL_ON:-}" ] && [[ $script == *"$FAKE_SSH_FAIL_ON"* ]]; then
	echo "ssh: connect to host board.test port 22: Connection reset" >&2
	exit 255
fi
r=$FAKE_BOARD/root
script=${script// \// $r/}
out=$(PATH="$FAKE_BOARD/bin:$FAKE_TOOLS" sh -c "$script")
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
	OUT=$(PATH="$T/sshbin:$PATH" FAKE_BOARD=$b FAKE_TOOLS=$T/tools FAKE_LOG=$T/$name/log \
		HSD_A55_TARGET_HOST=root@board.test HSD_A55_CAPTURE=$T/$name/cap bash "$s" 2>&1) || RC=$?
}

# outcome <cap> <item>: the item's manifest lines ("<outcome>[ <why>]").
outcome() {
	local o f d
	[ -f "$1/capture-manifest" ] || return 0
	while read -r o f d; do
		if [ "$f" = "$2" ]; then printf '%s\n' "$o${d:+ $d}"; fi
	done <"$1/capture-manifest"
}
# is <label> <cap> <item> <want>: the item's manifest outcome is <want>.
is() {
	local got
	got=$(outcome "$2" "$3")
	if [ "$got" = "$4" ]; then pass "$1"; else fail "$1" "$3: want '$4', got '$got'"; fi
}

# The read-only rule: every remote script is one of these, and none holds a
# redirection, a pipe into a writer or a command that changes the board.
ALLOWED=(
	'if p=$(command -v dmesg); then dmesg; else exit 3; fi'
	'if p=$(command -v dmsetup); then dmsetup status; else exit 3; fi'
	'if test -e /sys/class/watchdog/watchdog0/bootstatus; then cat /sys/class/watchdog/watchdog0/bootstatus; else exit 3; fi'
	'if test -e /sys/kernel/security/lockdown; then cat /sys/kernel/security/lockdown; else exit 3; fi'
	'if test -d /sys/bus/platform/devices; then ls -1 /sys/bus/platform/devices/; else exit 3; fi'
	'if test -d /sys/bus/platform/devices && test -r /sys/bus/platform/devices && test -x /sys/bus/platform/devices; then set -- /sys/bus/platform/devices/*/ele_stats; if test -e "$1"; then ls -d "$@"; else ls -d /sys/bus/platform/devices; fi; else exit 1; fi'
	'if p=$(command -v gpioinfo); then gpioinfo; elif test -e /sys/kernel/debug/gpio; then cat /sys/kernel/debug/gpio; else exit 3; fi'
	'if test -e /proc/config.gz; then gzip -dc /proc/config.gz; else exit 3; fi'
	'if test -e /run/hsd-a55/record; then cat /run/hsd-a55/record; else exit 3; fi'
	'if test -e /run/hsd-a55/kernel-log; then cat /run/hsd-a55/kernel-log; else exit 3; fi'
	'if test -e /run/hsd-a55/dmsetup-status; then cat /run/hsd-a55/dmsetup-status; else exit 3; fi'
	'if test -e /run/hsd-a55/case-switch; then cat /run/hsd-a55/case-switch; else exit 3; fi'
)
# The unit's state: the one step that names systemctl, and only to show.
UNIT_STEP='systemctl show -p LoadState -p ActiveState -p SubState -p Result -p ExecMainCode -p ExecMainStatus trusted-imx95-hsd-a55.service'
ALLOWED+=("$UNIT_STEP")
COUNTER_STEP='^if test -e (/sys/bus/platform/devices/[A-Za-z0-9_.:@-]+/ele_stats/(timeout_count|recovery_count|circuit_breaker_state)); then cat ([^ ;]+); else exit 3; fi$'
WRITERS='(^|[^a-z])(rm|mv|cp|dd|tee|touch|mkdir|mount|umount|chmod|chown|ln|echo|printf|gpioset|gpioget|systemctl|modprobe|insmod|rmmod|reboot|install|sed|truncate)([^a-z]|$)'
# readonly_log <log>: 0 when every logged step is allowed and none writes.
readonly_log() {
	local line a ok
	while IFS= read -r line; do
		ok=
		for a in "${ALLOWED[@]}"; do [ "$line" = "$a" ] && ok=1; done
		if [[ $line =~ $COUNTER_STEP ]] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[3]}" ]; then ok=1; fi
		if [ -z "$ok" ] || [[ $line == *'>'* ]] || { [[ $line =~ $WRITERS ]] && [ "$line" != "$UNIT_STEP" ]; }; then
			echo "not a read: $line"
			return 1
		fi
	done <"$1"
	return 0
}

# --- a good board ------------------------------------------------------------
board "$T/b1"
capture good "$T/b1"
check "capture: a good board exits 0" 0 "wrote the capture"
expect "capture: a good board prints no FAIL" test "${OUT/FAIL/}" = "$OUT"
C=$T/good/cap
R=$T/b1/root
expect "capture: kernel log at the reader's path" cmp -s "$C/run/hsd-a55/kernel-log" "$T/b1/dmesg"
expect "capture: dmsetup status at the reader's path" cmp -s "$C/run/hsd-a55/dmsetup-status" "$T/b1/dmsetup"
expect "capture: watchdog bootstatus at the reader's path" cmp -s "$C/sys/class/watchdog/watchdog0/bootstatus" "$R/sys/class/watchdog/watchdog0/bootstatus"
expect "capture: lockdown at the reader's path" cmp -s "$C/sys/kernel/security/lockdown" "$R/sys/kernel/security/lockdown"
for c in "${COUNTERS[@]}"; do
	expect "capture: $c under the enclave node" cmp -s "$C/$DEV/$NODE/ele_stats/$c" "$R/$DEV/$NODE/ele_stats/$c"
	is "capture: $c is captured" "$C" "$DEV/$NODE/ele_stats/$c" captured
done
expect "capture: the platform device names" test "$(<"$C/platform-devices")" = "$(printf '%s\n%s' "$NODE" soc-bus)"
expect "capture: the GPIO line names" cmp -s "$C/gpio-lines" "$T/b1/gpioinfo"
expect "capture: the kernel configuration, decompressed" test "$(gzip -dc "$R/proc/config.gz")" = "$(<"$C/kernel-config")"
expect "capture: the board's record" cmp -s "$C/run/hsd-a55/record" "$R/run/hsd-a55/record"
for n in "${SNAPS[@]}"; do
	expect "capture: the unit's $n snapshot under unit/" cmp -s "$C/unit/run/hsd-a55/$n" "$R/run/hsd-a55/$n"
done
expect "capture: the fresh kernel log keeps its path, apart from the unit's" \
	test "$(<"$C/run/hsd-a55/kernel-log")" != "$(<"$C/unit/run/hsd-a55/kernel-log")"
expect "capture: the case switch is only the unit's snapshot" test ! -e "$C/run/hsd-a55/case-switch"
for f in "${FIXED[@]}"; do
	is "capture: $f is captured" "$C" "$f" captured
done
expect "capture: the unit's state, as systemctl show answered" cmp -s "$C/unit/hsd-a55-unit-state" "$T/b1/systemctl"
expect "capture: the manifest has one line per item" test "$(wc -l <"$C/capture-manifest")" -eq 16
expect "capture: no .part file left" test -z "$(find "$C" -name '*.part')"
if readonly_log "$T/good/log" >"$T/good/why"; then
	pass "capture: every remote step only reads"
else
	fail "capture: every remote step only reads" "$(<"$T/good/why")"
fi
expect "capture: every step was sent" test "$(wc -l <"$T/good/log")" -ge 16
expect "capture: the unit's state is one explicit query" grep -qxF "$UNIT_STEP" "$T/good/log"

# --- absent: the board says the file or the tool is not there ----------------
board "$T/b2"
rm -f "$T/b2/bin/dmesg" "$T/b2/bin/gpioinfo" "$T/b2/bin/dmsetup" "$T/b2/root/run/hsd-a55/record" \
	"$T/b2/root/sys/kernel/security/lockdown"
rm -rf "${T:?}/b2/root/$DEV/$NODE"
for n in "${SNAPS[@]}"; do rm -f "$T/b2/root/run/hsd-a55/$n"; done
capture absent "$T/b2"
check "capture: absent inputs exit 0" 0 "wrote the capture"
expect "capture: absent inputs print no FAIL" test "${OUT/FAIL/}" = "$OUT"
C=$T/absent/cap
for f in run/hsd-a55/kernel-log run/hsd-a55/dmsetup-status run/hsd-a55/record sys/kernel/security/lockdown \
	gpio-lines ele-stats-dirs "${UNIT[@]}"; do
	expect "capture: absent $f is not written" test ! -e "$C/$f"
	is "capture: absent $f is recorded absent" "$C" "$f" absent
done
is "capture: the inputs that are there are captured" "$C" sys/class/watchdog/watchdog0/bootstatus captured
expect "capture: no counter is asked for without an ele_stats group" test -z "$(outcome "$C" "$DEV/$NODE/ele_stats/timeout_count")"
expect "capture: no .part file left after absent inputs" test -z "$(find "$C" -name '*.part')"
expect "capture: absent inputs send no write either" readonly_log "$T/absent/log"

# --- faults: never absent -----------------------------------------------------
# fault_case <label> <name> <item> <status>: the last capture exited 1, named
# the item and its status on stderr, recorded it as a fault, wrote no file for
# it, and still captured the bootstatus (or, for it, the lockdown).
fault_case() {
	local label=$1 c=$T/$2/cap item=$3 st=$4 other=sys/class/watchdog/watchdog0/bootstatus
	[ "$item" != "$other" ] || other=sys/kernel/security/lockdown
	check "capture: $label exits 1" 1 "hsd-a55-capture: FAIL $item: could not read ($st)" "wrote the capture"
	is "capture: $label is recorded as a fault" "$c" "$item" "fault $st"
	expect "capture: $label writes no $item" test ! -e "$c/$item"
	is "capture: $label still captures $other" "$c" "$other" captured
	expect "capture: $label leaves no .part file" test -z "$(find "$c" -name '*.part')"
	expect "capture: $label sends no write" readonly_log "$T/$2/log"
}
fault_cases() {
	# ssh fails (255) on one step only.
	board "$T/f1"
	FAKE_SSH_FAIL_ON=security/lockdown capture f1 "$T/f1" "$1"
	fault_case "ssh 255 on one step" f1 sys/kernel/security/lockdown "ssh exited 255"
	# The command is there and exits 1.
	board "$T/f2"
	rm -f "$T/f2/dmesg"
	capture f2 "$T/f2" "$1"
	fault_case "a dmesg that exits 1" f2 run/hsd-a55/kernel-log "exited 1"
	# I/O errors: a dmsetup and a cat that print one and exit 1.
	board "$T/f3"
	printf '#!/bin/sh\necho "dmsetup: read error: Input/output error" >&2\nexit 1\n' >"$T/f3/bin/dmsetup"
	capture f3 "$T/f3" "$1"
	fault_case "a dmsetup I/O error" f3 run/hsd-a55/dmsetup-status "exited 1"
	board "$T/f4"
	printf '#!/bin/sh\ncase $* in *watchdog0/bootstatus) echo "cat: $*: Input/output error" >&2; exit 1 ;; esac\nexec %s "$@"\n' \
		"$T/tools/cat" >"$T/f4/bin/cat"
	chmod +x "$T/f4/bin/cat"
	capture f4 "$T/f4" "$1"
	fault_case "a sysfs read I/O error" f4 sys/class/watchdog/watchdog0/bootstatus "exited 1"
	# Nothing printed where output was due.
	board "$T/f5"
	: >"$T/f5/dmesg"
	capture f5 "$T/f5" "$1"
	fault_case "an empty dmesg" f5 run/hsd-a55/kernel-log "printed nothing"
	board "$T/f6"
	: >"$T/f6/root/$DEV/$NODE/ele_stats/recovery_count"
	capture f6 "$T/f6" "$1"
	fault_case "an empty counter" f6 "$DEV/$NODE/ele_stats/recovery_count" "printed nothing"
	# Each of the unit's snapshots: ssh 255, a read that exits 1, an empty file.
	local n
	for n in "${SNAPS[@]}"; do
		board "$T/u255-$n"
		FAKE_SSH_FAIL_ON=/run/hsd-a55/$n capture "u255-$n" "$T/u255-$n" "$1"
		fault_case "ssh 255 on the unit's $n" "u255-$n" "unit/run/hsd-a55/$n" "ssh exited 255"
		board "$T/uio-$n"
		printf '#!/bin/sh\ncase $* in *run/hsd-a55/%s) echo "cat: $*: Input/output error" >&2; exit 1 ;; esac\nexec %s "$@"\n' \
			"$n" "$T/tools/cat" >"$T/uio-$n/bin/cat"
		chmod +x "$T/uio-$n/bin/cat"
		capture "uio-$n" "$T/uio-$n" "$1"
		fault_case "a unit $n read that exits 1" "uio-$n" "unit/run/hsd-a55/$n" "exited 1"
		board "$T/uempty-$n"
		: >"$T/uempty-$n/root/run/hsd-a55/$n"
		capture "uempty-$n" "$T/uempty-$n" "$1"
		fault_case "an empty unit $n" "uempty-$n" "unit/run/hsd-a55/$n" "printed nothing"
	done
}
fault_cases "$CAPS"

# --- an unreachable host: every item a fault ----------------------------------
RC=0
OUT=$(PATH="$T/sshbin:$PATH" FAKE_SSH_DOWN=1 HSD_A55_TARGET_HOST=root@board.test HSD_A55_CAPTURE=$T/down/cap \
	bash "$CAPS" 2>&1) || RC=$?
check "capture: an unreachable host exits 1" 1 "nothing captured" \
	"hsd-a55-capture: FAIL run/hsd-a55/kernel-log: could not read (ssh exited 255)"
for f in "${FIXED[@]}"; do
	is "capture: unreachable, $f is a fault" "$T/down/cap" "$f" "fault ssh exited 255"
done

# --- an enclave node name that is not a plain sysfs name is a fault ----------
board "$T/b3"
mkdir -p "$T/b3/root/$DEV/bad name/ele_stats"
capture oddname "$T/b3"
check "capture: an odd node name exits 1" 1 \
	"hsd-a55-capture: FAIL ele-stats-dirs: could not read (an unexpected line)" "wrote the capture"
expect "capture: the odd node is skipped" test ! -e "$T/oddname/cap/$DEV/bad name"
if [[ $(outcome "$T/oddname/cap" ele-stats-dirs) == *"fault an unexpected line"* ]]; then
	pass "capture: the odd node is recorded as a fault"
else
	fail "capture: the odd node is recorded as a fault" "$(outcome "$T/oddname/cap" ele-stats-dirs)"
fi
is "capture: the plain node's counters are still captured" "$T/oddname/cap" "$DEV/$NODE/ele_stats/timeout_count" captured
expect "capture: the odd node reaches no command" readonly_log "$T/oddname/log"

# --- ele-stats-dirs: absent only on the printed no-group answer ---------------
# The step lists the ele_stats groups or, when the platform directory is read
# and holds none, prints that directory alone: the no-group answer, the only
# absent. A platform directory the step cannot read and search, an exit with
# nothing printed, or the no-group answer with other output is a fault.
if [ "$(id -u)" -eq 0 ]; then
	echo "skip capture: a mode-000 platform directory (root reads and searches it whatever its mode)"
else
	board "$T/b4"
	chmod 000 "$T/b4/root/$DEV"
	capture unreadable "$T/b4"
	chmod 755 "$T/b4/root/$DEV"
	check "capture: a mode-000 platform directory exits 1" 1 \
		"hsd-a55-capture: FAIL ele-stats-dirs: could not read (exited 1)" "wrote the capture"
	is "capture: a mode-000 platform directory is an ele-stats-dirs fault, never absent" \
		"$T/unreadable/cap" ele-stats-dirs "fault exited 1"
	expect "capture: a mode-000 platform directory sends no write" readonly_log "$T/unreadable/log"
fi
# Platform paths no uid can search, root included: a regular file (test -d
# fails) and a symlink to itself (ELOOP). Each is a fault, never absent.
for item in notdir:"a regular-file platform path" loop:"a self-looping platform symlink"; do
	board "$T/b-${item%%:*}"
	rm -rf "${T:?}/b-${item%%:*}/root/$DEV"
	if [ "${item%%:*}" = notdir ]; then
		printf 'not a directory\n' >"$T/b-notdir/root/$DEV"
	else
		ln -s devices "$T/b-loop/root/$DEV"
	fi
	label=${item#*:}
	capture "${item%%:*}" "$T/b-${item%%:*}"
	check "capture: $label exits 1" 1 \
		"hsd-a55-capture: FAIL ele-stats-dirs: could not read (exited 1)" "wrote the capture"
	is "capture: $label is an ele-stats-dirs fault, never absent" \
		"$T/${item%%:*}/cap" ele-stats-dirs "fault exited 1"
	expect "capture: $label writes no ele-stats-dirs" test ! -e "$T/${item%%:*}/cap/ele-stats-dirs"
	expect "capture: $label sends no write" readonly_log "$T/${item%%:*}/log"
done
board "$T/b5"
rm -rf "${T:?}/b5/root/$DEV/$NODE/ele_stats"
capture nogroup "$T/b5"
check "capture: a readable platform directory without ele_stats exits 0" 0 "wrote the capture"
is "capture: a readable platform directory without ele_stats is absent" "$T/nogroup/cap" ele-stats-dirs absent
expect "capture: the no-group answer writes no ele-stats-dirs" test ! -e "$T/nogroup/cap/ele-stats-dirs"
expect "capture: the no-group answer is one read-only step" readonly_log "$T/nogroup/log"
# An ls -d that exits 3 and prints nothing: the old exit-only absent answer.
board "$T/b6"
rm -rf "${T:?}/b6/root/$DEV/$NODE/ele_stats"
printf '#!/bin/sh\n[ "$1" = -d ] && exit 3\nexec %s "$@"\n' "$T/tools/ls" >"$T/b6/bin/ls"
chmod +x "$T/b6/bin/ls"
capture exitonly "$T/b6"
check "capture: an exit 3 without the no-group answer exits 1" 1 \
	"hsd-a55-capture: FAIL ele-stats-dirs: could not read (exited 3)"
is "capture: an exit 3 without the no-group answer is a fault, never absent" \
	"$T/exitonly/cap" ele-stats-dirs "fault exited 3"
# An ls -d that adds the no-group answer to the groups it lists.
board "$T/b7"
printf '#!/bin/sh\n%s "$@"; s=$?\n[ "$1" = -d ] && echo %s\nexit $s\n' "$T/tools/ls" "/$DEV" >"$T/b7/bin/ls"
chmod +x "$T/b7/bin/ls"
capture mixed "$T/b7"
check "capture: the no-group answer with other output exits 1" 1 \
	"hsd-a55-capture: FAIL ele-stats-dirs: could not read (the no-group answer with other output)"
is "capture: the no-group answer with other output is a fault" \
	"$T/mixed/cap" ele-stats-dirs "fault the no-group answer with other output"
expect "capture: no counter is asked for after a mixed answer" \
	test -z "$(outcome "$T/mixed/cap" "$DEV/$NODE/ele_stats/timeout_count")"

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

# --- a mutant that writes on the board must fail the read-only check ----------
text=$(<"$CAPS")
needle='grab kernel-config '
if [[ $text == *"$needle"* ]]; then
	printf '%s\n' "${text/"$needle"/"grab x \"touch /run/hsd-a55/x; cat /run/hsd-a55/record\""$'\n'"$needle"}" >"$T/mutant.sh"
	capture mutant "$T/b1" "$T/mutant.sh"
	if readonly_log "$T/mutant/log" >/dev/null; then
		fail "capture: a mutant with a write step fails the read-only check" "the write step passed"
	else
		pass "capture: a mutant with a write step fails the read-only check"
	fi
else
	fail "capture: mutant needle in the capture script" "needle not found: $needle"
fi

# --- a mutant that reads a failed command as absent must fail the fault cases -
needle='[ "$rc" -eq "$ABSENT_RC" ]'
if [[ $text == *"$needle"* ]]; then
	printf '%s\n' "${text/"$needle"/'[ "$rc" -ne 0 ]'}" >"$T/mutant-absent.sh"
	n=$(FAILS=0; fault_cases "$T/mutant-absent.sh" >/dev/null; echo "$FAILS")
	if [ "$n" -gt 0 ]; then
		pass "capture: a mutant reading a failed command as absent fails the fault cases"
	else
		fail "capture: a mutant reading a failed command as absent fails the fault cases" "every case passed"
	fi
else
	fail "capture: absent mutant needle in the capture script" "needle not found: $needle"
fi

# --- the unit's state: one explicit query, never absent ------------------------
# ucase <name> <board-edit> [script]: a good board, edited by <board-edit>
# (eval'd), captured into $T/<name>/cap.
ucase() {
	board "$T/$1"
	eval "$2"
	capture "$1" "$T/$1" "${3:-$CAPS}"
}
U=unit/hsd-a55-unit-state
board "$T/us-255"
FAKE_SSH_FAIL_ON='systemctl show' capture us-255 "$T/us-255"
fault_case "ssh 255 on the unit's state" us-255 "$U" "ssh exited 255"
ucase us-exit1 'rm -f "$T/us-exit1/systemctl"'
fault_case "a unit state query that exits 1" us-exit1 "$U" "exited 1"
ucase us-exit3 'printf "#!/bin/sh\nexit 3\n" >"$T/us-exit3/bin/systemctl"'
fault_case "a unit state query that exits 3, printing nothing" us-exit3 "$U" "exited 3"
ucase us-empty ': >"$T/us-empty/systemctl"'
fault_case "an empty unit state answer" us-empty "$U" "printed nothing"
ucase us-nounit 'printf "%s\n" LoadState=not-found ActiveState=inactive SubState=dead Result=success ExecMainCode=0 ExecMainStatus=0 >"$T/us-nounit/systemctl"'
fault_case "a unit that is not loaded" us-nounit "$U" "the unit is not loaded: LoadState=not-found"
ucase us-noload 'printf "%s\n" ActiveState=active Result=success >"$T/us-noload/systemctl"'
fault_case "a unit state answer without LoadState" us-noload "$U" "the unit is not loaded: LoadState=none"
ucase us-nosystemctl 'rm -f "$T/us-nosystemctl/bin/systemctl"'
fault_case "no systemctl on the board" us-nosystemctl "$U" "exited 127"
# A failed unit is captured as it is: judging it is the check's work.
ucase us-failed 'printf "%s\n" LoadState=loaded ActiveState=failed SubState=failed Result=exit-code ExecMainCode=1 ExecMainStatus=3 >"$T/us-failed/systemctl"'
check "capture: a failed unit's state is captured, exit 0" 0 "wrote the capture"
is "capture: a failed unit's state is recorded captured" "$T/us-failed/cap" "$U" captured
expect "capture: a failed unit's state, as answered" cmp -s "$T/us-failed/cap/$U" "$T/us-failed/systemctl"
# A mutant that drops never-absent reads the exit-3 query as absent.
needle='never-absent loaded'
if [[ $text == *"$needle"* ]]; then
	printf '%s\n' "${text/"$needle"/'"" loaded'}" >"$T/mutant-unit.sh"
	ucase us-mutant 'printf "#!/bin/sh\nexit 3\n" >"$T/us-mutant/bin/systemctl"' "$T/mutant-unit.sh"
	is "capture: a mutant without never-absent records the exit-3 query absent (precondition)" "$T/us-mutant/cap" "$U" absent
else
	fail "capture: never-absent needle in the capture script" "needle not found: $needle"
fi

finish
