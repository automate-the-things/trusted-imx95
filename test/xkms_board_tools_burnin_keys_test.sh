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

own_text="the caller's own text"
# K <log> [VAR=value...] <script> [args...]: a burn-in script with its
# certificates, on a new server and work directory; set RC and ENDED (the time
# in seconds). It leads its own process group, so a signal to the group never
# gets here. K_FILE is a file of the caller, put in the work directory first.
# K_TEXT is its text, when a test needs one.
# K_KEY and K_CERT are the names of a key and a certificate already on the server.
K() {
	local log=$1 vars=()
	shift
	while case $1 in *=*) true ;; *) false ;; esac; do vars+=("$1"); shift; done
	newrun
	rm -rf "$tmp/kms" "$w"
	mkdir -p "$tmp/kms" "$w"
	[ -z "${K_FILE:-}" ] || echo "${K_TEXT:-$own_text}" >"$w/$K_FILE"
	[ -z "${K_KEY:-}" ] || echo "older key" >"$tmp/kms/$K_KEY"
	[ -z "${K_CERT:-}" ] || { mkdir "$tmp/kms/.certs" && echo "older certificate" >"$tmp/kms/.certs/$K_CERT"; }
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

ok "soak: the same PID before and after passes" grep -qxF "PASS xkmsd did not restart during the soak (pid $(cat "$R/run/pid") -> $(cat "$R/run/pid"))" "$tmp/soak.log"

# the error limit is read before the first call
for p in abc "" 0.005; do
	K "$tmp/pct.log" soak.sh --seconds 1 --max-error-pct "$p" board.invalid
	ok "soak, --max-error-pct '$p': exit 2" [ "$RC" = 2 ]
	ok "soak, --max-error-pct '$p': says why" out_has "$tmp/pct.log" "--max-error-pct takes a number from 0 to 100 with at most two decimals, got '$p'"
	ok "soak, --max-error-pct '$p': no call is made" [ ! -s "$FAKE_CTL_LOG" ]
done
# On a slow host the second can end before a client's first call, so that no
# call has failed: the soak is then run again for longer, and the last run is
# checked. The encrypt calls that write the key set do not count.
encrypted() { grep -q '^key encrypt bi-soak-.*-aes soak-' "$FAKE_CTL_LOG"; }
for p in 0.08 100; do
	want=FAIL
	[ "$p" != 100 ] || want=PASS
	for secs in 1 30 120; do
		K "$tmp/pct.log" FAKE_CTL_FAIL=encrypt soak.sh --seconds "$secs" --sample-secs 1 --max-error-pct "$p" board.invalid
		! encrypted || break
	done
	ok "soak, failed calls at $p%: $want" grep -q "^$want error rate [1-9][0-9]*/[1-9][0-9]* within $p%" "$tmp/pct.log"
done

# a work directory with the samples of an earlier run
old=$(for ((i = 0; i < 2000; i++)); do echo "sign 1 1"; done)
for secs in 3 30 120; do
	K_FILE=lat.9 K_TEXT=$old K "$tmp/lat.log" soak.sh --seconds "$secs" --sample-secs 1 board.invalid
	! soaked || break
done
ok "soak, samples of an earlier run: exit 0" [ "$RC" = 0 ]
ok "soak, samples of an earlier run: they are not counted" grep -q '^op sign .* errors=0 ' "$tmp/lat.log"
ok "soak, samples of an earlier run: they stay" [ "$(cat "$w/lat.9")" = "$old" ]

# PIDK <log> <before> <after>: a soak whose board gives these MainPIDs; the
# client writes the second one when the soak makes its signature key.
cat >"$tmp/pidctl" <<'EOF'
#!/bin/bash
case " $* " in *" key generate bi-soak-"*"-sig "*) printf '%s' "$PID_AFTER" >"$XKMS_FAKE_ROOT/run/pid" ;; esac
exec xkmsctl "$@"
EOF
chmod +x "$tmp/pidctl"
# what /proc shows of PID 100: good has a memory size and descriptors, norss no
# memory size, nofds no descriptor, nodir no list of them
for v in good norss nofds nodir; do
	mkdir -p "$R/proc/view.$v/fd"
	printf 'Name:\txkmsd\nVmRSS:\t   51200 kB\n' >"$R/proc/view.$v/status"
	touch "$R/proc/view.$v/fd/0" "$R/proc/view.$v/fd/1"
