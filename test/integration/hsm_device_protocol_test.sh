#!/usr/bin/env bash
# The hsm-device-protocol row end to end through make: make hdp-boundary-check
# on the repository (the row holds: go-xkms defines the wire protocol and
# xkmsd, this repository defines neither) and on a copy that breaks the
# boundary with a protocol schema or an untagged go-xkms fetch. Runs
# offline on a read-only root (make integration-test, make
# integration-test-hsm-device-protocol); writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

run make -s -C "$ROOT" hdp-boundary-check
check "make hdp-boundary-check: the repository keeps the hsm-device-protocol row" 0 \
	"ok B1 row" "ok B3 no-protocol" "ok B4 owner" "hdp-boundary-check: OK (6 checks"

# hdp_tree <dir>: the files the check reads, copied under <dir>.
hdp_tree() {
	mkdir -p "$1/docs/references" "$1/public-surface"
	cp "$ROOT/docs/SPEC.md" "$1/docs/"
	cp "$ROOT/docs/references/README.md" "$1/docs/references/"
	cp -R "$ROOT/docs/hsm-device-protocol" "$1/docs/"
	printf 'hdp_device_side_release=none\nhdp_device_side_commit=none\n' >"$1/public-surface/surfaces.lock"
}

t="$TMP_ROOT/tree"
hdp_tree "$t"
printf 'syntax = "proto3";\n' >"$t/docs/hsm-device-protocol/wire.proto"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$t"
check "make hdp-boundary-check: a tree that defines a wire protocol breaks the row" nonzero \
	"FAIL B3 no-protocol" "wire.proto defines a wire protocol"

t="$TMP_ROOT/untagged"
hdp_tree "$t"
mkdir -p "$t/platform-image"
printf 'SRC_URI = "git://example.invalid/go-xkms;protocol=https;nobranch=1"\nSRCREV = "0123"\n' \
	>"$t/platform-image/xkmsd_git.bb"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$t"
check "make hdp-boundary-check: a recipe that fetches go-xkms without a tag breaks the row" nonzero \
	"FAIL B5 release" "no tag= in the go-xkms SRC_URI entry" "1 of 6 checks break"

# HDP_TREE is a path, never shell source: a directory whose name holds a
# backtick command, a $( ) command and a space reaches the check literally and
# no command runs. The directory lives under $TMP_ROOT, never in the clone.
HDP_MARK="$TMP_ROOT/hdp-mark-backtick"
HDP_MARK2="$TMP_ROOT/hdp-mark-dollar"
export HDP_MARK HDP_MARK2
rm -f "$HDP_MARK" "$HDP_MARK2"
t="$TMP_ROOT/inj/a \`touch \"\$HDP_MARK\"\` \$(touch \"\$HDP_MARK2\") b"
hdp_tree "$t"
run env HDP_TREE="$t" make -s -C "$ROOT" hdp-boundary-check
check "make hdp-boundary-check: a tree path with a backtick, \$( ) and a space reaches the check literally" 0 \
	"hdp-boundary-check: OK (6 checks"
expect "make hdp-boundary-check: no command in the tree path ran" \
	test ! -e "$HDP_MARK" -a ! -e "$HDP_MARK2"
run make -s -C "$ROOT" hdp-boundary-check HDP_TREE="$t/docs/none \`touch \"\$HDP_MARK\"\`"
check "make hdp-boundary-check: a command-line path with a backtick and a dollar sign is refused, not run" 2 \
	"hdp-boundary-check: a command-line HDP_TREE holding a dollar sign is refused"
expect "make hdp-boundary-check: the command-line backtick did not run" test ! -e "$HDP_MARK"

# Make runs a function in a command-line variable while it builds the recipe
# environment: a literal $(shell ...) on the command line is refused before it
# runs, and the same text in the environment reaches the check as a path that
# does not exist (exit 2) with no command run.
HDP_MARK3="$TMP_ROOT/hdp-mark-shell-cmdline"
HDP_MARK4="$TMP_ROOT/hdp-mark-shell-env"
rm -f "$HDP_MARK3" "$HDP_MARK4"
run make -s -C "$ROOT" hdp-boundary-check "HDP_TREE=$TMP_ROOT/\$(shell touch $HDP_MARK3)"
check "make hdp-boundary-check: a command-line \$(shell ...) HDP_TREE is refused" 2 \
	"a command-line HDP_TREE holding a dollar sign is refused"
expect "make hdp-boundary-check: the command-line \$(shell ...) did not run" test ! -e "$HDP_MARK3"
run env HDP_TREE="$TMP_ROOT/\$(shell touch $HDP_MARK4)" make -s -C "$ROOT" hdp-boundary-check
check "make hdp-boundary-check: an environment \$(shell ...) HDP_TREE reaches the check literally, unreadable" 2 \
	"hdp-boundary-check:" "No such file or directory"
expect "make hdp-boundary-check: the environment \$(shell ...) did not run" test ! -e "$HDP_MARK4"

finish
