#!/usr/bin/env bash
# secure-world-build.sh [--lock FILE] [--grants FILE] [--work DIR] [--out DIR]
#                       [--cache DIR] [--jobs N] [--check-lock]
#
# `make secure-world`: builds the Cortex-A secure world from the pins in
# secure-world/bsp.lock (docs/secure-world/build.md): TF-A BL31 for i.MX 95
# with the OP-TEE dispatcher, and OP-TEE OS with the fTPM TA and the PKCS#11
# TA linked in as early TAs, secure storage as TRUSTED_IMX95_FTPM_NV selects
# (reefs by default; the flag sets are the platform image's
# optee-ftpm-flags.inc, the owner's decision). It writes
# bl31.bin, tee.bin, SHA256SUMS and build-info.txt to the output directory.
#
# The build runs twice, each in its own clean directory under the work
# directory, and the artefacts are published only if bl31.bin and tee.bin are
# byte-identical (SHA-256) between the two; otherwise it fails naming the
# artefact and both hashes. SHA256SUMS holds the agreed hashes.
#
# Every source is fetched at its pinned commit and checked; the toolchain
# tarball and the Python wheels are checked against their pinned SHA-256.
# The work directory is created fresh on each run, so each build starts from
# a clean tree. SOURCE_DATE_EPOCH, when unset, is the pinned OP-TEE commit's
# committer time.
#
# --check-lock parses and checks the lock file and exits: offline, no build.
#
# The TAs are signed with the upstream OP-TEE default test key that the
# fetched optee_os tree carries (keys/default_ta.pem). No key is read from
# or written to this repository. Nothing is flashed; RPMB and fuses are not
# touched.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
lock=$root/secure-world/bsp.lock
grants=$root/system-manager/ap-s-grants.txt
container=$root/scripts/ahab/boot-image.yaml
# The sources and build trees stay outside the checkout: the tree secret scan
# reads every file under it, and the fetched trees carry test keys.
base=${XDG_CACHE_HOME:-${HOME:?HOME is unset}/.cache}/trusted-imx95/secure-world
work=$base/work
out=$root/.secure-world/out
cache=$base/cache
jobs=$(nproc 2>/dev/null || echo 4)
check_only=0
single=0 # internal: one build, run by the two-build driver below

die() {
	echo "secure-world-build: $*" >&2
	exit 1
}

while [ $# -gt 0 ]; do
	case "$1" in
	--lock) lock=${2:?--lock needs a file} && shift 2 ;;
	--grants) grants=${2:?--grants needs a file} && shift 2 ;;
	--container) container=${2:?--container needs a file} && shift 2 ;;
	--work) work=${2:?--work needs a directory} && shift 2 ;;
	--out) out=${2:?--out needs a directory} && shift 2 ;;
	--cache) cache=${2:?--cache needs a directory} && shift 2 ;;
	--jobs) jobs=${2:?--jobs needs a number} && shift 2 ;;
	--check-lock) check_only=1 && shift ;;
	--single) single=1 && shift ;;
	-h | --help)
		echo "usage: secure-world-build.sh [--lock FILE] [--grants FILE] [--container FILE] [--work DIR] [--out DIR] [--cache DIR] [--jobs N] [--check-lock]"
		exit 0
		;;
	*) die "unknown argument: $1" ;;
	esac
done
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || die "--jobs must be a positive number, not $jobs"

# --- The lock file -----------------------------------------------------------

declare -A pin=()
wheels=()
names=" LF_RELEASE MANIFEST_REPO MANIFEST_COMMIT META_IMX_REPO META_IMX_COMMIT TFA_REPO TFA_TAG TFA_COMMIT TFA_PLAT OPTEE_REPO OPTEE_COMMIT OPTEE_PLATFORM BL32_BASE BL32_SIZE BL31_BASE BL31_SIZE SM_SECURE_BASE SM_SECURE_END FTPM_REPO FTPM_COMMIT MSTPM_REPO MSTPM_COMMIT TOOLCHAIN_VERSION TOOLCHAIN_URL TOOLCHAIN_SHA256 "

[ -f "$lock" ] || die "$lock: no such lock file"
n=0
while IFS= read -r line || [ -n "$line" ]; do
	n=$((n + 1))
	case "$line" in '' | '#'*) continue ;; esac
	[[ "$line" =~ ^([A-Z0-9_]+)=(.+)$ ]] || die "$lock:$n: not NAME=value: $line"
	name=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
	[ "$value" != UNREAD ] || die "$lock:$n: $name is marked UNREAD; read it from its source before building"
	if [ "$name" = PYWHEEL ]; then
		[[ "$value" =~ ^[A-Za-z0-9_.-]+==[A-Za-z0-9_.+-]+@sha256:[0-9a-f]{64}$ ]] ||
			die "$lock:$n: PYWHEEL must be <name>==<version>@sha256:<64 hex>, not $value"
		wheels+=("$value")
		continue
	fi
	case "$names" in *" $name "*) ;; *) die "$lock:$n: unknown name $name" ;; esac
	[ -z "${pin[$name]+set}" ] || die "$lock:$n: $name is set twice"
	case "$name" in
	*_COMMIT) [[ "$value" =~ ^[0-9a-f]{40}$ ]] || die "$lock:$n: $name must be a 40-hex commit, not $value" ;;
	*_SHA256) [[ "$value" =~ ^[0-9a-f]{64}$ ]] || die "$lock:$n: $name must be a 64-hex SHA-256, not $value" ;;
	*_REPO | *_URL)
		[[ "$value" =~ ^https://([A-Za-z0-9.-]+)/[A-Za-z0-9./_-]+$ ]] || die "$lock:$n: $name must be an https URL with a path, not $value"
		# Only these hosts serve a pinned source; any other host (a mirror, a
		# lookalike name, a user@ or :port form) is refused before a fetch.
		case "${BASH_REMATCH[1]}" in
		github.com | developer.arm.com) ;;
		*) die "$lock:$n: $name host ${BASH_REMATCH[1]} is not on the allow-list (github.com, developer.arm.com)" ;;
		esac
		;;
	BL32_BASE | BL32_SIZE | BL31_BASE | BL31_SIZE | SM_SECURE_BASE | SM_SECURE_END) [[ "$value" =~ ^0x[0-9A-Fa-f]{1,16}$ ]] || die "$lock:$n: $name must be hex with a 0x prefix (at most 16 digits), not $value" ;;
	*) [[ "$value" =~ ^[A-Za-z0-9._-]+$ ]] || die "$lock:$n: $name has characters outside [A-Za-z0-9._-]: $value" ;;
	esac
	pin[$name]=$value
done <"$lock"
for name in $names; do
	[ -n "${pin[$name]+set}" ] || die "$lock: $name is missing"
done
[ "${#wheels[@]}" -gt 0 ] || die "$lock: no PYWHEEL line"

# The secure DRAM window of BL31 and OP-TEE is one pair, passed to both builds.
# Each value is a hand-kept pin (secure-world/bsp.lock): size nonzero, both 2 MiB aligned, base+size within 64 bits.
bl32_base=$((pin[BL32_BASE]))
bl32_size=$((pin[BL32_SIZE]))
[ "$bl32_size" -gt 0 ] || die "$lock: BL32_SIZE must be nonzero, not ${pin[BL32_SIZE]}"
[ $((bl32_base % 0x200000)) -eq 0 ] || die "$lock: BL32_BASE must be 2 MiB aligned, not ${pin[BL32_BASE]}"
[ $((bl32_size % 0x200000)) -eq 0 ] || die "$lock: BL32_SIZE must be 2 MiB aligned, not ${pin[BL32_SIZE]}"
[ "$bl32_base" -ge 0 ] && [ "$bl32_size" -ge 0 ] && [ $((bl32_base + bl32_size)) -gt "$bl32_base" ] ||
	die "$lock: BL32_BASE ${pin[BL32_BASE]} + BL32_SIZE ${pin[BL32_SIZE]} wraps past 64 bits"

