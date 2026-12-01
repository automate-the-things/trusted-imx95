#!/usr/bin/env bash
# Unit tests of scripts/vendor-cite-check.py: fake trees with a small index and
# a few docs, invented document IDs (AN999xx, UM999xx; no vendor text), then
# the repository itself. Offline; writes only under $TMP_ROOT.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/vendor-cite-check.py"

# fake <dir>: a tree whose index holds AN99901 (Rev. 2.0) and UM99902 (no
# revision) in a table, AN99903 (Rev 3) in Missing documents, AN99904 in Cited,
# not held, and AN99907 (Rev. 7) in a table; docs/a.md cites each of them.
fake() {
	mkdir -p "$1/docs/references"
	printf '# Project\n\nSee UM99902.\n' >"$1/README.md"
	printf '# Roadmap\n\nNothing cited.\n' >"$1/ROADMAP.md"
	cat >"$1/docs/references/README.md" <<'EOF'
# References

Prose outside the tables and sections names AN99910; it indexes nothing.

| Document | Read it for |
|---|---|
| NXP AN99901, Invented Note One, Rev. 2.0 (1 Jan 2026) | x |
| NXP UM99902, Invented Manual | x |
| NXP AN99907, Invented Note Seven, Rev. 7 | x |

## Missing documents

- NXP AN99903, *Invented Missing Note*,
  Rev 3, listed for a test.

### A subsection

Nothing here.

## Cited, not held

| Document | Title | Cited by |
|---|---|---|
| AN99904 | not checked | docs/a.md |
EOF
	cat >"$1/docs/a.md" <<'EOF'
# A

AN99901 Rev. 2 and UM99902 are cited.

AN99903 and AN99904 too, and AN99907 Rev. 7.
EOF
}

t="$TMP_ROOT/good"
fake "$t"
run python3 "$CHK" --root "$t"
check "all indexed and in step: exit 0" 0 "PASS indexed: 5 cited IDs" "PASS revision:" "PASS self:" \
	"SUMMARY vendor-cite: PASS"
expect "a passing tree prints no FAIL" test "${OUT/FAIL/}" = "$OUT"

t="$TMP_ROOT/unindexed"
fake "$t"
printf '# B\n\nThe hidden phrase AN99906 here.\n\nAgain AN99906.\n' >"$t/docs/b.md"
mkdir -p "$t/docs/sub"
printf 'AN99906\n' >"$t/docs/sub/c.md"
run python3 "$CHK" --root "$t"
check "an unindexed ID fails, naming every citing file:line" 1 \
	"FAIL indexed: AN99906 is not in docs/references/README.md; cited at docs/b.md:3, docs/b.md:5, docs/sub/c.md:1" \
	"SUMMARY vendor-cite: FAIL"
expect "the output names file and line, never the surrounding text" test "${OUT/hidden phrase/}" = "$OUT"

t="$TMP_ROOT/stale"
fake "$t"
printf '# S\n\nAN99901 Rev. 1 is stale.\n\nAN99903, Rev. 4 is stale too.\n' >"$t/docs/s.md"
run python3 "$CHK" --root "$t"
check "a stale Rev. fails, naming both revisions" 1 \
	"FAIL revision: docs/s.md:3 cites AN99901 Rev. 1; the index gives Rev. 2.0" \
	"FAIL revision: docs/s.md:5 cites AN99903 Rev. 4; the index gives Rev. 3" "SUMMARY vendor-cite: FAIL"

t="$TMP_ROOT/rev-forms"
fake "$t"
printf '# R\n\nAN99907 Rev 7, AN99907 Rev. 7, AN99907, Rev. 7 and AN99907 Rev. 7.0.\n' >"$t/docs/r.md"
run python3 "$CHK" --root "$t"
check "Rev 7, Rev. 7, , Rev. 7 and Rev. 7.0 are the same" 0 "SUMMARY vendor-cite: PASS"
printf 'AN99907 Rev 8.\n' >>"$t/docs/r.md"
run python3 "$CHK" --root "$t"
check "Rev 8 against the index's Rev. 7 fails" 1 "FAIL revision: docs/r.md:4 cites AN99907 Rev. 8; the index gives Rev. 7"

