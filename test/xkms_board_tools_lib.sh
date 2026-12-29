# shellcheck shell=bash
# shellcheck disable=SC2034 # the variables set here are read by the files that source it
# Sourced by the test/xkms_board_tools_*_test.sh files and
# test/xkms_burnin_record_test.sh, the tests of scripts/xkms/: the deploy script against a fake board (a temp root reached
# through a stub ssh on PATH, with a fake systemctl, ss and xkmsd), the build
# script, and the burn-in scripts and suite. No board, no network, no keys:
# the data here is throwaway text made in a temp directory. Each file sources
# this, runs its own checks, and ends with xbt_finish.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
deploy=$here/scripts/xkms/xkmsd-deploy.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

FAILS=0
pass() { echo "ok   $1"; }
fail() {
	echo "FAIL $1: $2"
	FAILS=$((FAILS + 1))
}
ok() { # ok <name> <command...>: the command succeeds
	local name=$1
	shift
	if "$@"; then pass "$name"; else fail "$name" "$*"; fi
}

# --- the fake board ----------------------------------------------------------
fakebin=$tmp/fakebin
mkdir -p "$fakebin"
cat >"$fakebin/ssh" <<'EOF'
#!/bin/sh
# Stub ssh: drop the -o options and the target, run the command locally.
echo "ssh $*" >>"${FAKE_SSH_LOG:-/dev/null}"
while [ "$1" = -o ]; do shift 2; done
shift
for t in ${FAKE_TOOLS:-}; do PATH=$FAKE_OPT/$t:$PATH; done
export PATH
# FAKE_SSH_TAIL: a stray line after the deploy's own stdin, as the remote
# shell would see it; the deploy's action line must exit before it runs
if [ -n "${FAKE_SSH_TAIL:-}" ] && [ "$*" = "bash -s" ]; then
	{ cat; printf '%s\n' "$FAKE_SSH_TAIL"; } | sh -c "$*"
	exit $?
