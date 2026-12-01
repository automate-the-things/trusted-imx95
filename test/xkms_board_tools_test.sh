#!/usr/bin/env bash
# shellcheck disable=SC2012 # ls | wc -l counts the backup directories we named
# Tests of scripts/xkms/: the deploy script against a fake board (a temp root
# reached through a stub ssh on PATH, with a fake systemctl, ss and xkmsd), and
# every burn-in script's --help and --dry-run. No board, no network, no keys:
# the data here is throwaway text made in a temp directory.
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
	bump
	rm -f "$R/run/unsealed" # every start re-seals the barrier
	mkdir -p "$R/proc/4242"
	echo xkmsd >"$R/proc/4242/comm"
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
# kept in run/unseal.body. /ui/ answers 404 for a build marked NOUI. A call
# with -k/--insecure, or without --cacert naming the server's CA,
# storage/unified-tls/ca-bundle.pem (present; storage/unified-tls/cert.pem and
# storage/ca-bundle.pem do not count), fails like a certificate error: exit 60, no answer,
# and a request body is never read.
R=$XKMS_FAKE_ROOT
printf '%s\n' "$*" >>"$R/run/curl.argv"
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
		code=200 body='{"sealed": false}'
	else code=400 body='{"error":"invalid secret"}'; fi ;;
https://*/ui/)
	case $(cat "$R/usr/local/bin/xkmsd") in
	*NOUI*) code=404 body='404 page not found' ;;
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
# answer without a signature.
k=$FAKE_KMS
a=()
while [ $# -gt 0 ]; do case $1 in -o | --server) shift 2 ;; *) a+=("$1"); shift ;; esac; done
set -- "${a[@]}"
[ "$1" = key ] || exit 2
v=$2 id=${3:-}
case " ${FAKE_CTL_FAIL:-} " in *" $v "*) echo "error: $v failed" >&2; exit 1 ;; esac
# FAKE_CTL_SEALED: like xkmsd, a sealed barrier refuses every key request
[ -z "${FAKE_CTL_SEALED:-}" ] || [ -e "$XKMS_FAKE_ROOT/run/unsealed" ] || { echo "error: barrier is sealed" >&2; exit 1; }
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
encrypt) [ -e "$k/$id" ] && echo "{\"ciphertext\":\"c-$(<"$k/$id")-$4\",\"nonce\":\"n\",\"tag\":\"t\"}" ;;
decrypt) [ -e "$k/$id" ] && m=$(<"$k/$id") && case $4 in "c-$m-"*) echo "${4#"c-$m-"}" ;; *) echo "error: message authentication failed" >&2; exit 1 ;; esac ;;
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
# FAKE_MV_FAIL or FAKE_RM_FAIL; otherwise the host's tool.
for tool in mv rm; do
	cat >"$fakebin/$tool" <<'EOF'
