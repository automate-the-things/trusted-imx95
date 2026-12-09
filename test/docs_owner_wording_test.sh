#!/usr/bin/env bash
# The documents and comments name the owner wherever a sentence records an
# owner decision or waits for owner approval, and docs/SPEC.md keeps the
# owner's wording. A rewrite that turns "pending owner approval" into a plain
# "proposed", or an owner decision into a bare fact, fails here. Reads text
# only: no device, no network.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
fails=0

# flat FILE: the file with every run of whitespace turned into one space.
flat() { tr -s '[:space:]' ' ' <"$1"; }

# need FILE PHRASE: FILE (relative to the repository) carries PHRASE.
need() {
	local f=$ROOT/$1 text
	if [ ! -f "$f" ]; then
		echo "FAIL $1: missing"
		fails=$((fails + 1))
		return
	fi
	text=$(flat "$f")
	if [[ $text == *"$2"* ]]; then
		echo "ok   $1: $2"
	else
		echo "FAIL $1 lacks: $2"
		fails=$((fails + 1))
	fi
}

# docs/SPEC.md is the owner's text; these are its owner sentences.
need docs/SPEC.md "(RM00284 §2.4.2; owner decision 241)"
# \x28 is "(": a literal open bracket here makes test/no_lifecycle_close_test.sh
# join the lines below onto this one and match the U-Boot command needles.
need docs/SPEC.md $'The Cortex-A55 Linux side calls the HSM API \x28owner'