done
printf 'Name:\txkmsd\n' >"$R/proc/view.norss/status"
rm -f "$R/proc/view.nofds/fd/0" "$R/proc/view.nofds/fd/1"
rm -rf "$R/proc/view.nodir/fd"
ln -sfn view.good "$R/proc/100"
PIDK() {
	printf '%s' "$2" >"$R/run/pid"
	K "$1" XKMS_CTL="$tmp/pidctl" PID_AFTER="$3" soak.sh --seconds 1 --sample-secs 1 board.invalid
	echo 100 >"$R/run/pid"
}
for p in "" 0; do
	PIDK "$tmp/pid.log" "$p" "$p"
	ok "soak, PID '$p' before and after: exit 1" [ "$RC" = 1 ]
	ok "soak, PID '$p' before and after: the reading is named" out_has "$tmp/pid.log" "FAIL cannot read xkmsd's PID before the soak (MainPID '$p')"
	ok "soak, PID '$p' before and after: no key is made" [ ! -s "$FAKE_CTL_KEYLOG" ]
	PIDK "$tmp/pid.log" 100 "$p"
	ok "soak, PID '$p' after: exit 1" [ "$RC" = 1 ]
	ok "soak, PID '$p' after: the reading is named" out_has "$tmp/pid.log" "FAIL cannot read xkmsd's PID after the soak (MainPID '$p', before it 100)"
done
PIDK "$tmp/pid.log" 100 101
ok "soak, a changed PID: exit 1" [ "$RC" = 1 ]
ok "soak, a changed PID: the check fails" out_has "$tmp/pid.log" "FAIL xkmsd did not restart during the soak (pid 100 -> 101)"

# SMP <log> <first> <later>: a soak whose first board sample has the one view of
# PID 100, and every later one the other; "noanswer": the board does not answer.
# It is run again for longer when a slow host gave it one sample.
mkdir -p "$tmp/smp"
cat >"$tmp/smp/ssh" <<'EOF'
#!/bin/bash
case $* in
*VmRSS*)
	v=$SMP_LATER
	[ -e "$FAKE_SIG_DIR/sampled" ] || v=$SMP_FIRST
	: >"$FAKE_SIG_DIR/sampled"
	[ "$v" != noanswer ] || exit 255
	ln -sfn "view.$v" "$XKMS_FAKE_ROOT/proc/100"
	;;
esac
exec "${0%/*}/../fakebin/ssh" "$@"
EOF
chmod +x "$tmp/smp/ssh"
SMP() {
	local secs
	for secs in 3 30 120; do
		K "$1" PATH="$tmp/smp:$PATH" SMP_FIRST="$2" SMP_LATER="$3" soak.sh --seconds "$secs" --sample-secs 1 board.invalid
		[ "$(wc -l <"$w/samples")" -lt 2 ] || break
	done
	ln -sfn view.good "$R/proc/100"
}
no_reading() { # no_reading <log> <which>: that one FAIL, and no growth check
	[ "$RC" = 1 ] && [ "$(grep -c '^FAIL ' "$1")" = 1 ] && out_lacks "$1" " growth within " &&
		out_has "$1" "FAIL no memory size and descriptor count in the $2 board sample"
}
SMP "$tmp/smp.log" good good
ok "soak, two good samples: exit 0" [ "$RC" = 0 ]
ok "soak, two good samples: the memory check passes" out_has "$tmp/smp.log" "PASS RSS growth within 20%"
ok "soak, two good samples: the descriptor check passes" out_has "$tmp/smp.log" "PASS descriptor growth within 20"
ok "soak, two good samples: both values are read" out_has "$tmp/smp.log" "daemon: RSS 51200 -> 51200 KiB, descriptors 2 -> 2 over"
for v in norss nofds nodir noanswer; do
	SMP "$tmp/smp.log" "$v" good
	ok "soak, first sample $v: one FAIL names it" no_reading "$tmp/smp.log" first
	SMP "$tmp/smp.log" good "$v"
	ok "soak, last sample $v: one FAIL names it" no_reading "$tmp/smp.log" last
done
SMP "$tmp/smp.log" norss noanswer
ok "soak, neither sample has a reading: one FAIL names both" no_reading "$tmp/smp.log" "first and the last"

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
ok "functional, clean-up: a client gets 10 seconds" grep -q -- ' -k 5 10 .*key delete' "$FAKE_SIG_DIR/timeouts"
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, clean-up: no client gets more" cond '! grep -- " -k 5 " "$FAKE_SIG_DIR/timeouts" | grep -qv -- " -k 5 10 "'
K "$tmp/f7.log" BI_CTL_TIMEOUT=9 functional.sh
ok "functional, clean-up: a lower limit is kept" grep -q -- ' -k 5 9 .*cert delete' "$FAKE_SIG_DIR/timeouts"

