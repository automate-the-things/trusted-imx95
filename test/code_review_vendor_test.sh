#!/usr/bin/env bash
# test/code_review_vendor_test.sh: the VENDOR_TREES CUSTOMIZE block and the
# vendor parts of the review step of .github/workflows/code-review.yml (#271).
#  1. Every tree is a github.com/nxp-imx https URL, its pin is 40 hex and
#     equals the pin file:key it cites, imx-secure-enclave is listed at the
#     secure-key-handling pin, the vendor parts pass no secret, and no step
#     runs between the module fetch and the review step (#373).
#  2. Each rule broken in a copy is refused (a go-xkms URL among them, and
#     each git setting the vendor calls need, deleted one at a time).
#  3. The vendor fetch's own script, run with a fake git: a good tree is kept
#     read-only; when the PR head's lockfile moves the pin, the base pin is
#     still the one fetched and the prompt names both pins as unverified; a
#     head pin that is malformed, twice, missing or behind a link gets the
#     base tree too, and fails the step. A failed fetch or a HEAD other than
#     the pin drops the tree, prints an ::error line, fails the step without
#     a pipeline error, and the prompt's vendor block then says vendor context
#     was not available. So does a tree whose files are each under the budget
#     but together over it, in the checkout, in .git, or growing while git
#     runs (4 MiB a tree in the run), and a tree that would take the trees
#     together over their budget (6 MiB in the run). A fetch that runs past
#     VENDOR_S is killed, its trees dropped, and the review goes on.
#  4. The way to codex_pass's lock, run in order on a stub clock: a large
#     head, a 124 s GET, a chown of 60, 300 or 600 s and a vendor fetch run
#     to its deadline still leave codex_pass's lock_wait its 1 s, and its
#     margin (that 1 s and more, with the vendor work's time added back) is
#     main's or more at every chown (VENDOR_TIMELINE_MAIN; it was less at
#     VENDOR_TIMELINE_SPLIT, VENDOR_TIMELINE_BEFORE lost the lock). The
#     fetch reserves the finalization's worst case (final_s, every call of
#     the longest posting, confirmation, auto-merge and final-gate path
#     counted by the checker): with that bound it is skipped; with a bound
#     it can meet it runs to its deadline; past the review, the
#     finalization and the gates, the tip passes the job's 4500 s only where
#     main does (VENDOR_TIMELINE_LATE, which kept 440 s, passes it where
#     main does not).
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
	# Each replace's needle must be in the workflow exactly once.
	python3 -I -c 'import sys
class S(str):
    def replace(self, old, new, count=-1):
        n = str.count(self, old)
        assert n == 1, "the needle %r is in the workflow %d times, not once" % (old[:60], n)
        return S(str.replace(self, old, new, count))
s = S(open(sys.argv[1]).read()); s2 = str('"$expr"'); assert s2 != s, "mutation changed nothing"; open(sys.argv[2], "w").write(s2)' \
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
	's.replace("\n\n          vendor=\"$DEPS/vendor\"\n", "\n\n          vendor=\"$DEPS/vendor\"\n          t=${{ secrets.X }}\n", 1)'
refused "the token header in the fetch step" \
	's.replace("\n\n          vendor=\"$DEPS/vendor\"\n", "\n\n          vendor=\"$DEPS/vendor\"\n          h=$HDR\n", 1)'
refused "a HEAD mismatch kept" \
	's.replace("if [ \"$got\" != \"$3\" ]; then", "if false; then", 1)'
refused "a submodule update" \
	's.replace("vgit checkout -q --detach FETCH_HEAD", "vgit checkout -q --detach FETCH_HEAD && vgit submodule update --init", 1)'
refused "a vendor fetch run in the foreground (its failure stops the review)" \
	's.replace("          vendor_fetch &\n", "          vendor_fetch\n", 1)'
refused "a vendor fetch whose failure ends the step" \
	's.replace("          wait \"$vpid\" || vrc=$?\n", "          wait \"$vpid\"\n", 1)'
refused "a vendor fetch with no hard stop" \
	's.replace("            kill -USR1 \"$$\"\n", "            :\n", 1)'
refused "a vendor fetch not killed at its hard stop" \
	's.replace("              killtree \"$vpid\"\n", "              :\n", 1)'
# One step, as main's review (#373): no step boundary main did not have.
refused "a step between the module fetch and the review" \
	's.replace("      - name: Review the head with codex as uid 1000\n", "      - name: Wait\n        run: \"true\"\n      - name: Review the head with codex as uid 1000\n", 1)'
refused "the vendor fetch before the review's preparation" \
	's.replace("          # The review'"'"'s preparation.\n", "          # The preparation.\n", 1).replace("          # The vendor fetch (#271).\n", "          # The vendor fetch (#271).\n          # The review'"'"'s preparation.\n", 1)'
refused "a credential in the review step's env" \
	's.replace("          SRC: ${{ github.workspace }}/src\n          MODEL: ", "          SRC: ${{ github.workspace }}/src\n          GH_TOKEN: ${{ secrets.X }}\n          MODEL: ", 1)'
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
	's.replace("130 + 360 + REVIEW_NEED", "130 + 360 + VENDOR_S + REVIEW_NEED", 1)'
refused "a login refresh that does not reserve the review" \
	's.replace("130 + 360 + REVIEW_NEED", "130 + 360 + 2730", 1)'
# The vendor fetch is optional: the refresh reserves no vendor time (Codex
# round 4 on #373: with the margin it died once 69 s of the job had passed).
refused "a login refresh that reserves the vendor step's margin" \
	's.replace("130 + 360 + REVIEW_NEED", "130 + 360 + VENDOR_MARGIN + REVIEW_NEED", 1)'
refused "a vendor step that starts its fetch past its deadline" \
	's.replace("          if [ \"$late\" -lt 30 ]; then\n", "          if false; then\n", 1)'
refused "a vendor deadline with no margin before the review's lock" \
	's.replace("- fin - VENDOR_MARGIN ))", "- fin ))", 1)'
refused "a vendor deadline that ignores the head's need" \
	's.replace("          case \"$n\" in \"$(( 1500 + 30 + 440 ))\" | \"$(( 2700 + 30 + 440 ))\") need=$n ;; esac\n", "", 1)'
refused "a preparation that leaves uid 1000 running into the vendor fetch" \
	's.replace("          for _ in 1 2; do as_codex bash -c '"'"'kill -KILL -1'"'"' 2>/dev/null || true; done\n", "", 1)'
refused "a review that asks the forge again after the vendor fetch" \
	's.replace("          # End of vendor fetch.\n", "          # End of vendor fetch.\n          pr=$(api GET \"/pulls/$PR_NUM\")\n", 1)'
refused "a codex pass whose reservation passes GitHub's JOB_BUDGET" \
	's.replace("JOB_BUDGET=$(( JOB_BUDGET - 540 ))", "JOB_BUDGET=$(( JOB_BUDGET - 1400 ))", 1)'
# Every lock wait's reservation stays below GitHub's JOB_BUDGET (Codex round
# 1 on #373: the refresh reserved 4260 s of 3960 s and always died).
if out=$(python3 -I "$check" budget "$wf" 2>&1); then
	pass "every lock_wait reservation fits GitHub's JOB_BUDGET ($(tr '\n' ';' <<<"$out"))"
else
	bad "a lock_wait reservation passes GitHub's JOB_BUDGET: $out"
fi
refused "a hard stop that is not VENDOR_S" \
	's.replace("            sleep \"$VENDOR_S\" &\n", "            sleep 600 &\n", 1)'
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
	's.replace("              kib=$(du -sk . | cut -f1) || kib=\"\"\n              if ! [[ $kib =~ ^[0-9]+$ ]] || [ \"$kib\" -gt \"$cap\" ]; then\n                echo \"the tree with .git is", "              kib=0\n              if ! [[ $kib =~ ^[0-9]+$ ]] || [ \"$kib\" -gt \"$cap\" ]; then\n                echo \"the tree with .git is", 1)'
# Every request and step between the vendor fetch's stop and the review's
# lock has a bounded, named time (Codex round 3 on #373).
refused "an api() GET with no overall deadline" \
	's.replace(" --retry-all-errors --retry-max-time \"$API_RETRY_S\")", " --retry-all-errors)", 1)'
refused "a pr_diff with no overall deadline" \
	's.replace("--retry \"$API_RETRIES\" --retry-all-errors --retry-max-time \"$API_RETRY_S\" \\\n", "--retry \"$API_RETRIES\" --retry-all-errors \\\n", 1)'
refused "a GET's reserved time below its curl flags' worst case" \
	's.replace("API_GET_S=$(( API_RETRY_S + ", "API_GET_S=$(( ", 1)'
