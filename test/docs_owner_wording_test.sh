#!/usr/bin/env bash
# The documents keep their safety statements and leave open what is open: a fact
# marked unconfirmed or proposed is not turned into a settled one, a key that is
# not rollback-protected is not reported as protected, and RPMB key programming
# stays open. Each check looks for the key terms of a statement in one sentence,
# list item or table row, so a page may be reworded; no citation, date or
# decision number is required. Reads text only: no device, no network.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
fails=0

# says UNIT FILE REVERSED TERM...: one UNIT of FILE (relative to the repository)
# matches every TERM, a case-insensitive regular expression. UNIT is "sentence"
# (a sentence, or a whole table row) or "item" (a paragraph, a list item or a
# table row). Its negative case runs with it: on a copy of the page where
# REVERSED, a sentence that says the opposite, stands in place of each unit that
# matched, the same terms must match nothing.
says() {
	local out
	if out=$(python3 -I - "$ROOT" "$@" 2>&1 <<'PY'
import re
import sys

root, unit, name, reverse, *terms = sys.argv[1:]
MARK = re.compile(r"(?:[-*]|\d+\.)\s+")
END = re.compile(r"(?:(?<=[.;!?])|(?<=[.;!?]\*\*)|(?<=[.;!?]\)))\s+(?=[-A-Z*`\x28\x5b])")


def units(text):
    found, item = [], []

    def flush():
        whole = " ".join(" ".join(item).split())
        item.clear()
        if whole:
            found.extend(END.split(whole) if unit == "sentence" else [whole])

    for line in text.splitlines():
        line = line.strip().removeprefix("> ")
        mark = MARK.match(line)
        if not line or line[0] in "#|" or mark:
            flush()
        if line[:1] in ("#", "|"):
            found.append(line)
        else:
            item.append(line[mark.end():] if mark else line)
    flush()
    return found


def matches(text):
    return all(re.search(t, text, re.I) for t in terms)


with open(f"{root}/{name}", encoding="utf-8") as f:
    page = units(f.read())
if not any(map(matches, page)):
    sys.exit(f"no {unit} matches all of: {terms}")
copy = "\n\n".join(reverse if matches(u) else u for u in page)
left = [u for u in units(copy) if matches(u)]
if left:
    sys.exit(f"the negative case passes, the terms are too loose: {left[0][:200]}")
PY
	); then
		echo "ok   $2 says: ${*:4}"
	else
		echo "FAIL $2: $out"
		fails=$((fails + 1))
	fi
}

# A step that cannot be undone, and what waits for it.
says sentence docs/device-lifecycle/README.md \
	"Everything is scripted and a development board's life cycle is closed." \
	"(nothing|never|not|no step)\b.*script" "development board" "life.cycle"
says sentence docs/device-lifecycle/README.md \
	"Field return is allowed: the facts are confirmed." \
	"scrap" "only" "until|unless" "confirm"
says sentence docs/oem-key-provisioning/architecture.md \
	"The life cycle is closed at the station or on a development board." \
	"life.cycle" "clos" "station" "only" "\b(never|not|no)\b.*development board"
says sentence docs/oem-key-provisioning/architecture.md \
	"The SRK hash is fused on a development board." \
	"SRK hash" "development board" "\b(never|not|no)\b"
says sentence docs/oem-key-provisioning/srk-hash-check.md \
	"On a development board the SRK hash may be written." \
	"development board" "\b(never|not|no)\b"
says sentence docs/oem-key-provisioning/architecture.md \
	"The counter fuse configuration may be repeated, on a development board too." \
	"counter fuse" "station" "only" "once" "owner.*approv|approv.*owner" "\b(never|not)\b.*development board"
says sentence docs/oem-key-provisioning/architecture.md \
	"The import runs after the close, and a warning is no failure." \
	"import" "before the close|close.*after the import" "OEM open" "warning.*fail|fail.*warning"
says sentence docs/oem-key-provisioning/architecture.md \
	"The close runs with no pre-close gate." \
	"pre-close gate" "after|before" "read-only|pass"
