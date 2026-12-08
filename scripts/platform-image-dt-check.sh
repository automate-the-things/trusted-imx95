#!/usr/bin/env bash
# platform-image-dt-check.sh: the image gate over a deploy directory (row 377,
# slice 7). Runs, on every *.dtb at the top of DEPLOY_DIR:
#   scripts/dtb-secure-window-check.py --dtb <blob> --require-coverage
#   scripts/dma-posture-check.py --dtb <blob>
# and, with --kconfig, scripts/dma-posture-check.py --kconfig <file> on the
# built kernel configuration. It adds no rule and relaxes none: a checker's
# FAIL is the gate's FAIL and a checker's exit 2 is the gate's exit 2. Every
# checker runs on every file even after a failure, so the summary names all.
#
# Named open findings (plan 377 slice 7b): each node path in the list file
# platform-image/dt-open-findings.txt (PLATFORM_IMAGE_DT_OPEN_FINDINGS
# overrides the path) goes to every dma-posture-check.py --dtb run as
# --open-function, which prints exactly that PCI function's dt-master lines
# as "INFO open" in place of FAIL and fails a blob in which the path names no
# node. One finding per line: an absolute node path, whitespace, its reason;
# "#" lines and blank lines are ignored. A line with no reason or a malformed
# path, or a list that cannot be read, is exit 2. No other rule changes.
#
# Usage:
#   platform-image-dt-check.sh [--kconfig FILE] DEPLOY_DIR
#   platform-image-dt-check.sh --kconfig-only FILE
#
# Exit 0 when every checker passes; 1 when any checker fails or DEPLOY_DIR
# holds no *.dtb; 2 on a usage error, or when any checker exits 2 (a blob,
# configuration or lock it cannot read) or with a code other than 0, 1 or 2.
# See docs/secure-world/dma-posture.md and docs/secure-world/linux-reservations.md.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WINDOW_CHK="$ROOT/scripts/dtb-secure-window-check.py"
DMA_CHK="$ROOT/scripts/dma-posture-check.py"

usage() {
	cat <<'EOF'
usage: platform-image-dt-check.sh [--kconfig FILE] DEPLOY_DIR
       platform-image-dt-check.sh --kconfig-only FILE

Runs dtb-secure-window-check.py --require-coverage and dma-posture-check.py on
every *.dtb at the top of DEPLOY_DIR, and dma-posture-check.py --kconfig on
FILE. Exit 0 pass, 1 fail (or no *.dtb), 2 usage error or unreadable input.
The named open findings come from platform-image/dt-open-findings.txt, or
from the file PLATFORM_IMAGE_DT_OPEN_FINDINGS names.
EOF
}

die_input() {
	echo "platform-image-dt-check: $1" >&2
	exit 2
}

die_usage() {
	echo "platform-image-dt-check: $1" >&2
	usage >&2
	exit 2
}

deploy="" deploy_set=0 kconfig="" kconfig_set=0 kconfig_only=0
while [ $# -gt 0 ]; do
	case "$1" in
	-h | --help)
		usage
		exit 0
		;;
	--kconfig | --kconfig-only)
		[ $# -ge 2 ] || die_usage "$1 needs a file"
		[ -n "$2" ] || die_usage "$1 needs a file, not an empty argument"
		[ "$1" = --kconfig-only ] && kconfig_only=1
		[ "$kconfig_set" = 0 ] || die_usage "give the kernel configuration once"
		kconfig=$2 kconfig_set=1
		shift 2
		;;
	-*) die_usage "unknown option $1" ;;
	*)
		[ -n "$1" ] || die_usage "the deploy directory is an empty argument"
		[ "$deploy_set" = 0 ] || die_usage "give one deploy directory"
		deploy_set=1
		deploy=$1
		shift
		;;
	esac
done
if [ "$kconfig_only" = 1 ]; then
	[ -z "$deploy" ] || die_usage "--kconfig-only takes no deploy directory"