refused "a vendor margin with bare seconds" \
	's.replace("VENDOR_MARGIN=$(( VENDOR_STOP_S + ", "VENDOR_MARGIN=$(( 45 + ", 1)'
refused "a vendor margin without the review step's rest" \
	's.replace(" + REVIEW_REST_S + LOCK_SLACK_S ))", " + LOCK_SLACK_S ))", 1)'
refused "stop work over the step's 60 s" \
	's.replace("VENDOR_REST_S=5\n", "VENDOR_REST_S=50\n", 1)'
refused "a tree finished after the watchdog" \
	's.replace("              chown -R 0:0 . || exit 1\n", "", 1).replace("            mv \"$tree\" \"$dest\"\n", "            chown -R 0:0 \"$tree\"\n            mv \"$tree\" \"$dest\"\n", 1)'
refused "an unbounded removal of a dropped tree" \
	's.replace("timeout -s KILL \"$VENDOR_RM_S\" rm -rf \"${scratch:?}/$1\" || true", "rm -rf \"${scratch:?}/$1\"", 1)'
refused "a killtree that waits by count" \
	's.replace("              while [ \"$(date +%s)\" -lt \"$by\" ]; do\n                case \"$(pstate \"$p\")\" in T", "              for _ in $(seq 50); do\n                case \"$(pstate \"$p\")\" in T", 1)'
refused "a continuation pass with no slack for its lock wait" \
	's.replace(" - 30 - fin - LOCK_SLACK_S ))", " - 30 - fin ))", 1)'
refused "a review gated on the vendor fetch" \
	's.replace("        id: codex\n        if: steps.guard.outputs.requested", "        id: codex\n        if: steps.vendor.outcome == '"'"'success'"'"' && steps.guard.outputs.requested", 1)'
# The review's preparation has the job's clock, and the vendor trees'
# check its own bound that drops them (Codex round 4 on #373).
refused "a chown of the checkout with no bound" \
	's.replace("          bounded chown -R 1000:1000 \"$SRC\" ||", "          chown -R 1000:1000 \"$SRC\" ||", 1)'
refused "a git merge-base with no bound" \
	's.replace("base=$(bounded as_codex git merge-base ", "base=$(as_codex git merge-base ", 1)'
refused "a modules check that walks the vendor trees" \
	's.replace(" -path \"$DEPS/vendor\" -prune -o ", " ", 1)'
refused "a vendor check with no VENDOR_CHECK_S" \
	's.replace("              [ \"$t\" -le \"$VENDOR_CHECK_S\" ] || t=$VENDOR_CHECK_S\n", "", 1)'
refused "a vendor check that spends the time after it" \
	's.replace("              t=$(( t - REVIEW_REST_S - LOCK_SLACK_S ))\n", "", 1)'
refused "a vendor margin without the vendor check" \
	's.replace("VENDOR_STOP_S + VENDOR_CHECK_S + ", "VENDOR_STOP_S + ", 1)'
refused "a preparation bound on the small pass after the head's size is known" \
	's.replace("          fi\n          need=$(( limit + 30 + 440 ))\n", "          fi\n", 1)'
# The fetch reserves the finalization at its worst, every call of it
# counted (Codex round 10 on #373).
refused "a fetch deadline that keeps main's 440 s for the finalization" \
	's.replace("- (need - 440) - fin - VENDOR_MARGIN ))", "- need - VENDOR_MARGIN ))", 1)'
refused "a finalization bound one GET short" \
	's.replace("echo $(( (13 + 3 * pr + pc) * API_GET_S", "echo $(( (12 + 3 * pr + pc) * API_GET_S", 1)'
refused "a finalization bound with no page for reviews added during the run" \
	's.replace("pr=$(( (r + 99) / 100 + 2 ))", "pr=$(( (r + 99) / 100 + 1 ))", 1)'
refused "a finalization bound on Gitea" \
	's.replace("            [ \"${FORGE:-}\" = github ] || return 1\n", "", 1)'
refused "a posting step with one GET more" \
	's.replace("          mine=$(my_verdicts)\n          if [ \"$event\" = APPROVED ] && jq", "          api GET \"/pulls/$PR_NUM\" >/dev/null\n          mine=$(my_verdicts)\n          if [ \"$event\" = APPROVED ] && jq", 1)'
refused "a confirm step that reads the labels again" \
	's.replace("          owner_hold\n          echo \"$REVIEWER approved $EVENT_SHA.\"\n", "          owner_hold\n          owner_hold\n          echo \"$REVIEWER approved $EVENT_SHA.\"\n", 1)'
refused "a re-arm call that retries" \
	's.replace("curl -sS --proto '"'"'=https'"'"' --max-time 60 -o \"$WORK/arm.json\"", "curl -sS --proto '"'"'=https'"'"' --max-time 60 --retry 3 -o \"$WORK/arm.json\"", 1)'
refused "an error report that pages another list" \
	's.replace("comments=$(api_all \"/issues/$PR_NUM/comments?\")", "comments=$(api_all \"/issues/$PR_NUM/timeline?\")", 1)'
refused "a finalization step with a curl of its own" \
	's.replace("          rm -f \"$WORK/stop-error\"\n", "          rm -f \"$WORK/stop-error\"\n          curl -s https://example.invalid/ || true\n", 1)'
refused "a continuation that keeps main's 440 s after a fetch" \
	's.replace("codex_pass \"$WORK/prompt2.md\" \"$more\" \"$WORK/findings2.json\" \"$fin\"", "codex_pass \"$WORK/prompt2.md\" \"$more\" \"$WORK/findings2.json\"", 1)'
refused "a continuation that never reads the fetch's reserve" \
	's.replace("            f=$(cat \"$WORK/vendor.final\" 2>/dev/null) || f=\"\"\n", "            f=\"\"\n", 1)'
refused "a cleanup that removes the vendor trees with no bound" \
	's.replace("          rm -rf \"$WORK\" \"$OUT\" \"$DEPS\"\n          timeout -s KILL \"$rm_s\" rm -rf ", "          rm -rf \"$WORK\" \"$OUT\" \"$DEPS\" \"$DEPS.vendor-scratch\"\n          timeout -s KILL \"$rm_s\" rm -rf ", 1)'
refused "a module step that removes a leftover vendor tree in main's time" \
	's.replace("            left=$(mktemp -d \"$DEPS.vendor-left.XXXXXXXXXX\") && mv -T \"$DEPS/vendor\" \"$left/vendor\" || true\n          fi\n          rm -rf \"$DEPS\"\n          install -d", "            true\n          fi\n          rm -rf \"$DEPS\"\n          install -d", 1)'

