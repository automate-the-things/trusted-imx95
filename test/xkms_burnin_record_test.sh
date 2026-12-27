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
#   R_START R_END   the run's UTC stamps (01:00 to 02:30)
#   R_SSTART R_SEND the soak's own UTC stamps (01:10 to 02:20, 70 min)
#   R_NOSOAK        write no soak-start:/soak-end: lines
#   R_COMMIT        the go-xkms commit
#   R_SOAKLINE      a line added after the soak's stamps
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
			if [ "$s" = soak ] && [ -z "${R_NOSOAK:-}" ]; then
				echo "soak-start: ${R_SSTART:-2026-12-05T01:10:00Z}"
				echo "soak-end: ${R_SEND:-2026-12-05T02:20:00Z}"
			fi
			[ "$s" != soak ] || [ -z "${R_SOAKLINE:-}" ] || echo "$R_SOAKLINE"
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
NEG "record without the destructive scripts" "FAIL diskfull did not pass: its line is line 13" "$tmp/nodestr.txt"
ok "record without the destructive scripts: the line is not repeated" out_lacks "$NEGLOG" "not run (no --destructive)"
ok "record without the destructive scripts: names powerloss" out_has "$NEGLOG" "FAIL powerloss did not pass"
ok "record without the destructive scripts: names the destructive run" out_has "$NEGLOG" "FAIL the destructive run is missing"
ok "record without the destructive scripts: nothing else fails" [ "$(grep -c '^FAIL' "$NEGLOG")" = 3 ]

R_FAIL=concurrency R_VERDICT=FAIL mkrec "$tmp/onefail.txt"
NEG "record with one failing script" "FAIL concurrency did not pass: its line is line 7" "$tmp/onefail.txt"
ok "record with one failing script: the verdict too" out_has "$NEGLOG" "FAIL the verdict: line (line 16) is not PASS"
R_FAIL=concurrency mkrec "$tmp/onefail-pv.txt"
NEG "record with one failing script under a PASS verdict" "FAIL concurrency did not pass" "$tmp/onefail-pv.txt"

R_VERDICT=CRITICAL mkrec "$tmp/crit.txt"
NEG "record with a CRITICAL verdict" "FAIL the verdict: line (line 16) is not PASS" "$tmp/crit.txt"

