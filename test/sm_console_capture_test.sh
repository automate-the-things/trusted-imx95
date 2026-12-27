#!/usr/bin/env bash
# test/sm_console_capture_test.sh: scripts/sm-console-capture.sh and its make
# target on two pseudo-terminals: the bytes recorded, that none is sent, the
# status words and every refusal. No serial port is opened.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T=$TMP_ROOT
CAPS=$ROOT/scripts/sm-console-capture.sh
REAL_STTY=$(command -v stty)
REAL_CAT=$(command -v cat)
VARS=(SM_CONSOLE_DEV SM_AP_CONSOLE_DEV SM_CONSOLE_BAUD SM_AP_CONSOLE_BAUD
	SM_CONSOLE_SECONDS SM_CONSOLE_STEP SM_CONSOLE_ROUTE SM_CONSOLE_CAPTURE)
unset "${VARS[@]}"

# same_tree <name>: the work tree is as it was before the first case.
tree() { git -C "$ROOT" status --porcelain; }
if ! BEFORE=$(tree); then
	fail "git status of the work tree"
	finish
fi
same_tree() {
	local now
	if now=$(tree) && [ "$now" = "$BEFORE" ]; then pass "$1: no new file in the work tree"; else
		fail "$1: no new file in the work tree" "$now"
	fi
}

# --- two pseudo-terminals -----------------------------------------------------

# The first starts with echo on, the second with echo off. Each gets its payload
# once the capture has made it raw with echo off. A third argument names the log
# of the first: when it holds the payload, the first is closed. "stop" on
# standard input prints what the other ends received, and the line settings.
cat >"$T/ptys.py" <<'EOF'
import os, select, sys, termios, time
paths = sys.argv[1:3]
close_log = sys.argv[3] if len(sys.argv) > 3 else ""
names = ("sm", "ap")
pairs = [os.openpty(), os.openpty()]
t = termios.tcgetattr(pairs[1][1])
t[3] &= ~termios.ECHO
termios.tcsetattr(pairs[1][1], termios.TCSANOW, t)
print(*(os.ttyname(slave) for _, slave in pairs), flush=True)
data = [open(p, "rb").read() for p in paths]
got = [b"", b""]
sent = [False, False]
is_open = [True, True]
deadline = time.monotonic() + 60
stop = False
while time.monotonic() < deadline:
    masters = [pairs[i][0] for i in (0, 1) if is_open[i]]
    ready = select.select(masters + ([] if stop else [0]), [], [], 0.1 if stop else 0.01)[0]
    if stop and not ready:
        break
    if 0 in ready:
        os.read(0, 64)
        stop = True
    for i in (0, 1):
        if is_open[i] and pairs[i][0] in ready:
            got[i] += os.read(pairs[i][0], 4096)
        if not sent[i]:
            lflag = termios.tcgetattr(pairs[i][1])[3]
            if not lflag & (termios.ECHO | termios.ICANON):
                os.write(pairs[i][0], data[i])
                sent[i] = True
    if close_log and is_open[0] and sent[0]:
        if os.path.exists(close_log) and os.path.getsize(close_log) == len(data[0]):
            os.close(pairs[0][0])
            os.close(pairs[0][1])
            is_open[0] = False
for i in (0, 1):
    line = "%s sent=%s received=[%s]" % (names[i], sent[i], got[i].hex())
    if is_open[i]:
        t = termios.tcgetattr(pairs[i][1])
        rate = {termios.B57600: "57600", termios.B115200: "115200"}.get(t[5], "other")
        flow = bool(t[0] & (termios.IXON | termios.IXOFF) or t[2] & termios.CRTSCTS)
        line += " baud=%s flow=%s" % (rate, flow)
    print(line, flush=True)
EOF

# Every byte value is in the first payload: NUL, XON, XOFF, line ends, 0x80 to 0xff.
python3 -I -c '
import sys
open(sys.argv[1], "wb").write(bytes(range(256)) * 4)
open(sys.argv[2], "wb").write(b"A55\x00\xff\x80\r\n\x11\x13" + bytes(range(255, -1, -1)))
' "$T/sm.bin" "$T/ap.bin" || fail "the payloads are written"