#!/bin/bash
tool=${0##*/}
var=FAKE_${tool^^}_FAIL
pat=${!var:-}
if [ -n "$pat" ]; then
	for a; do
		# shellcheck disable=SC2053 # $pat is a glob on purpose
		[[ $a != $pat ]] || { echo "$tool: stub failure on $a" >&2; exit 1; }
	done
fi
exec "${0%/*}/../hosttools/$tool" "$@"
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
export PATH=$fakebin:$tmp/hosttools

mkbin() { # mkbin <file> <commit> [marker...]: a fake xkmsd
	local f=$1 c=$2
	shift 2
	printf '#!/bin/sh\necho "  Git Commit: %s"\n# %s\n' "$c" "$*" >"$f"
	chmod 755 "$f"
}

mkbuild() { # mkbuild <dir> <commit> [marker...]
	local d=$1 c=$2 h
	shift 2
	mkdir -p "$d"
	mkbin "$d/xkmsd" "$c" "$@"
	h=$(sha256sum "$d/xkmsd" | cut -d' ' -f1)
	printf 'go-xkms-commit: %s\nsha256: %s  xkmsd\n' "$c" "$h" >"$d/manifest.txt"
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

# --- usage and dry-run -------------------------------------------------------
D "$tmp/u.log" --help
ok "deploy --help exits 0" [ "$RC" = 0 ]
ok "deploy --help names --rollback" out_has "$tmp/u.log" "--rollback"
export FAKE_SSH_LOG=$tmp/ssh.log
: >"$FAKE_SSH_LOG"
mkbuild "$tmp/b-new" NEWCOMMIT
XKMS_STAMP=20260101T000000Z D "$tmp/dry.log" --dry-run board.invalid "$tmp/b-new"
ok "deploy --dry-run exits 0" [ "$RC" = 0 ]
ok "deploy --dry-run prints a plan" out_has "$tmp/dry.log" "plan:"
ok "deploy --dry-run never calls ssh" [ ! -s "$FAKE_SSH_LOG" ]
D "$tmp/bad.log" onlyone
ok "deploy with one argument is a usage error" [ "$RC" = 2 ]

# --- success path ------------------------------------------------------------
R=$tmp/boardA
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapA"
XKMS_STAMP=20260101T000001Z D "$tmp/ok.log" board.invalid "$tmp/b-new"
ok "success: exit 0" [ "$RC" = 0 ]
ok "success: new binary installed" cmp -s "$tmp/b-new/xkmsd" "$R/usr/local/bin/xkmsd"
ok "success: unit active" [ "$(cat "$R/run/state")" = active ]
ok "success: backup has a SHA256SUMS list" [ -s "$R/var/backups/xkms/20260101T000001Z/SHA256SUMS" ]
ok "success: backup holds the old binary byte for byte" cmp -s "$R/var/backups/xkms/20260101T000001Z/xkmsd" "$tmp/snapA/xkmsd"
ok "success: backup holds the old data" diff -r "$R/var/backups/xkms/20260101T000001Z/var-lib-xkms" "$tmp/snapA/var-lib-xkms"
ok "success: no staged binary left" [ ! -e "$R/usr/local/bin/.xkmsd.new" ]
ok "success: secrets are not printed" out_lacks "$tmp/ok.log" SECRETMATERIAL
ok "success: backup dir is private" [ "$(stat -c %a "$R/var/backups/xkms")" = 700 ]
ok "success: a sealed barrier is reported, not a failure" out_has "$tmp/ok.log" "health: barrier sealed; unseal with --unseal-file or the UI"
ok "success: /ui/ is probed and serves the console" out_has "$tmp/ok.log" "health: /ui/ serves the console"
ok "success: the probes use the listener address, not loopback" out_lacks "$R/run/curl.argv" "127.0.0.1"
ok "success: the status probe carries the admin client cert" out_has "$R/run/curl.argv" "--cert $R/var/lib/xkms/storage/admin-cert.pem --key $R/var/lib/xkms/storage/admin-key.pem https://"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "success: every HTTPS call checks the server against the board's certificate" bash -c '[ -s "$1" ] && [ "$(grep -c "https://" "$1")" = "$(grep -c -- "--cacert $2/var/lib/xkms/storage/unified-tls/ca-bundle.pem " "$1")" ]' _ "$R/run/curl.argv" "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "success: no HTTPS call is made with -k or --insecure" bash -c '! grep -qE -- "(^| )(-k|--insecure|-[a-zA-Z]*k[a-zA-Z]*)( |$)" "$1"' _ "$R/run/curl.argv"
ok "success: the fake curl refused nothing" [ ! -e "$R/run/curl.refused" ]

# --- --unseal-file: the passphrase reaches the board only on the ssh stdin -------
pp="pp-$RANDOM$RANDOM-$$-\"q\\"
ppb=$(printf '%s' "$pp" | base64 -w0)
pf=$tmp/unseal.pp
printf '%s\n' "$pp" >"$pf"
chmod 600 "$pf"
R=$tmp/board-unseal
mkboard "$R"
export XKMS_FAKE_ROOT=$R
printf '%s' "$pp" >"$R/run/pass"
: >"$FAKE_SSH_LOG"
XKMS_STAMP=20260101T000020Z D "$tmp/unseal.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal: deploy exits 0" [ "$RC" = 0 ]
ok "unseal: the barrier opens" out_has "$tmp/unseal.log" "unseal: barrier unsealed"
ok "unseal: health sees it unsealed" out_has "$tmp/unseal.log" "health: barrier unsealed"
ok "unseal: the body is {\"secret\":<base64>}" [ "$(cat "$R/run/unseal.body")" = "{\"secret\":\"$ppb\"}" ]
ok "unseal: the unseal POST carries the admin client cert" out_has "$R/run/curl.argv" "--cert $R/var/lib/xkms/storage/admin-cert.pem --key $R/var/lib/xkms/storage/admin-key.pem -o /dev/null"
ok "unseal: the passphrase is in no curl argv" out_lacks "$R/run/curl.argv" "$pp"
ok "unseal: nor its base64" out_lacks "$R/run/curl.argv" "$ppb"
ok "unseal: the passphrase is in no ssh argv" out_lacks "$FAKE_SSH_LOG" "$pp"
ok "unseal: nor in the output" out_lacks "$tmp/unseal.log" "$pp"
# shellcheck disable=SC2016 # $1/$2 are bash -c positional args, expanded by the inner shell
ok "unseal: no copy of the passphrase is left on the board" bash -c '! grep -rqF -- "$1" "$2/usr" "$2/etc" "$2/var" "$2/tmp" 2>/dev/null' _ "$pp" "$R"
R=$tmp/board-unseal-bad
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapU"
printf '%s' "other-$RANDOM" >"$R/run/pass"
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000021Z D "$tmp/unseal-bad.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal failure: exits nonzero" [ "$RC" = 1 ]
ok "unseal failure: says so with the http code" out_has "$tmp/unseal-bad.log" "unseal: failed (400)"
ok "unseal failure: rolls back like any failed check" out_has "$tmp/unseal-bad.log" "FAILED: unseal failed; restoring backup"
ok "unseal failure: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapU"
ok "unseal failure: the old build runs again" [ "$(cat "$R/run/state")" = active ]

# --- no board CA bundle: the passphrase is never sent, and the deploy rolls back
R=$tmp/board-unseal-noca
mkboard "$R"
export XKMS_FAKE_ROOT=$R
rm -f "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem"
snap "$R" "$tmp/snapN"
printf '%s' "$pp" >"$R/run/pass"
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000022Z D "$tmp/unseal-noca.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal without the board certificate: exits nonzero" [ "$RC" = 1 ]
ok "unseal without the board certificate: says the passphrase was not sent" out_has "$tmp/unseal-noca.log" "no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem; the passphrase was not sent"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "unseal without the board certificate: no unseal request is made" bash -c '[ ! -e "$1/run/unseal.body" ] && ! grep -qs "/v1/barrier/unseal" "$1/run/curl.argv"' _ "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "unseal without the board certificate: the passphrase is nowhere in the curl argv or output" bash -c '! grep -qsF -- "$1" "$2/run/curl.argv" "$3"' _ "$pp" "$R" "$tmp/unseal-noca.log"
ok "unseal without the board certificate: rolls back" out_has "$tmp/unseal-noca.log" "FAILED: unseal failed; restoring backup"
ok "unseal without the board certificate: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
ok "unseal without the board certificate: the barrier stays sealed" [ ! -e "$R/run/unsealed" ]

# --- the fake curl trusts only the server's CA, unified-tls/ca-bundle.pem. The
# self-signed bootstrap unified-tls/cert.pem and the client-CA root
# storage/ca-bundle.pem do not verify the served chain on the real board.
R=$tmp/board-cafiles
mkboard "$R"
for f in unified-tls/cert.pem ca-bundle.pem; do
	cp "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" "$R/var/lib/xkms/storage/$f"
done
: >"$R/run/curl.argv"
for f in unified-tls/cert.pem ca-bundle.pem; do
	rc=0; XKMS_FAKE_ROOT=$R "$fakebin/curl" -s --cacert "$R/var/lib/xkms/storage/$f" -w '%{http_code}' https://192.0.2.10:8443/ui/ >/dev/null 2>&1 || rc=$?
	ok "fake curl: --cacert storage/$f is refused with exit 60" [ "$rc" = 60 ]
done
rc=0; XKMS_FAKE_ROOT=$R "$fakebin/curl" -s --cacert "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" -w '%{http_code}' https://192.0.2.10:8443/ui/ >/dev/null 2>&1 || rc=$?
ok "fake curl: --cacert storage/unified-tls/ca-bundle.pem is accepted" [ "$rc" = 0 ]

# --- a board with only the old unified-tls/cert.pem (and the client-CA
# storage/ca-bundle.pem) fails closed: no passphrase is sent, and it rolls back
R=$tmp/board-oldca
mkboard "$R"
export XKMS_FAKE_ROOT=$R
mv "$R/var/lib/xkms/storage/unified-tls/ca-bundle.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
cp "$R/var/lib/xkms/storage/unified-tls/cert.pem" "$R/var/lib/xkms/storage/ca-bundle.pem"
snap "$R" "$tmp/snapO"
printf '%s' "$pp" >"$R/run/pass"
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000023Z D "$tmp/oldca.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "only the old unified-tls/cert.pem: exits nonzero" [ "$RC" = 1 ]
ok "only the old unified-tls/cert.pem: names the missing trust anchor" out_has "$tmp/oldca.log" "no board CA bundle at /var/lib/xkms/storage/unified-tls/ca-bundle.pem"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "only the old unified-tls/cert.pem: no unseal request is made" bash -c '[ ! -e "$1/run/unseal.body" ] && ! grep -qs "/v1/barrier/unseal" "$1/run/curl.argv"' _ "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "only the old unified-tls/cert.pem: neither old file is ever passed to --cacert" bash -c '! grep -qsE -- "--cacert [^ ]*(unified-tls/cert\.pem|storage/ca-bundle\.pem)" "$1/run/curl.argv"' _ "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "only the old unified-tls/cert.pem: the passphrase is nowhere in the curl argv or output" bash -c '! grep -qsF -- "$1" "$2/run/curl.argv" "$3"' _ "$pp" "$R" "$tmp/oldca.log"
ok "only the old unified-tls/cert.pem: rolls back" out_has "$tmp/oldca.log" "restoring backup"
ok "only the old unified-tls/cert.pem: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapO"
ok "only the old unified-tls/cert.pem: the barrier stays sealed" [ ! -e "$R/run/unsealed" ]

# --- the sealed window: the daemon serves its self-signed bootstrap
# unified-tls/cert.pem until the unseal, and a CA-bundle chain after it
R=$tmp/board-bootstrap
mkboard "$R"
export XKMS_FAKE_ROOT=$R
# a throwaway bootstrap cert made now, like the daemon's: a CN naming the
# board and no extensions (no SAN), so only that name verifies; the key
# stays in $tmp and nothing is committed
bootname=xkms-boot-test
# openssl makes the cert and serves it below; without it this test fails
# rather than skip (the toolchain image installs it)
command -v openssl >/dev/null || {
	fail "sealed-window TLS" "openssl is not installed; these tests need it"
	exit 1
}
mkdir -p "$tmp/tls"
printf '[e]\nsubjectKeyIdentifier=none\nauthorityKeyIdentifier=none\n' >"$tmp/tls/noext.cnf"
openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$tmp/tls/boot-key.pem" \
	-subj "/CN=$bootname" -out "$tmp/tls/boot.csr" 2>/dev/null &&
	openssl x509 -req -in "$tmp/tls/boot.csr" -key "$tmp/tls/boot-key.pem" -days 1 \
		-extfile "$tmp/tls/noext.cnf" -extensions e -out "$tmp/tls/boot.pem" 2>/dev/null ||
	echo "openssl cannot make the test bootstrap cert" >&2
# shellcheck disable=SC2016 # $1 is a bash -c positional arg, expanded by the inner shell
ok "bootstrap cert: CN only, no extensions" bash -c 'openssl x509 -in "$1" -noout -text | { ! grep -q "X509v3"; }' _ "$tmp/tls/boot.pem"
cp "$tmp/tls/boot.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
echo "$bootname" >"$R/run/bootname"
touch "$R/run/bootstrap"
printf '%s' "$pp" >"$R/run/pass"
XKMS_STAMP=20260101T000026Z D "$tmp/boot.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "sealed window: deploy exits 0" [ "$RC" = 0 ]
ok "sealed window: the barrier opens" out_has "$tmp/boot.log" "unseal: barrier unsealed"
ok "sealed window: health sees it unsealed" out_has "$tmp/boot.log" "health: barrier unsealed"
ok "sealed window: the unseal POST pins the bootstrap cert by its name" out_has "$R/run/curl.argv" "--cacert $R/var/lib/xkms/storage/unified-tls/cert.pem --resolve $bootname:8443:"
ok "sealed window: the unseal POST goes to the cert's name" out_has "$R/run/curl.argv" "https://$bootname:8443/v1/barrier/unseal"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "sealed window: the /ui/ check uses the CA bundle" bash -c 'grep -F "/ui/" "$1" | grep -qF -- "--cacert $2/var/lib/xkms/storage/unified-tls/ca-bundle.pem " && ! grep -F "/ui/" "$1" | grep -qF "unified-tls/cert.pem"' _ "$R/run/curl.argv" "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "sealed window: no HTTPS call is made with -k or --insecure" bash -c '! grep -qE -- "(^| )(-k|--insecure|-[a-zA-Z]*k[a-zA-Z]*)( |$)" "$1"' _ "$R/run/curl.argv"
ok "sealed window: the passphrase is in no curl argv" out_lacks "$R/run/curl.argv" "$pp"
R=$tmp/board-bootstrap-sealed
mkboard "$R"
export XKMS_FAKE_ROOT=$R
cp "$tmp/board-bootstrap/var/lib/xkms/storage/unified-tls/cert.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
echo "$bootname" >"$R/run/bootname"
touch "$R/run/bootstrap"
XKMS_STAMP=20260101T000027Z D "$tmp/boot-sealed.log" board.invalid "$tmp/b-new"
ok "sealed window, no --unseal-file: deploy exits 0" [ "$RC" = 0 ]
ok "sealed window, no --unseal-file: the sealed barrier is reported" out_has "$tmp/boot-sealed.log" "health: barrier sealed; unseal with --unseal-file or the UI"
ok "sealed window, no --unseal-file: /ui/ answers through the bootstrap pin" out_has "$R/run/curl.argv" "--cacert $R/var/lib/xkms/storage/unified-tls/cert.pem --resolve $bootname:8443:"
ok "sealed window, no --unseal-file: /ui/ goes to the cert's name" out_has "$R/run/curl.argv" "https://$bootname:8443/ui/"

# --- real TLS: the deploy's own r_curl against openssl s_server serving the
# CN-only bootstrap cert on 127.0.0.1, with the host's real curl. curl checks
# the name, so a --cacert probe by address fails, and the deploy's probe by
# the cert's name (--resolve to the address) passes.
R=$tmp/board-tls
mkdir -p "$R/var/lib/xkms/storage/unified-tls"
cp "$tmp/tls/boot.pem" "$R/var/lib/xkms/storage/unified-tls/cert.pem"
fns=$(awk '/^(r_init|r_curl|r_bootname)\(\) \{/,/^\}/' "$deploy")
tlsport="" sp=""
for _ in 1 2 3 4 5; do
	p=$((20000 + RANDOM % 20000))
	openssl s_server -quiet -accept "127.0.0.1:$p" -cert "$tmp/tls/boot.pem" -key "$tmp/tls/boot-key.pem" -www </dev/null >/dev/null 2>&1 &
	sp=$!
	i=0
	while [ "$i" -lt 50 ] && kill -0 "$sp" 2>/dev/null; do
		if (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then tlsport=$p; break; fi
		i=$((i + 1))
		sleep 0.1
	done
	[ -z "$tlsport" ] || break
	kill "$sp" 2>/dev/null
	wait "$sp" 2>/dev/null || :
done
ok "real TLS: openssl s_server listens on 127.0.0.1" [ -n "$tlsport" ]
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: a plain --cacert probe by IP fails the name check" bash -c '"$1/curl" -s -o /dev/null --max-time 5 --cacert "$2" "https://127.0.0.1:$3/"; [ $? = 60 ]' _ "$tmp/hosttools" "$tmp/tls/boot.pem" "$tlsport"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: the deploy's bootstrap probe passes through --resolve" bash -c 'eval "$1"; R=$2; PATH=$4; r_init; [ "$(CURLCA=$BOOTCA r_curl --max-time 5 -o /dev/null -w "%{http_code}" "https://127.0.0.1:$3/")" = 200 ]' _ "$fns" "$R" "$tlsport" "$tmp/hosttools"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "real TLS: the CA-bundle path is unchanged (no bundle, no request)" bash -c 'eval "$1"; R=$2; r_init; r_curl --max-time 5 "https://127.0.0.1:$3/"; [ $? = 77 ]' _ "$fns" "$R" "$tlsport"
[ -z "$sp" ] || { kill "$sp" 2>/dev/null; wait "$sp" 2>/dev/null || :; }
# a bootstrap cert that names no host is refused before any request
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$tmp/tls/noname-key.pem" \
	-subj "/O=xkms" -days 1 -out "$R/var/lib/xkms/storage/unified-tls/cert.pem" 2>/dev/null
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "bootstrap cert without a name: refused (78), no request" bash -c 'eval "$1"; R=$2; r_init; curl() { echo called >"$R/curl.called"; }; CURLCA=$BOOTCA r_curl "https://127.0.0.1:1/" 2>/dev/null; [ $? = 78 ] && [ ! -e "$R/curl.called" ]' _ "$fns" "$R"
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "bootstrap cert without a name: the reason names it" bash -c 'eval "$1"; R=$2; r_init; r_bootname "$BOOTCA" 2>&1 | grep -q "has no host name"' _ "$fns" "$R"

# --- two listeners, the gRPC one (9443) first: XKMS_PORT unset probes the
# REST one, 8443, and never 9443
for probe in ss netstat; do
	R=$tmp/board-2l-$probe
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	FAKE_TOOLS=$probe FAKE_LFIRST=0.0.0.0:9443 XKMS_STAMP=20260101T000028Z D "$tmp/2l-$probe.log" board.invalid "$tmp/b-new"
	ok "two listeners ($probe), gRPC first: deploy exits 0" [ "$RC" = 0 ]
	ok "two listeners ($probe): the REST port 8443 is probed" out_has "$R/run/curl.argv" ":8443/v1/barrier/status"
	ok "two listeners ($probe): the gRPC port 9443 never is" out_lacks "$R/run/curl.argv" ":9443/"
done
chmod 644 "$pf"
: >"$FAKE_SSH_LOG"
D "$tmp/unseal-mode.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal file mode 644: refused" [ "$RC" != 0 ]
ok "unseal file mode 644: says why" out_has "$tmp/unseal-mode.log" "must be mode 600"
ok "unseal file mode 644: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
chmod 600 "$pf"
# --- an unseal file whose first line is empty is refused before any ssh -------
pfe=$tmp/unseal-empty.pp
printf '\nsecret-%s\n' "$RANDOM$RANDOM" >"$pfe"
chmod 600 "$pfe"
: >"$FAKE_SSH_LOG"
D "$tmp/unseal-empty.log" --unseal-file "$pfe" board.invalid "$tmp/b-new"
ok "unseal file with an empty first line: refused" [ "$RC" != 0 ]
ok "unseal file with an empty first line: says why" out_has "$tmp/unseal-empty.log" "the first line (the passphrase) is empty"
ok "unseal file with an empty first line: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
printf '\r\nsecret-%s\n' "$RANDOM$RANDOM" >"$pfe"
D "$tmp/unseal-emptycr.log" --unseal-file "$pfe" board.invalid "$tmp/b-new"
ok "unseal file whose first line is a lone CR: refused" [ "$RC" != 0 ]
ok "unseal file whose first line is a lone CR: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]
# --- a line after the action on the remote stdin is never executed -----------
R=$tmp/board-stray
mkboard "$R"
export XKMS_FAKE_ROOT=$R
mark=$tmp/stray.mark
pfc=$tmp/unseal-cmd.pp
printf 'touch %s.pp\n' "$mark" >"$pfc"
chmod 600 "$pfc"
printf 'touch %s.pp' "$mark" >"$R/run/pass"
FAKE_SSH_TAIL="touch $mark" XKMS_STAMP=20260101T000024Z D "$tmp/stray.log" --unseal-file "$pfc" board.invalid "$tmp/b-new"
ok "stray stdin line: the deploy still exits 0" [ "$RC" = 0 ]
ok "stray stdin line: the barrier opens" out_has "$tmp/stray.log" "unseal: barrier unsealed"
ok "stray stdin line: the line after the action is not executed" [ ! -e "$mark" ]
ok "stray stdin line: a command-shaped passphrase is not executed" [ ! -e "$mark.pp" ]
R=$tmp/board-stray-bad
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapS"
printf 'other-%s' "$RANDOM" >"$R/run/pass"
FAKE_SSH_TAIL="touch $mark; exit 0" XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000025Z D "$tmp/stray-bad.log" --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "stray stdin line: a failing action's status still reaches the deploy" [ "$RC" = 1 ]
ok "stray stdin line: the failed unseal rolls back" out_has "$tmp/stray-bad.log" "FAILED: unseal failed; restoring backup"
ok "stray stdin line: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapS"
ok "stray stdin line: the failing run executed no stray line either" [ ! -e "$mark" ]
: >"$FAKE_SSH_LOG"
D "$tmp/unseal-dry.log" --dry-run --unseal-file "$pf" board.invalid "$tmp/b-new"
ok "unseal dry-run: exits 0" [ "$RC" = 0 ]
ok "unseal dry-run: plans the unseal" out_has "$tmp/unseal-dry.log" "plan: unseal:"
ok "unseal dry-run: plans the UI probe" out_has "$tmp/unseal-dry.log" "plan: UI: GET"
ok "unseal dry-run: the passphrase is not in the plan" out_lacks "$tmp/unseal-dry.log" "$pp"
ok "unseal dry-run: contacts nothing" [ ! -s "$FAKE_SSH_LOG" ]

# --- a build without the console: /ui/ 404 fails the deploy and rolls back ------
R=$tmp/board-noui
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-noui" NOUICOMMIT NOUI
XKMS_STAMP=20260101T000022Z D "$tmp/noui.log" board.invalid "$tmp/b-noui"
ok "/ui/ 404: exit 1" [ "$RC" = 1 ]
ok "/ui/ 404: says why" out_has "$tmp/noui.log" "health: GET /ui/ answered 404"
ok "/ui/ 404: rolls back" out_has "$tmp/noui.log" "FAILED: health check failed"
ok "/ui/ 404: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"

# --- a transfer curl did not finish is a failed check, whatever arrived first
R=$tmp/board-partui
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-partui" PARTUICOMMIT PARTIALUI
XKMS_STAMP=20260101T000030Z D "$tmp/partui.log" board.invalid "$tmp/b-partui"
ok "partial /ui/: the fake sent 200 and the <title>, then cut the transfer" out_has "$R/run/curl.partial" "/ui/"
ok "partial /ui/: exit 1" [ "$RC" = 1 ]
ok "partial /ui/: says curl failed" out_has "$tmp/partui.log" "health: GET /ui/ failed (curl exit 18)"
ok "partial /ui/: never reports the console served" out_lacks "$tmp/partui.log" "/ui/ serves the console"
ok "partial /ui/: rolls back" out_has "$tmp/partui.log" "FAILED: health check failed"
ok "partial /ui/: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
ok "partial /ui/: the old build runs again" [ "$(cat "$R/run/state")" = active ]
R=$tmp/board-partstatus
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
mkbuild "$tmp/b-partstatus" PARTSTCOMMIT PARTIALSTATUS
XKMS_STAMP=20260101T000031Z D "$tmp/partstatus.log" board.invalid "$tmp/b-partstatus"
ok "partial barrier status: the fake cut the transfer" out_has "$R/run/curl.partial" "/v1/barrier/status"
ok "partial barrier status: exit 1" [ "$RC" = 1 ]
ok "partial barrier status: says there was no status" out_has "$tmp/partstatus.log" "health: no barrier status from https://"
ok "partial barrier status: rolls back" out_has "$tmp/partstatus.log" "FAILED: health check failed"
ok "partial barrier status: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
R=$tmp/board-partunseal
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapN"
printf '%s' "$pp" >"$R/run/pass"
mkbuild "$tmp/b-partunseal" PARTUNCOMMIT PARTIALUNSEAL
XKMS_HEALTH_WAIT=2 XKMS_STAMP=20260101T000032Z D "$tmp/partunseal.log" --unseal-file "$pf" board.invalid "$tmp/b-partunseal"
ok "partial unseal: the fake answered 200, then cut the transfer" out_has "$R/run/curl.partial" "/v1/barrier/unseal"
ok "partial unseal: exit 1" [ "$RC" = 1 ]
ok "partial unseal: says curl failed, with the code it saw" out_has "$tmp/partunseal.log" "unseal: failed (curl exit 18, http 200)"
ok "partial unseal: rolls back" out_has "$tmp/partunseal.log" "FAILED: unseal failed; restoring backup"
ok "partial unseal: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapN"
ok "partial unseal: the passphrase is not in the output" out_lacks "$tmp/partunseal.log" "$pp"

# --- the listener probe: ss, netstat, or /proc/net/tcp only ----------------------
ok "default fake board has no ss" bash -c '! type ss >/dev/null 2>&1'
ok "default fake board has no netstat" bash -c '! type netstat >/dev/null 2>&1'
for probe in "ss" "netstat"; do
	R=$tmp/board-$probe
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	FAKE_TOOLS=$probe XKMS_STAMP=20260101T000010Z D "$tmp/probe-$probe.log" board.invalid "$tmp/b-new"
	ok "probe $probe: deploy succeeds" [ "$RC" = 0 ]
done
R=$tmp/board-proc-port
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_PORT=8443 XKMS_STAMP=20260101T000011Z D "$tmp/probe-port.log" board.invalid "$tmp/b-new"
ok "probe /proc only: listener on the port is found" [ "$RC" = 0 ]
R=$tmp/board-proc-sshd
mkboard "$R"
export XKMS_FAKE_ROOT=$R
touch "$R/run/sshd"
XKMS_STAMP=20260101T000013Z D "$tmp/probe-sshd.log" board.invalid "$tmp/b-new"
ok "probe /proc only, another listener first: deploy succeeds" [ "$RC" = 0 ]
# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
ok "probe /proc only, another listener first: the fixture lists port 22 first" bash -c 'sed -n 2p "$1" | grep -q ":0016 "' _ "$R/proc/net/tcp"
ok "probe /proc only, another listener first: the daemon's port 8443 is probed" out_has "$R/run/curl.argv" ":8443/v1/barrier/status"
ok "probe /proc only, another listener first: port 22 is never probed" out_lacks "$R/run/curl.argv" ":22/"
# the daemon's socket only in /proc/net/tcp6 (a Go ":8443" bind), XKMS_PORT unset
n=20
for six in wild:192.0.2.10 addr:'[2001:db8:0:0:0:0:0:5]' mapped:192.0.2.7 uihost:'[2001:db8::9]'; do
	mode=${six%%:*} want=${six#*:} n=$((n + 1))
	R=$tmp/board-tcp6-$mode
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	if [ "$mode" = uihost ]; then echo wild >"$R/run/tcp6"; else echo "$mode" >"$R/run/tcp6"; fi
	uih=""
	[ "$mode" != uihost ] || uih=2001:db8::9
	XKMS_UI_HOST=$uih XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-tcp6-$mode.log" board.invalid "$tmp/b-new"
	ok "probe tcp6 only ($mode): deploy succeeds" [ "$RC" = 0 ]
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "probe tcp6 only ($mode): the fixture has no IPv4 listener" bash -c '[ "$(wc -l <"$1")" = 1 ]' _ "$R/proc/net/tcp"
	ok "probe tcp6 only ($mode): the daemon is probed at https://$want:8443" out_has "$R/run/curl.argv" "https://$want:8443/v1/barrier/status"
	ok "probe tcp6 only ($mode): the unowned port-22 listener listed first is skipped" out_lacks "$R/run/curl.argv" ":22/"
done
# ss and netstat reporting an IPv6 listener: the same URL forms
for six in 'ss|[2001:db8::5]:8443|[2001:db8::5]' 'netstat|2001:db8::5:8443|[2001:db8::5]' \
	'ss|[::]:8443|[::1]' 'netstat|:::8443|192.0.2.10' 'ss|[::ffff:192.0.2.7]:8443|192.0.2.7'; do
	probe=${six%%|*} rest=${six#*|} want=${six##*|} n=$((n + 1))
	laddr=${rest%|*}
	R=$tmp/board-$probe-v6-$n
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	FAKE_LADDR=$laddr FAKE_TOOLS=$probe XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-$probe-v6-$n.log" board.invalid "$tmp/b-new"
	ok "probe $probe, IPv6 listener $laddr: deploy succeeds" [ "$RC" = 0 ]
	ok "probe $probe, IPv6 listener $laddr: probed at https://$want:8443" out_has "$R/run/curl.argv" "https://$want:8443/v1/barrier/status"
done
# a wildcard listener is probed on a board address of its own family:
# name|ss/netstat|their address|run/tcp6|hostname -I|ip -4|ip -6|expected host
while IFS='|' read -r name tools laddr t6 hosts ip4 ip6 want; do
	n=$((n + 1))
	R=$tmp/board-fam-$n
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	[ -z "$t6" ] || echo "$t6" >"$R/run/tcp6"
	FAKE_TOOLS=$tools FAKE_LADDR=$laddr FAKE_HOSTS_I=$hosts FAKE_IP4=$ip4 FAKE_IP6=$ip6 \
		XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-fam-$n.log" board.invalid "$tmp/b-new"
	ok "address family, $name: deploy succeeds" [ "$RC" = 0 ]
	ok "address family, $name: probed at https://$want:8443" out_has "$R/run/curl.argv" "https://$want:8443/v1/barrier/status"
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "address family, $name: every probe used that host" bash -c '! grep -v -F -- "https://$1:8443/" "$2" | grep -q https://' _ "$want" "$R/run/curl.argv"
done <<'EOF'
IPv4 wildcard in /proc, hostname -I lists IPv6 first||||2001:db8::10 192.0.2.10|||192.0.2.10
IPv4 wildcard via ss, hostname -I lists IPv6 first|ss|0.0.0.0:8443||2001:db8::10 192.0.2.10|||192.0.2.10
IPv4 wildcard via netstat, hostname -I lists IPv6 first|netstat|0.0.0.0:8443||2001:db8::10 192.0.2.10|||192.0.2.10
IPv4 wildcard, hostname -I has only IPv6, ip -4 has one||||2001:db8::10|192.0.2.11|2001:db8::11|192.0.2.11
IPv4 wildcard, BusyBox hostname, ip -4 has one|||||192.0.2.11|2001:db8::11|192.0.2.11
IPv6-only wildcard via ss, hostname -I lists IPv4 first|ss|[::]:8443||192.0.2.10 2001:db8::10|||[2001:db8::10]
IPv6-only wildcard via ss, hostname -I has only IPv4, ip -6 has one|ss|[::]:8443||192.0.2.10|192.0.2.11|2001:db8::11|[2001:db8::11]
IPv6 wildcard in /proc/net/tcp6, hostname -I lists IPv4 first|||wild|192.0.2.10 2001:db8::10|||[2001:db8::10]
IPv6 wildcard via netstat, hostname -I lists IPv4 first|netstat|:::8443||192.0.2.10 2001:db8::10|||[2001:db8::10]
dual-stack wildcard via ss, hostname -I lists IPv6 first|ss|*:8443||2001:db8::10 192.0.2.10|||192.0.2.10
EOF
# XKMS_UI_HOST must be an address the listener accepts
for six in '|0.0.0.0:8443|2001:db8::9|IPv6; the listener is IPv4 only' 'ss|[::]:8443|192.0.2.9|IPv4; the listener is IPv6 only'; do
	IFS='|' read -r tools laddr uih why <<<"$six"
	n=$((n + 1))
	R=$tmp/board-uifam-$n
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapN"
	FAKE_TOOLS=$tools FAKE_LADDR=$laddr XKMS_UI_HOST=$uih XKMS_STAMP=20260101T0000${n}Z D "$tmp/probe-uifam-$n.log" board.invalid "$tmp/b-new"
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: deploy fails" [ "$RC" = 1 ]
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: says why" out_has "$tmp/probe-uifam-$n.log" "XKMS_UI_HOST $uih is $why"
	# shellcheck disable=SC2016 # $1.. are bash -c positional args, expanded by the inner shell
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: nothing is probed" bash -c '! [ -s "$1" ] || ! grep -q /ui/ "$1"' _ "$R/run/curl.argv"
	ok "XKMS_UI_HOST $uih on a ${laddr%:*} listener: rolls back" restored "$R" "$tmp/snapN"
done
R=$tmp/board-proc-noport
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_PORT=9999 XKMS_HEALTH_WAIT=1 XKMS_STAMP=20260101T000012Z D "$tmp/probe-noport.log" board.invalid "$tmp/b-new"
ok "probe /proc only: no 0A line for the port fails the deploy" [ "$RC" != 0 ]

# --- health check failure rolls back, byte for byte ---------------------------
for mode in "NOLISTEN" "CORRUPT NOLISTEN" "FAILSTART" "CORRUPT FAILSTART"; do
	R=$tmp/boardB
	rm -rf "$R"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapB"
	# shellcheck disable=SC2086 # $mode is a list of marker words
	mkbuild "$tmp/b-bad" BADCOMMIT $mode
	XKMS_STAMP=20260101T000002Z D "$tmp/bad.log" board.invalid "$tmp/b-bad"
	ok "$mode: exit nonzero" [ "$RC" != 0 ]
	ok "$mode: says why" out_has "$tmp/bad.log" "FAILED"
	ok "$mode: old binary, config and data restored byte for byte" restored "$R" "$tmp/snapB"
	ok "$mode: nothing the new build wrote survives" [ ! -e "$R/var/lib/xkms/newfile" ]
	ok "$mode: old build running again" [ "$(cat "$R/run/state")" = active ]
done

# --- staging refusals leave the board alone -----------------------------------
R=$tmp/boardC
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapC"
mkbuild "$tmp/b-liar" LIARCOMMIT
printf '#!/bin/sh\necho "  Git Commit: SOMETHINGELSE"\n' >"$tmp/b-liar/xkmsd"
D "$tmp/liar.log" board.invalid "$tmp/b-liar"
ok "a build that does not match its manifest is refused" [ "$RC" != 0 ]
ok "refused build: board untouched" restored "$R" "$tmp/snapC"
mkbuild "$tmp/b-lie2" WANTED
mkbin "$tmp/b-lie2/xkmsd" OTHER
printf 'go-xkms-commit: WANTED\nsha256: %s  xkmsd\n' "$(sha256sum "$tmp/b-lie2/xkmsd" | cut -d' ' -f1)" >"$tmp/b-lie2/manifest.txt"
D "$tmp/lie2.log" board.invalid "$tmp/b-lie2"
ok "a binary whose --version does not name the commit is refused" [ "$RC" != 0 ]
ok "version-mismatch: board untouched and running" restored "$R" "$tmp/snapC"
ok "version-mismatch: unit still active" [ "$(cat "$R/run/state")" = active ]
ok "version-mismatch: staged file removed" [ ! -e "$R/usr/local/bin/.xkmsd.new" ]

# --- --rollback --------------------------------------------------------------
R=$tmp/boardD
mkboard "$R"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapD"
XKMS_STAMP=20260101T000003Z D "$tmp/d1.log" board.invalid "$tmp/b-new"
ok "rollback setup: deployed" [ "$RC" = 0 ]
echo "written after the deploy" >"$R/var/lib/xkms/later"
D "$tmp/rb.log" --rollback 20260101T000003Z board.invalid
ok "--rollback exits 0" [ "$RC" = 0 ]
ok "--rollback restores binary, config and data" restored "$R" "$tmp/snapD"
ok "--rollback drops data written after the backup" [ ! -e "$R/var/lib/xkms/later" ]
ok "--rollback leaves the unit active" [ "$(cat "$R/run/state")" = active ]
D "$tmp/rb2.log" --rollback 20250101T000000Z board.invalid
ok "--rollback of a missing backup fails and says so" [ "$RC" != 0 ]
ok "--rollback of a missing backup leaves the board" restored "$R" "$tmp/snapD"
mkdir -p "$tmp/tamper"
cp -a "$R/var/backups/xkms/20260101T000003Z" "$tmp/tamper/keep"
echo tampered >>"$R/var/backups/xkms/20260101T000003Z/var-lib-xkms/db"
D "$tmp/rb3.log" --rollback 20260101T000003Z board.invalid
ok "--rollback refuses a backup that fails its SHA256SUMS" [ "$RC" != 0 ]
ok "--rollback of a tampered backup leaves live data alone" restored "$R" "$tmp/snapD"
D "$tmp/rb4.log" --rollback ../etc board.invalid
ok "--rollback rejects a stamp that is a path" [ "$RC" != 0 ]
D "$tmp/dry2.log" --rollback 20260101T000003Z --dry-run board.invalid
ok "--rollback --dry-run prints a plan" out_has "$tmp/dry2.log" "plan:"

# --- rollback never replaces live state under a running xkmsd ------------------
# stopfail: systemctl stop fails and the unit stays active; linger: the unit
# goes inactive but an xkmsd process survives
for how in stopfail linger; do
	R=$tmp/boardS-$how
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	XKMS_STAMP=20260101T000004Z D "$tmp/s-$how.log" board.invalid "$tmp/b-new"
	ok "$how setup: deployed" [ "$RC" = 0 ]
	echo "written after the deploy" >"$R/var/lib/xkms/later"
	touch "$R/run/$how"
	snap "$R" "$tmp/snapS"
	D "$tmp/rs-$how.log" --rollback 20260101T000004Z board.invalid
	ok "$how: --rollback refuses" [ "$RC" != 0 ]
	ok "$how: --rollback says it left the live tree" out_has "$tmp/rs-$how.log" "live tree untouched"
	ok "$how: binary, config and state byte-identical" restored "$R" "$tmp/snapS"
	ok "$how: no restore copies left behind" [ ! -e "$R/var/lib/xkms.restore" ]
done
R=$tmp/boardS-deploy
mkboard "$R"
export XKMS_FAKE_ROOT=$R
touch "$R/run/stopfail"
snap "$R" "$tmp/snapS"
XKMS_STAMP=20260101T000004Z D "$tmp/s-deploy.log" board.invalid "$tmp/b-new"
ok "stopfail: deploy refuses" [ "$RC" != 0 ]
ok "stopfail: deploy leaves the board byte-identical" restored "$R" "$tmp/snapS"
ok "stopfail: deploy leaves the unit active" [ "$(cat "$R/run/state")" = active ]

# --- mount points: refused before xkmsd is stopped ------------------------------
# A rollback renames the state directories; a mount point (or one inside them)
# cannot be swapped, so deploy and --rollback refuse before stopping anything.
for mnt in var/lib/xkms etc/xkms/tls usr/local/bin/xkmsd; do
	R=$tmp/boardM
	rm -rf "$R"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	snap "$R" "$tmp/snapM"
	FAKE_MOUNTS="$R/$mnt" XKMS_STAMP=20260101T000007Z D "$tmp/m.log" board.invalid "$tmp/b-new"
	ok "mount $mnt: deploy refuses" [ "$RC" != 0 ]
	ok "mount $mnt: says which mount point" out_has "$tmp/m.log" "$R/$mnt is a mount point"
	ok "mount $mnt: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop
	ok "mount $mnt: unit still active" [ "$(cat "$R/run/state")" = active ]
	ok "mount $mnt: board untouched" restored "$R" "$tmp/snapM"
	ok "mount $mnt: no backup made" [ ! -e "$R/var/backups/xkms/20260101T000007Z" ]
done
R=$tmp/boardM2
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_STAMP=20260101T000008Z D "$tmp/m2.log" board.invalid "$tmp/b-new"
ok "mounted rollback setup: deployed" [ "$RC" = 0 ]
echo "written after the deploy" >"$R/var/lib/xkms/later"
snap "$R" "$tmp/snapM2"
: >"$R/run/systemctl.log"
FAKE_MOUNTS="$R/var/lib/xkms" D "$tmp/m2r.log" --rollback 20260101T000008Z board.invalid
ok "mounted state: --rollback refuses" [ "$RC" != 0 ]
ok "mounted state: --rollback says why" out_has "$tmp/m2r.log" "$R/var/lib/xkms is a mount point"
ok "mounted state: --rollback never stopped xkmsd" out_lacks "$R/run/systemctl.log" stop
ok "mounted state: live state byte-identical" restored "$R" "$tmp/snapM2"
ok "mounted state: the backup still verifies" bash -c "cd '$R/var/backups/xkms/20260101T000008Z' && sha256sum -c --quiet SHA256SUMS"
# The mount table holds resolved paths: a mount is found when the path to
# the board's root goes through a symlink too.
rm -rf "$tmp/boardM3" "$tmp/boardM3l"
mkboard "$tmp/boardM3"
ln -s boardM3 "$tmp/boardM3l"
R=$tmp/boardM3l
export XKMS_FAKE_ROOT=$R
FAKE_MOUNTS="$tmp/boardM3/var/lib/xkms" XKMS_STAMP=20260101T000009Z D "$tmp/m3.log" board.invalid "$tmp/b-new"
ok "mount seen through a linked root: deploy refuses" [ "$RC" != 0 ]
ok "mount seen through a linked root: says which mount point" out_has "$tmp/m3.log" "$tmp/boardM3/var/lib/xkms is a mount point"
ok "mount seen through a linked root: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop

# --- symlinks: refused before xkmsd is stopped ----------------------------------
# The backup copies a link as a link, so a rollback would put back the link
# and not the state it points to. A state path that is a symlink, sits under
# one or holds one is refused before anything is stopped.
# linkboard <case>: a fresh board in $R with the symlink of <case>
linkboard() {
	R=$tmp/boardL
	rm -rf "$R"
	mkboard "$R"
	export XKMS_FAKE_ROOT=$R
	case $1 in
	var-is-link)
		mv "$R/var/lib/xkms" "$R/data-xkms"
		ln -s "$R/data-xkms" "$R/var/lib/xkms"
		;;
	parent-is-link)
		mv "$R/var/lib" "$R/var/lib.real"
		ln -s lib.real "$R/var/lib"
		;;
	link-inside)
		echo "outside the tree" >"$R/elsewhere"
		ln -s "$R/elsewhere" "$R/etc/xkms/linked"
		;;
	bin-is-link)
		mv "$R/usr/local/bin/xkmsd" "$R/usr/local/bin/xkmsd.real"
		ln -s "$R/usr/local/bin/xkmsd.real" "$R/usr/local/bin/xkmsd"
		;;
	esac
}
for c in var-is-link parent-is-link link-inside bin-is-link; do
	linkboard "$c"
	snap "$R" "$tmp/snapL"
	XKMS_STAMP=20260101T000010Z D "$tmp/l.log" board.invalid "$tmp/b-new"
	ok "$c: deploy refuses" [ "$RC" != 0 ]
	ok "$c: says it is a symlink" out_has "$tmp/l.log" "is a symlink at, above or inside"
	ok "$c: xkmsd was never stopped" out_lacks "$R/run/systemctl.log" stop
	ok "$c: board untouched" restored "$R" "$tmp/snapL"
	ok "$c: no backup made" [ ! -e "$R/var/backups/xkms/20260101T000010Z" ]
done
# A rollback refuses a live tree that became a link, and a backup that
# holds one (as an older deploy could make).
linkboard none
XKMS_STAMP=20260101T000011Z D "$tmp/l2.log" board.invalid "$tmp/b-new"
ok "linked rollback setup: deployed" [ "$RC" = 0 ]
mv "$R/var/lib/xkms" "$R/data-xkms"
ln -s "$R/data-xkms" "$R/var/lib/xkms"
snap "$R" "$tmp/snapL2"
: >"$R/run/systemctl.log"
D "$tmp/l2r.log" --rollback 20260101T000011Z board.invalid
ok "linked live state: --rollback refuses" [ "$RC" != 0 ]
ok "linked live state: --rollback says why" out_has "$tmp/l2r.log" "$R/var/lib/xkms is a symlink"
ok "linked live state: --rollback never stopped xkmsd" out_lacks "$R/run/systemctl.log" stop
ok "linked live state: board untouched" restored "$R" "$tmp/snapL2"
linkboard none
XKMS_STAMP=20260101T000012Z D "$tmp/l3.log" board.invalid "$tmp/b-new"
ok "linked backup setup: deployed" [ "$RC" = 0 ]
ln -s /nonexistent "$R/var/backups/xkms/20260101T000012Z/etc-xkms/linked"
snap "$R" "$tmp/snapL3"
: >"$R/run/systemctl.log"
D "$tmp/l3r.log" --rollback 20260101T000012Z board.invalid
ok "linked backup: --rollback refuses" [ "$RC" != 0 ]
ok "linked backup: --rollback says why" out_has "$tmp/l3r.log" "holds symlinks"
ok "linked backup: --rollback never stopped xkmsd" out_lacks "$R/run/systemctl.log" stop
ok "linked backup: board untouched" restored "$R" "$tmp/snapL3"

# --- a failing mv or rm stops the restore with the backup intact ---------------
R=$tmp/boardV
mkboard "$R"
export XKMS_FAKE_ROOT=$R
XKMS_STAMP=20260101T000009Z D "$tmp/v.log" board.invalid "$tmp/b-new"
ok "mv/rm failure setup: deployed" [ "$RC" = 0 ]
bk=$R/var/backups/xkms/20260101T000009Z
echo "written after the deploy" >"$R/var/lib/xkms/later"
snap "$R" "$tmp/snapV"
FAKE_MV_FAIL="$R/var/lib/xkms.old" D "$tmp/vmv.log" --rollback 20260101T000009Z board.invalid
ok "mv failure: --rollback exits nonzero" [ "$RC" != 0 ]
ok "mv failure: says the swap failed" out_has "$tmp/vmv.log" "swapping $R/var/lib/xkms failed"
ok "mv failure: names the backup" out_has "$tmp/vmv.log" "the backup $bk is intact"
ok "mv failure: the backup still verifies" bash -c "cd '$bk' && sha256sum -c --quiet SHA256SUMS"
ok "mv failure: the half-done swap is put back" restored "$R" "$tmp/snapV"
FAKE_RM_FAIL="$R/var/lib/xkms.old" D "$tmp/vrm.log" --rollback 20260101T000009Z board.invalid
ok "rm failure: --rollback exits nonzero" [ "$RC" != 0 ]
ok "rm failure: names the backup" out_has "$tmp/vrm.log" "the backup is in $bk"
ok "rm failure: the backup still verifies" bash -c "cd '$bk' && sha256sum -c --quiet SHA256SUMS"
ok "rm failure: live state byte-identical" restored "$R" "$tmp/snapV"
FAKE_RM_FAIL="$R/etc/xkms.old" D "$tmp/vrm2.log" --rollback 20260101T000009Z board.invalid
ok "late rm failure: --rollback exits nonzero" [ "$RC" != 0 ]
R=$tmp/boardV2
mkboard "$R"
export XKMS_FAKE_ROOT=$R
mkbuild "$tmp/b-fs" FSCOMMIT FAILSTART
FAKE_MV_FAIL="$R/var/lib/xkms.old" XKMS_STAMP=20260101T000010Z D "$tmp/v2.log" board.invalid "$tmp/b-fs"
ok "deploy, failing mv in rollback: exits nonzero" [ "$RC" != 0 ]
ok "deploy, failing mv in rollback: says where the backup is" out_has "$tmp/v2.log" "RESTORE FAILED: the backup is in /var/backups/xkms/20260101T000010Z"
ok "deploy, failing mv in rollback: the backup still verifies" bash -c "cd '$R/var/backups/xkms/20260101T000010Z' && sha256sum -c --quiet SHA256SUMS"
ok "deploy, failing mv in rollback: the state is still there" [ -s "$R/var/lib/xkms/keys/k1" ]

# --- preflight reserves room for the copies a rollback makes -------------------
R=$tmp/boardF
mkboard "$R"
head -c 4194304 /dev/urandom >"$R/var/lib/xkms/big"
export XKMS_FAKE_ROOT=$R
snap "$R" "$tmp/snapF"
live=0
for n in $(du -sk "$R/usr/local/bin/xkmsd" "$R/etc/xkms" "$R/var/lib/xkms" | cut -f1); do live=$((live + n)); done
# room for one backup and the staged binary, not for a rollback's copies too
FAKE_DF_FREE=$((live + 64)) XKMS_STAMP=20260101T000005Z D "$tmp/df.log" board.invalid "$tmp/b-new"
ok "room for one backup only: preflight refuses" [ "$RC" != 0 ]
ok "room for one backup only: says why" out_has "$tmp/df.log" "copies a rollback makes"
ok "room for one backup only: board untouched" restored "$R" "$tmp/snapF"
ok "room for one backup only: no backup made" [ ! -e "$R/var/backups/xkms/20260101T000005Z" ]
FAKE_DF_FREE=$((2 * live + 64)) XKMS_STAMP=20260101T000006Z D "$tmp/df2.log" board.invalid "$tmp/b-new"
ok "room for backup and rollback: deploy succeeds" [ "$RC" = 0 ]

# --- pruning -----------------------------------------------------------------
R=$tmp/boardE
mkboard "$R"
export XKMS_FAKE_ROOT=$R
for i in 1 2 3 4 5 6 7; do
	XKMS_STAMP=2026010${i}T000000Z D "$tmp/p$i.log" board.invalid "$tmp/b-new"
done
ok "prune: default keeps the newest 5" [ "$(ls "$R/var/backups/xkms" | wc -l)" = 5 ]
ok "prune: the oldest are gone" [ ! -e "$R/var/backups/xkms/20260101T000000Z" ]
ok "prune: the second oldest is gone" [ ! -e "$R/var/backups/xkms/20260102T000000Z" ]
ok "prune: the newest remains" [ -d "$R/var/backups/xkms/20260107T000000Z" ]
XKMS_KEEP=2 XKMS_STAMP=20260108T000000Z D "$tmp/p8.log" board.invalid "$tmp/b-new"
ok "prune: XKMS_KEEP=2 keeps 2" [ "$(ls "$R/var/backups/xkms" | wc -l)" = 2 ]

# --- burn-in lib against the fake xkmsctl --------------------------------------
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

# --- xkmsd-build.sh pins its toolchain and its environment -----------------------
# A stub go reports the release in $gobin/release and records the environment
# it is built in; the go-xkms repository is a local one-commit repository.
gobin=$tmp/gobin
mkdir -p "$gobin"
cat >"$gobin/go" <<EOF
#!/bin/bash
case \$1 in
version) echo "go version \$(cat "$gobin/release") linux/amd64" ;;
build)
	env | LC_ALL=C sort >>"$gobin/build.env"
	echo "\$*" >>"$gobin/build.args"
	find . -type f -not -path './.git/*' | LC_ALL=C sort >>"$gobin/build.files"
	# with the ui tag the stub embeds web/dist/index.html, unless $gobin/noembed
	ui=0
	[[ " \$* " != *" ui "* ]] || [ -e "$gobin/noembed" ] || ui=1
	while [ \$# -gt 0 ]; do case \$1 in -o)
		printf 'stub binary\n' >"\$2"
		[ "\$ui" = 0 ] || cat web/dist/index.html >>"\$2"
		shift ;; esac; shift; done
	;;
env) printf 'linux\namd64\n' ;;
*) exit 2 ;;
esac
EOF
chmod +x "$gobin/go"
gx=$tmp/go-xkms
mkdir -p "$gx"
git -C "$gx" init -q
echo 0.1.0 >"$gx/VERSION"
mkdir -p "$gx/web/dist"
printf '<!doctype html>\n<html><head><title>xKMS Test Console</title></head></html>\n' >"$gx/web/dist/index.html"
git -C "$gx" add VERSION web/dist/index.html
GIT_AUTHOR_DATE=2026-01-02T03:04:05Z GIT_COMMITTER_DATE=2026-01-02T03:04:05Z \
	git -C "$gx" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
