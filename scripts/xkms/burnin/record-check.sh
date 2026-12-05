#!/usr/bin/env bash
# Checks a burn-in run record (suite.sh's suite-record.txt) before it is taken
# as proof of a board run: the whole destructive suite passed, the soak ran
# for the hours asked, the board ran the commit the build manifest names, and
# the record names no address, host or key material.
set -u

usage() {
	cat <<'EOF'
usage: record-check.sh [--soak-hours <n>] <suite-record.txt> [<manifest.txt>]

Passes only when the record
  - is whole: it has its start:, end: and verdict: lines, one of each
  - has verdict: PASS
  - has a passing line "<s>: exit 0; SUMMARY <s>: PASS ..." for every script
    of the suite's order, in that order (functional concurrency durability
    restart-load soak diskfull powerloss): diskfull and powerloss are the
    destructive run and must have run, not "not run"
  - spans at least --soak-hours hours (default 1, suite.sh's own default)
    from start: to end:
  - names a 40-hex go-xkms-commit:, equal to the manifest's go-xkms-commit
    line when a manifest (xkmsd-build.sh's) is given
  - holds no IPv4 or IPv6 address, no user@host or dotted host name, no PEM
    header and no long hex or base64 run (the commit aside)
--dry-run prints the checks it would make and reads no file.
One line per check, then "SUMMARY record-check: PASS|FAIL".
Exit 0 on PASS, 1 when a check fails, 2 on a usage error.
EOF
}
uerr() {
	echo "record-check: $*" >&2
	usage >&2
	exit 2
}

soak_hours=1
dry=0
args=()
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--dry-run) dry=1; shift ;;
	# the burn-in scripts' client options, taken so the family plans alike;
	# the checker reads files on the host and never runs a client
	--ctl | --ctl-args)
		[ $# -ge 2 ] || uerr "$1 needs a value"
		shift 2
		;;
	--soak-hours)
		[ $# -ge 2 ] || uerr "--soak-hours needs a value"
		soak_hours=$2
		shift 2
		;;
	--) shift; args+=("$@"); break ;;
	-*) uerr "unknown option $1" ;;
	*) args+=("$1"); shift ;;
	esac
done
case $soak_hours in '' | *[!0-9]*) uerr "--soak-hours takes whole hours, got '$soak_hours'" ;; esac
[ "${#args[@]}" -ge 1 ] && [ "${#args[@]}" -le 2 ] || uerr "one record and at most one manifest expected"
record=${args[0]}
manifest=${args[1]:-}
if [ "$dry" = 1 ]; then
	echo "plan: check the record $record: whole, verdict PASS, every script of the suite passed, diskfull and powerloss included"
	echo "plan: the record's start-to-end span is at least ${soak_hours}h"
	if [ -n "$manifest" ]; then
		echo "plan: its go-xkms-commit is 40-hex and equals the go-xkms-commit of $manifest"
	else
		echo "plan: its go-xkms-commit is 40-hex (no manifest given)"
	fi
	echo "plan: no line holds an address, a host name or key material"
	exit 0
fi
[ -f "$record" ] && [ -r "$record" ] || uerr "cannot read the record $record"
[ -z "$manifest" ] || { [ -f "$manifest" ] && [ -r "$manifest" ]; } || uerr "cannot read the manifest $manifest"

# the suite's order: suite.sh's steps, the destructive two last.
# test/xkms_burnin_record_test.sh fails when this and suite.sh disagree.
order=(functional concurrency durability restart-load soak diskfull powerloss)
echo "record-check: suite order ${order[*]}"

FAILED=0
pass() { echo "PASS $1"; }
fail() {
	echo "FAIL $1"
	FAILED=$((FAILED + 1))
}

lines=()
while IFS= read -r l || [ -n "$l" ]; do lines+=("$l"); done <"$record"

