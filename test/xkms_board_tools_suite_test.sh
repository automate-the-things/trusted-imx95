#!/usr/bin/env bash
# Tests of scripts/xkms/burnin/suite.sh on stub burn-in scripts, the unseal
# deadlines on the re-sealing fake board of test/xkms_board_tools_lib.sh, and
# the lib.sh mutants that those cases must catch.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"
unseal_board

# --- suite.sh: order, CRITICAL stop, --destructive, the record ------------------
stubs=$tmp/suite-stubs
mkdir -p "$stubs"
for s in functional concurrency durability restart-load soak diskfull powerloss; do
	cat >"$stubs/$s.sh" <<'EOF'
#!/bin/bash
# Stub burn-in script: notes its name and arguments; STUB_FAIL or STUB_CRIT
# names the script that FAILs or prints a CRITICAL line
n=$(basename "$0" .sh)
echo "$n $*" >>"$STUB_ORDER"
# STUB_HOOK runs in the script STUB_HOOK_IN names
[ "$n" != "${STUB_HOOK_IN:-}" ] || eval "$STUB_HOOK"
case " ${STUB_CRIT:-} " in *" $n "*) echo "CRITICAL: acknowledged key bi-x does not exist"; echo "SUMMARY $n: FAIL checks=1 failed=0 critical=1"; exit 1 ;; esac
case " ${STUB_FAIL:-} " in *" $n "*) echo "FAIL x"; echo "SUMMARY $n: FAIL checks=1 failed=1 critical=0"; exit 1 ;; esac
echo "SUMMARY $n: PASS checks=1 failed=0 critical=0"
EOF
	chmod +x "$stubs/$s.sh"
done
SU() { # SU <log> [args...]: suite.sh on the stubs; set RC; the order in $tmp/suite-order
	local log=$1
	shift
	rm -rf "$tmp/su"
	: >"$tmp/suite-order"
	# SU_PRE: shell code run before the suite, on the fresh work dir
	[ -z "${SU_PRE:-}" ] || { mkdir -p "$tmp/su" && eval "$SU_PRE"; }
	set +e
	STUB_ORDER=$tmp/suite-order XKMS_SUITE_DIR=$stubs XKMS_WORK=$tmp/su \
		"$here/scripts/xkms/burnin/suite.sh" "$@" >"$log" 2>&1
	RC=$?
	set -e
}
order() { cut -d' ' -f1 "$tmp/suite-order" | tr '\n' ' '; }
SU "$tmp/su1.log" --unseal-file "$upf" board.invalid
rec=$tmp/su/suite-record.txt
ok "suite: all PASS exits 0" [ "$RC" = 0 ]
ok "suite: the order, nothing destructive by default" [ "$(order)" = "functional concurrency durability restart-load soak " ]
ok "suite: soak runs one hour by default" out_has "$tmp/suite-order" "soak --ctl xkmsctl --unseal-file $upf --work $tmp/su/soak --hours 1 board.invalid"
ok "suite: --unseal-file is passed to every script" [ "$(grep -c -- "--unseal-file $upf" "$tmp/suite-order")" = 5 ]
ok "suite record: UTC start" grep -qE '^start: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$rec"
ok "suite record: UTC end" grep -qE '^end: [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$rec"
ok "suite record: the board's xkmsd --version" out_has "$rec" "xkmsd-version: Git Commit: OLDCOMMIT"
ok "suite record: the go-xkms commit" out_has "$rec" "go-xkms-commit: OLDCOMMIT"
ok "suite record: each SUMMARY with its exit status" out_has "$rec" "durability: exit 0; SUMMARY durability: PASS checks=1 failed=0 critical=0"
ok "suite record: diskfull not run without --destructive" out_has "$rec" "diskfull: not run (no --destructive)"
ok "suite record: powerloss not run without --destructive" out_has "$rec" "powerloss: not run (no --destructive)"
ok "suite record: the verdict" out_has "$rec" "verdict: PASS"
ok "suite record: no board target" out_lacks "$rec" "board.invalid"
ok "suite record: no unseal file path" out_lacks "$rec" "$upf"
ok "suite record: no passphrase" no_pp "$rec"
STUB_FAIL=concurrency SU "$tmp/su2.log" board.invalid
ok "suite: a plain FAIL carries on" [ "$(order)" = "functional concurrency durability restart-load soak " ]
ok "suite: a plain FAIL exits 1" [ "$RC" = 1 ]
ok "suite: a plain FAIL is the verdict" out_has "$rec" "verdict: FAIL"
STUB_CRIT=durability SU "$tmp/su3.log" --destructive board.invalid
ok "suite: stops after the first CRITICAL" [ "$(order)" = "functional concurrency durability " ]
ok "suite: CRITICAL exits 1" [ "$RC" = 1 ]
ok "suite record: CRITICAL verdict" out_has "$rec" "verdict: CRITICAL"
ok "suite record: the scripts after it are not run" out_has "$rec" "powerloss: not run (stopped after the CRITICAL in durability)"
SU "$tmp/su4.log" --destructive --soak-hours 3 board.invalid
ok "suite --destructive: diskfull, then powerloss --hard-reboot last" [ "$(order)" = "functional concurrency durability restart-load soak diskfull powerloss " ]
ok "suite --destructive: powerloss gets --hard-reboot" out_has "$tmp/suite-order" "powerloss --ctl xkmsctl --work $tmp/su/powerloss --hard-reboot board.invalid"
ok "suite --soak-hours: passed to soak" out_has "$tmp/suite-order" "--hours 3"
: >"$FAKE_SSH_LOG"
SU "$tmp/su5.log" --dry-run --destructive board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "suite --dry-run: runs nothing, contacts nothing" cond '[ "$RC" = 0 ] && [ ! -s "$tmp/suite-order" ] && [ ! -s "$FAKE_SSH_LOG" ]'
SU "$tmp/su6.log" --unseal-file "$tmp/u-644.pp" board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "suite: a bad unseal file is refused before anything runs" cond '[ "$RC" = 2 ] && [ ! -s "$tmp/suite-order" ]'

