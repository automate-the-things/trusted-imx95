#!/usr/bin/env bash
# test/hsm_device_protocol_docs_test.sh: offline structure test for
# docs/hsm-device-protocol/xkmsd-node.md (issue #24): the status line, no
# private address or home path, relative links resolve, and the requirement
# table (R1..Rn in order, a fixed status vocabulary, a source in every row).
# The address and link checks also run on every other .md of the folder
# (board-validation.md).
# Checkers take the file path and print one problem per line. Negatives run on
# copies under mktemp; nothing is written under the repo.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DIR="$ROOT/docs/hsm-device-protocol"
NODE="$DIR/xkmsd-node.md"

c_status() {
	local n
	n=$(grep -c '^> \*\*Status: DESIGN' "$1" || true)
	[ "$n" -eq 1 ] || echo "want one DESIGN status line, found $n"
	grep -qF 'go-xkms #1521' "$1" || echo "does not name go-xkms #1521"
}

c_words() {
	grep -nE '/home/|(^|[^0-9])(10|192\.168)\.[0-9]+\.[0-9]+' "$1" | sed 's/^/private path or address: /'
	return 0
}

c_links() {
	local link target
	while IFS= read -r link; do
		target=${link%%#*}
		[ -n "$target" ] || continue
		[ -e "$DIR/$target" ] || echo "dead link: $link"
	done < <(grep -oE '\]\([^)]+\)' "$1" | sed -E 's/^\]\((.*)\)$/\1/' | grep -vE '^[a-z]+://' | sort -u)
}

c_reqs() {
	local want=1 id status src
	grep -qxF '| # | Requirement | Status | Source |' "$1" || echo "no requirement table header"
	while IFS='|' read -r _ id _ status src _; do
		id=$(printf '%s' "$id" | tr -d ' ')
		status=$(printf '%s' "$status" | sed -E 's/^ +| +$//g')
		src=$(printf '%s' "$src" | sed -E 's/^ +| +$//g')
		[ "$id" = "R$want" ] || echo "row $id out of order, want R$want"
		# A proposal says it waits for the owner; a bare "proposed" drops the approver.
		case $status in
		decided | "proposed, pending owner approval") ;;
		*) echo "$id: status '$status' is not decided or proposed, pending owner approval" ;;
		esac
		[ -n "$src" ] || echo "$id: empty source"
		# A decided row must cite the recorded decision; a proposal cannot be relabelled decided.
		# The decision is cited by its issue, "owner decision (#n)", or by its
		# ruling and queue item, "owner decision (ruling N, queue item M)"; a
		# bare date does not count.
		if [ "$status" = decided ] && ! [[ $src =~ owner\ decision\ \((#[0-9]+|ruling\ [0-9]+,\ queue\ item\ [0-9]+)\) ]]; then
			echo "$id: decided without a recorded owner decision in its source"
		fi
		want=$((want + 1))
	done < <(grep -E '^\| R[0-9]+ \|' "$1")
	[ "$want" -gt 1 ] || echo "no requirement rows"
}

CHECKERS=(c_status c_words c_links c_reqs)

expect "xkmsd-node.md exists" test -f "$NODE"
for c in "${CHECKERS[@]}"; do
	out=$("$c" "$NODE")
	if [ -z "$out" ]; then pass "$c on xkmsd-node.md"; else fail "$c on xkmsd-node.md" "$out"; fi
done

# Every document in the folder: no private address or home path, no dead link.
BOARD="$DIR/board-validation.md"
expect "board-validation.md exists" test -f "$BOARD"
ndocs=0
for doc in "$DIR"/*.md; do
	ndocs=$((ndocs + 1))
	for c in c_words c_links; do
		out=$("$c" "$doc")
		if [ -z "$out" ]; then pass "$c on ${doc##*/}"; else fail "$c on ${doc##*/}" "$out"; fi
	done
done
expect "c_words and c_links ran on more than xkmsd-node.md" test "$ndocs" -ge 2

# negative <name> <checker> <sed-expr> [file]: the checker must report a problem
# on an edited copy of the file (default xkmsd-node.md). An edit that leaves the
# copy unchanged fails the case: it would pass only on whatever the checker
# already reports on the page.
negative() {
	local tmp out src
	src=${4:-$NODE}
	tmp=$(mktemp "$TMP_ROOT/node.XXXXXX")
	sed -E "$3" "$src" >"$tmp"
	if cmp -s "$src" "$tmp"; then
		fail "negative: $1: the edit changed nothing"
		return
	fi
	out=$("$2" "$tmp")
	if [ -n "$out" ]; then pass "negative: $1"; else fail "negative: $1 was not caught"; fi
}
negative "status line dropped" c_status '/^> \*\*Status:/d'
negative "go-xkms #1521 dropped" c_status 's/go-xkms #1521/go-xkms/g'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "home path" c_words '$a see /home/someone/notes'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "private address" c_words '$a host 192.168.1.20'
negative "dead link" c_links 's|\(\.\./SPEC\.md\)|(no-such-file.md)|'
negative "row out of order" c_reqs '/^\| R3 \|/d'
negative "unknown status" c_reqs '/^\| R4 \|/s/\| proposed, pending owner approval \|/| maybe |/'
negative "proposal without its approver" c_reqs '/^\| R8 \|/s/\| proposed, pending owner approval \|/| proposed |/'
negative "empty source" c_reqs '/^\| R5 \|/s/\| [^|]+ \|$/|  |/'
negative "proposal relabelled decided" c_reqs '/^\| R5 \|/s/\| proposed, pending owner approval \|/| decided |/'
negative "decided row without its decision" c_reqs '/^\| R1 \|/s/owner decision \(#24\); //'
negative "ruling citation dropped" c_reqs '/^\| R6 \|/s/owner decision \(ruling 1873, queue item 479\); //'
negative "citation without its ruling" c_reqs '/^\| R10 \|/s/owner decision \(ruling 1873, queue item 479\)/owner decision/'
# The date comes from a variable so no bare-date citation stays in the tree.
dated="owner decision, ""2026-12-08"
negative "citation by date only" c_reqs "/^\| R7 \|/s/owner decision \(ruling 1873, queue item 479\)/$dated/"
negative "no header" c_reqs '/^\| # \| Requirement/d'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "board-validation.md: private address" c_words '$a run netface.sh with --addr 192.168.1.20' "$BOARD"
negative "board-validation.md: dead link" c_links 's|\(xkmsd-node\.md\)|(no-such-file.md)|' "$BOARD"

# The guard itself: an edit whose pattern is not in the page (the old bare
# "| proposed |" label) must fail as a no-op, not pass on the original page.
probe=$(negative "no-op probe" c_reqs '/^\| R4 \|/s/\| proposed \|/| maybe |/')
if [[ $probe == *"FAIL negative: no-op probe: the edit changed nothing"* ]]; then
	pass "negative: an edit that changes nothing fails"
else
	fail "negative: an edit that changes nothing fails" "$probe"
fi

finish
