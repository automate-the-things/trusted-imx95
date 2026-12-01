#!/usr/bin/env bash
# test/code_review_vendor_test.sh: the VENDOR_TREES CUSTOMIZE block and the
# vendor steps of .github/workflows/code-review.yml (#271).
#  1. Every tree is a github.com/nxp-imx https URL, its pin is 40 hex and
#     equals the pin file:key it cites, imx-secure-enclave is listed at the
#     secure-key-handling pin, and the vendor steps pass no secret.
#  2. Each rule broken in a copy is refused (a go-xkms URL among them, and
#     each git setting the vendor calls need, deleted one at a time).
#  3. The fetch step's own script, run with a fake git: a good tree is kept
#     read-only; when the PR head's lockfile moves the pin, the base pin is
#     still the one fetched and the prompt names both pins as unverified; a
#     head pin that is malformed, twice, missing or behind a link gets the
#     base tree too, and fails the step. A failed fetch or a HEAD other than
#     the pin drops the tree, prints an ::error line, fails the step without
#     a pipeline error, and the prompt's vendor block then says vendor context
#     was not available. So does a tree whose files are each under the budget
#     but together over it, in the checkout, in .git, or growing while git
#     runs (4 MiB a tree in the run), and a tree that would take the trees
#     together over their budget (6 MiB in the run).
# The mutations are Python expressions whose $ names are workflow text.
# shellcheck disable=SC2016
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
wf="$root/.github/workflows/code-review.yml"
check="$root/test/testdata/code_review_vendor_check.py"
tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
fail=0

pass() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }

# --- 1. the workflow as committed ------------------------------------------
if out=$(python3 -I "$check" check "$wf" "$root" 2>&1); then
	pass "code-review.yml vendor trees: $(printf '%s' "$out" | tr '\n' ';')"
else
	bad "code-review.yml vendor trees: $out"
fi
ele=$(python3 -I -c 'import sys
for l in open(sys.argv[1]):
    if l.startswith("ELE_COMMIT="): print(l.split("=", 1)[1].strip())' "$root/secure-key-handling/ele-lib.lock")
case "$out" in
*"imx-secure-enclave https://github.com/nxp-imx/imx-secure-enclave $ele secure-key-handling/ele-lib.lock:ELE_COMMIT"*)
	pass "imx-secure-enclave is listed at the ELE_COMMIT pin $ele" ;;
*) bad "imx-secure-enclave is not listed at the ELE_COMMIT pin '$ele'" ;;
esac
case "$out" in
*go-xkms*) bad "go-xkms is listed as a vendor tree" ;;
*) pass "go-xkms is not a vendor tree" ;;
esac

# --- 2. broken copies are refused -------------------------------------------
# refused NAME PYTHON-EXPR: a copy of the workflow with text replaced by the
# expression (on variable s) must fail the check.
refused() {
	local name=$1 expr=$2
	python3 -I -c 'import sys; s=open(sys.argv[1]).read(); s2='"$expr"'; assert s2 != s, "mutation changed nothing"; open(sys.argv[2],"w").write(s2)' \
		"$wf" "$tmp/wf.yml" || { bad "$name: the mutation did not apply"; return; }
	if python3 -I "$check" check "$tmp/wf.yml" "$root" > "$tmp/out" 2>&1; then
		bad "$name: accepted"
	else
		pass "$name: refused ($(head -n 1 "$tmp/out"))"
	fi
}

sm='https://github.com/nxp-imx/imx-sm '
refused "a go-xkms tree" \
	's.replace("          '"'"'\n          # End of CUSTOMIZE vendor trees.", "          go-xkms https://github.com/jeremyhahn/go-xkms eec232878ab7dd460f5a8f3767d39dc7e9412efa system-manager/sm.lock:sm_commit\n          '"'"'\n          # End of CUSTOMIZE vendor trees.", 1)'
refused "a host off the allow-list" "s.replace('$sm', 'https://gitlab.com/nxp-imx/imx-sm ', 1)"
refused "plain http" "s.replace('$sm', 'http://github.com/nxp-imx/imx-sm ', 1)"
refused "another github owner" "s.replace('$sm', 'https://github.com/NXP/imx-sm ', 1)"
refused "a pin that is not 40 hex" \
	's.replace("eec232878ab7dd460f5a8f3767d39dc7e9412efa system", "eec232878ab7 system", 1)'
