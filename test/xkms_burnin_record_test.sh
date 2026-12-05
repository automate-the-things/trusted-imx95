#!/usr/bin/env bash
# Tests of scripts/xkms/burnin/record-check.sh: records written here at run
# time (no committed fixtures), then records of suite.sh's fake run on the stub
# burn-in scripts of test/xkms_board_tools_suite_test.sh.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"
chk=$here/scripts/xkms/burnin/record-check.sh

# a 40-hex commit, built at run time
hex40() { local c=$1 s="" i; for i in 1 2 3 4 5 6 7 8 9 10; do s=$s$c$c$c$c; done; printf '%s' "$s"; }
C1=$(hex40 a)

# mkrec <file>: a full passing destructive record; R_* change it
#   R_START R_END   the UTC stamps
#   R_COMMIT        the go-xkms commit
#   R_FAIL          the script that FAILs
#   R_NOTRUN        the scripts written as "not run (no --destructive)"
#   R_EXTRA         a line added after the version lines
#   R_CUT           stop before the end line (a truncated record)
#   R_VERDICT       the verdict
mkrec() {
	local f=$1 s
	{
		echo "suite: xkmsd burn-in"
		echo "start: ${R_START:-2026-12-05T01:00:00Z}"
		echo "xkmsd-version: Version: 0.0.1"
		echo "xkmsd-version: Git Commit: ${R_COMMIT:-$C1}"
		[ -z "${R_EXTRA:-}" ] || echo "$R_EXTRA"
		echo "go-xkms-commit: ${R_COMMIT:-$C1}"
		for s in functional concurrency durability restart-load soak diskfull powerloss; do
			case " ${R_NOTRUN:-} " in *" $s "*) continue ;; esac
			if [ "$s" = "${R_FAIL:-}" ]; then
				echo "$s: exit 1; SUMMARY $s: FAIL checks=1 failed=1 critical=0"
			else
				echo "$s: exit 0; SUMMARY $s: PASS checks=1 failed=0 critical=0"
			fi
		done
		for s in ${R_NOTRUN:-}; do echo "$s: not run (no --destructive)"; done
		if [ -z "${R_CUT:-}" ]; then
			echo "end: ${R_END:-2026-12-05T02:30:00Z}"
			echo "verdict: ${R_VERDICT:-PASS}"
		fi
	} >"$f"
}
RC=0
RC() { # RC <log> <args...>: record-check.sh; set RC
	local log=$1
	shift
	set +e
	"$chk" "$@" >"$log" 2>&1
	RC=$?
	set -e
}

# --- a full passing record --------------------------------------------------
mkrec "$tmp/full.txt"
RC "$tmp/full.log" "$tmp/full.txt"
ok "record: a full passing record passes" [ "$RC" = 0 ]
ok "record: a full passing record says PASS" out_has "$tmp/full.log" "SUMMARY record-check: PASS"

if [ "$FAILS" -eq 0 ]; then echo "SUMMARY xkms_burnin_record_test: PASS"; else echo "SUMMARY xkms_burnin_record_test: FAIL"; fi
xbt_finish
