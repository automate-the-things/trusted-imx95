#!/usr/bin/env bash
# platform-image-build.sh [--check|--dry-run] [--repro] [DIR]: build trusted-imx95-image
# (and trusted-imx95-image-debug with PI_DEBUG=1) from the layers
# platform-image/manifest.lock pins. Fetches the pins into DIR (outside the
# clone), writes the build directory's conf from the templates (refusing to
# overwrite a conf that differs, unless PLATFORM_IMAGE_BUILD_FORCE=1), runs
# bitbake, then copies the wic and rootfs artefacts, each target's package
# manifest and SPDX SBOM (a missing SBOM fails), the boot files, the boot
# container's U-Boot, SPL and OEI, SHA256SUMS and build-info.txt (with the
# U-Boot revision, uboot_commit) into OUT (default <clone>/.platform-image/out, git-ignored).
# --check names every missing host tool and prints the plan; it fetches and
# builds nothing. --repro builds twice in separate directories and publishes
# to OUT only when platform-image-repro-compare.sh finds the outputs equal.
# Each --repro build gets its own SSTATE_DIR (<its directory>/sstate-cache,
# empty at the start), so neither build restores the other's tasks and the
# comparison covers every task, not only image assembly; DL_DIR is not
# touched (a download cache does not change what is built). The second
# --repro build runs with a fixed build stamp far from the wall clock
# (PLATFORM_IMAGE_REPRO_STAMP), so an artefact that carries the stamp differs.
# Needs the network and a Yocto build host; not in CI.
# Provisional default, pending the owner's answer on #14.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
lock=$root/platform-image/manifest.lock
die() {
	echo "platform-image-build: $*" >&2
	exit 1
}

# The image suffixes (the same list as platform-image-verify.sh and
# platform-image-repro-compare.sh; a test keeps them equal). The plain .tar
# is the image recipe's IMAGE_FSTYPES "tar", the input of
# platform-image-repro-check.sh; a test ties every IMAGE_FSTYPES type in the
# image recipes to this list. Metadata (.testdata.json, .manifest, .spdx.json,
# .wic.bmap) is never an image.
IMAGE_SUFFIXES=".wic .wic.zst .wic.gz .wic.xz .wic.bz2 .ext4 .tar .tar.zst .tar.gz .tar.xz .tar.bz2"
is_image() {
	local s
	for s in $IMAGE_SUFFIXES; do
		[[ $1 == *"$s" ]] && return 0
	done
	return 1
}
# The machine's boot files, published under these undated names: the boot
# container the wks writes (and the layout check measures), the kernel and the
# board's device tree. A deploy directory that lacks one fails the build.
BOOT_FILES="imx-boot.tagged Image imx95-19x19-frdm-pro-trusted.dtb"
# container_inputs MACHINE: the boot container's U-Boot, SPL and OEI, one line
# each: the name published in OUT (the names scripts/boot-image-inputs.sh
# --platform-image reads), then the deploy-directory file it is copied from by
# content. These are the files imx-boot packs into imx-boot.tagged: its
# imx-boot-tools/ copies, U-Boot and SPL named by the machine and the "sd"
# U-Boot configuration, the OEI joined with its memory training firmware
# (check_oei). One fixed name each, never a glob; a deploy directory that lacks
# one fails the build, as for BOOT_FILES.
container_inputs() {
	printf '%s\n' "u-boot.bin imx-boot-tools/u-boot-$1.bin-sd" \
		"u-boot-spl.bin imx-boot-tools/u-boot-spl.bin-$1-sd" \
		"oei.bin imx-boot-tools/m33-oei-ddrfw.bin"
}

