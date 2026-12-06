#!/usr/bin/env bash
# secure-world-board-check.sh: step (c)'s verdicts from one unpacked capture
# (docs/secure-world/board-check.md). Offline and read only.
#
# usage: secure-world-board-check.sh [--lock FILE] <capture dir>
#
# The capture directory is what scripts/secure-world-board-capture.sh writes
# (dmesg.txt, cmdline, config.gz, fdt, devicetree/, runtime.txt), plus the
# serial console log of the same boot as boot.log and, optionally, the
# build-info.txt of the build that was booted. It runs:
#   - secure-world-bootlog-check.py on boot.log and runtime.txt;
#   - dtb-secure-window-check.py --stage live on devicetree/ and on fdt;
#   - dma-posture-check.py on devicetree/ with cmdline and the configuration,
#     and on fdt;
#   - board-fit, with build-info.txt: the live /memory size and the console
#     stdout-path names against the optee-board: line; SKIP without it.
# The last line is 'SUMMARY secure-world-board: PASS|FAIL; <part>=<verdict>...'.
# Exit 0 with no FAIL, 1 with one, 2 on a usage error or a missing or
# malformed input.
# board_fit and its helpers run through part "$@", which shellcheck does not follow.
# shellcheck disable=SC2329
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
lock="$ROOT/secure-world/bsp.lock"

usage() {
	echo "usage: secure-world-board-check.sh [--lock FILE] <capture dir>" >&2
	exit 2
}
die() {
	echo "secure-world-board-check: $*" >&2
	exit 2
}

dir=
while [ $# -gt 0 ]; do
	case "$1" in
	--lock)
		[ $# -ge 2 ] || usage
		lock=$2
		shift 2
		;;
	-*) usage ;;
	*)
		[ -z "$dir" ] || usage
		dir=$1
		shift
		;;
	esac
done
[ -n "$dir" ] || usage
[ -d "$dir" ] || die "missing $dir (not a directory)"
dir=${dir%/}
for f in boot.log runtime.txt cmdline config.gz fdt; do
	[ -f "$dir/$f" ] || die "missing $dir/$f"
done
[ -d "$dir/devicetree" ] || die "missing $dir/devicetree"
[ -f "$lock" ] || die "missing $lock"

tmp=$(mktemp -d) || die "cannot make a temporary directory"
trap 'rm -rf "$tmp"' EXIT
gzip -dc "$dir/config.gz" >"$tmp/config" 2>/dev/null || die "$dir/config.gz is not a gzip stream"

declare -a parts=()
worst=0
# part <name> <command...>: runs one checker, prints its output under a
# header line, and records its verdict.
part() {
	local name=$1 rc=0 verdict
	shift
	echo "--- $name"
	"$@" || rc=$?
	case "$rc" in
	0) verdict=PASS ;;
	1) verdict=FAIL ;;
	*) verdict=ERROR rc=2 ;;
	esac
	parts+=("$name=$verdict")
	[ "$rc" -le "$worst" ] || worst=$rc
}

part bootlog python3 -I "$ROOT/scripts/secure-world-bootlog-check.py" --lock "$lock" \
	--log "$dir/boot.log" --runtime "$dir/runtime.txt"
part window-tree python3 -I "$ROOT/scripts/dtb-secure-window-check.py" --lock "$lock" --stage live \
	--dt-dir "$dir/devicetree"
part window-blob python3 -I "$ROOT/scripts/dtb-secure-window-check.py" --lock "$lock" --stage live \
	--dtb "$dir/fdt"
part dma-tree python3 -I "$ROOT/scripts/dma-posture-check.py" --dt-dir "$dir/devicetree" \
	--cmdline "$dir/cmdline" --kconfig "$tmp/config"
part dma-blob python3 -I "$ROOT/scripts/dma-posture-check.py" --dtb "$dir/fdt"