fi
# FAKE_SIG (see fakesig): find the step, the r_<action> of the deploy's last
# line, and pass it on; a step with no verb named gets its signal here
if [ -n "${FAKE_SIG:-}" ]; then
	FAKE_STEP=upload
	export FAKE_STEP
	if [ "$*" = "bash -s" ]; then
		cat >"$FAKE_SIG_DIR/stdin.$$"
		while IFS= read -r l; do
			case $l in r_*'; exit $?') l=${l#r_} FAKE_STEP=${l%% *} ;; esac
		done <"$FAKE_SIG_DIR/stdin.$$"
		echo "$FAKE_STEP" >>"$FAKE_SIG_DIR/steps"
		exec <"$FAKE_SIG_DIR/stdin.$$"
	fi
	fakesig
fi
# FAKE_REBOOT: a "b" written to the fake root's sysrq-trigger reboots the fake
# board after the command: a new boot_id, xkmsd started again (so sealed)
[ -n "${FAKE_REBOOT:-}" ] || exec sh -c "$*"
sh -c "$*"
rc=$?
if [ "$(cat "$XKMS_FAKE_ROOT/proc/sysrq-trigger" 2>/dev/null)" = b ]; then
	: >"$XKMS_FAKE_ROOT/proc/sysrq-trigger"
	echo "boot-$$" >"$XKMS_FAKE_ROOT/proc/sys/kernel/random/boot_id"
	systemctl start
fi
exit $rc
EOF
# fakesig [<systemctl verb>]: send the signals FAKE_SIG asks for, each once.
# FAKE_SIG is a list of <signal>:<step>[:<verb>]: the signal is sent while the
# deploy's step r_<step> (or "upload") runs, right after systemctl <verb> when
# a verb is named, else as the step begins. FAKE_SIG_DIR holds pid, the
# deploy's process id, and gets a fired.<item> file for each signal sent,
# with the time in seconds.
# The stub xkmsctl calls it too, with the steps key and cert (cert:issue), once
# the verb's files are written; pid is then the burn-in script's process id.
# The stub rm calls it with the step rm and a file's name (rm:ca.key), before
# it removes anything.
# FAKE_SIG_GROUP=1 signals the deploy's whole process group. FAKE_SIG_TOUCH
# is a file made just before the signal. When FAKE_SIG_DIR/reader exists, the
# process it names, the reader of the deploy's output, is ended first.
cat >"$fakebin/fakesig" <<'EOF'
#!/bin/sh
for i in ${FAKE_SIG:-}; do
	want=${i#*:}
	[ "$want" = "${FAKE_STEP:-}${1:+:$1}" ] || continue
	# once, also when two processes get here together
	(set -C; date +%s >"$FAKE_SIG_DIR/fired.$i") 2>/dev/null || continue
	[ -z "${FAKE_SIG_TOUCH:-}" ] || : >"$FAKE_SIG_TOUCH"
	if [ -s "$FAKE_SIG_DIR/reader" ]; then
		p=$(cat "$FAKE_SIG_DIR/reader")
		kill -KILL "$p" 2>/dev/null
		n=0
		while kill -0 "$p" 2>/dev/null && [ "$n" -lt 10 ]; do n=$((n + 1)); sleep 1; done
	fi
	kill -"${i%%:*}" "${FAKE_SIG_GROUP:+-}$(cat "$FAKE_SIG_DIR/pid")"
done
exit 0
EOF
# Stub hostname: the fake listeners bind 0.0.0.0, so the deploy asks for the
# board's first address. The host's own hostname may lack -I (BusyBox in the
# CI image); the answer is a documentation address (RFC 5737).
cat >"$fakebin/hostname" <<'EOF'
#!/bin/sh
if [ "${1:-}" = -I ]; then echo "${FAKE_HOSTS_I-192.0.2.10 }"; else echo fakeboard; fi
EOF
# Stub ip: `ip -4|-6 -o addr show scope global` lists FAKE_IP4 or FAKE_IP6
# (default none), so the host's own addresses never reach a test.
cat >"$fakebin/ip" <<'EOF'
#!/bin/sh
case $1 in
-4) [ -z "${FAKE_IP4:-}" ] || echo "2: eth0    inet $FAKE_IP4/24 brd + scope global eth0" ;;
-6) [ -z "${FAKE_IP6:-}" ] || echo "2: eth0    inet6 $FAKE_IP6/64 scope global" ;;
esac
EOF
chmod +x "$fakebin/ip"
cat >"$fakebin/systemctl" <<'EOF'
#!/bin/bash
R=$XKMS_FAKE_ROOT
echo "$*" >>"$R/run/systemctl.log"
st=$R/run/state
bin=$R/usr/local/bin/xkmsd
body=$(cat "$bin")
[ -z "${FAKE_SIG:-}" ] || trap 'fakesig "$1"' EXIT # keeps the verb's status
# run/pid, when present, is the MainPID, and each start or restart changes it
# unless run/samepid exists; run/restartfail and run/killfail fail those verbs
bump() {
	[ ! -e "$R/run/pid" ] || [ -e "$R/run/samepid" ] || echo $(($(cat "$R/run/pid") + 1)) >"$R/run/pid"
	# the new MainPID's /proc view is the daemon's (4242's), once it exists
	[ ! -e "$R/run/pid" ] || [ ! -d "$R/proc/4242" ] || [ -e "$R/proc/$(cat "$R/run/pid")" ] || ln -s 4242 "$R/proc/$(cat "$R/run/pid")"
}
case $1 in
restart)
	[ ! -e "$R/run/restartfail" ] || exit 1
	bump
	rm -f "$R/run/unsealed" # every restart re-seals the barrier
	echo active >"$st"
	;;
kill)
	[ ! -e "$R/run/killfail" ] || exit 1
	echo inactive >"$st"
	;;
cat) [ -f "$R/etc/systemd/xkmsd.service" ] ;;
is-active) [ "$(cat "$st")" = active ] ;;
stop)
	# run/stopfail: the stop fails and the unit stays up; run/linger: the unit
	# goes inactive but an xkmsd process survives it
	[ ! -e "$R/run/stopfail" ] || exit 1
	echo inactive >"$st"
	[ -e "$R/run/linger" ] || rm -rf "$R/proc/4242"
	echo '  sl  local_address' >"$R/proc/net/tcp"
	;;
