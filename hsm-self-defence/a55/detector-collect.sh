#!/bin/sh
# detector-collect.sh [OUTDIR]: snapshots the three inputs of the Cortex-A55
# tamper detector that are command output, not files (issue #297, part of
# #283 and #26). See docs/hsm-self-defence/a55-detector.md, which wins
# over this file.
#
#   kernel-log      the current boot's kernel log (`dmesg`)
#   dmsetup-status  the output of `dmsetup status`
#   case-switch     the level of the GPIO line named case-open, `0` or `1`
#                   (`gpioget` of libgpiod 2: by name, input direction, no
#                   active-low, so the raw level); written only when gpioget
#                   succeeds and prints exactly one level line. No gpioget,
#                   no line of that name (no overlay) or any other answer is
#                   "not available": no file (the old one removed), one line
#                   `case-switch: not available (<reason>)` on stderr, and
#                   the exit code is not changed
#
# OUTDIR (default /run/hsd-a55) must be an existing directory, not a symlink,
# else exit 2 and nothing is written. Each output is kept to the detector's
# bound + 1 bytes, so overlong text reaches the detector over its bound
# (malformed), never cut to a valid-looking prefix. Each file is written to a
# temp file in OUTDIR and moved into place. When dmesg is missing or fails, or
# dmsetup fails, its old snapshot is removed (a stale snapshot must read as
# absent, not as current), the other inputs are still collected, and the exit
# code is 1. No dmsetup on PATH is "not available" like the case switch: no
# file (the old one removed), one line `dmsetup-status: not available (no
# dmsetup)` on stderr, and the exit code is not changed.
# The same holds when writing the temp file fails: every pipe stage's status
# is checked, and a partial temp file is removed, never moved into place.
# Commands come from PATH. No filtering of the log.
set -u
umask 077

KERNEL_LOG_KEEP=262145 # HSD_KERNEL_LOG_MAX + 1
DMSETUP_KEEP=65537     # HSD_DMSETUP_MAX + 1

outdir=${1:-/run/hsd-a55}
if [ -L "$outdir" ] || [ ! -d "$outdir" ]; then
	echo "detector-collect: $outdir is not a directory (or is a symlink); nothing written" >&2
	exit 2
fi

tmp=
trap 'if [ -n "$tmp" ]; then rm -f "$tmp"; fi' EXIT
trap 'exit 2' HUP INT TERM
rc=0

# drop <name> <why>: removes the old snapshot and the temp file, notes failure.
drop() {
	if [ -n "$tmp" ]; then rm -f "$tmp"; fi
	tmp=
	rm -f "$outdir/$1"
	echo "detector-collect: $1 not collected ($2); old snapshot removed" >&2
	rc=1
}

# snap <name> <keep> <command...>: runs the command, keeps the first <keep>
# bytes of its output (reading the rest, so the command is not cut off by a
# closed pipe) and moves them into OUTDIR/<name>.
snap() {
	name=$1
	keep=$2
	shift 2
	if ! tmp=$(mktemp "$outdir/.$name.XXXXXX"); then
		tmp=
		drop "$name" "no temp file"
		return 0
	fi
	# Both pipe stages report their status on fd 3 (POSIX sh has no
	# pipefail): c<status> for the command, w<status> for the write of the
	# temp file. A failed write (a full OUTDIR, say) drops the snapshot; a
	# partial temp file is never moved into place.
	st=$({ {
		"$@" 2>/dev/null
		echo "c$?" >&3
	} | {
		head -c "$keep" >"$tmp"
		echo "w$?" >&3
		cat >/dev/null
	}; } 3>&1)
	cst=
	wst=
	for s in $st; do
		case $s in
		c*) cst=${s#c} ;;
		w*) wst=${s#w} ;;
		esac
	done
	if [ "$cst" != 0 ]; then
		drop "$name" "$1 exit ${cst:-unknown}"
		return 0
	fi
	if [ "$wst" != 0 ]; then
		drop "$name" "write failed"
		return 0
	fi
	place "$name"
}

# place <name>: moves the temp file to OUTDIR/<name>. A symlink at the name is
# replaced, not followed; a directory is refused.
place() {
	if [ -L "$outdir/$1" ]; then rm -f "$outdir/$1"; fi
	if [ -d "$outdir/$1" ] || ! mv -f "$tmp" "$outdir/$1"; then
		drop "$1" "move failed"
		return 0
	fi
	tmp=
}

# na <name> <why>: the input cannot be read on this board (no command, no line
# of that name, no level): not a collector fault, so the exit code is kept.
# The old snapshot is removed, so the reader reads the input as absent.
na() {
	if ! rm -f "$outdir/$1"; then
		echo "detector-collect: $1: old snapshot not removed" >&2
		rc=1
	fi
	echo "$1: not available ($2)" >&2
}

# level <name> <command...>: runs the command and writes its output to
# OUTDIR/<name> only when the command succeeds and prints exactly `0` or `1`
# and a newline. A missing or failing command, or any other answer, is not
# available (na); only a failure to write the snapshot drops it (exit 1).
level() {
	name=$1
	shift
	if ! command -v "$1" >/dev/null 2>&1; then
		na "$name" "$1 not found"
		return 0
	fi
	# The trailing '.' keeps the output's newlines, so the match is exact.
	out=$("$@" 2>/dev/null && echo .)
	st=$?
	if [ "$st" != 0 ]; then
		na "$name" "$1 exit $st"
		return 0
	fi
	case $out in
	"0$nl." | "1$nl.") ;;
	*)
		na "$name" "$1 gave no level 0 or 1"
		return 0
		;;
	esac
	if ! tmp=$(mktemp "$outdir/.$name.XXXXXX"); then
		tmp=
		drop "$name" "no temp file"
		return 0
	fi
	if ! printf '%s' "${out%.}" >"$tmp"; then
		drop "$name" "write failed"
		return 0
	fi
	place "$name"
}

nl='
'
snap kernel-log "$KERNEL_LOG_KEEP" dmesg
# No dmsetup on PATH: no dm-verity tooling on this image, not a fault.
if command -v dmsetup >/dev/null 2>&1; then
	snap dmsetup-status "$DMSETUP_KEEP" dmsetup status
else
	na dmsetup-status "no dmsetup"
fi
# Input only: gpioget requests the line as an input (no --as-is), sets no bias
# and holds it only for the read.
level case-switch gpioget --numeric --strict --by-name case-open
exit "$rc"
