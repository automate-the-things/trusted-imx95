#!/usr/bin/env bash
# Tests for scripts/optee-cve-check.py: the OP-TEE CVE state of an
# imx-optee-os tree against a CVE table. Fixture trees and tables are written
# at run time under $TMP_ROOT; no vendor tree is committed. Also checks that
# secure-world/optee-cves.txt lists exactly the CVEs
# docs/secure-world/architecture.md names.
set -euo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/scripts/optee-cve-check.py"
TABLE="$ROOT/secure-world/optee-cves.txt"
ARCH="$ROOT/docs/secure-world/architecture.md"
# A well-formed fix commit made at run time (40 hex digits).
C=$(printf '%040d' 0)

# mk_table <file> <line...>: a table with the comment header and the lines.
mk_table() {
	local f=$1
	shift
	printf '# cve commit path pattern\n' >"$f"
	printf '%s\n' "$@" >>"$f"
}

# mk_tree <dir>: a tree holding both fixture files with their fix patterns.
mk_tree() {
	mkdir -p "$1/core/kernel" "$1/core/tee"
	printf 'static int f(void)\n{\n\tif (len > MAX_LEN)\n\t\treturn -1;\n}\n' >"$1/core/kernel/a.c"
	printf 'res = check_bounds(buf, sz);\n' >"$1/core/tee/b.c"
}

chk() { run python3 "$CHECK" "$@"; }

# as_nobody <cmd...>: runs the command as uid and gid 65534 with no
# supplementary groups. When the privileges cannot be dropped it fails (no
# python3, or setuid refused); it never runs the command as the caller.
as_nobody() {
	python3 -I -c 'import os,sys; os.setgroups([]); os.setgid(65534); os.setuid(65534); os.execvp(sys.argv[1], sys.argv[1:])' "$@"
}

T="$TMP_ROOT/fixed"
mk_tree "$T"
TAB="$TMP_ROOT/table.txt"
mk_table "$TAB" \
	"CVE-2001-0001 $C core/kernel/a.c if(len>MAX_LEN)return-1;" \
	"CVE-2001-0002   $C	core/tee/b.c   check_bounds(buf,"

# 1. A tree holding every fixed file and pattern.
chk --tree "$T" --table "$TAB"
check "fixed tree: every CVE PASS fixed, exit 0" 0 \
	"PASS fixed: CVE-2001-0002 core/tee/b.c contains the fix pattern (fix $C)" \
	"PASS fixed: CVE-2001-0001 core/kernel/a.c contains the fix pattern (fix $C)" \
	"SUMMARY optee-cves: fixed=2 open=0 unread=0"
chk --tree "$T" --table "$TAB" --strict
check "fixed tree: --strict exits 0" 0 "SUMMARY optee-cves: fixed=2 open=0 unread=0"

# 2. A tree lacking one pattern, then lacking one file: FAIL open naming the
# CVE and the file; exit 0, and 1 under --strict.
O="$TMP_ROOT/open"
mk_tree "$O"
printf 'res = 0;\n' >"$O/core/tee/b.c"
chk --tree "$O" --table "$TAB"
check "open tree: FAIL open, exit 0" 0 \
	"PASS fixed: CVE-2001-0001 core/kernel/a.c contains the fix pattern" \
	"FAIL open: CVE-2001-0002 core/tee/b.c lacks the fix pattern (fix $C)" \
	"SUMMARY optee-cves: fixed=1 open=1 unread=0"
chk --tree "$O" --table "$TAB" --strict
check "open tree: --strict exits 1" 1 "FAIL open: CVE-2001-0002 core/tee/b.c"
rm "$O/core/tee/b.c"
chk --tree "$O" --table "$TAB" --strict
check "absent file: FAIL open, --strict exits 1" 1 \
	"FAIL open: CVE-2001-0002 core/tee/b.c is absent from the tree (fix $C)"
# The match ignores whitespace but not other characters.
printf 'if (len >= MAX_LEN)\n\treturn -1;\n' >"$O/core/kernel/a.c"
chk --tree "$O" --table "$TAB"
check "a near-miss pattern is open" 0 "FAIL open: CVE-2001-0001 core/kernel/a.c lacks the fix pattern" \
	"SUMMARY optee-cves: fixed=0 open=2 unread=0"

