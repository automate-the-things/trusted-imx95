#!/usr/bin/env bash
# boot-image-inputs.sh: collect the inputs of the boot image
# (docs/boot-container/boot-image.md; PROVISIONAL).
#
#   boot-image-inputs.sh --check [INPUT OPTIONS] [--require-real] [--lock FILE]
#       Validate the pins of boot-container/inputs.lock offline: every name
#       known, single names present once, commits of 40 hex digits, digests of
#       64, https URLs, no UNREAD or MISSING, and meta_imx_commit equal to the
#       one secure-world/bsp.lock pins. The Cortex-M7 pin is optional, but
#       m7_repo, m7_commit and an m7_sha256 line stand together or not at all.
#       Then resolve every input as --collect
#       would, copy nothing, and print one "<file> real|STAND-IN <source>" line
#       per input. Nothing is fetched.
#   boot-image-inputs.sh --fetch DIR [--accept-ele-licence] [--lock FILE]
#       Download the pinned U-Boot archive into DIR and, only when the NXP
#       licence of the ELE firmware is accepted, the pinned ELE installer;
#       fail closed unless each SHA-256 matches. Needs network. The installer
#       is never run or unpacked here.
#   boot-image-inputs.sh --collect DIR [INPUT OPTIONS] [--require-real] [--lock FILE]
#       Copy the eight inputs into DIR as m33_image.bin, m7_image.bin,
#       bl31.bin, tee.bin, u-boot.bin, ele.bin, oei.bin and spl.bin, and write
#       DIR/inputs.txt with one "name real|STAND-IN sha256" line each.
#
# INPUT OPTIONS
#   --platform-image D (or BI_PLATFORM_IMAGE=D): U-Boot, SPL and OEI from a
#       platform-image build output D: u-boot.bin, u-boot-spl.bin and oei.bin,
#       each listed with its digest in D/SHA256SUMS, and D/build-info.txt
#       recording machine, manifest_commit and every layer_<name>_commit equal
#       to platform-image/manifest.lock, uboot_commit equal to the uboot_commit
#       of the lock here, and platform_image_dirty=no. oei.bin must be the OEI
#       joined with its memory training firmware: build-info.txt has one line
#       for each part (oei_part_oei, _imem, _dmem, _imem_qb and _dmem_qb, each
#       "<file name> <offset> <size> <sha256>"), and oei.bin holds those parts
#       in that layout and nothing else. Anything else is refused. Without D
#       the three are STAND-INs; --uboot is refused.
#   --m7 F: trusted-firmware's Cortex-M7 image (docs/SPEC.md); refused unless
#       its SHA-256 is an m7_sha256 line of the lock. Without it, a STAND-IN.
#   --ele F: the ELE firmware container, unpacked from the installer --fetch
#       took; refused unless the licence is accepted, its SHA-256 is an
#       ele_container_sha256 line of the lock, and F is not a file git tracks.
#       Without it, a STAND-IN.
#   --system-manager F, --bl31 F, --tee F: taken as given, not checked. By
#       default $SM_OUT/m33_image.bin (make system-manager) and $SW_OUT's
#       bl31.bin and tee.bin (make secure-world) when those files exist; each
#       is taken only if that build's SHA256SUMS and manifest match its lock.
#       The bl31.bin and tee.bin copies are checked against that build again.
#   --accept-ele-licence (or BI_ELE_LICENCE=accepted): the operator accepts
#       the NXP licence of the ELE firmware. It is never on by default.
#   --require-real: fail, before anything is copied, when any input is a
#       STAND-IN (a labelled random blob, not a real image).
#
# No key, no board, no fuse. DIR is created if missing and must not be inside
# the git work tree's tracked files (the Makefile passes a git-ignored path).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)

die() {
	echo "boot-image-inputs: $*" >&2
	exit 1
}

