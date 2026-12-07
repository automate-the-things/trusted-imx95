#!/usr/bin/env bash
# Tests of scripts/platform-image-xkmsd-netface.sh (docs/plans/24.md, S4),
# offline: the fetch and build are skipped through XKMSD_NETFACE_BIN_DIR (a
# stub xkmsd), and the burn-in scripts are stubs in XKMSD_NETFACE_BURNIN that
# record how they were called and exit as the case asks (STUB_NF, STUB_TP).
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
sut=$ROOT/scripts/platform-image-xkmsd-netface.sh

mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/burnin" "$TMP_ROOT/sys" "$TMP_ROOT/tls"
# Certificates made here at run time, standing in for the node's:
#   boot.pem       the bootstrap server certificate (127.0.0.1), served until
#                  the unseal
#   root.pem       the CA the node composes after the unseal, served by
#                  GET /v1/ca/bootstrap
#   node.pem       the server certificate that CA issues (localhost,
#                  xkmsd.netface.test, 127.0.0.1), served after the unseal
#   client-ca.pem  the CA `xkmsd init` writes as ca-bundle.pem
#   admin.pem      the admin client certificate it issues
t=$TMP_ROOT/tls
# mkcert NAME SUBJECT ISSUER|- [EXTENSION]: NAME.pem and NAME-key.pem in $t,
# self-signed (a CA) when ISSUER is -, else signed by ISSUER.
mkcert() {
	local name=$1 subj=$2 issuer=$3 ext=${4:-}
	if [ "$issuer" = - ]; then
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj "$subj" \
			${ext:+-addext "$ext"} -keyout "$t/$name-key.pem" -out "$t/$name.pem" >/dev/null 2>&1
		return
	fi
	printf '%s\n' "$ext" >"$t/$name.ext"
	openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "$subj" \
		-keyout "$t/$name-key.pem" -out "$t/$name.csr" >/dev/null 2>&1 &&
		openssl x509 -req -in "$t/$name.csr" -CA "$t/$issuer.pem" -CAkey "$t/$issuer-key.pem" \
			-set_serial "0x$(openssl rand -hex 8)" -days 1 ${ext:+-extfile "$t/$name.ext"} \
			-out "$t/$name.pem" >/dev/null 2>&1
}
{ mkcert boot /CN=127.0.0.1 - subjectAltName=IP:127.0.0.1 &&
	mkcert root "/CN=test node root" - &&
	mkcert node /CN=localhost root subjectAltName=DNS:localhost,DNS:xkmsd.netface.test,IP:127.0.0.1 &&
	mkcert client-ca "/CN=test init root" - &&
	mkcert admin /CN=admin client-ca; } || echo "openssl could not make the test certificates" >&2
# The stub node's REST listener: TLS with the bootstrap certificate, then the
# CA-issued one once unsealed; a client certificate from client-ca.pem is
# optional at the handshake. GET /health answers 503 sealed, 200 unsealed.
# POST /v1/barrier/unseal answers 204 to {"secret": base64(SO PIN)} sent with
# the admin certificate (401 otherwise, or always with STUB_UNSEAL=refuse).
# GET /v1/ca/bootstrap answers 503 until the unseal and once after it, then
# the root. Once <case>/silence exists it accepts connections and never
# answers (a daemon whose handlers are stuck). It exits with its parent.
cat >"$t/serve.py" <<'EOF'
import base64, json, os, socket, ssl, sys, threading, time
port, tls, case, ready = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
parent = os.getppid()
state = {"unsealed": False, "early": True}
def ctx(name):
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    c.load_cert_chain(os.path.join(tls, name + ".pem"), os.path.join(tls, name + "-key.pem"))
    c.load_verify_locations(os.path.join(tls, "client-ca.pem"))
    c.verify_mode = ssl.CERT_OPTIONAL
    return c
boot, node = ctx("boot"), ctx("node")
def orphaned():
    while os.getppid() == parent:
        time.sleep(0.2)
    os._exit(0)
