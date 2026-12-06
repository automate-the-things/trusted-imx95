#!/usr/bin/env bash
# Write a rehearsal backup directory for `restore.sh --rehearse` (README.md,
# "Rehearsal"): three small images of random bytes, their zstd dumps and a
# manifest marked with a "rehearsal-only" line. restore.sh without --rehearse
# refuses that manifest, and restore.sh --rehearse refuses any other, so these
# bytes can never be offered to a real eMMC and a real backup never goes to a
# rehearsal.
#
# usage: mk-rehearsal-backup.sh <dir>
#
# <dir> must not exist or be empty: the script never writes over a backup.
# The images: mmcblk0 is 2 MiB and 4 KiB (three chunks, the last one short),
# mmcblk0boot0 and mmcblk0boot1 128 KiB each. Prints the manifest's path.
set -uo pipefail

die() {
	echo "mk-rehearsal-backup: $*" >&2
	exit 1
}

[ $# -eq 1 ] || { echo "usage: mk-rehearsal-backup.sh <dir>" >&2; exit 2; }
dir=$1
if [ -e "$dir" ] || [ -L "$dir" ]; then
	[ -d "$dir" ] && [ ! -L "$dir" ] || die "$dir exists and is not a directory"
	[ -z "$(ls -A -- "$dir")" ] || die "$dir is not empty: it may hold a backup"
fi
command -v zstd >/dev/null || die "zstd not found"
command -v sha256sum >/dev/null || die "sha256sum not found"
mkdir -p -- "$dir" || die "cannot create $dir"

user_bytes=$((2 * 1048576 + 4096))
boot_bytes=131072
{
	echo "# rehearsal backup (mk-rehearsal-backup.sh): random bytes, for restore.sh --rehearse only"
	echo "rehearsal-only"
	for d in mmcblk0:$user_bytes mmcblk0boot0:$boot_bytes mmcblk0boot1:$boot_bytes; do
		name=${d%%:*} bytes=${d#*:}
		img=$dir/$name.img
		head -c "$bytes" /dev/urandom >"$img" || die "cannot write $img"
		[ "$(($(wc -c <"$img")))" -eq "$bytes" ] || die "$img is short"
		zstd -q -c -- "$img" >"$img.zst" || die "cannot compress $img"
		h=$(sha256sum "$img") || die "cannot hash $img"
		echo "$name $name.img.zst $bytes ${h%% *}"
	done
} >"$dir/manifest.tmp" || die "cannot write the manifest"
mv -- "$dir/manifest.tmp" "$dir/manifest.txt" || die "cannot write the manifest"
echo "$dir/manifest.txt"