start)
	case $body in *FAILSTART*) echo inactive >"$st"; exit 1 ;; esac
	case $body in *CORRUPT*)
		echo garbage >"$R/var/lib/xkms/db"
		echo junk >"$R/var/lib/xkms/newfile"
		;;
	esac
	echo active >"$st"
	rm -f "$R/run/unsealed" # every start re-seals the barrier
	mkdir -p "$R/proc/4242"
	echo xkmsd >"$R/proc/4242/comm"
	printf 'Name:\txkmsd\nVmRSS:\t   51200 kB\n' >"$R/proc/4242/status"
	bump # after the mkdir, which it links the new MainPID to
	case $body in *NOLISTEN*) ;; *)
		# the /proc view of a daemon listening on 8443 (0x20FB), plus a
		# connected socket on port 80 that is not a listener (state 01)
		mkdir -p "$R/proc/net" "$R/proc/4242/fd"
		printf '%s\n' '  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode' \
			'   0: 00000000:20FB 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 0' \
			'   1: 0100007F:0050 0100007F:9999 01 00000000:00000000 00:00000000 00000000     0        0 12346 1 0 0' >"$R/proc/net/tcp"
		printf '%s\n' '  sl  local_address rem_address   st' >"$R/proc/net/tcp6"
		ln -sfn 'socket:[12345]' "$R/proc/4242/fd/3"
		# run/sshd: another daemon's listener on port 22 (0x0016), listed
		# first, whose inode xkmsd does not hold
		if [ -e "$R/run/sshd" ]; then
			{
				head -n 1 "$R/proc/net/tcp"
				echo '   2: 010200C0:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 77777 1 0 0'
				tail -n +2 "$R/proc/net/tcp"
			} >"$R/proc/net/tcp.new" && mv "$R/proc/net/tcp.new" "$R/proc/net/tcp"
		fi
		# run/tcp6 names the daemon's IPv6 bind (wild, addr or mapped): its
		# socket is then only in tcp6, after another daemon's port-22 listener
		# on 2001:db8::22 whose inode xkmsd does not hold (RFC 3849 addresses)
		if [ -e "$R/run/tcp6" ]; then
			case $(cat "$R/run/tcp6") in
			addr) six=B80D0120000000000000000005000000 ;;  # 2001:db8::5
			mapped) six=0000000000000000FFFF0000070200C0 ;; # ::ffff:192.0.2.7
			*) six=00000000000000000000000000000000 ;;      # ::
			esac
			head -n 1 "$R/proc/net/tcp" >"$R/proc/net/tcp.new" && mv "$R/proc/net/tcp.new" "$R/proc/net/tcp"
			printf '%s\n' '  sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode' \
				'   0: B80D0120000000000000000022000000:0016 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 77778 1 0 0' \
				"   1: $six:20FB 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1 0 0" >"$R/proc/net/tcp6"
		fi
		;;
	esac
	;;
show) if [ "$2 $3" = "-p User" ]; then echo "${FAKE_UNIT_USER:-}"
	elif [ "$(cat "$st")" = active ]; then cat "$R/run/pid" 2>/dev/null || echo 4242; else echo 0; fi ;;
esac
EOF
cat >"$fakebin/curl" <<'EOF'
#!/bin/bash
# Stub curl on the fake board: every argv goes to run/curl.argv. The barrier
# status needs the admin client cert (else 401) and is sealed until an unseal
# whose body is {"secret":"<base64 of run/pass>"} with the cert; the body is
# kept in run/unseal.body. /ui/ of a build marked NOUI answers 503 while
# sealed (404 when also marked SEALEDUI404); unsealed, 404 with the admin
# client cert and 401 without it. /ui/ of any other build answers 200, but 503
# while sealed when marked SEALEDUI503. ALWAYS503: 503 in both states. A call
# with -k/--insecure, or without --cacert naming the server's CA,
# storage/unified-tls/ca-bundle.pem (present; storage/unified-tls/cert.pem and
# storage/ca-bundle.pem do not count), fails like a certificate error: exit 60, no answer,
# and a request body is never read. run/curlrc is the default configuration
# file: unless the first argument is -q, a line "fail" in it makes an answer of
# 400 or more print no body, still print the -w text, and exit 22.
R=$XKMS_FAKE_ROOT
printf '%s\n' "$*" >>"$R/run/curl.argv"
fail=0
if [ "${1:-}" != -q ] && [ -e "$R/run/curlrc" ] && grep -qx fail "$R/run/curlrc"; then fail=1; fi
url="" w="" o="" data=0 cert=0 key=0 ca=0 insecure=0 pin=""
while [ $# -gt 0 ]; do
	case $1 in
	-k | --insecure) insecure=1 ;;
	-[!-]*k*) insecure=1 ;;
	--cacert)
		# run/bootstrap: like the real daemon, while sealed it serves the
		# self-signed unified-tls/cert.pem, which only that file verifies
		if [ -e "$R/run/bootstrap" ] && [ ! -e "$R/run/unsealed" ]; then
			case $2 in */var/lib/xkms/storage/unified-tls/cert.pem) [ -s "$2" ] && ca=boot ;; esac
		else
			case $2 in */var/lib/xkms/storage/unified-tls/ca-bundle.pem) [ -s "$2" ] && ca=1 ;; esac
		fi
		shift
		;;
	-w) w=$2; shift ;;
	-o) o=$2; shift ;;
	--data-binary) [ "$2" = @- ] && data=1; shift ;;
	--cert) case $2 in */var/lib/xkms/storage/admin-cert.pem) cert=1 ;; esac; shift ;;
	--key) case $2 in */var/lib/xkms/storage/admin-key.pem) key=1 ;; esac; shift ;;
	--resolve | --connect-to) pin=$2; shift ;;
	-H | --max-time) shift ;;
	-*) ;;
	*) url=$1 ;;
	esac
	shift
