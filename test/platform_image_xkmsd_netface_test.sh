#!/usr/bin/env bash
# Tests of scripts/platform-image-xkmsd-netface.sh (docs/plans/24.md, S4),
# offline: the fetch and build are skipped through XKMSD_NETFACE_BIN_DIR (a
# stub xkmsd), and the burn-in scripts are stubs in XKMSD_NETFACE_BURNIN that
# record how they were called and exit as the case asks (STUB_NF, STUB_TP).
# Last, docs/platform-image/xkmsd.md must hold the listener-posture section
# with each fact it owes (plan 24 S4, deviation (d)); a scratch copy without
# the section must be reported.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
sut=$ROOT/scripts/platform-image-xkmsd-netface.sh

mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/burnin" "$TMP_ROOT/sys" "$TMP_ROOT/tls"
# A certificate for 127.0.0.1 and a TLS server on the REST port for the cases
# that set STUB_SERVE: "answer" serves GET /health, "silent" accepts the TCP
# connection and never answers (a daemon whose handlers are stuck).
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
	-subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 \
	-keyout "$TMP_ROOT/tls/key.pem" -out "$TMP_ROOT/tls/cert.pem" >/dev/null 2>&1 ||
	echo "openssl could not make the test certificate" >&2
cat >"$TMP_ROOT/tls/serve.py" <<'EOF'
import socket, ssl, sys
port, mode, cert, key, ready = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5]
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(16)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(cert, key)
open(ready, "w").close()
held = []
while True:
    c, _ = s.accept()
    if mode == "silent":
        held.append(c)
        continue
    try:
        t = ctx.wrap_socket(c, server_side=True)
        req = t.recv(4096)
        body = b'{"status":"sealed"}' if req.startswith(b"GET /health ") else b""
        code = b"503 Service Unavailable" if body else b"404 Not Found"
        t.sendall(b"HTTP/1.1 " + code + b"\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % len(body) + body)
        t.close()
    except (OSError, ssl.SSLError):
        c.close()
EOF
# A stub daemon: reads its ports from the config it is given, writes a server
# certificate where the real one does, logs the ready lines and runs until
# SIGTERM. It records its PID so the test can see it is gone afterwards.
cat >"$TMP_ROOT/bin/xkmsd" <<'EOF'
#!/usr/bin/env bash
conf=$2
d=$(dirname "$conf")
echo $$ >"$STUB_CASE/daemon.pid"
while IFS= read -r l; do
	case $l in
	"  rest_port: "*) rp=${l#*: } ;;
	"  grpc_port: "*) gp=${l#*: } ;;
	"  rest: true") rest=1 ;;
	"  grpc: true") grpc=1 ;;
	esac
done <"$conf"
cp "$conf" "$STUB_CASE/config.yaml"
mkdir -p "$d/state/storage/unified-tls"
trap 'exit 0' TERM
if [ -n "${STUB_SERVE:-}" ]; then
	cp "$STUB_TLS/cert.pem" "$d/state/storage/unified-tls/cert.pem"
	python3 "$STUB_TLS/serve.py" "$rp" "$STUB_SERVE" "$STUB_TLS/cert.pem" "$STUB_TLS/key.pem" "$STUB_CASE/serving" &
	py=$!
	trap 'kill "$py" 2>/dev/null; exit 0' TERM
	for ((i = 0; i < 100; i++)); do [ -f "$STUB_CASE/serving" ] && break; sleep 0.1; done
else
	openssl rand -hex 8 >"$d/state/storage/unified-tls/cert.pem"
fi
[ -n "${rest:-}" ] && echo "INFO REST server started addr=127.0.0.1:$rp"
[ -n "${grpc:-}" ] && echo "INFO gRPC server started addr=127.0.0.1:$gp"
echo "INFO Unix socket server started"
while :; do sleep 0.1; done
EOF
# The host's listener table as a non-root `ss -p` reads it: outside the
# namespace an unrelated root-owned listener (sshd) shows no owner; inside
# (STUB_NETNS=1, set by the namespace stand-in) only the daemon's listener.
cat >"$TMP_ROOT/sys/ss" <<'EOF'
#!/usr/bin/env bash
[ "${STUB_NETNS:-}" = 1 ] || echo 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*'
echo "LISTEN 0 4096 127.0.0.1:$XKMSD_NETFACE_REST_PORT 0.0.0.0:* users:((\"xkmsd\",pid=$(cat "$STUB_CASE/daemon.pid"),fd=7))"
EOF
# The namespace stand-in (XKMSD_NETFACE_ISOLATE): records that the daemon's
# stage ran through it and marks what runs there as isolated.
cat >"$TMP_ROOT/netns" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/isolate.args"
STUB_NETNS=1 exec "$@"
EOF
# Stub burn-in scripts: record arguments and the stand-ins they would read
# through, then act as the case asks. netface.sh's inventory judges every
# listener ss shows: one with no owner fails it, as the real phase does.
cat >"$TMP_ROOT/burnin/netface.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/netface.args"
while IFS= read -r l; do
	[[ $l == *'users:(('* ]] || { echo "inventory: listener with no owner: $l" >&2; exit 3; }