# --- 3. the vendor fetch and the prompt block, run --------------------------
python3 -I "$check" extract "$wf" fetch "$tmp/fetch.sh" || bad "extract the vendor fetch"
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
# The time lib.sh reserves for a GET and for any other request (Codex round
# 3 on #373), and the fetch step's stop work past its deadline.
api_get=60 api_try=60 stop_s=60
read -r api_get api_try stop_s < <(FORGE=github bash -c 'set -euo pipefail; . "$1"
	echo "${API_GET_S:-60} ${API_TRY_S:-60} ${VENDOR_STOP_S:-60}"' _ "$tmp/budget.sh") ||
	bad "read the vendor margin's parts"
# The review's check of the vendor trees (Codex round 4 on #373), 0 where
# lib.sh names none.
check_s=0 rest_s=0
read -r check_s rest_s < <(FORGE=github bash -c 'set -euo pipefail; . "$1"; echo "${VENDOR_CHECK_S:-0} ${REVIEW_REST_S:-0}"' _ "$tmp/budget.sh") ||
	bad "read the vendor check's time"

# --- the requests before the review's lock, at their worst ------------------
# lib.sh's api() run with a fake curl that keeps its arguments: the time
# lib.sh reserves for a GET (API_GET_S) and for any other call (API_TRY_S)
# must cover the worst case of the curl flags api() passes (Codex round 3 on
# #373: --retry 3 with no overall deadline took up to 247 s, and a server's
# Retry-After had no bound, where 60 s was reserved).
python3 -I "$check" extract "$wf" api "$tmp/api.sh" || bad "extract lib.sh's api()"
mkdir -p "$tmp/curlbin" "$tmp/apiw"
cat > "$tmp/curlbin/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CURL_ARGS"
out=/dev/null
while [ "$#" -gt 0 ]; do
	[ "$1" != -o ] || out=$2
	shift
done
printf '{}' > "$out"
printf 200
FAKE
chmod +x "$tmp/curlbin/curl"
: > "$tmp/apiw/hdr"
printf '{}' > "$tmp/apiw/body.json"
# api_args METHOD: api()'s curl arguments for METHOD, one a line, in
# $tmp/apiw/args.METHOD.
api_args() {
	WORK="$tmp/apiw" CURL_ARGS="$tmp/apiw/args.$1" PATH="$tmp/curlbin:$PATH" FORGE=github bash -c '
		set -euo pipefail
		CODEX_MASTER=codex-master
		die() { echo "die: $*" >&2; exit 1; }
		. "$1"
		HDR=$WORK/hdr REPO_API=https://api.invalid/repos/o/r FORGE_API=https://api.invalid
		. "$2"
		api "$3" /pulls/1 "$WORK/body.json" > /dev/null' _ "$tmp/budget.sh" "$tmp/api.sh" "$1"
}
get_worst=unknown post_worst=unknown
if api_args GET && api_args POST; then
	get_worst=$(python3 -I "$check" worst "$tmp/apiw/args.GET")
	post_worst=$(python3 -I "$check" worst "$tmp/apiw/args.POST")
else
	bad "run lib.sh's api() with a fake curl"
fi
if [[ $get_worst =~ ^[0-9]+$ ]] && [ "$get_worst" -le "$api_get" ]; then
	pass "a GET's curl flags end within $get_worst s, inside the $api_get s lib.sh reserves for it"
else
	bad "a GET's curl flags take up to $get_worst s; lib.sh reserves $api_get s ($(tr '\n' ' ' < "$tmp/apiw/args.GET" 2>/dev/null))"
fi
if [[ $post_worst =~ ^[0-9]+$ ]] && [ "$post_worst" -le "$api_try" ]; then
	pass "a POST's curl flags end within $post_worst s, inside the $api_try s lib.sh reserves for it"
else
	bad "a POST's curl flags take up to $post_worst s; lib.sh reserves $api_try s"
fi
# The worst case is curl's: api()'s GET flags, their times cut to 2 s a try
# and 3 s of retries, run by the real curl against a local server that never
# answers, and one that answers 503 with a Retry-After of 100 s. Each call
# ends within its computed worst case (and a second for the clock), so a
# slow, retried GET gives up in time.
if command -v curl > /dev/null; then
	python3 -I -c 'import sys
args = open(sys.argv[1]).read().split("\n")[:-1]
out = []
i = 0
while i < len(args):
    a = args[i]
    if a in ("--max-time", "--retry-max-time") and i + 1 < len(args):
        out += [a, "2" if a == "--max-time" else "3"]
        i += 2
        continue
    if a == "-o" and i + 1 < len(args):
        out += [a, sys.argv[3]]
        i += 2
        continue
    out.append(sys.argv[2] if a.startswith("https://api.invalid") else a)
    i += 1
open(sys.argv[4], "w").write("\n".join(out) + "\n")' "$tmp/apiw/args.GET" "http://127.0.0.1:PORT/pulls/1" \
		"$tmp/apiw/out.json" "$tmp/apiw/scaled" || bad "scale api()'s GET flags"
	scaled_worst=$(python3 -I "$check" worst "$tmp/apiw/scaled")
	for mode in silent retry-after; do
		rm -f "$tmp/apiw/port"
		python3 -I -c 'import os, socket, sys
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(16)
s.settimeout(60)
with open(sys.argv[2] + ".tmp", "w") as fh:
    fh.write(str(s.getsockname()[1]))
os.rename(sys.argv[2] + ".tmp", sys.argv[2])
held = []
while True:
    try:
        c, _ = s.accept()
    except OSError:
        break
    held.append(c)
    if sys.argv[1] == "retry-after":
        c.settimeout(5)
        try:
            c.recv(65536)
        except OSError:
            pass
        c.sendall(b"HTTP/1.1 503 Service Unavailable\r\nRetry-After: 100\r\nContent-Length: 0\r\n\r\n")' \
			"$mode" "$tmp/apiw/port" &
		srv=$!
		for _ in $(seq 50); do
			[ ! -s "$tmp/apiw/port" ] || break
			sleep 0.1
		done
		port=$(cat "$tmp/apiw/port" 2>/dev/null || echo none)
		mapfile -t cargs < <(sed "s/PORT/$port/" "$tmp/apiw/scaled")
		t0=$(date +%s%N)
		(cd "$tmp/apiw" && timeout -s KILL 40 curl "${cargs[@]}" > /dev/null 2>&1) || true
		took_ms=$(( ($(date +%s%N) - t0) / 1000000 ))
		kill "$srv" 2>/dev/null || true
		wait "$srv" 2>/dev/null || true
		case "$mode" in
		silent) label="never answers" ;;
		*) label="answers 503 with a Retry-After of 100 s" ;;
		esac
		if [[ $scaled_worst =~ ^[0-9]+$ ]] && [ "$took_ms" -le $(( (scaled_worst + 1) * 1000 )) ]; then
			pass "a GET with api()'s flags (2 s a try, 3 s of retries) to a server that $label: ends in $took_ms ms, within its worst case of $scaled_worst s"
		else
			bad "a GET with api()'s flags (2 s a try, 3 s of retries) to a server that $label: took $took_ms ms, worst case $scaled_worst s"
		fi
	done
else
	pass "no curl on this host: the scaled GET runs are skipped"
fi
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
# the fetch sleeps 60 s (its pid in "hung"); race: the first fetch is as
# ok, each after it waits up to 300 s (its pid in "racing", which the
# timeline's clock reads).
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
	race) if [ -e "$here/raced" ]; then
			echo "$$" > "$here/racing"; read -rt 300 <> <(:) || true
		else
			: > "$here/raced"
		fi ;;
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
# In mode chownhang (git as ok) chown sleeps 60 s instead (its pid in "hung").
cat > "$bin/chown" <<'FAKE'
#!/bin/sh
here=$(dirname "$0")
if [ "$(cat "$here/mode")" = chownhang ]; then
	echo "$$" > "$here/hung"
	exec sleep 60
fi
exit 0
FAKE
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
	# The fetch's behaviour is tested with main's 440 s for the
	# finalization (T_FINAL); T_REAL_FINAL=1 keeps lib.sh's final_s.
	[ -n "${T_REAL_FINAL:-}" ] || echo 'final_s() { echo "${T_FINAL:-440}"; }' >> "$tmp/run/work/lib.sh"
	printf '%s\n' "${T_REVIEWS:-3}" > "$tmp/run/work/reviews-n"
	printf '%s\n' "${T_COMMENTS:-5}" > "$tmp/run/work/comments-n"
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

# walk_lock NAME SINCE: follow the clock from the moment SINCE (the fetch
# step's end) to codex_pass's lock_wait, with each part of the way at its
# worst (Codex rounds 2, 3 and 5 on #373). The review's preparation (its
# GET, chown, git calls and prompt) ran before the fetch; after the fetch
# come only the review's check of the vendor trees
# (VENDOR_CHECK_S, $check_s s) and its rest (REVIEW_REST_S, $rest_s s).
# The job's start moves that far back. Then lock_wait, lib.sh's own, must
# leave at least 1 s for a small head (1500 s) and for one of 300 or more
# files (2700 s), each with its 30 s kill grace and 440 s of posting.
walk_lock() {
	local need left walk
	walk=$(( check_s + rest_s + $(date +%s) - $2 ))
	echo $(( $(cat "$tmp/run/work/job-start") - walk )) > "$tmp/run/work/job-start"
	for need in $(( 1500 + 30 + 440 )) $(( 2700 + 30 + 440 )); do
		if left=$(WORK="$tmp/run/work" FORGE=github bash -c '. "$WORK/lib.sh"; lock_wait "$1"' _ "$need" 2>&1); then
			pass "$1: $walk s on (vendor check $check_s s, the review step's rest $rest_s s) codex_pass's lock_wait for $need s still has $left s"
		else
			bad "$1: $walk s on (vendor check $check_s s, the review step's rest $rest_s s) codex_pass's lock_wait for $need s dies ($left)"
		fi
	done
}
# lock_after NAME: walk_lock from the fetch step's end, now; the step ended
# at most VENDOR_STOP_S past its deadline.
lock_after() {
	local deadline
	deadline=$(( $(cat "$tmp/run/work/job-start") + gh_budget - review_need - margin ))
	if [ "$(date +%s)" -le $(( deadline + stop_s )) ]; then
		pass "$1: the step ended within VENDOR_STOP_S ($stop_s s) of its deadline"
	else
		bad "$1: the step ended $(( $(date +%s) - deadline )) s past its deadline, over VENDOR_STOP_S ($stop_s s)"
	fi
	walk_lock "$1" "$(date +%s)"
}

