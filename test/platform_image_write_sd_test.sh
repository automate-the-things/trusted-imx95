#!/usr/bin/env bash
# Tests for scripts/platform-image-write-sd.sh (docs/plans/204.md slice 11).
# The device is a plain file and sysfs and mountinfo are a fixture directory
# (PI_SD_FIXTURE_ROOT); no block device is ever opened. The image is random
# bytes made at run time. Every failing case checks the device file unchanged.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

script=$ROOT/scripts/platform-image-write-sd.sh
img_name=trusted-imx95-image-imx95.rootfs.wic
dbg_name=trusted-imx95-image-debug-imx95.rootfs.wic
len=300000

# hash FILE: its SHA-256.
hash() {
	local h
	read -r h _ < <(sha256sum <"$1")
	printf '%s' "$h"
}

# flip FILE OFFSET: replace the byte at OFFSET with its complement.
flip() {
	local b
	b=$(od -An -tu1 -j "$2" -N 1 "$1")
	printf '%b' "\\0$(printf '%03o' $((b ^ 255)))" | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null
}

# disk SYSDIR MAJMIN REMOVABLE: a whole-disk sysfs entry of 2048 sectors.
disk() {
	mkdir -p "$1"
	echo "$2" >"$1/dev"
	echo "$3" >"$1/removable"
	echo 0 >"$1/ro"
	echo 2048 >"$1/size"
}

# mkfx DIR: a fixture root with an output directory (the image, the debug
# image, a compressed copy, a bmap and SHA256SUMS), a removable disk sdz with
# one partition sdz1, an empty-ish mountinfo and the device file dev/sdz.
mkfx() {
	local fx=$1
	mkdir -p "$fx/out" "$fx/dev" "$fx/proc/self" "$fx/sys/class/block"
	head -c "$len" /dev/urandom >"$fx/out/$img_name"
	head -c 1000 /dev/urandom >"$fx/out/$dbg_name"
	head -c 100 /dev/urandom >"$fx/out/$img_name.zst"
	echo bmap >"$fx/out/$img_name.bmap"
	(cd "$fx/out" && sha256sum -- * >SHA256SUMS)
	disk "$fx/sys/class/block/sdz" 8:16 1
	mkdir -p "$fx/sys/class/block/sdz/sdz1"
	echo 8:17 >"$fx/sys/class/block/sdz/sdz1/dev"
	echo 1 >"$fx/sys/class/block/sdz/sdz1/partition"
	echo '21 1 259:2 / / rw,relatime shared:1 - ext4 /dev/nvme0n1p2 rw' >"$fx/proc/self/mountinfo"
	head -c 1048576 /dev/zero >"$fx/dev/sdz"
}

# write FX DEV [args...]: run the writer in fixture mode on FX's output.
write() {
	local fx=$1 d=$2
	shift 2
	run env PATH="$okbin:$PATH" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d" "$@"
}

# refused NAME RC DEV SUBSTRING: the last run exited RC with SUBSTRING and DEV
# still has the hash it had in $before.
refused() {
	local name=$1 rc=$2 d=$3 s=$4
	expect_rc "$name" "$rc" || return 0
	expect_out "$name" "$s" || return 0
	if [ "$rc" = 1 ]; then expect_out "$name" "SUMMARY platform-image-write-sd: FAIL" || return 0; fi
	[ "$(hash "$d")" = "$before" ] || {
		fail "$name" "the device file changed"
		return 0
	}
	pass "$name"
}

n=0
# fresh: a new fixture in $fx, its device in $d and the device hash in $before.
fresh() {
	n=$((n + 1))
	fx=$TMP_ROOT/fx$n
	mkfx "$fx"
	d=$fx/dev/sdz
	before=$(hash "$d")
}