# The parts of the joined OEI in their order, and the imx-boot-tools/ file of
# each; oei_training_files adds the four training files.
OEI_PARTS="oei imem dmem imem_qb dmem_qb"
declare -A oei_file=([oei]=oei-m33-ddr.bin)
# oei_training_files NAMES: the one file of each training part among NAMES, the
# value of DDR_FIRMWARE_NAME; a name of no part is left out.
oei_training_files() {
	local f part names
	read -r -d '' -a names <<<"$1" || :
	for f in ${names[@]+"${names[@]}"}; do
		case $f in
		*_imem_qb*) part=imem_qb ;;
		*_dmem_qb*) part=dmem_qb ;;
		*_imem*) part=imem ;;
		*_dmem*) part=dmem ;;
		*) continue ;;
		esac
		[[ $f =~ ^[A-Za-z0-9._+-]+$ ]] || die "bitbake -e u-boot-imx: DDR_FIRMWARE_NAME holds '$f', not a plain file name"
		[ -z "${oei_file[$part]:-}" ] ||
			die "bitbake -e u-boot-imx: DDR_FIRMWARE_NAME names more than one $part file (${oei_file[$part]}, $f)"
		oei_file[$part]=$f
	done
	for part in $OEI_PARTS; do
		[ -n "${oei_file[$part]:-}" ] || die "bitbake -e u-boot-imx: DDR_FIRMWARE_NAME is '$1', with no $part file"
	done
}
# oei_bytes FILE OFFSET SIZE: that range of FILE.
oei_bytes() { tail -c "+$(($2 + 1))" "$1" | { head -c "$3"; cat >/dev/null; }; }
# oei_hex FILE OFFSET SIZE: that range as hex digits, without spaces; fails
# when the read fails or does not give SIZE bytes.
oei_hex() {
	local h
	h=$(oei_bytes "$@" | od -An -v -tx1) || return 1
	h=${h//[[:space:]]/}
	[ "${#h}" -eq $((2 * $3)) ] || return 1
	printf '%s' "$h"
}
# oei_size FILE: its size in decimal.
oei_size() { echo $(($(wc -c <"$1"))); }
# check_oei JOINED DIR: JOINED is the parts of DIR in the layout of iMX95/soc.mak
# (append_ddrfw_v3) of the pinned imx-mkimage: the plain OEI, zeros to 4 bytes;
# two little-endian 32-bit sizes, imem, dmem; two sizes, imem_qb, dmem_qb; zeros
# to 8 bytes. Sets oei_part_lines, one build-info.txt line for each part.
check_oei() {
	local joined=$1 dir=$2 total at=0 part f size pair psize hex want got
	oei_part_lines=
	for part in $OEI_PARTS; do
		f=${oei_file[$part]}
		[ -s "$dir/$f" ] || die "the deploy directory has no imx-boot-tools/$f, the $part part of oei.bin, or it is empty ($dir)"
	done
	total=$(oei_size "$joined")
	for part in $OEI_PARTS; do
		f=${oei_file[$part]}
		size=$(oei_size "$dir/$f")
		case $part in imem*)
			pair=dmem${part#imem}
			psize=$(oei_size "$dir/${oei_file[$pair]}")
			[ $((at + 8)) -le "$total" ] ||
				die "oei.bin: no header of the $part and $pair sizes at offset $at: the file ends at $total"
			hex=$(oei_hex "$joined" "$at" 8) || die "oei.bin: the header at offset $at could not be read"
			got=$((16#${hex:6:2}${hex:4:2}${hex:2:2}${hex:0:2}))
			[ "$got" -eq "$size" ] || die "oei.bin: the header at offset $at gives $part $got bytes, $f has $size"
			got=$((16#${hex:14:2}${hex:12:2}${hex:10:2}${hex:8:2}))
			[ "$got" -eq "$psize" ] ||
				die "oei.bin: the header at offset $at gives $pair $got bytes, ${oei_file[$pair]} has $psize"
			at=$((at + 8))
			;;
		esac
		[ $((at + size)) -le "$total" ] || die "oei.bin: the $part part ($f) is cut short: the file ends at $total"
		want=$(sha256sum <"$dir/$f")
		got=$(oei_bytes "$joined" "$at" "$size" | sha256sum)
		[ "$got" = "$want" ] || die "oei.bin: the $part part at offset $at differs from imx-boot-tools/$f"
		oei_part_lines+="oei_part_$part=$f $at $size ${want%% *}"$'\n'
		at=$((at + size))
		case $part in
		oei) oei_padding "$joined" "$total" "$at" 4 "the plain OEI" ;;
		dmem_qb) oei_padding "$joined" "$total" "$at" 8 "the $part part" ;;
		*) continue ;;
		esac
		at=$oei_next
	done
	[ "$at" -eq "$total" ] || die "oei.bin: $((total - at)) bytes after the last part and its padding"
}
# oei_padding JOINED TOTAL AT ALIGN WHAT: zeros from AT to the next multiple of
# ALIGN, which oei_next is set to.
oei_padding() {
	local hex
	oei_next=$((($3 + $4 - 1) / $4 * $4))
	[ "$oei_next" -le "$2" ] || die "oei.bin: the padding after $5 is cut short: the file ends at $2"
	hex=$(oei_hex "$1" "$3" $((oei_next - $3))) ||
		die "oei.bin: the padding after $5 at offset $3 could not be read"
	[ -z "${hex//0/}" ] || die "oei.bin: the padding after $5 is not zero"
}

check=0
repro=0
dir=
while [ $# -gt 0 ]; do
	case $1 in
	--check | --dry-run) check=1 ;;
	--repro) repro=1 ;;
	-*) die "unknown option $1" ;;
	*) [ -z "$dir" ] || die "more than one directory given"; dir=$1 ;;
	esac
	shift
