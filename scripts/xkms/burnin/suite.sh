#!/usr/bin/env bash
# The whole burn-in suite on the board, in order, with a run record.
# shellcheck disable=SC1091,SC2034
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$here/lib.sh"

usage() {
	cat <<'EOF'
usage: suite.sh [options] <board ssh target>

Runs the burn-in scripts one after another, each with the common options and
its own work directory under the suite's:
  1. functional.sh   2. concurrency.sh   3. durability.sh
  4. restart-load.sh 5. soak.sh --hours <--soak-hours>
and only with --destructive, last:
  6. diskfull.sh     7. powerloss.sh --hard-reboot
The suite stops after the first script that prints a CRITICAL line; after a
plain FAIL it carries on and reports it. Each script's output is kept in
<work>/<script>.log. If a log or the record cannot be written, the suite
stops at once with FAIL (it cannot tell whether a CRITICAL went unseen).

The record, <work>/suite-record.txt, holds the UTC start and end, the board's
`xkmsd --version` output and the go-xkms commit it names, each script's
SUMMARY line and exit status, the soak's own soak-start: and soak-end: UTC
stamps (from soak.sh's log), and the overall verdict. It never holds the
board address or ssh target, key material, the passphrase or the unseal
file's path.

  --soak-hours <n>   soak length in hours (default 1)
  --destructive      also run diskfull.sh and powerloss.sh --hard-reboot
                     (fills /var/lib/xkms for a short time; reboots the board)
EOF
	bi_common_usage
}

soak_hours=1
destructive=0
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--soak-hours) soak_hours=${2:?}; shift 2 ;;
	--destructive) destructive=1; shift ;;
	*)
		bi_common_opt "$@"
		[ "$BI_N" -gt 0 ] || bi_die "unknown option $1"
		shift "$BI_N"
		;;
	esac
done
case $soak_hours in '' | *[!0-9]*) bi_die "numeric option expected, got '$soak_hours'" ;; esac

# XKMS_SUITE_DIR: where the scripts are (tests only; default this directory)
dir=${XKMS_SUITE_DIR:-$here}
steps=(functional concurrency durability restart-load soak)
[ "$destructive" = 0 ] || steps+=(diskfull powerloss)

if [ "$BI_DRY" = 1 ]; then
	for s in "${steps[@]}"; do
		case $s in
		soak) bi_plan "soak.sh --hours $soak_hours" ;;
		powerloss) bi_plan "powerloss.sh --hard-reboot (reboots the board)" ;;
		*) bi_plan "$s.sh" ;;
		esac
	done
	[ "$destructive" = 1 ] || bi_plan "diskfull.sh and powerloss.sh are not run (no --destructive)"
	if [ -n "$BI_UNSEAL" ]; then
		bi_plan "after every restart the scripts unseal xkmsd with xkmsd-deploy.sh --unseal-only"
	else
		bi_plan "no --unseal-file: a restart leaves xkmsd sealed and the restart checks FAIL"
	fi
	bi_plan "stop after the first CRITICAL line; write suite-record.txt in the work dir"
	exit 0
fi

bi_need board work
rec=$BI_WORK/suite-record.txt
common=()
[ -z "$BI_SERVER" ] || common+=(--server "$BI_SERVER")
common+=(--ctl "$BI_CTL")
[ "${#BI_CTL_ARGS[@]}" -eq 0 ] || common+=(--ctl-args "${BI_CTL_ARGS[*]}")
[ -z "$BI_UNSEAL" ] || common+=(--unseal-file "$BI_UNSEAL")

# fail closed: a suite whose record or logs cannot be saved has proven nothing
nosave() {
	echo "suite: cannot save $1: the suite stops"
	echo "SUMMARY suite: FAIL"
	exit 1
}
r() { printf '%s\n' "$@" >>"$rec" 2>/dev/null || nosave "the run record $rec"; }
: >"$rec" 2>/dev/null || nosave "the run record $rec"
r "suite: xkmsd burn-in" "start: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# the board's own xkmsd --version: no address in it; the commit is its
# "Git Commit:" line, as the deploy reads it
commit=""
ver=$(bi_board "$BI_ROOT/usr/local/bin/xkmsd --version" 2>/dev/null) || ver=""
if [ -z "$ver" ]; then
	r "xkmsd-version: unknown (no answer from the board)"
else
	n=0
	while IFS= read -r l && [ "$n" -lt 10 ]; do
		[ -n "${l//[[:space:]]/}" ] || continue
		r "xkmsd-version: ${l#"${l%%[![:space:]]*}"}"
		case $l in *"Git Commit:"*) commit=${l#*Git Commit:}; commit=${commit//[[:space:]]/} ;; esac
		n=$((n + 1))
	done <<<"$ver"
fi
r "go-xkms-commit: ${commit:-unknown}"

verdict=PASS
stopped=""
# INT to the suite alone ends it once the running script has ended: no next one
trap 'exit 130' INT
for s in "${steps[@]}"; do
	if [ -n "$stopped" ]; then
		r "$s: not run (stopped after the CRITICAL in $stopped)"
		continue
	fi
	args=("${common[@]}" --work "$BI_WORK/$s")
	case $s in
	soak) args+=(--hours "$soak_hours") ;;
	powerloss) args+=(--hard-reboot) ;;
	esac
	log=$BI_WORK/$s.log
	echo "=== $s.sh"
	"$dir/$s.sh" "${args[@]}" "$BI_BOARD" 2>&1 | tee "$log"
	rc=${PIPESTATUS[0]} trc=${PIPESTATUS[1]}
	# the CRITICAL check reads the log: without a whole log, stop
	if [ "$trc" != 0 ] || [ ! -r "$log" ]; then
		r "$s: exit $rc; its log could not be saved: the suite stops here"
		nosave "the log of $s.sh ($log)"
	fi
	sum="" crit=0 stamps=()
	while IFS= read -r l; do
		case $l in
		"SUMMARY "*) sum=$l ;;
		CRITICAL*) crit=1 ;;
		# the soak's own start and end: record-check.sh certifies its length
		"soak-start: "* | "soak-end: "*) [ "$s" != soak ] || stamps+=("$l") ;;
		esac
	done <"$log"
	r "$s: exit $rc; ${sum:-no SUMMARY line}"
	[ "${#stamps[@]}" -eq 0 ] || r "${stamps[@]}"
	if [ "$crit" = 1 ]; then
		verdict=CRITICAL
		stopped=$s
		r "$s: CRITICAL: the suite stops here"
	elif [ "$rc" != 0 ] && [ "$verdict" = PASS ]; then
		verdict=FAIL
	fi
done
for s in diskfull powerloss; do
	[ "$destructive" = 1 ] || r "$s: not run (no --destructive)"
done
r "end: $(date -u +%Y-%m-%dT%H:%M:%SZ)" "verdict: $verdict"
echo "run record: $rec"
echo "SUMMARY suite: $verdict"
[ "$verdict" = PASS ]
