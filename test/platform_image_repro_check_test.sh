#!/usr/bin/env bash
# Offline tests of scripts/platform-image-repro-check.sh and its make target, on synthetic deploy
# directories (no bitbake, no board). Each .wic carries a real GPT, written at run time; the check
# reads it with platform-image-wic-layout.py entries, and no sfdisk is called.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

chk=$ROOT/scripts/platform-image-repro-check.sh
wt=$(mktemp -d)
trap 'rm -rf "$wt" "$TMP_ROOT"' EXIT
mkdir -p "$wt/bin"
# A poisoned sfdisk first on PATH: any call leaves a mark the cases below look for.
# shellcheck disable=SC2016 # the stand-in's own $ words
printf '#!/bin/sh\n: >"%s"\nexit 97\n' "$wt/sfdisk-called" >"$wt/bin/sfdisk"
chmod +x "$wt/bin/sfdisk"

# mkgpt.py IMAGE NAME:START:SECTORS...: write a protective MBR and primary and backup GPT headers
# and entry arrays (128 x 128 bytes, 512-byte sectors) into IMAGE in place, as the builder in
# test/platform_image_wic_layout_test.sh does.
cat >"$wt/mkgpt.py" <<'PY'
import os, struct, sys, uuid, zlib

out, parts = sys.argv[1], [p.split(":") for p in sys.argv[2:]]
S, N = 512, 128
total = os.path.getsize(out) // S
last = total - 1
linux = uuid.UUID("0fc63daf-8483-4772-8e79-3d69d8477de4").bytes_le
disk = uuid.UUID("3f6c1d52-0a1b-4c2d-8e3f-000000000000").bytes_le
ents = bytearray(N * 128)
for i, (name, start, sectors) in enumerate(parts):
    s, c = int(start), int(sectors)
    struct.pack_into("<16s16sQQQ72s", ents, i * 128, linux, uuid.UUID(int=i + 1).bytes_le,
                     s, s + c - 1, 0, name.encode("utf-16-le"))
ecrc = zlib.crc32(ents)


def header(my, alt, at):
    h = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0,
                              my, alt, 34, total - 34, disk, at, N, 128, ecrc))
    struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)))
    return h


mbr = bytearray(S)
mbr[446 + 4] = 0xEE
struct.pack_into("<II", mbr, 446 + 8, 1, total - 1)
mbr[510:512] = b"\x55\xaa"
barr = last - N // 4
with open(out, "r+b") as f:
    for at, data in ((0, mbr), (S, header(1, last, 2)), (2 * S, ents), (barr * S, ents),
                     (last * S, header(last, 1, barr))):
        f.seek(at)
        f.write(data)
PY

has() { grep -qF -- "$2" "$1"; }