refused "a pin that differs from its pin file" \
	's.replace("eec232878ab7dd460f5a8f3767d39dc7e9412efa system", "0000000000000000000000000000000000000000 system", 1)'
refused "a pin source that does not exist" \
	's.replace("system-manager/sm.lock:sm_commit", "system-manager/none.lock:sm_commit", 1)'
refused "a secret in the fetch step" \
	's.replace("          vendor=\"$DEPS/vendor\"\n", "          vendor=\"$DEPS/vendor\"\n          t=${{ secrets.X }}\n", 1)'
refused "the token header in the fetch step" \
	's.replace("          vendor=\"$DEPS/vendor\"\n", "          vendor=\"$DEPS/vendor\"\n          h=$HDR\n", 1)'
refused "a HEAD mismatch kept" \
	's.replace("if [ \"$got\" != \"$pin\" ]; then\n              miss", "if false; then\n              miss", 1)'
refused "a submodule update" \
	's.replace("vgit checkout -q --detach FETCH_HEAD", "vgit checkout -q --detach FETCH_HEAD && vgit submodule update --init", 1)'
refused "a fetch step that stops the review" \
	's.replace("        id: vendor\n        if: steps.guard.outputs.requested == '"'"'true'"'"' && steps.guard.outputs.skip == '"'"''"'"' && steps.guard.outputs.nocode != '"'"'true'"'"'\n        continue-on-error: true\n", "        id: vendor\n        if: steps.guard.outputs.requested == '"'"'true'"'"' && steps.guard.outputs.skip == '"'"''"'"' && steps.guard.outputs.nocode != '"'"'true'"'"'\n", 1)'
refused "a fetch step that dies" \
	's.replace("              miss \"$name\" \"could not fetch", "              die \"could not fetch", 1)'
refused "a fetch of the head's pin, not the base's" \
	's.replace("            # The aggregate budget: what", "            pin=$hp\n            # The aggregate budget: what", 1)'
refused "a moved pin kept out of the prompt" \
	's.replace("              cat \"$WORK/vendor.pins\"\n", "              :\n", 1)'
refused "an unreadable head pin that passes the step" \
	's.replace(" && [ -z \"$pinbad\" ]\n", "\n", 1)'
# Each git setting of the vendor calls, deleted alone.
refused "git without env -i" \
	's.replace("            env -i PATH=\"$PATH\" HOME=\"$scratch\"", "            env PATH=\"$PATH\" HOME=\"$scratch\"", 1)'
for setting in protocol.allow=never core.hooksPath=/dev/null submodule.recurse=false \
	transfer.fsckObjects=true fetch.fsckObjects=true; do
	refused "git without $setting" "s.replace('-c $setting ', '', 1)"
done
refused "no cap on the trees together" \
	's.replace("cap=$(( total_kib - used_kib ))", "cap=$max_kib", 1)'
refused "a scratch directory in /tmp" \
	's.replace("scratch=\"$DEPS.vendor-scratch\"", "scratch=$(mktemp -d)", 1)'
# The vendor fetch's time is in the job's budget (Codex round 4 on #273).
refused "a login refresh that reserves the vendor fetch past GitHub's JOB_BUDGET" \
	's.replace("130 + 360 + VENDOR_MARGIN + REVIEW_NEED", "130 + 360 + VENDOR_S + VENDOR_MARGIN + REVIEW_NEED", 1)'
refused "a login refresh that does not reserve the review" \
	's.replace("130 + 360 + VENDOR_MARGIN + REVIEW_NEED", "130 + 360 + 2730", 1)'
refused "a login refresh that does not reserve the vendor step's margin" \
	's.replace("130 + 360 + VENDOR_MARGIN + REVIEW_NEED", "130 + 360 + REVIEW_NEED", 1)'
refused "a vendor deadline with no margin before the review's lock" \
	's.replace("- REVIEW_NEED - VENDOR_MARGIN ))", "- REVIEW_NEED ))", 1)'