done < <(ss -Htlnp)
{ ssh -o BatchMode=yes -o ConnectTimeout=10 board 'echo via-ssh'
  systemctl show -p MainPID --value xkmsd
  systemctl show -p ActiveState --value xkmsd; } >"$STUB_CASE/netface.reads" 2>&1
case ${STUB_NF:-pass} in
fail) exit 1 ;;
kill) kill -KILL "$(systemctl show -p MainPID --value xkmsd)"; sleep 0.3; exit 0 ;;
esac
exit 0
EOF
cat >"$TMP_ROOT/burnin/tlsposture.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/tlsposture.args"
[ "${STUB_TP:-pass}" = pass ]
EOF
chmod +x "$TMP_ROOT/bin/xkmsd" "$TMP_ROOT/burnin/netface.sh" "$TMP_ROOT/burnin/tlsposture.sh" \
	"$TMP_ROOT/sys/ss" "$TMP_ROOT/netns"

# case_run <name> [VAR=value...]: a fresh case directory; runs the script with
# the stubs, the namespace stand-in and a pair of ports the stub daemon never
# binds (so the answer check reads the PID); a case's VAR=value wins.
case_run() {
	C=$TMP_ROOT/$1
	shift
	mkdir -p "$C/tmp"
	run env STUB_CASE="$C" STUB_TLS="$TMP_ROOT/tls" TMPDIR="$C/tmp" XKMSD_NETFACE_BIN_DIR="$TMP_ROOT/bin" \
		XKMSD_NETFACE_BURNIN="$TMP_ROOT/burnin" XKMSD_NETFACE_REST_PORT=0 XKMSD_NETFACE_GRPC_PORT=1 \
		XKMSD_NETFACE_ANSWER_CHECK=pid XKMSD_NETFACE_ISOLATE="$TMP_ROOT/netns" PATH="$TMP_ROOT/sys:$PATH" \
		"$@" bash "$sut"
}

