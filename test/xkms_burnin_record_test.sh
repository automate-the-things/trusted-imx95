#!/usr/bin/env bash
# Tests of scripts/xkms/burnin/record-check.sh: records written here at run
# time (no committed fixtures), then records of suite.sh's fake run on the stub
# burn-in scripts of test/xkms_board_tools_suite_test.sh.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"
chk=$here/scripts/xkms/burnin/record-check.sh

# a 40-hex commit, built at run time
hex40() { local c=$1 s="" _; for _ in 1 2 3 4 5 6 7 8 9 10; do s=$s$c$c$c$c; done; printf '%s' "$s"; }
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
echo "go-xkms-commit: $C1" >"$tmp/man-same.txt"
RC "$tmp/man-same.log" "$tmp/full.txt" "$tmp/man-same.txt"
ok "record: the manifest's commit equals the record's: passes" [ "$RC" = 0 ]
ok "record: the manifest check is reported" out_has "$tmp/man-same.log" "PASS go-xkms-commit equals the manifest's"

# NEG <name> <reason> <args...>: record-check.sh exits 1 and names the reason
NEG() {
	local name=$1 why=$2 log
	shift 2
	log=$tmp/neg-$((FAILS))-$RANDOM.log
	RC "$log" "$@"
	ok "$name: exits 1" [ "$RC" = 1 ]
	ok "$name: says FAIL" out_has "$log" "SUMMARY record-check: FAIL"
	ok "$name: names its reason" out_has "$log" "$why"
	NEGLOG=$log
}

# --- each failing record fails for its own reason ----------------------------
R_NOTRUN="diskfull powerloss" mkrec "$tmp/nodestr.txt"
NEG "record without the destructive scripts" "FAIL diskfull did not pass: diskfull: not run (no --destructive)" "$tmp/nodestr.txt"
ok "record without the destructive scripts: names powerloss" out_has "$NEGLOG" "FAIL powerloss did not pass"
ok "record without the destructive scripts: names the destructive run" out_has "$NEGLOG" "FAIL the destructive run is missing"
ok "record without the destructive scripts: nothing else fails" [ "$(grep -c '^FAIL' "$NEGLOG")" = 3 ]

R_FAIL=concurrency R_VERDICT=FAIL mkrec "$tmp/onefail.txt"
NEG "record with one failing script" "FAIL concurrency did not pass: concurrency: exit 1; SUMMARY concurrency: FAIL" "$tmp/onefail.txt"
ok "record with one failing script: the verdict too" out_has "$NEGLOG" "FAIL the verdict is 'FAIL', not PASS"
R_FAIL=concurrency mkrec "$tmp/onefail-pv.txt"
NEG "record with one failing script under a PASS verdict" "FAIL concurrency did not pass" "$tmp/onefail-pv.txt"

R_VERDICT=CRITICAL mkrec "$tmp/crit.txt"
NEG "record with a CRITICAL verdict" "FAIL the verdict is 'CRITICAL', not PASS" "$tmp/crit.txt"

echo "go-xkms-commit: $(hex40 b)" >"$tmp/man-other.txt"
NEG "record whose commit differs from the manifest" "FAIL go-xkms-commit '$C1' differs from the manifest's '$(hex40 b)'" "$tmp/full.txt" "$tmp/man-other.txt"
echo "version: 1" >"$tmp/man-none.txt"
NEG "manifest without a commit line" "FAIL the manifest has 0 go-xkms-commit: lines" "$tmp/full.txt" "$tmp/man-none.txt"
R_COMMIT=unknown mkrec "$tmp/nocommit.txt"
NEG "record with an unknown commit" "FAIL go-xkms-commit 'unknown' is not a 40-hex commit" "$tmp/nocommit.txt"

