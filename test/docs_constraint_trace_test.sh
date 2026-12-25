#!/usr/bin/env bash
# Each feature's security constraints live in one section of its
# architecture.md. This test pins the subsections of those sections, and the
# constraints that were found missing when they were compared, file by file,
# with the documents they replaced: each must stay inside its section.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DOCS="$ROOT/docs"

# section FILE HEADING: the lines from "## HEADING" up to the next "## "
# heading, flattened to one line with one space between words.
section() {
	local file=$1 heading=$2 on=0 out="" line
	while IFS= read -r line; do
		if [[ "$line" == "## "* ]]; then
			[ "$line" = "## $heading" ] && on=1 || on=0
			continue
		fi
		[ "$on" = 1 ] && out+="$line "
	done <"$file"
	printf '%s' "$out" | tr -s '[:space:]' ' '
}

# has FILE HEADING TEXT...: each TEXT is in that section of FILE.
has() {
	local file=$1 heading=$2 body want
	shift 2
	body=$(section "$DOCS/$file" "$heading")
	expect "$file has a ## $heading section" test -n "$body"
	for want in "$@"; do
		expect "$file ## $heading: $want" test "${body/"$want"/}" != "$body"
	done
}

# Subsections of each Security constraints section.
has boot-container/architecture.md "Security constraints" \
	"### Keys and custody" "### Test PKI separation" "### Release acceptance" \
	"### Commits, revocation and the version floor" "### Vendor firmware" \
	"### Cortex-M7 load path" "### Product U-Boot" "### Encryption"
has device-lifecycle/architecture.md "Security constraints" \
	"### Attestation evidence" "### Enrollment" "### Life cycle and decommission"
has platform-image/architecture.md "Security constraints" \
	"### Debug and production images" "### Kernel and userspace hardening" "### Boot chain" \
	"### Updates and rollback" "### Irreversible steps" "### Build inputs and outputs"
has system-manager-config/architecture.md "Security constraints" \
	"### Boot and supervision" "### Fault reactions" "### Agent rights" \
	"### Low power and wake" "### Production build" "### Changes"
has secure-world/architecture.md "Security constraints" \
	"### Memory isolation" "### Debug lockdown" "### Firmware update and rollback" \
	"### OP-TEE storage and TAs" "### Trusted time" "### Board checks"
has secure-key-handling/architecture.md "Security constraints" \
	"### Key custody and use" "### Randomness" "### RPMB" "### Audit trail" "### SE051" "### Algorithms"
has oem-key-provisioning/architecture.md "Station safety rules" \
	"### Key custody at the station" "### Wrapped blob custody" "### Fuse writes and the SRK hash" \
	"### Key import" "### Pre-close gate and the close"

# Constraints added by the comparison with the replaced documents.
has device-lifecycle/architecture.md "Security constraints" \
	"does not by itself show that the attestation key sits in the same TPM as the EK" \
	"The attestation evidence names the requested public key" \
	"Evidence that does not cover the requested key is not accepted"
has boot-container/architecture.md "Security constraints" \
	"A container is accepted only when all three host stages pass" \
	"Passing one or two of them never accepts it" \
	"until every negative fixture has been rejected at its named stage" \
	"is recorded from that board, never assumed"
has platform-image/architecture.md "Security constraints" \
	"One update signature covers the whole release as a single unit"
has secure-world/architecture.md "Security constraints" \
	"new version floor has persisted in storage with rollback protection (RPMB)"
has system-manager-config/architecture.md "Security constraints" \
	"supervises nothing until the software on that core starts it" \
	"AP-NS does not own the debug-port pins (\`PIN_DAP_*\`)" \
	"No logical machine boots automatically on an event an attacker can cause" \
	"whether they are cleared before suspend is open" \
	"a request to suspend the M7 while the A55 runs is refused"
has oem-key-provisioning/architecture.md "Station safety rules" \
	"it is physically marked as one and never closed"
has oem-key-provisioning/architecture.md "Open questions" \
	"Which life-cycle attribute an imported production key carries" \
	"Who is present at a ceremony that uses the SRK keys or the import master key"

