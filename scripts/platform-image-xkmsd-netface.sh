#!/usr/bin/env bash
# Listener posture of the pinned xkmsd, measured on a host (docs/plans/24.md,
# slice S4; requirement R10 of docs/hsm-device-protocol/xkmsd-node.md).
#
# What it proves: the go-xkms commit the xkmsd recipe pins, built with the
# recipe's own build script and started on the development configuration
# (dev/xkmsd-dev.yaml) with the network protocols of MEASURED_PROTOCOLS turned
# on and bound to the loopback address, passes scripts/xkms/burnin/netface.sh
# and scripts/xkms/burnin/tlsposture.sh unchanged: it owns no listener beyond
# its REST and gRPC ports, nothing answers without a valid client certificate,
# plain HTTP gets no 2xx, the TLS posture holds, and after the connection flood
# and the settle the daemon is the same process, answers, and its descriptors
# did not grow past the limit.
#
# What it does not prove: the board. It measures development key custody
# (software keys in files, never installed in the image), on the loopback
# address only, on this host's kernel; board step 7 of
# docs/plans/24.md is the measurement on the ports.
#
# The daemon and both burn-in scripts run in a network, PID and mount
# namespace of their own (unshare, as root of a new user namespace the caller
# owns; no privilege on the host): the listener inventory sees xkmsd's
# sockets and no other service of this host, so an unrelated listener whose
# owner a non-root `ss -p` cannot read (sshd) neither fails nor passes it.
# xkmsd itself runs there with every capability dropped (setpriv). netface.sh
# reads its target over ssh and through `systemctl show`: a directory first
# on PATH holds an `ssh` that runs the command here and a `systemctl` that
# answers the MainPID and ActiveState reads from the started daemon's process.
# After the burn-in the daemon must answer a bounded GET of /health (served
# without a client certificate, sealed or not) over TLS checked against its
# own certificate, with a status of 200 or 503 and a body; an open TCP port
# alone is not an answer.
#
# Then the ui-absent step: a second, scratch node on the same configuration
# plus the client-CA file is initialised, unsealed with its admin client
# certificate, and must answer /health 200, /v1/barrier/status 200 with that
# certificate, and /ui/ with the same 404 status and body as a route that does
# not exist: the noui build tag leaves no console route at all. A node still
# sealed answers 503 everywhere and fails the step.
#
# Phases that need an initialised, unsealed node and an admin client
# certificate run only when the node could be brought there with secrets made
# at run time in the temp dir; otherwise they are printed as SKIP in the
# summary, never as a pass. No secret is a literal in the tree, none is printed
# and none is passed on a command line.
#
# It fails, never skips as a whole: it needs network (the pinned commit and its
# Go modules), git, a Go toolchain, a C compiler, libusb headers, openssl,
# curl and ss, and a non-root user. Not in the offline CI tier. The checkout
# and Go caches are the smoke test's (XKMSD_SMOKE_CACHE, XKMSD_SMOKE_REPO).
#
# Test seams (test/platform_image_xkmsd_netface_test.sh): XKMSD_NETFACE_BIN_DIR
# names a directory holding a built xkmsd (and xkmsctl) and skips the fetch and
# the build; XKMSD_NETFACE_BURNIN names the directory of the burn-in scripts;
# XKMSD_NETFACE_ISOLATE names a command that runs its arguments in place of
# the unshare namespace; XKMSD_NETFACE_ANSWER_TIMEOUT bounds the /health
# request (seconds, default 10); XKMSD_NETFACE_UI_CHECK=skip leaves out the
# ui-absent step (printed as SKIP) and =only runs that step alone
# (test/platform_image_xkmsd_test.sh); XKMSD_NETFACE_UNSEAL_WAIT bounds the
# wait for the unsealed /health (seconds, default 60). `--isolated` is the script's own second
# stage inside the namespace, never a caller's option.
set -eu
set -o pipefail

# The network protocols this script turns on and measures (S6 reads it).
MEASURED_PROTOCOLS="rest grpc"

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
burnin=${XKMSD_NETFACE_BURNIN:-$root/scripts/xkms/burnin}
recipe=$root/platform-image/recipes-security/xkmsd/xkmsd_git.bb
build=$root/platform-image/recipes-security/xkmsd/files/xkmsd-build.sh
devconf=$root/platform-image/recipes-security/xkmsd/dev/xkmsd-dev.yaml
bindir=

