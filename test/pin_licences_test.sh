#!/usr/bin/env bash
# test/pin_licences_test.sh: scripts/pin-licences.py on this repository, and on
# copies of its pin files with one mistake each: a pin without a row, a row
# without a pin, a row read at another value, and a bad row. Offline.
# docs/sbom/README.md.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT="$ROOT/scripts/pin-licences.py"
TABLE=sbom/pin-licences.txt
BSP=secure-world/bsp.lock
MANIFEST=platform-image/manifest.lock
REQS=scripts/ahab/requirements.txt
TOOLS=scripts/tool-pins.sh
DOCKERFILE=build/docker/devcontainer/Dockerfile
XKMSD=platform-image/recipes-security/xkmsd/xkmsd_git.bb
HOSTTOOLS=scripts/platform-image-hosttools.sh
NAMED=("$XKMSD" "$HOSTTOOLS")
SOURCES=(boot-container/inputs.lock "$BSP" system-manager/sm.lock secure-key-handling/ele-lib.lock "$MANIFEST"
	"$REQS" scripts/ahab/build-requirements.txt "$TOOLS" "$DOCKERFILE")
HEX40=1111111111111111111111111111111111111111
HEX64=${HEX40}111111111111111111111111
TAB=$'\t'
T="$TMP_ROOT/tree"

# fresh: a new copy of the pin files, the workflows and the table in $T.
fresh() {
	local f
	rm -rf "${TMP_ROOT:?}/tree"
	for f in "${SOURCES[@]}" "${NAMED[@]}" "$TABLE"; do
		mkdir -p "$T/${f%/*}"
		cp "$ROOT/$f" "$T/$f"
	done
	mkdir -p "$T/.github"
	cp -R "$ROOT/.github/workflows" "$T/.github/workflows"
}

# add <file> <line>: appends the line to the file of the copy.
add() { printf '%s\n' "$2" >>"${T:?}/${1:?}"; }

# swap <file> <old> <new>: replaces the first <old>, which must be there.
swap() {
	local text
	text=$(<"$T/$1")
	[[ "$text" == *"$2"* ]] || fail "swap in $1" "no '$2'"
	printf '%s\n' "${text/"$2"/"$3"}" >"${T:?}/${1:?}"
}

# refuses <name> <substring...>: the check fails on the copy and prints each one.
refuses() {
	local name=$1
	shift
	run python3 "$SCRIPT" --check "$T"
	check "$name" 1 "$@"
}

# bad_row <name> <key> <row> <substring>: the row takes the place of the key's row.
bad_row() {
	local line text=
	fresh
	while IFS= read -r line; do
		[ "${line%%"$TAB"*}" != "$2" ] || line=$3
		text+="$line"$'\n'
	done <"$ROOT/$TABLE"
	printf '%s' "$text" >"$T/$TABLE"
	refuses "$1" "$2" "$4"
}

# The tree.
run make -s -C "$ROOT" pin-licences-check
check "the tree passes" 0 "pin-licences: OK"
run python3 "$SCRIPT" --list
check "--list prints the rows" 0 "$BSP:TFA_COMMIT${TAB}imx-atf${TAB}"
listed=$OUT
expect "--list is sorted" test "$listed" = "$(printf '%s\n' "$listed" | LC_ALL=C sort)"
fresh
run python3 "$SCRIPT" --check "$T"
check "a copy passes" 0 "pin-licences: OK"
run python3 "$SCRIPT"
check "no option is a usage error" 2 "usage:"

# Each row removed in turn.
mapfile -t lines <"$ROOT/$TABLE"
removed=0
missed=
for i in "${!lines[@]}"; do
	case "${lines[i]}" in '#'* | '') continue ;; esac
	key=${lines[i]%%"$TAB"*}
	printf '%s\n' "${lines[@]:0:i}" "${lines[@]:i+1}" >"$T/$TABLE"
	run python3 "$SCRIPT" --check "$T"
	if [ "$RC" -ne 1 ] || [[ "$OUT" != *"$key: pinned at "*"has no row"* ]]; then missed+=" $key"; fi
	removed=$((removed + 1))
done
if [ "$removed" -gt 0 ] && [ -z "$missed" ]; then
	pass "each of the $removed rows removed in turn is named"
else
	fail "each row removed in turn is named" "$removed rows; not refused:$missed"
fi

