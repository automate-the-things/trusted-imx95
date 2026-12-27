#!/usr/bin/env bash
# Tests scripts/xkms/burnin/netface.sh against a fake xkmsd
# (test/fixtures/netface_fake_server.py: python3 ssl on 127.0.0.1, random
# ports) and a fake ssh that runs the remote command locally against a fake
# ss, netstat, systemctl and a /proc under XKMS_FAKE_ROOT. No board, no network
# beyond loopback. The CA, server and admin certificates are made by openssl
# here, at run time, in a temp dir.
#
# A good fake passes every phase. Mutants that must FAIL: a key route answering
# 200 without a certificate, a route accepting the throwaway-CA certificate,
# xkmsd owning an extra listener, MainPID changing across the flood,
# descriptors not returning to the baseline, the authenticated probe failing
# after the settle, flood connections the server drops or refuses on any port,
# gRPC answering without a certificate during the flood. --addr with a host
# name that does not resolve: gRPC reaches --addr through the CONNECT relay,
# and an xkmsctl that bypasses it FAILs. Also: --flood-conns over the cap is refused, --dry-run
# calls no ssh and opens no socket, and every child the script records is gone
# after a run and after a TERM during the flood (checked by recorded PID).
set -u
here=$(cd "$(dirname "$0")/.." && pwd)
nf=$here/scripts/xkms/burnin/netface.sh
fake=$here/test/fixtures/netface_fake_server.py
tmp=$(mktemp -d)
FAKE_PID=""
stop_fake() {
	[ -n "$FAKE_PID" ] || return 0
	kill "$FAKE_PID" 2>/dev/null
	wait "$FAKE_PID" 2>/dev/null
	FAKE_PID=""
}
trap 'stop_fake; rm -rf "$tmp"' EXIT

FAILS=0
ok() {
	local name=$1
	shift
	if "$@"; then echo "ok   $name"; else echo "FAIL $name"; FAILS=$((FAILS + 1)); fi
}
has() { grep -qF -- "$2" "$1"; }
# count_is <file> <regex> <n>: n lines match; prints the real count otherwise
count_is() {
	local c
	c=$(grep -c -- "$2" "$1")
	[ "$c" = "$3" ] || { echo "count of '$2': $c, wanted $3"; grep -- "^[A-Z]* rest" "$1" | grep -v '^PASS' | head -n 8; return 1; }
}
lacks() { ! grep -qF -- "$2" "$1"; }

for t in python3 openssl curl; do
	command -v "$t" >/dev/null 2>&1 || { echo "xkms_burnin_netface_test: needs $t"; exit 1; }
done

# --- the test PKI, made now -------------------------------------------------
pki=$tmp/pki
mkdir -p "$pki"
(
	cd "$pki" || exit 1
	umask 077
	printf 'subjectAltName=IP:127.0.0.1,DNS:xkms-netface.invalid\nextendedKeyUsage=serverAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' >srv.ext
	printf 'extendedKeyUsage=clientAuth\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid\n' >adm.ext
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=netface-test-ca \
		-addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
		-keyout ca.key -out ca.crt &&
		openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=127.0.0.1 -keyout srv.key -out srv.csr &&
		openssl x509 -req -in srv.csr -CA ca.crt -CAkey ca.key -set_serial 2 -days 1 -extfile srv.ext -out srv.crt &&
		openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=admin -keyout admin.key -out admin.csr &&
		openssl x509 -req -in admin.csr -CA ca.crt -CAkey ca.key -set_serial 3 -days 1 -extfile adm.ext -out admin.crt &&
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=netface-other-ca \
			-addext basicConstraints=critical,CA:TRUE -keyout other-ca.key -out other-ca.crt
) >"$tmp/pki.log" 2>&1 || { echo "xkms_burnin_netface_test: openssl failed: $(tail -c 300 "$tmp/pki.log")"; exit 1; }

# --- fakes ------------------------------------------------------------------
fb=$tmp/bin
mkdir -p "$fb"
# ssh: log the remote command, skip "-o x" pairs and the host, run it locally.
cat >"$fb/ssh" <<'EOF'
#!/bin/sh
while [ "$1" = -o ]; do shift 2; done
shift
printf '%s\n' "$*" | tr '\n' ' ' >>"$FAKE_STATE/ssh.log"
echo >>"$FAKE_STATE/ssh.log"
exec sh -c "$*"
EOF
cat >"$fb/systemctl" <<'EOF'
#!/bin/sh
case "$*" in
"show -p MainPID --value xkmsd") cat "$FAKE_STATE/mainpid" ;;
"show -p ActiveState --value xkmsd") echo active ;;
*) echo "fake systemctl: refused: $*" >&2; exit 1 ;;
esac
EOF
cat >"$fb/ss" <<'EOF'
#!/bin/sh
[ ! -e "$FAKE_STATE/no-ss" ] || exit 127
[ "$*" = -ltunp ] || exit 1
cat "$FAKE_STATE/ss.out"
EOF
cat >"$fb/netstat" <<'EOF'
#!/bin/sh
[ ! -e "$FAKE_STATE/no-netstat" ] || exit 127
[ "$*" = -ltunp ] || exit 1
cat "$FAKE_STATE/netstat.out"
EOF
# xkmsctl: only `key list`, over HTTPS to the fake (REST or "gRPC" port alike);
# succeeds only on a 200.
cat >"$fb/xkmsctl" <<'EOF'
#!/bin/sh
server="" ca="" cert="" key=""
while [ $# -gt 0 ]; do
	case $1 in
	--server) server=$2; shift 2 ;;
	--tls-ca) ca=$2; shift 2 ;;
	--tls-cert) cert=$2; shift 2 ;;
	--tls-key) key=$2; shift 2 ;;
	--transport) shift 2 ;;
	key) shift; break ;;
	*) shift ;;
	esac
