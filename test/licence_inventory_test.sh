#!/usr/bin/env bash
# test/licence_inventory_test.sh: scripts/licence-inventory.py on this repository,
# and on copies of its source files with one mistake each, which must give an
# error and no list. Offline. docs/sbom/README.md.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/scripts/licence-inventory.py"
TABLE=sbom/pin-licences.txt
XKMSD=platform-image/recipes-security/xkmsd/xkmsd_git.bb
GBE=platform-image/recipes-security/gbe-network/gbe-network.bb
FTPM=platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb
HOSTTOOLS=scripts/platform-image-hosttools.sh
WORKFLOWS=.github/workflows
SOURCES=(boot-container/inputs.lock secure-world/bsp.lock system-manager/sm.lock secure-key-handling/ele-lib.lock
	platform-image/manifest.lock scripts/ahab/requirements.txt scripts/ahab/build-requirements.txt
	scripts/tool-pins.sh build/docker/devcontainer/Dockerfile "$HOSTTOOLS")
IMAGES=platform-image/recipes-core/images
TAB=$'\t'
T="$TMP_ROOT/tree"

RECIPES=()
while IFS= read -r f; do RECIPES+=("${f#"$ROOT"/}"); done \
	< <(find "$ROOT/platform-image" -path '*/recipes-*' -name '*.bb' | LC_ALL=C sort)

# fresh: a new copy of the source files and the table in $T.
fresh() {
	local f
	rm -rf "${TMP_ROOT:?}/tree"
	for f in "${SOURCES[@]}" "${RECIPES[@]}" "$TABLE"; do
		mkdir -p "$T/${f%/*}"
		cp "$ROOT/$f" "$T/$f"
	done
	mkdir -p "$T/.github"
	cp -R "$ROOT/$WORKFLOWS" "$T/$WORKFLOWS"
}

# swap <file> <old> <new>: replaces the first <old>, which must be there.
swap() {
	local text
	text=$(<"$T/$1")
	[[ "$text" == *"$2"* ]] || fail "swap in $1" "no '$2'"
	printf '%s\n' "${text/"$2"/"$3"}" >"${T:?}/${1:?}"
}

# refuses <name> <substring...>: the inventory of the copy fails, prints each one and no list.
refuses() {
	local name=$1 list
	shift
	run python3 "$SCRIPT" "$T"
	list=$(python3 "$SCRIPT" "$T" 2>/dev/null)
	if [ -n "$list" ]; then
		fail "$name" "it printed a list"
	else
		check "$name" 1 "$@"
	fi
}

# count_lines <start> [middle] [end]: the number of lines of LIST with these three parts in this order.
count_lines() {
	local line n=0
	while IFS= read -r line; do
		if [[ "$line" == "$1"*"${2:-}"*"${3:-}" ]]; then n=$((n + 1)); fi
	done <<<"$LIST"
	echo "$n"
}

# has_line <name> <start> <end>: exactly one line of LIST has this start and this end.
has_line() { expect "$1" test "$(count_lines "$2" "" "$3")" = 1; }

# The tree.
run make -s -C "$ROOT" licence-inventory
check "the tree passes" 0
LIST=$OUT
expect "the list is sorted" test "$LIST" = "$(printf '%s\n' "$LIST" | LC_ALL=C sort -u)"
make -s -C "$ROOT" licence-inventory >"$TMP_ROOT/first"
python3 "$SCRIPT" "$ROOT" >"$TMP_ROOT/second"
expect "two runs give the same bytes" cmp "$TMP_ROOT/first" "$TMP_ROOT/second"

missed=
listed=
while IFS= read -r line; do
	IFS=$TAB read -r -a fields <<<"$line"
	listed+=",${fields[4]:-},"
	case "${#fields[@]} ${fields[3]:-}" in
	"6 shipped" | "6 build" | "6 test") [ "${fields[2]}" != - ] || missed+=" ${fields[0]}" ;;
	"6 environment") [ "${fields[2]}" = - ] || missed+=" ${fields[0]}" ;;
	*) missed+=" ${line%%"$TAB"*}" ;;
	esac
done <<<"$LIST"
expect "each line has six columns, a known scope and its licence${missed:+:$missed}" test -z "$missed"

