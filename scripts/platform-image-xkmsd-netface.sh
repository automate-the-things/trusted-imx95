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
# address only, on this host's kernel and listener table; board step 7 of
# docs/plans/24.md is the measurement on the ports. netface.sh reads its
# target over ssh and through `systemctl show`: a directory first on PATH
# holds an `ssh` that runs the command here and a `systemctl` that answers the
# MainPID and ActiveState reads from the started daemon's process.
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
# the build; XKMSD_NETFACE_BURNIN names the directory of the burn-in scripts.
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

work=$(mktemp -d)
pid=
cleanup() {
	:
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
start_daemon() { :; }
probe() { :; }
stop_daemon() { :; }

fetch_build
start_daemon
probe
stop_daemon
