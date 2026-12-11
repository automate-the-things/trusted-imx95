#!/usr/bin/env bash
# Row #382's scope as a test: the board tools burn no fuse, move no life
# cycle and provision no key. A static scan of every executable file under
# scripts/xkms/ and scripts/board-rescue/, and of scripts/xkmsd-build-check.py,
# for access to fuses or OTP words, the life cycle, RPMB and enclave key
# import. Full-line comments are skipped. Each hit prints
# "<file>: <token> (<reason>)" and fails the test.
#
# The scan is then run against mutant copies of the scanned files: one per
# token, each with one non-comment line holding that token, must fail naming
# the file and the token; the same token on a full-line comment must pass;
# a root with no scanned file must fail.
#
# Usage: bash test/xkms_board_scope_test.sh [<root>]   (default: the repo root)
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=${1:-$(dirname "$here")}
[ "$#" -le 1 ] || {
	echo "usage: $0 [<root>]" >&2
	exit 2
}
[ -d "$root" ] || {
	echo "xkms_board_scope_test: no directory $root" >&2
	exit 2
}

FAILS=0
fail() {
	echo "FAIL $1: ${2:-}"
	FAILS=$((FAILS + 1))
}
ok() { # ok <name> <command...>
	local name=$1
	shift
	if "$@"; then echo "ok   $name"; else fail "$name" "$*"; fi
}
has() { case $1 in *"$2"*) return 0 ;; esac; return 1; }

