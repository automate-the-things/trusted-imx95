#!/usr/bin/env bash
# Checks a burn-in run record (suite.sh's suite-record.txt) before it is taken
# as proof of a board run: the whole destructive suite passed, the soak ran
# for the hours asked, the board ran the commit the build manifest names, and
# the record names no address, host or key material.
set -u

usage() {
	cat <<'EOF'
usage: record-check.sh [--dry-run] [--soak-hours <n>] <suite-record.txt> [<manifest.txt>]

Passes only when the record
  - is whole: it has its start:, end: and verdict: lines, one of each
  - has verdict: PASS
  - has a passing line "<s>: exit 0; SUMMARY <s>: PASS ..." for every script
    of the suite's order, in that order (functional concurrency durability
    restart-load soak diskfull powerloss): diskfull and powerloss are the
    destructive run and must have run, not "not run"
  - holds the soak's own soak-start: and soak-end: UTC stamps (soak.sh's,
    copied by suite.sh), one of each, inside the run's start: to end:, and
    they span at least --soak-hours hours (default 1, suite.sh's own
    default); the suite's total length never stands in for the soak's
  - names a 40-hex go-xkms-commit:, equal to the manifest's go-xkms-commit
    line when a manifest (xkmsd-build.sh's) is given
  - has only lines of the forms suite.sh writes (suite:, start:, end:,
    xkmsd-version:, go-xkms-commit:, the scripts' exit/SUMMARY, CRITICAL and
    not-run lines, soak-start:, soak-end:, verdict:), each with its value's
    shape; any other line fails
  - holds no IPv4 or IPv6 address, no user@host or dotted host name, no PEM
    header, no hex run of 32 or more and no base64 or base64url run of 22 or
    more characters (a 16-byte key; the commit aside)
--dry-run prints the checks it would make and reads no file.
A failing check names the field and the line number, never the line's value.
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
	echo "plan: the soak's own soak-start: to soak-end: span is at least ${soak_hours}h"
	if [ -n "$manifest" ]; then
		echo "plan: its go-xkms-commit is 40-hex and equals the go-xkms-commit of $manifest"
	else
		echo "plan: its go-xkms-commit is 40-hex (no manifest given)"
	fi
	echo "plan: every line is a field suite.sh writes, with its value's shape"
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
# every failure below names a field and a line number, never a value: a
# record that holds key material must not copy it into the checker's output
start="" end="" verdict="" commit="" sstart="" send=""
nstart=0 nend=0 nverdict=0 ncommit=0 nsstart=0 nsend=0
lstart=0 lend=0 lverdict=0 lcommit=0 lsstart=0 lsend=0
i=0
for l in "${lines[@]}"; do
	i=$((i + 1))
	case $l in
	"start: "*) start=${l#start: } nstart=$((nstart + 1)) lstart=$i ;;
	"end: "*) end=${l#end: } nend=$((nend + 1)) lend=$i ;;
	"verdict: "*) verdict=${l#verdict: } nverdict=$((nverdict + 1)) lverdict=$i ;;
	"go-xkms-commit: "*) commit=${l#go-xkms-commit: } ncommit=$((ncommit + 1)) lcommit=$i ;;
	"soak-start: "*) sstart=${l#soak-start: } nsstart=$((nsstart + 1)) lsstart=$i ;;
	"soak-end: "*) send=${l#soak-end: } nsend=$((nsend + 1)) lsend=$i ;;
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
elif [ "$nverdict" = 0 ]; then
	fail "there is no verdict: line, so no PASS"
else
	fail "the verdict: line (line $lverdict) is not PASS"
fi

# --- every script of the order passed, in order -----------------------------
last=-1
inorder=1
for s in "${order[@]}"; do
	found=0 at=-1 i=0 other=0
	for l in "${lines[@]}"; do
		i=$((i + 1))
		case $l in
		"$s: exit 0; SUMMARY $s: PASS "*) [ "$found" != 0 ] || { found=$i; at=$i; } ;;
		"$s: "*) [ "$other" != 0 ] || other=$i ;;
		esac
	done
	if [ "$found" != 0 ] && [ "$other" = 0 ]; then
		pass "$s passed"
		if [ "$at" -lt "$last" ]; then inorder=0; fi
		last=$at
	elif [ "$found" != 0 ]; then
		fail "$s: line $other contradicts its pass (line $found)"
	elif [ "$other" != 0 ]; then
		fail "$s did not pass: its line is line $other"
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

