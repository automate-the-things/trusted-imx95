#!/usr/bin/env bash
# Tests of scripts/xkms/burnin/ against the fake board and xkmsctl of
# test/xkms_board_tools_lib.sh: lib.sh, bi_restart, concurrency.sh, the
# writers' drain, diskfull.sh, and every script's --help and --dry-run.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# --- burn-in lib against the fake xkmsctl --------------------------------------
# generate is acknowledged, every follow-up call fails, and refused writes are
# notes only (BI_WRITE_FAIL_OK=1): the ids must still be owed
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
ackset='BI_WRITE_FAIL_OK=1; export FAKE_CTL_FAIL="encrypt sign get"; bi_write_set s 2 bi-x; unset FAKE_CTL_FAIL; cat "$(bi_ledger s)"'
LB "$tmp/l1.log" "$ackset; bi_verify_set s; bi_summary t"
ok "acknowledged create, failed follow-up: the id is in the ledger" out_has "$tmp/l1.log" "ack|bi-x-0|"
ok "acknowledged create, failed follow-up: so is the signing key" out_has "$tmp/l1.log" "ack|bi-x-1|"
ok "acknowledged create, failed follow-up: verify passes while the keys exist" [ "$RC" = 0 ]
LB "$tmp/l2.log" "$ackset; rm -f \"\$FAKE_KMS/bi-x-0\"; bi_verify_set s; bi_summary t"
ok "acknowledged key missing: verify FAILs" [ "$RC" != 0 ]
ok "acknowledged key missing: CRITICAL names it" out_has "$tmp/l2.log" "CRITICAL: acknowledged key bi-x-0 does not exist"

