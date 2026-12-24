#!/usr/bin/env bash
# Tests of scripts/xkms/burnin/ against the fake board of
# test/xkms_board_tools_lib.sh: the private test keys the scripts make are gone
# at the end, after a failure and after INT, TERM or HUP, and an interrupted
# soak.sh or suite.sh stops what it started.
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"
unseal_board

# bash cannot trap a signal that was ignored when it started, as INT is in a
# background job of a script: the cases below would then prove nothing.
for sig in INT TERM HUP; do
	# shellcheck disable=SC2016 # $1 and $$ belong to the inner shell
	ok "setup: $sig is not ignored here (run this file in the foreground)" \
		[ "$(bash -c 'trap "echo y" "$1"; kill -"$1" $$' _ "$sig")" = y ]
done

# newrun: the stubs' records of one run, in a directory of its own: a client
# that outlives its script never reaches the next run.
nrun=0
newrun() {
	nrun=$((nrun + 1))
	export FAKE_SIG_DIR=$tmp/run.$nrun
	export FAKE_CTL_LOG=$FAKE_SIG_DIR/calls FAKE_CTL_KEYLOG=$FAKE_SIG_DIR/keys-made
	mkdir -p "$FAKE_SIG_DIR"
	: >"$FAKE_CTL_LOG"
	: >"$FAKE_CTL_KEYLOG"
}
burnin=$here/scripts/xkms/burnin
w=$tmp/bi # the work directory of every run

# The script under test keeps this process id, which the stub xkmsctl signals.
cat >"$tmp/wrap" <<'EOF'
#!/bin/sh
echo $$ >"$FAKE_SIG_DIR/pid"
exec "$@"
EOF
chmod +x "$tmp/wrap"

# Stub timeout: the host's, with every call listed in the run's directory.
cat >"$fakebin/timeout" <<'EOF'
#!/bin/sh
[ ! -d "${FAKE_SIG_DIR:-}" ] || echo "$*" >>"$FAKE_SIG_DIR/timeouts"
exec "${0%/*}/../hosttools/timeout" "$@"
EOF
chmod +x "$fakebin/timeout"