die() { echo "xkmsd-netface: FAIL: $*" >&2; exit 1; }
ok() { echo "xkmsd-netface: ok   $*"; }

inner=
pid=
if [ "${1:-}" = --isolated ]; then
	inner=1
	work=${XKMSD_NETFACE_WORK:-}
	[ -d "$work" ] || die "--isolated needs the outer run's XKMSD_NETFACE_WORK"
else
	work=$(mktemp -d)
fi
cleanup() {
	if [ -n "$pid" ]; then
		kill -KILL "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	fi
	# The namespace stage leaves the temp dir to the outer run.
	[ -z "$inner" ] || return 0
	chmod -R u+rwX "$work" 2>/dev/null || true
	rm -rf "$work"
}
trap cleanup EXIT

# val NAME: the value of the recipe's first `NAME = "value"` line.
val() {
	local l v
	while IFS= read -r l; do
		case $l in "$1 = \""*'"')
			v=${l#"$1 = \""}
			printf '%s' "${v%\"}"
			return 0
			;;
		esac
	done <"$recipe"
	return 1
}

# fetch_build: the pinned commit in the smoke test's cache, built with the
# recipe's build script (xkmsd) and go build (xkmsctl, the client of the same
# checkout), both into $bindir. The same fetch and cache rules as
# scripts/platform-image-xkmsd-smoke.sh: reused only while the cache is ours,
# mode 0700, and the checkout is at the pin with nothing modified.
fetch_build() {
	if [ -n "${XKMSD_NETFACE_BIN_DIR:-}" ]; then
		bindir=$XKMSD_NETFACE_BIN_DIR
		[ -x "$bindir/xkmsd" ] || die "XKMSD_NETFACE_BIN_DIR holds no xkmsd"
		return 0
	fi
	local pv rev repo cache src cache_uid cache_mode dirty tool
	pv=$(val PV) || die "the recipe has no PV"
	rev=$(val SRCREV) || die "the recipe has no SRCREV"
	[[ $rev =~ ^[0-9a-f]{40}$ ]] || die "the recipe's SRCREV '$rev' is not a full commit"
	repo=${XKMSD_SMOKE_REPO:-}
	if [ -z "$repo" ]; then
		repo=$(grep -o 'git://github.com/[^;" ]*' "$recipe" | head -n 1) || true
		[ -n "$repo" ] || die "the recipe's SRC_URI names no git:// source"
		repo=https://${repo#git://}
	fi
	[ "$(id -u)" != 0 ] || die "run as a non-root user"
	for tool in git go gcc pkg-config; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed"
	done
	cache=${XKMSD_SMOKE_CACHE:-${TMPDIR:-/tmp}/trusted-imx95-xkmsd-smoke-$(id -u)}
	mkdir -p "$cache"
	read -r cache_uid cache_mode < <(stat -c '%u %a' "$cache") || die "cannot stat the cache directory $cache"
	[ "$cache_uid" = "$(id -u)" ] || die "the cache directory $cache is not owned by the invoking user"
	if [ "$cache_mode" != 700 ]; then
		echo "xkmsd-netface: the cache directory $cache is mode $cache_mode, not 0700: emptied" >&2
		chmod -R u+rwX "$cache"
		rm -rf "$cache"
		mkdir -m 0700 "$cache"
	fi
	src=$cache/src-$rev
	dirty=x
	if [ -d "$src/.git" ] && [ "$(git -C "$src" rev-parse HEAD 2>/dev/null || true)" = "$rev" ]; then
		dirty=$(git -C "$src" status --porcelain --ignored 2>&1) || dirty=x
	fi
	if [ -n "$dirty" ]; then
		chmod -R u+rwX "$src" 2>/dev/null || true
		rm -rf "$src"
		mkdir -p "$src"
		git -C "$src" init -q
		git -C "$src" fetch -q --depth 1 "$repo" "$rev" || die "cannot fetch go-xkms $rev from $repo"
		git -C "$src" checkout -q --detach FETCH_HEAD || die "cannot check out $rev"
		[ "$(git -C "$src" rev-parse HEAD)" = "$rev" ] || die "the fetched commit is not $rev"
	fi
	ok "go-xkms $rev is checked out"
	export GOPATH=$cache/gopath GOCACHE=$cache/gocache GOMODCACHE=$cache/gomodcache
	bindir=$work/bin
	mkdir -p "$bindir"
	sh "$build" "$src" "$bindir/xkmsd" "$pv" "$rev" || die "the recipe's build script failed"
	[ -x "$bindir/xkmsd" ] || die "the build left no xkmsd binary"
	(cd "$src" && GOTOOLCHAIN=local go build -trimpath -o "$bindir/xkmsctl" ./cmd/xkmsctl) ||
		die "go build ./cmd/xkmsctl failed"
	ok "xkmsd and xkmsctl $pv built from $rev"
}
# wait_for FILE TEXT SECONDS: TEXT shows in FILE while the daemon runs.
wait_for() {
	local i
	for ((i = 0; i < $3 * 10; i++)); do
		# The log may not exist yet: a failed $(<file) would end the script
		# under set -e before the daemon has run.
		[ -f "$1" ] && [[ $(<"$1") == *"$2"* ]] && return 0
		kill -0 "$pid" 2>/dev/null || return 1
		sleep 0.1
	done
	return 1
}

