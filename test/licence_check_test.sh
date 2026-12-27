#!/usr/bin/env bash
# test/licence_check_test.sh: scripts/licence-check.py on this repository, on
# copies of it with one thing broken, and on copies with a fixed inventory.
# Offline. docs/sbom/README.md.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/scripts/licence-check.py"
LIST=docs/licence-allowlist
TABLE=sbom/pin-licences.txt
GBE=platform-image/recipes-security/gbe-network/gbe-network.bb
TOOLS=scripts/tool-pins.sh
PIN=$TOOLS:ACTIONLINT_VERSION
FOLDERS=(boot-container build platform-image sbom scripts secure-key-handling secure-world system-manager)
TAB=$'\t'
T="$TMP_ROOT/tree"

# fresh: a new copy in $T of all that the check reads.
fresh() {
	local f
	rm -rf "${TMP_ROOT:?}/tree"
	mkdir -p "$T/docs" "$T/.github"
	for f in "${FOLDERS[@]}"; do cp -R "$ROOT/$f" "$T/$f"; done
	cp -R "$ROOT/.github/workflows" "$T/.github/workflows"
	cp "$ROOT/$LIST" "$T/$LIST"
	cp "$ROOT/Makefile" "$T/Makefile"
}

# swap <file> <old> <new>: replaces the first <old>, which must be there.
swap() {
	local text
	text=$(<"$T/$1")
	[[ "$text" == *"$2"* ]] || fail "swap in $1" "no '$2'"
	printf '%s\n' "${text/"$2"/"$3"}" >"${T:?}/${1:?}"
}

# add <line>: appends the line to the allowlist of the copy.
add() { printf '%s\n' "$1" >>"${T:?}/${LIST:?}"; }

# line_of <start> <end>: OUT has a line with this start and this end.
line_of() {
	local line
	while IFS= read -r line; do
		if [[ "$line" == "$1"*"$2" ]]; then return 0; fi
	done <<<"$OUT"
	return 1
}

# names <name> <start> <end>: the last run failed and printed the entry with its reason.
names() {
	expect_rc "$1" nonzero || return 0
	if line_of "$2" "$TAB$3"; then pass "$1"; else fail "$1" "no line '$2...$3'; output: $OUT"; fi
}

# row_licence <licence>: the licence of the actionlint row of the copy.
row_licence() {
	local line text=
	local -a fields
	while IFS= read -r line; do
		if [[ "$line" == "$PIN$TAB"* ]]; then
			IFS=$TAB read -r -a fields <<<"$line"
			line=$(printf '%s\t' "${fields[@]:0:3}" "$1" "${fields[@]:4}")
			line=${line%"$TAB"}
		fi
		text+="$line"$'\n'
	done <"$ROOT/$TABLE"
	printf '%s' "$text" >"${T:?}/${TABLE:?}"
}

# The tree: it does not pass yet.
run make -s -C "$ROOT" licence-check
names "the tree fails: the Go modules are pending" "Go modules and Go runtime of xkmsd$TAB" "pending: the inventory cannot read this source yet"
names "the tree fails: the image packages are pending" "packages of the Linux images$TAB" "pending: the inventory cannot read this source yet"
names "the tree fails: an own recipe has no allowed licence" "gbe-network$TAB-${TAB}AGPL-3.0-only${TAB}shipped$TAB$GBE" \
	"not on the allowlist: AGPL-3.0-only"
run python3 "$SCRIPT"
names "an entry without a known licence fails" "meta-timesys$TAB" "NOASSERTION: no licence is known"
printed=$(python3 "$SCRIPT" 2>/dev/null)
expect "an allowed entry is not printed" test "${printed#*actionlint"$TAB"}" = "$printed"
expect "an environment entry is not printed" test "${printed#*"$TAB"environment"$TAB"}" = "$printed"

# An entry whose licence is not one the list allows.
fresh
while IFS='|' read -r licence reason; do
	row_licence "$licence"
	run python3 "$SCRIPT" "$T"
	names "the licence '$licence' fails" "actionlint$TAB" "$reason"
done <<'EOF'
NONE|NONE: no licence is known
CLOSED|CLOSED: no licence is known
MIT AND NONE|NONE: no licence is known
pending|pending: the inventory cannot read this source yet
MIT AND|the licence expression does not parse: the expression is not complete
MIT Apache-2.0|the licence expression does not parse: 'Apache-2.0' is out of place
(MIT|the licence expression does not parse: the expression is not complete
MIT)|the licence expression does not parse: a parenthesis is out of place
()|the licence expression does not parse: a parenthesis is out of place
OR MIT|the licence expression does not parse: OR is out of place
(MIT) WITH MIT|the licence expression does not parse: WITH is out of place
MIT and ISC|the licence expression does not parse: 'and' is out of place
ISC AND 0BSD|not on the allowlist: 0BSD
MIT OR GPL-2.0-only|not on the allowlist: GPL-2.0-only
GPL-2.0-only OR MIT|not on the allowlist: GPL-2.0-only
MIT AND (ISC OR (MIT AND Zlib))|not on the allowlist: Zlib
Apache-2.0 WITH LLVM-exception|not on the allowlist: LLVM-exception
GPL-2.0-only WITH MIT|not on the allowlist: GPL-2.0-only
mit|not on the allowlist: mit
Apache-2.0+|not on the allowlist: Apache-2.0+
LicenseRef-example|not on the allowlist: LicenseRef-example
EOF
row_licence "(MIT AND Apache-2.0) OR ISC"
printed=$(python3 "$SCRIPT" "$T" 2>/dev/null)
expect "an expression of allowed licences is not printed" test "${printed#*actionlint"$TAB"}" = "$printed"