done
if [ "$ca" = boot ]; then
	# like curl, the name check runs on the URL's host: the bootstrap cert
	# names only the board (its CN, run/bootname), never an address, so it
	# verifies a URL on that name connected to the listener, nothing else
	ca=0
	n=$(cat "$R/run/bootname" 2>/dev/null)
	h=${url#https://}
	h=${h%%/*}
	[ -z "$n" ] || [ "${h%:*}" != "$n" ] || case ${pin:-} in "$n:"*) ca=1 ;; esac
fi
if [ "$insecure" = 1 ] || [ "$ca" = 0 ]; then
	echo "$url" >>"$R/run/curl.refused"
	exit 60
fi
auth=$((cert && key))
# the daemon's gRPC listener speaks no REST: like an HTTP/2-only gRPC server
case $url in https://*:9443/*) exit 35 ;; esac
case $url in
https://*/v1/barrier/status)
	if [ "$auth" = 0 ]; then code=401 body='{"error":"client certificate required"}'
	elif [ -e "$R/run/unsealed" ]; then code=200 body='{"sealed": false}'
	else code=200 body='{"sealed": true}'; fi ;;
https://*/v1/barrier/unseal)
	body=""
	[ "$data" = 0 ] || body=$(cat)
	printf '%s' "$body" >"$R/run/unseal.body"
	want="{\"secret\":\"$(printf '%s' "$(cat "$R/run/pass" 2>/dev/null)" | base64 -w0)\"}"
	if [ "$auth" = 1 ] && [ -s "$R/run/pass" ] && [ "$body" = "$want" ]; then
		# FAKE_UNSEAL_SLEEP: the node stays sealed that long into the unseal
		sleep "${FAKE_UNSEAL_SLEEP:-0}"
		touch "$R/run/unsealed"
		echo x >>"$R/run/unseals"
		# run/fresh-ca: freshly initialised data, whose CA bundle the
		# daemon writes only at the first unseal
		[ ! -s "$R/run/fresh-ca" ] || [ -s "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" ] ||
			cp "$R/run/fresh-ca" "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem"
		code=200 body='{"sealed": false}'
	else code=400 body='{"error":"invalid secret"}'; fi ;;
https://*/ui/)
	sealed=1
	[ ! -e "$R/run/unsealed" ] || sealed=0
	case $sealed:$auth:$(cat "$R/usr/local/bin/xkmsd") in
	1:*SEALEDUI503* | *ALWAYS503*) code=503 body='{"error":"sealed"}' ;;
	1:*NOUI*SEALEDUI404* | 0:1:*NOUI*) code=404 body='404 page not found' ;;
	1:*NOUI*) code=503 body='{"error":"sealed"}' ;;
	0:0:*NOUI*) code=401 body='{"error":"client certificate required"}' ;;
	*) code=200 body='<!doctype html><html><head><title>xKMS Console</title></head></html>' ;;
	esac ;;
*) exit 7 ;;
esac
# a build marked PARTIALUI, PARTIALSTATUS or PARTIALUNSEAL: that answer is a
# 200 whose body stops early (the /ui/ page just after its <title>), then
# curl fails like a connection cut mid-transfer (18, partial file) after
# still printing the code
rc=0
case $url in
*/ui/) part=PARTIALUI ;;
*/v1/barrier/status) part=PARTIALSTATUS ;;
*) part=PARTIALUNSEAL ;;
esac
case $(cat "$R/usr/local/bin/xkmsd") in *"$part"*)
	echo "$url" >>"$R/run/curl.partial"
	[ "$part" != PARTIALUI ] || body=${body%</head></html>}
	rc=18
	;;