# The BL32 window must lie inside the SM's secure window (SM_SECURE_END is
# inclusive). The window is pinned in the lock, and the lock's pin must equal
# the System Manager's own secure memory grant: the `DDR EXEC` line of the
# AP-S allowlist (system-manager/ap-s-grants.txt, checked against the built
# configuration by scripts/sm-build.sh). A pin that drifts from the grant would
# put BL31 or BL32 outside what the System Manager protects.
sm_base=$((pin[SM_SECURE_BASE]))
sm_end=$((pin[SM_SECURE_END]))
[ "$sm_base" -ge 0 ] && [ "$sm_end" -ge 0 ] && [ "$sm_base" -lt "$sm_end" ] ||
	die "$lock: SM_SECURE_BASE ${pin[SM_SECURE_BASE]} must be below SM_SECURE_END ${pin[SM_SECURE_END]}"
[ $((sm_base % 0x200000)) -eq 0 ] || die "$lock: SM_SECURE_BASE must be 2 MiB aligned, not ${pin[SM_SECURE_BASE]}"
[ $(((sm_end + 1) % 0x200000)) -eq 0 ] || die "$lock: SM_SECURE_END + 1 must be 2 MiB aligned, not ${pin[SM_SECURE_END]}"
[ -f "$grants" ] || die "$grants: no such AP-S grants file"
ddr_n=0 ddr_line=
while IFS= read -r line || [ -n "$line" ]; do
	if [[ "$line" =~ ^DDR[[:space:]]+EXEC([[:space:]]|,|$) ]]; then
		ddr_n=$((ddr_n + 1))
		ddr_line=$line
	fi
done <"$grants"
[ "$ddr_n" -ne 0 ] || die "$grants: no DDR EXEC grant line"
[ "$ddr_n" -eq 1 ] || die "$grants: $ddr_n DDR EXEC grant lines, want one"
[[ "$ddr_line" =~ ^DDR[[:space:]]+EXEC,[[:space:]]*begin=(0x[0-9A-Fa-f]{1,16}),[[:space:]]*end=(0x[0-9A-Fa-f]{1,16})[[:space:]]*$ ]] ||
	die "$grants: the DDR EXEC grant is not 'DDR EXEC, begin=0x..., end=0x...': $ddr_line"
ddr_base_s=${BASH_REMATCH[1]} ddr_end_s=${BASH_REMATCH[2]}
{ [ "$sm_base" -eq $((ddr_base_s)) ] && [ "$sm_end" -eq $((ddr_end_s)) ]; } ||
	die "$lock: SM_SECURE_BASE ${pin[SM_SECURE_BASE]} to SM_SECURE_END ${pin[SM_SECURE_END]} differs from the System Manager's DDR EXEC grant $ddr_base_s to $ddr_end_s ($grants)"
[ "$sm_base" -le "$bl32_base" ] && [ $((bl32_base + bl32_size - 1)) -le "$sm_end" ] ||
	die "$lock: BL32 window (BL32_BASE ${pin[BL32_BASE]}, BL32_SIZE ${pin[BL32_SIZE]}) is not inside the SM secure window (SM_SECURE_BASE ${pin[SM_SECURE_BASE]} to SM_SECURE_END ${pin[SM_SECURE_END]})"

# BL31's own window (a hand-kept pin) must be sane and inside the
# SM window, and the BL32 window must not intersect it: OP-TEE's secure memory
# may not cover resident EL3 firmware. Half-open ranges [base, base+size).
bl31_base=$((pin[BL31_BASE]))
bl31_size=$((pin[BL31_SIZE]))
[ "$bl31_size" -gt 0 ] || die "$lock: BL31_SIZE must be nonzero, not ${pin[BL31_SIZE]}"
[ "$bl31_base" -ge 0 ] && [ "$bl31_size" -ge 0 ] && [ $((bl31_base + bl31_size)) -gt "$bl31_base" ] ||
	die "$lock: BL31_BASE ${pin[BL31_BASE]} + BL31_SIZE ${pin[BL31_SIZE]} wraps past 64 bits"
[ "$sm_base" -le "$bl31_base" ] && [ $((bl31_base + bl31_size - 1)) -le "$sm_end" ] ||
	die "$lock: BL31 window (BL31_BASE ${pin[BL31_BASE]}, BL31_SIZE ${pin[BL31_SIZE]}) is not inside the SM secure window (SM_SECURE_BASE ${pin[SM_SECURE_BASE]} to SM_SECURE_END ${pin[SM_SECURE_END]})"
if [ "$bl32_base" -lt $((bl31_base + bl31_size)) ] && [ "$bl31_base" -lt $((bl32_base + bl32_size)) ]; then
	die "$lock: BL32 window (BL32_BASE ${pin[BL32_BASE]}, BL32_SIZE ${pin[BL32_SIZE]}) overlaps the BL31 window (BL31_BASE ${pin[BL31_BASE]}, BL31_SIZE ${pin[BL31_SIZE]})"
fi

# The BL31 window must be the one the pinned TF-A links BL31 at. The lock's pair
# only describes BL31 to the checks above; the build does not pass it to TF-A,
# so a pair that differs from the platform's own constants would let BL32 be
# placed over the resident BL31. The constants are fixed here and the lock must
# equal them (fail closed on any other value):
#   BL31_BASE 0x8A200000: imx-atf af9eb2c (TFA_COMMIT),
#     plat/imx/imx9/imx95/include/platform_def.h:33, `BL31_BASE U(0x8A200000)`.
#   BL31_SIZE 0x00040000: BL31_LIMIT 0x8A240000 minus BL31_BASE, the same
#     platform_def.h:34.
# BL32_BASE and BL32_SIZE are not fixed here: the same commit's
# plat/imx/imx9/imx95/platform.mk:63-64 sets them with `?=` (defaults
# 0x8C000000, 0x02000000) and :65-66 passes them to the build as defines, so the
# lock's pair given on the make command line is the one BL31 is built with.
# Moving to another commit or platform means re-reading these values from its
# platform_def.h and platform.mk and changing them here.
plat_bl31_base=$((0x8A200000))
plat_bl31_size=$((0x00040000))
{ [ "$bl31_base" -eq "$plat_bl31_base" ] && [ "$bl31_size" -eq "$plat_bl31_size" ]; } ||
	die "$lock: BL31 window (BL31_BASE ${pin[BL31_BASE]}, BL31_SIZE ${pin[BL31_SIZE]}) differs from the BL31 the pinned TF-A links at (BASE 0x8A200000, SIZE 0x00040000, imx95 platform_def.h)"