# A new pin without a row, for each kind of source.
fresh
add boot-container/inputs.lock "m7_sha256=$HEX64"
refuses "a Cortex-M7 digest without its commit" "boot-container/inputs.lock:m7_commit: the pin is missing"
fresh
add boot-container/inputs.lock "m7_commit=$HEX40"
refuses "a Cortex-M7 commit without a digest" "boot-container/inputs.lock:m7_sha256: missing; it completes the pin m7_commit"
add boot-container/inputs.lock "m7_repo=https://example.invalid/trusted-firmware"
add boot-container/inputs.lock "m7_sha256=$HEX64"
refuses "a new lock pin" "boot-container/inputs.lock:m7_commit: pinned at $HEX40 $HEX64, but has no row"
run python3 "$SCRIPT" --list "$T"
check "--list fails as --check does" 1 "boot-container/inputs.lock:m7_commit: pinned at"
fresh
add "$MANIFEST" "layer_meta_new_repo=https://example.org/meta-new"
add "$MANIFEST" "layer_meta_new_commit=$HEX40"
refuses "a new layer" "$MANIFEST:layer_meta_new_commit: pinned at $HEX40, but has no row"
fresh
add "$BSP" "PYWHEEL=newwheel==1.0@sha256:$HEX64"
refuses "a new PYWHEEL line" "$BSP:PYWHEEL newwheel: pinned at 1.0 $HEX64, but has no row"
fresh
add "$REQS" "newpackage==1.0 \\"
add "$REQS" "    --hash=sha256:$HEX64"
refuses "a new requirement" "$REQS:newpackage: pinned at 1.0, but has no row"
fresh
add "$TOOLS" "NEWTOOL_VERSION=1.0"
refuses "a new tool" "$TOOLS:NEWTOOL_VERSION: pinned at 1.0, but has no row"
fresh
printf 'jobs:\n  a:\n    steps:\n      - uses: example/new@%s # v1.0.0\n      - uses: ./local\n' "$HEX40" \
	>"$T/.github/workflows/new.yml"
refuses "a new action" ".github/workflows:example/new: pinned at $HEX40, but has no row"
fresh
add "$DOCKERFILE" "ARG NEW_IMAGE=new:1@sha256:$HEX64"
refuses "a new base image argument" "$DOCKERFILE:NEW_IMAGE: pinned at new:1@sha256:$HEX64, but has no row"
fresh
add "$DOCKERFILE" "FROM new:1@sha256:$HEX64 AS new"
refuses "a new base image in a FROM line" "$DOCKERFILE:FROM new: pinned at new:1@sha256:$HEX64, but has no row"