usage="usage: boot-image-inputs.sh --check | --fetch DIR | --collect DIR [--platform-image D] [--m7 F] [--ele F] [--system-manager F] [--bl31 F] [--tee F] [--accept-ele-licence] [--require-real] [--lock FILE]"
lock=$root/boot-container/inputs.lock
mode=
dir=
pidir=${BI_PLATFORM_IMAGE:-}
require_real=0
ele_licence=0
[ "${BI_ELE_LICENCE:-}" != accepted ] || ele_licence=1
declare -A given=()
# build_sum: the SHA256SUMS digest of each input a platform-image build gives.
declare -A build_sum=()

while [ $# -gt 0 ]; do
	case "$1" in
	--check) mode=check ;;
	--fetch | --collect)
		mode=${1#--}
		[ $# -ge 2 ] || die "$1 needs a directory"
		dir=$2
		shift
		;;
	--lock)
		[ $# -ge 2 ] || die "--lock needs a file"
		lock=$2
		shift
		;;
	--platform-image)
		[ $# -ge 2 ] || die "--platform-image needs a directory"
		pidir=$2
		shift
		;;
	--require-real) require_real=1 ;;
	--accept-ele-licence) ele_licence=1 ;;
	--uboot) die "--uboot: U-Boot, SPL and OEI come only from a platform-image build output (--platform-image DIR or BI_PLATFORM_IMAGE)" ;;
	--system-manager | --m7 | --bl31 | --tee | --ele)
		[ $# -ge 2 ] || die "$1 needs a file"
		given[${1#--}]=$2
		shift
		;;
	*) die "$usage" ;;
	esac
	shift
done
[ -n "$mode" ] || die "$usage"

declare -A pin=()
m7_pins=()
ele_pins=()
names="meta_imx_commit uboot_repo uboot_branch uboot_commit uboot_archive_url uboot_archive_sha256 ele_version ele_installer_url ele_installer_sha256"
# m7_names: the source of the m7_sha256 images. The lock may lack them, but only with no m7_sha256 line.
m7_names="m7_repo m7_commit"

# parse_lock: read $lock into pin[] (and the repeatable digest lines into
# m7_pins and ele_pins) without sourcing it; fail closed on an unknown,
# repeated, missing, empty or malformed value.
parse_lock() {
	[ -f "$lock" ] || die "no lock file: $lock"
	local line k v n found
	pin=()
	m7_pins=()
	ele_pins=()
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in '' | '#'*) continue ;; esac
		[[ "$line" == *=* ]] || die "malformed line in $lock: $line"
		k=${line%%=*}
		v=${line#*=}
		case "$k" in
		m7_sha256 | ele_container_sha256)
			[[ "$v" =~ ^[0-9a-f]{64}$ ]] || die "$k is not 64 hex digits in $lock: $v"
			if [ "$k" = m7_sha256 ]; then m7_pins+=("$v"); else ele_pins+=("$v"); fi
			continue
			;;
		esac
		found=
		for n in $names $m7_names; do [ "$n" = "$k" ] && found=1; done
		[ -n "$found" ] || die "unknown name in $lock: $k"
		[ -z "${pin[$k]+x}" ] || die "$k appears twice in $lock"
		pin[$k]=$v
	done <"$lock"
	for n in $names; do
		[ -n "${pin[$n]:-}" ] || die "$n missing or empty in $lock"
		case "${pin[$n]}" in UNREAD* | MISSING*) die "$n is ${pin[$n]} in $lock" ;; esac
	done
	for n in meta_imx_commit uboot_commit; do
		[[ "${pin[$n]}" =~ ^[0-9a-f]{40}$ ]] || die "$n is not 40 hex digits"
	done
	for n in uboot_archive_sha256 ele_installer_sha256; do
		[[ "${pin[$n]}" =~ ^[0-9a-f]{64}$ ]] || die "$n is not 64 hex digits"
	done
	for n in uboot_repo uboot_archive_url ele_installer_url; do
		[[ "${pin[$n]}" =~ ^https://[A-Za-z0-9._/-]+$ ]] || die "$n is not an https URL"
	done
	[[ "${pin[ele_version]}" =~ ^[0-9.]+$ ]] || die "ele_version is not a version"
	if [ "${#m7_pins[@]}" -gt 0 ] || [ -n "${pin[m7_repo]+x}" ] || [ -n "${pin[m7_commit]+x}" ]; then
		for n in $m7_names; do
			[ -n "${pin[$n]:-}" ] || die "$n missing or empty in $lock: m7_repo, m7_commit and m7_sha256 stand together"
		done
		[ "${#m7_pins[@]}" -gt 0 ] || die "m7_sha256 missing in $lock: m7_repo, m7_commit and m7_sha256 stand together"
		[[ "${pin[m7_commit]}" =~ ^[0-9a-f]{40}$ ]] || die "m7_commit is not 40 hex digits"
		[[ "${pin[m7_repo]}" =~ ^https://[A-Za-z0-9._/-]+$ ]] || die "m7_repo is not an https URL"
	fi
}

# check_bsp: meta_imx_commit must be the commit secure-world/bsp.lock pins.
check_bsp() {
	local bsp=$root/secure-world/bsp.lock want
	[ -f "$bsp" ] || die "no $bsp"
	[ -f "$root/system-manager/sm.lock" ] || die "no $root/system-manager/sm.lock"
	want=
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in META_IMX_COMMIT=*) want=${line#*=} ;; esac
	done <"$bsp"
	[ -n "$want" ] || die "no META_IMX_COMMIT in $bsp"
	[ "$want" = "${pin[meta_imx_commit]}" ] ||
		die "meta_imx_commit differs from META_IMX_COMMIT of secure-world/bsp.lock"
}

sha() { sha256sum "$1" | cut -d' ' -f1; }

# in_list <word> <list...>: whether <word> is one of the list.
in_list() {
	local w=$1 x
	shift
	for x in "$@"; do [ "$x" != "$w" ] || return 0; done
	return 1
}

# sums_entry <SHA256SUMS> <name>: the digest the file lists for <name>.
sums_entry() {
	local h n
	while read -r h n; do if [ "${n#\*}" = "$2" ]; then echo "$h"; fi; done <"$1"
}

if [ "$mode" = fetch ]; then
	parse_lock
	command -v curl >/dev/null || die "curl is needed for --fetch"
	mkdir -p "$dir"
	kinds=uboot_archive
	if [ "$ele_licence" -eq 1 ]; then
		kinds="$kinds ele_installer"
	else
		echo "boot-image-inputs: ELE installer not fetched: the NXP licence is not accepted (--accept-ele-licence or BI_ELE_LICENCE=accepted)" >&2
	fi
	for kind in $kinds; do
		url=${pin[${kind}_url]}
		want=${pin[${kind}_sha256]}
		f=$dir/$(basename "$url")
		[ "$kind" != uboot_archive ] || f=$dir/uboot-imx-${pin[uboot_commit]}.tar.gz
		curl -fsSL --proto '=https' -o "$f.part" "$url" || {
			rm -f "$f.part"
			die "download failed: $url"
		}
		got=$(sha "$f.part")
		if [ "$got" != "$want" ]; then
			rm -f "$f.part"
			die "SHA-256 mismatch for $url: got $got, want $want"
		fi
		mv "$f.part" "$f"
		echo "fetched $f ($got)"
	done
	exit 0
fi

# --check and --collect
parse_lock
check_bsp
[ "$mode" != check ] || echo "boot-image-inputs: pins OK ($lock)"
[ "$mode" != collect ] || [ -n "$dir" ] || die "--collect needs a directory"

# default locations of what this repository builds
sm_default=${SM_OUT:-$root/out/system-manager}/m33_image.bin
sw_default=${SW_OUT:-$root/.secure-world/out}
sm_used=0
[ -n "${given[system-manager]:-}" ] || { [ ! -f "$sm_default" ] || { given[system-manager]=$sm_default; sm_used=1; }; }
sw_used=()
[ -n "${given[bl31]:-}" ] || { [ ! -f "$sw_default/bl31.bin" ] || { given[bl31]=$sw_default/bl31.bin; sw_used+=(bl31.bin); }; }
[ -n "${given[tee]:-}" ] || { [ ! -f "$sw_default/tee.bin" ] || { given[tee]=$sw_default/tee.bin; sw_used+=(tee.bin); }; }

# check_sw_build: bl31.bin and tee.bin taken from the make secure-world output
# count as real only if that build's SHA256SUMS lists them with the hashes of
# the files, and build-info.txt names the SHA-256 of this tree's bsp.lock and,
# for tee.bin, the listed hash, with at most one ftpm-nv: line. The record is
# read once: sw_nv keeps its fTPM storage selection (empty without a value) and
# sw_sum the hashes that the copies must have.
sw_nv=
declare -A sw_sum=()
check_sw_build() {
	local sums=$sw_default/SHA256SUMS info=$sw_default/build-info.txt f want got locksum infolock l n=0 nvs=0 teesum=
	local -a sw_info=()
	[ -f "$sums" ] || die "$sums: missing; $sw_default is not a verified make secure-world output"
	[ -f "$info" ] || die "$info: missing; $sw_default is not a verified make secure-world output"
	for f in "${sw_used[@]}"; do
		want=$(sums_entry "$sums" "$f")
		[ -n "$want" ] || die "$sums: no entry for $f"
		got=$(sha "$sw_default/$f")
		[ "$got" = "$want" ] || die "$f: SHA-256 $got differs from $sums ($want)"
		sw_sum[${f%.bin}]=$want
	done
	mapfile -t sw_info <"$info"
	infolock=$(for l in ${sw_info[@]+"${sw_info[@]}"}; do case "$l" in "lock: "*) echo "${l#lock: }" ;; esac; done)
	[ -n "$infolock" ] || die "$info: no lock: line"
	locksum=$(sha "$root/secure-world/bsp.lock")
	[ "$infolock" = "$locksum" ] || die "$info: lock: $infolock is not the SHA-256 of secure-world/bsp.lock ($locksum); rebuild with make secure-world"
	[ -n "${sw_sum[tee]:-}" ] || return 0
	for l in "${sw_info[@]}"; do
		case "$l" in
		"tee-sha256:"*)
			n=$((n + 1))
			teesum=${l#tee-sha256:}
			teesum=${teesum# }
			;;
		"ftpm-nv:"*)
			nvs=$((nvs + 1))
			sw_nv=${l#ftpm-nv:}
			sw_nv=${sw_nv# }
			sw_nv=${sw_nv%% *}
			;;
		esac
	done
	[ "$n" -gt 0 ] || die "$info: no tee-sha256: line; the build must record the SHA-256 of tee.bin; rebuild with make secure-world"
	[ "$n" -eq 1 ] || die "$info: tee-sha256: appears twice"
	[ "$teesum" = "${sw_sum[tee]}" ] ||
		die "$info: tee-sha256: $teesum is not the tee.bin entry of $sums (${sw_sum[tee]}); rebuild with make secure-world"
	[ "$nvs" -le 1 ] || die "$info: ftpm-nv: appears twice"
}
[ "${#sw_used[@]}" -eq 0 ] || check_sw_build

# check_sm_build: m33_image.bin taken from the make system-manager output
# (not given with --system-manager) must match that build: SHA256SUMS has its
# digest, sm-manifest.txt repeats every system-manager/sm.lock key=value, and
# says reproducible=yes. Both files are read, never sourced.
check_sm_build() {
	local d=${sm_default%/*} sums sman f=$sm_default want got line k mline found
	sums=$d/SHA256SUMS
	sman=$d/sm-manifest.txt
	[ -f "$sums" ] || die "$f: $sums missing; $d is not a verified make system-manager output"
	[ -f "$sman" ] || die "$f: $sman missing; $d is not a verified make system-manager output"
	want=$(sums_entry "$sums" m33_image.bin)
	[ -n "$want" ] || die "$f: $sums has no entry for m33_image.bin"
	got=$(sha "$f")
	[ "$got" = "$want" ] || die "$f: SHA-256 $got differs from $sums ($want)"
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in '' | '#'*) continue ;; esac
		[[ $line =~ ^([a-z0-9_]+)=(.+)$ ]] || die "$root/system-manager/sm.lock: not key=value: $line"
		k=${BASH_REMATCH[1]}
		found=
		while IFS= read -r mline || [ -n "$mline" ]; do
			case "$mline" in "$k="*) found=$mline; break ;; esac
		done <"$sman"
		[ -n "$found" ] || die "$f: $sman has no $k line; sm.lock pins $line"
		[ "$found" = "$line" ] || die "$f: $sman has $found but sm.lock pins $line; rebuild with make system-manager"
	done <"$root/system-manager/sm.lock"
	found=
	while IFS= read -r mline || [ -n "$mline" ]; do
		[ "$mline" != reproducible=yes ] || found=1
	done <"$sman"
	[ -n "$found" ] || die "$f: $sman does not say reproducible=yes"
}
[ "$sm_used" -eq 0 ] || check_sm_build

# read_kv <array name> <file>: the key=value lines of <file> into the
# associative array; comments and blank lines skipped, a repeated key refused.
read_kv() {
	local -n kv=$1
	local line k
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in '' | '#'*) continue ;; esac
		[[ "$line" == *=* ]] || die "$2: not key=value: $line"
		k=${line%%=*}
		[ -z "${kv[$k]+x}" ] || die "$2: $k appears twice"
		kv["$k"]=${line#*=}
	done <"$2"
}

# oei_bytes <file> <offset> <size>: that range of the file.
oei_bytes() { tail -c "+$(($2 + 1))" "$1" | { head -c "$3"; cat >/dev/null; }; }
# oei_hex <file> <offset> <size>: that range as hex digits, without spaces;
# fails when the read fails or does not give <size> bytes.
oei_hex() {
	local h
	h=$(oei_bytes "$@" | od -An -v -tx1) || return 1
	h=${h//[[:space:]]/}
	[ "${#h}" -eq $((2 * $3)) ] || return 1
	printf '%s' "$h"
}
# oei_padding <file> <total> <from> <align> <what>: zeros from <from> to the
# next multiple of <align>, which oei_next is set to.
oei_padding() {
	local hex
	oei_next=$((($3 + $4 - 1) / $4 * $4))
	[ "$oei_next" -le "$2" ] || die "$1: the padding after $5 is cut short: the file ends at $2"
	hex=$(oei_hex "$1" "$3" $((oei_next - $3))) ||
		die "$1: the padding after $5 at offset $3 could not be read"
	[ -z "${hex//0/}" ] || die "$1: the padding after $5 is not zero"
}
# check_oei_parts <oei.bin> <build-info.txt> <array of its lines>: the file is
# the five recorded parts in the layout scripts/platform-image-build.sh checks
# (check_oei): the plain OEI, zeros to 4 bytes; two little-endian 32-bit sizes,
# imem, dmem; two sizes, imem_qb, dmem_qb; zeros to 8 bytes.
check_oei_parts() {
	local joined=$1 info=$2 parts="oei imem dmem imem_qb dmem_qb" part pair total at=0 hex got
	local -n lines=$3
	local -A off=() size=() sum=()
	for part in $parts; do
		[ -n "${lines[oei_part_$part]+x}" ] ||
			die "$info: no oei_part_$part line; oei.bin is not recorded as the OEI joined with its memory training firmware; rebuild with make platform-image"
		[[ ${lines[oei_part_$part]} =~ ^[A-Za-z0-9._+-]+\ (0|[1-9][0-9]{0,9})\ ([1-9][0-9]{0,9})\ ([0-9a-f]{64})$ ]] ||
			die "$info: oei_part_$part is '${lines[oei_part_$part]}', not '<file name> <offset> <size> <sha256>'"
		off[$part]=${BASH_REMATCH[1]}
		size[$part]=${BASH_REMATCH[2]}
		sum[$part]=${BASH_REMATCH[3]}
	done
	total=$(($(wc -c <"$joined")))
	for part in $parts; do
		case $part in imem*)
			pair=dmem${part#imem}
			[ $((at + 8)) -le "$total" ] ||
				die "$joined: no header of the $part and $pair sizes at offset $at: the file ends at $total; the memory training firmware is missing"
			hex=$(oei_hex "$joined" "$at" 8) ||
				die "$joined: the header at offset $at could not be read"
			got=$((16#${hex:6:2}${hex:4:2}${hex:2:2}${hex:0:2}))
			[ "$got" -eq "${size[$part]}" ] ||
				die "$joined: the header at offset $at gives $part $got bytes, $info records ${size[$part]}"
			got=$((16#${hex:14:2}${hex:12:2}${hex:10:2}${hex:8:2}))
			[ "$got" -eq "${size[$pair]}" ] ||
				die "$joined: the header at offset $at gives $pair $got bytes, $info records ${size[$pair]}"
			at=$((at + 8))
			;;
		esac
		[ "${off[$part]}" -eq "$at" ] || die "$info: oei_part_$part is at offset ${off[$part]}, the layout puts it at $at"
		[ $((at + size[$part])) -le "$total" ] || die "$joined: the $part part is cut short: the file ends at $total"
		got=$(oei_bytes "$joined" "$at" "${size[$part]}" | sha256sum)
		got=${got%% *}
		[ "$got" = "${sum[$part]}" ] || die "$joined: the $part part has SHA-256 $got, $info records ${sum[$part]}"
		at=$((at + size[$part]))
		case $part in
		oei) oei_padding "$joined" "$total" "$at" 4 "the plain OEI" ;;
		dmem_qb) oei_padding "$joined" "$total" "$at" 8 "the $part part" ;;
		*) continue ;;
		esac
		at=$oei_next
	done
	[ "$at" -eq "$total" ] || die "$joined: $((total - at)) bytes after the last part and its padding"
}

# check_ftpm_nv <platform-image build-info.txt> <its uboot_ftpm_nv>: the
# ftpm-nv: line of the make secure-world record that check_sw_build read names
# the same selection.
check_ftpm_nv() {
	local swinfo=$sw_default/build-info.txt
	[ -n "$sw_nv" ] || die "$swinfo: no ftpm-nv: line; the build must record the fTPM storage of tee.bin; rebuild with make secure-world"
	[ "$sw_nv" = "$2" ] ||
		die "$1: uboot_ftpm_nv is $2, but tee.bin has ftpm-nv: $sw_nv ($swinfo); build both with one TRUSTED_IMX95_FTPM_NV"
}

# check_pi_build: U-Boot, SPL and OEI from the platform-image build output
# $pidir, refused unless the source revisions that build recorded in
# build-info.txt are the ones platform-image/manifest.lock pins (and the
# U-Boot commit the one this lock pins), the build was clean, each file
# matches the build's SHA256SUMS, and oei.bin is the recorded parts. A tee.bin
# from the make secure-world output must have U-Boot's fTPM storage selection.
check_pi_build() {
	local d=$pidir pl=$root/platform-image/manifest.lock sums info k f want got
	local -A bi=() pm=()
	[ -d "$d" ] || die "--platform-image: no such directory: $d"
	sums=$d/SHA256SUMS
	info=$d/build-info.txt
	[ -f "$sums" ] || die "$sums: missing; $d is not a platform-image build output"
	[ -f "$info" ] || die "$info: missing; $d is not a platform-image build output"
	[ -f "$pl" ] || die "no $pl"
	read_kv bi "$info"
	read_kv pm "$pl"
	for k in machine manifest_commit; do
		[ -n "${pm[$k]:-}" ] || die "$pl: no $k"
	done
	for k in machine manifest_commit "${!pm[@]}"; do
		case "$k" in machine | manifest_commit | layer_*_commit) ;; *) continue ;; esac
		[ -n "${bi[$k]+x}" ] || die "$info: no $k line; platform-image/manifest.lock pins ${pm[$k]}"
		[ "${bi[$k]}" = "${pm[$k]}" ] ||
			die "$info: $k is ${bi[$k]}, platform-image/manifest.lock pins ${pm[$k]}; rebuild with make platform-image"
	done
	for k in "${!bi[@]}"; do
		case "$k" in layer_*_commit) [ -n "${pm[$k]+x}" ] || die "$info: $k is not a layer platform-image/manifest.lock pins" ;; esac
	done
	[ -n "${bi[uboot_commit]+x}" ] || die "$info: no uboot_commit line; the build must record the U-Boot revision it built"
	[ "${bi[uboot_commit]}" = "${pin[uboot_commit]}" ] ||
		die "$info: uboot_commit is ${bi[uboot_commit]}, boot-container/inputs.lock pins ${pin[uboot_commit]}"
	[ -n "${bi[uboot_ftpm_nv]+x}" ] ||
		die "$info: no uboot_ftpm_nv line; the build must record the fTPM storage U-Boot was built for; rebuild with make platform-image"
	case "${bi[uboot_ftpm_nv]}" in
	reefs | rpmb) ;;
	*) die "$info: uboot_ftpm_nv is '${bi[uboot_ftpm_nv]}', not reefs or rpmb" ;;
	esac
	case " ${sw_used[*]:-} " in *" tee.bin "*) check_ftpm_nv "$info" "${bi[uboot_ftpm_nv]}" ;; esac
	[ "${bi[platform_image_dirty]:-}" = no ] ||
		die "$info: platform_image_dirty is '${bi[platform_image_dirty]:-}', not no; a dirty build is not an input"
	for k in uboot spl oei; do
		case "$k" in uboot) f=u-boot.bin ;; spl) f=u-boot-spl.bin ;; oei) f=oei.bin ;; esac
		[ -s "$d/$f" ] || die "$d/$f: missing or empty"
		want=$(sums_entry "$sums" "$f")
		[ -n "$want" ] || die "$sums: no entry for $f"
		got=$(sha "$d/$f")
		[ "$got" = "$want" ] || die "$d/$f: SHA-256 $got differs from $sums ($want)"
		given[$k]=$d/$f
		build_sum[$k]=$want
	done
	check_oei_parts "$d/oei.bin" "$info" bi
}
[ -z "$pidir" ] || check_pi_build

keys=(system-manager m7 bl31 tee uboot ele oei spl)
files=(m33_image.bin m7_image.bin bl31.bin tee.bin u-boot.bin ele.bin oei.bin spl.bin)
labels=("System Manager" "Cortex-M7 image" "TF-A BL31" "OP-TEE tee.bin" "U-Boot" "ELE firmware" "OEI" "U-Boot SPL")

# Every named file is checked before anything is written.
standins=()
for i in "${!keys[@]}"; do
	k=${keys[$i]}
	label=${labels[$i]}
	src=${given[$k]:-}
	if [ -z "$src" ]; then
		standins+=("${files[$i]}")
		continue
	fi
	[ -f "$src" ] || die "$label: no such file: $src"
	[ -s "$src" ] || die "$label: empty file: $src"
	case "$k" in
	m7)
		got=$(sha "$src")
		in_list "$got" ${m7_pins[@]+"${m7_pins[@]}"} ||
			die "$label: $src: SHA-256 $got is not an m7_sha256 line of $lock"
		;;
	ele)
		[ "$ele_licence" -eq 1 ] ||
			die "$label: the NXP licence is not accepted (--accept-ele-licence or BI_ELE_LICENCE=accepted)"
		# Resolve once (symlinks, .., the caller's directory): the file
		# checked against the work tree is the file digested and copied.
		case "$src" in -*) rsrc=./$src ;; *) rsrc=$src ;; esac
		real=$(realpath "$rsrc" 2>/dev/null) && [ -n "$real" ] && [ -f "$real" ] ||
			die "$label: $src does not resolve to a file"
		case "$real" in
		"$root"/*)
			! git --literal-pathspecs -C "$root" ls-files --error-unmatch -- "${real#"$root"/}" >/dev/null 2>&1 ||
				die "$label: $src is tracked by git; the ELE container is never committed"
			;;
		esac
		given[ele]=$real
		got=$(sha "$real")
		in_list "$got" ${ele_pins[@]+"${ele_pins[@]}"} ||
			die "$label: $src: SHA-256 $got is not an ele_container_sha256 line of $lock"
		;;
	esac
done

if [ "$mode" = check ]; then
	for i in "${!keys[@]}"; do
		src=${given[${keys[$i]}]:-}
		if [ -n "$src" ]; then
			printf '%s real %s\n' "${files[$i]}" "$src"
		else
			printf '%s STAND-IN -\n' "${files[$i]}"
		fi
	done
fi
if [ "$require_real" -eq 1 ] && [ "${#standins[@]}" -gt 0 ]; then
	die "--require-real: STAND-IN inputs: ${standins[*]}"
fi
[ "$mode" = collect ] || exit 0

mkdir -p "$dir"
# copied: the files this run wrote, removed with inputs.txt if a copy
# fails its pin or any step fails (a cp on a full disk, an unreadable
# source, a signal), so a refused collection leaves nothing behind.
copied=()
remove_collected() {
	rm -f -- ${copied[@]+"${copied[@]}"} "$dir/inputs.txt"
}
# The trap is set before inputs.txt is written and cleared on success.
trap remove_collected EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
: >"$dir/inputs.txt"
# refuse_copy <message>: remove what this run wrote, then die.
refuse_copy() {
	remove_collected
	die "$1"
}
for i in "${!keys[@]}"; do
	name=${files[$i]}
	label=${labels[$i]}
	src=${given[${keys[$i]}]:-}
	copied+=("$dir/$name")
	if [ -n "$src" ]; then
		cp "$src" "$dir/$name"
		# The checked inputs are checked again on the copy: the source can
		# change between the check above and the cp.
		got=$(sha "$dir/$name")
		case "${keys[$i]}" in
		m7)
			in_list "$got" ${m7_pins[@]+"${m7_pins[@]}"} ||
				refuse_copy "$label: $src: SHA-256 $got of the copy is not an m7_sha256 line of $lock"
			;;
		ele)
			in_list "$got" ${ele_pins[@]+"${ele_pins[@]}"} ||
				refuse_copy "$label: $src: SHA-256 $got of the copy is not an ele_container_sha256 line of $lock"
			;;
		uboot | spl | oei)
			[ "$got" = "${build_sum[${keys[$i]}]}" ] ||
				refuse_copy "$label: $src: SHA-256 $got of the copy differs from $pidir/SHA256SUMS (${build_sum[${keys[$i]}]})"
			;;
		bl31)
			want=${sw_sum[bl31]:-$got}
			[ "$got" = "$want" ] ||
				refuse_copy "$label: $src: SHA-256 $got of the copy differs from $sw_default/SHA256SUMS ($want)"
			;;
		tee)
			want=${sw_sum[tee]:-$got}
			[ "$got" = "$want" ] ||
				refuse_copy "$label: $src: SHA-256 $got of the copy differs from tee-sha256: of $sw_default/build-info.txt ($want)"
			;;
		esac
		printf '%s real %s\n' "$name" "$got" >>"$dir/inputs.txt"
	else
		{
			printf 'STAND-IN %s: not a real image\n' "$label"
			head -c 4096 /dev/urandom
		} >"$dir/$name"
		printf '%s STAND-IN %s\n' "$name" "$(sha "$dir/$name")" >>"$dir/inputs.txt"
		echo "boot-image-inputs: $label: STAND-IN payload (no input file)" >&2
	fi
done
trap - EXIT HUP INT TERM
echo "boot-image-inputs: collected into $dir"
