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
# Plan 25's recommended answers, accepted by owner decision 1873, queue item 456,
# in the plan's own words: each pin holds the citation and the answer.
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written)"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): a trust anchor held by go-xkms's endorse-01 verifier, taken from the vendor out of band and pinned there; never supplied by the device and never fetched from a vendor service when verifying. Which key it is waits for the vendor's answer"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (a), versions 2 and 3, with the verifier's 16-byte nonce"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (a) with (d), and B3 (b): the factory's record of the EK is what the verifier trusts, the attestation and the EK are presented in one session, and the session alone is not proof"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (b), the nonce stays the verifier's and carries nothing else"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (a), ACME with \`device-attest-01\`; the choice is go-trusted-platform's"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (b), inside a RATS CMW; go-xkms and go-trusted-platform define the format (go-xkms #1521, go-trusted-platform #884), and the bundle here is offered to them as input"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): none until A2 is answered"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (a), scrap only, until its question 5 facts are confirmed"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (a), always"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (a), no key outlives its device, unless \`hsm-device-protocol\` needs migration"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (c), both, CRL first"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (b) if field return is allowed, otherwise (c)"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): (c), a runbook here plus a go-trusted-platform verb"
need docs/device-lifecycle/README.md "For E1 to E7 the accepted answer adds: nothing is scripted and a development board's life cycle is left as it is."
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): go-xkms and go-trusted-platform define the channel (go-xkms #1521, go-trusted-platform #884); this list gives none, and plan 25's is the one xkmsd already holds to go-xkms under \`hsm-device-protocol\`, with no second listener on the device"
need docs/device-lifecycle/README.md "accepted (owner decision 1873, queue item 456): no, as proposed here: it is the verifier's concern (A2)"
need docs/device-lifecycle/README.md "Decidable by the owner alone now: B4, B5, B7, B8, B9, B10, C5, and D2 as a scoping choice."
need docs/device-lifecycle/architecture.md "The device-side order below is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 25, O1). The evidence bundle stays a proposal until go-xkms and go-trusted-platform fix the format."
need docs/device-lifecycle/architecture.md "Owner question G1, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): no, the station's checklist does not record the enclave attestation as a precondition for closing; it is the verifier's concern (A2, the root, below)."
need docs/ftpm/README.md "The SPEC.md row this file details was approved by the owner on 2026-11-21 (PR #138)."
# \x28 for "(", as above: the bracket here closes on a later line of build.md only.
need docs/ftpm/build.md $'The owner has since accepted the EULA \x282026-11-24, #14,'
need docs/hsm-self-defence/a55-self-defence-design.md "These were the owner's to answer, and the owner has answered all six: the recommendation of each is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written)"
need docs/hsm-self-defence/a55-self-defence-design.md "the owner has accepted the recommended answer to each of its open questions (owner decision 1873, queue item 456)."
need docs/hsm-self-defence/a55-self-defence-design.md "Answer: accepted (owner decision 1873, queue item 456): (c) if the M7 can read it, otherwise (a)."
need docs/hsm-self-defence/a55-tamper-response-design.md "is for the owner to approve;"
need docs/hsm-self-defence/a55-tamper-response-design.md "The owner has answered questions 1 to 5: the recommendation of each is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written)"
need docs/hsm-self-defence/a55-tamper-response-design.md "except the answers to its open questions 1 to 5, accepted (owner decision 1873, queue item 456)."
need docs/hsm-self-defence/a55-tamper-response-design.md "Answer: open; no recommendation."
need docs/hsm-self-defence/ima.md "TPM anchor of the list, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): development boards stay in TPM-bypass"
need docs/hsm-self-defence/ima.md "Files read before the policy loads, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): the gap is accepted and kept documented."
need docs/oem-key-provisioning/architecture.md "**Station only (the owner's decision):**"
need docs/oem-key-provisioning/record-format.md "Owner question (proposed, pending owner approval):"
# Plan 381's recommended answers, accepted by owner decision 1873, queue item 456,
# in the plan's own words: each pin holds the citation and the answer.
need docs/oem-key-provisioning/architecture.md "\`make okp-policy-check\` as the row's audit tool is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 1): yes, once slice 2 is on main. Slice 2 is on main"
need docs/oem-key-provisioning/architecture.md "the answer is accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 2): not yet. Yes only after a reader who holds RM00284 Rev. 4.5 confirms from §3.20, §3.2.6.3 and §2.4.2 that such a run writes neither the key store's non-volatile storage nor a counter bit, and that it does not need the SRK hash fused."
need docs/oem-key-provisioning/architecture.md "SRK hash fuses on a development board, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 3): no. At the station only, after B1"
need docs/oem-key-provisioning/architecture.md "gives the revision and with it the hash width; the write needs the owner's recorded approval."
need docs/oem-key-provisioning/architecture.md "the counter fuse configuration, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 4): at the station only, once, with the owner's approval recorded in the trace as \`okp-policy-check\` requires; never on a development board."
# The question 5 pin starts after its subject: the subject's words are a pattern of
# test/no_lifecycle_close_test.sh.
need docs/oem-key-provisioning/architecture.md "close, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 5): the same session as the import, as the last step, after a read-only pre-close gate on the same boot."
need docs/oem-key-provisioning/architecture.md "the import before or after the close, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 6): before, in OEM open, with every warning a failure. To be revisited when the i.MX 95 Security Reference Manual is held; until then \`okp-policy-check\` keeps not checking the order."
need docs/oem-key-provisioning/architecture.md "RPMB key programming and eMMC boot-partition writes, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 7): RPMB key programming stays where the SPEC row puts it, after the close at the station, never on a development board. No step of this row writes the boot partitions."
need docs/oem-key-provisioning/architecture.md "whether a passed pre-close gate is a record the audit requires before the close, accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 381, question 8): yes, after the owner adopts or amends the checklist of key-ceremony-survey.md §6."
need docs/oem-key-provisioning/architecture.md "The owner adopted that checklist (owner decision 1881, queue item IM-2), so the answer is yes:"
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
# \x28 again, as above: with an open bracket that no bracket closes, the
# guard's bracket join would run on into the U-Boot command quotes below.
need docs/system-manager-config/architecture.md $'are the accepted configuration, plan 379\'s recommended answer \x28owner decision 1873, queue item 456'
# Plan 379's answers to Q1, Q2 and Q7, accepted by owner decision 1873, queue
# item 456, in the plan's own words: each pin holds the citation and the answer.
need docs/system-manager-config/architecture.md "\`M=0\` (the owner's answer to Q2 of [docs/plans/379.md](../plans/379.md), owner decision 1873, queue item 456)"
need docs/system-manager-config/architecture.md "keep the pinned release, \`lf-6.18.37-2.1.0\` | owner decision 1873, queue item 456 |"
# Plan 379's board steps run from RAM; item 457's microSD boot is observation
# only and never counts toward B1 or Q9's B1 to B4 (#818).
need docs/system-manager-config/architecture.md "Each step that counts loads its container into RAM over the serial download path and runs from RAM, as the plan's \"Board steps\" require: only such a run passes B1 (acceptance criterion 4 above) or counts toward Q9's B1 to B4."
need docs/system-manager-config/architecture.md "A run that boots the container from a removable microSD is observation only (owner decision 1873, queue item 457): it may be recorded, but it passes no board step and never counts toward Q9."
need docs/system-manager-config/build.md "| \`M=0\`, no debug monitor: the product image (the owner's answer to Q2 of [docs/plans/379.md](../plans/379.md), owner decision 1873, queue item 456);"
need docs/system-manager-config/build.md "The product monitor mode is \`M=0\` (the owner's answer to Q2 of [docs/plans/379.md](../plans/379.md), owner decision 1873, queue item 456); an \`M=2\` image is a development image."
need docs/system-manager-config/build.md "only the ranges it shows they read, never the whole secure window (the owner's answer to Q7, owner decision 1873, queue item 456); until then 0003 stays."
need docs/system-manager-config/monitor-check.md "The lock pins mode 0, no debug monitor, for the product image (the owner's answer to Q2 of [docs/plans/379.md](../plans/379.md), owner decision 1873, queue item 456; slice H1)."
need docs/system-manager-config/monitor-check.md "\`sm.lock\` pins \`sm_monitor_mode=0\`: the product image carries no debug monitor (the owner's answer to Q2 of [docs/plans/379.md](../plans/379.md), owner decision 1873, queue item 456)."
need docs/system-manager-config/m7-resource-ids.md "Patch 0002 (the removal of the M7's test grants) is settled: patches 0001 to 0004 are the accepted configuration (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; plan 379, Q1)."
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
need docs/secure-key-handling/architecture.md "Whether it holds any key is owner question Q3 of the [plan](../plans/380.md#owner-questions), accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written): no: it stays unused, and is held disabled if UM12527 §2.5 shows J4 can do that without rework."
need docs/secure-key-handling/architecture.md "2. Does the SE051 hold any key, and what is its role beside the enclave? Accepted (owner decision 1873, queue item 456: every recommendation of the board-row plans accepted as written; Q3 of the [plan](../plans/380.md#owner-questions)): no: it stays unused, and is held disabled if UM12527 §2.5 shows J4 can do that without rework."
need docs/system-manager-config/architecture.md "stopped, suspended or not yet started (proposed, pending owner question 43)."
need docs/system-manager-config/architecture.md "No power-down of a mix whose enclave behaviour across it is unconfirmed (proposed, pending owner question 249)."

# Q5: a PHY pin found in the design files is evidence, not approval; H2 waits
# for the owner to approve a specific PHY control for the M7 (#818).
need docs/system-manager-config/architecture.md "The plan's conditional work H2, which has no slice number, stays open: a PHY reset or enable pin that the board's design files name is evidence for a later owner decision, not approval. H2 starts only when the owner approves a specific PHY control for the M7 | owner decision 1873, queue item 456 |"

# avoid FILE PHRASE: FILE (relative to the repository) no longer carries PHRASE.
avoid() {
	local text
	text=$(flat "$ROOT/$1")
	if [[ $text == *"$2"* ]]; then
		echo "FAIL $1 still carries: $2"
		fails=$((fails + 1))
	else
		echo "ok   $1 drops: $2"
	fi
}
# The wording #818 replaced: microSD and RAM runs as equals, and a found PHY
# pin as the condition for H2 without the owner's approval.
avoid docs/system-manager-config/architecture.md "Each boots its container from a removable microSD or by serial download to RAM"
avoid docs/system-manager-config/architecture.md "when the board's design files name one, is the plan's conditional work H2"

# Comments that carry an owner approval or decision.
need platform-image/conf/local.conf.template "# The owner accepted NXP's EULA for this project's builds on 2026-11-24 (#14)."
need platform-image/recipes-security/enclave-access/enclave-access.bb "reserving the enclave node for xkmsd (proposed, pending owner approval)\""
need secure-world/bsp.lock "reach. # ACCEPTED (owner decision 1873, queue item 456): the vendor defaults and the # System Manager window's end. These are NXP's vendor defaults"
need secure-world/bsp.lock "inside it. # ACCEPTED (owner decision 1873, queue item 456): the vendor defaults and the # System Manager window's end. The script requires it"
need docs/secure-world/build.md "Accepted (owner decision 1873, queue item 456): the vendor defaults and the System Manager window's end; unverified against the SM configuration"
need docs/secure-world/board-check.md "accepted (owner decision 1873, queue item 456): only on a B2 boot with tee-supplicant storage on tmpfs; never on the board's own storage. \`xtest\` stays SKIP until such a run is captured"
need system-manager/ap-s-grants.txt "# Proposed, pending owner approval. Checked by"

# The RPMB key is not programmed and the owner has decided nothing about
# programming it. rpmb_open FILE: open question 1 of FILE (docs/ftpm/README.md
# or a copy) says "Open", not "Decided", and the NV-location paragraph's
# sentence says the programming is open; neither cites an owner decision or a
# queue item. Prints each failure; returns 1 on any.
rpmb_open() {
	local text entry sentence part bad=0
	text=$(flat "$1")
	if [[ $text != *'1. **RPMB key programming.'*'2. **fTPM TA source'* ]]; then
		echo "FAIL $1: no RPMB key programming entry"
		return 1
	fi
	if [[ $text != *'Programming the RPMB key is open:'* ]]; then
		echo "FAIL $1: no sentence saying RPMB key programming is open"
		return 1
	fi
	entry=${text#*'1. **RPMB key programming.'}
	entry=${entry%%'2. **fTPM TA source'*}
	sentence=${text#*'Programming the RPMB key is open:'}
	sentence=${sentence%%'. '*}
	if [[ $entry != *Open* || $entry == *Decided* ]]; then
		echo "FAIL $1: RPMB key programming entry is not open"
		bad=1
	fi
	for part in "$entry" "$sentence"; do
		part=${part,,}
		if [[ $part == *"queue item"* || $part == *"owner decision"* ]]; then
			echo "FAIL $1: RPMB key programming cites an owner decision:${part:0:120}"
			bad=1
		fi
	done
	return "$bad"
}
if rpmb_open "$ROOT/docs/ftpm/README.md"; then
	echo "ok   docs/ftpm/README.md: RPMB key programming open, no decision cited"
else
	fails=$((fails + 1))
fi

# Negative: the check refuses a copy with an invented citation put back into
# open question 1, or into the paragraph's sentence.
cite='(owner decision 1873, queue item 437)'
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
readme=$(flat "$ROOT/docs/ftpm/README.md")
for anchor in '1. **RPMB key programming.' 'Programming the RPMB key is open:'; do
	head=${readme%%"$anchor"*}
	tail=${readme#*"$anchor"}
	bent="$head$anchor${tail/'programs it.'/"programs it $cite."}"
	printf '%s\n' "$bent" >"$tmp/README.md"
	if [ "$bent" = "$readme" ]; then
		echo "FAIL negative fixture after '$anchor': citation not inserted"
		fails=$((fails + 1))
	elif rpmb_open "$tmp/README.md" >/dev/null; then
		echo "FAIL RPMB check accepts a citation after '$anchor'"
		fails=$((fails + 1))
	else
		echo "ok   RPMB check refuses a citation after '$anchor'"
	fi
done

# An owner decision carries its number and queue item, never a bare date.
# no_bare_date FILE: FILE has no "(owner, 20..", no "owner decided ... (20.."
# and no bracketed date. ob and cb are the brackets, written as \x28 and \x29
# for the reason given above. Prints the failure; returns 1 on one.
ob=$'\x28'
cb=$'\x29'
bare_date_re="[$ob]owner, 20|[Oo]wner('s)? deci[a-z]*[^.]{0,60}[$ob]20[0-9]{2}-|[$ob]20[0-9]{2}-[0-9]{2}-[0-9]{2}"
no_bare_date() {
	local text
	text=$(flat "$1")
	if [[ $text =~ $bare_date_re ]]; then
		echo "FAIL $1: owner cited by a bare date: ${BASH_REMATCH[0]}"
		return 1
	fi
}
if no_bare_date "$ROOT/docs/ftpm/README.md"; then
	echo "ok   docs/ftpm/README.md: no owner citation by bare date"
else
	fails=$((fails + 1))
fi

# Negative: the check refuses a copy of the README with each bare-date form
# put back: FROM|TO, FROM replaced by TO in the real text.
for pair in \
	"The \`ftpm\` row of SPEC.md sets the location:|The owner decided the location ${ob}2026-11-23${cb}:" \
	", as the SPEC.md row states.| ${ob}owner, 2026-11-25${cb}." \
	"The \`ftpm\` row of SPEC.md gives the board|By the owner's decision ${ob}2026-11-18${cb} the board has"; do
	from=${pair%%|*}
	to=${pair#*|}
	bent=${readme/"$from"/"$to"}
	printf '%s\n' "$bent" >"$tmp/README.md"
	if [ "$bent" = "$readme" ]; then
		echo "FAIL bare-date fixture '$to': not inserted"
		fails=$((fails + 1))
	elif no_bare_date "$tmp/README.md" >/dev/null; then
		echo "FAIL bare-date check accepts '$to'"
		fails=$((fails + 1))
	else
		echo "ok   bare-date check refuses '$to'"
	fi
done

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
