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
#
# The node is initialised and unsealed before anything is measured, with
# secrets made at run time in the temp dir (none is a literal in the tree,
# none is printed, none is on a command line): the configuration above with
# its shipped client-CA file (the board CA init writes), started the debug
# image's way from an empty state directory (dev/50-xkmsd-dev.conf: its
# provisioning step runs `xkmsd init`, then xkmsd); it must answer as sealed (503) over its bootstrap certificate
# before the unseal, accept the unseal with a 2xx, and within one hard
# deadline answer /health 200 and /v1/barrier/status 200 with the admin
# client certificate, reporting "sealed": false, over a certificate its
# server CA bundle (unified-tls/ca-bundle.pem, written at the unseal) issued.
# A step short of that fails the run; nothing is skipped.
#
# Then, on that node: the ui-absent step, /ui/ with the admin client
# certificate must answer the same 404 status and body as a route that does
# not exist (the noui build tag leaves no console route at all); and the
# burn-in with every phase (inventory, rest, grpc, flood), xkmsctl given the
# admin client certificate. After the burn-in the daemon must answer a
# bounded GET of /health (served without a client certificate) over TLS
# checked against its server CA bundle, with a status of 200 or 503 and a
# body; an open TCP port alone is not an answer.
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
# request (seconds, default 10); XKMSD_NETFACE_UNSEAL_WAIT bounds the wait for
# the node to answer as sealed and, after the unseal, the readiness deadline
# (seconds, default 60). `--isolated` is the script's own second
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

# write_config DIR: dev/xkmsd-dev.yaml with every protocol of
# MEASURED_PROTOCOLS on, the listeners on the loopback address and their ports
# set, state and socket under DIR, written to DIR/xkmsd.yaml.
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