# The job's time (Codex round 4 on #273), on GitHub's budget: only 20 s
# are left before the review's REVIEW_NEED and the vendor step's margin, so
# no tree is fetched, and the prompt says why.
T_AGO=$(( gh_budget - review_need - margin - 20 )) FORGE=github run_fetch ok
if [ "$rc" -ne 0 ] && [ ! -e "$bin/fetched" ] && [ ! -e "$tmp/run/deps/vendor/tree@$pin" ] &&
	has "$tmp/run/out" "skipped for time" &&
	has "$tmp/run/prompt" "skipped for time" &&
	[ ! -e "$tmp/run/work/error" ] && [ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "the review's time is near: no tree is fetched ($(grep -o 'skipped for time[^;]*' "$tmp/run/out" | head -n 1))"
else
	bad "time near: rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
fi
lock_after "a fetch step past its deadline"
# The fetch is optional (Codex round 4 on #373): a step that starts 100 s
# after its deadline fetches nothing, makes no scratch directory, says so
# in the log and the prompt, and ends at once, in time for the review.
t0=$(date +%s)
T_AGO=$(( gh_budget - review_need - margin + 100 )) FORGE=github run_fetch ok
took=$(( $(date +%s) - t0 ))
if [ "$rc" -ne 0 ] && [ ! -e "$bin/fetched" ] && [ "$took" -le 2 ] &&
	[ -z "$(ls -A "$tmp/run/deps/vendor")" ] && [ ! -s "$tmp/run/work/vendor.md" ] &&
	has "$tmp/run/out" "::warning title=Vendor context::the vendor fetch is skipped for time" &&
	has "$tmp/run/work/vendor.missing" "- every vendor tree: skipped for time" &&
	has "$tmp/run/prompt" "## Vendor context not available" && has "$tmp/run/prompt" "every vendor tree: skipped for time" &&
	[ ! -e "$tmp/run/work/error" ] && [ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "a vendor step that starts after its deadline skips the fetch in ${took} s and says so"
else
	bad "a vendor step past its deadline: rc=$rc took=$took $(tr '\n' ' ' < "$tmp/run/out")"
fi
# THE FINALIZATION AT ITS WORST (Codex round 10 on #373): the fetch keeps
# final_s for posting, confirmation, auto-merge and cleanup in place of
# main's 440 s. With 300 s over the need and main's 440 s, a finalization of
# 600 s leaves the fetch 140 s: it runs and records 600 s for the
# continuation; one of 1000 s leaves it none: it is skipped and says why.
T_FINAL=600 T_AGO=$(( gh_budget - review_need - margin - 300 )) FORGE=github run_fetch ok
if [ "$rc" -eq 0 ] && [ -e "$bin/fetched" ] && [ "$(cat "$tmp/run/work/vendor.final")" = 600 ]; then
	pass "a finalization of 600 s leaves the fetch time: it runs and records 600 s for the continuation"
else
	bad "a finalization of 600 s: rc=$rc final=$(cat "$tmp/run/work/vendor.final" 2>&1) $(tr '\n' ' ' < "$tmp/run/out")"
fi
T_FINAL=1000 T_AGO=$(( gh_budget - review_need - margin - 300 )) FORGE=github run_fetch ok
if [ "$rc" -ne 0 ] && [ ! -e "$bin/fetched" ] && [ ! -e "$tmp/run/work/vendor.final" ] &&
	has "$tmp/run/work/vendor.missing" "and the finalization's 1000 s at their worst" &&
	has "$tmp/run/prompt" "every vendor tree: skipped for time"; then
	pass "a finalization of 1000 s takes the fetch's time: it is skipped ($(grep -o 'skipped for time[^;]*' "$tmp/run/work/vendor.missing"))"
else
	bad "a finalization of 1000 s: rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
fi
# lib.sh's own final_s: on GitHub, 3 reviews and 5 comments, the
# finalization's worst case leaves no large head's fetch any time, even at
# the job's start; where no bound is known (no forge named, a count that
# cannot be read) the fetch is skipped too.
fin_want=$(FORGE=github bash -c '. "$1"; final_s 3 5' _ "$tmp/budget.sh")
T_REAL_FINAL=1 FORGE=github run_fetch ok
if [ "$rc" -ne 0 ] && [ ! -e "$bin/fetched" ] && [[ $fin_want =~ ^[0-9]+$ ]] &&
	has "$tmp/run/work/vendor.missing" "and the finalization's $fin_want s at their worst"; then
	pass "lib.sh's final_s ($fin_want s for 3 reviews and 5 comments) skips a large head's fetch at the job's start"
else
	bad "lib.sh's final_s at the job's start: rc=$rc want=$fin_want $(tr '\n' ' ' < "$tmp/run/out")"
fi
for how in "forge=" "comments=x"; do
	if [ "$how" = forge= ]; then
		T_REAL_FINAL=1 run_fetch ok
	else
		T_REAL_FINAL=1 T_COMMENTS=x FORGE=github run_fetch ok
	fi
	if [ "$rc" -ne 0 ] && [ ! -e "$bin/fetched" ] && [ ! -e "$tmp/run/work/vendor.final" ] &&
		has "$tmp/run/out" "no bound of the review's posting and confirmation is known" &&
		has "$tmp/run/work/vendor.missing" "no bound of the finalization is known"; then
		pass "no finalization bound ($how): the fetch is skipped and says so"
	else
		bad "no finalization bound ($how): rc=$rc $(tr '\n' ' ' < "$tmp/run/out")"
	fi
done
# The job's budget is the deadline (Codex round 2 on #373): 32 s are left
# before the review's REVIEW_NEED and the margin. A fetch that hangs is
# stopped then, within the margin's VENDOR_STOP_S, and codex_pass's
# lock_wait still has time after the review step's GET and preparation.
t0=$(date +%s)
T_AGO=$(( gh_budget - review_need - margin - 32 )) FORGE=github run_fetch hang
took=$(( $(date +%s) - t0 ))
hung=$(cat "$bin/hung" 2>/dev/null || echo none)
if [ "$rc" -ne 0 ] && [ "$took" -le $(( 32 + stop_s )) ] && [ "$hung" != none ] && ! kill -0 "$hung" 2>/dev/null &&
	has "$tmp/run/out" "vendor tree tree: could not fetch https://github.com/nxp-imx/tree at $pin: stopped for time" &&
	[ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "the job's budget as the deadline: a hung fetch is stopped and the step ends in ${took} s"
else
	bad "budget deadline: rc=$rc took=$took hung=$hung $(tr '\n' ' ' < "$tmp/run/out")"
fi
lock_after "a fetch stopped at the job's deadline"
# A tree is finished under the watchdog (Codex round 3 on #373): git ends,
# but the finish (here chown) hangs past the deadline. The tree is dropped,
# never finished after it, and the step ends within VENDOR_STOP_S.
t0=$(date +%s)
T_AGO=$(( gh_budget - review_need - margin - 32 )) FORGE=github run_fetch chownhang
took=$(( $(date +%s) - t0 ))
hung=$(cat "$bin/hung" 2>/dev/null || echo none)
if [ "$rc" -ne 0 ] && [ "$took" -le $(( 32 + stop_s )) ] && [ "$hung" != none ] && ! kill -0 "$hung" 2>/dev/null &&
	[ ! -e "$tmp/run/deps/vendor/tree@$pin" ] && [ ! -s "$tmp/run/work/vendor.md" ] &&
	has "$tmp/run/out" "vendor tree tree: could not fetch https://github.com/nxp-imx/tree at $pin: stopped for time" &&
	[ ! -e "$tmp/run/deps.vendor-scratch" ]; then
	pass "a finish that hangs past the deadline: the tree is dropped, the step ends in ${took} s"
else
	bad "finish past the deadline: rc=$rc took=$took hung=$hung $(tr '\n' ' ' < "$tmp/run/out")"
fi
lock_after "a finish stopped at the job's deadline"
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
# The hard stop (the step's timeout-minutes before #373 folded the fetch into
# the review step): a fetch whose own time stops are taken out hangs on a
# tree; VENDOR_S (5 s here) after it starts it is killed, its trees dropped,
# and the script goes on to its end.
cp "$tmp/fetch.sh" "$tmp/fetch-real.sh"
python3 -I -c 'import sys
p = sys.argv[1]; s = open(p).read()
for old in ("if [ \"$late\" -lt 30 ]; then", "if [ \"$(date +%s)\" -ge \"$step_end\" ]; then",
            "if [ $(( step_end - $(date +%s) )) -lt 30 ]; then"):
    assert s.count(old) == 1, "no line " + old
    s = s.replace(old, "if false; then")
open(p, "w").write(s)' "$tmp/fetch.sh" || bad "take the fetch's time stops out"
t0=$(date +%s)
T_VENDOR_S=5 run_fetch hang
took=$(( $(date +%s) - t0 ))
hung=$(cat "$bin/hung" 2>/dev/null || echo none)
if [ "$rc" -ne 0 ] && [ "$took" -lt 30 ] && [ "$hung" != none ] && ! kill -0 "$hung" 2>/dev/null &&
	[ ! -e "$tmp/run/deps/vendor/tree@$pin" ] && [ ! -s "$tmp/run/work/vendor.md" ] &&
	has "$tmp/run/out" "::error title=Vendor context::the vendor fetch did not end within 5 s" &&
	has "$tmp/run/work/vendor.missing" "- every vendor tree: the vendor fetch did not end within 5 s" &&
	has "$tmp/run/prompt" "## Vendor context not available" && [ ! -e "$tmp/run/work/error" ]; then
	pass "a fetch that runs past VENDOR_S is killed at its hard stop in ${took} s, its trees dropped"
else
	bad "the hard stop: rc=$rc took=$took hung=$hung $(tr '\n' ' ' < "$tmp/run/out")"
fi
mv "$tmp/fetch-real.sh" "$tmp/fetch.sh"

# The whole way at its worst (Codex rounds 3 and 5 on #373): the fetch step
# ends VENDOR_STOP_S past its deadline (60 s where lib.sh names none), then
# the review step's vendor check and its rest; codex_pass's lock_wait still
# has a second.
now=$(date +%s)
echo $(( now - stop_s - (gh_budget - review_need - margin) )) > "$tmp/run/work/job-start"
walk_lock "a fetch step that ends VENDOR_STOP_S ($stop_s s) past its deadline" "$now"

# The continuation pass (the budget audit of Codex round 3 on #373): with
# less time left than the first pass's limit, more= takes what is left, and
# codex_pass's lock_wait for more + 30 + 440 s, a moment later, must still
# leave 1 s (main's more= left 0 s and the lock wait always died).
python3 -I "$check" extract "$wf" more "$tmp/more.sh" || bad "extract the continuation's more= lines"
# Once the vendor fetch ran it recorded its finalization reserve (Codex
# round 10 on #373): the continuation keeps that, not main's 440 s, so the
# pass ends that long before the job's budget and its lock_wait still has
# 1 s. A record under 440 s or not a number keeps 440 s.
for rec in none 1500 100 x; do
	rm -f "$tmp/run/work/vendor.final"
	[ "$rec" = none ] || echo "$rec" > "$tmp/run/work/vendor.final"
	keep=440
	[ "$rec" != 1500 ] || keep=1500
	echo $(( $(date +%s) - (gh_budget - 30 - keep - 1000) )) > "$tmp/run/work/job-start"
	if left=$(WORK="$tmp/run/work" FORGE=github bash -c 'set -euo pipefail; . "$WORK/lib.sh"; limit=2700
		. "$1"
		[ "$fin" = "$2" ] || { echo "fin is $fin, not $2"; exit 1; }
		[ "$more" -lt "$limit" ] || { echo "more= was capped at $limit, not the time left"; exit 1; }
		end=$(( $(cat "$WORK/job-start") + JOB_BUDGET - fin ))
		[ $(( $(date +%s) + more + 30 )) -le "$end" ] || { echo "the pass ends past the job budget less $fin s"; exit 1; }
		lock_wait $(( more + 30 + fin ))' _ "$tmp/more.sh" "$keep" 2>&1); then
		pass "a continuation pass given the job's last time (vendor.final: $rec): it keeps $keep s and its lock_wait still has $left s"
	else
		bad "a continuation pass given the job's last time (vendor.final: $rec): $left"
	fi
done
rm -f "$tmp/run/work/vendor.final"

# The login refresh (Codex round 4 on #373), run as the workflow has it with
# a free lock and a codex that answers at once: it reserves what main did
# (the refresh, the modules, the review), so it goes ahead at 0, 90 and
# 250 s into the job. Reserving the vendor step's margin as well, it died
# once 69 s had passed.
python3 -I "$check" extract "$wf" refresh "$tmp/refresh.sh" || bad "extract the login refresh"
mkdir -p "$tmp/rf/work" "$tmp/rf/master" "$tmp/rf/bin"
cat > "$tmp/rf/bin/codex" <<'FAKE'
#!/usr/bin/env bash
echo "$*" > "$CODEX_HOME/refreshed"
FAKE
chmod +x "$tmp/rf/bin/codex"
{
	printf '%s\n' 'set -euo pipefail' 'die() { echo "die: $*" >&2; exit 1; }' 'CODEX_MASTER=codex-master'
	cat "$tmp/budget.sh"
} > "$tmp/rf/work/lib.sh"
for ago in 0 90 250; do
	rm -f "$tmp/rf/master/refreshed"
	echo $(( $(date +%s) - ago )) > "$tmp/rf/work/job-start"
	if out=$(WORK="$tmp/rf/work" FORGE=github PATH="$tmp/rf/bin:$PATH" timeout -s KILL 60 bash -c '
		. "$WORK/lib.sh"
		CODEX_MASTER=$1 codex_model=m
		. "$2"
		echo "$wait_s"' _ "$tmp/rf/master" "$tmp/refresh.sh" 2>&1) && [ -f "$tmp/rf/master/refreshed" ]; then
		pass "the login refresh $ago s into the job takes the free lock (it could wait $out s)"
	else
		bad "the login refresh $ago s into the job: $out"
	fi
done

# The review step's preparation, run as the workflow has it (Codex round 4
# on #373): the checkout is a git repository whose head changes 300 files
# (a large head, 2700 s), $DEPS holds a module and one vendor tree. Stubs
# keep root's view (this test is not root): find and stat read this user's
# uid as 0, chown changes nothing, and as_codex runs the command as it is
# (uid 1000 can read only its own login). PREP_SLOW names the stub that
# sleeps 70 s first: find while it walks the vendor trees, or chown.
python3 -I "$check" extract "$wf" prep "$tmp/prep.sh" || bad "extract the review step's preparation"
pp="$tmp/pp"
mkdir -p "$pp/bin" "$pp/src" "$pp/runner"
me=$(id -u)
real_find=$(command -v find) real_stat=$(command -v stat)
cat > "$pp/bin/find" <<FAKE
#!/usr/bin/env bash
args=() prune=0
for a in "\$@"; do
	[ "\$a" != 0 ] || [ "\${args[-1]:-}" != -uid ] || a=$me
	[ "\$a" != -prune ] || prune=1
	args+=("\$a")
done
walks=\$(( 1 - prune ))
case "\$1" in */vendor) walks=1 ;; esac
if [ "\${PREP_SLOW:-}" = find ] && [ "\$walks" = 1 ]; then
	read -rt 70 <> <(:) || true
fi
# On the timeline's clock, a walk of the vendor trees takes TL_FIND s, time
# the vendor work takes (in TL_SPENT).
if [ -n "\${TL_FIND:-}" ] && [ "\$walks" = 1 ]; then
	case "\$1" in */vendor)
		"\$TL_BUMP" "\$TL_FIND"
		[ -z "\${TL_SPENT:-}" ] || echo "\$TL_FIND" >> "\$TL_SPENT" ;;
	esac
fi
exec $real_find "\${args[@]}"
FAKE
cat > "$pp/bin/stat" <<FAKE
#!/usr/bin/env bash
out=\$($real_stat "\$@") || exit
[ "\$1" != -c ] || out=\${out/#$me /0 }
printf '%s\n' "\$out"
FAKE
cat > "$pp/bin/chown" <<'FAKE'
#!/usr/bin/env bash
if [ "${PREP_SLOW:-}" = chown ]; then
	read -rt 70 <> <(:) || true
fi
# On the timeline's clock, the chown of the checkout takes TL_CHOWN s.
if [ -n "${TL_CHOWN:-}" ] && [ "$1 $2" = "-R 1000:1000" ]; then
	"$TL_BUMP" "$TL_CHOWN"
fi
FAKE
chmod +x "$pp/bin/find" "$pp/bin/stat" "$pp/bin/chown"
git -C "$pp/src" init -q
git -C "$pp/src" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m base
for i in $(seq 300); do echo "$i" > "$pp/src/f$i"; done
git -C "$pp/src" add .
git -C "$pp/src" -c user.name=t -c user.email=t@t.invalid commit -q -m head
pp_base=$(git -C "$pp/src" rev-parse HEAD~1)
pp_head=$(git -C "$pp/src" rev-parse HEAD)
echo prompt > "$pp/review-prompt.md"
echo '{}' > "$pp/schema.json"
cat > "$pp/stubs.sh" <<'LIB'
set -euo pipefail
shopt -s inherit_errexit
die() { echo "::error::$*" >&2; printf '%s\n' "$*" >> "$WORK/error"; exit 1; }
CODEX_MASTER=codex-master
as_codex() {
	# uid 1000's reap (kill -KILL -1) would end this test's own processes.
	[ "$1 $2" != "bash -c" ] || return 0
	if [ "$1" = test ]; then
		[ "$2 $3" = "-r $CODEX_JOB_HOME/auth.json" ]
		return
	fi
	"$@"
}
# On the timeline's clock, a GET takes TL_GET s (its retries at their worst).
api() {
	[ -z "${TL_GET:-}" ] || [ "$1" != GET ] || "$TL_BUMP" "$TL_GET"
	printf '{"base":{"ref":"main"},"title":"t","body":"b","comments":5}'
}
LIB
cat "$pp/stubs.sh" "$tmp/budget.sh" > "$pp/lib.sh"
# run_prep MODE AGO [CAP]: the preparation with PREP_SLOW=MODE, AGO s into
# the job, then codex_pass's lock_wait for the head's limit, all killed at
# CAP s (120); its output in $pp/out, its status in prc. PREP_BAD=1 makes a
# vendor file writable to all.
run_prep() {
	chmod -R u+w "$pp/deps" 2>/dev/null || true
	rm -rf "$pp/work" "$pp/deps" "$pp/out-dir"
	mkdir -p "$pp/work" "$pp/deps/mod@v1" "$pp/deps/vendor/tree@$pin"
	cp "$pp/lib.sh" "$pp/work/lib.sh"
	echo x > "$pp/deps/mod@v1/go.mod"
	echo x > "$pp/deps/vendor/tree@$pin/main.c"
	chmod -R go-w "$pp/deps"
	[ -z "${PREP_BAD:-}" ] || chmod 0666 "$pp/deps/vendor/tree@$pin/main.c"
	printf -- '- tree: https://github.com/nxp-imx/tree at commit %s\n' "$pin" > "$pp/work/vendor.md"
	: > "$pp/work/vendor.missing"
	: > "$pp/work/vendor.pins"
	: > "$pp/runner/env"
	echo $(( $(date +%s) - $2 )) > "$pp/work/job-start"
	prc=0
	PREP_SLOW=$1 WORK="$pp/work" DEPS="$pp/deps" SRC="$pp/src" OUT="$pp/out-dir" FORGE=github \
		REVIEW_PROMPT="$pp/review-prompt.md" REVIEW_SCHEMA="$pp/schema.json" \
		GITHUB_ENV="$pp/runner/env" GITHUB_PATH="$pp/runner/env" GITHUB_OUTPUT="$pp/runner/env" \
		GITHUB_STEP_SUMMARY="$pp/runner/env" GITHUB_REPOSITORY=o/r PR_NUM=1 BASE_REF=main \
		BASE_SHA="$pp_base" EVENT_SHA="$pp_head" EFFORT=medium MODEL=m TOKEN_FILE="$pp/token" \
		HDR="$pp/hdr" CODEX_COPY="$pp/copy" CODEX_JOB_HOME="$pp/job-home" PATH="$pp/bin:$PATH" \
		timeout -s KILL "${3:-120}" bash -c '
			. "$1"
			echo "lock_wait has $(lock_wait $(( limit + 30 + 440 ))) s"' _ "$tmp/prep.sh" > "$pp/out" 2>&1 || prc=$?
}
# The whole way at its worst for a large head: the preparation (here at
# once) and then the review step's part when the fetch step ended
# VENDOR_STOP_S past its deadline.
worst_ago=$(( stop_s + (gh_budget - review_need - margin) ))
run_prep none "$worst_ago"
if [ "$prc" -eq 0 ] && grep -Eq '^lock_wait has [1-9][0-9]* s$' "$pp/out" && has "$pp/work/prompt.md" "## Vendor sources" &&
	[ "$(stat -c %a "$pp/deps/vendor")" != 700 ]; then
	pass "the review's preparation at the worst walk: the vendor tree is checked and kept ($(grep -o 'lock_wait has [0-9]* s' "$pp/out"))"
else
	bad "the review's preparation at the worst walk: rc=$prc $(tr '\n' ' ' < "$pp/out")"
fi
# A check of the vendor trees that does not end, at the same worst walk:
# the trees are dropped, the review goes on without them, and codex_pass's
# lock_wait still has time. Before this round the one find over $DEPS took
# the review's time with it.
t0=$(date +%s)
run_prep find "$worst_ago"
took=$(( $(date +%s) - t0 ))
if [ "$prc" -eq 0 ] && grep -Eq '^lock_wait has [1-9][0-9]* s$' "$pp/out" && [ "$took" -lt 30 ] &&
	has "$pp/out" "::warning title=Vendor context::the vendor trees were dropped" &&
	[ "$(stat -c %a "$pp/deps/vendor")" = 700 ] && [ ! -s "$pp/work/vendor.md" ] &&
	has "$pp/work/prompt.md" "## Vendor context not available" &&
	has "$pp/work/prompt.md" "every vendor tree: dropped for time" && ! has "$pp/work/prompt.md" "## Vendor sources"; then
	pass "a vendor check that does not end: the trees are dropped in ${took} s, the review goes on ($(grep -o 'lock_wait has [0-9]* s' "$pp/out"))"
else
	bad "a vendor check that does not end: rc=$prc took=$took $(tr '\n' ' ' < "$pp/out")"
fi
# A vendor check near the review's deadline (Codex round 7 on #373): the
# job leaves 5 s over the large head's need when the preparation starts and
# the check's find does not end. The time after the check is kept back, so
# the trees are dropped at once and codex_pass's lock_wait still has its
# 1 s; a check given those 5 s left the review none.
t0=$(date +%s)
run_prep find $(( gh_budget - (2700 + 30 + 440) - 5 )) 40
took=$(( $(date +%s) - t0 ))
if [ "$prc" -eq 0 ] && grep -Eq '^lock_wait has [1-9][0-9]* s$' "$pp/out" && [ "$took" -lt 5 ] &&
	has "$pp/out" "::warning title=Vendor context::the vendor trees were dropped" &&
	has "$pp/work/prompt.md" "every vendor tree: dropped for time"; then
	pass "a vendor check 5 s from the review's need: the trees are dropped at once (${took} s), the review goes on ($(grep -o 'lock_wait has [0-9]* s' "$pp/out"))"
else
	bad "a vendor check 5 s from the review's need: rc=$prc took=$took $(tr '\n' ' ' < "$pp/out")"
fi
# A file uid 1000 could write in a vendor tree still stops the review.
PREP_BAD=1 run_prep none 0
if [ "$prc" -ne 0 ] && has "$pp/work/error" "holds a file uid 1000 could own or write"; then
	pass "a vendor file uid 1000 could write still stops the review"
else
	bad "a writable vendor file: rc=$prc $(tr '\n' ' ' < "$pp/out")"
fi
# A chown of the checkout that does not end is killed once the review could
# no longer start (5 s on here), with the reason; it never runs on to the
# job's timeout.
t0=$(date +%s)
run_prep chown $(( gh_budget - (1500 + 30 + 440) - 5 )) 40
took=$(( $(date +%s) - t0 ))
if [ "$prc" -ne 0 ] && [ "$prc" -ne 137 ] && [ "$took" -le 10 ] && has "$pp/work/error" "cannot hand $pp/src to uid 1000"; then
	pass "a chown of the checkout that does not end is stopped in ${took} s, when the review could no longer start"
else
	bad "a chown that does not end: rc=$prc took=$took $(tr '\n' ' ' < "$pp/out")"
fi
chmod -R u+w "$pp/deps" 2>/dev/null || true

# --- 4. the way to the review's lock, step by step, on the job's clock ------
# Codex rounds 4 to 6 on #373: the way to codex_pass's lock runs as the
# workflow has it, each step its own process (the review step's parts in one
# shell, as the step runs them), on a clock a stub date moves on. The job is
# 30 s old at the first step and 1 s passes between steps; a GET takes 124 s
# (its retries at their worst), the chown of the checkout P s; the vendor
# fetch's first tree is fetched and the second runs to the fetch's deadline
# (10 s a look of the watchdog while its git runs, then the rest of
# VENDOR_STOP_S); the check of the trees takes VENDOR_CHECK_S. The head is
# large (300 files). At every P, codex_pass's lock_wait for the head's need
# must have its 1 s. Its MARGIN is the time lock_wait has plus the time the
# vendor work took (the fetch's and the vendor check's), the time main's
# review would have had with the same way to the lock: at every P it must
# be main's or more (r7 on #373: the vendor steps' own step ends and starts
# took 2 s of it). VENDOR_TIMELINE_MAIN=<rev> runs the workflow at <rev> the
# same way (main: it must keep its lock at every P, and the margins are
# compared with its); VENDOR_TIMELINE_SPLIT=<rev> one whose vendor steps
# were steps of their own (its margin must be below main's at some P);
# VENDOR_TIMELINE_BEFORE=<rev> one that lost the lock (at 300 s).
tl="$tmp/tl"
mkdir -p "$tl/bin"
real_date=$(command -v date)
cat > "$tl/bump" <<FAKE
#!/usr/bin/env bash
echo \$(( \$(cat "$tl/off") + \$1 )) > "$tl/off"
FAKE
cat > "$tl/bin/date" <<FAKE
#!/usr/bin/env bash
if [ "\$#" = 1 ] && [ "\$1" = +%s ]; then
	off=\$(cat "$tl/off")
	# 10 s a look of the watchdog (one look each 0.5 s; the calls of the
	# same look, killtree's among them, move it once) while the racing git
	# runs: not once it is stopped, killed or a zombie (killtree's own
	# wait is in VENDOR_STOP_S).
	p=\$(cat "$bin/racing" 2>/dev/null) || p=""
	s=""
	[ -z "\$p" ] || s=\$(cat "/proc/\$p/stat" 2>/dev/null) || s=""
	s=\${s##*) }
	now=\$($real_date +%s%N)
	last=\$(cat "$tl/look" 2>/dev/null) || last=0
	case "\${s%% *}" in
	R | S | D)
		if [ \$(( now - last )) -ge 400000000 ]; then
			off=\$(( off + 10 ))
			echo "\$off" > "$tl/off"
			echo "\$now" > "$tl/look"
		fi ;;
	esac
	echo \$(( \$($real_date +%s) + off ))
	exit
fi
exec $real_date "\$@"
FAKE
chmod +x "$tl/bump" "$tl/bin/date"
# timeline NAME WF P [FIN]: WF's steps to the lock, the chown taking P s
# (FIN: final_s says the finalization takes FIN s at its worst). Sets
# tl_left (the seconds codex_pass's lock_wait has, or "none": it died),
# tl_spent (the seconds the vendor work took), tl_margin (tl_left +
# tl_spent, or "none"), tl_end (the job's time when a review that takes its
# whole limit ends, or "none") and tl_fetch (how the fetch ended); the log
# in $tl/NAME-P/log.
timeline() {
	local d="$tl/$1-$3" st t1
	tl_left=none tl_spent=0 tl_margin=none tl_end=none tl_fetch="did not run" tl_clock=""
	chmod -R u+w "$d" 2>/dev/null || true
	rm -rf "$d"
	mkdir -p "$d/work" "$d/deps/mod@v1" "$d/ws" "$d/runner" "$d/chain"
	python3 -I "$check" extract "$2" chain "$d/chain" > "$d/log" 2>&1 || return 0
	cat "$pp/stubs.sh" "$d/chain/lib.sh" > "$d/work/lib.sh"
	[ -z "${4:-}" ] || echo "final_s() { echo $4; }" >> "$d/work/lib.sh"
	# The guard step's count of the reviews (the preparation counts the
	# comments).
	echo 3 > "$d/work/reviews-n"
	st=$(FORGE=github bash -c 'set -euo pipefail; . "$1"; echo "${VENDOR_STOP_S:-10}"' _ "$d/chain/lib.sh")
	echo x > "$d/deps/mod@v1/go.mod"
	chmod -R go-w "$d/deps"
	cp -a "$pp/src" "$d/ws/src"
	mkdir -p "$d/ws/src/some"
	printf 'key=%s\n' "$pin" > "$d/ws/src/some/file.lock"
	printf '%s https://github.com/nxp-imx/%s %s some/file.lock:key\n' \
		tree tree "$pin" tree2 tree2 "$pin" > "$d/work/vendor.trees"
	: > "$d/runner/env"
	echo race > "$bin/mode"
	rm -f "$bin/fetched" "$bin/racing" "$bin/raced"
	echo 0 > "$tl/off"
	rm -f "$tl/look"
	echo $(( $(date +%s) - 30 )) > "$d/work/job-start"
	(
		export WORK="$d/work" DEPS="$d/deps" SRC="$d/ws/src" GITHUB_WORKSPACE="$d/ws" OUT="$d/out" FORGE=github \
			REVIEW_PROMPT="$pp/review-prompt.md" REVIEW_SCHEMA="$pp/schema.json" \
			GITHUB_ENV="$d/runner/env" GITHUB_PATH="$d/runner/env" GITHUB_OUTPUT="$d/runner/env" \
			GITHUB_STEP_SUMMARY="$d/runner/env" GITHUB_REPOSITORY=o/r PR_NUM=1 BASE_REF=main \
			BASE_SHA="$pp_base" EVENT_SHA="$pp_head" EFFORT=medium MODEL=m TOKEN_FILE="$pp/token" \
			HDR="$pp/hdr" CODEX_COPY="$pp/copy" CODEX_JOB_HOME="$pp/job-home" \
			TL_BUMP="$tl/bump" TL_GET=124 TL_CHOWN="$3" TL_FIND="$check_s" TL_SPENT="$d/spent"
		: > "$TL_SPENT"
		# at WHAT: the job's elapsed time on the clock, in the log.
		at() { echo "clock: $1 at $(( $("$tl/bin/date" +%s) - $(cat "$d/work/job-start") )) s" >> "$d/log"; }
		if [ -f "$d/chain/onestep" ]; then
			# The review step: the preparation, the vendor fetch and the
			# review in one shell, one step's start before them.
			"$tl/bump" 1
			# The shell's own log name and PATH, read inside it.
			tl_log="$d/log" bp="$PATH"
			TL_LOG="$tl_log" TL_ST="$st" TL_BIN="$tl/bin" FAKE_BIN="$bin" PP_BIN="$pp/bin" BASE_PATH="$bp" \
				PATH="$tl/bin:$pp/bin:$bp" bash -c '
				. "$1"
				echo "clock: the preparation ended at $(( $(date +%s) - $(cat "$WORK/job-start") )) s"
				t1=$(date +%s)
				PATH="$TL_BIN:$FAKE_BIN:$BASE_PATH"
				. "$2"
				PATH="$TL_BIN:$PP_BIN:$BASE_PATH"
				rm -f "$FAKE_BIN/racing"
				# The stop work past the watchdog'"'"'s last look, at its bound.
				! grep -q "stopped for time" "$TL_LOG" || "$TL_BUMP" $(( TL_ST - 10 ))
				echo $(( $(date +%s) - t1 )) >> "$TL_SPENT"
				echo "clock: the vendor fetch ended at $(( $(date +%s) - $(cat "$WORK/job-start") )) s"
				. "$3"
				echo "clock: the lock wait at $(( $(date +%s) - $(cat "$WORK/job-start") )) s"
				echo "lock_wait has $(lock_wait $(( limit + 30 + 440 ))) s"
				echo "the review ends at $(( $(date +%s) - $(cat "$WORK/job-start") + limit + 30 )) s"' \
				_ "$d/chain/prep.sh" "$d/chain/fetch.sh" "$d/chain/review.sh" >> "$d/log" 2>&1 || true
			exit 0
		fi
		# The vendor trees' own check step, where the workflow has one.
		[ ! -f "$d/chain/check" ] || "$tl/bump" 1
		if [ -f "$d/chain/prep.sh" ]; then
			"$tl/bump" 1
			PATH="$tl/bin:$pp/bin:$PATH" bash "$d/chain/prep.sh" >> "$d/log" 2>&1 || exit 0
			at "the preparation step ended"
		fi
		if [ -f "$d/chain/fetch.sh" ]; then
			"$tl/bump" 1
			t1=$("$tl/bin/date" +%s)
			PATH="$tl/bin:$bin:$PATH" bash "$d/chain/fetch.sh" >> "$d/log" 2>&1 || true
			rm -f "$bin/racing"
			# The stop work past the watchdog's last look, at its bound.
			! has "$d/log" "stopped for time" || "$tl/bump" $(( st - 10 ))
			echo $(( $("$tl/bin/date" +%s) - t1 )) >> "$TL_SPENT"
			at "the fetch step ended"
		fi
		"$tl/bump" 1
		PATH="$tl/bin:$pp/bin:$PATH" bash -c '. "$1"
			echo "clock: the lock wait at $(( $(date +%s) - $(cat "$WORK/job-start") )) s"
			echo "lock_wait has $(lock_wait $(( limit + 30 + 440 ))) s"
			echo "the review ends at $(( $(date +%s) - $(cat "$WORK/job-start") + limit + 30 )) s"' _ "$d/chain/review.sh" >> "$d/log" 2>&1 || true
	) || true
	if has "$d/log" "stopped for time"; then
		tl_fetch="ran to its deadline"
	elif has "$d/log" "skipped for time"; then
		tl_fetch="was skipped for time"
	elif [ -f "$d/chain/fetch.sh" ]; then
		tl_fetch="ended before its deadline"
	fi
	tl_left=$(sed -n 's/^lock_wait has \([0-9][0-9]*\) s$/\1/p' "$d/log")
	[ -n "$tl_left" ] || tl_left=none
	local n
	while read -r n; do
		tl_spent=$(( tl_spent + n ))
	done < "$d/spent"
	[ "$tl_left" = none ] || tl_margin=$(( tl_left + tl_spent ))
	[ "$tl_left" = none ] || tl_end=$(sed -n 's/^the review ends at \([0-9][0-9]*\) s$/\1/p' "$d/log")
	[ -n "$tl_end" ] || tl_end=none
	tl_clock=$(sed -n 's/^clock: //p' "$d/log" | paste -sd ';' -)
}
# Codex round 10 on #373: past the lock, the review takes its whole limit
# (and its 30 s), then the finalization (posting, confirmation, auto-merge,
# the API steps and the cleanup) takes F s and the gates their 540 s, in
# the job's 75 minutes (4500 s). F is 450 s (440 s of calls and 10 step
# changes), 600 s, 1010 s or the worst case of every call of the longest
# path (the enumeration of the checker's final, for 3 reviews and 5
# comments). The tip, with final_s's real bound, and the tip with a final_s
# of 600 s (its fetch runs to its deadline) must not pass 4500 s at an F
# where main does not; with F at most its final_s, never. The workflow at
# VENDOR_TIMELINE_LATE=<rev> (363ab7a6: the fetch kept 440 s) must pass it
# where main does not.
job_s=4500
fin_out=$(python3 -I "$check" final "$wf" 3 5 2>&1) || fin_out=""
worst=$(sed -n 's/^worst \([0-9][0-9]*\) final_s [0-9][0-9]*$/\1/p' <<<"$fin_out")
gate_s=$(tr ' ' '\n' <<<"$fin_out" | sed -n 's/^gate_s=\([0-9][0-9]*\)$/\1/p')
if [ -n "$worst" ] && [ -n "$gate_s" ]; then
	pass "the finalization's worst case for 3 reviews and 5 comments: $worst s, the gates $gate_s s"
else
	bad "no worst case of the finalization: $fin_out"
	worst=0 gate_s=540
fi
fcases="450 600 1010 $worst"
# over END F: the job passes its timeout when the review ends at END.
over() { [ "$1" = none ] || [ $(( $1 + $2 + gate_s )) -gt "$job_s" ]; }
declare -A tip_margin=() main_margin=() tip_end=() tipf_end=() main_end=()
for p in 60 300 600; do
	timeline tip "$wf" "$p"
	tip_margin[$p]=$tl_margin tip_end[$p]=$tl_end
	if [ "$tl_left" != none ] && [ "$tl_left" -ge 1 ] && [ "$tl_end" != none ] && [ "$tl_fetch" = "was skipped for time" ]; then
		pass "a large head, a 124 s GET, a ${p} s chown, final_s's bound: the vendor fetch $tl_fetch, codex_pass's lock_wait has $tl_left s, the vendor work took $tl_spent s: margin $tl_margin s; the review ends at $tl_end s, the job at $(( tl_end + worst + gate_s )) s with the finalization at its worst ($tl_clock)"
	else
		bad "a large head, a 124 s GET, a ${p} s chown, final_s's bound: the fetch $tl_fetch, lock_wait has $tl_left s, the review ends at $tl_end s: $(tail -n 5 "$tl/tip-$p/log" | tr '\n' ' ')"
	fi
	timeline tipf "$wf" "$p" 600
	tipf_end[$p]=$tl_end
	# A fetch that ran leaves the review and the finalization at 600 s
	# within the job; one skipped for time leaves the job as main's.
	if [ "$tl_left" != none ] && [ "$tl_left" -ge 1 ] && [ "$tl_end" != none ] &&
		{ [ "$tl_fetch" = "was skipped for time" ] || ! over "$tl_end" 600; } &&
		{ [ "$p" != 60 ] || { [ "$tl_fetch" = "ran to its deadline" ] && has "$tl/tipf-$p/work/prompt.md" "## Vendor sources"; }; }; then
		pass "a large head, a 124 s GET, a ${p} s chown, a final_s of 600 s: the vendor fetch $tl_fetch, lock_wait has $tl_left s, the review ends at $tl_end s, the job at $(( tl_end + 600 + gate_s )) s with the finalization at 600 s ($tl_clock)"
	else
		bad "a large head, a 124 s GET, a ${p} s chown, a final_s of 600 s: the fetch $tl_fetch, lock_wait has $tl_left s, the review ends at $tl_end s: $(tail -n 5 "$tl/tipf-$p/log" | tr '\n' ' ')"
	fi
done
for spec in "main=${VENDOR_TIMELINE_MAIN:-}" "split=${VENDOR_TIMELINE_SPLIT:-}" "before=${VENDOR_TIMELINE_BEFORE:-}" "late=${VENDOR_TIMELINE_LATE:-}"; do
	name=${spec%%=*} rev=${spec#*=}
	[ -n "$rev" ] || continue
	if ! git -C "$root" show "$rev:.github/workflows/code-review.yml" > "$tl/$name.yml" 2> /dev/null; then
		bad "the timeline of $name: no workflow at $rev"
		continue
	fi
	below="" late_over=""
	for p in 60 300 600; do
		timeline "$name" "$tl/$name.yml" "$p"
		line="the workflow at $rev ($name), a large head, a 124 s GET, a ${p} s chown: the vendor fetch $tl_fetch, codex_pass's lock_wait has $tl_left s, the vendor work took $tl_spent s: margin $tl_margin s, the review ends at $tl_end s ($tl_clock)"
		case "$name:$p:$tl_left" in
		main:*:none | before:300:[0-9]*) bad "$line: $(tail -n 3 "$tl/$name-$p/log" | tr '\n' ' ')" ;;
		*) pass "$line" ;;
		esac
		case "$name" in
		main)
			main_margin[$p]=$tl_margin main_end[$p]=$tl_end
			if [ "${tip_margin[$p]}" != none ] && [ "$tl_margin" != none ] && [ "${tip_margin[$p]}" -ge "$tl_margin" ]; then
				pass "a ${p} s chown: the tip's lock margin (${tip_margin[$p]} s) is main's ($tl_margin s) or more"
			else
				bad "a ${p} s chown: the tip's lock margin (${tip_margin[$p]} s) is below main's ($tl_margin s)"
			fi
			worse=""
			for f in $fcases; do
				over "$tl_end" "$f" && continue
				over "${tip_end[$p]}" "$f" && worse+=" the tip at F=$f s;"
				[ "$f" -le 600 ] && over "${tipf_end[$p]}" "$f" && worse+=" the tip with a final_s of 600 s at F=$f s;"
			done
			if [ -z "$worse" ]; then
				pass "a ${p} s chown: the review ends at ${tip_end[$p]} s on the tip (${tipf_end[$p]} s when its fetch has 600 s for the finalization), at $tl_end s on main; at F of $fcases s the tip passes $job_s s only where main does"
			else
				bad "a ${p} s chown: past $job_s s where main (its review ending at $tl_end s) is not:$worse"
			fi ;;
		split)
			if [ -n "${main_margin[$p]:-}" ] && [ "${main_margin[$p]}" != none ] &&
				{ [ "$tl_margin" = none ] || [ "$tl_margin" -lt "${main_margin[$p]}" ]; }; then
				below+=" ${p} s: $tl_margin of ${main_margin[$p]} s;"
			fi ;;
		late)
			for f in $fcases; do
				if [ -n "${main_end[$p]:-}" ] && ! over "${main_end[$p]}" "$f" && over "$tl_end" "$f"; then
					late_over+=" a ${p} s chown, F=$f s: the job at $(( tl_end + f + gate_s )) s, main's at $(( main_end[$p] + f + gate_s )) s;"
				fi
			done ;;
		esac
	done
	if [ "$name" = split ]; then
		if [ -n "$below" ]; then
			pass "the workflow at $rev, its vendor steps steps of their own, has less lock margin than main:$below"
		else
			bad "the workflow at $rev has main's lock margin at every chown (VENDOR_TIMELINE_MAIN unset, or the timeline does not see the step changes)"
		fi
	fi
	if [ "$name" = late ]; then
		if [ -n "$late_over" ]; then
			pass "the workflow at $rev, its fetch keeping 440 s for the finalization, passes $job_s s where main does not:$late_over"
		else
			bad "the workflow at $rev passes $job_s s only where main does (VENDOR_TIMELINE_MAIN unset, or the timeline does not reach the finalization)"
		fi
	fi
done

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