done
dir=${dir:-${PLATFORM_IMAGE_DIR:-${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/trusted-imx95/platform-image}}
out_marker=.platform-image-out
# A set but empty PLATFORM_IMAGE_OUT is an error, not the default.
out=${PLATFORM_IMAGE_OUT-$root/.platform-image/out}
targets=trusted-imx95-image
[ "${PI_DEBUG:-0}" != 1 ] || targets="$targets trusted-imx95-image-debug"
force=${PLATFORM_IMAGE_BUILD_FORCE:-0}
# PLATFORM_IMAGE_BITBAKE_ARGS reaches the build only, not the `bitbake -e`
# metadata queries below, so it may hold only options that change no
# configuration: an option such as -r or -R (a pre- or post-read conf file)
# could give the build another fTPM NV backend, MACHINE or DISTRO than the
# values checked and reported here. Anything outside this list is refused.
set -f
for a in ${PLATFORM_IMAGE_BITBAKE_ARGS:-}; do
	case $a in
	-k | --continue | -v | --verbose | -q | --quiet | -D | -DD | -DDD | --debug | --no-setscene | --skip-setscene) ;;
	*) die "PLATFORM_IMAGE_BITBAKE_ARGS: '$a' is not allowed (only -k, --continue, -v, --verbose, -q, --quiet, -D, -DD, -DDD, --debug, --no-setscene, --skip-setscene: options that change no configuration, since the metadata queries do not take them)" ;;
	esac
done
set +f
localt=$root/platform-image/conf/local.conf.template
bblt=$root/platform-image/conf/bblayers.conf.template