# Stand-ins on PATH for every fixture run. A fixture device is a plain file:
# blockdev --flushbufs on it would fail and a tmpfs file may refuse O_DIRECT,
# so the stand-in blockdev notes its arguments and succeeds, and the stand-in
# dd notes iflag=direct, drops it and runs the real dd. PI_SD_TEST_LOG, when
# set, receives the notes.
PI_SD_TEST_DD=$(command -v dd)
export PI_SD_TEST_DD
okbin=$TMP_ROOT/okbin
mkdir -p "$okbin"
cat >"$okbin/blockdev" <<'EOF'
#!/bin/sh
[ -z "${PI_SD_TEST_LOG:-}" ] || echo "blockdev $*" >>"$PI_SD_TEST_LOG"
exit 0
EOF
cat >"$okbin/dd" <<'EOF'
#!/bin/sh
for a; do
	shift
	case $a in
	iflag=direct) [ -z "${PI_SD_TEST_LOG:-}" ] || echo "dd iflag=direct" >>"$PI_SD_TEST_LOG" ;;
	*) set -- "$@" "$a" ;;
	esac
done
exec "$PI_SD_TEST_DD" "$@"
EOF
chmod +x "$okbin/blockdev" "$okbin/dd"
PI_SD_TEST_OKDD=$okbin/dd
export PI_SD_TEST_OKDD

if [ -f "$script" ]; then pass "the writer script exists"; else fail "the writer script exists" "missing $script"; fi

# --- Passing cases -------------------------------------------------------------
fresh
write "$fx" "$d"
check "writes the image and reads it back" 0 "read-back of $d matches SHA256SUMS" "SUMMARY platform-image-write-sd: PASS"
got=
read -r got _ < <(head -c "$len" "$d" | sha256sum)
expect "the device starts with the image bytes, not the debug image" [ "$got" = "$(hash "$fx/out/$img_name")" ]
expect "the device keeps its length" [ "$(stat -c %s "$d")" = 1048576 ]

fresh
write "$fx" "$d" --image "$dbg_name"
check "--image names the debug image" 0 "$dbg_name matches SHA256SUMS" "SUMMARY platform-image-write-sd: PASS"

fresh
mv "$fx/sys/class/block/sdz" "$fx/sys/class/block/mmcblk1"
echo 0 >"$fx/sys/class/block/mmcblk1/removable"
mkdir -p "$fx/sys/class/block/mmcblk1/device"
echo SD >"$fx/sys/class/block/mmcblk1/device/type"
mv "$d" "$fx/dev/mmcblk1"
d=$fx/dev/mmcblk1
write "$fx" "$d"
check "an mmcblk device of type SD counts as removable" 0 "is removable (an SD card)" "SUMMARY platform-image-write-sd: PASS"

# --- Refusal 1: the image hash ---------------------------------------------------
fresh
flip "$fx/out/$img_name" 100
write "$fx" "$d"
refused "refusal 1: an image whose hash is not in SHA256SUMS" 1 "$d" "is not the one SHA256SUMS lists"

fresh
(cd "$fx/out" && sha256sum -- "$dbg_name" >SHA256SUMS)
write "$fx" "$d"
refused "refusal 1: SHA256SUMS lacks the image" 1 "$d" "SHA256SUMS does not list $img_name"

fresh
rm "$fx/out/SHA256SUMS"
write "$fx" "$d"
refused "refusal 1: no SHA256SUMS" 1 "$d" "SHA256SUMS is missing or unreadable"

# --- Refusal 2: not a block device -----------------------------------------------
fresh
run env -u PI_SD_FIXTURE_ROOT bash "$script" --out "$fx/out" --device "$d"
refused "refusal 2: a regular file outside fixture mode" 1 "$d" "is not a block device"

# --- Refusal 3: a partition --------------------------------------------------------
fresh
head -c 1048576 /dev/zero >"$fx/dev/sdz1"
d=$fx/dev/sdz1
before=$(hash "$d")
ln -s sdz/sdz1 "$fx/sys/class/block/sdz1"
write "$fx" "$d"
refused "refusal 3: a partition, not a whole disk" 1 "$d" "is a partition, not a whole disk"

