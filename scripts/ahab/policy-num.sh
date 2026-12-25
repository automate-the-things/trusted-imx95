# shellcheck shell=bash
# policy-num.sh: sourced by policy-check.sh and accept.sh, so both read the
# policy file and its numbers the same way. Defines num(), trim() and
# policy_read(), which sets pol and policy_err; runs nothing.

# num <text> <max>: prints the numeric value of 0x<hex> or <decimal>, else fails.
num() { # <text> <max>
	local d
	# Bash arithmetic is signed 64-bit, so range is settled on the string
	# first: leading zeros are stripped and anything longer than 4 hex or
	# 5 decimal digits (above every field maximum) is rejected before any $(( )).
	if [[ "$1" =~ ^0[xX]([0-9a-fA-F]+)$ ]]; then
		d=${BASH_REMATCH[1]}
		d=${d#"${d%%[!0]*}"}
		[ ${#d} -le 4 ] || return 1
		d=$((16#${d:-0}))
	elif [[ "$1" =~ ^[0-9]+$ ]]; then
		d=$1
		d=${d#"${d%%[!0]*}"}
		[ ${#d} -le 5 ] || return 1
		d=$((10#${d:-0}))
	else
		return 1
	fi
	[ "$d" -le "$2" ] || return 1
	echo "$d"
}

# trim <text>: prints <text> without leading and trailing whitespace.
trim() {
	local s=$1
	s=${s#"${s%%[![:space:]]*}"}
	s=${s%"${s##*[![:space:]]}"}
	printf '%s' "$s"
}

# policy_read <file>: reads the KEY=VALUE policy file, without sourcing it, into
# the global associative array pol. On a refusal it sets policy_err to the
# reason and returns 1. Call it outside $( ), which would lose both.
# shellcheck disable=SC2034 # policy_err is read by the scripts that source this file
policy_read() { # <file>
	local line k v
	declare -gA pol=()
	policy_err=
	while IFS= read -r line || [ -n "$line" ]; do
		line=$(trim "${line%$'\r'}")
		case "$line" in "" | "#"*) continue ;; esac
		[[ "$line" == *=* ]] || { policy_err="policy line is not KEY=VALUE: $line"; return 1; }
		k=$(trim "${line%%=*}")
		v=$(trim "${line#*=}")
		case "$k" in
		SRK_TABLE_HASH | USED_SRK_ID | SRK_REVOKE_MASK | FUSE_VERSION_MIN | SW_VERSION_MIN | PQC_SRK_TABLE_HASH) ;;
		NXP_CONTAINER_SHA256 | NXP_SRK_TABLE_HASH | NXP_USED_SRK_ID | NXP_SRK_REVOKE_MASK | NXP_FUSE_VERSION | NXP_SW_VERSION) ;;
		[A-Z0-9_]*_IMAGE_SHA256 | [A-Z0-9_]*_LOAD_ADDRESS | [A-Z0-9_]*_ENTRY_POINT) ;;
		*) policy_err="unknown policy key: $k"; return 1 ;;
		esac
		[ -z "${pol[$k]+x}" ] || { policy_err="repeated policy key: $k"; return 1; }
		[ -n "$v" ] || { policy_err="empty value for policy key: $k"; return 1; }
		pol[$k]=$v
	done <"$1" || { policy_err="the policy file cannot be read: $1"; return 1; }
}