else
	[ -n "$deploy" ] || die_usage "give a deploy directory"
	[ -d "$deploy" ] || die_usage "$deploy is not a directory"
fi

worst=0 runs=0 failed=0 unreadable=0

# run_checker <label> <command...>: prints the checker's lines (stdout and
# stderr) indented under <label>, then one gate line with its exit code.
run_checker() {
	local label=$1 out rc=0
	shift
	out=$("$@" 2>&1) || rc=$?
	runs=$((runs + 1))
	echo "INFO file: $label"
	[ -z "$out" ] || printf '%s\n' "$out" | while IFS= read -r line; do printf '  %s\n' "$line"; done
	case "$rc" in
	0) echo "PASS gate: $label" ;;
	1)
		echo "FAIL gate: $label (checker exit 1)"
		failed=$((failed + 1))
		[ "$worst" -ge 1 ] || worst=1
		;;
	2)
		echo "FAIL gate: $label (checker exit 2: input it cannot read)"
		unreadable=$((unreadable + 1))
		worst=2
		;;
	*)
		echo "FAIL gate: $label (checker exit $rc, not 0, 1 or 2)"
		unreadable=$((unreadable + 1))
		worst=2
		;;
	esac
}

# read_open_findings <file>: fills open_args with one --open-function per
# finding and prints one INFO line each; exit 2 on a malformed list.
open_args=()
read_open_findings() {
	local list=$1 n=0 line trimmed path reason
	[ -f "$list" ] && [ -r "$list" ] || die_input "open-findings list $list: not a readable file"
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		trimmed=${line#"${line%%[![:space:]]*}"}
		case "$trimmed" in "" | "#"*) continue ;; esac
		read -r path reason <<<"$trimmed"
		case "$path" in
		/ | */ | *//* | [!/]*) die_input "$list:$n: $path is not an absolute device tree node path" ;;
		esac
		[ -n "$reason" ] || die_input "$list:$n: $path has no reason"
		open_args+=(--open-function "$path")
		echo "INFO open-finding: $path: $reason"
	done <"$list" || die_input "open-findings list $list: read error"
}

ndtb=0
if [ "$kconfig_only" = 0 ]; then
	read_open_findings "${PLATFORM_IMAGE_DT_OPEN_FINDINGS:-$ROOT/platform-image/dt-open-findings.txt}"
	# nullglob: no match yields no word, so every word is a matched entry;
	# a dangling symlink matches and goes to the checkers like any blob, which
	# report it as an input they cannot read (exit 2).
	nullglob_was=$(shopt -p nullglob)
	shopt -s nullglob
	blobs=("$deploy"/*.dtb)
	$nullglob_was
	for blob in "${blobs[@]}"; do
		ndtb=$((ndtb + 1))
		run_checker "$blob dtb-secure-window" python3 "$WINDOW_CHK" --dtb "$blob" --require-coverage
		run_checker "$blob dma-posture" python3 "$DMA_CHK" --dtb "$blob" ${open_args[@]+"${open_args[@]}"}
	done
	if [ "$ndtb" -eq 0 ]; then
		echo "FAIL gate: no *.dtb in $deploy"
		[ "$worst" -ge 1 ] || worst=1
	fi
fi
if [ "$kconfig_set" = 1 ]; then
	run_checker "$kconfig dma-posture" python3 "$DMA_CHK" --kconfig "$kconfig"
fi
# A run that invoked no checker examined nothing: never a PASS. (No *.dtb in
# DEPLOY_DIR is already a FAIL, exit 1, as documented above.)
if [ "$runs" -eq 0 ] && [ "$worst" -eq 0 ]; then
	echo "FAIL gate: no checker ran"
	worst=2
fi

case "$worst" in
0) verdict=PASS ;;
*) verdict=FAIL ;;
esac
echo "SUMMARY platform-image-dt: $verdict ($ndtb dtb, $runs checker runs, $failed failed, $unreadable unreadable)"
exit "$worst"