machine=$(sed -n 's/^machine=//p' "$lock")
[ -n "$machine" ] || die "no machine in the lock"
distro=$(sed -n 's/^DISTRO[[:space:]]*=[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$localt" | sed -n '$p')
[ -n "$distro" ] || die "no DISTRO in local.conf.template"

# The directory is never inside this clone (the fetcher repeats the check).
abs=$dir
case $abs in /*) ;; *) abs=$PWD/$abs ;; esac
# A ".." under a missing parent cannot be resolved by cd; refuse it, as
# check_out does for PLATFORM_IMAGE_OUT, so phys is a canonical path.
case "/$abs/" in */../*) die "$dir contains a '..' component; refusing" ;; esac

# canon PATH: the absolute, symlink-free path of PATH, which need not exist.
canon() {
	local a='' d='' r='' c in=$1 IFS=/
	# Lexical clean-up (check_out has refused "..", relative paths): drop
	# empty and "." components, so a/./b and a/b/ are the plain path.
	set -f
	for c in $in; do
		case $c in '' | .) ;; *) a=$a/$c ;; esac
	done
	set +f
	[ -n "$a" ] || a=/
	IFS=$' \t\n'
	while [ ! -d "$a" ]; do
		[ ! -L "$a" ] || { echo "$a"; return 0; }
		r=/$(basename "$a")$r
		a=$(dirname "$a")
	done
	d=$(cd "$a" && pwd -P)
	[ "$d" != / ] || d=
	echo "$d$r"
}
phys=$(canon "$abs")
case "$phys/" in "$root"/*) die "$dir is inside this clone; use a directory outside it" ;; esac
# check_out: refuse an artefacts directory that rm -rf must not touch. Run
# before anything is fetched or built, and again before the removal.
check_out() {
	local o
	[ -n "$out" ] || die "PLATFORM_IMAGE_OUT is empty; refusing to use it as the artefacts directory"
	case $out in /*) ;; *) die "$out is not an absolute path; refusing" ;; esac
	case "/$out/" in */../*) die "$out contains a '..' component; refusing" ;; esac
	[ ! -L "$out" ] || die "$out is a symbolic link; refusing to use it as the artefacts directory"
	o=$(canon "$out")
	[ -n "$o" ] && [ "$o" != / ] || die "$out is the root directory; refusing"
	[ "$o" != "$root" ] || die "$out is this clone; refusing"
	case "$root/" in "$o"/*) die "$out contains this clone; refusing" ;; esac
	case "$o/" in
	"$root/.platform-image/"*) ;;
	"$root"/*) die "$out is inside this clone outside .platform-image/; refusing" ;;
	esac
	case "$o/" in "$phys"/*) die "$out is the platform-image directory or inside it ($phys); refusing" ;; esac
	case "$phys/" in "$o"/*) die "$out contains the platform-image directory ($phys); refusing" ;; esac
	if [ -e "$o" ]; then
		[ -d "$o" ] || die "$out exists and is not a directory; refusing"
		local f any=0
		for f in "$o"/* "$o"/.[!.]* "$o"/..?*; do
			if [ -e "$f" ] || [ -L "$f" ]; then any=1; fi
		done
		if [ "$any" -eq 1 ] && { [ ! -f "$o/$out_marker" ] || [ -L "$o/$out_marker" ]; }; then
			die "$out exists and was not written by this script (no $out_marker); remove it yourself or choose another PLATFORM_IMAGE_OUT"
		fi
	fi
	out=$o
}
check_out

# Host tools: every missing one is named, not only the first.
missing=
for t in gcc g++ make git python3 tar xz bzip2 patch perl unzip wget diffstat chrpath gawk cpio file socat zstd lz4c; do
	command -v "$t" >/dev/null 2>&1 || missing="$missing $t"
done
if [ -n "$missing" ]; then
	echo "platform-image-build: missing host tools:$missing" >&2
	echo "platform-image-build: on a non-root host run 'make platform-image-hosttools' and source its env.sh" >&2
	exit 1
fi

if [ "$check" -eq 1 ]; then
	echo "platform-image-build: check: host tools present"
	echo "platform-image-build: check: MACHINE=$machine DISTRO=$distro"
	echo "platform-image-build: check: targets: $targets"
	echo "platform-image-build: check: layers and build directory: $phys"
	echo "platform-image-build: check: artefacts: $out"
	[ "$repro" -eq 0 ] || echo "platform-image-build: check: --repro: two builds in $phys.repro-a and $phys.repro-b, compared before publishing"
	echo "platform-image-build: check: OK, nothing fetched or built"
	exit 0
fi

# --repro: this script twice, each in its own freshly emptied layer, build and
# output directories ($phys.repro-a, $phys.repro-b; $out.repro-a, -b), under
# the same pinned layers; the two outputs are compared by
# platform-image-repro-compare.sh, and $out is written only when they match.
# A directory is emptied only when absent, empty or marked by this mode.
if [ "$repro" -eq 1 ]; then
	repro_marker=.platform-image-repro-dir
	rdirs=()
	routs=()
	for k in a b; do
		d=$phys.repro-$k
		if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then
			die "$d is not a plain directory; refusing"
		fi
		if [ -d "$d" ]; then
			any=0
			for f in "$d"/* "$d"/.[!.]* "$d"/..?*; do
				if [ -e "$f" ] || [ -L "$f" ]; then any=1; fi
			done
			if [ "$any" -eq 1 ] && { [ ! -f "$d/$repro_marker" ] || [ -L "$d/$repro_marker" ]; }; then
				die "$d exists and was not written by --repro (no $repro_marker); remove it yourself"
			fi
			rm -rf "$d"
		fi
		mkdir -p "$d" "$d/sstate-cache"
		printf '%s\n' "written by scripts/platform-image-build.sh --repro; the script may delete this directory" >"$d/$repro_marker"
		rdirs+=("$d")
		routs+=("$out.repro-$k")
	done
	# Build 1 takes its stamp from the wall clock; build 2 a fixed one in
	# another year, month, day and time of day, so an artefact that carries the
	# stamp differs between the two (the two builds of a run are otherwise only
	# hours apart, usually on the same day).
	rstamps=("" 20380119031407)
	for i in 0 1; do
		echo "platform-image-build: repro: build $((i + 1)) of 2 in ${rdirs[$i]}"
		PLATFORM_IMAGE_REPRO_STAMP=${rstamps[$i]} SSTATE_DIR=${rdirs[$i]}/sstate-cache PLATFORM_IMAGE_OUT=${routs[$i]} "$BASH" "$root/scripts/platform-image-build.sh" "${rdirs[$i]}" ||
			die "build $((i + 1)) of 2 failed; nothing published"
	done
	"$BASH" "$root/scripts/platform-image-repro-compare.sh" "${routs[0]}" "${routs[1]}" ||
		die "not reproducible: the two builds differ (outputs kept in ${routs[0]} and ${routs[1]}); nothing published"
	check_out
	rm -rf "$out"
	mkdir -p "$out"
	cp -R "${routs[0]}/." "$out/"
	(cd "$out" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS does not verify in $out"
	rm -rf "${routs[0]}" "${routs[1]}"
	n=0
	while IFS= read -r _; do n=$((n + 1)); done <"$out/SHA256SUMS"
	echo "platform-image-build: OK, $n artefacts in $out (two builds identical)"
	exit 0
fi

# Remove the files bitbake generates into the layer checkouts (the next fetch
# refuses a layer with ignored files); anything else fails closed.
. "$root/scripts/platform-image-layers.sh"
pyshtables_clean ""
pycache_clean "$lock" ""
"${PLATFORM_IMAGE_FETCH:-$root/scripts/platform-image-fetch.sh}" "$lock" "$dir"
dir=$(cd "$dir" && pwd -P)
build=$dir/build
conf=$build/conf

want_local=$(cat "$localt")
want_bbl=$(sed -e "s|##FETCH_DIR##|$dir|g" -e "s|##REPO_DIR##|$root|g" "$bblt")
for pair in "local.conf:$want_local" "bblayers.conf:$want_bbl"; do
	n=${pair%%:*}
	w=${pair#*:}
	if [ "$force" != 1 ] && [ -e "$conf/$n" ] && [ "$(cat "$conf/$n")" != "$w" ]; then
		die "$conf/$n exists and differs from the template; remove it, or set PLATFORM_IMAGE_BUILD_FORCE=1 to overwrite it"
	fi
done
mkdir -p "$conf"
printf '%s\n' "$want_local" >"$conf/local.conf"
printf '%s\n' "$want_bbl" >"$conf/bblayers.conf"

cpus=$(nproc 2>/dev/null || echo 6)
[ "$cpus" -le 16 ] || cpus=16
export BB_NUMBER_THREADS=${BB_NUMBER_THREADS:-$cpus} PARALLEL_MAKE=${PARALLEL_MAKE:--j $cpus}
# TRUSTED_IMX95_FTPM_NV: the fTPM NV backend selection (the owner's decision, docs/ftpm/build.md) is one
# value for this build and for scripts/secure-world-build.sh, so an exported
# value reaches bitbake too (checked against bitbake -e below).
export BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} BB_NUMBER_THREADS PARALLEL_MAKE TRUSTED_IMX95_FTPM_NV"
# --repro hands each build its own SSTATE_DIR (set above); bitbake must see it.
if [ -n "${SSTATE_DIR:-}" ]; then
	export SSTATE_DIR BB_ENV_PASSTHROUGH_ADDITIONS="$BB_ENV_PASSTHROUGH_ADDITIONS SSTATE_DIR"
fi

export BITBAKEDIR=$dir/sources/bitbake
restore_u=0
case $- in *u*) restore_u=1 ;; esac
set +u
# shellcheck disable=SC1091
. "$dir/sources/openembedded-core/oe-init-build-env" "$build" "$BITBAKEDIR" >/dev/null
[ "$restore_u" -eq 0 ] || set -u
command -v bitbake >/dev/null 2>&1 || die "bitbake is not on PATH; run this on a Yocto build host"
if [ -e "$build/bitbake.sock" ]; then
	echo "platform-image-build: a BitBake server from an earlier run holds $build/bitbake.sock; stopping it" >&2
	bitbake -m >/dev/null 2>&1 || true
fi
trap 'bitbake -m >/dev/null 2>&1 || true' EXIT

# This checkout's own layer (platform-image/: layer, templates) as the build
# sees it: the commit, and when the tree differs from it, the sha256 of the
# status and the diff (recorded, not refused).
checkout_commit=$(git -C "$root" rev-parse HEAD 2>/dev/null || true)
[ -n "$checkout_commit" ] || checkout_commit=unknown
inputs_status=$(git -C "$root" status --porcelain --untracked-files=all --ignored -- platform-image 2>/dev/null || echo unknown)
if [ -z "$inputs_status" ]; then
	inputs_dirty=no
	inputs_sha=-
else
	inputs_dirty=yes
	inputs_sha=$({
		echo "$inputs_status"
		git -C "$root" diff HEAD -- platform-image 2>/dev/null || true
	} | sha256sum | sed 's/ .*//')
fi

# BitBake also loads conf/auto.conf, conf/site.conf and any other *.conf next to
# the generated local.conf and bblayers.conf: configuration this script did not
# write. Refused, unless ALLOW_DIRTY=1, which records dirty=yes and a hash of
# each file (so platform-image-verify.sh rejects it without --allow-dirty).
extra_conf=
extra_names=
for f in "$conf"/*.conf; do
	[ -e "$f" ] || [ -L "$f" ] || continue
	case ${f##*/} in local.conf | bblayers.conf) continue ;; esac
	extra_names="$extra_names ${f##*/}"
	extra_conf="$extra_conf${extra_conf:+
}platform_image_extra_conf=${f##*/}:$(sha256sum <"$f" | sed 's/ .*//')"
done
if [ -n "$extra_conf" ]; then
	[ "${ALLOW_DIRTY:-}" = 1 ] || die "$conf holds configuration this script did not write (${extra_names# }); remove it, or set ALLOW_DIRTY=1 to build anyway (recorded as platform_image_dirty=yes)"
	inputs_dirty=yes
fi

# What bitbake will use, not only the templates: a reused build/conf may hold an
# auto.conf or site.conf. MACHINE, DISTRO, INIT_MANAGER and the prohibited image
# features are checked for each target (the checks platform-image-parse.sh runs).
want_init=$(sed -n 's/^INIT_MANAGER[[:space:]]*=[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$root/platform-image/conf/distro/trusted-imx95.conf" | sed -n '$p')
[ -n "$want_init" ] || die "no INIT_MANAGER in the distro conf"
export effective_who=platform-image-build
effective_distro=
# shellcheck disable=SC1091
. "$root/scripts/platform-image-effective.sh"
# The fTPM NV backend bitbake builds the image with (the optee-ftpm recipe's
# datastore, which holds the recipe default too) against the selection of
# scripts/secure-world-build.sh, resolved here with the same helper from the
# environment, the templates, this build's conf/*.conf and every file they
# include or require. The two must be equal whether or not a selector is
# exported: the boot container's tee.bin and the image's OP-TEE must use the
# same storage (docs/SPEC.md, secure storage). Configuration the helper cannot
# resolve is refused. The debug image refuses rpmb on the effective value,
# whichever way it was set. All of it runs before any image target is queried
# (`bitbake -e <image>`) or built, so a metadata error of an image cannot hide a
# selector mismatch (plan 378, slice 10).
effective_nv=$(bbval "$(bitbake -e optee-ftpm)" TRUSTED_IMX95_FTPM_NV)
case $effective_nv in
reefs | rpmb) ;;
*) die "bitbake -e optee-ftpm: TRUSTED_IMX95_FTPM_NV is '$effective_nv', not reefs or rpmb" ;;
esac
case " $targets " in
*" trusted-imx95-image-debug "*)
	[ "$effective_nv" != rpmb ] || die "the debug image is for development boards only: the effective TRUSTED_IMX95_FTPM_NV is rpmb (production); build trusted-imx95-image only, or select reefs"
	;;