# --- Refusal 4: eMMC boot partition, RPMB, eMMC ----------------------------------
for node in mmcblk0boot0 mmcblk0rpmb; do
	fresh
	cp "$d" "$fx/dev/$node"
	d=$fx/dev/$node
	disk "$fx/sys/class/block/$node" 179:8 1
	write "$fx" "$d"
	refused "refusal 4: the $node node by name" 1 "$d" "is an eMMC boot-partition or RPMB node"
done

fresh
cp "$d" "$fx/dev/mmcblk0"
d=$fx/dev/mmcblk0
disk "$fx/sys/class/block/mmcblk0" 179:0 1
mkdir -p "$fx/sys/class/block/mmcblk0/device"
echo MMC >"$fx/sys/class/block/mmcblk0/device/type"
write "$fx" "$d"
refused "refusal 4: an MMC device of type MMC (eMMC)" 1 "$d" "is an eMMC (device/type MMC)"

# --- Refusal 5: not removable --------------------------------------------------------
fresh
echo 0 >"$fx/sys/class/block/sdz/removable"
write "$fx" "$d"
refused "refusal 5: removable is 0" 1 "$d" "does not report sdz removable"

fresh
rm "$fx/sys/class/block/sdz/removable"
write "$fx" "$d"
refused "refusal 5: removable unreadable" 1 "$d" "does not report sdz removable"

# --- Refusal 6: read-only ----------------------------------------------------------
fresh
echo 1 >"$fx/sys/class/block/sdz/ro"
write "$fx" "$d"
refused "refusal 6: a read-only device" 1 "$d" "is read-only"

# --- Refusal 7: mounted ------------------------------------------------------------
fresh
echo '30 21 8:17 / /media/card rw,relatime - vfat /dev/sdz1 rw' >>"$fx/proc/self/mountinfo"
write "$fx" "$d"
refused "refusal 7: a mounted partition of the device (major:minor)" 1 "$d" "is mounted on /media/card (8:17)"

fresh
echo '30 21 0:99 / /media/card rw,relatime - vfat /dev/sdz1 rw' >>"$fx/proc/self/mountinfo"
write "$fx" "$d"
refused "refusal 7: a mounted partition of the device (source path)" 1 "$d" "/dev/sdz1 is mounted on /media/card"

fresh
echo '30 21 8:16 / /mnt rw - ext4 /dev/sdz rw' >>"$fx/proc/self/mountinfo"
write "$fx" "$d"
refused "refusal 7: the whole device mounted" 1 "$d" "is mounted on /mnt"

fresh
rm "$fx/proc/self/mountinfo"
write "$fx" "$d"
refused "refusal 7: mountinfo unreadable" 1 "$d" "cannot read"

fresh
mkdir -p "$fx/sys/class/block/sdz/sdz1/holders" "$fx/sys/class/block/dm-0"
ln -s ../../../dm-0 "$fx/sys/class/block/sdz/sdz1/holders/dm-0"
echo '30 21 253:0 / /media/crypt rw,relatime - ext4 /dev/mapper/card rw' >>"$fx/proc/self/mountinfo"
write "$fx" "$d"
refused "refusal 7: a partition held by a mounted dm volume" 1 "$d" "sdz1 is held by dm-0"

fresh
mkdir -p "$fx/sys/class/block/sdz/holders"
ln -s ../../dm-1 "$fx/sys/class/block/sdz/holders/dm-1"
write "$fx" "$d"
refused "refusal 7: a disk with a holder and no mount" 1 "$d" "sdz is held by dm-1"

# --- Refusal 8: too small ------------------------------------------------------------
fresh
echo 100 >"$fx/sys/class/block/sdz/size"
write "$fx" "$d"
refused "refusal 8: a device smaller than the image" 1 "$d" "is smaller than $img_name"

# An image given as a symlink: the target is sized, hashed and written.
fresh
mkdir -p "$fx/store"
mv "$fx/out/$img_name" "$fx/store/$img_name"
ln -s "../store/$img_name" "$fx/out/$img_name"
echo 100 >"$fx/sys/class/block/sdz/size"
write "$fx" "$d"
refused "refusal 8: a symlinked image larger than the device" 1 "$d" "is smaller than $img_name ($len bytes)"