# --- the soak length: soak-end - soak-start >= the hours asked --------------
# only the soak's own stamps (soak.sh's, copied by suite.sh) certify its
# length: the run's start: and end: surround every script, not the soak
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
want=$((soak_hours * 3600))
if [ "$nsstart" = 0 ] || [ "$nsend" = 0 ]; then
	fail "the record has no soak-start: or soak-end: line: the soak's length cannot be certified (the suite's length is not the soak's)"
elif [ "$nsstart" -gt 1 ] || [ "$nsend" -gt 1 ]; then
	fail "the record has $nsstart soak-start: and $nsend soak-end: lines: one of each expected"
elif ! s0=$(epoch "$sstart"); then
	fail "soak-start: (line $lsstart) is not a UTC stamp YYYY-MM-DDTHH:MM:SSZ"
elif ! s1=$(epoch "$send"); then
	fail "soak-end: (line $lsend) is not a UTC stamp YYYY-MM-DDTHH:MM:SSZ"
else
	span=$((s1 - s0))
	inrun=1
	if t0=$(epoch "$start") && t1=$(epoch "$end"); then
		[ "$s0" -ge "$t0" ] && [ "$s1" -le "$t1" ] || inrun=0
	else
		fail "start: (line $lstart) and end: (line $lend) must be UTC stamps YYYY-MM-DDTHH:MM:SSZ"
	fi
	if [ "$inrun" = 0 ]; then
		fail "soak-start: (line $lsstart) to soak-end: (line $lsend) lies outside the run's start: to end:"
	elif [ "$span" -ge "$want" ]; then
		pass "the soak spans ${span}s, at least the ${soak_hours}h asked"
	else
		fail "the soak spans ${span}s, shorter than the ${soak_hours}h asked (${want}s)"
	fi
fi

# --- the go-xkms commit -----------------------------------------------------
hex40_re='^[0-9a-f]{40}$'
if [ "$ncommit" != 1 ]; then
	fail "the record has $ncommit go-xkms-commit: lines: one expected"
elif ! [[ $commit =~ $hex40_re ]]; then
	fail "go-xkms-commit: (line $lcommit) is not a 40-hex commit"
else
	pass "go-xkms-commit is a 40-hex commit"
