#!/usr/bin/env bash
# test/code_review_vendor_test.sh: the VENDOR_TREES CUSTOMIZE block of
# .github/workflows/code-review.yml (#271). Every tree is a public https URL
# from the allow-list (github.com/nxp-imx, github.com/jeremyhahn/go-xkms), its
# pin is 40 hex and equals the pin file:key it cites, and the fetch step passes
# no secret. Then each rule is broken in a copy and must be refused.
# The mutations are Python expressions whose $ names are workflow text.
# shellcheck disable=SC2016
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
wf="$root/.github/workflows/code-review.yml"
check="$root/test/testdata/code_review_vendor_check.py"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

pass() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }

if out=$(python3 -I "$check" "$wf" "$root" 2>&1); then
	pass "code-review.yml vendor trees: $(printf '%s' "$out" | tr '\n' ';')"
else
	bad "code-review.yml vendor trees: $out"
fi

# refused NAME PYTHON-EXPR: a copy of the workflow with text replaced by the
# expression (on variable s) must fail the check.
refused() {
	local name=$1 expr=$2
	python3 -I -c 'import sys; s=open(sys.argv[1]).read(); s2='"$expr"'; assert s2 != s, "mutation changed nothing"; open(sys.argv[2],"w").write(s2)' \
		"$wf" "$tmp/wf.yml" || { bad "$name: the mutation did not apply"; return; }
	if python3 -I "$check" "$tmp/wf.yml" "$root" > "$tmp/out" 2>&1; then
		bad "$name: accepted"
	else
		pass "$name: refused ($(head -n 1 "$tmp/out"))"
	fi
}

refused "a host off the allow-list" \
	's.replace("https://github.com/nxp-imx/imx-sm ", "https://gitlab.com/nxp-imx/imx-sm ", 1)'
refused "plain http" \
	's.replace("https://github.com/nxp-imx/imx-sm ", "http://github.com/nxp-imx/imx-sm ", 1)'
refused "another github owner" \
	's.replace("https://github.com/nxp-imx/imx-sm ", "https://github.com/someone/imx-sm ", 1)'
refused "a pin that is not 40 hex" \
	's.replace("eec232878ab7dd460f5a8f3767d39dc7e9412efa system", "eec232878ab7 system", 1)'
refused "a pin that differs from its pin file" \
	's.replace("eec232878ab7dd460f5a8f3767d39dc7e9412efa system", "0000000000000000000000000000000000000000 system", 1)'
refused "a pin source that does not exist" \
	's.replace("system-manager/sm.lock:sm_commit", "system-manager/none.lock:sm_commit", 1)'
refused "a secret in the step" \
	's.replace("          vendor=\"$DEPS/vendor\"\n", "          vendor=\"$DEPS/vendor\"\n          t=${{ secrets.X }}\n", 1)'
refused "the token header in the step" \
	's.replace("          vendor=\"$DEPS/vendor\"\n", "          vendor=\"$DEPS/vendor\"\n          h=$HDR\n", 1)'
refused "no HEAD check" \
	's.replace("[ \"$got\" = \"$pin\" ] || die", "[ \"$got\" = \"$pin\" ] || true", 1)'
refused "a submodule update" \
	's.replace("vgit checkout -q --detach FETCH_HEAD", "vgit checkout -q --detach FETCH_HEAD && vgit submodule update --init", 1)'

exit "$fail"