fresh
mkdir -p "$fx/store"
mv "$fx/out/$img_name" "$fx/store/$img_name"
ln -s "../store/$img_name" "$fx/out/$img_name"
write "$fx" "$d"
check "a symlinked image is written and read back in full" 0 "$img_name matches SHA256SUMS ($len bytes)" "read-back of $d matches SHA256SUMS"
got=
read -r got _ < <(head -c "$len" "$d" | sha256sum)
expect "the device starts with the symlink target's bytes" [ "$got" = "$(hash "$fx/store/$img_name")" ]

# --- Read-back mismatch ----------------------------------------------------------
fresh
bin=$TMP_ROOT/bin
mkdir -p "$bin"
cat >"$bin/sync" <<'EOF'
#!/bin/sh
# Stand-in sync: corrupts the device file after the write. The byte is the
# complement of the image's byte, so a second call leaves it corrupt.
b=$(od -An -tu1 -j 10 -N 1 "$PI_SD_TEST_IMAGE")
printf '%b' "\\0$(printf '%03o' $((b ^ 255)))" | dd of="$PI_SD_TEST_CORRUPT" bs=1 seek=10 conv=notrunc 2>/dev/null
EOF
chmod +x "$bin/sync"
run env PATH="$bin:$okbin:$PATH" PI_SD_TEST_CORRUPT="$d" PI_SD_TEST_IMAGE="$fx/out/$img_name" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
check "a read-back mismatch fails" 1 "does not match SHA256SUMS" "SUMMARY platform-image-write-sd: FAIL"

# --- The flush and the direct-I/O read-back ---------------------------------------
# nopass NAME: the last run printed no PASS summary.
nopass() {
	expect "$1: no PASS summary" [ "${OUT#*"SUMMARY platform-image-write-sd: PASS"}" = "$OUT" ]
}

fresh
log=$TMP_ROOT/log$n
run env PATH="$okbin:$PATH" PI_SD_TEST_LOG="$log" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
check "the read-back follows a flush" 0 "flushed the buffers of $d" "SUMMARY platform-image-write-sd: PASS"
logged=$(cat "$log" 2>/dev/null)
expect "blockdev --flushbufs runs on the device" [ "${logged#*"blockdev --flushbufs $d"}" != "$logged" ]
expect "the read-back uses dd iflag=direct" [ "${logged#*dd iflag=direct}" != "$logged" ]

fresh
failbin=$TMP_ROOT/failbin
mkdir -p "$failbin"
cat >"$failbin/blockdev" <<'EOF'
#!/bin/sh
echo "flush refused" >&2
exit 1
EOF
chmod +x "$failbin/blockdev"
run env PATH="$failbin:$okbin:$PATH" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
check "a failed flush fails" 1 "blockdev --flushbufs $d failed: flush refused" "SUMMARY platform-image-write-sd: FAIL"
nopass "a failed flush fails"

# A PATH with every tool the writer needs except blockdev.
fresh
noblk=$TMP_ROOT/noblk
mkdir -p "$noblk"
for tool in bash cat head readlink sha256sum stat sync; do
	ln -sf "$(command -v "$tool")" "$noblk/$tool"
done
cp "$okbin/dd" "$noblk/dd"
run env PATH="$noblk" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
check "a missing blockdev fails" 1 "blockdev is not installed" "SUMMARY platform-image-write-sd: FAIL"
nopass "a missing blockdev fails"

# The read-back dd delivers every byte and then exits non-zero: its exit status,
# not only the hash, decides.
fresh
rdbin=$TMP_ROOT/rdbin
mkdir -p "$rdbin"
cat >"$rdbin/dd" <<'EOF'
#!/bin/sh
case " $* " in
*" iflag=direct "*)
	"$PI_SD_TEST_OKDD" "$@"
	echo "dd: read error" >&2
	exit 1
	;;
