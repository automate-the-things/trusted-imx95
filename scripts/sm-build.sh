#!/usr/bin/env bash
# sm-build.sh [--check] [lock]: build NXP's System Manager (m33_image.bin)
# from the pins in the lock (default system-manager/sm.lock), twice, each in
# its own clean tree, and fail unless both images are identical.
#
#   --check  validate the lock and stop (offline)
#
# Every input is pinned and checked: the imx-sm commit behind the tag, the
# board configuration file's SHA-256 (the upstream file, unchanged), and the
# Arm GNU Toolchain tarball's SHA-256. The image's build date and time are the
# commit's (SOURCE_DATE_EPOCH, and a `date` shim below), so they do not vary
# between builds.
#
# Output in SM_OUT (default out/system-manager, gitignored): m33_image.bin,
# SHA256SUMS and sm-manifest.txt (the pins and both builds' digests), with
# the downloads cached under cache/ for the next run. Run it in the
# devcontainer image with `make docker-run CMD='make system-manager'`, or in
# any Linux x86_64 environment with git, curl, tar, xz, make, perl, python3
# and sha256sum (docs/system-manager-config/build.md).
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
check_only=0
if [ "${1:-}" = --check ]; then
	check_only=1
	shift
fi
lock=${1:-$root/system-manager/sm.lock}
die() {
	echo "sm-build: $*" >&2
	exit 1
}
[ -f "$lock" ] || die "no lock file: $lock"

# Parse, never source: only the known keys, each once, each well formed.
keys="sm_repo sm_tag sm_commit sm_config sm_config_file sm_config_sha256 sm_patch_sha256 sm_patched_config_sha256 sm_monitor_mode toolchain_version toolchain_url toolchain_sha256"
declare -A pin=()
n=0
while IFS= read -r line || [ -n "$line" ]; do
	n=$((n + 1))
	case $line in '' | '#'*) continue ;; esac
	[[ $line =~ ^([a-z0-9_]+)=(.+)$ ]] || die "$lock:$n: not key=value: $line"
	k=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
	case " $keys " in *" $k "*) ;; *) die "$lock:$n: unknown key $k" ;; esac
	[ -z "${pin[$k]+set}" ] || die "$lock:$n: $k set twice"
	pin[$k]=$v
done <"$lock"
for k in $keys; do
	[ -n "${pin[$k]+set}" ] || die "$lock: $k is missing"
done
want() { [[ ${pin[$1]} =~ $2 ]] || die "$lock: $1 must be $3: ${pin[$1]}"; }
want sm_repo '^(https|file)://[^[:space:]]+$' "an https:// or file:// URL"
want toolchain_url '^(https|file)://[^[:space:]]+\.tar\.xz$' "an https:// or file:// URL of a .tar.xz"
want sm_tag '^[A-Za-z0-9._-]+$' "a tag name"
want sm_commit '^[0-9a-f]{40}$' "a full 40-hex commit"
want sm_config '^[A-Za-z0-9_-]+$' "a configuration name"
want sm_config_file '^configs/([a-z]+/)?[A-Za-z0-9_-]+\.cfg$' "a .cfg path under configs/"
want sm_config_sha256 '^[0-9a-f]{64}$' "a SHA-256"
want sm_patch_sha256 '^[0-9a-f]{64}$' "a SHA-256"
want sm_patched_config_sha256 '^[0-9a-f]{64}$' "a SHA-256"
want sm_monitor_mode '^[0-2]$' "0, 1 or 2"
want toolchain_version '^[0-9]+\.[0-9]+\.rel[0-9]+$' "an Arm GNU version such as 15.2.rel1"
want toolchain_sha256 '^[0-9a-f]{64}$' "a SHA-256"
[ "${pin[sm_config_file]##*/}" = "${pin[sm_config]}.cfg" ] ||
	die "$lock: sm_config_file ${pin[sm_config_file]} is not ${pin[sm_config]}.cfg"
if [ "$check_only" = 1 ]; then
	echo "sm-build: $lock OK (${pin[sm_tag]} ${pin[sm_commit]:0:12}, ${pin[sm_config]}, Arm GNU ${pin[toolchain_version]})"
	exit 0
fi

for t in git curl tar xz make perl python3 sha256sum; do
	command -v "$t" >/dev/null 2>&1 || die "$t is not on PATH"