# start_daemon: dev/xkmsd-dev.yaml with every protocol of MEASURED_PROTOCOLS
# on, the listeners on the loopback address and their ports set, state and
# socket in the temp dir; the daemon started there and its listeners up.
write_config() {
	local dir=$1 c p nl=$'\n'
	c=$(<"$devconf")
	[[ $c == *'  host: "127.0.0.1"'* ]] || die "dev/xkmsd-dev.yaml no longer binds the loopback address"
	c=${c/  host: \"127.0.0.1\"/  host: \"127.0.0.1\"${nl}  rest_port: $rest_port${nl}  grpc_port: $grpc_port}
	for p in $MEASURED_PROTOCOLS; do
		[[ $c == *"  $p: false"* ]] || die "dev/xkmsd-dev.yaml has no '$p: false' protocol line to turn on"
		c=${c/  $p: false/  $p: true}
	done
	c=${c//\/var\/lib\/xkms/$dir/state}
	c=${c//\/run\/xkms/$dir/run}
	mkdir -p "$dir/state" "$dir/run"
	printf '%s\n' "$c" >"$dir/xkmsd.yaml"
}

# launch DIR: xkmsd on DIR/xkmsd.yaml in the background, its log in
# DIR/run.log; returns 1 once it has not logged a listener within the bound.
launch() {
	local dir=$1 p
	: >"$dir/run.log"
	# Root of the namespace's own user namespace only (the caller outside):
	# xkmsd starts with no capability at all.
	local drop=()
	[ "$(id -u)" != 0 ] || drop=(setpriv --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs)
	${drop[@]+"${drop[@]}"} "$bindir/xkmsd" --config "$dir/xkmsd.yaml" >"$dir/run.log" 2>&1 </dev/null &
	pid=$!
	echo "$pid" >"$dir/mainpid"
	for p in "REST server started addr=127.0.0.1:$rest_port" "gRPC server started addr=127.0.0.1:$grpc_port" 'Unix socket server started'; do
		if ! wait_for "$dir/run.log" "$p" 120; then
			tail -n 20 "$dir/run.log" >&2
			echo "xkmsd-netface: xkmsd did not log '$p' on the loopback configuration" >&2
			return 1
		fi
	done
}

start_daemon() {
	write_config "$work"
	launch "$work" || die "xkmsd did not start on the loopback configuration"
	ca=$work/state/storage/unified-tls/cert.pem
	[ -s "$ca" ] || die "xkmsd started but wrote no server certificate at $ca"
	ok "xkmsd listens on 127.0.0.1 ($MEASURED_PROTOCOLS: REST $rest_port, gRPC $grpc_port)"
}

# The stand-ins netface.sh reads its target through: `ssh <opts> <target> CMD`
# runs CMD here; `systemctl show -p MainPID|ActiveState --value xkmsd` and
# `systemctl is-active` answer from the started daemon's process.
shims() {
	mkdir -p "$work/shim"
	cat >"$work/shim/ssh" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	case $1 in -o) shift 2 ;; -*) shift ;; *) break ;; esac
done
shift
exec sh -c "$*"
EOF
	cat >"$work/shim/systemctl" <<EOF
#!/usr/bin/env bash
p=\$(cat '$work/mainpid' 2>/dev/null) || p=0
kill -0 "\$p" 2>/dev/null || p=0
case "\$*" in
"show -p MainPID --value xkmsd") echo "\$p" ;;
"show -p ActiveState --value xkmsd") if [ "\$p" != 0 ]; then echo active; else echo inactive; fi ;;
"is-active --quiet xkmsd") [ "\$p" != 0 ] ;;
*) echo "systemctl stand-in: '\$*' is not a read this run answers" >&2; exit 1 ;;
esac
EOF
	chmod 0755 "$work/shim/ssh" "$work/shim/systemctl"
}

