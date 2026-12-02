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

# auto= boots a machine on an event; it is not a low-power entry.
sm=$(section "$DOCS/system-manager-config/architecture.md" "Security constraints")
expect "system-manager-config does not call auto= a low-power entry" \
	test "${sm/"Automatic low-power entry"/}" == "$sm"

finish
