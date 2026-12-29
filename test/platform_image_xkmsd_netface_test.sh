#!/usr/bin/env bash
# Tests of scripts/platform-image-xkmsd-netface.sh (docs/plans/24.md, S4),
# offline: the fetch and build are skipped through XKMSD_NETFACE_BIN_DIR (the
# stand-in daemon test/fixtures/fake_xkmsd.py: init, a TLS REST listener that
# verifies the admin client certificate, the barrier), and the burn-in scripts
# are stubs in XKMSD_NETFACE_BURNIN that record how they were called, make an
# authenticated request as the flood phase would, and exit as the case asks
# (STUB_NF, STUB_TP).
# Last, docs/platform-image/xkmsd.md must hold the listener-posture section
# with each fact it owes (plan 24 S4, deviation (d)); a scratch copy without
# the section must be reported.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
sut=$ROOT/scripts/platform-image-xkmsd-netface.sh

mkdir -p "$TMP_ROOT/bin" "$TMP_ROOT/burnin" "$TMP_ROOT/sys"
# The stand-in daemon records its PID and config in the case directory
# (FAKE_RECORD).
cp "$ROOT/test/fixtures/fake_xkmsd.py" "$TMP_ROOT/bin/xkmsd"
# The host's listener table as a non-root `ss -p` reads it: outside the
# namespace an unrelated root-owned listener (sshd) shows no owner; inside
# (STUB_NETNS=1, set by the namespace stand-in) only the daemon's listener.
cat >"$TMP_ROOT/sys/ss" <<'EOF'
#!/usr/bin/env bash
[ "${STUB_NETNS:-}" = 1 ] || echo 'LISTEN 0 128 0.0.0.0:22 0.0.0.0:*'
echo "LISTEN 0 4096 127.0.0.1:$XKMSD_NETFACE_REST_PORT 0.0.0.0:* users:((\"xkmsd\",pid=$(cat "$STUB_CASE/daemon.pid"),fd=7))"
EOF
# Stand-in sync: the provisioning step runs on this host, whose disks it must not flush.
cat >"$TMP_ROOT/sys/sync" <<'EOF'
#!/bin/sh
echo sync >>"$STUB_CASE/sync.log"
exit 0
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
# listener ss shows: one with no owner fails it, as the real phase does. When
# the flood phase is asked for it makes the flood's authenticated request with
# the TLS files of XKMS_CTL_ARGS (the --server URL, /v1/barrier/status) and the
# same request without the client certificate, and records both statuses.
cat >"$TMP_ROOT/burnin/netface.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/netface.args"
printf '%s\n' "${XKMS_CTL_ARGS:-}" >"$STUB_CASE/netface.ctlargs"
while IFS= read -r l; do
	[[ $l == *'users:(('* ]] || { echo "inventory: listener with no owner: $l" >&2; exit 3; }
done < <(ss -Htlnp)
{ ssh -o BatchMode=yes -o ConnectTimeout=10 board 'echo via-ssh'
  systemctl show -p MainPID --value xkmsd
  systemctl show -p ActiveState --value xkmsd; } >"$STUB_CASE/netface.reads" 2>&1
server=
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do [ "${args[i]}" != --server ] || server=${args[i + 1]}; done
if [[ $* == *"--phases "*flood* ]]; then
	read -r -a ctl <<<"${XKMS_CTL_ARGS:-}"
	for ((i = 0; i < ${#ctl[@]}; i++)); do
		case ${ctl[i]} in
		--tls-ca) ca=${ctl[i + 1]} ;;
		--tls-cert) cert=${ctl[i + 1]} ;;
		--tls-key) key=${ctl[i + 1]} ;;
		esac
	done
	a=$(curl -sS --noproxy '*' --max-time 10 --cacert "${ca:-}" --cert "${cert:-}" --key "${key:-}" \
		-o /dev/null -w '%{http_code}' "$server/v1/barrier/status" 2>/dev/null) || a=000
	n=$(curl -sS --noproxy '*' --max-time 10 --cacert "${ca:-}" \
		-o /dev/null -w '%{http_code}' "$server/v1/barrier/status" 2>/dev/null) || n=000
	echo "auth=$a noauth=$n" >"$STUB_CASE/flood.status"
	[ "$a" = 200 ] || { echo "flood: the authenticated request answered $a" >&2; exit 4; }
