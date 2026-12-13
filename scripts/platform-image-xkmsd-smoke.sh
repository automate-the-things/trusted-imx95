#!/usr/bin/env bash
# Build-and-start smoke test of the xkmsd recipe (docs/SPEC.md, `platform-image`).
# What the static checks of test/platform_image_xkmsd_test.sh cannot show:
#   1. the pinned go-xkms commit the recipe names builds with the recipe's own
#      build script (files/xkmsd-build.sh, the one do_compile runs);
#   2. the daemon starts on the development config (dev/xkmsd-dev.yaml, software
#      key custody, never installed; state and socket paths redirected into a
#      temp dir), reaches its ready state (the local socket is served; the node
#      is sealed until an operator unseals it) and stops cleanly on SIGTERM
#      (exit status 0 and its "Server shutdown complete" log line);
#   3. it refuses the packaged production config (files/xkmsd.yaml), which
#      configures no key custody: no enclave backend exists at the pin;
#   4. it refuses to start when its state directory is read-only.
# It fails, never skips: a source that cannot be fetched, a build that fails or
# a missing tool is a failure. It needs network (the pinned commit and its Go
# modules), git, a C compiler, libusb headers and a Go toolchain that meets the
# go-xkms go.mod (GOTOOLCHAIN=local: it fetches no other), and a non-root user
# (a read-only directory does not stop root).
#
# The checkout and the Go caches live in XKMSD_SMOKE_CACHE (default
# ${TMPDIR:-/tmp}/trusted-imx95-xkmsd-smoke-<uid>), outside the clone, and are
# reused by the next run. XKMSD_SMOKE_REPO overrides the go-xkms URL (the
# recipe's SRC_URI by default); the pin is always the recipe's SRCREV.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
recipe=$root/platform-image/recipes-security/xkmsd/xkmsd_git.bb
build=$root/platform-image/recipes-security/xkmsd/files/xkmsd-build.sh
conf=$root/platform-image/recipes-security/xkmsd/files/xkmsd.yaml
devconf=$root/platform-image/recipes-security/xkmsd/dev/xkmsd-dev.yaml
unit=$root/platform-image/recipes-security/xkmsd/files/xkmsd.service
mountu=$root/platform-image/recipes-security/xkmsd/files/var-lib-xkms.mount

die() { echo "xkmsd-smoke: FAIL: $*" >&2; exit 1; }
ok() { echo "xkmsd-smoke: ok   $*"; }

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

pv=$(val PV) || die "the recipe has no PV"
rev=$(val SRCREV) || die "the recipe has no SRCREV"
[[ $rev =~ ^[0-9a-f]{40}$ ]] || die "the recipe's SRCREV '$rev' is not a full commit"
repo=${XKMSD_SMOKE_REPO:-}
if [ -z "$repo" ]; then
	repo=$(grep -o 'git://github.com/[^;" ]*' "$recipe" | head -n 1) || true
	[ -n "$repo" ] || die "the recipe's SRC_URI names no git:// source"
	repo=https://${repo#git://}
fi
[ "$(id -u)" != 0 ] || die "run as a non-root user: a read-only directory does not stop root"
for tool in git go gcc pkg-config curl od base64; do
	command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed"
done