# --- whole: one start:, end: and verdict: line ---------------------------
start="" end="" verdict="" commit=""
nstart=0 nend=0 nverdict=0 ncommit=0
for l in "${lines[@]}"; do
	case $l in
	"start: "*) start=${l#start: }; nstart=$((nstart + 1)) ;;
	"end: "*) end=${l#end: }; nend=$((nend + 1)) ;;
	"verdict: "*) verdict=${l#verdict: }; nverdict=$((nverdict + 1)) ;;
	"go-xkms-commit: "*) commit=${l#go-xkms-commit: }; ncommit=$((ncommit + 1)) ;;
	esac
done
whole=1
for k in start end verdict; do
	eval "n=\$n$k"
	if [ "$n" = 0 ]; then
		if [ "$k" = start ]; then
			fail "the record has no start: line: it is not a suite record"
		else
			fail "the record is truncated: no $k: line"
		fi
		whole=0
	elif [ "$n" -gt 1 ]; then
		fail "the record has $n $k: lines: one expected"
		whole=0
	fi
done
[ "$whole" = 0 ] || pass "the record is whole (start:, end:, verdict:)"

# --- the verdict ------------------------------------------------------------
if [ "$verdict" = PASS ]; then
	pass "verdict: PASS"
else
	fail "the verdict is '${verdict:-none}', not PASS"
fi

# --- every script of the order passed, in order -----------------------------
last=-1
inorder=1
for s in "${order[@]}"; do
	found="" at=-1 i=0 other=""
	for l in "${lines[@]}"; do
		case $l in
		"$s: exit 0; SUMMARY $s: PASS "*) [ -n "$found" ] || { found=$l; at=$i; } ;;
		"$s: "*) [ -n "$other" ] || other=$l ;;
		esac
		i=$((i + 1))
	done
	if [ -n "$found" ] && [ -z "$other" ]; then
		pass "$s passed"
		if [ "$at" -lt "$last" ]; then inorder=0; fi
		last=$at
	elif [ -n "$found" ]; then
		fail "$s: a second line contradicts its pass: $other"
	elif [ -n "$other" ]; then
		fail "$s did not pass: $other"
	else
		fail "$s has no line in the record"
	fi
done
if [ "$inorder" = 1 ]; then
	pass "the scripts ran in the suite's order"
else
	fail "the scripts' lines are not in the suite's order"
fi
dpass=1
for s in diskfull powerloss; do
	ok=0
	for l in "${lines[@]}"; do
		case $l in "$s: exit 0; SUMMARY $s: PASS "*) ok=1 ;; esac
	done
	[ "$ok" = 1 ] || dpass=0
done
if [ "$dpass" = 1 ]; then
	pass "the destructive run: diskfull and powerloss passed"
else
	fail "the destructive run is missing: diskfull and powerloss must both pass (suite.sh --destructive)"
fi