# mk DIR [VAR=value ...]: one synthetic deploy directory. Knobs: TEE TA IMG DTB BOOT DATA MEMBER MODE ETC ROOT
# (the content of each; ROOT, the wic root partition, is the allowed difference), WICZ=gz|plain, NOTEE=1 (omit tee.bin),
# GPT (the entries, NAME:START:SECTORS in 512-byte sectors).
mk() {
	local d=$1 k v
	shift
	local TEE=tee TA=ta IMG=img DTB=dtb BOOT=boot DATA=data MEMBER=hello MODE=644 ETC=etc-A ROOT=root-A WICZ=plain TARZ=gz NOTEE=0
	local GPT="boot:2048:2048 root:4096:2048 tee-data:6144:2048"
	for kv in "$@"; do k=${kv%%=*}; v=${kv#*=}; printf -v "$k" '%s' "$v"; done
	rm -rf "$d"
	mkdir -p "$d/optee-ftpm" "$wt/stage"
	printf '%s' "$TA" >"$d/optee-ftpm/bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf"
	[ "$NOTEE" = 1 ] || printf '%s' "$TEE" >"$d/tee.bin"
	printf '%s' "$IMG" >"$d/Image"
	printf '%s' "$DTB" >"$d/imx95-19x19-frdm-pro.dtb"
	local w=$d/img.rootfs-20250101.wic
	truncate -s 5M "$w"
	# shellcheck disable=SC2086 # GPT is a word list of NAME:START:SECTORS
	python3 -I -B "$wt/mkgpt.py" "$w" $GPT
	printf '%s' "$BOOT" | dd of="$w" bs=1 seek=$((2048 * 512)) conv=notrunc 2>/dev/null
	printf '%s' "$ROOT" | dd of="$w" bs=1 seek=$((4096 * 512)) conv=notrunc 2>/dev/null
	printf '%s' "$DATA" | dd of="$w" bs=1 seek=$((6144 * 512)) conv=notrunc 2>/dev/null
	if [ "$WICZ" = gz ]; then gzip -n "$w"; fi
	if [ "$WICZ" = both ]; then gzip -nk "$w"; fi
	rm -rf "$wt/stage"
	mkdir -p "$wt/stage/etc" "$wt/stage/usr/bin"
	printf '%s' "$ETC" >"$wt/stage/etc/issue"
	printf '%s' "$MEMBER" >"$wt/stage/usr/bin/tool"
	chmod "$MODE" "$wt/stage/usr/bin/tool"
	ln -s tool "$wt/stage/usr/bin/link"
	tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C "$wt/stage" -cf "$d/img.rootfs-20250101.tar" .
	if [ "$TARZ" = both ]; then gzip -nk "$d/img.rootfs-20250101.tar"; elif [ "$TARZ" = gz ]; then gzip -n "$d/img.rootfs-20250101.tar"; fi
}
# run DIR_A DIR_B: sets rc and the output file
run() { rc=0; PATH="$wt/bin:$PATH" bash "$chk" "$1" "$2" >"$wt/out" 2>&1 || rc=$?; [ -z "${REPRO_TEST_DEBUG:-}" ] || cp "$wt/out" "/tmp/repro-out.$((++nrun))"; }
nrun=0

mk "$wt/a"
mk "$wt/b"
run "$wt/a" "$wt/b"
expect "identical inputs: exit 0" test "$rc" -eq 0
expect "identical inputs: one line per artefact" test "$(grep -c '^OK ' "$wt/out")" -ge 7
mk "$wt/b" ROOT=root-B
run "$wt/a" "$wt/b"
expect "only the wic root partition differs (compared from the archive): exit 0" test "$rc" -eq 0
# No member is exempt: the image carries no per-build identity file.
mk "$wt/b" ETC=etc-B
run "$wt/a" "$wt/b"
expect "an /etc member differs: exit nonzero" test "$rc" -ne 0
expect "an /etc member differs: names the member" has "$wt/out" "first differing member: etc/issue"
mk "$wt/b" WICZ=gz
run "$wt/a" "$wt/b"
expect "a compressed wic on one side still matches" test "$rc" -eq 0

# The GPT entries, read from each image's own table.
expect "equal GPTs: the entries line" has "$wt/out" "OK    wic GPT entries (names, starts, sizes)"
# gptcase NAME GPT NEEDLE...: B's GPT differs from A's; must fail and print each NEEDLE.
gptcase() {
	local name=$1 n
	mk "$wt/b" "GPT=$2"
	shift 2
	run "$wt/a" "$wt/b"
	expect "$name: exit nonzero" test "$rc" -ne 0
	for n in "$@"; do expect "$name: prints '$n'" has "$wt/out" "$n"; done
}
gptcase "moved partition" "boot:2048:2048 root:4096:2048 tee-data:6400:2048" \
	"DIFF  wic GPT entries differ" "tee-data 6400 2048 512"
gptcase "resized partition" "boot:2048:2048 root:4096:2048 tee-data:6144:1024" \
	"DIFF  wic GPT entries differ" "tee-data 6144 1024 512"
gptcase "renamed partition" "boot:2048:2048 root:4096:2048 tee-store:6144:2048" \
	"DIFF  wic GPT entries differ" "tee-store 6144 2048 512" "DIFF  wic partition tee-data: not in the GPT of both images"
mk "$wt/b"
printf 'X' | dd of="$wt/b/img.rootfs-20250101.wic" bs=1 seek=$((512 + 16)) conv=notrunc 2>/dev/null
run "$wt/a" "$wt/b"
expect "corrupt GPT header: exit nonzero" test "$rc" -ne 0
expect "corrupt GPT header: named" has "$wt/out" "DIFF  wic: b has no usable GPT"
expect "corrupt GPT header: the reader's reason" has "$wt/out" "NOTE  wic b: FAIL primary GPT header: header CRC mismatch"
expect "the poisoned sfdisk was never called" test ! -e "$wt/sfdisk-called"
# With no sfdisk anywhere on PATH: every PATH directory holding one is left out.
nosf=
IFS=: read -ra pdirs <<<"$PATH"
for d in "${pdirs[@]}"; do [ -x "$d/sfdisk" ] || nosf=${nosf:+$nosf:}$d; done
mk "$wt/b"
rc=0
PATH=$nosf bash "$chk" "$wt/a" "$wt/b" >"$wt/out" 2>&1 || rc=$?
expect "no sfdisk on PATH: the test PATH has none" test -z "$(PATH=$nosf command -v sfdisk || true)"
expect "no sfdisk on PATH: identical inputs exit 0" test "$rc" -eq 0
expect "no sfdisk on PATH: the GPT entries compared" has "$wt/out" "OK    wic GPT entries (names, starts, sizes)"

# diffcase NAME VAR=value NEEDLE: B differs from A in one knob; must fail and name NEEDLE with both digests.
diffcase() {
	mk "$wt/b" "$2"
	run "$wt/a" "$wt/b"
	expect "$1: exit nonzero" test "$rc" -ne 0
	expect "$1: names the artefact" has "$wt/out" "$3"
	expect "$1: prints both digests" grep -Eq 'A=[0-9a-f]{64} B=[0-9a-f]{64}' "$wt/out"
}
diffcase "tee.bin" TEE=other "DIFF  tee.bin"
diffcase "TA ELF" TA=other "bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf"
diffcase "Image" IMG=other "DIFF  Image"
diffcase "dtb" DTB=other "imx95-19x19-frdm-pro.dtb"
diffcase "boot partition byte" BOOT=bXot "wic partition boot"
diffcase "tee-data partition byte" DATA=dXta "wic partition tee-data"
mk "$wt/b" MEMBER=other
run "$wt/a" "$wt/b"
expect "rootfs member content: exit nonzero" test "$rc" -ne 0
expect "rootfs member content: names the member" has "$wt/out" "first differing member: usr/bin/tool"
mk "$wt/b" MODE=755
run "$wt/a" "$wt/b"
expect "rootfs member mode: exit nonzero" test "$rc" -ne 0
expect "rootfs member mode: names the member" has "$wt/out" "first differing member: usr/bin/tool"
mk "$wt/b" NOTEE=1
run "$wt/a" "$wt/b"
expect "missing artefact: exit nonzero" test "$rc" -ne 0
expect "missing artefact: named" has "$wt/out" "tee.bin: missing in B"
run "$wt/b" "$wt/a"
expect "missing artefact on side A: named" has "$wt/out" "tee.bin: missing in A"

# A real deploy directory holds each .dtb as a dated copy (the build's DATETIME at the end of its
# name, so the name differs between builds) and an undated name that links to it.
# dated DIR STAMP: move DIR's .dtb to its dated name and link the undated name to it
dated() { mv "$1/imx95-19x19-frdm-pro.dtb" "$1/imx95-19x19-frdm-pro--6.18-r0-m-$2.dtb" && ln -s "imx95-19x19-frdm-pro--6.18-r0-m-$2.dtb" "$1/imx95-19x19-frdm-pro.dtb"; }
mk "$wt/a"
mk "$wt/b"
dated "$wt/a" 20250101000000
dated "$wt/b" 20380119031407
run "$wt/a" "$wt/b"
expect "dated dtb copies behind undated links: exit 0" test "$rc" -eq 0
expect "dated dtb copies behind undated links: compared by the undated name" has "$wt/out" "OK    imx95-19x19-frdm-pro.dtb"
expect "dated dtb copies behind undated links: no dated name reported" test "$(grep -c -- '-r0-m-' "$wt/out")" -eq 0
mk "$wt/b" DTB=other
dated "$wt/b" 20380119031407
run "$wt/a" "$wt/b"
expect "dated dtb copies that differ: exit nonzero" test "$rc" -ne 0
expect "dated dtb copies that differ: the undated name is named" has "$wt/out" "DIFF  imx95-19x19-frdm-pro.dtb: A="
mk "$wt/b"
dated "$wt/b" 20380119031407
printf 'x' >"$wt/b/imx95-19x19-frdm-pro--6.18-r0-m-20380119031408.dtb"
run "$wt/a" "$wt/b"
expect "a dated dtb copy no undated name links to: exit nonzero" test "$rc" -ne 0
expect "a dated dtb copy no undated name links to: named" has "$wt/out" "imx95-19x19-frdm-pro--6.18-r0-m-20380119031408.dtb: a dated copy no undated .dtb name links to"
mk "$wt/a"
mk "$wt/b"

# a corrupt compressed archive: the gzip trailer CRC is wrong
mk "$wt/b"
f=$wt/b/img.rootfs-20250101.tar.gz
sz=$(stat -c %s "$f")
printf '\377\377\377\377' | dd of="$f" bs=1 seek=$((sz - 8)) conv=notrunc 2>/dev/null
run "$wt/a" "$wt/b"
expect "corrupt archive: exit nonzero" test "$rc" -ne 0
expect "corrupt archive: refused by name" has "$wt/out" "img.rootfs-20250101.tar.gz) cannot be decompressed"

# several formats of one build are one build; two builds in one directory are not
fmtcase() { # fmtcase NAME "mk knob for A" "mk knob for B" EXPECT (match, or text the output must hold)
	mk "$wt/a" "$2"
	mk "$wt/b" "$3"
	run "$wt/a" "$wt/b"
	if [ "$4" = match ]; then
		expect "$1: exit 0" test "$rc" -eq 0
	else
		expect "$1: exit nonzero" test "$rc" -ne 0
		expect "$1: says why" has "$wt/out" "$4"
	fi
}
fmtcase "wic and wic.gz of equal content" "WICZ=both" "WICZ=plain" match
fmtcase "wic and wic.gz on both sides" "WICZ=both" "WICZ=both" match
fmtcase "rootfs tar and tar.gz of equal content" "TARZ=both" "TARZ=gz" match
fmtcase "rootfs tar and tar.gz on both sides" "TARZ=both" "TARZ=both" match
mk "$wt/a" WICZ=both
mk "$wt/b"
printf 'X' | dd of="$wt/a/img.rootfs-20250101.wic" bs=1 seek=100 conv=notrunc 2>/dev/null
run "$wt/a" "$wt/b"
expect "wic and wic.gz of different content: exit nonzero" test "$rc" -ne 0
expect "wic and wic.gz of different content: names the files" has "$wt/out" "img.rootfs-20250101.wic.gz"
expect "wic and wic.gz of different content: says they differ" has "$wt/out" "differ after decompression"
mk "$wt/a"
mk "$wt/b"
cp "$wt/a/img.rootfs-20250101.wic" "$wt/a/other.rootfs-20250102.wic"
run "$wt/a" "$wt/b"
expect "two wic builds in one directory: exit nonzero" test "$rc" -ne 0
expect "two wic images in one directory: the extra image named, A side only" has "$wt/out" "DIFF  other: wic: in A only, none in $wt/b"
mk "$wt/a"
cp "$wt/a/img.rootfs-20250101.wic" "$wt/a/img.rootfs-20250102.wic"
run "$wt/a" "$wt/b"
expect "two wic files of one image in one directory: exit nonzero" test "$rc" -ne 0
expect "two wic files of one image in one directory: not exactly one" has "$wt/out" "DIFF  wic: not exactly one image in $wt/a"
mk "$wt/a" TARZ=both
mk "$wt/b"
printf 'X' | dd of="$wt/a/img.rootfs-20250101.tar" bs=1 seek=100 conv=notrunc 2>/dev/null
run "$wt/a" "$wt/b"
expect "tar and tar.gz of different content: exit nonzero" test "$rc" -ne 0
expect "tar and tar.gz of different content: says they differ" has "$wt/out" "differ after decompression"
mk "$wt/a" TARZ=plain
mk "$wt/b"
cp "$wt/a/img.rootfs-20250101.tar" "$wt/a/other.rootfs-20250102.tar"
run "$wt/a" "$wt/b"
expect "two rootfs archives in one directory: exit nonzero" test "$rc" -ne 0
expect "two rootfs archives in one directory: the extra image named, A side only" has "$wt/out" "DIFF  other: rootfs archive: in A only, none in $wt/b"
mk "$wt/a" TARZ=plain
cp "$wt/a/img.rootfs-20250101.tar" "$wt/a/img.rootfs-20250102.tar"
run "$wt/a" "$wt/b"
expect "two rootfs archives of one image in one directory: exit nonzero" test "$rc" -ne 0
expect "two rootfs archives of one image in one directory: not exactly one" has "$wt/out" "DIFF  rootfs archive: not exactly one in $wt/a"
mk "$wt/a"

# A PI_DEBUG=1 deploy directory holds two images, each compared by name with its counterpart.
lacks() { ! grep -qF -- "$2" "$1"; }
# mk2 DIR "PROD-ARGS" "DEBUG-ARGS": the production and the debug image (mk's KEY=VALUE word lists),
# each a .wic and a rootfs archive under its deploy name (machine and date parts) with undated links.
mk2() {
	local d=$1 m=imx95-19x19-lpddr5-frdm-pro s=20250101120000 n src x
	# shellcheck disable=SC2086 # word lists of KEY=VALUE
	mk "$wt/dbg" $3
	# shellcheck disable=SC2086
	mk "$d" $2
	for n in trusted-imx95-image trusted-imx95-image-debug; do
		src=$d
		[ "$n" = trusted-imx95-image ] || src=$wt/dbg
		for x in wic tar.gz; do
			mv "$src/img.rootfs-20250101.$x" "$d/$n-$m.rootfs-$s.$x"
			ln -s "$n-$m.rootfs-$s.$x" "$d/$n-$m.rootfs.$x"
		done
	done
	rm -rf "$wt/dbg"
}
P=trusted-imx95-image
D=trusted-imx95-image-debug
mk2 "$wt/a" "" "BOOT=dboot MEMBER=dbg"
mk2 "$wt/b" "" "BOOT=dboot MEMBER=dbg"
run "$wt/a" "$wt/b"
expect "two images per side, matching: exit 0" test "$rc" -eq 0
for n in "$P" "$D"; do
	for l in "wic GPT entries" "wic partition boot" "wic partition tee-data" "rootfs members"; do
		expect "two images per side, matching: OK $n: $l" has "$wt/out" "OK    $n: $l"
	done
done
mk2 "$wt/b" "" "BOOT=dboot MEMBER=dbg2"
run "$wt/a" "$wt/b"
expect "debug rootfs differs: exit nonzero" test "$rc" -ne 0
expect "debug rootfs differs: names the debug image" has "$wt/out" "DIFF  $D: rootfs members differ; first differing member: usr/bin/tool"
expect "debug rootfs differs: production rootfs OK" has "$wt/out" "OK    $P: rootfs members"
expect "debug rootfs differs: no production DIFF" lacks "$wt/out" "DIFF  $P:"
expect "debug rootfs differs: debug wic OK" has "$wt/out" "OK    $D: wic partition boot"
mk2 "$wt/b" "" "BOOT=dboot MEMBER=dbg"
rm "$wt/b/$D"-*
run "$wt/a" "$wt/b"
expect "debug image on one side only: exit nonzero" test "$rc" -ne 0
expect "debug image on one side only: wic DIFF names image and side" has "$wt/out" "DIFF  $D: wic: in A only, none in $wt/b"
expect "debug image on one side only: rootfs DIFF names image and side" has "$wt/out" "DIFF  $D: rootfs archive: in A only, none in $wt/b"
expect "debug image on one side only: production still compared" has "$wt/out" "OK    $P: rootfs members"
run "$wt/b" "$wt/a"
expect "debug image on the other side only: names side B" has "$wt/out" "DIFF  $D: wic: in B only, none in $wt/b"
mk "$wt/a"
mk "$wt/b"

# PAX metadata and device numbers (python tarfile fixtures): identical but for one attribute
fx=$ROOT/test/repro_tar_fixture.py
# ptcase NAME "A-args" "B-args" EXPECT: EXPECT is "match" or the member that must be named
ptcase() {
	mk "$wt/a"; mk "$wt/b"
	# shellcheck disable=SC2086 # word lists of KEY=VALUE
	python3 -I "$fx" "$wt/a/img.rootfs-20250101.tar" $2
	# shellcheck disable=SC2086
	python3 -I "$fx" "$wt/b/img.rootfs-20250101.tar" $3
	rm -f "$wt/a/img.rootfs-20250101.tar.gz" "$wt/b/img.rootfs-20250101.tar.gz"
	run "$wt/a" "$wt/b"
	if [ "$4" = match ]; then
		expect "$1: exit 0" test "$rc" -eq 0
	else
		expect "$1: exit nonzero" test "$rc" -ne 0
		expect "$1: names the member" has "$wt/out" "first differing member: $4"
	fi
}
ptcase "pax fixtures, identical" "xattr=a cap=c acl=u::rw-" "xattr=a cap=c acl=u::rw-" match
ptcase "xattr value" "xattr=one" "xattr=two" usr/bin/tool
ptcase "security.capability value" "cap=AQAA" "cap=AQAB" usr/bin/tool
ptcase "libarchive security.capability value" "lcap=AQAA" "lcap=AQAB" usr/bin/tool
ptcase "xattr present on one side only" "dev=1:3" "xattr=one" usr/bin/tool
ptcase "ACL value" "acl=u::rw-" "acl=u::rwx" usr/bin/tool
ptcase "device major" "dev=1:3" "dev=2:3" dev/null
ptcase "device minor" "dev=1:3" "dev=1:5" dev/null
mk "$wt/a"

# the checker writes nothing to either directory
mk "$wt/b"
before=$(cd "$wt/a" && find . -exec stat -c '%n %a %s %Y' {} + | sort | md5sum)
run "$wt/a" "$wt/b"
after=$(cd "$wt/a" && find . -exec stat -c '%n %a %s %Y' {} + | sort | md5sum)
expect "the checker leaves the deploy directory untouched" test "$before" = "$after"

# A dangling link in a deploy directory is a fault, not an absent image (Tenant on #600).
# dlcase NAME DIR LINK TARGET [KNOB]: LINK (in DIR, A or B) points at a missing TARGET; must fail
# and name LINK. KNOB is an mk KEY=VALUE for both sides.
dlcase() {
	mk "$wt/a" ${5:+"$5"}; mk "$wt/b" ${5:+"$5"}
	ln -s "$4" "$2/$3"
	run "$wt/a" "$wt/b"
	expect "$1: exit 1 (FAIL)" test "$rc" -eq 1
	expect "$1: names the link" has "$wt/out" "DIFF  $3: a dangling link in $2"
	expect "$1: says the target is missing" has "$wt/out" "(its target $4 is missing)"
}
dlcase "dangling .wic link in A" "$wt/a" img.rootfs.wic img.rootfs-gone.wic
dlcase "dangling .wic link in B" "$wt/b" img.rootfs.wic img.rootfs-gone.wic
dlcase "dangling .wic link of another image name" "$wt/a" other-image.rootfs.wic other-image.rootfs-gone.wic
mk "$wt/a"; mk "$wt/b"
ln -s img.rootfs-20250101.wic "$wt/a/img.rootfs.wic"
ln -s img.rootfs-20250101.wic "$wt/b/img.rootfs.wic"
run "$wt/a" "$wt/b"
expect "a valid link to a real .wic: exit 0" test "$rc" -eq 0
expect "a valid link to a real .wic: no dangling DIFF" lacks "$wt/out" "dangling link"
# The same for a rootfs archive (Tenant on #603). mk's default archive is the .tar.gz alone.
dlcase "dangling rootfs .tar link in A" "$wt/a" img.rootfs-20250101.tar img.rootfs-gone.tar
dlcase "dangling rootfs .tar link in B" "$wt/b" img.rootfs-20250101.tar img.rootfs-gone.tar
dlcase "dangling rootfs .tar.gz link" "$wt/a" img.rootfs.tar.gz img.rootfs-gone.tar.gz
dlcase "dangling rootfs .tar.gz link beside a valid .tar of the image" "$wt/b" img.rootfs-20250101.tar.gz img.rootfs-gone.tar.gz TARZ=plain
# A link whose target exists but does not resolve (a loop) fails too, and says so, not "is missing"
# (#603 review). The loop is made at run time in its own mktemp -d directory.
mk "$wt/a"; mk "$wt/b"
lp=$(mktemp -d)
ln -s "$lp/y" "$lp/x"
ln -s "$lp/x" "$lp/y"
ln -s "$lp/x" "$wt/a/img.rootfs.wic"
run "$wt/a" "$wt/b"
rm -rf "$lp"
expect "a link into a symlink loop: exit 1 (FAIL)" test "$rc" -eq 1
expect "a link into a symlink loop: names the link and why" has "$wt/out" "DIFF  img.rootfs.wic: a dangling link in $wt/a (its target $lp/x cannot be resolved)"
expect "a link into a symlink loop: not called missing" lacks "$wt/out" "is missing"
mk "$wt/a"; mk "$wt/b"
ln -s img.rootfs-20250101.tar.gz "$wt/a/img.rootfs.tar.gz"
ln -s img.rootfs-20250101.tar.gz "$wt/b/img.rootfs.tar.gz"
run "$wt/a" "$wt/b"
expect "a valid link beside a real rootfs archive: exit 0" test "$rc" -eq 0
expect "a valid link beside a real rootfs archive: no dangling DIFF" lacks "$wt/out" "dangling link"
# a deploy directory whose only archive name is a link compares as the plain file does
arch() { mkdir -p "$1/store" && mv "$1/img.rootfs-20250101.tar.gz" "$1/store/" && ln -s store/img.rootfs-20250101.tar.gz "$1/img.rootfs-20250101.tar.gz"; }
mk "$wt/a"; mk "$wt/b"
arch "$wt/a"
run "$wt/a" "$wt/b"
expect "the archive only as a valid link: exit 0" test "$rc" -eq 0
expect "the archive only as a valid link: rootfs compared" has "$wt/out" "OK    rootfs members"
mk "$wt/b" MEMBER=other
run "$wt/a" "$wt/b"
expect "the archive only as a valid link, B differs: exit nonzero" test "$rc" -ne 0
expect "the archive only as a valid link, B differs: names the member" has "$wt/out" "first differing member: usr/bin/tool"
expect "the archive only as a valid link, B differs: no dangling DIFF" lacks "$wt/out" "dangling link"
mk "$wt/a"
mk "$wt/b"

# the make target
mrun() { rc=0; PATH="$wt/bin:$PATH" make -s -C "$ROOT" platform-image-repro-check "$@" >"$wt/out" 2>&1 || rc=$?; }
mrun REPRO_A="$wt/a" REPRO_B="$wt/b"
expect "make target: a match exits 0" test "$rc" -eq 0
mk "$wt/b" TEE=other
mrun REPRO_A="$wt/a" REPRO_B="$wt/b"
expect "make target: a mismatch exits nonzero" test "$rc" -ne 0
mrun REPRO_A="$wt/a"
expect "make target: a missing REPRO_B fails" test "$rc" -ne 0
expect "make target: ... with a usage line" has "$wt/out" "usage:"
mrun REPRO_B="$wt/a"
expect "make target: a missing REPRO_A fails" test "$rc" -ne 0
expect "make target: ... with a usage line (A)" has "$wt/out" "usage:"
# REPRO_A and REPRO_B reach the check as literal arguments, never as shell source:
# a double quote, a space and ;touch ...; in a path run no command (the marker would
# land in the make directory). A command-line value holding a dollar sign is refused
# before anything runs; the same path from the environment is passed on as it is.
rmark=pi-repro-meta-marker
rm -f "$ROOT/$rmark"
no_rmark() { expect "$1: no command ran" test ! -e "$ROOT/$rmark"; rm -f "$ROOT/$rmark"; }
mk "$wt/a"
mk "$wt/b"
odd="$wt/a\" ;touch $rmark; \`touch $rmark\` \"b"
mrun REPRO_A="$odd" REPRO_B="$wt/b"
expect "make target: a REPRO_A with shell syntax exits 2" test "$rc" -eq 2
expect "make target: ... naming the literal path" has "$wt/out" "$odd is not a directory"
no_rmark "make target: a REPRO_A with shell syntax"
cp -a "$wt/a" "$odd"
mrun REPRO_A="$odd" REPRO_B="$wt/b"
expect "make target: a REPRO_A with shell syntax is compared (exit 0)" test "$rc" -eq 0
no_rmark "make target: a REPRO_A with shell syntax, compared"
ds="$wt/d\$(touch $rmark)x"
mrun REPRO_A="$wt/a" REPRO_B="$ds"
expect "make target: a command-line REPRO_B with a dollar sign exits 2" test "$rc" -eq 2
expect "make target: ... with the refusal" has "$wt/out" "a command-line REPRO_B holding a dollar sign is refused"
no_rmark "make target: a command-line REPRO_B with a dollar sign"
mrun REPRO_A="$ds" REPRO_B="$wt/b"
expect "make target: a command-line REPRO_A with a dollar sign exits 2" test "$rc" -eq 2
expect "make target: ... with the refusal (A)" has "$wt/out" "a command-line REPRO_A holding a dollar sign is refused"
no_rmark "make target: a command-line REPRO_A with a dollar sign"
cp -a "$wt/b" "$ds"
rc=0
REPRO_A="$wt/a" REPRO_B="$ds" PATH="$wt/bin:$PATH" make -s -C "$ROOT" platform-image-repro-check >"$wt/out" 2>&1 || rc=$?
expect "make target: an environment REPRO_B with a dollar sign is compared (exit 0)" test "$rc" -eq 0
no_rmark "make target: an environment REPRO_B with a dollar sign"

# The wks the image is built with carries fixed identifiers (#160): every part line a fixed
# GPT --uuid, every filesystem part a fixed --fsuuid, the bootloader line a fixed --diskid,
# all distinct; the tee-data partition (the fTPM NV) is one of them. Codex P1 on #158: a
# second wks without them gave the wic image random GUIDs.
# wks_fixed_ids WKS: prints the first defect and returns 1, else returns 0.
wks_fixed_ids() {
	local l n=0 b=0 tee=0 id ids=' ' g='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '' | '#'*) continue ;; esac
		case $l in
		part' '*)
			n=$((n + 1))
			[[ " $l " =~ \ --uuid\ ($g)\  ]] || { echo "part line without a fixed --uuid: $l"; return 1; }
			id=${BASH_REMATCH[1]}
			case $ids in *" $id "*) echo "duplicate identifier $id: $l"; return 1 ;; esac
			ids="$ids$id "
			if [[ $l == *--fstype* ]]; then
				[[ " $l " =~ \ --fsuuid\ ($g|0x[0-9a-f]{8})\  ]] || { echo "filesystem part without a fixed --fsuuid: $l"; return 1; }
				id=${BASH_REMATCH[1]}
				case $ids in *" $id "*) echo "duplicate identifier $id: $l"; return 1 ;; esac
				ids="$ids$id "
			fi
			[[ $l != *'--part-name tee-data '* && $l != *'--part-name tee-data' ]] || tee=1
			;;
		bootloader' '*)
			b=$((b + 1))
			[[ " $l " == *' --ptable gpt '* ]] || { echo "bootloader line without --ptable gpt: $l"; return 1; }
			[[ " $l " =~ \ --diskid\ ($g)\  ]] || { echo "bootloader line without a fixed --diskid: $l"; return 1; }
			id=${BASH_REMATCH[1]}
			case $ids in *" $id "*) echo "duplicate identifier $id: $l"; return 1 ;; esac
			ids="$ids$id "
			;;
		esac
	done <"$1"
	[ "$n" -gt 0 ] || { echo "no part line"; return 1; }
	[ "$b" -eq 1 ] || { echo "$b bootloader lines, need exactly one"; return 1; }
	[ "$tee" -eq 1 ] || { echo "no tee-data partition (--part-name tee-data)"; return 1; }
}
# wks_layer ROOT: ROOT's layer has exactly one wks file, files/wic/trusted-imx95.wks.in, the
# distro's WKS_FILE names it, every WKS_FILE assignment in the layer (the distro's and the
# image recipe's) is exactly `WKS_FILE = "trusted-imx95.wks.in"`, and the wks passes wks_fixed_ids.
wks_layer() {
	local r=$1 f l files='' bad='' distro=0 want='WKS_FILE = "trusted-imx95.wks.in"'
	while IFS= read -r f; do files="$files $f"; done < <(cd "$r" && find platform-image -name '*.wks*' -type f | LC_ALL=C sort)
	[ "$files" = ' platform-image/files/wic/trusted-imx95.wks.in' ] || { echo "wks files in the layer:$files"; return 1; }
	while IFS= read -r f; do
		while IFS= read -r l || [ -n "$l" ]; do
			case $l in '' | '#'*) continue ;; esac
			[[ $l =~ ^[[:space:]]*WKS_FILE[[:space:]]*(\?\?=|\?=|:=|=|\+=|\.=|=\+|=\.) || $l =~ ^[[:space:]]*WKS_FILE: ]] || continue
			if [ "$l" != "$want" ]; then
				bad="$bad ${f}: $l;"
			elif [ "$f" = platform-image/conf/distro/trusted-imx95.conf ]; then
				distro=1
			fi
		done <"$r/$f"
	done < <(cd "$r" && find platform-image -type f \( -name '*.conf' -o -name '*.bb' -o -name '*.bbappend' -o -name '*.inc' -o -name '*.template' \) | LC_ALL=C sort)
	[ -z "$bad" ] || { echo "WKS_FILE assignments not naming trusted-imx95.wks.in:$bad"; return 1; }
	[ "$distro" = 1 ] || { echo "the distro does not set $want"; return 1; }
	wks_fixed_ids "$r/platform-image/files/wic/trusted-imx95.wks.in"
}
wks=$ROOT/platform-image/files/wic/trusted-imx95.wks.in
expect "wks: the layer's one wks, selected by the distro, carries fixed identifiers" wks_layer "$ROOT"
expect "wks: the u-boot part is main's rawcopy of imx-boot.tagged" grep -qE '^part u-boot --source rawcopy --sourceparams="file=imx-boot\.tagged"' "$wks"
# wks_bad NAME SED: the wks edited by SED must fail wks_fixed_ids.
wks_bad() {
	sed -E "$2" "$wks" >"$wt/bad.wks"
	! cmp -s "$wks" "$wt/bad.wks" || { echo "wks_bad $1: the edit changed nothing"; return 1; }
	! wks_fixed_ids "$wt/bad.wks" >"$wt/bad.out"
}
for p in 'u-boot' '/boot' '/' '/var/lib/xkms' '/data'; do
	q=${p//\//\\/}
	expect "wks: a $p part without --uuid is refused" wks_bad "$p uuid" "/^part $q /s/ --uuid [^ ]+//"
done
for p in '/boot' '/' '/var/lib/xkms' '/data'; do
	q=${p//\//\\/}
	expect "wks: a $p part without --fsuuid is refused" wks_bad "$p fsuuid" "/^part $q /s/ --fsuuid [^ ]+//"
done
expect "wks: a bootloader line without --diskid is refused" wks_bad diskid '/^bootloader /s/ --diskid [^ ]+//'
expect "wks: a random (non-fixed) --diskid is refused" wks_bad diskid-word '/^bootloader /s/ --diskid [^ ]+/ --diskid random/'
expect "wks: a duplicated identifier is refused" wks_bad dup '/^part \/data /s/9e0007/9e0005/'
expect "wks: a wks without tee-data is refused" wks_bad tee '/^part \/data /d'
expect "wks: a wks without a bootloader line is refused" wks_bad noboot '/^bootloader /d'
# A second wks in the layer, or an image recipe selecting its own, is refused.
wl=$wt/wkslayer
mkdir -p "$wl"
cp -R "$ROOT/platform-image" "$wl/"
cp "$wks" "$wl/platform-image/files/wic/trusted-imx95.wks"
# not_wks_layer ROOT: wks_layer refuses ROOT.
not_wks_layer() { ! wks_layer "$1" >/dev/null; }
expect "wks: a second wks file in the layer is refused" not_wks_layer "$wl"
rm "$wl/platform-image/files/wic/trusted-imx95.wks"
expect "wks: the scratch layer copy passes" wks_layer "$wl"
wimg=$wl/platform-image/recipes-core/images/trusted-imx95-image.bb
cp "$wimg" "$wt/image.bb"
printf 'WKS_FILE = "trusted-imx95.wks"\n' >>"$wimg"
expect "wks: an image recipe's WKS_FILE naming another wks is refused" not_wks_layer "$wl"
cp "$wt/image.bb" "$wimg"
printf 'WKS_FILE:append = " other.wks"\n' >>"$wimg"
expect "wks: an override of WKS_FILE is refused" not_wks_layer "$wl"
cp "$wt/image.bb" "$wimg"
wdis=$wl/platform-image/conf/distro/trusted-imx95.conf
sed -i 's/^WKS_FILE = "trusted-imx95.wks.in"$/WKS_FILE ?= "trusted-imx95.wks.in"/' "$wdis"
expect "wks: a distro without its WKS_FILE assignment is refused" not_wks_layer "$wl"

# A deploy directory that cannot be read or searched is an input fault (exit 2) caught at start-up,
# not a missing image (#647): unreadable, its globs match nothing; unsearchable, no name in it can
# be tested. Each run puts the mode back to 755 at once, so later cases and the cleanup trap work.
# dircase NAME a|b MODE
dircase() {
	local name=$1 d=$wt/$2 mode=$3
	mk "$wt/a"
	mk "$wt/b"
	chmod "$mode" "$d"
	run "$wt/a" "$wt/b"
	chmod 755 "$d"
	expect "$name exits 2" test "$rc" -eq 2
	expect "$name: an error line names the directory" has "$wt/out" "platform-image-repro-check: $d "
	expect "$name: no DIFF line" lacks "$wt/out" "DIFF  "
	expect "$name: no OK line" lacks "$wt/out" "OK    "
}
if [ "$(id -u)" -eq 0 ]; then
	echo "skip deploy directory modes: running as root, which reads and searches any directory"
else
	dircase "deploy dir: DEPLOY_A mode 000" a 000
	dircase "deploy dir: DEPLOY_B mode 000" b 000
	dircase "deploy dir: DEPLOY_A mode 300 (searchable, not readable)" a 300
	dircase "deploy dir: DEPLOY_A mode 600 (readable, not searchable)" a 600
fi

finish
