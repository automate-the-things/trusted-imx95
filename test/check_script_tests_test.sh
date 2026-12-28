#!/usr/bin/env bash
# Tests scripts/check-script-tests.sh's shard mode: the plan is a complete,
# disjoint partition for 1 to 8 shards (on a throwaway tree and on this
# repository's own tests), a test missing from the weight table still runs,
# the fan-in fails on a missing, failed, repeated or foreign shard trace and
# applies the threshold as the unsharded count does, and a shard creates the
# SPSDK venv once, before its first test. Everything runs on throwaway trees;
# no real test runs here.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

pass() { echo "ok   $1"; }
fail() {
	local l
	echo "FAIL $1"
	if [ -n "${2:-}" ]; then
		while IFS= read -r l; do echo "     $l"; done < <(printf '%s\n' "$2" | tail -n 15)
	fi
	fails=$((fails + 1))
}

# run <cmd>...: OUT gets stdout and stderr, RC the status.
run() {
	RC=0
	OUT=$("$@" 2>&1) || RC=$?
}

# check <name> <want: 0|1> <text>...: RC and every text in OUT.
check() {
	local name=$1 want=$2 s
	shift 2
	if [ "$want" = 0 ] && [ "$RC" != 0 ]; then fail "$name (exit $RC)" "$OUT" && return; fi
	if [ "$want" = 1 ] && [ "$RC" = 0 ]; then fail "$name (exit 0)" "$OUT" && return; fi
	for s in "$@"; do
		if [[ "$OUT" != *"$s"* ]]; then fail "$name (no '$s')" "$OUT" && return; fi
	done
	pass "$name"
}

# The throwaway tree: four project scripts (one never run), ten tests (one
# missing from the weight table, two tagged spsdk), each test logging its run.
t="$work/tree"
mkdir -p "$t/scripts" "$t/test"
cp "$ROOT/scripts/check-script-tests.sh" "$t/scripts/"
CST="$t/scripts/check-script-tests.sh"
printf '#!/bin/sh\nexit 0\n' >"$t/scripts/alpha.sh"
printf '#!/bin/sh\nexit 0\n' >"$t/scripts/beta.sh"
printf 'import sys\nsys.exit(0)\n' >"$t/scripts/gamma.py"
printf '#!/bin/sh\nexit 0\n' >"$t/scripts/never.sh"
mk_test() { # <name> <command>
	# shellcheck disable=SC2016 # $RUNLOG expands when the test runs
	printf '#!/usr/bin/env bash\nset -eu\nprintf "%%s\\n" "%s" >>"$RUNLOG"\n%s\n' "$1" "$2" >"$t/test/$1_test.sh"
}
mk_test t01 'bash scripts/alpha.sh'
mk_test t02 'sh scripts/beta.sh'
mk_test t03 'python3 scripts/gamma.py'
mk_test t04 'true'
for n in 05 06 07 08 09; do mk_test "t$n" 'true'; done
mk_test zz_new 'bash scripts/alpha.sh'
cat >"$t/test/shard-weights.txt" <<'EOF'
# throwaway weights
50 test/t01_test.sh
40 test/t02_test.sh
30 test/t03_test.sh spsdk
20 test/t04_test.sh spsdk
1 test/t05_test.sh
1 test/t06_test.sh
1 test/t07_test.sh
1 test/t08_test.sh
1 test/t09_test.sh
EOF
stub="$work/venv-stub.sh"
# shellcheck disable=SC2016 # $RUNLOG expands when the stub runs
printf '#!/bin/sh\nprintf "warm\\n" >>"$RUNLOG"\nprintf "x\\n" >>"%s/warm-count"\necho /venv\n' "$work" >"$stub"
chmod +x "$stub"
export CHECK_SCRIPT_TESTS_SPSDK_VENV="$stub" XDG_CACHE_HOME="$work/cache" RUNLOG="$work/runlog"

# partition <plan-file> <n> <test>...: every test once, in a shard 1..n.
partition() {
	local planf=$1 n=$2 s x
	shift 2
	declare -A seen=()
	while read -r s _ x; do
		case $s in '' | *[!0-9]*) echo "bad shard '$s' for $x" && return 1 ;; esac
		[ "$s" -ge 1 ] && [ "$s" -le "$n" ] || { echo "$x in shard $s of $n" && return 1; }
		[ -z "${seen[$x]:-}" ] || { echo "$x in two shards" && return 1; }
		seen[$x]=$s
	done <"$planf"
	for x in "$@"; do
		[ -n "${seen[$x]:-}" ] || { echo "$x in no shard" && return 1; }
		unset 'seen[$x]'
	done
	for x in "${!seen[@]}"; do echo "$x is not a test" && return 1; done
	return 0
}

