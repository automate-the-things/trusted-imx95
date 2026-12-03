#!/usr/bin/env bash
# ci.yml v1.78's template-harness job, checked by the template's own tests,
# copied unchanged to test/testdata/template-harness-tests.py from handbook
# commit 4457932. That script reads the ci.yml named by its first argument.
# Its H0 wants the workflow env's TEMPLATE_HARNESS_TEST at the template's
# empty default; this repository sets that CUSTOMIZE value to none (no go.mod
# and no Go wrapper; the template suites run through test/*_test.sh). So the
# suite reads a copy of ci.yml with that one line reset to the default, and
# this test checks separately that the real value is none and that setup-go,
# which reads go.mod, runs only when a wrapper is named.
# python3 runs directly: without it every check here fails, none skips.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CI="$ROOT/.github/workflows/ci.yml"
lay="$TMP_ROOT/template-harness"
mkdir -p "$lay/testdata"
cp "$ROOT/test/testdata/template-harness-tests.py" "$lay/testdata/"

# default <in> <out>: the workflow env's CUSTOMIZE line back to the template's "".
default() {
	sed 's/^  TEMPLATE_HARNESS_TEST: "none"   # CUSTOMIZE: .*$/  TEMPLATE_HARNESS_TEST: ""/' "$1" >"$2"
}
default "$CI" "$lay/ci.yml"

run python3 -I - "$CI" "$lay/ci.yml" <<'PY'
import sys
a = open(sys.argv[1], encoding="utf-8").read().split("\n")
b = open(sys.argv[2], encoding="utf-8").read().split("\n")
d = [(x, y) for x, y in zip(a, b) if x != y]
print(f"lines={len(a)}/{len(b)} changed={d}")
sys.exit(0 if len(a) == len(b) and len(d) == 1 and d[0][1] == '  TEMPLATE_HARNESS_TEST: ""' else 1)
PY
check "template-harness: the suite's copy differs from ci.yml in the TEMPLATE_HARNESS_TEST line only" 0

run python3 -I -B "$lay/testdata/template-harness-tests.py" "$lay/ci.yml"
check "template-harness: the v1.78 template-harness job passes the template's tests" 0 "ALL PASS"

# Read on the real file, the suite fails H0's empty-default check and nothing else.
run python3 -I -B "$lay/testdata/template-harness-tests.py" "$CI"
check "template-harness: on the real ci.yml only H0's empty-default check fails" 1 \
	"FAIL H0 TEMPLATE_HARNESS_TEST is a workflow env value, empty by default" "1 FAILED"

# local <ci.yml>: TEMPLATE_HARNESS_TEST is none, once, in the workflow env, and the
# template-harness job's setup-go step carries the none guard.
local_value() {
	run python3 -I - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
vals = re.findall(r"^  TEMPLATE_HARNESS_TEST: (.*)$", text, re.M)
print(f"values={vals}")
ok = len(vals) == 1 and re.match(r'"none"(\s|$)', vals[0]) is not None
job = re.search(r"\n  template-harness:\n(.*?)(?=\n  [a-z][a-z0-9_-]*:\n|\Z)", text, re.S)
step = job and re.search(r"\n      - uses: actions/setup-go@.*?(?=\n      - |\n      [a-z]|\Z)", job.group(1), re.S)
guard = bool(step) and "\n        if: env.TEMPLATE_HARNESS_TEST != 'none'\n" in step.group(0) + "\n"
print(f"guard={guard}")
sys.exit(0 if ok and guard else 1)
PY
}
local_value "$CI"
check "template-harness: ci.yml sets TEMPLATE_HARNESS_TEST to none and guards setup-go with it" 0 "guard=True"

local_value "$lay/ci.yml"
check "template-harness: an empty TEMPLATE_HARNESS_TEST in ci.yml is refused" 1 "values=['\"\"']"

sed "/^        if: env.TEMPLATE_HARNESS_TEST != 'none'\$/d" "$CI" >"$TMP_ROOT/noguard.yml"
local_value "$TMP_ROOT/noguard.yml"
check "template-harness: a setup-go step without the none guard is refused" 1 "guard=False"

finish
