#!/usr/bin/env bash
# platform-image-write-sd.sh --out DIR --device DEV [--image NAME]: write the
# published platform image of an output directory (scripts/platform-image-
# build.sh) to a removable medium, a microSD card for board step B3 of
# docs/plans/204.md. It is an operator command on a host; it never runs sudo
# (run it as a user who may write DEV) and writes no path other than DEV.
# There is no default device and no default output directory.
#
# The image is the one uncompressed trusted-imx95-image*.wic of DIR, not the
# debug image (trusted-imx95-image-debug*) unless --image NAME names it. More
# than one candidate without --image is a usage error. A compressed image
# (.wic.zst, .wic.gz, .wic.xz, .wic.bz2) or a .wic.bmap is never taken.
#
# It fails closed. Each of these refuses, with a FAIL line naming the reason,
# exit 1, and nothing written:
#   1. the image's SHA-256 is not the one DIR/SHA256SUMS lists for it, or
#      SHA256SUMS lacks it or cannot be read;
#   2. DEV is not a block device;
#   3. DEV is a partition, not a whole disk;
#   4. DEV is an eMMC boot-partition or RPMB node (mmcblk*boot*, mmcblk*rpmb),
#      or an MMC device whose sysfs device/type is MMC (an eMMC);
#   5. the kernel does not report DEV removable. The removable rule: DEV's
#      sysfs `removable` is 1, or DEV is an mmcblk device whose device/type is
#      SD. Anything else, an unreadable attribute included, is refused;
#   6. DEV is read-only (sysfs `ro` is 1);
#   7. DEV or any partition of it has a holder (an entry in its sysfs
#      holders/ directory: a dm-crypt, LVM, md or other stacked device), or is
#      mounted (mountinfo, by major:minor and by source path), or becomes
#      busy before the write: the write is one exclusive open (O_EXCL) of
#      DEV, which the kernel refuses with EBUSY while DEV or a partition of
#      it is mounted or held, and the open is kept for the whole write;
#   8. DEV is smaller than the image (sysfs `size`, 512-byte sectors). An
#      image given as a symlink is resolved once; its target is sized, hashed
#      and written.
# This tool never writes the eMMC: owner questions 1 to 3 of docs/plans/204.md
# cover any eMMC write, and none is scripted here.
#
# The write: the image's bytes to DEV from offset 0 through that one
# exclusive open (a python3 writer, then fsync and close), a sync, then the first
# image-length bytes of DEV are read back and their SHA-256 compared with the
# SHA256SUMS value; a mismatch is a FAIL. The last line is
# `SUMMARY platform-image-write-sd: PASS|FAIL`.
# Exit codes: 0 written and read back, 1 refused or read-back mismatch,
# 2 usage error.
#
# PI_SD_FIXTURE_ROOT=<dir>, for the test only: sysfs is read from <dir>/sys
# mountinfo from <dir>/proc/self/mountinfo and swaps from <dir>/proc/swaps,
# and DEV must be a regular file that lies under <dir>. In fixture mode a block
# device, or any DEV outside <dir>, is refused, so fixture mode can never write
# a real device; outside fixture mode a regular file is refused (refusal 2).
# The flush (blockdev --flushbufs) and the direct-I/O read-back (dd
# iflag=direct) run in both modes; the test puts stand-ins on PATH. In fixture
# mode the writer opens the file without O_EXCL (it means nothing for a
# regular file) and PI_SD_FIXTURE_BUSY=1 makes that open fail with EBUSY;
# outside fixture mode PI_SD_FIXTURE_BUSY is ignored.
set -u

me=platform-image-write-sd

usage() {
	echo "$me: $*" >&2
	echo "usage: $0 --out DIR --device DEV [--image NAME]" >&2
	exit 2
}
ok() { printf 'ok   %s\n' "$*"; }
refuse() {
	printf 'FAIL %s\n' "$*"
	echo "SUMMARY $me: FAIL"
	exit 1
}