# hexcells <file>: the file's bytes as one lower-case hex string.
hexcells() { od -An -v -tx1 "$1" | tr -d ' \n'; }
# cellnum <file> <default>: a one-cell property as a number, or the default.
cellnum() {
	if [ -f "$1" ]; then echo $((16#$(hexcells "$1"))); else echo "$2"; fi
}
# strprop <file>: a string property without its terminating NUL.
strprop() { tr -d '\000' <"$1"; }

# board_fit: the live /memory size and console against the optee-board line.
board_fit() {
	local info="$dir/build-info.txt" line="" l key value ddr="" uart=""
	while IFS= read -r l; do
		[[ "$l" == "optee-board: "* ]] && line=$l
	done <"$info"
	[ -n "$line" ] || {
		echo "secure-world-board-check: $info has no optee-board: line" >&2
		return 2
	}
	for kv in $line; do
		key=${kv%%=*} value=${kv#*=}
		case "$key" in
		ddr-size) ddr=$value ;;
		console-uart) uart=$value ;;
		esac
	done
	local dt="$dir/devicetree" ac sc hex size=0 n m bad=()
	ac=$(cellnum "$dt/#address-cells" 2)
	sc=$(cellnum "$dt/#size-cells" 1)
	for m in "$dt"/memory "$dt"/memory@*; do
		[ -f "$m/reg" ] || continue
		hex=$(hexcells "$m/reg")
		n=$(((ac + sc) * 8))
		[ "$n" -gt 0 ] && [ $((${#hex} % n)) -eq 0 ] || {
			echo "secure-world-board-check: $m/reg is not a list of $ac+$sc cells" >&2
			return 2
		}
		while [ -n "$hex" ]; do
			size=$((size + 16#${hex:$((ac * 8)):$((sc * 8))}))
			hex=${hex:$n}
		done
	done
	local live_ddr
	live_ddr=$(printf '0x%x' "$size")
	if [[ ! "$ddr" =~ ^0x[0-9a-fA-F]+$ ]]; then
		bad+=("optee-board ddr-size is '$ddr', not a number")
	elif [ "$size" -ne $((ddr)) ]; then
		bad+=("live /memory $live_ddr bytes, optee-board ddr-size $ddr")
	fi
	local path="" console=""
	[ -f "$dt/chosen/stdout-path" ] && path=$(strprop "$dt/chosen/stdout-path")
	path=${path%%:*}
	if [ -n "$path" ] && [[ "$path" != /* ]] && [ -f "$dt/aliases/$path" ]; then
		path=$(strprop "$dt/aliases/$path")
	fi
	if [[ "$path" =~ @([0-9a-fA-F]+)$ ]]; then
		console=0x${BASH_REMATCH[1]}
	fi
	if [ -z "$console" ]; then
		bad+=("no console unit address from /chosen/stdout-path '${path}'")
	elif [[ ! "$uart" =~ ^0x[0-9a-fA-F]+$ ]]; then
		bad+=("optee-board console-uart is '$uart', not a number")
	elif [ $((console)) -ne $((uart)) ]; then
		bad+=("console $console ($path), optee-board console-uart $uart")
	fi
	if [ ${#bad[@]} -gt 0 ]; then
		local msg
		msg=$(printf '%s; ' "${bad[@]}")
		echo "FAIL board-fit: ${msg%; }"
		return 1
	fi
	echo "PASS board-fit: live /memory $live_ddr bytes and console $console ($path) match the optee-board line"
}

if [ -f "$dir/build-info.txt" ]; then
	part board-fit board_fit
else
	echo "--- board-fit"
	echo "SKIP board-fit: no build-info.txt"
	parts+=("board-fit=SKIP")
fi

case "$worst" in
0) verdict=PASS ;;
1) verdict=FAIL ;;
*) verdict=ERROR ;;
esac
echo "SUMMARY secure-world-board: $verdict; ${parts[*]}"
exit "$worst"
