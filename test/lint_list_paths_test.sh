#!/usr/bin/env bash
# The Makefile lint file list tests -f on every branch (a tracked path deleted
# from the work tree is skipped) and keeps a tracked path with a space as one
# path. Runs the real Makefile in a scratch git repo, then a copy with both
# fixes reverted, which must fail.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0

mkrepo() { # mkrepo <dir> <makefile>
	mkdir -p "$1"
	cp "$2" "$1/Makefile"
	(
		cd "$1"
		git init -q .
		git config user.email t@example.invalid
		git config user.name t
		git config commit.gpgsign false
		printf '#!/bin/sh\ntrue\n' >gone.sh
		printf '#!/bin/sh\ntrue\n' >"a b.sh"
		printf '#!/bin/sh\ntrue\n' >keep.sh
		printf 'x = 1\n' >gone.py
		git add -A
		git commit -q -m scratch
		rm gone.sh gone.py
		# The Makefile includes this file; untracked, so it is not linted.
		mkdir scripts
		cp "$here/scripts/tool-pins.sh" scripts/
	)
}

check() { # check <label> <dir>; prints PASS/FAIL, bumps fails on FAIL
	local out ok=1
	out=$(cd "$2" && make --no-print-directory lint-files 2>&1) || ok=0
	[ "$ok" = 1 ] && [ "$out" = $'SH a b.sh\nSH keep.sh' ] || ok=0
	if [ "$ok" = 1 ]; then echo "PASS: $1"; else echo "FAIL: $1"; fails=$((fails + 1)); fi
}

mkrepo "$tmp/real" "$here/Makefile"
check "deleted .sh/.py skipped, 'a b.sh' one path" "$tmp/real"

# Revert both fixes in a copy: no -f test before the extension branches, no
# space encoding.
mk=$(<"$here/Makefile")
# The patterns are Makefile text, not shell expansions.
# shellcheck disable=SC2016
mk=${mk//'[ -f "$$f" ] || continue; e='/'e='}
# shellcheck disable=SC2016
mk=${mk//'e=${f// /@SP@}'/'e=$f'}
printf '%s\n' "$mk" >"$tmp/reverted.mk"
mkrepo "$tmp/rev" "$tmp/reverted.mk"
rev_fails=$fails
check "reverted" "$tmp/rev" >/dev/null || true
if [ "$fails" = "$rev_fails" ]; then
	echo "FAIL: the test passes with the fix reverted"
	fails=$((fails + 1))
else
	fails=$rev_fails
	echo "PASS: fails with the fix reverted"
fi

[ "$fails" = 0 ] || exit 1
echo "lint_list_paths_test: OK"