# --- the soak length: end - start >= the hours asked --------------------------
# epoch seconds of a UTC stamp YYYY-MM-DDTHH:MM:SSZ, in shell arithmetic
# (days from the civil date; BusyBox date -d does not read every ISO form)
stamp_re='^([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2}):([0-9]{2})Z$'
epoch() {
	[[ $1 =~ $stamp_re ]] || return 1
	local y=$((10#${BASH_REMATCH[1]})) m=$((10#${BASH_REMATCH[2]})) d=$((10#${BASH_REMATCH[3]}))
	local hh=$((10#${BASH_REMATCH[4]})) mm=$((10#${BASH_REMATCH[5]})) ss=$((10#${BASH_REMATCH[6]}))
	[ "$m" -ge 1 ] && [ "$m" -le 12 ] && [ "$d" -ge 1 ] && [ "$d" -le 31 ] || return 1
	[ "$hh" -le 23 ] && [ "$mm" -le 59 ] && [ "$ss" -le 60 ] || return 1
	[ "$m" -gt 2 ] || y=$((y - 1))
	local era=$((y / 400))
	local yoe=$((y - era * 400))
	local doy=$(((153 * ((m + 9) % 12) + 2) / 5 + d - 1))
	local doe=$((yoe * 365 + yoe / 4 - yoe / 100 + doy))
	echo $(((era * 146097 + doe - 719468) * 86400 + hh * 3600 + mm * 60 + ss))
}
if t0=$(epoch "$start") && t1=$(epoch "$end"); then
	span=$((t1 - t0))
	want=$((soak_hours * 3600))
	if [ "$span" -ge "$want" ]; then
		pass "the run spans ${span}s, at least the soak of ${soak_hours}h"
	else
		fail "the run spans ${span}s, shorter than the soak of ${soak_hours}h asked (${want}s)"
	fi
else
	fail "the soak length cannot be read: start '${start}' and end '${end}' must be UTC stamps YYYY-MM-DDTHH:MM:SSZ"
fi

# --- the go-xkms commit -----------------------------------------------------
hex40_re='^[0-9a-f]{40}$'
if [ "$ncommit" != 1 ]; then
	fail "the record has $ncommit go-xkms-commit: lines: one expected"
elif ! [[ $commit =~ $hex40_re ]]; then
	fail "go-xkms-commit '$commit' is not a 40-hex commit"
else
	pass "go-xkms-commit is a 40-hex commit"
fi
if [ -n "$manifest" ]; then
	mcommit="" mn=0
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "go-xkms-commit: "*) mcommit=${l#go-xkms-commit: }; mn=$((mn + 1)) ;; esac
	done <"$manifest"
	if [ "$mn" != 1 ]; then
		fail "the manifest has $mn go-xkms-commit: lines: one expected"
	elif [ "$mcommit" = "$commit" ]; then
		pass "go-xkms-commit equals the manifest's"
	else
		fail "go-xkms-commit '$commit' differs from the manifest's '$mcommit'"
	fi
fi

# --- no address, host or key material ---------------------------------------
v4_re='(^|[^0-9.])[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}($|[^0-9.])'
v6c_re='[0-9A-Fa-f]{0,4}::[0-9A-Fa-f]{0,4}'
v6f_re='[0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){7}'
user_re='[A-Za-z0-9._-]+@[A-Za-z0-9-]+'
# a dotted name ending in a label of letters: board.example, a.lan; a version
# such as go1.22.3 ends in digits and is not one
host_re='(^|[^A-Za-z0-9.-])[A-Za-z0-9-]*[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}($|[^A-Za-z0-9.-])'
pem_re='-----BEGIN|-----END'
hexrun_re='[0-9A-Fa-f]{32,}'
b64run_re='[A-Za-z0-9+/]{40,}'
clean=1
n=0
for l in "${lines[@]}"; do
	n=$((n + 1))
	# the commit, where the record names it, is not key material
	t=$l
	if [ -n "$commit" ] && [[ $commit =~ $hex40_re ]]; then t=${t//"$commit"/}; fi
	why=""
	if [[ $t =~ $pem_re ]]; then
		why="a PEM header"
	elif [[ $t =~ $v4_re ]]; then
		why="an IPv4 address"
	elif [[ $t =~ $v6f_re ]] || [[ $t =~ $v6c_re ]]; then
		why="an IPv6 address"
	elif [[ $t =~ $user_re ]]; then
		why="a user@host name"
	elif [[ $t =~ $host_re ]]; then
		why="a host name"
	elif [[ $t =~ $hexrun_re ]]; then
		why="a long hex run (key material?)"
	elif [[ $t =~ $b64run_re ]]; then
		why="a long base64 run (key material?)"
	fi
	if [ -n "$why" ]; then
		# name the line by number only: the line is what must not be shown
		fail "line $n holds $why"
		clean=0
	fi
done
[ "$clean" = 0 ] || pass "no line holds an address, a host name or key material"

if [ "$FAILED" -eq 0 ]; then
	echo "SUMMARY record-check: PASS"
	exit 0
fi
echo "SUMMARY record-check: FAIL"
exit 1
