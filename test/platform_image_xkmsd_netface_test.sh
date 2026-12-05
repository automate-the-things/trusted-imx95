#!/usr/bin/env bash
# Tests of scripts/platform-image-xkmsd-netface.sh (docs/plans/24.md, S4),
# offline: the fetch and build are skipped through XKMSD_NETFACE_BIN_DIR (a
# stub xkmsd), and the burn-in scripts are stubs in XKMSD_NETFACE_BURNIN that
# record how they were called and exit as the case asks (STUB_NF, STUB_TP).
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
sut=$ROOT/scripts/platform-image-xkmsd-netface.sh

mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/burnin"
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
openssl rand -hex 8 >"$d/state/storage/unified-tls/cert.pem"
[ -n "${rest:-}" ] && echo "INFO REST server started addr=127.0.0.1:$rp"
[ -n "${grpc:-}" ] && echo "INFO gRPC server started addr=127.0.0.1:$gp"
echo "INFO Unix socket server started"
trap 'exit 0' TERM
while :; do sleep 0.1; done
EOF
# Stub burn-in scripts: record arguments and the stand-ins they would read
# through, then act as the case asks.
cat >"$TMP_ROOT/burnin/netface.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/netface.args"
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
chmod +x "$TMP_ROOT/bin/xkmsd" "$TMP_ROOT/burnin/netface.sh" "$TMP_ROOT/burnin/tlsposture.sh"

# case_run <name> [VAR=value...]: a fresh case directory; runs the script with
# the stubs and a free pair of ports (they are never bound: the stubs serve
# nothing, so the daemon's answer check is the only connect, see below).
case_run() {
	C=$TMP_ROOT/$1
	shift
	mkdir -p "$C/tmp"
	run env "$@" STUB_CASE="$C" TMPDIR="$C/tmp" XKMSD_NETFACE_BIN_DIR="$TMP_ROOT/bin" \
		XKMSD_NETFACE_BURNIN="$TMP_ROOT/burnin" XKMSD_NETFACE_REST_PORT=0 XKMSD_NETFACE_GRPC_PORT=1 \
		XKMSD_NETFACE_ANSWER_CHECK=pid bash "$sut"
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

case_run skip
expect "a skipped phase is a SKIP line, never in the PASS line" \
	skip_line_ok
clean skip
finish