fresh
for word in CLOSED UNREAD; do
	cp "$ROOT/$GBE" "$T/$GBE"
	swap "$GBE" 'LICENSE = "AGPL-3.0-only"' "LICENSE = \"$word\""
	run python3 "$SCRIPT" "$T"
	names "a recipe that is $word fails" "gbe-network$TAB" "$word: no licence is known"
done

# An inventory that fails is never read as an empty list.
INVENTORY_FAILED="licence-check: licence-inventory.py failed with exit code 1"
fresh
row_licence ""
run python3 "$SCRIPT" "$T"
check "an empty licence in a row fails" 1 "$PIN: $TABLE line" "empty licence" "$INVENTORY_FAILED"
row_licence UNREAD
run python3 "$SCRIPT" "$T"
check "an unread row fails" 1 "$PIN: $TABLE line" "licence UNREAD" "$INVENTORY_FAILED"
fresh
swap "$TABLE" "$PIN$TAB" "# "
run python3 "$SCRIPT" "$T"
check "a pin without a row fails" 1 "$PIN: pinned at" "has no row" "$INVENTORY_FAILED"
fresh
swap "$TOOLS" "ACTIONLINT_VERSION=" "ACTIONLINT_VERSION=0"
run python3 "$SCRIPT" "$T"
check "a row read at another pin value fails" 1 "$PIN: pinned at 0" "but its licence was read at" "$INVENTORY_FAILED"
fresh
printf '# nothing\n' >"$T/scripts/ahab/requirements.txt"
run python3 "$SCRIPT" "$T"
check "a source that yields no entry fails" 1 "scripts/ahab/requirements.txt: yields no pin" "$INVENTORY_FAILED"

# The allowlist. Each line is refused with its number, whatever else fails.
fresh
number=$(($(wc -l <"$ROOT/$LIST") + 1))
# bad_line <name> <line> <reason>
bad_line() {
	cp "$ROOT/$LIST" "$T/$LIST"
	add "$2"
	run python3 "$SCRIPT" "$T"
	check "$1" 1 "licence-check: $LIST line $number: $3"
}
FIELDS="${TAB}build${TAB}-${TAB}approval${TAB}reason"
bad_line "an unknown word" "permit Zlib" "unknown word 'permit'"
bad_line "a word in another letter case" "Allow Zlib" "unknown word 'Allow'"
bad_line "an indented line" " allow Zlib" "unknown word ''"
bad_line "an allow line without an identifier" "allow" "an allow line is"
bad_line "an allow line with an empty identifier" "allow " "'' is not a licence identifier"
bad_line "an allow line with two identifiers" "allow Zlib 0BSD" "an allow line is"
bad_line "an allow line with an operator" "allow OR" "'OR' is not a licence identifier"
bad_line "an allow line twice" "allow MIT" "duplicate line"
bad_line "an except line with a missing field" "except${TAB}a${TAB}Zlib${TAB}build${TAB}-${TAB}approval" "an except line has 6 fields"
bad_line "an except line with an extra field" "except${TAB}a${TAB}Zlib$FIELDS${TAB}more" "an except line has 6 fields"
bad_line "an except line with spaces for tabs" "except a Zlib build - approval reason" "an except line has 6 fields"
bad_line "an except line without an approval" "except${TAB}a${TAB}Zlib${TAB}build${TAB}-${TAB}${TAB}reason" "empty field: approval"
bad_line "an except line with a bad expression" "except${TAB}a${TAB}Zlib AND$FIELDS" "the licence expression does not parse"
bad_line "an exception that matches no entry" "except${TAB}gone${TAB}Zlib$FIELDS" "the exception of gone (Zlib) matches no entry"
cp "$ROOT/$LIST" "$T/$LIST"
add "except${TAB}meta-gone${TAB}Zlib$FIELDS"
bad=$(<"$T/$LIST")
printf '%s\nexcept\tmeta-gone\tZlib\tbuild\t-\tapproval\tother\n' "$bad" >"$T/$LIST"
run python3 "$SCRIPT" "$T"
check "an except line twice" 1 "$LIST line $((number + 1)): duplicate line"

