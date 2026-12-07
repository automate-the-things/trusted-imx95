#!/usr/bin/env bash
# wic-place.sh <image file> <signed container> <policy file> [<manifest>]
#
# Puts a signed, accepted boot container in a built platform image file, in
# the place of the u-boot part of the wks (the unsigned container the Yocto
# build wrote there). Host only: the image must be a regular file; a block or
# character device, or anything else, is refused before any read.
#
# The place is the extent of the u-boot part as scripts/platform-image-wic-layout.py
# plans it with no --uboot-size: from IMX_BOOT_SEEK up to the U-Boot
# environment. The container must pass scripts/ahab/accept.sh and fit in that
# extent; then it is written at the offset, the rest of the extent is zeroed,
# the bytes are read back and must equal the container, the zero fill must be
# zero, and accept.sh must pass on the bytes read. From the moment the old
# extent is saved until the read-back check passes, any failure (a failed or
# interrupted write, or a failed read-back) puts the old extent back and checks
# that the image's SHA-256 is the one it had before. The image's SHA-256 before
# and after placement is printed and written to the record file.
#
# Environment (defaults: the wks on main and the values of
# docs/platform-image/emmc-layout.md, M1 and U1):
#   WP_WKS         the wks (platform-image/files/wic/trusted-imx95.wks.in)
#   WP_BOOT_SEEK   IMX_BOOT_SEEK in KiB (32)
#   WP_ENV_OFFSET  U-Boot environment offset in bytes (0x700000)
#   WP_ENV_SIZE    U-Boot environment size in bytes (0x4000)
#   WP_RECORD      the record file (<image file>.place)
#   WP_TEST_WRITE_FAIL_AFTER  test seam, read only by test/ahab_wic_place_test.sh:
#                  the write stops with an error after this many bytes
#
# Exit 0 placed and accepted; 1 refused or failed (the image is left as it
# was); 2 usage.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)

usage() {
	echo "wic-place: $*" >&2
	echo "usage: wic-place.sh <image file> <signed container> <policy file> [<manifest>]" >&2
	exit 2
}
refuse() {
	echo "wic-place: REFUSED: $*" >&2
	exit 1
}

[ "$#" -ge 3 ] && [ "$#" -le 4 ] || usage "want 3 or 4 arguments, got $#"
image=$1 container=$2 policy=$3 manifest=${4:-}
# A symlink is refused before anything follows it: the byte work opens the
# image with O_NOFOLLOW, so the refusal is made here, in one line.
[ ! -L "$image" ] || refuse "$image is a symlink; give the image file itself"
# A device node is refused by name and by type: -f is true only for a regular
# file (after symlinks), so a block or character device never passes.
if [ -b "$image" ] || [ -c "$image" ]; then
	usage "$image is a device; wic-place works on an image file only"
fi
[ -f "$image" ] || usage "$image: no such regular file"
[ -w "$image" ] || usage "$image: not writable"
[ -f "$container" ] && [ -s "$container" ] || usage "$container: no such non-empty regular file"
[ -f "$policy" ] || usage "$policy: no such policy file"
[ -z "$manifest" ] || [ -f "$manifest" ] || usage "$manifest: no such manifest"

wks=${WP_WKS:-$root/platform-image/files/wic/trusted-imx95.wks.in}
seek=${WP_BOOT_SEEK:-32}
env_offset=${WP_ENV_OFFSET:-0x700000}
env_size=${WP_ENV_SIZE:-0x4000}
record=${WP_RECORD:-$image.place}

work=$(mktemp -d)
# restore_armed is 1 from the save of the old extent until the read-back check
# passes: an exit in that window puts the old extent back before the cleanup.
restore_armed=0
on_exit() {
	local st=$?
	if [ "$restore_armed" = 1 ]; then
		restore_armed=0
		[ "$st" != 0 ] || st=1
		if place restore "$image" "$start" "$end" "$work/old-extent" - &&
			[ "$(sha "$image")" = "$before" ]; then
			echo "wic-place: REFUSED: the write failed (exit $st); the old extent is restored" >&2
		else
			echo "wic-place: FAILED and the old extent did not restore: $image is changed" >&2
		fi
		st=1
	fi
	rm -rf "$work"
	exit "$st"
}
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# The extent of the u-boot part (the planner names it flash.bin).
rc=0
python3 -I "$root/scripts/platform-image-wic-layout.py" plan --wks "$wks" --var "IMX_BOOT_SEEK=$seek" \
	--env-offset "$env_offset" --env-size "$env_size" >"$work/plan" 2>&1 || rc=$?
