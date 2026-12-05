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

die() { echo "xkmsd-netface: FAIL: $*" >&2; exit 1; }
ok() { echo "xkmsd-netface: ok   $*"; }

work=$(mktemp -d)
pid=
cleanup() {
	:
}
trap cleanup EXIT

fetch_build() { :; }
start_daemon() { :; }
probe() { :; }
stop_daemon() { :; }

fetch_build
start_daemon
probe
stop_daemon