refused "a codex pass whose reservation passes GitHub's JOB_BUDGET" \
	's.replace("JOB_BUDGET=$(( JOB_BUDGET - 540 ))", "JOB_BUDGET=$(( JOB_BUDGET - 1400 ))", 1)'
# Every lock wait's reservation stays below GitHub's JOB_BUDGET (Codex round
# 1 on #373: the refresh reserved 4260 s of 3960 s and always died).
if out=$(python3 -I "$check" budget "$wf" 2>&1); then
	pass "every lock_wait reservation fits GitHub's JOB_BUDGET ($(tr '\n' ';' <<<"$out"))"
else
	bad "a lock_wait reservation passes GitHub's JOB_BUDGET: $out"
fi
refused "a vendor step allowance that is not its timeout-minutes" \
	's.replace("          VENDOR_S=600\n", "          VENDOR_S=300\n", 1)'
refused "a review need short of the largest codex pass" \
	's.replace("REVIEW_NEED=$(( 2700 + 30 + 440 ))", "REVIEW_NEED=$(( 1500 + 30 + 440 ))", 1)'
refused "a vendor step that ignores the job's budget" \
	's.replace("          [ \"$review_end\" -ge \"$step_end\" ] || step_end=$review_end\n", "", 1)'
refused "no time stop while git runs" \
	's.replace("if [ \"$(date +%s)\" -ge \"$step_end\" ]; then", "if false; then", 1)'
refused "no time check before a tree" \
	's.replace("if [ $(( step_end - $(date +%s) )) -lt 30 ]; then", "if false; then", 1)'
refused "a head pin taken unchecked" \
	's.replace("[[ ${vals[0]} =~ ^[0-9a-f]{40}$ ]]", "[[ -n ${vals[0]} ]]", 1)'
refused "no watchdog while git runs" \
	's.replace("                killtree \"$pid\"\n", "                :\n", 1)'
refused "the total measured without .git" \
	's.replace("            kib=$(du -sk \"$tree\" | cut -f1) || kib=\"\"\n", "            kib=0\n", 1)'
refused "a review gated on the vendor fetch" \
	's.replace("        id: codex\n        if: steps.guard.outputs.requested", "        id: codex\n        if: steps.vendor.outcome == '"'"'success'"'"' && steps.guard.outputs.requested", 1)'

# --- 3. the fetch step and the prompt block, run ----------------------------
python3 -I "$check" extract "$wf" fetch "$tmp/fetch.sh" || bad "extract the fetch step"
# The run's budget: 4 MiB a tree, not 1 GiB (the per-file limit with it),
# and 6 MiB all trees together, not 2 GiB.
python3 -I -c 'import sys
p = sys.argv[1]; s = open(p).read()
for old, new in (("max_kib=$(( 1024 * 1024 ))", "max_kib=4096"),
                 ("total_kib=$(( 2 * 1024 * 1024 ))", "total_kib=6144")):
    assert s.count(old) == 1, "no line " + old
    s = s.replace(old, new)
open(p, "w").write(s)' "$tmp/fetch.sh" || bad "set the run's budget"
python3 -I "$check" extract "$wf" prompt "$tmp/prompt.sh" || bad "extract the prompt block"
# lib.sh's budget, JOB_BUDGET through lock_wait, as the workflow has it.
python3 -I "$check" extract "$wf" lib "$tmp/budget.sh" || bad "extract lib.sh's budget"
# GitHub's numbers: the job's budget, the review's need and the vendor
# step's margin (0 where the workflow has none).
gh_budget=0 review_need=0 margin=0
read -r gh_budget review_need margin < <(FORGE=github bash -c 'set -euo pipefail; . "$1"
	echo "$JOB_BUDGET $REVIEW_NEED ${VENDOR_MARGIN:-0}"' _ "$tmp/budget.sh") ||
	bad "read lib.sh's budget"
pin=1111111111111111111111111111111111111111
bin="$tmp/bin"
mkdir -p "$bin"
# A fake git: its mode comes from a file beside it (the step runs git under
# env -i). ok: the tree gets a file and a symbolic link, and HEAD is the
# commit fetched (kept in the file "fetched"); big: the checkout has a 3 MiB
# file too; fail: fetch fails; mismatch:
# HEAD is another commit; many: the checkout is 1500 files of 4 KiB; store:
# the fetch writes 8 packs of 1 MiB; slow: the fetch writes a 256 KiB pack
# every 0.05 s, up to 400 (counted in "written"), until it is killed; hang:
# the fetch sleeps 60 s (its pid in "hung").
cat > "$bin/git" <<'FAKE'
#!/usr/bin/env bash
here=$(dirname "$0")
mode=$(cat "$here/mode")
while [ "$#" -gt 0 ] && [ "$1" = -c ]; do shift 2; done
case "$1" in
init) mkdir -p .git ;;
fetch) printf '%s\n' "${!#}" > "$here/fetched"
	[ "$mode" != fail ] || { echo "fatal: unable to access" >&2; exit 128; }
	mkdir -p .git/objects/pack
	case "$mode" in
	store) for i in $(seq 8); do head -c 1048576 /dev/zero > ".git/objects/pack/p$i.pack" || exit 1; done ;;
	hang) echo "$$" > "$here/hung"; sleep 60 ;;
	slow) for i in $(seq 400); do
			head -c 262144 /dev/zero > ".git/objects/pack/p$i.pack" || exit 1
			echo "$i" > "$here/written"; sleep 0.05
		done ;;
	esac ;;