esac
if [ "$fail" = 1 ] && [ "$code" -ge 400 ]; then body="" rc=22; fi
if [ -n "$o" ]; then printf '%s' "$body" >"$o"; else printf '%s' "$body"; fi
[ -z "$w" ] || printf '%b' "${w//'%{http_code}'/$code}"
exit "$rc"
EOF
chmod +x "$fakebin/curl"
# ss and netstat exist only when FAKE_TOOLS names them (default: neither, as on
# the board's ss-less image; a stub that exits 127 makes the probe fall through).
export FAKE_OPT=$tmp/opt
for tool in ss netstat; do
	mkdir -p "$FAKE_OPT/$tool"
	cat >"$FAKE_OPT/$tool/$tool" <<'EOF'
#!/bin/bash
R=$XKMS_FAKE_ROOT
tool=${0##*/}
case " ${FAKE_TOOLS:-} " in *" $tool "*) ;; *) exit 127 ;; esac
body=$(cat "$R/usr/local/bin/xkmsd")
[ "$(cat "$R/run/state")" = active ] || exit 0
case $body in *NOLISTEN*) exit 0 ;; esac
for a in ${FAKE_LFIRST:-} "${FAKE_LADDR:-0.0.0.0:8443}"; do
	# FAKE_LFIRST: a listener of the daemon's listed first (its gRPC one)
	if [ "$tool" = ss ]; then
		echo "LISTEN 0 4096 $a 0.0.0.0:* users:((\"xkmsd\",pid=4242,fd=3))"
	else
		echo "tcp 0 0 $a 0.0.0.0:* LISTEN 4242/xkmsd"
	fi
done
EOF
	chmod +x "$FAKE_OPT/$tool/$tool"
done
cat >"$fakebin/df" <<'EOF'
#!/bin/bash
# Stub df: the host's df, unless FAKE_DF_FREE names the KiB free on one
# filesystem mounted at / that holds every board path; FAKE_DF_RESERVED adds
# KiB reserved for root (in the size, neither used nor available).
[ -n "${FAKE_DF_FREE:-}" ] || exec "${0%/*}/../hosttools/df" "$@"
echo 'Filesystem 1024-blocks Used Available Capacity Mounted on'
echo "fake $((FAKE_DF_FREE + ${FAKE_DF_RESERVED:-0})) 0 $FAKE_DF_FREE 0% /"
EOF
cat >"$fakebin/xkmsctl" <<'EOF'
#!/bin/bash
# Stub xkmsctl: keys are files in $FAKE_KMS. FAKE_CTL_FAIL lists the verbs
# that fail (generate, encrypt, sign, get, list, verify); "badsig" makes sign
# answer without a signature. Certificates are files in $FAKE_KMS/.certs, and a
# key file it writes holds throwaway text. FAKE_CTL_LOG lists every call,
# FAKE_CTL_KEYLOG the path of every private key file written, FAKE_CTL_REFUSED
# every call that a sealed barrier refused.
k=$FAKE_KMS
a=()
while [ $# -gt 0 ]; do case $1 in -o | --server) shift 2 ;; *) a+=("$1"); shift ;; esac; done
set -- "${a[@]}"
[ -z "${FAKE_CTL_LOG:-}" ] || echo "$*" >>"$FAKE_CTL_LOG"
case $1 in key | cert) ;; *) exit 2 ;; esac
v=$2 id=${3:-}
[ -z "${FAKE_SIG:-}" ] || trap 'FAKE_STEP=$1 fakesig "$2"' EXIT # keeps the verb's status
keyfile() { # keyfile <path>: write a private key file
	echo "throwaway private key text" >"$1"
	[ -z "${FAKE_CTL_KEYLOG:-}" ] || echo "$1" >>"$FAKE_CTL_KEYLOG"
}
if [ "$1" = cert ]; then
	crt="" key="" c=$k/.certs
	mkdir -p "$c"
	for ((i = 2; i < $#; i++)); do
		n=$((i + 1))
		case ${!i} in --output) crt=${!n} ;; --key-output) key=${!n} ;; esac
	done
	case $v in
	generate-ca | issue)
		# a failing one has written its key, but no certificate
		keyfile "$key"
		case " ${FAKE_CTL_FAIL:-} " in *" $v "*) echo "error: $v failed" >&2; exit 1 ;; esac
		echo "throwaway certificate $RANDOM-$RANDOM" >"$crt"
		;;
	save) cp "$4" "$c/$id" ;;
	get) cat "$c/$id" 2>/dev/null ;;
	exists) if [ -e "$c/$id" ]; then echo "certificate $id exists"; else echo "certificate $id does not exist"; fi ;;
	list) ls "$c" ;;
	delete) [ -e "$c/$id" ] && rm -f "$c/$id" ;;
	*) exit 2 ;;
	esac
	exit