gxc=$(git -C "$gx" rev-parse HEAD)
BLD() { # BLD <log> <outdir> <go release> [VAR=value...]: build the fake commit with the stub go; set RC
	local log=$1 out=$2
	echo "$3" >"$gobin/release"
	shift 3
	: >"$gobin/build.env"
	: >"$gobin/build.files"
	: >"$gobin/build.args"
	set +e
	env "$@" PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$out" \
		"$here/scripts/xkms/xkmsd-build.sh" "$gxc" >"$log" 2>&1
	RC=$?
	set -e
}
pin=$(while read -r l; do case $l in go_pin=*) echo "${l#go_pin=}"; break ;; esac; done <"$here/scripts/xkms/xkmsd-build.sh")
ok "build: the script names one pinned release" [ -n "$pin" ]
BLD "$tmp/bld-old.log" "$tmp/bld-old" go1.0.1
ok "build: a go that is not the pinned release is refused" [ "$RC" != 0 ]
ok "build: the refusal names the pin and the go found" out_has "$tmp/bld-old.log" "pinned to $pin, found: go version go1.0.1"
ok "build: refused before any build ran" [ ! -s "$gobin/build.env" ]
ok "build: refused before anything was written" [ ! -e "$tmp/bld-old/$gxc" ]
BLD "$tmp/bld-1.log" "$tmp/bld-1" "$pin" GOFLAGS=-mod=mod GOEXPERIMENT=boringcrypto GOAMD64=v3 GOARM64=v9.0 CGO_ENABLED=1 GOTOOLCHAIN=auto
ok "build: the pinned release builds" [ "$RC" = 0 ]
ok "build: the build ran" [ -s "$gobin/build.env" ]
ok "build: the caller's GOFLAGS did not reach the build" out_lacks "$gobin/build.env" "mod=mod"
ok "build: the caller's GOEXPERIMENT did not reach the build" out_lacks "$gobin/build.env" "boringcrypto"
ok "build: GOFLAGS is empty" out_has "$gobin/build.env" $'\nGOFLAGS=\n'
ok "build: GOEXPERIMENT is empty" out_has "$gobin/build.env" $'\nGOEXPERIMENT=\n'
ok "build: GOTOOLCHAIN=local whatever the caller set" out_has "$gobin/build.env" "GOTOOLCHAIN=local"
ok "build: CGO_ENABLED=0 whatever the caller set" out_has "$gobin/build.env" "CGO_ENABLED=0"
ok "build: GOAMD64 is the default" out_has "$gobin/build.env" $'\nGOAMD64=v1\n'
ok "build: GOARM64 is the default" out_has "$gobin/build.env" $'\nGOARM64=v8.0\n'
ok "build: GOPATH is fixed, outside the source tree" out_has "$gobin/build.env" "GOPATH=$here/build/go-xkms/gopath"
ok "build: GOCACHE is fixed, outside the source tree" out_has "$gobin/build.env" "GOCACHE=$here/build/go-xkms/gocache"
ok "build: the manifest records the pin" out_has "$tmp/bld-1/$gxc/manifest.txt" "go-pinned: $pin"
ok "build: the manifest records GOTOOLCHAIN=local" out_has "$tmp/bld-1/$gxc/manifest.txt" "GOTOOLCHAIN=local"
ok "build: the manifest records the clean GOFLAGS" out_has "$tmp/bld-1/$gxc/manifest.txt" "GOFLAGS= GOEXPERIMENT="
ok "build: the manifest holds no host path" out_lacks "$tmp/bld-1/$gxc/manifest.txt" "$here"
BLD "$tmp/bld-2.log" "$tmp/bld-2" "$pin"
ok "build: a second build of the commit succeeds" [ "$RC" = 0 ]
# The records must carry the pin and the environment, not merely agree: two
# records that both lack them are identical too.
same_pinned_records() {
	local m1=$tmp/bld-1/$gxc/manifest.txt m2=$tmp/bld-2/$gxc/manifest.txt m
	for m in "$m1" "$m2"; do
		out_has "$m" "go-pinned: $pin" || { echo "$m: no go-pinned line"; return 1; }
		out_has "$m" "go-version: go version $pin " || { echo "$m: no go-version line"; return 1; }
		out_has "$m" "env: " || { echo "$m: no env line"; return 1; }
		out_has "$m" "GOTOOLCHAIN=local" || { echo "$m: no GOTOOLCHAIN=local"; return 1; }
		out_has "$m" "GOFLAGS= GOEXPERIMENT=" || { echo "$m: no clean GOFLAGS/GOEXPERIMENT"; return 1; }
	done
	cmp -s "$m1" "$m2"
}
ok "build: two builds of one commit give identical records that carry the pin and the environment" same_pinned_records
ok "build: the pinned build lists the files it was built from" out_has "$gobin/build.files" "./VERSION"
ok "build: the default build passes the ui tag" out_has "$gobin/build.args" " ui -ldflags"
ok "build: the manifest records the embedded console" out_has "$tmp/bld-2/$gxc/manifest.txt" "ui: web/dist embedded in xkmsd (<title>xKMS Test Console</title>)"
touch "$gobin/noembed"
BLD "$tmp/bld-noembed.log" "$tmp/bld-noembed" "$pin"
rm -f "$gobin/noembed"
ok "build: ui tag but no console in the binary is refused" [ "$RC" != 0 ]
ok "build: and the gap is named" out_has "$tmp/bld-noembed.log" "does not embed web/dist"
ok "build: and no binary is left" [ ! -e "$tmp/bld-noembed/$gxc/xkmsd" ]
gx2=$tmp/go-xkms-nodist
git init -q "$gx2"
echo 0.1.0 >"$gx2/VERSION"
git -C "$gx2" add VERSION
git -C "$gx2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
set +e
env PATH="$gobin:$PATH" XKMS_REPO="$gx2" XKMS_SRC="$tmp/gosrc2" XKMS_OUT="$tmp/bld-nodist" \
	"$here/scripts/xkms/xkmsd-build.sh" "$(git -C "$gx2" rev-parse HEAD)" >"$tmp/bld-nodist.log" 2>&1