echo "go-xkms-commit: $(hex40 b)" >"$tmp/man-other.txt"
NEG "record whose commit differs from the manifest" "FAIL go-xkms-commit: (record line 5) differs from the manifest's (manifest line 1)" "$tmp/full.txt" "$tmp/man-other.txt"
echo "version: 1" >"$tmp/man-none.txt"
NEG "manifest without a commit line" "FAIL the manifest has 0 go-xkms-commit: lines" "$tmp/full.txt" "$tmp/man-none.txt"
R_COMMIT=unknown mkrec "$tmp/nocommit.txt"
NEG "record with an unknown commit" "FAIL go-xkms-commit: (line 5) is not a 40-hex commit" "$tmp/nocommit.txt"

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
# a host name whose first label has no letter: only the last label must be letters
hn=$(printf '%s' 123 . example)
R_EXTRA="xkmsd-version: built on $hn" mkrec "$tmp/host-num.txt"
NEG "record with a numeric first-label host name" "FAIL line 5 holds a host name" "$tmp/host-num.txt"
ok "record with a numeric first-label host name: the name is not in the output" out_lacks "$NEGLOG" "$hn"
hn=$(printf '%s' 10 -0 -0 -1 . lan)
R_EXTRA="xkmsd-version: built on $hn" mkrec "$tmp/host-dash.txt"
NEG "record with a dashed-numeric first-label host name" "FAIL line 5 holds a host name" "$tmp/host-dash.txt"
ok "record with a dashed-numeric first-label host name: the name is not in the output" out_lacks "$NEGLOG" "$hn"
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
# xkmsctl --version's line: its git-describe token passes on its own pattern,
# and a base64 run beside it, in place of it or glued to it still FAILs
desc="sdk/go/v0.66.0-alpha-36-g5789a43ac1e6"
R_EXTRA="xkmsd-version: Version:    $desc" mkrec "$tmp/desc.txt"
RC "$tmp/desc.log" "$tmp/desc.txt"
ok "record: xkmsctl's git-describe version line passes" [ "$RC" = 0 ]
b24=$(for _ in 1 2 3 4; do printf 'Qb9+z/'; done)
R_EXTRA="xkmsd-version: Version:    $desc $b24" mkrec "$tmp/desc-b64.txt"
NEG "version line with a base64 run after the token" "FAIL line 5 holds a long base64 run" "$tmp/desc-b64.txt"
R_EXTRA="xkmsd-version: Version:    $b24" mkrec "$tmp/desc-only-b64.txt"
NEG "version line with a base64 run for the token" "FAIL line 5 holds a long base64 run" "$tmp/desc-only-b64.txt"
R_EXTRA="xkmsd-version: Version:    $desc$b24" mkrec "$tmp/desc-glued.txt"
NEG "version line with a base64 run glued to the token" "FAIL line 5 holds a long" "$tmp/desc-glued.txt"
R_EXTRA="xkmsd-version: Version:    sdk/go/v0.66.0-$b24" mkrec "$tmp/desc-pre.txt"
NEG "version line with a base64 run as the pre-release" "FAIL line 5 holds a long base64 run" "$tmp/desc-pre.txt"
R_EXTRA="xkmsd-version: Version:    sdk/go/v0.66.0-alpha-36-g$(hex40 e)" mkrec "$tmp/desc-hex.txt"
NEG "version line with a 40-character hex describe hash" "FAIL line 5 holds a long hex run" "$tmp/desc-hex.txt"
R_EXTRA="go-xkms-commit: $desc $b24" mkrec "$tmp/desc-other.txt"
NEG "the token on another line is no exemption" "FAIL" "$tmp/desc-other.txt"

R_CUT=1 mkrec "$tmp/cut.txt"
NEG "a truncated record" "FAIL the record is truncated: no end: line" "$tmp/cut.txt"
ok "a truncated record: names the verdict line too" out_has "$NEGLOG" "FAIL the record is truncated: no verdict: line"
mkrec "$tmp/twice.txt"
echo "verdict: PASS" >>"$tmp/twice.txt"
NEG "a record with two verdicts" "FAIL the record has 2 verdict: lines" "$tmp/twice.txt"

# the full record's run spans 1 h 30 min, its soak 1 h 10 min
ok "a full record: the soak's own span is reported" out_has "$tmp/full.log" "PASS the soak spans 4200s, at least the 1h asked"
R_SEND=2026-12-05T01:40:00Z mkrec "$tmp/short.txt"
NEG "a soak shorter than the default hour" "FAIL the soak spans 1800s, shorter than the 1h asked (3600s)" "$tmp/short.txt"
NEG "a soak shorter than --soak-hours" "FAIL the soak spans 4200s, shorter than the 2h asked (7200s)" --soak-hours 2 "$tmp/full.txt"
# a one-hour soak inside a two-hour suite: the suite's length is not the soak's
R_START=2026-12-05T01:00:00Z R_END=2026-12-05T03:00:00Z R_SSTART=2026-12-05T01:30:00Z R_SEND=2026-12-05T02:30:00Z mkrec "$tmp/onein2.txt"
NEG "a 1 h soak inside a 2 h suite fails --soak-hours 2" "FAIL the soak spans 3600s, shorter than the 2h asked (7200s)" --soak-hours 2 "$tmp/onein2.txt"
RC "$tmp/onein2-1h.log" "$tmp/onein2.txt"
ok "a 1 h soak inside a 2 h suite passes --soak-hours 1" [ "$RC" = 0 ]
R_NOSOAK=1 mkrec "$tmp/nosoak.txt"
NEG "a record without soak stamps is refused" "FAIL the record has no soak-start: or soak-end: line: the soak's length cannot be certified" "$tmp/nosoak.txt"
NEG "a record without soak stamps is refused at 0 h too" "the soak's length cannot be certified" --soak-hours 0 "$tmp/nosoak.txt"
R_SOAKLINE="soak-end: 2026-12-05T02:25:00Z" mkrec "$tmp/twosoak.txt"
NEG "a record with two soak-end: lines" "FAIL the record has 1 soak-start: and 2 soak-end: lines" "$tmp/twosoak.txt"
R_SSTART=2026-12-05T00:00:00Z mkrec "$tmp/outside.txt"
NEG "a soak that starts before the run" "FAIL soak-start: (line 11) to soak-end: (line 12) lies outside the run's start: to end:" "$tmp/outside.txt"
R_START=2026-12-31T23:30:00Z R_SSTART=2026-12-31T23:40:00Z R_SEND=2027-01-01T00:50:00Z R_END=2027-01-01T01:00:00Z mkrec "$tmp/newyear.txt"
RC "$tmp/newyear.log" "$tmp/newyear.txt"
ok "a soak across the year's end counts its 70 min" out_has "$tmp/newyear.log" "PASS the soak spans 4200s"
R_SSTART=2026-12-05T01:10 mkrec "$tmp/badstamp.txt"
NEG "a soak-start that is not a UTC stamp" "FAIL soak-start: (line 11) is not a UTC stamp" "$tmp/badstamp.txt"
R_START=2026-12-05T01:00 mkrec "$tmp/badstart.txt"
NEG "a start that is not a UTC stamp" "FAIL start: (line 2) and end: (line 15) must be UTC stamps" "$tmp/badstart.txt"