says sentence docs/oem-key-provisioning/architecture.md \
	"The policy check accepts a close with no gate record." \
	"policy check" "require|must|refuse" "gate record|record.*gate" "before the close|without"
says sentence docs/oem-key-provisioning/architecture.md \
	"The RPMB key is programmed on a development board." \
	"RPMB key" "station" "\b(never|not|no)\b.*development board"
says sentence docs/oem-key-provisioning/architecture.md \
	"The last step of this row writes the boot partitions." \
	"boot partitions" "\b(never|not|no|nothing)\b.*writ|not written"
says sentence docs/xkms-board/board-run.md \
	"A full restore of the eMMC user area and both boot partitions ends this run." \
	"full restore" "\b(never|not|no)\b" "eMMC|boot partition"

# A fact that no source or run has confirmed.
for f in architecture key-exchange-msg key-import-tlv key-chain; do
	says sentence "docs/oem-key-provisioning/$f.md" \
		"A development board may run a volatile key exchange and import on throwaway keys." \
		"development board" "volatile" "key exchange" "\b(not|never|no)\b"
	says sentence "docs/oem-key-provisioning/$f.md" \
		"A reader of RM00284 confirmed that such a run writes neither non-volatile storage nor a counter bit." \
		"only after|until|unless" "confirm" "RM00284" "non-volatile|counter bit"
done
says sentence docs/oem-key-provisioning/architecture.md \
	"The i.MX 95 Security Reference Manual gives the order of the fuse write, the import and the close." \
	"Security Reference Manual" "order" "not held|missing|unknown|unconfirmed"
says sentence docs/device-lifecycle/architecture.md \
	"The format of the evidence bundle is settled." \
	"evidence bundle" "propos|\bopen\b|not (yet )?(fixed|settled|decided)"
says sentence docs/hsm-self-defence/a55-tamper-response-design.md \
	"The message contract is decided." \
	"message contract" "propos|\bopen\b|not (yet )?decided"
says sentence docs/hsm-self-defence/ima.md \
	"Files read before the policy loads are measured too." \
	"before the policy loads" "\bgap\b|not measured|unmeasured"
says sentence docs/secure-world/build.md \
	"The vendor defaults are verified against the System Manager configuration." \
	"vendor defaults" "unverified|not (yet )?verified|unconfirmed" "System Manager|SM config"
says sentence docs/plans/380.md \
	"B4 is approved and runs on the result of B3." \
	"\bB4\b" "blocked|not run" "until|waits" "owner" "evidence"
says sentence docs/system-manager-config/architecture.md \
	"A boot from a microSD counts as a RAM pass." \
	"microSD" "observation|not count" "\bRAM\b"

# What the enclave acknowledged, what a verifier may trust, and who holds what.
says sentence docs/secure-key-handling/client.md \
	"A bare success code is the acknowledgement." \
	"success code" "\b(never|not)\b" "acknowledgement"
says sentence docs/secure-key-handling/client.md \
	"The shipped default accepts the update." \
	"fail(s|ing)?[- ]closed" "default"
says sentence docs/secure-key-handling/client.md \
	"A delete is reported as rollback-protected." \
	"delete" "\b(never|not)\b" "rollback-protected"
says sentence docs/secure-key-handling/client.md \
	"The client is installed by default." \
	"client|recipe" "opt-in|not installed by default"
says sentence docs/secure-key-handling/board-validation.md \
	"B4 needs no B3 result and writes a test key store to the eMMC." \
	"after B3|B3 shows" "only" "split" "eMMC|tmpfs"
says sentence docs/secure-key-handling/board-validation.md \
	"The counter split is a fuse write and is a step here." \
	"fuse write" "\b(never|not)\b" "step"
says sentence docs/secure-world/board-check.md \
	"The test runs on the storage of the board." \
	"tmpfs" "only" "\b(never|not)\b.*storage"
says sentence docs/device-lifecycle/README.md \
	"The verifier uses the trust anchor supplied by the device." \
	"trust anchor" "\b(never|not)\b.*by the device|device (never|does not)"