esac
ftpm_nv_who=platform-image-build
# shellcheck source=scripts/ftpm-nv-select.sh
. "$root/scripts/ftpm-nv-select.sh"
ftpm_nv_select "$root" "$conf" || exit 1
if [ "$effective_nv" != "$ftpm_nv" ]; then
	die "the fTPM NV backends disagree: TRUSTED_IMX95_FTPM_NV is '$ftpm_nv' in $ftpm_nv_src (what make secure-world builds tee.bin with) but bitbake uses '$effective_nv' (an assignment BitBake reads that the standalone build does not, or the reverse); make them equal"
fi
echo "platform-image-build: fTPM NV backend $effective_nv (TRUSTED_IMX95_FTPM_NV, $ftpm_nv_src)"
# OP-TEE (optee-os) must use the TA's selection; the level line the image carries.
ftpm_nv_report_check "$effective_nv" "$root"
echo "platform-image-build: fTPM NV protection level '$effective_nv_level' (optee-ftpm)"

# BOOT_FILES names its dtb as a literal while the machine comes from the lock:
# each target's effective KERNEL_DEVICETREE (from the same `bitbake -e` of the
# image, whose boot files come from it) must list that dtb by basename, so a
# machine change fails here, before bitbake builds or anything is published.
boot_dtb=
for f in $BOOT_FILES; do
	case $f in *.dtb)
		[ -z "$boot_dtb" ] || die "BOOT_FILES names more than one dtb ($BOOT_FILES)"
		boot_dtb=$f
		;;
	esac