checkout) echo 'int main(void) { return 0; }' > main.c; ln -s /etc/hostname link
	if [ "$mode" = many ]; then
		mkdir -p many
		for i in $(seq 1500); do head -c 4096 /dev/zero > "many/f$i" || exit 1; done
	fi
	[ "$mode" != big ] || head -c 3145728 /dev/zero > big.bin ;;
rev-parse) if [ "$mode" = mismatch ]; then echo 2222222222222222222222222222222222222222; else cat "$here/fetched"; fi ;;
*) exit 1 ;;
esac
FAKE
# chown to root needs root; the step's other effects are what is tested.
printf '#!/bin/sh\nexit 0\n' > "$bin/chown"
chmod +x "$bin/git" "$bin/chown"

# run_fetch MODE [HEAD]: run the fetch step in a fresh WORK, DEPS and head
# checkout. The base lists tree at $pin from some/file.lock:key; HEAD is the
# head's some/file.lock: "pin=<sha>" (the default: $pin), "text=<content>",
# "missing", or "link" (a symbolic link to a file that holds $pin).
run_fetch() {
	printf '%s\n' "$1" > "$bin/mode"
	rm -f "$bin/fetched" "$bin/written" "$bin/hung"
	chmod -R u+w "$tmp/run" 2>/dev/null || true
	rm -rf "$tmp/run"
	mkdir -p "$tmp/run/work" "$tmp/run/deps" "$tmp/run/ws/src/some"
	local head=${2:-pin=$pin} lock="$tmp/run/ws/src/some/file.lock"
	case "$head" in
	pin=*) printf '# a lock\nother=x\nkey=%s\n' "${head#pin=}" > "$lock" ;;
	text=*) printf '%s\n' "${head#text=}" > "$lock" ;;
	link) printf 'key=%s\n' "$pin" > "$tmp/run/elsewhere"; ln -s "$tmp/run/elsewhere" "$lock" ;;
	missing) ;;
	esac
	cat > "$tmp/run/work/lib.sh" <<'LIB'
set -euo pipefail
shopt -s inherit_errexit
umask 077
die() { echo "::error::$*" >&2; printf '%s\n' "$*" >> "$WORK/error"; exit 1; }
CODEX_MASTER=codex-master
LIB
	cat "$tmp/budget.sh" >> "$tmp/run/work/lib.sh"
	cat >> "$tmp/run/work/lib.sh" <<'LIB'
