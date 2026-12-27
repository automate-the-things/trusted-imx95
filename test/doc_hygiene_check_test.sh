#!/usr/bin/env bash
# Tests scripts/doc-hygiene-check.py: for each rule a fixture tree that passes
# and one that fails, then the repository's own pages. The fixtures are built
# at run time in a temporary directory; the words, hosts, addresses and paths
# they hold are assembled from parts, so this file names none of them whole.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CHECK="$ROOT/scripts/doc-hygiene-check.py"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

# fixture <name> <relative path> <line>: a tree with one clean doc and the given file.
fixture() {
	local dir="$TMP/$1"
	mkdir -p "$dir/docs/sub" "$(dirname "$dir/$2")"
	printf '# Design\n\nThe control plane is described here.\n' >"$dir/docs/sub/clean.md"
	printf '%s\n' "$3" >"$dir/$2"
	printf '%s' "$dir"
}

# expect <description> <want rc> <want text or empty> <tree>
expect() {
	local out rc=0
	out=$(python3 "$CHECK" "$4" 2>&1) || rc=$?
	if [[ $rc -ne $2 ]]; then
		bad "$1: exit $rc, want $2: $out"
	elif [[ -n $3 && $out != *"$3"* ]]; then
		bad "$1: output lacks '$3': $out"
	else
		ok "$1"
	fi
}

ruling="rul""ing"
tenant="Ten""ant"
lane="la""ne"
owner_item="owner ""item"
owner_decision="owner ""decision"
queue_item="queue ""item"
survey="-sur""vey.md"
home="/ho""me/"
net_ip=$(printf '%d.%d.%d.%d' 10 1 2 3)
doc_ip=$(printf '%d.%d.%d.%d' 192 0 2 7)
host_suffix="inter""nal"

# A clean tree passes.
expect "a clean tree passes" 0 "doc-hygiene-check: OK" "$(fixture clean docs/a.md 'Plain design text.')"

# Rule 1: survey notes.
expect "a design note passes" 0 "OK" "$(fixture s-pass docs/sub/options.md 'Options compared.')"
expect "a survey note fails" 1 "a survey note" "$(fixture s-fail "docs/sub/boot$survey" 'Notes.')"

# Rule 2: process wording, outside docs/SPEC.md and docs/plans/.
expect "process wording in SPEC.md passes" 0 "OK" "$(fixture w-spec docs/SPEC.md "Decided by $ruling 1.")"
expect "process wording in docs/plans/ passes" 0 "OK" "$(fixture w-plan docs/plans/365.md "This $lane wrote it.")"
expect "the same word outside docs/plans/ fails" 1 "process wording: lane" "$(fixture w-noplan docs/planning.md "This $lane wrote it.")"
expect "docs/plans/ still gets the host check" 1 "an IP address" "$(fixture w-plan-ip docs/plans/365.md "Connect to $net_ip.")"
expect "a near word passes (plane, lanes)" 0 "OK" "$(fixture w-pass docs/b.md "The data plane and two PCIe ${lane}s.")"
expect "the word ruling fails" 1 "process wording: ruling" "$(fixture w-ruling docs/b.md "Per $ruling 12.")"
expect "a capitalised Ruling fails" 1 "process wording: ruling" "$(fixture w-ruling2 docs/b.md "R${ruling:1} 12 applies.")"
expect "the word Tenant fails" 1 "process wording: Tenant" "$(fixture w-tenant docs/b.md "The $tenant asked.")"
expect "the word lane fails" 1 "process wording: lane" "$(fixture w-lane docs/sub/c.md "This $lane wrote it.")"
expect "owner item fails" 1 "process wording: owner item" "$(fixture w-item docs/b.md "See $owner_item 3.")"
expect "owner decision with a number fails" 1 "process wording: owner decision number" "$(fixture w-decision docs/b.md "Accepted, $owner_decision 12.")"
expect "queue item with a number fails" 1 "process wording: queue item number" "$(fixture w-queue docs/b.md "Accepted, $queue_item 12.")"
expect "queue items with numbers fails" 1 "process wording: queue item number" "$(fixture w-queues docs/b.md "Accepted, ${queue_item}s 12 and 13.")"
expect "owner item with two spaces fails" 1 "process wording: owner item" "$(fixture w-item2 docs/b.md "See ${owner_item/ /  } 3.")"
expect "owner decision with two spaces fails" 1 "process wording: owner decision number" "$(fixture w-decision2 docs/b.md "Accepted, ${owner_decision/ /  } 12.")"
expect "queue item with two spaces fails" 1 "process wording: queue item number" "$(fixture w-queue2 docs/b.md "Accepted, ${queue_item/ /  } 12.")"
expect "a phrase with two spaces, over two lines, fails on its first line" 1 "docs/b.md:1: process wording: queue item number" \
	"$(fixture w-split docs/b.md "Accepted, ${queue_item/ /  }"$'\n'"12 applies.")"