fi
case ${STUB_NF:-pass} in
fail) exit 1 ;;
kill) kill -KILL "$(systemctl show -p MainPID --value xkmsd)"; sleep 0.3; exit 0 ;;
stall) kill -STOP "$(systemctl show -p MainPID --value xkmsd)"; exit 0 ;;
esac
exit 0
EOF
cat >"$TMP_ROOT/burnin/tlsposture.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >"$STUB_CASE/tlsposture.args"
[ "${STUB_TP:-pass}" = pass ]
EOF
chmod +x "$TMP_ROOT/bin/xkmsd" "$TMP_ROOT/burnin/netface.sh" "$TMP_ROOT/burnin/tlsposture.sh" \
	"$TMP_ROOT/sys/ss" "$TMP_ROOT/sys/sync" "$TMP_ROOT/netns"

# free_port: a loopback port nothing listens on now.
free_port() {
	python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}

# case_run <name> [VAR=value...]: a fresh case directory and a pair of free
# ports (RP, GP); runs the script with the stand-in daemon, the stub burn-in
# and the namespace stand-in; a case's VAR=value wins. The readiness deadline
# is one that a slow build host does not reach: no case here runs to it.
case_run() {
	C=$TMP_ROOT/$1
	shift
	mkdir -p "$C/tmp"
	RP=$(free_port)
	GP=$(free_port)
	run env STUB_CASE="$C" FAKE_RECORD="$C" TMPDIR="$C/tmp" XKMSD_NETFACE_BIN_DIR="$TMP_ROOT/bin" \
		XKMSD_NETFACE_BURNIN="$TMP_ROOT/burnin" XKMSD_NETFACE_REST_PORT="$RP" XKMSD_NETFACE_GRPC_PORT="$GP" \
		XKMSD_NETFACE_ISOLATE="$TMP_ROOT/netns" XKMSD_NETFACE_UNSEAL_WAIT=60 PATH="$TMP_ROOT/sys:$PATH" \
		"$@" bash "$sut"
}

# clean <name>: the temp dir is removed and the daemon is gone.
clean() {
	local left p
	left=$(ls -A "$C/tmp")
	[ -z "$left" ] || { fail "$1: temp dir left behind" "$left"; return; }
	p=$(cat "$C/daemon.pid" 2>/dev/null) || { fail "$1: the daemon never started"; return; }
	if kill -0 "$p" 2>/dev/null; then
		kill -CONT "$p" 2>/dev/null
		kill -KILL "$p" 2>/dev/null
		fail "$1: the daemon (pid $p) is still running"
		return
	fi
	pass "$1: temp dir removed, no child left"
}

# Predicates on what the stubs recorded for the case in $C.
nf_args_ok() { [[ $(cat "$C/netface.args") == *"--addr 127.0.0.1 --rest-port $RP --grpc-port $GP "*"--phases inventory,rest,grpc,flood localhost" ]]; }
tp_args_ok() { [[ $(cat "$C/tlsposture.args") == *"--addr 127.0.0.1 --rest-port $RP --grpc-port $GP "* ]]; }
ctl_args_ok() { [[ $(cat "$C/netface.ctlargs") == "--transport rest --tls-ca "*" --tls-cert "*"/admin-cert.pem --tls-key "*"/admin-key.pem" ]]; }
config_ok() { [[ $(cat "$C/config.yaml") == *'host: "127.0.0.1"'*"rest: true"*"grpc: true"* && $(cat "$C/config.yaml") == *"ca_file: "* ]]; }
server_is_addr() {
	local f
	for f in "$C/netface.args" "$C/tlsposture.args"; do
		[[ $(cat "$f") == *"--server https://127.0.0.1:$RP --addr 127.0.0.1 "* ]] || return 1
		[[ $(cat "$f") != *"//localhost"* ]] || return 1
	done
}
no_burnin() { [ ! -e "$C/netface.args" ] && [ ! -e "$C/tlsposture.args" ]; }

