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

# Revert each fix on its own, in a copy of the Makefile. The patterns are
# Makefile text (doubled $$), not shell expansions; a pattern that matches
# nothing fails the test, so a Makefile edit cannot silently void a revert.
mk=$(<"$here/Makefile")
# shellcheck disable=SC2016
pat_a='[ -f "$$f" ] || continue; e='
# shellcheck disable=SC2016
pat_b='e=$${f// /@SP@}'

revert() { # revert <name> <pattern> <replacement>; writes $tmp/<name>.mk
	local m=${mk//"$2"/"$3"}
	if [ "$m" = "$mk" ]; then
		echo "FAIL: revert $1 matched nothing in the Makefile"
		fails=$((fails + 1))
		return 1
	fi
	printf '%s\n' "$m" >"$tmp/$1.mk"
}

out_of() { (cd "$1" && make --no-print-directory lint-files 2>&1) || true; }

# A: no -f test before the extension branches.
if revert a "$pat_a" 'e='; then
	mkrepo "$tmp/rev_a" "$tmp/a.mk"
	out=$(out_of "$tmp/rev_a")
	echo "revert A output: $(printf '%s' "$out" | tr '\n' '|')"
	case $'\n'$out$'\n' in
	*$'\nSH gone.sh\n'*$'\nPY gone.py\n'*) echo "PASS: revert A lists gone.sh and gone.py again" ;;
	*) echo "FAIL: revert A does not list the deleted files"; fails=$((fails + 1)) ;;
	esac
fi

# B: no space-safe handling.
# shellcheck disable=SC2016
if revert b "$pat_b" 'e=$$f'; then
	mkrepo "$tmp/rev_b" "$tmp/b.mk"
	out=$(out_of "$tmp/rev_b")
	echo "revert B output: $(printf '%s' "$out" | tr '\n' '|')"
	case $'\n'$out$'\n' in
	*$'\nSH a b.sh\n'*) echo "FAIL: revert B still lists 'a b.sh' as one path"; fails=$((fails + 1)) ;;
	*$'\nSH a\n'*) echo "PASS: revert B splits 'a b.sh' into 'SH a'" ;;
	*) echo "FAIL: revert B output unexpected"; fails=$((fails + 1)) ;;
	esac
fi

# A tracked name git quotes (here a '"') or one holding @SP@ fails the lint
# targets with a message naming it; it is never dropped from lint.
mkbad() { # mkbad <dir> <makefile> <file name>
	mkrepo "$1" "$2"
	(
		cd "$1"
		printf '#!/bin/sh\ntrue\n' >"$3"
		git add -- "$3"
		git commit -q -m bad
	)
}
expect_fail() { # expect_fail <label> <dir> <target> <text the error names>
	local out ok=1
	out=$(cd "$2" && make --no-print-directory "$3" 2>&1) && ok=0
	case $out in *"$4"*) ;; *) ok=0 ;; esac
	if [ "$ok" = 1 ]; then echo "PASS: $1"; else
		echo "FAIL: $1: $(printf '%s' "$out" | tr '\n' '|')"
		fails=$((fails + 1))
	fi
}
mkbad "$tmp/quoted" "$here/Makefile" 'q"x.sh'
expect_fail "quoted name fails lint-files" "$tmp/quoted" lint-files '"q\"x.sh"'
expect_fail "quoted name fails lint-shell" "$tmp/quoted" lint-shell '"q\"x.sh"'
mkbad "$tmp/sp" "$here/Makefile" 'x@SP@y.sh'
expect_fail "@SP@ name fails lint-files" "$tmp/sp" lint-files '  x@SP@y.sh'
expect_fail "@SP@ name fails lint-python" "$tmp/sp" lint-python '  x@SP@y.sh'

# C: without the refusal, the quoted name is silently dropped (lint-files OK).
# shellcheck disable=SC2016
if revert c "'\"'* | *@SP@*) echo LINT_BAD_PATH; continue ;; " ''; then
	mkbad "$tmp/rev_c" "$tmp/c.mk" 'q"x.sh'
	if out=$(cd "$tmp/rev_c" && make --no-print-directory lint-files 2>&1) && [ "$out" = $'SH a b.sh\nSH keep.sh' ]; then
		echo "PASS: revert C drops the quoted name silently"
	else
		echo "FAIL: revert C output unexpected: $(printf '%s' "$out" | tr '\n' '|')"
		fails=$((fails + 1))
	fi
fi

# The lint-python OK line names a spaced script decoded.
mkrepo "$tmp/py" "$here/Makefile"
(
	cd "$tmp/py"
	printf 'x = 1\n' >"s p.py"
	git add -- "s p.py"
	git commit -q -m py
)
if out=$(cd "$tmp/py" && make --no-print-directory lint-python 2>&1) && [ "$out" = "lint-python: OK (1 scripts: s p.py)" ]; then
	echo "PASS: lint-python OK line decodes 's p.py'"
else
	echo "FAIL: lint-python OK line: $(printf '%s' "$out" | tr '\n' '|')"
	fails=$((fails + 1))
fi

[ "$fails" = 0 ] || exit 1
echo "lint_list_paths_test: OK"
