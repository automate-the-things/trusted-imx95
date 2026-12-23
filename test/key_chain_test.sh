#!/usr/bin/env bash
# key_chain_test.sh: scripts/ahab/key-chain-test.sh end to end (the key
# exchange, then the import of the wrapped key, against the host-only enclave
# double scripts/ahab/enclave-double.py). Checks that the double recovers the
# test key, that each of the five wrong inputs is refused at its step, that no
# 64-hex run (a key, a master key or a shared secret) appears in the output,
# and that the clone is unchanged. Throwaway keys, pinned SPSDK, sends nothing,
# no board, no fuse.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/.." && pwd -P)

fails=0
ok() { echo "ok: $1"; }
bad() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

before=$(cd "$root" && git status --porcelain --ignored)
rc=0
out=$("$root/scripts/ahab/key-chain-test.sh" 2>&1) || rc=$?
after=$(cd "$root" && git status --porcelain --ignored)
printf '%s\n' "$out"

if [ "$rc" -eq 0 ]; then ok "key-chain-test.sh exits 0"; else bad "key-chain-test.sh exit $rc, want 0"; fi
for want in \
	"ok: the double recovers the test key" \
	"ok: foreign enclave key in the double's place refused at cmac" \
	"ok: mismatched OEM public key refused at digest, before any derivation" \
	"ok: blob under the made-up master key refused at cmac" \
	"ok: blob with a wrong signature tag refused at tlv" \
	"ok: flipped signed byte refused at step 3" \
	"ok: message with a non-zero user fixed info digest refused at message" \
	"okp-chain-test: OK"; do
	if [[ $out == *"$want"* ]]; then ok "output has: $want"; else bad "output lacks: $want"; fi
done
if [[ $out =~ [0-9a-fA-F]{64} ]]; then bad "a run of 64 hex digits is in the output"; else ok "no run of 64 hex digits in the output"; fi
if [ "$before" = "$after" ]; then ok "the clone is unchanged"; else bad "key-chain-test.sh changed the clone"; fi

[ "$fails" -eq 0 ] || { echo "key_chain_test: $fails FAILED" >&2; exit 1; }
echo "key_chain_test: OK"
