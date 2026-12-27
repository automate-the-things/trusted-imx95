#!/usr/bin/env bash
# test/pins_drift_check_test.sh: scripts/pins-drift-check.sh passes on the real
# tree and, on scratch trees, fails naming file, line and the pin when a doc or
# script restates a python or alpine version that moved. Offline; temp files.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK=$ROOT/scripts/pins-drift-check.sh
PINS=$ROOT/scripts/tool-pins.sh

# The current versions come from the pin file. A stale one has a higher minor
# version, so it never equals the pin and neither is a dotted prefix of the other.
# shellcheck disable=SC1090
PY=$(. "$PINS" && echo "$SW_PYTHON_VERSION")
# shellcheck disable=SC1090
AL=$(. "$PINS" && echo "$ALPINE_VERSION")
# minor <version> <n>: <major>.<minor + n> of the version.
minor() {
	[[ "$1" =~ ^([0-9]+)\.([0-9]+)(\.[0-9]+)*$ ]] || { echo "pins_drift_check_test: '$1' is not a dotted version" >&2; return 1; }
	echo "${BASH_REMATCH[1]}.$((10#${BASH_REMATCH[2]} + $2))"
}
AL_MINOR=$(minor "$AL" 0)
PY_STALE=$(minor "$PY" 1) PY_STALE2=$(minor "$PY" 2)
AL_STALE=$(minor "$AL" 1) AL_STALE2=$(minor "$AL" 2)

run bash "$CHECK"
check "real tree passes" 0 "pins-drift-check: OK"

# tree <name>: a scratch root with docs/, scripts/ and test/ directories.
N=0
tree() {
	N=$((N + 1))
	T=$TMP_ROOT/tree.$N
	mkdir -p "$T/docs/a" "$T/scripts" "$T/test"
}

tree
printf 'intro\nbase python:%s-slim-bookworm and alpine:%s and alpine:%s\n' "$PY" "$AL_MINOR" "$AL" >"$T/docs/a/ok.md"
run bash "$CHECK" "$PINS" "$T"
check "agreeing restatements pass" 0 "OK (3 restated pins in 1 files)"

tree
printf 'intro\nbase image\nuse python:%s-slim-bookworm here\n' "$PY_STALE" >"$T/docs/a/stale.md"
run bash "$CHECK" "$PINS" "$T"
check "stale python in a doc" 1 "docs/a/stale.md:3" "SW_PYTHON_VERSION is $PY" "python:$PY_STALE-slim"

tree
printf '#!/bin/sh\nFROM=alpine:%s\n' "$AL_STALE" >"$T/scripts/x.sh"
run bash "$CHECK" "$PINS" "$T"
check "stale alpine in a script" 1 "scripts/x.sh:2" "ALPINE_VERSION is $AL" "alpine:$AL_STALE"

tree
printf 'a alpine:%s b alpine:%s c python:%s-slim\n' "$AL_STALE2" "$AL_MINOR" "$PY_STALE2" >"$T/test/y_test.sh"
run bash "$CHECK" "$PINS" "$T"
check "two stale pins on one line" 1 "test/y_test.sh:1" "alpine:$AL_STALE2" "python:$PY_STALE2-slim" "2 stale"

tree
for f in scripts/tool-pins.sh test/pins_check_test.sh test/ci_scripts_test.sh test/integration/make_targets_test.sh; do
	mkdir -p "$T/${f%/*}"
	printf 'python:%s-slim alpine:%s\n' "$PY_STALE" "$AL_STALE" >"$T/$f"
done
run bash "$CHECK" "$PINS" "$T"
check "excluded files are not flagged" 0 "OK (0 restated pins in 0 files)"

run bash "$CHECK" "$TMP_ROOT/none.sh"
check "missing pin file" 1 "no such file"
run bash "$CHECK" "$PINS" "$TMP_ROOT/nodir"
check "missing root" 1 "no such directory"

# A pin file that lacks one of the two versions fails, also on a tree that
# restates none.
tree
PINS_TEXT=$(<"$PINS")
for v in SW_PYTHON_VERSION ALPINE_VERSION; do
	printf '%s\n' "${PINS_TEXT/$'\n'"$v="/$'\n'"X_$v="}" >"$TMP_ROOT/pins.$v"
	run env -u "$v" bash "$CHECK" "$TMP_ROOT/pins.$v" "$T"
	check "pin file without $v" 1 "$v is not defined"
done

# A moved pin makes a formerly agreeing doc fail.
tree
printf 'python:%s-slim-bookworm\n' "$PY" >"$T/docs/a/ok.md"
printf '%s\n' "$(<"$PINS")" >"$TMP_ROOT/pins.moved"
printf 'SW_PYTHON_VERSION=%s\n' "$PY_STALE" >>"$TMP_ROOT/pins.moved"
run bash "$CHECK" "$TMP_ROOT/pins.moved" "$T"
check "a moved SW_PYTHON_VERSION flags the doc" 1 "docs/a/ok.md:1" "SW_PYTHON_VERSION is $PY_STALE"

finish