fi
case " ${FAKE_CTL_FAIL:-} " in *" $v "*) echo "error: $v failed" >&2; exit 1 ;; esac
# FAKE_CTL_SEALED: like xkmsd, a sealed barrier refuses every key request
[ -z "${FAKE_CTL_SEALED:-}" ] || [ -e "$XKMS_FAKE_ROOT/run/unsealed" ] || {
	[ -z "${FAKE_CTL_REFUSED:-}" ] || echo "$*" >>"$FAKE_CTL_REFUSED"
	echo "error: barrier is sealed" >&2
	exit 1
}
case $v in
generate)
	# FAKE_CTL_NOSPACE_AFTER: while the burn-in filler exists, creates past
	# that many fail with ENOSPC's message
	if [ -n "${FAKE_CTL_NOSPACE_AFTER:-}" ] && [ -e "$XKMS_FAKE_ROOT/var/lib/xkms/.burnin-filler" ]; then
		c=$(($(cat "$k/.full" 2>/dev/null || echo 0) + 1))
		echo "$c" >"$k/.full"
		[ "$c" -le "$FAKE_CTL_NOSPACE_AFTER" ] || { echo "error: write $k/$id: no space left on device" >&2; exit 1; }
	fi
	# one create of an id wins; the file holds the key material, which the
	# ciphertexts and signatures below are bound to
	(set -o noclobber; echo "mat-$RANDOM-$RANDOM-$$" >"$k/$id") 2>/dev/null || exit 1
	case " $* " in *" --exportable "*) mkdir -p "$k/.exportable" && : >"$k/.exportable/$id" ;; esac
	# FAKE_CTL_PIDS records this process; FAKE_CTL_SLOW delays the answer after
	# the create succeeded; FAKE_CTL_ACKED lists each id as it is answered
	[ -z "${FAKE_CTL_PIDS:-}" ] || echo "$$" >>"$FAKE_CTL_PIDS"
	# (only for ids matching the glob FAKE_CTL_SLOW_MATCH when it is set)
	# shellcheck disable=SC2254 # the glob is meant
	[ -z "${FAKE_CTL_SLOW:-}" ] || case $id in ${FAKE_CTL_SLOW_MATCH:-*}) sleep "$FAKE_CTL_SLOW" ;; esac
	[ -z "${FAKE_CTL_ACKED:-}" ] || echo "$id" >>"$FAKE_CTL_ACKED"
	;;
list) ls "$k" ;;
get)
	# a missing key is answered with xkmsctl's not-found error (exit 1)
	# (FAKE_CTL_MISSING_ERR: any other error text instead, as a dead server gives)
	[ -e "$k/$id" ] || { echo "error: ${FAKE_CTL_MISSING_ERR:-key $id not found}" >&2; exit 1; }
	echo "{\"id\":\"$id\"}"
	;;
delete)
	# FAKE_CTL_KEEP: the delete is acknowledged but the key stays
	[ -e "$k/$id" ] || exit 1
	[ -n "${FAKE_CTL_KEEP:-}" ] || rm -f "$k/$id"
	;;
export) # only a key made with --exportable
	[ -e "$k/$id" ] && [ -e "$k/.exportable/$id" ] || { echo "error: key $id is not exportable" >&2; exit 1; }
	keyfile "$4"
	;;
encrypt) [ -e "$k/$id" ] && echo "{\"ciphertext\":\"c-$(<"$k/$id")-$4\",\"nonce\":\"n\",\"tag\":\"t\"}" ;;
decrypt)
	# FAKE_CTL_DECRYPT: plain (default) prints the plaintext; b64 prints it
	# base64-encoded, as xkmsctl over xkmsd's unix socket does; b64other the
	# base64 of other bytes; extra the plaintext with more text after it
	[ -e "$k/$id" ] && m=$(<"$k/$id") && case $4 in "c-$m-"*) p=${4#"c-$m-"} ;; *) echo "error: message authentication failed" >&2; exit 1 ;; esac
	case ${FAKE_CTL_DECRYPT:-plain} in
	b64) printf '%s' "$p" | base64 ;;
	b64other) printf '%sX' "$p" | base64 ;;
	extra) echo "$p and more" ;;
	*) echo "$p" ;;
	esac
	;;
sign)
	[ -e "$k/$id" ] || exit 1
	case " ${FAKE_CTL_FAIL:-} " in *" badsig "*) echo '{"error":"none"}' ;; *) echo "{\"signature\":\"s-$id-$4\"}" ;; esac
	;;