# 3. UNREAD fields: FAIL unread naming the CVE and what was not read.
U="$TMP_ROOT/unread.txt"
mk_table "$U" \
	"CVE-2001-0001 $C core/kernel/a.c if(len>MAX_LEN)return-1;" \
	"CVE-2001-0003 UNREAD UNREAD UNREAD" \
	"CVE-2001-0004 $C core/tee/b.c UNREAD"
chk --tree "$T" --table "$U"
check "UNREAD: FAIL unread, exit 0" 0 \
	"FAIL unread: CVE-2001-0003 UNREAD: commit path pattern not read from the advisory" \
	"FAIL unread: CVE-2001-0004 core/tee/b.c: pattern not read from the advisory" \
	"SUMMARY optee-cves: fixed=1 open=0 unread=2"
chk --tree "$T" --table "$U" --strict
check "UNREAD: --strict exits 1" 1 "SUMMARY optee-cves: fixed=1 open=0 unread=2"

# 3b. A CVE fixed by a series of three commits: fixed only with all three
# components; a partial backport (one or two of three) stays open, names the
# missing ones, and fails --strict.
C1=$(printf '1%039d' 0)
C2=$(printf '2%039d' 0)
C3=$(printf '3%039d' 0)
M="$TMP_ROOT/multi.txt"
mk_table "$M" \
	"CVE-2001-0005 $C1 core/kernel/a.c if(len>MAX_LEN)return-1;" \
	"CVE-2001-0005 $C2 core/tee/b.c check_bounds(buf," \
	"CVE-2001-0005 $C3 core/tee/c.c third_part();"
P="$TMP_ROOT/partial"
mk_tree "$P"
chk --tree "$P" --table "$M" --strict
check "partial backport, 2 of 3: open, --strict exits 1" 1 \
	"FAIL open: CVE-2001-0005 1 of 3 fix components missing: core/tee/c.c is absent from the tree (fix $C3)" \
	"SUMMARY optee-cves: fixed=0 open=1 unread=0"
printf 'res = 0;\n' >"$P/core/tee/b.c"
chk --tree "$P" --table "$M" --strict
check "partial backport, 1 of 3: open, --strict exits 1" 1 \
	"FAIL open: CVE-2001-0005 2 of 3 fix components missing: core/tee/b.c lacks the fix pattern (fix $C2); core/tee/c.c is absent" \
	"SUMMARY optee-cves: fixed=0 open=1 unread=0"
mk_tree "$P"
printf 'x = third_part();\n' >"$P/core/tee/c.c"
chk --tree "$P" --table "$M" --strict
check "all 3 components: PASS fixed, --strict exits 0" 0 \
	"PASS fixed: CVE-2001-0005 all 3 fix components present: core/kernel/a.c contains the fix pattern (fix $C1)" \
	"SUMMARY optee-cves: fixed=1 open=0 unread=0"

# 4. Malformed tables and a bad --tree: exit 2 with a message.
bad() {
	local name=$1 want=$2
	shift 2
	mk_table "$TMP_ROOT/bad.txt" "$@"
	chk --tree "$T" --table "$TMP_ROOT/bad.txt"
	check "malformed: $name exits 2" 2 "optee-cve-check: " "$want"
}
bad "three fields" "want 4 fields" "CVE-2001-0001 $C core/kernel/a.c"
bad "five fields" "want 4 fields" "CVE-2001-0001 $C core/kernel/a.c a b"
bad "not a CVE identifier" "is not a CVE-<yyyy>-<n> identifier" "CVE-01-1 $C core/kernel/a.c x"
bad "duplicate component" "duplicate CVE-2001-0001 core/kernel/a.c component (first at line 2)" \
	"CVE-2001-0001 $C core/kernel/a.c x" "CVE-2001-0001 UNREAD core/kernel/a.c x"
