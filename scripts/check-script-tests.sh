#!/usr/bin/env bash
# check-script-tests.sh <threshold-percent>: share of project scripts the test/*_test.sh suite executes, recorded by interpreter shims; below the threshold it fails naming each untested script.
#
#   check-script-tests.sh --report
#       runs the suite and prints each script as tested or untested, with no
#       threshold (make coverage-report); a failing test still fails it.
#
# Sharded, for a CI matrix (make coverage-shard, make coverage-fan-in):
#   check-script-tests.sh --plan <N>
#       prints the N-shard plan, one `<shard> <weight> <test>` line per test,
#       and each shard's planned seconds and SPSDK seconds on stderr.
#   check-script-tests.sh --shard <i>/<N>
#       runs shard i of N and, when every test passed, prints its trace block
#       last: the tests it ran and the project scripts they executed.
#   check-script-tests.sh --fan-in <threshold-percent> <N> <shard-log>...
#       reads the last trace block of each shard log, fails unless shards 1..N
#       are all there and together ran every test/*_test.sh exactly once, and
#       applies the threshold to the union.
# The plan is longest-first bin packing over the weights in
# test/shard-weights.txt (`<seconds> <test> [spsdk] [noisy]`); a test missing
# from the file weighs DEFAULT_WEIGHT, so a new test always lands in some shard.
# A shard holding an `spsdk` test creates or checks the SPSDK venv once, under a
# lock, before its first test. The `noisy` tests are placed first, at most one
# per shard while there are no more of them than shards; each `spsdk` test goes
# to the shard holding the fewest SPSDK seconds, the others level the totals.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$root"

# Handbook template companions (software/templates/github-actions).
companions=" in-toolchain-image.sh ci-image-cache.sh trim-ci-caches.sh apk-index-sum.sh reap-stale-ci-stacks.sh ci-budget.py "
weights=test/shard-weights.txt
DEFAULT_WEIGHT=30
mark=check-script-tests-shard

die() {
	echo "check-script-tests: $*" >&2
	exit 1
}

# posint <value>: a whole number above zero, no sign, no leading zero.
posint() {
	case $1 in '' | *[!0-9]* | 0*) return 1 ;; esac
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trace="$work/trace"
: >"$trace"

make_shims() {
	local interp real
	mkdir "$work/shims"
	for interp in bash sh python3; do
		real=$(command -v "$interp") || die "$interp is not on PATH"
		cat >"$work/shims/$interp" <<EOF
#!/bin/sh
# Records the script operand, then runs the real $interp.
for a in "\$@"; do
	case "\$a" in
	-c | -n) break ;;
	-*) ;;
	*) [ -f "\$a" ] && printf '%s\n' "\$a" >>'$trace'; break ;;
	esac
done
exec '$real' "\$@"
EOF
		chmod +x "$work/shims/$interp"
	done
}

list_tests() {
	tests=(test/*_test.sh)
	[ -f "${tests[0]}" ] || die "no test/*_test.sh found"
}

# run_tests <test>...: each test's output is printed as `make test` prints it;
# returns 1 when one failed.
run_tests() {
	local t fail=0
	for t in "$@"; do
		echo "--- $t"
		PATH="$work/shims:$PATH" bash "$t" 2>&1 || {
			echo "FAIL $t"
			echo "check-script-tests: $t failed" >&2
			fail=1
		}
	done
	return "$fail"
}

# candidates: every project script the count covers, one path per line.
candidates() {
	local f base
	for f in scripts/*.sh scripts/*.py; do
		[ -f "$f" ] || continue
		base=${f##*/}
		case "$companions" in *" $base "*) continue ;; esac
		[ "$base" = tool-pins.sh ] && continue # data, sourced by the others
		[ "$base" = platform-image-effective.sh ] && continue # sourced by platform-image-parse.sh and -build.sh
		[ "$base" = platform-image-layers.sh ] && continue # sourced by platform-image-parse.sh and -build.sh
		printf '%s\n' "$f"
	done
}

# covered_from_trace: the candidates the shim trace shows executed.
covered_from_trace() {
	local f base p
	while IFS= read -r f; do
		base=${f##*/}
		while IFS= read -r p; do
			case "$p" in scripts/"$base" | */scripts/"$base") printf '%s\n' "$f" && break ;; esac
		done <"$trace"
	done < <(candidates)
}

