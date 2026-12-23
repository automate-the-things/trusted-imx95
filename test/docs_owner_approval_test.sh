#!/usr/bin/env bash
# Irreversible steps (a fuse write such as the SRK hash or the counter fuses, the
# life-cycle close, the RPMB key, a permanent board rework) are the owner's to
# approve, and the documents must say so. A sentence that asks for approval of
# such a step without naming the owner leaves the approving authority open, so an
# operator could read any recorded approval as enough. This test fails on such a
# sentence anywhere under docs/, and checks that the pages still say such a step
# is irreversible or a fuse write, needs the owner, and is not scripted.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# unowned FILE...: prints each sentence that asks for approval of an
# irreversible step and does not name the owner.
unowned() {
	python3 -I - "$@" <<'EOF'
import re
import sys

STEP = re.compile(
    r"irreversib|one-time|one-way|fuse|life[- ]cycle (close|move)|closing the life cycle"
    r"|OEM\sclos|RPMB (authentication )?key|SRK hash|rework|permanent",
    re.I,
)
# A sentence ends at . ; ! or ? before a capital, a mark or a list dash; a table
# cell ends at a pipe. \x28 and \x5b are an open paren and an open bracket.
SPLIT = re.compile(r"(?<=[.;!?])\s+(?=[-A-Z*`|\x28\x5b])|\s\|\s")
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as f:
        text = " ".join(f.read().split())
    for s in SPLIT.split(text):
        if STEP.search(s) and re.search(r"approv", s, re.I) and not re.search(r"\bowner", s, re.I):
            print(f"{path}: {s[:200]}")
EOF
}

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
		pass "$2 says: ${*:4}"
	else
		fail "$2" "$out"
	fi
}

mapfile -t docs < <(find "$ROOT/docs" -name '*.md' -type f | LC_ALL=C sort)
expect "docs/ has documents to check" test "${#docs[@]}" -gt 0
out=$(unowned "${docs[@]}")
expect "every approval of an irreversible step under docs/ names the owner" test -z "$out"
[ -z "$out" ] || printf '%s\n' "$out" >&2

arch=docs/oem-key-provisioning/architecture.md
says sentence docs/oem-key-provisioning/srk-hash-check.md \
	"The station operator decides when to fuse the SRK hash." \
	"SRK hash" "owner.*(approv|decision)|approv.*owner"
says item docs/oem-key-provisioning/srk-hash-check.md \
	"The SRK hash is written by the script below." \
	"SRK hash" "owner" "not scripted|never scripted|no command"
says sentence "$arch" \
	"This row waits for nobody." \
	"\brow\b" "blocked|waits" "owner.*(approv|decision)|approv.*owner"
says item "$arch" \
	"Closing the life cycle can be undone and needs no approval." \
	"clos(e|es|ing) the life.cycle" "irreversib|one-(time|way)|cannot be undone" "owner.*(approv|decision)|approv.*owner"
says item "$arch" \
	"Configuring the counters is a fuse write that any operator may run." \
	"counter" "fuse write" "irreversib|one-(time|way)|cannot be undone" "owner.*(approv|decision)|approv.*owner"
says sentence "$arch" \
	"The station script programs the RPMB key." \
	"RPMB key" "owner" "\b(nothing|never|not|no)\b.*(perform|script|program|run)"
says sentence "$arch" \
	"Programming the hash is up to the station operator." \
	"\bhash\b" "program|writ|fus" "owner.*(approv|decision)|approv.*owner"
says sentence "$arch" \
	"\`counter_fuse_config\` needs no approval and may be repeated." \
	"counter_fuse_config" "owner.*(approv|decision)|approv.*owner" "\bonce\b"
says sentence "$arch" \
	"| Counter fuses | Yes: fuse write |" \
	"^\|" "\bno\b" "fuse write" "owner.*(approv|decision)|approv.*owner"
says sentence "$arch" \
	"| Closing | Yes, on any board |" \
	"^\|" "\bno\b" "clos" "owner.*(approv|decision)|approv.*owner"
says sentence "$arch" \
	"Every fuse write runs on any board, on the word of its operator." \
	"(every|any|each|no) fuse write" "owner.*(approv|decision)|approv.*owner" "station"

says sentence docs/ftpm/README.md \
	"The RPMB key can be programmed again at any time." \
	"RPMB key" "irreversib|one-(time|way)|cannot be undone" "owner"
says sentence docs/platform-image/emmc-layout.md \
	"The RPMB key can be programmed again at any time." \
	"program" "irreversib|one-(time|way)|cannot be undone" "owner"
says sentence docs/secure-world/build.md \
	"The build programs the RPMB key." \
	"RPMB" "irreversib|one-(time|way)|cannot be undone" "owner"
says sentence docs/threat-model.md \
	"Any such restriction is a fuse write and is planned." \
	"fuse write" "owner.*(approv|decision)|approv.*owner"
says item docs/hsm-self-defence/README.md \
	"A permanent hardware change is made when the row needs it." \
	"permanent" "fuse write" "\b(no|never|not)\b" "owner.*(approv|decision)|approv.*owner"
says sentence docs/device-lifecycle/decommission-runbook.md \
	"The runbook is scripted." \
	"\b(not|never|nothing)\b.*script" "owner.*approv"
says sentence docs/device-lifecycle/decommission-runbook.md \
	"A board is called sanitised once its RPMB is unused." \
	"RPMB" "sanitised" "\bnot\b" "until" "owner"
says sentence docs/device-lifecycle/decommission-runbook.md \
	"This runbook wipes the RPMB." \
	"RPMB" "owner" "\b(nothing|never|not|no)\b" "program|wipe"
says item docs/device-lifecycle/decommission-runbook.md \
	"Field return is a one-way chip move; the steps for it follow." \
	"one-way|irreversib" "owner" "\b(no|not|never)\b.*(instruction|script)"

# Negatives, on scratch copies: the SRK rule with its approver dropped, and the
# station's fuse-write rule with the owner removed, are both reported.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
tr -s '[:space:]' ' ' <"$ROOT/docs/oem-key-provisioning/srk-hash-check.md" >"$scratch/srk.md"
srk=$(<"$scratch/srk.md")
printf '%s\n' "${srk/"is the owner's decision alone."/needs explicit, recorded approval.}" >"$scratch/srk.md"
expect "negative: the SRK edit changed the copy" test "$(<"$scratch/srk.md")" != "$srk"
expect "negative: an SRK rule with no approver is reported" test -n "$(unowned "$scratch/srk.md")"

tr -s '[:space:]' ' ' <"$ROOT/docs/oem-key-provisioning/architecture.md" >"$scratch/arch.md"
arch=$(<"$scratch/arch.md")
printf '%s\n' "${arch/"needs the owner's explicit, recorded approval"/needs explicit, recorded approval}" >"$scratch/arch.md"
expect "negative: the fuse-write edit changed the copy" test "$(<"$scratch/arch.md")" != "$arch"
expect "negative: a fuse-write rule with no approver is reported" test -n "$(unowned "$scratch/arch.md")"

finish