# fail closed: a record or a log that cannot be written stops the suite with
# FAIL (a directory in the way fails the write even for root)
# shellcheck disable=SC2016 # SU evaluates it
SU_PRE='mkdir "$tmp/su/suite-record.txt"' SU "$tmp/su-norec.log" board.invalid
ok "suite: an unwritable record exits 1" [ "$RC" = 1 ]
ok "suite: an unwritable record says so" out_has "$tmp/su-norec.log" "cannot save the run record"
ok "suite: an unwritable record runs nothing" [ ! -s "$tmp/suite-order" ]
# shellcheck disable=SC2016 # the stub evaluates it
STUB_HOOK_IN=durability STUB_HOOK='rm -f "$XKMS_WORK/suite-record.txt"; mkdir "$XKMS_WORK/suite-record.txt"' \
	SU "$tmp/su-recmid.log" board.invalid
ok "suite: a record lost mid-run exits 1" [ "$RC" = 1 ]
ok "suite: a record lost mid-run says so" out_has "$tmp/su-recmid.log" "cannot save the run record"
ok "suite: a record lost mid-run stops the suite" [ "$(grep -c . "$tmp/suite-order")" = 3 ]
# shellcheck disable=SC2016 # SU evaluates it
SU_PRE='mkdir "$tmp/su/functional.log"' SU "$tmp/su-nolog.log" board.invalid
ok "suite: an unwritable log exits 1" [ "$RC" = 1 ]
ok "suite: an unwritable log says so" out_has "$tmp/su-nolog.log" "cannot save the log of functional.sh"
ok "suite: an unwritable log prints FAIL" out_has "$tmp/su-nolog.log" "SUMMARY suite: FAIL"
ok "suite: an unwritable log stops the suite" [ "$(grep -c . "$tmp/suite-order")" = 1 ]
ok "suite: the record says the log was lost" out_has "$tmp/su/suite-record.txt" "functional: exit 0; its log could not be saved"

# --- the unseal deadline, on a clock the stubs move ------------------------------
# bi_unseal reads SECONDS. clock.sh makes it a plain variable, set from the
# file $CLOCK before every command, and the stub sleep adds to that file, so
# the machine's load changes no value here. The stub timeout notes the time and
# the limit of each attempt in $ATTEMPTS; an attempt that needs more than its
# limit ends at the limit with 124, as under the real timeout, unless
# LAX_TIMEOUT is set.
mkdir -p "$tmp/clockbin"
cat >"$tmp/clock.sh" <<'EOF'
unset SECONDS
set -o functrace
trap 'read -r SECONDS <"$CLOCK"' DEBUG
EOF
cat >"$tmp/clockbin/sleep" <<'EOF'
#!/bin/sh
read -r now <"$CLOCK"
echo $((now + $1)) >"$CLOCK"
EOF
cat >"$tmp/clockbin/timeout" <<'EOF'
#!/bin/sh
# timeout -k 2 <limit> <command...>
limit=$3
shift 3
read -r start <"$CLOCK"
echo "$start $limit" >>"$ATTEMPTS"
out=$("$@")
rc=$?
read -r end <"$CLOCK"
if [ -z "${LAX_TIMEOUT:-}" ] && [ "$end" -gt $((start + limit)) ]; then
	echo $((start + limit)) >"$CLOCK"
	exit 124
