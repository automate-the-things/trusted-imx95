#!/usr/bin/env bash
# key_exchange_test.sh: scripts/ahab/key-exchange-test.sh end to end, then
# scripts/ahab/okp-fixed-vectors-regen.sh --check, which rebuilds the fixed
# vectors of test/fixtures/okp-msg with the pinned SPSDK and fails when a pin or
# configuration change alters their payload. Then check that neither left a
# key, message or yaml file in the clone. No board, no fuse.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)

before=$(cd "$root" && git status --porcelain --ignored)
"$root/scripts/ahab/key-exchange-test.sh"
if ! "$root/scripts/ahab/okp-fixed-vectors-regen.sh" --check; then
	echo "FAIL: okp-fixed-vectors-regen.sh --check: the rebuilt vectors differ from test/fixtures/okp-msg" >&2
	exit 1
fi
after=$(cd "$root" && git status --porcelain --ignored)
if [ "$before" != "$after" ]; then
	echo "FAIL: key-exchange-test.sh or okp-fixed-vectors-regen.sh --check changed the clone" >&2
	exit 1
fi
echo "ok: the clone is unchanged"
echo "key_exchange_test: OK"