threading.Thread(target=orphaned, daemon=True).start()
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(16)
open(ready, "w").close()
REASON = {200: b"OK", 204: b"No Content", 401: b"Unauthorized", 404: b"Not Found", 503: b"Service Unavailable"}
def reply(t, code, body=b""):
    t.sendall(b"HTTP/1.1 %d %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % (code, REASON[code], len(body)) + body)
def read(t):
    data = b""
    while b"\r\n\r\n" not in data:
        chunk = t.recv(4096)
        if not chunk:
            break
        data += chunk
    head, _, body = data.partition(b"\r\n\r\n")
    n = 0
    for h in head.split(b"\r\n")[1:]:
        k, _, v = h.partition(b":")
        if k.strip().lower() == b"content-length":
            n = int(v)
    while len(body) < n:
        chunk = t.recv(4096)
        if not chunk:
            break
        body += chunk
    return (head.split(b"\r\n", 1)[0].split() + [b"", b""])[:2], body
held = []
while True:
    c, _ = s.accept()
    if os.path.exists(os.path.join(case, "silence")):
        held.append(c)
        continue
    try:
        t = (node if state["unsealed"] else boot).wrap_socket(c, server_side=True)
        t.settimeout(10)
        (method, path), body = read(t)
        if method == b"GET" and path == b"/health":
            if state["unsealed"]:
                reply(t, 200, b'{"status":"ok"}')
            else:
                reply(t, 503, b'{"status":"sealed"}')
        elif method == b"POST" and path == b"/v1/barrier/unseal":
            with open(os.path.join(case, "pin")) as f:
                want = base64.b64encode(f.read().encode()).decode()
            try:
                secret = json.loads(body)["secret"]
            except (ValueError, KeyError, TypeError):
                secret = None
            if t.getpeercert(binary_form=True) and secret == want and os.environ.get("STUB_UNSEAL") != "refuse":
                state["unsealed"] = True
                reply(t, 204)
            else:
                reply(t, 401, b'{"error":"unauthorized"}')
        elif method == b"GET" and path == b"/v1/ca/bootstrap":
            if state["unsealed"] and not state["early"]:
                with open(os.path.join(tls, "root.pem"), "rb") as f:
                    reply(t, 200, f.read())
            else:
                if state["unsealed"]:
                    state["early"] = False
                reply(t, 503, b'{"error":"CA bootstrap bundle unavailable"}')
        else:
            reply(t, 404)
        t.close()
    except (OSError, ssl.SSLError, ValueError):
        c.close()
EOF
# A stub xkmsd. `xkmsd init ... --data-dir D`: records its arguments and the
# SO PIN it got in XKMS_SO_PIN, and writes the admin certificate, its key and
# the CA bundle to D (fails with STUB_INIT=fail). `xkmsd --config C`: reads
# its ports from C, records C and its environment, writes the bootstrap
# certificate where the real one does, serves the REST port with serve.py,
# logs the ready lines and runs until SIGTERM. It records its PID so the test
# can see it is gone afterwards.
cat >"$TMP_ROOT/bin/xkmsd" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = init ]; then
	printf '%s\n' "$*" >"$STUB_CASE/init.args"
	[ -n "${XKMS_SO_PIN:-}" ] || { echo "init: XKMS_SO_PIN is not set" >&2; exit 2; }
	printf '%s' "$XKMS_SO_PIN" >"$STUB_CASE/pin"
	[ "${STUB_INIT:-pass}" = pass ] || { echo "init: the stub refuses" >&2; exit 1; }
	dd=
	while [ $# -gt 0 ]; do
		[ "$1" != --data-dir ] || dd=${2:-}
		shift
	done
	[ -n "$dd" ] || { echo "init: no --data-dir" >&2; exit 2; }
	mkdir -p "$dd"
	cp "$STUB_TLS/admin.pem" "$dd/admin-cert.pem"
	cp "$STUB_TLS/admin-key.pem" "$dd/admin-key.pem"
	cp "$STUB_TLS/client-ca.pem" "$dd/ca-bundle.pem"
	exit 0
fi
conf=$2
d=$(dirname "$conf")
echo $$ >"$STUB_CASE/daemon.pid"
env >"$STUB_CASE/daemon.env"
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
cp "$STUB_TLS/boot.pem" "$d/state/storage/unified-tls/cert.pem"
python3 "$STUB_TLS/serve.py" "$rp" "$STUB_TLS" "$STUB_CASE" "$STUB_CASE/serving" &
py=$!
trap 'kill "$py" 2>/dev/null; exit 0' TERM
for ((i = 0; i < 100; i++)); do [ -f "$STUB_CASE/serving" ] && break; sleep 0.1; done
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
# curl as the script runs it: every argument list is recorded, then the real
# curl runs.
cat >"$TMP_ROOT/sys/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$STUB_CASE/curl.args"
EOF
printf 'exec %q "$@"\n' "$(command -v curl)" >>"$TMP_ROOT/sys/curl"
# The namespace stand-in (XKMSD_NETFACE_ISOLATE): records that the daemon's
# stage ran through it and marks what runs there as isolated.
cat >"$TMP_ROOT/netns" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/isolate.args"
STUB_NETNS=1 exec "$@"
EOF
# Stub burn-in scripts: record arguments, environment and the stand-ins they
# would read through, then act as the case asks. netface.sh's inventory
# judges every listener ss shows: one with no owner fails it, as the real
# phase does.
cat >"$TMP_ROOT/burnin/netface.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/netface.args"
env >"$STUB_CASE/netface.env"
while IFS= read -r l; do
	[[ $l == *'users:(('* ]] || { echo "inventory: listener with no owner: $l" >&2; exit 3; }
done < <(ss -Htlnp)
{ ssh -o BatchMode=yes -o ConnectTimeout=10 board 'echo via-ssh'
  systemctl show -p MainPID --value xkmsd
  systemctl show -p ActiveState --value xkmsd; } >"$STUB_CASE/netface.reads" 2>&1
case ${STUB_NF:-pass} in
fail) exit 1 ;;
kill) kill -KILL "$(systemctl show -p MainPID --value xkmsd)"; sleep 0.3; exit 0 ;;
silence) : >"$STUB_CASE/silence" ;;
esac
exit 0
EOF
cat >"$TMP_ROOT/burnin/tlsposture.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/tlsposture.args"
[ "${STUB_TP:-pass}" = pass ]
EOF
chmod +x "$TMP_ROOT/bin/xkmsd" "$TMP_ROOT/burnin/netface.sh" "$TMP_ROOT/burnin/tlsposture.sh" \
	"$TMP_ROOT/sys/ss" "$TMP_ROOT/sys/curl" "$TMP_ROOT/netns"