fi
printf '%s\n' "$out"
exit "$rc"
EOF
chmod +x "$tmp/clockbin/sleep" "$tmp/clockbin/timeout"
CL() { # CL <log> <deploy stub> <ready wait>: bi_unseal on the stub clock, from 0; set RC
	echo 0 >"$tmp/clock"
	: >"$tmp/attempts"
	CLOCK=$tmp/clock ATTEMPTS=$tmp/attempts PATH=$tmp/clockbin:$PATH \
		XKMS_DEPLOY=$2 XKMS_READY_WAIT=$3 XKMS_UNSEAL_FILE=$upf LB "$1" ". '$tmp/clock.sh'; bi_unseal"
}
attempts() { tr '\n' ',' <"$tmp/attempts"; } # "<start> <limit>," for each attempt
clock() { cat "$tmp/clock"; }

# the retries end at the deadline, not after a count: each attempt takes 2 s
# and finds no listener, and 1 s passes between two attempts
cat >"$tmp/slow-deploy" <<'EOF'
#!/bin/bash
sleep 2
echo "unseal: failed (no listener address for xkmsd)"
exit 1
EOF
chmod +x "$tmp/slow-deploy"
CL "$tmp/slow.log" "$tmp/slow-deploy" 11
ok "unseal retries: a board that never comes up fails" [ "$RC" != 0 ]
ok "unseal retries: give up at the deadline of 11 s (at $(clock) s)" [ "$(clock)" = 11 ]
ok "unseal retries: 4 attempts, each limited to the time left ($(attempts))" [ "$(attempts)" = "0 11,3 8,6 5,9 2," ]
ok "unseal retries: says it gave up" out_has "$tmp/slow.log" "the unseal gave up: xkmsd did not unseal within 11s after the restart"

# no attempt runs past the deadline. (a) a stalled ssh, under the real timeout
# and clock: the stub prints nothing and waits on a child, as the deploy waits
# on its ssh; the whole attempt, child included, must be gone at the deadline.
# A child that lives to its end says so in $STALL_END
cat >"$tmp/stall-deploy" <<'EOF'
#!/bin/bash
echo $$ >"$STALL_PIDS"
(sleep "${STALL_SECS:-40}"; echo outlived >"$STALL_END") &
echo $! >>"$STALL_PIDS"
wait
exit 1
EOF
chmod +x "$tmp/stall-deploy"
gave3="the unseal gave up: xkmsd did not unseal within 3s after the restart"
stopped="(the attempt was stopped at the deadline)"
not() { ! "$@"; }
pids_gone() { # pids_gone <file>: no pid in <file> runs any more (a zombie counts as gone)
	local p s n
	while read -r p; do
		n=0
		while [ -r "/proc/$p/stat" ] && read -r _ _ s _ <"/proc/$p/stat" 2>/dev/null && [ "$s" != Z ]; do
			[ "$n" -lt 10 ] || return 1
			n=$((n + 1))
			sleep 0.1
		done
	done <"$1"
}
ST() { # ST <log>: bi_unseal on the stalled stub, with a deadline of 10 s; set RC
	: >"$tmp/stall-pids"
	rm -f "$tmp/stall-end"
	STALL_PIDS=$tmp/stall-pids STALL_END=$tmp/stall-end XKMS_DEPLOY=$tmp/stall-deploy XKMS_READY_WAIT=10 \
		XKMS_UNSEAL_FILE=$upf LB "$1" 'bi_unseal'
}
stall_bounded() { # stall_bounded <log>: stopped at the deadline, before the child's end
	[ ! -e "$tmp/stall-end" ] && out_has "$1" "xkmsd did not unseal within 10s after the restart $stopped"
}
ST "$tmp/stall.log"
ok "unseal deadline, stalled ssh: fails" [ "$RC" != 0 ]
ok "unseal deadline, stalled ssh: stopped at the deadline, and says so" stall_bounded "$tmp/stall.log"
ok "unseal deadline, stalled ssh: the stub ran" [ "$(grep -c . "$tmp/stall-pids")" = 2 ]
ok "unseal deadline, stalled ssh: the stub and its child are gone" pids_gone "$tmp/stall-pids"

