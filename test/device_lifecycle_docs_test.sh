#!/usr/bin/env bash
# test/device_lifecycle_docs_test.sh: offline checks of docs/device-lifecycle/README.md,
# the feature folder index: headings, status line, links and anchors.
# Negatives run on copies under mktemp; nothing is written under the repo.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DIR="$ROOT/docs/device-lifecycle"
README="$DIR/README.md"
HEADINGS=(
	"## Purpose"
	"## Documents"
	"## How the pieces fit"
	"## What is open"
)

# slug: a GitHub heading slug (lowercase, keep letters digits space - _, spaces to -).
slug() {
	printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9 _-]//g' -e 's/ /-/g'
}

# anchor_exists FILE ANCHOR: some heading of FILE has that slug.
anchor_exists() {
	local line text
	while IFS= read -r line; do
		text=$(printf '%s' "$line" | sed -E 's/^#+ +//')
		[ "$(slug "$text")" = "$2" ] && return 0
	done < <(grep -E '^#+ ' "$1")
	return 1
}

# check_readme FILE: prints the problems found, one per line; empty means clean.
# Relative links resolve against $DIR, where the README lives.
check_readme() {
	local f=$1 h link target anchor
	[ -f "$f" ] || { echo "missing README"; return; }
	for h in "${HEADINGS[@]}"; do
		grep -qxF "$h" "$f" || echo "missing heading: $h"
	done
	grep -qiE '^> \*\*Status:.*provisional' "$f" || echo "status line lacks provisional"
	grep -qF '#25' "$f" || echo "no #25"
	grep -qF '#177' < <(grep -E '^> \*\*Status:' "$f") || echo "status line lacks #177"
	# the issue-closing keyword with an issue number; "closes" alone is prose (life cycle)
	if grep -qiE '(closes|fixes|resolves):? +#[0-9]' "$f"; then echo "contains closes"; fi
	while IFS= read -r link; do
		target=${link%%#*}
		anchor=""
		[ "$target" = "$link" ] || anchor=${link#*#}
		[ -n "$target" ] || continue
		if [ ! -f "$DIR/$target" ]; then
			echo "dead link: $link"
		elif [ -n "$anchor" ] && ! anchor_exists "$DIR/$target" "$anchor"; then
			echo "dead anchor: $link"
		fi
	done < <(grep -oE '\]\([^)#][^)]*\)' "$f" | sed -E 's/^\]\((.*)\)$/\1/' | grep -vE '^[a-z]+://' | sort -u)
	for t in ../ftpm/README.md architecture.md evidence-bundle.md decommission-runbook.md; do
		grep -qF "]($t" "$f" || echo "no link to $t"
	done
	check_options "$f"
	return 0
}

# check_options FILE: every option letter "(x)" in a question row's Rec. cell is defined
# in FILE by a list line "- **<label> (x)**: <text>", and FILE links to that list.
OPTIONS_ANCHOR="#options-named-in-the-recommendations"
check_options() {
	local f=$1 line label rec rest opt seen=0 lines
	mapfile -t lines <"$f"
	for line in "${lines[@]}"; do
		[[ $line =~ ^\|\ ([A-Z][0-9]+)\ \| ]] || continue
		label=${BASH_REMATCH[1]}
		IFS='|' read -r _ _ _ _ rec _ <<<"$line"
		rest=$rec
		while [[ $rest =~ \(([a-z])\) ]]; do
			opt=${BASH_REMATCH[1]}
			rest=${rest#*"${BASH_REMATCH[0]}"}
			seen=1
			grep -qE "^- \*\*$label \($opt\)\*\*: [^ ]" "$f" || echo "undefined option: $label ($opt)"
		done
	done
	if [ "$seen" -eq 1 ] && ! grep -qF "]($OPTIONS_ANCHOR)" "$f"; then
		echo "no link to the option definitions"
	fi
	if [ "$seen" -eq 1 ] && ! anchor_exists "$f" "${OPTIONS_ANCHOR#\#}"; then
		echo "no option definitions heading"
	fi
	return 0
}

problems=$(check_readme "$README")
if [ -z "$problems" ]; then
	pass "README passes every check"
else
	fail "README checks" "$problems"
fi

# the slug function, positive and negative
if [ "$(slug '12. Where the life cycle closes')" = "12-where-the-life-cycle-closes" ]; then pass "slug of a numbered heading"; else fail "slug of a numbered heading"; fi
if anchor_exists "$DIR/architecture.md" "where-the-life-cycle-closes"; then pass "anchor found"; else fail "anchor found"; fi
if anchor_exists "$DIR/architecture.md" "no-such-heading"; then fail "absent anchor accepted"; else pass "absent anchor rejected"; fi

# negatives: each broken copy must be reported
neg() { # name sed-expression
	local tmp out
	tmp=$(mktemp "$TMP_ROOT/readme.XXXXXX")
	sed -E "$2" "$README" >"$tmp"
	out=$(check_readme "$tmp")
	if [ -n "$out" ]; then pass "negative: $1"; else fail "negative: $1 was not caught"; fi
}
neg "dropped heading" '/^## What is open$/d'
neg "dead relative link" 's|\(evidence-bundle\.md\)|(no-such-file.md)|'
neg "dead anchor" 's|#where-the-life-cycle-closes|#no-such-anchor|'
neg "no architecture.md link" '/architecture\.md/d'
neg "status line without #177" '/^> \*\*Status:/s/#177//g'
neg "an option letter left undefined" '/^- \*\*B1 \(d\)\*\*:/d'
neg "option definitions not linked" "s|\\]\\($OPTIONS_ANCHOR\\)|]|"

# check_page FILE: architecture.md and evidence-bundle.md. Relative links resolve against
# $DIR; a link with only an anchor resolves against FILE itself.
check_page() {
	local f=$1 link target anchor
	[ -f "$f" ] || { echo "missing page"; return; }
	grep -qE '^> \*\*Status:' "$f" || echo "no status line"
	grep -qF '#177' "$f" || echo "no #177"
	# the issue-closing keyword; the word alone is ordinary prose (life cycle "closes")
	if grep -qiE '(closes|fixes|resolves):? +#[0-9]' "$f"; then echo "contains closes"; fi
	while IFS= read -r link; do
		target=${link%%#*}
		anchor=""
		[ "$target" = "$link" ] || anchor=${link#*#}
		if [ -z "$target" ]; then
			anchor_exists "$f" "$anchor" || echo "dead anchor: $link"
		elif [ ! -f "$DIR/$target" ]; then
			echo "dead link: $link"
		elif [ -n "$anchor" ] && ! anchor_exists "$DIR/$target" "$anchor"; then
			echo "dead anchor: $link"
		fi
	done < <(grep -oE '\]\([^)]+\)' "$f" | sed -E 's/^\]\((.*)\)$/\1/' | grep -vE '^[a-z]+://' | sort -u)
}

for page in architecture.md evidence-bundle.md; do
	problems=$(check_page "$DIR/$page")
	if [ -z "$problems" ]; then
		pass "$page passes every check"
	else
		fail "$page checks" "$problems"
	fi
done

neg_page() { # name page sed-expression
	local tmp out
	tmp=$(mktemp "$TMP_ROOT/page.XXXXXX")
	sed -E "$3" "$DIR/$2" >"$tmp"
	out=$(check_page "$tmp")
	if [ -n "$out" ]; then pass "negative: $1"; else fail "negative: $1 was not caught"; fi
}
neg_page "dead anchor in architecture.md" architecture.md 's/#what-the-public-references-give-about-the-root/#no-such-anchor/'
neg_page "no #177 in evidence-bundle.md" evidence-bundle.md 's/#177//g'
neg_page "dead link in evidence-bundle.md" evidence-bundle.md 's|\(architecture\.md#decision\)|(no-such-file.md)|'
neg_page "no status line in architecture.md" architecture.md '/^> \*\*Status:/d'

# check_runbook FILE: decommission-runbook.md. Same link rules as the pages, plus the
# proposed status, the section headings, every step label, no life-cycle imperative,
# no closing keyword, no /home path.
RUNBOOK_HEADINGS=(
	"## Scope and defaults"
	"## Order of steps"
	"## Board-side wipe"
	"## Control-plane steps"
	"## Not in this runbook"
	"## Evidence of completion"
)
check_runbook() {
	local f=$1 h n
	[ -f "$f" ] || { echo "missing runbook"; return; }
	check_page "$f"
	grep -qF 'PROPOSED' < <(grep -E '^> \*\*Status:' "$f") || echo "status line lacks PROPOSED"
	grep -qF 'documentation only' < <(grep -E '^> \*\*Status:' "$f") || echo "status line lacks documentation only"
	for h in "${RUNBOOK_HEADINGS[@]}"; do
		grep -qxF "$h" "$f" || echo "missing heading: $h"
	done
	for n in 1 2 3 4 5 6a 6b 6c 7; do
		grep -qE "^\| $n \|" "$f" || echo "missing step $n"
	done
	# a step row (table row starting with a step number) must not move the life cycle
	if grep -E '^\| [0-9][abc]? \|' "$f" | grep -iE 'life[ -]cycle' >/dev/null; then echo "life cycle in a step row"; fi
	grep -qF 'verb: none yet' -i "$f" || echo "no 'verb: none yet'"
	# docs-check.py holds the shared host, IP and path rules; the grep adds /home/ inside a longer path.
	python3 "$ROOT/scripts/docs-check.py" --files "$f" 2>&1 || echo "refused by docs-check.py --files"
	grep -qE '[^[:space:]]/home/' "$f" && echo "contains a nested /home path"
	return 0
}

problems=$(check_runbook "$DIR/decommission-runbook.md")
if [ -z "$problems" ]; then
	pass "decommission-runbook.md passes every check"
else
	fail "decommission-runbook.md checks" "$problems"
fi

neg_runbook() { # name sed-expression
	local tmp out
	tmp=$(mktemp "$TMP_ROOT/runbook.XXXXXX")
	sed -E "$2" "$DIR/decommission-runbook.md" >"$tmp"
	out=$(check_runbook "$tmp")
	if [ -n "$out" ]; then pass "negative: $1"; else fail "negative: $1 was not caught"; fi
}
neg_runbook "runbook status line removed" '/^> \*\*Status:/d'
neg_runbook "runbook 6b label removed" '/^\| 6b \|/d'
neg_runbook "runbook closing keyword" 's/^## Scope and defaults$/Closes #177\n&/'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
neg_runbook "runbook /home path" '$a see /home/someone/notes'
# shellcheck disable=SC2016 # sed's $a, not a shell expansion
neg_runbook "runbook /home path inside a longer path" '$a see src/home/notes'
neg_runbook "runbook life cycle in a step" 's/^(\| 3 \|.*) \|/\1 life cycle |/'

# the README link to the runbook, and that the file is really needed
if grep -qF '](decommission-runbook.md' "$README"; then pass "README links the runbook"; else fail "README links the runbook"; fi
neg "README link to the runbook removed" 's|\(decommission-runbook\.md\)|(no-such-file.md)|g'

# --- where the life cycle closes -----------------------------------------------------
# Removable block. The deny list is one array: tokens that must not appear on a
# non-comment line of any file under scripts/device-lifecycle/ (the life cycle
# closes only at the provisioning station, never from this folder; no RPMB). Comment lines (first non-blank character #) may name them.
DENY_TOKENS=(nvm_write fuse lifecycle life-cycle ahab_ spsdk nxpele rpmb /dev/mmcblk)

# check_closing ARCH README SCRIPTDIR: prints the problems found; empty means clean.
check_closing() {
	local arch=$1 readme=$2 sdir=$3 re f
	grep -qxF '## Where the life cycle closes' "$arch" || echo "architecture.md lacks the heading"
	awk '/^## Where the life cycle closes$/ {on=1; next} /^## / {on=0} on' "$arch" | grep 'provisioning station' >/dev/null \
		|| echo "the section does not name the provisioning station"
	grep -qF 'where the life cycle closes' "$readme" || echo "README row lacks the cell text"
	re=$(IFS='|'; printf '%s' "${DENY_TOKENS[*]}")
	while IFS= read -r f; do
		if grep -vE '^[[:space:]]*#' "$f" | grep -iE "$re" >/dev/null; then
			echo "deny-list token in non-comment line of ${f#"$sdir"/}"
		fi
	done < <(find "$sdir" -type f | sort)
}

SDIR="$ROOT/scripts/device-lifecycle"
problems=$(check_closing "$DIR/architecture.md" "$README" "$SDIR")
if [ -z "$problems" ]; then pass "life-cycle boundary checks"; else fail "life-cycle boundary checks" "$problems"; fi

# negatives on copies under mktemp
tmpd=$(mktemp -d "$TMP_ROOT/closing.XXXXXX")
cp -R "$SDIR" "$tmpd/scripts"
printf 'nxpele --burn\n' >>"$tmpd/scripts/collect-evidence.sh"
out=$(check_closing "$DIR/architecture.md" "$README" "$tmpd/scripts")
if [ -n "$out" ]; then pass "negative: a non-comment nxpele line in a script"; else fail "negative: a non-comment nxpele line was not caught"; fi
mkdir "$tmpd/okdir"
printf '# nxpele is named only in a comment\n' >"$tmpd/okdir/ok.sh"
out=$(check_closing "$DIR/architecture.md" "$README" "$tmpd/okdir")
if [ -z "$out" ]; then pass "a comment line may name a token"; else fail "a comment line may name a token" "$out"; fi
sed -E '/^## Where the life cycle closes$/d' "$DIR/architecture.md" >"$tmpd/arch.md"
out=$(check_closing "$tmpd/arch.md" "$README" "$SDIR")
if [ -n "$out" ]; then pass "negative: architecture.md without the heading"; else fail "negative: heading removal was not caught"; fi
sed -E 's/where the life cycle closes//g' "$README" >"$tmpd/readme.md"
out=$(check_closing "$DIR/architecture.md" "$tmpd/readme.md" "$SDIR")
if [ -n "$out" ]; then pass "negative: README without the cell text"; else fail "negative: README cell removal was not caught"; fi
# runbook absent from a copy of the docs: the check reports it
out=$(check_runbook "$TMP_ROOT/absent-runbook.md")
if [ -n "$out" ]; then pass "negative: runbook file missing"; else fail "negative: runbook file missing was not caught"; fi

finish
