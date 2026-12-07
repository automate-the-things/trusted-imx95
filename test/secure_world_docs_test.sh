#!/usr/bin/env bash
# The storage rules in docs/secure-world/architecture.md, and the matching
# key rules in the secure-key-handling and hsm-self-defence docs, keep the
# design the SPEC ftpm row requires: the fTPM's persistent NV in OP-TEE
# secure storage on development boards, and its endorsement and attestation
# keys in OP-TEE storage as the device's TPM identity. The board's keys of
# the secure-key-handling row still stay in the enclave.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC="$ROOT/docs/SPEC.md"
SW="$ROOT/docs/secure-world/architecture.md"
SKH="$ROOT/docs/secure-key-handling/architecture.md"
HSD="$ROOT/docs/hsm-self-defence/README.md"

# The SPEC requirements the docs must not forbid.
row=""
while IFS= read -r line; do
	[[ "$line" == "| ftpm |"* ]] && row=$line
done <"$SPEC"
expect "SPEC.md has the ftpm row" test -n "$row"
for want in \
	"the TPM's persistent NV in OP-TEE secure storage, in the REE file system on development boards" \
	"The EK and any attestation key are fTPM keys in OP-TEE's storage, the device's TPM identity"; do
	expect "SPEC ftpm row states: $want" test "${row/"$want"/}" != "$row"
done

# One line, one space between words: the files wrap and indent list items.
flat() { tr -s '[:space:]' ' ' <"$1"; }
sw=$(flat "$SW")
skh=$(flat "$SKH")
hsd=$(flat "$HSD")

# Blanket rules that would forbid the ftpm row's design.
for bad in \
	"nothing lasting is written to OP-TEE secure storage" \
	"No long-term key is kept in OP-TEE storage" \
	"long-term secrets stay in the enclave"; do
	expect "secure-world architecture.md has no blanket rule: $bad" test "${sw/"$bad"/}" == "$sw"
done
expect "secure-key-handling architecture.md does not require every long-term key in the enclave" \
	test "${skh/"- Long-term keys are generated inside the enclave"/}" == "$skh"
expect "hsm-self-defence README.md does not require every long-term key in the enclave" \
	test "${hsd/"- Long-term keys stay in the enclave."/}" == "$hsd"

# The scoped rules and the fTPM exceptions.
for want in \
	"nothing a production device must keep in the field is written to OP-TEE secure storage before it" \
	"This does not forbid the fTPM's persistent NV on development boards" \
	"The board's keys of the \`secure-key-handling\` row stay in the enclave's key store" \
	"none is kept in OP-TEE storage, and none moves into the fTPM or PKCS#11 TAs" \
	"The fTPM's own keys are not board keys"; do
	expect "secure-world architecture.md states: $want" test "${sw/"$want"/}" != "$sw"
done
expect "secure-key-handling architecture.md scopes generation to the board's keys" \
	test "${skh/"The board's long-term keys are generated inside the enclave"/}" != "$skh"
expect "hsm-self-defence README.md scopes the rule to the board's keys" \
	test "${hsd/"The board's long-term keys stay in the enclave"/}" != "$hsd"

# The posture pages are linked from architecture.md and record the real run's inputs.
for want in "(tfa-posture.md)" "(linux-reservations.md)" "(dma-posture.md)" "(optee-cves.md)"; do
	expect "secure-world architecture.md links $want" test "${sw/"$want"/}" != "$sw"
done
dma=$(flat "$ROOT/docs/secure-world/dma-posture.md")
lr=$(flat "$ROOT/docs/secure-world/linux-reservations.md")
for want in \
	"681d911eb66a53bf58e00971d2cab1a17233e5d6a924fb5fb1018674211da4fa" \
	"38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982" \
	"a1df1eebebc3c65d4e1f4415405bcc7f23da54f6ccbe7afed6c397e52dbacf00"; do
	expect "dma-posture.md records $want" test "${dma/"$want"/}" != "$dma"
done
expect "linux-reservations.md records the base blob's hash" \
	test "${lr/"38206590c64ec3ed3ddde090c344afc0987c353ef12ddb348011423e95282982"/}" != "$lr"

finish
