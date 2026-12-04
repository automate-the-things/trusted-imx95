#!/usr/bin/env bash
# platform-image-kernel-resolve.sh [--lock FILE] [--bsp-lock FILE] [--work DIR]
#                                  [--cache DIR] [--toolchain DIR] [--repo URL]
#                                  [--required FILE] [--fragment FILE]...
#
# `make platform-image-kernel-resolve`: resolves the image kernel's
# configuration fragments with the kernel's own Kconfig tooling, without
# bitbake, and reports every symbol. The kernel source is the pin in
# platform-image/manifest.lock (kernel_repo, kernel_ref, kernel_commit,
# kernel_defconfig): the tag is fetched, must peel to kernel_commit, and that
# commit is checked out. The cross toolchain is secure-world/bsp.lock's
# TOOLCHAIN_URL, checked against TOOLCHAIN_SHA256 as scripts/secure-world-build.sh
# does (the same cache directory, so one download serves both).
#
# The steps are the ones kernel-yocto runs: `make <kernel_defconfig>`, then
# scripts/kconfig/merge_config.sh -m with the fragments in the order the
# bbappend's SRC_URI lists them, then `make olddefconfig`. Then every
# assignment of every fragment and every line of platform-image/kernel-required.txt
# is compared with the resolved .config, one line per symbol:
#   kept      the .config has the value asked for
#   dropped   it does not; the line names the value the .config has
# An n is met by "# CONFIG_X is not set" or by the symbol's absence. Any
# dropped symbol or differing required value exits 1 (fail closed).
#
# --toolchain DIR uses an extracted toolchain (DIR/bin/aarch64-none-linux-gnu-*)
# instead of fetching the pinned one; --repo URL fetches the pinned tag from
# another repository (a mirror). The tag must still peel to kernel_commit.
# The work directory (outside the checkout by default) is created fresh each run.
# Needs network (the kernel and the toolchain), a host compiler, flex and bison.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
lock=$root/platform-image/manifest.lock
bsp_lock=$root/secure-world/bsp.lock
required=$root/platform-image/kernel-required.txt
bbappend=$root/platform-image/recipes-kernel/linux/linux-imx_%.bbappend
cachebase=${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/trusted-imx95
work=$cachebase/kernel-resolve/work
cache=$cachebase/secure-world/cache
toolchain=
repo=
fragments=()

die() {
	echo "platform-image-kernel-resolve: $*" >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case "$1" in
	--lock) lock=${2:?--lock needs a file} && shift 2 ;;
	--bsp-lock) bsp_lock=${2:?--bsp-lock needs a file} && shift 2 ;;
	--work) work=${2:?--work needs a directory} && shift 2 ;;
	--cache) cache=${2:?--cache needs a directory} && shift 2 ;;
	--toolchain) toolchain=${2:?--toolchain needs a directory} && shift 2 ;;
	--repo) repo=${2:?--repo needs a URL} && shift 2 ;;
	--required) required=${2:?--required needs a file} && shift 2 ;;
	--fragment) fragments+=("${2:?--fragment needs a file}") && shift 2 ;;
	-h | --help)
		echo "usage: platform-image-kernel-resolve.sh [--lock FILE] [--bsp-lock FILE] [--work DIR] [--cache DIR] [--toolchain DIR] [--repo URL] [--required FILE] [--fragment FILE]..."
		exit 0
		;;
	*) die "unknown argument: $1" ;;
	esac
done

# --- The pins ------------------------------------------------------------------

# lock_value <file> <key>: the value of the one key=value line; dies when the
# key is missing or set twice. The lock is parsed, never sourced.
lock_value() {
	local l v='' n=0
	[ -f "$1" ] || die "$1: no such lock file"
	while IFS= read -r l || [ -n "$l" ]; do
		case "$l" in "$2="*)
			n=$((n + 1))
			v=${l#*=}
			;;
		esac
	done <"$1"
	[ "$n" -eq 1 ] || die "$1: $2 is set $n times, want once"
	printf '%s\n' "$v"
}