# free_port: a loopback port nothing listens on now.
free_port() {
	python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# clean <name>: the temp dir is removed and the daemon is gone.
clean() {
	local left p
	left=$(ls -A "$C/tmp")
	[ -z "$left" ] || { fail "$1: temp dir left behind" "$left"; return; }
	p=$(cat "$C/daemon.pid" 2>/dev/null) || { fail "$1: the daemon never started"; return; }
	if kill -0 "$p" 2>/dev/null; then
		kill -KILL "$p" 2>/dev/null
		fail "$1: the daemon (pid $p) is still running"
		return
	fi
	pass "$1: temp dir removed, no child left"
}

# Predicates on what the stubs recorded for the case in $C.
nf_args_ok() { [[ $(cat "$C/netface.args") == *"--addr 127.0.0.1 --rest-port 0 --grpc-port 1 "*"--phases inventory,rest,grpc localhost" ]]; }
tp_args_ok() { [[ $(cat "$C/tlsposture.args") == *"--addr 127.0.0.1 --rest-port 0 --grpc-port 1 "* ]]; }
config_ok() { [[ $(cat "$C/config.yaml") == *'host: "127.0.0.1"'*"rest: true"*"grpc: true"* ]]; }
server_is_addr() {
	local f
	for f in "$C/netface.args" "$C/tlsposture.args"; do
		[[ $(cat "$f") == *"--server https://127.0.0.1:0 --addr 127.0.0.1 "* ]] || return 1
		[[ $(cat "$f") != *"//localhost"* ]] || return 1
	done
}
skip_line_ok() { [[ $OUT == *"xkmsd-netface: SKIP flood"* && $OUT != *"PASS"*flood* ]]; }

case_run pass
check "pass: exits 0" 0 "PASS netface.sh, tlsposture.sh" "SKIP flood"
clean pass
expect "pass: netface.sh runs the credential-free phases on the loopback ports" \
	nf_args_ok
# Regression: with a --server host other than --addr (e.g. localhost) netface
# sends gRPC through its CONNECT relay, which Go bypasses for a local name, so
# the probes never reach the daemon. The server must be the address itself.
expect "pass: netface.sh and tlsposture.sh name https://127.0.0.1, never localhost, as --server" \
	server_is_addr
expect "pass: the ssh and systemctl stand-ins answer from the daemon" \
	test "$(cat "$C/netface.reads")" = "via-ssh
$(cat "$C/daemon.pid")
active"
expect "pass: tlsposture.sh probes the loopback ports" \
	tp_args_ok
expect "pass: the config turns on every protocol of MEASURED_PROTOCOLS on 127.0.0.1" \
	config_ok

# MEASURED_PROTOCOLS is one variable a test (and S6) can read.
mp=$(bash -c 'eval "$(while IFS= read -r l; do case $l in MEASURED_PROTOCOLS=*) echo "$l";; esac; done <"$1")"; echo "$MEASURED_PROTOCOLS"' _ "$sut")
expect "MEASURED_PROTOCOLS names rest and grpc" test "$mp" = "rest grpc"

case_run netface-fail STUB_NF=fail
check "netface.sh failing: exits non-zero" nonzero "netface.sh(exit 1)" "SKIP flood"
clean netface-fail

case_run tlsposture-fail STUB_TP=fail
check "tlsposture.sh failing: exits non-zero" nonzero "tlsposture.sh(exit 1)"
clean tlsposture-fail

case_run daemon-dead STUB_NF=kill
check "the daemon dead after the burn-in: exits non-zero" nonzero "daemon-gone"
clean daemon-dead

# An unrelated root-owned listener on the host (sshd, no owner to a non-root
# ss) does not reach the inventory: the daemon's stage runs in its namespace.
expect "pass: the daemon and the burn-in ran in the isolated namespace" \
	test "$(cat "$TMP_ROOT/pass/isolate.args")" = "bash $sut --isolated"
case_run no-isolation XKMSD_NETFACE_ISOLATE=env
check "control: without the namespace the host's ownerless listener fails the inventory" nonzero "netface.sh(exit 3)"
clean no-isolation

# The final check is a TLS-verified GET /health, not a TCP connect.
p=$(free_port)
case_run answers XKMSD_NETFACE_ANSWER_CHECK=health XKMSD_NETFACE_REST_PORT="$p" STUB_SERVE=answer
check "a daemon that answers GET /health over verified TLS: exits 0" 0 "answers GET /health (503)"
clean answers
p=$(free_port)
case_run silent XKMSD_NETFACE_ANSWER_CHECK=health XKMSD_NETFACE_REST_PORT="$p" STUB_SERVE=silent \
	XKMSD_NETFACE_ANSWER_TIMEOUT=2
check "a daemon that accepts TCP but never answers: exits non-zero" nonzero "daemon-not-answering"
clean silent

case_run skip
expect "a skipped phase is a SKIP line, never in the PASS line" \
	skip_line_ok
clean skip

# The listener-posture section of docs/platform-image/xkmsd.md (plan 24 S4,
# deviation (d)). netface_doc_ok <file> prints what the section lacks and fails.
netface_doc_ok() {
	local l insec='' text='' w
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		"## The listener-posture measurement"*) insec=1 ;;
		"## "*) insec= ;;
		*) [ -z "$insec" ] || text="$text $l" ;;
		esac
	done <"$1"
	if [ -z "$text" ]; then
		echo "no listener-posture section"
		return 1
	fi
	text=" $text "
	w=0
	for l in 'make platform-image-xkmsd-netface' 'development key custody' \
		'loopback address only' 'not the board' 'SKIP' \
		"\`integration-test-platform-image\` does not run" \
		'../../scripts/platform-image-xkmsd-netface.sh' \
		'../hsm-device-protocol/board-validation.md' '../plans/24.md'; do
		case $text in
		*"$l"*) ;;
		*)
			echo "section lacks: $l"
			w=1
			;;
		esac
	done
	return "$w"
}
xdoc=$ROOT/docs/platform-image/xkmsd.md
run netface_doc_ok "$xdoc"
expect "docs/platform-image/xkmsd.md has the listener-posture section with each fact" \
	test "$RC" = 0
[ "$RC" = 0 ] || echo "     $OUT"
rm -f "$TMP_ROOT/xkmsd-nosec.md"
insec=
while IFS= read -r l || [ -n "$l" ]; do
	case $l in
	"## The listener-posture measurement"*) insec=1 ;;
	"## "*) insec= ;;
	esac
	[ -n "$insec" ] || printf '%s\n' "$l" >>"$TMP_ROOT/xkmsd-nosec.md"
done <"$xdoc"
run netface_doc_ok "$TMP_ROOT/xkmsd-nosec.md"
expect "a scratch copy without the listener-posture section is reported" \
	test "${OUT##*no listener-posture section*}" != "$OUT"
finish