# report <threshold> <covered-list>: the count and the threshold.
report() {
	local threshold=$1 list=$2 total=0 covered=0 f c hit pct
	while IFS= read -r f; do
		total=$((total + 1))
		hit=0
		while IFS= read -r c; do
			if [ "$c" = "$f" ]; then
				hit=1
				break
			fi
		done <"$list"
		if [ "$hit" = 1 ]; then
			covered=$((covered + 1))
		else
			echo "check-script-tests: $f: no test under test/ runs it"
		fi
	done < <(candidates)
	if [ "$total" -eq 0 ]; then
		echo "check-script-tests: no project script found under scripts/" >&2
		exit 1
	fi
	pct=$((covered * 100 / total))
	echo "check-script-tests: $covered of $total scripts tested ($pct%, threshold $threshold%)"
	[ "$pct" -ge "$threshold" ]
}

# mode_report: the suite once, then every candidate script with its state.
mode_report() {
	local f total=0
	local -A covered=()
	list_tests
	make_shims
	run_tests "${tests[@]}" || exit 1
	while IFS= read -r f; do covered[$f]=1; done < <(covered_from_trace)
	while IFS= read -r f; do
		total=$((total + 1))
		if [ -n "${covered[$f]:-}" ]; then
			echo "tested    $f"
		else
			echo "untested  $f"
		fi
	done < <(candidates)
	[ "$total" -gt 0 ] || die "no project script found under scripts/"
	echo "check-script-tests: ${#covered[@]} of $total scripts tested ($((${#covered[@]} * 100 / total))%)"
}

# load_weights: W[test]=seconds, S[test]=1 for a test tagged spsdk and
# N[test]=1 for one tagged noisy (the tags follow the test, in any order). A line's
# key is a test's path or a shell pattern naming exactly one test of test/ (a
# pattern lets the table name a test whose path other checks read as a
# command); a key naming no test is unused, one naming two or more, or a test
# weighed twice, fails.
load_weights() {
	declare -gA W=() S=() N=()
	local w t tags tag x m n
	[ -f "$weights" ] || return 0
	while read -r w t tags || [ -n "${w:-}" ]; do
		case $w in '' | '#'*) continue ;; esac
		case $w in *[!0-9]*) die "$weights: weight '$w' is not a whole number of seconds" ;; esac
		[ -n "$t" ] || die "$weights: weight $w names no test"
		n=0 m=
		for x in "${tests[@]}"; do
			# shellcheck disable=SC2053 # $t is a pattern on purpose
			if [[ $x == $t ]]; then
				n=$((n + 1))
				m=$x
			fi
		done
		[ "$n" -le 1 ] || die "$weights: '$t' names $n tests, not one"
		[ "$n" = 1 ] || continue
		[ -z "${W[$m]:-}" ] || die "$weights: $m is weighed twice"
		W[$m]=$w
		read -r -a tag <<<"$tags"
		for x in "${tag[@]}"; do
			case $x in spsdk) S[$m]=1 ;; noisy) N[$m]=1 ;; esac
		done
	done <"$weights"
}