# Release acceptance: every fixture and the stage that must reject it; N4 and N5
# isolate the signature check and must fail as signature failures at 2.1.
has boot-container/architecture.md "Security constraints" \
	"A fixture passes only when the run's report shows the rejection coming from the stage the table names." \
	"| N1 | an unsigned container | 2.1 |" \
	"| N2 | correctly signed with a key outside the approved SRK set, carrying that key's own SRK table; 2.1 must accept it | 2.2 |" \
	"| N3 | payload changed after signing, payload digest left as signed | 2.1 |" \
	"| N4 | bits flipped in the signature only; structure, digests and SRK table untouched | 2.1, as a signature failure |" \
	"| N5 | payload changed and its digest in the header recomputed to match; signature unchanged | 2.1, as a signature failure |" \
	"| N6 | none: a valid OEM container, unrevoked key the owner approved, \`fuse_version\` at or above the floor (control) | none, accepted by 2.1, 2.2 and 2.3 |" \
	"| N7 | correctly signed with an approved key whose index the policy marks revoked (\`used_srk_id\` names it); 2.1 and 2.2 must accept it | 2.3 |" \
	"| N8 | correctly signed, unrevoked key the owner approved, \`fuse_version\` below the floor; 2.1 and 2.2 must accept it | 2.3 |" \
	"| N9 | as N6, with a \`srk_revoke_mask\` other than the one the policy sets | 2.3 |" \
	"(control) | none, accepted by 2.1, 2.2 and 2.3 for every container |" \
	"| N10 | as P1, the vendor container replaced by a different vendor-signed firmware that is not the pinned package; 2.1 must accept it | 2.2 |" \
	"| N11 | as P1, an OEM container added, removed or moved so the image no longer matches the manifest | 2.2 |" \
	"| N12 | as P1, built with \`flash_a55\`: O1 carries OEI, SM and SPL and no Cortex-M7 image, correctly signed; container count unchanged; 2.1 and 2.3 must accept it | 2.2, as a missing M7 entry |" \
	"| N13 | as P1, O1 and O2 swapped, both correctly signed; container count unchanged; 2.1 and 2.3 must accept them | 2.2, as entries not matching the role |" \
	"A verifier that does not reject both N4 and N5 as signature failures is not a signature verifier for this procedure" \
	"A rejection reported only as \"verify failed\" does not meet N4 or N5."
has boot-container/signing-pipeline.md "Tamper matrix" \
	"so these cases do not show that verify checks the signature cryptographically." \
	"Release acceptance needs fixtures N4 and N5 rejected as signature failures at stage 2.1"

# The enclave's key-agreement public key is authenticated apart from the station,
# and the missing vendor way to do so stays a production blocker.
has oem-key-provisioning/key-import-tlv.md "Production prerequisites" \
	"**The peer key is authenticated independently of the station.**"
has oem-key-provisioning/key-import-tlv.md "Open" \
	"**Production blocker:** no held vendor document shows a way to authenticate the enclave's key-agreement public key independently of the station on the i.MX 95."

# A wrapped blob is custody-controlled as a possibly reusable credential; ECC fuse
# words are written once.
has oem-key-provisioning/architecture.md "Station safety rules" \
	"the station treats every wrapped blob as a **possibly reusable provisioning credential**, not as harmless ciphertext" \
	"only the provisioning account can read a blob;" \
	"a blob is kept only for the wrap-to-import window of the one device it was made for. It is then deleted, along with every temporary file and every other copy;" \
	"a blob goes to no destination other than that device;" \
	"the station record keeps a hash of each blob, never the blob" \
	"The station treats every fuse as one-time programmable: it writes an ECC-protected fuse word in one operation and never again, and only a redundant word may take several writes" \
	"a retry or recovery never writes an ECC-protected word a second time."

# The fTPM's NV and identity keys are the stated exceptions to the OP-TEE storage rule.
has secure-world/architecture.md "Security constraints" \
	"This does not forbid the fTPM's persistent NV on development boards, which stay OEM open" \
	"The fTPM's own keys are not board keys: its endorsement key and any attestation key are the device's TPM identity"

# No key operation assumes the enclave's RNG started.
has secure-key-handling/architecture.md "Security constraints" \
	"No key operation assumes that the enclave's RNG was started" \
	"whether the enclave's key generation then waits for the RNG or fails safely is **unconfirmed** until a vendor document or a board test shows it." \
	"a failed or unknown state is a refusal."

# EK portability depends on chip-bound storage encryption; it is never asserted.
has device-lifecycle/architecture.md "Security constraints" \
	"Whether a copy of that storage carries the EK to another board depends on its encryption" \
	"The pinned i.MX 95 port has the enclave derive that key, but whether its value is unique to the device is **unconfirmed**" \
	"Copying the encrypted files is not the same as obtaining the decrypted seed"
dl=$(section "$DOCS/device-lifecycle/architecture.md" "Security constraints")
expect "device-lifecycle does not assert that a storage copy carries the EK" \
	test "${dl/"a copy of it carries the same EK to another board"/}" == "$dl"

