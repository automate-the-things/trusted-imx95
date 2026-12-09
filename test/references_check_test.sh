#!/usr/bin/env bash
# Tests scripts/references-check.py on fixture trees (a tiny index and docs
# tree under a temp dir), then on this repository. Needs python3 only.
#
# The fixtures pin the documented rules: an ID cited but not indexed fails
# with its file:line, a cited revision that differs from the index fails,
# Rev. 8.0 is Rev. 8, a revision cited for an ID whose index row gives none
# fails, a revision in another column of the ID's table row or
# on a wrapped line of its paragraph is checked, an ID inside a fenced code
# block is ignored, an ID in a URL counts, an ID named under "Missing
# documents" is indexed (its revisions unchecked), and an uncited index row
# is INFO only.
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script=$root/scripts/references-check.py
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "ok   $1"; }
bad() {
	echo "FAIL $1"
	fail=1
}
# has OUT TEXT: OUT contains TEXT (fixed string).
has() { printf '%s\n' "$1" | grep -qF -- "$2"; }

# fixture DIR: an index and a docs tree that agree with it.
fixture() {
	mkdir -p "$1/docs/references" "$1/docs/area"
	cat >"$1/docs/references/README.md" <<'EOF'
# References

| Path | Document | Read it for |
|---|---|---|
| `docs/RM00284.pdf` | NXP RM00284, Enclave API, Rev. 4.5 | The API. It refers to IMX95CEC |
| Not filed | NXP IMX95CEC, Data Sheet, Rev. 8 (9 Nov 2026) | The electrical model |
| Not filed | NXP UG10210, Hardware Design Guide | The pads |
| Not filed | NXP UM12527, Board User Manual, Rev. 1.0 | The board |
| Not filed | NXP AN14471, Code Signing, Rev. 1.0 | Nothing cites it |

## Missing documents

| Document | Access |
|---|---|
| NXP AN12312, Secure Boot using AHAB | Cited, not held |

NXP UG10163, *i.MX Linux User's Guide*, https://nxp.com/docs/en/user-guide/UG10163.pdf.
EOF
	cat >"$1/README.md" <<'EOF'
# Readme

The board is described in UM12527 Rev. 1.0; its pads in UG10210 §2.
EOF
	cat >"$1/docs/area/survey.md" <<'EOF'
# Survey

| S1 | NXP RM00284, Enclave API | Rev. 4.5 | private |
| S2 | IMX95CEC, Data Sheet | Rev 8.0 | held |

The data sheet (IMX95CEC) is held as
Rev. 8 since 2026-11-30; RM00284 Rev. 4.5 gives the API.

- AN12312 (https://www.nxp.com/docs/en/application-note/AN12312.pdf), Rev. 2: not held.
- UG10163 is open.

```
$ ls vendor
AN99999.pdf IMX95CEC Rev. 9
```
EOF
}

run() { out=$(python3 -I "$script" "$@" 2>&1); rc=$?; }

# 1. A tree that agrees with its index passes; the uncited row is INFO.
fixture "$tmp/good"
run "$tmp/good"
if [ "$rc" -eq 0 ] && has "$out" "references-check: PASS" && has "$out" "5 revision citations match it"; then
	pass "a tree that agrees with its index: rc 0, five revisions checked"
else
	bad "a tree that agrees with its index: rc $rc: $out"
fi
if has "$out" "INFO docs/references/README.md: AN14471 is indexed but no doc cites it" && ! has "$out" "INFO docs/references/README.md: UM12527"; then
	pass "an index row no doc cites is INFO, a cited one is not"
else
	bad "the uncited index row: $out"
fi
if has "$out" "AN99999" || has "$out" "Rev. 9"; then
	bad "an ID inside a fenced code block was checked: $out"
else
	pass "an ID and a revision inside a fenced code block are ignored"
fi
run --list "$tmp/good"
if [ "$rc" -eq 0 ] && has "$out" "OK   docs/area/survey.md:4: IMX95CEC Rev. 8.0" && has "$out" "OK   docs/area/survey.md:7: IMX95CEC Rev. 8"; then
	pass "--list: a revision in another table column and on a wrapped line belong to the ID before them"
else
	bad "--list: rc $rc: $out"
fi

# 2. An ID cited but not indexed fails with its file:line, in prose and in a URL.
fixture "$tmp/unindexed"
printf '\nSee AN14579 for secure debug.\n' >>"$tmp/unindexed/docs/area/survey.md"
printf '\n[note](https://www.nxp.com/docs/en/application-note/AN14861.pdf)\n' >>"$tmp/unindexed/README.md"
run "$tmp/unindexed"
if [ "$rc" -ne 0 ] && has "$out" "FAIL docs/area/survey.md:17: AN14579 is cited but not in the index" &&
	has "$out" "FAIL README.md:5: AN14861 is cited but not in the index" && has "$out" "references-check: FAIL, 2 finding(s)"; then
	pass "an unindexed ID fails with its file:line, in prose and in a URL"
else
	bad "an unindexed ID: rc $rc: $out"
fi

# 3. A cited revision that differs from the index fails.
fixture "$tmp/rev"
printf '\nThe board manual UM12527, Rev. 2.0, moved the jumpers.\n' >>"$tmp/rev/docs/area/survey.md"
run "$tmp/rev"
if [ "$rc" -ne 0 ] && has "$out" "FAIL docs/area/survey.md:17: UM12527 Rev. 2.0 is cited, the index has Rev. 1"; then
	pass "a wrong revision fails, naming the index's"
else
	bad "a wrong revision: rc $rc: $out"
fi

# 4. A revision belongs to the nearest ID before it, not an earlier one.
fixture "$tmp/nearest"
printf '\nUM12527 and RM00284 Rev. 4.5 agree.\n' >>"$tmp/nearest/docs/area/survey.md"
run "$tmp/nearest"
if [ "$rc" -eq 0 ]; then
	pass "a revision belongs to the nearest ID before it"
else
	bad "the nearest ID: rc $rc: $out"
fi

# 4b. A revision cited for an ID whose index row gives no revision fails.
fixture "$tmp/norev"
printf '\nThe pads moved in UG10210 Rev. 2.0.\n' >>"$tmp/norev/docs/area/survey.md"
run "$tmp/norev"
if [ "$rc" -ne 0 ] && has "$out" "FAIL docs/area/survey.md:17: UG10210 Rev. 2.0 is cited, the index gives no revision" &&
	has "$out" "references-check: FAIL, 1 finding(s)"; then
	pass "a revision cited for an ID indexed without one fails"
else
	bad "a revision for an ID indexed without one: rc $rc: $out"
fi

# 5. No index: fail.
mkdir -p "$tmp/none/docs"
run "$tmp/none"
if [ "$rc" -ne 0 ] && has "$out" "no docs/references/README.md"; then
	pass "a tree without the index fails"
else
	bad "a tree without the index: rc $rc: $out"
fi

# 6. This repository's docs agree with its index.
run "$root"
if [ "$rc" -eq 0 ]; then
	pass "this repository's docs agree with docs/references/README.md"
else
	bad "this repository: $(printf '%s\n' "$out" | grep -F FAIL | head -5)"
fi

[ "$fail" -eq 0 ] && echo "references_check_test: ALL PASS"
exit "$fail"