need docs/device-lifecycle/README.md "## Open questions for the owner"
need docs/device-lifecycle/README.md "Thirty-one questions, each the owner's to decide;"
need docs/device-lifecycle/architecture.md "Status: the owner's decision, cited; anything beyond it is proposed, pending owner approval."
need docs/ftpm/README.md "The SPEC.md row this file details was approved by the owner on 2026-11-21 (PR #138)."
need docs/ftpm/build.md "The owner has since accepted the EULA (2026-11-24, #14,"
need docs/hsm-self-defence/a55-self-defence-design.md "These are the owner's to answer. All provisional; none is answered here."
need docs/hsm-self-defence/a55-tamper-response-design.md "is for the owner to approve;"
need docs/oem-key-provisioning/architecture.md "**Station only (the owner's decision):**"
need docs/oem-key-provisioning/record-format.md "Owner question (proposed, pending owner approval):"
need docs/platform-image/build.md "Every setting below is a provisional default, pending the owner's answer on #14."
need docs/platform-image/build.md "Kernel hardening fragment Proposed, pending owner approval (#14)."
need docs/platform-image/emmc-layout.md "## Open questions These are the owner's to answer."
need docs/platform-image/xkmsd.md "Approved by the owner, 2026-11-25: the production configuration"
need docs/secure-key-handling/architecture.md "The owner decided that the Cortex-A55 Linux side calls the HSM API;"
need docs/secure-key-handling/client.md "**Decided by the owner (2026-11-24, option (c)).**"
# Plan 380's recommended answers, accepted by owner decision 1873, queue item 456,
# in the plan's own words: each pin holds the citation and the answer.
need docs/secure-key-handling/client.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): keep fail closed as the shipped default until B5 can run. Then choose between surfacing the reply's raw rating from the library and a vendor request; do not accept a bare success code as the acknowledgement."
need docs/secure-key-handling/client.md "So (b) is not taken: a bare success code is never the acknowledgement. After B5 the choice is between surfacing the raw rating and a vendor request, and that choice is still open."
need docs/secure-key-handling/client.md "## Delete is never rollback-protected (a gap accepted as reported)"
need docs/secure-key-handling/client.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): accept it as reported today (deleted, not rollback-protected, exit 1) and put the question to the vendor; add no second deletion route."
need docs/secure-key-handling/client.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): not until Q1 and Q7 are answered; the recipe stays opt-in."
need docs/secure-key-handling/client.md "accepted by the same decision: (a), as OQ4 recommends: a directory of its own on \`xkms-state\`, readable only by the account the library's storage daemon runs as (the answer names that account; OQ4 names \`xkmsd\`). Until the answer no image starts the daemon."
need docs/secure-key-handling/client.md "Q1 stays open in its second half (the choice after B5), so the client stays opt-in."
need docs/secure-key-handling/board-validation.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): yes, once, after B1 and B2. The public source reads the all-zero form as a query, and the shipped client already sends it before every generate, so no key can be generated on any board without it."
need docs/secure-key-handling/board-validation.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): yes, only after B3 shows no split is configured, with a probe built outside the image; it writes nothing to the eMMC and leaves nothing after a reboot. If B3 is not approved, B4 is not run."
need docs/secure-key-handling/board-validation.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): no. They stay with \`oem-key-provisioning\` at the provisioning station. B5 waits for a board the owner assigns for it."
need docs/secure-world/architecture.md "approved by the owner on 2026-11-21 (PR #138), settles the secure world's scope:"
need docs/secure-world/build.md "the owner has not chosen the BSP baseline (#14)."
need docs/system-manager-config/architecture.md "stays proposed, pending owner approval (#13)."
need docs/threat-model.md "owner decision 241, approved)."

# docs/owner-questions.md: "no page treats an option below as settled". A
# Security constraints line that states an open question's recommendation
# keeps its mark; dropping one turns the recommendation into a decision.
need docs/boot-container/architecture.md "Proposed, pending owner questions 27 and 28: the first release signs and does not encrypt"
need docs/boot-container/architecture.md "Proposed, pending owner questions 1 and 3: it is a security epoch, raised only for a security fix"
need docs/boot-container/architecture.md "Proposed, pending owner question 44: loading the M7 from Linux (remoteproc) or from a U-Boot command is rejected"
need docs/boot-container/architecture.md "Proposed, pending owner questions 2, 25 and 39: commits come from an owner-approved release step, are never scripted or automatic"
need docs/boot-container/architecture.md "Proposed, pending owner question 70: the closed build has no stored or writable environment, and a writable environment that can change the boot command is not a production setting."
need docs/boot-container/architecture.md "Proposed, pending owner question 72: the product U-Boot carries no fastboot, serial-download, fuse or storage-write commands"
need docs/platform-image/architecture.md "Proposed, pending owner question 70: a writable environment that can change the boot command is not a production setting."
need docs/platform-image/architecture.md "Proposed, pending owner question 72: the product U-Boot carries no fastboot, serial-download, fuse or storage-write commands"
need docs/secure-key-handling/architecture.md "Reprovisioning a board is a wipe, not a migration (proposed, pending owner question 219)."
need docs/secure-key-handling/architecture.md "nothing that feeds the derivation changes after the key is written (proposed, pending owner question 231)."
need docs/secure-key-handling/architecture.md "Whether it holds any key is owner question Q3 of the [plan](../plans/380.md#owner-questions), accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): no: it stays unused, and is held disabled if UM12527 §2.5 shows J4 can do that without rework."
need docs/secure-key-handling/architecture.md "2. Does the SE051 hold any key, and what is its role beside the enclave? Accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; Q3 of the [plan](../plans/380.md#owner-questions)): no: it stays unused, and is held disabled if UM12527 §2.5 shows J4 can do that without rework."
need docs/system-manager-config/architecture.md "stopped, suspended or not yet started (proposed, pending owner question 43)."
need docs/system-manager-config/architecture.md "No power-down of a mix whose enclave behaviour across it is unconfirmed (proposed, pending owner question 249)."

# Comments that carry an owner approval or decision.
need platform-image/conf/local.conf.template "# The owner accepted NXP's EULA for this project's builds on 2026-11-24 (#14)."
need platform-image/recipes-security/enclave-access/enclave-access.bb "reserving the enclave node for xkmsd (proposed, pending owner approval)\""
need secure-world/bsp.lock "PENDING OWNER APPROVAL: these are NXP's vendor defaults"
need system-manager/ap-s-grants.txt "# Proposed, pending owner approval. Checked by"

# No proposal in docs/ drops its approver: a bare "proposed, not yet approved"
# names nobody.
bare=$(cd "$ROOT" && git grep -l -i -e "not yet approved" -- docs platform-image secure-world system-manager || true)
if [ -z "$bare" ]; then
	echo "ok   no 'not yet approved' without the owner"
else
	echo "FAIL 'not yet approved' without the owner in: $bare"
	fails=$((fails + 1))
fi

if [ "$fails" -ne 0 ]; then
	echo "$fails failed"
	exit 1
fi
echo "all passed"