done
[ -n "$boot_dtb" ] || die "BOOT_FILES names no dtb ($BOOT_FILES)"
for t in $targets; do
	effective_check "$t" "$machine" "$distro" "$want_init"
	dtb_found=
	set -f
	for f in $effective_kernel_devicetree; do
		[ "${f##*/}" != "$boot_dtb" ] || dtb_found=1
	done
	set +f
	[ -n "$dtb_found" ] || die "$boot_dtb is not in the effective KERNEL_DEVICETREE of $machine ($effective_kernel_devicetree)"
done
distro=$effective_distro

# The U-Boot revision bitbake builds (u-boot-imx's effective SRCREV), recorded
# as uboot_commit in build-info.txt, where scripts/boot-image-inputs.sh
# --platform-image compares it with boot-container/inputs.lock. Anything but a
# 40-digit lower-case commit (none, AUTOREV, a short or a tag value) fails
# here, before bitbake builds.
uboot_env=$(bitbake -e u-boot-imx)
uboot_commit=$(bbval "$uboot_env" SRCREV)
[[ $uboot_commit =~ ^[0-9a-f]{40}$ ]] ||
	die "bitbake -e u-boot-imx: SRCREV is '$uboot_commit', not a 40-digit lower-case commit"
# U-Boot's fTPM NV selection must be the TA's, the comparison its do_compile
# pre-function makes. It is recorded as uboot_ftpm_nv in build-info.txt, where
# scripts/boot-image-inputs.sh compares it with that of tee.bin.
uboot_ftpm_nv=$(bbval "$uboot_env" TRUSTED_IMX95_FTPM_NV)
[ "$uboot_ftpm_nv" = "$effective_nv" ] ||
	die "bitbake -e u-boot-imx: TRUSTED_IMX95_FTPM_NV is '$uboot_ftpm_nv', the TA (bitbake -e optee-ftpm) uses '$effective_nv'; one value must reach both recipes"
