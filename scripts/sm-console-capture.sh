#!/usr/bin/env bash
# Record what a board prints on its two serial consoles, the System Manager's
# and the Cortex-A55's, for a bounded time (make sm-console-capture). It runs
# on the host the two serial devices are attached to and only receives: a
# device name is an argument of `stty -F` and of `cat`, and nothing else opens it.
#
#   SM_CONSOLE_DEV, SM_AP_CONSOLE_DEV    the two serial devices, under /dev/
#   SM_CONSOLE_BAUD, SM_AP_CONSOLE_BAUD  line rate of each (default 115200)
#   SM_CONSOLE_SECONDS                   how long to record, 1 to 3600
#   SM_CONSOLE_STEP                      b1, b2, b4-wdog, b4-lockup or b6
#   SM_CONSOLE_ROUTE                     ram or media: how the person loads the
#                                        container; the script cannot see it
#   SM_CONSOLE_CAPTURE                   the output directory: new or empty, and
#                                        outside this repository
#
# An empty variable counts as unset. Written to the output directory:
#   sm-console.log, ap-console.log  the bytes received
#   capture.txt                     the inputs, start=, the two statuses, end=
# A status is ok, stty-failed, echo-on (the settings read back do not show echo
# and flow control off) or reader-ended (the reader stopped before the time was
# over). end= is the last line: a capture that was cut short has none.
#
# Exit 0 when both consoles are ok, 1 when one is not or the capture was cut
# short, 2 for a refusal, which writes nothing.
set -uo pipefail
export LC_ALL=C

PROG='sm-console-capture'
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || exit 2

die() {
	echo "$PROG: $*" >&2
	exit 2
}