# Every shard count 1..8 on the throwaway tree: the plan partitions the tests,
# running every shard runs each test once, and the fan-in passes.
(cd "$t" && printf '%s\n' test/*_test.sh) >"$work/mini-tests"
mapfile -t mini <"$work/mini-tests"
for n in 1 2 3 4 5 6 7 8; do
	run bash "$CST" --plan "$n"
	printf '%s\n' "$OUT" | while IFS= read -r l; do case $l in check-script-tests:*) ;; *) echo "$l" ;; esac; done >"$work/plan"
	if why=$(partition "$work/plan" "$n" "${mini[@]}"); then pass "plan $n: complete and disjoint"; else fail "plan $n: $why" "$OUT"; fi
	: >"$RUNLOG"
	logs=()
	ok=1
	for ((i = 1; i <= n; i++)); do
		bash "$CST" --shard "$i/$n" >"$work/shard-$i.log" 2>&1 || { ok=0 && fail "shard $i/$n exits 0" "$(tail -n 15 "$work/shard-$i.log")"; }
		logs+=("$work/shard-$i.log")
	done
	[ "$ok" = 1 ] || continue
	runs=$(while IFS= read -r l; do [ "$l" = warm ] || echo "$l"; done <"$RUNLOG" | sort | uniq -c | while read -r c x; do [ "$c" = 1 ] || echo "$x ran $c times"; done)
	count=$(while IFS= read -r l; do [ "$l" = warm ] || echo "$l"; done <"$RUNLOG" | sort -u | wc -l)
	if [ -z "$runs" ] && [ "$count" -eq "${#mini[@]}" ]; then pass "shards of $n: every test ran once"; else fail "shards of $n: $runs ($count of ${#mini[@]} ran)"; fi
	run bash "$CST" --fan-in 60 "$n" "${logs[@]}"
	check "fan-in of $n: all shards, 3 of 5 scripts" 0 "shards 1..$n ran all ${#mini[@]} tests once" "3 of 5 scripts tested (60%, threshold 60%)" "scripts/never.sh: no test under test/ runs it"
done

# The unlisted test lands in a shard and runs (6 shards, logs from above are 8).
run bash "$CST" --plan 6
case $OUT in *" 30 test/zz_new_test.sh"*) pass "unlisted test: planned at the default weight" ;; *) fail "unlisted test: planned at the default weight" "$OUT" ;; esac
: >"$RUNLOG"
for i in 1 2 3 4 5 6; do bash "$CST" --shard "$i/6" >"$work/six-$i.log" 2>&1 || fail "shard $i/6 exits 0"; done
if [ "$(while IFS= read -r l; do [ "$l" != zz_new ] || echo y; done <"$RUNLOG")" = y ]; then pass "unlisted test: ran once"; else fail "unlisted test: ran once" "$(cat "$RUNLOG")"; fi

# The fan-in fails closed.
run bash "$CST" --fan-in 60 6 "$work/six-1.log" "$work/six-2.log" "$work/six-3.log" "$work/six-4.log" "$work/six-5.log"
check "fan-in: a missing shard trace fails" 1 "shard 6/6: no trace"
run bash "$CST" --fan-in 60 6 "$work/six-1.log" "$work/six-2.log" "$work/six-3.log" "$work/six-4.log" "$work/six-5.log" "$work/none.log"
check "fan-in: a missing shard log fails" 1 "none.log: no shard log"
run bash "$CST" --fan-in 60 6 "$work/six-1.log" "$work/six-1.log" "$work/six-3.log" "$work/six-4.log" "$work/six-5.log" "$work/six-6.log"
check "fan-in: a repeated shard fails" 1 "shard 1/6 again"
run bash "$CST" --fan-in 60 8 "$work/six-1.log" "$work/six-2.log" "$work/six-3.log" "$work/six-4.log" "$work/six-5.log" "$work/six-6.log"
check "fan-in: a trace of another plan fails" 1 "from a 6-shard plan, not 8"
run bash "$CST" --fan-in 100 6 "$work/six-1.log" "$work/six-2.log" "$work/six-3.log" "$work/six-4.log" "$work/six-5.log" "$work/six-6.log"
check "fan-in: below the threshold fails" 1 "3 of 5 scripts tested (60%, threshold 100%)"
# A test two shards both claim, and a trace of another shard count.
for i in 1 2; do
	{
		echo "check-script-tests-shard begin $i/2"
		echo "check-script-tests-shard test test/t01_test.sh"
		echo "check-script-tests-shard end $i/2"
	} >"$work/dup-$i.log"
done
run bash "$CST" --fan-in 60 2 "$work/dup-1.log" "$work/dup-2.log"
check "fan-in: a test two shards ran fails" 1 "test/t01_test.sh ran in shards 1 and 2"
run bash "$CST" --fan-in 60 3 "$work/dup-1.log" "$work/dup-2.log"
check "fan-in: a trace of a two-shard plan fails a three-shard fan-in" 1 "from a 2-shard plan, not 3"
# Only a log's last complete block counts; a nested one printed earlier, or an
# unfinished one after it, is ignored.
{
	echo "check-script-tests-shard begin 1/1"
	echo "check-script-tests-shard test test/nested_test.sh"
	echo "check-script-tests-shard end 1/1"
	bash "$CST" --shard 1/1 2>&1
	echo "check-script-tests-shard begin 1/1"
	echo "check-script-tests-shard test test/half_test.sh"
} >"$work/nested.log"
run bash "$CST" --fan-in 60 1 "$work/nested.log"
check "fan-in: the last complete block of a log counts" 0 "shards 1..1 ran all ${#mini[@]} tests once"

# A failing test fails its shard, which prints no trace block.
mk_test t05 'exit 3'
run bash "$CST" --shard 1/1
check "shard: a failing test fails the shard" 1 "FAIL test/t05_test.sh"
case $OUT in *"check-script-tests-shard begin"*) fail "shard: a failed shard prints no trace" "$OUT" ;; *) pass "shard: a failed shard prints no trace" ;; esac
bash "$CST" --shard 1/1 >"$work/failed.log" 2>&1 || true
run bash "$CST" --fan-in 60 1 "$work/failed.log"
check "fan-in: a failed shard's log fails" 1 "failed.log: no complete trace block"
mk_test t05 'true'

# The SPSDK venv: once, before the first test, in a shard holding spsdk tests
# (t03 and t04, both in shard 1 of 1); not at all in a shard without one.
: >"$RUNLOG"
: >"$work/warm-count"
run bash "$CST" --shard 1/1
check "warm-up: the shard passes" 0 "the SPSDK venv, once before the shard's tests"
if [ "$(wc -l <"$work/warm-count")" -eq 1 ] && [ "$(head -n 1 "$RUNLOG")" = warm ]; then pass "warm-up: once, before any test"; else fail "warm-up: once, before any test" "$(cat "$RUNLOG")"; fi
bash "$CST" --plan 8 >"$work/plan8" 2>/dev/null
nospsdk=
for s in 1 2 3 4 5 6 7 8; do
	has=0
	while read -r p _ x; do
		if [ "$p" = "$s" ]; then
			case $x in test/t03_test.sh | test/t04_test.sh) has=1 ;; esac
		fi
	done <"$work/plan8"
	if [ "$has" = 0 ]; then
		nospsdk=$s
		break
	fi
done
: >"$work/warm-count"
run bash "$CST" --shard "$nospsdk/8"
if [ "$RC" = 0 ] && [ ! -s "$work/warm-count" ]; then pass "warm-up: none in a shard without spsdk tests ($nospsdk/8)"; else fail "warm-up: none in a shard without spsdk tests" "$OUT"; fi
CHECK_SCRIPT_TESTS_SPSDK_VENV=false run bash "$CST" --shard 1/1
check "warm-up: a failing venv fails the shard" 1 "the SPSDK venv (false) failed"
# A venv script that takes the lock file spsdk-venv.lock itself must get it at once.
cat >"$work/venv-lock.sh" <<'EOF'
#!/bin/sh
mkdir -p "$XDG_CACHE_HOME/trusted-imx95"
exec flock -n "$XDG_CACHE_HOME/trusted-imx95/spsdk-venv.lock" echo /venv
EOF
chmod +x "$work/venv-lock.sh"
CHECK_SCRIPT_TESTS_SPSDK_VENV="$work/venv-lock.sh" run bash "$CST" --shard 1/1
check "warm-up: the venv script runs without a lock around it" 0 "the SPSDK venv, once before the shard's tests"

# A weight's key may be a shell pattern naming one test; a pattern naming two,
# or a test weighed twice, is refused; a key naming no test is unused.
cp "$t/test/shard-weights.txt" "$work/weights.keep"
printf '%s\n' '50 test/t0?_test.sh' >"$t/test/shard-weights.txt"
run bash "$CST" --plan 2
check "weights: a pattern naming two tests is refused" 1 "'test/t0?_test.sh' names 9 tests, not one"
printf '%s\n' '50 test/t01_test.sh' '40 test/t0[1]_test.sh' >"$t/test/shard-weights.txt"
run bash "$CST" --plan 2
check "weights: a test weighed twice is refused" 1 "test/t01_test.sh is weighed twice"
printf '%s\n' '77 test/zz?new_test.sh spsdk' '5 test/gone_test.sh' >"$t/test/shard-weights.txt"
run bash "$CST" --plan 2
check "weights: a pattern naming one test weighs it, a key naming none is unused" 0 " 77 test/zz_new_test.sh"
run bash "$CST" --shard 1/1
check "weights: a pattern's spsdk tag warms the venv" 0 "the SPSDK venv, once before the shard's tests"
# A noisy tag: the noisy tests are placed first, at most one per shard. Untagged,
# t05 (1 s) would join t01 in shard 1 of 2; tagged noisy with t01, it goes to
# shard 2. Tags follow the test in any order, beside spsdk.
printf '%s\n' '50 test/t01_test.sh noisy' '40 test/t02_test.sh' '30 test/t03_test.sh spsdk' \
	'20 test/t04_test.sh' '1 test/t05_test.sh noisy spsdk' >"$t/test/shard-weights.txt"
run bash "$CST" --plan 2
check "weights: the noisy tests are planned first" 0 "1 50 test/t01_test.sh"$'\n'"2 1 test/t05_test.sh"$'\n'"2 40 test/t02_test.sh"
run bash "$CST" --shard 2/2
check "weights: a noisy test's spsdk tag still warms the venv" 0 "the SPSDK venv, once before the shard's tests" "--- test/t05_test.sh"
printf '%s\n' '50 test/t01_test.sh noisy' '40 test/t02_test.sh noisy' '30 test/t03_test.sh noisy' >"$t/test/shard-weights.txt"
run bash "$CST" --plan 2
check "weights: more noisy tests than shards spread over the shards" 0 "1 50 test/t01_test.sh"$'\n'"2 40 test/t02_test.sh"$'\n'"2 30 test/t03_test.sh"
# The spsdk tests spread by their own seconds: by load alone t03 (30 s) would
# join t02 in shard 2 (40 s against 50); it goes to shard 1, which holds no
# SPSDK seconds, and the untagged tests (the unlisted ones at the default
# weight) level the totals after it.
printf '%s\n' '50 test/t01_test.sh' '40 test/t02_test.sh spsdk' '30 test/t03_test.sh spsdk' \
	'20 test/t04_test.sh' '1 test/t05_test.sh' >"$t/test/shard-weights.txt"
run bash "$CST" --plan 2
check "weights: the spsdk tests spread by their SPSDK seconds" 0 "1 50 test/t01_test.sh"$'\n'"2 40 test/t02_test.sh"$'\n'"1 30 test/t03_test.sh" \
	"shard 1/2: 141 s planned, 30 s of them SPSDK" "shard 2/2: 150 s planned, 40 s of them SPSDK"
cp "$work/weights.keep" "$t/test/shard-weights.txt"

# Selectors.
for bad in 0/6 7/6 1/0 x/6 1/6/2 6; do
	run bash "$CST" --shard "$bad"
	check "shard: '$bad' is refused" 1 "a shard is <i>/<N>"
done
run bash "$CST" --plan 0
check "plan: 0 shards is refused" 1 "--plan takes a shard count"

# Unsharded: the count as before, every test, no trace block.
run bash "$CST" 60
check "unsharded: every test and the count" 0 "--- test/t01_test.sh" "--- test/zz_new_test.sh" "3 of 5 scripts tested (60%, threshold 60%)"
case $OUT in *check-script-tests-shard*) fail "unsharded: no trace block" "$OUT" ;; *) pass "unsharded: no trace block" ;; esac

# A test that runs a file outside the counted set: it adds nothing to the count.
mkdir -p "$t/scripts/sub"
printf '#!/bin/sh\nexit 0\n' >"$t/scripts/sub/other.sh"
cp "$t/scripts/sub/other.sh" "$t/scripts/tool-pins.sh"
mk_test t04 'bash scripts/sub/other.sh; bash scripts/tool-pins.sh'
run bash "$CST" --report
check "report: a file that is not counted adds nothing" 0 "tested    scripts/alpha.sh" "untested  scripts/never.sh" "3 of 5 scripts tested (60%)"

# This repository's own tests and weight table: a partition for 1 to 8 shards,
# and the 7-shard plan's (CI's Unit tests matrix) longest shard load at most
# 20 % above its shortest, with at most one noisy test in each shard and the
# SPSDK seconds spread.
(cd "$ROOT" && printf '%s\n' test/*_test.sh) >"$work/repo-tests"
mapfile -t repo <"$work/repo-tests"
for n in 1 2 3 4 5 6 7 8; do
	bash "$ROOT/scripts/check-script-tests.sh" --plan "$n" >"$work/repo-plan" 2>"$work/repo-load"
	if why=$(partition "$work/repo-plan" "$n" "${repo[@]}"); then pass "repository plan $n: complete and disjoint"; else fail "repository plan $n: $why"; fi
done
# Every key of the repository's table names exactly one of its tests.
stale=
while read -r w key _; do
	case $w in '' | '#'*) continue ;; esac
	n=0
	for x in "${repo[@]}"; do
		# shellcheck disable=SC2053 # $key is a pattern on purpose
		if [[ $x == $key ]]; then n=$((n + 1)); fi
	done
	[ "$n" = 1 ] || stale="$stale $key ($n)"
done <"$ROOT/test/shard-weights.txt"
if [ -z "$stale" ]; then pass "repository weights: every key names one test"; else fail "repository weights: keys not naming one test:$stale"; fi
bash "$ROOT/scripts/check-script-tests.sh" --plan 7 >"$work/repo-plan" 2>"$work/repo-load"
# The 7-shard plan puts at most one noisy test (its time follows the runner's
# speed, #767) in each shard, and the table tags at least one.
declare -A noisy=() per=()
while read -r w key tags; do
	case $w in '' | '#'*) continue ;; esac
	case " $tags " in *" noisy "*) ;; *) continue ;; esac
	for x in "${repo[@]}"; do
		# shellcheck disable=SC2053 # $key is a pattern on purpose
		if [[ $x == $key ]]; then noisy[$x]=1; fi
	done
done <"$ROOT/test/shard-weights.txt"
twice=
while read -r s _ x; do
	[ -n "${noisy[$x]:-}" ] || continue
	per[$s]=$((${per[$s]:-0} + 1))
	[ "${per[$s]}" -le 1 ] || twice="$twice $s"
done <"$work/repo-plan"
if [ "${#noisy[@]}" -gt 0 ] && [ -z "$twice" ]; then
	pass "repository plan 7: ${#noisy[@]} noisy tests, at most one in each shard"
else
	fail "repository plan 7: noisy tests ${#noisy[@]}, shards holding two or more:${twice:- none}" "$(cat "$work/repo-plan")"
fi
longest=0 shortest=
while read -r _ _ _ secs _; do
	if [ "$secs" -gt "$longest" ]; then longest=$secs; fi
	if [ -z "$shortest" ] || [ "$secs" -lt "$shortest" ]; then shortest=$secs; fi
done <"$work/repo-load"
shortest=${shortest:-0}
if [ "$longest" -gt 0 ] && [ "$shortest" -gt 0 ] && [ $((longest * 100)) -le $((shortest * 120)) ]; then
	pass "repository plan 7: longest shard ${longest} s within 20 % of shortest ${shortest} s"
else
	fail "repository plan 7: longest shard ${longest} s more than 20 % above shortest ${shortest} s" "$(cat "$work/repo-load")"
fi
# The 7-shard plan spreads the SPSDK seconds (the runner's speed scales them
# most, #767): a shard holding two or more spsdk tests carries at most 120 % of
# the even share, and the most a shard carries is the longest spsdk test, which
# no plan can split. The plan's own SPSDK seconds per shard (stderr) agree.
declare -A spsdk=() sp_s=() sp_c=()
while read -r w key tags; do
	case $w in '' | '#'*) continue ;; esac
	case " $tags " in *" spsdk "*) ;; *) continue ;; esac
	for x in "${repo[@]}"; do
		# shellcheck disable=SC2053 # $key is a pattern on purpose
		if [[ $x == $key ]]; then spsdk[$x]=$w; fi
	done
done <"$ROOT/test/shard-weights.txt"
sp_total=0 sp_top=0
while read -r s w x; do
	[ -n "${spsdk[$x]:-}" ] || continue
	sp_s[$s]=$((${sp_s[$s]:-0} + w)) sp_c[$s]=$((${sp_c[$s]:-0} + 1))
	sp_total=$((sp_total + w))
	if [ "$w" -gt "$sp_top" ]; then sp_top=$w; fi
done <"$work/repo-plan"
stacked='' sp_max=0 sp_min='' sp_said=''
for ((s = 1; s <= 7; s++)); do
	v=${sp_s[$s]:-0}
	if [ "${sp_c[$s]:-0}" -ge 2 ] && [ $((v * 700)) -gt $((sp_total * 120)) ]; then stacked="$stacked $s ($v s)"; fi
	if [ "$v" -gt "$sp_max" ]; then sp_max=$v; fi
	if [ -z "$sp_min" ] || [ "$v" -lt "$sp_min" ]; then sp_min=$v; fi
	case $(cat "$work/repo-load") in *"shard $s/7: "*" s planned, $v s of them SPSDK"*) ;; *) sp_said="$sp_said $s" ;; esac
done
if [ "$sp_total" -gt 0 ] && [ -z "$stacked" ] && [ -z "$sp_said" ]; then
	pass "repository plan 7: SPSDK ${sp_min}-${sp_max} s per shard, none stacked above 120 % of the $((sp_total / 7)) s share"
else
	fail "repository plan 7: SPSDK ${sp_total} s, stacked above 120 % of the share:${stacked:- none}; stderr wrong for shards:${sp_said:- none}" "$(cat "$work/repo-load")"
fi
if [ "$sp_max" -gt 0 ] && [ "$sp_max" = "$sp_top" ]; then
	pass "repository plan 7: the most SPSDK seconds in a shard, ${sp_max} s, is the longest spsdk test"
else
	fail "repository plan 7: a shard carries ${sp_max} s of SPSDK, above the longest spsdk test (${sp_top} s)" "$(cat "$work/repo-load")"
fi
# The best spread whole tests allow: while the longest spsdk test left is longer
# than the even share of the SPSDK seconds left, it fills a shard holding no
# other spsdk test (no placement can bring that shard nearer the share); the
# shards left after them each carry within 20 % of their mean.
declare -A sp_at=() sp_alone=()
while read -r s w x; do
	if [ -n "${spsdk[$x]:-}" ]; then sp_at[$x]=$s; fi
done <"$work/repo-plan"
mapfile -t sp_desc < <(for x in "${!spsdk[@]}"; do printf '%s %s\n' "${spsdk[$x]}" "$x"; done | sort -rn)
sp_left=$sp_total sp_k=7 sp_why='' sp_band=''
for line in "${sp_desc[@]}"; do
	w=${line%% *} x=${line#* }
	[ $((w * sp_k)) -gt "$sp_left" ] || break
	s=${sp_at[$x]:-0}
	if [ "${sp_c[$s]:-0}" != 1 ]; then sp_why="$sp_why $x (${w} s) not alone in shard $s;"; fi
	sp_alone[$s]=1
	sp_left=$((sp_left - w)) sp_k=$((sp_k - 1))
done
for ((s = 1; s <= 7; s++)); do
	[ -z "${sp_alone[$s]:-}" ] || continue
	v=${sp_s[$s]:-0}
	sp_band="$sp_band $v"
	if [ $((v * sp_k * 100)) -lt $((sp_left * 80)) ] || [ $((v * sp_k * 100)) -gt $((sp_left * 120)) ]; then
		sp_why="$sp_why shard $s (${v} s) not within 20 % of the mean ${sp_left} s / ${sp_k};"
	fi
done
if [ "$sp_k" -gt 0 ] && [ -z "$sp_why" ]; then
	pass "repository plan 7: $((7 - sp_k)) longest spsdk tests alone, the other $sp_k shards' SPSDK seconds ($sp_band ) within 20 % of their $((sp_left / sp_k)) s mean"
else
	fail "repository plan 7: SPSDK seconds not spread as whole tests allow:${sp_why:- every shard holds a lone spsdk test}" "$(cat "$work/repo-plan")"
fi

if [ "$fails" -ne 0 ]; then
	echo "check_script_tests_test: $fails failed"
	exit 1
fi
echo "check_script_tests_test: OK"