# a file of the caller with the name of a key or a certificate: refused, and the
# file stays
for f in ca.key s.key c.key exported.bin refused.bin ca.crt s.crt c.crt; do
	would=delete
	[ "${f%.crt}" = "$f" ] || would=replace
	K_FILE=$f K "$tmp/fo.log" functional.sh
	ok "functional, the caller's $f: exit 2" [ "$RC" = 2 ]
	ok "functional, the caller's $f: is named" out_has "$tmp/fo.log" "$w/$f already exists, and this script would $would it"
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

# Stub client before the stub xkmsctl. CLEAN says what its deletes do in the
# clean-up, which begins after the last check (ca crl) or a signal: hang, slow,
# hangget (they fail, and the next question gets no answer) or gone (they work,
# with a failure as the answer). CLEAN=fail: no delete works in the whole run;
# CLEAN=fail1: only that of the first key fails. CLEAN=askhang, certfail or
# certhang: the question about a key or a certificate hangs or fails. It also
# answers what the stub xkmsctl does not know, so that a normal run passes;
# NOCOPY=1: except the copy. OTHER=<name>: another client makes that object just
# before its create, which is refused. CUT=<name>: the client is killed after the
# create of that object, before its answer.
# CLEAN=certother: the question about a certificate is answered for a longer name.
# ODD=<call>:<answer> gives one call another answer, once: the get of the missing
# key (missing), the get after the delete (delete), the export that must be
# refused of the P-256 key (export) or the AES key (exportaes), the verify of
# another payload (verify), the decrypt with a changed tag (tag), the list of the
# certificates (certlist), the status (status), or the question about the
# certificate after its save (certsaved) or after its delete (certdeleted).
cat >"$tmp/cleanctl" <<'EOF'
#!/bin/bash
d=$FAKE_SIG_DIR
case "${ODD%%:*} $*" in
"missing key get "*-nonexistent | "export key export "*"-p256 "* | "exportaes key export "*"-aes "* | \
	"verify key verify "*"-p256 other-payload "* | "tag key decrypt "*"-aes "*" --tag A" | \
	"certlist cert list" | "status status") odd=1 ;;