# One token per line: <token>|<reason>. Tokens match case-insensitively as
# fixed strings. Each is narrow enough that no legitimate line in the tree
# holds it ("fuse" alone would match "refuse"). A "+" splits a token where the
# whole word would trip test/no_lifecycle_close_test.sh, which scans this file
# too; it is removed below, so the full tokens exist only at run time.
TOKENS=$(
	cat <<'EOF'
fuse+ prog|programs a fuse word
fuse+ override|overrides a fuse word in the shadow registers
fuse read|reads a fuse word
fuse sense|reads a fuse word from the fuse array
write+_fuse|programs a fuse word
ele+_write+_fuse|programs a fuse word through the enclave
fuse+_prog|programs a fuse word
fuse+_override|overrides a fuse word in the shadow registers
ocotp|touches the OTP controller
nvmem|reads or writes OTP words through the nvmem interface
lifecycle|moves or queries the device life cycle
life_cycle|moves or queries the device life cycle
life-cycle|moves or queries the device life cycle
ahab+_close|closes the device life cycle
oem+_closed|moves the life cycle to the closed state of the OEM
rpmb|reads, writes or keys the replay-protected partition
key_import|imports a key into the enclave
import_key|imports a key into the enclave
key import|imports a key into the enclave
import-key|imports a key into the enclave
key-import|imports a key into the enclave
EOF
)
TOKENS=${TOKENS//+/}

# scanned_files <root>: the files the scan reads, relative to <root>, one per line.
scanned_files() {
	local r=$1 f
	{
		for d in scripts/xkms scripts/board-rescue; do
			[ -d "$r/$d" ] || continue
			find "$r/$d" -type f
		done
		[ ! -f "$r/scripts/xkmsd-build-check.py" ] || echo "$r/scripts/xkmsd-build-check.py"
	} | sort | while IFS= read -r f; do
		[ -x "$f" ] && echo "${f#"$r"/}"
	done
	return 0
}

# scan <root>: prints one line per hit; exit 0 clean, 1 on a hit or no file.
scan() {
	local r=$1 files rel tok reason body hits=0
	files=$(scanned_files "$r")
	if [ -z "$files" ]; then
		echo "$r: no executable file under scripts/xkms/ or scripts/board-rescue/"
		return 1
	fi
	body=$(mktemp)
	while IFS= read -r rel; do
		grep -v -E '^[[:space:]]*#' "$r/$rel" >"$body" || :
		while IFS='|' read -r tok reason; do
			if grep -q -i -F -e "$tok" "$body"; then
				echo "$rel: $tok ($reason)"
				hits=$((hits + 1))
			fi
		done <<<"$TOKENS"
	done <<<"$files"
	rm -f "$body"
	[ "$hits" -eq 0 ]
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

out=$(scan "$root") && rc=0 || rc=$?
ok "the tree holds no fuse, OTP, life-cycle, RPMB or key-import access" test "$rc" -eq 0
[ "$rc" -eq 0 ] || echo "$out"
files=$(scanned_files "$root")
nfiles=$(echo "$files" | grep -c . || :)
ok "the scan reads files from both trees and the build check" \
	test "$(echo "$files" | grep -c -E '^scripts/(xkms/|board-rescue/|xkmsd-build-check\.py$)' || :)" -eq "$nfiles"
for want in scripts/xkms/ scripts/board-rescue/ scripts/xkmsd-build-check.py; do
	ok "the scan reads $want" has "$files" "$want"
done

# copy_root <dest>: the scanned files of $root under <dest>, modes kept.
copy_root() {
	local d=$1 rel
	while IFS= read -r rel; do
		mkdir -p "$d/$(dirname "$rel")"
		cp -p "$root/$rel" "$d/$rel"
	done <<<"$files"
}

mkdir "$tmp/empty"
out=$(scan "$tmp/empty") && rc=0 || rc=$?
ok "a root with no scanned file fails" test "$rc" -eq 1
ok "a root with no scanned file says so" has "$out" "no executable file"

i=0
while IFS='|' read -r tok _; do
	i=$((i + 1))
	# One file per token, taken round the list, so each tree gets mutants.
	# The line starts after a newline: a file may end without one.
	rel=$(echo "$files" | sed -n "$(((i - 1) % nfiles + 1))p")
	m=$tmp/m$i
	copy_root "$m"
	printf '\n: %s\n' "$tok" >>"$m/$rel"
	out=$(scan "$m") && rc=0 || rc=$?
	ok "mutant '$tok' in $rel fails" test "$rc" -eq 1
	ok "mutant '$tok' names the file and the token" has "$out" "$rel: $tok ("

	c=$tmp/c$i
	copy_root "$c"
	printf '\n  # %s\n' "$tok" >>"$c/$rel"
	out=$(scan "$c") && rc=0 || rc=$?
	ok "'$tok' on a full-line comment in $rel passes" test "$rc" -eq 0
	rm -rf "$m" "$c"
done <<<"$TOKENS"

# Board-tool stand-ins: one executable script per call name that burns a fuse word, each
# calling it as a tool would. The scan must reject each one and name the call
# name itself: the enclave's longer name must be caught by its own token, not
# only through the shorter one. The names are split with "+" as in TOKENS above.
STANDINS='write+_fuse ele+_write+_fuse fuse+_prog fuse+_override'
for tok in ${STANDINS//+/}; do
	m=$tmp/s-$tok
	copy_root "$m"
	mkdir -p "$m/scripts/xkms"
	rel=scripts/xkms/standin-$tok.sh
	printf '#!/bin/sh\nset -eu\n%s 0 0 0\n' "$tok" >"$m/$rel"
	chmod 755 "$m/$rel"
	out=$(scan "$m") && rc=0 || rc=$?
	ok "a board tool calling $tok fails the scan" test "$rc" -eq 1
	ok "a board tool calling $tok is named with the token" has "$out" "$rel: $tok ("
	rm -rf "$m"
done

# A non-executable file is not scanned: the plan scans executable files only.
m=$tmp/nx
copy_root "$m"
mkdir -p "$m/scripts/xkms"
printf ': %s\n' "$(echo "$TOKENS" | sed -n '1s/|.*//p')" >"$m/scripts/xkms/notes.txt"
chmod 644 "$m/scripts/xkms/notes.txt"
out=$(scan "$m") && rc=0 || rc=$?
ok "a non-executable file is not scanned" test "$rc" -eq 0

if [ "$FAILS" -ne 0 ]; then
	echo "xkms_board_scope_test: $FAILS failure(s)"
	exit 1
fi
echo "xkms_board_scope_test: all passed"