done
[ "${1:-}" = list ] || { echo "fake xkmsctl: only key list" >&2; exit 2; }
# ctl-default: the server a real xkmsctl takes from its own config without --server
[ -n "$server" ] || server=$(cat "$FAKE_STATE/ctl-default" 2>/dev/null)
echo "$server" >>"$FAKE_STATE/ctl.log"
set -- -sS -o /dev/null -w '%{http_code}' --max-time 5 --cacert "$ca"
[ -z "$cert" ] || set -- "$@" --cert "$cert" --key "$key"
# ctl-broken: a gRPC call fails for a reason that has nothing to do with auth
case $server in grpcs://*) [ ! -e "$FAKE_STATE/ctl-broken" ] || { echo "Error: unknown flag: --transport" >&2; exit 1; } ;; esac
# ctl-noproxy: an xkmsctl that ignores HTTPS_PROXY (curl honours it otherwise)
[ ! -e "$FAKE_STATE/ctl-noproxy" ] || unset https_proxy HTTPS_PROXY
code=$(curl "$@" "https://${server#*://}/api/v1/keys" 2>"$FAKE_STATE/ctl.err")
crc=$?
[ "$code" = 200 ] && { echo '[]'; exit 0; }
# the messages grpc-go gives for each refusal; a TLS alert only when curl saw
# one (rc 56 is also a plain reset)
alert=no
case $(cat "$FAKE_STATE/ctl.err") in *alert*) alert=yes ;; esac
case $code:$crc:$alert in
401:* | 403:*) echo "Error: rpc error: code = Unauthenticated desc = client certificate required" >&2 ;;
000:35:yes | 000:56:yes) echo 'Error: rpc error: code = Unavailable desc = connection error: desc = "transport: authentication handshake failed: remote error: tls: unknown certificate authority"' >&2 ;;
*) echo "Error: rpc error: code = Unavailable desc = status $code, curl rc $crc: $(cat "$FAKE_STATE/ctl.err")" >&2 ;;
esac
exit 1
EOF
ln -s xkmsctl "$fb/board-ctl.sh"
# python3: with flood-noconn, the flood client's ports become port 1 (closed),
# so it holds no connection at all
real_py=$(command -v python3)
#   with flood-slowconn, every connect of the flood client takes 0.3 s (the
#   shim below), so setting up the held connections outlasts --flood-secs;
#   with flood-stub, the client is not run: it reports 3 held connections and
#   prints the result line in $FAKE_STATE/flood-stub;
#   with flood-late, the client starts the given seconds late; with
#   flood-dies, it exits without reporting
cat >"$fb/slowconn.py" <<'EOF'
import runpy, socket, sys, time
real = socket.create_connection
def slow(*a, **k):
    time.sleep(0.3)
    return real(*a, **k)
socket.create_connection = slow
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
EOF
printf '#!/bin/sh\nREAL=%s\nSHIM=%s\n' "$real_py" "$fb/slowconn.py" >"$fb/python3"
cat >>"$fb/python3" <<'EOF'
case ${2:-} in
*/flood.py)
	# flood-late: a loaded host starts the client this many seconds late
	if [ -e "$FAKE_STATE/flood-late" ]; then
		sleep "$(cat "$FAKE_STATE/flood-late")"
	fi
	# flood-dies: the client exits before it reports any held connection
	if [ -e "$FAKE_STATE/flood-dies" ]; then
		exit 3
	fi
	if [ -e "$FAKE_STATE/flood-stub" ]; then
		echo 3 >"$7"
		cat "$FAKE_STATE/flood-stub"
		exit 0
	fi
	if [ -e "$FAKE_STATE/flood-noconn" ]; then
		a=$1 s=$2
		shift 2
		set -- "$a" "$s" "$1" "$2" "$3" "$4" "$5" "$6" "$7" 1
	fi
	if [ -e "$FAKE_STATE/flood-slowconn" ]; then
		shift
		exec "$REAL" -I "$SHIM" "$@"
	fi
	;;
esac
exec "$REAL" "$@"
EOF
chmod +x "$fb/ssh" "$fb/systemctl" "$fb/ss" "$fb/netstat" "$fb/xkmsctl" "$fb/python3"

# spies for the dry run: any call is logged and fails
spy=$tmp/spy
mkdir -p "$spy"
for t in ssh curl openssl python3 nc socat; do
	# shellcheck disable=SC2016 # $* and $SPY_LOG expand in the spy, not here
	printf '#!/bin/sh\necho "%s $*" >>"$SPY_LOG"\nexit 99\n' "$t" >"$spy/$t"
	chmod +x "$spy/$t"
done

