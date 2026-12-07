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
# dmesg, dmsetup status, gpioinfo, gzip -dc of /proc/config.gz), fed to
# `sh -s` on standard input (the image has no bash). Nothing is installed,
# written, mounted, requested or restarted on the board: no GPIO line is
# requested (gpioinfo lists names only), so the case-switch input is not read.
# Each file is one ssh call: a step that fails or prints nothing leaves out its
# own file only and is recorded in capture-missing ("<file>: <why>"); the
# capture goes on. The script exits 1 only when no step answered at all.
set -u

PROG=hsd-a55-capture
DEVICES=/sys/bus/platform/devices
COUNTERS=(timeout_count recovery_count circuit_breaker_state)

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

# rssh COMMAND: run COMMAND in `sh -s` on the target; its output on stdout,
# its status returned (255 when ssh itself fails).
rssh() {
	printf '%s\n' "$1" | ssh -o BatchMode=yes -o ConnectTimeout=15 ${sshopts[@]+"${sshopts[@]}"} -- "$host" sh -s
}

answered=0
: >"$cap/capture-missing"
# leave FILE WHY: FILE is not written; the reason goes in capture-missing.
leave() {
	echo "$PROG: $1 left out: $2" >&2
	printf '%s: %s\n' "$1" "$2" >>"$cap/capture-missing"
}
# grab FILE COMMAND: FILE (a path relative to the capture) holds COMMAND's
# output, or is left out. Returns 0 when it was written.
grab() {
	local rc=0
	mkdir -p "$(dirname "$cap/$1")" || {
		leave "$1" "cannot create its directory here"
		return 1
	}
	rssh "$2" >"$cap/$1.part" || rc=$?
	[ "$rc" -eq 255 ] || answered=1
	if [ "$rc" -eq 0 ] && ! [ -s "$cap/$1.part" ]; then rc=1; fi
	if [ "$rc" -eq 0 ]; then
		mv "$cap/$1.part" "$cap/$1"
		return 0
	fi
	rm -f "$cap/$1.part"
	leave "$1" "\`$2\` exited $rc or printed nothing"
	return 1
}

# --- the reader's inputs, at the reader's relative paths --------------------
grab run/hsd-a55/kernel-log "dmesg"
grab run/hsd-a55/dmsetup-status "dmsetup status"
grab sys/class/watchdog/watchdog0/bootstatus "cat /sys/class/watchdog/watchdog0/bootstatus"
grab sys/kernel/security/lockdown "cat /sys/kernel/security/lockdown"

# --- the enclave node: the names under the platform bus and the counters ----
grab platform-devices "ls -1 $DEVICES/"
# The counters of every node with an ele_stats group. A name that is not a
# plain sysfs name is never put in a command or a path.
if grab ele-stats-dirs "ls -d $DEVICES/*/ele_stats"; then
	while IFS= read -r d; do
		node=${d#"$DEVICES/"}
		node=${node%/ele_stats}
		if ! [[ $node =~ ^[A-Za-z0-9_.:@-]+$ ]] || [ "$node" = . ] || [ "$node" = .. ] ||
			[ "$d" != "$DEVICES/$node/ele_stats" ]; then
			leave "ele-stats-dirs" "an unexpected line was skipped"
			continue
		fi
		for c in "${COUNTERS[@]}"; do
			grab "sys/bus/platform/devices/$node/ele_stats/$c" "cat $DEVICES/$node/ele_stats/$c"
		done
	done <"$cap/ele-stats-dirs"
fi

# --- the GPIO line names, the kernel configuration, the board's record ------
# gpioinfo lists the lines without requesting any; debugfs where it is absent.
grab gpio-lines "gpioinfo || cat /sys/kernel/debug/gpio"
grab kernel-config "gzip -dc /proc/config.gz"
# Present only where the detector's unit ran on this boot.
grab run/hsd-a55/record "cat /run/hsd-a55/record"

if [ "$answered" -eq 0 ]; then
	echo "$PROG: no step reached $host; nothing captured" >&2
	exit 1
fi
if [ -s "$cap/capture-missing" ]; then
	echo "$PROG: some inputs were left out (listed in $cap/capture-missing)" >&2
fi
echo "$PROG: wrote the capture to $cap; judge it with make hsd-a55-capture-check HSD_A55_CAPTURE=$cap"