[ "$rc" = 0 ] || {
	tail -n 5 "$work/plan" >&2
	refuse "the layout planner did not pass (exit $rc)"
}
start='' end=''
while read -r tag name rest; do
	[ "$tag" = REGION ] && [ "$name" = flash.bin ] || continue
	for f in $rest; do
		case "$f" in
		start=*) start=${f#start=} ;;
		end=*) end=${f#end=} ;;
		esac
	done
done <"$work/plan"
case "$start$end" in '' | *[!0-9]*) refuse "the layout planner printed no u-boot extent" ;; esac
[ "$end" -gt "$start" ] || refuse "empty u-boot extent [$start,$end)"

size=$(wc -c <"$container")
size=$((size + 0))
isize=$(wc -c <"$image")
isize=$((isize + 0))
echo "extent: u-boot [$start,$end) $((end - start)) bytes; container $size bytes"
[ "$size" -le $((end - start)) ] ||
	refuse "the container ($size bytes) does not fit before the environment ($((end - start)) bytes from $start)"
[ "$isize" -ge "$end" ] || refuse "the image ($isize bytes) ends inside the u-boot extent (end $end)"

# accept.sh on the container as given.
rc=0
"$here/accept.sh" "$container" "$policy" ${manifest:+"$manifest"} >"$work/accept-in" 2>&1 || rc=$?
show_tail() { tail -n 8 "$1" >&2; }
[ "$rc" = 0 ] || {
	show_tail "$work/accept-in"
	refuse "accept.sh rejected the container (exit $rc)"
}

sha() {
	local s
	s=$(sha256sum "$1")
	echo "${s%% *}"
}
before=$(sha "$image")
csha=$(sha "$container")

# Write, read back, check; python does the byte work on the open regular file.
place() {
	python3 -I - "$@" <<'PY'
import os, stat, sys
mode, image, start, end, src, out = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], sys.argv[6]
fd = os.open(image, os.O_RDWR | os.O_NOFOLLOW if mode != "read" else os.O_RDONLY | os.O_NOFOLLOW)
if not stat.S_ISREG(os.fstat(fd).st_mode):
    sys.exit("wic-place: %s is not a regular file" % image)
with os.fdopen(fd, "r+b" if mode != "read" else "rb") as f:
    if mode == "save":
        f.seek(start)
        open(out, "wb").write(f.read(end - start))
    elif mode == "write":
        data = open(src, "rb").read()
        data += bytes(end - start - len(data))
        f.seek(start)
        stop = os.environ.get("WP_TEST_WRITE_FAIL_AFTER", "")
        if stop:
            f.write(data[:int(stop)])
            f.flush()
            sys.exit("wic-place: test: the write stopped after %s bytes" % stop)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    elif mode == "restore":
        data = open(src, "rb").read()
        f.seek(start)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    elif mode == "read":
        n = os.path.getsize(src)
        f.seek(start)
        got = f.read(end - start)
        open(out, "wb").write(got[:n])
        if got[:n] != open(src, "rb").read():
            sys.exit("wic-place: the bytes read back at %d are not the container" % start)
        if any(got[n:]):
            sys.exit("wic-place: the rest of the extent is not zero")
PY
}

case "$image" in /*) ;; *) image=$PWD/$image ;; esac
place save "$image" "$start" "$end" - "$work/old-extent"
restore_armed=1
place write "$image" "$start" "$end" "$container" -
rc=0
place read "$image" "$start" "$end" "$container" "$work/readback" || rc=$?
if [ "$rc" = 0 ]; then
	"$here/accept.sh" "$work/readback" "$policy" ${manifest:+"$manifest"} >"$work/accept-out" 2>&1 || rc=$?
	[ "$rc" = 0 ] || show_tail "$work/accept-out"
fi
if [ "$rc" != 0 ]; then
	place restore "$image" "$start" "$end" "$work/old-extent" -
	restore_armed=0
	[ "$(sha "$image")" = "$before" ] || { echo "wic-place: FAILED and the old extent did not restore: $image is changed" >&2; exit 1; }
	refuse "the read-back check failed (exit $rc); the old extent is restored"
fi
restore_armed=0
after=$(sha "$image")

{
	echo "image: $image"
	echo "u-boot extent: start=$start end=$end"
	echo "container sha256: $csha size=$size"
	echo "image sha256 before: $before"
	echo "image sha256 after: $after"
} >"$work/record"
cp "$work/record" "$record"
cat "$work/record"
echo "wic-place: OK"
