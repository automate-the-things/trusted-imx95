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
# Plan 381's recommended answers, accepted by owner decision 1873, queue item 456,
# in the plan's own words: each pin holds the citation and the answer.
need docs/oem-key-provisioning/architecture.md "\`make okp-policy-check\` as the row's audit tool is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 1): yes, once slice 2 is on main. Slice 2 is on main"
need docs/oem-key-provisioning/architecture.md "the answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 2): not yet. Yes only after a reader who holds RM00284 Rev. 4.5 confirms from §3.20, §3.2.6.3 and §2.4.2 that such a run writes neither the key store's non-volatile storage nor a counter bit, and that it does not need the SRK hash fused."
need docs/oem-key-provisioning/architecture.md "SRK hash fuses on a development board, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 3): no. At the station only, after B1"
need docs/oem-key-provisioning/architecture.md "gives the revision and with it the hash width; the write needs the owner's recorded approval."
need docs/oem-key-provisioning/architecture.md "the counter fuse configuration, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 4): at the station only, once, with the owner's approval recorded in the trace as \`okp-policy-check\` requires; never on a development board."
need docs/oem-key-provisioning/architecture.md "the life-cycle close, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 5): the same session as the import, as the last step, after a read-only pre-close gate on the same boot."
need docs/oem-key-provisioning/architecture.md "the import before or after the close, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 6): before, in OEM open, with every warning a failure. To be revisited when the i.MX 95 Security Reference Manual is held; until then \`okp-policy-check\` keeps not checking the order."
need docs/oem-key-provisioning/architecture.md "RPMB key programming and eMMC boot-partition writes, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 7): RPMB key programming stays where the SPEC row puts it, after the close at the station, never on a development board. No step of this row writes the boot partitions."
need docs/oem-key-provisioning/architecture.md "whether a passed pre-close gate is a record the audit requires before the close, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 8): yes, after the owner adopts or amends the checklist of key-ceremony-survey.md §6."
need docs/oem-key-provisioning/architecture.md "no adoption or amendment of that checklist by the owner is recorded."
need docs/oem-key-provisioning/architecture.md "The station order is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, questions 4 to 6): the import runs before the close, in OEM open, with every warning a failure;"
need docs/oem-key-provisioning/architecture.md "the i.MX 95 Security Reference Manual is not held. The accepted station order stands beside this gap (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 6):"
need docs/oem-key-provisioning/architecture.md "Programming the hash is the owner's decision alone. The write needs the owner's recorded approval; on a development board it is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 3): no."
need docs/oem-key-provisioning/srk-hash-check.md "The write needs the owner's recorded approval. On a development board it is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 3): no. At the station only, after B1"
need docs/oem-key-provisioning/key-exchange-msg.md "On whether a development board may run a volatile key exchange and import on throwaway keys, the answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 2): not yet. Yes only after a reader who holds RM00284 Rev. 4.5 confirms from §3.20, §3.2.6.3 and §2.4.2"
need docs/oem-key-provisioning/key-import-tlv.md "On whether a development board may run a volatile key exchange and import on throwaway keys, the answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 2): not yet. Yes only after a reader who holds RM00284 Rev. 4.5 confirms from §3.20, §3.2.6.3 and §2.4.2"
need docs/oem-key-provisioning/key-chain.md "a device run would use a volatile import. On whether a development board may run a volatile key exchange and import on throwaway keys, the answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 2): not yet."
need docs/platform-image/build.md "Every setting below is a provisional default, pending the owner's answer on #14."
need docs/platform-image/build.md "Kernel hardening fragment Proposed, pending owner approval (#14)."
need docs/platform-image/emmc-layout.md "## Open questions These are the owner's to answer."
need docs/platform-image/xkmsd.md "Approved by the owner, 2026-11-25: the production configuration"
need docs/secure-key-handling/architecture.md "The owner decided that the Cortex-A55 Linux side calls the HSM API;"
need docs/secure-key-handling/client.md "**Decided by the owner (2026-11-24, option (c)).**"
need docs/secure-world/architecture.md "approved by the owner on 2026-11-21 (PR #138), settles the secure world's scope:"
need docs/secure-world/build.md "the owner has not chosen the BSP baseline (#14)."
# \x28 again, as above: with an open bracket that no bracket closes, the
# guard's bracket join would run on into the U-Boot command quotes below.
need docs/system-manager-config/architecture.md $'are the accepted configuration, plan 379\'s recommended answer \x28owner decision 1873, queue item 456'
need docs/threat-model.md "owner decision 241, approved)."
need docs/xkms-board/board-run.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): a full restore (the eMMC user area and both boot partitions) is not a step of this run."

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
