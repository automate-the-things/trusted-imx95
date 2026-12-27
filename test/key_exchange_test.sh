#!/usr/bin/env bash
# key_exchange_test.sh: scripts/ahab/key-exchange-test.sh end to end, then
# scripts/ahab/okp-fixed-vectors-regen.sh --check, which rebuilds the fixed
# vectors of test/fixtures/okp-msg with the pinned SPSDK and fails when a pin or
# configuration change alters their payload. Then check that neither left a
# key, message or yaml file in the clone. No board, no fuse.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)

# The byte helpers of okp-msg-config.sh, on bytes 01 02 ff 03.
(
	work=$(mktemp -d)
	trap 'rm -rf "${work:?}"' EXIT
	# shellcheck source=scripts/ahab/okp-msg-config.sh
	. "$root/scripts/ahab/okp-msg-config.sh"
	hex() { od -An -v -tx1 "$1" | tr -d ' \n'; }
	printf '\001\002\377\003' >"$work/in"
	flip_byte "$work/in" 1 "$work/other"
	flip_byte "$work/in" 2 "$work/ff"
	got="$(u16 "$work/in" 0) $(hex "$work/other") $(hex "$work/ff") $(hex "$work/in")"
	[ "$got" = "513 01ffff03 01020003 0102ff03" ] ||
		{ echo "FAIL: the byte helpers of okp-msg-config.sh gave $got" >&2; exit 1; }
)
echo "ok: u16 reads little-endian and flip_byte changes one byte of a copy"

before=$(cd "$root" && git status --porcelain --ignored)
rc=0
out=$("$root/scripts/ahab/key-exchange-test.sh" 2>&1) || rc=$?
printf '%s\n' "$out"
[ "$rc" -eq 0 ] || { echo "FAIL: key-exchange-test.sh exit $rc, want 0" >&2; exit 1; }
# SPSDK verify's answer on the flipped body byte is information; the signature
# check is what rejects that byte.
for want in "info: SPSDK verify " "ok: flipped body byte rejected (independent check)"; do
	[[ $out == *"$want"* ]] || { echo "FAIL: key-exchange-test.sh output lacks: $want" >&2; exit 1; }
done
if [[ $out == *"ok: SPSDK verify "* ]]; then
	echo "FAIL: key-exchange-test.sh counts SPSDK verify's answer on a flipped body byte as a passed check" >&2
	exit 1
fi
echo "ok: SPSDK verify's answer on the flipped body byte is not counted as a check"
# Its own diagnostic says what failed; set -e fails the test with it.
"$root/scripts/ahab/okp-fixed-vectors-regen.sh" --check
after=$(cd "$root" && git status --porcelain --ignored)
if [ "$before" != "$after" ]; then
	echo "FAIL: key-exchange-test.sh or okp-fixed-vectors-regen.sh --check changed the clone" >&2
	exit 1
fi
echo "ok: the clone is unchanged"
echo "key_exchange_test: OK"