# The machine configuration sets DDR_FIRMWARE_NAME, so every recipe shows it.
oei_training_files "$(bbval "$uboot_env" DDR_FIRMWARE_NAME)"

# PLATFORM_IMAGE_REPRO_STAMP (14 digits, set by --repro for its second build):
# bitbake's build stamp (DATETIME, and so IMAGE_VERSION_SUFFIX and the deployed
# kernel, dtb and image names) is that value instead of the wall clock, through
# a -R (postread) file outside conf/. A stamp that reaches an artefact then
# makes the two builds differ. The file must set DATETIME itself: bitbake's
# cooker sets DATE and TIME to the wall clock when each build starts
# (BBCooker.buildSetVars in bitbake's lib/bb/cooker.py), after the -R file, so
# DATE and TIME there alone never reach a task (the seventh --repro run's
# build 2 got wall-clock names; `bitbake -e` does not show it).
stamp_args=()
if [ -n "${PLATFORM_IMAGE_REPRO_STAMP:-}" ]; then
	case $PLATFORM_IMAGE_REPRO_STAMP in
	[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
	*) die "PLATFORM_IMAGE_REPRO_STAMP must be 14 digits (YYYYMMDDHHMMSS), got '$PLATFORM_IMAGE_REPRO_STAMP'" ;;
	esac
	printf 'DATE = "%s"\nTIME = "%s"\nDATETIME = "%s"\n' "${PLATFORM_IMAGE_REPRO_STAMP:0:8}" "${PLATFORM_IMAGE_REPRO_STAMP:8:6}" "$PLATFORM_IMAGE_REPRO_STAMP" >"$dir/repro-stamp.conf"
	stamp_args=(-R "$dir/repro-stamp.conf")
	echo "platform-image-build: build stamp $PLATFORM_IMAGE_REPRO_STAMP (not the wall clock)"
fi

start=$(date +%s)
# PLATFORM_IMAGE_BITBAKE_ARGS (for example -k) goes before the targets.
# shellcheck disable=SC2086
bitbake ${PLATFORM_IMAGE_BITBAKE_ARGS:-} ${stamp_args[@]+"${stamp_args[@]}"} $targets
elapsed=$(($(date +%s) - start))

# The SOURCE_DATE_EPOCH bitbake used for the first target.
# shellcheck disable=SC2086
sde=$(bitbake -e ${targets%% *} | sed -n 's/^\(export[[:space:]][[:space:]]*\)\{0,1\}SOURCE_DATE_EPOCH="\(.*\)"$/\2/p' | sed -n '$p')
case $sde in '' | *[!0-9]*) sde= ;; esac
[ -n "$sde" ] || die "no SOURCE_DATE_EPOCH in bitbake -e"