RC=$?
set -e
ok "build: ui tag on a checkout without web/dist is refused" [ "$RC" != 0 ]
ok "build: and names the missing web/dist/index.html" out_has "$tmp/bld-nodist.log" "has no web/dist/index.html"
no_build_dirs() { # no build.* checkout is left next to the source cache
	local d
	for d in "$tmp"/build.*; do [ ! -e "$d" ] || return 1; done
}
ok "build: no temporary checkout is left behind" no_build_dirs
# The cached source directory holds a stray untracked .go file, an ignored
# one and a modified tracked file: none may reach the build or the record.
echo 'package evil' >"$tmp/gosrc/evil.go"
echo 'package ign' >"$tmp/gosrc/ign.go"
echo 'ign.go' >>"$tmp/gosrc/.git/info/exclude"
echo '9.9.9' >"$tmp/gosrc/VERSION"
BLD "$tmp/bld-3.log" "$tmp/bld-3" "$pin"
ok "build: a cache with stray files still builds, from the commit alone" [ "$RC" = 0 ]
ok "build: the build ran" [ -s "$gobin/build.files" ]
ok "build: the untracked .go file was not in the build tree" out_lacks "$gobin/build.files" "evil.go"
ok "build: the ignored .go file was not in the build tree" out_lacks "$gobin/build.files" "ign.go"
ok "build: the modified VERSION did not reach the record" cmp -s "$tmp/bld-2/$gxc/manifest.txt" "$tmp/bld-3/$gxc/manifest.txt"
ok "build: the record says the source was a fresh checkout" out_has "$tmp/bld-3/$gxc/manifest.txt" "source: fresh checkout of the commit"