# addresses and names: the documentation ranges, and names built at run time
v4="192.0.2.10"
v6="2001:db8::10"
R_EXTRA="xkmsd-version: listening on $v4:8443" mkrec "$tmp/v4.txt"
NEG "record with an IPv4 address" "FAIL line 5 holds an IPv4 address" "$tmp/v4.txt"
ok "record with an IPv4 address: the report does not repeat it" out_lacks "$NEGLOG" "$v4"
R_EXTRA="xkmsd-version: listening on [$v6]:8443" mkrec "$tmp/v6.txt"
NEG "record with an IPv6 address" "FAIL line 5 holds an IPv6 address" "$tmp/v6.txt"
ok "record with an IPv6 address: the report does not repeat it" out_lacks "$NEGLOG" "$v6"
R_EXTRA="xkmsd-version: built by $(printf '%s' ro ot)@$(printf '%s' bo ard)" mkrec "$tmp/user.txt"
NEG "record with a user@host name" "FAIL line 5 holds a user@host name" "$tmp/user.txt"
R_EXTRA="xkmsd-version: built on $(printf '%s' board . example)" mkrec "$tmp/host.txt"
NEG "record with a dotted host name" "FAIL line 5 holds a host name" "$tmp/host.txt"
dash5=$(printf -- '-%.0s' 1 2 3 4 5)
R_EXTRA="${dash5}BEGIN $(printf '%s' PRIV ATE) KEY$dash5" mkrec "$tmp/pem.txt"
NEG "record with a PEM header" "FAIL line 5 holds a PEM header" "$tmp/pem.txt"
R_EXTRA="xkmsd-version: id $(hex40 c)" mkrec "$tmp/hex.txt"
NEG "record with a long hex run" "FAIL line 5 holds a long hex run" "$tmp/hex.txt"
b64=$(for _ in 1 2 3 4 5 6 7 8 9; do printf 'Ab9+z'; done)
R_EXTRA="xkmsd-version: id $b64" mkrec "$tmp/b64.txt"
NEG "record with a long base64 run" "FAIL line 5 holds a long base64 run" "$tmp/b64.txt"
R_EXTRA="xkmsd-version: Go Version: go1.22.3" mkrec "$tmp/gover.txt"
RC "$tmp/gover.log" "$tmp/gover.txt"
ok "record: a dotted version number is not a host or an address" [ "$RC" = 0 ]

R_CUT=1 mkrec "$tmp/cut.txt"
NEG "a truncated record" "FAIL the record is truncated: no end: line" "$tmp/cut.txt"
ok "a truncated record: names the verdict line too" out_has "$NEGLOG" "FAIL the record is truncated: no verdict: line"
mkrec "$tmp/twice.txt"
echo "verdict: PASS" >>"$tmp/twice.txt"
NEG "a record with two verdicts" "FAIL the record has 2 verdict: lines" "$tmp/twice.txt"

# the full record spans 1 h 30 min
R_END=2026-12-05T01:30:00Z mkrec "$tmp/short.txt"
NEG "a soak shorter than the default hour" "FAIL the run spans 1800s, shorter than the soak of 1h asked (3600s)" "$tmp/short.txt"
NEG "a soak shorter than --soak-hours" "FAIL the run spans 5400s, shorter than the soak of 2h asked (7200s)" --soak-hours 2 "$tmp/full.txt"
R_START=2026-12-31T23:30:00Z R_END=2027-01-01T01:00:00Z mkrec "$tmp/newyear.txt"
RC "$tmp/newyear.log" "$tmp/newyear.txt"
ok "a soak across the year's end counts its 1.5 h" out_has "$tmp/newyear.log" "PASS the run spans 5400s"
R_START=2026-12-05T01:00 mkrec "$tmp/badstamp.txt"
NEG "a start that is not a UTC stamp" "FAIL the soak length cannot be read" "$tmp/badstamp.txt"

# --- usage errors exit 2 ------------------------------------------------------
RC "$tmp/u1.log"
ok "usage: no record exits 2" [ "$RC" = 2 ]
RC "$tmp/u2.log" "$tmp/no-such-record.txt"
ok "usage: an unreadable record exits 2" [ "$RC" = 2 ]
RC "$tmp/u3.log" --soak-hours x "$tmp/full.txt"
ok "usage: a soak that is not whole hours exits 2" [ "$RC" = 2 ]
RC "$tmp/u4.log" "$tmp/full.txt" "$tmp/man-same.txt" "$tmp/full.txt"
ok "usage: three files exit 2" [ "$RC" = 2 ]
RC "$tmp/u5.log" --bogus "$tmp/full.txt"
ok "usage: an unknown option exits 2" [ "$RC" = 2 ]
RC "$tmp/dry.log" --dry-run "$tmp/no-such-record.txt"
ok "--dry-run: exits 0 without reading the record" [ "$RC" = 0 ]
ok "--dry-run: prints the plan" out_has "$tmp/dry.log" "plan: check the record"
RC "$tmp/dry2.log" --dry-run --soak-hours 8 "$tmp/no-such-record.txt"
ok "--dry-run: names the soak hours asked" out_has "$tmp/dry2.log" "plan: the record's start-to-end span is at least 8h"

