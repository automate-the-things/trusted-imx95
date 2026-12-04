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
need docs/SPEC.md "The Cortex-A55 Linux side calls the HSM API (owner"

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
need docs/secure-world/architecture.md "approved by the owner on 2026-11-21 (PR #138), settles the secure world's scope:"
need docs/secure-world/build.md "the owner has not chosen the BSP baseline (#14)."
need docs/system-manager-config/architecture.md "stays proposed, pending owner approval (#13)."
need docs/threat-model.md "owner decision 241, approved)."

# Comments that carry an owner approval or decision.
need platform-image/conf/local.conf.template "# The owner accepted NXP's EULA for this project's builds on 2026-11-24 (#14)."
need platform-image/recipes-security/enclave-access/enclave-access.bb "for the xkmsd group (proposed, pending owner approval)\""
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