bad "short commit" "is neither 40 lower-case hex digits nor UNREAD" "CVE-2001-0001 abc123 core/kernel/a.c x"
bad "absolute path" "is not relative to the tree" "CVE-2001-0001 $C /etc/passwd x"
bad "path leaving the tree" "is not relative to the tree" "CVE-2001-0001 $C core/../../x x"
bad "no CVE line" "lists no CVE" "# only a comment"
chk --tree "$T" --table "$TMP_ROOT/missing.txt"
check "malformed: missing table exits 2" 2 "optee-cve-check: cannot read table"
chk --tree "$TMP_ROOT/no-such-tree" --table "$TAB"
check "a --tree that is not a directory exits 2" 2 "optee-cve-check: --tree"
chk --tree "$T/core/tee/b.c" --table "$TAB"
check "a --tree that is a file exits 2" 2 "is not a directory"
# A table that is not valid UTF-8 (the byte 0xff on its second data line, line
# 3): exit 2 naming the table and the line, no traceback and no verdict or
# SUMMARY line, with or without --strict.
lacks_out() { [[ "$OUT" != *"$1"* ]]; }
NU="$TMP_ROOT/not-utf8.txt"
mk_table "$NU" "CVE-2001-0001 $C core/kernel/a.c if(len>MAX_LEN)return-1;"
printf 'CVE-2001-0002 %s core/tee/b.c check_bounds(buf,\377\n' "$C" >>"$NU"
for strict in "" --strict; do
	chk --tree "$T" --table "$NU" ${strict:+"$strict"}
	check "table not UTF-8${strict:+ $strict}: exits 2" 2 \
		"optee-cve-check: table $NU:3 is not UTF-8: "
	expect "table not UTF-8${strict:+ $strict}: no traceback" lacks_out "Traceback"
	expect "table not UTF-8${strict:+ $strict}: no SUMMARY" lacks_out "SUMMARY"
	expect "table not UTF-8${strict:+ $strict}: no verdict" lacks_out "PASS fixed:"
done
# A valid non-ASCII comment line is still a comment.
NA="$TMP_ROOT/non-ascii.txt"
mk_table "$NA" "# caf$(printf '\303\251')" \
	"CVE-2001-0001 $C core/kernel/a.c if(len>MAX_LEN)return-1;" \
	"CVE-2001-0002 $C core/tee/b.c check_bounds(buf,"
chk --tree "$T" --table "$NA" --strict
check "a non-ASCII UTF-8 comment line: PASS fixed, exit 0" 0 \
	"PASS fixed: CVE-2001-0001 core/kernel/a.c" \
	"PASS fixed: CVE-2001-0002 core/tee/b.c" \
	"SUMMARY optee-cves: fixed=2 open=0 unread=0"

# 4b. A component file that exists but cannot be read: exit 2 naming the
# relative path, no traceback and no verdict or SUMMARY line, with or without
# --strict. Root reads a mode 000 file, so as root the checker runs as uid
# 65534 (as_nobody) and meets the same EACCES as a non-root user.
no_out() { [[ "$OUT" != *"$1"* ]]; }
R="$TMP_ROOT/unreadable"
mk_tree "$R"
U4B=
if [ "$(id -u)" = 0 ]; then
	# uid 65534 searches the temp tree and reads the table, the component
	# files and a copy of the checker (the clone may not be searchable).
	U4B="$TMP_ROOT/optee-cve-check.py"
	cp "$CHECK" "$U4B"
	chmod o+x "$TMP_ROOT"
	chmod -R o+rX "$R"
	chmod o+r "$TAB" "$U4B"
fi
chmod 000 "$R/core/tee/b.c"
for strict in "" --strict; do
	if [ -n "$U4B" ]; then
		run as_nobody python3 "$U4B" --tree "$R" --table "$TAB" ${strict:+"$strict"}
	else
		chk --tree "$R" --table "$TAB" ${strict:+"$strict"}
	fi
	check "unreadable component file${strict:+ $strict}: exits 2" 2 \
		"optee-cve-check: cannot read core/tee/b.c: "
	expect "unreadable component file${strict:+ $strict}: no traceback" no_out "Traceback"
	expect "unreadable component file${strict:+ $strict}: no SUMMARY" no_out "SUMMARY"
	expect "unreadable component file${strict:+ $strict}: no verdict" no_out "PASS fixed:"
done
chmod 644 "$R/core/tee/b.c"