VENDOR_S=${T_VENDOR_S:-$VENDOR_S}
LIB
	# The job started T_AGO seconds ago (default: now).
	echo $(( $(date +%s) - ${T_AGO:-0} )) > "$tmp/run/work/job-start"
	# The base lists ${ntrees:-1} trees: tree, tree2, tree3 ...
	local i t
	: > "$tmp/run/work/vendor.trees"
	for i in $(seq "${ntrees:-1}"); do
		t=tree; [ "$i" -eq 1 ] || t=tree$i
		printf '%s https://github.com/nxp-imx/%s %s some/file.lock:key\n' "$t" "$t" "$pin" >> "$tmp/run/work/vendor.trees"
	done
	rc=0
	WORK="$tmp/run/work" DEPS="$tmp/run/deps" GITHUB_WORKSPACE="$tmp/run/ws" PATH="$bin:$PATH" \
		bash "$tmp/fetch.sh" > "$tmp/run/out" 2>&1 || rc=$?
	WORK="$tmp/run/work" bash "$tmp/prompt.sh" > "$tmp/run/prompt" 2>&1 || bad "$1: the prompt block failed"
}
has() { [ -f "$1" ] && python3 -I -c 'import sys; sys.exit(0 if sys.argv[2] in open(sys.argv[1]).read() else 1)' "$1" "$2"; }

run_fetch ok
dest="$tmp/run/deps/vendor/tree@$pin"
if [ "$rc" -eq 0 ] && [ -f "$dest/main.c" ] && [ ! -e "$dest/.git" ] && [ ! -L "$dest/link" ] &&
	[ ! -w "$dest/main.c" ] && [ ! -w "$dest" ] && [ "$(stat -c %a "$dest/main.c")" = 444 ] &&
	[ ! -s "$tmp/run/work/vendor.missing" ] && [ ! -e "$tmp/run/work/error" ] &&
	[ ! -s "$tmp/run/work/vendor.pins" ] && [ ! -e "$tmp/run/deps.vendor-scratch" ] &&
	has "$tmp/run/work/vendor.md" "tree: https://github.com/nxp-imx/tree at commit $pin"; then
	pass "a good tree is kept read-only (readable), without .git or links, its scratch gone"
else
	bad "a good tree: rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
fi
if has "$tmp/run/prompt" "## Vendor sources (read-only context)" && ! has "$tmp/run/prompt" "not available"; then
	pass "a good tree: the prompt lists it"
else
	bad "a good tree: the prompt: $(tr '\n' ' ' < "$tmp/run/prompt")"
fi

for mode in fail mismatch; do
	run_fetch "$mode"
	if [ "$rc" -ne 0 ] && has "$tmp/run/out" "::error title=Vendor context::vendor tree tree:" &&
		[ -z "$(ls -A "$tmp/run/deps/vendor")" ] && [ ! -s "$tmp/run/work/vendor.md" ] &&
		has "$tmp/run/work/vendor.missing" "- tree:" && [ ! -e "$tmp/run/work/error" ]; then
		pass "$mode: the tree is dropped, ::error, the step fails with no pipeline error"
	else
		bad "$mode: rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
	fi
	if has "$tmp/run/prompt" "## Vendor context not available" && has "$tmp/run/prompt" "- tree:" &&
		! has "$tmp/run/prompt" "## Vendor sources"; then
		pass "$mode: the prompt says vendor context was not available"
	else
		bad "$mode: the prompt: $(tr '\n' ' ' < "$tmp/run/prompt")"
	fi
done

# Files each under the budget, together over it (.git counted): the tree is
# dropped, and the slow fetch is stopped by the watchdog, not by git ending.
for mode in many store slow; do
	start=$SECONDS
	run_fetch "$mode"
	written=$(cat "$bin/written" 2>/dev/null || echo 0)
	case "$mode" in
	slow) why="passed the 4096 KiB limit while git ran" ;;
	*) why="KiB limit" ;;
	esac
	if [ "$rc" -ne 0 ] && has "$tmp/run/out" "::error title=Vendor context::vendor tree tree:" &&
		has "$tmp/run/out" "$why" && [ -z "$(ls -A "$tmp/run/deps/vendor")" ] &&
		[ ! -s "$tmp/run/work/vendor.md" ] && [ ! -e "$tmp/run/work/error" ] &&
		[ "$written" -lt 400 ] && [ $(( SECONDS - start )) -lt 15 ] &&
		has "$tmp/run/prompt" "## Vendor context not available"; then
		pass "$mode: over the total budget with .git counted, the tree is dropped ($(grep -o 'vendor tree tree: [^;]*' "$tmp/run/out"))"
	else
		bad "$mode: rc=$rc written=$written in $(( SECONDS - start )) s, vendor: $(find "$tmp/run/deps/vendor" -mindepth 1 -maxdepth 1 -printf '%f ') $(tr '\n' ' ' < "$tmp/run/out")"
	fi