# --- the checker's order is suite.sh's ----------------------------------------
suite=$here/scripts/xkms/burnin/suite.sh
set +e
"$suite" --dry-run --destructive board.invalid >"$tmp/dry.log" 2>&1
set -e
sorder=""
while IFS= read -r l; do
	case $l in "plan: "*.sh*)
		l=${l#plan: }
		l=${l%%.sh*}
		case $l in *" "*) ;; *) sorder="$sorder$l " ;; esac
		;;
	esac
done <"$tmp/dry.log"
ok "order: suite.sh --dry-run --destructive names the seven scripts" [ "$(wc -w <<<"$sorder")" = 7 ]
ok "order: the checker's order is suite.sh's" out_has "$tmp/full.log" "record-check: suite order ${sorder% }"

# --- records of suite.sh's fake run on stub scripts ---------------------------
unseal_board
mkbin "$R/usr/local/bin/xkmsd" "$C1"
echo "go-xkms-commit: $C1" >"$tmp/man-fake.txt"
stubs=$tmp/suite-stubs
mkdir -p "$stubs"
for s in functional concurrency durability restart-load soak diskfull powerloss; do
	cat >"$stubs/$s.sh" <<'EOF'
#!/bin/bash
# Stub burn-in script: STUB_FAIL names the script that FAILs
n=$(basename "$0" .sh)
case " ${STUB_FAIL:-} " in *" $n "*) echo "FAIL x"; echo "SUMMARY $n: FAIL checks=1 failed=1 critical=0"; exit 1 ;; esac
echo "SUMMARY $n: PASS checks=1 failed=0 critical=0"
EOF
	chmod +x "$stubs/$s.sh"
done
SUITE() { # SUITE <name> [suite args...]: the fake run; its record in $tmp/<name>.txt
	local name=$1
	shift
	rm -rf "$tmp/su"
	set +e
	XKMS_SUITE_DIR=$stubs XKMS_WORK=$tmp/su "$suite" "$@" --unseal-file "$upf" board.invalid >"$tmp/$name-suite.log" 2>&1
	set -e
	cp "$tmp/su/suite-record.txt" "$tmp/$name.txt"
}
SUITE fake-all --destructive
RC "$tmp/fake-all.log" --soak-hours 0 "$tmp/fake-all.txt" "$tmp/man-fake.txt"
ok "fake run --destructive, all passing: accepted" [ "$RC" = 0 ]
ok "fake run --destructive, all passing: says PASS" out_has "$tmp/fake-all.log" "SUMMARY record-check: PASS"
RC "$tmp/fake-all-1h.log" "$tmp/fake-all.txt"
ok "fake run of seconds: refused for the default 1 h soak" out_has "$tmp/fake-all-1h.log" "shorter than the soak of 1h asked"
SUITE fake-nodestr
NEG "fake run without --destructive: refused" "FAIL diskfull did not pass: diskfull: not run (no --destructive)" --soak-hours 0 "$tmp/fake-nodestr.txt" "$tmp/man-fake.txt"
STUB_FAIL=concurrency SUITE fake-fail --destructive
NEG "fake run with a failing concurrency: refused" "FAIL concurrency did not pass: concurrency: exit 1" --soak-hours 0 "$tmp/fake-fail.txt" "$tmp/man-fake.txt"

if [ "$FAILS" -eq 0 ]; then echo "SUMMARY xkms_burnin_record_test: PASS"; else echo "SUMMARY xkms_burnin_record_test: FAIL"; fi
xbt_finish
