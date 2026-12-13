#!/usr/bin/env bash
# Build-and-start smoke test of the xkmsd recipe (docs/SPEC.md, `platform-image`).
# What the static checks of test/platform_image_xkmsd_test.sh cannot show:
#   1. the pinned go-xkms commit the recipe names builds with the recipe's own
#      build script (files/xkmsd-build.sh, the one do_compile runs);
#   2. the debug image's startup path (dev/50-xkmsd-dev.conf: its provisioning
#      step, then the daemon on the development config dev/xkmsd-dev.yaml,
#      software key custody; state and socket paths redirected into a temp
#      dir) brings a node up from an empty state directory to its ready state
#      (the local socket is served; the node is sealed until an operator
#      unseals it), a second start over that state changes none of it before
#      the daemon starts and keeps the node's CA and keys, and the daemon stops
#      cleanly on SIGTERM (exit status 0 and its shutdown log line);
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
for tool in git go gcc pkg-config curl od base64 python3; do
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

# The debug image's startup path: its drop-in (dev/50-xkmsd-dev.conf) resets
# xkmsd.service's ExecStart to the development config and adds the
# provisioning step (dev/xkmsd-dev-provision.sh) as ExecStartPre, which runs
# `xkmsd init` on an empty state only. Every node below is started that way:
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
		/usr/bin/xkmsd) ucmd+=("$bin") ;;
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
# unit's UMask=0077, its output in DIR/provision.log, and sets main_cmd to the
# ExecStart. Called directly, not in $(...): main_cmd and why are globals. On
# failure sets why and returns 1.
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
		if ! (umask 077 && exec "${ucmd[@]}") >>"$1/provision.log" 2>&1 </dev/null; then
			tail -n 5 "$1/provision.log" >&2
			why="the provisioning step (ExecStartPre=$l) failed"
			return 1
		fi
	done
	unit_cmd "$1" "$start" || return 1
	main_cmd=("${ucmd[@]}")
}
# tree_sum DIR [PATH...]: every path under DIR (or only each PATH, relative to
# DIR; a missing one reads "absent") with its mode and its content (size and
# sha256) or link target, sorted, one per line.
tree_sum() {
	python3 -I - "$@" <<'PY'
import hashlib
import os
import stat
import sys

top = sys.argv[1]
paths = sys.argv[2:]
if not paths:
    for d, dirs, files in os.walk(top):
        paths += [os.path.relpath(os.path.join(d, n), top) for n in dirs + files]
out = []
for r in paths:
    p = os.path.join(top, r)
    try:
        st = os.lstat(p)
    except FileNotFoundError:
        out.append(r + " absent")
        continue
    if stat.S_ISLNK(st.st_mode):
        v = "link " + os.readlink(p)
    elif stat.S_ISREG(st.st_mode):
        with open(p, "rb") as f:
            v = "file %d %s" % (st.st_size, hashlib.sha256(f.read()).hexdigest())
    else:
        v = "type %o" % stat.S_IFMT(st.st_mode)
    out.append("%s %o %s" % (r, stat.S_IMODE(st.st_mode), v))
print("\n".join(sorted(out)))
PY
}
# The node's CA and keys: the PIN the provisioning step made, what init wrote
# (the CA bundle, the admin client pair, the SPKI pin) and the bootstrap TLS
# pair.
keyset=(dev-so-pin storage/ca-bundle.pem storage/admin-cert.pem storage/admin-key.pem storage/spki-pin.txt
	storage/unified-tls/cert.pem storage/unified-tls/key.pem)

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
# exit with status 0, panic nowhere, log WANT as a message of its own (exact
# text, see log_msg_is) and UNWANTED nowhere (a fixed string). A failure is recorded in sigterm_fail, not fatal: steps 3b and 4
# below are security checks of their own and must run and report whatever the
# stop does. The script fails after them (see the end).
sigterm_fail=
# log_msg_is FILE TEXT: a line of FILE whose message is TEXT, exactly: the
# "msg" string of a JSON log line, else the whole line. TEXT with more words
# after it ("... complete with errors") is another message.
log_msg_is() {
	python3 -I - "$1" "$2" <<'PY'
import json
import sys

want = sys.argv[2]
with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
    for line in f:
        line = line.rstrip("\r\n")
        msg = line
        try:
            o = json.loads(line)
        except ValueError:
            o = None
        if isinstance(o, dict):
            msg = o.get("msg")
        if type(msg) is str and msg == want:
            sys.exit(0)
sys.exit(1)
PY
}
term_stop() {
	local i rc=0 why='' off s=''
	# The stop is proved by what follows the signal: the process must still
	# run when it is sent (a zombie no one has waited for yet counts as gone,
	# kill succeeds on it), and only the log written from here on counts.
	off=$(wc -c <"$1")
	{ read -r s <"/proc/$pid/stat"; } 2>/dev/null || s=
	s=${s##*) }
	if [ -z "$s" ] || [ "${s%% *}" = Z ] || ! kill -TERM "$pid" 2>/dev/null; then
		wait "$pid" 2>/dev/null || rc=$?
		why="had exited (status $rc) before SIGTERM was sent"
	else
		for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
	fi
	if [ -n "$why" ]; then
		:
	elif kill -0 "$pid" 2>/dev/null; then
		kill -KILL "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
		why="did not stop within 30 s of SIGTERM"
	else
		wait "$pid" || rc=$?
		tail -c +$((off + 1)) "$1" >"$1.after"
		# A status of 143 is the signal killing the process (nothing shut
		# down); it fails like any other non-zero status.
		if [ "$rc" -ne 0 ]; then
			why="stopped on SIGTERM with status $rc, not 0"
		elif grep -q -E 'panic:|^goroutine ' "$1.after"; then
			why="panicked on SIGTERM"
		elif ! log_msg_is "$1.after" "$2"; then
			why="stopped on SIGTERM without logging '$2'"
		elif grep -q -F -- "$3" "$1.after"; then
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

# 3. The debug image's startup path from an empty state directory (as
# StateDirectory= leaves it on a new device): the drop-in's provisioning step,
# then xkmsd on the development config; it must reach ready (sealed) and stop
# on SIGTERM with status 0 and the sealed-wait line, exactly.
unit_pre "$work" || die "$why on the development config"
"${main_cmd[@]}" >"$work/run.log" 2>&1 &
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
# 3'. The next start over the state the first one left: the provisioning step
# changes nothing in it, byte for byte (no second init), and the node it then
# starts reaches ready with the same CA and keys.
tree1=$(tree_sum "$work/state") || die "cannot read the state the first start left"
unit_pre "$work" || die "$why on the second start over the existing state"
tree2=$(tree_sum "$work/state") || die "cannot read the state after the second provisioning step"
if [ "$tree1" != "$tree2" ]; then
	diff <(printf '%s\n' "$tree1") <(printf '%s\n' "$tree2") | head -n 20 >&2 || true
	die "the provisioning step changed the existing state on the second start"
fi
keys1=$(tree_sum "$work/state" "${keyset[@]}") || die "cannot read the node's CA and keys"
"${main_cmd[@]}" >"$work/run2.log" 2>&1 &
pid=$!
if ! wait_for "$work/run2.log" 'Unix socket server started' 120; then
	tail -n 20 "$work/run2.log" >&2
	die "xkmsd did not reach its ready state on the second start over the existing state"
fi
term_stop "$work/run2.log" "$sealed_line" "$shutdown_line" second-start || true
keys2=$(tree_sum "$work/state" "${keyset[@]}") || die "cannot read the node's CA and keys after the second start"
if [ "$keys1" != "$keys2" ]; then
	diff <(printf '%s\n' "$keys1") <(printf '%s\n' "$keys2") >&2 || true
	die "the second start changed the node's CA or keys"
fi
ok "a second start over the existing state: the provisioning step leaves it byte-identical, the node keeps its CA and keys"

# 3a. The same stop on an unsealed node: one of its own, started the debug
# image's way (see unit_pre), with REST on a loopback port for the unseal (the
# local socket answers no REST request); the unseal reads the PIN the
# provisioning step made. It must answer /health 200
# and report "sealed": false, then stop on SIGTERM with status 0 and 'Server
# shutdown complete', exactly. The client-CA file is the shipped one: the path
# rewrite above maps it to the board CA init writes into this node.
un=$work/un
st=$un/state/storage
rest_port=${XKMSD_SMOKE_REST_PORT:-18643}
mkdir -p "$un/state" "$un/run" "$un/no-capath"
d=$(<"$devconf")
nl=$'\n'
un_fail=
for l in '  host: "127.0.0.1"' '  rest: false' '  client_auth: "verify"' '  ca_file: "/var/lib/xkms/storage/ca-bundle.pem"'; do
	[[ $d == *"$l"* ]] || un_fail="dev/xkmsd-dev.yaml lacks the line '$l'"
done
c=${d//\/var\/lib\/xkms/$un/state}
c=${c//\/run\/xkms/$un/run}
c=${c/  host: \"127.0.0.1\"/  host: \"127.0.0.1\"${nl}  rest_port: $rest_port}
c=${c/  rest: false/  rest: true}
printf '%s\n' "$c" >"$un/xkmsd.yaml"
if [ -z "$un_fail" ] && ! unit_pre "$un"; then un_fail=$why; fi
# tls_curl CA [CURL ARGS...]: curl that trusts CA and nothing else. -q (first)
# skips every .curlrc, whose "insecure" would accept any server; --capath is
# an empty directory and the CA variables name CA, so no system or user store
# adds a root.
tls_curl() {
	local ca=$1
	shift
	SSL_CERT_FILE=$ca SSL_CERT_DIR=$un/no-capath CURL_CA_BUNDLE=$ca \
		curl -q -sS --noproxy '*' --cacert "$ca" --capath "$un/no-capath" "$@"
}
# req CERT SECONDS PATH OUT [CURL ARGS...]: a request with the admin client
# certificate, at most SECONDS long; prints the status (000: no answer). The
# server is checked against one file only: CERT bootstrap is the certificate
# init wrote, which the sealed node serves; CERT bundle is the server CA
# bundle the node writes at its first unseal, and the only one checked after
# it (no fall-back to the bootstrap certificate). curl's exit status goes to
# $un/req.rc (none: the file was missing, no request was made).
req() {
	local ca=$st/unified-tls/cert.pem code rc=0 t=$2 path=$3 out=$4
	[ "$1" = bootstrap ] || ca=$st/unified-tls/ca-bundle.pem
	shift 4
	if [ ! -s "$ca" ]; then
		rc=none
	else
		code=$(tls_curl "$ca" --max-time "$t" \
			--cert "$st/admin-cert.pem" --key "$st/admin-key.pem" \
			-o "$out" -w '%{http_code}' "$@" \
			"https://127.0.0.1:$rest_port$path" 2>>"$un/curl.err") || rc=$?
	fi
	printf '%s\n' "$rc" >"$un/req.rc"
	if [ "$rc" = 0 ]; then
		printf '%s' "$code"
	else
		printf '000'
	fi
}
# last_tls: why the last request failed, from its curl exit status.
last_tls() {
	case $(<"$un/req.rc") in
	0) printf 'answered' ;;
	none) printf 'not made: no server CA bundle' ;;
	28) printf 'no answer before the deadline (curl exit 28)' ;;
	*) printf 'no answer (curl exit %s)' "$(<"$un/req.rc")" ;;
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
if [ -z "$un_fail" ]; then
	"${main_cmd[@]}" >"$un/run.log" 2>&1 </dev/null &
	pid=$!
	if ! wait_for "$un/run.log" "REST server started" 120; then
		tail -n 20 "$un/run.log" >&2
		un_fail="xkmsd did not start REST on 127.0.0.1:$rest_port"
	else
		# Sealed before the unseal: 503, or a status reporting "sealed":
		# true. No answer yet (000) is retried within the same bound.
		unseal_wait=${XKMSD_SMOKE_UNSEAL_WAIT:-60}
		deadline=$((SECONDS + unseal_wait))
		code=000
		while t=$(left); do
			code=$(req bootstrap "$t" /v1/barrier/status "$un/sealed.body")
			[ "$code" = 000 ] || break
			sleep 1
		done
		sb=
		if [ "$code" = 200 ] && sb=$(sealed_is "$un/sealed.body" true); then
			code=503
		fi
		if [ "$code" != 503 ]; then
			un_fail="/v1/barrier/status answered $code before the unseal, not 503 or \"sealed\": true${sb:+ ($sb)}: the node did not start sealed"
		else
			(umask 077 && printf '{"secret":"%s"}' "$(tr -d '\n' <"$un/state/dev-so-pin" | base64 | tr -d '\n')" >"$un/unseal.json")
			code=$(req bootstrap 10 /v1/barrier/unseal "$un/unseal.body" -H 'Content-Type: application/json' --data "@$un/unseal.json")
			rm -f "$un/unseal.json"
			case $code in 2??) ;; *) un_fail="the unseal answered $code, not 2xx" ;; esac
		fi
		if [ -z "$un_fail" ]; then
			# /health answers 200 as soon as the barrier opens, while the
			# server behind it is still provisioning (a SIGTERM then ends
			# that with status 1): the admin certificate's request to
			# /v1/barrier/status reporting "sealed": false is the server
			# up. A status failure meanwhile is retried until the one
			# deadline. The deadline is hard: no request starts after it,
			# none runs past it (each gets the seconds left as its
			# --max-time) and an answer that comes after it does not count.
			# At the deadline the result is the last request's, verified
			# against the server CA bundle; nothing is asked again.
			deadline=$((SECONDS + unseal_wait))
			h=000 code=000
			printf 'none\n' >"$un/req.rc"
			while :; do
				if t=$(left); then h=$(req bundle "$t" /health "$un/health.body"); fi
				if t=$(left); then code=$(req bundle "$t" /v1/barrier/status "$un/status.body"); fi
				ready=0 sb=
				if [ "$code" = 200 ] && sb=$(sealed_is "$un/status.body" false); then
					ready=1
				fi
				if [ "$SECONDS" -lt "$deadline" ] && [ "$h" = 200 ] && [ "$ready" = 1 ]; then
					break
				fi
				if [ "$SECONDS" -ge "$deadline" ]; then
					if [ ! -s "$st/unified-tls/ca-bundle.pem" ]; then
						un_fail="the node wrote no server CA bundle (unified-tls/ca-bundle.pem) in the ${unseal_wait}s after the unseal"
					elif [ "$(<"$un/req.rc")" = 60 ]; then
						un_fail="the node's server certificate did not verify against its server CA bundle (unified-tls/ca-bundle.pem) on the last request before the deadline, ${unseal_wait}s after the unseal"
					else
						un_fail="the node was not ready ${unseal_wait}s after the unseal (/health $h, /v1/barrier/status $code with the admin certificate; ready is 200, 200 and \"sealed\": false; the last request: $(last_tls)${sb:+; the status body: $sb})"
					fi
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
# The refusal must be for that reason and no other: the scratch state holds
# the board CA the file names (the one the development node's init wrote),
# the listeners get loopback ports from the environment (the file names none,
# and go-xkms refuses port 0 before it reads the key backend), and the log
# must carry go-xkms's own refusal of a file without a key backend, exactly.
# Any other non-zero exit fails.
mkdir -p "$work/prod/state/storage" "$work/prod/run"
cp "$work/state/storage/ca-bundle.pem" "$work/prod/state/storage/ca-bundle.pem" ||
	die "cannot copy the board CA into the production scratch state"