# 4c. A component path that cannot be examined or is not a regular file: exit
# 2 naming the relative path, no traceback and no verdict or SUMMARY line, with
# or without --strict. A name missing from a searchable directory stays
# "absent" (case 2).
stat_fault() {
	local name=$1 tree=$2 want=$3 strict
	for strict in "" --strict; do
		chk --tree "$tree" --table "$TAB" ${strict:+"$strict"}
		check "$name${strict:+ $strict}: exits 2" 2 "optee-cve-check: $want"
		expect "$name${strict:+ $strict}: no traceback" no_out "Traceback"
		expect "$name${strict:+ $strict}: no SUMMARY" no_out "SUMMARY"
		expect "$name${strict:+ $strict}: no fixed verdict" no_out "PASS fixed:"
		expect "$name${strict:+ $strict}: no open verdict" no_out "FAIL open:"
		expect "$name${strict:+ $strict}: not reported absent" no_out "is absent from the tree"
	done
}
# (a) The parent directory of a component is not searchable. Root searches a
# mode 000 directory, so the case needs a non-root user.
if [ "$(id -u)" = 0 ]; then
	echo "skip unsearchable component directory: running as root, which searches a mode 000 directory"
else
	S0="$TMP_ROOT/unsearchable"
	mk_tree "$S0"
	chmod 000 "$S0/core/tee"
	stat_fault "unsearchable component directory" "$S0" "cannot examine core/tee/b.c: "
	chmod 755 "$S0/core/tee"
fi
# (b) The component path is a directory.
D="$TMP_ROOT/component-dir"
mk_tree "$D"
rm "$D/core/tee/b.c"
mkdir "$D/core/tee/b.c"
stat_fault "component path is a directory" "$D" "core/tee/b.c is not a regular file"
# (c) The component path is a dangling symbolic link.
L="$TMP_ROOT/component-dangling"
mk_tree "$L"
rm "$L/core/tee/b.c"
ln -s no-such-file.c "$L/core/tee/b.c"
stat_fault "component path is a dangling link" "$L" "cannot examine core/tee/b.c: "
# (d) The component path is a symbolic link loop (ELOOP). Root cannot resolve a
# loop either, so the case runs for every user.
E="$TMP_ROOT/component-loop"
mk_tree "$E"
rm "$E/core/tee/b.c"
ln -s b.c "$E/core/tee/b.c"
stat_fault "component path is a symbolic link loop" "$E" "cannot examine core/tee/b.c: "
# (e) The parent directory of a component is a regular file (ENOTDIR). Root
# cannot descend through a file either, so the case runs for every user.
N="$TMP_ROOT/component-parent-file"
mk_tree "$N"
rm -r "$N/core/tee"
printf 'not a directory\n' >"$N/core/tee"
stat_fault "component parent is a regular file" "$N" "cannot examine core/tee/b.c: "

# 5. The committed table: well formed, and its identifiers are the CVEs the
# OP-TEE line of architecture.md names (read here at run time).
arch_cves() {
	local line w
	while IFS= read -r line; do
		[[ "$line" == *"OP-TEE is at "*"carries the fixes for "* ]] || continue
		for w in ${line//[,;]/ }; do
			[[ "$w" =~ ^CVE-[0-9]{4}-[0-9]+$ ]] && printf '%s\n' "$w"
		done
	done <"$ARCH"
}
table_cves() {
	local id rest
	while read -r id rest; do
		[[ -z "$id" || "$id" == \#* ]] && continue
		printf '%s\n' "$id"
	done <"$1"
}
same_set() { [ "$(arch_cves | sort -u)" = "$(table_cves "$1" | sort -u)" ]; }
want=$(arch_cves | sort -u)
expect "architecture.md names OP-TEE CVEs" test -n "$want"
expect "table lists exactly the CVEs architecture.md names" same_set "$TABLE"
S="$TMP_ROOT/scratch.txt"
have=$(table_cves "$TABLE" | sort -u)
first=${have%%$'\n'*}
while IFS= read -r l; do
	[[ "$l" == "$first "* ]] || printf '%s\n' "$l"
done <"$TABLE" >"$S"
differs() { ! same_set "$1"; }
expect "the set check fails with one table line removed" differs "$S"
chk --tree "$TMP_ROOT/fixed" --table "$TABLE"
check "committed table is well formed (exit 0)" 0 "SUMMARY optee-cves: "

finish