# --- bi_check's output file and the refused writes ------------------------------
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
LB "$tmp/ck.log" 'echo "own text" >"$BI_WORK/.last.out"; say() { echo "to stdout"; echo "to stderr" >&2; return 1; }
bi_check good true; bi_check bad say; cat "$BI_WORK/.last.out"; ls -A "$BI_WORK"; bi_summary t'
ok "bi_check: a FAIL shows both outputs" out_has "$tmp/ck.log" "FAIL bad: to stdout to stderr"
ok "bi_check: the caller's .last.out stays, and no other file is left" \
	[ "$(tail -n 3 "$tmp/ck.log")" = "own text
.last.out
SUMMARY t: FAIL checks=2 failed=1 critical=0" ]
mkdir -p "$tmp/nomk"
printf '#!/bin/sh\nexit 1\n' >"$tmp/nomk/mktemp"
chmod +x "$tmp/nomk/mktemp"
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
PATH="$tmp/nomk:$PATH" LB "$tmp/ck.log" 'bi_check good touch "$BI_WORK/ran"; bi_summary t'
ok "bi_check, no output file: FAIL says so" out_has "$tmp/ck.log" "FAIL good: not run, cannot make a file for its output in $tmp/bi"
ok "bi_check, no output file: the command does not run" [ ! -e "$tmp/bi/ran" ]
ok "bi_check, no output file: the summary counts it" out_has "$tmp/ck.log" "SUMMARY t: FAIL checks=1 failed=1 critical=0"
# a limit on the open files, from too low for either end of the output file to
# enough for both: with one end only, that end must be closed again
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
fdcase='full=$(ulimit -Sn)
nfd() { set -- /proc/$$/fd/*; echo $#; }
nfd >/dev/null; a=$(nfd)
for n in 10 11 12 13 14 15 16; do ulimit -Sn "$n"; bi_check "limit $n" true; ulimit -Sn "$full"; done
b=$(nfd); echo "open files: $a, then $b"; [ "$a" = "$b" ]'
LB "$tmp/ck.log" "$fdcase"
ok "bi_check, a limit on open files: some checks do not run" out_has "$tmp/ck.log" ": not run, cannot make a file for its output"
ok "bi_check, a limit on open files: others run" out_has "$tmp/ck.log" "PASS limit"
ok "bi_check, a limit on open files: none stays open" [ "$RC" = 0 ]
# a copy that does not close that one end must fail the check
src=$(cat "$lib")
# shellcheck disable=SC2016 # the text of lib.sh, not expanded here
noclose=${src//'[ -z "$bi_w" ] || exec {bi_w}>&-'/:}
ok "bi_check, mutant: the copy differs" [ "$noclose" != "$src" ]
printf '%s\n' "$noclose" >"$tmp/noclose.sh"
lib=$tmp/noclose.sh LB "$tmp/ck.log" "$fdcase"
ok "bi_check, mutant: the open files were counted" out_has "$tmp/ck.log" "open files: "
ok "bi_check, mutant: a file that stays open is found" [ "$RC" = 1 ]
for v in 0 1; do
	LB "$tmp/rw.log" "BI_WRITE_FAIL_OK=$v; export FAKE_CTL_FAIL=generate; bi_write_set s 2 bi-x; bi_summary t"
	want="SUMMARY t: PASS checks=0 failed=0 critical=0"
	[ "$v" = 1 ] || want="SUMMARY t: FAIL checks=2 failed=2 critical=0"
	ok "refused writes, BI_WRITE_FAIL_OK=$v: counted on the line before an unchanged SUMMARY" \
		[ "$(tail -n 2 "$tmp/rw.log")" = "refused writes: 2
$want" ]
done
LB "$tmp/rw.log" 'bi_write_set s 1 bi-x; bi_summary t'
ok "no refused write: no such line" out_lacks "$tmp/rw.log" "refused writes"

# --- the certificate of a write set ---------------------------------------------
CS() { # CS <log> <code>: a set with its certificate, <code>, then the verify; set RC
	# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
	LB "$1" 'BI_WRITE_CERT=1; bi_write_set s 1 bi-x; crt=$FAKE_KMS/.certs/bi-x-cert own=$BI_WORK/s.ca.crt
'"$2"'
bi_verify_set s; bi_summary t'
}
cert_lost() { [ "$RC" != 0 ] && out_has "$1" "CRITICAL: certificate bi-x-cert lost or changed" && out_has "$1" "critical=1"; }
CS "$tmp/cs.log" :
ok "certificate, unchanged: passes" [ "$RC" = 0 ]
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
{
	CS "$tmp/cs.log" 'rm -f "${own:?}"'
	ok "certificate, unchanged, no local file: passes" [ "$RC" = 0 ]
	CS "$tmp/cs.log" 'rm -f "${crt:?}"'
	ok "certificate, gone: CRITICAL" cert_lost "$tmp/cs.log"
	CS "$tmp/cs.log" 'rm -f "${crt:?}" "${own:?}"'
	ok "certificate, gone with the local file: CRITICAL" cert_lost "$tmp/cs.log"
	CS "$tmp/cs.log" ': >"${crt:?}"; : >"${own:?}"'
	ok "certificate, empty like the local file: CRITICAL" cert_lost "$tmp/cs.log"
	CS "$tmp/cs.log" 'echo other >"${crt:?}"'
	ok "certificate, changed: CRITICAL" cert_lost "$tmp/cs.log"
	CS "$tmp/cs.log" 'echo other >"${crt:?}"; echo other >"${own:?}"'
	ok "certificate, changed like the local file: CRITICAL" cert_lost "$tmp/cs.log"
	CS "$tmp/cs.log" 'eval "real_$(declare -f bi_ctl)"
bi_ctl() { real_bi_ctl "$@" && [ "$1 $2" != "cert get" ]; }
[ "$(bi_ctl cert get bi-x-cert)" = "$(cat "$crt")" ] && echo "the text is right"'
	ok "certificate, a get that prints it and fails: the text is right" out_has "$tmp/cs.log" "the text is right"
	ok "certificate, a get that prints it and fails: CRITICAL" cert_lost "$tmp/cs.log"
	# the set saves a certificate file that is there already
	LB "$tmp/cs.log" 'BI_WRITE_CERT=1; printf "a certificate" >"$BI_WORK/s.ca.crt"; bi_write_set s 1 bi-x
[ "$(wc -c <"$FAKE_KMS/.certs/bi-x-cert")" = 13 ] && echo "saved without a newline"; bi_verify_set s; bi_summary t'
	ok "certificate, no last newline: saved so" out_has "$tmp/cs.log" "saved without a newline"
	ok "certificate, no last newline: passes" [ "$RC" = 0 ]
}

# --- the error limit of the soak ------------------------------------------------
while IFS='|' read -r pct want; do
	# shellcheck disable=SC2016 # the code runs in the inner shell
	ok "bi_pct_x100 '$pct': ${want:-refused}" [ "$(bash -c '. "$1"; bi_pct_x100 "$2" || echo refused' _ "$lib" "$pct" 2>&1)" = "${want:-refused}" ]
done <<'EOF'
0.08|8
0.09|9
0.5|50
0.50|50
1|100
08|800
0|0
0.005|
0.125|
abc|
.5|
1.|
-1|
|
EOF
while IFS='|' read -r errs calls limit want; do
	# shellcheck disable=SC2016 # the code runs in the inner shell
	ok "bi_rate_within, $errs of $calls at $limit: $want" \
		[ "$(bash -c '. "$1"; if bi_rate_within "$2" "$3" "$(bi_pct_x100 "$4")"; then echo passes; else echo fails; fi' _ "$lib" "$errs" "$calls" "$limit" 2>&1)" = "$want" ]
done <<'EOF'
1|20000|0|fails
0|20000|0|passes
1|200|0.5|passes
2|200|0.5|fails
EOF

# --- the answer of a key get ----------------------------------------------------
# One case on each line: the status of the client, the expected status, the text.
kid=bi-tls-denied-x
cat >"$tmp/answers" <<EOF
1|0|error: key $kid not found
1|0|error: keystore: key not found
1|0|error: backend: key not found: $kid
1|0|Key Not Found
1|0|key $kid does not exist
1|0|error: no such key: $kid
1|0|error: no such key
1|0|no such key $kid
1|1|error: no such keystore
1|1|error: no such key file
1|1|no such key-store
0|3|{"id":"$kid"}
0|3|key $kid not found
124|2|
124|2|key $kid not found
137|2|key $kid not found
125|1|key $kid not found
126|1|key $kid not found
127|1|key $kid not found
255|1|key $kid not found
1|1|
1|1|404 page not found
1|1|xkmsctl: command not found
1|1|backend not found
1|1|$kid: file not found
1|1|key file not found
1|1|the page does not exist
1|1|monkey not found
1|1|key ${kid}2 not found
1|1|error: no such key: ${kid}2
1|1|key not found: ${kid}2
1|1|key not found: ${kid}-2
1|1|key not found: ${kid}_2
1|1|key not found: x$kid
1|0|key not found: "$kid".
1|1|connect: key not found
1|1|dial tcp: key not found
1|1|refused: key not found
1|1|timed out: key not found
1|1|unauthorised: key not found
1|1|permission denied: key not found
1|1|TLS: key not found
1|1|certificate: key not found
EOF
while IFS='|' read -r rc want text; do
	# shellcheck disable=SC2016 # the code runs in the inner shell
	ok "key answer, exit $rc, '$text': $want" [ "$(bash -c '. "$1"; bi_key_answer "$2" "$3" "$4"; echo $?' _ "$lib" "$rc" "$text" "$kid")" = "$want" ]
done <"$tmp/answers"
KA() { # KA <status>: bi_key_absent after a not-found text with that status; set RC
	LB "$tmp/ka.log" "bi_ctl() { echo 'error: key not found'; return $1; }; bi_key_absent bi-x"
}
KA 1
ok "bi_key_absent, not found: succeeds" [ "$RC" = 0 ]
KA 124
ok "bi_key_absent, a timeout after a not-found text: fails" [ "$RC" = 1 ]
ok "bi_key_absent, a timeout after a not-found text: says so" out_has "$tmp/ka.log" "no not-found answer for bi-x"
KA 0
ok "bi_key_absent, a key that is there: fails" [ "$RC" = 1 ]
ok "bi_key_absent, a key that is there: says so" out_has "$tmp/ka.log" "key bi-x still exists"

# --- bi_proc_sample prints two real numbers or fails ---------------------------
P=$tmp/procview
for p in 42 0 self ''; do # each has a full view, so only the MainPID decides
	mkdir -p "$P/proc/$p/fd"
	printf 'Name:\txkmsd\nVmRSS:\t   51200 kB\n' >"$P/proc/$p/status"
	: >"$P/proc/$p/fd/0"
	: >"$P/proc/$p/fd/1"
done
mkdir -p "$P/proc/43/fd" "$P/proc/44/fd" "$P/proc/45" "$P/proc/46/fd"
echo 'Name: xkmsd' >"$P/proc/43/status"
: >"$P/proc/43/fd/0"
echo 'VmRSS: 51200 kB' >"$P/proc/44/status"
echo 'VmRSS: 51200 kB' >"$P/proc/45/status"
: >"$P/proc/46/fd/0"
PS() { # PS <MainPID> [<code>]: bi_proc_sample against the view of that process; set RC
	LB "$tmp/ps.log" "BI_ROOT='$P'; ${2:-:}; bi_board() { systemctl() { echo '$1'; }; eval \"\$1\"; }; bi_proc_sample"
}
PS 42
ok "bi_proc_sample, a full view: succeeds" [ "$RC" = 0 ]
ok "bi_proc_sample, a full view: size and count" [ "$(cat "$tmp/ps.log")" = "51200 2" ]
# shellcheck disable=SC2016 # the code runs in LB's shell
lsfail='ls() { command ls "$@"; return 1; }'
PS 42 "$lsfail"
ok "bi_proc_sample, entries and an ls that fails: succeeds" [ "$RC" = 0 ]
ok "bi_proc_sample, entries and an ls that fails: size and count" [ "$(cat "$tmp/ps.log")" = "51200 2" ]
PS 44 "$lsfail"
ok "bi_proc_sample, no entry and an ls that fails: fails" [ "$RC" = 1 ]
ok "bi_proc_sample, no entry and an ls that fails: prints nothing" [ ! -s "$tmp/ps.log" ]
while IFS='|' read -r p what; do
	PS "$p"
	ok "bi_proc_sample, $what: fails" [ "$RC" = 1 ]
	ok "bi_proc_sample, $what: prints nothing" [ ! -s "$tmp/ps.log" ]
done <<'EOF'
43|no VmRSS
44|no descriptor
45|no descriptor directory
46|no status file
|no MainPID
0|MainPID 0
self|a MainPID that is no number
EOF

# --- bi_restart proves the restart happened ------------------------------------
R=$tmp/boardR
mkboard "$R"
echo 100 >"$R/run/pid"
mkdir -p "$R/proc/sys/kernel/random"
echo boot-0001 >"$R/proc/sys/kernel/random/boot_id"
export XKMS_FAKE_ROOT=$R XKMS_KILL_WAIT=0 XKMS_REBOOT_WAIT=0
RS() { # RS <log> <mode> [<fake-board flag>]: one bi_restart, RC from bi_summary
	rm -f "$R/run/restartfail" "$R/run/killfail" "$R/run/samepid"
	[ -z "${3:-}" ] || touch "$R/run/$3"
	echo active >"$R/run/state"
	LB "$1" "bi_check restart bi_restart $2; bi_summary t"
}
for mode in graceful kill9; do
	RS "$tmp/r-$mode.log" "$mode"
	ok "$mode restart with a new MainPID passes" [ "$RC" = 0 ]
	RS "$tmp/r-$mode-same.log" "$mode" samepid
	ok "$mode restart with an unchanged MainPID FAILs" [ "$RC" != 0 ]
	ok "$mode restart with an unchanged MainPID says so" out_has "$tmp/r-$mode-same.log" "MainPID is still"
done
RS "$tmp/r-gfail.log" graceful restartfail
ok "a failed systemctl restart FAILs" [ "$RC" != 0 ]
ok "a failed systemctl restart says so" out_has "$tmp/r-gfail.log" "systemctl restart xkmsd failed"
RS "$tmp/r-kfail.log" kill9 killfail
ok "a failed systemctl kill FAILs" [ "$RC" != 0 ]
# the fake board never reboots: sysrq writes land in the temp root, and the
# boot_id stays the same
# boot_id stays the same. Never run it against a lib.sh that would write the
# host's own /proc/sysrq-trigger.
if [ -n "$XKMS_FAKE_ROOT" ] && grep -q 'BI_ROOT/proc/sysrq-trigger' "$lib"; then
	RS "$tmp/r-hard.log" hard
	ok "a hard reboot with an unchanged boot_id FAILs" [ "$RC" != 0 ]
	ok "a hard reboot with an unchanged boot_id says so" out_has "$tmp/r-hard.log" "boot_id is still boot-0001"
	ok "the sysrq trigger went to the fake root" [ "$(cat "$R/proc/sysrq-trigger")" = b ]
else
	fail "hard reboot" "lib.sh does not keep sysrq inside XKMS_FAKE_ROOT; not run"
fi
unset XKMS_KILL_WAIT XKMS_REBOOT_WAIT

# --- concurrency.sh counts failed signs ----------------------------------------
CC() { # CC <log> [<FAKE_CTL_FAIL>]: concurrency.sh, 3 clients, 1 round; set RC
	rm -rf "$tmp/kms" "$tmp/bi"
	mkdir -p "$tmp/kms" "$tmp/bi"
	echo active >"$R/run/state"
	set +e
	FAKE_CTL_FAIL=${2:-} FAKE_KMS=$tmp/kms XKMS_CTL=xkmsctl XKMS_WORK=$tmp/bi \
		"$here/scripts/xkms/burnin/concurrency.sh" --clients 3 --rounds 1 board.invalid >"$1" 2>&1
	RC=$?
	set -e
}
CC "$tmp/cc-ok.log"
ok "concurrency: all signs verify, PASS" [ "$RC" = 0 ]
CC "$tmp/cc-fail.log" sign
ok "concurrency: every sign request fails, FAIL" [ "$RC" != 0 ]
ok "concurrency: the failed signs are counted" out_has "$tmp/cc-fail.log" "(3 failed)"
CC "$tmp/cc-bad.log" badsig
ok "concurrency: answers without a signature, FAIL" [ "$RC" != 0 ]
ok "concurrency: no client verified" out_has "$tmp/cc-bad.log" "(0 of 3)"
# the delete check needs xkmsctl's own not-found answer: an error is no proof
gone_check_failed() { # the delete check of a log has a FAIL line (its "acknowledged)" is followed by a colon)
	case $(cat "$1") in *"FAIL round 1: bi-cc-"*"gone after concurrent deletes ("*" acknowledged): "*) return 0 ;; *) return 1 ;; esac
}
ok "concurrency: a real not-found passes the delete check" out_has "$tmp/cc-ok.log" "gone after concurrent deletes ("
gone_check_not_failed() { ! gone_check_failed "$1"; }
ok "concurrency: the not-found delete check does not fail" gone_check_not_failed "$tmp/cc-ok.log"
FAKE_CTL_MISSING_ERR="dial tcp 192.0.2.1:8443: connect: connection refused" CC "$tmp/cc-conn.log"
ok "concurrency: a connection error on the delete read, FAIL" [ "$RC" != 0 ]
ok "concurrency: the delete check is the one that fails" gone_check_failed "$tmp/cc-conn.log"
ok "concurrency: the connection error text is reported" out_has "$tmp/cc-conn.log" "connection refused"
FAKE_CTL_KEEP=1 CC "$tmp/cc-keep.log"
ok "concurrency: a key still present after the deletes, FAIL" [ "$RC" != 0 ]
ok "concurrency: the still-present key is named" out_has "$tmp/cc-keep.log" "still exists"
# every acknowledged unique create is recorded with a key-bound proof, and a
# key replaced by another one with the same metadata is found by the verify
ledger_ids() { # <ledger> <kind>: the ids of the ledger's lines of that kind
	local k id
	while IFS='|' read -r k id _; do [ "$k" != "$2" ] || echo "$id"; done <"$1"
}
VS() { # VS <log> <ledger>: bi_verify_set on the ledger and keys a run left behind; set RC
	set +e
	FAKE_KMS=$tmp/kms XKMS_CTL=xkmsctl XKMS_WORK=$tmp/bi XKMS_BOARD=board.invalid BI_WRITE_CERT=0 \
		bash -c 'source "$1"; bi_verify_set "$2"; bi_summary t' _ "$lib" "$2" >"$1" 2>&1
	RC=$?
	set -e
}
CC "$tmp/cc-proof.log"
ok "concurrency proof: the run passes" [ "$RC" = 0 ]
ok "concurrency proof: every acked unique key has a proof line" [ "$(ledger_ids "$tmp/bi/ledger.uniq" sym | wc -l)" = "$(ledger_ids "$tmp/bi/ledger.uniq" ack | wc -l)" ]
ok "concurrency proof: there are acked unique keys" [ "$(ledger_ids "$tmp/bi/ledger.uniq" ack | wc -l)" -gt 0 ]
VS "$tmp/cc-vs-ok.log" uniq
ok "concurrency proof: the unchanged keys verify" [ "$RC" = 0 ]
# xkmsctl over xkmsd's unix socket prints the plaintext base64-encoded: that is
# the plaintext; the base64 of other bytes, or the plaintext with more text, is not
FAKE_CTL_DECRYPT=b64 VS "$tmp/cc-vs-b64.log" uniq
ok "concurrency proof: a base64 plaintext verifies" [ "$RC" = 0 ]
FAKE_CTL_DECRYPT=b64other VS "$tmp/cc-vs-b64other.log" uniq
ok "concurrency proof: the base64 of other bytes, FAIL" [ "$RC" != 0 ]
ok "concurrency proof: the base64 of other bytes is CRITICAL" out_has "$tmp/cc-vs-b64other.log" "acknowledged ciphertext no longer decrypts to its plaintext"
FAKE_CTL_DECRYPT=extra VS "$tmp/cc-vs-extra.log" uniq
ok "concurrency proof: the plaintext with more text, FAIL" [ "$RC" != 0 ]
ok "concurrency proof: the plaintext with more text is CRITICAL" out_has "$tmp/cc-vs-extra.log" "acknowledged ciphertext no longer decrypts to its plaintext"
mapfile -t acked_ids < <(ledger_ids "$tmp/bi/ledger.uniq" ack)
swapped=${acked_ids[0]:-}
[ -z "$swapped" ] || echo "mat-replaced" >"$tmp/kms/$swapped"
VS "$tmp/cc-vs-swap.log" uniq
ok "concurrency proof: replaced key material with the same metadata, FAIL" [ "$RC" != 0 ]
ok "concurrency proof: the replaced key is named CRITICAL" out_has "$tmp/cc-vs-swap.log" "CRITICAL"
ok "concurrency proof: and named by id" out_has "$tmp/cc-vs-swap.log" "key $swapped: acknowledged ciphertext no longer decrypts"
CC "$tmp/cc-noproof.log" encrypt
ok "concurrency proof: acked creates whose proof cannot be made, FAIL" [ "$RC" != 0 ]
ok "concurrency proof: the missing proofs are counted" out_has "$tmp/cc-noproof.log" "has a key-bound proof (3 without)"
# bi_plain_is, the check functional.sh's decrypts use: exact plaintext or
# exact base64 of it, never a substring of either
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
LB "$tmp/pi.log" 'for o in "secret-text" "c2VjcmV0LXRleHQ=" "secret-text and more" "x secret-text" "c2VjcmV0LXRleHQ=x" "c2VjcmV0LXRleA==" "c2VjcmV0" ""; do if bi_plain_is "$o" secret-text; then echo "Y|$o|"; else echo "N|$o|"; fi; done'
for o in "secret-text" "c2VjcmV0LXRleHQ="; do ok "bi_plain_is: '$o' is secret-text" out_has "$tmp/pi.log" "Y|$o|"; done
for o in "secret-text and more" "x secret-text" "c2VjcmV0LXRleHQ=x" "c2VjcmV0LXRleA==" "c2VjcmV0"; do
	ok "bi_plain_is: '$o' is not secret-text" out_has "$tmp/pi.log" "N|$o|"
done
ok "bi_plain_is: empty output is not secret-text" out_has "$tmp/pi.log" "N||"

# --- burn-in writers drain at a stop -------------------------------------------
# Every create takes FAKE_CTL_SLOW seconds to be answered after it succeeded,
# and restart-load.sh stops its writers about 2s in: each is mid-request then.
# A writer killed there would leave an answered create out of its ledger.
RL() { # RL <log> [<VAR=value>...]: restart-load.sh, 2 writers, 1 restart; set RC
	rm -rf "$tmp/kms" "$tmp/bi"
	mkdir -p "$tmp/kms" "$tmp/bi"
	: >"$tmp/ctl-acked"
	echo active >"$R/run/state"
	set +e
	env "${@:2}" FAKE_KMS="$tmp/kms" FAKE_CTL_ACKED="$tmp/ctl-acked" XKMS_CTL=xkmsctl XKMS_WORK="$tmp/bi" XKMS_KILL_WAIT=0 \
		"$here/scripts/xkms/burnin/restart-load.sh" --writers 2 --cycles 1 --gap-secs 1 board.invalid >"$1" 2>&1
	RC=$?
	set -e
	sleep 4 # a killed writer's xkmsctl would answer now, into no ledger
}
all_answered_in_ledger() { # every create xkmsctl answered is acknowledged in a ledger
	local id n=0
	while read -r id; do
		n=$((n + 1))
		grep -qxF "ack|$id||||" "$tmp"/bi/ledger.w* || { echo "answered but not in a ledger: $id"; return 1; }
	done <"$tmp/ctl-acked"
	[ "$n" -gt 0 ]
}
RL "$tmp/rl-drain.log" FAKE_CTL_SLOW=3
ok "drain: restart-load passes with a slow xkmsctl" [ "$RC" = 0 ]
ok "drain: every answered create is in a ledger" all_answered_in_ledger
ok "drain: no writer had to be killed" out_lacks "$tmp/rl-drain.log" "killing its process group"
# a writer stuck past the bounded wait is killed with its process group; its
# request is unknown, not lost
: >"$tmp/ctl-pids"
export FAKE_CTL_PIDS=$tmp/ctl-pids
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
LB "$tmp/hk.log" 'bi_write_set w1 1 bi-pre; export FAKE_CTL_SLOW=30; bi_spawn_writer w1 bi-hk; sleep 1; bi_stop_writers 1; bi_verify_set w1; bi_summary t'
unset FAKE_CTL_PIDS
pid_dead() { # <pid>: gone, or a zombie (killed, not yet reaped by init: kill -0 still answers)
	local s
	[ -r "/proc/$1/stat" ] || return 0
	{ read -r s <"/proc/$1/stat"; } 2>/dev/null || return 0
	s=${s##*) }
	case ${s%% *} in Z | X) return 0 ;; *) return 1 ;; esac
}
ctl_gone() { # every stub xkmsctl recorded in ctl-pids is dead, within a bounded wait
	local p t=0 alive
	[ -s "$tmp/ctl-pids" ] || return 1
	# The group kill is signalled before bi_stop_writers returns, but the
	# processes die and are reaped asynchronously: wait for the condition,
	# at most 10s, not for a fixed time.
	while [ "$t" -lt 100 ]; do
		alive=0
		while read -r p; do pid_dead "$p" || alive=1; done <"$tmp/ctl-pids"
		[ "$alive" = 0 ] && return 0
		t=$((t + 1))
		sleep 0.1
	done
	return 1
}
ok "hard kill: the stuck xkmsctl went with its writer's process group" ctl_gone
ok "hard kill: the writer is killed after the bounded wait" out_has "$tmp/hk.log" "killing its process group"
ok "hard kill: the in-flight create is unknown" out_has "$tmp/hk.log" "1 create(s) never acknowledged"
ok "hard kill: nothing is reported lost" out_lacks "$tmp/hk.log" CRITICAL
ok "hard kill: verify passes" [ "$RC" = 0 ]

# --- diskfull.sh must see the disk full ----------------------------------------
# The fake board's filesystem has 1000 KiB free; the filler goes in its
# state directory, and the stub xkmsctl reports no space after N creates
# (BI_WRITE_CERT=0: no certificate, whose ledger entry the counts below leave out).
DF() { # DF <log> [<VAR=value>...]: diskfull.sh on the fake board; set RC
	rm -rf "$tmp/kms" "$tmp/bi"
	mkdir -p "$tmp/kms" "$tmp/bi"
	echo active >"$R/run/state"
	set +e
	env FAKE_DF_FREE=1000 "${@:2}" FAKE_KMS="$tmp/kms" XKMS_CTL=xkmsctl XKMS_WORK="$tmp/bi" BI_WRITE_CERT=0 \
		"$here/scripts/xkms/burnin/diskfull.sh" --keys 2 --max-writes 30 --attempts 2 board.invalid >"$1" 2>&1
	RC=$?
	set -e
}
DF "$tmp/df-ok.log" FAKE_CTL_NOSPACE_AFTER=4
ok "diskfull: no space after 4 writes passes" [ "$RC" = 0 ]
ok "diskfull: the no-space write is named" out_has "$tmp/df-ok.log" "xkmsd reported no space at write 5"
ok "diskfull: the writes before it are verified" out_has "$tmp/df-ok.log" "PASS verify full: 12 ledger entries intact"
ok "diskfull: writes work again" out_has "$tmp/df-ok.log" "PASS writes work again once space is free (5 of 5)"
ok "diskfull: the filler is gone" [ ! -e "$R/var/lib/xkms/.burnin-filler" ]
DF "$tmp/df-never.log"
ok "diskfull: a daemon never out of space FAILs" [ "$RC" != 0 ]
ok "diskfull: says the disk was never full" out_has "$tmp/df-never.log" "the disk was never full: 30 writes went by"
ok "diskfull: the filler is gone after a FAIL" [ ! -e "$R/var/lib/xkms/.burnin-filler" ]
DF "$tmp/df-root.log" FAKE_CTL_NOSPACE_AFTER=1 FAKE_DF_RESERVED=500 FAKE_UNIT_USER=root
ok "diskfull: a root xkmsd gets the reserved blocks filled too" out_has "$tmp/df-root.log" "(1244 KiB, 256 KiB left to xkmsd)"
ok "diskfull: the reserved blocks are reported" out_has "$tmp/df-root.log" "it can use the 500 KiB reserved for root"
DF "$tmp/df-user.log" FAKE_CTL_NOSPACE_AFTER=1 FAKE_DF_RESERVED=500 FAKE_UNIT_USER=xkms
ok "diskfull: a non-root xkmsd leaves the reserved blocks" out_has "$tmp/df-user.log" "(744 KiB, 256 KiB left to xkmsd)"
ok "diskfull: and says so" out_has "$tmp/df-user.log" "the 500 KiB reserved for root are not its to use"
# A create that succeeds but answers after 26 s (under the 30 s timeout) is
# owed like any other: it must be acked in the ledger and verified, and is
# reported as SLOW, not as hung or lost.
DF "$tmp/df-slow.log" FAKE_CTL_NOSPACE_AFTER=4 FAKE_CTL_SLOW=26 'FAKE_CTL_SLOW_MATCH=*-full-1'
slow_id=$(cd "$tmp/kms" && echo bi-df-*-full-1)
ok "diskfull slow: passes" [ "$RC" = 0 ]
ok "diskfull slow: the slow create is acked in the ledger" out_has "$tmp/bi/ledger.full" "ack|$slow_id|"
ok "diskfull slow: reported as SLOW" out_has "$tmp/df-slow.log" "SLOW: create $slow_id took"
ok "diskfull slow: not counted as hung" out_has "$tmp/df-slow.log" "0 hung, 1 slow"
ok "diskfull slow: every acked write verified" out_has "$tmp/df-slow.log" "PASS verify full: 12 ledger entries intact"
# key material replaced by another key that keeps the metadata (the stub's
# key get answers from the id alone): the proof recorded at the ack must fail
ok "diskfull proof: the ledger has one proof per ack" [ "$(ledger_ids "$tmp/bi/ledger.full" sym | wc -l)" = "$(ledger_ids "$tmp/bi/ledger.full" ack | wc -l)" ]
VS "$tmp/df-vs-ok.log" full
ok "diskfull proof: the unchanged keys verify" [ "$RC" = 0 ]
mapfile -t acked_ids < <(ledger_ids "$tmp/bi/ledger.full" ack)
swapped=${acked_ids[0]:-}
[ -z "$swapped" ] || echo "mat-replaced" >"$tmp/kms/$swapped"
VS "$tmp/df-vs-swap.log" full
ok "diskfull proof: replaced key material with the same metadata, FAIL" [ "$RC" != 0 ]
ok "diskfull proof: the replaced key is named CRITICAL" out_has "$tmp/df-vs-swap.log" "CRITICAL"
ok "diskfull proof: and named by id" out_has "$tmp/df-vs-swap.log" "key $swapped: acknowledged ciphertext no longer decrypts"
DF "$tmp/df-noproof.log" FAKE_CTL_NOSPACE_AFTER=4 FAKE_CTL_FAIL=encrypt
ok "diskfull proof: acked creates whose proof cannot be made, FAIL" [ "$RC" != 0 ]
ok "diskfull proof: says the durability cannot be checked" out_has "$tmp/df-noproof.log" "no key-bound proof could be made"

# --- burn-in scripts: --help and --dry-run ------------------------------------
for s in "$here"/scripts/xkms/burnin/*.sh; do
	[ -e "$s" ] || continue
	n=$(basename "$s")
	# board-ctl.sh is the --ctl stand-in, tested in xkms_burnin_ctl_test.sh
	[ "$n" != board-ctl.sh ] || continue
	[ "$n" = lib.sh ] && continue
	set +e
	"$s" --help >"$tmp/h.log" 2>&1
	rc=$?
	set -e
	ok "burn-in $n --help exits 0" [ "$rc" = 0 ]
	ok "burn-in $n --help prints usage" out_has "$tmp/h.log" "usage:"
	: >"$FAKE_SSH_LOG"
	set +e
	"$s" --dry-run board.invalid >"$tmp/dr.log" 2>&1
	rc=$?
	set -e
	ok "burn-in $n --dry-run exits 0" [ "$rc" = 0 ]
	ok "burn-in $n --dry-run prints a plan" out_has "$tmp/dr.log" "plan:"
	ok "burn-in $n --dry-run never calls ssh" [ ! -s "$FAKE_SSH_LOG" ]
done

# soak.sh takes an error limit from 0 to 100; leading zeros are decimal.
pct_run() { # pct_run <limit>: the plan of a soak with it; the status is in rc
	rc=0
	"$here/scripts/xkms/burnin/soak.sh" --dry-run --max-error-pct "$1" board.invalid >"$tmp/pct.log" 2>&1 || rc=$?
}
for p in 123456789012345678901234567890 18446744073709551617 101 100.01 0101 -1 000000000005; do
	pct_run "$p"
	ok "soak --max-error-pct $p: a usage error" [ "$rc" = 2 ]
	ok "soak --max-error-pct $p: says why" out_has "$tmp/pct.log" "--max-error-pct takes a number from 0 to 100 with at most two decimals, got '$p'"
done
for p in 0 100 100.00 99.99 08 010 0100; do
	pct_run "$p"
	ok "soak --max-error-pct $p: accepted" [ "$rc" = 0 ]
	ok "soak --max-error-pct $p: is in the plan" out_has "$tmp/pct.log" "FAIL above $p% errors"
done
ok "bi_pct_x100 010: read as decimal" [ "$(bash -c '. "$1"; bi_pct_x100 010' _ "$here/scripts/xkms/burnin/lib.sh")" = 1000 ]

# No script keeps a private key in the work directory, and each says so.
for n in durability powerloss diskfull restart-load concurrency soak; do
	ok "burn-in $n.sh: the summary says no key material" out_has "$here/scripts/xkms/burnin/$n.sh" "work dir (ledgers, no key material)"
done
for s in "$here"/scripts/xkms/burnin/*.sh; do
	ok "burn-in ${s##*/}: names no private test CA keys" out_lacks "$s" "private test CA keys"
done
ok "concurrency: its work directory holds no CA key" out_has "$tmp/cc-ok.log" "work dir (ledgers, no key material)"

xbt_finish