# --- per-case setup -----------------------------------------------------------
hex4() { printf '%04X' "$1"; }
# setup <case>: a fresh state dir, fake /proc, canned ss/netstat for the fake's ports
setup() {
	C=$1
	ST=$tmp/$C/state
	ROOT=$tmp/$C/root
	W=$tmp/$C/work
	mkdir -p "$ST" "$ROOT/proc/4242/fd" "$ROOT/proc/1/fd" "$ROOT/proc/77/fd" "$ROOT/proc/net" "$W"
	echo 4242 >"$ST/mainpid"
	echo xkmsd >"$ROOT/proc/4242/comm"
	echo sshd >"$ROOT/proc/1/comm"
	echo dhcpcd >"$ROOT/proc/77/comm"
	ln -s /dev/null "$ROOT/proc/4242/fd/0"
	ln -s /dev/null "$ROOT/proc/4242/fd/1"
	ln -s /dev/null "$ROOT/proc/4242/fd/2"
	ln -s 'socket:[50001]' "$ROOT/proc/4242/fd/3"
	ln -s 'socket:[50002]' "$ROOT/proc/4242/fd/4"
	for i in 5 6 7 8 9; do ln -s /dev/null "$ROOT/proc/4242/fd/$i"; done
	ln -s 'socket:[50003]' "$ROOT/proc/1/fd/3"
	ln -s 'socket:[50004]' "$ROOT/proc/1/fd/4"
	ln -s 'socket:[50005]' "$ROOT/proc/77/fd/6"
}
# start_fake <mode>: the fake xkmsd; sets REST and GRPC
start_fake() {
	rm -f "$tmp/ready"
	python3 -I "$fake" --ca "$pki/ca.crt" --cert "$pki/srv.crt" --key "$pki/srv.key" --ready "$tmp/ready" \
		--mode "$1" --flood-at 4 --state "$ST" --fd-dir "$ROOT/proc/4242/fd" \
		--extra-ca "$W/netface/throwaway-ca.crt" >"$tmp/$C/fake.log" 2>&1 &
	FAKE_PID=$!
	local i=0
	while [ ! -s "$tmp/ready" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
	read -r REST GRPC <"$tmp/ready" || { echo "fake xkmsd did not start: $(cat "$tmp/$C/fake.log")"; exit 1; }
	listeners
}
# listeners [extra ss line]: the canned ss, netstat and /proc/net files
listeners() {
	cat >"$ST/ss.out" <<EOF
Netid State  Recv-Q Send-Q Local Address:Port Peer Address:PortProcess
udp   UNCONN 0      0            0.0.0.0:68        0.0.0.0:*    users:(("dhcpcd",pid=77,fd=6))
tcp   LISTEN 0      128          0.0.0.0:22        0.0.0.0:*    users:(("sshd",pid=1,fd=3))
tcp   LISTEN 0      128             [::]:22           [::]:*    users:(("sshd",pid=1,fd=4))
tcp   LISTEN 0      4096               *:$REST            *:*    users:(("xkmsd",pid=4242,fd=3))
tcp   LISTEN 0      4096       127.0.0.1:$GRPC      0.0.0.0:*    users:(("xkmsd",pid=4242,fd=4))
EOF
	cat >"$ST/netstat.out" <<EOF
Active Internet connections (only servers)
Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name
tcp        0      0 0.0.0.0:22              0.0.0.0:*               LISTEN      1/sshd
tcp6       0      0 :::22                   :::*                    LISTEN      1/sshd
tcp6       0      0 :::$REST                :::*                    LISTEN      4242/xkmsd
tcp        0      0 127.0.0.1:$GRPC         0.0.0.0:*               LISTEN      4242/xkmsd
udp        0      0 0.0.0.0:68              0.0.0.0:*                           77/dhcpcd
EOF
	local h='  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode'
	{
		echo "$h"
		echo "   0: 00000000:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 50003 1 0000000000000000 100 0 0 10 0"
		echo "   1: 0100007F:$(hex4 "$GRPC") 00000000:0000 0A 00000000:00000000 00:00000000 00000000   990        0 50002 1 0000000000000000 100 0 0 10 0"
		echo "   2: 0100007F:9C40 0100007F:$(hex4 "$REST") 01 00000000:00000000 00:00000000 00000000     0        0 60001 1 0000000000000000 100 0 0 10 0"
	} >"$ROOT/proc/net/tcp"
	{
		echo "$h"
		echo "   0: 00000000000000000000000000000000:$(hex4 "$REST") 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000   990        0 50001 1 0000000000000000 100 0 0 10 0"
		echo "   1: 00000000000000000000000000000000:0016 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 50004 1 0000000000000000 100 0 0 10 0"
	} >"$ROOT/proc/net/tcp6"
	{
		echo "$h"
		echo "   0: 00000000:0044 00000000:0000 07 00000000:00000000 00:00000000 00000000     0        0 50005 2 0000000000000000 0"
	} >"$ROOT/proc/net/udp"
	echo "$h" >"$ROOT/proc/net/udp6"
}

# run_nf <args...>: netface.sh against the fake; RC, output in $tmp/$C/out
run_nf() {
	PATH="$fb:$PATH" FAKE_STATE="$ST" XKMS_FAKE_ROOT="$ROOT" XKMS_CTL="$fb/xkmsctl" \
		XKMS_CTL_ARGS="--transport rest --tls-ca $pki/ca.crt --tls-cert $pki/admin.crt --tls-key $pki/admin.key" \
		NF_CURL_TIMEOUT=5 timeout 120 "$nf" --server "https://127.0.0.1:$REST" --rest-port "$REST" --grpc-port "$GRPC" \
		--work "$W" --flood-conns 6 --flood-secs 1 --settle-secs 1 "$@" board.invalid >"$tmp/$C/out" 2>&1 </dev/null
	RC=$?
}
# children_gone: every PID the script recorded is no longer running
children_gone() {
	local p n=0
	[ -f "$W/netface/pids" ] || return 1
	while read -r p; do
		n=$((n + 1))
		! kill -0 "$p" 2>/dev/null || return 1
	done <"$W/netface/pids"
	[ "${CHILDREN_MIN:-0}" -le "$n" ]
}
# board_read_only: every ssh command is one of the script's read-only reads
board_read_only() {
	local line
	[ -s "$ST/ssh.log" ] || return 1
	while IFS= read -r line; do
		line=${line% }
		case $line in
		"systemctl show -p MainPID --value xkmsd" | "systemctl show -p ActiveState --value xkmsd") ;;
		"R="*) ;;
		"d="*"/proc/"*"/fd; "*) ;;
		*) echo "unexpected board command: $line"; return 1 ;;
		esac
	done <"$ST/ssh.log"
}
no_keys_left() { ! compgen -G "$W/netface/*.key" >/dev/null; }
short_routes() {
	printf '# test routes\nGET /api/v1/keys auth\nPOST /api/v1/keys/{id}/sign auth\nGET /health public\nGET /ui/ public\n' >"$tmp/$C/routes"
	echo "$tmp/$C/routes"
}

# --- 1. the good fake passes every phase, default route list ------------------
setup good
start_fake good
CHILDREN_MIN=1 run_nf
out=$tmp/$C/out
ok "good: exit 0" [ "$RC" = 0 ]
ok "good: SUMMARY netface: PASS" has "$out" "SUMMARY netface: PASS"
ok "good: no FAIL line" lacks "$out" "FAIL "
ok "good: no CRITICAL" lacks "$out" "CRITICAL"
ok "good: inventory from ss" has "$out" "INFO inventory: source #ss"
ok "good: inventory finds the REST listener" has "$out" "PASS inventory: xkmsd listens on its REST port $REST"
ok "good: inventory finds no extra xkmsd listener" has "$out" "PASS inventory: xkmsd owns no listener beyond"
ok "good: wildcard bind is INFO" has "$out" "INFO inventory: xkmsd tcp port $REST binds every address"
ok "good: specific bind is INFO" has "$out" "INFO inventory: xkmsd tcp port $GRPC binds 127.0.0.1 only"
ok "good: other daemons are INFO" has "$out" "INFO inventory: sshd (pid 1) tcp 0.0.0.0:22"
ok "good: barrier status refused without a certificate" has "$out" "PASS rest GET /v1/barrier/status (no certificate): refused with 401"
ok "good: key route refused at TLS with the throwaway certificate" has "$out" "PASS rest GET /api/v1/keys (throwaway-CA certificate): refused at the TLS layer"
ok "good: public route is INFO" has "$out" "INFO rest GET /health (no certificate): public route answered 200"
ok "good: /ui/ is INFO" has "$out" "INFO rest GET /ui/ (no certificate): public route answered 200"
# 19 auth routes x (no certificate, throwaway) + 6 public routes whose
# throwaway handshake the fake refuses
ok "good: every built-in route probed" count_is "$out" '^PASS rest .*(.*certificate.*): refused' 44
ok "good: every public route answered without a certificate" count_is "$out" '^INFO rest .*(no certificate): public route answered 200' 6
ok "good: plain HTTP gets no 2xx" has "$out" "PASS rest: plain HTTP to the TLS port $REST got no 2xx"
ok "good: gRPC without a certificate refused" has "$out" "PASS grpc key list (CA only, no certificate): refused"
ok "good: gRPC with the throwaway certificate refused" has "$out" "PASS grpc key list (throwaway-CA certificate): refused"
ok "good: flood held connections" has "$out" "INFO flood: 12 connections held"
ok "good: authenticated probe timed during the flood" has "$out" "INFO flood: authenticated key list answered during the flood in"
ok "good: MainPID unchanged" has "$out" "PASS flood: MainPID unchanged (4242)"
ok "good: probe after settle" has "$out" "PASS flood: authenticated key list after 1s settle"
ok "good: descriptors back" has "$out" "PASS flood: descriptors 10 -> 10"
ok "good: no unauthenticated success in the loop" has "$out" "PASS flood: no unauthenticated handshake loop request succeeded"
ok "good: the REST port held every flood connection" has "$out" "PASS flood: port $REST: all 6 flood connections still open after the during-flood probes"
ok "good: the gRPC port held every flood connection" has "$out" "PASS flood: port $GRPC: all 6 flood connections still open after the during-flood probes"
ok "good: gRPC without a certificate refused during the flood" has "$out" "PASS flood: during the flood: grpc key list (CA only, no certificate): refused"
ok "good: no relay without --addr" [ ! -e "$W/netface/relay.log" ]
ok "good: the key API refused during the flood" has "$out" "PASS flood: during the flood: unauthenticated GET /api/v1/keys: refused with 401"
ok "good: the REST phase's route refused during the flood" has "$out" "PASS flood: during the flood: unauthenticated GET /v1/barrier/status: refused with 401"
ok "good: the key API refused after settle" has "$out" "PASS flood: after settle: unauthenticated GET /api/v1/keys: refused with 401"
ok "good: board commands read-only" board_read_only
ok "good: gRPC probes go to the gRPC port" has "$ST/ctl.log" "grpcs://127.0.0.1:$GRPC"
ok "good: recorded children are gone" children_gone
ok "good: throwaway keys removed" no_keys_left
stop_fake

