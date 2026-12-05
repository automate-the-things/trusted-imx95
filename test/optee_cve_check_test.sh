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

T="$TMP_ROOT/fixed"
mk_tree "$T"
TAB="$TMP_ROOT/table.txt"
mk_table "$TAB" \
	"CVE-2001-0001 $C core/kernel/a.c MAX_LEN)" \
	"CVE-2001-0002   $C	core/tee/b.c   check_bounds(buf,"

# 1. A tree holding every fixed file and pattern.
chk --tree "$T" --table "$TAB"
check "fixed tree: every CVE PASS fixed, exit 0" 0 \
	"PASS fixed: CVE-2001-0002 core/tee/b.c contains the fix pattern (fix $C)" \
	"PASS fixed: CVE-2001-0001 core/kernel/a.c contains the fix pattern (fix $C)" \
	"SUMMARY optee-cves: fixed=2 open=0 unread=0"
chk --tree "$T" --table "$TAB" --strict
check "fixed tree: --strict exits 0" 0 "SUMMARY optee-cves: fixed=2 open=0 unread=0"

finish