# The version stamp: -X on the variables go-xkms defines, for both binaries.
gxs=${gxc:0:12}
XB_DRY() { # XB_DRY <log> [VAR=value...]: the build script's --dry-run on the fake repository; set RC
	local log=$1
	shift
	set +e
	env "$@" PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$tmp/dry-out" \
		"$here/scripts/xkms/xkmsd-build.sh" --dry-run "$gxc" >"$log" 2>&1
	RC=$?
	set -e
}
XB_DRY "$tmp/xb-dry.log"
ok "build dry-run: exits 0" [ "$RC" = 0 ]
ok "build dry-run: the default tags include ui" out_has "$tmp/xb-dry.log" "-tags 'codec_cbor codec_json codec_msgpack pkcs8 frost ui'"
ok "build dry-run: plans the web/dist embed check" out_has "$tmp/xb-dry.log" "plan: tags include ui:"
ok "build dry-run: the plan line names the version ldflags" out_has "$tmp/xb-dry.log" "plan: -ldflags '-s -w -X main.Version=<git describe --tags --always --abbrev=12 of the commit> -X main.GitCommit=<full commit sha> -X main.BuildDate=<commit date, UTC, RFC 3339>' on both binaries"
ok "build dry-run: no host client unless asked" out_lacks "$tmp/xb-dry.log" "host/xkmsctl"
XB_DRY "$tmp/xb-dry-host.log" XKMSCTL_HOST=1
ok "build dry-run: XKMSCTL_HOST=1 plans the host client" out_has "$tmp/xb-dry-host.log" "$tmp/dry-out/<commit>/host/xkmsctl"
ok "build dry-run: wrote nothing" [ ! -e "$tmp/dry-out" ]
BLD "$tmp/bld-bad.log" "$tmp/bld-bad" "$pin" XKMSCTL_HOST=yes
ok "build: XKMSCTL_HOST other than 0 or 1 is refused" [ "$RC" = 2 ]
BLD "$tmp/bld-4.log" "$tmp/bld-4" "$pin"
ok "build: ldflags stamp the full commit" out_has "$gobin/build.args" "-X main.GitCommit=$gxc"
ok "build: ldflags stamp the commit's own date" out_has "$gobin/build.args" "-X main.BuildDate=2026-01-02T03:04:05Z"
# the commit has no tag: describe falls back to the 12-character sha
ok "build: an untagged commit is versioned by its short sha" out_has "$gobin/build.args" "-X main.Version=$gxs "
ok "build: both binaries were stamped" [ "$(wc -l <"$gobin/build.args")" = 2 ]
ok "build: the manifest records the version ldflags" out_has "$tmp/bld-4/$gxc/manifest.txt" "-X main.GitCommit=$gxc -X main.BuildDate=2026-01-02T03:04:05Z"
git -C "$gx" -c user.name=t -c user.email=t@example.invalid -c tag.gpgsign=false tag -a -m rel v0.1.0 "$gxc"
BLD "$tmp/bld-5.log" "$tmp/bld-5" "$pin"
ok "build: a tagged commit is versioned by git describe" out_has "$gobin/build.args" "-X main.Version=v0.1.0 "
# the host client
ok "build: no host client by default" [ ! -e "$tmp/bld-5/$gxc/host" ]
ok "build: no host client in the default manifest" out_lacks "$tmp/bld-5/$gxc/manifest.txt" "host/xkmsctl"
BLD "$tmp/bld-6.log" "$tmp/bld-6" "$pin" XKMSCTL_HOST=1 GOOS=windows GOARCH=s390x
ok "build: XKMSCTL_HOST=1 builds" [ "$RC" = 0 ]
ok "build: the host xkmsctl is in host/" [ -s "$tmp/bld-6/$gxc/host/xkmsctl" ]
ok "build: three go builds ran" [ "$(wc -l <"$gobin/build.args")" = 3 ]
ok "build: the host client is built for the host's GOARCH" out_has "$gobin/build.env" $'\nGOARCH=amd64\n'
ok "build: the board binaries stay linux/arm64" out_has "$gobin/build.env" $'\nGOARCH=arm64\n'
ok "build: the caller's GOOS/GOARCH did not reach the build" out_lacks "$gobin/build.env" "s390x"
ok "build: the host client is still CGO-free" out_lacks "$gobin/build.env" "CGO_ENABLED=1"
ok "build: the host client carries the same stamp" [ "$(grep -c -- "-X main.GitCommit=$gxc" "$gobin/build.args")" = 3 ]
ok "build: the manifest records the host platform" out_has "$tmp/bld-6/$gxc/manifest.txt" "host-xkmsctl: GOOS/GOARCH linux/amd64, CGO_ENABLED=0"
ok "build: the manifest has the host client's sha256" out_has "$tmp/bld-6/$gxc/manifest.txt" "  host/xkmsctl"
ok "build: that sha256 is the file's" out_has "$tmp/bld-6/$gxc/manifest.txt" "sha256: $(sha256sum "$tmp/bld-6/$gxc/host/xkmsctl" | cut -d' ' -f1)  host/xkmsctl"
ok "build: the manifest still holds no host path" out_lacks "$tmp/bld-6/$gxc/manifest.txt" "$here"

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
# (and has no certificates: BI_WRITE_CERT=0).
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

