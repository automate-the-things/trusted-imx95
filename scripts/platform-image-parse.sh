#!/usr/bin/env bash
# platform-image-parse.sh [DIR]: fetches the pinned layers, writes the build conf, runs bitbake -p and -e and checks MACHINE, DISTRO, INIT_MANAGER and IMAGE_FEATURES; needs a Yocto build host, not in CI.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
dir=${1:-${PLATFORM_IMAGE_DIR:-${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/trusted-imx95/platform-image}}
targets="trusted-imx95-image trusted-imx95-image-debug"
force=${PLATFORM_IMAGE_PARSE_FORCE:-0}
localt=$root/platform-image/conf/local.conf.template
bblt=$root/platform-image/conf/bblayers.conf.template
distroconf=$root/platform-image/conf/distro/trusted-imx95.conf

# confval KEY FILE: the quoted value of the last KEY = "v" line of FILE.
confval() { sed -n "s/^$1[[:space:]]*=[[:space:]]*\"\(.*\)\"[[:space:]]*\$/\1/p" "$2" | sed -n '$p'; }

want=$(sed -n 's/^machine=//p' "$root/platform-image/manifest.lock")
[ -n "$want" ] || { echo "platform-image-parse: no machine in the lock" >&2; exit 1; }
want_distro=$(confval DISTRO "$localt")
[ -n "$want_distro" ] || { echo "platform-image-parse: no DISTRO in local.conf.template" >&2; exit 1; }
want_init=$(confval INIT_MANAGER "$distroconf")
[ -n "$want_init" ] || { echo "platform-image-parse: no INIT_MANAGER in the distro conf" >&2; exit 1; }

die() {
	echo "platform-image-parse: $*" >&2
	exit 1
}
# The fetch directory is never inside this clone: checked here, before anything
# in it is touched (the fetcher repeats the check).
abs=$dir
case $abs in /*) ;; *) abs=$PWD/$abs ;; esac
anc=$abs
rest=
while [ ! -d "$anc" ]; do
	rest=/$(basename "$anc")$rest
	anc=$(dirname "$anc")
done
phys=$(cd "$anc" && pwd -P)$rest
case "$phys/" in "$root"/*) die "$dir is inside this clone; use a directory outside it" ;; esac

# Remove the files bitbake generates into the layer checkouts (the next fetch
# refuses a layer with ignored files); anything else fails closed.
. "$root/scripts/platform-image-layers.sh"
pyshtables_clean ": remove it yourself or the directory $phys"
pycache_clean "$root/platform-image/manifest.lock" ": remove it yourself or the directory $phys"
"${PLATFORM_IMAGE_FETCH:-$root/scripts/platform-image-fetch.sh}" "$root/platform-image/manifest.lock" "$dir"
dir=$(cd "$dir" && pwd -P)
build=$dir/build
conf=$build/conf

want_local=$(cat "$localt")
want_bbl=$(sed -e "s|##FETCH_DIR##|$dir|g" -e "s|##REPO_DIR##|$root|g" "$bblt")
# refuse_if_differs NAME WANT: an existing conf file that differs is not overwritten.
refuse_if_differs() {
	[ "$force" = 1 ] && return 0
	if [ -e "$conf/$1" ] && [ "$(cat "$conf/$1")" != "$2" ]; then
		echo "platform-image-parse: $conf/$1 exists and differs from the template; remove it, or set PLATFORM_IMAGE_PARSE_FORCE=1 to overwrite it" >&2
		exit 1
	fi
}
refuse_if_differs local.conf "$want_local"
refuse_if_differs bblayers.conf "$want_bbl"
mkdir -p "$conf"
printf '%s\n' "$want_local" >"$conf/local.conf"
printf '%s\n' "$want_bbl" >"$conf/bblayers.conf"

# Cap the load: BitBake threads and make jobs from nproc (at most 16; 6 if
# nproc is not there), passed through the filtered task environment.
cpus=$(nproc 2>/dev/null || echo 6)
[ "$cpus" -le 16 ] || cpus=16
export BB_NUMBER_THREADS=${BB_NUMBER_THREADS:-$cpus} PARALLEL_MAKE=${PARALLEL_MAKE:--j $cpus}
# TRUSTED_IMX95_FTPM_NV: the fTPM NV backend selection (reefs, the default, or rpmb,
# production; docs/ftpm/build.md) reaches bitbake from the environment, as it does
# for scripts/platform-image-build.sh and scripts/secure-world-build.sh.
export BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} BB_NUMBER_THREADS PARALLEL_MAKE TRUSTED_IMX95_FTPM_NV"

# oe-init-build-env reads unset variables and may return nonzero: source it
# with -u off, then restore -u. It takes the build dir and the bitbake dir.
export BITBAKEDIR=$dir/sources/bitbake
restore_u=0
case $- in *u*) restore_u=1 ;; esac
set +u
# shellcheck disable=SC1091
. "$dir/sources/openembedded-core/oe-init-build-env" "$build" "$BITBAKEDIR" >/dev/null
[ "$restore_u" -eq 0 ] || set -u
command -v bitbake >/dev/null 2>&1 || { echo "platform-image-parse: bitbake is not on PATH; run this on a Yocto build host" >&2; exit 1; }
# A BitBake server this script started must not outlive it: it would keep the
# socket and make the next client time out. Stop it on every exit; stop a
# stale one a crashed earlier run left in this build directory first.
if [ -e "$build/bitbake.sock" ]; then
	echo "platform-image-parse: a BitBake server from an earlier run holds $build/bitbake.sock; stopping it" >&2
	bitbake -m >/dev/null 2>&1 || true
fi
trap 'bitbake -m >/dev/null 2>&1 || true' EXIT
bitbake -p

# The effective-value checks (bbval, must_equal, effective_check) are shared with the build.
export effective_who=platform-image-parse
effective_machine=
# shellcheck disable=SC1091
. "$root/scripts/platform-image-effective.sh"
# The fTPM NV backend the recipes parse with (the optee-ftpm datastore, which holds
# the recipe default too), against the selection scripts/secure-world-build.sh
# resolves from the environment, the templates and this build's conf/*.conf.
effective_nv=$(bbval "$(bitbake -e optee-ftpm)" TRUSTED_IMX95_FTPM_NV)
case $effective_nv in
reefs | rpmb) ;;
*) die "bitbake -e optee-ftpm: TRUSTED_IMX95_FTPM_NV is '$effective_nv', not reefs or rpmb" ;;
esac
ftpm_nv_who=platform-image-parse
# shellcheck source=scripts/ftpm-nv-select.sh
. "$root/scripts/ftpm-nv-select.sh"
ftpm_nv_select "$root" "$conf" || exit 1
if [ "$effective_nv" != "$ftpm_nv" ]; then
	die "the fTPM NV backends disagree: TRUSTED_IMX95_FTPM_NV is '$ftpm_nv' in $ftpm_nv_src (what make secure-world builds tee.bin with) but bitbake uses '$effective_nv'; make them equal"
fi
echo "platform-image-parse: fTPM NV backend $effective_nv (TRUSTED_IMX95_FTPM_NV, $ftpm_nv_src)"
# OP-TEE (optee-os) must use the TA's selection; the level line the image carries.
ftpm_nv_report_check "$effective_nv" "$root"
echo "platform-image-parse: fTPM NV protection level '$effective_nv_level' (optee-ftpm)"
# The fTPM endorsement key the image creates on first boot: its persistent handle
# and algorithm are defaults (??=) of
# platform-image/recipes-security/ftpm/trusted-imx95-ftpm-ek_1.0.bb, so a conf file
# or the environment could change them unseen. The values bitbake uses must be the
# documented pair (docs/ftpm/README.md, "EK lifecycle"); an empty one fails too.
ek_env=$(bitbake -e trusted-imx95-ftpm-ek) ||
	die "bitbake -e trusted-imx95-ftpm-ek failed (an empty TRUSTED_IMX95_FTPM_EK_HANDLE or TRUSTED_IMX95_FTPM_EK_ALG makes the recipe skip itself)"
must_equal trusted-imx95-ftpm-ek TRUSTED_IMX95_FTPM_EK_HANDLE "$(bbval "$ek_env" TRUSTED_IMX95_FTPM_EK_HANDLE)" 0x81010001 "the documented EK handle is"
must_equal trusted-imx95-ftpm-ek TRUSTED_IMX95_FTPM_EK_ALG "$(bbval "$ek_env" TRUSTED_IMX95_FTPM_EK_ALG)" rsa2048 "the documented EK algorithm is"
echo "platform-image-parse: fTPM EK handle 0x81010001, algorithm rsa2048 (trusted-imx95-ftpm-ek)"
for t in $targets; do
	# The debug image skips itself under rpmb (bb.parse.SkipRecipe): the production
	# image is the one that parses, and bitbake has no datastore for the other.
	# The skip is proved, not assumed: bitbake -e must fail with the recipe's own
	# reason, so a recipe that stopped refusing rpmb fails the parse.
	if [ "$t" = trusted-imx95-image-debug ] && [ "$effective_nv" = rpmb ]; then
		if skip_out=$(bitbake -e "$t" 2>&1); then
			die "$t parsed under TRUSTED_IMX95_FTPM_NV=rpmb: the recipe no longer skips itself (SkipRecipe regressed)"
		fi
		case $skip_out in
		*"was skipped: the debug image is for development boards only"*) ;;
		*) die "$t: bitbake -e failed under TRUSTED_IMX95_FTPM_NV=rpmb, but not with the recipe's 'was skipped' reason" ;;
		esac
		echo "platform-image-parse: $t skipped under TRUSTED_IMX95_FTPM_NV=rpmb (development boards only)"
		continue
	fi
	effective_check "$t" "$want" "$want_distro" "$want_init"
	echo "platform-image-parse: $t MACHINE=$effective_machine DISTRO=$want_distro INIT_MANAGER=$want_init"
done
echo "platform-image-parse: OK"