# K <log> [VAR=value...] <script> [args...]: a burn-in script with its
# certificates, on a new server and work directory; set RC and ENDED (the time
# in seconds). It leads its own process group, so a signal to the group never
# gets here. K_FILE is a file of the caller, put in the work directory first.
K() {
	local log=$1 vars=()
	shift
	while case $1 in *=*) true ;; *) false ;; esac; do vars+=("$1"); shift; done
	newrun
	rm -rf "$tmp/kms" "$w"
	mkdir -p "$tmp/kms" "$w"
	[ -z "${K_FILE:-}" ] || echo "the caller's own text" >"$w/$K_FILE"
	set +e
	env FAKE_KMS="$tmp/kms" XKMS_CTL=xkmsctl XKMS_WORK="$w" BI_WRITE_CERT=1 "${vars[@]}" \
		setsid "$tmp/wrap" "${K_DIR:-$burnin}/$1" "${@:2}" >"$log" 2>&1
	RC=$?
	set -e
	ENDED=$(date +%s)
}
made() { # made <file>...: each was written as a private key file
	local f
	for f; do grep -qxF -- "$w/$f" "$FAKE_CTL_KEYLOG" || return 1; done
}
gone() { # gone <file>...: none is in the work directory
	local f
	for f; do [ ! -e "$w/$f" ] || return 1; done
}
no_ca_key() { # no private CA key in the work directory
	local f
	for f in "$w"/*.ca.key; do [ ! -e "$f" ] || return 1; done
}
no_throwaway() { # no throwaway key of soak.sh on the fake server
	local f
	for f in "$tmp/kms"/bi-soak-*-t*; do [ ! -e "$f" ] || return 1; done
}
fired() { [ -e "$FAKE_SIG_DIR/fired.$1" ]; }
in_time() { # in_time <signal item>: the run ended at most 45 seconds after it
	[ $((ENDED - $(cat "$FAKE_SIG_DIR/fired.$1"))) -le 45 ]
}
no_func_key() { # no key of functional.sh on the fake server
	local f
	for f in "$tmp/kms"/bi-func-*; do [ ! -e "$f" ] || return 1; done
}
quiet() { # the clients make no call in the next 2 seconds
	local n
	n=$(wc -l <"$FAKE_CTL_LOG")
	sleep 2
	[ "$(wc -l <"$FAKE_CTL_LOG")" = "$n" ]
}

# --- a set with its certificate -------------------------------------------------
# On a slow host a short soak ends before its first throwaway key or its second
# board sample: it is then run again for longer, and the last run is checked.
soaked() { grep -q '^key generate bi-soak-.*-t[0-9]' "$FAKE_CTL_LOG" && [ "$(wc -l <"$w/samples")" -ge 2 ]; }
for secs in 3 30 120; do
	K "$tmp/soak.log" soak.sh --seconds "$secs" --sample-secs 1 board.invalid
	! soaked || break
done
ok "soak: exit 0" [ "$RC" = 0 ]
ok "soak: a CA key was made" made pre.ca.key
ok "soak: no CA key is left" no_ca_key
ok "soak: the CA certificate is kept" [ -s "$w/pre.ca.crt" ]
ok "soak: names its work directory" out_has "$tmp/soak.log" "work dir (ledgers, no key material): $w"
ok "soak: reaches its summary" out_has "$tmp/soak.log" "SUMMARY soak:"
ok "soak: throwaway keys were made" grep -q '^key generate bi-soak-.*-t[0-9]' "$FAKE_CTL_LOG"
ok "soak: no throwaway key is left on the server" no_throwaway
ok "soak: a normal end kills no client" out_lacks "$tmp/soak.log" "killing its process group"

K "$tmp/dur.log" durability.sh --keys 2 board.invalid
ok "durability: exit 0" [ "$RC" = 0 ]
ok "durability: the CA keys were made" made A.ca.key B.ca.key C.ca.key
ok "durability: no CA key is left" no_ca_key

newrun
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
FAKE_CTL_FAIL=generate-ca LB "$tmp/ws1.log" 'BI_WRITE_CERT=1; bi_write_set s 1 bi-x'
ok "write set, generate-ca fails: it wrote its key" made s.ca.key
ok "write set, generate-ca fails: says so" out_has "$tmp/ws1.log" "write s: generate-ca"
ok "write set, generate-ca fails: no CA key is left" no_ca_key

# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
LB "$tmp/ws2.log" 'BI_WRITE_CERT=1; echo crt >"$BI_WORK/s.ca.crt"; echo old >"$BI_WORK/s.ca.key"; bi_write_set s 1 bi-x'
ok "write set, a directory used again: the certificate is kept" [ "$(cat "$w/s.ca.crt")" = crt ]
ok "write set, a directory used again: no CA key is left" no_ca_key

# a copy whose bi_write_set keeps its keys must fail the check. (soak.sh also
# removes its key on exit, so durability.sh is the one to run.)
cp -R "$burnin" "$tmp/mut"
src=$(cat "$burnin/lib.sh")
# shellcheck disable=SC2016 # the text of lib.sh, not expanded here
printf '%s\n' "${src//'rm -f "$BI_WORK/$name.ca.key"'/:}" >"$tmp/mut/lib.sh"
# shellcheck disable=SC2016 # cond evaluates it
ok "mutant: the copy differs" cond '! cmp -s "$burnin/lib.sh" "$tmp/mut/lib.sh"'
K_DIR=$tmp/mut K "$tmp/mut.log" durability.sh --keys 2 board.invalid
ok "mutant: the keys were made" made A.ca.key B.ca.key C.ca.key
ok "mutant: a kept CA key is found" cond '! no_ca_key'

# --- functional.sh --------------------------------------------------------------
K "$tmp/fn.log" functional.sh
ok "functional: the private keys were made" made ca.key s.key c.key exported.bin
ok "functional: no private key is left" gone ca.key s.key c.key exported.bin refused.bin
ok "functional: the certificates are kept" [ -s "$w/ca.crt" -a -s "$w/s.crt" -a -s "$w/c.crt" ]
ok "functional: names its work directory" out_has "$tmp/fn.log" "work dir (test certificates, no key material): $w"
ok "functional: reaches its summary" out_has "$tmp/fn.log" "SUMMARY functional:"

for sig in INT TERM HUP; do
	for grp in "" 1; do
		n="functional, $sig${grp:+ to the group}"
		K "$tmp/fi.log" FAKE_SIG="$sig:cert:issue" FAKE_SIG_GROUP=$grp functional.sh
		ok "$n: the signal was sent" fired "$sig:cert:issue"
		ok "$n: exit 130" [ "$RC" = 130 ]
		ok "$n: the private keys were made" made ca.key s.key exported.bin
		ok "$n: no private key is left" gone ca.key s.key c.key exported.bin refused.bin
		ok "$n: no summary" out_lacks "$tmp/fi.log" "SUMMARY"
	done
done

# a second signal, just before the clean-up removes the first key file
K "$tmp/f2.log" FAKE_SIG="INT:cert:issue TERM:rm:ca.key" FAKE_SIG_GROUP=1 functional.sh
ok "functional, a second signal: both were sent" cond 'fired INT:cert:issue && fired TERM:rm:ca.key'
ok "functional, a second signal: exit 130" [ "$RC" = 130 ]
ok "functional, a second signal: the private keys were made" made ca.key s.key exported.bin
ok "functional, a second signal: no private key is left" gone ca.key s.key c.key exported.bin refused.bin
ok "functional, a second signal: no key is left on the server" no_func_key

# the clean-up, which no signal ends, waits 10 seconds at most for each delete
ok "functional, clean-up: a client gets 10 seconds" grep -q -- ' -k 5 10 .*cert delete' "$FAKE_SIG_DIR/timeouts"
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, clean-up: no client gets more" cond '! grep -- " -k 5 " "$FAKE_SIG_DIR/timeouts" | grep -qv -- " -k 5 10 "'
K "$tmp/f7.log" BI_CTL_TIMEOUT=9 functional.sh
ok "functional, clean-up: a lower limit is kept" grep -q -- ' -k 5 9 .*cert delete' "$FAKE_SIG_DIR/timeouts"

# a file of the caller with the name of a key: refused, and the file stays
for f in ca.key s.key c.key exported.bin refused.bin; do
	K_FILE=$f K "$tmp/fo.log" functional.sh
	ok "functional, the caller's $f: exit 2" [ "$RC" = 2 ]
	ok "functional, the caller's $f: is named" out_has "$tmp/fo.log" "$w/$f already exists"
	ok "functional, the caller's $f: stays as it was" [ "$(cat "$w/$f")" = "the caller's own text" ]
	# shellcheck disable=SC2016 # cond evaluates it
	ok "functional, the caller's $f: no key is made" cond '[ ! -s "$FAKE_CTL_KEYLOG" ] && ! grep -q generate "$FAKE_CTL_LOG"'
done

# No work directory can be made: nothing may be deleted, as the paths would be
# in the root directory. The stub rm lists its arguments and refuses them all.
for s in functional soak; do
	secs=()
	[ "$s" = functional ] || secs=(--seconds 1)
	K "$tmp/nw.log" XKMS_WORK= TMPDIR="$tmp/missing" FAKE_RM_LOG="$tmp/rm.$s" FAKE_RM_FAIL='*' \
		"$s.sh" "${secs[@]}" board.invalid
	ok "$s, no work directory: exit 2" [ "$RC" = 2 ]
	ok "$s, no work directory: says so" out_has "$tmp/nw.log" "cannot make a work directory in $tmp/missing"
	# shellcheck disable=SC2016 # cond evaluates it
	ok "$s, no work directory: no key is made" cond '[ ! -s "$FAKE_CTL_KEYLOG" ] && ! grep -q generate "$FAKE_CTL_LOG"'
	ok "$s, no work directory: nothing is deleted" [ ! -s "$tmp/rm.$s" ]
done
echo "a file" >"$tmp/afile"
K "$tmp/nw.log" XKMS_WORK="$tmp/afile" FAKE_RM_LOG="$tmp/rm.file" FAKE_RM_FAIL='*' functional.sh
ok "functional, --work is a file: exit 2" [ "$RC" = 2 ]
ok "functional, --work is a file: nothing is deleted" [ ! -s "$tmp/rm.file" ]

K "$tmp/fd.log" FAKE_CTL_FAIL=delete functional.sh
ok "functional, no delete works: the private keys were made" made ca.key s.key c.key exported.bin
ok "functional, no delete works: no private key is left" gone ca.key s.key c.key exported.bin refused.bin

# a client that ignores TERM, as those of the cleanup do, still ends in time
t0=$SECONDS
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
FAKE_CTL_SLOW=90 LB "$tmp/kt.log" 'trap "" TERM; BI_CTL_KILL=1 BI_CTL_TIMEOUT=1; bi_ctl key generate bi-x >/dev/null 2>&1'
ok "client timeout with TERM ignored: the call fails" [ "$RC" != 0 ]
ok "client timeout with TERM ignored: the client is killed in time" [ $((SECONDS - t0)) -lt 45 ]

# --- soak.sh interrupted --------------------------------------------------------
for sig in INT TERM HUP; do
	for grp in "" 1; do
		n="soak, $sig${grp:+ to the group}"
		K "$tmp/si.log" FAKE_SIG="$sig:key:delete" FAKE_SIG_GROUP=$grp \
			soak.sh --seconds 90 --sample-secs 60 board.invalid
		ok "$n: the signal was sent" fired "$sig:key:delete"
		ok "$n: exit 130" [ "$RC" = 130 ]
		ok "$n: ends within 45 seconds of the signal" in_time "$sig:key:delete"
		ok "$n: the clients have stopped" quiet
		ok "$n: a CA key was made, and none is left" cond 'made pre.ca.key && no_ca_key'
		# a client killed after its 10 seconds, on a slow host, may leave one
		# shellcheck disable=SC2016 # cond evaluates it
		ok "$n: no throwaway key is left on the server" \
			cond 'no_throwaway || out_has "$tmp/si.log" "killing its process group"'
	done
done

# --- suite.sh interrupted -------------------------------------------------------
# The first script signals the suite, or its group, and then ends well.
stubs=$tmp/stubs
mkdir -p "$stubs"
for s in functional concurrency durability restart-load soak; do
	cat >"$stubs/$s.sh" <<'EOF'
#!/bin/bash
n=$(basename "$0" .sh)
echo "$n" >>"$FAKE_SIG_DIR/order"
FAKE_STEP=$n fakesig
echo "SUMMARY $n: PASS checks=1 failed=0 critical=0"
EOF
	chmod +x "$stubs/$s.sh"
done
for grp in "" 1; do
	n="suite, INT${grp:+ to the group}"
	K "$tmp/su.log" XKMS_SUITE_DIR="$stubs" FAKE_SIG=INT:functional FAKE_SIG_GROUP=$grp suite.sh board.invalid
	ok "$n: the signal was sent" fired INT:functional
	ok "$n: the second script never starts" [ "$(cat "$FAKE_SIG_DIR/order")" = functional ]
	ok "$n: exit 130" [ "$RC" = 130 ]
done

xbt_finish