# --- the burn-in scripts unseal xkmsd after every restart (#139) --------------
# The fake board re-seals on every start or restart, and FAKE_CTL_SEALED makes
# the fake xkmsctl refuse every key request while it is sealed, as xkmsd does.
# The passphrase is throwaway text made here.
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
: >"$FAKE_SSH_LOG"
BU "$tmp/u-dur.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "re-sealing board, --unseal-file: durability.sh passes" [ "$RC" = 0 ]
ok "re-sealing board, --unseal-file: each of the 3 restarts is unsealed" [ "$(nunseal)" = 3 ]
ok "re-sealing board, --unseal-file: no sealed line" out_lacks "$tmp/u-dur.log" "xkmsd is sealed"
ok "durability: the passphrase is in no ssh argv" no_pp "$FAKE_SSH_LOG"
ok "durability: the passphrase is in no output" no_pp "$tmp/u-dur.log"
ok "durability: the passphrase is in no file of the work dir (ledgers)" no_pp "$tmp/bi"
ok "durability: the passphrase reached the board as the unseal body" [ "$(cat "$R/run/unseal.body")" = "{\"secret\":\"$(printf '%s' "$upp" | base64 -w0)\"}" ]

t0=$SECONDS
BU "$tmp/u-dur-sealed.log" durability.sh --keys 2 board.invalid
ok "re-sealing board, no --unseal-file: durability.sh FAILs" [ "$RC" != 0 ]
ok "re-sealing board, no --unseal-file: the restart is named sealed" out_has "$tmp/u-dur-sealed.log" "xkmsd is sealed after the graceful restart: pass --unseal-file"
ok "re-sealing board, no --unseal-file: not the generic line" out_lacks "$tmp/u-dur-sealed.log" "xkmsd does not answer after the graceful restart"
ok "re-sealing board, no --unseal-file: FAILs in under 10 s (XKMS_READY_WAIT)" [ $((SECONDS - t0)) -lt 10 ]