kernel_repo=$(lock_value "$lock" kernel_repo)
kernel_ref=$(lock_value "$lock" kernel_ref)
kernel_commit=$(lock_value "$lock" kernel_commit)
defconfig=$(lock_value "$lock" kernel_defconfig)
[[ "$kernel_repo" =~ ^https://github\.com/[A-Za-z0-9._/-]+$ ]] || die "$lock: kernel_repo must be an https://github.com/ URL, not $kernel_repo"
[[ "$kernel_ref" =~ ^refs/tags/[A-Za-z0-9._-]+$ ]] || die "$lock: kernel_ref must be refs/tags/<tag>, not $kernel_ref"
[[ "$kernel_commit" =~ ^[0-9a-f]{40}$ ]] || die "$lock: kernel_commit must be a 40-hex commit, not $kernel_commit"
[[ "$defconfig" =~ ^[A-Za-z0-9_.-]+_defconfig$ ]] || die "$lock: kernel_defconfig must name a <name>_defconfig, not $defconfig"
[ -n "$repo" ] || repo=$kernel_repo

if [ -z "$toolchain" ]; then
	tc_url=$(lock_value "$bsp_lock" TOOLCHAIN_URL)
	tc_sha=$(lock_value "$bsp_lock" TOOLCHAIN_SHA256)
	[[ "$tc_url" =~ ^https://developer\.arm\.com/[A-Za-z0-9./_-]+$ ]] || die "$bsp_lock: TOOLCHAIN_URL must be an https://developer.arm.com/ URL, not $tc_url"
	[[ "$tc_sha" =~ ^[0-9a-f]{64}$ ]] || die "$bsp_lock: TOOLCHAIN_SHA256 must be 64 hex, not $tc_sha"
fi

# The fragments, in the bbappend's SRC_URI order (kernel-yocto merges them in
# that order), unless --fragment names them.
if [ "${#fragments[@]}" -eq 0 ]; then
	[ -f "$bbappend" ] || die "$bbappend: no such file"
	fdir=${bbappend%/*}/files
	while IFS= read -r l || [ -n "$l" ]; do
		case "$l" in 'SRC_URI += "'*) ;; *) continue ;; esac
		for w in $l; do
			w=${w#\"} && w=${w%\"}
			case "$w" in file://*.cfg) fragments+=("$fdir/${w#file://}") ;; esac
		done
	done <"$bbappend"
	[ "${#fragments[@]}" -gt 0 ] || die "$bbappend: no file://*.cfg in SRC_URI"
fi
for f in "${fragments[@]}" "$required"; do
	[ -f "$f" ] || die "$f: no such file"
done

# --- The host --------------------------------------------------------------------

# Kconfig's host programs (conf, the lexer and the parser) are built with the
# host compiler, flex and bison; a missing one fails here, before any fetch.
for tool in git make tar sha256sum gcc flex bison; do
	command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH"
done
if [ -z "$toolchain" ]; then
	[ "$(uname -s)-$(uname -m)" = Linux-x86_64 ] ||
		die "the pinned toolchain is an x86_64 Linux build, this host is $(uname -s)-$(uname -m)"
	command -v curl >/dev/null 2>&1 || die "curl is not on PATH"
fi

# A fresh work directory each run: one this script made earlier (it holds the
# marker) is removed; any other non-empty directory is refused.
marker=.platform-image-kernel-resolve-work
if [ -e "$work" ]; then
	[ -d "$work" ] || die "--work $work is not a directory"
	if [ -e "$work/$marker" ]; then
		rm -rf "$work"
	elif [ -n "$(ls -A "$work")" ]; then
		die "--work $work is not empty and was not made by this script; name an empty or new directory"
	fi
fi
mkdir -p "$work"
work=$(cd "$work" && pwd -P)
: >"$work/$marker"
logs=$work/logs
mkdir -p "$logs"

# step <name> <command...>: the command's output goes to logs/<name>.log; on
# failure the log's tail is printed and the run stops.
step() {
	local name=$1
	shift
	if ! "$@" >"$logs/$name.log" 2>&1; then
		tail -n 30 "$logs/$name.log" >&2
		die "$name failed; full log: $logs/$name.log"
	fi
}

# --- The toolchain ---------------------------------------------------------------

if [ -z "$toolchain" ]; then
	mkdir -p "$cache"
	cache=$(cd "$cache" && pwd -P)
	tarball=$cache/${tc_url##*/}
	fetch_toolchain() {
		local got
		if [ -f "$tarball" ] && [ "$(sha256sum "$tarball" | cut -d' ' -f1)" = "$tc_sha" ]; then
			echo "cached $tarball"
		else
			curl -fsSL --retry 3 -o "$tarball.part" "$tc_url"
			got=$(sha256sum "$tarball.part" | cut -d' ' -f1)
			[ "$got" = "$tc_sha" ] || {
				rm -f "$tarball.part"
				echo "toolchain SHA-256 $got, pinned $tc_sha"
				return 1
			}
			mv "$tarball.part" "$tarball"
		fi
		mkdir -p "$work/toolchain"
		tar -xJf "$tarball" -C "$work/toolchain" --strip-components=1
	}
	step toolchain fetch_toolchain
	toolchain=$work/toolchain
fi
toolchain=$(cd "$toolchain" && pwd -P)
cross=$toolchain/bin/aarch64-none-linux-gnu-
[ -x "${cross}gcc" ] || die "the toolchain has no bin/aarch64-none-linux-gnu-gcc"

# --- The kernel source -------------------------------------------------------------

src=$work/linux
fetch_kernel() {
	local got
	git init -q "$src"
	git -C "$src" fetch -q --depth 1 "$repo" "$kernel_ref"
	got=$(git -C "$src" rev-parse "FETCH_HEAD^{commit}")
	[ "$got" = "$kernel_commit" ] || {
		echo "$kernel_ref peels to $got, pinned kernel_commit $kernel_commit"
		return 1
	}
	git -C "$src" -c advice.detachedHead=false checkout -q "$kernel_commit"
	[ "$(git -C "$src" rev-parse HEAD)" = "$kernel_commit" ] || {
		echo "checked out $(git -C "$src" rev-parse HEAD), pinned kernel_commit $kernel_commit"
		return 1
	}
}
step kernel-fetch fetch_kernel
echo "platform-image-kernel-resolve: kernel $kernel_ref at $kernel_commit, $defconfig, toolchain $("${cross}gcc" -dumpversion 2>/dev/null || echo unknown)"

# --- Resolve ---------------------------------------------------------------------

# kmake <args...>: the kernel's make with only these variables in the
# environment, so nothing from the caller's (CFLAGS, MAKEFLAGS, KCONFIG_*, ...)
# changes the result. PATH is the caller's, so host tools installed outside
# /usr/bin (flex and bison unpacked under a cache directory) are found.
out=$work/build
mkdir -p "$out" "$work/home"
make_bin=$(command -v make)
kenv=(env -i PATH="$PATH" HOME="$work/home" LC_ALL=C TZ=UTC ARCH=arm64 CROSS_COMPILE="$cross")
kmake() {
	"${kenv[@]}" "$make_bin" -C "$src" O="$out" ARCH=arm64 CROSS_COMPILE="$cross" "$@"
}
step defconfig kmake "$defconfig"
merge() {
	(cd "$src" && "${kenv[@]}" /bin/sh scripts/kconfig/merge_config.sh -m -O "$out" "$out/.config" "${fragments[@]}")
}
step merge merge
step olddefconfig kmake olddefconfig
cfg=$out/.config
[ -f "$cfg" ] || die "$cfg was not generated"

# --- Compare ----------------------------------------------------------------------

# The .config, parsed by the rules of scripts/platform-image-kernel-config.sh.
declare -A got=()
while IFS= read -r l || [ -n "$l" ]; do
	if [[ $l =~ ^#\ CONFIG_([A-Z0-9_]+)\ is\ not\ set$ ]]; then
		got[${BASH_REMATCH[1]}]=n
	elif [[ $l =~ ^CONFIG_([A-Z0-9_]+)=(.*)$ ]]; then
		got[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
	fi
done <"$cfg"

kept=0 dropped=0
# check <source> <symbol> <value>: one line, kept or dropped.
check() {
	local g=${got[$2]:-}
	if [ -z "$g" ] && [ "$3" = n ]; then g=n; fi
	if [ "$g" = "$3" ]; then
		echo "kept     $1 $2=$3"
		kept=$((kept + 1))
	else
		echo "dropped  $1 $2=$3: the resolved .config has ${g:-no $2}"
		dropped=$((dropped + 1))
	fi
}

for f in "${fragments[@]}"; do
	n=0
	while IFS= read -r l || [ -n "$l" ]; do
		if [[ $l =~ ^#\ CONFIG_([A-Z0-9_]+)\ is\ not\ set$ ]]; then
			check "${f##*/}" "${BASH_REMATCH[1]}" n
		elif [[ $l =~ ^CONFIG_([A-Z0-9_]+)=(.*)$ ]]; then
			check "${f##*/}" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
		else
			continue
		fi
		n=$((n + 1))
	done <"$f"
	[ "$n" -gt 0 ] || die "$f: no assignments"
done
n=0
while IFS= read -r l || [ -n "$l" ]; do
	case $l in '' | '#'*) continue ;; esac
	[[ $l =~ ^([A-Z0-9_]+)=(.+)$ ]] || die "$required: not SYMBOL=value: $l"
	check required "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
	n=$((n + 1))
done <"$required"
[ "$n" -gt 0 ] || die "$required: no required symbols"

echo "platform-image-kernel-resolve: $kept kept, $dropped dropped ($cfg)"
[ "$dropped" -eq 0 ] || die "$dropped symbol(s) dropped or differ; see the dropped lines above"
echo "platform-image-kernel-resolve: OK"