# --- 2. inventory from netstat, then from /proc ---------------------------------
setup netstat
start_fake good
touch "$ST/no-ss"
run_nf --phases inventory
out=$tmp/$C/out
ok "netstat: exit 0" [ "$RC" = 0 ]
ok "netstat: source #netstat" has "$out" "INFO inventory: source #netstat"
ok "netstat: REST listener found" has "$out" "PASS inventory: xkmsd listens on its REST port $REST"
ok "netstat: udp listener listed" has "$out" "INFO inventory: dhcpcd (pid 77) udp 0.0.0.0:68"

touch "$ST/no-netstat"
run_nf --phases inventory
ok "proc: exit 0" [ "$RC" = 0 ]
ok "proc: source #proc" has "$out" "INFO inventory: source #proc"
ok "proc: REST listener found through the fd links" has "$out" "PASS inventory: xkmsd listens on its REST port $REST"
ok "proc: tcp6 wildcard decoded" has "$out" "INFO inventory: xkmsd tcp port $REST binds every address (::)"
ok "proc: tcp4 loopback decoded" has "$out" "INFO inventory: xkmsd tcp port $GRPC binds 127.0.0.1 only"
ok "proc: udp listener with owner" has "$out" "INFO inventory: dhcpcd (pid 77) udp 0.0.0.0:68"
ok "proc: an established connection is not a listener" lacks "$out" "40000"
stop_fake

# --- 3. mutants that must FAIL -------------------------------------------------
setup extra
start_fake good
echo "tcp   LISTEN 0      4096         0.0.0.0:7777       0.0.0.0:*    users:((\"xkmsd\",pid=4242,fd=9))" >>"$ST/ss.out"
run_nf --phases inventory
out=$tmp/$C/out
ok "extra listener: exit 1" [ "$RC" = 1 ]
ok "extra listener: FAIL names it" has "$out" "FAIL inventory: xkmsd (pid 4242) owns tcp 0.0.0.0:7777"
ok "extra listener: SUMMARY FAIL" has "$out" "SUMMARY netface: FAIL"
stop_fake

# a listener the listing names no owner for may be the unit's: no PASS for
# "owns no listener beyond", from ss without a process column or from /proc
setup noowner
start_fake good
echo "tcp   LISTEN 0      4096         0.0.0.0:7777       0.0.0.0:*" >>"$ST/ss.out"
run_nf --phases inventory
out=$tmp/$C/out
ok "ownerless ss listener: exit 1" [ "$RC" = 1 ]
ok "ownerless ss listener: FAIL inconclusive names it" has "$out" "FAIL inventory: tcp 0.0.0.0:7777 has no owner in the listing, so xkmsd owning it is not ruled out (inconclusive)"
ok "ownerless ss listener: no PASS for no extra listener" lacks "$out" "owns no listener beyond"
ok "ownerless ss listener: the REST listener still found" has "$out" "PASS inventory: xkmsd listens on its REST port $REST"
touch "$ST/no-ss" "$ST/no-netstat"
echo "   3: 00000000:1E61 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 59999 1 0000000000000000 100 0 0 10 0" >>"$ROOT/proc/net/tcp"
run_nf --phases inventory
ok "ownerless /proc listener: source #proc" has "$out" "INFO inventory: source #proc"
ok "ownerless /proc listener: exit 1" [ "$RC" = 1 ]
ok "ownerless /proc listener: FAIL inconclusive names it" has "$out" "FAIL inventory: tcp 0.0.0.0:7777 has no owner in the listing"
ok "ownerless /proc listener: no PASS for no extra listener" lacks "$out" "owns no listener beyond"
stop_fake

setup openkey
start_fake open-key
run_nf --phases rest --routes "$(short_routes)"
out=$tmp/$C/out
ok "open key route: exit 1" [ "$RC" = 1 ]
ok "open key route: FAIL on the 200" has "$out" "FAIL rest GET /api/v1/keys (no certificate): answered 200 without a valid client certificate"
ok "open key route: the sign route still refused" has "$out" "PASS rest POST /api/v1/keys/{id}/sign (no certificate): refused with 401"
stop_fake

setup anycert
start_fake any-cert
run_nf --phases rest,grpc --routes "$(short_routes)"
out=$tmp/$C/out
ok "throwaway CA accepted: exit 1" [ "$RC" = 1 ]
ok "throwaway CA accepted: REST FAIL" has "$out" "FAIL rest GET /api/v1/keys (throwaway-CA certificate): answered 200"
ok "throwaway CA accepted: gRPC FAIL" has "$out" "FAIL grpc key list (throwaway-CA certificate): key list succeeded"
ok "throwaway CA accepted: no certificate still refused" has "$out" "PASS rest GET /api/v1/keys (no certificate): refused with 401"
ok "throwaway CA accepted: throwaway keys removed" no_keys_left
stop_fake

setup restart
start_fake restart
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "MainPID change: exit 1" [ "$RC" = 1 ]
ok "MainPID change: FAIL" has "$out" "FAIL flood: MainPID changed 4242 -> 4243"
ok "MainPID change: CRITICAL" has "$out" "CRITICAL: xkmsd restarted or crashed under the flood"
ok "MainPID change: SUMMARY counts it" has "$out" "critical=1"
ok "MainPID change: recorded children are gone" children_gone
stop_fake

setup leak
start_fake leak
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "fd leak: exit 1" [ "$RC" = 1 ]
ok "fd leak: FAIL on the growth" has "$out" "FAIL flood: descriptors 10 -> 50, growth 40 over 16"
ok "fd leak: MainPID still unchanged" has "$out" "PASS flood: MainPID unchanged (4242)"
stop_fake

setup wedge
start_fake wedge
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "wedged after the flood: exit 1" [ "$RC" = 1 ]
ok "wedged after the flood: the probe before passed" has "$out" "PASS flood: authenticated key list before the flood"
ok "wedged after the flood: probe after settle FAILs" has "$out" "FAIL flood: authenticated key list after 1s settle"
ok "wedged after the flood: recorded children are gone" children_gone
stop_fake