expect "an owner who decides passes" 0 "OK" "$(fixture w-decides docs/b.md "The owner decides this; it is an $owner_decision.")"
expect "README.md at the root is read" 1 "README.md:1: process wording: owner decision number" "$(fixture w-readme README.md "Accepted, $owner_decision 12.")"
expect "ROADMAP.md at the root is read" 1 "ROADMAP.md:1: process wording: queue item number" "$(fixture w-roadmap ROADMAP.md "Accepted, $queue_item 12.")"
expect "a finding names file and line" 1 "docs/b.md:1:" "$(fixture w-line docs/b.md "The $tenant asked.")"

# Rule 3: internal hosts and IP literals.
expect "a public host passes" 0 "OK" "$(fixture h-pass docs/b.md 'See https://example.com/x.')"
expect "a documentation-range address passes" 0 "OK" "$(fixture h-doc docs/b.md "Connect to $doc_ip.")"
expect "an internal host fails" 1 "internal host" "$(fixture h-int docs/b.md "Use box.lab.$host_suffix for it.")"
expect "a single-label URL host fails" 1 "internal (single-label) host" "$(fixture h-url docs/b.md "Fetch https://buildbox/x.")"
expect "an IP literal fails" 1 "an IP address" "$(fixture h-ip docs/b.md "Connect to $net_ip.")"

# Rule 4: /home paths.
expect "another absolute path passes" 0 "OK" "$(fixture p-pass docs/b.md 'Data lives in /srv/data.')"
expect "a /home path fails" 1 "a /home path" "$(fixture p-home docs/b.md "Copy it from ${home}someone/x.")"

# Usage.
expect "no argument is a usage error" 2 "usage:" ""
mkdir -p "$TMP/nodocs"
expect "a tree without docs/ is refused" 2 "no docs/ directory" "$TMP/nodocs"

# The two agent files hold the same text. cmp also fails when one is missing.
agent_files_same() { cmp -- "$1/CLAUDE.md" "$1/AGENTS.md" >/dev/null 2>&1; }
if agent_files_same "$ROOT"; then ok "CLAUDE.md and AGENTS.md are the same"; else bad "CLAUDE.md and AGENTS.md differ, or one is missing"; fi
mkdir -p "$TMP/agents"
printf 'one\n' >"$TMP/agents/CLAUDE.md"
if agent_files_same "$TMP/agents"; then bad "a missing agent file is not seen"; else ok "a missing agent file is seen"; fi
printf 'two\n' >"$TMP/agents/AGENTS.md"
if agent_files_same "$TMP/agents"; then bad "agent files that differ are not seen"; else ok "agent files that differ are seen"; fi

# The repository itself.
expect "the repository's pages pass" 0 "doc-hygiene-check: OK" "$ROOT"

if [[ $fail -ne 0 ]]; then
	echo "doc_hygiene_check_test: FAIL"
	exit 1
fi
echo "doc_hygiene_check_test: all passed"