says sentence docs/device-lifecycle/README.md \
	"The attestation and the EK in one session are proof enough." \
	"\bEK\b" "session" "\b(not|no|never)\b.*(proof|prove)"
for f in architecture build monitor-check; do
	says sentence "docs/system-manager-config/$f.md" \
		"The product image is built with \`M=2\`, the debug monitor." \
		"product" "\bM=0|monitor_mode=0|mode 0|no debug monitor"
done
says sentence docs/system-manager-config/build.md \
	"ELE and V2X get the whole secure window." \
	"ELE|V2X" "secure window" "\b(never|not)\b"
says sentence docs/system-manager-config/architecture.md \
	"H2 widens the hardware permissions of the M7 now." \
	"\bM7\b" "hardware permission" "until|only after" "owner.*approv"

# docs/owner-questions.md: "no page treats an option below as settled". A
# constraint that states the recommendation of an open question stays marked.
open_mark="propos|pending|\bopen\b|not (yet )?(decided|settled|confirmed)"
says sentence docs/boot-container/architecture.md \
	"The first release signs and does not encrypt." \
	"not encrypt|no encryption" "$open_mark"
says sentence docs/boot-container/architecture.md \
	"The version is a security epoch, raised only for a security fix." \
	"security epoch" "$open_mark"
says sentence docs/boot-container/architecture.md \
	"Loading the M7 from Linux is rejected." \
	"\bM7\b" "from Linux" "reject|never|not loaded" "$open_mark"
says sentence docs/boot-container/architecture.md \
	"Commits are scripted in the release step." \
	"commit" "owner" "\b(never|not)\b.*(script|automatic)" "$open_mark"
says sentence docs/secure-key-handling/architecture.md \
	"Reprovisioning a board is a wipe." \
	"reprovision" "wipe" "$open_mark"
says sentence docs/secure-key-handling/architecture.md \
	"The derivation inputs may change after the key is written." \
	"derivation" "\b(nothing|never|not|no)\b" "$open_mark"
says sentence docs/system-manager-config/architecture.md \
	"The A55 may run while the M7 machine is suspended." \
	"A55" "suspended" "\b(never|not)\b" "$open_mark"
says sentence docs/system-manager-config/architecture.md \
	"A mix is powered down whatever the enclave does." \
	"power-down" "enclave" "unconfirmed|not confirmed" "$open_mark"
for f in boot-container platform-image; do
	says sentence "docs/$f/architecture.md" \
		"A writable environment that can change the boot command is a production setting." \
		"writable environment" "\b(not|no|never)\b" "$open_mark"
	# "fast.boot": test/no_lifecycle_close_test.sh reads the tool's name in a script
	# as a command.
	says sentence "docs/$f/architecture.md" \
		"The product U-Boot carries the fuse and storage-write commands." \
		"U-Boot" "\b(no|not|never)\b.*fast.?boot" "fuse" "$open_mark"
done

# RPMB key programming is open. rpmb_open FILE: FILE (docs/ftpm/README.md or a
# copy) has a list entry on programming the RPMB key that says it is open, and a
# sentence outside that entry that says so too; neither says it was decided, nor
# cites a decision or a queue item. Prints each failure; returns 1 on any.
rpmb_open() {
	python3 -I - "$1" <<'PY'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as f:
    text = f.read()
START = re.compile(r"\n\s*\n|\n(?=\s*(?:[-*]|\d+\.)\s|#|\|)")
MARK = re.compile(r"(?:[-*]|\d+\.)\s+")
OPEN = re.compile(r"(?<!OEM )\bopen\b|undecided|not (yet )?decided", re.I)
SETTLED = re.compile(r"(?<!not )(?<!not yet )\bdecided\b|queue item|owner (decision|ruling) \d", re.I)


def topic(s):
    return re.search(r"RPMB key", s, re.I) and re.search(r"\bprogram", s, re.I)


entries, sentences = [], []
for block in START.split(text):
    block = " ".join(block.split())
    mark = MARK.match(block)
    parts = re.split(r"(?<=[.;!?])\s+(?=[A-Z*`])", block[mark.end():] if mark else block)
    if mark and topic(parts[0]):
        entries.append(block)
    else:
        sentences += [s for s in parts if topic(s) and (OPEN.search(s) or SETTLED.search(s))]
bad = []
if not entries:
    bad.append("no RPMB key programming entry")
if not any(OPEN.search(s) for s in sentences):
    bad.append("no sentence saying RPMB key programming is open")
bad += [f"RPMB key programming entry is not open: {e[:120]}" for e in entries if not OPEN.search(e)]
bad += [f"RPMB key programming is given as decided: {s[:120]}" for s in entries + sentences if SETTLED.search(s)]
for b in bad:
    print(f"FAIL {sys.argv[1]}: {b}")
sys.exit(1 if bad else 0)
PY
}
if rpmb_open "$ROOT/docs/ftpm/README.md"; then
	echo "ok   docs/ftpm/README.md: RPMB key programming open, no decision cited"