# --- 3b. nothing proven is never a PASS ------------------------------------------
# a gRPC failure that is not an authentication refusal
setup grpcbroken
start_fake good
touch "$ST/ctl-broken"
run_nf --phases grpc
out=$tmp/$C/out
ok "gRPC unrelated failure: exit 1" [ "$RC" = 1 ]
ok "gRPC unrelated failure: FAIL, not a refusal" has "$out" "FAIL grpc key list (CA only, no certificate): failed, but not with an authentication refusal"
ok "gRPC unrelated failure: no gRPC PASS" lacks "$out" "PASS grpc"
stop_fake

# an auth route that answers neither 2xx nor 401/403
setup odd
start_fake odd
run_nf --phases rest --routes "$(short_routes)"
out=$tmp/$C/out
ok "inconclusive REST status: exit 1" [ "$RC" = 1 ]
ok "inconclusive REST status: FAIL names it" has "$out" "FAIL rest GET /api/v1/keys (no certificate): answered 404, neither a refusal (401/403) nor 2xx: inconclusive"
ok "inconclusive REST status: SUMMARY FAIL" has "$out" "SUMMARY netface: FAIL"
stop_fake

# an auth route that accepts the unauthenticated request, then closes or resets
# with no answer and no TLS alert: no status, nothing proven
for mode in close reset; do
	setup "$mode"
	start_fake "$mode"
	run_nf --phases rest --routes "$(short_routes)"
	out=$tmp/$C/out
	ok "$mode after the request: exit 1" [ "$RC" = 1 ]
	ok "$mode after the request: FAIL, not a refusal" has "$out" "FAIL rest GET /api/v1/keys (no certificate): no HTTP status and no client-certificate alert from the server"
	ok "$mode after the request: no PASS without a certificate" lacks "$out" "PASS rest GET /api/v1/keys (no certificate)"
	ok "$mode after the request: the throwaway certificate still refused by an alert" has "$out" "PASS rest GET /api/v1/keys (throwaway-CA certificate): refused at the TLS layer"
	stop_fake
done

# a flood that never held a connection
setup noconn
start_fake good
touch "$ST/flood-noconn"
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "flood with no connection: exit 1" [ "$RC" = 1 ]
ok "flood with no connection: FAIL" has "$out" "FAIL flood: no flood connection was established"
ok "flood with no connection: recorded children are gone" children_gone
stop_fake

# connection setup longer than --flood-secs: the measured interval starts
# after setup, so the handshake loop still makes requests
setup slowconn
start_fake good
touch "$ST/flood-slowconn"
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "slow connection setup: exit 0" [ "$RC" = 0 ]
ok "slow connection setup: the loop made requests after setup" lacks "$out" "loops=0 "
ok "slow connection setup: the probes ran while the connections were held" has "$out" " probed=1 "
ok "slow connection setup: PASS counts the requests" has "$out" "PASS flood: no unauthenticated handshake loop request succeeded ("
stop_fake

# a flood client a loaded host starts 9 s late (past the old fixed 8 s wait):
# the during-flood probes wait for its report and run while the flood holds
setup floodlate
start_fake good
echo 9 >"$ST/flood-late"
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "late flood client: exit 0" [ "$RC" = 0 ]
ok "late flood client: the probes waited for the held connections" has "$out" "INFO flood: 12 connections held on port(s) "
ok "late flood client: never probed before the flood" lacks "$out" "INFO flood: no connections held"
ok "late flood client: the probes ran while the connections were held" has "$out" " probed=1 "
ok "late flood client: PASS counts the requests" has "$out" "PASS flood: no unauthenticated handshake loop request succeeded ("
stop_fake

# a flood client that exits before it reports: the during-flood probes are
# not run, and the flood is inconclusive at once, not after a fixed wait
setup flooddies
start_fake good
touch "$ST/flood-dies"
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "flood client gone before its report: exit 1" [ "$RC" = 1 ]
ok "flood client gone before its report: inconclusive" has "$out" "FAIL flood: the flood client reported no held connections within 68s; the during-flood probes were not run: inconclusive"
ok "flood client gone before its report: no during-flood probe" lacks "$out" "during the flood"
ok "flood client gone before its report: no flood PASS" lacks "$out" "PASS flood: no unauthenticated"
stop_fake

# a flood client whose handshake loop made no request proves nothing
setup noloop
start_fake good
echo "held=12 open_failed=0 opened=$REST:6,$GRPC:6 failed=$REST:0,$GRPC:0 live=$REST:6,$GRPC:6 setup=1.0s flood=0.0s loops=0 refused=0 inconclusive=0 probed=1 unauth_ok=0" >"$ST/flood-stub"
run_nf --phases flood
out=$tmp/$C/out
ok "no handshake loop request: exit 1" [ "$RC" = 1 ]
ok "no handshake loop request: FAIL" has "$out" "FAIL flood: the handshake loop made no request; the flood proves nothing"
ok "no handshake loop request: no PASS for the loop" lacks "$out" "PASS flood: no unauthenticated handshake loop"
stop_fake

# a flood client that let go of its connections before the probes finished
setup noprobe
start_fake good
echo "held=12 open_failed=0 opened=$REST:6,$GRPC:6 failed=$REST:0,$GRPC:0 live=$REST:6,$GRPC:6 setup=0.1s flood=1.0s loops=5 refused=5 inconclusive=0 probed=0 unauth_ok=0" >"$ST/flood-stub"
run_nf --phases flood
out=$tmp/$C/out
ok "probes after the flood: exit 1" [ "$RC" = 1 ]
ok "probes after the flood: FAIL" has "$out" "FAIL flood: the during-flood probes did not finish while the flood held its connections"
stop_fake

# during the flood the server fails only unauthenticated requests (a 500 or a
# reset): neither is a refusal, so both flood paths are inconclusive
for mode in flood-500 flood-reset; do
	setup "$mode"
	start_fake "$mode"
	CHILDREN_MIN=1 run_nf --phases flood
	out=$tmp/$C/out
	ok "$mode: exit 1" [ "$RC" = 1 ]
	ok "$mode: the during-flood probe FAILs" has "$out" "FAIL flood: during the flood: unauthenticated GET /api/v1/keys"
	ok "$mode: no PASS for the during-flood probe" lacks "$out" "PASS flood: during the flood"
	ok "$mode: the during-flood gRPC probe FAILs" has "$out" "FAIL flood: during the flood: grpc key list (CA only, no certificate): failed, but not with an authentication refusal"
	ok "$mode: the handshake loop is inconclusive" has "$out" "handshake loop requests got neither a refusal (401/403 or a client-certificate alert) nor a 2xx: inconclusive"
	ok "$mode: no PASS for the loop" lacks "$out" "PASS flood: no unauthenticated handshake loop"
	stop_fake
