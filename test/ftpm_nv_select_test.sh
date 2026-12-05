#!/usr/bin/env bash
# Unit test of scripts/ftpm-nv-select.sh, the fTPM NV backend selection (owner
# ruling 1234) that secure-world-build.sh, platform-image-build.sh and
# platform-image-parse.sh source. Runs the helper directly, one input class per
# case: the environment, the conf files, the recipe default, and each refusal.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
helper=$ROOT/scripts/ftpm-nv-select.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail=0

# run <case dir> [env assignment]: runs the helper on <case dir>/root and
# <case dir>/build/conf; leaves its stdout in $out, stderr in $err, status in $rc.
run() {
	local c=$1
	shift
	rc=0
	env -u TRUSTED_IMX95_FTPM_NV "$@" bash "$helper" "$c/root" "$c/build/conf" >"$work/out" 2>"$work/err" || rc=$?
	out=$(cat "$work/out")
	err=$(cat "$work/err")
}

ok() { printf 'ok   %s\n' "$1"; }
bad() {
	printf 'FAIL %s\n' "$1"
	printf '     rc=%s stdout=[%s] stderr=[%s]\n' "$rc" "$out" "$err"
	fail=1
}

# expect_sel <name> <backend> <source>: the helper chose <backend> from <source>.
expect_sel() {
	local want
	want=$(printf '%s\n%s' "$2" "$3")
	if [ "$rc" = 0 ] && [ "$out" = "$want" ] && [ -z "$err" ]; then ok "$1"; else bad "$1"; fi
}

# expect_refused <name> <stderr text>: the helper exited 1 with <stderr text>.
expect_refused() {
	case $err in
	*"$2"*) if [ "$rc" = 1 ] && [ -z "$out" ]; then ok "$1"; else bad "$1"; fi ;;
	*) bad "$1" ;;
	esac
}

# mkcase <name> [default value]: a fake root with the recipe default inc (and an
# empty local.conf.template) and an empty build conf dir; prints its path.
mkcase() {
	local c=$work/$1
	mkdir -p "$c/root/platform-image/conf" "$c/root/platform-image/recipes-security/optee" "$c/build/conf"
	: >"$c/root/platform-image/conf/local.conf.template"
	printf '# recipe default\nTRUSTED_IMX95_FTPM_NV ?= "%s"\nTRUSTED_IMX95_FTPM_NV_FLAGS[reefs] = "x"\n' "${2:-reefs}" \
		>"$c/root/platform-image/recipes-security/optee/optee-ftpm-flags.inc"
	printf '%s\n' "$c"
}

inc_rel=platform-image/recipes-security/optee/optee-ftpm-flags.inc

# The recipe default when nothing else selects.
c=$(mkcase default)
run "$c"
expect_sel "recipe default" reefs "the recipe default ($c/root/$inc_rel)"

# The environment wins when no conf file selects.
c=$(mkcase env)
run "$c" TRUSTED_IMX95_FTPM_NV=rpmb
expect_sel "environment" rpmb "the environment"

# A build conf file selects; = after ?= overrides, ?= after = does not.
c=$(mkcase conf)
printf 'TRUSTED_IMX95_FTPM_NV ?= "reefs"\nTRUSTED_IMX95_FTPM_NV = "rpmb"\nTRUSTED_IMX95_FTPM_NV ?= "reefs"\n' >"$c/build/conf/local.conf"
run "$c"
expect_sel "build conf, = overrides ?=" rpmb "$c/build/conf/local.conf"

# := and export forms are read.
c=$(mkcase colon)
printf 'export TRUSTED_IMX95_FTPM_NV := "rpmb"\n' >"$c/build/conf/site.conf"
run "$c"
expect_sel "export :=" rpmb "$c/build/conf/site.conf"

# The environment agreeing with a conf file is the environment's.
run "$c" TRUSTED_IMX95_FTPM_NV=rpmb
expect_sel "environment equal to conf" rpmb "the environment"

# The environment disagreeing with a conf file is refused.
run "$c" TRUSTED_IMX95_FTPM_NV=reefs
expect_refused "environment disagrees with conf" "in the environment (this build) but 'rpmb' in $c/build/conf/site.conf"