# ptys_open [log]: start the helper; SM and AP name the devices.
ptys_open() {
	coproc PTYS { exec python3 -I "$T/ptys.py" "$T/sm.bin" "$T/ap.bin" "$@"; }
	PTYS_JOB=$PTYS_PID
	exec 7<&"${PTYS[0]}" 8>&"${PTYS[1]}"
	SM=
	AP=
	if ! read -r -t 30 SM AP <&7 || ! [ -c "$SM" ] || ! [ -c "$AP" ]; then
		fail "two pseudo-terminals are opened"
		finish
	fi
}

# ptys_close: SM_END and AP_END hold the helper's result lines.
ptys_close() {
	SM_END=
	AP_END=
	echo stop >&8
	read -r -t 30 SM_END <&7
	read -r -t 30 AP_END <&7
	exec 7<&- 8>&-
	wait "$PTYS_JOB" 2>/dev/null
}

# inputs <directory> <seconds>: IN holds a complete set of inputs.
inputs() {
	IN=(SM_CONSOLE_DEV="$SM" SM_AP_CONSOLE_DEV="$AP" SM_CONSOLE_SECONDS="$2" SM_CONSOLE_STEP=b1
		SM_CONSOLE_ROUTE=ram SM_CONSOLE_CAPTURE="$1")
}

