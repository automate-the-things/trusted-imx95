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
# STATE/storage holds a completed init, it changes nothing: an initialised
# node keeps its CA and keys, and a second init, which xkmsd refuses, is
# never run. An init that fails removes the storage directory this run
# created, so the next start provisions again.
#
# STATE/dev-provision.pending is on disk from before the init starts until
# its output is checked. A start that finds it, or finds STATE/storage
# without the admin certificate, the admin key or the CA bundle, finds an
# init that was interrupted (power loss, a kill): no node ever ran on that
# storage, so it is removed and the node provisioned again.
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
pending=$state/dev-provision.pending

# interrupted: STATE/storage is the leftover of an init that did not finish.
interrupted() {
	[ ! -e "$pending" ] || return 0
	for f in admin-cert.pem admin-key.pem ca-bundle.pem; do
		[ -s "$storage/$f" ] || return 0
	done
	return 1
}
if { [ -e "$storage" ] || [ -L "$storage" ]; } && interrupted; then
	echo "xkmsd-dev-provision: $storage is an interrupted init: removed, provisioning again" >&2
	rm -rf "$storage"
	sync
fi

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
	rm -f "$pending"
	exit 1
}
: >"$pending"
sync
XKMS_SO_PIN=$(cat "$pin") "$xkmsd" init -config "$config" \
	-hostname 127.0.0.1 -sans 127.0.0.1 -data-dir "$storage" </dev/null ||
	fail "xkmsd init failed"
for f in admin-cert.pem admin-key.pem ca-bundle.pem; do
	[ -s "$storage/$f" ] || fail "xkmsd init wrote no $f"
done
sync
rm -f "$pending"
sync
echo "xkmsd-dev-provision: $storage initialised; the unseal PIN is $pin"