deploy=$build/tmp/deploy/images/$machine
[ -d "$deploy" ] || die "no deploy directory $deploy after the build"
# The device-tree gate (docs/secure-world/dma-posture.md): every *.dtb at the
# top of the deploy directory goes through scripts/platform-image-dt-check.sh
# before anything is published. A finding or no *.dtb (exit 1), and a blob,
# lock or open-findings list it cannot read (exit 2), end the build here, so
# $out is left as it was and no SHA256SUMS is written. Nothing skips the gate.
# --repro needs nothing more: each of its two builds is a run of this script,
# gated here before its staged output exists, so neither can reach $out.
dt_gate_rc=0
dt_gate_out=$("$BASH" "$root/scripts/platform-image-dt-check.sh" "$deploy" 2>&1) || dt_gate_rc=$?
dt_gate_summary=
while IFS= read -r l; do
	case $l in "SUMMARY platform-image-dt: "*) dt_gate_summary=$l ;; esac
done <<<"$dt_gate_out"
# A gate that exits 0 without its PASS summary is not a pass either.
if [ "$dt_gate_rc" -ne 0 ] || [[ $dt_gate_summary != "SUMMARY platform-image-dt: PASS "* ]]; then
	printf '%s\n' "$dt_gate_out" >&2
	die "the device-tree gate failed (exit $dt_gate_rc) on $deploy: ${dt_gate_summary:-no SUMMARY line}; nothing published"
fi
printf '%s\n' "$dt_gate_out"
check_out
rm -rf "$out"
mkdir -p "$out"
printf '%s\n' "written by scripts/platform-image-build.sh; the script may delete this directory" >"$out/$out_marker"
n=0
for t in $targets; do
	# Real files only (the deploy directory links the latest build by a plain
	# name): the wic image, its bmap, the rootfs tarballs (plain .tar and
	# compressed) and the ext4. The
	# debug image's prefix "-debug-" never matches the production one.
	# The package manifest and the SPDX SBOM (create-spdx stays on) are
	# published with them: what went into the image. A target with an image
	# artefact but no SBOM is a build fault.
	t_img=0
	t_spdx=0
	for f in "$deploy/$t-$machine"*; do
		[ -f "$f" ] && [ ! -L "$f" ] || continue
		case $f in
		*.testdata.json | *.env | *.qemuboot.conf) continue ;;
		*.spdx.json) t_spdx=1 ;;
		*.manifest) ;;
		# A bmap alone is metadata, not an image: it does not count.
		*.wic.bmap) ;;
		# An image ends in one of IMAGE_SUFFIXES; anything else is not copied.
		*) is_image "$f" || continue; t_img=1 ;;
		esac
		cp "$f" "$out/"
		n=$((n + 1))
	done
	[ "$t_img" -eq 1 ] || die "the build left no wic or rootfs image for $t (a bmap, manifest or SBOM alone is not an image)"
	[ "$t_spdx" -eq 1 ] || die "the build left no SPDX SBOM (.spdx.json) for $t"
done
[ "$n" -gt 0 ] || die "the build left no wic or rootfs artefact for: $targets"
# The boot files by content (the undated names are links to dated copies).
for f in $BOOT_FILES; do
	[ -f "$deploy/$f" ] || die "the deploy directory has no $f ($deploy)"
	cp -L "$deploy/$f" "$out/$f"
	n=$((n + 1))
done
# The boot container's U-Boot, SPL and OEI, by content, before SHA256SUMS.
while read -r f src; do
	[ -f "$deploy/$src" ] || die "the deploy directory has no $src, the boot container's $f ($deploy)"
	cp -L "$deploy/$src" "$out/$f"
	n=$((n + 1))
done < <(container_inputs "$machine")
check_oei "$out/oei.bin" "$deploy/imx-boot-tools"
(cd "$out" && sha256sum -- * >SHA256SUMS)
{
	echo "# platform-image build-info (provisional, pending #14)"
	echo "machine=$machine"
	echo "distro=$distro"
	echo "targets=$targets"
	echo "SOURCE_DATE_EPOCH=$sde"
	echo "build_seconds=$elapsed"
	echo "checkout_commit=$checkout_commit"
	echo "platform_image_dirty=$inputs_dirty"
	echo "platform_image_dirty_sha256=$inputs_sha"
	echo "uboot_commit=$uboot_commit"
	echo "uboot_ftpm_nv=$uboot_ftpm_nv"
	printf '%s' "$oei_part_lines"
	[ -z "$extra_conf" ] || printf '%s\n' "$extra_conf"
	echo "manifest_commit=$(sed -n 's/^manifest_commit=//p' "$lock")"
	sed -n 's/^\(layer_[A-Za-z0-9_]*_commit=.*\)$/\1/p' "$lock"
} >"$out/build-info.txt"
echo "platform-image-build: OK, $n artefacts in $out"