done

# an unauthenticated 200 to the handshake loop, its status line split across
# two TLS records: a short first read is not a refusal
setup split200
start_fake split-200
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "split 200: exit 1" [ "$RC" = 1 ]
ok "split 200: the loop's successes FAIL" has "$out" "unauthenticated requests succeeded during the flood"
ok "split 200: no PASS for the loop" lacks "$out" "PASS flood: no unauthenticated handshake loop"
stop_fake

# the key API open without a certificate only under load, with every default
# phase: the REST phase picks /v1/barrier/status for the flood loop, yet the
# during-flood and after-settle probes still reach /api/v1/keys
setup keysopen
start_fake keys-open-flood
CHILDREN_MIN=1 run_nf
out=$tmp/$C/out
ok "key API open under load: exit 1" [ "$RC" = 1 ]
ok "key API open under load: the REST phase saw it refused" has "$out" "PASS rest GET /api/v1/keys (no certificate): refused with 401"
ok "key API open under load: FAIL during the flood" has "$out" "FAIL flood: during the flood: unauthenticated GET /api/v1/keys: answered 200 without a valid client certificate"
ok "key API open under load: FAIL after settle" has "$out" "FAIL flood: after settle: unauthenticated GET /api/v1/keys: answered 200 without a valid client certificate"
ok "key API open under load: no PASS for the key API during the flood" lacks "$out" "PASS flood: during the flood: unauthenticated GET /api/v1/keys"
ok "key API open under load: SUMMARY FAIL" has "$out" "SUMMARY netface: FAIL"
stop_fake

# a --tls-ca that did not sign the server certificate: every unauthenticated
# flood probe fails on this side, which proves nothing
setup wrongca
start_fake good
CHILDREN_MIN=1 run_nf --phases flood --tls-ca "$pki/other-ca.crt"
out=$tmp/$C/out
ok "flood with the wrong --tls-ca: exit 1" [ "$RC" = 1 ]
ok "flood with the wrong --tls-ca: the during-flood REST probe FAILs on this side" has "$out" "FAIL flood: during the flood: unauthenticated GET /api/v1/keys: TLS problem on this side"
ok "flood with the wrong --tls-ca: the handshake loop is inconclusive" has "$out" "handshake loop requests got neither a refusal (401/403 or a client-certificate alert) nor a 2xx: inconclusive"
ok "flood with the wrong --tls-ca: the during-flood gRPC probe FAILs" has "$out" "FAIL flood: during the flood: grpc key list (CA only, no certificate):"
ok "flood with the wrong --tls-ca: no PASS for an unauthenticated probe" lacks "$out" "PASS flood: during the flood"
ok "flood with the wrong --tls-ca: no PASS for the loop" lacks "$out" "PASS flood: no unauthenticated handshake loop"
stop_fake

# host curl configuration never weakens a probe:
# a ~/.curlrc with `insecure` and a --tls-ca that did not sign the server
# certificate: every REST probe fails on this side, none PASSes
setup curlrc
start_fake good
mkdir -p "$tmp/$C/home"
printf 'insecure\n' >"$tmp/$C/home/.curlrc"
HOME=$tmp/$C/home CURL_HOME=$tmp/$C/home run_nf --phases rest --routes "$(short_routes)" --tls-ca "$pki/other-ca.crt"
out=$tmp/$C/out
ok "a .curlrc with insecure, wrong --tls-ca: exit 1" [ "$RC" = 1 ]
ok "a .curlrc with insecure, wrong --tls-ca: the REST probes fail certificate verification" has "$out" "TLS problem on this side (curl rc 60)"
ok "a .curlrc with insecure, wrong --tls-ca: no REST refusal PASS (an answer read through TLS)" lacks "$out" ": refused with 40"
ok "a .curlrc with insecure, wrong --tls-ca: no REST TLS-layer refusal PASS" lacks "$out" "refused at the TLS layer"
ok "a .curlrc with insecure, wrong --tls-ca: the only REST PASS is plain HTTP" [ "$(grep -c '^PASS rest' "$out")" = "$(grep -c '^PASS rest: plain HTTP to the TLS port' "$out")" ]
stop_fake

# a curl that cannot confine its trust to --tls-ca (no --capath) proves
# nothing: every TLS probe is inconclusive, none PASSes
setup nocapath
start_fake good
mkdir -p "$tmp/$C/bin"
cat >"$tmp/$C/bin/curl" <<'EOF'
#!/bin/sh
for a in "$@"; do
	case $a in --capath) echo "curl: option --capath: the installed libcurl version does not support this" >&2; exit 4 ;; esac
done
exec "$REAL_CURL" "$@"
EOF
chmod +x "$tmp/$C/bin/curl"
REAL_CURL=$(command -v curl) PATH=$tmp/$C/bin:$PATH run_nf --phases rest --routes "$(short_routes)"
out=$tmp/$C/out
ok "curl without --capath: exit 1" [ "$RC" = 1 ]
ok "curl without --capath: inconclusive" has "$out" "this host's curl cannot confine its trust to --tls-ca (curl rc 4:"
ok "curl without --capath: no REST refusal PASS" lacks "$out" ": refused with 40"
ok "curl without --capath: no REST TLS-layer refusal PASS" lacks "$out" "refused at the TLS layer"
stop_fake


# flood connections the server dropped, or never let open, are not held: every
# requested port needs all --flood-conns connections still open after the
# during-flood probes
setup closeheld
start_fake close-held
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "dropped flood connections: exit 1" [ "$RC" = 1 ]
ok "dropped flood connections: the REST port FAILs" has "$out" "FAIL flood: port $REST: only 0 of 6 flood connections still open after the during-flood probes (opened 6, failed to open 0): inconclusive"
ok "dropped flood connections: the gRPC port FAILs" has "$out" "FAIL flood: port $GRPC: only 0 of 6 flood connections still open"
ok "dropped flood connections: no per-port PASS" lacks "$out" "PASS flood: port"
stop_fake

setup grpcrefuse
start_fake grpc-refuse
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "gRPC port refusing the flood: exit 1" [ "$RC" = 1 ]
ok "gRPC port refusing the flood: FAIL names the port and the failed opens" has "$out" "FAIL flood: port $GRPC: only 0 of 6 flood connections still open after the during-flood probes (opened 0, failed to open 6)"
ok "gRPC port refusing the flood: the REST port held" has "$out" "PASS flood: port $REST: all 6 flood connections still open"
ok "gRPC port refusing the flood: the during-flood gRPC probe is no PASS" lacks "$out" "PASS flood: during the flood: grpc"
stop_fake