t="$TMP_ROOT/not-citations"
fake "$t"
cat >"$t/docs/code.md" <<'EOF'
# Code

```
AN99908 in a fenced block
```

Inline `AN99908` code, a [link](https://example.invalid/docs/AN99908.pdf), a [path](../AN99908.md),
a bare URL https://example.invalid/AN99908 and an autolink <https://example.invalid/AN99908>.

[ref]: files/AN99908.pdf
EOF
run python3 "$CHK" --root "$t"
check "IDs in fenced code, inline code, link targets and URLs are not citations" 0 "SUMMARY vendor-cite: PASS"
printf 'The [AN99908](https://example.invalid/x) link text is a citation.\n' >>"$t/docs/code.md"
run python3 "$CHK" --root "$t"
check "an ID in link text is a citation" 1 "FAIL indexed: AN99908 is not in docs/references/README.md; cited at docs/code.md:11"

t="$TMP_ROOT/unused"
fake "$t"
printf '| NXP AN99905, Invented Unused Note | x |\n' >>"$t/docs/references/README.md"
run python3 "$CHK" --root "$t"
check "an index entry nobody cites is INFO only" 0 \
	"INFO unused: AN99905 is in the index at docs/references/README.md:" "SUMMARY vendor-cite: PASS"

t="$TMP_ROOT/info-rev"
fake "$t"
printf 'UM99902 Rev. 1 is cited with a revision.\n' >>"$t/docs/a.md"
run python3 "$CHK" --root "$t"
check "a revision cited for an ID the index gives none is INFO" 0 \
	"INFO revision: docs/a.md:6 cites UM99902 Rev. 1; the index gives UM99902 no revision" "SUMMARY vendor-cite: PASS"

t="$TMP_ROOT/cited-not-held"
fake "$t"
python3 - "$t/docs/references/README.md" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
assert "| AN99904 |" in s
open(p, "w", encoding="utf-8").write(s.replace("| AN99904 |", "| AN99999 |"))
EOF
run python3 "$CHK" --root "$t"
check "an entry in Cited, not held satisfies indexed; without it the ID fails" 1 \
	"FAIL indexed: AN99904 is not in docs/references/README.md; cited at docs/a.md:5" "INFO unused: AN99999"

t="$TMP_ROOT/prose-only"
fake "$t"
printf 'AN99910 is cited.\n' >>"$t/docs/a.md"
run python3 "$CHK" --root "$t"
check "an ID only in the index's prose is not an index entry; the index does not cite itself" 1 \
	"FAIL indexed: AN99910 is not in docs/references/README.md; cited at docs/a.md:6"
expect "the index file is never a citer" test "${OUT/README.md:3/}" = "$OUT"

t="$TMP_ROOT/two-revs"
fake "$t"
printf '| NXP AN99901, Invented Note One, Rev. 3 | x |\n' >>"$t/docs/references/README.md"
run python3 "$CHK" --root "$t"
check "an index that gives an ID two revisions fails" 1 "FAIL revision: the index gives AN99901 more than one revision"

t="$TMP_ROOT/no-index"
fake "$t"
rm "$t/docs/references/README.md"
run python3 "$CHK" --root "$t"
check "a missing index exits 2" 2 "vendor-cite-check: docs/references/README.md not found"

run python3 "$CHK" --no-such-option
check "an unknown option exits 2" 2 "usage: vendor-cite-check.py"

run python3 "$CHK" --help
check "--help prints the usage, exit 0" 0 "usage: vendor-cite-check.py" "--root DIR"

run python3 "$CHK" --root "$ROOT"
check "the repository passes" 0 "PASS indexed:" "PASS revision:" "SUMMARY vendor-cite: PASS"

finish