# check_device NAME VALUE: refuse a value that is not a character device under /dev/.
check_device() {
	[ -n "$2" ] || die "set $1 to a serial device under /dev/"
	[[ $2 =~ ^/dev/[A-Za-z0-9._/:-]+$ ]] || die "$1 is not a plain path under /dev/"
	case "$2/" in */../*) die "$1 has a '..' part" ;; esac
	[ -c "$2" ] || die "$1=$2 is not a character device"
}

[ "$#" -eq 0 ] || die "takes no argument; the inputs are environment variables"
sm=${SM_CONSOLE_DEV:-}
ap=${SM_AP_CONSOLE_DEV:-}
sm_baud=${SM_CONSOLE_BAUD:-115200}
ap_baud=${SM_AP_CONSOLE_BAUD:-115200}
seconds=${SM_CONSOLE_SECONDS:-}
step=${SM_CONSOLE_STEP:-}
route=${SM_CONSOLE_ROUTE:-}
cap=${SM_CONSOLE_CAPTURE:-}

check_device SM_CONSOLE_DEV "$sm"
check_device SM_AP_CONSOLE_DEV "$ap"
if [ "$sm" -ef "$ap" ]; then die "SM_CONSOLE_DEV and SM_AP_CONSOLE_DEV name the same device"; fi
[[ $sm_baud =~ ^[0-9]+$ ]] || die "SM_CONSOLE_BAUD is not a decimal number"
[[ $ap_baud =~ ^[0-9]+$ ]] || die "SM_AP_CONSOLE_BAUD is not a decimal number"
[[ $seconds =~ ^[1-9][0-9]{0,3}$ ]] && [ "$seconds" -le 3600 ] ||
	die "set SM_CONSOLE_SECONDS to a whole number from 1 to 3600"
case $step in
b1 | b2 | b4-wdog | b4-lockup | b6) ;;
*) die "set SM_CONSOLE_STEP to b1, b2, b4-wdog, b4-lockup or b6" ;;
esac
case $route in
ram | media) ;;
*) die "set SM_CONSOLE_ROUTE to ram or media" ;;
esac

[ -n "$cap" ] || die "set SM_CONSOLE_CAPTURE to a new or empty directory"
case $cap in /*) ;; *) cap=$PWD/$cap ;; esac
# The nearest parent that exists decides where a new directory would be. A '..'
# after it could lead back into the repository. From here on cap is the resolved
# directory plus the missing part, so what is checked is what is written.
parent=$cap
missing=
while ! [ -d "$parent" ]; do
	if [ -e "$parent" ] || [ -L "$parent" ]; then die "SM_CONSOLE_CAPTURE: $parent is not a directory"; fi
	missing=${parent##*/}/$missing
	parent=${parent%/*}
	parent=${parent:-/}
done
case "/$missing" in */../*) die "SM_CONSOLE_CAPTURE has a '..' part below a directory that does not exist" ;; esac
real=$(cd -P -- "$parent" && pwd -P) || die "SM_CONSOLE_CAPTURE: cannot enter $parent"
case "$real/" in "${ROOT%/}"/*) die "SM_CONSOLE_CAPTURE is inside the repository $ROOT" ;; esac
cap=${real%/}/$missing
cap=${cap%/}
cap=${cap:-/}
if [ -z "$missing" ]; then
	held=$(ls -A "$cap") || die "SM_CONSOLE_CAPTURE: cannot list $cap"
	[ -z "$held" ] || die "SM_CONSOLE_CAPTURE=$cap is not empty"
fi

# Every refusal has been checked: from here on files are written and devices opened.
mkdir -p "$cap" || die "cannot create $cap"
sm_log=$cap/sm-console.log
ap_log=$cap/ap-console.log
record=$cap/capture.txt
if ! : >"$sm_log" || ! : >"$ap_log" ||
	! printf '%s\n' "step=$step" "route=$route" "sm=$sm" "ap=$ap" "sm_baud=$sm_baud" "ap_baud=$ap_baud" \
		"seconds=$seconds" >"$record"; then
	die "cannot write to $cap"
fi

sm_pid=
ap_pid=
timer=
pid=
trap 'for pid in $sm_pid $ap_pid $timer; do kill "$pid" 2>/dev/null; done' EXIT
trap 'exit 1' HUP INT TERM

utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# configure DEVICE BAUD: set the line, read the settings back, print the status.
configure() {
	local shown setting
	if ! stty -F "$1" "$2" raw -echo -echoe -echok -echonl -ixon -ixoff -crtscts ||
		! shown=$(stty -F "$1" -a); then
		echo stty-failed
		return
	fi
	shown=" ${shown//[;$'\n']/ } "
	for setting in -echo -ixon -ixoff -crtscts; do
		if [[ $shown != *" $setting "* ]]; then
			echo echo-on
			return
		fi
	done
	echo ok
}

# end_reader PID: stop a reader; status is ok only when this signal ended it.
end_reader() {
	local rc=0 sent=no
	kill "$1" 2>/dev/null && sent=yes
	wait "$1" 2>/dev/null || rc=$?
	status=reader-ended
	if [ "$sent" = yes ] && [ "$rc" -eq 143 ]; then status=ok; fi
}

sm_status=$(configure "$sm" "$sm_baud")
ap_status=$(configure "$ap" "$ap_baud")

echo "start=$(utc)" >>"$record"
if [ "$sm_status" = ok ]; then
	cat "$sm" >"$sm_log" &
	sm_pid=$!
fi
if [ "$ap_status" = ok ]; then
	cat "$ap" >"$ap_log" &
	ap_pid=$!
fi
if [ -n "$sm_pid$ap_pid" ]; then
	# In the background, so that a signal is handled at once.
	sleep "$seconds" &
	timer=$!
	wait "$timer" || exit 1
	timer=
fi
if [ -n "$sm_pid" ]; then
	end_reader "$sm_pid"
	sm_status=$status
	sm_pid=
fi
if [ -n "$ap_pid" ]; then
	end_reader "$ap_pid"
	ap_status=$status
	ap_pid=
fi
printf '%s\n' "sm_status=$sm_status" "ap_status=$ap_status" "end=$(utc)" >>"$record" || exit 1

echo "$PROG: sm $sm_status, ap $ap_status; written to $cap"
[ "$sm_status" = ok ] && [ "$ap_status" = ok ]