# between the restart and the unseal the node is sealed for 2 s: the writers'
# refused creates are unknown, never lost. The deadline (BU_WAIT) leaves room
# for that 2 s: a success after the deadline is rejected
: >"$FAKE_SSH_LOG"
BU_WAIT=6 FAKE_UNSEAL_SLEEP=2 BU "$tmp/u-rl.log" restart-load.sh --writers 2 --cycles 2 --gap-secs 1 --unseal-file "$upf" board.invalid
ok "re-sealing board, --unseal-file: restart-load.sh passes" [ "$RC" = 0 ]
ok "restart-load: graceful and kill -9 restarts are both unsealed" [ "$(nunseal)" = 2 ]
ok "restart-load: creates refused while sealed are unknown" out_has "$tmp/u-rl.log" "never acknowledged (failed or in flight at a stop or cut): unknown, not checked"
ok "restart-load: refused-while-sealed creates are never lost" out_lacks "$tmp/u-rl.log" "CRITICAL"
ok "restart-load: the passphrase is in no ssh argv, output or ledger" no_pp "$FAKE_SSH_LOG" "$tmp/u-rl.log" "$tmp/bi"
BU "$tmp/u-rl-sealed.log" restart-load.sh --writers 1 --cycles 1 --gap-secs 1 board.invalid
ok "re-sealing board, no --unseal-file: restart-load.sh FAILs" [ "$RC" != 0 ]
ok "re-sealing board, no --unseal-file: restart-load names the sealed barrier" out_has "$tmp/u-rl-sealed.log" "xkmsd is sealed after the graceful restart: pass --unseal-file"

FAKE_REBOOT=1 BU "$tmp/u-pl.log" powerloss.sh --hard-reboot --keys 2 --writer-secs 1 --cycles 1 --unseal-file "$upf" board.invalid
ok "re-sealing board: powerloss --hard-reboot passes" [ "$RC" = 0 ]
ok "powerloss: the fake board rebooted" [ "$(cat "$R/proc/sys/kernel/random/boot_id")" != boot-0001 ]
ok "powerloss: xkmsd is unsealed after the reboot" [ "$(nunseal)" = 1 ]
ok "powerloss: the passphrase is in no output or ledger" no_pp "$tmp/u-pl.log" "$tmp/bi"

printf '%s' "other-$RANDOM" >"$R/run/pass"
BU "$tmp/u-wrong.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "wrong passphrase: durability.sh FAILs" [ "$RC" != 0 ]
ok "wrong passphrase: the restart fails on the unseal" out_has "$tmp/u-wrong.log" "the unseal after the graceful restart failed"
printf '%s' "$upp" >"$R/run/pass"

# bad unseal files are refused before any ssh
cp "$upf" "$tmp/u-644.pp"
chmod 644 "$tmp/u-644.pp"
ln -sfn "$upf" "$tmp/u-link.pp"
printf '\n%s\n' "$upp" >"$tmp/u-empty.pp"
chmod 600 "$tmp/u-empty.pp"
mkdir -p "$tmp/statbin"
cat >"$tmp/statbin/stat" <<'EOF'
#!/bin/bash
# Stub stat: the owner (%u) is another user's
case " $* " in *" %u "*) echo $(($(id -u) + 1)) ;; *) exec "${0%/*}/../hosttools/stat" "$@" ;; esac
EOF
chmod +x "$tmp/statbin/stat"
for bad in 644 link empty; do
	: >"$FAKE_SSH_LOG"
	BU "$tmp/u-bad-$bad.log" durability.sh --keys 2 --unseal-file "$tmp/u-$bad.pp" board.invalid
	ok "unseal file ($bad) is refused (usage exit)" [ "$RC" = 2 ]
	ok "unseal file ($bad) is refused before any ssh" [ ! -s "$FAKE_SSH_LOG" ]
done
: >"$FAKE_SSH_LOG"
PATH=$tmp/statbin:$PATH BU "$tmp/u-bad-owner.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "unseal file of another owner is refused" [ "$RC" = 2 ]
ok "unseal file of another owner is refused before any ssh" [ ! -s "$FAKE_SSH_LOG" ]
ok "unseal file of another owner: says so" out_has "$tmp/u-bad-owner.log" "must be owned by the caller"
: >"$FAKE_SSH_LOG"
XKMS_UNSEAL_FILE=$tmp/u-644.pp BU "$tmp/u-bad-env.log" restart-load.sh --writers 1 --cycles 1 board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "XKMS_UNSEAL_FILE is checked too, before any ssh" cond '[ "$RC" = 2 ] && [ ! -s "$FAKE_SSH_LOG" ]'