# bring_up: an initialised, unsealed node and an admin client certificate,
# with secrets made at run time. At the pin the passphrase barrier needs an
# operator to initialise and unseal the node ("seal strategy requires operator
# unseal"), so no credential is available and the phases that need one SKIP.
bring_up() {
	return 1
}

# answers: the daemon serves a request, not only a TCP connect. A GET of
# /health (the dev configuration's health path, answered without a client
# certificate and in the sealed state) over TLS checked against the daemon's
# certificate, bounded by XKMSD_NETFACE_ANSWER_TIMEOUT; 200, or 503 for a
# health check that reports the sealed node, with a body.
answers() {
	local code
	rm -f "$work/health.body"
	code=$(curl -sS --noproxy '*' --max-time "${XKMSD_NETFACE_ANSWER_TIMEOUT:-10}" --cacert "$ca" \
		-o "$work/health.body" -w '%{http_code}' "https://127.0.0.1:$rest_port/health" 2>"$work/health.err") || {
		echo "xkmsd-netface: GET /health got no TLS-verified answer: $(tail -n 1 "$work/health.err")" >&2
		return 1
	}
	case $code in 200 | 503) ;; *)
		echo "xkmsd-netface: GET /health answered $code, not 200 or 503" >&2
		return 1
		;;
	esac
	[ -s "$work/health.body" ] || {
		echo "xkmsd-netface: GET /health answered $code with no body" >&2
		return 1
	}
	ok "xkmsd answers GET /health ($code) after the burn-in"
}

# isolate CMD...: CMD in a network, PID and mount namespace of its own, as
# root of a new user namespace the caller owns, with the loopback link up.
# Every process in it dies with it.
isolate() {
	if [ -n "${XKMSD_NETFACE_ISOLATE:-}" ]; then
		"$XKMSD_NETFACE_ISOLATE" "$@"
		return
	fi
	local tool
	for tool in unshare setpriv ip ss curl; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed"
	done
	unshare --user --map-root-user --net --pid --fork --kill-child --mount-proc \
		sh -c 'ip link set lo up && exec "$@"' xkmsd-netns "$@"
}

# probe: the two burn-in scripts, unchanged, against the loopback listeners.
probe() {
	local phases=inventory,rest,grpc,flood rc_nf=0 rc_tp=0
	shims
	if ! bring_up; then
		phases=inventory,rest,grpc
		skipped="flood (needs an initialised, unsealed node and an admin client certificate)"
	fi
	mkdir -p "$work/nf" "$work/tp"
	# The server URL names 127.0.0.1, the address the daemon binds and its
	# certificate's SAN, so --addr is the --server host and netface dials it
	# directly with the certificate checked. "localhost" would send the gRPC
	# calls through netface's CONNECT relay, which Go skips for a local name
	# (HTTPS_PROXY is ignored), so they never reached the daemon.
	local server="https://127.0.0.1:$rest_port"
	PATH="$work/shim:$PATH" XKMS_CTL="$bindir/xkmsctl" XKMS_CTL_ARGS="--transport rest --tls-ca $ca" \
		bash "$burnin/netface.sh" --server "$server" --addr 127.0.0.1 \
		--rest-port "$rest_port" --grpc-port "$grpc_port" --tls-ca "$ca" --work "$work/nf" \
		--phases "$phases" localhost </dev/null || rc_nf=$?
	XKMS_CTL="$bindir/xkmsctl" XKMS_CTL_ARGS="--transport rest --tls-ca $ca" \
		bash "$burnin/tlsposture.sh" --server "$server" --addr 127.0.0.1 \
		--rest-port "$rest_port" --grpc-port "$grpc_port" --tls-ca "$ca" --work "$work/tp" </dev/null || rc_tp=$?
	[ "$rc_nf" -eq 0 ] || failed="$failed netface.sh(exit $rc_nf)"
	[ "$rc_tp" -eq 0 ] || failed="$failed tlsposture.sh(exit $rc_tp)"
	# The daemon must be the process started here and still answer.
	if ! kill -0 "$pid" 2>/dev/null; then
		failed="$failed daemon-gone"
	elif [ "${XKMSD_NETFACE_ANSWER_CHECK:-health}" != pid ] && ! answers; then
		failed="$failed daemon-not-answering"
	fi
}

