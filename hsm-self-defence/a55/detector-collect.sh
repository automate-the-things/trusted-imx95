#!/bin/sh
# detector-collect.sh [OUTDIR]: snapshots the two inputs of the Cortex-A55
# tamper detector that are command output, not files (issue #297, slice 3 of
# #283, part of #26). See docs/hsm-self-defence/a55-detector.md, which wins
# over this file.
#
#   kernel-log      the current boot's kernel log (`dmesg`)
#   dmsetup-status  the output of `dmsetup status`
#
# OUTDIR (default /run/hsd-a55) must be an existing directory, not a symlink,
# else exit 2 and nothing is written. Each output is kept to the detector's
# bound + 1 bytes, so overlong text reaches the detector over its bound
# (malformed), never cut to a valid-looking prefix. Each file is written to a
# temp file in OUTDIR and moved into place. When a command is missing or
# fails, its old snapshot is removed (a stale snapshot must read as absent,
# not as current), the other input is still collected, and the exit code is 1.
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
	st=$({ {
		"$@" 2>/dev/null
		echo $? >&3
	} | {
		head -c "$keep" >"$tmp"
		cat >/dev/null
	}; } 3>&1)
	if [ "$st" != 0 ]; then
		drop "$name" "$1 exit $st"
		return 0
	fi
	# A symlink at the name is replaced, not followed; a directory is refused.
	if [ -L "$outdir/$name" ]; then rm -f "$outdir/$name"; fi
	if [ -d "$outdir/$name" ] || ! mv -f "$tmp" "$outdir/$name"; then
		drop "$name" "move failed"
		return 0
	fi
	tmp=
}

snap kernel-log "$KERNEL_LOG_KEEP" dmesg
snap dmsetup-status "$DMSETUP_KEEP" dmsetup status
exit "$rc"