row_licence CLOSED
for word in NONE NOASSERTION CLOSED UNREAD pending; do
	bad_line "an allow line cannot admit $word" "allow $word" "$word stands for a missing licence and cannot be allowed"
	bad_line "an exception cannot admit $word" "except${TAB}actionlint${TAB}$word$FIELDS" \
		"$word stands for a missing licence and cannot be excepted"
	names "the entry still fails beside the line for $word" "actionlint$TAB" "CLOSED: no licence is known"
done
rm -f "${T:?}/${LIST:?}"
run python3 "$SCRIPT" "$T"
check "a missing allowlist" 1 "licence-check: $LIST: cannot be read"

# stand_in <exit code> [line...]: a program in place of the inventory of the copy, which prints these lines.
# The real inventory has pending sources, so with it no copy can pass.
stand_in() {
	local code=$1
	shift
	: >"$T/entries"
	[ "$#" -eq 0 ] || printf '%s\n' "$@" >"$T/entries"
	printf 'import sys\nsys.stdout.write(open(sys.argv[1] + "/entries").read())\nsys.exit(%s)\n' "$code" \
		>"$T/scripts/licence-inventory.py"
}
BASE="base${TAB}1${TAB}-${TAB}environment${TAB}Dockerfile${TAB}-"
ALLOWED=("$BASE" "one${TAB}1${TAB}MIT${TAB}build${TAB}a.lock${TAB}-"
	"two${TAB}2${TAB}(ISC OR BSD-2-Clause) AND BSD-3-Clause${TAB}shipped${TAB}a.lock${TAB}BL31"
	"three${TAB}3${TAB}MPL-2.0 AND Apache-2.0${TAB}test${TAB}a.lock${TAB}-")
fresh
stand_in 0 "${ALLOWED[@]}"
run make -s -C "$T" licence-check
check "a tree whose every licence is allowed passes" 0 "licence-check: OK (3 entries)"
stand_in 3 "${ALLOWED[@]}"
run make -s -C "$T" licence-check
check "an inventory that fails after it printed allowed lines" nonzero "licence-inventory.py failed with exit code 3"
stand_in 0
run make -s -C "$T" licence-check
check "an inventory that prints nothing" nonzero "licence-inventory.py printed no entry"
stand_in 0 "${ALLOWED[@]}" "four${TAB}4${TAB}MIT"
run make -s -C "$T" licence-check
check "an inventory line with too few columns" nonzero "printed a line with 3 fields, not 6"
stand_in 0 "${ALLOWED[@]}" "four${TAB}4${TAB}${TAB}build${TAB}a.lock${TAB}-"
run make -s -C "$T" licence-check
names "an entry with an empty licence" "four$TAB" "empty licence"
stand_in 0 "${ALLOWED[@]}" "four${TAB}4${TAB}-${TAB}build${TAB}a.lock${TAB}-"
run make -s -C "$T" licence-check
names "an entry with the licence '-' outside environment" "four$TAB" "the licence expression does not parse: '-' is out of place"

REST="${TAB}1${TAB}Zlib${TAB}build${TAB}a.lock$TAB"
stand_in 0 "zz$REST-" "${ALLOWED[@]}" "aa$REST-" "mm$REST-"
printed=$(python3 "$T/scripts/licence-check.py" "$T" 2>/dev/null)
REASON="not on the allowlist: Zlib"
expect "all failures are printed, sorted" test "$printed" = "aa$REST$REASON"$'\n'"mm$REST$REASON"$'\n'"zz$REST$REASON"

# An exception holds for its own dependency and expression alone.
OWN="own${TAB}1${TAB}LicenseRef-x AND MIT${TAB}build${TAB}a.lock${TAB}-"
add "except${TAB}own${TAB}LicenseRef-x AND MIT$FIELDS"
stand_in 0 "${ALLOWED[@]}" "$OWN"
run make -s -C "$T" licence-check
check "an exception passes its own dependency and expression" 0 "licence-check: OK (4 entries)"
stand_in 0 "${ALLOWED[@]}" "$OWN" "other${TAB}1${TAB}LicenseRef-x AND MIT${TAB}build${TAB}a.lock${TAB}-"
run make -s -C "$T" licence-check
names "an exception does not pass another dependency" "other$TAB" "not on the allowlist: LicenseRef-x"
expect "and still passes its own" test "${OUT#*own"$TAB"}" = "$OUT"
stand_in 0 "${ALLOWED[@]}" "$OWN" "own${TAB}1${TAB}LicenseRef-x${TAB}build${TAB}a.lock${TAB}-"
run make -s -C "$T" licence-check
names "an exception does not pass another expression" "own${TAB}1${TAB}LicenseRef-x$TAB" "not on the allowlist: LicenseRef-x"

# Usage.
run python3 "$SCRIPT" "$T" extra
check "two arguments are a usage error" 2 "usage:"
run python3 "$SCRIPT" --list
check "an option is a usage error" 2 "usage:"

finish