# (b) a success that comes after the deadline is not accepted: the attempt is
# stopped first; with a timeout that lets it run on, the re-check after the
# attempt rejects it
cat >"$tmp/late-deploy" <<'EOF'
#!/bin/bash
sleep 5
echo "unseal: barrier unsealed"
exit 0
EOF
chmod +x "$tmp/late-deploy"
CL "$tmp/late.log" "$tmp/late-deploy" 3
ok "unseal deadline, late success: fails" [ "$RC" != 0 ]
ok "unseal deadline, late success: one attempt, limited to 3 s ($(attempts))" [ "$(attempts)" = "0 3," ]
ok "unseal deadline, late success: says it was stopped at the deadline" out_has "$tmp/late.log" "$gave3 $stopped"
LAX_TIMEOUT=1 CL "$tmp/late-lax.log" "$tmp/late-deploy" 3
ok "unseal deadline, late success past a lax timeout: the attempt ran to its end" out_has "$tmp/late-lax.log" "unseal: barrier unsealed"
ok "unseal deadline, late success past a lax timeout: fails" [ "$RC" != 0 ]
ok "unseal deadline, late success past a lax timeout: says the success came too late" out_has "$tmp/late-lax.log" \
	"$gave3 (its success came after the deadline and is rejected)"

# (c) slow status answers: the board-side wait is an iteration count of about
# 3 s each here, so a wait of 3 needs 9 s
cat >"$tmp/slowst-deploy" <<'EOF'
#!/bin/bash
echo "$XKMS_HEALTH_WAIT" >>"$SLOWST_WAITS"
sleep $((XKMS_HEALTH_WAIT * 3))
echo "unseal: failed (no barrier status from https://192.0.2.10:8443 after ${XKMS_HEALTH_WAIT}s)"
exit 1
EOF
chmod +x "$tmp/slowst-deploy"
: >"$tmp/slowst-waits"
XKMS_HEALTH_WAIT=30 SLOWST_WAITS=$tmp/slowst-waits CL "$tmp/slowst.log" "$tmp/slowst-deploy" 3
ok "unseal deadline, slow status: fails" [ "$RC" != 0 ]
ok "unseal deadline, slow status: gives up at the deadline of 3 s (at $(clock) s)" [ "$(clock)" = 3 ]
ok "unseal deadline, slow status: says it gave up" out_has "$tmp/slowst.log" "$gave3"
ok "unseal deadline, slow status: the board-side wait is cut to the time left" [ "$(cat "$tmp/slowst-waits")" = 3 ]

# --- mutant: a lib.sh without the timeout must fail the stalled-ssh bound ---
mutlib=$tmp/lib-no-timeout.sh
libsrc=$(<"$lib")
printf '%s\n' "${libsrc//timeout -k 2 \"\$left\" /}" >"$mutlib"
# shellcheck disable=SC2016 # literal source text, not an expansion
ok "mutant: the attempt timeout was removed" out_lacks "$mutlib" 'timeout -k 2 "$left"'
# shellcheck disable=SC2016 # literal source text, not an expansion
ok "mutant: the source had it" out_has "$lib" 'timeout -k 2 "$left"'
reallib=$lib
lib=$mutlib
STALL_SECS=1 ST "$tmp/stall-mut.log"
lib=$reallib
ok "mutant: without the timeout, the stalled ssh is not stopped at the deadline" not stall_bounded "$tmp/stall-mut.log"

# --- mutant: a lib.sh without the unseal call must fail the re-sealing case ---
mut=$tmp/burnin-mutant
rm -rf "$mut"
cp -R "$here/scripts/xkms/burnin" "$mut"
grep -v 'bi_unseal || {' "$here/scripts/xkms/burnin/lib.sh" >"$mut/lib.sh"
ok "mutant: the unseal call was removed" [ "$(grep -c 'bi_unseal || {' "$mut/lib.sh")" = 0 ]
BU_DIR=$mut BU "$tmp/u-mut.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "mutant: without the unseal, the re-sealing durability case FAILs" [ "$RC" != 0 ]
unset XKMS_DEPLOY

# --- the socket route: --server names xkmsd's unix socket ----------------------
# docs/xkms-board/burn-in.md (Board client): with xkmsd's listeners on the
# board's network address only, the suite runs over /run/xkms/xkms.sock; the
# path reaches every script unchanged
SU "$tmp/su-sock.log" --server /run/xkms/xkms.sock --unseal-file "$upf" board.invalid
ok "suite --server <socket>: exits 0" [ "$RC" = 0 ]
ok "suite --server <socket>: passed unchanged to every script" [ "$(grep -c -- "--server /run/xkms/xkms.sock " "$tmp/suite-order")" = 5 ]
xbt_finish
