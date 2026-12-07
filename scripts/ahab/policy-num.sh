# shellcheck shell=bash
# policy-num.sh: sourced by policy-check.sh and accept.sh, so both read a
# policy number the same way. Defines num(); runs nothing.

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