done

# The head moves the pin: the base's commit is fetched, never the head's
# (a forge serves a fork's commit through the parent URL), and the prompt
# names the old and the new pin and says the new one is not verified.
new=3333333333333333333333333333333333333333
run_fetch ok "pin=$new"
dest="$tmp/run/deps/vendor/tree@$pin"
if [ "$rc" -eq 0 ] && [ -f "$dest/main.c" ] && [ ! -e "$tmp/run/deps/vendor/tree@$new" ] &&
	[ "$(cat "$bin/fetched")" = "$pin" ] && [ ! -s "$tmp/run/work/vendor.missing" ] &&
	has "$tmp/run/work/vendor.md" "tree: https://github.com/nxp-imx/tree at commit $pin" &&
	! has "$tmp/run/work/vendor.md" "$new" && has "$tmp/run/out" "::warning title=Vendor context::" &&
	has "$tmp/run/prompt" "## Vendor pins the change moves" &&
	has "$tmp/run/prompt" "the pin some/file.lock:key from $pin (old, the base) to $new (new)" &&
	has "$tmp/run/prompt" "the provenance of the new pin is not verified." &&
	has "$tmp/run/prompt" "at commit $pin"; then
	pass "a head pin that differs from the base: only the base pin is fetched, the prompt names old and new as unverified"
else
	bad "a head pin that differs from the base: rc=$rc fetched=$(cat "$bin/fetched" 2>/dev/null) $(tr '\n' ' ' < "$tmp/run/out") prompt: $(tr '\n' ' ' < "$tmp/run/prompt")"
fi