# holds <file> <line>...: the file has each line.
holds() {
	local file=$1 line
	shift
	for line in "$@"; do grep -qxF -- "$line" "$file" || return 1; done
}
last_is_end() { [[ $(tail -n 1 "$1") =~ ^end=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; }
no_end() { ! grep -q '^end=' "$1"; }
# runs <pid>: the process exists and has not ended. An ended process that its
# parent has not reaped keeps its PID, in state Z or X.
runs() {
	local stat
	if ! stat=$(cat "/proc/$1/stat" 2>/dev/null); then
		kill -0 "$1" 2>/dev/null
		return
	fi
	stat=${stat##*)}
	[[ $stat != " "[ZX]" "* ]]
}

# --- the bytes are recorded and none is sent ----------------------------------

ptys_open
inputs "$T/good/new" 2
run env "${IN[@]}" SM_CONSOLE_BAUD=57600 SM_AP_CONSOLE_BAUD= bash "$CAPS"
ptys_close
check "both consoles are recorded" 0 "sm ok, ap ok"
expect "the System Manager log is byte for byte" cmp "$T/sm.bin" "$T/good/new/sm-console.log"
expect "the Cortex-A55 log is byte for byte" cmp "$T/ap.bin" "$T/good/new/ap-console.log"
expect "nothing is sent, echo on before; rate and flow control are set ($SM_END)" \
	[ "$SM_END" = "sm sent=True received=[] baud=57600 flow=False" ]
expect "nothing is sent, echo off before; an empty rate is the default ($AP_END)" \
	[ "$AP_END" = "ap sent=True received=[] baud=115200 flow=False" ]
expect "capture.txt holds the inputs and statuses" holds "$T/good/new/capture.txt" step=b1 route=ram "sm=$SM" "ap=$AP" \
	sm_baud=57600 ap_baud=115200 seconds=2 sm_status=ok ap_status=ok
expect "capture.txt has a start" grep -qE '^start=[0-9-]+T[0-9:]+Z$' "$T/good/new/capture.txt"
expect "end= is the last line" last_is_end "$T/good/new/capture.txt"
same_tree "a good capture"

# --- a console that closes early ----------------------------------------------

mkdir "$T/early"
ptys_open "$T/early/sm-console.log"
inputs "$T/early" 2
run env "${IN[@]}" bash "$CAPS"
ptys_close
check "a console closed early: exit 1, and an existing empty directory is taken" 1 "sm reader-ended, ap ok"
expect "closed early: the statuses" holds "$T/early/capture.txt" sm_status=reader-ended ap_status=ok
expect "closed early: the other console is recorded" cmp "$T/ap.bin" "$T/early/ap-console.log"
expect "closed early: end= is the last line" last_is_end "$T/early/capture.txt"
same_tree "a console closed early"

# --- a capture that is cut short ----------------------------------------------

mkdir "$T/catbin"
cat >"$T/catbin/cat" <<'EOF'
#!/bin/sh
echo $$ >>"$CAT_PIDS"
exec "$REAL_CAT" "$@"
EOF
chmod +x "$T/catbin/cat"
ptys_open
inputs "$T/cut" 50
env "${IN[@]}" PATH="$T/catbin:$PATH" CAT_PIDS="$T/cat.pids" REAL_CAT="$REAL_CAT" bash "$CAPS" >"$T/cut.out" 2>&1 &
job=$!
tries=0
until [ -s "$T/cut/sm-console.log" ] && [ -s "$T/cut/ap-console.log" ] || [ "$tries" -ge 200 ]; do
	sleep 0.05
	tries=$((tries + 1))
done
kill "$job"
RC=0
wait "$job" || RC=$?
OUT=$(<"$T/cut.out")
check "a capture stopped by a signal: exit 1" 1
expect "cut short: capture.txt has a start" grep -q '^start=' "$T/cut/capture.txt"
expect "cut short: capture.txt has no end" no_end "$T/cut/capture.txt"
# The pseudo-terminals are still open: closing them would end a reader too.
readers=0
left=0
while read -r pid; do
	readers=$((readers + 1))
	tries=0
	while runs "$pid" && [ "$tries" -lt 100 ]; do
		sleep 0.05
		tries=$((tries + 1))
	done
	if runs "$pid"; then left=$((left + 1)); fi
done <"$T/cat.pids"
ptys_close
expect "cut short: two readers ran and none is left" [ "$readers/$left" = 2/0 ]
same_tree "a capture cut short"

# --- settings that do not hold ------------------------------------------------

mkdir "$T/sttybin"
cat >"$T/sttybin/stty" <<'EOF'
#!/bin/sh
# STTY_SHOWS: the answer to a read-back. STTY_FAILS: the call that fails, set or show, for STTY_DEV only.
call=set
case "$*" in *" -a") call=show ;; esac
[ "$STTY_FAILS" != "$call" ] || [ "$2" != "$STTY_DEV" ] || exit 1
if [ -n "$STTY_SHOWS" ] && [ "$call" = show ]; then
	printf 'speed 115200 baud; line = 0;\n%s\n' "$STTY_SHOWS"
	exit 0
fi
exec "$REAL_STTY" "$@"
EOF
chmod +x "$T/sttybin/stty"
n=0
for shows in 'echo -ixon -ixoff -crtscts' '-echo ixon -ixoff -crtscts' '-echo -ixon ixoff -crtscts' \
	'-echo -ixon -ixoff crtscts' '-echoe -ixon -ixoff -crtscts'; do
	n=$((n + 1))
	ptys_open
	inputs "$T/shows$n" 1
	run env "${IN[@]}" PATH="$T/sttybin:$PATH" REAL_STTY="$REAL_STTY" STTY_FAILS= STTY_DEV= STTY_SHOWS="$shows" \
		bash "$CAPS"
	ptys_close
	check "read back '$shows': exit 1" 1 "sm echo-on, ap echo-on"
	expect "read back '$shows': the statuses" holds "$T/shows$n/capture.txt" sm_status=echo-on ap_status=echo-on
	expect "read back '$shows': both logs are empty" \
		[ -f "$T/shows$n/sm-console.log" -a -f "$T/shows$n/ap-console.log" -a \
		! -s "$T/shows$n/sm-console.log" -a ! -s "$T/shows$n/ap-console.log" ]
done
for call in set show; do
	ptys_open
	inputs "$T/fails-$call" 1
	run env "${IN[@]}" PATH="$T/sttybin:$PATH" REAL_STTY="$REAL_STTY" STTY_FAILS=$call STTY_DEV="$AP" STTY_SHOWS= \
		bash "$CAPS"
	ptys_close
	check "stty fails ($call) on one console: exit 1" 1 "sm ok, ap stty-failed"
	expect "stty fails ($call): the other console is recorded" cmp "$T/sm.bin" "$T/fails-$call/sm-console.log"
	expect "stty fails ($call): its own log is empty" [ ! -s "$T/fails-$call/ap-console.log" ]
done
same_tree "settings that do not hold"

# --- refusals -----------------------------------------------------------------

# A stty that records its call and fails: a refusal must not reach it.
mkdir "$T/nobin"
cat >"$T/nobin/stty" <<'EOF'
#!/bin/sh
echo "$*" >>"$STTY_LOG"
exit 1
EOF
chmod +x "$T/nobin/stty"
SM=/dev/null
AP=/dev/zero
inputs "$T/new" 1

# refuse <name> <message> <env argument>...: exit 2, no directory, no device opened.
refuse() {
	local name=$1 text=$2
	shift 2
	run env "${IN[@]}" PATH="$T/nobin:$PATH" STTY_LOG="$T/stty.log" env "$@" bash "$CAPS" </dev/null
	check "refused: $name" 2 "$text"
	expect "refused: $name: nothing written, no device opened" [ ! -e "$T/new" -a ! -e "$T/stty.log" ]
}

for v in SM_CONSOLE_DEV SM_AP_CONSOLE_DEV; do
	refuse "$v unset" "set $v" -u "$v"
	refuse "$v empty" "set $v" "$v="
	refuse "$v relative" "$v is not a plain path under /dev/" "$v=dev/null"
	refuse "$v outside /dev/" "$v is not a plain path under /dev/" "$v=/tmp/null"
	refuse "$v is /dev/ itself" "$v is not a plain path under /dev/" "$v=/dev/"
	for bad in '/dev/nu ll' '/dev/null;id' "/dev/\$x" $'/dev/null\n' '/dev/n*' '/dev/é'; do
		refuse "$v with a character outside the set ($(printf %q "$bad"))" "$v is not a plain path" "$v=$bad"
	done
	refuse "$v with a '..' part" "$v has a '..' part" "$v=/dev/pts/../tty"
	refuse "$v ending in '..'" "$v has a '..' part" "$v=/dev/pts/.."
	refuse "$v a directory" "is not a character device" "$v=/dev/fd"
	refuse "$v absent" "is not a character device" "$v=/dev/no-such-device"
done
refuse "the same device twice" "name the same device" SM_AP_CONSOLE_DEV=/dev/null
refuse "the same device by another path" "name the same device" SM_AP_CONSOLE_DEV=/dev/./null
refuse "the same device through a link" "name the same device" SM_AP_CONSOLE_DEV=/dev/fd/0
for v in SM_CONSOLE_BAUD SM_AP_CONSOLE_BAUD; do
	for bad in fast -9600 0x9600 9600.5 '9600 raw'; do
		refuse "$v=$bad" "$v is not a decimal number" "$v=$bad"
	done
done
refuse "SM_CONSOLE_SECONDS unset" "set SM_CONSOLE_SECONDS" -u SM_CONSOLE_SECONDS
for bad in '' 0 3601 99999 -1 1.5 1s ten; do
	refuse "SM_CONSOLE_SECONDS='$bad'" "set SM_CONSOLE_SECONDS" "SM_CONSOLE_SECONDS=$bad"
done
refuse "SM_CONSOLE_STEP unset" "set SM_CONSOLE_STEP" -u SM_CONSOLE_STEP
for bad in '' b3 b4 B1 'b1 b2'; do
	refuse "SM_CONSOLE_STEP='$bad'" "set SM_CONSOLE_STEP" "SM_CONSOLE_STEP=$bad"
done
refuse "SM_CONSOLE_ROUTE unset" "set SM_CONSOLE_ROUTE" -u SM_CONSOLE_ROUTE
for bad in '' emmc RAM; do
	refuse "SM_CONSOLE_ROUTE='$bad'" "set SM_CONSOLE_ROUTE" "SM_CONSOLE_ROUTE=$bad"
done

refuse "SM_CONSOLE_CAPTURE unset" "set SM_CONSOLE_CAPTURE" -u SM_CONSOLE_CAPTURE
refuse "SM_CONSOLE_CAPTURE empty" "set SM_CONSOLE_CAPTURE" SM_CONSOLE_CAPTURE=
mkdir "$T/full"
echo old >"$T/full/.old"
refuse "a directory that is not empty" "is not empty" SM_CONSOLE_CAPTURE="$T/full"
expect "a directory that is not empty stays as it was" [ "$(ls -A "$T/full")" = .old ]
refuse "a file" "is not a directory" SM_CONSOLE_CAPTURE="$T/full/.old"
ln -s "$T/new" "$T/dangling"
refuse "a link to nothing" "is not a directory" SM_CONSOLE_CAPTURE="$T/dangling"
ln -s "$ROOT" "$T/repo"
refuse "the repository itself" "is inside the repository" SM_CONSOLE_CAPTURE="$ROOT"
refuse "a new directory in the repository" "is inside the repository" SM_CONSOLE_CAPTURE="$ROOT/no-such/capture"
refuse "a new directory in the repository through a link" "is inside the repository" \
	SM_CONSOLE_CAPTURE="$T/repo/no-such/capture"
ln -s "$ROOT/docs" "$T/docs"
mkdir "$T/no-such"
refuse "a path through a link and '..' into the repository" "is inside the repository" \
	SM_CONSOLE_CAPTURE="$T/docs/../no-such/capture"
refuse "an existing directory through a link and '..'" "is inside the repository" SM_CONSOLE_CAPTURE="$T/docs/../test"
expect "a path through a link and '..': nothing in the directory its text names" [ -z "$(ls -A "$T/no-such")" ]
refuse "a '..' below a directory that does not exist" "has a '..' part" SM_CONSOLE_CAPTURE="$T/new/../repo/no-such"
run env "${IN[@]}" PATH="$T/nobin:$PATH" STTY_LOG="$T/stty.log" bash "$CAPS" b1
check "refused: an argument" 2 "takes no argument"
expect "refused: an argument: nothing written, no device opened" [ ! -e "$T/new" -a ! -e "$T/stty.log" ]
same_tree "the refusals"

# --- the make target ----------------------------------------------------------

unset_vars=(-u MAKEFLAGS -u MAKELEVEL)
for v in "${VARS[@]}"; do unset_vars+=(-u "$v"); done
make_it=(make -s --no-print-directory -C "$ROOT" sm-console-capture)
run env "${unset_vars[@]}" "${make_it[@]}"
check "make with no variable: exit 2 and the usage" 2 "sm-console-capture: set SM_CONSOLE_DEV="
# The script's own answer shows that make hands the variables on.
run env "${unset_vars[@]}" "${IN[@]}" PATH="$T/nobin:$PATH" STTY_LOG="$T/stty.log" "${make_it[@]}"
check "make runs the script" 2 "sm stty-failed, ap stty-failed; written to $T/new"
expect "make hands on the inputs, an unset rate is the default" holds "$T/new/capture.txt" sm=/dev/null ap=/dev/zero \
	step=b1 route=ram seconds=1 sm_baud=115200 ap_baud=115200
rm -rf "${T:?}/new" "${T:?}/stty.log"
run env "${unset_vars[@]}" "${IN[@]}" PATH="$T/nobin:$PATH" STTY_LOG="$T/stty.log" SM_CONSOLE_BAUD=x "${make_it[@]}"
check "make hands on SM_CONSOLE_BAUD" 2 "SM_CONSOLE_BAUD is not a decimal number"
run env "${unset_vars[@]}" "${IN[@]}" PATH="$T/nobin:$PATH" STTY_LOG="$T/stty.log" SM_AP_CONSOLE_BAUD=x "${make_it[@]}"
check "make hands on SM_AP_CONSOLE_BAUD" 2 "SM_AP_CONSOLE_BAUD is not a decimal number"
same_tree "make"

finish
