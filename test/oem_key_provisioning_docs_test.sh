#!/usr/bin/env bash
# The oem-key-provisioning row's text and its detail agree: docs/SPEC.md keeps
# every requirement the row states, and docs/oem-key-provisioning/
# architecture.md names the policy check and its integration target, marks the
# fuse write and the life-cycle close irreversible and owner-approved, and states that
# the close and provisioning run at the station only.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC="$ROOT/docs/SPEC.md"
ARCH="$ROOT/docs/oem-key-provisioning/architecture.md"

row=""
while IFS= read -r line; do
	[[ "$line" == "| oem-key-provisioning |"* ]] && row=$line
done <"$SPEC"
expect "SPEC.md has the oem-key-provisioning row" test -n "$row"

for want in \
	"key exchange, then the import of the wrapped key" \
	"(AN14861 §2, §5.2, §5.3; RM00284 §3.20, §3.2.6.3)" \
	"from OEM open to OEM closed through the enclave (RM00284 §3.23)" \
	"monotonic counter fuses are configured once (RM00284 §3.24)" \
	"IMX95RM and the i.MX 95 Security Reference Manual, both missing" \
	"the life cycle is closed only at the provisioning station, never on a development board" \
	"(oem-key-provisioning/architecture.md)"; do
	expect "SPEC row states: $want" test "${row/"$want"/}" != "$row"
done

arch=$(<"$ARCH")
arch=${arch//$'\n'/ } # the file wraps its lines; a phrase may span two
for want in \
	"scripts/okp-policy-check.py" "make integration-test-oem-key-provisioning" \
	"only after a \`key_exchange\` that succeeded earlier in the same run" \
	"acknowledged both the strict-operation flag and the monotonic-counter flag" \
	"each carry a recorded owner approval and run at most once" \
	"Irreversible. Needs the owner's explicit approval before it is run on any device." \
	"Programming the hash is the owner's decision alone." \
	"Every fuse write needs the owner's explicit, recorded approval" \
	"the life cycle is closed only at the provisioning station, never on a development board"; do
	expect "architecture.md states: $want" test "${arch/"$want"/}" != "$arch"
done

# ROADMAP.md names the row's issue: the entry says "issue #176" and no longer
# "no issue yet". The negative runs the same check on a copy without the pointer.
# The row's issue is the (#<n>) the SPEC row cites; the ROADMAP entry must name that same number.
row_issue=""
[[ "$row" =~ \(#([0-9]+)\) ]] && row_issue=${BASH_REMATCH[1]}
expect "SPEC row cites its issue as (#<n>)" test -n "$row_issue"
roadmap_names_issue() {
	local entry="" line
	while IFS= read -r line; do
		[[ "$line" == "- **oem-key-provisioning** "* ]] && entry=$line
	done <"$1"
	[[ -n "$row_issue" && -n "$entry" && "$entry" == *"issue #$row_issue "* && "$entry" != *"no issue yet"* ]]
}
expect "ROADMAP.md names the SPEC row's issue #$row_issue for oem-key-provisioning" roadmap_names_issue "$ROOT/ROADMAP.md"
noptr="$TMP_ROOT/ROADMAP.no-pointer.md"
while IFS= read -r line; do
	printf '%s\n' "${line/"issue #$row_issue"/no issue yet}"
done <"$ROOT/ROADMAP.md" >"$noptr"
roadmap_rejects_issue() { ! roadmap_names_issue "$1"; }
expect "negative: ROADMAP.md copy without the pointer is rejected" roadmap_rejects_issue "$noptr"
otherptr="$TMP_ROOT/ROADMAP.other-issue.md"
other_issue=$((row_issue + 1))
while IFS= read -r line; do
	[[ "$line" == "- **oem-key-provisioning** "* ]] && line=${line/"issue #$row_issue"/"issue #$other_issue"}
	printf '%s\n' "$line"
done <"$ROOT/ROADMAP.md" >"$otherptr"
expect "negative: ROADMAP.md copy naming another issue (#$other_issue) is rejected" roadmap_rejects_issue "$otherptr"

finish