out='' dev='' image=''
while [ $# -gt 0 ]; do
	case $1 in
	--out) [ $# -ge 2 ] || usage "--out needs a directory"; out=$2; shift 2 ;;
	--device) [ $# -ge 2 ] || usage "--device needs a device"; dev=$2; shift 2 ;;
	--image) [ $# -ge 2 ] || usage "--image needs a file name"; image=$2; shift 2 ;;
	-h | --help) usage "write a published .wic to a removable medium" ;;
	*) usage "unknown argument: $1" ;;
	esac
done
[ -n "$out" ] || usage "no output directory: pass --out DIR (there is no default)"
[ -n "$dev" ] || usage "no device: pass --device DEV (there is no default)"
[ -d "$out" ] || usage "--out is not a directory: $out"

# --- The image ---------------------------------------------------------------
if [ -n "$image" ]; then
	case $image in
	*/*) usage "--image takes a file name in DIR, not a path: $image" ;;
	*.wic) ;;
	*) usage "--image must name an uncompressed .wic (no .zst, .gz, .xz, .bz2 or .bmap): $image" ;;
	esac
	[ -f "$out/$image" ] || refuse "image $image is not a file in $out"
else
	found=()
	for f in "$out"/trusted-imx95-image*.wic; do
		[ -f "$f" ] || continue
		case ${f##*/} in trusted-imx95-image-debug*) continue ;; esac
		found+=("${f##*/}")
	done
	case ${#found[@]} in
	0) refuse "no uncompressed trusted-imx95-image*.wic in $out (a compressed image or a bmap is never written)" ;;
	1) image=${found[0]} ;;
	*) usage "more than one image in $out (${found[*]}): name one with --image" ;;
	esac
fi
# The image is resolved once: a symlink is followed here, and the size, the
# hash and the write all read the same resolved file, never the link itself.
img=$(readlink -f -- "$out/$image") || refuse "cannot resolve $image"
[ -f "$img" ] || refuse "image $image does not resolve to a regular file"
len=$(stat -c %s -- "$img") || refuse "cannot read the size of $image"

# Refusal 1: the image hash is the one SHA256SUMS lists.
[ -r "$out/SHA256SUMS" ] || refuse "SHA256SUMS is missing or unreadable in $out"
want=
while read -r h n || [ -n "${h:-}" ]; do
	[ "${n#\*}" = "$image" ] || continue
	want=$h
	break
done <"$out/SHA256SUMS"
case $want in
"") refuse "SHA256SUMS does not list $image" ;;
*[!0-9a-f]*) refuse "SHA256SUMS entry for $image is not a SHA-256" ;;
esac
[ ${#want} -eq 64 ] || refuse "SHA256SUMS entry for $image is not a SHA-256"
got=
read -r got _ < <(sha256sum <"$img")
[ "$got" = "$want" ] || refuse "the SHA-256 of $image is not the one SHA256SUMS lists"
ok "$image matches SHA256SUMS ($len bytes)"

# --- The device --------------------------------------------------------------
fixture=${PI_SD_FIXTURE_ROOT:-}
if [ -n "$fixture" ]; then
	[ -d "$fixture" ] || usage "PI_SD_FIXTURE_ROOT is not a directory: $fixture"
	froot=$(readlink -f -- "$fixture")
	sysfs=$froot/sys
	mountinfo=$froot/proc/self/mountinfo
	swaps=$froot/proc/swaps
	[ ! -b "$dev" ] || refuse "fixture mode never writes a block device: $dev"
	[ -f "$dev" ] || refuse "fixture mode: $dev is not a regular file"
	rdev=$(readlink -f -- "$dev")
	case $rdev in "$froot"/*) ;; *) refuse "fixture mode: $dev lies outside PI_SD_FIXTURE_ROOT" ;; esac
	ok "fixture mode: $dev is a file under the fixture root"
else
	sysfs=/sys
	mountinfo=/proc/self/mountinfo
	swaps=/proc/swaps
	[ -b "$dev" ] || refuse "$dev is not a block device"
	rdev=$(readlink -f -- "$dev")
	ok "$dev is a block device"
fi
name=${rdev##*/}
sys=$sysfs/class/block/$name

# Refusal 4 by name, before anything else is read for it.
case $name in
mmcblk*boot* | mmcblk*rpmb) refuse "$name is an eMMC boot-partition or RPMB node" ;;
esac
[ -d "$sys" ] || refuse "no sysfs entry for $name ($sys)"