# Negatives: each pin fails when its statement is dropped or weakened (scratch copies).
weakened() { # name, docs file, heading, old text, new text, pinned text
	local copy body
	copy=$(mktemp "$SCRATCH/doc.XXXXXX")
	python3 -I -c '
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if old not in s:
    sys.exit("weakened: %r is not in %s" % (old, src))
open(dst, "w", encoding="utf-8").write(s.replace(old, new))
' "$DOCS/$2" "$copy" "$4" "$5" || { fail "negative: $1: the edit changed nothing"; return; }
	body=$(section "$copy" "$3")
	if [ "${body/"$6"/}" == "$body" ]; then pass "negative: $1 is caught"; else fail "negative: $1 is not caught"; fi
}
SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT
weakened "N4 no longer a signature failure" boot-container/architecture.md "Security constraints" \
	"untouched | 2.1, as a signature failure |" "untouched | 2.1 |" \
	"| N4 | bits flipped in the signature only; structure, digests and SRK table untouched | 2.1, as a signature failure |"
weakened "N13 row dropped" boot-container/architecture.md "Security constraints" \
	"| N13 |" "| N99 |" "| N13 | as P1, O1 and O2 swapped, both correctly signed; container count unchanged; 2.1 and 2.3 must accept them | 2.2, as entries not matching the role |"
weakened "peer-key authentication dropped" oem-key-provisioning/key-import-tlv.md "Production prerequisites" \
	"independently of the station.**" "by the station.**" "**The peer key is authenticated independently of the station.**"
weakened "blob custody relaxed" oem-key-provisioning/architecture.md "Station safety rules" \
	"only the provisioning account can read a blob;" "any account can read a blob;" "only the provisioning account can read a blob;"
weakened "ECC one-write rule dropped" oem-key-provisioning/architecture.md "Station safety rules" \
	"it writes an ECC-protected fuse word in one" "it writes a fuse word in one" \
	"it writes an ECC-protected fuse word in one operation and never again,"
weakened "fTPM NV exception dropped" secure-world/architecture.md "Security constraints" \
	"This does not forbid the fTPM's persistent NV" "This forbids the fTPM's persistent NV" \
	"This does not forbid the fTPM's persistent NV on development boards, which stay OEM open"
weakened "RNG readiness assumed" secure-key-handling/architecture.md "Security constraints" \
	"No key operation assumes that the enclave's RNG was started" "Every key operation assumes that the enclave's RNG was started" \
	"No key operation assumes that the enclave's RNG was started"
weakened "EK portability made unconditional" device-lifecycle/architecture.md "Security constraints" \
	"board depends on its encryption" "board whatever its encryption" \
	"Whether a copy of that storage carries the EK to another board depends on its encryption"
weakened "unconfirmed uniqueness of the hardware unique key dropped" device-lifecycle/architecture.md "Security constraints" \
	", but whether its value is unique to the device is" "" \
	"but whether its value is unique to the device is **unconfirmed**"

# Each provisioning record carries a station signature by an HSM-held key over the
# whole record, the stated minimum; the envelope is go-trusted-platform's.
has oem-key-provisioning/architecture.md "Station safety rules" \
	"### The station record" \
	"The station signs each provisioning record with a station key held in an HSM. This signature is the minimum protection of a record." \
	"It covers the whole record: the station identity, the operator role, the outcome, the step times and every other field, not only any device evidence the record carries." \
	"A record without a valid station signature is not a provisioning record." \
	"The envelope format of the signature is go-trusted-platform's choice" \
	"Device-signed evidence, a trusted time-stamp and an append-only log can be added on top of it; none of them replaces it."
has oem-key-provisioning/record-format.md "Station signature" \
	"The station signs each record with a station key held in an HSM; that signature is the minimum protection of a record and covers the whole record" \
	"A record without a valid station signature is not a provisioning record." \
	"The signature envelope is not chosen: it is go-trusted-platform's."
weakened "station signature dropped" oem-key-provisioning/architecture.md "Station safety rules" \
	"- The station signs each provisioning record with a station key held in an HSM. This signature is the minimum" \
	"- This signature is the minimum" \
	"The station signs each provisioning record with a station key held in an HSM."
weakened "station key no longer in an HSM" oem-key-provisioning/architecture.md "Station safety rules" \
	"with a station key held in an HSM. This" "with a station key. This" \
	"The station signs each provisioning record with a station key held in an HSM."
weakened "station signature narrowed to the device evidence" oem-key-provisioning/architecture.md "Station safety rules" \
	"It covers the whole record: the station identity" "It covers the device evidence, not the station identity" \
	"It covers the whole record: the station identity, the operator role, the outcome"
weakened "station signature made optional" oem-key-provisioning/architecture.md "Station safety rules" \
	"A record without a valid" "A record with or without a valid" \
	"A record without a valid station signature is not a provisioning record."