# A pin that moved without its row, and a row that has no pin.
fresh
run python3 "$SCRIPT" --list
tfa=${OUT#*"$BSP:TFA_COMMIT$TAB"imx-atf"$TAB"}
tfa=${tfa%%"$TAB"*}
swap "$BSP" "TFA_COMMIT=$tfa" "TFA_COMMIT=$HEX40"
refuses "a moved pin" "$BSP:TFA_COMMIT: pinned at $HEX40, but its licence was read at $tfa"
fresh
swap system-manager/sm.lock toolchain_sha256= "toolchain_sha256=0"
refuses "a moved toolchain digest" "system-manager/sm.lock:toolchain_version: pinned at" \
	"system-manager/sm.lock:toolchain_version#newlib: pinned at"
# moved <name> <file> <text before the digest> <key>: another digest or commit of the same length fails.
moved() {
	local text digest new
	fresh
	text=$(<"$T/$2")
	[[ "$text" == *"$3"* ]] || fail "$1" "no '$3' in $2"
	digest=${text#*"$3"}
	digest=${digest%%[!0-9a-f]*}
	new=${HEX64:0:${#digest}}
	swap "$2" "$3$digest" "$3$new"
	refuses "$1" "$2:$4: pinned at " " $new, but its licence was read at " " $digest"
}
moved "a changed go-xkms commit" "$XKMSD" 'SRCREV = "' SRCREV
moved "a changed Go digest" "$XKMSD" 'SRC_URI[go.sha256sum] = "' XKMS_GO_VERSION
moved "a changed build-tools digest" "$HOSTTOOLS" 'BUILDTOOLS_SHA256:-' version
moved "a changed PYWHEEL digest at the same version" "$BSP" 'PYWHEEL=pycparser==3.12@sha256:' "PYWHEEL pycparser"
fresh
add "$TABLE" "$BSP:GONE_COMMIT${TAB}gone${TAB}1${TAB}MIT${TAB}LICENSE${TAB}build${TAB}-"
refuses "an extra row" "$BSP:GONE_COMMIT: $TABLE has a row, but the tree has no such pin"
fresh
add "$TABLE" "$BSP:TFA_COMMIT#gone${TAB}gone${TAB}$tfa${TAB}MIT${TAB}LICENSE${TAB}shipped${TAB}BL31"
refuses "a row of an unknown part" "$BSP:TFA_COMMIT#gone: $TABLE has a row, but PARTS"

# Bad rows.
KEY=$BSP:TFA_COMMIT
IMAGE=$DOCKERFILE:ALPINE_IMAGE
START="$KEY${TAB}imx-atf${TAB}$tfa"
END="shipped${TAB}TF-A BL31"
bad_row "a missing field" "$KEY" "$START${TAB}MIT${TAB}LICENSE${TAB}shipped" "6 fields, not 7"
bad_row "an extra field" "$KEY" "$START${TAB}MIT${TAB}LICENSE${TAB}$END${TAB}x" "8 fields, not 7"
bad_row "an unknown scope" "$KEY" "$START${TAB}MIT${TAB}LICENSE${TAB}other${TAB}-" "unknown scope 'other'"
bad_row "an unread licence" "$KEY" "$START${TAB}UNREAD${TAB}LICENSE${TAB}$END" "licence UNREAD"
bad_row "an unread part of a licence" "$KEY" "$START${TAB}(MIT AND UNREAD)${TAB}LICENSE${TAB}$END" "licence UNREAD"
bad_row "an empty licence" "$KEY" "$START${TAB}${TAB}LICENSE${TAB}$END" "empty licence"
bad_row "a licence that is no expression" "$KEY" "$START${TAB}MIT/X11${TAB}LICENSE${TAB}$END" "is not an SPDX expression"
bad_row "licence '-' outside environment" "$KEY" "$START${TAB}-${TAB}LICENSE${TAB}$END" "licence '-' is for scope environment only"
bad_row "path '-' outside environment" "$KEY" "$START${TAB}MIT${TAB}-${TAB}$END" "licence path '-' is for scope environment"
bad_row "an empty path" "$KEY" "$START${TAB}MIT${TAB}${TAB}$END" "empty path"
bad_row "NOASSERTION with a path" "$KEY" "$START${TAB}NOASSERTION${TAB}LICENSE${TAB}$END" "so its path is '-'"
bad_row "NOASSERTION in an expression" "$KEY" "$START${TAB}MIT AND NOASSERTION${TAB}LICENSE${TAB}$END" "NOASSERTION stands alone"
bad_row "a base image row of another scope" "$IMAGE" "$IMAGE${TAB}alpine${TAB}x${TAB}-${TAB}-${TAB}build${TAB}-" \
	"licence '-' is for scope environment only"
bad_row "NOASSERTION with the path '-' is accepted, and only the value is refused" "$KEY" \
	"$KEY${TAB}imx-atf${TAB}x${TAB}NOASSERTION${TAB}-${TAB}$END" "but its licence was read at x"
expect "NOASSERTION with the path '-' gives one error" test "$OUT" = "pin-licences: ${OUT##*pin-licences: }"
fresh
add "$TABLE" "$START${TAB}MIT${TAB}LICENSE${TAB}$END"
refuses "a duplicate row" "$KEY: $TABLE line " "duplicate row"
fresh
printf '# no row\n' >"$T/$TABLE"
refuses "an empty table" "$TABLE: holds no row"

# Bad pin files.
fresh
add "$BSP" "NEW_OPTION=1"
add "$MANIFEST" "layer_meta_imx_colour=1"
add "$TOOLS" "NEW_THING=1"
refuses "unknown keys, all reported" "$BSP:NEW_OPTION: unknown key" "$MANIFEST:layer_meta_imx_colour: unknown key" \
	"$TOOLS:NEW_THING: unknown key"
fresh
add "$BSP" "TFA_COMMIT=$HEX40"
add "$BSP" "PYWHEEL=nodigest==1.0"
add "$BSP" "no assignment"
refuses "a key set twice and unreadable lines" "$BSP:TFA_COMMIT: set twice" "$BSP:PYWHEEL: not <name>" "is not KEY=value"
fresh
swap "$BSP" "TFA_COMMIT=" "# "
swap "$BSP" "TOOLCHAIN_SHA256=" "# "
refuses "a pin that is gone" "$BSP:TFA_COMMIT: the pin is missing" "$BSP:TOOLCHAIN_SHA256: missing"
fresh
swap "$BSP" "TFA_COMMIT=$tfa" "TFA_COMMIT="
add "$REQS" "loose>=1.0"
refuses "an empty pin and a loose requirement" "$BSP:TFA_COMMIT: the pin has no value" "$REQS: line "
fresh
printf 'jobs:\n  a:\n    steps:\n      - uses: "actions/checkout@%s"\n' "$HEX40" >"$T/.github/workflows/zz.yml"
refuses "an action at two commits" ".github/workflows/zz.yml:actions/checkout: pinned at $HEX40, and at"

missed=
for f in "${SOURCES[@]}"; do
	fresh
	rm -f "${T:?}/${f:?}"
	run python3 "$SCRIPT" --check "$T"
	if [ "$RC" -ne 1 ] || [[ "$OUT" != *"pin-licences: $f: cannot be read"* ]]; then missed+=" $f (missing)"; fi
	printf '# nothing\n' >"${T:?}/${f:?}"
	run python3 "$SCRIPT" --check "$T"
	if [ "$RC" -ne 1 ] || [[ "$OUT" != *"pin-licences: $f: yields no pin"* ]]; then missed+=" $f (no pin)"; fi
done
if [ -z "$missed" ]; then pass "a missing or empty source file"; else fail "a missing or empty source file" "$missed"; fi
fresh
rm -rf "${T:?}/.github/workflows"
refuses "a missing workflow directory" ".github/workflows: cannot be read"
fresh
rm -f "${T:?}/${TABLE:?}"
refuses "a missing table" "$TABLE: cannot be read"

# The recipe and the script of which only named assignments are read.
missed=
for f in "${NAMED[@]}"; do
	fresh
	rm -f "${T:?}/${f:?}"
	run python3 "$SCRIPT" --check "$T"
	if [ "$RC" -ne 1 ] || [[ "$OUT" != *"pin-licences: $f: cannot be read"* ]]; then missed+=" $f"; fi
	: >"${T:?}/${f:?}"
	run python3 "$SCRIPT" --check "$T"
	if [ "$RC" -ne 1 ] || [[ "$OUT" != *"pin-licences: $f: yields no pin"* ]]; then missed+=" $f (empty)"; fi
done
expect "a missing or empty recipe or script${missed:+:$missed}" test -z "$missed"
for name in XKMS_TAG SRCREV XKMS_GO_VERSION 'SRC_URI[go.sha256sum]'; do
	fresh
	swap "$XKMSD" $'\n'"$name = " $'\n'"# $name = "
	refuses "the recipe without $name" "$XKMSD:$name: the assignment is missing"
done
for name in version sha256; do
	fresh
	swap "$HOSTTOOLS" $'\n'"$name=" $'\n'"# $name="
	refuses "the script without $name" "$HOSTTOOLS:$name: the assignment is missing"
done
fresh
add "$XKMSD" "SRCREV:frdm = \"$HEX40\""
add "$HOSTTOOLS" "version=1"
refuses "a second assignment" "$XKMSD:SRCREV: set twice" "$HOSTTOOLS:version: set twice"
# second <name> <assignment> <line>: another value in a second line is refused, the first line stays.
second() {
	fresh
	add "$XKMSD" "$3"
	refuses "$1" "$XKMSD:$2: set twice"
}
for name in SRCREV 'SRC_URI[go.sha256sum]'; do
	value=$HEX64
	[ "$name" != SRCREV ] || value=$HEX40
	second "a second $name that is indented" "$name" "  $name = \"$value\""
	second "a second $name that is exported" "$name" "export $name = \"$value\""
	second "a second $name over two lines" "$name" "$name = \\"$'\n'"    \"$value\""
	second "a second $name that is a default" "$name" "$name ??= \"$value\""
	second "a second $name after a function" "$name" $'do_x() {\n    true \\\n}\n'"$name = \"$value\""
	for line in "unset $name" "\${NAME} = \"$value\""; do
		fresh
		add "$XKMSD" "$line"
		refuses "$name beside the line ${line%% =*}" "$XKMSD:$name: the value cannot be read because of the line: $line"
	done
done
fresh
swap "$XKMSD" 'SRCREV = "' 'SRCREV ?= "'
refuses "a SRCREV that is only a default" "$XKMSD:SRCREV: the value cannot be read because of the line: SRCREV ?="
fresh
add "$XKMSD" "do_x() {"$'\n'"    SRCREV = \"$HEX40\""$'\n'"}"
add "$XKMSD" "SRC_URI[other.sha256sum] = \"$HEX64\""
run python3 "$SCRIPT" --check "$T"
check "a function body and another flag set no pin" 0 "pin-licences: OK"
fresh
add "$HOSTTOOLS" "  export version=1"
add "$HOSTTOOLS" $'\tsha256='"$HEX64"
refuses "a second assignment in the script that is indented" "$HOSTTOOLS:version: set twice" "$HOSTTOOLS:sha256: set twice"
fresh
swap "$XKMSD" 'SRCREV = "' 'SRCREV = "main'
swap "$XKMSD" 'XKMS_GO_VERSION = "' "XKMS_GO_VERSION = \"\${OTHER}"
refuses "a value that pins nothing" "$XKMSD:SRCREV: not a full lower-case digest or commit" \
	"$XKMSD:XKMS_GO_VERSION: not a plain value"

finish