# plan <N>: the tests tagged noisy first, then the rest; each group longest
# first, equal weights keeping the test list's order. A noisy test goes to a
# shard holding the fewest noisy tests, so with N or fewer of them no shard
# holds two: their run time follows the runner's speed, and two in one shard
# add their swings (#767). An spsdk test goes to the shard holding the fewest
# SPSDK seconds: the runner's speed scales those more than any other test's
# (0.60 to 1.17 of their weights over one CI run's 7 shards, #767), so SPSDK
# seconds stacked in one shard swing its time. Any other test goes to the least
# loaded shard, which levels the totals. Ties go to the least loaded shard,
# then the lowest number. Sets P_SHARD, P_LOAD, P_SPSDK (each shard's SPSDK
# seconds), and P_ORDER/P_WTS (the tests in placing order and their weights).
plan() {
	local n=$1 i j k best kw kt m pass noisy spsdk
	load_weights
	P_ORDER=() P_WTS=()
	for kt in "${tests[@]}"; do
		P_ORDER+=("$kt")
		P_WTS+=("${W[$kt]:-$DEFAULT_WEIGHT}")
	done
	m=${#P_ORDER[@]}
	for ((i = 1; i < m; i++)); do
		kw=${P_WTS[i]} kt=${P_ORDER[i]} j=$((i - 1))
		while ((j >= 0 && P_WTS[j] < kw)); do
			P_WTS[j + 1]=${P_WTS[j]} P_ORDER[j + 1]=${P_ORDER[j]}
			j=$((j - 1))
		done
		P_WTS[j + 1]=$kw P_ORDER[j + 1]=$kt
	done
	declare -gA P_SHARD=()
	P_LOAD=() P_NOISY=() P_SPSDK=()
	for ((k = 1; k <= n; k++)); do P_LOAD[k]=0 P_NOISY[k]=0 P_SPSDK[k]=0; done
	local -a order=() wts=()
	for pass in 1 0; do
		for ((i = 0; i < m; i++)); do
			kt=${P_ORDER[i]}
			noisy=0 spsdk=0
			if [ -n "${N[$kt]:-}" ]; then noisy=1; fi
			if [ -n "${S[$kt]:-}" ]; then spsdk=1; fi
			[ "$noisy" = "$pass" ] || continue
			best=1
			for ((k = 2; k <= n; k++)); do
				if ((noisy == 1 && P_NOISY[k] != P_NOISY[best])); then
					if ((P_NOISY[k] < P_NOISY[best])); then best=$k; fi
				elif ((spsdk == 1 && P_SPSDK[k] != P_SPSDK[best])); then
					if ((P_SPSDK[k] < P_SPSDK[best])); then best=$k; fi
				elif ((P_LOAD[k] < P_LOAD[best])); then
					best=$k
				fi
			done
			P_SHARD[$kt]=$best
			P_LOAD[best]=$((P_LOAD[best] + P_WTS[i]))
			P_NOISY[best]=$((P_NOISY[best] + noisy))
			P_SPSDK[best]=$((P_SPSDK[best] + spsdk * P_WTS[i]))
			order+=("$kt")
			wts+=("${P_WTS[i]}")
		done
	done
	P_ORDER=("${order[@]}") P_WTS=("${wts[@]}")
}

# spsdk_warmup: create or check the SPSDK venv once, before any test, under a
# lock, so shards started together on one host never build it twice.
spsdk_warmup() {
	local cmd=${CHECK_SCRIPT_TESTS_SPSDK_VENV:-scripts/ahab/spsdk-venv.sh} lock
	lock="${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/spsdk-venv.lock"
	mkdir -p "${lock%/*}"
	echo "check-script-tests: the SPSDK venv, once before the shard's tests"
	if command -v flock >/dev/null 2>&1; then
		flock "$lock" "$cmd" >/dev/null || die "the SPSDK venv ($cmd) failed"
	else
		"$cmd" >/dev/null || die "the SPSDK venv ($cmd) failed"
	fi
}

# shard_spec <i/N>: sets si and sn, or fails naming the value.
shard_spec() {
	case $1 in */*/*) die "a shard is <i>/<N>, not '$1'" ;; */*) ;; *) die "a shard is <i>/<N>, not '$1'" ;; esac
	si=${1%/*} sn=${1#*/}
	posint "$si" && posint "$sn" && [ "$si" -le "$sn" ] || die "a shard is <i>/<N> with 1 <= i <= N, not '$1'"
}