weakened "record format drops the station signature" oem-key-provisioning/record-format.md "Station signature" \
	"The station signs each record with a station key held in an HSM; that" "That" \
	"The station signs each record with a station key held in an HSM"

# RPMB writes have a budget: the 32-bit write counter ends authenticated writes when
# exhausted, so audit-head updates are bounded or batched, counting the writes per
# object update over the product's service life.
has secure-key-handling/architecture.md "Security constraints" \
	"RPMB writes have a budget." \
	"The eMMC's RPMB write counter is 32 bits; once it is exhausted the device refuses every further authenticated write, and nothing in RPMB can be updated again." \
	"One update of an RPMB-backed object can take several authenticated writes" \
	"The budget counts, over the product's service life, the peak and average rate of RPMB object updates" \
	"times the authenticated writes per object update, and the total stays well below the counter's limit, with margin." \
	"Audit-head updates are therefore bounded in rate or batched, never one per audit record at signing rates." \
	"(its write amplification), the audit rate, the batch size, the product's service life and the endurance of the board's eMMC for the RPMB area are **unconfirmed**"
has secure-key-handling/architecture.md "Missing" \
	"**The RPMB write budget's inputs**"
weakened "RPMB budget dropped" secure-key-handling/architecture.md "Security constraints" \
	"- RPMB writes have a budget. The" "- The" "RPMB writes have a budget."
weakened "per-record audit-head updates allowed" secure-key-handling/architecture.md "Security constraints" \
	"in rate or batched, never one per audit record at signing rates." "once per audit record." \
	"Audit-head updates are therefore bounded in rate or batched, never one per audit record at signing rates."
weakened "writes per object update not counted" secure-key-handling/architecture.md "Security constraints" \
	") times the authenticated writes per object" ") per object" \
	"times the authenticated writes per object update"
weakened "service life left out of the budget" secure-key-handling/architecture.md "Security constraints" \
	"- The budget counts, over the product's service life, the" "- The budget counts, per day, the" \
	"The budget counts, over the product's service life"
weakened "exhausted counter treated as harmless" secure-key-handling/architecture.md "Security constraints" \
	"once it is exhausted the device refuses" "once it is exhausted the device wraps it and accepts" \
	"once it is exhausted the device refuses every further authenticated write"
weakened "write amplification marked as known" secure-key-handling/architecture.md "Security constraints" \
	"the RPMB area are **unconfirmed**" "the RPMB area are known" \
	"the endurance of the board's eMMC for the RPMB area are **unconfirmed**"

# Audit recovery verifies from a trusted genesis or checkpoint through the protected
# head; an incomplete frame at or before that head is tampering, and only one after
# the verified committed head may be dropped as a torn append.
has secure-key-handling/architecture.md "Security constraints" \
	"the chain is verified from a trusted starting point through the protected head" \
	"the genesis record, or a checkpoint kept in the same rollback-protected store as the head" \
	"A checkpoint that Linux can write is not a trusted starting point." \
	"The frame at the head's sequence number must hash to the head's value; matching only the last committed record is not enough." \
	"A structurally incomplete frame at or before the protected head is tampering" \
	"Only a structurally incomplete final frame after the verified committed head may be dropped as a torn append" \
	"A tail longer than the configured batch size is tampering."
skha=$(section "$DOCS/secure-key-handling/architecture.md" "Security constraints")
expect "secure-key-handling does not drop an incomplete last frame without the head boundary" \
	test "${skha/"a structurally incomplete last frame is dropped"/}" == "$skha"
weakened "incomplete frame before the head treated as torn" secure-key-handling/architecture.md "Security constraints" \
	"- A structurally incomplete frame at or before the protected head is tampering" \
	"- A structurally incomplete frame is a torn append" \
	"A structurally incomplete frame at or before the protected head is tampering"
weakened "torn-frame disposal not tied to the committed head" secure-key-handling/architecture.md "Security constraints" \
	"final frame after the verified committed head may be dropped" "final frame may be dropped" \
	"Only a structurally incomplete final frame after the verified committed head may be dropped as a torn append"
weakened "verification starts where Linux chooses" secure-key-handling/architecture.md "Security constraints" \
	"verified from a trusted starting point through the protected head" "verified from the last record" \
	"the chain is verified from a trusted starting point through the protected head"
weakened "head comparison dropped" secure-key-handling/architecture.md "Security constraints" \
	"The frame at the head's sequence number must hash to the head's value; matching" "Matching" \
	"The frame at the head's sequence number must hash to the head's value"

# auto= boots a machine on an event; it is not a low-power entry.
sm=$(section "$DOCS/system-manager-config/architecture.md" "Security constraints")
expect "system-manager-config does not call auto= a low-power entry" \
	test "${sm/"Automatic low-power entry"/}" == "$sm"

finish