# BL32_BASE must be where the boot container loads and enters tee.bin. BL31 is
# built to enter BL32 at BL32_BASE and OP-TEE is built to run from it, but the
# container (scripts/ahab/boot-image.yaml, assembled by scripts/boot-image-inputs.sh)
# writes the tee.bin entry's load_address and entry_point as fixed values: a
# BL32_BASE that differs from them would send BL31 to an address where OP-TEE was
# not loaded. The container does not take its address from the lock, so any
# other base is refused (fail closed) until the whole boot path carries it.
tee_load='' tee_entry='' tee_n=0 in_tee=0
while IFS= read -r line || [ -n "$line" ]; do
	if [[ "$line" =~ ^[[:space:]]*-[[:space:]]+image_path:[[:space:]]*tee\.bin[[:space:]]*$ ]]; then
		tee_n=$((tee_n + 1))
		in_tee=1
	elif [[ "$line" =~ ^[[:space:]]*-[[:space:]] ]]; then
		in_tee=0
	elif [ "$in_tee" = 1 ] && [[ "$line" =~ ^[[:space:]]*load_address:[[:space:]]*[\'\"]?(0x[0-9A-Fa-f]{1,16})[\'\"]?[[:space:]]*$ ]]; then
		tee_load=${BASH_REMATCH[1]}
	elif [ "$in_tee" = 1 ] && [[ "$line" =~ ^[[:space:]]*entry_point:[[:space:]]*[\'\"]?(0x[0-9A-Fa-f]{1,16})[\'\"]?[[:space:]]*$ ]]; then
		tee_entry=${BASH_REMATCH[1]}
	fi
done <"$container" 2>/dev/null || die "$container: cannot read the boot container description"
[ "$tee_n" -eq 1 ] || die "$container: $tee_n tee.bin entries, want one"
{ [ -n "$tee_load" ] && [ -n "$tee_entry" ]; } || die "$container: the tee.bin entry has no load_address or entry_point"
{ [ "$((tee_load))" -eq "$bl32_base" ] && [ "$((tee_entry))" -eq "$bl32_base" ]; } ||
	die "$lock: BL32_BASE ${pin[BL32_BASE]} differs from the boot container's tee.bin (load_address $tee_load, entry_point $tee_entry in ${container#"$root"/}): BL31 would enter an address where OP-TEE was not loaded"

# BL31_BASE must be where the boot container loads and enters bl31.bin (#377
# slice 3). The container takes one of two forms for it:
#   - the SPSDK shorthand "- atf: bl31.bin", which carries no address: SPSDK
#     3.15.0 (the pinned SPSDK, test/boot_image_test.sh asserts the parsed
#     address) places it at its atf default, spsdk_atf_default below. That is
#     SPSDK's value, not a window value: the lock's BL31_BASE is compared with
#     it, so a lock that moves BL31 is refused until the container names the
#     address itself;
#   - an explicit "- image_path: bl31.bin" entry whose load_address and
#     entry_point both equal BL31_BASE.
# Any other atf or bl31.bin form, none, or more than one, is refused (fail
# closed): the script cannot know where SPSDK would put it.
spsdk_atf_default=0x8A200000
atf_load='' atf_entry='' atf_n=0 in_atf=0 atf_odd=''
while IFS= read -r line || [ -n "$line" ]; do
	if [[ "$line" =~ ^[[:space:]]*-[[:space:]]+atf:[[:space:]]*[\'\"]?bl31\.bin[\'\"]?[[:space:]]*$ ]]; then
		atf_n=$((atf_n + 1)) in_atf=0
		atf_load=$spsdk_atf_default atf_entry=$spsdk_atf_default
	elif [[ "$line" =~ ^[[:space:]]*-[[:space:]]+image_path:[[:space:]]*[\'\"]?bl31\.bin[\'\"]?[[:space:]]*$ ]]; then
		atf_n=$((atf_n + 1)) in_atf=1
	elif [[ "$line" =~ ^[[:space:]]*-?[[:space:]]*atf: || "$line" =~ ^[^#]*bl31\.bin ]]; then
		# Recorded, not died on: the loop's stderr goes to /dev/null.
		[ -n "$atf_odd" ] || atf_odd=$line
	elif [[ "$line" =~ ^[[:space:]]*-[[:space:]] ]]; then
		in_atf=0
	elif [ "$in_atf" = 1 ] && [[ "$line" =~ ^[[:space:]]*load_address:[[:space:]]*[\'\"]?(0x[0-9A-Fa-f]{1,16})[\'\"]?[[:space:]]*$ ]]; then
		atf_load=${BASH_REMATCH[1]}
	elif [ "$in_atf" = 1 ] && [[ "$line" =~ ^[[:space:]]*entry_point:[[:space:]]*[\'\"]?(0x[0-9A-Fa-f]{1,16})[\'\"]?[[:space:]]*$ ]]; then
		atf_entry=${BASH_REMATCH[1]}
	fi
done <"$container" 2>/dev/null || die "$container: cannot read the boot container description"
[ -z "$atf_odd" ] ||
	die "$container: an atf or bl31.bin entry in a form this script does not read ($atf_odd): want '- atf: bl31.bin' or '- image_path: bl31.bin' with load_address and entry_point"
[ "$atf_n" -eq 1 ] || die "$container: $atf_n atf (bl31.bin) entries, want one"
{ [ -n "$atf_load" ] && [ -n "$atf_entry" ]; } || die "$container: the bl31.bin entry has no load_address or entry_point"
{ [ "$((atf_load))" -eq "$bl31_base" ] && [ "$((atf_entry))" -eq "$bl31_base" ]; } ||
	die "$lock: BL31_BASE ${pin[BL31_BASE]} differs from the boot container's bl31.bin (load_address $atf_load, entry_point $atf_entry in ${container#"$root"/}): the boot ROM chain would enter an address where BL31 was not loaded"

# By the owner's decision, BL31 is NXP's imx-atf at the BSP release's tag (TFA_TAG = LF_RELEASE), the
# only BL31 source; OP-TEE OS is NXP's BSP OP-TEE. The lock may name nothing
# else. The build fetches the tag and requires it to peel to TFA_COMMIT.
case "${pin[TFA_REPO]}" in
https://github.com/nxp-imx/imx-atf.git)
	[[ "${pin[TFA_TAG]}" =~ ^lf-[0-9]+\.[0-9]+\.[0-9]+-[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
		die "$lock: TFA_TAG ${pin[TFA_TAG]} is not an imx-atf release tag lf-X.Y.Z-A.B.C"
	# The imx-atf tag of the BSP release: the BL31 is the release's own.
	[ "${pin[TFA_TAG]}" = "${pin[LF_RELEASE]}" ] ||
		die "$lock: TFA_TAG ${pin[TFA_TAG]} is not the BSP release LF_RELEASE ${pin[LF_RELEASE]}"
	;;
*) die "$lock: TFA_REPO ${pin[TFA_REPO]} is not NXP's imx-atf, https://github.com/nxp-imx/imx-atf.git, the only BL31 source" ;;
esac
[ "${pin[OPTEE_REPO]}" = https://github.com/nxp-imx/imx-optee-os.git ] ||
	die "$lock: OPTEE_REPO ${pin[OPTEE_REPO]} is not NXP's BSP OP-TEE, https://github.com/nxp-imx/imx-optee-os.git"

# --- The fTPM NV storage -------------------------------------------------------
# One selector for the platform image and this build (the owner's decision):
# TRUSTED_IMX95_FTPM_NV, reefs or rpmb, its default the platform image's. The
# OP-TEE flag set of each value is read from optee-ftpm-flags.inc and the fTPM
# TA's storage ID from the optee-ftpm recipe, so the tee.bin the boot container
# ships selects the same storage as the image's OP-TEE.
nv_inc=$root/platform-image/recipes-security/optee/optee-ftpm-flags.inc
nv_bb=$root/platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb
# nv_value <file> <name>: the quoted value of the line `name = "..."` or
# `name ?= "..."`.
nv_value() {
	local l
	[ -f "$1" ] || die "$1: no such file"
	while IFS= read -r l || [ -n "$l" ]; do
		if [[ "$l" == "$2 = \""*\" || "$l" == "$2 ?= \""*\" ]]; then
			l=${l#*\"}
			printf '%s\n' "${l%\"}"
			return 0
		fi
	done <"$1"
	return 1
}
# The image build's own configuration is a second place the selection can be
# made: the local.conf template, the conf/*.conf of the build directory and every
# file they include or require (platform-image-build.sh resolves the selection
# with the same helper and refuses a bitbake that uses another value). A
# selection there that differs from the environment's, or from another file's,
# or that cannot be resolved the way BitBake would, fails here.
pi_build_conf=${PLATFORM_IMAGE_DIR:-${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/trusted-imx95/platform-image}/build/conf
ftpm_nv_who=secure-world-build
# shellcheck source=scripts/ftpm-nv-select.sh
. "$root/scripts/ftpm-nv-select.sh"
ftpm_nv_select "$root" "$pi_build_conf" || exit 1
nv=$ftpm_nv
{ [[ "$nv" =~ ^[a-z]+$ ]] &&
	nv_set=$(nv_value "$nv_inc" "TRUSTED_IMX95_FTPM_NV_FLAGS[$nv]") &&
	nv_sid=$(nv_value "$nv_bb" "FTPM_TA_STORAGE_ID[$nv]"); } ||
	die "TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not $nv (the sets of $nv_inc and $nv_bb)"
[[ "$nv_set" =~ ^[A-Z0-9_]+=[a-z0-9]+(\ [A-Z0-9_]+=[a-z0-9]+)*$ ]] ||
	die "$nv_inc: the $nv flag set is not NAME=value words: $nv_set"
[[ "$nv_sid" =~ ^TEE_STORAGE_PRIVATE_[A-Z]+$ ]] ||
	die "$nv_bb: the $nv storage ID is not TEE_STORAGE_PRIVATE_*: $nv_sid"
read -ra nv_flags <<<"$nv_set"
# CFG_INSECURE follows the selection (the inc says why, from the pinned
# tree): without RPMB the REE FS has no rollback counter and refuses every
# object unless CFG_INSECURE=y, so reefs is y; rpmb keeps the counter in the
# RPMB and is n. TRUSTED_IMX95_FTPM_NV_CONF[$nv] is what conf.mk must show.
nv_conf=$(nv_value "$nv_inc" "TRUSTED_IMX95_FTPM_NV_CONF[$nv]") ||
	die "$nv_inc: no TRUSTED_IMX95_FTPM_NV_CONF[$nv] line, the conf.mk the $nv storage needs"
[[ "$nv_conf" =~ ^[A-Z0-9_]+=[a-z0-9]+(\ [A-Z0-9_]+=[a-z0-9]+)*$ ]] ||
	die "$nv_inc: TRUSTED_IMX95_FTPM_NV_CONF[$nv] is not NAME=value words: $nv_conf"
read -ra optee_nv_conf <<<"$nv_conf"
# nv_last <name> <words>: the last name= word, the one make keeps.
nv_last() {
	local w got=
	for w in $2; do [[ "$w" == "$1="* ]] && got=$w; done
	printf '%s\n' "$got"
}
nv_ins=$(nv_last CFG_INSECURE "$nv_set")
if [ "$(nv_last CFG_RPMB_FS "$nv_set")" = CFG_RPMB_FS=y ]; then
	[ "$nv_ins" = CFG_INSECURE=n ] ||
		die "$nv_inc: the $nv flag set must carry CFG_INSECURE=n, a production OP-TEE (#306): $nv_set"
else
	[ "$nv_ins" = CFG_INSECURE=y ] ||
		die "$nv_inc: the $nv flag set must carry CFG_INSECURE=y: without RPMB the REE FS has no rollback counter and refuses every object otherwise (docs/secure-world/build.md): $nv_set"
fi
[ "$(nv_last CFG_INSECURE "$nv_conf")" = "$nv_ins" ] ||
	die "$nv_inc: TRUSTED_IMX95_FTPM_NV_CONF[$nv] must require $nv_ins, as its flag set: $nv_conf"
# The production OP-TEE set (#306) and the conf.mk gate's flags come from the
# same file, so the image's OP-TEE and this tee.bin are hardened alike. Neither
# may drop the production flags: an inc that does stops the build here.
for hv in HARDENING CONF_REQUIRED; do
	hs=$(nv_value "$nv_inc" "TRUSTED_IMX95_OPTEE_$hv") ||
		die "$nv_inc: no TRUSTED_IMX95_OPTEE_$hv line, the production OP-TEE set (#306)"
	[[ "$hs" =~ ^[A-Z0-9_]+=[a-z0-9]+(\ [A-Z0-9_]+=[a-z0-9]+)*$ ]] ||
		die "$nv_inc: TRUSTED_IMX95_OPTEE_$hv is not NAME=value words: $hs"
	hfloor="CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n"
	if [ "$hv" = HARDENING ]; then
		read -ra optee_hardening <<<"$hs"
	else
		read -ra optee_conf_required <<<"$hs"
		hfloor+=" CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n"
	fi
	[[ " $hs " == *" CFG_INSECURE="* ]] &&
		die "$nv_inc: TRUSTED_IMX95_OPTEE_$hv must not carry CFG_INSECURE, the NV selection sets it: $hs"
	for hw in $hfloor; do
		# The last NAME= word is the one make keeps.
		hgot=
		for ha in $hs; do [[ "$ha" == "${hw%%=*}="* ]] && hgot=$ha; done
		[ "$hgot" = "$hw" ] ||
			die "$nv_inc: TRUSTED_IMX95_OPTEE_$hv must carry $hw, a production OP-TEE (#306): $hs"
	done
done

# --- The measured-boot event log ------------------------------------------------
# TRUSTED_IMX95_OPTEE_EVENT_LOG of the same file, off or on: on builds OP-TEE
# without device-tree support and with the log's address and size. A differing
# value in the environment is refused: the file is the only place it is set.
optee_event_log_sel=$(nv_value "$nv_inc" TRUSTED_IMX95_OPTEE_EVENT_LOG) ||
	die "$nv_inc: no TRUSTED_IMX95_OPTEE_EVENT_LOG line, the event-log selection"
case "$optee_event_log_sel" in off | on) ;;
*) die "$nv_inc: TRUSTED_IMX95_OPTEE_EVENT_LOG must be off or on, not $optee_event_log_sel" ;;
esac
[ "${TRUSTED_IMX95_OPTEE_EVENT_LOG-$optee_event_log_sel}" = "$optee_event_log_sel" ] ||
	die "TRUSTED_IMX95_OPTEE_EVENT_LOG is $TRUSTED_IMX95_OPTEE_EVENT_LOG in the environment and $optee_event_log_sel in $nv_inc, the only place it is set"
event_log_set=$(nv_value "$nv_inc" "TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[$optee_event_log_sel]") ||
	die "$nv_inc: no TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[$optee_event_log_sel] line"
# The fTPM TA's flags of the same selection.
ta_log_set=$(nv_value "$nv_inc" "TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[$optee_event_log_sel]") ||
	die "$nv_inc: no TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[$optee_event_log_sel] line"
optee_event_log=() ftpm_event_log=()
if [ "$optee_event_log_sel" = off ]; then
	[ -z "$event_log_set" ] || die "$nv_inc: TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[off] must be empty: $event_log_set"
	[ -z "$ta_log_set" ] || die "$nv_inc: TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[off] must be empty: $ta_log_set"
else
	[[ "$event_log_set" =~ ^CFG_DT=n\ CFG_CORE_TPM_EVENT_LOG=y\ CFG_TPM_LOG_BASE_ADDR=(0x[0-9A-Fa-f]{1,15})\ CFG_TPM_MAX_LOG_SIZE=(0x[0-9A-Fa-f]{1,15})$ ]] ||
		die "$nv_inc: TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[on] is not CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y and the log's address and size in hex: $event_log_set"
	log_base=$((BASH_REMATCH[1])) log_size=$((BASH_REMATCH[2]))
	read -ra optee_event_log <<<"$event_log_set"
	# Whole 4 KiB pages, inside the SM's secure window and clear of BL31 and BL32.
	[ "$log_size" -gt 0 ] && [ $((log_base % 0x1000)) -eq 0 ] && [ $((log_size % 0x1000)) -eq 0 ] ||
		die "$nv_inc: the event log's address and size must be whole 4 KiB pages: $event_log_set"
	[ "$sm_base" -le "$log_base" ] && [ $((log_base + log_size - 1)) -le "$sm_end" ] ||
		die "$nv_inc: the event log is not inside the SM secure window (${pin[SM_SECURE_BASE]} to ${pin[SM_SECURE_END]}): $event_log_set"
	if [ "$log_base" -lt $((bl31_base + bl31_size)) ] && [ "$bl31_base" -lt $((log_base + log_size)) ]; then
		die "$nv_inc: the event log overlaps the BL31 window (${pin[BL31_BASE]}, ${pin[BL31_SIZE]}): $event_log_set"
	fi
	if [ "$log_base" -lt $((bl32_base + bl32_size)) ] && [ "$bl32_base" -lt $((log_base + log_size)) ]; then
		die "$nv_inc: the event log overlaps the BL32 window (${pin[BL32_BASE]}, ${pin[BL32_SIZE]}): $event_log_set"
	fi
	[[ "$ta_log_set" =~ ^CFG_TA_MEASURED_BOOT=y\ CFG_TA_EVENT_LOG_SIZE=([1-9][0-9]{0,9})$ ]] ||
		die "$nv_inc: TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on] is not CFG_TA_MEASURED_BOOT=y and the TA's log buffer in decimal bytes: $ta_log_set"
	[ "${BASH_REMATCH[1]}" -ge "$log_size" ] ||
		die "$nv_inc: the fTPM TA's log buffer (${BASH_REMATCH[1]} bytes) is smaller than the event log ($log_size bytes): $ta_log_set"
	read -ra ftpm_event_log <<<"$ta_log_set"
fi

# --- The TF-A release set --------------------------------------------------------
# One set for both builds (#377): TRUSTED_IMX95_TFA_RELEASE of imx-atf-flags.inc,
# which the image's imx-atf bbappend requires as well, goes on the BL31 make
# line. A missing inc, a repeated name (make keeps the last word, so the set
# would not say what is built), a set without DEBUG=0 (bl31.bin is published
# from release/) or one naming what the lock or this script sets stops here.
tfa_inc=$root/platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc
[ -f "$tfa_inc" ] || die "$tfa_inc: no such file; it holds the TF-A release set (#377)"
tfa_set=$(nv_value "$tfa_inc" TRUSTED_IMX95_TFA_RELEASE) ||
	die "$tfa_inc: no TRUSTED_IMX95_TFA_RELEASE line, the TF-A release set (#377)"
[[ "$tfa_set" =~ ^[A-Z0-9_]+=[A-Za-z0-9]+(\ [A-Z0-9_]+=[A-Za-z0-9]+)*$ ]] ||
	die "$tfa_inc: TRUSTED_IMX95_TFA_RELEASE is not NAME=value words: $tfa_set"
read -ra tfa_release <<<"$tfa_set"
declare -A tfa_seen=()
for tw in "${tfa_release[@]}"; do
	tn=${tw%%=*}
	[ -z "${tfa_seen[$tn]+set}" ] || die "$tfa_inc: TRUSTED_IMX95_TFA_RELEASE sets $tn twice: $tfa_set"
	tfa_seen[$tn]=1
	case "$tn" in PLAT | SPD | BL32_BASE | BL32_SIZE | CROSS_COMPILE | BUILD_BASE)
		die "$tfa_inc: TRUSTED_IMX95_TFA_RELEASE must not carry $tn, the lock or this script sets it: $tfa_set" ;;
	esac
done
[ "$(nv_last DEBUG "$tfa_set")" = DEBUG=0 ] ||
	die "$tfa_inc: TRUSTED_IMX95_TFA_RELEASE must carry DEBUG=0, a release BL31: $tfa_set"

if [ "$check_only" = 1 ]; then
	echo "secure-world-build: $lock OK (${pin[LF_RELEASE]}, TF-A ${pin[TFA_TAG]} ${pin[TFA_COMMIT]:0:12}, OP-TEE ${pin[OPTEE_COMMIT]:0:12}, fTPM ${pin[FTPM_COMMIT]:0:12}, toolchain ${pin[TOOLCHAIN_VERSION]})"
	exit 0
fi

# --- The host ----------------------------------------------------------------

[ "$(uname -s)-$(uname -m)" = Linux-x86_64 ] ||
	die "the pinned toolchain is an x86_64 Linux build, this host is $(uname -s)-$(uname -m)"
for tool in git curl make tar xz sha256sum python3 uv; do
	command -v "$tool" >/dev/null 2>&1 || die "$tool is not on PATH"
done

# A fresh work directory each run: one this script made earlier (it holds the
# marker) is removed; any other non-empty directory is refused.
marker=.secure-world-build-work
if [ -e "$work" ]; then
	[ -d "$work" ] || die "--work $work is not a directory"
	if [ -e "$work/$marker" ]; then
		rm -rf "$work"
	elif [ -n "$(ls -A "$work")" ]; then
		die "--work $work is not empty and was not made by this script; name an empty or new directory"
	fi
fi
mkdir -p "$work" "$out" "$cache"
work=$(cd "$work" && pwd -P)
out=$(cd "$out" && pwd -P)
cache=$(cd "$cache" && pwd -P)
: >"$work/$marker"

# --- Twice, and compared ------------------------------------------------------
# Without --single this run is the driver: it runs this script twice in
# separate, clean build directories (work/build-1, work/build-2), compares
# bl31.bin and tee.bin byte for byte by SHA-256 and publishes only when both
# builds agree. A difference fails naming the artefact and both SHA-256s.
if [ "$single" = 0 ]; then
	for i in 1 2; do
		echo "secure-world-build: clean build $i of 2"
		bash "${BASH_SOURCE[0]}" --single --lock "$lock" --grants "$grants" --container "$container" --work "$work/build-$i" \
			--out "$work/out-$i" --cache "$cache" --jobs "$jobs" || die "build $i of 2 failed; nothing published"
	done
	differ=0
	for f in bl31.bin tee.bin; do
		h1=$(sha256sum <"$work/out-1/$f" | cut -d' ' -f1)
		h2=$(sha256sum <"$work/out-2/$f" | cut -d' ' -f1)
		echo "secure-world-build: $f build 1 $h1, build 2 $h2"
		if [ "$h1" != "$h2" ]; then
			echo "secure-world-build: $f differs: build 1 $h1, build 2 $h2" >&2
			differ=1
		fi
	done
	[ "$differ" = 0 ] || die "not reproducible: the two clean builds differ; nothing published"
	cp "$work/out-1/bl31.bin" "$work/out-1/tee.bin" "$work/out-1/SHA256SUMS" "$work/out-1/build-info.txt" "$out/"
	(cd "$out" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS does not verify in $out"
	{
		echo "reproducible: yes, two clean builds byte-identical (docs/secure-world/build.md#reproducibility)"
		echo "bl31.bin sha256 (both builds): $(sha256sum <"$out/bl31.bin" | cut -d' ' -f1)"
		echo "tee.bin sha256 (both builds): $(sha256sum <"$out/tee.bin" | cut -d' ' -f1)"
	} >>"$out/build-info.txt"
	echo "secure-world-build: reproducible, two clean builds identical, $out:"
	cat "$out/SHA256SUMS"
	exit 0
fi

logs=$work/logs
mkdir -p "$logs"

start=$(date +%s)
# step <name> <command...>: runs the command with its output in logs/<name>.log;
# on failure prints the log's tail and stops.
step() {
	local name=$1 t0
	shift
	t0=$(date +%s)
	echo "secure-world-build: $name"
	if ! "$@" >"$logs/$name.log" 2>&1; then
		tail -n 30 "$logs/$name.log" >&2
		die "$name failed; full log: $logs/$name.log"
	fi
	echo "secure-world-build: $name done ($(($(date +%s) - t0)) s)"
}

# --- The pinned inputs -------------------------------------------------------

tarball=$cache/${pin[TOOLCHAIN_URL]##*/}
fetch_toolchain() {
	if [ -f "$tarball" ] && [ "$(sha256sum "$tarball" | cut -d' ' -f1)" = "${pin[TOOLCHAIN_SHA256]}" ]; then
		echo "cached $tarball"
	else
		curl -fsSL --retry 3 -o "$tarball.part" "${pin[TOOLCHAIN_URL]}"
		got=$(sha256sum "$tarball.part" | cut -d' ' -f1)
		[ "$got" = "${pin[TOOLCHAIN_SHA256]}" ] || {
			rm -f "$tarball.part"
			echo "toolchain SHA-256 $got, pinned ${pin[TOOLCHAIN_SHA256]}"
			return 1
		}
		mv "$tarball.part" "$tarball"
	fi
	mkdir -p "$work/toolchain"
	tar -xJf "$tarball" -C "$work/toolchain" --strip-components=1
}
step toolchain fetch_toolchain
cross=$work/toolchain/bin/aarch64-none-linux-gnu-
[ -x "${cross}gcc" ] || die "the toolchain tarball has no bin/aarch64-none-linux-gnu-gcc"

python_env() {
	local w
	: >"$work/requirements.txt"
	for w in "${wheels[@]}"; do
		printf '%s --hash=sha256:%s\n' "${w%@sha256:*}" "${w##*@sha256:}" >>"$work/requirements.txt"
	done
	UV_CACHE_DIR=$cache/uv uv venv -q -p "$(command -v python3)" "$work/venv"
	VIRTUAL_ENV=$work/venv UV_CACHE_DIR=$cache/uv uv pip install -q --require-hashes --only-binary :all: \
		-r "$work/requirements.txt"
}
step python python_env

# fetch_src <dir> <repo> <commit>: the one commit, nothing else, checked.
fetch_src() {
	local dir=$work/src/$1
	git init -q "$dir"
	git -C "$dir" fetch -q --depth 1 "$2" "$3"
	git -C "$dir" -c advice.detachedHead=false checkout -q FETCH_HEAD
	[ "$(git -C "$dir" rev-parse HEAD)" = "$3" ] || {
		echo "$1: fetched $(git -C "$dir" rev-parse HEAD), pinned $3"
		return 1
	}
}
step src-tfa fetch_src tfa "${pin[TFA_REPO]}" "${pin[TFA_COMMIT]}"
# tfa_tag: the release tag, fetched from the same upstream, peels to the pin.
tfa_tag() {
	local dir=$work/src/tfa got
	git -C "$dir" fetch -q --depth 1 "${pin[TFA_REPO]}" "refs/tags/${pin[TFA_TAG]}"
	got=$(git -C "$dir" rev-parse "FETCH_HEAD^{commit}")
	[ "$got" = "${pin[TFA_COMMIT]}" ] || {
		echo "tag ${pin[TFA_TAG]} peels to $got, pinned TFA_COMMIT ${pin[TFA_COMMIT]}"
		return 1
	}
}
step tfa-tag tfa_tag
echo "imx-atf: tag ${pin[TFA_TAG]} peels to ${pin[TFA_COMMIT]}"
# tfa_cites: the imx-atf lines the docs cite (af9eb2c
# plat/imx/imx9/imx95/platform.mk:63-64, include/platform_def.h:33-34) say
# what the lock pins, in the fetched tree; the first line that differs fails.
cite_line() { # <file> <line> <want>: the line, blanks squeezed, equals want
	local rel=${1#"$work/src/tfa/"} got
	[ -f "$1" ] || { echo "imx-atf cites: $rel is missing"; return 1; }
	got=$(sed -n "${2}p" "$1" | tr -s '[:space:]' ' ')
	got=${got% }
	[ "$got" = "$3" ] || { echo "imx-atf cites: $rel:$2 is '$got', want '$3'"; return 1; }
}
# BL32_BASE/BL32_SIZE are the cited defaults (a lock that moves BL32 overrides
# them on the make line); BL31 is the lock's pin, which nothing overrides.
tfa_bl32_base=0x8C000000 tfa_bl32_size=0x02000000
tfa_cites() {
	local d=$work/src/tfa/plat/imx/imx9/imx95 limit
	limit=$(printf '0x%08X' $((pin[BL31_BASE] + pin[BL31_SIZE])))
	cite_line "$d/platform.mk" 63 "BL32_BASE ?= $tfa_bl32_base" &&
		cite_line "$d/platform.mk" 64 "BL32_SIZE ?= $tfa_bl32_size" &&
		cite_line "$d/include/platform_def.h" 33 "#define BL31_BASE U(${pin[BL31_BASE]})" &&
		cite_line "$d/include/platform_def.h" 34 "#define BL31_LIMIT U($limit)"
}
step tfa-cites tfa_cites
echo "imx-atf cites: OK (platform.mk:63-64 BL32_BASE $tfa_bl32_base BL32_SIZE $tfa_bl32_size, platform_def.h:33-34 BL31 ${pin[BL31_BASE]} to $(printf '0x%08X' $((pin[BL31_BASE] + pin[BL31_SIZE]))))"
step src-optee fetch_src optee "${pin[OPTEE_REPO]}" "${pin[OPTEE_COMMIT]}"
step src-ftpm fetch_src ftpm "${pin[FTPM_REPO]}" "${pin[FTPM_COMMIT]}"
step src-mstpm fetch_src mstpm "${pin[MSTPM_REPO]}" "${pin[MSTPM_COMMIT]}"

# The OP-TEE advisory check (docs/secure-world/optee-cves.md): before OP-TEE is
# built, optee-cve-check.py reads the fetched tree against the CVE table. An
# open or unread CVE is reported, not a stop (the open finding of
# docs/secure-world/architecture.md); a check that cannot run, or prints no
# summary, stops the build before anything is published. build-info.txt
# records the counts and the table's SHA-256.
cve_table=$root/secure-world/optee-cves.txt
optee_cves=$(python3 -I "$root/scripts/optee-cve-check.py" --tree "$work/src/optee" --table "$cve_table") || {
	printf '%s\n' "$optee_cves" >&2
	die "OP-TEE advisory check: optee-cve-check.py could not judge $work/src/optee against $cve_table; nothing published"
}
printf '%s\n' "$optee_cves"
optee_cves_line=
while IFS= read -r cl; do
	[[ "$cl" != "SUMMARY optee-cves: "* ]] || optee_cves_line=${cl#SUMMARY }
done <<<"$optee_cves"
[ -n "$optee_cves_line" ] || die "OP-TEE advisory check: optee-cve-check.py printed no SUMMARY optee-cves: line; nothing published"
optee_cves_line="$optee_cves_line table-sha256=$(sha256sum "$cve_table" | cut -d' ' -f1)"
echo "secure-world-build: OP-TEE advisories: ${optee_cves_line#optee-cves: }"

# --- The build ---------------------------------------------------------------

SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git -C "$work/src/optee" log -1 --format=%ct)}
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] || die "SOURCE_DATE_EPOCH must be a number of seconds, not $SOURCE_DATE_EPOCH"
src=$work/src
bld=$work/build
ftpm_uuid=bc50d971-d4c9-42c4-82cb-343fb7f37896
pkcs11_uuid=fd02c9da-306c-48c7-a49c-bbd827ae86ee

# vmake <make args...>: the vendor makefiles run under `env -i` with only the
# variables below, so nothing from the caller's environment (CFLAGS,
# CROSS_COMPILE, MAKEFLAGS, CC, a PATH with another compiler first, ...)
# reaches a vendor build. The allow-list, all fixed here: PATH (the venv's
# python3 first, then the system directories), HOME (an empty directory in
# the work tree), LC_ALL=C, TZ=UTC and SOURCE_DATE_EPOCH. The compiler is
# named only by CROSS_COMPILE on each make command line. make itself is the
# one on the caller's PATH, resolved once here to an absolute path.
vmake_path=$work/venv/bin:/usr/local/bin:/usr/bin:/bin
make_bin=$(command -v make)
mkdir -p "$work/home"
vmake() {
	env -i PATH="$vmake_path" HOME="$work/home" LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" "$make_bin" "$@"
}

# TF-A BL31, release build, with the OP-TEE dispatcher (SPD=opteed), as the
# NXP imx-atf platform imx95 (plat/imx/imx9/imx95) builds it with OP-TEE.
# One argument list for the BL31 make line and its posture gate below, so the
# gate judges exactly the line that builds bl31.bin.
bl31_args=(BUILD_BASE="$bld/tfa" CROSS_COMPILE="$cross" PLAT="${pin[TFA_PLAT]}" SPD=opteed
	BL32_BASE="${pin[BL32_BASE]}" BL32_SIZE="${pin[BL32_SIZE]}" "${tfa_release[@]}" bl31)
step bl31 vmake -C "$src/tfa" -j"$jobs" "${bl31_args[@]}"

# The BL31 posture gate (#377 slice 2): make's own database of the BL31 make
# line above (bl31_args, -p -n in place of -j), judged by
# tfa-posture-check.py --make-db against the release settings of
# docs/secure-world/tfa-posture.md. ENABLE_STACK_PROTECTOR is the one setting
# accepted as open, by name (the platform has no canary source yet); any other
# setting not met stops the build before anything is published.
tfa_make_db() {
	vmake -C "$src/tfa" -p -n "${bl31_args[@]}"
}
step bl31-db tfa_make_db
tfa_posture=$(python3 -I "$root/scripts/tfa-posture-check.py" --make-db "$logs/bl31-db.log" \
	--open ENABLE_STACK_PROTECTOR) || {
	printf '%s\n' "$tfa_posture" >&2
	die "BL31 posture: make's database of the BL31 make line ($logs/bl31-db.log) does not meet the release settings of docs/secure-world/tfa-posture.md; nothing published"
}
tfa_posture_line=
while IFS= read -r tl; do
	[[ "$tl" != "tfa-posture: "* ]] || tfa_posture_line=$tl
done <<<"$tfa_posture"
[ -n "$tfa_posture_line" ] || die "tfa-posture-check.py printed no tfa-posture: line; nothing published"
echo "secure-world-build: BL31 posture OK: ${tfa_posture_line#tfa-posture: }"

# OP-TEE's flags: the release recipe's log levels, the secure storage of the
# TRUSTED_IMX95_FTPM_NV selection (above), the PKCS#11 TA, and both TAs early. Both
# required TAs are early TAs, so loading TAs from the REE file system is off
# (CFG_REE_FS_TA=n): the public default TA key then trusts nothing.
# Hardening, against the pinned OP-TEE's defaults in mk/config.mk: the core
# debug code off (CFG_TEE_CORE_DEBUG ?= y at :69), core ASLR on
# (CFG_CORE_ASLR ?= y at :346, stated so a platform default cannot drop it),
# and -fstack-protector-strong for the core and the TAs
# (CFG_CORE_STACK_PROTECTOR_STRONG at :363, CFG_TA_STACK_PROTECTOR_STRONG at
# :369). plat-imx/conf.mk sets none of these.
# The hardening set is TRUSTED_IMX95_OPTEE_HARDENING of optee-ftpm-flags.inc,
# the one the image's OP-TEE takes; it holds the following.
# Production, not a developer configuration (#306): CFG_INSECURE is the NV
# selection's (above; n for rpmb, y for reefs, whose REE FS needs it) and
# CFG_ENABLE_EMBEDDED_TESTS=n (plat-imx/conf.mk:744 sets it y; it
# turns on the core's internal test PTAs and the TA bget test,
# mk/config.mk:589,595) and CFG_TA_MBEDTLS_SELF_TEST=n (#315; its default y
# in mk/config.mk compiles mbedTLS's self-test functions into the TA library,
# and CFG_ENABLE_EMBEDDED_TESTS does not turn it off). CFG_WITH_SOFTWARE_PRNG=y is the ELE driver's default
# (core/drivers/crypto/ele/crypto.mk:26), stated: its seed comes from the ELE
# TRNG. The ELE runtime RNG (=n) does not link with CFG_INSECURE=n at this pin
# and NXP warns it clashes with the Linux ELE driver (docs/secure-world/build.md).
optee_flags=(
	PLATFORM="${pin[OPTEE_PLATFORM]}" CFG_ARM64_core=y
	CROSS_COMPILE="$cross" CROSS_COMPILE64="$cross"
	CFG_TEE_CORE_LOG_LEVEL=0 CFG_TEE_TA_LOG_LEVEL=0
	"${nv_flags[@]}"
	CFG_REE_FS_TA=n CFG_SECSTOR_TA_MGMT_PTA=n
	CFG_PKCS11_TA=y
	CFG_TZDRAM_START="${pin[BL32_BASE]}" CFG_TZDRAM_SIZE="${pin[BL32_SIZE]}"
	"${optee_hardening[@]}"
)
# Nothing is added while the event log is off.
optee_flags+=("${optee_event_log[@]}")
# The TA dev kit the fTPM TA builds against.
step optee-devkit vmake -C "$src/optee" -j"$jobs" O="$bld/optee-devkit" "${optee_flags[@]}" ta_dev_kit
# The fTPM TA, its NV in the storage of the TRUSTED_IMX95_FTPM_NV selection and
# its event-log flags those of the selection OP-TEE takes.
step ftpm vmake -C "$src/ftpm" -j"$jobs" O="$bld/ftpm" CROSS_COMPILE="$cross" \
	TA_DEV_KIT_DIR="$bld/optee-devkit/export-ta_arm64" CFG_MS_TPM_20_REF="$src/mstpm" \
	CFG_FTPM_TA_TEE_STORAGE_ID="$nv_sid" CFG_TEE_TA_LOG_LEVEL=0 "${ftpm_event_log[@]}"
# OP-TEE OS with the fTPM TA and the in-tree PKCS#11 TA linked in as early TAs.
step optee vmake -C "$src/optee" -j"$jobs" O="$bld/optee" "${optee_flags[@]}" \
	CFG_EARLY_TA=y EARLY_TA_PATHS="$bld/ftpm/$ftpm_uuid.stripped.elf" \
	CFG_IN_TREE_EARLY_TAS="pkcs11/$pkcs11_uuid" all

# The production gate (#306): the conf.mk OP-TEE generated, after its platform
# and upstream defaults, must show no test code built in (the mbedTLS
# self-test included, #315) and the NV
# selection's storage set (its CFG_INSECURE included), for the dev kit the TAs
# build against and for tee.bin. A pin or platform that forces another value
# stops the build here.
# optee_conf_required is TRUSTED_IMX95_OPTEE_CONF_REQUIRED of $nv_inc (read
# above), the set the image's optee-os and optee-os-tadevkit check as well.
optee_conf_check() {
	local conf=$1/conf.mk want name l v
	[ -f "$conf" ] || die "${conf#"$bld"/}: OP-TEE wrote no conf.mk; nothing published"
	for want in "${optee_conf_required[@]}"; do
		name=${want%%=*} v=
		while IFS= read -r l || [ -n "$l" ]; do
			[[ "$l" == "$name="* ]] && v=${l#*=}
		done <"$conf"
		[ "$name=$v" = "$want" ] ||
			die "${conf#"$bld"/}: $name=${v:-<unset>}, a production OP-TEE needs $want; nothing published"
	done
	for want in "${optee_nv_conf[@]}"; do
		name=${want%%=*} v=
		while IFS= read -r l || [ -n "$l" ]; do
			[[ "$l" == "$name="* ]] && v=${l#*=}
		done <"$conf"
		[ "$name=$v" = "$want" ] ||
			die "${conf#"$bld"/}: $name=${v:-<unset>}, the $nv NV storage needs $want; nothing published"
	done
	for want in "${optee_event_log[@]}"; do
		name=${want%%=*} v=$(conf_value "$conf" "${want%%=*}")
		[ "$name=$v" = "$want" ] ||
			die "${conf#"$bld"/}: $name=${v:-<unset>}, the event log needs $want; nothing published"
	done
	# OP-TEE's effective window (#377 slice 3): the TZDRAM the generated
	# conf.mk gives, after every platform default, must be the lock's BL32
	# window, compared as numbers (conf.mk may write hex or decimal).
	local key num lockv
	for key in CFG_TZDRAM_START:BL32_BASE CFG_TZDRAM_SIZE:BL32_SIZE; do
		name=${key%%:*} lockv=${pin[${key#*:}]}
		v=$(conf_value "$conf" "$name")
		num=$(conf_num "$v") ||
			die "${conf#"$bld"/}: $name=${v:-<unset>} is not a number; nothing published"
		[ "$num" -eq "$((lockv))" ] ||
			die "${conf#"$bld"/}: $name=$v differs from the lock's ${key#*:} $lockv; nothing published"
	done
}
# conf_value <conf.mk> <NAME>: the value of NAME (the last assignment wins), or
# nothing.
conf_value() {
	local l v=
	while IFS= read -r l || [ -n "$l" ]; do
		[[ "$l" == "$2="* ]] && v=${l#*=}
	done <"$1"
	printf '%s\n' "$v"
}
# conf_num <value>: a conf.mk number (0x hex or decimal) printed in decimal;
# fails on anything else.
conf_num() {
	if [[ "$1" =~ ^0[xX][0-9A-Fa-f]{1,16}$ ]]; then
		echo $(($1))
	elif [[ "$1" =~ ^[0-9]{1,19}$ ]]; then
		echo $((10#$1))
	else
		return 1
	fi
}
optee_conf_check "$bld/optee-devkit"
optee_conf_check "$bld/optee"
echo "secure-world-build: optee conf.mk: ${optee_conf_required[*]} ${optee_nv_conf[*]}"

# The board tee.bin was built for (#377 slice 3): the DDR size, the console
# UART base and the non-secure shared memory, as tee.bin's generated conf.mk
# gives them. CFG_SHMEM_START is a sum there ("(A + B)"), worked out here; a
# CFG_UART_BASE that names a register (UART1_BASE) is read from the flavour's
# register header in the fetched tree. A value in any other form is written
# as unread. build.md compares the line with the board's device tree; nothing
# gates on it.
optee_reg_header=core/arch/arm/plat-imx/registers/imx95.h
# conf_expr <value>: a conf.mk number, or a sum of two in parentheses, printed
# as 0x%08X; fails on anything else.
conf_expr() {
	local v=${1//[[:space:]]/} a b
	if [[ "$v" =~ ^\(([^+()]+)\+([^+()]+)\)$ ]]; then
		b=${BASH_REMATCH[2]}
		a=$(conf_num "${BASH_REMATCH[1]}") && b=$(conf_num "$b") || return 1
	else
		a=$(conf_num "$v") || return 1
		b=0
	fi
	[ "$a" -ge 0 ] && [ "$b" -ge 0 ] && [ $((a + b)) -ge 0 ] || return 1
	printf '0x%08X\n' $((a + b))
}
# header_define <header> <NAME>: the number `#define NAME <number>` gives in
# header (the last wins); fails when there is none.
header_define() {
	local l v=
	[[ "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] && [ -f "$1" ] || return 1
	while IFS= read -r l || [ -n "$l" ]; do
		[[ "$l" =~ ^#[[:space:]]*define[[:space:]]+$2[[:space:]]+([^[:space:]]+)[[:space:]]*$ ]] && v=${BASH_REMATCH[1]}
	done <"$1"
	conf_expr "$v"
}
optee_board() {
	local conf=$bld/optee/conf.mk ddr uart uname shm start size
	ddr=$(conf_expr "$(conf_value "$conf" CFG_DDR_SIZE)") || ddr=unread
	uname=$(conf_value "$conf" CFG_UART_BASE)
	if uart=$(conf_expr "$uname"); then
		uname="conf.mk"
	elif uart=$(header_define "$src/optee/$optee_reg_header" "$uname"); then
		uname="$uname in $optee_reg_header"
	else
		uart=unread uname="${uname:-<unset>}"
	fi
	if start=$(conf_expr "$(conf_value "$conf" CFG_SHMEM_START)") &&
		size=$(conf_expr "$(conf_value "$conf" CFG_SHMEM_SIZE)") && [ $((size)) -gt 0 ]; then
		shm=$(printf '0x%08X-0x%08X' $((start)) $((start + size - 1)))
	else
		shm=unread
	fi
	echo "optee-board: PLATFORM=${pin[OPTEE_PLATFORM]} ddr-size=$ddr console-uart=$uart nsec-shm=$shm (console-uart from $uname)"
}
optee_board_line=$(optee_board)

# --- The artefacts -----------------------------------------------------------

# Staged and checked first: nothing reaches $out unless every copy hashes the
# same as its build output.
stage=$work/stage
mkdir -p "$stage"
cp "$bld/tfa/${pin[TFA_PLAT]}/release/bl31.bin" "$stage/bl31.bin"
cp "$bld/optee/core/tee-raw.bin" "$stage/tee.bin"
[ "$(sha256sum <"$stage/bl31.bin")" = "$(sha256sum <"$bld/tfa/${pin[TFA_PLAT]}/release/bl31.bin")" ] ||
	die "bl31.bin: the staged artefact's SHA-256 differs from the build output; nothing published"
[ "$(sha256sum <"$stage/tee.bin")" = "$(sha256sum <"$bld/optee/core/tee-raw.bin")" ] ||
	die "tee.bin: the staged artefact's SHA-256 differs from the build output; nothing published"
(cd "$stage" && sha256sum bl31.bin tee.bin >SHA256SUMS)
(cd "$stage" && sha256sum -c --quiet SHA256SUMS) || die "SHA256SUMS does not verify; nothing published"
# The recorded digest of tee.bin is its one entry in the verified SHA256SUMS.
tee_sum=
while read -r entry_sum entry_name; do
	[ "${entry_name#\*}" != tee.bin ] || tee_sum+=$entry_sum
done <"$stage/SHA256SUMS"
[[ "$tee_sum" =~ ^[0-9a-f]{64}$ ]] || die "SHA256SUMS: no single SHA-256 entry for tee.bin; nothing published"
cp "$stage/bl31.bin" "$stage/tee.bin" "$stage/SHA256SUMS" "$out/"
{
	echo "lock: $(sha256sum "$lock" | cut -d' ' -f1)"
	echo "release: ${pin[LF_RELEASE]} (provisional, #14 Q2)"
	echo "tfa: ${pin[TFA_COMMIT]} tag ${pin[TFA_TAG]} PLAT=${pin[TFA_PLAT]} SPD=opteed BL32_BASE=${pin[BL32_BASE]} BL32_SIZE=${pin[BL32_SIZE]} release: ${tfa_release[*]}"
	echo "$tfa_posture_line"
	echo "optee: ${pin[OPTEE_COMMIT]} ${optee_flags[*]//CROSS_COMPILE*=*/} CFG_EARLY_TA=y early TAs $ftpm_uuid (fTPM) $pkcs11_uuid (PKCS#11)"
	echo "ftpm: ${pin[FTPM_COMMIT]} ms-tpm-20-ref ${pin[MSTPM_COMMIT]} storage $nv_sid"
	echo "ftpm-nv: $nv (TRUSTED_IMX95_FTPM_NV; ${nv_flags[*]})"
	echo "tee-sha256: $tee_sum"
	echo "toolchain: $("${cross}gcc" --version | head -n 1)"
	echo "ta-signing: upstream OP-TEE default test key (keys/default_ta.pem in the fetched optee_os); REE FS TAs are rejected (CFG_REE_FS_TA=n)"
	echo "optee-hardening: ${optee_hardening[*]} (ELE-seeded)"
	echo "$optee_board_line"
	echo "$optee_cves_line"
	echo "vendor-make-env: env -i PATH=<work>/venv/bin:/usr/local/bin:/usr/bin:/bin HOME=<work>/home LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH"
	echo "SOURCE_DATE_EPOCH: $SOURCE_DATE_EPOCH"
} >"$out/build-info.txt"
echo "secure-world-build: OK in $(($(date +%s) - start)) s, $out:"
cat "$out/SHA256SUMS"