# Root of the namespace's own user namespace only (the caller outside): the
# provisioning step and xkmsd run with no capability at all.
drop=()
[ "$(id -u)" != 0 ] || drop=(setpriv --bounding-set=-all --inh-caps=-all --ambient-caps=-all --no-new-privs)
# The debug image's startup path: its drop-in (dev/50-xkmsd-dev.conf) resets
# xkmsd.service's ExecStart to the development config and adds the
# provisioning step (dev/xkmsd-dev-provision.sh) as ExecStartPre, which runs
# `xkmsd init` on an empty state only. The measured node is started that way:
# the profile's client-CA file (tls.ca_file) is the board CA init writes, and
# the daemon refuses to start without it.
dropin=$root/platform-image/recipes-security/xkmsd/dev/50-xkmsd-dev.conf
provision=$root/platform-image/recipes-security/xkmsd/dev/xkmsd-dev-provision.sh
# unit_cmd DIR LINE: the command of one Exec line of the drop-in, in ucmd, its
# image paths mapped to the node of DIR (config DIR/xkmsd.yaml, state
# DIR/state). A prefix, quoting, an expansion, a glob or an image path with
# no mapping fails: the drop-in runs nothing this check does not run.
unit_cmd() {
	local w
	local -a words
	ucmd=()
	case $2 in
	[-+!@:]*)
		why="dev/50-xkmsd-dev.conf: '$2' has an Exec prefix this check does not run"
		return 1
		;;
	*'"'* | *"'"* | *\\* | *'%'* | *'$'* | *'*'* | *'?'* | *'['*)
		why="dev/50-xkmsd-dev.conf: '$2' quotes, escapes, expands or globs: not a command this check maps"
		return 1
		;;
	esac
	read -r -a words <<<"$2"
	for w in "${words[@]}"; do
		case $w in
		/usr/libexec/xkmsd-dev-provision)
			[ "${#ucmd[@]}" -eq 0 ] || {
				why="dev/50-xkmsd-dev.conf: '$2' passes the provisioning step as an argument"
				return 1
			}
			ucmd=(sh "$provision")
			;;
		/usr/bin/xkmsd) ucmd+=("$bindir/xkmsd") ;;
		/etc/xkms/xkmsd-dev.yaml) ucmd+=("$1/xkmsd.yaml") ;;
		/var/lib/xkms) ucmd+=("$1/state") ;;
		/*)
			why="dev/50-xkmsd-dev.conf: '$w' is an image path this check does not map"
			return 1
			;;
		*) ucmd+=("$w") ;;
		esac
	done
}
# unit_pre DIR: reads the drop-in as systemd does for xkmsd.service (the
# unit's own ExecStart reset, one ExecStart, ExecStartPre lines in order; any
# other setting fails), runs each ExecStartPre for the node of DIR with the
# unit's UMask=0077 and no capability, its output in DIR/provision.log, and
# sets main_cmd to the ExecStart. Called directly, not in $(...): main_cmd
# and why are globals. On failure sets why and returns 1.
main_cmd=()
unit_pre() {
	local l key val n=0 sect='' reset='' start=''
	local -a pre=()
	why=
	[ -f "$dropin" ] || {
		why="the development drop-in dev/50-xkmsd-dev.conf is missing"
		return 1
	}
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		case $l in
		'' | '#'* | ';'*) continue ;;
		'['*)
			sect=$l
			continue
			;;
		esac
		key=${l%%=*}
		val=${l#*=}
		if [ "$sect" != '[Service]' ] || [ "$key" = "$l" ]; then
			why="dev/50-xkmsd-dev.conf line $n: '$l' is not a [Service] setting"
			return 1
		fi
		case $key in
		ExecStart)
			if [ -z "$val" ]; then
				reset=1 start=''
			elif [ -z "$reset" ] || [ -n "$start" ]; then
				why="dev/50-xkmsd-dev.conf line $n: a second ExecStart (one is left without a reset)"
				return 1
			else
				start=$val
			fi
			;;
		ExecStartPre)
			if [ -z "$val" ]; then pre=(); else pre+=("$val"); fi
			;;
		*)
			why="dev/50-xkmsd-dev.conf line $n: $key= is not a setting this check runs"
			return 1
			;;
		esac
	done <"$dropin"
	[ -n "$start" ] || {
		why="dev/50-xkmsd-dev.conf sets no ExecStart"
		return 1
	}
	for l in ${pre[@]+"${pre[@]}"}; do
		unit_cmd "$1" "$l" || return 1
		if ! (umask 077 && exec ${drop[@]+"${drop[@]}"} "${ucmd[@]}") >>"$1/provision.log" 2>&1 </dev/null; then
			tail -n 5 "$1/provision.log" >&2
			why="the provisioning step (ExecStartPre=$l) failed"
			return 1
		fi
	done
	unit_cmd "$1" "$start" || return 1
	main_cmd=("${ucmd[@]}")
}

# launch DIR: main_cmd (unit_pre DIR) in the background, its log in
# DIR/run.log; returns 1 once it has not logged a listener within the bound.
launch() {
	local dir=$1 p
	: >"$dir/run.log"
	${drop[@]+"${drop[@]}"} "${main_cmd[@]}" >"$dir/run.log" 2>&1 </dev/null &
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

# tls_curl CA [CURL ARGS...]: curl that trusts CA and nothing else. -q (first)
# skips every .curlrc, whose "insecure" would accept any server; --capath is
# an empty directory and the CA variables name CA, so no system or user store
# adds a root (the pattern of scripts/xkms/burnin/netface.sh).
tls_curl() {
	local ca=$1
	shift
	mkdir -p "$work/no-capath"
	SSL_CERT_FILE=$ca SSL_CERT_DIR=$work/no-capath CURL_CA_BUNDLE=$ca \
		curl -q -sS --noproxy '*' --cacert "$ca" --capath "$work/no-capath" "$@"
}

# node_req CERT SECONDS PATH OUT [CURL ARGS...]: a request for PATH on the
# node with the admin client certificate (a GET unless the arguments say
# otherwise), at most SECONDS long, the body in OUT; prints the status, 000
# for no answer. The server certificate is checked against one file only,
# never skipped: CERT bootstrap is the certificate init wrote, which the
# sealed node serves; CERT bundle is the server CA bundle the node writes at
# its first unseal, and the only one checked after it (no fall-back to the
# bootstrap certificate). curl's exit status goes to $work/req.rc (none: the
# file was missing, no request was made).
node_req() {
	local st=$work/state/storage code f rc=0 t=$2 path=$3 out=$4
	f=$st/unified-tls/cert.pem
	[ "$1" = bootstrap ] || f=$st/unified-tls/ca-bundle.pem
	shift 4
	if [ ! -s "$f" ]; then
		rc=none
	else
		code=$(tls_curl "$f" --max-time "$t" \
			--cert "$st/admin-cert.pem" --key "$st/admin-key.pem" \
			-o "$out" -w '%{http_code}' "$@" "https://127.0.0.1:$rest_port$path" 2>>"$work/curl.err") || rc=$?
	fi
	printf '%s\n' "$rc" >"$work/req.rc"
	if [ "$rc" = 0 ]; then
		printf '%s' "$code"
	else
		printf '000'
	fi
}

# last_tls: why the last request failed, from its curl exit status.
last_tls() {
	case $(<"$work/req.rc") in
	0) printf 'answered' ;;
	none) printf 'not made: no server CA bundle' ;;
	28) printf 'no answer before the deadline (curl exit 28)' ;;
	*) printf 'no answer (curl exit %s)' "$(<"$work/req.rc")" ;;
	esac
}

# sealed_is FILE true|false: FILE is one JSON object, no key in it twice,
# whose top-level "sealed" is that JSON boolean. Otherwise prints why and
# fails: a truncated body, a nested or string "sealed", NaN or Infinity
# anywhere, or text that is not JSON is no barrier status.
sealed_is() {
	python3 -I - "$1" "$2" <<'PY'
import json
import sys


def pairs(kv):
    d = {}
    for k, v in kv:
        if k in d:
            raise ValueError("the key %s twice" % json.dumps(k))
        d[k] = v
    return d


def constant(name):
    raise ValueError("%s is not a JSON number" % name)


path, want = sys.argv[1], sys.argv[2] == "true"
try:
    with open(path, "rb") as f:
        raw = f.read()
except OSError:
    print("no body")
    sys.exit(1)
try:
    o = json.loads(raw.decode("utf-8"), object_pairs_hook=pairs, parse_constant=constant)
except ValueError as e:
    print("not JSON: %s" % e)
    sys.exit(1)
if not isinstance(o, dict):
    print("not a JSON object")
    sys.exit(1)
if "sealed" not in o:
    print('no top-level "sealed"')
    sys.exit(1)
if o["sealed"] is not want:
    print('top-level "sealed" is %s, not %s' % (json.dumps(o["sealed"])[:40], json.dumps(want)))
    sys.exit(1)
PY
}

# left: the whole seconds before $deadline; fails once it has passed. Each
# request gets them as its --max-time, so none runs past the deadline.
left() {
	local n=$((deadline - SECONDS))
	[ "$n" -gt 0 ] || return 1
	printf '%s' "$n"
}

# up_fail WHY: bring_up stopped short of a ready node.
up_fail() {
	failed="$failed bring-up($1)"
}

# bring_up: the node the burn-in measures, initialised and unsealed with
# secrets made here in the temp dir. Shown sealed first (503, or a status
# reporting "sealed": true; no answer yet is retried within
# XKMSD_NETFACE_UNSEAL_WAIT), the unseal must answer 2xx, then within one
# hard deadline of XKMSD_NETFACE_UNSEAL_WAIT seconds /health must answer 200 and
# /v1/barrier/status 200 with the admin client certificate, reporting
# "sealed": false; a status failure meanwhile is retried. Sets ca, admin_cert
# and admin_key; any step short of that is recorded in `failed`, returns 1.
bring_up() {
	local st=$work/state/storage c l code h f t sb ready deadline wait=${XKMSD_NETFACE_UNSEAL_WAIT:-60}
	# The shipped client-CA setting, unchanged: the path rewrite of
	# write_config maps it to the board CA init writes into this node.
	c=$(<"$devconf")
	for l in '  client_auth: "verify"' '  ca_file: "/var/lib/xkms/storage/ca-bundle.pem"'; do
		[[ $c == *"$l"* ]] || {
			up_fail "dev/xkmsd-dev.yaml lacks the line '$l'"
			return 1
		}
	done
	write_config "$work"
	unit_pre "$work" || {
		up_fail "$why"
		return 1
	}
	launch "$work" || {
		up_fail "xkmsd did not start on the loopback configuration"
		return 1
	}
	ok "xkmsd listens on 127.0.0.1 ($MEASURED_PROTOCOLS: REST $rest_port, gRPC $grpc_port)"
	deadline=$((SECONDS + wait))
	code=000
	while t=$(left); do
		code=$(node_req bootstrap "$t" /v1/barrier/status "$work/sealed.body")
		[ "$code" = 000 ] || break
		sleep 1
	done
	case $code in
	503) ;;
	200) sb=$(sealed_is "$work/sealed.body" true) || {
		up_fail "/v1/barrier/status answered 200 before the unseal without \"sealed\": true ($sb): the node did not start sealed"
		return 1
	} ;;
	*)
		up_fail "/v1/barrier/status answered $code before the unseal, not 503: the node did not start sealed"
		return 1
		;;
	esac
	(umask 077 && printf '{"secret":"%s"}' "$(tr -d '\n' <"$work/state/dev-so-pin" | base64 | tr -d '\n')" >"$work/unseal.json")
	code=$(node_req bootstrap 10 /v1/barrier/unseal "$work/unseal.body" -H 'Content-Type: application/json' --data "@$work/unseal.json")
	rm -f "$work/unseal.json"
	case $code in 2??) ;; *)
		up_fail "the unseal answered $code, not 2xx"
		return 1
		;;
	esac
	# The deadline is hard: no request starts after it, none runs past it
	# (each gets the seconds left as its --max-time) and an answer that
	# comes after it does not count. At the deadline the result is the last
	# request's, verified against the server CA bundle; nothing is asked
	# again.
	deadline=$((SECONDS + wait))
	h=000 code=000
	printf 'none\n' >"$work/req.rc"
	while :; do
		if t=$(left); then h=$(node_req bundle "$t" /health "$work/health.body"); fi
		if t=$(left); then code=$(node_req bundle "$t" /v1/barrier/status "$work/status.body"); fi
		ready=0 sb=
		if [ "$code" = 200 ] && sb=$(sealed_is "$work/status.body" false); then
			ready=1
		fi
		if [ "$SECONDS" -lt "$deadline" ] && [ "$h" = 200 ] && [ "$ready" = 1 ]; then
			break
		fi
		if [ "$SECONDS" -ge "$deadline" ]; then
			if [ ! -s "$st/unified-tls/ca-bundle.pem" ]; then
				up_fail "the node wrote no server CA bundle (unified-tls/ca-bundle.pem) in the ${wait}s after the unseal"
			elif [ "$(<"$work/req.rc")" = 60 ]; then
				up_fail "the node's server certificate did not verify against its server CA bundle (unified-tls/ca-bundle.pem) on the last request before the deadline, ${wait}s after the unseal"
			else
				up_fail "not ready ${wait}s after the unseal: /health $h, /v1/barrier/status $code with the admin certificate; ready is 200, 200 and \"sealed\": false; the last request: $(last_tls)${sb:+; the status body: $sb}"
			fi
			return 1
		fi
		sleep 1
	done
	# From here on the server is checked against the bundle alone.
	ca=$st/unified-tls/ca-bundle.pem
	admin_cert=$st/admin-cert.pem
	admin_key=$st/admin-key.pem
	ok "xkmsd is initialised and unsealed: /health 200, /v1/barrier/status 200 with the admin client certificate, \"sealed\": false"
}

# answers: the daemon serves a request, not only a TCP connect. A GET of
# /health (the dev configuration's health path, answered without a client
# certificate and in the sealed state) over TLS checked against the daemon's
# server CA bundle, bounded by XKMSD_NETFACE_ANSWER_TIMEOUT; 200, or 503 for a
# health check that reports the sealed node, with a body.
answers() {
	local code
	rm -f "$work/health.body"
	code=$(tls_curl "$ca" --max-time "${XKMSD_NETFACE_ANSWER_TIMEOUT:-10}" \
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
	for tool in unshare setpriv ip ss curl python3; do
		command -v "$tool" >/dev/null 2>&1 || die "$tool is not installed"
	done
	unshare --user --map-root-user --net --pid --fork --kill-child --mount-proc \
		sh -c 'ip link set lo up && exec "$@"' xkmsd-netns "$@"
}

# probe: the two burn-in scripts, unchanged, against the loopback listeners
# of the unsealed node, every netface.sh phase, xkmsctl with the admin client
# certificate.
probe() {
	local rc_nf=0 rc_tp=0 ctl_args
	shims
	mkdir -p "$work/nf" "$work/tp"
	ctl_args="--transport rest --tls-ca $ca --tls-cert $admin_cert --tls-key $admin_key"
	# The server URL names 127.0.0.1, the address the daemon binds and its
	# certificate's SAN, so --addr is the --server host and netface dials it
	# directly with the certificate checked. "localhost" would send the gRPC
	# calls through netface's CONNECT relay, which Go skips for a local name
	# (HTTPS_PROXY is ignored), so they never reached the daemon.
	local server="https://127.0.0.1:$rest_port"
	PATH="$work/shim:$PATH" XKMS_CTL="$bindir/xkmsctl" XKMS_CTL_ARGS="$ctl_args" \
		bash "$burnin/netface.sh" --server "$server" --addr 127.0.0.1 \
		--rest-port "$rest_port" --grpc-port "$grpc_port" --tls-ca "$ca" --work "$work/nf" \
		--phases inventory,rest,grpc,flood localhost </dev/null || rc_nf=$?
	XKMS_CTL="$bindir/xkmsctl" XKMS_CTL_ARGS="$ctl_args" \
		bash "$burnin/tlsposture.sh" --server "$server" --addr 127.0.0.1 \
		--rest-port "$rest_port" --grpc-port "$grpc_port" --tls-ca "$ca" --work "$work/tp" </dev/null || rc_tp=$?
	[ "$rc_nf" -eq 0 ] || failed="$failed netface.sh(exit $rc_nf)"
	[ "$rc_tp" -eq 0 ] || failed="$failed tlsposture.sh(exit $rc_tp)"
	# The daemon must be the process started here and still answer.
	if ! kill -0 "$pid" 2>/dev/null; then
		failed="$failed daemon-gone"
	elif ! answers; then
		failed="$failed daemon-not-answering"
	fi
}

# stop_daemon: SIGCONT (a stopped daemon gets the signal), SIGTERM, then
# SIGKILL after 30 s; reaps it.
stop_daemon() {
	local i
	[ -n "$pid" ] || return 0
	kill -CONT "$pid" 2>/dev/null || true
	kill -TERM "$pid" 2>/dev/null || true
	for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
	kill -KILL "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
	pid=
}

# ui_absent: the image's xkmsd is built with the noui tag, so the web console
# must be absent as a route, not only behind authentication: on the unsealed
# node, /ui/ with the admin client certificate must answer the same 404 status
# and body as a route that does not exist.
ui_absent() {
	local ui none
	ui=$(node_req bundle 10 /ui/ "$work/ui.body")
	none=$(node_req bundle 10 "/xkmsd-netface-no-such-route-$(od -An -tx1 -N4 /dev/urandom | tr -d ' \n')" "$work/none.body")
	if [ "$none" != 404 ]; then
		failed="$failed ui-absent(an unknown route answered $none, not 404)"
	elif [ "$ui" != 404 ]; then
		failed="$failed ui-absent(/ui/ answered $ui, not 404: the console is served)"
	elif ! cmp -s "$work/ui.body" "$work/none.body"; then
		failed="$failed ui-absent(/ui/ answered 404 with a body other than an unknown route's)"
	else
		ok "an unsealed node with an admin client certificate gets /ui/ as an unknown route (404)"
	fi
}

rest_port=${XKMSD_NETFACE_REST_PORT:-18443}
grpc_port=${XKMSD_NETFACE_GRPC_PORT:-19443}
ca=
admin_cert=
admin_key=
failed=
if [ -n "$inner" ]; then
	bindir=${XKMSD_NETFACE_BIN_DIR:-}
	[ -x "$bindir/xkmsd" ] || die "--isolated needs the outer run's xkmsd"
	if bring_up; then
		ui_absent
		probe
	fi
	stop_daemon
	printf '%s\n' "$failed" >"$work/failed"
	exit 0
fi
fetch_build
rc=0
XKMSD_NETFACE_WORK=$work XKMSD_NETFACE_BIN_DIR=$bindir \
	XKMSD_NETFACE_REST_PORT=$rest_port XKMSD_NETFACE_GRPC_PORT=$grpc_port \
	isolate bash "${BASH_SOURCE[0]}" --isolated </dev/null || rc=$?
[ "$rc" -eq 0 ] && [ -f "$work/failed" ] ||
	die "the run in the isolated namespace did not finish (exit $rc)"
failed=$(<"$work/failed")
echo "xkmsd-netface: SUMMARY"
if [ -n "$failed" ]; then
	echo "xkmsd-netface: FAIL:$failed" >&2
	exit 1
fi
echo "xkmsd-netface: PASS an initialised, unsealed node: /ui/ is an unknown route; netface.sh (inventory, rest, grpc, flood), tlsposture.sh; the daemon answers after them"