esac
exec "$PI_SD_TEST_OKDD" "$@"
EOF
chmod +x "$rdbin/dd"
run env PATH="$rdbin:$okbin:$PATH" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
check "a failed read-back dd fails" 1 "read-back of $d with direct I/O failed" "SUMMARY platform-image-write-sd: FAIL"
nopass "a failed read-back dd fails"

# --- In use as swap -----------------------------------------------------------------
fresh
printf 'Filename\tType\tSize\tUsed\tPriority\n/dev/sdz1 partition\t1024\t0\t-2\n' >"$fx/proc/swaps"
write "$fx" "$d"
refused "refusal 7: a partition of the device in use as swap" 1 "$d" "/dev/sdz1 is in use as swap"

# --- Refusal 7: busy at the write ---------------------------------------------
# A mount can appear between the checks above and the write. The write goes
# through one exclusive open (O_EXCL) of the device, which the kernel refuses
# with EBUSY while it or a partition of it is mounted or held. A fixture
# device is a plain file, so PI_SD_FIXTURE_BUSY=1 (honoured in fixture mode
# only) makes that open fail with EBUSY.
fresh
run env PATH="$okbin:$PATH" PI_SD_FIXTURE_BUSY=1 PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
refused "refusal 7: a device that becomes busy before the write" 1 "$d" "$d is busy: the exclusive open failed (EBUSY)"
nopass "refusal 7: a device that becomes busy before the write"

# The exclusive writer is python3: without it nothing is written.
fresh
nopy=$TMP_ROOT/nopy
mkdir -p "$nopy"
for tool in bash cat head readlink sha256sum stat sync; do
	ln -sf "$(command -v "$tool")" "$nopy/$tool"
done
cp "$okbin/dd" "$okbin/blockdev" "$nopy/"
run env PATH="$nopy" PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d"
refused "a missing python3 writes nothing" 1 "$d" "python3 is not installed"
nopass "a missing python3 writes nothing"

# --- Image selection ---------------------------------------------------------------
fresh
rm "$fx/out/$img_name" "$fx/out/$dbg_name"
(cd "$fx/out" && sha256sum -- * >SHA256SUMS)
write "$fx" "$d"
refused "a compressed-only output directory is refused" 1 "$d" "no uncompressed trusted-imx95-image*.wic"

fresh
write "$fx" "$d" --image "$img_name.zst"
refused "--image never takes a compressed image" 2 "$d" "must name an uncompressed .wic"

fresh
write "$fx" "$d" --image "$img_name.bmap"
refused "--image never takes a bmap" 2 "$d" "must name an uncompressed .wic"

fresh
cp "$fx/out/$img_name" "$fx/out/trusted-imx95-image-other.rootfs.wic"
(cd "$fx/out" && sha256sum -- * >SHA256SUMS)
write "$fx" "$d"
refused "two candidate images without --image" 2 "$d" "more than one image"

# --- Fixture mode confinement --------------------------------------------------
fresh
mkdir -p "$TMP_ROOT/outside$n"
cp "$d" "$TMP_ROOT/outside$n/sdz"
d=$TMP_ROOT/outside$n/sdz
write "$fx" "$d"
refused "fixture mode: a device outside the fixture root" 1 "$d" "lies outside PI_SD_FIXTURE_ROOT"

fresh
mkdir -p "$TMP_ROOT/outside$n"
cp "$d" "$TMP_ROOT/outside$n/sdz"
rm "$d"
ln -s "$TMP_ROOT/outside$n/sdz" "$d"
d=$TMP_ROOT/outside$n/sdz
write "$fx" "$fx/dev/sdz"
refused "fixture mode: a link inside the root to a file outside it" 1 "$d" "lies outside PI_SD_FIXTURE_ROOT"

