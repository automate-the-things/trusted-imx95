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

# build.md and architecture.md link tfa-posture.md, and tfa-posture.md no longer
# says they do not. A copy without the link, or with the old line, fails.
links_posture() { # <file>: the file links tfa-posture.md
	local t
	t=$(flat "$1")
	[[ "$t" == *"](tfa-posture.md)"* ]]
}
posture_not_stale() { # <file>: tfa-posture.md does not say the links are missing
	local t
	t=$(flat "$1")
	[[ "$t" != *"Not yet linked"* ]]
}
# fails <cmd...>: the command fails.
fails() { ! "$@"; }
# without <src> <dst> <text>: <dst> is <src> without any <text>.
without() {
	local t
	t=$(<"$1")
	printf '%s\n' "${t//"$3"/}" >"$2"
}
for doc in build.md architecture.md; do
	expect "secure-world $doc links tfa-posture.md" links_posture "$ROOT/docs/secure-world/$doc"
	without "$ROOT/docs/secure-world/$doc" "$TMP_ROOT/nolink-$doc" "](tfa-posture.md)"
	expect "negative: a $doc copy without the tfa-posture.md link fails" \
		fails links_posture "$TMP_ROOT/nolink-$doc"
done
expect "tfa-posture.md does not say the links are missing" \
	posture_not_stale "$ROOT/docs/secure-world/tfa-posture.md"
{
	cat "$ROOT/docs/secure-world/tfa-posture.md"
	printf '%s\n' "Not yet linked from architecture.md or build.md."
} >"$TMP_ROOT/stale-posture.md"
expect "negative: a tfa-posture.md copy saying 'Not yet linked' fails" \
	fails posture_not_stale "$TMP_ROOT/stale-posture.md"

# ROADMAP.md's secure-world entry names the row's issue #377, not "no issue yet".
roadmap_names_377() { # <ROADMAP file>
	local l entry=
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '- **secure-world**'*) entry=$l ;; esac
	done <"$1"
	[[ "$entry" == *"issue #377"* && "$entry" != *"no issue yet"* ]]
}
expect "ROADMAP.md's secure-world entry names issue #377" roadmap_names_377 "$ROOT/ROADMAP.md"
rm_copy=$(<"$ROOT/ROADMAP.md")
printf '%s\n' "${rm_copy/"— issue #377 —"/"— no issue yet —"}" >"$TMP_ROOT/ROADMAP.md"
expect "negative: a ROADMAP.md copy saying no issue yet for secure-world fails" \
	fails roadmap_names_377 "$TMP_ROOT/ROADMAP.md"

# Each security constraint of architecture.md names the check that enforces it,
# a scripts/ file that exists, or says it is an open finding.
# constraint_items <file>: the list items and paragraphs of its "## Security
# constraints" section, one per line, continuation lines joined.
constraint_items() {
	local l in=0 cur=
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'## Security constraints'*)
			in=1
			continue
			;;
		'## '*) [ "$in" = 0 ] || break ;;
		esac
		[ "$in" = 1 ] || continue
		case $l in '- '* | '' | '#'*)
			[ -z "$cur" ] || printf '%s\n' "$cur"
			cur=
			;;
		esac
		case $l in '' | '#'*) ;; *) cur="${cur:+$cur }${l#"${l%%[![:space:]]*}"}" ;; esac
	done <"$1"
	[ -z "$cur" ] || printf '%s\n' "$cur"
}
# enforced <file> <phrase>: an item holds <phrase>, and every item that does
# says "open finding" or names a scripts/ file present in the repository.
enforced() {
	local item rest s found=0 ok
	while IFS= read -r item; do
		[[ "$item" == *"$2"* ]] || continue
		found=1
		[[ "$item" == *"open finding"* ]] && continue
		ok=0 rest=$item
		while [[ "$rest" =~ (scripts/[A-Za-z0-9_./-]*[A-Za-z0-9_-]) ]]; do
			s=${BASH_REMATCH[1]}
			[ -f "$ROOT/$s" ] && ok=1
			rest=${rest#*"$s"}
		done
		[ "$ok" = 1 ] || return 1
	done < <(constraint_items "$1")
	[ "$found" = 1 ]
}
constraints=(
	"ENABLE_STACK_PROTECTOR=strong"
	"TF-A SiP calls that start, stop or reset the M7"
	"Write access of the \`V2X\` domain"
	"CVE-2026-33317"
	"\`rcec@1,0\`"
	"TrustZone configuration"
	"Unused PCIe and M.2 slots are disabled in the device tree"
)
for c in "${constraints[@]}"; do
	expect "architecture.md names the check of, or an open finding for: $c" enforced "$SW" "$c"
done
# Negative copies: the open finding struck from one item, the check struck from
# another, a check that does not exist, and a constraint dropped.
without "$SW" "$TMP_ROOT/no-open.md" "This is an open finding: which slots"
expect "negative: the PCIe and M.2 item without its open finding fails" \
	fails enforced "$TMP_ROOT/no-open.md" "Unused PCIe and M.2 slots"
without "$SW" "$TMP_ROOT/no-check.md" "\`scripts/sm-grants-check.sh --secure-window\`, run by \`scripts/sm-build.sh\`"
expect "negative: the V2X item without its check fails" \
	fails enforced "$TMP_ROOT/no-check.md" "Write access of the \`V2X\` domain"
t=$(<"$SW")
t=${t//scripts\/sm-grants-check.sh/scripts\/no-such-check.sh}
printf '%s\n' "${t//scripts\/sm-build.sh/scripts\/no-such-build.sh}" >"$TMP_ROOT/bad-check.md"
expect "negative: a check name with no such script fails" \
	fails enforced "$TMP_ROOT/bad-check.md" "Write access of the \`V2X\` domain"
without "$SW" "$TMP_ROOT/no-item.md" "TrustZone configuration"
expect "negative: a copy without the TrustZone item fails" \
	fails enforced "$TMP_ROOT/no-item.md" "TrustZone configuration"

finish
