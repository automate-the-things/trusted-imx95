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

# wrapped <file> <rev of AN99901> <of AN99907> <of AN99903>: a doc whose
# citations wrap the revision onto the next line: a paragraph, a list item's
# continuation line and a blockquote.
wrapped() {
	printf '# W\n\nThe note is AN99901\nRev. %s, wrapped.\n\n- A list item names AN99907,\n  Rev. %s on its continuation line.\n\n> A quote names AN99903\n> Rev %s.\n' \
		"$2" "$3" "$4" >"$1"
}
t="$TMP_ROOT/wrapped"
fake "$t"
wrapped "$t/docs/w.md" 1 8 4
run python3 "$CHK" --root "$t"
check "a wrong Rev. on the line after the ID fails at the ID's file:line" 1 \
	"FAIL revision: docs/w.md:3 cites AN99901 Rev. 1; the index gives Rev. 2.0" \
	"FAIL revision: docs/w.md:6 cites AN99907 Rev. 8; the index gives Rev. 7" \
	"FAIL revision: docs/w.md:9 cites AN99903 Rev. 4; the index gives Rev. 3" "SUMMARY vendor-cite: FAIL"
wrapped "$t/docs/w.md" 2.0 7 3
run python3 "$CHK" --root "$t"
check "the right Rev. on the line after the ID passes" 0 "PASS revision:" "SUMMARY vendor-cite: PASS"

# table <file> <rev of AN99901> <of AN99907, AN99903> <of AN99907>: a doc
# whose table rows give the revision in a cell of its own, past the title and
# a cell separator; one row names two IDs in a cell and their revisions in
# order in the revision cell; one row's later cell names another ID.
table() {
	cat >"$1" <<'EOF'
# T

| Source | Document | Revision | Notes |
|---|---|---|---|
| S1 | NXP AN99901, Invented Note One | Rev. R1 (1 Jan 2026) | x |
| S2 | NXP AN99907, Invented Note Seven, and NXP AN99903, Invented Missing Note | Rev. R2; Rev. R3 | x |
| S3 | NXP AN99907 | Rev. R4 | see also AN99901 |
EOF
	python3 - "$1" "$2" "$3" "$4" "$5" <<'EOF'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
for i, rev in enumerate(sys.argv[2:], 1):
    s = s.replace(f"Rev. R{i}", f"Rev. {rev}")
open(p, "w", encoding="utf-8").write(s)
EOF
}
t="$TMP_ROOT/table"
fake "$t"
table "$t/docs/tb.md" 1.0 7 4 8
run python3 "$CHK" --root "$t"
check "a wrong Rev. in a table row's revision cell fails at the row's file:line" 1 \
	"FAIL revision: docs/tb.md:5 cites AN99901 Rev. 1.0; the index gives Rev. 2.0" \
	"FAIL revision: docs/tb.md:6 cites AN99903 Rev. 4; the index gives Rev. 3" \
	"FAIL revision: docs/tb.md:7 cites AN99907 Rev. 8; the index gives Rev. 7" "SUMMARY vendor-cite: FAIL"
expect "the k-th ID of a cell takes the k-th revision: AN99907 Rev. 7 is right" \
	test "${OUT/tb.md:6 cites AN99907/}" = "$OUT"
expect "an ID after the revision cell takes no revision from it" test "${OUT/tb.md:7 cites AN99901/}" = "$OUT"
table "$t/docs/tb.md" 2.0 7 3 7
run python3 "$CHK" --root "$t"
check "the right Rev. in a table row's revision cell passes" 0 "PASS revision:" "SUMMARY vendor-cite: PASS"

# alternate <file> <rev of AN99901> <of AN99907>: a row of alternating
# document and revision columns; each revision field pairs with the IDs
# between it and the previous field.
alternate() {
	printf '# Alt\n\n| Document | Revision | Document | Revision |\n|---|---|---|---|\n| NXP AN99901 | Rev. %s | NXP AN99907 | Rev. %s |\n' \
		"$2" "$3" >"$1"
}
t="$TMP_ROOT/alternate"
fake "$t"
alternate "$t/docs/alt.md" 1 8
run python3 "$CHK" --root "$t"
check "alternating document and revision columns: each wrong Rev. fails" 1 \
	"FAIL revision: docs/alt.md:5 cites AN99901 Rev. 1; the index gives Rev. 2.0" \
	"FAIL revision: docs/alt.md:5 cites AN99907 Rev. 8; the index gives Rev. 7" "SUMMARY vendor-cite: FAIL"
alternate "$t/docs/alt.md" 2.0 7
run python3 "$CHK" --root "$t"
check "alternating document and revision columns: the right Revs. pass" 0 "PASS revision:" "SUMMARY vendor-cite: PASS"

t="$TMP_ROOT/unpaired"
fake "$t"
printf '# U\n\n| Document | Revision |\n|---|---|\n| NXP AN99901 and NXP AN99907 | Rev. 7 |\n' >"$t/docs/u.md"
run python3 "$CHK" --root "$t"
check "two IDs and one revision in a row fail; the revision cannot be paired" 1 \
	"FAIL revision: docs/u.md:5 cites AN99901 in a table row whose revision field does not pair one to one with its IDs" \
	"FAIL revision: docs/u.md:5 cites AN99907 in a table row whose revision field does not pair" "SUMMARY vendor-cite: FAIL"
rm "$t/docs/u.md"
printf '| NXP AN99905 and NXP AN99906 | Rev. 1 |\n' >>"$t/docs/references/README.md"
run python3 "$CHK" --root "$t"
check "an index row with two IDs and one revision fails" 1 \
	"FAIL revision: docs/references/README.md:" "gives AN99905 in a table row whose revision field does not pair" \
	"gives AN99906 in a table row whose revision field does not pair" "SUMMARY vendor-cite: FAIL"

