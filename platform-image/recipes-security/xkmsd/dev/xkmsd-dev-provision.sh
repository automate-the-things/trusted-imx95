#!/bin/sh
# The development xkmsd profile's provisioning step (debug image only): the
# ExecStartPre of 50-xkmsd-dev.conf, run before every start of xkmsd.service.
#
# usage: xkmsd-dev-provision XKMSD CONFIG STATE
#
# When STATE/storage (the configuration's datastore.path, where `xkmsd init`
# writes the node's CA, the admin client certificate and the server CA
# bundle) does not exist, it makes a PIN (STATE/dev-so-pin, mode 0600, never
# printed, never on a command line) and runs `xkmsd init` with it. When
# STATE/storage exists, in any state, it changes nothing: an initialised node
# keeps its CA and keys, and a second init, which xkmsd refuses, is never run.
# An init that fails removes the storage directory this run created, so the
# next start provisions again.
set -eu

[ $# -eq 3 ] || {
	echo "usage: xkmsd-dev-provision XKMSD CONFIG STATE" >&2
	exit 2
}
xkmsd=$1
config=$2
state=$3
storage=$state/storage
pin=$state/dev-so-pin

if [ -e "$storage" ] || [ -L "$storage" ]; then
	echo "xkmsd-dev-provision: $storage exists: nothing changed"
	exit 0
fi

umask 077
od -An -tx1 -N16 /dev/urandom | tr -d ' \n' >"$pin.new"
[ "$(wc -c <"$pin.new")" -eq 32 ] || {
	rm -f "$pin.new"
	echo "xkmsd-dev-provision: could not make a PIN" >&2
	exit 1
}
mv -f "$pin.new" "$pin"

fail() {
	echo "xkmsd-dev-provision: $1: $storage removed, the next start provisions again" >&2
	rm -rf "$storage"
	exit 1
}
XKMS_SO_PIN=$(cat "$pin") "$xkmsd" init -config "$config" \
	-hostname 127.0.0.1 -sans 127.0.0.1 -data-dir "$storage" </dev/null ||
	fail "xkmsd init failed"
for f in admin-cert.pem admin-key.pem ca-bundle.pem; do
	[ -s "$storage/$f" ] || fail "xkmsd init wrote no $f"
done
echo "xkmsd-dev-provision: $storage initialised; the unseal PIN is $pin"