mode_plan() {
	local n=${1:-} i
	posint "$n" || die "--plan takes a shard count, not '$n'"
	list_tests
	plan "$n"
	for ((i = 0; i < ${#P_ORDER[@]}; i++)); do
		echo "${P_SHARD[${P_ORDER[i]}]} ${P_WTS[i]} ${P_ORDER[i]}"
	done
	for ((i = 1; i <= n; i++)); do
		echo "check-script-tests: shard $i/$n: ${P_LOAD[i]} s planned, ${P_SPSDK[i]} s of them SPSDK" >&2
	done
}

mode_shard() {
	local t f warm=0 mine=()
	shard_spec "${1:-}"
	list_tests
	plan "$sn"
	for t in "${tests[@]}"; do
		if [ "${P_SHARD[$t]}" = "$si" ]; then
			mine+=("$t")
			if [ -n "${S[$t]:-}" ]; then warm=1; fi
		fi
	done
	echo "check-script-tests: shard $si/$sn runs ${#mine[@]} of ${#tests[@]} tests (${P_LOAD[si]} s planned)"
	if [ "$warm" = 1 ]; then spsdk_warmup; fi
	make_shims
	if [ "${#mine[@]}" -gt 0 ]; then
		run_tests "${mine[@]}" || exit 1
	fi
	covered_from_trace >"$work/covered"
	echo "$mark begin $si/$sn"
	for t in "${mine[@]}"; do echo "$mark test $t"; done
	while IFS= read -r f; do echo "$mark covered $f"; done <"$work/covered"
	echo "$mark end $si/$sn"
}

# read_block <log>: the log's last complete trace block into B_SPEC, B_TESTS
# and B_COVERED. An earlier block (a test of this script prints its own) and
# an unfinished one are ignored.
read_block() {
	local log=$1 line cur='' tests_now=() cov_now=()
	B_SPEC='' B_TESTS=() B_COVERED=()
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%$'\r'}
		case $line in
		"$mark begin "*)
			cur=${line#"$mark begin "} tests_now=() cov_now=()
			;;
		"$mark test "*) tests_now+=("${line#"$mark test "}") ;;
		"$mark covered "*) cov_now+=("${line#"$mark covered "}") ;;
		"$mark end "*)
			if [ -n "$cur" ] && [ "${line#"$mark end "}" = "$cur" ]; then
				B_SPEC=$cur B_TESTS=("${tests_now[@]}") B_COVERED=("${cov_now[@]}")
			fi
			cur=''
			;;
		esac
	done <"$log"
}

mode_fan_in() {
	local threshold=${1:-} n=${2:-} log t c i
	posint "$threshold" || [ "$threshold" = 0 ] || die "--fan-in takes a threshold percent, not '$threshold'"
	posint "$n" || die "--fan-in takes a shard count, not '$n'"
	shift 2
	[ "$#" -gt 0 ] || die "--fan-in takes the shard logs"
	list_tests
	declare -A from=() ran=()
	: >"$work/covered"
	for log in "$@"; do
		[ -f "$log" ] || die "$log: no shard log (a shard failed, was skipped or its trace is missing)"
		read_block "$log"
		[ -n "$B_SPEC" ] || die "$log: no complete trace block (the shard failed or stopped)"
		shard_spec "$B_SPEC"
		[ "$sn" = "$n" ] || die "$log: shard $B_SPEC is from a $sn-shard plan, not $n"
		[ -z "${from[$si]:-}" ] || die "$log: shard $si/$n again (also in ${from[$si]})"
		from[$si]=$log
		for t in "${B_TESTS[@]}"; do
			[ -z "${ran[$t]:-}" ] || die "$t ran in shards ${ran[$t]} and $si"
			ran[$t]=$si
		done
		for c in "${B_COVERED[@]}"; do printf '%s\n' "$c" >>"$work/covered"; done
	done
	for ((i = 1; i <= n; i++)); do
		[ -n "${from[$i]:-}" ] || die "shard $i/$n: no trace (the shard failed, was skipped or its trace is missing)"
	done
	for t in "${tests[@]}"; do
		[ -n "${ran[$t]:-}" ] || die "$t ran in no shard"
		unset 'ran[$t]'
	done
	for t in "${!ran[@]}"; do die "shard ${ran[$t]} ran $t, which is not a test/*_test.sh here"; done
	echo "check-script-tests: shards 1..$n ran all ${#tests[@]} tests once"
	report "$threshold" "$work/covered"
}

case ${1:-} in
--report) mode_report ;;
--plan) mode_plan "${2:-}" ;;
--shard) mode_shard "${2:-}" ;;
--fan-in)
	shift
	mode_fan_in "$@"
	;;
*)
	threshold=${1:?usage: check-script-tests.sh <threshold-percent> | --plan <N> | --shard <i>/<N> | --fan-in <threshold-percent> <N> <shard-log>...}
	list_tests
	make_shims
	# `make coverage`'s only run of the suite: each test's output is printed as
	# `make test` prints it, and a failing test fails the count.
	run_tests "${tests[@]}" || exit 1
	covered_from_trace >"$work/covered"
	report "$threshold" "$work/covered"
	;;
esac