# marked <file> <rev>: a doc citing AN99907 at <rev> with the ID inside an
# inline link, a reference link, bold, italic and a code span, one form per
# paragraph (lines 3 to 15).
marked() {
	local r=$2
	# shellcheck disable=SC2016 # the backticks are literal Markdown code spans
	printf '# M\n\nLinked [AN99907](references/README.md) Rev. %s.\n\nReference-linked [AN99907][r] Rev. %s.\n\nBold **AN99907** Rev. %s.\n\nBold __AN99907__, Rev. %s.\n\nItalic *AN99907* Rev. %s.\n\nItalic _AN99907_ Rev. %s.\n\nCode `AN99907` Rev. %s.\n\n[r]: references/README.md\n' \
		"$r" "$r" "$r" "$r" "$r" "$r" "$r" >"$1"
}
t="$TMP_ROOT/marked"
fake "$t"
marked "$t/docs/m.md" 6
run python3 "$CHK" --root "$t"
check "a wrong Rev. after a linked, bold, italic or code-span ID fails at its file:line" 1 \
	"FAIL revision: docs/m.md:3 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/m.md:5 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/m.md:7 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/m.md:9 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/m.md:11 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/m.md:13 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/m.md:15 cites AN99907 Rev. 6; the index gives Rev. 7" "SUMMARY vendor-cite: FAIL"
marked "$t/docs/m.md" 7
run python3 "$CHK" --root "$t"
check "the right Rev. after a linked, bold, italic or code-span ID passes" 0 "PASS revision:" "SUMMARY vendor-cite: PASS"
# shellcheck disable=SC2016 # the backticks are literal Markdown code spans
printf '\nCode `AN99908` Rev. 1 cites an unindexed note; `AN99909` alone does not.\n' >>"$t/docs/m.md"
run python3 "$CHK" --root "$t"
check "a code-span ID with a revision is a citation, without one it is not" 1 \
	"FAIL indexed: AN99908 is not in docs/references/README.md; cited at docs/m.md:19"
expect "a code-span ID without a revision is not a citation" test "${OUT/AN99909/}" = "$OUT"

# held <file> <rev>: a doc citing AN99907 at <rev> in the prose forms the docs
# use, words between the ID and the revision, one form per paragraph (lines 3
# to 13); line 11 names AN99901 first and gives the revision of the ID after it.
held() {
	printf '# H\n\nThe note (AN99907) is now held as Rev. %s.\n\nAN99907, Invented Note Seven, is now held as Rev. %s.\n\nAN99907 (not public; Rev. %s, section 3).\n\nAN99907 is not public. The owner holds Rev. %s.\n\nAN99901 is cited; Rev. %s of the AN99907 is held.\n\nNXP AN99907\nis held as\nRev. %s.\n' \
		"$2" "$2" "$2" "$2" "$2" "$2" >"$1"
}
t="$TMP_ROOT/held"
fake "$t"
held "$t/docs/h.md" 6
run python3 "$CHK" --root "$t"
check "a wrong Rev. later in the ID's paragraph fails at the ID's file:line" 1 \
	"FAIL revision: docs/h.md:3 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/h.md:5 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/h.md:7 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/h.md:9 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/h.md:11 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/h.md:13 cites AN99907 Rev. 6; the index gives Rev. 7" "SUMMARY vendor-cite: FAIL"
expect "Rev. N of the ID goes to the ID after it, not the one before" test "${OUT/cites AN99901/}" = "$OUT"
held "$t/docs/h.md" 7
run python3 "$CHK" --root "$t"
check "the right Rev. later in the ID's paragraph passes" 0 "PASS revision:" "SUMMARY vendor-cite: PASS"

# fenced <file> <rev>: a doc citing AN99907 at <rev> after each of four fenced
# blocks that hold a fence-like line which does not close them: a tilde fence
# in a backtick block, a shorter backtick run in a longer one, a backtick
# fence in a tilde block, and a fence with an info string. The code in them
# names AN99908, which no index holds.
fenced() {
	local body
	body=$(
		cat <<'EOF'
# F

```sh
~~~
AN99908 Rev. 1 in code
```

AN99907 Rev. RV after a backtick block holding a tilde fence.

````
```
AN99908 Rev. 1 in code
```
````

AN99907 Rev. RV after a long fence holding a shorter one.

~~~
```
AN99908 in code
~~~

AN99907 Rev. RV after a tilde block holding a backtick fence.

```
```text
AN99908 in code
```

AN99907 Rev. RV after a block holding a fence with an info string.
EOF
	)
	printf '%s\n' "${body//RV/$2}" >"$1"
}
t="$TMP_ROOT/fenced"
fake "$t"
fenced "$t/docs/f.md" 6
run python3 "$CHK" --root "$t"
check "a wrong Rev. after a block holding a non-closing fence fails" 1 \
	"FAIL revision: docs/f.md:8 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/f.md:16 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/f.md:23 cites AN99907 Rev. 6; the index gives Rev. 7" \
	"FAIL revision: docs/f.md:30 cites AN99907 Rev. 6; the index gives Rev. 7" "SUMMARY vendor-cite: FAIL"
expect "a fence-like line inside a block does not end it: its code is not cited" test "${OUT/AN99908/}" = "$OUT"
fenced "$t/docs/f.md" 7
run python3 "$CHK" --root "$t"
check "the right Rev. after those blocks passes, their code uncited" 0 "PASS revision:" "SUMMARY vendor-cite: PASS"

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