verify) [ -e "$k/$id" ] && [ "$5" = "s-$id-$4" ] ;;
*) exit 2 ;;
esac
EOF
cat >"$fakebin/findmnt" <<'EOF'
#!/bin/bash
# Stub findmnt -rn -o TARGET: / plus the paths in FAKE_MOUNTS.
echo /
for m in ${FAKE_MOUNTS:-}; do echo "$m"; done
EOF
# Stub mv and rm: fail, touching nothing, when an argument matches the glob in
# FAKE_MV_FAIL or FAKE_RM_FAIL; otherwise the host's tool. FAKE_RM_LOG lists
# the arguments of every rm, one on a line.
for tool in mv rm; do
	cat >"$fakebin/$tool" <<'EOF'
#!/bin/bash
tool=${0##*/}
var=FAKE_${tool^^}_FAIL
pat=${!var:-}
if [ "$tool" = rm ]; then
	[ -z "${FAKE_RM_LOG:-}" ] || printf '%s\n' "$@" >>"$FAKE_RM_LOG"
	case ${FAKE_SIG:-} in *:rm:*) for a; do FAKE_STEP=rm fakesig "${a##*/}"; done ;; esac
fi
if [ -n "$pat" ]; then
	for a; do
		# shellcheck disable=SC2053 # $pat is a glob on purpose
		[[ $a != $pat ]] || { echo "$tool: stub failure on $a" >&2; exit 1; }
	done
fi
# with the PATH the test started with: a host tool that is itself a wrapper
# looks for the next one on PATH, and must not find this stub again
exec env PATH="$FAKE_HOST_PATH" "$tool" "$@"
EOF
done
chmod +x "$fakebin"/*
# The board has neither: the PATH is the fake bin plus symlinks to every host
# tool except ss and netstat, so a host ss never shows through.
mkdir -p "$tmp/hosttools"
IFS=: read -ra pdirs <<<"$PATH"
for d in "${pdirs[@]}"; do
	for f in "$d"/*; do
		[ -x "$f" ] && [ -f "$f" ] || continue
		case ${f##*/} in ss | netstat) continue ;; esac
		[ -e "$tmp/hosttools/${f##*/}" ] || ln -s "$f" "$tmp/hosttools/${f##*/}"
	done
done
export FAKE_HOST_PATH=$PATH
export PATH=$fakebin:$tmp/hosttools

mkbin() { # mkbin <file> <commit> [marker...]: a fake xkmsd
	local f=$1 c=$2
	shift 2
	printf '#!/bin/sh\necho "  Git Commit: %s"\n# %s\n' "$c" "$*" >"$f"
	chmod 755 "$f"
}

# mkbuild <dir> <commit> [marker...]: a fake build; MKUI is the value of its
# manifest's ui: line, the console by default
mkbuild() {
	local d=$1 c=$2 h
	shift 2
	mkdir -p "$d"
	mkbin "$d/xkmsd" "$c" "$@"
	h=$(sha256sum "$d/xkmsd" | cut -d' ' -f1)
	printf 'go-xkms-commit: %s\nui: %s\nsha256: %s  xkmsd\n' "$c" "${MKUI-web/dist embedded in xkmsd (<title>xKMS Console</title>), served at /ui/}" "$h" >"$d/manifest.txt"
}

mkboard() { # mkboard <root>: the old build, a config, keys and storage
	local r=$1
	mkdir -p "$r/usr/local/bin" "$r/etc/xkms" "$r/etc/systemd" "$r/var/lib/xkms/keys" "$r/run" "$r/proc/net"
	echo '  sl  local_address' >"$r/proc/net/tcp" # a Linux board always has it
	mkbin "$r/usr/local/bin/xkmsd" OLDCOMMIT
	echo "listen: fake" >"$r/etc/xkms/xkmsd.yaml"
	echo SECRETMATERIAL-0001 >"$r/var/lib/xkms/keys/k1"
	head -c 4096 /dev/urandom >"$r/var/lib/xkms/db"
	touch "$r/etc/systemd/xkmsd.service"
	echo active >"$r/run/state"
	# the daemon's served certificate, which the deploy's curl must trust
	mkdir -p "$r/var/lib/xkms/storage/unified-tls"
	printf '%s\n' '-----BEGIN CERTIFICATE-----' "fake-$RANDOM" '-----END CERTIFICATE-----' >"$r/var/lib/xkms/storage/unified-tls/ca-bundle.pem"
}

