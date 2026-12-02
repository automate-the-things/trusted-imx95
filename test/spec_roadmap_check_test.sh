#!/usr/bin/env bash
# Tests scripts/spec-roadmap-check.py (ci-template v1.56, handbook roadmap.md
# §2a; adopted with ci-template v1.65, #347). It runs the handbook's suite
# test/testdata/spec-roadmap-check-tests.py (copied unchanged from handbook
# commit 129788e) on a copy laid out as the template directory, with this
# repository's ci.yml and script, and then runs the script itself on an
# agreeing and a disagreeing fixture. It never reads this repository's own
# docs/SPEC.md or ROADMAP.md: CI's lint step does that. Needs python3 only.
set -u
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script=$root/scripts/spec-roadmap-check.py
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
pass() { echo "ok   $1"; }
bad() {
	echo "FAIL $1"
	fail=1
}

# 1. The handbook suite, A11 included: the hand-run script is this one.
lay=$tmp/template
mkdir -p "$lay/testdata"
cp "$root/.github/workflows/ci.yml" "$script" "$lay/"
cp "$root/test/testdata/spec-roadmap-check-tests.py" "$lay/testdata/"
if (cd "$tmp" && SPEC_ROADMAP_HAND_CHECK="$script" python3 -I "$lay/testdata/spec-roadmap-check-tests.py") >"$tmp/suite.log" 2>&1; then
	pass "the handbook suite passes on this repository's ci.yml and script"
else
	bad "the handbook suite: $(grep -E '^(FAIL|FATAL)' "$tmp/suite.log" | head -5)"
fi

# 2. The script on fixtures, by its root argument.
fixture() { # fixture DIR SEAL-SECTION
	mkdir -p "$1/docs"
	cat >"$1/docs/SPEC.md" <<'EOF'
# SPEC

## Features

| Feature | Status | Requirements | Detail |
|---|---|---|---|
| Store | shipped | R1 | x |
| Seal | in progress | R2 | x |
| Export | planned | R3 | x |

## Requirements
EOF
	{
		printf '# ROADMAP\n\n## Complete\n\n- **Store** — done.\n\n'
		printf '## Now\n\n'
		[ "$2" = Now ] && printf -- '- **Seal** — #1.\n'
		printf '\n## Next\n\n## Later\n\n- **Export** — #2.\n'
		[ "$2" = Later ] && printf -- '- **Seal** — #1.\n'
		printf '\n## Future\n'
	} >"$1/ROADMAP.md"
}
fixture "$tmp/agree" Now
fixture "$tmp/drift" Later
if out=$(python3 -I "$script" "$tmp/agree" 2>&1); then
	pass "agreeing SPEC and ROADMAP: rc 0"
else
	bad "agreeing SPEC and ROADMAP gave a failure: $out"
fi
if out=$(python3 -I "$script" "$tmp/drift" 2>&1); then
	bad "an in-progress feature under Later passed: $out"
elif printf '%s\n' "$out" | grep -q "::error::.*'Seal' (in progress) appears in ROADMAP Later"; then
	pass "an in-progress feature under Later fails, named in an ::error"
else
	bad "an in-progress feature under Later failed without the expected ::error: $out"
fi
if out=$(python3 -I "$script" "$tmp/none" 2>&1); then
	bad "a root with neither file passed: $out"
else
	pass "a root with neither file fails"
fi

# 3. The repository's `standing` status (the maintenance row): Now only.
standing() { # standing DIR SECTION
	mkdir -p "$1/docs"
	printf '# SPEC\n\n## Features\n\n| Feature | Status | Requirements | Detail |\n|---|---|---|---|\n| Maint | standing | R1 | x |\n\n## Requirements\n' >"$1/docs/SPEC.md"
	{
		printf '# ROADMAP\n\n## Complete\n\n## Now\n\n'
		[ "$2" = Now ] && printf -- '- **Maint** — #1.\n'
		printf '\n## Next\n\n## Later\n\n'
		[ "$2" = Later ] && printf -- '- **Maint** — #1.\n'
		printf '\n## Future\n'
	} >"$1/ROADMAP.md"
}
standing "$tmp/standing-now" Now
standing "$tmp/standing-later" Later
if out=$(python3 -I "$script" "$tmp/standing-now" 2>&1); then
	pass "a standing feature under Now: rc 0"
else
	bad "a standing feature under Now gave a failure: $out"
fi
if out=$(python3 -I "$script" "$tmp/standing-later" 2>&1); then
	bad "a standing feature under Later passed: $out"
elif printf '%s\n' "$out" | grep -q "::error::.*'Maint' (standing) appears in ROADMAP Later"; then
	pass "a standing feature under Later fails, named in an ::error"
else
	bad "a standing feature under Later failed without the expected ::error: $out"
fi

[ "$fail" -eq 0 ] && echo "spec_roadmap_check_test: ALL PASS"
exit "$fail"
