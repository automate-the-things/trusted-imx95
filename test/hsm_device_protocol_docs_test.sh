#!/usr/bin/env bash
# test/hsm_device_protocol_docs_test.sh: offline structure test for
# docs/hsm-device-protocol/xkmsd-node.md (issue #24): the status line, no
# private address or home path, relative links resolve, and the requirement
# table (R1..Rn in order, a fixed status vocabulary, a source in every row).
# A row's status is "decided" or "proposed", with or without who approves it.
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
	n=$(grep -cE '^> \*\*Status: (DESIGN|NORMATIVE|REFERENCE)' "$1" || true)
	[ "$n" -eq 1 ] || echo "want one status line, found $n"
	grep -qE 'go-xkms ?#(1521|1573)([^0-9]|$)' "$1" || echo "does not name go-xkms #1521 or go-xkms#1573"
}

# docs-check.py holds the shared host, IP and path rules. The local pattern refuses what they
# accept: a 10. number of three parts, any 192.168. dotted quad, and /home/ inside a longer path.
c_words() {
	python3 "$ROOT/scripts/docs-check.py" --files "$1" 2>&1 || echo "refused by docs-check.py --files"
	grep -nE '[^[:space:]]/home/|(^|[^0-9])(10|192\.168)\.[0-9]+\.[0-9]+' "$1" | sed 's/^/private path or address: /'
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
		case $status in
		decided | proposed | "proposed, pending owner approval") ;;
		*) echo "$id: status '$status' is not decided or proposed" ;;
		esac
		[ -n "$src" ] || echo "$id: empty source"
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
negative "status line of an unknown kind" c_status '/^> \*\*Status:/s/DESIGN|NORMATIVE|REFERENCE/SHIPPED/'
negative "the go-xkms issue dropped" c_status 's/go-xkms ?#(1521|1573)/go-xkms/g'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "home path" c_words '$a see /home/someone/notes'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "private address" c_words '$a host 192.168.1.20'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "home path inside a longer path" c_words '$a see src/home/notes'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "three-part number that starts with 10." c_words '$a net 10.20.30'
negative "dead link" c_links 's|\(\.\./SPEC\.md\)|(no-such-file.md)|'
negative "row out of order" c_reqs '/^\| R3 \|/d'
negative "unknown status" c_reqs '/^\| R4 \|/s/\| (decided|proposed)[^|]* \|/| maybe |/'
negative "no status" c_reqs '/^\| R4 \|/s/\| (decided|proposed)[^|]* \|/|  |/'
negative "empty source" c_reqs '/^\| R5 \|/s/\| [^|]+ \|$/|  |/'
negative "no header" c_reqs '/^\| # \| Requirement/d'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
negative "board-validation.md: private address" c_words '$a run netface.sh with --addr 192.168.1.20' "$BOARD"
negative "board-validation.md: dead link" c_links 's|\(xkmsd-node\.md\)|(no-such-file.md)|' "$BOARD"

# The guard itself: an edit whose pattern is not in the page must fail as a
# no-op, not pass on the original page.
probe=$(negative "no-op probe" c_reqs '/^\| R4 \|/s/\| no-such-status \|/| maybe |/')
if [[ $probe == *"FAIL negative: no-op probe: the edit changed nothing"* ]]; then
	pass "negative: an edit that changes nothing fails"
else
	fail "negative: an edit that changes nothing fails" "$probe"
fi

finish