c=$(<"$conf")
c=${c//\/var\/lib\/xkms/$work/prod/state}
c=${c//\/run\/xkms/$work/prod/run}
printf '%s\n' "$c" >"$work/prod/xkmsd.yaml"
XKMS_SERVER_HOST=127.0.0.1 XKMS_SERVER_REST_PORT=$rest_port XKMS_SERVER_GRPC_PORT=$((rest_port + 1)) \
	"$bin" --config "$work/prod/xkmsd.yaml" >"$work/prod/run.log" 2>&1 </dev/null &
pid=$!
for ((i = 0; i < 300; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$pid" 2>/dev/null; then die "xkmsd keeps running on the production config, which configures no key custody"; fi
rc=0
wait "$pid" || rc=$?
pid=
[ "$rc" -ne 0 ] || die "xkmsd exited 0 on the production config, which configures no key custody"
if grep -q 'Unix socket server started' "$work/prod/run.log" || [ -S "$work/prod/run/xkms.sock" ]; then die "xkmsd served its socket on the production config, which configures no key custody"; fi
# The refusal: a JSON log line at level ERROR, msg "Failed to load
# configuration", error "invalid configuration: default_backend must be
# specified", every value exact.
if ! python3 -I - "$work/prod/run.log" <<'PY'; then
import json
import sys

want = {"level": "ERROR", "msg": "Failed to load configuration",
        "error": "invalid configuration: default_backend must be specified"}
with open(sys.argv[1], encoding="utf-8", errors="replace") as f:
    for line in f:
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if isinstance(o, dict) and all(type(o.get(k)) is str and o.get(k) == v for k, v in want.items()):
            sys.exit(0)
sys.exit(1)
PY
	tail -n 5 "$work/prod/run.log" >&2
	die "xkmsd refused the production config (status $rc) without go-xkms's refusal of a file with no key backend ('invalid configuration: default_backend must be specified')"
fi
ok "xkmsd refuses the production config, which configures no key custody (status $rc: 'default_backend must be specified')"

# 4. Fails closed on a read-only state directory (development config): an
# initialised node (see unit_pre) whose whole state is then made read-only.
mkdir -p "$work/ro/state" "$work/ro/run"
c=$(<"$devconf")
c=${c//\/var\/lib\/xkms/$work/ro/state}
c=${c//\/run\/xkms/$work/ro/run}
printf '%s\n' "$c" >"$work/ro/xkmsd.yaml"
unit_pre "$work/ro" || die "$why for the read-only check"
chmod -R a-w "$work/ro/state"
for d in "$work/ro/state" "$work/ro/state/storage"; do
	if (: >"$d/probe") 2>/dev/null; then die "a read-only directory is still writable here: the read-only check proves nothing"; fi
done
"${main_cmd[@]}" >"$work/ro/run.log" 2>&1 &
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
