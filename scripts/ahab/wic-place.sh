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
#   WP_TEST_SEAMS  1 lets the three test seams below take effect; only
#                  test/ahab_wic_place_test.sh sets it. Without it each seam
#                  that is set is named on stderr and ignored, and the tool
#                  runs as if it were not set.
#   WP_TEST_WRITE_FAIL_AFTER  test seam (with WP_TEST_SEAMS=1 only):
#                  the write stops with an error after this many bytes
#   WP_TEST_RESTORE_FAIL      test seam (with WP_TEST_SEAMS=1 only):
#                  1 makes the restore of the old extent fail before it writes
#   WP_TEST_PAUSE_DIR         test seam (with WP_TEST_SEAMS=1 only):
#                  the write (after its first 1024 bytes) and the restore
#                  create write.paused / restore.paused in this directory and
#                  wait for write.go / restore.go there (60 s at most)
#
# INT, TERM and HUP during the write end the script with 130, 143 and 129 once
# the old extent is restored; while the restore runs they are ignored, so the
# script always prints whether the image is as it was or changed. Once the
# read-back check has run they are ignored to the end: after a failed check
# until the restore's result is printed, after a passed one until the record
# is written and "wic-place: OK" is printed (the new container is in place, so
# a signal there does not end the script without a record).
#
# Exit 0 placed and accepted, the record written; 1 refused or failed, the
# image is as it was; 2 usage; 3 the image is changed and the run did not
# finish: the old extent did not restore, or the container was placed but its
# hash or the record could not be written ("no complete record was written"),
# or the record was written but printing it or OK failed ("after the record
# was written"); 129, 130, 143 interrupted by HUP,
# INT, TERM during the write, the old extent is restored and the image is as
# it was.
set -euo pipefail

# The test seams take effect only with WP_TEST_SEAMS=1, read here and nowhere
# else: without it a seam an operator's shell happens to export is named and
# dropped before any work, so the python below never sees it.
if [ "${WP_TEST_SEAMS:-}" != 1 ]; then
	for seam in WP_TEST_WRITE_FAIL_AFTER WP_TEST_RESTORE_FAIL WP_TEST_PAUSE_DIR; do
		if [ -n "${!seam+x}" ]; then
			echo "wic-place: $seam is ignored: test seams need WP_TEST_SEAMS=1" >&2
			unset "$seam"
		fi
	done
fi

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
# placed is 1 from the passed read-back check until the record is written and
# OK printed: a failure in that window leaves the new container in place.
placed=0
# recorded is 1 once the record file is complete: a failure after it (printing
# the record or OK) says the record was written.
recorded=0
on_exit() {
	local st=$?
	if [ "$restore_armed" = 1 ]; then
		restore_armed=0
		# No signal may end the script before it says what the image is.
		trap '' INT TERM HUP
		[ "$st" != 0 ] || st=1
		if place restore "$image" "$start" "$end" "$work/old-extent" - &&
			[ "$(sha "$image")" = "$before" ]; then
			echo "wic-place: REFUSED: the write failed (exit $st); the old extent is restored" >&2
			case "$st" in 129 | 130 | 143) ;; *) st=1 ;; esac
		else
			echo "wic-place: FAILED and the old extent did not restore: $image is changed" >&2
			st=3
		fi
	elif [ "$placed" = 1 ] && [ "$st" != 0 ]; then
		if [ "$recorded" = 1 ]; then
			echo "wic-place: FAILED after the record was written to $record (exit $st): $image is changed; printing the record or OK failed" >&2
		else
			echo "wic-place: FAILED after the container was placed (exit $st): $image is changed and no complete record was written" >&2
		fi
		st=3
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
	s=$(sha256sum "$1") || return 1
	s=${s%% *}
	[ -n "$s" ] || return 1
	echo "$s"
}
before=$(sha "$image")
csha=$(sha "$container")

# Write, read back, check; python does the byte work on the open regular file.
place() {
	python3 -I - "$@" <<'PY'
import os, stat, sys, time
mode, image, start, end, src, out = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), sys.argv[5], sys.argv[6]
pause_dir = os.environ.get("WP_TEST_PAUSE_DIR", "")
def test_pause(name):
    # Test seam: say where we are, then wait for the test to let us go on.
    if not pause_dir:
        return
    open(os.path.join(pause_dir, name + ".paused"), "w").close()
    go = os.path.join(pause_dir, name + ".go")
    for _ in range(1200):
        if os.path.exists(go):
            return
        time.sleep(0.05)
    sys.exit("wic-place: test: %s was not released" % name)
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
        if pause_dir:
            f.write(data[:1024])
            f.flush()
            test_pause("write")
            f.seek(start)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    elif mode == "restore":
        test_pause("restore")
        if os.environ.get("WP_TEST_RESTORE_FAIL", "") == "1":
            sys.exit("wic-place: test: the restore failed")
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
	# No signal may end the script before it says what the image is.
	trap '' INT TERM HUP
	restore_armed=0
	if place restore "$image" "$start" "$end" "$work/old-extent" - &&
		[ "$(sha "$image")" = "$before" ]; then
		refuse "the read-back check failed (exit $rc); the old extent is restored"
	fi
	echo "wic-place: FAILED and the old extent did not restore: $image is changed" >&2
	exit 3
fi
# The read-back passed and the new container is in place: no signal may end
# the script before the record is written, and a failure from here exits 3.
trap '' INT TERM HUP
placed=1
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
recorded=1
cat "$work/record"
echo "wic-place: OK"