# The template and a build conf file disagreeing is refused.
c=$(mkcase disagree)
printf 'TRUSTED_IMX95_FTPM_NV = "reefs"\n' >"$c/root/platform-image/conf/local.conf.template"
printf 'TRUSTED_IMX95_FTPM_NV = "rpmb"\n' >"$c/build/conf/local.conf"
run "$c"
expect_refused "template and conf disagree" "the fTPM NV backends disagree"

# include and require are followed: beside the includer, then the build dir.
c=$(mkcase include)
printf 'include nv.inc\n' >"$c/build/conf/local.conf"
printf 'require sub/deeper.inc\n' >"$c/build/conf/nv.inc"
mkdir -p "$c/build/sub"
printf 'TRUSTED_IMX95_FTPM_NV = "rpmb"\n' >"$c/build/sub/deeper.inc"
run "$c"
expect_sel "include and require followed" rpmb "$c/build/conf/local.conf"

# A missing include is refused, not skipped.
c=$(mkcase missing-inc)
printf 'include absent.inc\n' >"$c/build/conf/local.conf"
run "$c"
expect_refused "missing include" "absent.inc is not beside"

# An include path with a variable, and include_all, are refused.
c=$(mkcase var-inc)
printf 'include %s/nv.inc\n' "\${TOPDIR}" >"$c/build/conf/local.conf"
run "$c"
expect_refused "include with a variable" "the file it includes cannot be resolved here"
c=$(mkcase include-all)
printf 'include_all conf/nv.inc\n' >"$c/build/conf/local.conf"
run "$c"
expect_refused "include_all" "the file it includes cannot be resolved here"

# BitBake forms this cannot resolve are refused.
for form in 'TRUSTED_IMX95_FTPM_NV ??= "rpmb"' 'TRUSTED_IMX95_FTPM_NV += "rpmb"' \
	'TRUSTED_IMX95_FTPM_NV:append = "rpmb"' "TRUSTED_IMX95_FTPM_NV = 'rpmb'"; do
	n=$((${n:-0} + 1))
	c=$(mkcase "form$n")
	printf '%s\n' "$form" >"$c/build/conf/local.conf"
	run "$c"
	expect_refused "unresolvable form: $form" "only TRUSTED_IMX95_FTPM_NV =, := or ?="
done

# Includes nesting deeper than 16 are refused.
c=$(mkcase loop)
printf 'include local.conf\n' >"$c/build/conf/local.conf"
run "$c"
expect_refused "include nesting deeper than 16" "includes nest deeper than 16"

# No recipe default file and nothing else selecting is refused.
c=$(mkcase no-inc)
rm "$c/root/$inc_rel"
run "$c"
expect_refused "missing recipe default" "$c/root/$inc_rel: no such file"

# The environment needs no recipe default file.
run "$c" TRUSTED_IMX95_FTPM_NV=reefs
expect_sel "environment without recipe default" reefs "the environment"

# Wrong argument count is a usage error.
rc=0
bash "$helper" "$work" >"$work/out" 2>"$work/err" || rc=$?
out=$(cat "$work/out")
err=$(cat "$work/err")
case $err in
usage:*) if [ "$rc" = 2 ]; then ok "usage"; else bad "usage"; fi ;;
*) bad "usage" ;;
esac

# The repository's own layer: the recipe default is reefs.
mkdir -p "$work/repo-build/conf"
rc=0
env -u TRUSTED_IMX95_FTPM_NV bash "$helper" "$ROOT" "$work/repo-build/conf" >"$work/out" 2>"$work/err" || rc=$?
out=$(cat "$work/out")
err=$(cat "$work/err")
expect_sel "repository recipe default" reefs "the recipe default ($ROOT/$inc_rel)"

# Sourced, the helper only defines its functions: no output, no exit.
rc=0
# shellcheck disable=SC2016 # $1 expands in the inner shell
out=$(env -u TRUSTED_IMX95_FTPM_NV bash -c '. "$1"; type ftpm_nv_select >/dev/null && echo sourced' _ "$helper" 2>"$work/err") || rc=$?
err=$(cat "$work/err")
if [ "$rc" = 0 ] && [ "$out" = sourced ] && [ -z "$err" ]; then ok "sourced defines functions only"; else bad "sourced defines functions only"; fi

if [ "$fail" != 0 ]; then
	echo "ftpm_nv_select_test: FAIL" >&2
	exit 1
fi
echo "ftpm_nv_select_test: PASS"
