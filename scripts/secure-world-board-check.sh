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
#   - dmesg: secure-world-bootlog-check.py --driver-only on dmesg.txt, the
#     kernel log read on the board: the optee driver's 'initialized driver'
#     line with no driver failure line, and its 'optee: revision' line at the
#     lock's OP-TEE revision (a non-zero build id naming OPTEE_COMMIT is required);
#     an empty dmesg.txt is an error;
#   - dtb-secure-window-check.py --stage live on devicetree/ and on fdt;
#   - dma-posture-check.py on devicetree/ with cmdline and the configuration,
#     and on fdt;
#   - board-fit, with build-info.txt: dtb-secure-window-check.py --board-fit
#     on devicetree/, the live /memory size and the console stdout-path names
#     against the optee-board: line; SKIP without it.
# The last line is
# 'SUMMARY secure-world-board: PASS|FAIL|ERROR; <part>=<verdict> ...'.
# Exit 0 on PASS, 1 on FAIL, 2 on ERROR (a part's checker exited above 1, which
# outranks a FAIL). A usage error or a missing or malformed input of this script
# also exits 2, with no SUMMARY line.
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
for f in boot.log runtime.txt dmesg.txt cmdline config.gz fdt; do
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
part dmesg python3 -I "$ROOT/scripts/secure-world-bootlog-check.py" --lock "$lock" --driver-only \
	--log "$dir/dmesg.txt"
part window-tree python3 -I "$ROOT/scripts/dtb-secure-window-check.py" --lock "$lock" --stage live \
	--dt-dir "$dir/devicetree"
part window-blob python3 -I "$ROOT/scripts/dtb-secure-window-check.py" --lock "$lock" --stage live \
	--dtb "$dir/fdt"
part dma-tree python3 -I "$ROOT/scripts/dma-posture-check.py" --dt-dir "$dir/devicetree" \
	--cmdline "$dir/cmdline" --kconfig "$tmp/config"
part dma-blob python3 -I "$ROOT/scripts/dma-posture-check.py" --dtb "$dir/fdt"

if [ -f "$dir/build-info.txt" ]; then
	part board-fit python3 -I "$ROOT/scripts/dtb-secure-window-check.py" --dt-dir "$dir/devicetree" \
		--board-fit "$dir/build-info.txt"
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