case_run pass
check "pass: exits 0" 0 "ok   xkmsd is initialised and unsealed" \
	"ok   an unsealed node with an admin client certificate gets /ui/ as an unknown route (404)" \
	"answers GET /health (200)" "PASS an initialised, unsealed node"
clean pass
expect "pass: netface.sh runs every phase, the flood included, on the loopback ports" \
	nf_args_ok
expect "pass: xkmsctl gets the admin client certificate and key" \
	ctl_args_ok
expect "pass: the flood's authenticated request reaches the unsealed handlers (200); without the certificate it is refused (401)" \
	test "$(cat "$C/flood.status")" = "auth=200 noauth=401"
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
expect "pass: the config turns on every protocol of MEASURED_PROTOCOLS on 127.0.0.1, with the client CA" \
	config_ok
expect "pass: the provisioning step flushes the new state to disk" \
	test -s "$C/sync.log"
expect "pass: no SKIP line" test "${OUT//SKIP/}" = "$OUT"

# MEASURED_PROTOCOLS is one variable a test (and S6) can read.
mp=$(bash -c 'eval "$(while IFS= read -r l; do case $l in MEASURED_PROTOCOLS=*) echo "$l";; esac; done <"$1")"; echo "$MEASURED_PROTOCOLS"' _ "$sut")
expect "MEASURED_PROTOCOLS names rest and grpc" test "$mp" = "rest grpc"

# A failed bring-up fails the run before the burn-in; nothing skips to a pass.
case_run init-fail FAKE_INIT=fail
check "init failing: exits non-zero" nonzero "bring-up(the provisioning step (ExecStartPre=" "xkmsd-netface: FAIL:"
expect "init failing: the burn-in never ran" no_burnin
left=$(ls -A "$C/tmp")
expect "init failing: temp dir removed" test -z "$left"
case_run sealed FAKE_UI=sealed
check "a node that refuses the unseal: exits non-zero" nonzero "bring-up(the unseal answered 503, not 2xx)"
expect "a node that refuses the unseal: the burn-in never ran" no_burnin
clean sealed

# The retired phase switch shortens nothing.
for v in only skip; do
	case_run "ui-check-$v" XKMSD_NETFACE_UI_CHECK=$v
	check "XKMSD_NETFACE_UI_CHECK=$v: exits 0 with every check" 0 "ok   xkmsd is initialised and unsealed" \
		"gets /ui/ as an unknown route (404)" "answers GET /health (200)" "PASS an initialised, unsealed node"
	expect "XKMSD_NETFACE_UI_CHECK=$v: netface.sh still runs every phase" nf_args_ok
	expect "XKMSD_NETFACE_UI_CHECK=$v: tlsposture.sh still runs" tp_args_ok
	clean "ui-check-$v"
done

case_run netface-fail STUB_NF=fail
check "netface.sh failing: exits non-zero" nonzero "netface.sh(exit 1)"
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

# The final check is a TLS-verified GET /health, not a live PID: a daemon
# stopped after the burn-in keeps its process and its port and fails.
case_run stall STUB_NF=stall XKMSD_NETFACE_ANSWER_TIMEOUT=2
check "a daemon that keeps its PID but never answers: exits non-zero" nonzero "daemon-not-answering"
clean stall

# help_skip_ok <Makefile> <script>: the help line of the target names SKIP only
# if a line of the script that is not a comment holds it.
help_skip_ok() {
	local l help=''
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "platform-image-xkmsd-netface:"*"## "*) help=$l ;; esac
	done <"$1"
	if [ -z "$help" ]; then
		echo "no help line"
		return 1
	fi
	case $help in *SKIP*) ;; *) return 0 ;; esac
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l#"${l%%[![:space:]]*}"}
		case $l in "#"*) ;; *SKIP*) return 0 ;; esac
	done <"$2"
	echo "the help line names SKIP, the script prints none"
	return 1
}
run help_skip_ok "$ROOT/Makefile" "$sut"
check "the help line of the target names SKIP only if the script prints it" 0
help=$(<"$ROOT/Makefile")
printf '%s\n' "${help/"fails the run (needs network"/"fails the run, never SKIP (needs network"}" >"$TMP_ROOT/skip.mk"
run help_skip_ok "$TMP_ROOT/skip.mk" "$sut"
check "negative: a help line that says never SKIP is noticed" 1 "the help line names SKIP"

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
		"\`integration-test-platform-image\` does not run"; do
		case $text in
		*"$l"*) ;;
		*)
			echo "section lacks: $l"
			w=1
			;;
		esac
	done
	# Each target must be an inline link target, with or without an anchor,
	# not a path that only survives in prose.
	for l in '../../scripts/platform-image-xkmsd-netface.sh' \
		'../hsm-device-protocol/board-validation.md' '../plans/24.md'; do
		case $text in
		*"]($l)"* | *"]($l#"*) ;;
		*)
			echo "section lacks a link to: $l"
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