# --- Usage errors ------------------------------------------------------------------
fresh
run env PI_SD_FIXTURE_ROOT="$fx" bash "$script" --device "$d"
refused "usage: no --out" 2 "$d" "no output directory"
run env PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out"
refused "usage: no --device" 2 "$d" "no device"
run env PI_SD_FIXTURE_ROOT="$fx" bash "$script" --out "$fx/out" --device "$d" --bogus
refused "usage: an unknown argument" 2 "$d" "unknown argument"
run make -s -C "$ROOT" platform-image-write-sd OUT="$fx/out" PI_SD_DEVICE=
refused "make: PI_SD_DEVICE unset" 2 "$d" "set PI_SD_DEVICE"
run make -s -C "$ROOT" platform-image-write-sd OUT= PI_SD_DEVICE="$d"
refused "make: OUT unset" 2 "$d" "set OUT"

# OUT, PI_SD_DEVICE and PI_SD_IMAGE reach the writer as literal arguments, never
# as shell source: a double quote, a space and ;touch ...; in a value run no
# command (the marker would land in the make directory). A command-line value
# holding a dollar sign is refused before anything runs; the same value from the
# environment is passed on as it is. Every device is the fixture's plain file.
wmark=pi-sd-meta-marker
rm -f "$ROOT/$wmark"
no_wmark() {
	if [ -e "$ROOT/$wmark" ]; then
		rm -f "$ROOT/$wmark"
		fail "$1: no command ran" "$wmark exists"
	else
		pass "$1: no command ran"
	fi
}
mwrite() { run env PATH="$okbin:$PATH" PI_SD_FIXTURE_ROOT="$fx" make -s -C "$ROOT" platform-image-write-sd "$@"; }
fresh
odd="$fx/o\" ;touch $wmark; \`touch $wmark\` \"x"
mwrite OUT="$odd" PI_SD_DEVICE="$d"
refused "make: an OUT with shell syntax is one literal path" 2 "$d" "--out is not a directory: $odd"
no_wmark "make: an OUT with shell syntax"
mwrite OUT="$fx/out" PI_SD_DEVICE="$d" PI_SD_IMAGE="i\" ;touch $wmark; \`touch $wmark\` \"m.wic"
refused "make: a PI_SD_IMAGE with shell syntax is one literal name" nonzero "$d" "i\" ;touch $wmark; \`touch $wmark\` \"m.wic"
no_wmark "make: a PI_SD_IMAGE with shell syntax"
ds="$fx/dev/s\$(touch $wmark)z"
run make -s -C "$ROOT" platform-image-write-sd OUT="$fx/out" PI_SD_DEVICE="$ds"
refused "make: a command-line PI_SD_DEVICE with a dollar sign is refused" 2 "$d" "a command-line PI_SD_DEVICE holding a dollar sign is refused"
no_wmark "make: a command-line PI_SD_DEVICE with a dollar sign"
run make -s -C "$ROOT" platform-image-write-sd OUT="$ds" PI_SD_DEVICE="$d"
refused "make: a command-line OUT with a dollar sign is refused" 2 "$d" "a command-line OUT holding a dollar sign is refused"
no_wmark "make: a command-line OUT with a dollar sign"
run make -s -C "$ROOT" platform-image-write-sd OUT="$fx/out" PI_SD_DEVICE="$d" PI_SD_IMAGE="\$(touch $wmark).wic"
refused "make: a command-line PI_SD_IMAGE with a dollar sign is refused" 2 "$d" "a command-line PI_SD_IMAGE holding a dollar sign is refused"
no_wmark "make: a command-line PI_SD_IMAGE with a dollar sign"
mv "$fx/out" "$odd"
mwrite OUT="$odd" PI_SD_DEVICE="$d"
check "make: an OUT with shell syntax is written" 0 "SUMMARY platform-image-write-sd: PASS"
no_wmark "make: an OUT with shell syntax, written"
fresh
dso="$fx/o\$(touch $wmark)d"
mv "$fx/out" "$dso"
run env PATH="$okbin:$PATH" PI_SD_FIXTURE_ROOT="$fx" OUT="$dso" PI_SD_DEVICE="$d" make -s -C "$ROOT" platform-image-write-sd
check "make: an environment OUT with a dollar sign is written" 0 "SUMMARY platform-image-write-sd: PASS"
no_wmark "make: an environment OUT with a dollar sign"

finish