# --- a rejected field's value never appears in the checker's output ---------
# MK is a marker built at run time; each record plants it in one field the
# checker rejects, and neither stdout nor stderr may repeat it
MK="$(printf '%s' zq MARK er)7"
LEAK() { # LEAK <name> <args...>: record-check.sh rejects, and never prints MK
	local name=$1 log
	shift
	log=$tmp/leak-$((FAILS))-$RANDOM.log
	RC "$log" "$@"
	ok "leak: $name: rejected" [ "$RC" = 1 ]
	ok "leak: $name: the planted value is not in the output" out_lacks "$log" "$MK"
}
R_COMMIT="$MK" mkrec "$tmp/mk-commit.txt"
LEAK "go-xkms-commit" "$tmp/mk-commit.txt"
R_VERDICT="$MK" mkrec "$tmp/mk-verdict.txt"
LEAK "verdict" "$tmp/mk-verdict.txt"
R_START="$MK" mkrec "$tmp/mk-start.txt"
LEAK "start" "$tmp/mk-start.txt"
R_END="$MK" mkrec "$tmp/mk-end.txt"
LEAK "end" "$tmp/mk-end.txt"
R_SSTART="$MK" mkrec "$tmp/mk-sstart.txt"
LEAK "soak-start" "$tmp/mk-sstart.txt"
R_SEND="$MK" mkrec "$tmp/mk-send.txt"
LEAK "soak-end" "$tmp/mk-send.txt"
R_SOAKLINE="soak: $MK" mkrec "$tmp/mk-contra.txt"
LEAK "a script line contradicting a pass" "$tmp/mk-contra.txt"
R_NOTRUN=soak R_SOAKLINE="" mkrec "$tmp/mk-fail0.txt"
{ echo "soak: exit 1; $MK"; } >>"$tmp/mk-fail0.txt"
LEAK "a script's failing line" "$tmp/mk-fail0.txt"
R_EXTRA="xkmsd-version: id $MK $(hex40 d)" mkrec "$tmp/mk-scan.txt"
LEAK "a line the scan rejects" "$tmp/mk-scan.txt"
echo "go-xkms-commit: $MK" >"$tmp/man-mk.txt"
LEAK "the manifest's commit" "$tmp/full.txt" "$tmp/man-mk.txt"
{ echo "go-xkms-commit: $MK"; echo "go-xkms-commit: $MK"; } >"$tmp/man-mk2.txt"
LEAK "two manifest commits" "$tmp/full.txt" "$tmp/man-mk2.txt"