done
out=${SM_OUT:-$root/out/system-manager}
jobs=${SM_JOBS:-$(nproc)}
mkdir -p "$out/cache"
out=$(cd "$out" && pwd -P)
start=$SECONDS
sha() { sha256sum "$1" | cut -d' ' -f1; }

# m7_clean <config>: the M7 LM's block of the (patched) configuration, from its
# "LM<n> ... name="M7"" line to the next LM line, holds no `test` key and no
# BRD_SM_CTRL_TEST* grant (the production rule of build.md section 7; the delta in
# system-manager/patches/0002). No M7 block is an error too.
m7_clean() {
	local l in=0 seen=0 bad=""
	while IFS= read -r l; do
		l=${l%%#*}
		if [[ $l =~ ^LM[0-9]+[[:space:]] ]]; then
			in=0
			if [[ $l == *'name="M7"'* ]]; then in=1; seen=1; fi
			continue
		fi
		[ "$in" = 1 ] || continue
		# The configuration tool refuses a file with no default test channel
		# ("missing default test channel"), so `test=default` stays.
		l=${l//test=default/}
		if [[ $l =~ (^|[[:space:],])test([=,[:space:]]|$) ]] || [[ $l == *BRD_SM_CTRL_TEST* ]]; then
			bad=$l
			break
		fi
	done <"$1"
	[ "$seen" = 1 ] || die "no M7 LM block in ${1##*/}"
	[ -z "$bad" ] || die "the M7 LM block of ${1##*/} still holds a test grant: $bad"
}

# The A55 secure window (SM_SECURE_BASE to SM_SECURE_END, inclusive) from the
# secure-world lock: every build refuses a DDR grant of any agent but AP-S that
# overlaps it (scripts/sm-grants-check.sh --secure-window).
sw_lock=${SM_SECURE_LOCK:-$root/secure-world/bsp.lock}
[ -r "$sw_lock" ] && [ -f "$sw_lock" ] || die "cannot read the secure window lock ${sw_lock##*/}"
win_base="" win_end=""
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in
	SM_SECURE_BASE=*) [ -z "$win_base" ] || die "${sw_lock##*/}: SM_SECURE_BASE twice"; win_base=${line#*=} ;;
	SM_SECURE_END=*) [ -z "$win_end" ] || die "${sw_lock##*/}: SM_SECURE_END twice"; win_end=${line#*=} ;;
	esac
done <"$sw_lock"
[[ $win_base =~ ^0x[0-9A-Fa-f]{1,16}$ ]] || die "${sw_lock##*/}: SM_SECURE_BASE must be hex with a 0x prefix, not '$win_base'"
[[ $win_end =~ ^0x[0-9A-Fa-f]{1,16}$ ]] || die "${sw_lock##*/}: SM_SECURE_END must be hex with a 0x prefix, not '$win_end'"
[ $((win_base)) -lt $((win_end)) ] || die "${sw_lock##*/}: SM_SECURE_BASE $win_base must be below SM_SECURE_END $win_end"

# The repository's patches of the configuration, in name order: their
# concatenation must match the lock before anything is downloaded.
patches_dir=$(cd "$(dirname "$lock")" && pwd -P)/patches
patches=("$patches_dir"/*.patch)
[ -f "${patches[0]}" ] || die "no patch in $patches_dir"
got=$(cat "${patches[@]}" | sha256sum | cut -d' ' -f1)
[ "$got" = "${pin[sm_patch_sha256]}" ] ||
	die "patches SHA-256 is $got, the lock pins ${pin[sm_patch_sha256]}"

# The toolchain: downloaded once, checked on every run, extracted fresh.
tarball="$out/cache/${pin[toolchain_url]##*/}"
if ! [ -f "$tarball" ] || [ "$(sha "$tarball")" != "${pin[toolchain_sha256]}" ]; then
	echo "sm-build: fetching ${pin[toolchain_url]}"
	curl -fsSL --retry 3 -o "$tarball.part" "${pin[toolchain_url]}"
	got=$(sha "$tarball.part")
	[ "$got" = "${pin[toolchain_sha256]}" ] ||
		{ rm -f "$tarball.part"; die "toolchain SHA-256 is $got, the lock pins ${pin[toolchain_sha256]}"; }
	mv "$tarball.part" "$tarball"
fi
rm -rf "$out/toolchain"
mkdir -p "$out/toolchain"
tar -C "$out/toolchain" -xJf "$tarball"
gccs=("$out"/toolchain/*/bin/arm-none-eabi-gcc)
[ -x "${gccs[0]}" ] || die "no bin/arm-none-eabi-gcc in ${tarball##*/}"
cross=${gccs[0]%gcc}

# The source: the tag fetched once into a bare cache, which must name the
# pinned commit.
src="$out/cache/imx-sm.git"
tag_ref="refs/tags/${pin[sm_tag]}"
if ! git -C "$src" rev-parse -q --verify "$tag_ref^{commit}" >/dev/null 2>&1; then
	echo "sm-build: fetching ${pin[sm_repo]} ${pin[sm_tag]}"
	rm -rf "$src"
	git init -q --bare "$src"
	git -C "$src" fetch -q --depth 1 "${pin[sm_repo]}" "+$tag_ref:$tag_ref"
fi
got=$(git -C "$src" rev-parse "$tag_ref^{commit}")
[ "$got" = "${pin[sm_commit]}" ] || die "${pin[sm_tag]} is commit $got, the lock pins ${pin[sm_commit]}"
epoch=$(git -C "$src" log -1 --format=%ct "${pin[sm_commit]}")

# imx-sm's sm/makefiles/build_info.mak stamps the image with `date +FORMAT`,
# which ignores SOURCE_DATE_EPOCH. A `date` first on PATH answers any
# `date +FORMAT` with the commit's time in UTC and passes every other call
# to the real one; NXP's makefiles stay unchanged.
real_date=$(command -v date)
mkdir -p "$out/shim"
# shellcheck disable=SC2016 # expands in the shim, not here
printf '%s\n' '#!/bin/sh' \
	'# scripts/sm-build.sh: `date +FORMAT` at SOURCE_DATE_EPOCH, in UTC.' \
	'case "$#:$1" in 1:+*) exec '"$real_date"' -u -d "@$SOURCE_DATE_EPOCH" "$1" ;; esac' \
	'exec '"$real_date"' "$@"' >"$out/shim/date"
chmod +x "$out/shim/date"

# build <n>: a clean checkout in tree-<n>, `make cfg` and `make all` as
# meta-imx's recipe runs them; prints the image's SHA-256.
build() {
	local tree="$out/tree-$1" log="$out/build-$1.log" img
	rm -rf "$tree"
	git -c advice.detachedHead=false clone -q --no-checkout "$src" "$tree"
	git -C "$tree" checkout -q --detach "${pin[sm_commit]}"
	got=$(sha "$tree/${pin[sm_config_file]}")
	[ "$got" = "${pin[sm_config_sha256]}" ] ||
		die "${pin[sm_config_file]} SHA-256 is $got, the lock pins ${pin[sm_config_sha256]}"
	local p
	for p in "${patches[@]}"; do
		git -C "$tree" apply "$p" || die "patch ${p##*/} does not apply to ${pin[sm_config_file]}"
	done
	got=$(sha "$tree/${pin[sm_config_file]}")
	[ "$got" = "${pin[sm_patched_config_sha256]}" ] ||
		die "patched ${pin[sm_config_file]} SHA-256 is $got, the lock pins ${pin[sm_patched_config_sha256]}"
	m7_clean "$tree/${pin[sm_config_file]}"
	"$root/scripts/sm-grants-check.sh" "$tree/${pin[sm_config_file]}" "$patches_dir/../m7-grants.txt" >&2 ||
		die "the M7 LM's grants differ from system-manager/m7-grants.txt"
	"$root/scripts/sm-grants-check.sh" --ap-s "$tree/${pin[sm_config_file]}" "$patches_dir/../ap-s-grants.txt" >&2 ||
		die "the AP-S grants differ from system-manager/ap-s-grants.txt, or an A55 agent holds a right over the Cortex-M7"
	"$root/scripts/sm-grants-check.sh" --ap-ns "$tree/${pin[sm_config_file]}" "$patches_dir/../ap-ns-grants.txt" >&2 ||
		die "the AP-NS grants differ from system-manager/ap-ns-grants.txt, or an A55 agent holds a right over the Cortex-M7"
	"$root/scripts/sm-grants-check.sh" --secure-window "$tree/${pin[sm_config_file]}" "$win_base" "$win_end" >&2 ||
		die "a DDR grant other than AP-S's overlaps the secure window $win_base to $win_end"
	# The map is checked beside the M7 and AP-S lists alone: both name each
	# power domain of their agent, and the AP-NS list names resources instead.
	# The owner of every AP-NS domain is still checked against the cfg.
	rm -rf "${out:?}/pd-map"
	mkdir -p "$out/pd-map"
	cp "$patches_dir/../power-domains.txt" "$patches_dir/../m7-grants.txt" "$patches_dir/../ap-s-grants.txt" "$out/pd-map/"
	"$root/scripts/sm-pd-map-check.sh" "$out/pd-map/power-domains.txt" "$tree/${pin[sm_config_file]}" >&2 ||
		die "system-manager/power-domains.txt does not hold for the patched ${pin[sm_config_file]}"
	# The fault posture (fault-posture.md): every item closed. Any exit but
	# 0, an open or unknown item (1) or an unreadable input (2), stops the
	# build before make.
	python3 "$root/scripts/sm-fault-posture-check.py" --strict --lock "$lock" "$tree/${pin[sm_config_file]}" >&2 ||
		die "the patched ${pin[sm_config_file]} fails scripts/sm-fault-posture-check.py --strict"
	if ! (cd "$tree" && export SOURCE_DATE_EPOCH="$epoch" SM_CROSS_COMPILE="$cross" PATH="$out/shim:$PATH" &&
		make config="${pin[sm_config]}" cfg &&
		make -j"$jobs" config="${pin[sm_config]}" M="${pin[sm_monitor_mode]}" V=1 all) >"$log" 2>&1; then
		tail -n 20 "$log" >&2
		die "build $1 failed; log: $log"
	fi
	# The generated SCMI table: the M7 agent holds PERF_M7 at ALL and no other
	# agent does (build.md section 5). Stdout goes to stderr, so `build` prints
	# only the hash.
	"$root/scripts/sm-perf-check.sh" "$tree/configs/${pin[sm_config]}/config_scmi.h" >&2 ||
		die "the generated config_scmi.h fails scripts/sm-perf-check.sh"
	# Every SCMI permission of the M7 agent, with its numeric identifier, as
	# system-manager/m7-scmi.txt lists it.
	"$root/scripts/sm-scmi-check.sh" "$tree" "${pin[sm_config]}" "$patches_dir/../m7-scmi.txt" >&2 ||
		die "the M7 agent's SCMI permissions differ from system-manager/m7-scmi.txt"
	img="$tree/build/${pin[sm_config]}/m33_image.bin"
	[ -f "$img" ] || die "build $1 made no ${img#"$tree"/}; log: $log"
	# The monitor check skips a missing map or ELF; the build does not, so
	# the check never rests on the image's strings alone.
	local f
	for f in map elf; do
		[ -f "${img%.bin}.$f" ] || die "build $1 made no build/${pin[sm_config]}/m33_image.$f; log: $log"
	done
	# The built image carries the lock's monitor mode: the map, the ELF, the
	# image and the compiler command lines of the log (make V=1 above) agree
	# with sm_monitor_mode (monitor-check.md). The log stays beside the trees.
	# Any exit but 0, a failed check (1) or an unreadable input (2), stops the
	# build.
	python3 "$root/scripts/sm-monitor-check.py" --lock "$lock" --tree "$tree" --log "$log" >&2 ||
		die "build $1 fails scripts/sm-monitor-check.py at sm_monitor_mode=${pin[sm_monitor_mode]}"
	sha "$img"
}

h1=$(build 1)
echo "sm-build: build 1 m33_image.bin $h1"
h2=$(build 2)
echo "sm-build: build 2 m33_image.bin $h2"
reproducible=yes
[ "$h1" = "$h2" ] || reproducible=no

cp "$out/tree-1/build/${pin[sm_config]}/m33_image.bin" "$out/m33_image.bin"
(cd "$out" && sha256sum m33_image.bin >SHA256SUMS)
{
	for k in $keys; do echo "$k=${pin[$k]}"; done
	echo "source_date_epoch=$epoch"
	echo "m7_perf_m7=ALL"
	echo "m7_scmi_sha256=$(sha "$patches_dir/../m7-scmi.txt")"
	echo "monitor_mode=${pin[sm_monitor_mode]}"
	echo "monitor_check=PASS"
	echo "build1_sha256=$h1"
	echo "build2_sha256=$h2"
	echo "reproducible=$reproducible"
} >"$out/sm-manifest.txt"
echo "sm-build: manifest $out/sm-manifest.txt ($((SECONDS - start)) s)"
[ "$reproducible" = yes ] || die "not reproducible: build 1 $h1, build 2 $h2"
echo "sm-build: reproducible, m33_image.bin $h1"