restored() { # restored <root> <snap>
	cmp -s "$1/usr/local/bin/xkmsd" "$2/xkmsd" || return 1
	diff -r "$1/etc/xkms" "$2/etc-xkms" >/dev/null || return 1
	diff -r "$1/var/lib/xkms" "$2/var-lib-xkms" >/dev/null || return 1
}
snap() {
	rm -rf "$2"
	mkdir -p "$2"
	cp -a "$1/usr/local/bin/xkmsd" "$2/xkmsd"
	cp -a "$1/etc/xkms" "$2/etc-xkms"
	cp -a "$1/var/lib/xkms" "$2/var-lib-xkms"
}

export XKMS_HEALTH_WAIT=2 XKMS_SETTLE=1 XKMS_MIN_FREE_KB=0 XKMS_SSH_OPTS="-o BatchMode=yes"
unset XKMS_STAMP XKMS_KEEP

D() { # D <log> args... : run the deploy script, set RC, keep the output in <log>
	local log=$1
	shift
	set +e
	"$deploy" "$@" >"$log" 2>&1
	RC=$?
	set -e
}
out_has() { case $(cat "$1") in *"$2"*) return 0 ;; *) return 1 ;; esac; }
out_lacks() { ! out_has "$@"; }

# The ssh log the checks read, and the new build the deploy cases install.
export FAKE_SSH_LOG=$tmp/ssh.log
: >"$FAKE_SSH_LOG"
mkbuild "$tmp/b-new" NEWCOMMIT

# The burn-in lib against the fake xkmsctl.
lib=$here/scripts/xkms/burnin/lib.sh
LB() { # LB <log> <code>: run <code> with lib.sh sourced, against the fake xkmsctl; set RC
	rm -rf "$tmp/kms" "$tmp/bi"
	mkdir -p "$tmp/kms" "$tmp/bi"
	set +e
	FAKE_KMS=$tmp/kms XKMS_CTL=xkmsctl XKMS_WORK=$tmp/bi XKMS_BOARD=board.invalid BI_WRITE_CERT=0 \
		bash -c 'source "$1"; eval "$2"' _ "$lib" "$2" >"$1" 2>&1
	RC=$?
	set -e
}

# unseal_board: the re-sealing fake board of the burn-in unseal cases (#139) in
# $R. The fake board re-seals on every start or restart, and FAKE_CTL_SEALED
# makes the fake xkmsctl refuse every key request while it is sealed, as xkmsd
# does. The passphrase ($upp, in the file $upf) is throwaway text made here.
unseal_board() {
	R=$tmp/boardU
	mkboard "$R"
	mkdir -p "$R/proc/sys/kernel/random"
	echo boot-0001 >"$R/proc/sys/kernel/random/boot_id"
	echo 100 >"$R/run/pid"
	export XKMS_FAKE_ROOT=$R XKMS_KILL_WAIT=0 XKMS_REBOOT_WAIT=0 XKMS_DEPLOY=$deploy
	upp="u$RANDOM-$$-$RANDOM-x"
	printf '%s' "$upp" >"$R/run/pass"
	upf=$tmp/bi-unseal.pp
	printf '%s\n' "$upp" >"$upf"
	chmod 600 "$upf"
	systemctl start # the daemon's listener, sealed
}
BU() { # BU <log> <script> [args...]: a burn-in script on the re-sealing fake, unsealed at the start; set RC
	local log=$1 s=$2
	shift 2
	rm -f "$R/run/unseals"
	rm -rf "$tmp/kms" "$tmp/bi"
	mkdir -p "$tmp/kms" "$tmp/bi"
	echo active >"$R/run/state"
	touch "$R/run/unsealed"
	set +e
	FAKE_CTL_SEALED=1 FAKE_KMS=$tmp/kms XKMS_CTL=xkmsctl XKMS_WORK=$tmp/bi BI_WRITE_CERT=0 XKMS_READY_WAIT=${BU_WAIT:-2} \
		"${BU_DIR:-$here/scripts/xkms/burnin}/$s" "$@" >"$log" 2>&1
	RC=$?
	set -e
}
no_pp() { # no_pp <file|dir>...: the passphrase is in none of them
	! grep -rqF -- "$upp" "$@"
}
# shellcheck disable=SC2317 # called through ok
cond() { eval "$1"; } # cond '<shell condition>': for ok with && in it
nunseal() { # accepted unseals on the fake board since the last BU
	if [ -e "$R/run/unseals" ]; then grep -c . "$R/run/unseals"; else echo 0; fi
}

xbt_finish() { # the last line of every file: the failure count, exit 1 on any
	if [ "$FAILS" -ne 0 ]; then
		echo "$FAILS failed"
		exit 1
	fi
	echo "all passed"
}