# A head pin that does not read as one 40-hex commit: the base pin is
# fetched, the prompt says so, and the step fails.
for head in "text=key=3333" "text=key=\$(touch $tmp/ran)" "text=key=$new
key=$new" "text=other=$new" missing link; do
	run_fetch ok "$head"
	label=${head//$'\n'/;}
	if [ "$rc" -ne 0 ] && has "$tmp/run/out" "::error title=Vendor context::vendor tree tree:" &&
		[ "$(cat "$bin/fetched")" = "$pin" ] && [ ! -e "$tmp/ran" ] &&
		[ -f "$tmp/run/deps/vendor/tree@$pin/main.c" ] && [ ! -e "$tmp/run/work/error" ] &&
		has "$tmp/run/work/vendor.pins" "The tree above is at the base pin $pin" &&
		has "$tmp/run/prompt" "## Vendor pins the change moves" && has "$tmp/run/prompt" "## Vendor sources"; then
		pass "a bad head pin ($label): the base pin is fetched, the prompt says so, the step fails"
	else
		bad "a bad head pin ($label): rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
	fi
done

# The trees together: two trees of about 3 MiB each fit the 4 MiB a tree,
# not the 6 MiB of all trees; the first is kept, the second dropped.
ntrees=2 run_fetch big
if [ "$rc" -ne 0 ] && [ -f "$tmp/run/deps/vendor/tree@$pin/big.bin" ] &&
	[ ! -e "$tmp/run/deps/vendor/tree2@$pin" ] &&
	has "$tmp/run/out" "::error title=Vendor context::vendor tree tree2:" &&
	has "$tmp/run/out" "of the 6144 KiB for all vendor trees together are taken" &&
	has "$tmp/run/work/vendor.missing" "- tree2:" && ! has "$tmp/run/work/vendor.missing" "- tree:" &&
	[ ! -e "$tmp/run/work/error" ] && [ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "over the budget of all trees together: the tree that passes it is dropped ($(grep -o 'vendor tree tree2: [^;]*' "$tmp/run/out"))"
else
	bad "the trees together: rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
fi

# lock_after NAME: follow the clock from the end of the fetch step to
# codex_pass's lock_wait (Codex round 2 on #373). The review step's
# preparation is given 120 s (one try of its GET of the pull request, curl
# --max-time 60, and 60 s for its start, chown, find, git and the prompt):
# the job's start moves 120 s back. Then lock_wait, lib.sh's own, must
# leave at least 1 s for a small head (1500 s) and for one of 300 or more
# files (2700 s), each with its 30 s kill grace and 440 s of posting.
lock_after() {
	local need left
	echo $(( $(cat "$tmp/run/work/job-start") - 120 )) > "$tmp/run/work/job-start"
	for need in $(( 1500 + 30 + 440 )) $(( 2700 + 30 + 440 )); do
		if left=$(WORK="$tmp/run/work" FORGE=github bash -c '. "$WORK/lib.sh"; lock_wait "$1"' _ "$need" 2>&1); then
			pass "$1: 120 s later codex_pass's lock_wait for $need s still has $left s"
		else
			bad "$1: 120 s later codex_pass's lock_wait for $need s dies ($left)"
		fi
	done
}

# The job's time (Codex round 4 on #273), on GitHub's budget: only 20 s
# are left before the review's REVIEW_NEED and the vendor step's margin, so
# no tree is fetched, and the prompt says why.
T_AGO=$(( gh_budget - review_need - margin - 20 )) FORGE=github run_fetch ok
if [ "$rc" -ne 0 ] && [ ! -e "$bin/fetched" ] && [ ! -e "$tmp/run/deps/vendor/tree@$pin" ] &&
	has "$tmp/run/out" "vendor tree tree: skipped for time" &&
	has "$tmp/run/prompt" "skipped for time" &&
	[ ! -e "$tmp/run/work/error" ] && [ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "the review's time is near: the tree is skipped ($(grep -o 'vendor tree tree: [^;]*' "$tmp/run/out"))"
else
	bad "time near: rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
fi
lock_after "a fetch step past its deadline"
# The job's budget is the deadline (Codex round 2 on #373): 32 s are left
# before the review's REVIEW_NEED and the margin. A fetch that hangs is
# stopped then, within the margin's 60 s for the step, and codex_pass's
# lock_wait still has time after the review step's preparation.
t0=$(date +%s)
T_AGO=$(( gh_budget - review_need - margin - 32 )) FORGE=github run_fetch hang
took=$(( $(date +%s) - t0 ))
hung=$(cat "$bin/hung" 2>/dev/null || echo none)
if [ "$rc" -ne 0 ] && [ "$took" -le $(( 32 + 60 )) ] && [ "$hung" != none ] && ! kill -0 "$hung" 2>/dev/null &&
	has "$tmp/run/out" "vendor tree tree: could not fetch https://github.com/nxp-imx/tree at $pin: stopped for time" &&
	[ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "the job's budget as the deadline: a hung fetch is stopped and the step ends in ${took} s"
else
	bad "budget deadline: rc=$rc took=$took hung=$hung $(tr '\n' ' ' < "$tmp/run/out")"
fi
lock_after "a fetch stopped at the job's deadline"
# A step of 92 s ends 32 s in: a fetch that hangs is stopped then, killed.
t0=$(date +%s)
T_VENDOR_S=92 run_fetch hang
took=$(( $(date +%s) - t0 ))
hung=$(cat "$bin/hung" 2>/dev/null || echo none)
if [ "$rc" -ne 0 ] && [ "$took" -lt 50 ] && [ "$hung" != none ] && ! kill -0 "$hung" 2>/dev/null &&
	[ ! -e "$tmp/run/deps/vendor/tree@$pin" ] &&
	has "$tmp/run/out" "vendor tree tree: could not fetch https://github.com/nxp-imx/tree at $pin: stopped for time" &&
	has "$tmp/run/prompt" "stopped for time" && [ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "a fetch past the step's time is stopped in ${took} s and killed"
else
	bad "time out: rc=$rc took=$took hung=$hung $(tr '\n' ' ' < "$tmp/run/out")"
fi

# A fetch step that never ran: the prompt still says so.
chmod -R u+w "$tmp/run"
rm -rf "$tmp/run"
mkdir -p "$tmp/run/work"
WORK="$tmp/run/work" bash "$tmp/prompt.sh" > "$tmp/run/prompt"
if has "$tmp/run/prompt" "the vendor fetch did not run"; then
	pass "no fetch: the prompt says vendor context was not available"
else
	bad "no fetch: the prompt: $(tr '\n' ' ' < "$tmp/run/prompt")"
fi

exit "$fail"