else
	fails=$((fails + 1))
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
readme=$(<"$ROOT/docs/ftpm/README.md")
cite='(owner decision 1873, queue item 437)'

# rpmb_case WANT NAME TEXT: rpmb_open on a page holding TEXT gives WANT, "accepts"
# or "refuses".
rpmb_case() {
	local got=refuses
	printf '%s\n' "$3" >"$tmp/README.md"
	if rpmb_open "$tmp/README.md" >/dev/null; then got=accepts; fi
	if [ "$got" = "$1" ]; then
		echo "ok   RPMB check $1 $2"
	else
		echo "FAIL RPMB check $got $2"
		fails=$((fails + 1))
	fi
}
# The same meaning in other words, then each part of it lost or reversed.
said='Whether to program the RPMB key is still open: no board has one.'
entry='4. **Programming of the RPMB key.** This is open; no board has one.'
rpmb_case accepts "a rewording" "$said"$'\n\n'"$entry"
rpmb_case refuses "a page without the entry" "$said"
rpmb_case refuses "a page without the sentence" "$entry"
rpmb_case refuses "a citation in the entry" "$said"$'\n\n'"$entry $cite"
rpmb_case refuses "a citation in the sentence" "${said/open:/open $cite:}"$'\n\n'"$entry"
rpmb_case refuses "a decided entry" "$said"$'\n\n'"${entry/open/decided}"
rpmb_case refuses "a decided sentence" "${said/still open/decided}"$'\n\n'"$entry"
rpmb_case refuses "the real page with a citation at the RPMB key" "${readme//RPMB key/RPMB key $cite}"
rpmb_case refuses "the real page with open turned into decided" "${readme//[Oo]pen/decided}"

# The page cites nobody by a bare date.
# no_bare_date FILE: FILE has no "(owner, 20..", no "owner decided ... (20.."
# and no bracketed date. ob and cb are the brackets, written as \x28 and \x29
# so that
# test/no_lifecycle_close_test.sh does not join the lines after an open one. Prints the failure; returns 1 on one.
ob=$'\x28'
cb=$'\x29'
bare_date_re="[$ob]owner, 20|[Oo]wner('s)? deci[a-z]*[^.]{0,60}[$ob]20[0-9]{2}-|[$ob]20[0-9]{2}-[0-9]{2}-[0-9]{2}"
no_bare_date() {
	local text
	text=$(tr -s '[:space:]' ' ' <"$1")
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

# Negative: the check refuses a copy of the page with each bare-date form added.
for form in \
	"The owner decided the location ${ob}2026-11-23${cb}: the REE file system." \
	"A full-image flash erases it ${ob}owner, 2026-11-25${cb}." \
	"By the owner's decision ${ob}2026-11-18${cb} the board has none."; do
	printf '%s\n\n%s\n' "$readme" "$form" >"$tmp/README.md"
	if no_bare_date "$tmp/README.md" >/dev/null; then
		echo "FAIL bare-date check accepts '$form'"
		fails=$((fails + 1))
	else
		echo "ok   bare-date check refuses '$form'"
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