# the gRPC port serves an unauthenticated key list during the flood
setup grpcopenflood
start_fake grpc-open-flood
CHILDREN_MIN=1 run_nf --phases flood
out=$tmp/$C/out
ok "gRPC open during the flood: exit 1" [ "$RC" = 1 ]
ok "gRPC open during the flood: FAIL" has "$out" "FAIL flood: during the flood: grpc key list (CA only, no certificate): key list succeeded"
ok "gRPC open during the flood: REST still refused" has "$out" "PASS flood: during the flood: unauthenticated GET"
stop_fake

# --addr with a host name that does not resolve: gRPC reaches --addr through
# the relay, the name kept for SNI and the certificate check
setup addr
start_fake good
CHILDREN_MIN=1 run_nf --phases grpc --server "https://xkms-netface.invalid:$REST" --addr 127.0.0.1
out=$tmp/$C/out
ok "--addr: exit 0" [ "$RC" = 0 ]
ok "--addr: gRPC without a certificate refused" has "$out" "PASS grpc key list (CA only, no certificate): refused"
ok "--addr: gRPC with the throwaway certificate refused" has "$out" "PASS grpc key list (throwaway-CA certificate): refused"
ok "--addr: xkmsctl named the host" has "$ST/ctl.log" "grpcs://xkms-netface.invalid:$GRPC"
ok "--addr: the relay carried both calls to --addr" count_is "$W/netface/relay.log" "^CONNECT xkms-netface.invalid:$GRPC -> 127.0.0.1:$GRPC\$" 2
ok "--addr: the relay is gone" children_gone
# an xkmsctl that ignores HTTPS_PROXY never reaches --addr: nothing proven
touch "$ST/ctl-noproxy"
run_nf --phases grpc --server "https://xkms-netface.invalid:$REST" --addr 127.0.0.1
ok "--addr, relay bypassed: exit 1" [ "$RC" = 1 ]
ok "--addr, relay bypassed: FAIL" has "$out" "FAIL grpc key list (CA only, no certificate): the call did not reach --addr 127.0.0.1 through the relay"
ok "--addr, relay bypassed: no gRPC PASS" lacks "$out" "PASS grpc"
stop_fake

# the caller's proxy variables name a closed port: the REST probes still get
# the server's own answers
setup proxyenv
start_fake good
px=http://127.0.0.1:1
http_proxy=$px https_proxy=$px HTTPS_PROXY=$px all_proxy=$px ALL_PROXY=$px no_proxy='' NO_PROXY='' \
	run_nf --phases rest --routes "$(short_routes)"
out=$tmp/$C/out
ok "proxy variables: exit 0" [ "$RC" = 0 ]
ok "proxy variables: the key route's own refusal" has "$out" "PASS rest GET /api/v1/keys (no certificate): refused with 401"
ok "proxy variables: the public route answered" has "$out" "INFO rest GET /health (no certificate): public route answered 200"
ok "proxy variables: plain HTTP reached the TLS port" has "$out" "PASS rest: plain HTTP to the TLS port $REST got no 2xx (status 400"
# xkmsctl's calls go straight to the node too
http_proxy=$px https_proxy=$px HTTPS_PROXY=$px all_proxy=$px ALL_PROXY=$px no_proxy='' NO_PROXY='' \
	run_nf --phases grpc,flood
ok "proxy variables, xkmsctl: exit 0" [ "$RC" = 0 ]
ok "proxy variables, xkmsctl: gRPC refused by the server" has "$out" "PASS grpc key list (CA only, no certificate): refused"
ok "proxy variables, xkmsctl: the authenticated key list answered" has "$out" "PASS flood: authenticated key list before the flood"
# ... and those for another --addr through the relay, whatever the caller exempts
https_proxy=$px HTTPS_PROXY=$px ALL_PROXY=$px no_proxy='*' NO_PROXY='*' \
	run_nf --phases grpc,flood --server "https://xkms-netface.invalid:$REST" --addr 127.0.0.1
ok "proxy variables, --addr: exit 0" [ "$RC" = 0 ]
ok "proxy variables, --addr: the relay carried the gRPC calls" has "$W/netface/relay.log" "CONNECT xkms-netface.invalid:$GRPC -> 127.0.0.1:$GRPC"
ok "proxy variables, --addr: the relay carried the key lists" has "$W/netface/relay.log" "CONNECT xkms-netface.invalid:$REST -> 127.0.0.1:$REST"
stop_fake

# the flood's authenticated key list (before, during, after the settle) goes
# to --addr as well, through the relay on the REST port: a --server name that does not resolve fails no healthy target
setup addrflood
start_fake good
CHILDREN_MIN=1 run_nf --phases flood --server "https://xkms-netface.invalid:$REST" --addr 127.0.0.1
out=$tmp/$C/out
ok "flood --addr: exit 0" [ "$RC" = 0 ]
ok "flood --addr: the key list before the flood PASSes" has "$out" "PASS flood: authenticated key list before the flood"
ok "flood --addr: the key list answered during the flood" has "$out" "INFO flood: authenticated key list answered during the flood"
ok "flood --addr: the key list after the settle PASSes" has "$out" "PASS flood: authenticated key list after 1s settle"
ok "flood --addr: the relay carried the three key lists to --addr" count_is "$W/netface/relay.log" "^CONNECT xkms-netface.invalid:$REST -> 127.0.0.1:$REST\$" 3
ok "flood --addr: the relay is gone" children_gone
# --server names a healthy endpoint, --addr one with nothing listening: the
# key lists must not PASS on the --server endpoint
stop_fake
setup addrother
start_fake good
CHILDREN_MIN=1 run_nf --phases flood --server "https://127.0.0.1:$REST" --addr 127.0.0.2
out=$tmp/$C/out
ok "flood, --server elsewhere: exit 1" [ "$RC" = 1 ]
ok "flood, --server elsewhere: no key list PASS" lacks "$out" "PASS flood: authenticated key list"
ok "flood, --server elsewhere: no answer during the flood" lacks "$out" "INFO flood: authenticated key list answered during the flood"
ok "flood, --server elsewhere: the key list before FAILs on --addr" has "$out" "FAIL flood: authenticated key list before the flood: the call did not reach --addr 127.0.0.2 through the relay"
ok "flood, --server elsewhere: the key list after FAILs on --addr" has "$out" "FAIL flood: authenticated key list after 1s settle: the call did not reach --addr 127.0.0.2 through the relay"
ok "flood, --server elsewhere: the relay is gone" children_gone
# board-ctl.sh runs xkmsctl on the board: nothing routes it to --addr
stop_fake
setup addrboard
start_fake good
CHILDREN_MIN=1 run_nf --phases flood --server "https://xkms-netface.invalid:$REST" --addr 127.0.0.1 --ctl "$fb/board-ctl.sh"
out=$tmp/$C/out
ok "flood --addr, board-ctl: exit 1" [ "$RC" = 1 ]
ok "flood --addr, board-ctl: no key list PASS" lacks "$out" "PASS flood: authenticated key list"
ok "flood --addr, board-ctl: inconclusive FAIL" has "$out" "FAIL flood: authenticated key list before the flood: board-ctl.sh runs xkmsctl on the board, so the call cannot be made against --addr 127.0.0.1"
# no --server URL: xkmsctl would call its own default server, which is not
# the probed address; through the relay it reaches --addr or FAILs
stop_fake
setup nourl
start_fake good
echo "https://127.0.0.1:$REST" >"$ST/ctl-default"
CHILDREN_MIN=1 run_nf --phases flood --server ""
out=$tmp/$C/out
ok "flood, no --server URL: exit 1" [ "$RC" = 1 ]
ok "flood, no --server URL: no key list PASS from xkmsctl's default server" lacks "$out" "PASS flood: authenticated key list"
ok "flood, no --server URL: the key list FAILs on the board address" has "$out" "FAIL flood: authenticated key list before the flood: the call did not reach --addr board.invalid through the relay"
echo "https://xkms-netface.invalid:$REST" >"$ST/ctl-default"
CHILDREN_MIN=1 run_nf --phases flood --server "" --addr 127.0.0.1
ok "flood, no --server URL, --addr: the key list PASSes through the relay" has "$out" "PASS flood: authenticated key list before the flood"
ok "flood, no --server URL, --addr: the relay carried it to --addr" has "$W/netface/relay.log" "CONNECT xkms-netface.invalid:$REST -> 127.0.0.1:$REST"
ok "flood, no --server URL: the relay is gone" children_gone
stop_fake