fi
if [ -n "$manifest" ]; then
	mcommit="" mn=0 ml=0 i=0
	while IFS= read -r l || [ -n "$l" ]; do
		i=$((i + 1))
		case $l in "go-xkms-commit: "*) mcommit=${l#go-xkms-commit: } mn=$((mn + 1)) ml=$i ;; esac
	done <"$manifest"
	if [ "$mn" != 1 ]; then
		fail "the manifest has $mn go-xkms-commit: lines: one expected"
	elif [ "$mcommit" = "$commit" ]; then
		pass "go-xkms-commit equals the manifest's"
	else
		fail "go-xkms-commit: (record line $lcommit) differs from the manifest's (manifest line $ml)"
	fi
fi

# --- every line is a field suite.sh writes ----------------------------------
# an allow-list of the record's lines, suite.sh's forms (soak.sh's stamps
# among them): a line of any other form fails by its number, never its text
ts='[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z'
sname="(${order[*]})"
sname=${sname// /|}
int='[0-9]+'
f_suite_re='^suite: xkmsd burn-in$'
f_stamp_re="^(start|end|soak-start|soak-end): $ts\$"
f_version_re='^xkmsd-version: [A-Za-z0-9][A-Za-z0-9 ._:+/(),=-]{0,199}$'
f_commit_re='^go-xkms-commit: ([0-9a-f]{40}|unknown)$'
f_summary_re="^$sname: exit $int; SUMMARY $sname: (PASS|FAIL) checks=$int failed=$int critical=$int\$"
f_nosum_re="^$sname: exit $int; (no SUMMARY line|its log could not be saved: the suite stops here)\$"
f_crit_re="^$sname: CRITICAL: the suite stops here\$"
f_notrun_re="^$sname: not run \\((no --destructive|stopped after the CRITICAL in $sname)\\)\$"
f_verdict_re='^verdict: (PASS|FAIL|CRITICAL)$'
permitted() {
	local l=$1
	if [[ $l =~ $f_summary_re ]]; then
		# the SUMMARY names the script of its own line
		[ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]
		return
	fi
	[[ $l =~ $f_suite_re ]] || [[ $l =~ $f_stamp_re ]] || [[ $l =~ $f_version_re ]] ||
		[[ $l =~ $f_commit_re ]] || [[ $l =~ $f_nosum_re ]] || [[ $l =~ $f_crit_re ]] ||
		[[ $l =~ $f_notrun_re ]] || [[ $l =~ $f_verdict_re ]]
}
allowed=1
n=0
for l in "${lines[@]}"; do
	n=$((n + 1))
	if ! permitted "$l"; then
		fail "line $n is not a permitted record field"
		allowed=0
	fi
done
[ "$allowed" = 0 ] || pass "every line is a permitted record field"

# --- no address, host or key material ---------------------------------------
# a second layer over the permitted values (xkmsd-version: is free text)
v4_re='(^|[^0-9.])[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}($|[^0-9.])'
v6c_re='[0-9A-Fa-f]{0,4}::[0-9A-Fa-f]{0,4}'
v6f_re='[0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){7}'
user_re='[A-Za-z0-9._-]+@[A-Za-z0-9-]+'
# a dotted name ending in a label of letters: board.example, a.lan, 123.example,
# 10-0-0-1.lan (the leading labels may be any shape); a version such as
# go1.22.3 ends in digits and is not one
host_re='(^|[^A-Za-z0-9.-])[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}($|[^A-Za-z0-9.-])'
pem_re='-----BEGIN|-----END'
hexrun_re='[0-9A-Fa-f]{32,}'
# a 16-byte key is 22 base64 characters unpadded, 24 padded; the standard
# and the url alphabet (- and _) both
b64run_re='[A-Za-z0-9+/_-]{22,}'
# the git-describe token xkmsctl --version prints, <prefix>/v<semver> with an
# optional -<n>-g<hex> (sdk/go/v0.66.0-alpha-36-g5789a43ac1e6): every part is
# bounded short, so no 22-character base64 or 32-character hex run fits in it
describe_re='^([a-z][a-z0-9_-]{0,15}/){0,4}v[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(-[0-9A-Za-z]{1,16}(\.[0-9A-Za-z]{1,16}){0,3})?(-[0-9]{1,6}-g[0-9a-f]{7,16})?$'
clean=1
n=0
for l in "${lines[@]}"; do
	n=$((n + 1))
	# the commit, where the record names it, is not key material
	t=$l
	if [ -n "$commit" ] && [[ $commit =~ $hex40_re ]]; then t=${t//"$commit"/}; fi
	# nor is the git-describe token of the xkmsd-version line (only that
	# line, only one whole space-separated word matching describe_re); every
	# other word of the line is still checked below
	if [[ $t =~ ^xkmsd-version: ]]; then
		t2="" cut=0
		read -ra words <<<"$t"
		for w in "${words[@]}"; do
			if [ "$cut" = 0 ] && [[ $w =~ $describe_re ]]; then cut=1; else t2+="$w "; fi
		done
		t=$t2
	fi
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