missed=
for f in "${SOURCES[@]}" "${RECIPES[@]}" "$WORKFLOWS"; do
	case "$f" in
	"$IMAGES"/*) [[ "$listed" != *",$f,"* ]] || missed+=" $f (an image)" ;;
	*) [[ "$listed" == *",$f,"* ]] || missed+=" $f" ;;
	esac
done
expect "each source file has an entry, an image recipe has none${missed:+:$missed}" test -z "$missed"

has_line "a repository is shipped" "imx-sm$TAB" "${TAB}shipped${TAB}system-manager/sm.lock${TAB}System Manager"
has_line "a tool is build" "shellcheck$TAB" "${TAB}build${TAB}scripts/tool-pins.sh$TAB-"
has_line "an action is build" "actions/checkout$TAB" "${TAB}build$TAB$WORKFLOWS$TAB-"
has_line "the build tools are environment" "buildtools-extended$TAB" "$TAB-${TAB}environment$TAB$HOSTTOOLS$TAB-"
has_line "xkmsd is listed once, as go-xkms" "go-xkms$TAB" "${TAB}AGPL-3.0-only${TAB}shipped$TAB$XKMSD${TAB}Linux image"
expect "the xkmsd recipe has no line of its own" test "$(count_lines "xkmsd$TAB")" = 0
has_line "a recipe with a version, linked into OP-TEE" "optee-ftpm${TAB}4.10.0${TAB}BSD-2-Clause${TAB}shipped" \
	"$TAB$FTPM${TAB}OP-TEE BL32"
has_line "a recipe without a version, in the Linux image" "gbe-network$TAB-${TAB}AGPL-3.0-only${TAB}shipped" "$TAB$GBE${TAB}Linux image"
has_line "equal pins of three files give one line" "meta-imx$TAB" \
	"${TAB}build${TAB}boot-container/inputs.lock,platform-image/manifest.lock,secure-world/bsp.lock$TAB-"
expect "two lines are pending" test "$(count_lines "" "${TAB}pending$TAB")" = 2
has_line "the Go modules are pending" "Go modules" "${TAB}pending${TAB}shipped$TAB$XKMSD${TAB}Linux image"
has_line "the image packages are pending" "packages of" \
	"${TAB}pending${TAB}shipped${TAB}platform-image/manifest.lock${TAB}Linux image"

# The copy.
fresh
run python3 "$SCRIPT" "$T"
check "a copy gives the same list" 0
expect "the copy's list is the tree's" test "$OUT" = "$LIST"
swap scripts/ahab/build-requirements.txt "packaging==" "packaging==0"
swap "$TABLE" "build-requirements.txt:packaging${TAB}packaging$TAB" "build-requirements.txt:packaging${TAB}packaging${TAB}0"
run python3 "$SCRIPT" "$T"
LIST=$OUT
expect "pins of two files that differ stay two lines" test "$(count_lines "packaging$TAB")" = 2

# Mistakes in the recipes.
fresh
swap "$GBE" 'LICENSE = ' '# LICENSE = '
refuses "a recipe without LICENSE" "$GBE: no LICENSE line"
fresh
swap "$GBE" 'LICENSE = "AGPL-3.0-only"' 'LICENSE = ""'
refuses "an empty LICENSE" "$GBE: LICENSE is not an SPDX expression"
fresh
swap "$GBE" 'LICENSE = "AGPL-3.0-only"' "LICENSE = \"\${OTHER}\""
refuses "a LICENSE that is a variable" "$GBE: LICENSE is not an SPDX expression"
fresh
printf 'LICENSE:%s = "MIT"\n' "\${PN}" >>"$T/$GBE"
refuses "a second LICENSE" "$GBE: LICENSE is set more than once"
# second_licence <name> <line>: a second LICENSE in this form is refused, the first line stays.
second_licence() {
	fresh
	printf '%s\n' "$2" >>"${T:?}/${GBE:?}"
	refuses "$1" "$GBE: LICENSE is set more than once"
}
second_licence "a second LICENSE that is indented" '  LICENSE = "MIT"'
second_licence "a second LICENSE that is exported" 'export LICENSE = "MIT"'
second_licence "a second LICENSE over two lines" $'LICENSE = \\\n    "MIT"'
second_licence "a second LICENSE after a function" $'do_x() {\n    true \\\n}\nLICENSE = "MIT"'
second_licence "a second LICENSE after a python def" $'def x(d):\n    return 1\nLICENSE = "MIT"'
second_licence "a second LICENSE that appends" 'LICENSE .= " AND MIT"'
for line in '  LICENSE = "MIT"' 'export LICENSE = "MIT"' $'LICENSE = \\\n    "MIT"'; do
	fresh
	swap "$GBE" 'LICENSE = "AGPL-3.0-only"' "$line"
	run python3 "$SCRIPT" "$T"
	LIST=$OUT
	has_line "the only LICENSE is read: ${line%%\"*}" "gbe-network$TAB-${TAB}MIT$TAB" "$TAB$GBE${TAB}Linux image"
done
# unclear_licence <name> <line>: this line beside the one LICENSE is refused, and it is named.
unclear_licence() {
	fresh
	printf '%s\n' "$2" >>"${T:?}/${GBE:?}"
	refuses "$1" "$GBE: LICENSE cannot be read because of the line: $2"
}
unclear_licence "a variable whose name is a variable" "\${NAME} = \"MIT\""
unclear_licence "an unset LICENSE" "unset LICENSE"
fresh
swap "$GBE" 'LICENSE = "AGPL-3.0-only"' 'LICENSE ?= "AGPL-3.0-only"'
refuses "a LICENSE that is only a default" "$GBE: LICENSE cannot be read because of the line: LICENSE ?="
fresh
swap "$GBE" 'LICENSE = "AGPL-3.0-only"' "LICENSE:\${PN} = \"AGPL-3.0-only\""
refuses "a LICENSE of one package alone" "$GBE: LICENSE cannot be read because of the line: LICENSE:"
fresh
printf 'do_x() {\n    LICENSE = "MIT"\n}\nLICENSE[doc] = "MIT"\n' >>"$T/$GBE"
run python3 "$SCRIPT" "$T"
check "a function body and a flag set no LICENSE" 0 "gbe-network$TAB-${TAB}AGPL-3.0-only$TAB"
fresh
swap "$XKMSD" 'LICENSE = "AGPL-3.0-only"' 'LICENSE = "MIT"'
refuses "an xkmsd LICENSE that differs from its row" "$XKMSD: LICENSE is MIT, but the row $XKMSD:SRCREV says AGPL-3.0-only"
fresh
printf 'do_install[noexec] = "1"\n' >>"$T/$GBE"
refuses "a recipe that installs nothing and has no named artifact" "$GBE: sets do_install[noexec]"
for f in "$FTPM" "$IMAGES/trusted-imx95-image.bb" "$IMAGES/trusted-imx95-image-debug.bb"; do
	fresh
	mv -f "${T:?}/${f:?}" "${T:?}/${f%/*}/renamed.bb"
	refuses "a named recipe that is renamed: ${f##*/}" "$f: named in licence-inventory.py, but there is no such recipe"
done
fresh
for f in "${RECIPES[@]}"; do [ "$f" = "$XKMSD" ] || rm -f "${T:?}/${f:?}"; done
refuses "no recipe" "platform-image/recipes-*/**/*.bb: yields no entry"

# Mistakes in the pins and in several sources.
fresh
swap "$TABLE" "scripts/tool-pins.sh:SHELLCHECK_VERSION$TAB" "# "
refuses "a missing row" "scripts/tool-pins.sh:SHELLCHECK_VERSION: pinned at"
fresh
printf '# nothing\n' >"$T/scripts/ahab/requirements.txt"
swap "$GBE" 'LICENSE = ' '# LICENSE = '
refuses "a source that yields nothing, and all errors are printed" "scripts/ahab/requirements.txt: yields no pin" \
	"$GBE: no LICENSE line"
fresh
rm -f "${T:?}/${HOSTTOOLS:?}"
refuses "a source file that is gone" "$HOSTTOOLS: cannot be read"

# Usage.
run python3 "$SCRIPT" "$T" extra
check "two arguments are a usage error" 2 "usage:"
run python3 "$SCRIPT" --list
check "an option is a usage error" 2 "usage:"

finish