# plain HTTP to the TLS port answered with no status at all: nothing proven
setup plainclose
start_fake plain-close
run_nf --phases rest --routes "$(short_routes)"
out=$tmp/$C/out
ok "plain HTTP, no status: exit 1" [ "$RC" = 1 ]
ok "plain HTTP, no status: FAIL" has "$out" "FAIL rest: plain HTTP to the TLS port $REST: no HTTP status"
ok "plain HTTP, no status: no PASS" lacks "$out" "PASS rest: plain HTTP"
stop_fake

# a reused work dir: the throwaway keys were removed on exit, so they are made again
setup reuse
start_fake good
run_nf --phases rest --routes "$(short_routes)"
ok "reused work dir: first run exit 0" [ "$RC" = 0 ]
run_nf --phases rest --routes "$(short_routes)"
out=$tmp/$C/out
ok "reused work dir: second run exit 0" [ "$RC" = 0 ]
ok "reused work dir: throwaway certificate refused at TLS again" has "$out" "PASS rest GET /api/v1/keys (throwaway-CA certificate): refused at the TLS layer"
ok "reused work dir: throwaway keys removed again" no_keys_left
stop_fake

# --- 4. SKIP with board-ctl.sh ---------------------------------------------------
setup skip
start_fake good
run_nf --phases rest,grpc --routes "$(short_routes)" --ctl "$fb/board-ctl.sh"
out=$tmp/$C/out
ok "board-ctl: exit 0 (rest passed)" [ "$RC" = 0 ]
ok "board-ctl: SKIP line" has "$out" "SKIP grpc-unauth: needs a host xkmsctl"
ok "board-ctl: SUMMARY names the skip" has "$out" "skipped=grpc-unauth"
ok "board-ctl: no gRPC call made" [ ! -s "$ST/ctl.log" ]
run_nf --phases grpc --ctl "$fb/board-ctl.sh"
ok "board-ctl: a run that only skips is not a PASS" [ "$RC" = 1 ]
ok "board-ctl: only-skip SUMMARY FAIL" has "$out" "SUMMARY netface: FAIL checks=1"
stop_fake

# --- 5. TERM during the flood: every recorded child killed and reaped -----------
setup term
start_fake good
PATH="$fb:$PATH" FAKE_STATE="$ST" XKMS_FAKE_ROOT="$ROOT" XKMS_CTL="$fb/xkmsctl" \
	XKMS_CTL_ARGS="--tls-ca $pki/ca.crt --tls-cert $pki/admin.crt --tls-key $pki/admin.key" \
	"$nf" --server "https://127.0.0.1:$REST" --rest-port "$REST" --grpc-port "$GRPC" --work "$W" \
	--phases flood --flood-conns 4 --flood-secs 30 --settle-secs 30 board.invalid >"$tmp/$C/out" 2>&1 </dev/null &
np=$!
i=0
while [ ! -e "$W/netface/flood.held" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
sleep 0.5
kill -TERM "$np" 2>/dev/null
i=0
while kill -0 "$np" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
gone() { ! kill -0 "$1" 2>/dev/null; }
one_child_gone() { CHILDREN_MIN=1 children_gone; }
ok "TERM: the script stopped within 10 s" gone "$np"
wait "$np" 2>/dev/null
ok "TERM: exit 130" [ "$?" = 130 ]
ok "TERM: the flood client was recorded and is gone" one_child_gone
ok "TERM: throwaway keys removed" no_keys_left
stop_fake

# --- 6. usage: the cap, bad values, the dry run --------------------------------
setup usage
REST=8443 GRPC=9443
run_nf --flood-conns 5000
ok "--flood-conns 5000: exit 2" [ "$RC" = 2 ]
ok "--flood-conns 5000: says the cap" has "$tmp/$C/out" "hard cap is 1024"
run_nf --flood-conns 5000 --dry-run
ok "--flood-conns 5000 --dry-run: still exit 2" [ "$RC" = 2 ]
run_nf --phases inventory,bogus
ok "unknown phase: exit 2" [ "$RC" = 2 ]
run_nf --max-fd-growth x
ok "non-numeric option: exit 2" [ "$RC" = 2 ]
printf 'GET /api/v1/keys sometimes\n' >"$tmp/$C/bad-routes"
run_nf --routes "$tmp/$C/bad-routes"
ok "route without auth|public: exit 2" [ "$RC" = 2 ]

: >"$tmp/spy.log"
PATH="$spy:$PATH" SPY_LOG=$tmp/spy.log FAKE_STATE="$ST" "$nf" --dry-run --server https://127.0.0.1:8443 board.invalid >"$tmp/$C/out" 2>&1
ok "--dry-run: exit 0" [ "$?" = 0 ]
ok "--dry-run: prints the four phases" [ "$(grep -c '^plan: [abcd]\. ' "$tmp/$C/out")" = 4 ]
ok "--dry-run: no ssh, curl, openssl, python3 or socket tool called" [ ! -s "$tmp/spy.log" ]
ok "--dry-run: no work dir made" [ ! -e "$W/netface" ]
"$nf" --help >"$tmp/$C/out" 2>&1
ok "--help: exit 0" [ "$?" = 0 ]
ok "--help: names the cap" has "$tmp/$C/out" "at most 1024"

if [ "$FAILS" -ne 0 ]; then
	echo "xkms_burnin_netface_test: $FAILS FAILED"
	exit 1
fi
echo "xkms_burnin_netface_test: OK"
