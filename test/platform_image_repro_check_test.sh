#!/usr/bin/env bash
# Offline tests of scripts/platform-image-repro-check.sh and its make target, on synthetic deploy
# directories (no bitbake, no board). sfdisk is a stand-in that prints a fixed GPT as JSON.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

chk=$ROOT/scripts/platform-image-repro-check.sh
wt=$(mktemp -d)
trap 'rm -rf "$wt"' EXIT
mkdir -p "$wt/bin"
# 512-byte sectors: boot 2048+2048, root 4096+2048, tee-data 6144+2048
cat >"$wt/geom.json" <<'JSON'
{"partitiontable": {"label": "gpt", "id": "X", "device": "x", "unit": "sectors", "sectorsize": 512,
 "partitions": [
  {"node": "x1", "start": 2048, "size": 2048, "type": "T", "uuid": "U1", "name": "boot"},
  {"node": "x2", "start": 4096, "size": 2048, "type": "T", "uuid": "U2", "name": "root"},
  {"node": "x3", "start": 6144, "size": 2048, "type": "T", "uuid": "U3", "name": "tee-data"}]}}
JSON
# shellcheck disable=SC2016 # the stand-in's own $ words
printf '#!/bin/sh\n[ "$1" = --json ] && [ -f "$2" ] && cat "%s"\n' "$wt/geom.json" >"$wt/bin/sfdisk"
chmod +x "$wt/bin/sfdisk"

has() { grep -qF -- "$2" "$1"; }

# mk DIR [VAR=value ...]: one synthetic deploy directory. Knobs: TEE TA IMG DTB BOOT DATA MEMBER MODE ETC ROOT
# (the content of each; ROOT, the wic root partition, is the allowed difference), WICZ=gz|plain, NOTEE=1 (omit tee.bin).
mk() {
	local d=$1 k v
	shift
	local TEE=tee TA=ta IMG=img DTB=dtb BOOT=boot DATA=data MEMBER=hello MODE=644 ETC=etc-A ROOT=root-A WICZ=plain TARZ=gz NOTEE=0
	for kv in "$@"; do k=${kv%%=*}; v=${kv#*=}; printf -v "$k" '%s' "$v"; done
	rm -rf "$d"
	mkdir -p "$d/optee-ftpm" "$wt/stage"
	printf '%s' "$TA" >"$d/optee-ftpm/bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf"
	[ "$NOTEE" = 1 ] || printf '%s' "$TEE" >"$d/tee.bin"
	printf '%s' "$IMG" >"$d/Image"
	printf '%s' "$DTB" >"$d/imx95-19x19-frdm-pro.dtb"
	local w=$d/img.rootfs-20250101.wic
	truncate -s 5M "$w"
	printf 'EFI PART' | dd of="$w" bs=1 seek=512 conv=notrunc 2>/dev/null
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
expect "two wic builds in one directory: not exactly one" has "$wt/out" "wic: not exactly one image in"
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
expect "two rootfs archives in one directory: not exactly one" has "$wt/out" "rootfs archive: not exactly one in"
mk "$wt/a"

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

finish