"delete key get "*-ed) ! grep -qxF "key delete $3" "$FAKE_CTL_LOG" || odd=1 ;;
"certsaved cert exists "*-cert) ! grep -qF "cert save $3 " "$FAKE_CTL_LOG" || odd=1 ;;
"certdeleted cert exists "*-cert) ! grep -qxF "cert delete $3" "$FAKE_CTL_LOG" || odd=1 ;;
esac
if [ -n "${odd:-}" ] && (set -C; : >"$d/odd") 2>/dev/null; then
	[ "${ODD#*:}" != second ] || { basename "$FAKE_KMS"/.certs/*-cert2; exit 0; }
	case ${ODD#*:} in
	longer) echo "certificate ${3}2 exists"; exit 0 ;;
	longergone) echo "certificate ${3}2 does not exist"; exit 0 ;;
	esac
	case ${ODD#*:} in
	hang) exec sleep 120 ;;
	texthang) echo "error: $1: not supported"; exec sleep 120 ;;
	exit255) exit 255 ;;
	named) echo "error: $2 failed for key $3" ;;
	tls) echo "error: remote error: tls: protocol version not supported" ;;
	plain) echo "error: $1: not supported" ;;
	conn) echo "error: failed to $2: dial tcp 192.0.2.1:8443: connect: connection refused" ;;
	asym) echo "error: failed to export: export not allowed for asymmetric keys" ;;
	missing) echo "error: failed to export: key $3 not found" ;;
	file) echo "key" >"$4"; echo "key text of the client"; echo "error: key $3 is not exportable" ;;
	accept) echo "key text of the client" ;;
	esac >&2
	[ "${ODD#*:}" != accept ] || exit 0
	exit 1
fi
case "$1 $2" in
"key generate") n=$3 f=$FAKE_KMS/$3 ;;
"key copy") n=$4 f=$FAKE_KMS/$4 ;;
"cert save") n=$3 f=$FAKE_KMS/.certs/$3 ;;
*) n="" ;;
esac
if [ -n "$n" ] && [ "$n" = "${OTHER:-}" ]; then
	mkdir -p "${f%/*}"
	echo "another client's" >"${f:?}"
	echo "error: $n already exists" >&2
	exit 1
fi
if [ -n "$n" ] && [ "$n" = "${CUT:-}" ]; then
	xkmsctl "$@"
	kill -KILL $$
fi
case "$CLEAN $*" in
"askhang key get "* | "certhang cert exists "*) exec sleep 120 ;;
"certother cert exists "*) echo "certificate ${3}2 does not exist"; exit 0 ;;
"certfail cert exists "*) echo "error: exists failed" >&2; exit 1 ;;
esac
case " $* " in
" key copy "*)
	[ -z "${NOCOPY:-}" ] || exit 1
	echo "$*" >>"$FAKE_CTL_LOG"
	exec cp "$FAKE_KMS/$3" "$FAKE_KMS/$4"
	;;
*" key encrypt-asym "*) exec xkmsctl key encrypt "${@: -2}" ;;
*" key decrypt "*" --tag A ") exit 1 ;;
" key rotate "* | " algorithms " | " backends list " | " status " | " ca bundle ") exit 0 ;;
esac
case " $* " in *" ca crl "*) date +%s >"$d/fired.end" ;; esac
case " $* " in
*" delete "*)
	[ "$CLEAN" != fail ] || { echo "error: delete failed" >&2; exit 1; }
	[ "$CLEAN" != fail1 ] || case $* in *-p256) echo "error: delete failed" >&2; exit 1 ;; esac
	for f in "$d"/fired.*; do
		[ -e "$f" ] || continue
		echo "$*" >>"$d/clean-deletes"
		case $CLEAN in
		hang) exec sleep 120 ;;
		slow) sleep 8 ;;
		hangget) echo "error: delete failed" >&2; exit 1 ;;
		gone) xkmsctl "$@"; echo "error: delete failed" >&2; exit 1 ;;
		esac
		break
	done
	;;
*" key get "*)
	# the child keeps the output open when this process is killed
	[ "$CLEAN" != hangget ] || [ ! -e "$d/clean-deletes" ] || { sleep 120; exit 1; }
	;;
*" ca crl "*) exit 0 ;;
esac
exec xkmsctl "$@"
EOF
chmod +x "$tmp/cleanctl"
FC() { # FC <log> <CLEAN> [VAR=value...]: functional.sh with that client and the prefix $b
	K "$1" XKMS_CTL="$tmp/cleanctl" CLEAN="$2" "${@:3}" functional.sh --prefix "$b"
}
clean_line() { # clean_line <log> <text>: the one line of the clean-up is this text
	[ "$(grep '^clean-up:' "$1")" = "clean-up: $2" ]
}
ndel() { wc -l <"$FAKE_SIG_DIR/clean-deletes"; }
b=bi-func-t
rest="key $b-p384, key $b-rsa, key $b-aes, key $b-rsae, key $b-rot, key $b-src, key $b-copy, key $b-exp, certificate $b-cert2"

asked_first() { # each name made on the server was asked for before that
	local a verb id x seen=" " n=0
	while read -r a verb id x _; do
		case "$a $verb" in
		"key get" | "cert exists") seen="$seen$a:$id " ;;
		"key generate" | "cert save" | "key copy")
			[ "$verb" != copy ] || id=$x
			n=$((n + 1))
			case $seen in *" $a:$id "*) ;; *) echo "not asked for: $a $id"; return 1 ;; esac
			;;
		esac
	done <"$FAKE_CTL_LOG"
	[ "$n" = 12 ]
}
FC "$tmp/fc.log" none
ok "functional, clean-up: a normal run exits 0" [ "$RC" = 0 ]
ok "functional: asks for each of its 12 names before it makes them" asked_first
ok "functional, clean-up: a normal run has no line" out_lacks "$tmp/fc.log" "clean-up:"
ok "functional, clean-up: a normal run leaves no key" no_func_key
ok "functional, clean-up: reaches its summary" out_has "$tmp/fc.log" "SUMMARY functional:"

# a refusal must be the server's own answer
one_fail() { # one_fail <log> <check> <text>: that is the only FAIL, and it was the odd call
	[ -e "$FAKE_SIG_DIR/odd" ] && [ "$RC" = 1 ] && [ "$(grep -c '^FAIL ' "$1")" = 1 ] && out_has "$1" "FAIL $2: $3"
}
for c in missing delete export exportaes verify tag; do
	case $c in
	missing) n="key get of a missing key fails" ;;
	delete) n="key delete, then get fails" ;;
	export | exportaes) n="key export of a non-exportable key is refused" ;;
	verify) n="sign, verify and refuse a wrong payload: p256" ;;
	tag) n="aes encrypt, decrypt and refuse a bad tag" ;;
	esac
	ok "functional, $n: the normal answer passes" grep -qxF "PASS $n" "$tmp/fc.log"
	FC "$tmp/fo.log" none ODD=$c:hang BI_CTL_TIMEOUT=5
	ok "functional, $n: a timeout FAILs" one_fail "$tmp/fo.log" "$n" "no answer in time"
	FC "$tmp/fo.log" none ODD=$c:conn
	ok "functional, $n: a connection error FAILs" one_fail "$tmp/fo.log" "$n" "error: failed to "
	[ "$c" != delete ] || ok "functional, a delete that is not proven: the clean-up asks again" \
		[ "$(grep -cxF "key delete $b-ed" "$FAKE_CTL_LOG")" = 2 ]
done
for c in verify tag; do
	n="sign, verify and refuse a wrong payload: p256"
	[ "$c" = verify ] || n="aes encrypt, decrypt and refuse a bad tag"
	FC "$tmp/fo.log" none ODD=$c:exit255
	ok "functional, $n: exit 255 FAILs" one_fail "$tmp/fo.log" "$n" "no answer (exit 255)"
	FC "$tmp/fo.log" none ODD=$c:accept
	ok "functional, $n: an accepted call FAILs" one_fail "$tmp/fo.log" "$n" "the call was accepted (exit 0)"
	ok "functional, $n: an accepted call: no output of the client" out_lacks "$tmp/fo.log" "key text of the client"
	b=bi-func-tls-denied FC "$tmp/fo.log" none ODD=$c:named
	# shellcheck disable=SC2016 # cond evaluates it
	ok "functional, $n: a refusal with the key's name passes" cond '[ -e "$FAKE_SIG_DIR/odd" ] && [ "$RC" = 0 ]'
done
n="cert list"
FC "$tmp/fo.log" none ODD=certlist:second
ok "functional, $n: only the second certificate FAILs" one_fail "$tmp/fo.log" "$n" ""
FC "$tmp/fo.log" none ODD=certsaved:longer
ok "functional, cert exists: an answer for a longer name FAILs" one_fail "$tmp/fo.log" "cert exists" "certificate $b-cert2 exists"
FC "$tmp/fo.log" none ODD=certdeleted:longergone
ok "functional, cert delete: an answer for a longer name FAILs" one_fail "$tmp/fo.log" "cert delete" "certificate $b-cert2 does not exist"
n=status
FC "$tmp/fo.log" none ODD=status:tls
ok "functional, $n: a failed TLS handshake FAILs" one_fail "$tmp/fo.log" "$n" "error: remote error: tls"
FC "$tmp/fo.log" none ODD=status:texthang BI_CTL_TIMEOUT=5
ok "functional, $n: a timeout FAILs" one_fail "$tmp/fo.log" "$n" "error: status: not supported (exit 124)"
FC "$tmp/fo.log" none ODD=status:plain
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, $n: a plain refusal is a skip" cond '[ -e "$FAKE_SIG_DIR/odd" ] && [ "$RC" = 0 ]'
n="key export of a non-exportable key is refused"
FC "$tmp/fo.log" none ODD=exportaes:asym
ok "functional, export of the AES key: the refusal for asymmetric keys FAILs" one_fail "$tmp/fo.log" "$n" "error: failed to export: export not allowed"
FC "$tmp/fo.log" none ODD=exportaes:accept
ok "functional, export of the AES key: an accepted export FAILs" one_fail "$tmp/fo.log" "$n" "the export was accepted (exit 0): $b-aes"
ok "functional, export of the AES key: an accepted export: no output of the client" out_lacks "$tmp/fo.log" "key text of the client"
FC "$tmp/fo.log" none ODD=export:asym
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, export: the refusal for asymmetric keys passes" cond '[ -e "$FAKE_SIG_DIR/odd" ] && [ "$RC" = 0 ]'
FC "$tmp/fo.log" none ODD=export:missing
ok "functional, export: a not-found answer FAILs" one_fail "$tmp/fo.log" "$n" "error: failed to export: key"
FC "$tmp/fo.log" none ODD=export:file
ok "functional, export: a refusal that leaves a file FAILs" one_fail "$tmp/fo.log" "$n" "the export left a file (exit 1)"
ok "functional, export: a left file: no output of the client" out_lacks "$tmp/fo.log" "key text of the client"
FC "$tmp/fo.log" none ODD=export:accept
ok "functional, export: an accepted export FAILs" one_fail "$tmp/fo.log" "$n" "the export was accepted (exit 0)"
ok "functional, export: an accepted export: no output of the client" out_lacks "$tmp/fo.log" "key text of the client"

FC "$tmp/fc.log" fail
ok "functional, every delete fails: each object left is named" clean_line "$tmp/fc.log" \
	"not deleted on the server: key $b-p256, key $b-p384, key $b-ed, key $b-rsa, key $b-aes, key $b-rsae, key $b-rot, key $b-src, key $b-copy, key $b-exp, certificate $b-cert, certificate $b-cert2"
ok "functional, every delete fails: exit 1, as the delete checks fail" [ "$RC" = 1 ]

FC "$tmp/fc.log" fail1
ok "functional, one delete fails: only that key is named" clean_line "$tmp/fc.log" "not deleted on the server: key $b-p256"
ok "functional, one delete fails: exit 0, as in a normal run" [ "$RC" = 0 ]

# a copy whose clean-up ends with a status of its own must fail that check
cp -R "$burnin" "$tmp/mutexit"
src=$(cat "$burnin/functional.sh")
# shellcheck disable=SC2016 # the text of functional.sh, not expanded here
last='{ echo "$line" >&3 || echo "$line" >&4; } 2>/dev/null'
printf '%s\n' "${src//"$last"/"$last; exit 1"}" >"$tmp/mutexit/functional.sh"
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, mutant: the copy differs" cond '! cmp -s "$burnin/functional.sh" "$tmp/mutexit/functional.sh"'
K_DIR=$tmp/mutexit FC "$tmp/fc.log" fail1
ok "functional, mutant: the key is named" clean_line "$tmp/fc.log" "not deleted on the server: key $b-p256"
ok "functional, mutant: the changed exit status is found" [ "$RC" = 1 ]

# the words of a refused connection in the names do not hide a not-found answer
b=bi-func-tls-denied FC "$tmp/fc.log" gone
ok "functional, a prefix with tls: deletes were answered with a failure" [ "$(ndel)" -ge 10 ]
ok "functional, a prefix with tls: what is gone is not named" out_lacks "$tmp/fc.log" "clean-up:"
ok "functional, a prefix with tls: exit 0" [ "$RC" = 0 ]

# what is on the server before the run stays there
made_none() { # the run ended with exit 2 and made and deleted nothing
	[ "$RC" = 2 ] && [ ! -s "$FAKE_CTL_KEYLOG" ] &&
		! grep -qE '^(key (generate|copy|delete)|cert (save|delete)) ' "$FAKE_CTL_LOG"
}
K_KEY=$b-p256 FC "$tmp/fc.log" none
ok "functional, an existing key: it is still there" [ "$(cat "$tmp/kms/$b-p256")" = "older key" ]
ok "functional, an existing key: is named" out_has "$tmp/fc.log" "key $b-p256 already exists on the server: the prefix $b is in use"
ok "functional, an existing key: exit 2, nothing made or deleted" made_none
K_CERT=$b-cert FC "$tmp/fc.log" none
ok "functional, an existing certificate: it is still there" [ "$(cat "$tmp/kms/.certs/$b-cert")" = "older certificate" ]
ok "functional, an existing certificate: is named" out_has "$tmp/fc.log" "cert $b-cert already exists on the server: the prefix $b is in use"
ok "functional, an existing certificate: exit 2, nothing made or deleted" made_none
K_KEY=x$b-p256 K_CERT=${b}x-cert FC "$tmp/fc.log" none
ok "functional, objects of other prefixes: exit 0" [ "$RC" = 0 ]
ok "functional, objects of other prefixes: they are still there" [ -s "$tmp/kms/x$b-p256" -a -s "$tmp/kms/.certs/${b}x-cert" ]
FC "$tmp/fc.log" none FAKE_CTL_FAIL=get
ok "functional, the question about a key fails: exit 2, nothing made or deleted" made_none
ok "functional, the question about a key fails: says so" out_has "$tmp/fc.log" "cannot tell if key $b-p256 is on the server"
for c in askhang certfail certhang certother; do
	FC "$tmp/fc.log" "$c" BI_CTL_TIMEOUT=5
	ok "functional, $c: exit 2, nothing made or deleted" made_none
	ok "functional, $c: says so" out_has "$tmp/fc.log" "cannot tell if "
done

# an object whose create had no good answer is never deleted
not_deleted() { ! grep -qE "^(key|cert) delete $1\$" "$FAKE_CTL_LOG"; }
only_left() { # only_left <key|cert> <name>: of this prefix only that is on the server
	local f have=""
	for f in "$tmp/kms/$b"-* "$tmp/kms/.certs/$b"-*; do
		[ ! -e "$f" ] || have="$have ${f#"$tmp/kms/"}"
	done
	[ "$1" = key ] && [ "$have" = " $2" ] || [ "$have" = " .certs/$2" ]
}
for c in "key p256" "key copy" "key ed" "cert cert" "cert cert2"; do
	id=$b-${c#* } dir=$tmp/kms what="key $b-${c#* }"
	[ "${c%% *}" = key ] || dir=$tmp/kms/.certs what="certificate $id"
	FC "$tmp/fc.log" none OTHER="$id"
	n="functional, another client makes $what first"
	ok "$n: it is still there" [ "$(cat "$dir/$id")" = "another client's" ]
	ok "$n: no delete is tried" not_deleted "$id"
	ok "$n: it is named" clean_line "$tmp/fc.log" "create not confirmed, not deleted: $what"
	ok "$n: everything else is deleted" only_left "${c%% *}" "$id"
	ok "$n: exit 1" [ "$RC" = 1 ]
	case $c in
	"key ed") ok "$n: the delete check says why" out_has "$tmp/fc.log" "FAIL key delete, then get fails: the creation of key $id was not confirmed" ;;
	"cert cert") ok "$n: the delete check says why" out_has "$tmp/fc.log" "FAIL cert delete: the creation of cert $id was not confirmed" ;;
	esac
done
rotated() { grep -q " key rotate $1\$" "$FAKE_SIG_DIR/timeouts"; }
FC "$tmp/fc.log" none
ok "functional: its own key is rotated" rotated "$b-aes"
FC "$tmp/fc.log" none OTHER="$b-aes"
ok "functional, another client makes key $b-aes first: another key is rotated" rotated "$b-rot"
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, another client makes key $b-aes first: it is not rotated" cond '! rotated "$b-aes"'
ok "functional, another client makes key $b-aes first: the check says why" out_has "$tmp/fc.log" "FAIL key rotate: the creation of key $b-aes was not confirmed"
for c in "key rot" "cert cert2"; do
	id=$b-${c#* } what="key $b-${c#* }"
	[ "${c%% *}" = key ] || what="certificate $id"
	FC "$tmp/fc.log" none CUT="$id"
	n="functional, the create of $what is cut off"
	ok "$n: no delete is tried" not_deleted "$id"
	ok "$n: it is named" clean_line "$tmp/fc.log" "create not confirmed, not deleted: $what"
	ok "$n: only it is left" only_left "${c%% *}" "$id"
done
FC "$tmp/fc.log" none NOCOPY=1
ok "functional, a refused create that made nothing: no delete is tried" not_deleted "$b-copy"
ok "functional, a refused create that made nothing: has no line" out_lacks "$tmp/fc.log" "clean-up:"

# the answers of the server go to a file of the script's own
K_FILE=.cleanup.out FC "$tmp/fc.log" none
ok "functional, the caller's .cleanup.out: exit 0" [ "$RC" = 0 ]
ok "functional, the caller's .cleanup.out: stays as it was" [ "$(cat "$w/.cleanup.out")" = "the caller's own text" ]
# shellcheck disable=SC2016 # cond evaluates it
ok "functional, the caller's .cleanup.out: no other such file is left" cond '[ "$(ls -A "$w" | grep -c "^\.cleanup")" = 1 ]'
# so does the output of each check, also when a signal ends one
no_check_file() {
	local f
	for f in "$w"/.check.*; do [ ! -e "$f" ] || return 1; done
}
K_FILE=.last.out FC "$tmp/fc.log" none
ok "functional, the caller's .last.out: exit 0" [ "$RC" = 0 ]
ok "functional, the caller's .last.out: stays as it was" [ "$(cat "$w/.last.out")" = "the caller's own text" ]
ok "functional: no output file of a check is left" no_check_file
FC "$tmp/fc.log" none FAKE_SIG=INT:cert:issue
ok "functional, INT inside a check: the signal was sent" fired INT:cert:issue
ok "functional, INT inside a check: no output file is left" no_check_file
mkdir -p "$tmp/nomk"
printf '#!/bin/sh\nexit 1\n' >"$tmp/nomk/mktemp"
chmod +x "$tmp/nomk/mktemp"
FC "$tmp/fc.log" none PATH="$tmp/nomk:$PATH"
ok "functional, no file for the answers: exit 2, nothing made or deleted" made_none
ok "functional, no file for the answers: says so" out_has "$tmp/fc.log" "cannot make a file in $w"

FC "$tmp/fc.log" hang
ok "functional, a delete hangs: the clean-up ends in time" in_time end
ok "functional, a delete hangs: no call after it" [ "$(ndel)" = 1 ]
ok "functional, a delete hangs: names what it did not try" clean_line "$tmp/fc.log" \
	"delete not confirmed: key $b-p256; not tried: $rest"
ok "functional, a delete hangs: exit 0, as in a normal run" [ "$RC" = 0 ]

FC "$tmp/fc.log" hangget NOCOPY=1
ok "functional, no answer after a failed delete: the clean-up ends in time" in_time end
ok "functional, no answer after a failed delete: names what it did not try" clean_line "$tmp/fc.log" \
	"delete not confirmed: key $b-p256; not tried: ${rest/"$b-copy"/"$b-copy (create not confirmed)"}"

FC "$tmp/fc.log" hang FAKE_SIG=INT:cert:issue
ok "functional, INT and a delete hangs: the clean-up ends in time" in_time INT:cert:issue
ok "functional, INT and a delete hangs: exit 130" [ "$RC" = 130 ]
ok "functional, INT and a delete hangs: names no certificate, as none was saved" clean_line "$tmp/fc.log" \
	"delete not confirmed: key $b-p256; not tried: ${rest%, certificate*}"
ok "functional, INT and a delete hangs: no private key is left" gone ca.key s.key c.key exported.bin refused.bin

FC "$tmp/fc.log" slow
ok "functional, slow deletes: at most 4 in the 30 seconds" [ "$(ndel)" -le 4 ]
ok "functional, slow deletes: names what it did not try" grep -q "^clean-up:.* not tried: .*, certificate $b-cert2\$" "$tmp/fc.log"

# the reader of the output ends just before the signal, as tee does on Ctrl-C
mkdir -p "$tmp/closed"
cat >"$tmp/closed/functional.sh" <<EOF
#!/bin/bash
mkfifo "\$FAKE_SIG_DIR/out"
(cat "\$FAKE_SIG_DIR/out" >/dev/null 2>&1 & echo \$! >"\$FAKE_SIG_DIR/reader")
exec "$burnin/functional.sh" "\$@" >"\$FAKE_SIG_DIR/out"
EOF
chmod +x "$tmp/closed/functional.sh"
K_DIR=$tmp/closed FC "$tmp/fc.log" fail1 FAKE_SIG=INT:cert:issue
ok "functional, closed output: the signal was sent" fired INT:cert:issue
ok "functional, closed output: exit 130" [ "$RC" = 130 ]
ok "functional, closed output: the line is on stderr" clean_line "$tmp/fc.log" "not deleted on the server: key $b-p256"
# shellcheck disable=SC2012 # the names are plain
ok "functional, closed output: every other key is deleted" [ "$(ls "$tmp/kms")" = "$b-p256" ]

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

# The worker's first get signals the script and is answered once the stop flag is
# there. A call after that is one of a worker that did not look at the flag: it
# is recorded, and it ends the worker's process group.
cat >"$tmp/flagctl" <<'EOF'
#!/bin/bash
flag() { set -- "$XKMS_WORK"/.stop-writers.*; [ -e "$1" ]; }
if flag; then
	echo "$*" >>"$FAKE_SIG_DIR/after-flag"
	kill -KILL 0
fi
case " $* " in
*" key get bi-soak-"*"-sig "*)
	FAKE_STEP=worker fakesig get
	until flag; do sleep 1; done
	;;
esac
exec xkmsctl "$@"
EOF
chmod +x "$tmp/flagctl"
SF() { # SF <log>: soak.sh with one worker and that client
	K "$1" XKMS_CTL="$tmp/flagctl" BI_CTL_TIMEOUT=600 FAKE_SIG=INT:worker:get \
		soak.sh --seconds 600 --sample-secs 60 --workers 1 board.invalid
}
SF "$tmp/sf.log"
ok "soak, stop flag: the signal was sent" fired INT:worker:get
ok "soak, stop flag: exit 130" [ "$RC" = 130 ]
ok "soak, stop flag: the worker makes no call after it" [ ! -e "$FAKE_SIG_DIR/after-flag" ]

# a copy whose worker loop does not look at the flag must fail that check. It
# waits longer for its worker, so that a slow host does not end it first.
cp -R "$burnin" "$tmp/mutflag"
src=$(cat "$burnin/soak.sh")
# shellcheck disable=SC2016 # the text of soak.sh, not expanded here
noflag=${src//' && [ ! -e "$BI_STOP_FLAG" ]'/}
ok "soak, mutant: the worker loop differs" [ "$noflag" != "$src" ]
slow=${noflag//bi_stop_writers 10/bi_stop_writers 600}
ok "soak, mutant: the wait differs" [ "$slow" != "$noflag" ]
printf '%s\n' "$slow" >"$tmp/mutflag/soak.sh"
K_DIR=$tmp/mutflag SF "$tmp/sf.log"
ok "soak, mutant: the signal was sent" fired INT:worker:get
ok "soak, mutant: a call after the stop flag is found" [ -s "$FAKE_SIG_DIR/after-flag" ]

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