# stop_daemon: SIGTERM, then SIGKILL after 30 s; reaps it.
stop_daemon() {
	local i
	[ -n "$pid" ] || return 0
	kill -TERM "$pid" 2>/dev/null || true
	for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
	kill -KILL "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	pid=
}

# ui_req DIR PATH OUT [CURL ARGS...]: a request for PATH on the scratch node
# with the admin client certificate (a GET unless the arguments say
# otherwise), the body in OUT; prints the status, 000 for no answer. The server certificate is
# checked against the node's own TLS files (the bundle once unsealed, the
# self-signed certificate before), never skipped.
ui_req() {
	local dir=$1 path=$2 out=$3 f code
	shift 3
	for f in "$dir/state/storage/unified-tls/ca-bundle.pem" "$dir/state/storage/unified-tls/cert.pem"; do
		[ -s "$f" ] || continue
		if code=$(curl -sS --noproxy '*' --max-time 10 --cacert "$f" \
			--cert "$dir/state/storage/admin-cert.pem" --key "$dir/state/storage/admin-key.pem" \
			-o "$out" -w '%{http_code}' "$@" "https://127.0.0.1:$rest_port$path" 2>>"$dir/curl.err"); then
			printf '%s' "$code"
			return 0
		fi
	done
	printf '000'
}