# attr FILE: the first word of a sysfs attribute, empty when unreadable.
attr() {
	local v=
	[ -r "$1" ] && read -r v _ <"$1"
	printf '%s' "$v"
}

if [ -z "$fixture" ]; then
	# The node's major:minor is the one sysfs gives for this name.
	mm=$(stat -L -c '%t %T' -- "$dev") || refuse "cannot stat $dev"
	read -r maj min <<<"$mm"
	[ "$(printf '%d:%d' "0x$maj" "0x$min")" = "$(attr "$sys/dev")" ] ||
		refuse "$dev does not match the sysfs entry for $name"
fi

# Refusal 3: a partition is not a whole disk.
[ ! -e "$sys/partition" ] || refuse "$name is a partition, not a whole disk"
ok "$name is a whole disk"

# Refusal 4 by sysfs: an MMC device of type MMC is an eMMC.
mtype=$(attr "$sys/device/type")
[ "$mtype" != MMC ] || refuse "$name is an eMMC (device/type MMC)"
ok "$name is not an eMMC, boot-partition or RPMB node"

# Refusal 5: removable is 1, or an mmcblk device of type SD.
if [ "$(attr "$sys/removable")" = 1 ]; then
	ok "$name is removable (removable=1)"
elif [ "${name#mmcblk}" != "$name" ] && [ "$mtype" = SD ]; then
	ok "$name is removable (an SD card)"
else
	refuse "the kernel does not report $name removable (removable is not 1 and it is not an SD card)"
fi

# Refusal 6: read-only.
[ "$(attr "$sys/ro")" = 0 ] || refuse "$name is read-only (or ro is unreadable)"
ok "$name is writable"

# Refusal 7: DEV or a partition of it has a holder, or is mounted. A holder
# (dm-crypt, LVM, md or any other stacked device) means the disk is in use:
# a mount of the holder names the holder, not DEV, in mountinfo, so any
# holder at all is refused before mountinfo is read.
mms=" $(attr "$sys/dev") "
srcs=" $dev $rdev /dev/$name "
parts=("$sys")
for p in "$sys"/*/; do
	p=${p%/}
	[ -e "$p/partition" ] || continue
	parts+=("$p")
	mms="$mms$(attr "$p/dev") "
	srcs="$srcs/dev/${p##*/} "
done
for p in "${parts[@]}"; do
	for hd in "$p"/holders/*; do
		[ -e "$hd" ] || [ -L "$hd" ] || continue
		refuse "${p##*/} is held by ${hd##*/} (a stacked device such as dm-crypt, LVM or md uses it)"
	done
done
ok "neither $name nor a partition of it has a holder"
[ "$mms" != "  " ] || refuse "no major:minor for $name in sysfs"
[ -r "$mountinfo" ] || refuse "cannot read $mountinfo"
while IFS= read -r line; do
	# id parent major:minor root mountpoint options ... - fstype source ...
	m='' mp='' src=''
	read -r _ _ m _ mp _ <<<"$line"
	case $line in *" - "*) read -r _ src _ <<<"${line#* - }" ;; esac
	case $mms in *" $m "*) refuse "$name or a partition of it is mounted on $mp ($m)" ;; esac
	[ -z "$src" ] || case $srcs in *" $src "*) refuse "$src is mounted on $mp" ;; esac