# --- xkmsd-deploy.sh --unseal-only and --barrier-status ------------------------
rm -f "$R/run/unsealed"
echo active >"$R/run/state"
: >"$FAKE_SSH_LOG"
: >"$R/run/systemctl.log"
D "$tmp/uo.log" --unseal-only --unseal-file "$upf" board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only: unseals a sealed daemon" cond '[ "$RC" = 0 ] && [ -e "$R/run/unsealed" ]'
ok "--unseal-only: says so" out_has "$tmp/uo.log" "health: barrier unsealed"
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only: no stop or start" cond '! grep -qE "^(stop|start|restart|kill)" "$R/run/systemctl.log"'
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only: no install or backup" cond '[ ! -d "$R/var/backups/xkms" ] && out_has "$R/usr/local/bin/xkmsd" OLDCOMMIT'
ok "--unseal-only: the passphrase is in no ssh argv or output" no_pp "$FAKE_SSH_LOG" "$tmp/uo.log"
D "$tmp/uo-again.log" --unseal-only --unseal-file "$upf" board.invalid
ok "--unseal-only: an unsealed barrier is left alone, exit 0" [ "$RC" = 0 ]
ok "--unseal-only: reports already unsealed" out_has "$tmp/uo-again.log" "unseal: barrier already unsealed"
rm -f "$R/run/unsealed"
printf '%s' "other-$RANDOM" >"$R/run/pass"
D "$tmp/uo-wrong.log" --unseal-only --unseal-file "$upf" board.invalid
ok "--unseal-only: a wrong passphrase exits 1" [ "$RC" = 1 ]
printf '%s' "$upp" >"$R/run/pass"
D "$tmp/bs.log" --barrier-status board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--barrier-status: reports the sealed barrier" cond '[ "$RC" = 0 ] && out_has "$tmp/bs.log" "health: barrier sealed"'
: >"$FAKE_SSH_LOG"
D "$tmp/uo-rb.log" --unseal-only --unseal-file "$upf" --rollback 20260101T000000Z board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only refuses --rollback" cond '[ "$RC" != 0 ] && out_has "$tmp/uo-rb.log" "refuse --rollback"'
D "$tmp/uo-nf.log" --unseal-only board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only needs --unseal-file" cond '[ "$RC" != 0 ] && out_has "$tmp/uo-nf.log" "needs --unseal-file"'
D "$tmp/uo-bd.log" --unseal-only --unseal-file "$upf" board.invalid "$tmp/b-new"
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only refuses a build dir" cond '[ "$RC" != 0 ] && out_has "$tmp/uo-bd.log" "no build dir"'
D "$tmp/uo-dry.log" --dry-run --unseal-only --unseal-file "$upf" board.invalid
# shellcheck disable=SC2016 # cond evaluates it
ok "--unseal-only --dry-run exits 0 with a plan" cond '[ "$RC" = 0 ] && out_has "$tmp/uo-dry.log" "plan: ssh board.invalid: no stop, install or backup"'
D "$tmp/uo-644.log" --unseal-only --unseal-file "$tmp/u-644.pp" board.invalid
ok "--unseal-only refuses a mode 644 file" [ "$RC" != 0 ]
ok "--unseal-only refusals and --dry-run contact nothing" [ ! -s "$FAKE_SSH_LOG" ]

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

# the unseal retries end at a deadline, not after a count: each attempt here
# takes 2 s and finds no listener; XKMS_READY_WAIT=3 must give up within ~5 s
# (a count of 3 would take 8 s or more)
cat >"$tmp/slow-deploy" <<'EOF'
#!/bin/bash
echo x >>"$SLOW_COUNT"
sleep 2
echo "unseal: failed (no listener address for xkmsd)"
exit 1
EOF
chmod +x "$tmp/slow-deploy"
: >"$tmp/slow-count"
t0=$SECONDS
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
SLOW_COUNT=$tmp/slow-count XKMS_DEPLOY=$tmp/slow-deploy XKMS_READY_WAIT=3 XKMS_UNSEAL_FILE=$upf \
	LB "$tmp/slow.log" 'bi_unseal'
t1=$((SECONDS - t0))
ok "unseal retries: a board that never comes up fails" [ "$RC" != 0 ]
ok "unseal retries: give up at the deadline (<7 s, took ${t1}s)" [ "$t1" -lt 7 ]
ok "unseal retries: at most 2 attempts of 2 s in 3 s" [ "$(grep -c . "$tmp/slow-count")" -le 2 ]
ok "unseal retries: says it gave up" out_has "$tmp/slow.log" "the unseal gave up"

# no attempt runs past the deadline. (a) a stalled ssh: the stub prints nothing
# and waits on a child, as the deploy waits on its ssh; the whole attempt,
# child included, must be gone at the deadline
cat >"$tmp/stall-deploy" <<'EOF'
#!/bin/bash
echo $$ >"$STALL_PIDS"
sleep "${STALL_SECS:-30}" &
echo $! >>"$STALL_PIDS"
wait
exit 1
EOF
chmod +x "$tmp/stall-deploy"
gave3="the unseal gave up: xkmsd did not unseal within 3s after the restart"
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
stall_bounded() { # stall_bounded <secs> <log>: gave up, and in under 7 s
	[ "$1" -lt 7 ] && out_has "$2" "$gave3"
}
: >"$tmp/stall-pids"
t0=$SECONDS
STALL_PIDS=$tmp/stall-pids XKMS_DEPLOY=$tmp/stall-deploy XKMS_READY_WAIT=3 XKMS_UNSEAL_FILE=$upf \
	LB "$tmp/stall.log" 'bi_unseal'
t1=$((SECONDS - t0))
ok "unseal deadline, stalled ssh: fails" [ "$RC" != 0 ]
ok "unseal deadline, stalled ssh: says it gave up, in under 7 s (took ${t1}s)" stall_bounded "$t1" "$tmp/stall.log"
ok "unseal deadline, stalled ssh: the stub ran" [ "$(grep -c . "$tmp/stall-pids")" = 2 ]
ok "unseal deadline, stalled ssh: the stub and its child are gone" pids_gone "$tmp/stall-pids"

# (b) a success that comes after the deadline is not accepted: under the real
# timeout the attempt is stopped first; with a timeout that lets it run on (a
# lax stand-in), the re-check after the attempt rejects it
cat >"$tmp/late-deploy" <<'EOF'
#!/bin/bash
echo x >>"$LATE_COUNT"
sleep "$LATE_SECS"
echo "unseal: barrier unsealed"
exit 0
EOF
chmod +x "$tmp/late-deploy"
: >"$tmp/late-count"
t0=$SECONDS
LATE_COUNT=$tmp/late-count LATE_SECS=5 XKMS_DEPLOY=$tmp/late-deploy XKMS_READY_WAIT=3 XKMS_UNSEAL_FILE=$upf \
	LB "$tmp/late.log" 'bi_unseal'
t1=$((SECONDS - t0))
ok "unseal deadline, late success: fails" [ "$RC" != 0 ]
ok "unseal deadline, late success: stopped at the deadline (<5 s, took ${t1}s)" [ "$t1" -lt 5 ]
ok "unseal deadline, late success: says it gave up" out_has "$tmp/late.log" "$gave3"
: >"$tmp/late-count"
# shellcheck disable=SC2016 # the code runs in LB's shell, with lib.sh sourced
LATE_COUNT=$tmp/late-count LATE_SECS=4 XKMS_DEPLOY=$tmp/late-deploy XKMS_READY_WAIT=2 XKMS_UNSEAL_FILE=$upf \
	LB "$tmp/late-lax.log" 'timeout() { shift 3; "$@"; }; bi_unseal'
ok "unseal deadline, late success past a lax timeout: the attempt ran to its end" out_has "$tmp/late-lax.log" "unseal: barrier unsealed"
ok "unseal deadline, late success past a lax timeout: fails" [ "$RC" != 0 ]
ok "unseal deadline, late success past a lax timeout: says the success came too late" out_has "$tmp/late-lax.log" \
	"the unseal gave up: xkmsd did not unseal within 2s after the restart (its success came after the deadline and is rejected)"

# (c) slow status answers: the board-side wait is an iteration count of about
# 3 s each here; XKMS_READY_WAIT=3 must still give up within the deadline + 2 s
cat >"$tmp/slowst-deploy" <<'EOF'
#!/bin/bash
echo "$XKMS_HEALTH_WAIT" >>"$SLOWST_WAITS"
sleep $((XKMS_HEALTH_WAIT * 3))
echo "unseal: failed (no barrier status from https://192.0.2.10:8443 after ${XKMS_HEALTH_WAIT}s)"
exit 1
EOF
chmod +x "$tmp/slowst-deploy"
: >"$tmp/slowst-waits"
t0=$SECONDS
SLOWST_WAITS=$tmp/slowst-waits XKMS_DEPLOY=$tmp/slowst-deploy XKMS_READY_WAIT=3 XKMS_UNSEAL_FILE=$upf \
	LB "$tmp/slowst.log" 'bi_unseal'
t1=$((SECONDS - t0))
ok "unseal deadline, slow status: fails" [ "$RC" != 0 ]
ok "unseal deadline, slow status: gives up within the deadline + 2 s (took ${t1}s)" [ "$t1" -lt 6 ]
ok "unseal deadline, slow status: says it gave up" out_has "$tmp/slowst.log" "$gave3"
ok "unseal deadline, slow status: the board-side wait is cut to the time left" [ "$(sort -n "$tmp/slowst-waits" | tail -n 1)" -le 3 ]

# --- mutant: a lib.sh without the timeout must fail the stalled-ssh bound ---
mutlib=$tmp/lib-no-timeout.sh
libsrc=$(<"$lib")
printf '%s\n' "${libsrc//timeout -k 2 \"\$left\" /}" >"$mutlib"
# shellcheck disable=SC2016 # literal source text, not an expansion
ok "mutant: the attempt timeout was removed" out_lacks "$mutlib" 'timeout -k 2 "$left"'
# shellcheck disable=SC2016 # literal source text, not an expansion
ok "mutant: the source had it" out_has "$lib" 'timeout -k 2 "$left"'
: >"$tmp/stall-pids"
t0=$SECONDS
reallib=$lib
lib=$mutlib
STALL_SECS=8 STALL_PIDS=$tmp/stall-pids XKMS_DEPLOY=$tmp/stall-deploy XKMS_READY_WAIT=3 XKMS_UNSEAL_FILE=$upf \
	LB "$tmp/stall-mut.log" 'bi_unseal'
lib=$reallib
t1=$((SECONDS - t0))
ok "mutant: without the timeout, the stalled ssh outruns the deadline (took ${t1}s)" not stall_bounded "$t1" "$tmp/stall-mut.log"

# --- mutant: a lib.sh without the unseal call must fail the re-sealing case ---
mut=$tmp/burnin-mutant
rm -rf "$mut"
cp -r "$here/scripts/xkms/burnin" "$mut"
grep -v 'bi_unseal || {' "$here/scripts/xkms/burnin/lib.sh" >"$mut/lib.sh"
ok "mutant: the unseal call was removed" [ "$(grep -c 'bi_unseal || {' "$mut/lib.sh")" = 0 ]
BU_DIR=$mut BU "$tmp/u-mut.log" durability.sh --keys 2 --unseal-file "$upf" board.invalid
ok "mutant: without the unseal, the re-sealing durability case FAILs" [ "$RC" != 0 ]
unset XKMS_DEPLOY

if [ "$FAILS" -ne 0 ]; then
	echo "$FAILS failed"
	exit 1
fi
echo "all passed"