cache=${XKMSD_SMOKE_CACHE:-${TMPDIR:-/tmp}/trusted-imx95-xkmsd-smoke-$(id -u)}
work=$(mktemp -d)
pid=
cleanup() {
	[ -z "$pid" ] || kill -KILL "$pid" 2>/dev/null || true
	chmod -R u+rwX "$work" 2>/dev/null || true
	rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$cache"
src=$cache/src-$rev

# The cache holds code the build runs, so it is reused only while it is ours and
# private: owned by the invoking user, mode 0700. A cache of another owner is
# not touched (fail); a cache of another mode is emptied and fetched afresh.
read -r cache_uid cache_mode < <(stat -c '%u %a' "$cache") || die "cannot stat the cache directory $cache"
[ "$cache_uid" = "$(id -u)" ] || die "the cache directory $cache is not owned by the invoking user"
if [ "$cache_mode" != 700 ]; then
	echo "xkmsd-smoke: the cache directory $cache is mode $cache_mode, not 0700: emptied" >&2
	chmod -R u+rwX "$cache"
	rm -rf "$cache"
	mkdir -m 0700 "$cache"
fi

# 1. The pinned commit, fetched by its hash. A cached checkout is reused only at
# that commit with nothing modified, added or ignored-but-present in it.
cached_ok() {
	[ -d "$src/.git" ] || return 1
	[ "$(git -C "$src" rev-parse HEAD 2>/dev/null || true)" = "$rev" ] || return 1
	local dirty
	dirty=$(git -C "$src" status --porcelain --ignored 2>&1) || return 1
	[ -z "$dirty" ]
}
if ! cached_ok; then
	chmod -R u+rwX "$src" 2>/dev/null || true
	rm -rf "$src"
	mkdir -p "$src"
	git -C "$src" init -q
	git -C "$src" fetch -q --depth 1 "$repo" "$rev" || die "cannot fetch go-xkms $rev from $repo"
	git -C "$src" checkout -q --detach FETCH_HEAD || die "cannot check out $rev"
	[ "$(git -C "$src" rev-parse HEAD)" = "$rev" ] || die "the fetched commit is not $rev"
fi
ok "go-xkms $rev is checked out"

# 2. The build: the recipe's own script, for this host.
export GOPATH=$cache/gopath GOCACHE=$cache/gocache GOMODCACHE=$cache/gomodcache
bin=$work/xkmsd
sh "$build" "$src" "$bin" "$pv" "$rev" || die "the recipe's build script failed"
[ -x "$bin" ] || die "the build left no xkmsd binary"
ok "the recipe's build script builds ./cmd/xkmsd"
vout=$("$bin" -version 2>&1) || die "xkmsd -version failed"
# The build script stamps main.Version and main.GitCommit with -X, and Go
# ignores an -X symbol the binary does not have, so the fields are read back
# and compared exactly: the version to PV, the commit to the full SRCREV.
# Only the whitespace around a value is trimmed; the whole value is compared,
# so extra text in a field ("0.67.0-alpha (modified)") fails. A missing or
# other value fails (a version line alone is not enough).
got_ver='' got_rev=''
while IFS= read -r vline; do
	vline=${vline#"${vline%%[![:space:]]*}"}
	case $vline in
	Version:*)
		vval=${vline#Version:}
		vval=${vval#"${vval%%[![:space:]]*}"}
		got_ver=${vval%"${vval##*[![:space:]]}"}
		;;
	"Git Commit:"*)
		vval=${vline#"Git Commit:"}
		vval=${vval#"${vval%%[![:space:]]*}"}
		got_rev=${vval%"${vval##*[![:space:]]}"}
		;;
	esac
done <<EOF
$vout
EOF
[ -n "$got_ver" ] || die "xkmsd -version reports no Version field: $vout"
[ "$got_ver" = "$pv" ] || die "xkmsd -version reports Version $got_ver, not $pv: $vout"
[ -n "$got_rev" ] || die "xkmsd -version reports no Git Commit field: $vout"
[ "$got_rev" = "$rev" ] || die "xkmsd -version reports Git Commit $got_rev, not $rev: $vout"
ok "xkmsd -version reports $pv at commit $rev"

# 2b. The unit and the state mount: they load, and the unit refuses to start
# without the state mount. Not a boot of the unit (that needs a built image,
# the image-build row's): systemd-analyze verifies both files and evaluates the
# unit's mount-point assertion against a directory that is no mount point (it
# must fail) and against a mount point (it must pass). Without systemd-analyze,
# or with XKMSD_SMOKE_OFFLINE_UNITS=1, the offline check reads the same lines.
[ -f "$unit" ] || die "the xkmsd unit $unit is missing"
[ -f "$mountu" ] || die "the state mount unit $mountu is missing: nothing mounts /var/lib/xkms"
mp='' rw='' l=''
while IFS= read -r l; do
	case $l in
	AssertPathIsMountPoint=/var/lib/xkms) mp=$l ;;
	AssertPathIsReadWrite=/var/lib/xkms) rw=$l ;;
	esac
done <"$unit"
[ -n "$mp" ] || die "xkmsd.service does not assert that /var/lib/xkms is a mount point: it would start without the state mount"
[ -n "$rw" ] || die "xkmsd.service does not assert that /var/lib/xkms is writable: it would start on a read-only state"
mkdir -p "$work/units" "$work/nomount"
c=$(<"$unit")
printf '%s\n' "${c//\/usr\/bin\/xkmsd/$bin}" >"$work/units/xkmsd.service"
cp "$mountu" "$work/units/var-lib-xkms.mount"
if [ -z "${XKMSD_SMOKE_OFFLINE_UNITS:-}" ] && command -v systemd-analyze >/dev/null 2>&1; then
	systemd-analyze verify "$work/units/xkmsd.service" "$work/units/var-lib-xkms.mount" || die "systemd-analyze verify rejects xkmsd.service or var-lib-xkms.mount"
	ok "systemd-analyze verifies xkmsd.service and var-lib-xkms.mount"
	cond() { systemd-analyze condition "$1" >/dev/null 2>&1; }
	cond "${mp//\/var\/lib\/xkms//}" || die "the mount-point assertion fails on a mount point: the check proves nothing"
	cond "${rw//\/var\/lib\/xkms/$work}" || die "the writable assertion fails on a writable directory: the check proves nothing"
	if cond "${mp//\/var\/lib\/xkms/$work/nomount}"; then die "xkmsd.service starts when /var/lib/xkms is no mount point"; fi
	ok "xkmsd.service refuses to start when /var/lib/xkms is no mount point"
	# AssertPathIsReadWrite tests the mount's read-only flag, not a directory's
	# mode: it is read from the unit above and its positive control run, and a
	# read-only mount needs a real mount, which only the built image has.
else
	echo "xkmsd-smoke: systemd-analyze is not used: the offline unit check" >&2
	has_line() {
		local ln
		while IFS= read -r ln; do [ "$ln" = "$2" ] && return 0; done <"$1"
		return 1
	}
	for l in 'RequiresMountsFor=/var/lib/xkms' 'After=var-lib-xkms.mount' "$mp" "$rw"; do
		has_line "$unit" "$l" || die "xkmsd.service lacks '$l'"
	done
	for l in 'What=/dev/disk/by-label/xkms-state' 'Where=/var/lib/xkms'; do
		has_line "$mountu" "$l" || die "var-lib-xkms.mount lacks '$l'"
	done
	ok "the offline unit check: xkmsd.service asserts the state mount, var-lib-xkms.mount names it"
fi

# The development config (software key custody, never installed in the image: it
# is what lets the real daemon run at all, since it refuses a config with no
# enabled key backend) with its state and socket paths in the temp dir.
c=$(<"$devconf")
c=${c//\/var\/lib\/xkms/$work/state}
c=${c//\/run\/xkms/$work/run}
mkdir -p "$work/state" "$work/run"
printf '%s\n' "$c" >"$work/xkmsd.yaml"

# wait_for FILE REGEX SECONDS: the pattern shows in FILE while the daemon runs.
wait_for() {
	local i
	for ((i = 0; i < $3 * 10; i++)); do
		grep -q -E "$2" "$1" 2>/dev/null && return 0
		kill -0 "$pid" 2>/dev/null || return 1
		sleep 0.1
	done
	return 1
}

# term_stop LOG WANT UNWANTED: SIGTERM to $pid; the stop must take under 30 s,
# exit with status 0, panic nowhere, log WANT and not UNWANTED (fixed strings,
# exact text). A failure is recorded in sigterm_fail, not fatal: steps 3b and 4
# below are security checks of their own and must run and report whatever the
# stop does. The script fails after them (see the end).
sigterm_fail=
term_stop() {
	local i rc=0 why=
	kill -TERM "$pid"
	for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
	if kill -0 "$pid" 2>/dev/null; then
		kill -KILL "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		why="did not stop within 30 s of SIGTERM"
	else
		wait "$pid" || rc=$?
		# A status of 143 is the signal killing the process (nothing shut
		# down); it fails like any other non-zero status.
		if [ "$rc" -ne 0 ]; then
			why="stopped on SIGTERM with status $rc, not 0"
		elif grep -q -E 'panic:|^goroutine ' "$1"; then
			why="panicked on SIGTERM"
		elif ! grep -q -F -- "$2" "$1"; then
			why="stopped on SIGTERM without logging '$2'"
		elif grep -q -F -- "$3" "$1"; then
			why="logged '$3' on SIGTERM"
		fi
	fi
	pid=
	[ -n "$why" ] || return 0
	tail -n 20 "$1" >&2
	echo "xkmsd-smoke: FAIL: $4: xkmsd $why" >&2
	sigterm_fail="${sigterm_fail:+$sigterm_fail; }$4: $why"
	return 1
}
shutdown_line='Server shutdown complete'
# Since go-xkms v0.67.0-alpha a node stopped while still sealed ends its sealed
# wait with this line and status 0; its servers never came up, so there is no
# 'Server shutdown complete'. Before v0.67.0-alpha it logged that line.
sealed_line='Shutdown signal received before the server was up (sealed wait ended); exiting'

# 3. Start on the development config, reach ready (sealed), stop on SIGTERM:
# status 0 and the sealed-wait line, exactly.
"$bin" --config "$work/xkmsd.yaml" >"$work/run.log" 2>&1 &
pid=$!
if ! wait_for "$work/run.log" 'Unix socket server started' 120; then
	tail -n 20 "$work/run.log" >&2
	die "xkmsd did not reach its ready state (the local socket served) on the development config"
fi
[ -S "$work/run/xkms.sock" ] || die "the ready state is logged but $work/run/xkms.sock is no socket"
kill -0 "$pid" 2>/dev/null || die "xkmsd exited after it was ready"
ok "xkmsd reaches its ready state on the development config (socket served, node sealed)"
if term_stop "$work/run.log" "$sealed_line" "$shutdown_line" sealed; then
	ok "a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line"
fi

# 3a. The same stop on an unsealed node: one of its own, initialised with a
# PIN made here (temp dir, mode 0600, never printed, never on a command line:
# init reads it from its environment, the unseal from a file), with the
# client-CA file and REST on a loopback port for the unseal (the local socket
# answers no REST request). It must answer /health 200 (unsealed), then stop on
# SIGTERM with status 0 and 'Server shutdown complete', exactly.
un=$work/un
st=$un/state/storage
rest_port=${XKMSD_SMOKE_REST_PORT:-18643}
mkdir -p "$un/state" "$un/run"
c=$(<"$devconf")
c=${c//\/var\/lib\/xkms/$un/state}
c=${c//\/run\/xkms/$un/run}
nl=$'\n'
un_fail=
for l in '  host: "127.0.0.1"' '  rest: false' '  client_auth: "verify"'; do
	[[ $c == *"$l"* ]] || un_fail="dev/xkmsd-dev.yaml lacks the line '$l'"
done
c=${c/  host: \"127.0.0.1\"/  host: \"127.0.0.1\"${nl}  rest_port: $rest_port}
c=${c/  rest: false/  rest: true}
c=${c/  client_auth: \"verify\"/  client_auth: \"verify\"${nl}  ca_file: \"$st/ca-bundle.pem\"}
printf '%s\n' "$c" >"$un/xkmsd.yaml"
(umask 077 && od -An -tx1 -N16 /dev/urandom | tr -d ' \n' >"$un/pin")
if [ -z "$un_fail" ] && ! XKMS_SO_PIN=$(<"$un/pin") "$bin" init -config "$un/xkmsd.yaml" \
	-hostname 127.0.0.1 -sans 127.0.0.1 -data-dir "$st" >"$un/init.log" 2>&1 </dev/null; then
	tail -n 5 "$un/init.log" >&2
	un_fail="xkmsd init failed"
fi
for l in admin-cert.pem admin-key.pem ca-bundle.pem; do
	[ -n "$un_fail" ] || [ -s "$st/$l" ] || un_fail="xkmsd init wrote no $l"
done
# req PATH OUT [CURL ARGS...]: a request with the admin client certificate,
# the server checked against the node's own TLS files (the bundle once
# unsealed, the self-signed certificate before); prints the status.
req() {
	local f code path=$1 out=$2
	shift 2
	for f in "$st/unified-tls/ca-bundle.pem" "$st/unified-tls/cert.pem"; do
		[ -s "$f" ] || continue
		if code=$(curl -sS --noproxy '*' --max-time 10 --cacert "$f" \
			--cert "$st/admin-cert.pem" --key "$st/admin-key.pem" \
			-o "$out" -w '%{http_code}' "$@" \
			"https://127.0.0.1:$rest_port$path" 2>>"$un/curl.err"); then
			printf '%s' "$code"
			return 0
		fi
	done
	printf '000'
}
if [ -z "$un_fail" ]; then
	"$bin" --config "$un/xkmsd.yaml" >"$un/run.log" 2>&1 </dev/null &
	pid=$!
	if ! wait_for "$un/run.log" "REST server started" 120; then
		tail -n 20 "$un/run.log" >&2
		un_fail="xkmsd did not start REST on 127.0.0.1:$rest_port"
	else
		# Sealed before the unseal: 503, or a status reporting "sealed":
		# true. No answer yet (000) is retried within the same bound.
		unseal_wait=${XKMSD_SMOKE_UNSEAL_WAIT:-60}
		deadline=$((SECONDS + unseal_wait))
		while code=$(req /v1/barrier/status "$un/sealed.body") && [ "$code" = 000 ] && [ "$SECONDS" -lt "$deadline" ]; do
			sleep 1
		done
		if [ "$code" = 200 ] && grep -Eq '"sealed"[[:space:]]*:[[:space:]]*true' "$un/sealed.body"; then
			code=503
		fi
		if [ "$code" != 503 ]; then
			un_fail="/v1/barrier/status answered $code before the unseal, not 503 or \"sealed\": true: the node did not start sealed"
		else
			(umask 077 && printf '{"secret":"%s"}' "$(tr -d '\n' <"$un/pin" | base64 | tr -d '\n')" >"$un/unseal.json")
			code=$(req /v1/barrier/unseal "$un/unseal.body" -H 'Content-Type: application/json' --data "@$un/unseal.json")
			rm -f "$un/unseal.json"
			case $code in 2??) ;; *) un_fail="the unseal answered $code, not 2xx" ;; esac
		fi
		if [ -z "$un_fail" ]; then
			# /health answers 200 as soon as the barrier opens, while the
			# server behind it is still provisioning (a SIGTERM then ends
			# that with status 1): the admin certificate's request to
			# /v1/barrier/status reporting "sealed": false is the server
			# up. A status failure meanwhile is retried until the one
			# deadline.
			deadline=$((SECONDS + unseal_wait))
			while :; do
				h=$(req /health "$un/health.body")
				code=$(req /v1/barrier/status "$un/status.body")
				[ "$h" = 200 ] && [ "$code" = 200 ] &&
					grep -Eq '"sealed"[[:space:]]*:[[:space:]]*false' "$un/status.body" && break
				if [ "$SECONDS" -ge "$deadline" ]; then
					un_fail="the node was not ready ${unseal_wait}s after the unseal (/health $h, /v1/barrier/status $code with the admin certificate; ready is 200, 200 and \"sealed\": false)"
					break
				fi
				sleep 1
			done
		fi
	fi
fi
if [ -n "$un_fail" ]; then
	if [ -n "$pid" ]; then
		kill -KILL "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		pid=
	fi
	sigterm_fail="${sigterm_fail:+$sigterm_fail; }unsealed: $un_fail"
	echo "xkmsd-smoke: FAIL: unsealed: $un_fail" >&2
elif term_stop "$un/run.log" "$shutdown_line" "$sealed_line" unsealed; then
	ok "an unsealed xkmsd stops on SIGTERM with status 0 and '$shutdown_line'"
fi

# 3b. The packaged (production) config configures no key custody, and go-xkms at
# the pin has no enclave backend to configure: the daemon must refuse it, exit
# non-zero and serve nothing, so key operations stay unavailable (fail closed).
mkdir -p "$work/prod/state" "$work/prod/run"
c=$(<"$conf")
c=${c//\/var\/lib\/xkms/$work/prod/state}
c=${c//\/run\/xkms/$work/prod/run}
printf '%s\n' "$c" >"$work/prod/xkmsd.yaml"
"$bin" --config "$work/prod/xkmsd.yaml" >"$work/prod/run.log" 2>&1 &
pid=$!
for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then die "xkmsd keeps running on the production config, which configures no key custody"; fi
rc=0
wait "$pid" || rc=$?
pid=
[ "$rc" -ne 0 ] || die "xkmsd exited 0 on the production config, which configures no key custody"
if grep -q 'Unix socket server started' "$work/prod/run.log" || [ -S "$work/prod/run/xkms.sock" ]; then die "xkmsd served its socket on the production config, which configures no key custody"; fi
ok "xkmsd refuses the production config, which configures no key custody (status $rc)"

# 4. Fails closed on a read-only state directory (development config).
mkdir -p "$work/ro/state" "$work/ro/run"
c=$(<"$devconf")
c=${c//\/var\/lib\/xkms/$work/ro/state}
c=${c//\/run\/xkms/$work/ro/run}
printf '%s\n' "$c" >"$work/ro/xkmsd.yaml"
chmod 0555 "$work/ro/state"
if (: >"$work/ro/state/probe") 2>/dev/null; then die "a 0555 directory is still writable here: the read-only check proves nothing"; fi
"$bin" --config "$work/ro/xkmsd.yaml" >"$work/ro/run.log" 2>&1 &
pid=$!
for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then die "xkmsd keeps running on a read-only state directory"; fi
rc=0
wait "$pid" || rc=$?
pid=
[ "$rc" -ne 0 ] || die "xkmsd exited 0 on a read-only state directory"
if grep -q 'Unix socket server started' "$work/ro/run.log"; then die "xkmsd served its socket on a read-only state directory"; fi
ok "xkmsd refuses to start on a read-only state directory (status $rc)"

# The SIGTERM stops (steps 3 and 3a) were recorded and the refusal checks above ran either
# way; a failed stop fails the run here, after they reported.
[ -z "$sigterm_fail" ] || die "the SIGTERM stop failed ($sigterm_fail); steps 3b and 4 ran and reported above"

echo "xkmsd-smoke: all passed"
