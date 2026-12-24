# shellcheck shell=bash disable=SC2034,SC2154
# (SC2034: ftpm_nv and ftpm_nv_src are the caller's; SC2154: so is ftpm_nv_who.)
# The fTPM NV backend selection (the owner's decision), sourced by
# scripts/secure-world-build.sh and scripts/platform-image-build.sh so both build
# paths resolve TRUSTED_IMX95_FTPM_NV the same way: the environment, else the
# local.conf template and the build directory's conf/*.conf (and every file they
# include or require), else the recipe default of optee-ftpm-flags.inc.
# Configuration this cannot resolve the way BitBake would is refused, never
# skipped: the tee.bin of the boot container and the image's OP-TEE must use the
# same storage.
#
# The caller sets ftpm_nv_who (its name, for messages).

# ftpm_nv_walk <file> <depth> <topdir> <layer>: apply the TRUSTED_IMX95_FTPM_NV
# assignments of one file to ftpm_nv_v/ftpm_nv_set in order, following include
# and require lines into the files they name. = and := set the value and a later
# one overrides; ?= sets it only while nothing has. Anything else that names the
# variable (??=, +=, :append, an override or flag suffix, a single-quoted value),
# an include whose path holds a variable or quotes, include_all, a file that
# cannot be found beside the includer, in the build directory or in the layer,
# and nesting deeper than 16 are refused: returns 1 after a message on stderr.
ftpm_nv_walk() {
	local f=$1 depth=$2 topdir=$3 layer=$4 l p cand d
	local re='^[[:space:]]*(export[[:space:]]+)?TRUSTED_IMX95_FTPM_NV[[:space:]]*(:=|\?=|=)[[:space:]]*"([^"]*)"[[:space:]]*$'
	local named='^[[:space:]]*(export[[:space:]]+)?TRUSTED_IMX95_FTPM_NV([^A-Za-z0-9_]|$)'
	local inc='^[[:space:]]*(include|require|include_all)([[:space:]]+(.*[^[:space:]]))?[[:space:]]*$'
	if [ "$depth" -gt 16 ]; then
		echo "$ftpm_nv_who: $f: includes nest deeper than 16; the fTPM NV selection cannot be resolved" >&2
		return 1
	fi
	while IFS= read -r l || [ -n "$l" ]; do
		if [[ "$l" =~ $re ]]; then
			if [ "${BASH_REMATCH[2]}" != '?=' ] || [ "$ftpm_nv_set" = 0 ]; then
				ftpm_nv_v=${BASH_REMATCH[3]}
				ftpm_nv_set=1
			fi
		elif [[ "$l" =~ $named ]]; then
			echo "$ftpm_nv_who: $f: refusing the line '$l': only TRUSTED_IMX95_FTPM_NV =, := or ?= \"value\" is read; BitBake's other forms (??=, +=, :append, overrides) cannot be resolved here" >&2
			return 1
		elif [[ "$l" =~ $inc ]]; then
			p=${BASH_REMATCH[3]}
			case ${BASH_REMATCH[1]}:$p in
			include_all:* | *:*'$'* | *:*'"'* | *:*"'"* | *:*' '* | *:)
				echo "$ftpm_nv_who: $f: refusing the line '$l': the file it includes cannot be resolved here, so neither can the fTPM NV selection" >&2
				return 1
				;;
			esac
			cand=
			if [ "${p#/}" != "$p" ]; then
				[ ! -f "$p" ] || cand=$p
			else
				local here=.
				case $f in */*) here=${f%/*} ;; esac
				for d in "$here" "$topdir" "$layer"; do
					if [ -f "$d/$p" ]; then
						cand=$d/$p
						break
					fi
				done
			fi
			if [ -z "$cand" ]; then
				echo "$ftpm_nv_who: $f: refusing the line '$l': $p is not beside $f, in $topdir or in $layer; BitBake may find it elsewhere, so the fTPM NV selection cannot be resolved" >&2
				return 1
			fi
			ftpm_nv_walk "$cand" $((depth + 1)) "$topdir" "$layer" || return 1
		fi
	done <"$f"
}

# ftpm_nv_select <root> <build conf dir>: sets ftpm_nv (the selected backend) and
# ftpm_nv_src (where it came from: "the environment", a conf file, or the recipe
# default). Two places that select different backends are refused. Returns 1
# after a message on stderr.
ftpm_nv_select() {
	local root=$1 confdir=$2 f nv_conf='' nv_conf_src=''
	local topdir layer=$root/platform-image
	local inc=$layer/recipes-security/optee/optee-ftpm-flags.inc
	topdir=$(dirname "$confdir")
	ftpm_nv=
	ftpm_nv_src=
	for f in "$layer/conf/local.conf.template" "$confdir"/*.conf; do
		[ -f "$f" ] || continue
		ftpm_nv_v=
		ftpm_nv_set=0
		ftpm_nv_walk "$f" 0 "$topdir" "$layer" || return 1
		[ -n "$ftpm_nv_v" ] || continue
		if [ -n "$nv_conf" ] && [ "$ftpm_nv_v" != "$nv_conf" ]; then
			echo "$ftpm_nv_who: the fTPM NV backends disagree: TRUSTED_IMX95_FTPM_NV is '$ftpm_nv_v' in $f but '$nv_conf' in $nv_conf_src; make them equal" >&2
			return 1
		fi
		nv_conf=$ftpm_nv_v
		nv_conf_src=$f
	done
	if [ -n "${TRUSTED_IMX95_FTPM_NV:-}" ]; then
		if [ -n "$nv_conf" ] && [ "$TRUSTED_IMX95_FTPM_NV" != "$nv_conf" ]; then
			echo "$ftpm_nv_who: the fTPM NV backends disagree: TRUSTED_IMX95_FTPM_NV is '$TRUSTED_IMX95_FTPM_NV' in the environment (this build) but '$nv_conf' in $nv_conf_src (bitbake's image build); make them equal" >&2
			return 1
		fi
		ftpm_nv=$TRUSTED_IMX95_FTPM_NV
		ftpm_nv_src='the environment'
	elif [ -n "$nv_conf" ]; then
		ftpm_nv=$nv_conf
		ftpm_nv_src=$nv_conf_src
	else
		[ -f "$inc" ] || {
			echo "$ftpm_nv_who: $inc: no such file" >&2
			return 1
		}
		ftpm_nv_v=
		ftpm_nv_set=0
		ftpm_nv_walk "$inc" 0 "$topdir" "$layer" || return 1
		ftpm_nv=$ftpm_nv_v
		ftpm_nv_src="the recipe default ($inc)"
	fi
}

# Run directly (test/ftpm_nv_select_test.sh), not sourced:
#   bash scripts/ftpm-nv-select.sh <root> <build conf dir>
# prints the selected backend and its source on two lines, or exits 1 after the
# refusal on stderr. Sourced, this block does nothing.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
	if [ $# -ne 2 ]; then
		echo "usage: ftpm-nv-select.sh <root> <build conf dir>" >&2
		exit 2
	fi
	ftpm_nv_who=ftpm-nv-select.sh
	ftpm_nv_select "$1" "$2" || exit 1
	printf '%s\n%s\n' "$ftpm_nv" "$ftpm_nv_src"
fi