done <"$mountinfo"
ok "neither $name nor a partition of it is mounted"
# A swap area on DEV or a partition of it is in use too. A kernel without swap
# support has no swaps file; one that exists must be readable.
if [ -e "$swaps" ]; then
	[ -r "$swaps" ] || refuse "cannot read $swaps"
	while read -r src _; do
		case $src in /*) ;; *) continue ;; esac
		case $srcs in *" $src "*) refuse "$src is in use as swap" ;; esac
	done <"$swaps"
fi
ok "neither $name nor a partition of it is in use as swap"

# Refusal 8: the medium holds the image.
sectors=$(attr "$sys/size")
case $sectors in "" | *[!0-9]*) refuse "cannot read the size of $name" ;; esac
[ "$((sectors * 512))" -ge "$len" ] || refuse "$name ($((sectors * 512)) bytes) is smaller than $image ($len bytes)"
ok "$name holds $image"

# --- The write and the read-back ---------------------------------------------
# Every tool the write and the read-back need is checked before a byte is
# written.
command -v blockdev >/dev/null 2>&1 || refuse "blockdev is not installed: cannot flush the buffers of $dev before the read-back"
command -v python3 >/dev/null 2>&1 || refuse "python3 is not installed: cannot open $dev exclusively for the write"

# The writer: one open of DEV, held for the whole write. Outside fixture mode
# it is an exclusive open (O_EXCL) of the whole-disk node, which the kernel
# refuses with EBUSY while DEV or a partition of it is mounted or held, so a
# mount that appeared after the refusal 7 checks is refused here (nothing
# written) and none can appear while the write runs. The open node must be a
# block device outside fixture mode and a regular file in it. Arguments:
# IMAGE DEV block|file BUSY, where BUSY=1 (fixture mode only) stands for an
# exclusive open that fails with EBUSY. No O_TRUNC: the bytes go to offset 0.
excl_write_py='
import errno, os, stat, sys
img, dev, kind, busy = sys.argv[1:5]
def die(msg):
    sys.stderr.write(msg)
    sys.exit(1)
flags = os.O_WRONLY | getattr(os, "O_CLOEXEC", 0)
if kind == "block":
    flags |= os.O_EXCL
try:
    if busy == "1":
        raise OSError(errno.EBUSY, os.strerror(errno.EBUSY))
    fd = os.open(dev, flags)
except OSError as e:
    if e.errno == errno.EBUSY:
        die(dev + " is busy: the exclusive open failed (EBUSY): it or a partition of it is mounted or held")
    die("cannot open " + dev + " for the write: " + str(e.strerror))
mode = os.fstat(fd).st_mode
if kind == "block" and not stat.S_ISBLK(mode):
    die(dev + " is no longer a block device at the open")
if kind != "block" and not stat.S_ISREG(mode):
    die("fixture mode: " + dev + " is not a regular file at the open")
try:
    with open(img, "rb") as src:
        while True:
            buf = src.read(1048576)
            if not buf:
                break
            view = memoryview(buf)
            while view:
                view = view[os.write(fd, view):]
    os.fsync(fd)
    os.close(fd)
except OSError as e:
    die("write to " + dev + " failed: " + str(e.strerror))
'
kind=block busy=0
if [ -n "$fixture" ]; then
	kind='file'
	[ "${PI_SD_FIXTURE_BUSY:-}" != 1 ] || busy=1
fi
echo "writing $image to $dev"
err=$(python3 -I -c "$excl_write_py" "$img" "$dev" "$kind" "$busy" 2>&1) || refuse "$err"
if [ "$kind" = block ]; then ok "wrote $image to $dev through one exclusive open"; else ok "wrote $image to the fixture file $dev"; fi
sync
# The read-back must read the medium, never the page cache the write just
# filled: the device's buffers are flushed and dropped, and the read uses
# direct I/O. A missing blockdev, a failed flush or a failed read is a FAIL.
err=$(blockdev --flushbufs "$dev" 2>&1) || refuse "blockdev --flushbufs $dev failed: $err"
ok "flushed the buffers of $dev"
# head drains its input, so dd never dies of SIGPIPE and its own exit status
# decides; pipefail makes a failed dd, head or sha256sum fail the read.
blocks=$(((len + 1048575) / 1048576))
got=
sum=$(
	set -o pipefail
	dd if="$dev" iflag=direct bs=1048576 count="$blocks" 2>/dev/null |
		{ head -c "$len" && cat >/dev/null; } | sha256sum
) || refuse "read-back of $dev with direct I/O failed (dd iflag=direct exited non-zero)"
read -r got _ <<<"$sum"
[ "$got" = "$want" ] || refuse "read-back of the first $len bytes of $dev does not match SHA256SUMS"
ok "read-back of $dev matches SHA256SUMS"
echo "SUMMARY $me: PASS"