# free_port: a loopback port nothing listens on now.
free_port() {
	python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# case_run <name> [VAR=value...]: a fresh case directory; runs the script with
# the stubs and the namespace stand-in on a free REST port ($P) and a gRPC
# port the stub never binds; a case's VAR=value wins.
case_run() {
	C=$TMP_ROOT/$1
	shift
	mkdir -p "$C/tmp"
	P=$(free_port)
	run env STUB_CASE="$C" STUB_TLS="$TMP_ROOT/tls" TMPDIR="$C/tmp" XKMSD_NETFACE_BIN_DIR="$TMP_ROOT/bin" \
		XKMSD_NETFACE_BURNIN="$TMP_ROOT/burnin" XKMSD_NETFACE_REST_PORT="$P" XKMSD_NETFACE_GRPC_PORT=1 \
		XKMSD_NETFACE_ISOLATE="$TMP_ROOT/netns" PATH="$TMP_ROOT/sys:$PATH" \
		"$@" bash "$sut"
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
rec() { cat "$C/$1" 2>/dev/null; }
nf_args_ok() { [[ $(rec netface.args) == *"--addr 127.0.0.1 --rest-port $P --grpc-port 1 "*"--phases inventory,rest,grpc,flood localhost" ]]; }
tp_args_ok() { [[ $(rec tlsposture.args) == *"--addr 127.0.0.1 --rest-port $P --grpc-port 1 "* ]]; }
config_ok() {
	local c
	c=$(rec config.yaml)
	[[ $c == *'host: "127.0.0.1"'*"rest: true"*"grpc: true"* ]] &&
		[[ $c == *'  server_cn: "localhost"'*'  client_auth: "verify"'* ]] &&
		[[ $c == *'  client_cas: ["'*'/init/ca-bundle.pem"]'* ]]
}
# Regression: with a --server host other than --addr netface sends its
# authenticated xkmsctl calls through its CONNECT relay, and xkmsctl's REST
# client ignores HTTPS_PROXY (so does Go for a local name such as localhost):
# they never reach the daemon. The server is the address itself, a SAN of the
# unsealed node's certificate, checked against the node's CA.
server_is_addr() {
	local f a
	for f in netface.args tlsposture.args; do
		a=$(rec "$f")
		[[ $a == *"--server https://127.0.0.1:$P --addr 127.0.0.1 "* ]] || return 1
		[[ $a == *"--tls-ca "*"/root.pem "* ]] || return 1
		[[ $a != *"//localhost"* ]] || return 1
	done
}
init_ok() {
	local i e
	i=$(rec init.args)
	e=$(rec daemon.env)
	[[ $i == "init "*"--hostname xkmsd.netface.test"* && $i == *"--barrier-strategy passphrase"* ]] &&
		[[ $e == *"XKMS_TLS_EXTRA_SANS=xkmsd.netface.test"* && $e != *"XKMS_SO_PIN="* ]]
}
ctl_admin() {
	local l
	l=$(rec netface.env)
	l=${l#*XKMS_CTL_ARGS=}
	l=${l%%$'\n'*}
	[[ $l == *"--tls-ca "*"/root.pem"* && $l == *"--tls-cert "*"/init/admin-cert.pem"*"--tls-key "*"/init/admin-key.pem"* ]]
}
# The SO PIN: made at run time, at least 128 bits of hex, and neither it nor
# its base64 form in any argument list, environment or the output.
pin_hidden() {
	local pin b f
	pin=$(rec pin) || return 1
	[[ $pin =~ ^[0-9a-f]{32,}$ ]] || return 1
	b=$(printf '%s' "$pin" | base64 | tr -d '\n')
	[[ $OUT != *"$pin"* && $OUT != *"$b"* ]] || return 1
	for f in init.args curl.args netface.args netface.env tlsposture.args daemon.env config.yaml isolate.args; do
		[[ $(rec "$f") != *"$pin"* && $(rec "$f") != *"$b"* ]] || return 1
	done
}
no_skip() { [[ $OUT != *SKIP* ]]; }

case_run pass
check "pass: exits 0" 0 "PASS netface.sh, tlsposture.sh" "answers GET /health (200)"
clean pass
expect "pass: no phase is skipped" no_skip
expect "pass: netface.sh runs every phase, flood included, on the loopback ports" nf_args_ok
expect "pass: netface.sh and tlsposture.sh name https://127.0.0.1 (--addr), never another host, checked against the node's CA" \
	server_is_addr
expect "pass: the ssh and systemctl stand-ins answer from the daemon" \
	test "$(cat "$C/netface.reads")" = "via-ssh
$(cat "$C/daemon.pid")
active"
expect "pass: tlsposture.sh probes the loopback ports" \
	tp_args_ok
expect "pass: the config turns on every protocol of MEASURED_PROTOCOLS on 127.0.0.1, names the server CN, verifies client certificates and trusts init's CA" \
	config_ok
expect "pass: xkmsd init gets the run's hostname and the passphrase barrier; the daemon the extra SAN and no SO PIN" \
	init_ok
expect "pass: the burn-in's xkmsctl carries the admin client certificate and the node's CA" \
	ctl_admin
expect "pass: the SO PIN is made at run time and is in no argument, environment or output" \
	pin_hidden

# MEASURED_PROTOCOLS is one variable a test (and S6) can read.
mp=$(bash -c 'eval "$(while IFS= read -r l; do case $l in MEASURED_PROTOCOLS=*) echo "$l";; esac; done <"$1")"; echo "$MEASURED_PROTOCOLS"' _ "$sut")
expect "MEASURED_PROTOCOLS names rest and grpc" test "$mp" = "rest grpc"

pin1=$(cat "$C/pin" 2>/dev/null)
case_run netface-fail STUB_NF=fail
check "netface.sh failing: exits non-zero" nonzero "netface.sh(exit 1)"
clean netface-fail
expect "the SO PIN differs from run to run" test -n "$pin1" -a "$pin1" != "$(cat "$C/pin" 2>/dev/null)"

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
case_run silent STUB_NF=silence XKMSD_NETFACE_ANSWER_TIMEOUT=2
check "a daemon that accepts TCP but stops answering after the burn-in: exits non-zero" nonzero "daemon-not-answering"
clean silent

# The node is brought up or the run fails: no phase is skipped.
case_run unseal-refused STUB_UNSEAL=refuse
check "the unseal refused: exits non-zero" nonzero "bring-up"
clean unseal-refused
expect "the unseal refused: no burn-in ran against a sealed node" test ! -e "$C/netface.args"
expect "the unseal refused: the SO PIN is in no argument, environment or output" pin_hidden

case_run init-fail STUB_INIT=fail
check "xkmsd init failing: exits non-zero" nonzero "xkmsd init"
expect "xkmsd init failing: temp dir removed, the daemon never started" \
	test -z "$(ls -A "$C/tmp")" -a ! -e "$C/daemon.pid"
finish