# ui_absent: the image's xkmsd is built with the noui tag, so the web console
# must be absent as a route, not only behind authentication. A scratch node is
# initialised (secrets made here, in the temp dir), given the client-CA file
# and unsealed; then /health must answer 200, /v1/barrier/status 200 with the
# admin client certificate, and /ui/ the same 404 status and body as a route
# that does not exist. A sealed node answers 503 everywhere and fails it.
ui_absent() {
	local d=$work/ui c nl=$'\n' code i
	case ${XKMSD_NETFACE_UI_CHECK:-run} in
	skip)
		skipped="${skipped:+$skipped; }ui-absent (XKMSD_NETFACE_UI_CHECK=skip)"
		return 0
		;;
	esac
	rm -rf "$d"
	mkdir -p "$d"
	write_config "$d"
	c=$(<"$d/xkmsd.yaml")
	[[ $c == *'  client_auth: "verify"'* ]] || {
		failed="$failed ui-absent(dev/xkmsd-dev.yaml has no client_auth \"verify\" line)"
		return 0
	}
	c=${c/  client_auth: \"verify\"/  client_auth: \"verify\"${nl}  ca_file: \"$d/state/storage/ca-bundle.pem\"}
	printf '%s\n' "$c" >"$d/xkmsd.yaml"
	(umask 077 && od -An -tx1 -N16 /dev/urandom | tr -d ' \n' >"$d/pin")
	if ! XKMS_SO_PIN=$(<"$d/pin") "$bindir/xkmsd" init -config "$d/xkmsd.yaml" \
		-hostname 127.0.0.1 -sans 127.0.0.1 -data-dir "$d/state/storage" >"$d/init.log" 2>&1 </dev/null; then
		tail -n 5 "$d/init.log" >&2
		failed="$failed ui-absent(init)"
		return 0
	fi
	for c in admin-cert.pem admin-key.pem ca-bundle.pem; do
		[ -s "$d/state/storage/$c" ] || {
			failed="$failed ui-absent(init wrote no $c)"
			return 0
		}
	done
	launch "$d" || {
		failed="$failed ui-absent(start)"
		stop_daemon
		return 0
	}
	(umask 077 && printf '{"secret":"%s"}' "$(tr -d '\n' <"$d/pin" | base64 | tr -d '\n')" >"$d/unseal.json")
	code=$(ui_req "$d" /v1/barrier/unseal "$d/unseal.body" -H 'Content-Type: application/json' --data "@$d/unseal.json")
	rm -f "$d/unseal.json"
	case $code in 200 | 204) ;; *) echo "xkmsd-netface: the unseal answered $code" >&2 ;; esac
	for ((i = 0; i < ${XKMSD_NETFACE_UNSEAL_WAIT:-60}; i++)); do
		code=$(ui_req "$d" /health "$d/health.body")
		[ "$code" != 200 ] || break
		sleep 1
	done
	if [ "$code" != 200 ]; then
		failed="$failed ui-absent(/health $code, not 200: the node is not unsealed)"
	elif code=$(ui_req "$d" /v1/barrier/status "$d/status.body") && [ "$code" != 200 ]; then
		failed="$failed ui-absent(/v1/barrier/status $code with the admin certificate, not 200)"
	else
		local ui none
		ui=$(ui_req "$d" /ui/ "$d/ui.body")
		none=$(ui_req "$d" "/xkmsd-netface-no-such-route-$(od -An -tx1 -N4 /dev/urandom | tr -d ' \n')" "$d/none.body")
		if [ "$none" != 404 ]; then
			failed="$failed ui-absent(an unknown route answered $none, not 404)"
		elif [ "$ui" != 404 ]; then
			failed="$failed ui-absent(/ui/ answered $ui, not 404: the console is served)"
		elif ! cmp -s "$d/ui.body" "$d/none.body"; then
			failed="$failed ui-absent(/ui/ answered 404 with a body other than an unknown route's)"
		else
			ok "an unsealed node with an admin client certificate gets /ui/ as an unknown route (404)"
		fi
	fi
	stop_daemon
}

rest_port=${XKMSD_NETFACE_REST_PORT:-18443}
grpc_port=${XKMSD_NETFACE_GRPC_PORT:-19443}
ca=
failed=
skipped=
if [ -n "$inner" ]; then
	bindir=${XKMSD_NETFACE_BIN_DIR:-}
	[ -x "$bindir/xkmsd" ] || die "--isolated needs the outer run's xkmsd"
	if [ "${XKMSD_NETFACE_UI_CHECK:-run}" != only ]; then
		start_daemon
		probe
		stop_daemon
	fi
	ui_absent
	printf '%s\n' "$failed" >"$work/failed"
	printf '%s\n' "$skipped" >"$work/skipped"
	exit 0
fi
fetch_build
rc=0
XKMSD_NETFACE_WORK=$work XKMSD_NETFACE_BIN_DIR=$bindir \
	XKMSD_NETFACE_REST_PORT=$rest_port XKMSD_NETFACE_GRPC_PORT=$grpc_port \
	isolate bash "${BASH_SOURCE[0]}" --isolated </dev/null || rc=$?
[ "$rc" -eq 0 ] && [ -f "$work/failed" ] && [ -f "$work/skipped" ] ||
	die "the run in the isolated namespace did not finish (exit $rc)"
failed=$(<"$work/failed")
skipped=$(<"$work/skipped")
echo "xkmsd-netface: SUMMARY"
[ -z "$skipped" ] || echo "xkmsd-netface: SKIP $skipped"
if [ -n "$failed" ]; then
	echo "xkmsd-netface: FAIL:$failed" >&2
	exit 1
fi
case ${XKMSD_NETFACE_UI_CHECK:-run} in
only) echo "xkmsd-netface: PASS ui-absent: an unsealed node gets /ui/ as an unknown route" ;;
skip) echo "xkmsd-netface: PASS netface.sh, tlsposture.sh; the daemon answers after them" ;;
*) echo "xkmsd-netface: PASS netface.sh, tlsposture.sh; the daemon answers after them; an unsealed node gets /ui/ as an unknown route" ;;
esac