# --- only the fields suite.sh writes ------------------------------------------
R_EXTRA="note: hello" mkrec "$tmp/unknown.txt"
NEG "an unknown field with a harmless value" "FAIL line 5 is not a permitted record field" "$tmp/unknown.txt"
ok "an unknown field: nothing else fails" [ "$(grep -c '^FAIL' "$NEGLOG")" = 1 ]
ok "a full record: every line is permitted" out_has "$tmp/full.log" "PASS every line is a permitted record field"
R_EXTRA="functional: exit 0; SUMMARY soak: PASS checks=1 failed=0 critical=0" mkrec "$tmp/crossed.txt"
NEG "a script line whose SUMMARY names another script" "FAIL line 5 is not a permitted record field" "$tmp/crossed.txt"

# --- AES keys, made at run time, in every encoding ----------------------------
# KEY <name> <record line with @K for the key> <key>: rejected, the key unshown
KEY() {
	local name=$1 line=${2//@K/$3} key=$3 log f
	f=$tmp/key-$((FAILS))-$RANDOM.txt
	R_EXTRA=$line mkrec "$f"
	log=${f%.txt}.log
	RC "$log" "$f"
	ok "key: $name: rejected" [ "$RC" = 1 ]
	ok "key: $name: says FAIL" out_has "$log" "SUMMARY record-check: FAIL"
	ok "key: $name: the key is not in the output" out_lacks "$log" "$key"
	KEYLOG=$log
}
for bytes in 16 24 32; do
	raw=$tmp/key$bytes.bin
	head -c "$bytes" /dev/urandom >"$raw"
	std=$(base64 <"$raw" | tr -d '\n')
	url=$(printf '%s' "$std" | tr '/+' '_-')
	for form in std-padded std-unpadded url-padded url-unpadded hex; do
		case $form in
		std-padded) k=$std ;;
		std-unpadded) k=${std%%=*} ;;
		url-padded) k=$url ;;
		url-unpadded) k=${url%%=*} ;;
		hex) k=$(od -An -tx1 -v <"$raw" | tr -d ' \n') ;;
		esac
		KEY "AES-$((bytes * 8)) $form on a key: line" "key: @K" "$k"
		ok "key: AES-$((bytes * 8)) $form on a key: line: not a permitted field" out_has "$KEYLOG" "FAIL line 5 is not a permitted record field"
		ok "key: AES-$((bytes * 8)) $form on a key: line: named as key material" out_has "$KEYLOG" "FAIL line 5 holds a long"
		KEY "AES-$((bytes * 8)) $form as an xkmsd-version: value" "xkmsd-version: @K" "$k"
		ok "key: AES-$((bytes * 8)) $form as an xkmsd-version: value: named as key material" out_has "$KEYLOG" "FAIL line 5 holds a long"
	done
done
# a key as the value of the other permitted fields
k=$(head -c 16 /dev/urandom | base64 | tr -d '\n')
KEY "a key as a start: value" "start: @K" "$k"
KEY "a key as a go-xkms-commit: value" "go-xkms-commit: @K" "$k"
KEY "a key as a verdict: value" "verdict: @K" "$k"
KEY "a key after a script's SUMMARY" "soak: exit 0; SUMMARY soak: PASS checks=1 failed=0 critical=0 @K" "$k"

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
ok "--dry-run: names the soak hours asked" out_has "$tmp/dry2.log" "plan: the soak's own soak-start: to soak-end: span is at least 8h"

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
# the soak stub writes its own stamps, as soak.sh does, unless STUB_NOSTAMP
if [ "$n" = soak ] && [ -z "${STUB_NOSTAMP:-}" ]; then
	echo "soak-start: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "soak-end: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