# doc_links_ok <file> [root]: runs the shared link checker
# (scripts/check-doc-links.py, the one make docs-check uses) on one Markdown
# file, with <root> (default: the repository) as the tree its links may not
# leave. Each relative link and #anchor must resolve; it prints each broken
# link with its line and fails.
doc_links_ok() {
	python3 -I -c '
import importlib.util
import os
import sys

spec = importlib.util.spec_from_file_location("check_doc_links", sys.argv[1])
links = importlib.util.module_from_spec(spec)
spec.loader.exec_module(links)
root, path = os.path.abspath(sys.argv[2]), os.path.abspath(sys.argv[3])
with open(path, encoding="utf-8") as fh:
    lines = fh.read().splitlines()
bad = links.findings(root, path)
for lineno, rule in bad:
    print(f"{path}:{lineno}: {rule}: {lines[lineno - 1].strip()}")
sys.exit(1 if bad else 0)
' "$ROOT/scripts/check-doc-links.py" "${2:-$ROOT}" "$1"
}
# failed_naming <text>...: the last run failed and its output holds each <text>.
failed_naming() {
	[ "$RC" != 0 ] || return 1
	local t
	for t; do
		[ "${OUT##*"$t"*}" != "$OUT" ] || return 1
	done
}
run doc_links_ok "$xdoc"
expect "every relative link and anchor of docs/platform-image/xkmsd.md resolves" \
	test "$RC" = 0
[ "$RC" = 0 ] || echo "     $OUT"

# A scratch tree with the page at the same depth and the files it links to.
lt=$TMP_ROOT/links
mkdir -p "$lt/docs/platform-image" "$lt/docs/hsm-device-protocol" "$lt/docs/plans" "$lt/scripts"
cp "$xdoc" "$lt/docs/platform-image/xkmsd.md"
cp "$ROOT/scripts/platform-image-xkmsd-netface.sh" "$lt/scripts/"
cp "$ROOT/docs/hsm-device-protocol/board-validation.md" "$lt/docs/hsm-device-protocol/"
cp "$ROOT/docs/plans/24.md" "$lt/docs/plans/"
run doc_links_ok "$lt/docs/platform-image/xkmsd.md" "$lt"
expect "the unmodified scratch copy of the page resolves every link" test "$RC" = 0
[ "$RC" = 0 ] || echo "     $OUT"

text=$(<"$xdoc")
printf '%s\n' "${text//"](../plans/24.md)"/"](../plans/no-such-plan.md)"}" \
	>"$lt/docs/platform-image/xkmsd.md"
run doc_links_ok "$lt/docs/platform-image/xkmsd.md" "$lt"
expect "a scratch copy whose link names a missing file fails and names it" \
	failed_naming "link target does not exist" "](../plans/no-such-plan.md)"
run netface_doc_ok "$lt/docs/platform-image/xkmsd.md"
expect "a scratch copy without the link to plan 24 is reported" \
	failed_naming "section lacks a link to: ../plans/24.md"

printf '%s\n' "${text//"[plan 24](../plans/24.md)"/"plan 24, ../plans/24.md"}" \
	>"$lt/docs/platform-image/xkmsd.md"
run netface_doc_ok "$lt/docs/platform-image/xkmsd.md"
expect "a scratch copy that keeps the plan path only in prose is reported" \
	failed_naming "section lacks a link to: ../plans/24.md"
finish