fi
[ -z "${STUB_REFUSED:-}" ] || echo "refused writes: 2"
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
ok "fake run of seconds: refused for the default 1 h soak" out_has "$tmp/fake-all-1h.log" "shorter than the 1h asked"
ok "fake run: the record holds the soak's own stamps" out_has "$tmp/fake-all.txt" "soak-start: "
STUB_REFUSED=1 SUITE fake-refused --destructive
RC "$tmp/fake-refused.log" --soak-hours 0 "$tmp/fake-refused.txt" "$tmp/man-fake.txt"
ok "fake run with refused writes: accepted" [ "$RC" = 0 ]
ok "fake run with refused writes: the count is in the script's log" out_has "$tmp/su/diskfull.log" "refused writes: 2"
ok "fake run with refused writes: the record does not hold it" out_lacks "$tmp/fake-refused.txt" "refused writes"
SUITE fake-nodestr
NEG "fake run without --destructive: refused" "FAIL diskfull did not pass: its line is line" --soak-hours 0 "$tmp/fake-nodestr.txt" "$tmp/man-fake.txt"
STUB_FAIL=concurrency SUITE fake-fail --destructive
NEG "fake run with a failing concurrency: refused" "FAIL concurrency did not pass: its line is line" --soak-hours 0 "$tmp/fake-fail.txt" "$tmp/man-fake.txt"
STUB_NOSTAMP=1 SUITE fake-nostamp --destructive
NEG "fake run whose soak wrote no stamps: refused" "the soak's length cannot be certified" --soak-hours 0 "$tmp/fake-nostamp.txt" "$tmp/man-fake.txt"

# --- make xkms-board-record-check runs the checker -----------------------------
# make -C on the tree; every file it reads or writes is under $tmp
MKC() { # MKC <log> <make variables...>: the make target; set RC
	local log=$1
	shift
	set +e
	MAKEFLAGS='' MAKELEVEL='' make -s --no-print-directory -C "$here" xkms-board-record-check "$@" >"$log" 2>&1
	RC=$?
	set -e
}
MKC "$tmp/mk-full.log" XB_RECORD="$tmp/full.txt"
ok "make: a full passing record passes" [ "$RC" = 0 ]
ok "make: a full passing record says PASS" out_has "$tmp/mk-full.log" "SUMMARY record-check: PASS"
MKC "$tmp/mk-man.log" XB_RECORD="$tmp/full.txt" XB_MANIFEST="$tmp/man-same.txt"
ok "make: XB_MANIFEST is checked" out_has "$tmp/mk-man.log" "PASS go-xkms-commit equals the manifest's"
ok "make: XB_MANIFEST with the same commit passes" [ "$RC" = 0 ]
MKC "$tmp/mk-nodestr.log" XB_RECORD="$tmp/nodestr.txt"
ok "make: a failing record exits nonzero" [ "$RC" != 0 ]
ok "make: a failing record prints the checker's reason" out_has "$tmp/mk-nodestr.log" "FAIL diskfull did not pass: its line is line 13"
MKC "$tmp/mk-manother.log" XB_RECORD="$tmp/full.txt" XB_MANIFEST="$tmp/man-other.txt"
ok "make: a manifest with another commit exits nonzero" [ "$RC" != 0 ]
ok "make: a manifest with another commit names it" out_has "$tmp/mk-manother.log" "differs from the manifest's"
MKC "$tmp/mk-soak2.log" XB_RECORD="$tmp/full.txt" XB_SOAK_HOURS=2
ok "make: XB_SOAK_HOURS=2 on a 70 min soak exits nonzero" [ "$RC" != 0 ]
ok "make: XB_SOAK_HOURS is passed as --soak-hours" out_has "$tmp/mk-soak2.log" "shorter than the 2h asked (7200s)"
MKC "$tmp/mk-unset.log"
ok "make: XB_RECORD unset exits nonzero" [ "$RC" != 0 ]
ok "make: XB_RECORD unset prints a usage line" out_has "$tmp/mk-unset.log" "usage: make xkms-board-record-check XB_RECORD="
ok "make: XB_RECORD unset runs no check" out_lacks "$tmp/mk-unset.log" "SUMMARY record-check"
ok "make: XB_RECORD unset runs not the checker's usage either" out_lacks "$tmp/mk-unset.log" "usage: record-check.sh"

if [ "$FAILS" -eq 0 ]; then echo "SUMMARY xkms_burnin_record_test: PASS"; else echo "SUMMARY xkms_burnin_record_test: FAIL"; fi
xbt_finish
