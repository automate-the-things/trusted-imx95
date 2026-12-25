#!/usr/bin/env bash
# The CI scripts behind the make targets: scripts/check-doc-links.py,
# scripts/secret-scan.sh, scripts/deps-check.sh, scripts/fetch-tools.sh,
# scripts/image-tag.sh and scripts/check-script-tests.sh. Network calls are
# answered by a stub curl on PATH, so the suite runs offline.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# The suite's outcome must not depend on the job that runs it: a check that
# needs a trusted run sets GITHUB_EVENT_NAME (and RUNNER_TEMP) itself.
unset GITHUB_EVENT_NAME RUNNER_TEMP TOOLCHAIN_VERIFIED_ID TOOLCHAIN_ID_FILE IT_ID_FILE IT_IMAGE_ID

# --- scripts/check-doc-links.py --------------------------------------------

run python3 "$ROOT/scripts/check-doc-links.py" "$ROOT"
check "check-doc-links: this repository's links resolve" 0 "OK"

repo="$TMP_ROOT/docs"
mkdir -p "$repo/docs"
printf '# Title\n\n## A section\n\nSee [b](docs/b.md#a-section), [web](https://example.com).\n' >"$repo/a.md"
printf '# B\n\n## A section\n' >"$repo/docs/b.md"
git -C "$repo" init -q && git -C "$repo" add -A
run python3 "$ROOT/scripts/check-doc-links.py" "$repo"
check "check-doc-links: a good link and anchor pass" 0 "OK (2 Markdown files)"

printf 'A [missing](docs/none.md) link.\n' >"$repo/c.md"
printf 'A [bad anchor](docs/b.md#nowhere) link.\n' >"$repo/d.md"
fence='```'
printf '%s\n[in a fence](nowhere.md)\n%s\n' "$fence" "$fence" >"$repo/e.md"
git -C "$repo" add -A
run python3 "$ROOT/scripts/check-doc-links.py" "$repo"
check "check-doc-links: a missing target and a bad anchor fail, by path and line" 1 \
	"c.md:1: link target does not exist" "d.md:1: anchor not found"
if [[ "$OUT" == *e.md* ]]; then fail "check-doc-links: a fenced link is not checked" "$OUT"; else pass "check-doc-links: a fenced link is not checked"; fi

# --- scripts/secret-scan.sh ------------------------------------------------

# The pinned tools: the image's, or those `make tools` put in .tools/bin.
PATH="$ROOT/.tools/bin:$PATH"
if ! command -v gitleaks >/dev/null 2>&1; then
	fail "secret-scan: gitleaks is on PATH or in .tools/bin (run make tools)"
else
	repo="$TMP_ROOT/secrets"
	mkdir -p "$repo"
	printf 'nothing here\n' >"$repo/ok.txt"
	git -C "$repo" init -q && git -C "$repo" add -A
	run "$ROOT/scripts/secret-scan.sh" tree "$repo"
	check "secret-scan: a clean tree passes" 0 "OK"

	# A planted AWS-style key, built at run time so this file holds none.
	key="AKIA$(printf 'Q%.0s' 1 2 3 4)RSTUVWXYZ234"
	secret="aws_secret_access_key = $(printf 'wJalrXUtnFEMI/K7MDENG/bPxRfiCY%s' 7EXAMPLEKEY1)"
	printf 'aws_access_key_id = %s\n%s\n' "$key" "$secret" >"$repo/creds.ini"
	run "$ROOT/scripts/secret-scan.sh" tree "$repo"
	check "secret-scan: a planted key fails with path, line and rule" 1 "creds.ini:1:"
	if [[ "$OUT" == *"$key"* ]]; then fail "secret-scan: the matched text is never printed" "$OUT"; else pass "secret-scan: the matched text is never printed"; fi

	run "$ROOT/scripts/secret-scan.sh" sideways "$repo"
	check "secret-scan: an unknown mode is refused" 2 "unknown mode"

	# A key committed, then removed in the next commit: the tree is clean, the
	# history is not. (The CI checkout of the history scan is full depth.)
	hist="$TMP_ROOT/history"
	mkdir -p "$hist"
	g() { git -C "$hist" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
	g init -q
	printf 'aws_access_key_id = %s\n%s\n' "$key" "$secret" >"$hist/creds.ini"
	g add -A && g commit -qm "add creds"
	rm "$hist/creds.ini"
	printf 'nothing here\n' >"$hist/ok.txt"
	g add -A && g commit -qm "remove creds"
	run "$ROOT/scripts/secret-scan.sh" tree "$hist"
	check "secret-scan: the tree without the removed key passes" 0 "OK"
	run "$ROOT/scripts/secret-scan.sh" history "$hist"
	check "secret-scan: a key committed and removed later fails the history scan" 1 "creds.ini:1:"
	if [[ "$OUT" == *"$key"* ]]; then fail "secret-scan: the history scan never prints the matched text" "$OUT"; else pass "secret-scan: the history scan never prints the matched text"; fi
	git clone -q --depth 1 "file://$hist" "$TMP_ROOT/shallow"
	run "$ROOT/scripts/secret-scan.sh" history "$TMP_ROOT/shallow"
	check "secret-scan: a shallow clone, which hides the removed key, is refused" 1 "shallow clone"

	# A key that only a merge resolution adds (neither parent has it), deleted
	# in the next commit: gitleaks' default git log emits no merge patch.
	mrg="$TMP_ROOT/merge"
	mkdir -p "$mrg"
	m() { git -C "$mrg" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
	m init -q -b main
	printf 'a\n' >"$mrg/a.txt" && m add -A && m commit -qm base
	m checkout -qb side
	printf 'b\n' >"$mrg/b.txt" && m add -A && m commit -qm side
	m checkout -q main
	printf 'c\n' >"$mrg/c.txt" && m add -A && m commit -qm main
	m merge -q --no-ff --no-commit side >/dev/null 2>&1
	printf 'aws_access_key_id = %s\n%s\n' "$key" "$secret" >"$mrg/merged.ini"
	m add -A && m commit -qm merge
	m rm -q merged.ini && m commit -qm "remove merged creds"
	run "$ROOT/scripts/secret-scan.sh" history "$mrg"
	check "secret-scan: a key added only by a merge resolution and removed later fails the history scan" 1 "merged.ini:1:"

	# A proven main push (Codex security P1, the tree proof): after a green
	# run, two commits add a credential and remove it, so the tree is the
	# proven one. test/ci-proven-sim.py evaluates ci.yml's job and step `if:`
	# for that push, runs the history scan where a running step scans the
	# history, and writes CI Gate's script with the job results; the gate
	# must fail. On a clean history it passes.
	pv="$TMP_ROOT/proven"
	mkdir -p "$pv"
	pg() { git -C "$pv" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
	pg init -q
	printf 'nothing here\n' >"$pv/ok.txt"
	pg add -A && pg commit -qm "proven green"
	green=$(pg rev-parse 'HEAD^{tree}')
	run python3 "$ROOT/test/ci-proven-sim.py" "$ROOT/.github/workflows/ci.yml" "$pv" "$TMP_ROOT/gate-clean.sh"
	check "tree proof: a proven push with a clean history runs the history scan" 0 "scan history-scan"
	run env SCHEDULE_GUARD=proven PROOF=42 DRAFT=false FULL_TIER=true NIGHTLY=false SCHEDULE=false DOCS_ONLY=false LINT_GATES_SEL=true bash "$TMP_ROOT/gate-clean.sh"
	check "tree proof: CI Gate passes a proven push whose history is clean" 0 "OK   history-scan"
	printf 'aws_access_key_id = %s\n%s\n' "$key" "$secret" >"$pv/creds.ini"
	pg add -A && pg commit -qm "add creds"
	pg rm -q creds.ini && pg commit -qm "remove creds"
	expect "tree proof: adding and removing a credential leaves the proven tree" test "$(pg rev-parse 'HEAD^{tree}')" = "$green"
	run python3 "$ROOT/test/ci-proven-sim.py" "$ROOT/.github/workflows/ci.yml" "$pv" "$TMP_ROOT/gate.sh"
	check "tree proof: the history scan runs on the proven push and finds the removed credential" 0 "scan history-scan failure"
	run env SCHEDULE_GUARD=proven PROOF=42 DRAFT=false FULL_TIER=true NIGHTLY=false SCHEDULE=false DOCS_ONLY=false LINT_GATES_SEL=true bash "$TMP_ROOT/gate.sh"
	check "tree proof: CI Gate fails the proven push of a credential added and removed" 1 "FAIL history-scan (failure)"
	# A history scan skipped on a proven tree never passes the gate.
	sed 's/^R_history_scan=.*/R_history_scan=skipped/' "$TMP_ROOT/gate-clean.sh" >"$TMP_ROOT/gate-skip.sh"
	run env SCHEDULE_GUARD=proven PROOF=42 DRAFT=false FULL_TIER=true NIGHTLY=false SCHEDULE=false DOCS_ONLY=false LINT_GATES_SEL=true bash "$TMP_ROOT/gate-skip.sh"
	check "tree proof: CI Gate fails a skipped history scan on a proven tree" 1 "FAIL history-scan (skipped"
fi

# The tree proof on github.com: a push to main is proven by a successful
# merge_group run of the same tree whose Integration jobs succeeded, and by
# nothing else. ci.yml's guard step runs as written, its REST reads answered
# by test/testdata/fake-actions-curl.py from the JSON files of each case.
tp="$TMP_ROOT/tree-proof-gh"
mkdir -p "$tp/bin"
python3 -I -c '
import runpy, sys, textwrap
sim = runpy.run_path(sys.argv[1], run_name="ci_proven_sim")
jobs = sim["parse"](sys.argv[2])[1]
steps = [s for s in jobs["preflight"]["steps"] if s["name"].startswith("Is a main push run")]
sys.stdout.write(textwrap.dedent(steps[0]["run"]) if len(steps) == 1 else "")
' "$ROOT/test/ci-proven-sim.py" "$ROOT/.github/workflows/ci.yml" >"$tp/guard.sh"
expect "tree proof (github.com): the preflight guard step is read from ci.yml" test -s "$tp/guard.sh"
printf '#!/bin/sh\nexec python3 -I %s "$@"\n' "$ROOT/test/testdata/fake-actions-curl.py" >"$tp/bin/curl"
chmod +x "$tp/bin/curl"
tp_main=$(printf '%040d' 1)
tp_queue=$(printf '%040d' 2)
tp_other=$(printf '%040d' 3)
# tp_case <name>: a fresh case directory holding the three commits (main's and
# the queue commit's tree are the same, the other commit's differs).
tp_case() {
	tpd="$tp/$1"
	mkdir -p "$tpd"
	printf '{"sha":"%s","tree":{"sha":"%s"}}\n' "$tp_main" "$(printf '%040d' 7)" >"$tpd/commit-$tp_main.json"
	printf '{"sha":"%s","tree":{"sha":"%s"}}\n' "$tp_queue" "$(printf '%040d' 7)" >"$tpd/commit-$tp_queue.json"
	printf '{"sha":"%s","tree":{"sha":"%s"}}\n' "$tp_other" "$(printf '%040d' 8)" >"$tpd/commit-$tp_other.json"
}
# tp_run <id> <head> <event> <conclusion>: one workflow run object.
tp_run() {
	printf '{"id":%s,"head_sha":"%s","event":"%s","status":"completed","conclusion":"%s"}' "$1" "$2" "$3" "$4"
}
# tp_jobs <id> <integration conclusion>: the run's jobs.
tp_jobs() {
	printf '{"jobs":[{"name":"Integration [integration image]","conclusion":"%s"},{"name":"CI Gate","conclusion":"success"}]}\n' "$2" >"$tpd/jobs-$1.json"
}
# tp_guard: the guard step on a push to main of tp_main on github.com.
tp_guard() {
	: >"$tpd/out"
	run env PATH="$tp/bin:$PATH" FAKE_API_DIR="$tpd" RUNNER_TEMP="$tpd" GITHUB_OUTPUT="$tpd/out" \
		EVENT=push SERVER=https://github.com REF=refs/heads/main HEAD_REF= HOLD= SHA="$tp_main" \
		RUNS_API=http://127.0.0.1:9/unused REPO_API=http://127.0.0.1:9/unused \
		GH_API=https://api.example.invalid/repos/o/r PROOF_POLL_SECONDS=0 \
		JOB_TOKEN="job-$$-$RANDOM" BOT= bash -e "$tp/guard.sh"
}

tp_case queue-green
printf '{"workflow_runs":[%s]}\n' "$(tp_run 11 "$tp_queue" merge_group success)" >"$tpd/runs.json"
tp_jobs 11 success
tp_guard
check "tree proof (github.com): a green merge_group run of the same tree proves the push" 0 "run 11 (head $tp_queue, merge_group) has a green full tier" "verdict: proven (proof: run 11)"
expect "tree proof (github.com): the proven verdict and its run reach the step outputs" grep -qx 'proof=11' "$tpd/out"
expect "tree proof (github.com): only merge_group runs are asked for" grep -q 'ci.yml/runs?event=merge_group&status=success' "$tpd/log"

tp_case other-tree
printf '{"workflow_runs":[%s]}\n' "$(tp_run 12 "$tp_other" merge_group success)" >"$tpd/runs.json"
tp_jobs 12 success
tp_guard
check "tree proof (github.com): a green merge_group run of another tree is no proof" 0 "no green full-tier run" "verdict: run"
expect "tree proof (github.com): another tree's run has no proof output" grep -qx 'verdict=run' "$tpd/out"

tp_case queue-failed
printf '{"workflow_runs":[%s]}\n' "$(tp_run 13 "$tp_queue" merge_group failure)" >"$tpd/runs.json"
tp_jobs 13 success
tp_guard
check "tree proof (github.com): a failed merge_group run of the same tree is no proof" 0 "no green full-tier run" "verdict: run"

tp_case integration-red
printf '{"workflow_runs":[%s]}\n' "$(tp_run 14 "$tp_queue" merge_group success)" >"$tpd/runs.json"
tp_jobs 14 failure
tp_guard
check "tree proof (github.com): a merge_group run whose Integration failed is no proof" 0 "no green full-tier run" "verdict: run"

tp_case push-run
printf '{"workflow_runs":[%s,%s]}\n' "$(tp_run 15 "$tp_queue" push success)" "$(tp_run 16 "$tp_queue" pull_request success)" >"$tpd/runs.json"
tp_jobs 15 success
tp_jobs 16 success
tp_guard
check "tree proof (github.com): a push or pull_request run of the same tree is no proof" 0 "no green full-tier run" "verdict: run"

tp_case queue-finishing
printf '{"workflow_runs":[]}\n' >"$tpd/runs.0.json"
printf '{"workflow_runs":[%s]}\n' "$(tp_run 17 "$tp_main" merge_group success)" >"$tpd/runs.json"
printf '{"workflow_runs":[{"id":17,"head_sha":"%s","event":"merge_group","status":"in_progress","conclusion":null}]}\n' "$tp_main" >"$tpd/pending.json"
tp_jobs 17 success
tp_guard
check "tree proof (github.com): the push waits for its own merge_group run to complete" 0 "has not completed: reading again in 0s (1/10)" "verdict: proven (proof: run 17)"

tp_case queue-stuck
printf '{"workflow_runs":[]}\n' >"$tpd/runs.json"
printf '{"workflow_runs":[{"id":18,"head_sha":"%s","event":"merge_group","status":"in_progress","conclusion":null}]}\n' "$tp_main" >"$tpd/pending.json"
tp_guard
check "tree proof (github.com): the wait for a queue run stops after 10 reads and the full tier runs" 0 "(10/10)" "verdict: run"

tp_case api-down
rm -f "$tpd/commit-$tp_main.json"
tp_guard
check "tree proof (github.com): an unreadable proof leaves the full tier" 0 "the tree proof could not be read" "verdict: run"

# --- a stub curl for deps-check and fetch-tools ----------------------------

stub="$TMP_ROOT/stub"
mkdir -p "$stub"
# shellcheck disable=SC2016 # the stub's own variables expand when it runs
cat >"$stub/curl" <<'EOF'
#!/usr/bin/env bash
# Answers from $STUB_DIR as real curl does: the last argument is the URL; -o <file> writes the body, -D <file>
# the status line, --write-out/-w prints the status for %{http_code}. A URL with no answer is a 404: with -f
# (or -sSf...) it exits 22, as curl does; without -f it is a 404 reply, exit 0, which the caller reads.
out= url= hdr= wo= fail=
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out=$2; shift 2 ;;
	-D) hdr=$2; shift 2 ;;
	-w | --write-out) wo=$2; shift 2 ;;
	-H) shift 2 ;;
	--config) if [ "$2" = - ]; then cat >"$STUB_DIR/.config"; fi; shift 2 ;;
	--*) shift ;;
	-*f*) fail=1; shift ;;
	-*) shift ;;
	*) url=$1; shift ;;
	esac
done
key=$(printf '%s' "$url" | tr -c 'A-Za-z0-9.\n' '_')
code=200
[ -f "$STUB_DIR/$key" ] || code=404
if [ "$code" = 404 ] && [ -n "$fail" ]; then
	echo "stub curl: no answer for $url" >&2
	exit 22
fi
[ -z "$hdr" ] || printf 'HTTP/1.1 %s\r\n\r\n' "$code" >"$hdr"
src="$STUB_DIR/$key"
if [ "$code" = 404 ]; then src="$STUB_DIR/.notfound" && printf '{"message":"Not Found"}' >"$src"; fi
if [ -n "$out" ]; then cp "$src" "$out"; else cat "$src"; fi
[ -z "$wo" ] || printf '%s' "${wo//%\{http_code\}/$code}"
EOF
chmod +x "$stub/curl"
export STUB_DIR="$TMP_ROOT/answers"
mkdir -p "$STUB_DIR"
answer() { printf '%s' "$2" >"$STUB_DIR/$(printf '%s' "$1" | tr -c 'A-Za-z0-9.\n' '_')"; }

# --- scripts/deps-check.sh -------------------------------------------------

old=$(date -u -d '30 days ago' +%Y-%m-%dT%H:%M:%SZ)
new=$(date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%SZ)
pins="$TMP_ROOT/pins.sh"
cat >"$pins" <<'EOF'
ALPINE_VERSION=3.24.4
AAA_VERSION=1.0.0
AAA_REPO=example/aaa
AAA_HOLD=
BBB_VERSION=2.0.0
BBB_REPO=example/bbb
BBB_HOLD=
PINNED_TOOLS=AAA,BBB
EOF
answer "https://registry.hub.docker.com/v2/repositories/library/alpine/tags?page_size=100" \
	"{\"results\":[{\"name\":\"3.24.4\",\"tag_last_pushed\":\"$old\"},{\"name\":\"3.24\",\"tag_last_pushed\":\"$old\"},{\"name\":\"3.9.9\",\"tag_last_pushed\":\"$old\"}]}"
answer https://api.github.com/repos/example/aaa/releases/latest "{\"tag_name\":\"v1.0.0\",\"published_at\":\"$old\"}"
answer https://api.github.com/repos/example/bbb/releases/latest "{\"tag_name\":\"v2.0.0\",\"published_at\":\"$old\"}"
run env PATH="$stub:$PATH" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: every pin at its latest release passes" 0 "OK     AAA 1.0.0" "OK     ALPINE 3.24.4"

answer https://api.github.com/repos/example/bbb/releases/latest "{\"tag_name\":\"v2.1.0\",\"published_at\":\"$new\"}"
run env PATH="$stub:$PATH" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: a release under 7 days old is reported, not failed" 0 "REPORT BBB 2.0.0, latest 2.1.0"

answer https://api.github.com/repos/example/bbb/releases/latest "{\"tag_name\":\"v2.1.0\",\"published_at\":\"$old\"}"
run env PATH="$stub:$PATH" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: a pin behind a release over 7 days old fails" 1 "FAIL   BBB 2.0.0 is behind 2.1.0"

printf "BBB_HOLD='waiting on a fix'\n" >>"$pins"
run env PATH="$stub:$PATH" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: a held pin with its reason is reported" 0 "HELD   BBB 2.0.0, latest 2.1.0: waiting on a fix"

rel="$TMP_ROOT/releases"
# --fetch also fetches the actions the workflows pin; this stub serves tools only, so it reads a workflow with none.
mkdir -p "$TMP_ROOT/nopin-wf"
printf 'jobs: {}\n' >"$TMP_ROOT/nopin-wf/w.yml"
run env PATH="$stub:$PATH" GITHUB_TOKEN=stub-token DEPS_WORKFLOWS="$TMP_ROOT/nopin-wf" "$ROOT/scripts/deps-check.sh" --fetch "$rel" "$pins"
check "deps-check: --fetch writes each tool's release" 0 "FETCH  AAA v1.0.0" "FETCH  BBB v2.1.0"
if [ "$(cat "$rel/BBB")" = "v2.1.0 $old" ] && grep -qx 'header = "Authorization: Bearer stub-token"' "$STUB_DIR/.config" &&
	[[ "$OUT" != *stub-token* ]]; then
	pass "deps-check: --fetch sends the token on curl's stdin, never prints it, and stores tag and date"
else
	fail "deps-check: --fetch sends the token on curl's stdin, never prints it, and stores tag and date" "$OUT"
fi
printf 'v1.1.0 %s\n' "$old" >"$rel/AAA"
run env PATH="$stub:$PATH" DEPS_RELEASES_DIR="$rel" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: DEPS_RELEASES_DIR is read instead of the API" 1 "FAIL   AAA 1.0.0 is behind 1.1.0"
printf 'v1.1.0;id %s\n' "$old" >"$rel/AAA"
run env PATH="$stub:$PATH" DEPS_RELEASES_DIR="$rel" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: a release file that is not a version tag fails" 1 "AAA: $rel/AAA holds no release tag and date"
rm "$rel/AAA"
run env PATH="$stub:$PATH" DEPS_RELEASES_DIR="$rel" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: a missing release file fails" 1 "AAA: $rel/AAA holds no release tag and date"

rm "$STUB_DIR/$(printf '%s' https://api.github.com/repos/example/aaa/releases/latest | tr -c 'A-Za-z0-9.\n' '_')"
run env PATH="$stub:$PATH" "$ROOT/scripts/deps-check.sh" "$pins"
check "deps-check: an unreadable release fails, never passes" 1 "AAA: the latest release of example/aaa cannot be read"

run env PATH="$stub:$PATH" "$ROOT/scripts/deps-check.sh" "$ROOT/scripts/tool-pins.sh"
check "deps-check: the real pin file names a repository for every tool" 1 "cannot be read"
if [[ "$OUT" == *"has no"* ]]; then fail "deps-check: the real pin file is complete" "$OUT"; else pass "deps-check: the real pin file is complete"; fi

# --- scripts/fetch-tools.sh ------------------------------------------------

src="$TMP_ROOT/fetch-src"
mkdir -p "$src/shellcheck-v9.9.9"
for b in shellcheck-v9.9.9/shellcheck trivy; do printf '#!/bin/sh\n' >"$src/$b"; done
fpins="$TMP_ROOT/fetch-pins.sh"
: >"$fpins"
printf 'SHELLCHECK_VERSION=9.9.9\n' >>"$fpins"
name=SHELLCHECK path=shellcheck-v9.9.9/shellcheck
tar -C "$src" -czf "$TMP_ROOT/$name.tgz" "$path"
url="https://downloads.example/$name.tgz"
cp "$TMP_ROOT/$name.tgz" "$STUB_DIR/$(printf '%s' "$url" | tr -c 'A-Za-z0-9.\n' '_')"
sum=$(sha256sum "$TMP_ROOT/$name.tgz")
printf '%s_URL=%s\n%s_SHA256=%s\n' "$name" "$url" "$name" "${sum%% *}" >>"$fpins"
run env PATH="$stub:$PATH" sh "$ROOT/scripts/fetch-tools.sh" "$fpins" "$TMP_ROOT/bin"
check "fetch-tools: every pinned archive is checked and installed" 0
expect "fetch-tools: shellcheck installed" [ -x "$TMP_ROOT/bin/shellcheck" ]
# trivy is built from source (go-tools-build.sh): no release archive is fetched.
expect "fetch-tools: no trivy release binary" [ ! -e "$TMP_ROOT/bin/trivy" ]

# A tool without its URL or its SHA-256 is refused before anything is installed.
fpins_text=$(<"$fpins")
for v in SHELLCHECK_URL SHELLCHECK_SHA256; do
	printf '%s\n' "${fpins_text/"$v="/"X_$v="}" >"$TMP_ROOT/fetch-pins.$v"
	run env -u "$v" PATH="$stub:$PATH" sh "$ROOT/scripts/fetch-tools.sh" "$TMP_ROOT/fetch-pins.$v" "$TMP_ROOT/bin.$v"
	check "fetch-tools: a pin file without $v fails naming the pin" 1 \
		"SHELLCHECK_URL or SHELLCHECK_SHA256 missing from $TMP_ROOT/fetch-pins.$v"
	expect "fetch-tools: a pin file without $v installs nothing" [ ! -e "$TMP_ROOT/bin.$v/shellcheck" ]
done

printf 'SHELLCHECK_SHA256=%064d\n' 0 >>"$fpins"
run env PATH="$stub:$PATH" sh "$ROOT/scripts/fetch-tools.sh" "$fpins" "$TMP_ROOT/bin2"
check "fetch-tools: a digest mismatch fails naming the tool" 1 "SHELLCHECK: SHA-256 mismatch"
expect "fetch-tools: a digest mismatch installs nothing" [ ! -e "$TMP_ROOT/bin2/shellcheck" ]

# --- scripts/image-tag.sh --------------------------------------------------

run "$ROOT/scripts/image-tag.sh" toolchain trusted-imx95
check "image-tag: the toolchain tag is named by content" 0 "trusted-imx95-toolchain:"
first=$OUT
run "$ROOT/scripts/image-tag.sh" toolchain trusted-imx95
expect "image-tag: the toolchain tag is stable" [ "$OUT" = "$first" ]

# Every input the toolchain Dockerfile COPYs moves the tag, the ele-src stage's
# included (a changed ELE pin must not reuse an image holding the old source).
tc="$TMP_ROOT/tctag"
mkdir -p "$tc/scripts/ahab" "$tc/build/docker/devcontainer" "$tc/secure-key-handling" "$tc/secure-world"
for f in build/docker/devcontainer/Dockerfile scripts/tool-pins.sh scripts/fetch-tools.sh scripts/go-tools-build.sh \
	scripts/ahab/spsdk-venv.sh scripts/ahab/requirements.txt scripts/ahab/build-requirements.txt \
	scripts/ele-lib-build.sh secure-key-handling/ele-lib.lock secure-world/bsp.lock scripts/image-tag.sh; do
	cp "$ROOT/$f" "$tc/$f"
done
run "$tc/scripts/image-tag.sh" toolchain trusted-imx95
tc_base=$OUT
for f in scripts/ele-lib-build.sh secure-key-handling/ele-lib.lock secure-world/bsp.lock; do
	printf '\n# changed\n' >>"$tc/$f"
	run "$tc/scripts/image-tag.sh" toolchain trusted-imx95
	expect "image-tag: a change to $f changes the toolchain tag" [ "$OUT" != "$tc_base" ]
	cp "$ROOT/$f" "$tc/$f"
done

repo="$TMP_ROOT/tags"
fixture_repo "$repo"
git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm fixture
run "$repo/scripts/image-tag.sh" integration trusted-imx95
check "image-tag: the integration tag is named by content" 0 "trusted-imx95-ci-it:"
clean=$OUT
run env APK_INDEX_SUM=abc "$repo/scripts/image-tag.sh" integration trusted-imx95
expect "image-tag: APK_INDEX_SUM changes the integration tag" [ "$OUT" != "$clean" ]
printf 'new\n' >"$repo/untracked.txt"
run "$repo/scripts/image-tag.sh" integration trusted-imx95
expect "image-tag: an untracked file changes the integration tag" [ "$OUT" != "$clean" ]
run "$ROOT/scripts/image-tag.sh" other trusted-imx95
check "image-tag: an unknown family is refused" 2 "unknown family"

# --- scripts/check-script-tests.sh -----------------------------------------

# A mini repository: one script a test runs, one its test names only in a
# comment. (This repository's own count is make coverage; running it here
# would run this suite inside itself.)
mini="$TMP_ROOT/mini"
mkdir -p "$mini/scripts" "$mini/test"
cp "$ROOT/scripts/check-script-tests.sh" "$mini/scripts/"
printf '#!/usr/bin/env bash\ntrue\n' >"$mini/scripts/mini-run.sh"
printf '#!/usr/bin/env bash\ntrue\n' >"$mini/scripts/mini-comment.sh"
printf '#!/bin/sh\ntrue\n' >"$mini/scripts/mini-sh.sh"
printf 'print("ok")\n' >"$mini/scripts/mini-py.py"
chmod +x "$mini/scripts/"*
cat >"$mini/test/mini_test.sh" <<'EOF'
#!/usr/bin/env bash
# Mentions scripts/mini-comment.sh and runs nothing of it.
root="$(dirname "${BASH_SOURCE[0]}")/.."
"$root/scripts/mini-run.sh"
sh "$root/scripts/mini-sh.sh"
python3 "$root/scripts/mini-py.py" >/dev/null
bash -n "$root/scripts/mini-comment.sh"
echo "scripts/mini-comment.sh"
EOF
run "$mini/scripts/check-script-tests.sh" 100
check "check-script-tests: a script named only in a comment, a string or bash -n is untested" 1 \
	"scripts/mini-comment.sh: no test" "3 of 5 scripts tested"
for s in mini-run.sh mini-sh.sh mini-py.py; do
	if [[ "$OUT" == *"scripts/$s: no test"* ]]; then fail "check-script-tests: $s, executed, is tested" "$OUT"; else pass "check-script-tests: $s, executed, is tested"; fi
done

# shellcheck disable=SC2016 # a literal line of the mini test
printf '"$(dirname "${BASH_SOURCE[0]}")/../scripts/mini-comment.sh"\n' >>"$mini/test/mini_test.sh"
run "$mini/scripts/check-script-tests.sh" 80
check "check-script-tests: a script once executed counts" 0 "4 of 5 scripts tested (80%"

printf 'exit 1\n' >>"$mini/test/mini_test.sh"
run "$mini/scripts/check-script-tests.sh" 100
check "check-script-tests: a failing test fails the count" 1 "test/mini_test.sh failed"

# --- make coverage runs the suite once; make docs-check ----------------------
# A second mini repository with this Makefile and the scripts its coverage
# and docs-check targets run. Its one test counts its runs.
mk2="$TMP_ROOT/mk2"
mkdir -p "$mk2/scripts" "$mk2/test" "$mk2/docs"
for s in tool-pins.sh check-script-tests.sh check-tracked-cst.sh docs-check.py check-doc-links.py doc-hygiene-check.py references-check.py; do
	cp "$ROOT/scripts/$s" "$mk2/scripts/"
done
cp "$ROOT/Makefile" "$mk2/"
cat >"$mk2/test/count_test.sh" <<'EOF'
#!/usr/bin/env bash
echo run >>"$COUNT_FILE"
echo "ok   counted"
[ -z "${COUNT_FAIL:-}" ]
EOF
printf '# Readme\n\nSee [the roadmap](ROADMAP.md#roadmap) and [a doc](docs/a.md).\n' >"$mk2/README.md"
printf '# Roadmap\n\nRM00284 §3.2.6.3; an example host at 192.0.2.10.\n' >"$mk2/ROADMAP.md"
printf '# A\n\n## Part one\n\nBack to [the readme](../README.md) and [part one](#part-one).\n' >"$mk2/docs/a.md"
# docs-check runs references-check first: the ROADMAP's RM00284 needs an index row.
mkdir -p "$mk2/docs/references"
printf '# References\n\n| Document |\n|---|\n| NXP RM00284, Rev. 4.5 |\n' >"$mk2/docs/references/README.md"
git -C "$mk2" init -q && git -C "$mk2" add -A
export COUNT_FILE="$TMP_ROOT/count"
: >"$COUNT_FILE"
run make --no-print-directory -C "$mk2" coverage COVERAGE_THRESHOLD=0
check "make coverage: passes with its tests" 0 "--- test/count_test.sh" "ok   counted" "check-script-tests:"
expect "make coverage: runs the suite once" test "$(grep -c . "$COUNT_FILE")" = 1
: >"$COUNT_FILE"
COUNT_FAIL=1 run make --no-print-directory -C "$mk2" coverage COVERAGE_THRESHOLD=0
check "make coverage: a failing test fails it" nonzero "FAIL test/count_test.sh"
expect "make coverage: a failing suite also runs once" test "$(grep -c . "$COUNT_FILE")" = 1

run make --no-print-directory -C "$mk2" docs-check
check "make docs-check: links, anchors, a § section and an RFC 5737 address pass" 0 "references-check: PASS" "docs-check: OK (4 Markdown files"
printf 'A [broken link](docs/none.md).\n' >>"$mk2/README.md"
run make --no-print-directory -C "$mk2" docs-check
check "make docs-check: a broken relative link fails it" nonzero "README.md:4: link target does not exist"
printf '# Readme\n\nSee [the roadmap](ROADMAP.md#nowhere).\n' >"$mk2/README.md"
run python3 "$ROOT/scripts/docs-check.py" "$mk2"
check "docs-check: an anchor the target lacks fails" 1 "README.md:3: anchor not found in the link target"
# Reference-style links: a definition's target and anchor are checked like an
# inline link's, and a reference with no definition fails. A good reference,
# a footnote and `a[i][j]` in inline code pass.
{
	printf '# Readme\n\nSee [good][ok], [missing][gone], [anchor][bad-anchor], [undefined][nodef] and [ok][].\n'
	printf 'Code %sa[i][j]%s and a note[^1].\n\n' '`' '`'
	printf '[ok]: ROADMAP.md#roadmap\n[gone]: docs/none.md\n[Bad-Anchor]: ROADMAP.md#nowhere "a title"\n[^1]: a footnote, not a link\n'
} >"$mk2/README.md"
run python3 "$ROOT/scripts/docs-check.py" "$mk2"
check "docs-check: a broken reference-style link, a broken reference anchor and an undefined reference fail" 1 \
	"README.md:3: reference link has no definition" "README.md:7: link target does not exist" \
	"README.md:8: anchor not found in the link target"
for n in 4 6 9; do
	if [[ "$OUT" == *"README.md:$n:"* ]]; then fail "docs-check: line $n (inline code, a good reference, a footnote) passes" "$OUT"; else pass "docs-check: line $n (inline code, a good reference, a footnote) passes"; fi
done
git -C "$mk2" add README.md
run python3 "$ROOT/scripts/check-doc-links.py" "$mk2"
check "check-doc-links: the same reference-style links fail lint-docs" 1 \
	"README.md:3: reference link has no definition" "README.md:7: link target does not exist" \
	"README.md:8: anchor not found in the link target"
# An inline-code link example renders as code, not a link, and passes; a
# broken inline link beside it still fails.
{
	printf '# Readme\n\nCode %s[label](missing.md)%s and %s[x](none.md#a)%s.\n' '`' '`' '``' '``'
	printf 'A [broken link](docs/none.md).\n'
} >"$mk2/README.md"
for chk in docs-check check-doc-links; do
	run python3 "$ROOT/scripts/$chk.py" "$mk2"
	check "$chk: a broken inline link beside inline-code link examples fails" 1 "README.md:4: link target does not exist"
	if [[ "$OUT" == *"README.md:3:"* ]]; then fail "$chk: an inline-code link example passes" "$OUT"; else pass "$chk: an inline-code link example passes"; fi
done
printf '# Readme\n' >"$mk2/README.md"
mkdir -p "$mk2/docs/sub"
{
	printf 'Clone http://gitbox:3000/x and see build1.corp.\n'
	# Built here, so this file holds no address or home path itself.
	printf '%s\nssh admin@%s\ncd /%s/dev/tree\n%s\n' '~~~' "10.20.$((15 * 2)).40" "ho""me" '~~~'
	printf 'Not an address: v1.35.2.1 or 1.2.3.4.5; an address: 300.1.1.1 is not one.\n'
	printf 'The local registry at https://localhost:5000 is fine.\n'
} >"$mk2/docs/sub/b.md"
run python3 "$ROOT/scripts/docs-check.py" "$mk2"
check "docs-check: an internal host, an IP and a /home path fail, fenced or not, in a nested docs/ file" 1 \
	"docs/sub/b.md:1: a URL names an internal (single-label) host" "docs/sub/b.md:1: an internal host name" \
	"docs/sub/b.md:3: an IP address" "docs/sub/b.md:4: a /home path"
for n in 5 6 7; do
	if [[ "$OUT" == *"docs/sub/b.md:$n:"* ]]; then fail "docs-check: line $n of b.md (a version, a fence, localhost) passes" "$OUT"; else pass "docs-check: line $n of b.md (a version, a fence, localhost) passes"; fi
done
if [[ "$OUT" == *admin@* || "$OUT" == *"10.20."* || "$OUT" == *gitbox* || "$OUT" == *dev/tree* ]]; then
	fail "docs-check: a finding prints the rule, not the matched text" "$OUT"
else
	pass "docs-check: a finding prints the rule, not the matched text"
fi
# --files: the host, IP and path rules on the files named, and no link rule.
b="$mk2/docs/sub/b.md"
clean="$mk2/clean.txt"
printf 'A [broken link](none.md) and 192.0.2.10.\n' >"$clean"
run python3 "$ROOT/scripts/docs-check.py" --files "$clean"
check "docs-check --files: a file that breaks no host, IP or path rule passes" 0
expect "docs-check --files: a pass prints nothing" test -z "$OUT"
run python3 "$ROOT/scripts/docs-check.py" --files "$clean" "$b"
check "docs-check --files: each finding has its file, line and rule" 1 \
	"$b:1: a URL names an internal (single-label) host" "$b:1: an internal host name" \
	"$b:3: an IP address" "$b:4: a /home path"
expect "docs-check --files: the four findings and no other" test "$(grep -c '' <<<"$OUT")" = 4
run python3 "$ROOT/scripts/docs-check.py" --files
check "docs-check --files: no file is a usage error" 2 "usage:"
run python3 "$ROOT/scripts/docs-check.py" --files "$mk2/none.md" "$b"
check "docs-check --files: a missing file exits 2, and the next file is still read" 2 "$mk2/none.md: cannot read" "$b:4: a /home path"
printf '\377\n' >"$clean"
run python3 "$ROOT/scripts/docs-check.py" --files "$b" "$clean"
check "docs-check --files: a file that is not UTF-8 exits 2" 2 "$clean: cannot read: not UTF-8"
rm "$clean"
rm -rf "$mk2/docs/sub"
# The agent guides are checked where the tree has them; the runs above have none.
{
	printf '# Guide\n\nSee [gone](docs/none.md) at %s.\n' "10.20.$((15 * 2)).40"
	printf 'Accepted, %s 12.\n\nAccepted by %s\n%s 12.\n' "owner ""decision" "owner" "decision"
} >"$mk2/AGENTS.md"
cp "$mk2/AGENTS.md" "$mk2/CLAUDE.md"
run python3 "$ROOT/scripts/docs-check.py" "$mk2"
check "docs-check: a broken link and an IP in an agent guide fail" 1 \
	"AGENTS.md:3: link target does not exist" "AGENTS.md:3: an IP address" \
	"CLAUDE.md:3: link target does not exist" "CLAUDE.md:3: an IP address"
run python3 "$ROOT/scripts/doc-hygiene-check.py" "$mk2"
check "doc-hygiene-check: a process phrase in an agent guide fails, on one line or split over two" 1 \
	"AGENTS.md:4: process wording: owner decision number" "AGENTS.md:6: process wording: owner decision number" \
	"CLAUDE.md:4: process wording: owner decision number" "doc-hygiene-check: FAIL, 6 finding(s)"
rm "$mk2/AGENTS.md" "$mk2/CLAUDE.md"
run python3 "$ROOT/scripts/doc-hygiene-check.py" "$mk2"
check "doc-hygiene-check: a tree without the agent guides passes" 0 "doc-hygiene-check: OK"
rm "$mk2/ROADMAP.md"
run python3 "$ROOT/scripts/docs-check.py" "$mk2"
check "docs-check: a missing ROADMAP.md fails" 1 "ROADMAP.md: missing"
run python3 "$ROOT/scripts/docs-check.py" "$ROOT"
check "docs-check: this repository's docs/, ROADMAP.md, README.md and agent guides pass" 0 "docs-check: OK"
expect "make lint runs docs-check (so ci.yml's make lint enforces it)" \
	grep -qE '^lint:.* docs-check( |$)' "$ROOT/Makefile"

# --- ci.yml: marking a draft ready starts the Gate (handbook v1.35.3)
run python3 - "$ROOT/.github/workflows/ci.yml" <<'EOF'
import re, sys
lines = open(sys.argv[1]).read().split("\n")
on = lines.index("on:")
pr = next(n for n in range(on, len(lines)) if lines[n] == "  pull_request:")
for l in lines[pr + 1:]:
    if l.strip() and not l.startswith("    "):
        sys.exit("pull_request has no types")
    m = re.match(r"^    types: \[(.*)\]\s*(#.*)?$", l)
    if m:
        print("types:", " ".join(t.strip() for t in m.group(1).split(",")))
        break
EOF
check "ci.yml: the pull_request types include ready_for_review beside the others" 0 \
	"types: opened synchronize reopened ready_for_review"

# --- ci.yml: every event runs the tree secret scan ---------------------------
#
# The CST guard and the tree and history secret scans run in the history-scan
# job's `make security` step. This evaluates its `if:` conditions (and its
# job's) for the run and proven verdicts and for a docs-only change, so a
# condition that leaves an event without one of them fails here.
sel="$TMP_ROOT/scan-selection.py"
cat >"$sel" <<'EOF'
import json, re, sys
lines = open(sys.argv[1]).read().splitlines()

def cond(found, what):
    if found is None:
        sys.exit("scan-selection: no single-line if: for " + what)
    return found

def step_if(name):
    for i, l in enumerate(lines):
        if l.strip() == "- name: " + name:
            for m in lines[i + 1:i + 4]:
                if m.strip().startswith("if: ${{"):
                    return m.split("if:", 1)[1].strip()
    return cond(None, "step " + name)

def job_if(job):
    for i, l in enumerate(lines):
        if l == "  %s:" % job:
            for m in lines[i + 1:]:
                if re.match(r"  \S", m):
                    break
                if m.startswith("    if: ${{"):
                    return m.split("if:", 1)[1].strip()
    return cond(None, "job " + job)

def contains(hay, needle):
    if isinstance(hay, list):
        return any(str(h).lower() == str(needle).lower() for h in hay)
    return str(needle).lower() in str(hay).lower()

def ev(expr, ctx):
    # A trailing YAML comment follows the closing braces: drop it.
    expr = expr.strip()
    if expr.startswith("${{") and "}}" in expr:
        expr = expr[:expr.rindex("}}") + 2]
    e = expr[3:-2] if expr.startswith("${{") and expr.endswith("}}") else sys.exit("scan-selection: not an expression: " + expr)
    e = e.replace("!cancelled()", "True").replace("!=", " NE ").replace("!", " not ").replace(" NE ", " != ")
    e = e.replace("&&", " and ").replace("||", " or ")
    e = re.sub(r"\b(?:env|needs|github)\.[A-Za-z_.]+", lambda m: repr(ctx.get(m.group(0), "")), e)
    return bool(eval(e, {"__builtins__": {}}, {"contains": contains, "fromJSON": json.loads}))

def job_step(job, name):
    head = "  %s:" % job
    start = lines.index(head) if head in lines else cond(None, "job " + job)
    for i in range(start + 1, len(lines)):
        if re.match(r"  \S", lines[i]):
            break
        if lines[i].strip() == "- name: " + name:
            ifs, run = [], ""
            for m in lines[i + 1:i + 4]:
                s = m.strip()
                if s.startswith("- "):
                    break
                if s.startswith("if: ${{"):
                    ifs.append(s.split("if:", 1)[1].strip())
                if s.startswith("run:"):
                    run = s
            return ifs, run
    return cond(None, "step %s in job %s" % (name, job))

# LOCAL (2026-12-10, #178): the lint job's `make gosec` step left; the
# history-scan job's `make security` step runs the CST guard, the tree secret
# scan and the history scan on every event the step ran on, and on `proven`.
job = job_if("history-scan")
ifs, run = job_step("history-scan", "make security")
targets = run.rsplit(" make ", 1)[1].strip("\"'").split() if " make " in run else []
has = lambda *t: any(x in targets for x in ("security",) + t)
checks = (("the CST guard", has("check-tracked-cst")),
          ("the tree secret scan", has("secret-scan-tree")),
          ("the history secret scan", has("secret-scan-history")))
bad = 0
for verdict in ("run", "proven"):
    for docs in ("true", "false"):
        # v1.85.0: history-scan waits for the toolchain job, which skips on a
        # registry hit (the status terms in its if:).
        ctx = {"env.TOOLCHAIN_IMAGE": "toolchain", "needs.preflight.outputs.verdict": verdict,
               "needs.preflight.result": "success", "needs.toolchain.result": "skipped",
               "needs.preflight.outputs.docs_only": docs, "needs.preflight.outputs.mq_skip": ""}
        ran = ev(job, ctx) and all(ev(c, ctx) for c in ifs)
        for what, ok in checks:
            if ran and ok:
                print("scan-selection: ok   verdict=%s, docs_only=%s: %s runs" % (verdict, docs, what))
            else:
                print("scan-selection: FAIL verdict=%s, docs_only=%s: no %s" % (verdict, docs, what))
                bad = 1
sys.exit(bad)
EOF
run python3 "$sel" "$ROOT/.github/workflows/ci.yml"
check "ci.yml: the CST guard and both secret scans run on run and proven, a docs-only PR included" 0 \
	"verdict=run, docs_only=true: the CST guard runs" "verdict=run, docs_only=true: the tree secret scan runs" \
	"verdict=proven, docs_only=true: the CST guard runs" "verdict=proven, docs_only=false: the history secret scan runs"
# A history-scan condition that skips a docs-only PR fails the selection.
hif="(needs.preflight.outputs.verdict == 'run' || needs.preflight.outputs.verdict == 'proven') && "
yml=$(<"$ROOT/.github/workflows/ci.yml")
printf '%s\n' "${yml//"$hif"/"$hif needs.preflight.outputs.docs_only != 'true' && "}" >"$TMP_ROOT/ci-old.yml"
run python3 "$sel" "$TMP_ROOT/ci-old.yml"
check "ci.yml: a history-scan condition that skips docs-only PRs fails the selection" 1 \
	"FAIL verdict=run, docs_only=true: no the CST guard"
# A step that drops the CST guard fails the selection.
hrun="\"\$TOOLCHAIN_IMAGE\" make security"
hnocst="\"\$TOOLCHAIN_IMAGE\" make secret-scan-tree secret-scan-history"
printf '%s\n' "${yml//"$hrun"/"$hnocst"}" >"$TMP_ROOT/ci-nocst.yml"
run python3 "$sel" "$TMP_ROOT/ci-nocst.yml"
check "ci.yml: a history-scan step without the CST guard fails the selection" 1 \
	"FAIL verdict=run, docs_only=false: no the CST guard"

# --- make docker-run: CST_PATH outside the checkout ---------------------------
#
# A stub docker records each invocation; `image inspect` succeeds, so no
# image is built. The run must mount a set CST_PATH read-only and name it
# inside the container, and must not forward an unset one.
dstub="$TMP_ROOT/dstub"
mkdir -p "$dstub"
cat >"$dstub/docker" <<'EOF'
#!/usr/bin/env bash
[ "$1" = run ] && printf '%s\n' "$@" >"$DOCKER_LOG"
exit 0
EOF
chmod +x "$dstub/docker"
export DOCKER_LOG="$TMP_ROOT/docker.log"
cst_host="$TMP_ROOT/host extract/cst-3.1.0"
mkdir -p "$cst_host/release/docs"
: >"$cst_host/release/docs/CST_UG.pdf"
run env PATH="$dstub:$PATH" CST_PATH="$cst_host" make -s -C "$ROOT" docker-run CMD='make cst-check'
check "docker-run: runs with CST_PATH set" 0
expect "docker-run: a set CST_PATH is bind-mounted read-only at /cst" grep -qxF -- "$cst_host:/cst:ro" "$DOCKER_LOG"
expect "docker-run: CST_PATH names the mount inside the container" grep -qxF -- "CST_PATH=/cst" "$DOCKER_LOG"
expect "docker-run: the command runs in the image" grep -qxF -- "make cst-check" "$DOCKER_LOG"
: >"$DOCKER_LOG"
run env -u CST_PATH PATH="$dstub:$PATH" make -s -C "$ROOT" docker-run CMD='make cst-check'
check "docker-run: runs with CST_PATH unset" 0
log=$(<"$DOCKER_LOG")
if [[ "$log" == *CST_PATH* || "$log" == *"/cst:ro"* ]]; then fail "docker-run: an unset CST_PATH is neither forwarded nor mounted" "$log"; else pass "docker-run: an unset CST_PATH is neither forwarded nor mounted"; fi
run env PATH="$dstub:$PATH" CST_PATH="$TMP_ROOT/absent" make -s -C "$ROOT" docker-run CMD='make cst-check'
check "docker-run: a CST_PATH that is not a directory is refused" nonzero "is not a directory"
# Inside the container cst-check compares /cst with /src and would pass, so
# docker-run refuses an in-checkout CST_PATH, canonically, before the remap.
# An existing directory of the checkout stands in; nothing is written there.
: >"$DOCKER_LOG"
run env PATH="$dstub:$PATH" CST_PATH="$ROOT/scripts" make -s -C "$ROOT" docker-run CMD='make cst-check'
check "docker-run: a CST_PATH inside the checkout is refused" nonzero "is inside this checkout"
expect "docker-run: an in-checkout CST_PATH never reaches docker" test ! -s "$DOCKER_LOG"
ln -s "$ROOT/scripts" "$TMP_ROOT/cst-link"
run env PATH="$dstub:$PATH" CST_PATH="$TMP_ROOT/cst-link" make -s -C "$ROOT" docker-run CMD='make cst-check'
check "docker-run: a symlink to a directory of the checkout is refused" nonzero "is inside this checkout"
expect "docker-run: a symlinked in-checkout CST_PATH never reaches docker" test ! -s "$DOCKER_LOG"
run env PATH="$dstub:$PATH" CST_PATH="$ROOT" make -s -C "$ROOT" docker-run CMD='make cst-check'
check "docker-run: the checkout itself is refused as CST_PATH" nonzero "is inside this checkout"

# --- .dockerignore: the vendor paths .gitignore excludes ----------------------
#
# The integration Dockerfile copies the whole context, and scripts/image-tag.sh
# hashes only what git tracks, so every resources/ rule of .gitignore must also
# keep the path out of the Docker context.
missing=""
while IFS= read -r rule; do
	case "$rule" in resources/*) grep -qxF -- "$rule" "$ROOT/.dockerignore" || missing="$missing $rule" ;; esac
done <"$ROOT/.gitignore"
if [ -z "$missing" ]; then pass ".dockerignore: every resources/ rule of .gitignore is excluded from the Docker context"; else fail ".dockerignore: every resources/ rule of .gitignore is excluded from the Docker context" "missing:$missing"; fi
expect ".dockerignore: the build output /out/ is excluded from the Docker context" grep -qxF -- '/out/' "$ROOT/.dockerignore"
expect ".gitignore: the resources/ vendor rules the check above reads exist" grep -q '^resources/' "$ROOT/.gitignore"

# --- .dockerignore: the Docker context, by Docker's matching rules -------------
#
# No Docker here, so ctx.py applies .dockerignore the way Docker's pattern
# matcher does (each pattern filepath.Clean'd; `**` any number of components,
# `*` and `?` within one; a path is out when it or a parent directory
# matches, the last matching pattern deciding) and prints what stays in.
cat >"$TMP_ROOT/ctx.py" <<'EOF'
import os, re, sys
def rx(p):
    p = os.path.normpath(p)
    r, i = "^", 0
    while i < len(p):
        c = p[i]
        if c == "*" and p[i + 1:i + 2] == "*":
            i += 2
            while p[i:i + 1] == "/":
                i += 1
            r += ".*" if i >= len(p) else "(.*/)?"
            continue
        if c == "*":
            r += "[^/]*"
        elif c == "?":
            r += "[^/]"
        elif c == "[":
            j = p.index("]", i)
            r += p[i:j + 1]
            i = j + 1
            continue
        else:
            r += re.escape(c)
        i += 1
    return re.compile(r + "$")
rules = []
for line in open(sys.argv[1]):
    line = line.strip()
    if line and not line.startswith("#"):
        neg = line.startswith("!")
        rules.append((neg, rx(line[1:] if neg else line)))
def out(path):
    parts = path.split("/")
    for n in range(1, len(parts) + 1):
        sub, verdict = "/".join(parts[:n]), False
        for neg, r in rules:
            if r.match(sub):
                verdict = not neg
        if verdict:
            return True
    return False
for path in sys.stdin.read().split("\n"):
    if path and not out(path):
        print(path)
EOF
ctx_in() { python3 "$TMP_ROOT/ctx.py" "$1"; }
kept=$(printf '%s\n' \
	tools/cst-local/release/docs/CST_UG.pdf \
	a/b/cst-mine/linux64/bin/cst \
	cst-3.1.0/release/docs/CST_UG.pdf \
	dist/cst-3.1.0.tgz \
	resources/imx95-yocto-6.6.zip \
	resources/ucm-imx95:yocto-linux/image.wic \
	.tools/bin/gitleaks \
	scripts/cst-check.sh test/cst_guard_test.sh resources/README.md Makefile | ctx_in "$ROOT/.dockerignore")
want="scripts/cst-check.sh
test/cst_guard_test.sh
resources/README.md
Makefile"
if [ "$kept" = "$want" ]; then pass ".dockerignore: no cst-* extraction (tools/cst-local, a nested one), CST archive, vendor image or .tools reaches the Docker context"; else fail ".dockerignore: no cst-* extraction (tools/cst-local, a nested one), CST archive, vendor image or .tools reaches the Docker context" "kept: $(printf '%s' "$kept" | tr '\n' ' ')"; fi
tracked=$(git -C "$ROOT" ls-files)
if [ "$(printf '%s\n' "$tracked" | ctx_in "$ROOT/.dockerignore")" = "$tracked" ]; then pass ".dockerignore: every tracked file, scripts/cst-check.sh among them, stays in the Docker context"; else fail ".dockerignore: every tracked file, scripts/cst-check.sh among them, stays in the Docker context"; fi
printf '**/cst-*/\n' >"$TMP_ROOT/slash.dockerignore"
expect "ctx.py: Docker's cleaning makes **/cst-*/ drop scripts/cst-check.sh" test -z "$(echo scripts/cst-check.sh | ctx_in "$TMP_ROOT/slash.dockerignore")"

# --- forge credentials: never into a container, never in a PR job's env -------
#
# The runner injects GIT_CONFIG_COUNT/KEY_0/VALUE_0 (dependency-resolution.md
# §6). in-toolchain-image.sh, with a network, runs a pull request's scripts:
# a stub docker records what `docker create` is given.
#
# The devcontainer image's tar is BusyBox v1.37.0, which refuses GNU tar's long
# options (#19 CI run 43168703612). Every in-toolchain-image.sh run here puts
# this BusyBox-style tar first on PATH, so the gate catches a GNU-only flag on
# a host whose tar is GNU tar.
bbtar="$TMP_ROOT/bbtar"
mkdir -p "$bbtar"
real_tar=$(command -v tar)
cat >"$bbtar/tar" <<EOF
#!/bin/sh
for a in "\$@"; do
	case \$a in
	--owner*|--group*|--numeric-owner|--version) echo "tar: unrecognized option: \${a#--}" >&2; exit 1 ;;
	esac
done
exec "$real_tar" "\$@"
EOF
chmod +x "$bbtar/tar"
tstub="$TMP_ROOT/tcstub"
mkdir -p "$tstub" "$TMP_ROOT/tcsrc"
cat >"$tstub/docker" <<'EOF'
#!/usr/bin/env bash
case $1 in
create) printf '%s\n' "$@" >"$TC_LOG" ;;
cp) cat >"${TC_TAR:-/dev/null}" ;;
esac
exit 0
EOF
chmod +x "$tstub/docker"
export TC_TAR="$TMP_ROOT/tc.tar"
export TC_LOG="$TMP_ROOT/tc.log"
here=$PWD
cd "$TMP_ROOT/tcsrc" || exit 1
mkdir -p "$TMP_ROOT/tcsrc/sub"
echo x >"$TMP_ROOT/tcsrc/sub/file"
run env -u GITHUB_EVENT_NAME PATH="$bbtar:$tstub:$PATH" IN_IMAGE_NETWORK=bridge CI_CACHE=off IN_IMAGE_CPUS=1 IN_IMAGE_MEMORY=1g \
	GOPRIVATE=example.invalid GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=url.https://u:fake@example.invalid/.insteadOf GIT_CONFIG_VALUE_0=https://example.invalid/ \
	TRIVY_DB_REPOSITORY=mirror.example.invalid/trivy-db TRIVY_JAVA_DB_REPOSITORY=mirror.example.invalid/trivy-java-db TRIVY_INSECURE=true \
	GITHUB_TOKEN=fake EXAMPLE_TOKEN=fake "$ROOT/scripts/in-toolchain-image.sh" img:test true
cd "$here" || exit 1
check "in-toolchain-image: a bridge run with the forge credentials set succeeds" 0
expect "in-toolchain-image: a bridge run passes GOPRIVATE in" grep -qxF GOPRIVATE "$TC_LOG"
for v in TRIVY_DB_REPOSITORY TRIVY_JAVA_DB_REPOSITORY TRIVY_INSECURE; do
	expect "in-toolchain-image: a bridge run passes $v in (template v6)" grep -qxF "$v" "$TC_LOG"
done
if grep -qE 'GIT_CONFIG|TOKEN|fake' "$TC_LOG"; then fail "in-toolchain-image: no GIT_CONFIG_* or token variable reaches the container" "$(grep -E 'GIT_CONFIG|TOKEN|fake' "$TC_LOG")"; else pass "in-toolchain-image: no GIT_CONFIG_* or token variable reaches the container"; fi
expect "in-toolchain-image: with a BusyBox-style tar, every entry in the tree's stream is owned by uid:gid 10001 and names no user" \
	python3 -c '
import sys, tarfile
with tarfile.open(sys.argv[1]) as tf:
    m = tf.getmembers()
names = {t.name for t in m}
sys.exit(0 if "./sub/file" in names and all((t.uid, t.gid, t.uname, t.gname) == (10001, 10001, "", "") for t in m) else 1)
' "$TC_TAR"

# ci.yml, read as text: no loop copies a credential into an env file, a
# container's --env or GITHUB_ENV; no --env names one; the workflow env blanks
# the runner's GIT_CONFIG_*; and a *TOKEN secret is read only on an event that
# is not a pull request.
cat >"$TMP_ROOT/creds.py" <<'EOF'
import re, sys
lines = open(sys.argv[1]).read().split("\n")
cred = re.compile(r"GIT_CONFIG|TOKEN")
GHCR = "GHCR_TOKEN: ${{ github.server_url == 'https://github.com' && secrets.GITHUB_TOKEN || '' }}   # v1.77: packages: read"
bad = []
for n, l in enumerate(lines):
    m = re.search(r"for v in ([^;]*); do", l)
    if m and cred.search(m.group(1)) and re.search(r"gomodauth|--env|GITHUB_ENV|>>", "\n".join(lines[n + 1:n + 4])):
        bad.append("%d: a loop copies %s" % (n + 1, m.group(1)))
    if re.search(r"(--env|\s-e)\s+\"?\$?\{?\w*(GIT_CONFIG|TOKEN)", l):
        bad.append("%d: --env passes a credential" % (n + 1))
    m = re.match(r"\s+(GIT_CONFIG_\w+):\s*(\S*)", l)
    if m and m.group(2) not in ('""', '"0"'):
        bad.append("%d: %s is set to %s" % (n + 1, m.group(1), m.group(2)))
    if l.strip() == GHCR:
        # ci-template v1.77: the job's own GITHUB_TOKEN pulls the toolchain
        # image from ghcr.io, on a pull request too; only where the job grants
        # no write permission.
        start = max(i for i in range(n + 1) if re.match(r"  [a-z][\w-]*:\s*$", lines[i]))
        end = next((i for i in range(n, len(lines)) if re.match(r"  [a-z][\w-]*:\s*$", lines[i])), len(lines))
        job = lines[start:end]
        p = next((i for i, x in enumerate(job) if re.match(r"    permissions:\s*(#.*)?$", x)), None)
        perms = []
        for x in job[p + 1:] if p is not None else []:
            m = re.match(r"      \"?([a-z-]+)\"?:\s*(\w+)", x)
            if not m:
                break
            perms.append(m.group(2))
        if not perms or any(v != "read" for v in perms):
            bad.append("%d: GITHUB_TOKEN reaches a job with no read-only permissions block" % (n + 1))
        continue
    if re.search(r"secrets\.\w*TOKEN", l) and not re.search(r"github\.event_name == '(schedule|push)'", l):
        bad.append("%d: a *TOKEN secret reaches a pull_request run" % (n + 1))
top, inside = {}, False
for l in lines:
    if re.match(r"\S", l):
        inside = l.startswith("env:")
        continue
    m = re.match(r"  (GIT_CONFIG_\w+):\s*(\S*)", l) if inside else None
    if m:
        top[m.group(1)] = m.group(2)
want = {"GIT_CONFIG_COUNT": '"0"', "GIT_CONFIG_KEY_0": '""', "GIT_CONFIG_VALUE_0": '""'}
if top != want:
    bad.append("the workflow env does not blank the runner's GIT_CONFIG_*: %s" % top)
print("\n".join(bad) if bad else "OK")
sys.exit(1 if bad else 0)
EOF
run python3 "$TMP_ROOT/creds.py" "$ROOT/.github/workflows/ci.yml"
check "ci.yml: no job hands the forge credentials or a token to a pull request's code" 0 "OK"
# The template's form before this fix fails the same check.
sed -e 's/for v in GOPRIVATE; do/for v in GOPRIVATE GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0; do/' \
	"$ROOT/.github/workflows/ci.yml" >"$TMP_ROOT/creds-old.yml"
run python3 "$TMP_ROOT/creds.py" "$TMP_ROOT/creds-old.yml"
check "ci.yml: an env-file loop that copies GIT_CONFIG_* fails the check" 1 "a loop copies GOPRIVATE GIT_CONFIG_COUNT"

# --- A trusted run never uses a toolchain tag the shared daemon holds ---
# (Codex security P1: a pull request's job can tag any image with main's tag.)
# The stub docker keeps each local reference's image ID, and its RepoDigests,
# as files under $IMG_STATE; an image ID is a reference to itself. The
# registry is $IMG_STATE/registry/, present while it is up: a tag's file
# holds its manifest digest, a digest's file its image ID. A build gives
# sha256:<sha256 of its target> and writes it to its --iidfile; a buildx
# build pushes its result as sha256:<sha256 of manifest:<target>>. Every
# container start (create, run) is logged to $IMG_STARTS. The races another
# job on the shared daemon can run:
#   IMG_RACE_PULL   after any pull, the toolchain's remote tag is moved to an
#                   older image the registry still holds ($IMG_OLD, $DOLD)
#   IMG_RACE_PUSH   on every call, each daemon tag is moved to $IMG_EVIL
#   IMG_REG_OVERWRITE  after a buildx push, the registry's tag names $DOLD
#   IMG_NOBUILDX    the runner has no buildx plugin
# and the ways a docker build can end:
#   IMG_BUILD_FAIL  a build prints an error and exits 1, writing no --iidfile
#   IMG_BUILD_NOID  a build exits 0 but writes no --iidfile
mkdir -p "$TMP_ROOT/imgbin"
cat >"$TMP_ROOT/imgbin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$IMG_LOG"
key() { printf '%s' "$1" | tr '/:@' '___'; }
s=$IMG_STATE
r=$s/registry
h() { printf '%s' "$1" | sha256sum | cut -c1-64; }
if [ -n "${IMG_RACE_PUSH:-}" ]; then
	# another job on the shared daemon moves every tag it can see (an image ID is immutable)
	for f in "$s"/*; do
		case ${f##*/} in sha256_* | *.digests) ;; *) [ -f "$f" ] && echo "$IMG_EVIL" >"$f" ;; esac
	done
fi
case "$1 ${2:-}" in
"image inspect")
	ref=${*: -1}
	k=$(key "$ref")
	[ -f "$s/$k" ] || exit 1
	case "${3:-} ${4:-}" in
	"--format "*RepoDigests*) cat "$s/$k.digests" 2>/dev/null || true ;;
	"--format "* | "-f "*) cat "$s/$k" ;;
	*) echo '[]' ;;
	esac ;;
"image rm") rm -f "$s/$(key "$3")" "$s/$(key "$3").digests" ;;
"image history") ;; # scripts/image-proxy-leak-check.sh after each build: a clean history
"pull -q")
	[ -d "$r" ] || exit 1
	ref=$3
	case $ref in
	*@*) repo=${ref%@*} d=${ref#*@} ;;
	*) repo=${ref%:*}; d=$(cat "$r/$(key "$ref")" 2>/dev/null) || exit 1 ;;
	esac
	id=$(cat "$r/$(key "$d")" 2>/dev/null) || exit 1
	echo "$id" >"$s/$(key "$ref")"
	echo "$id" >"$s/$(key "$id")"
	echo "$repo@$d" >"$s/$(key "$ref").digests"
	if [ -n "${IMG_RACE_PULL:-}" ]; then
		echo "$IMG_OLD" >"$s/$(key "$IMG_REMOTE")"
		echo "$IMG_OLD" >"$s/$(key "$IMG_OLD")"
		echo "${IMG_REMOTE%:*}@$DOLD" >"$s/$(key "$IMG_REMOTE").digests"
	fi ;;
"tag "*)
	case $3 in *@*) echo "refusing to create a tag with a digest reference" >&2; exit 1 ;; esac
	cp "$s/$(key "$2")" "$s/$(key "$3")"
	if [ -f "$s/$(key "$2").digests" ]; then cp "$s/$(key "$2").digests" "$s/$(key "$3").digests"; else rm -f "$s/$(key "$3").digests"; fi ;;
"push "*)
	ref=${*: -1}
	if [ -n "${IMG_RACE_PUSH:-}" ]; then echo "$IMG_EVIL" >"$s/$(key "$ref")"; fi
	id=$(cat "$s/$(key "$ref")")
	d=sha256:$(h "pushed:$id")
	echo "$d" >"$r/$(key "$ref")"
	echo "$id" >"$r/$(key "$d")"
	echo "${ref%:*}@$d" >"$s/$(key "$ref").digests" ;;
"build "*)
	[ -z "${IMG_BUILD_FAIL:-}" ] || { echo "stub docker: the build failed" >&2; exit 1; }
	iid= tag= target=
	shift
	while [ $# -gt 0 ]; do
		case $1 in
		--iidfile) iid=$2; shift 2 ;;
		-t) tag=$2; shift 2 ;;
		--target) target=$2; shift 2 ;;
		*) shift ;;
		esac
	done
	id=sha256:$(h "$target")
	echo "$id" >"$s/$(key "$id")"
	if [ -n "$tag" ]; then echo "$id" >"$s/$(key "$tag")"; rm -f "$s/$(key "$tag").digests"; fi
	if [ -n "$iid" ] && [ -z "${IMG_BUILD_NOID:-}" ]; then printf '%s' "$id" >"$iid"; fi ;;
"buildx "*)
	[ -z "${IMG_NOBUILDX:-}" ] || { echo "docker: unknown command: docker buildx" >&2; exit 1; }
	case $2 in
	version) echo "github.com/docker/buildx v0 stub" ;;
	imagetools)
		if [ "${3:-}" = create ]; then
			# imagetools create --tag <tag> <repo>@<digest>: the registry tag takes that digest
			[ -d "$r" ] || exit 1
			echo "${6#*@}" >"$r/$(key "$5")"
			exit 0
		fi
		[ "${3:-}" = inspect ] && [ -d "$r" ] || exit 1
		case $4 in *@*) d=${4#*@} ;; *) d=$(cat "$r/$(key "$4")" 2>/dev/null) || exit 1 ;; esac
		case " $* " in
		*" --raw "*) id=$(cat "$r/$(key "$d")" 2>/dev/null) || exit 1; printf '{"config":{"digest":"%s"}}\n' "$id" ;;
		*) printf '{"mediaType":"application/vnd.oci.image.manifest.v1+json","digest":"%s","size":1}\n' "$d" ;;
		esac ;;
	build)
		meta= out= target= iid= load=
		shift 2
		while [ $# -gt 0 ]; do
			case $1 in
			--metadata-file) meta=$2; shift 2 ;;
			--output) out=$2; shift 2 ;;
			--target) target=$2; shift 2 ;;
			--iidfile) iid=$2; shift 2 ;;
			--load) load=1; shift ;;
			*) shift ;;
			esac
		done
		if [ -n "$load" ] && [ -z "$out" ]; then
			id=sha256:$(h "$PUB_CONFIG_JSON")
			echo "$id" >"$s/$(key "$id")"
			printf '%s' "$id" >"$iid"
			exit 0
		fi
		case $out in type=registry,name=*) name=${out#type=registry,name=} ;; *) exit 4 ;; esac
		[ -d "$r" ] || exit 1
		id=sha256:$(h "$target")
		d=sha256:$(h "manifest:$target")
		echo "$d" >"$r/$(key "$name")"
		echo "$id" >"$r/$(key "$d")"
		echo "$id" >"$s/$(key "$name")"
		printf '{"containerimage.digest":"%s"}\n' "$d" >"$meta"
		if [ -n "${IMG_REG_OVERWRITE:-}" ]; then echo "$DOLD" >"$r/$(key "$name")"; fi ;;
	*) exit 3 ;;
	esac ;;
"save "*)
	# an archive whose config member is $PUB_CONFIG_JSON, as `docker save` writes one
	while [ $# -gt 1 ]; do [ "$1" = -o ] && out=$2; shift; done
	t=$(mktemp -d); mkdir -p "$t/blobs/sha256"
	printf '%s' "$PUB_CONFIG_JSON" >"$t/blobs/sha256/cfg"
	printf '[{"Config":"blobs/sha256/cfg"}]' >"$t/manifest.json"
	tar -C "$t" -cf "$out" manifest.json blobs; rm -rf "$t" ;;
"create "* | "run "*)
	echo "$*" >>"$IMG_STARTS"
	case " $* " in *" --entrypoint du "*) printf '4\t/c\n' ;; esac ;;
"cp "*) cat >/dev/null ;;
"start "* | "rm "* | "ps "*) ;;
"volume ls") echo "${IMG_VOLS:-}" ;;
"login "*) cat >/dev/null ;;
"manifest inspect") exit 1 ;;
*) echo "stub docker: unexpected $*" >&2; exit 3 ;;
esac
EOF
chmod +x "$TMP_ROOT/imgbin/docker"
IMG_LOG=$TMP_ROOT/img.log
IMG_STATE=$TMP_ROOT/img
IMG_STARTS=$TMP_ROOT/img-starts.log
IMG_GOOD=sha256:$(printf 'a%.0s' {1..64})
IMG_OLD=sha256:$(printf 'b%.0s' {1..64})
IMG_EVIL=sha256:$(printf 'e%.0s' {1..64})
DGOOD=sha256:$(printf 'd%.0s' {1..64})
DOLD=sha256:$(printf 'c%.0s' {1..64})
ltag=trusted-imx95-toolchain:abc
itag=trusted-imx95-integration:abc
rrepo=forge.example/ns/trusted-imx95-toolchain
IMG_REMOTE=$rrepo:abc-main
export IMG_LOG IMG_STATE IMG_STARTS IMG_GOOD IMG_OLD IMG_EVIL DGOOD DOLD IMG_REMOTE
tc_built=sha256:$(printf '%s' toolchain | sha256sum | cut -c1-64)
PUB_CONFIG_JSON=$(printf '%s' '{"stub":"the built toolchain config"}')
pub_built=sha256:$(printf '%s' "$PUB_CONFIG_JSON" | sha256sum | cut -c1-64)
export PUB_CONFIG_JSON
it_built=sha256:$(printf '%s' integration | sha256sum | cut -c1-64)
skey() { printf '%s' "$1" | tr '/:@' '___'; }
lkey=$(skey "$ltag")
rkey=$(skey "$IMG_REMOTE")
rt=$TMP_ROOT/rt # the job's RUNNER_TEMP
# seed yes|empty|no: a fresh daemon whose $ltag and $itag a pull request
# tagged with its own image ($IMG_EVIL), and a registry that holds the
# toolchain's remote tag (yes), only an older image (empty), or is down (no).
seed() {
	rm -rf "$IMG_STATE" "$rt"
	mkdir -p "$IMG_STATE" "$rt"
	: >"$IMG_LOG"
	: >"$IMG_STARTS"
	: >"$TMP_ROOT/github_env"
	echo "$IMG_EVIL" >"$IMG_STATE/$lkey"
	echo "$IMG_EVIL" >"$IMG_STATE/$(skey "$itag")"
	echo "$IMG_EVIL" >"$IMG_STATE/$(skey "$IMG_EVIL")"
	[ "$1" != no ] || return 0
	mkdir -p "$IMG_STATE/registry"
	echo "$IMG_OLD" >"$IMG_STATE/registry/$(skey "$DOLD")"
	[ "$1" = yes ] || return 0
	echo "$DGOOD" >"$IMG_STATE/registry/$rkey"
	echo "$IMG_GOOD" >"$IMG_STATE/registry/$(skey "$DGOOD")"
}
# move: a pull request's job moves both tags back to its image.
move() { echo "$IMG_EVIL" >"$IMG_STATE/$lkey"; echo "$IMG_EVIL" >"$IMG_STATE/$(skey "$itag")"; }
cache() { # cache <event> [pull|publish]: ci-image-cache.sh on the forge, for <event>
	env PATH="$TMP_ROOT/imgbin:$PATH" GITHUB_EVENT_NAME="$1" GITHUB_SERVER_URL=https://forge.example \
		CI_IMAGE_NAMESPACE=ns TOOLCHAIN_IMAGE="$ltag" GITHUB_ENV="$TMP_ROOT/github_env" RUNNER_TEMP="$rt" \
		"$ROOT/scripts/ci-image-cache.sh" "${2:-pull}"
}
here=$PWD
cd "$ROOT" || exit 1
seed yes
run cache push
check "ci-image-cache: a push run pulls by the registry's digest over a tag the daemon already holds" 0 \
	"pulled $rrepo@$DGOOD as $IMG_GOOD"
expect "ci-image-cache: the push run reads the tag's digest from the registry" \
	grep -qx "buildx imagetools inspect $IMG_REMOTE --format {{json .Manifest}}" "$IMG_LOG"
expect "ci-image-cache: the push run pulls the digest itself" grep -qx "pull -q $rrepo@$DGOOD" "$IMG_LOG"
if grep -qx "pull -q $IMG_REMOTE" "$IMG_LOG"; then
	fail "ci-image-cache: the push run never pulls the mutable tag" "$(cat "$IMG_LOG")"
else
	pass "ci-image-cache: the push run never pulls the mutable tag"
fi
expect "ci-image-cache: the push run exports the verified image ID" \
	grep -qx "TOOLCHAIN_VERIFIED_ID=$IMG_GOOD" "$TMP_ROOT/github_env"
# Finding 3: another job retags the remote tag between the pull and the
# digest's read, to an older image the registry still holds.
seed yes
IMG_RACE_PULL=1 run cache push
if { [ "$RC" = 0 ] && grep -qx "TOOLCHAIN_VERIFIED_ID=$IMG_GOOD" "$TMP_ROOT/github_env"; } ||
	{ [ "$RC" != 0 ] && [ ! -s "$TMP_ROOT/github_env" ]; }; then
	pass "ci-image-cache: a retag between the pull and the digest's read never exports another image"
else
	fail "ci-image-cache: a retag between the pull and the digest's read never exports another image" \
		"rc $RC; $(cat "$TMP_ROOT/github_env"); $OUT"
fi
seed no
run cache schedule
check "ci-image-cache: a scheduled run with the registry down falls back to the build, not the seeded tag" 1 \
	"the registry gave no digest for $IMG_REMOTE"
if [ -s "$TMP_ROOT/github_env" ]; then
	fail "ci-image-cache: a failed trusted pull exports no verified ID" "$(cat "$TMP_ROOT/github_env")"
else
	pass "ci-image-cache: a failed trusted pull exports no verified ID"
fi
seed yes
IMG_NOBUILDX=1 run cache push
check "ci-image-cache: a trusted pull on a runner without buildx falls back to the build" 1 "no docker buildx"
if [ -s "$TMP_ROOT/github_env" ]; then
	fail "ci-image-cache: a trusted pull without buildx exports no verified ID" "$(cat "$TMP_ROOT/github_env")"
else
	pass "ci-image-cache: a trusted pull without buildx exports no verified ID"
fi
seed yes
run cache pull_request
check "ci-image-cache: a pull request still uses the tag its daemon holds" 0 "the daemon holds $ltag; no pull"

# The Makefile's builds (docker-build-toolchain, docker-build) and the
# references they record.
mk() { # mk <event> <target> [VAR=value...]
	local ev=$1
	shift
	env PATH="$TMP_ROOT/imgbin:$PATH" GITHUB_EVENT_NAME="$ev" RUNNER_TEMP="$rt" \
		make --no-print-directory -C "$ROOT" "$@" TOOLCHAIN_IMAGE="$ltag" IT_IMAGE="$itag"
}
seed yes
run mk push docker-build-toolchain
check "make docker-build-toolchain: a push run rebuilds over a seeded tag" 0 "rebuilds $ltag from source"
expect "make docker-build-toolchain: the trusted rebuild uses no cache and records its ID" \
	grep -q "^build --no-cache --iidfile $rt/toolchain-image.id --target toolchain --label ci.reap.repository=${ltag%%:*} -t $ltag " "$IMG_LOG"
run mk push -s toolchain-ref
check "make toolchain-ref: a push run prints the ID its rebuild recorded" 0 "$tc_built"
seed yes
echo "$IMG_GOOD" >"$IMG_STATE/$(skey "$IMG_GOOD")"
TOOLCHAIN_VERIFIED_ID=$IMG_GOOD run mk push docker-build-toolchain
check "make docker-build-toolchain: a push run uses the verified pull, by its ID" 0 \
	"uses the image pulled by digest, by its ID ($IMG_GOOD)"
if grep -q '^build' "$IMG_LOG"; then fail "make docker-build-toolchain: a verified pull is not rebuilt" "$(cat "$IMG_LOG")"; else pass "make docker-build-toolchain: a verified pull is not rebuilt"; fi
run mk push -s toolchain-ref
check "make toolchain-ref: a push run prints the verified ID, not the seeded tag's" 0 "$IMG_GOOD"
seed yes
TOOLCHAIN_VERIFIED_ID=$IMG_GOOD run mk push docker-build-toolchain
expect "make docker-build-toolchain: a verified ID the daemon lacks is rebuilt" \
	grep -q "^build --no-cache --iidfile .* --target toolchain" "$IMG_LOG"
seed yes
run env -u RUNNER_TEMP PATH="$TMP_ROOT/imgbin:$PATH" GITHUB_EVENT_NAME=push \
	make --no-print-directory -C "$ROOT" docker-build-toolchain TOOLCHAIN_IMAGE="$ltag"
check "make docker-build-toolchain: a trusted run with nowhere to record the ID fails" nonzero "records its image ID"
seed yes
run mk push -s it-ref
check "make it-ref: a trusted run with no recorded ID fails, never prints the tag" nonzero "holds no image ID"
seed yes
run mk push docker-build
expect "make docker-build: a push run rebuilds the integration image with no cache, recording its ID" \
	grep -q "^build --no-cache --iidfile $rt/it-image.id --target integration" "$IMG_LOG"
expect "make docker-build: the trusted rebuild labels the image with its repository, for the reaper" \
	grep -q "^build .*--target integration --label ci.reap.repository=${itag%:*} " "$IMG_LOG"
seed yes
rm -f "$IMG_STATE/$(skey "$itag")"
run mk pull_request docker-build
expect "make docker-build: a local build labels the image with its repository, for the reaper" \
	grep -q "^build --target integration --label ci.reap.repository=${itag%:*} " "$IMG_LOG"
seed yes
run mk pull_request docker-build
if [ "$RC" = 0 ] && ! grep -q '^build' "$IMG_LOG"; then
	pass "make docker-build: a pull request keeps the tags its daemon holds"
else
	fail "make docker-build: a pull request keeps the tags its daemon holds" "rc $RC; $(cat "$IMG_LOG"); $OUT"
fi
run mk pull_request -s toolchain-ref
check "make toolchain-ref: a pull request prints the tag" 0 "$ltag"

# The secure-world image: the same trusted rebuild and ID handoff.
stag=trusted-imx95-secure-world:abc
skeysw=$(skey "$stag")
sw_built=sha256:$(printf '%s' secure-world | sha256sum | cut -c1-64)
swid=$rt/secure-world-image.id
sw_seed() { seed yes; echo "$IMG_EVIL" >"$IMG_STATE/$skeysw"; } # a pull request tagged its own image
sw_seed
run mk push docker-build-sw SW_IMAGE="$stag"
check "make docker-build-sw: a push run rebuilds over a seeded tag" 0 "rebuilds $stag from source"
expect "make docker-build-sw: the trusted rebuild uses no cache and records its ID" \
	grep -q "^build --no-cache --iidfile $swid --target secure-world --label ci.reap.repository=${stag%%:*} -t $stag " "$IMG_LOG"
expect "make docker-build-sw: the recorded ID is the rebuild's own, not the seeded image's" \
	test "$(cat "$swid")" = "$sw_built" -a "$(cat "$swid")" != "$IMG_EVIL"
run mk push -s sw-ref SW_IMAGE="$stag"
check "make sw-ref: a push run prints the ID its rebuild recorded" 0 "$sw_built"
# Another job moves the tag between the build and the container start.
echo "$IMG_EVIL" >"$IMG_STATE/$skeysw"
swref=$(mk push -s sw-ref SW_IMAGE="$stag")
: >"$IMG_STARTS"
run env PATH="$TMP_ROOT/imgbin:$PATH" docker run --rm "$swref" true
expect "make sw-ref: after the tag moves, the container start names the recorded ID" \
	grep -q " $sw_built " "$IMG_STARTS"
if grep -q "$stag" "$IMG_STARTS" || [ "$(cat "$IMG_STATE/$skeysw")" = "$swref" ]; then
	fail "make sw-ref: the start does not follow the moved tag" "$(cat "$IMG_STARTS")"
else
	pass "make sw-ref: the start does not follow the moved tag"
fi
sw_seed
run mk push -s sw-ref SW_IMAGE="$stag"
check "make sw-ref: a push run with no recorded ID file refuses, never prints the tag" nonzero "holds no image ID"
: >"$swid"
run mk push -s sw-ref SW_IMAGE="$stag"
check "make sw-ref: an empty ID file refuses" nonzero "holds no image ID"
for bad in "$stag" "sha256:abc" "sha256:$(printf 'A%.0s' {1..64})" "sha256:$(printf 'a%.0s' {1..65})"; do
	printf '%s\n' "$bad" >"$swid"
	run mk push -s sw-ref SW_IMAGE="$stag"
	check "make sw-ref: a malformed ID ($bad) refuses" nonzero "holds no image ID"
done
sw_seed
run env -u RUNNER_TEMP PATH="$TMP_ROOT/imgbin:$PATH" GITHUB_EVENT_NAME=push \
	make --no-print-directory -C "$ROOT" docker-build-sw SW_IMAGE="$stag"
check "make docker-build-sw: a trusted run with nowhere to record the ID fails" nonzero "records its image ID"
sw_seed
run mk pull_request -s sw-ref SW_IMAGE="$stag"
check "make sw-ref: a pull request prints the tag" 0 "$stag"

# A trusted build that fails, or that records no image ID, fails its target
# before scripts/image-proxy-leak-check.sh runs: no image history call reaches
# the stub. A build that succeeds runs the check once, on the recorded ID.
it_built=sha256:$(printf '%s' integration | sha256sum | cut -c1-64)
noleak() { ! grep -q '^image history' "$IMG_LOG"; }
leak_once() { [ "$(grep -c "^image history .* $1\$" "$IMG_LOG")" = 1 ]; }
build_end_cases() { # <target> <ID file> <built ID> <verified toolchain ID> [make args...]
	local tgt=$1 idf=$2 built=$3 tcv=$4
	shift 4
	sw_seed
	echo "$IMG_GOOD" >"$IMG_STATE/$(skey "$IMG_GOOD")"
	TOOLCHAIN_VERIFIED_ID=$tcv run mk push "$tgt" "$@"
	check "make $tgt: a trusted build succeeds" 0
	expect "make $tgt: a trusted build runs the leak check once, on the recorded ID" leak_once "$built"
	sw_seed
	echo "$IMG_GOOD" >"$IMG_STATE/$(skey "$IMG_GOOD")"
	TOOLCHAIN_VERIFIED_ID=$tcv IMG_BUILD_FAIL=1 run mk push "$tgt" "$@"
	check "make $tgt: a failed trusted build fails the target" nonzero "the build failed"
	expect "make $tgt: a failed trusted build never reaches the leak check" noleak
	sw_seed
	echo "$IMG_GOOD" >"$IMG_STATE/$(skey "$IMG_GOOD")"
	TOOLCHAIN_VERIFIED_ID=$tcv IMG_BUILD_NOID=1 run mk push "$tgt" "$@"
	check "make $tgt: a trusted build that records no ID fails, naming the ID file" nonzero "$idf holds no image ID"
	expect "make $tgt: a trusted build that records no ID never reaches the leak check" noleak
}
# docker-build-toolchain with no verified pull rebuilds; docker-build's
# toolchain step takes the verified pull, so only the integration image builds.
build_end_cases docker-build-toolchain "$rt/toolchain-image.id" "$tc_built" ""
build_end_cases docker-build "$rt/it-image.id" "$it_built" "$IMG_GOOD"
build_end_cases docker-build-sw "$swid" "$sw_built" "" SW_IMAGE="$stag"

# A trusted job end to end, as ci.yml runs it: the pull, the build, the
# exported reference; then a pull request's job moves both tags, and every
# container the job starts (the cache trim, each stage, the integration
# test, docker-run) must still name an image ID.
mkdir -p "$TMP_ROOT/tcsrc"
seed yes
cache push >/dev/null
ver=$(sed -n 's/^TOOLCHAIN_VERIFIED_ID=//p' "$TMP_ROOT/github_env")
TOOLCHAIN_VERIFIED_ID=$ver mk push docker-build-toolchain >/dev/null
tref=$(mk push -s toolchain-ref)
mk push docker-build >/dev/null
iref=$(mk push -s it-ref)
move
: >"$IMG_STARTS"
tc() { (cd "$TMP_ROOT/tcsrc" && env PATH="$bbtar:$TMP_ROOT/imgbin:$PATH" GITHUB_EVENT_NAME=push \
	IN_IMAGE_CPUS=1 IN_IMAGE_MEMORY=1g CI_STACK_PREFIX=t-ci- "$@"); }
run tc env IMG_VOLS=t-ci-cache-main-gobuild "$ROOT/scripts/trim-ci-caches.sh" t-ci- "$tref"
check "trim-ci-caches: a push run measures with the image ID" 0 "caches:"
run tc "$ROOT/scripts/in-toolchain-image.sh" "$tref" true
check "in-toolchain-image: a push run starts its stage by the image ID" 0
run mk push integration-test IT_IMAGE_ID="$iref" IT_PROJECT=t-it
check "make integration-test: a push run starts the leased image ID" 0
run mk push integration-test IT_PROJECT=t-it2
check "make integration-test: a push run without IT_IMAGE_ID starts the ID its build recorded" 0
TOOLCHAIN_VERIFIED_ID=$ver run mk push docker-run CMD=true
check "make docker-run: a push run starts the image ID" 0
starts=$(grep -c . "$IMG_STARTS" || true)
untagged=$(grep -cvE " sha256:[0-9a-f]{64}( |$)" "$IMG_STARTS" || true)
if [ "$starts" -ge 6 ] && [ "$untagged" = 0 ] && ! grep -qE "$ltag|$itag" "$IMG_STARTS"; then
	pass "a trusted job: no container start receives a tag ($starts starts, after the tags moved)"
else
	fail "a trusted job: no container start receives a tag ($starts starts, after the tags moved)" "$(cat "$IMG_STARTS")"
fi
expect "a trusted job: the stages run the verified toolchain ID" grep -q " $IMG_GOOD " "$IMG_STARTS"
expect "a trusted job: the integration test runs the integration build's ID" grep -q " $it_built make -C /src" "$IMG_STARTS"
: >"$IMG_STARTS"
run tc "$ROOT/scripts/in-toolchain-image.sh" "$ltag" true
check "in-toolchain-image: a push run refuses a tag" 2 "never by a tag: $ltag"
run tc "$ROOT/scripts/trim-ci-caches.sh" t-ci- "$ltag"
check "trim-ci-caches: a push run refuses a tag" 2 "never by a tag: $ltag"
run mk push integration-test IT_IMAGE_ID="$itag" IT_PROJECT=t-it3
check "make integration-test: an IT_IMAGE_ID that is a tag is refused" nonzero "must be an image ID"
expect "a trusted job: a refused tag starts no container" test ! -s "$IMG_STARTS"
run tc env GITHUB_EVENT_NAME=pull_request "$ROOT/scripts/in-toolchain-image.sh" "$ltag" true
check "in-toolchain-image: a pull request may still name a tag" 0
# publish (a checked image only, then the push) is held by test/ci_publish_test.sh.
# Here the retag race, against this file's stateful registry: publish stages
# the checked ID under an unguessable tag and promotes it by digest, so an
# unchecked image never reaches the trusted tag, even when publish fails.
pubrepo="$TMP_ROOT/pubrepo"
mkdir -p "$pubrepo/scripts" "$pubrepo/mkbin"
cp "$ROOT/scripts/ci-image-cache.sh" "$pubrepo/scripts/"
echo 'FROM scratch' >"$pubrepo/Dockerfile"
printf '#!/bin/sh\nexit 0\n' >"$pubrepo/scripts/ci-image-history.sh"
printf '#!/bin/sh\nexit 0\n' >"$pubrepo/scripts/in-toolchain-image.sh"
cat >"$pubrepo/mkbin/make" <<EOF
#!/bin/sh
case "\$*" in
*ci-image-cache-dockerfile*) echo Dockerfile ;;
*toolchain-image*) echo $ltag ;;
esac
EOF
# The pinned registry client is a stub crane in a tarball the stub curl serves.
# It reads the archive it is given (as crane push does) and writes the
# registry stub: the staging tag names a manifest whose config is the
# archive's config member.
mkdir -p "$pubrepo/cranepkg"
cat >"$pubrepo/cranepkg/crane" <<'EOF'
#!/bin/sh
echo "crane $*" >>"$IMG_LOG"
[ "$1" = push ] || exit 2
r=$IMG_STATE/registry
[ -d "$r" ] || exit 1
cp=$(tar -xOf "$2" manifest.json | jq -er '.[0].Config') || exit 1
cfg=sha256:$(tar -xOf "$2" "$cp" | sha256sum | cut -c1-64)
d=sha256:$(printf '%s' "pushed:$cfg" | sha256sum | cut -c1-64)
key() { printf '%s' "$1" | tr '/:@' '___'; }
echo "$d" >"$r/$(key "$3")"
echo "$cfg" >"$r/$(key "$d")"
EOF
chmod +x "$pubrepo/cranepkg/crane"
tar -czf "$pubrepo/crane.tgz" -C "$pubrepo/cranepkg" crane
cat >"$pubrepo/mkbin/curl" <<'EOF'
#!/bin/sh
while [ $# -gt 1 ]; do [ "$1" = -o ] && out=$2; shift; done
cp "$(dirname "$0")/../crane.tgz" "$out"
EOF
sed -i "s/crane_sha256=[0-9a-f]*\$/crane_sha256=$(sha256sum "$pubrepo/crane.tgz" | cut -c1-64)/" "$pubrepo/scripts/ci-image-cache.sh"
chmod +x "$pubrepo/scripts/"* "$pubrepo/mkbin/make" "$pubrepo/mkbin/curl"
pubrace() { (cd "$pubrepo" && env PATH="$pubrepo/mkbin:$TMP_ROOT/imgbin:$PATH" GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main \
	GITHUB_SERVER_URL=https://forge.example CI_IMAGE_NAMESPACE=ns TOOLCHAIN_IMAGE="$ltag" GITHUB_ENV="$TMP_ROOT/github_env" \
	RUNNER_TEMP="$rt" RELEASE_REGISTRY_USER=u RELEASE_REGISTRY_TOKEN=fake-token "$@" bash scripts/ci-image-cache.sh publish); }
trusted_cfg() { # the config digest the registry's trusted tag names, or empty
	local d
	d=$(cat "$IMG_STATE/registry/$(skey "$IMG_REMOTE")" 2>/dev/null) || return 0
	cat "$IMG_STATE/registry/$(skey "$d")" 2>/dev/null || true
}
regcontains() { grep -rqF "$1" "$IMG_STATE/registry" 2>/dev/null; }
seed empty
: >"$IMG_LOG"
run pubrace
check "ci-image-cache: publish promotes the checked image to the trusted tag by digest" 0 "promoted by digest"
expect "ci-image-cache: the trusted tag's config is the built image" test "$(trusted_cfg)" = "$pub_built"
nodaemonpush() { ! grep -qE '^(tag|push) ' "$IMG_LOG"; }
expect "ci-image-cache: publish made no docker tag or docker push call" nodaemonpush
# The race: another job moves every tag the shared daemon holds. Publish
# keeps no tag there and uploads the archive it checked, so the swapped image
# reaches the registry under no tag and no digest.
seed empty
: >"$IMG_LOG"
run pubrace IMG_RACE_PUSH=1
check "ci-image-cache: publish still succeeds while another job retags the daemon's tags" 0 "promoted by digest"
expect "ci-image-cache: the trusted tag still holds the built image under the race" test "$(trusted_cfg)" = "$pub_built"
if regcontains "$IMG_EVIL"; then
	fail "ci-image-cache: the swapped image reaches the registry under no tag and no digest" "$(grep -r . "$IMG_STATE/registry")"
else
	pass "ci-image-cache: the swapped image reaches the registry under no tag and no digest"
fi
cd "$here" || exit 1

# ci.yml exports TOOLCHAIN_IMAGE only from toolchain-ref (lint, history-scan,
# system-manager-build, image, lint-gates; secure-world-build runs in its own glibc image), and hands the integration test the leased ID.
ci=$(<"$ROOT/.github/workflows/ci.yml")
# shellcheck disable=SC2016 # the patterns match ci.yml's literal shell text
n_ref=$(grep -c 'ref=$(make -s toolchain-ref)' <<<"$ci" || true)
# shellcheck disable=SC2016
n_tag=$(grep -c 'TOOLCHAIN_IMAGE=$(make -s toolchain-image)' <<<"$ci" || true)
# shellcheck disable=SC2016
n_it=$(grep -cE 'make (integration-test|"\$SOAK_TARGET") .*IT_IMAGE_ID="\$IT_LEASE_ID"' <<<"$ci" || true)
# The integration and soak lease blocks resolve the image through `make -s
# it-ref`, never the $IT_IMAGE tag directly (Codex P1, security): on a
# trusted run the tag names whatever the daemon holds under it. ci-template
# v1.85.0: the image job no longer builds or leases the integration image.
# shellcheck disable=SC2016
n_itref=$(grep -c 'ref=$(make -s it-ref IT_IMAGE="$IT_IMAGE" 2>/dev/null) || return 1' <<<"$ci" || true)
# shellcheck disable=SC2016
n_ittag=$(grep -cE "docker image inspect -f '\{\{\.Id\}\}' \"\\\$IT_IMAGE\"" <<<"$ci" || true)
if [ "$n_itref" = 2 ] && [ "$n_ittag" = 0 ]; then
	pass "ci.yml: the two lease blocks resolve the integration image through make it-ref, never the tag"
else
	fail "ci.yml: the two lease blocks resolve the integration image through make it-ref, never the tag" "it-ref $n_itref, tag inspect $n_ittag"
fi

# The image job's checkout is the full history while it runs make security,
# which scans every commit (Codex P1): the job's first checkout sets fetch-depth 0.
imgco=$(python3 - "$ROOT/.github/workflows/ci.yml" <<'EOF'
import re, sys
t = open(sys.argv[1]).read()
j = t[re.search(r"^  image:\n", t, re.M).start():]
j = j[:re.search(r"^  [a-z-]+:\n", j[5:], re.M).start() + 5]
c = j[j.index("actions/checkout"):]
print("full" if re.search(r"fetch-depth: 0", c[:c.index("- name:")]) else "shallow")
EOF
)
if [ "$imgco" = full ] && grep -q 'make security' <<<"$ci"; then
	pass "ci.yml: the image job checks out the full history for make security"
else
	fail "ci.yml: the image job checks out the full history for make security" "checkout: $imgco"
fi
if [ "$n_ref" = 6 ] && [ "$n_tag" = 0 ] && [ "$n_it" = 2 ]; then
	pass "ci.yml: every job exports the toolchain-ref reference and runs the integration image by its leased ID"
else
	fail "ci.yml: every job exports the toolchain-ref reference and runs the integration image by its leased ID" "toolchain-ref $n_ref, tag $n_tag, IT_IMAGE_ID $n_it"
fi

# #178 (Codex P1 on #408): a job whose steps run only when
# env.TOOLCHAIN_IMAGE != '' sets TOOLCHAIN_IMAGE in exactly one step, after
# its pull and every build step and before the first such step, read from
# `make -s toolchain-ref` and failing the job when that names no image. That
# step runs whenever the guarded steps can: no cache-hit skip (a pull
# request's hit skips the build step, and an export there left every gate
# skipped and the job green). Mutants of ci.yml (the hit skip on the export,
# the export back in the conditional build step, a dropped export, an export
# that cannot fail) must each be caught.
tcexp=$(python3 -I - "$ROOT/.github/workflows/ci.yml" <<'EOF'
import re, sys

GUARD = "env.TOOLCHAIN_IMAGE != ''"


def jobs(text):
    body = text[text.index("\njobs:\n"):]
    parts = re.split(r"^  ([a-z0-9_-]+):\n", body, flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


def steps(job):
    s = job.split("\n    steps:\n", 1)
    out = []
    for blk in re.split(r"^      - ", s[1], flags=re.M)[1:] if len(s) == 2 else []:
        m = re.search(r"(?:^|\n        )if: \$\{\{ (.*) \}\}", blk)
        out.append((m.group(1).strip() if m else "", blk))
    return out


def problems(text):
    probs, seen = [], []
    for name, job in jobs(text).items():
        st = steps(job)
        guarded = [i for i, (c, _) in enumerate(st) if GUARD in c]
        if not guarded:
            continue
        seen.append(name)
        first = guarded[0]
        pulls = [i for i, (_, b) in enumerate(st) if "ci-image-cache.sh pull" in b]
        # The steps that build the toolchain image (the image job's builds it
        # with the devcontainer images); the integration image's lease is not one.
        builds = [i for i, (_, b) in enumerate(st[:first])
                  if re.match(r"name: Build the (?:toolchain|devcontainer) images?\n", b)]
        exports = [i for i, (_, b) in enumerate(st) if re.search(r'TOOLCHAIN_IMAGE=[^\n]*>> *"?\$GITHUB_ENV', b)]
        if len(exports) != 1:
            probs.append(f"{name}: {len(exports)} steps set TOOLCHAIN_IMAGE, not one")
            continue
        e = exports[0]
        cond, blk = st[e]
        # The export may share the build step (an unconditional one), never
        # precede the pull or a build.
        if not e < first or any(e <= i for i in pulls if i < first) or any(e < i for i in builds):
            probs.append(f"{name}: TOOLCHAIN_IMAGE is not set after the pull and the build and before the steps that need it")
        if "make -s toolchain-ref" not in blk or "make -s toolchain-image" in blk:
            probs.append(f"{name}: TOOLCHAIN_IMAGE does not come from make -s toolchain-ref alone")
        # Failing closed: an explicit exit 1, or the bare assignment, which
        # fails the step under the runner's bash -e.
        closed = "exit 1" in blk or "\n          ref=$(make -s toolchain-ref)\n" in blk
        if not closed or "|| true" in blk:
            probs.append(f"{name}: the TOOLCHAIN_IMAGE step does not fail the job when it names no image")
        if "steps.tcache" in cond or (cond and not all(cond in st[i][0] for i in guarded)):
            probs.append(f"{name}: the TOOLCHAIN_IMAGE step can skip ({cond}) while the steps that need it run")
    for want in ("lint", "coverage", "lint-gates"):
        if want not in seen:
            probs.append(f"{want}: no step needs TOOLCHAIN_IMAGE (the check found {seen})")
    return probs


text = open(sys.argv[1]).read()
NAME = "      - name: Name the toolchain image\n"
STEP = NAME + r"(?:        if: [^\n]*\n)?        run: \|\n(?:          [^\n]*\n)+"
mutants = {
    "the hit skip on the export": text.replace(
        NAME, NAME + "        if: ${{ steps.tcache.outputs.hit != 'true' || !startsWith(github.event_name, 'pull_request') }}\n", 1),
    "the export back in the conditional build step": re.sub(
        r'(          rm -f "\$RUNNER_TEMP/gomodauth\.env"\n)\n(?:      #[^\n]*\n)+' + STEP,
        r'\1          ref=$(make -s toolchain-ref)\n          echo "TOOLCHAIN_IMAGE=$ref" >> "$GITHUB_ENV"\n\n', text, count=1),
    "a dropped export": re.sub(STEP, "", text, count=1),
    "an export that cannot fail": text.replace("'${ref:-}'\"\n            exit 1\n", "'${ref:-}'\"\n            true\n", 1),
}
bad = problems(text)
for p in bad:
    print("real:", p)
for name, m in mutants.items():
    if m == text:
        bad.append(name)
        print(f"mutant {name}: did not apply")
    elif not problems(m):
        bad.append(name)
        print(f"mutant {name}: not caught")
print("ok" if not bad else "bad")
EOF
)
if [ "$(tail -n1 <<<"$tcexp")" = ok ]; then
	pass "ci.yml: every job gated on TOOLCHAIN_IMAGE sets it once after its pull and build, from toolchain-ref, failing closed, with no cache-hit skip"
else
	fail "ci.yml: every job gated on TOOLCHAIN_IMAGE sets it once after its pull and build, from toolchain-ref, failing closed, with no cache-hit skip" "$tcexp"
fi

# ci.yml runs integration on the full tier only (ci-template v1.67): a pull
# request only when labelled ci:full, never a docs-only one, and CI Gate reads
# it as `full`. The dispatch term admits main alone (#159: no ci/deps-bump).
# v1.76: and a pull request only when its diff touches INTEGRATION_PATTERN.
# v1.84.0: and not on a pull request under the merge queue whose diff misses
# CODE_PATTERN (code_paths is false only there; merge_group, push and
# schedule keep it true, so Integration still runs on every full-tier event).
# v1.85.0: after the tier terms, the status terms that keep it running when
# integration-image's toolchain need skips on a registry hit.
it_if=$(awk '/^  integration:$/ { j = 1; next } j && /^    if:/ { sub(/^    if: /, ""); print; exit }' <<<"$ci")
# shellcheck disable=SC2016 # the expression is ci.yml's literal text
want_if='${{ (github.event_name != '"'workflow_dispatch'"' || github.ref == '"'refs/heads/main'"') && (github.event_name != '"'pull_request'"' || contains(github.event.pull_request.labels.*.name, '"'ci:full'"')) && !github.event.pull_request.draft && needs.preflight.outputs.verdict == '"'run'"' && !cancelled() && needs.preflight.result == '"'success'"' && needs.integration-image.result == '"'success'"' && needs.preflight.outputs.docs_only != '"'true'"' && needs.preflight.outputs.code_paths != '"'false'"' && needs.preflight.outputs.integration_paths != '"'false'"' }}'
# shellcheck disable=SC2016
if [ "$it_if" = "$want_if" ] && grep -qF '          check integration "${{ needs.integration.result }}" full' <<<"$ci"; then
	pass "ci.yml: integration runs on the full tier (a pull request only with ci:full), checked as full"
else
	fail "ci.yml: integration runs on the full tier (a pull request only with ci:full), checked as full" "if: $it_if"
fi
# Issue #701: INTEGRATION_PATTERN names the paths the integration job builds
# or runs; a docs or unit-test change alone does not start it on a ci:full PR.
it_pat=
while IFS= read -r line; do
	case $line in "  INTEGRATION_PATTERN: '"*"'")
		it_pat=${line#"  INTEGRATION_PATTERN: '"}
		it_pat=${it_pat%"'"}
		break
		;;
	esac
done <<<"$ci"
if [ -n "$it_pat" ] && [ "$it_pat" != . ]; then
	pass "ci.yml: INTEGRATION_PATTERN is narrowed from every file"
else
	fail "ci.yml: INTEGRATION_PATTERN is narrowed from every file" "pattern: $it_pat"
fi
for f in docs/foo.md README.md docs/plans/x.md test/sm_pd_map_test.sh; do
	if grep -qE -- "$it_pat" <<<"$f"; then
		fail "ci.yml: INTEGRATION_PATTERN skips $f" "pattern: $it_pat"
	else
		pass "ci.yml: INTEGRATION_PATTERN skips $f"
	fi
done
for f in test/integration/make_targets_test.sh .github/workflows/ci.yml Makefile .dockerignore test/lib.sh \
	test/fixtures/ftpm-capture/ek-differs/device.txt test/device_lifecycle/control_plane.py \
	scripts/device-lifecycle/collect-evidence.sh scripts/hsm-self-defence-check.py \
	build/docker/devcontainer/Dockerfile platform-image/manifest.lock secure-world/bsp.lock \
	system-manager/sm.lock hsm-self-defence/a55/detector_main.c secure-key-handling/ele-lib.lock \
	boot-container/inputs.lock; do
	if [ -e "$ROOT/$f" ] && grep -qE -- "$it_pat" <<<"$f"; then
		pass "ci.yml: INTEGRATION_PATTERN matches $f"
	else
		fail "ci.yml: INTEGRATION_PATTERN matches $f" "pattern: $it_pat"
	fi
done

# --- reap-stale-ci-stacks.sh v6: the dangling images a rebuild leaves --------
# (Codex reliability P1: each trusted rebuild moves the content tag to a new
# ID and leaves the old ID dangling, which the tag loop never sees.) A stub
# docker holds images as lines "<id> <created> <label> <tag or ->" in
# $RP/images and containers as "<id> <image id>" in $RP/containers; `docker
# image rm` refuses an image a container uses, as Docker does.
mkdir -p "$TMP_ROOT/reapbin"
cat >"$TMP_ROOT/reapbin/docker" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$RP/log"
case "$1 ${2:-}" in
"ps -a")
	case " $* " in
	*" -q --filter ancestor="*)
		img=${!#}
		img=${img#ancestor=}
		while read -r cid on; do [ "$on" != "$img" ] || echo "$cid"; done <"$RP/containers" ;;
	# v9: one container outside compose, STUB_CONTAINER, when it is set.
	*" --filter name=^"*) [ -z "${STUB_CONTAINER:-}" ] || echo "$STUB_CONTAINER ${REAP_PREFIX}bound" ;;
	esac ;;
"inspect "*)
	# v9: STUB_CONTAINER exited at STUB_FINISHED; under STUB_HANG its inspect
	# blocks, as behind a long `docker cp` on a host under I/O pressure.
	[ "${!#}" = "${STUB_CONTAINER:-}" ] || exit 1
	[ -z "${STUB_HANG:-}" ] || exec sleep 30
	echo "exited ${STUB_FINISHED:?} ${STUB_FINISHED:?}" ;;
"images "*)
	case " $* " in
	*" --filter dangling=true "*)
		want=${!#}
		want=${want#label=}
		while read -r id _ lab tag; do [ "$tag" = - ] && [ "ci.reap.repository=$lab" = "$want" ] && echo "$id"; done <"$RP/images" ;;
	*" --filter reference="*)
		want=
		for a in "$@"; do case $a in reference=*) want=${a#reference=} ;; esac; done
		while read -r _ _ _ tag; do case $tag in "$want":*) echo "$tag" ;; esac; done <"$RP/images" ;;
	*) while read -r _ _ _ tag; do [ "$tag" = - ] || echo "$tag"; done <"$RP/images" ;;
	esac ;;
"build "*)
	# A build makes a new ID and moves its tag there: the ID that held the
	# tag is left dangling. Its creation time is STUB_CREATED.
	iid='' tag='' lab=-
	shift
	while [ $# -gt 0 ]; do
		case $1 in --iidfile) iid=$2; shift ;; -t) tag=$2; shift ;; --label) lab=${2#ci.reap.repository=}; shift ;; esac
		shift
	done
	id="sha256:$(printf 'build-%s-%s' "$(wc -l <"$RP/images")" "$tag" | sha256sum | cut -c1-64)"
	while read -r i c l t; do [ "$t" != "$tag" ] || t=-; echo "$i $c $l $t"; done <"$RP/images" >"$RP/images.new"
	mv "$RP/images.new" "$RP/images"
	echo "$id ${STUB_CREATED:?} $lab $tag" >>"$RP/images"
	[ -z "$iid" ] || echo "$id" >"$iid" ;;
"image inspect")
	ref=${*: -1}
	while read -r id created _ tag; do
		if [ "$ref" = "$id" ] || [ "$ref" = "$tag" ]; then
			case $3 in -f) case $4 in *Id*) echo "$id $created" ;; *LastTagTime*) case ${STUB_TAGTIME:-} in hang) exec sleep 30 ;; empty) ;; *) echo "0001-01-01 00:00:00 +0000 UTC" ;; esac ;; *) echo "$created" ;; esac ;; esac
			exit 0
		fi
	done <"$RP/images"
	[ "$ref" = "${REAP_PREFIX}image-lock:base" ] || exit 1 ;;
"image rm")
	ref=$3
	id=$ref
	while read -r i _ _ tag; do [ "$ref" != "$tag" ] || id=$i; done <"$RP/images"
	while read -r _ on; do [ "$on" != "$id" ] || { echo "conflict: image is being used" >&2; exit 1; }; done <"$RP/containers"
	grep -v "^$id " "$RP/images" >"$RP/images.new"
	mv "$RP/images.new" "$RP/images"
	echo "$id" >>"$RP/removed" ;;
"image history") ;; # scripts/image-proxy-leak-check.sh after each build: a clean history
"create --pull") echo lock-id ;;
"rm "*) ;;
*) echo "stub docker: unexpected $*" >&2; exit 3 ;;
esac
EOF
chmod +x "$TMP_ROOT/reapbin/docker"
RP=$TMP_ROOT/reap
REAP_PREFIX=trusted-imx95-ci-
export RP REAP_PREFIX
mkdir -p "$RP"
rid() { printf 'sha256:%s' "$(printf '%s' "$1" | sha256sum | cut -c1-64)"; }
old=$(date -u -d '-5 hours' +%Y-%m-%dT%H:%M:%SZ)
new=$(date -u +%Y-%m-%dT%H:%M:%SZ)
lab="${REAP_PREFIX}it"
cat >"$RP/images" <<EOF
$(rid current) $new $lab ${REAP_PREFIX}it:abc
$(rid dangling) $old $lab -
$(rid leased) $old $lab -
$(rid fresh) $new $lab -
$(rid other) $old other-ci-it -
EOF
echo "lease-container $(rid leased)" >"$RP/containers"
: >"$RP/removed"
: >"$RP/log"
run env PATH="$TMP_ROOT/reapbin:$PATH" "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: a dangling repository image no lease uses is removed" 0 "reap  dangling image $(rid dangling)" \
	"keep  dangling image $(rid leased) (in use: 1 container(s))" "keep  dangling image $(rid fresh) (created within"
expect "reap-stale-ci-stacks: the dangling image is gone from the daemon" grep -qx "$(rid dangling)" "$RP/removed"
expect "reap-stale-ci-stacks: a dangling image a live lease holds is kept" grep -q "^$(rid leased) " "$RP/images"
if grep -qx "$(rid leased)" "$RP/removed" || grep -q "image rm $(rid leased)" "$RP/log"; then
	fail "reap-stale-ci-stacks: the leased image is never asked to go" "$(cat "$RP/log")"
else
	pass "reap-stale-ci-stacks: the leased image is never asked to go"
fi
expect "reap-stale-ci-stacks: a just-built dangling image is kept" grep -q "^$(rid fresh) " "$RP/images"
expect "reap-stale-ci-stacks: another repository's dangling image is not touched" grep -q "^$(rid other) " "$RP/images"
expect "reap-stale-ci-stacks: the current tagged image is kept" grep -q "^$(rid current) " "$RP/images"
expect "reap-stale-ci-stacks: dangling images are found by the label the Makefile sets" \
	grep -qx "images -q --no-trunc --filter dangling=true --filter label=ci.reap.repository=$lab" "$RP/log"
echo "$(rid dangling) $old $lab -" >>"$RP/images"
cp "$RP/images" "$RP/images.before"
run env PATH="$TMP_ROOT/reapbin:$PATH" REAP_DRY_RUN=1 "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: a dry run names what it would remove and removes nothing" 0 "dry   docker image rm $(rid dangling)"
expect "reap-stale-ci-stacks: the dry run left every image" cmp -s "$RP/images" "$RP/images.before"
expect "Makefile: the label the reaper reads is the one every integration build sets" \
	grep -q 'IT_REAP_LABEL *= ci.reap.repository=' "$ROOT/Makefile"

# --- reap-stale-ci-stacks.sh v7: the toolchain images fallback rebuilds leave
# (Codex P1: without a verified registry pull, each trusted run rebuilds the
# toolchain image with --no-cache under the same tag, and nothing removed the
# IDs it left.) Three trusted fallback rebuilds through the Makefile, on the
# stub docker above, then the reaper.
tc_tag=$(make -s --no-print-directory -C "$ROOT" toolchain-image)
tc_repo=${tc_tag%%:*}
: >"$RP/images" && : >"$RP/containers" && : >"$RP/removed" && : >"$RP/log"
echo "$(rid tc-stale-tag) $old $tc_repo ${tc_repo}:0000000000000000" >>"$RP/images"
echo "$(rid tc-fresh-tag) $new $tc_repo ${tc_repo}:1111111111111111" >>"$RP/images"
mkdir -p "$RP/tmp"
for n in 1 2 3; do
	run env -u TOOLCHAIN_VERIFIED_ID PATH="$TMP_ROOT/reapbin:$PATH" STUB_CREATED="$old" \
		make -s --no-print-directory -C "$ROOT" docker-build-toolchain GITHUB_EVENT_NAME=push RUNNER_TEMP="$RP/tmp"
	check "docker-build-toolchain: trusted fallback rebuild $n" 0 "rebuilds $tc_tag from source"
done
tc_ids=$(while read -r i _ l _; do [ "$l" != "$tc_repo" ] || echo "$i"; done <"$RP/images")
tc_last=$(cat "$RP/tmp/toolchain-image.id")
mapfile -t tc_dangling < <(while read -r i _ _ t; do [ "$t" != - ] || echo "$i"; done <"$RP/images")
expect "docker-build-toolchain: the rebuilds left two dangling IDs" test "${#tc_dangling[@]}" = 2
expect "docker-build-toolchain: every toolchain build carries the reaper's label" test "$(echo "$tc_ids" | wc -l)" = 5
# A container on the oldest dangling ID: a job still running it.
echo "running-job ${tc_dangling[0]}" >"$RP/containers"
run env PATH="$TMP_ROOT/reapbin:$PATH" "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: a toolchain ID a fallback rebuild left dangling is removed" 0 \
	"reap  dangling image ${tc_dangling[1]}" "keep  dangling image ${tc_dangling[0]} (in use: 1 container(s))" \
	"keep  image $tc_tag (the current toolchain tag)" "reap  image ${tc_repo}:0000000000000000"
expect "reap-stale-ci-stacks: the unused dangling toolchain ID is gone" grep -qx "${tc_dangling[1]}" "$RP/removed"
expect "reap-stale-ci-stacks: a toolchain ID a running container uses is kept" grep -q "^${tc_dangling[0]} " "$RP/images"
expect "reap-stale-ci-stacks: the current toolchain tag's image is kept, however old" grep -q "^$tc_last .* $tc_tag\$" "$RP/images"
expect "reap-stale-ci-stacks: an old toolchain tag no container uses is removed" grep -qx "$(rid tc-stale-tag)" "$RP/removed"
expect "reap-stale-ci-stacks: a toolchain tag made within the image age is kept" grep -q "^$(rid tc-fresh-tag) " "$RP/images"

# --- reap-stale-ci-stacks.sh v8: the secure-world image family (Codex P2: the
# Makefile labels docker-build-sw images for reaping, but the reaper scanned
# only the integration and toolchain repositories). Stub docker, images this
# test made up.
sw_tag=$(make -s --no-print-directory -C "$ROOT" sw-image)
sw_repo=${sw_tag%%:*}
: >"$RP/images" && : >"$RP/containers" && : >"$RP/removed" && : >"$RP/log"
{
	echo "$(rid sw-current) $old $sw_repo $sw_tag"
	echo "$(rid sw-stale-tag) $old $sw_repo ${sw_repo}:0000000000000000"
	echo "$(rid sw-used-tag) $old $sw_repo ${sw_repo}:2222222222222222"
	echo "$(rid sw-fresh-tag) $new $sw_repo ${sw_repo}:1111111111111111"
} >>"$RP/images"
echo "running-job $(rid sw-used-tag)" >"$RP/containers"
run env PATH="$TMP_ROOT/reapbin:$PATH" "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: the secure-world repository is scanned" 0 \
	"keep  image $sw_tag (the current secure-world tag)" "reap  image ${sw_repo}:0000000000000000"
expect "reap-stale-ci-stacks: an old secure-world tag no container uses is removed" grep -qx "$(rid sw-stale-tag)" "$RP/removed"
expect "reap-stale-ci-stacks: the current secure-world tag's image is kept, however old" grep -q "^$(rid sw-current) " "$RP/images"
expect "reap-stale-ci-stacks: a secure-world tag a container uses is kept" grep -q "^$(rid sw-used-tag) " "$RP/images"
expect "reap-stale-ci-stacks: a secure-world tag made within the image age is kept" grep -q "^$(rid sw-fresh-tag) " "$RP/images"

# --- reap-stale-ci-stacks.sh v9 (template reaper v6, ci-template v1.83.1): a
# bounded reaper. A `docker inspect` that waits on a container's lock blocked
# the reaper step past its 15-minute timeout and failed CI Gate (go-xkms runs
# 48243503866, 48242085749, 48270619089). Stub docker: one stale container
# outside compose, whose inspect blocks for 30 s under STUB_HANG.
: >"$RP/images" && : >"$RP/containers" && : >"$RP/removed" && : >"$RP/log"
echo "$(rid bound-dangling) $old ${REAP_PREFIX}it -" >"$RP/images"
t0=$SECONDS
run env PATH="$TMP_ROOT/reapbin:$PATH" STUB_CONTAINER=c-bound STUB_FINISHED="$old" STUB_HANG=1 REAP_CMD_TIMEOUT=1 \
	"$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
secs=$((SECONDS - t0))
check "reap-stale-ci-stacks: an inspect that does not answer within REAP_CMD_TIMEOUT keeps the container, with a warning, and exits 0" 0 \
	"warn  container c-bound kept (inspect failed or did not answer within 1s)"
if grep -q "^rm -v c-bound" "$RP/log"; then
	fail "reap-stale-ci-stacks: the container it could not inspect is never asked to go" "$(cat "$RP/log")"
else
	pass "reap-stale-ci-stacks: the container it could not inspect is never asked to go"
fi
expect "reap-stale-ci-stacks: the reaper ends in ${secs}s, not after the 30 s inspect" test "$secs" -lt 20
: >"$RP/log"
run env PATH="$TMP_ROOT/reapbin:$PATH" STUB_CONTAINER=c-bound STUB_FINISHED="$old" REAP_CMD_TIMEOUT=1 \
	"$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: with its inspect answering, the same container is reaped (it was eligible)" 0 "reap  container ${REAP_PREFIX}bound"
expect "reap-stale-ci-stacks: the answered container is removed" grep -qx "rm -v c-bound" "$RP/log"

echo "$(rid bound-dangling) $old ${REAP_PREFIX}it -" >"$RP/images"
: >"$RP/removed" && : >"$RP/log"
run env PATH="$TMP_ROOT/reapbin:$PATH" STUB_CONTAINER=c-bound STUB_FINISHED="$old" REAP_BUDGET=0 \
	"$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: REAP_BUDGET=0 starts nothing, warns and exits 0" 0 \
	"::warning::reaper: the 0s budget is spent; what is left goes on the next job's reap" \
	"keep  every ${REAP_PREFIX}it" "(the image lock was not free within"
expect "reap-stale-ci-stacks: a spent budget warns once" test "$(printf '%s\n' "$OUT" | grep -c 'budget is spent')" = 1
if [ -s "$RP/removed" ] || grep -qE '^(rm |create |image rm )' "$RP/log"; then
	fail "reap-stale-ci-stacks: a spent budget removes nothing and takes no image lock" "$(cat "$RP/log")"
else
	pass "reap-stale-ci-stacks: a spent budget removes nothing and takes no image lock"
fi

run env REAP_CMD_TIMEOUT=0 "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: REAP_CMD_TIMEOUT=0 is refused (exit 2)" 2 "REAP_CMD_TIMEOUT must be a positive number: 0"
run env REAP_CMD_TIMEOUT=1s "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: a REAP_CMD_TIMEOUT that is not a number is refused (exit 2)" 2 "REAP_CMD_TIMEOUT must be a positive number: 1s"
run env REAP_BUDGET=abc "$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
check "reap-stale-ci-stacks: a REAP_BUDGET that is not a number is refused (exit 2)" 2 "REAP_BUDGET must be a number: abc"

# An image's LastTagTime inspect that times out or prints nothing keeps the
# image: an empty time made date -d give today's midnight, which passed the
# age check. REAP_IMAGE_MIN_AGE=0 makes that pass at any hour of the day.
tagtime_run() { # tagtime_run [env...]: the reaper on one old, unused tagged image
	echo "$(rid tagtime) $old ${REAP_PREFIX}it ${REAP_PREFIX}it:tagtime" >"$RP/images"
	: >"$RP/containers" && : >"$RP/removed" && : >"$RP/log"
	run env PATH="$TMP_ROOT/reapbin:$PATH" REAP_IMAGE_MIN_AGE=0 REAP_CMD_TIMEOUT=1 "$@" \
		"$ROOT/scripts/reap-stale-ci-stacks.sh" "$REAP_PREFIX"
}
tagtime_run
check "reap-stale-ci-stacks: an old unused tagged image whose tag time reads is reaped (it is eligible)" 0 "reap  image ${REAP_PREFIX}it:tagtime"
tagtime_run STUB_TAGTIME=hang
check "reap-stale-ci-stacks: a LastTagTime inspect that times out keeps the image" 0 \
	"keep  image ${REAP_PREFIX}it:tagtime (image inspect gave no tag time or did not answer within 1s)"
expect "reap-stale-ci-stacks: the image whose tag-time inspect timed out is not removed" grep -q "^$(rid tagtime) " "$RP/images"
tagtime_run STUB_TAGTIME=empty
check "reap-stale-ci-stacks: a LastTagTime inspect that prints nothing keeps the image" 0 \
	"keep  image ${REAP_PREFIX}it:tagtime (image inspect gave no tag time or did not answer within 1s)"
expect "reap-stale-ci-stacks: the image whose tag-time inspect printed nothing is not removed" grep -q "^$(rid tagtime) " "$RP/images"

# --- the toolchain image requires the cpio listing -----------------------------
# (plan 204 slice 10: test/platform_image_ram_bundle_test.sh lists the RAM
# bundle's initramfs with BusyBox's cpio and fails, not skips, without it where
# REQUIRE_CPIO=1.)
toolchain_requires_cpio() {
	python3 -I -c 'import re,sys; t=open(sys.argv[1]).read(); m=re.search(r"FROM base AS toolchain\n(.*?)\n(?:FROM|\Z)", t, re.S); sys.exit(0 if m and re.search(r"^ENV REQUIRE_CPIO=1$", m.group(1), re.M) else 1)' \
		"$1"
}
expect "Dockerfile: the toolchain stage sets REQUIRE_CPIO=1" \
	toolchain_requires_cpio "$ROOT/build/docker/devcontainer/Dockerfile"
mkdir -p "$TMP_ROOT/cpio-gate"
python3 -I -c 'import sys; open(sys.argv[2], "w").write("".join(l for l in open(sys.argv[1]) if l.rstrip("\n") != "ENV REQUIRE_CPIO=1"))' \
	"$ROOT/build/docker/devcontainer/Dockerfile" "$TMP_ROOT/cpio-gate/Dockerfile"
toolchain_requires_cpio "$TMP_ROOT/cpio-gate/Dockerfile"
expect "Dockerfile: the REQUIRE_CPIO check fails a toolchain stage without it (exit 1)" test "$?" -eq 1

# --- the toolchain image carries ssh-keygen ------------------------------------
# (Codex P1: git's SSH signature checks below run ssh-keygen -Y; Alpine's
# git package does not supply it.)
expect "Dockerfile: the toolchain stage installs openssh-keygen" \
	python3 -c 'import re,sys; t=open(sys.argv[1]).read(); m=re.search(r"FROM base AS toolchain\n(.*?)\n(?:FROM|\Z)", t, re.S); sys.exit(0 if m and re.search(r"apk add [^\n]*\bopenssh-keygen\b", m.group(1)) else 1)' \
	"$ROOT/build/docker/devcontainer/Dockerfile"

# --- the toolchain image carries dtc ----------------------------------------------
# (plan 26 slice 13: a gate compiles the case-switch device-tree overlay.)
expect "Dockerfile: the toolchain stage installs dtc" \
	python3 -c 'import re,sys; t=open(sys.argv[1]).read(); m=re.search(r"FROM base AS toolchain\n(.*?)\n(?:FROM|\Z)", t, re.S); sys.exit(0 if m and re.search(r"apk add [^\n]*(?<![\w-])dtc(?![\w-])", m.group(1)) else 1)' \
	"$ROOT/build/docker/devcontainer/Dockerfile"
# The image requires the compile: REQUIRE_DTC=1 turns the case-switch test's skip
# into a failure. The negative runs the same regex on a copy without that line.
dtc_require_re='import re,sys; t=open(sys.argv[1]).read(); m=re.search(r"FROM base AS toolchain\n(.*?)\n(?:FROM|\Z)", t, re.S); sys.exit(0 if m and re.search(r"^ENV REQUIRE_DTC=1$", m.group(1), re.M) else 1)'
expect "Dockerfile: the toolchain stage sets REQUIRE_DTC=1" \
	python3 -c "$dtc_require_re" "$ROOT/build/docker/devcontainer/Dockerfile"
python3 -c 'import sys; t=open(sys.argv[1]).read().split("\n"); open(sys.argv[2], "w").write("\n".join(l for l in t if l != "ENV REQUIRE_DTC=1"))' \
	"$ROOT/build/docker/devcontainer/Dockerfile" "$TMP_ROOT/Dockerfile.no-require-dtc"
run python3 -c "$dtc_require_re" "$TMP_ROOT/Dockerfile.no-require-dtc"
check "Dockerfile: a toolchain stage without ENV REQUIRE_DTC=1 fails the REQUIRE_DTC check" 1

# --- the image carries every tool secure-world-build.sh requires ---------------
# (Codex round 3 P1: the build test runs tar -cJf, and the image had no xz.)
# A tool is covered by an `apk add` package of the same name, or by coreutils
# (sha256sum).
expect "Dockerfile: every tool scripts/secure-world-build.sh requires is installed by an apk add line" \
	python3 -I -c '
import re, sys
s = open(sys.argv[1]).read()
d = open(sys.argv[2]).read()
m = re.search(r"^for tool in ([^;\n]+); do$", s, re.M)
tools = m.group(1).split() if m else []
have = {"sha256sum"}
for l in re.findall(r"apk add (?:--no-cache )?([^\n\\&]+)", d):
    have.update(l.split())
missing = [t for t in tools if t not in have]
if not tools or missing:
    print("missing:", missing or "no tool list found")
    sys.exit(1)
' "$ROOT/scripts/secure-world-build.sh" "$ROOT/build/docker/devcontainer/Dockerfile"

# --- signatures.yml: the adoption push, against real SSH-signed git fixtures ---
# (Codex P1: the adoption merge's push has a before with no registry.) The
# step's script is taken from the workflow and run as written; it fetches
# from no origin here, so it reads only the fixture's objects.
python3 - "$ROOT/.github/workflows/signatures.yml" >"$TMP_ROOT/sigstep.sh" <<'EOF'
import sys
lines = open(sys.argv[1]).read().split("\n")
i = next(n for n, l in enumerate(lines) if "- name: Verify commit signatures" in l)
i = next(n for n in range(i, len(lines)) if lines[n].strip() == "run: |")
ind = len(lines[i]) - len(lines[i].lstrip()) + 2
out = []
for l in lines[i + 1:]:
    if l.strip() and len(l) - len(l.lstrip()) < ind:
        break
    out.append(l[ind:])
print("\n".join(out))
EOF
if [ -s "$TMP_ROOT/sigstep.sh" ]; then pass "signatures.yml: the verify step's script is extracted"; else fail "signatures.yml: the verify step's script is extracted"; fi
sr=$TMP_ROOT/sigrepo
mkdir -p "$sr"
# No skip: without ssh-keygen the fixtures cannot be made, and that fails.
if ! command -v ssh-keygen >/dev/null 2>&1; then
	fail "signatures.yml fixtures: ssh-keygen is not on PATH (the toolchain image installs openssh-keygen; outside it, install OpenSSH's ssh-keygen)"
else
ssh-keygen -q -t ed25519 -N '' -C fixture -f "$TMP_ROOT/sigkey" # a throwaway key for the fixture only
ssh-keygen -q -t ed25519 -N '' -C other -f "$TMP_ROOT/otherkey"
g() { git -C "$sr" -c user.name=Dev -c user.email=dev@example.com -c gpg.format=ssh \
	-c user.signingkey="$TMP_ROOT/${KEY:-sigkey}" -c commit.gpgsign=true "$@"; }
g init -q -b main
echo a >"$sr/README"
g add README && g commit -q -m "main before the adoption"
A=$(g rev-parse HEAD)
g checkout -q -b adopt
mkdir -p "$sr/.github"
echo "dev@example.com $(cut -d' ' -f1-2 "$TMP_ROOT/sigkey.pub")" >"$sr/.github/allowed_signers"
g add .github && g commit -q -m "ci: the signer registry"
B=$(g rev-parse HEAD)
g checkout -q main
g merge -q --no-ff -m "Merge the adoption" adopt
M=$(g rev-parse HEAD)
echo b >>"$sr/README"
g commit -q -am "after the adoption"
M2=$(g rev-parse HEAD)
# A second adoption whose registry commit the registered key did not sign.
g checkout -q -b adopt2 "$A"
mkdir -p "$sr/.github"
echo "dev@example.com $(cut -d' ' -f1-2 "$TMP_ROOT/sigkey.pub")" >"$sr/.github/allowed_signers"
g add .github && KEY=otherkey g commit -q -m "ci: the registry, signed by another key"
g checkout -q -b main2 "$A"
g merge -q --no-ff -m "Merge the second adoption" adopt2
M3=$(g rev-parse HEAD)
sig() { # sig <event> <before> <head> [base]: the step, in the fixture
	(cd "$sr" && env EVENT="$1" BEFORE="$2" HEAD_SHA="$3" BASE_SHA="${4:-}" PR="${4:+1}" REPO=o/r \
		API=http://127.0.0.1:9 GH_TOKEN= RUNNER_TEMP="$TMP_ROOT" bash "$TMP_ROOT/sigstep.sh")
}
run sig push "$A" "$M"
check "signatures.yml: the adoption push verifies against the registry its merge adds" 0 \
	"the adoption push: it adds the registry" "OK   ${B:0:12} signed by dev@example.com" "OK   ${M:0:12} signed by dev@example.com"
run sig push "$A" "$M2"
check "signatures.yml: a push whose last commit does not add the registry still fails" 1 \
	"FAIL no .github/allowed_signers at the base ${A:0:12}"
run sig push "$M" "$M2"
check "signatures.yml: a later push reads the registry at its before" 0 "registry: .github/allowed_signers at ${M:0:12}"
run sig push "$A" "$M3"
check "signatures.yml: the adoption push still fails a commit the registered key did not sign" 1 \
	"the adoption push" "FAIL $(g rev-parse adopt2 | cut -c1-12) signed by a key not in the registry"
run sig pull_request_target "" "$B" "$A"
check "signatures.yml: a pull request that adds the registry is still judged by its base's" 1 \
	"FAIL no .github/allowed_signers at the base ${A:0:12}"
fi

# --- releasability: the private pattern secret never reaches a pull_request run ---
# (Security finding on #19: ci.yml's lint step gave the secret to pull_request
# runs, which execute the pull request's own ci.yml.)
# prsecret <dir>: fails, naming the file, when a workflow in <dir> that runs on
# `pull_request` names the private pattern secret anywhere.
prsecret() {
	python3 - "$1" <<'EOF'
import glob, os, re, sys
bad = []
for p in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml")) + glob.glob(os.path.join(sys.argv[1], "*.yaml"))):
    text = open(p, encoding="utf-8").read()
    on, inon = [], False
    for l in text.split("\n"):
        if re.match(r"^['\"]?on['\"]?\s*:", l):
            inon = True
            on.append(l.split(":", 1)[1])
            continue
        if inon:
            if re.match(r"^\S", l):
                break
            on.append(l)
    trig = "\n".join(re.sub(r"#.*", "", l) for l in on)
    # \b after the name: pull_request_target does not match.
    if re.search(r"\bpull_request\b", trig) and "RELEASABILITY_PATTERNS" in text:
        bad.append(os.path.basename(p))
for b in bad:
    print("runs on pull_request and names the private pattern secret: " + b)
sys.exit(1 if bad else 0)
EOF
}
run prsecret "$ROOT/.github/workflows"
check "releasability: no workflow that runs on pull_request names the private pattern secret" 0
wfo=$TMP_ROOT/wf-old
mkdir -p "$wfo"
cp "$ROOT/.github/workflows/"*.yml "$wfo/"
# The old ci.yml's lint step, in one line.
# shellcheck disable=SC2016 # a workflow expression, not a shell one
printf '          RELEASABILITY_PATTERNS: ${{ secrets.RELEASABILITY_PATTERNS }}\n' >>"$wfo/ci.yml"
run prsecret "$wfo"
check "releasability: the check fails a ci.yml that hands the secret to a pull_request run" 1 \
	"runs on pull_request and names the private pattern secret: ci.yml"
# relenv <dir>: the secret lives in the `releasability` environment, whose
# branch policy is main alone (Codex finding on #19: a repository-scope secret
# is open to any same-repo pull_request run). Fails, naming the file and job,
# when a job that names the secret declares no `environment: releasability`,
# or when a workflow that runs on `pull_request` declares that environment.
relenv() {
	python3 - "$1" <<'EOF'
import glob, os, re, sys
envre = re.compile(r"^\s+environment:\s*(?:\n\s+name:\s*)?['\"]?releasability['\"]?\s*$", re.M)
bad = []
for p in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml")) + glob.glob(os.path.join(sys.argv[1], "*.yaml"))):
    name = os.path.basename(p)
    lines = [re.sub(r"\s+#.*$|^\s*#.*$", "", l) for l in open(p, encoding="utf-8").read().split("\n")]
    on, inon = [], False
    for l in lines:
        if re.match(r"^['\"]?on['\"]?\s*:", l):
            inon = True
            on.append(l.split(":", 1)[1])
            continue
        if inon:
            if re.match(r"^\S", l):
                break
            on.append(l)
    if re.search(r"\bpull_request\b", "\n".join(on)) and envre.search("\n".join(lines)):
        bad.append("runs on pull_request and declares the releasability environment: " + name)
    jobs, job, injobs = {}, None, False
    for l in lines:
        if re.match(r"^jobs:\s*$", l):
            injobs = True
            continue
        if injobs and re.match(r"^\S", l):
            injobs = False
        if not injobs:
            continue
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", l)
        if m:
            job = m.group(1)
            jobs[job] = []
        elif job:
            jobs[job].append(l)
    for job, body in jobs.items():
        text = "\n".join(body)
        if "secrets.RELEASABILITY_PATTERNS" in text and not envre.search(text):
            bad.append("names the private pattern secret without the releasability environment: " + name + " " + job)
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
EOF
}
run relenv "$ROOT/.github/workflows"
check "releasability: every job naming the secret uses the releasability environment, and no pull_request workflow does" 0
wfe=$TMP_ROOT/wf-env
mkdir -p "$wfe"
cp "$ROOT/.github/workflows/"*.yml "$wfe/"
# The slice-20 releasability job: the secret, no environment.
sed -i '/^    environment: releasability$/d' "$wfe/releasability.yml"
run relenv "$wfe"
check "releasability: the check fails a job that names the secret without the environment" 1 \
	"names the private pattern secret without the releasability environment: releasability.yml releasability"
cp "$ROOT/.github/workflows/releasability.yml" "$wfe/releasability.yml"
printf 'on:\n  pull_request:\njobs:\n  x:\n    runs-on: ubuntu-latest\n    environment: releasability\n    steps:\n      - run: "true"\n' >"$wfe/prenv.yml"
run relenv "$wfe"
check "releasability: the check fails a pull_request workflow that declares the environment" 1 \
	"runs on pull_request and declares the releasability environment: prenv.yml"
rel=$ROOT/.github/workflows/releasability.yml
relon=$(sed -n '/^on:/,/^[^ o]/p' "$rel")
relevents() { [[ "$relon" == *pull_request_target:* && "$relon" == *push:* && "$relon" == *"  workflow_dispatch:"* && "$relon" != *" pull_request:"* ]]; }
# #347: the secret is never handed to a merge-queue run; ci.yml reads the
# scans of the queue commit's parents instead.
relnomq() { [[ "$relon" != *merge_group* ]]; }
expect "releasability.yml: it has no merge_group trigger" relnomq
relmqsecret() { # no workflow that runs on merge_group names the secret
	local f bad=0
	for f in "$ROOT"/.github/workflows/*.yml; do
		if grep -qE '^  merge_group:' "$f" && grep -q 'RELEASABILITY_PATTERNS' "$f"; then
			echo "names the private pattern secret and runs on merge_group: ${f##*/}"
			bad=1
		fi
	done
	return "$bad"
}
expect "releasability: no workflow that runs on merge_group names the private pattern secret" relmqsecret
cinosecret() { ! grep -q RELEASABILITY_PATTERNS "$ROOT/.github/workflows/ci.yml"; }
expect "ci.yml: no job reads the private pattern secret" cinosecret
expect "releasability.yml: it runs on pull_request_target, push and workflow_dispatch only" relevents
# shellcheck disable=SC2016 # workflow expressions, not shell ones
{
	relsecret='RELEASABILITY_PATTERNS: ${{ secrets.RELEASABILITY_PATTERNS }}'
	relref='ref: ${{ (github.event_name == '"'push'"' || github.event_name == '"'workflow_dispatch'"') && github.sha || github.event.pull_request.base.ref }}'
	relgroup='group: ${{ github.workflow }}-${{ github.event_name }}-${{ github.event.pull_request.number || github.sha }}'
	relrefenv='REF: ${{ github.ref }}'
	gateline='check releasability "${{ needs.releasability.result }}" always'
}
expect "releasability.yml: it holds the private pattern secret" grep -qF "$relsecret" "$rel"
expect "releasability.yml: it has one checkout" test "$(grep -c 'uses: actions/checkout@' "$rel")" = 1
expect "releasability.yml: the checkout is the base (or the pushed or dispatched commit of main)" grep -qF "$relref" "$rel"
expect "releasability.yml: a dispatched scan and a push scan of one commit never cancel each other" grep -qF "$relgroup" "$rel"
expect "releasability.yml: the step reads the run's ref" grep -qF "$relrefenv" "$rel"
expect "releasability.yml: the checkout does not persist its token" grep -qF 'persist-credentials: false' "$rel"
relnohead() { ! grep -nE 'head_ref|ref: .*pull_request\.head|git (checkout|switch|worktree)|\bmake |\bgo (build|test|run)' "$rel"; }
expect "releasability.yml: it never checks out, builds or runs the head" relnohead
expect "ci.yml: CI Gate needs the releasability job" \
	grep -qE '^    needs: \[[^]]*\breleasability\b' "$ROOT/.github/workflows/ci.yml"
expect "ci.yml: CI Gate requires the releasability job on every event, never skipped" \
	grep -qF "$gateline" "$ROOT/.github/workflows/ci.yml"

# stepscript <workflow> <step name> <out>: a step's run script, as written.
stepscript() {
	python3 - "$1" "$2" >"$3" <<'EOF'
import sys
lines = open(sys.argv[1]).read().split("\n")
i = next(n for n, l in enumerate(lines) if l.strip() == "- name: " + sys.argv[2])
i = next(n for n in range(i, len(lines)) if lines[n].strip() == "run: |")
ind = len(lines[i]) - len(lines[i].lstrip()) + 2
out = []
for l in lines[i + 1:]:
    if l.strip() and len(l) - len(l.lstrip()) < ind:
        break
    out.append(l[ind:])
print("\n".join(out))
EOF
}

# The scan, against a git fixture. It reads the named commit's tree, not the
# working tree, and prints path and line, never the value.
stepscript "$rel" "Releasability (private patterns)" "$TMP_ROOT/relstep.sh"
expect "releasability.yml: the scan step's script is extracted" test -s "$TMP_ROOT/relstep.sh"
rr=$TMP_ROOT/relrepo
mkdir -p "$rr"
rg() { git -C "$rr" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
rg init -q -b main
printf 'nothing here\n' >"$rr/clean.txt"
rg add -A && rg commit -qm clean
RC0=$(rg rev-parse HEAD)
printf 'see host-17.corp.example\n' >"$rr/bad.txt"
rg add -A && rg commit -qm bad
RBAD=$(rg rev-parse HEAD)
rg rm -q bad.txt
printf 'see host-17.corp.example (lab-string-ok: a fixture)\n' >"$rr/waived.txt"
rg add -A && rg commit -qm waived
RWAIVED=$(rg rev-parse HEAD)
# A waiver-shaped file name waives nothing: the waiver is read from the
# matched line's text only (Codex finding on #19).
rg rm -q waived.txt
printf 'see host-17.corp.example\n' >"$rr/lab-string-ok: a name.txt"
rg add -A && rg commit -qm named
RNAMED=$(rg rev-parse HEAD)
rg checkout -q "$RBAD"
relpat=$(printf '# fixture\nlab-host\thost-[0-9]+\\.corp\\.example\n')
rel() { # rel <event> <head> [head repo]: the step in the fixture, the pattern secret from $relpat
	(cd "$rr" && env RELEASABILITY_PATTERNS="$relpat" EVENT="$1" PR=7 HEAD_SHA="$2" HEAD_REPO="${3:-o/r}" REPO=o/r REF="${relrefv-refs/heads/main}" \
		bash "$TMP_ROOT/relstep.sh")
}
novalue() { # novalue <name>: the last output holds no matched value
	if [[ "$OUT" == *host-17* ]]; then fail "$1" "the matched value is printed: $OUT"; else pass "$1"; fi
}
run rel push "$RBAD"
check "releasability.yml: a match fails, path and line printed" 1 "match: bad.txt:1"
novalue "releasability.yml: a match is printed without its value"
run rel pull_request_target "$RBAD"
check "releasability.yml: a pull request's head is scanned as objects" 1 "match: bad.txt:1"
run rel push "$RC0"
check "releasability.yml: the named commit's tree is scanned, not the checkout" 0 "1 private patterns, 0 matches, 0 waived"
run rel push "$RWAIVED"
check "releasability.yml: a line with the lab-string-ok waiver passes, listed" 0 "waived: waived.txt:1" "0 matches, 1 waived"
novalue "releasability.yml: a waived line is printed without its value"
run rel push "$RNAMED"
check "releasability.yml: a waiver-shaped file name does not waive its contents" 1 "match: lab-string-ok:" "a\\ name.txt:1"
novalue "releasability.yml: a match under a waiver-shaped name is printed without its value"
run rel pull_request_target "$RBAD" fork/r
check "releasability.yml: a fork's pull request fails unscanned" 1 "a pull request from a fork is not scanned"
relpat_keep=$relpat
relpat=
run rel push "$RC0"
check "releasability.yml: an absent secret fails, on a push" 1 "the private pattern secret is not set"
relpat=$(printf 'lab-host host-17\n')
run rel push "$RC0"
check "releasability.yml: a line without a tab fails by its number" 1 "pattern line 1 is not class<TAB>regex"
novalue "releasability.yml: a malformed pattern line is not printed"
relpat=$(printf 'secret-host\thost\n')
run rel push "$RC0"
check "releasability.yml: an unknown class fails" 1 "pattern line 1 has an unknown class"
relpat=$relpat_keep
run rel push 0123456789abcdef0123456789abcdef01234567
check "releasability.yml: a head that cannot be read fails" 1 "cannot be read"
# workflow_dispatch (#347): a scan of main run by hand scans its own commit as
# push does; on any other ref it fails before reading the patterns.
run rel workflow_dispatch "$RBAD"
check "releasability.yml: a dispatched scan of main fails on a match, as push does" 1 "match: bad.txt:1"
novalue "releasability.yml: a dispatched scan prints a match without its value"
relunscanned() { [[ "$OUT" != *"private patterns, "* && "$OUT" != *releasability-scan* ]]; }
for relrefv in refs/heads/topic refs/tags/main refs/pull/7/merge ''; do
	run rel workflow_dispatch "$RC0"
	check "releasability.yml: a dispatched scan on '$relrefv' (not main) fails" 1 "a dispatched scan runs on main only, not on '$relrefv'"
	expect "releasability.yml: a dispatched scan on '$relrefv' scans nothing and publishes no digest" relunscanned
done
unset relrefv
relpat_keep=$relpat
relpat=
run rel workflow_dispatch "$RC0"
check "releasability.yml: an absent secret fails, on a dispatched scan" 1 "the private pattern secret is not set"
expect "releasability.yml: a dispatched scan without the secret publishes no digest" relunscanned
relpat=$relpat_keep
# The scan's digest, for ci.yml's merge_group gate: patterns (a PBKDF2, never
# the patterns), the script, and the checkout's .gitattributes files.
reldg() { sed -n 's/^::notice title=releasability-scan:://p' <<<"$OUT"; }
# attrsdigest < <ls-tree -r -z>: the sha256 of its .gitattributes entries,
# each with its NUL, taken apart from the workflows' bash (and from any grep).
attrsdigest() {
	python3 -I -c 'import re, sys; sys.stdout.buffer.write(b"".join(r + b"\0" for r in sys.stdin.buffer.read().split(b"\0") if re.search(rb"[\t/]\.gitattributes\Z", r)))' |
		sha256sum | cut -c1-64
}
relattrs() { git -C "$rr" ls-tree -r -z HEAD | attrsdigest; }
run rel push "$RC0"
reld1=$(reldg)
expect "releasability.yml: the scan publishes its digest" \
	grep -qxE "patterns=[0-9a-f]{64} code=[0-9a-f]{64} attrs=$(relattrs)" <<<"$reld1"
novalue "releasability.yml: the digest holds no pattern"
relsha=$(printf 'host-[0-9]+\\.corp\\.example\n' | sha256sum | cut -c1-64)
if [[ "$reld1" == *"$relsha"* ]]; then fail "releasability.yml: the pattern digest is not a plain sha256" "$reld1"; else pass "releasability.yml: the pattern digest is not a plain sha256"; fi
run rel pull_request_target "$RC0"
expect "releasability.yml: one pattern set, script and checkout give one digest" test "$(reldg)" = "$reld1"
run rel workflow_dispatch "$RC0"
check "releasability.yml: a dispatched scan of main passes a clean commit" 0 "1 private patterns, 0 matches, 0 waived"
expect "releasability.yml: a dispatched scan publishes the push scan's digest" test "$(reldg)" = "$reld1"
relpat=$(printf 'lab-host\thost-[0-9]+\\.corp\\.example\nlab-host\tother\n')
run rel push "$RC0"
reld2=$(reldg)
expect "releasability.yml: another pattern set gives another pattern digest, the same script digest" \
	test "${reld2%% *}" != "${reld1%% *}" -a "${reld2#* }" = "${reld1#* }"
relpat=$relpat_keep
printf '*.txt -diff\n' >"$rr/.gitattributes"
rg add -A && rg commit -qm attrs
run rel push "$RC0"
reld3=$(reldg)
expect "releasability.yml: the checkout's .gitattributes files are in the digest" \
	test "${reld3##* }" = "attrs=$(relattrs)" -a "${reld3##* }" != "${reld1##* }"
# The devcontainer image's BusyBox has no -z for grep ("grep: unrecognized
# option: z", exit 2). With a -z-refusing grep first on PATH, the scan
# publishes the digest it publishes with GNU grep.
nozgrep=$TMP_ROOT/nozgrep
mkdir -p "$nozgrep"
# shellcheck disable=SC2016 # the shim's text
printf '#!/usr/bin/env bash\nfor a in "$@"; do case $a in --null-data | -z* | -[!-]*z*) echo "grep: unrecognized option: z" >&2; exit 2 ;; esac; done\nexec %q "$@"\n' \
	"$(command -v grep)" >"$nozgrep/grep"
chmod +x "$nozgrep/grep"
nozgrepon() { PATH="$nozgrep:$PATH" "$@"; } # nozgrepon <cmd>...: <cmd> with that grep
nozrefuses() { printf 'a\0' | nozgrepon grep -z a >/dev/null 2>&1; test $? -eq 2 && nozgrepon grep -q a <<<a; }
expect "test shim: the -z-refusing grep exits 2 on -z, as BusyBox's does, and runs any other grep" nozrefuses
run nozgrepon rel push "$RC0"
reld4=$(reldg)
expect "releasability.yml: a -z-refusing grep (BusyBox) changes no digest" test -n "$reld3" -a "$reld4" = "$reld3"
rg checkout -q "$RBAD"

# ci.yml's releasability job, against a stub forge API: it needs the scan's
# own status, from pull_request_target, success and the newest of its context.
# REL_GATE_CI_YML: another ci.yml's gate to run the fixtures against (see
# test/rel_fixtures_at.sh); REL_FIXTURE_LOG: where fx logs each fixture's code.
stepscript "${REL_GATE_CI_YML:-$ROOT/.github/workflows/ci.yml}" "Read the head commit's Releasability status" "$TMP_ROOT/relgate.sh"
fx() { # fx <fixture> <cmd...>: run, and log "<rc> <fixture>" to $REL_FIXTURE_LOG when set
	local id=$1
	shift
	run "$@"
	[ -z "${REL_FIXTURE_LOG:-}" ] || printf '%s %s\n' "$RC" "$id" >>"$REL_FIXTURE_LOG"
}
expect "ci.yml: the releasability job's script is extracted" test -s "$TMP_ROOT/relgate.sh"
rstub=$TMP_ROOT/relstub
mkdir -p "$rstub"
cat >"$rstub/curl" <<'EOF'
#!/usr/bin/env bash
# Writes a line of $REL_JSON to -o, prints a word of $REL_CODE for -w, logs the
# URL and headers. Each read takes the next line and word; the last one stays.
out= url=
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out=$2; shift 2 ;;
	-H) cat -- "${2#@}" >>"$REL_LOG" 2>/dev/null || printf '%s\n' "$2" >>"$REL_LOG"; shift 2 ;;
	-w | --max-time) shift 2 ;;
	-*) shift ;;
	*) url=$1; printf 'url %s\n' "$1" >>"$REL_LOG"; shift ;;
	esac
done
# The base's releasability.yml: $REL_BASE_CODE (200 present, 404 absent).
case $url in
*/contents/*) printf '%s' "${REL_BASE_CODE:-200}"; exit 0 ;;
esac
n=$(grep -c '^url .*/commits/' "$REL_LOG")
mapfile -t js <<<"$REL_JSON"
read -r -a cs <<<"${REL_CODE:-200}"
[ "$n" -le "${#js[@]}" ] && j=${js[n - 1]} || j=${js[${#js[@]} - 1]}
[ "$n" -le "${#cs[@]}" ] && c=${cs[n - 1]} || c=${cs[${#cs[@]} - 1]}
[ -z "$out" ] || printf '%s' "$j" >"$out"
printf '%s' "$c"
EOF
# The poll's sleep, logged and not slept.
# shellcheck disable=SC2016 # the stub's own expansions
printf '#!/usr/bin/env bash\nprintf "sleep %%s\\n" "$*" >>"$REL_LOG"\n' >"$rstub/sleep"
chmod +x "$rstub/curl" "$rstub/sleep"
H=0123456789abcdef0123456789abcdef01234567
B=fedcba9876543210fedcba9876543210fedcba98
relgate() { # relgate <event> <json, a line per read> [code, a word per read] [server]
	: >"$TMP_ROOT/relgate.log"
	env PATH="$rstub:$PATH" REL_JSON="$2" REL_CODE="${3:-200}" REL_BASE_CODE="${relbase:-200}" REL_LOG="$TMP_ROOT/relgate.log" EVENT="$1" \
		SERVER="${4:-https://forge.example}" HEAD_SHA="$H" BASE_SHA="$B" REPO_API=https://forge.example/api/v1/repos/o/r \
		GH_API=https://api.github.example/repos/o/r JOB_TOKEN=tok-not-printed RUNNER_TEMP="$TMP_ROOT" \
		REL_WAIT_SECONDS="${relwait-30}" REL_POLL_SECONDS="${relpoll-10}" \
		bash "$TMP_ROOT/relgate.sh"
}
st() { printf '{"id":%s,"context":"Releasability / Releasability (%s)","status":"%s"}' "$1" "$2" "$3"; }
run relgate pull_request "[$(st 5 pull_request_target success)]"
check "ci.yml releasability: a pull request passes on the scan's success" 0 \
	"OK   Releasability / Releasability (pull_request_target): success on ${H:0:12}"
expect "ci.yml releasability: it reads the head commit's statuses" \
	grep -qxF "url https://forge.example/api/v1/repos/o/r/commits/$H/statuses?sort=recentupdate&limit=50" "$TMP_ROOT/relgate.log"
expect "ci.yml releasability: the token reaches curl as a header" grep -qxF "Authorization: token tok-not-printed" "$TMP_ROOT/relgate.log"
if [[ "$OUT" == *tok-not-printed* ]]; then fail "ci.yml releasability: the token is not printed" "$OUT"; else pass "ci.yml releasability: the token is not printed"; fi
run relgate pull_request "[$(st 5 pull_request success)]"
check "ci.yml releasability: a status from a pull_request run does not count" 1 "(pull_request_target): 'none'"
run relgate pull_request "[$(st 5 pull_request_target success),$(st 9 pull_request_target pending)]"
check "ci.yml releasability: the newest status decides (a re-run still in progress at the deadline fails)" 1 "'pending' on ${H:0:12} after the 30s deadline"
run relgate pull_request "[$(st 9 pull_request_target failure),$(st 5 pull_request_target success)]"
check "ci.yml releasability: a failed scan fails, whatever the order" 1 "'failure'"
run relgate push "[$(st 3 push success)]"
check "ci.yml releasability: a push reads the push scan" 0 "OK   Releasability / Releasability (push)"
run relgate schedule "[$(st 3 pull_request_target success)]"
check "ci.yml releasability: a schedule run needs the push scan of its commit" 1 "(push): 'none'"
run relgate pull_request "[]" 404
check "ci.yml releasability: an unreadable API fails closed" 1 "cannot be read"
run relgate push '{"check_runs":[{"id":2,"name":"Releasability","status":"completed","conclusion":"success"}]}' 200 https://github.com
check "ci.yml releasability: the github.com mirror reads the check run" 0 "OK   Releasability: success"
# A scan that has not ended is read again up to the deadline; any other state
# decides at once.
relpolls() { # relpolls <reads> <sleeps>: the last relgate's, each sleep the 10s interval
	[ "$(grep -c '^url .*/commits/' "$TMP_ROOT/relgate.log") $(grep -c '^sleep ' "$TMP_ROOT/relgate.log") $(grep -cx 'sleep 10' "$TMP_ROOT/relgate.log")" = "$1 $2 $2" ]
}
cr() { printf '{"check_runs":[{"id":7,"name":"Releasability","status":"%s","conclusion":%s}]}' "$1" "$2"; } # cr <status> <conclusion>
crnone='{"check_runs":[]}'
for ev in push pull_request; do
	run relgate "$ev" "$(cr queued null)"$'\n'"$(cr completed '"success"')" 200 https://github.com
	check "ci.yml releasability: $ev: a queued scan that then succeeds passes" 0 \
		"Releasability: 'queued' on ${H:0:12}; waiting up to 30s (every 10s)" "OK   Releasability: success on ${H:0:12}"
	expect "ci.yml releasability: $ev: it stops polling once the scan succeeds" relpolls 2 1
	run relgate "$ev" "$(cr queued null)"$'\n'"$(cr completed '"failure"')" 200 https://github.com
	check "ci.yml releasability: $ev: a queued scan that then fails fails" 1 "FAIL Releasability: 'failure' on ${H:0:12}"
	expect "ci.yml releasability: $ev: it stops polling once the scan fails" relpolls 2 1
	run relgate "$ev" "$crnone"$'\n'"$(cr completed '"success"')" 200 https://github.com
	check "ci.yml releasability: $ev: no scan yet, then a success passes" 0 "OK   Releasability: success on ${H:0:12}"
	expect "ci.yml releasability: $ev: a scan not yet found is waited for" relpolls 2 1
	for state in queued in_progress waiting requested pending; do
		run relgate "$ev" "$(cr "$state" null)" 200 https://github.com
		check "ci.yml releasability: $ev: a scan still $state at the deadline fails and is named" 1 \
			"FAIL Releasability: '$state' on ${H:0:12} after the 30s deadline"
		expect "ci.yml releasability: $ev: a scan still $state is read 4 times over 30s" relpolls 4 3
	done
	run relgate "$ev" "$crnone"$'\n'"$(cr queued null)"$'\n'"$(cr in_progress null)" 200 https://github.com
	check "ci.yml releasability: $ev: the deadline names the last state read" 1 "'in_progress' on ${H:0:12} after the 30s deadline"
	run relgate "$ev" 'not json' 200 https://github.com
	check "ci.yml releasability: $ev: a reply that does not parse fails" 1 "FAIL Releasability: 'unreadable' on ${H:0:12}"
	expect "ci.yml releasability: $ev: a reply that does not parse is not waited for" relpolls 1 0
	run relgate "$ev" "$crnone" 500 https://github.com
	check "ci.yml releasability: $ev: a reply other than 200 fails" 1 "FAIL the check runs of ${H:0:12} cannot be read"
	expect "ci.yml releasability: $ev: a reply other than 200 is not waited for" relpolls 1 0
	run relgate "$ev" "$(cr queued null)" "200 500" https://github.com
	check "ci.yml releasability: $ev: a reply other than 200 while waiting fails" 1 "FAIL the check runs of ${H:0:12} cannot be read"
	expect "ci.yml releasability: $ev: a reply other than 200 ends the wait" relpolls 2 1
	run relgate "$ev" "$(cr completed '"cancelled"')" 200 https://github.com
	check "ci.yml releasability: $ev: a cancelled scan fails" 1 "FAIL Releasability: 'cancelled' on ${H:0:12}"
	expect "ci.yml releasability: $ev: a cancelled scan is not waited for" relpolls 1 0
	relpoll=0 run relgate "$ev" "$(cr queued null)" 200 https://github.com
	check "ci.yml releasability: $ev: a poll interval of 0 fails" 1 "FAIL REL_POLL_SECONDS must be at least 1"
	relwait=10m run relgate "$ev" "$(cr queued null)" 200 https://github.com
	check "ci.yml releasability: $ev: a deadline not in whole seconds fails" 1 "must be whole seconds"
done
run relgate pull_request "[$(st 5 pull_request_target pending)]"$'\n'"[$(st 6 pull_request_target success)]"
check "ci.yml releasability: a pending commit status that then succeeds passes" 0 \
	"OK   Releasability / Releasability (pull_request_target): success on ${H:0:12}"
expect "ci.yml releasability: a pending commit status is waited for" relpolls 2 1
# The requirement follows the base commit's releasability.yml (Codex finding
# on #19): a base without it is the bootstrap and passes with a notice; a base
# with it needs the status, whatever the pull request's head holds.
relbase=404
run relgate pull_request "[]"
check "ci.yml releasability: no releasability.yml at the base passes as the bootstrap" 0 "::notice::bootstrap:" "OK   bootstrap: no releasability.yml at ${B:0:12}"
expect "ci.yml releasability: the base's file is read at the base commit through the API" \
	grep -qxF "url https://forge.example/api/v1/repos/o/r/contents/.github/workflows/releasability.yml?ref=$B" "$TMP_ROOT/relgate.log"
expect "ci.yml releasability: the base's file is read with the token as a header" grep -qxF "Authorization: token tok-not-printed" "$TMP_ROOT/relgate.log"
relbase=200
run relgate pull_request "[]"
check "ci.yml releasability: releasability.yml at the base and no status fails" 1 "(pull_request_target): 'none'"
# The head is never read for the file: a pull request whose head deletes it
# still needs the status, since only the base commit is asked.
if grep -qF "ref=$H" "$TMP_ROOT/relgate.log"; then
	fail "ci.yml releasability: a head that deletes releasability.yml does not lift the requirement" "the head was read: $(cat "$TMP_ROOT/relgate.log")"
else
	pass "ci.yml releasability: a head that deletes releasability.yml does not lift the requirement"
fi
relbase=500
run relgate pull_request "[$(st 5 pull_request_target success)]"
check "ci.yml releasability: an unreadable base fails closed" 1 "cannot be read ('500')"
relbase=404
run relgate push "[]" 200 https://github.com
check "ci.yml releasability: the github.com mirror reads the base's file too" 0 "OK   bootstrap"
expect "ci.yml releasability: the github.com mirror asks its contents API" \
	grep -qxF "url https://api.github.example/repos/o/r/contents/.github/workflows/releasability.yml?ref=$B" "$TMP_ROOT/relgate.log"
relbase=

# merge_group (#347: the queue ejected #366 on 'none'). No scan runs on a
# queue commit; the job proves each queue commit, down to the base, is the
# clean merge of its parent and its pull request's head, and needs the
# head's pull_request_target scan and the base's push scan. The fixture:
# real commits shaped as GitHub's queue makes them, and a stub API routed by
# URL.
mq=$TMP_ROOT/mqrepo
mkdir -p "$mq"
mg() { git -C "$mq" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
mg init -q -b main
printf 'one\ntwo\nthree\n' >"$mq/a.txt"
mg add -A && mg commit -qm root
MR0=$(mg rev-parse HEAD)
printf 'one\ntwo\nthree, on main\n' >"$mq/a.txt"
mg commit -qam main
MB=$(mg rev-parse HEAD)
# #11 adds a file, from before main's change: each path of the merge is one
# side's.
mg checkout -q -b pr11 "$MR0"
printf 'eleven\n' >"$mq/k.txt"
mg add -A && mg commit -qm pr11
MH11=$(mg rev-parse HEAD)
# #12 is queued behind #11.
mg checkout -q -b pr12 "$MB"
printf 'twelve\n' >"$mq/b.txt"
mg add -A && mg commit -qm pr12
MH12=$(mg rev-parse HEAD)
# #13 conflicts with main.
mg checkout -q -b pr13 "$MR0"
printf 'one\ntwo\nthree, on 13\n' >"$mq/a.txt"
mg commit -qam pr13
MH13=$(mg rev-parse HEAD)
mt() { mg merge-tree --write-tree --no-messages "$1" "$2"; }
sq() { mg commit-tree -m queue -p "$1" "$(mt "$1" "$2")"; } # sq <parent> <head>: a squash queue commit
M11=$(sq "$MB" "$MH11")
M12=$(sq "$M11" "$MH12")
MMERGE=$(mg commit-tree -m queue -p "$MB" -p "$MH11" "$(mt "$MB" "$MH11")")
MWRONG2=$(mg commit-tree -m queue -p "$MB" -p "$MH12" "$(mt "$MB" "$MH11")")
MOCTO=$(mg commit-tree -m queue -p "$MB" -p "$MH11" -p "$MH12" "$(mt "$MB" "$MH11")")
M13=$(mg commit-tree -m queue -p "$MB" "$(mg rev-parse "$MB^{tree}")")
# A queue commit holding a file neither side has.
mg checkout -q --detach "$M11"
printf 'not in either side\n' >"$mq/extra.txt"
mg add -A && mg commit -qm extra
MEXTRA=$(mg commit-tree -m queue -p "$MB" "$(mg rev-parse 'HEAD^{tree}')")
mg checkout -q main
mqstub=$TMP_ROOT/mqstub
mqr=$TMP_ROOT/mqroutes
mkdir -p "$mqstub" "$mqr"
cat >"$mqstub/curl" <<'EOF'
#!/usr/bin/env bash
# Replies by URL from $MQ_ROUTES/<route>, one "<code> <json>" per line, each
# read taking the first; the last one stays. No route: 404. Logs the URL.
out= url=
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out=$2; shift 2 ;;
	-H) cat -- "${2#@}" >>"$REL_LOG" 2>/dev/null || printf '%s\n' "$2" >>"$REL_LOG"; shift 2 ;;
	-w | --max-time) shift 2 ;;
	-*) shift ;;
	*) url=$1; printf 'url %s\n' "$1" >>"$REL_LOG"; shift ;;
	esac
done
case $url in
*/contents/*) printf '%s' "${REL_BASE_CODE:-200}"; exit 0 ;;
*/git/matching-refs/heads/gh-readonly-queue/main/) r=refs ;;
*/pulls/*) r=pull-${url##*/} ;;
*/actions/workflows/releasability.yml/runs\?head_sha=*) q=${url#*head_sha=}; r=runs-${q%%&*}-${q#*event=}; r=${r%%&*} ;;
*/actions/runs/*/attempts/*/jobs\?per_page=100) q=${url%/jobs\?*}; a=${q##*/}; q=${q%/attempts/*}; r=jobs-${q##*/}-$a ;;
# The run's jobs, as an older gate read them: GitHub serves the newest
# attempt, here the one the last runs reply named for that run.
*/actions/runs/*/jobs\?per_page=100) q=${url%/jobs\?*}; q=${q##*/}; a=$(cat "$MQ_ROUTES/att-$q" 2>/dev/null) || a=1
	[[ $a =~ ^[1-9][0-9]*$ ]] || a=1
	r=jobs-$q-$a ;;
*/check-runs/*/annotations\?per_page=100) q=${url%/annotations\?*}; r=ann-${q##*/} ;;
*) r=none ;;
esac
f=$MQ_ROUTES/$r
# No dispatched scan of main unless a case routes one.
case $r in runs-*-workflow_dispatch) [ -f "$f" ] || printf '200 {"workflow_runs":[]}\n' >"$f" ;; esac
[ -f "$f" ] || { printf '404'; exit 0; }
line=$(head -n 1 "$f")
if [ "$(wc -l <"$f")" -gt 1 ]; then
	tail -n +2 "$f" >"$f.t" && mv "$f.t" "$f"
fi
[ -z "$out" ] || printf '%s' "${line#* }" >"$out"
case $r in
runs-*)
	printf '%s' "${line#* }" | jq -r '.workflow_runs[]? | "\(.id) \(.run_attempt)"' 2>/dev/null |
		while read -r i a; do [[ $i =~ ^[0-9]+$ ]] && printf '%s' "$a" >"$MQ_ROUTES/att-$i"; done
	;;
esac
printf '%s' "${line%% *}"
EOF
chmod +x "$mqstub/curl"
# The poll's sleep, logged and not slept.
# shellcheck disable=SC2016 # the stub's own expansions
printf '#!/usr/bin/env bash\nprintf "sleep %%s\\n" "$*" >>"$REL_LOG"\n' >"$mqstub/sleep"
chmod +x "$mqstub/sleep"
route() { local f=$mqr/$1; shift; printf '%s\n' "$@" >"$f"; } # route <name> <reply>...
pull() { printf '200 {"number":%s,"head":{"sha":"%s","repo":{"full_name":"%s"}}}' "$1" "$2" "${3:-o/r}"; }
qref() { printf '{"ref":"refs/heads/gh-readonly-queue/main/pr-%s-%s","object":{"sha":"%s"}}' "$1" "$2" "$3"; }
wr() { # wr <sha> <event> [<id> <status> <conclusion>]...: a runs reply, each run at attempt $wratt (1), on branch $wrbranch (main)
	local s=$1 e=$2 sep='' runs=''
	shift 2
	while [ $# -ge 3 ]; do
		runs+="$sep{\"id\":$1,\"run_attempt\":${wratt:-1},\"head_sha\":\"$s\",\"head_branch\":\"${wrbranch:-main}\",\"event\":\"$e\",\"path\":\"${wrpath:-.github/workflows/releasability.yml}\",\"status\":\"$2\",\"conclusion\":$3}"
		sep=, && shift 3
	done
	printf '200 {"workflow_runs":[%s]}' "$runs"
}
ok() { wr "$1" "$2" 5 completed '"success"'; }
# The scans' digests, read from the run attempt's one Releasability job (id
# run * 10 + attempt) and that job's annotations.
mqattrs() { git -C "$mq" ls-tree -r -z "$1" | attrsdigest; }
mqdg() { printf 'patterns=%064d code=%064d attrs=%s' "$1" "$2" "${3:-$(mqattrs "$MDB")}"; } # mqdg <p> <c> [attrs]
scanroute() { # scanroute <run id> <attempt> <annotations reply> [job conclusion]
	local j=$(($1 * 10 + $2))
	route "jobs-$1-$2" "200 {\"jobs\":[{\"id\":$j,\"name\":\"Releasability\",\"status\":\"completed\",\"conclusion\":\"${4:-success}\"}]}"
	route "ann-$j" "$3"
}
note() { printf '200 [{"title":"releasability-scan","message":"%s","annotation_level":"notice"}]' "$1"; }
mqreset() { # #11 queued alone on main, both scans successful
	rm -f "${mqr:?}"/*
	route refs "200 [$(qref 11 "$MB" "$M11")]"
	route pull-11 "$(pull 11 "$MH11")"
	route "runs-$MH11-pull_request_target" "$(ok "$MH11" pull_request_target)"
	route "runs-$MB-push" "$(ok "$MB" push)"
	scanroute 5 1 "$(note "$(mqdg 1 2 "$(mqattrs "$MB")")")"
}
mqgate() { # mqgate <queue commit> <pr> [server]: the job on merge_group, in the fixture's checkout
	: >"$TMP_ROOT/mq.log"
	(cd "$mq" && env PATH="$mqstub:$PATH" MQ_ROUTES="$mqr" REL_LOG="$TMP_ROOT/mq.log" EVENT=merge_group \
		REL_BASE_CODE="${relbase:-200}" REL_WAIT_SECONDS="${relwait-30}" REL_POLL_SECONDS="${relpoll-10}" \
		REL_QUEUE_MAX="${mqmax-}" SERVER="${3:-https://github.com}" HEAD_SHA="$1" BASE_SHA="$MB" REPO=o/r \
		HEAD_REF="refs/heads/gh-readonly-queue/main/pr-$2-$MB" BASE_REF=refs/heads/main \
		REPO_API=https://forge.example/api/v1/repos/o/r GH_API=https://api.github.example/repos/o/r \
		JOB_TOKEN=tok-not-printed RUNNER_TEMP="$TMP_ROOT" bash "$TMP_ROOT/relgate.sh")
}
mqsleeps() { grep -c '^sleep ' "$TMP_ROOT/mq.log"; }
mqreads() { grep -c "^url .*/actions/workflows/releasability.yml/runs?head_sha=$1&event=$2&per_page=100\$" "$TMP_ROOT/mq.log"; }

mqreset
fx pass-plain mqgate "$M11" 11
check "ci.yml releasability: merge_group passes when the queue commit merges two scanned parents" 0 \
	"${M11:0:12} is the clean merge of ${MB:0:12} and #11's head ${MH11:0:12}" \
	"OK   Releasability (pull_request_target): success on #11's head ${MH11:0:12}" \
	"OK   Releasability (push): success on the base ${MB:0:12}" "waiting up to 30s (every 10s)"
expect "ci.yml releasability: merge_group reads each parent's scan once, unwaited" \
	test "$(mqreads "$MH11" pull_request_target) $(mqreads "$MB" push) $(mqsleeps)" = "1 1 0"
expect "ci.yml releasability: merge_group reads releasability.yml at the queue's base" \
	grep -qxF "url https://api.github.example/repos/o/r/contents/.github/workflows/releasability.yml?ref=$MB" "$TMP_ROOT/mq.log"
expect "ci.yml releasability: merge_group reads the pull request and the queue's refs" \
	grep -qxF "url https://api.github.example/repos/o/r/pulls/11" "$TMP_ROOT/mq.log"
expect "ci.yml releasability: merge_group sends the token as a header" grep -qxF "Authorization: token tok-not-printed" "$TMP_ROOT/mq.log"
if [[ "$OUT" == *tok-not-printed* ]]; then fail "ci.yml releasability: merge_group prints no token" "$OUT"; else pass "ci.yml releasability: merge_group prints no token"; fi
route "runs-$MH11-pull_request_target" '200 {"workflow_runs":[]}'
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with no scan of the head at the deadline fails" 1 \
	"FAIL merge_group: after the 30s deadline, not yet scanned: #11's head ${MH11:0:12} (pull_request_target: 'none');"
expect "ci.yml releasability: the deadline is polled at the interval (4 reads, 3 waits of 10s), the base read again on each poll" \
	test "$(mqreads "$MH11" pull_request_target) $(mqsleeps) $(grep -c '^sleep 10$' "$TMP_ROOT/mq.log") $(mqreads "$MB" push)" = "4 3 3 4"
route "runs-$MH11-pull_request_target" "$(wr "$MH11" pull_request_target 5 completed '"failure"')"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with a failed scan of the head fails at once" 1 \
	"FAIL Releasability (pull_request_target): 'failure' on #11's head ${MH11:0:12}"
expect "ci.yml releasability: a failed scan is not waited for" test "$(mqsleeps)" = 0
route "runs-$MH11-pull_request_target" "$(wr "$MH11" pull_request_target 5 in_progress null)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with the head's scan still running at the deadline fails" 1 \
	"not yet scanned: #11's head ${MH11:0:12} (pull_request_target: 'in_progress');"
route "runs-$MH11-pull_request_target" "$(wr "$MH11" pull_request_target 5 queued null)" \
	"$(wr "$MH11" pull_request_target 5 in_progress null)" "$(ok "$MH11" pull_request_target)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with the head's scan queued, running, then successful passes" 0 \
	"OK   merge_group: ${M11:0:12} is the clean merge of scanned commits"
expect "ci.yml releasability: it stops polling once the scans complete" \
	test "$(mqreads "$MH11" pull_request_target) $(mqsleeps)" = "3 2"
route "runs-$MH11-pull_request_target" "$(wr "$MH11" pull_request_target 5 completed '"success"' 9 completed '"failure"')"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group: the newest run decides" 1 "'failure' on #11's head"
mqreset
route "runs-$MB-push" '200 {"workflow_runs":[]}'
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with no push scan of the base fails" 1 \
	"not yet scanned: the base ${MB:0:12} (push: 'none');"
route "runs-$MB-push" "$(wr "$MB" push 3 in_progress null)" "$(ok "$MB" push)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group waits for the base's push scan still running" 0 "OK   merge_group:"
# The base's scan dispatched by hand (#347: main's commit that landed in an
# Actions outage got no push run): a workflow_dispatch run of releasability.yml
# on main at the base's commit counts as its push run, the newer deciding.
# Anything else stays refused.
mqreset
run mqgate "$M11" 11
expect "ci.yml releasability: merge_group reads the base's push and dispatched scans once each" \
	test "$(mqreads "$MB" push) $(mqreads "$MB" workflow_dispatch) $(mqreads "$MH11" workflow_dispatch)" = "1 1 0"
mqbasedispatch() { # mqbasedispatch <push reply> <dispatch reply>
	mqreset
	route "runs-$MB-push" "$1"
	route "runs-$MB-workflow_dispatch" "$2"
}
mqbasedispatch '200 {"workflow_runs":[]}' "$(ok "$MB" workflow_dispatch)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group takes a dispatched scan of main at the base's commit for its push scan" 0 \
	"OK   Releasability (workflow_dispatch): success on the base ${MB:0:12} (run 5, attempt 1)" \
	"OK   Releasability (pull_request_target): success on #11's head" "OK   merge_group: ${M11:0:12} is the clean merge of scanned commits"
mqbasedispatch "$(wr "$MB" push 3 completed '"failure"')" "$(ok "$MB" workflow_dispatch)"
run mqgate "$M11" 11
check "ci.yml releasability: a dispatched scan newer than a failed push scan decides" 0 \
	"OK   Releasability (workflow_dispatch): success on the base ${MB:0:12}"
mqbasedispatch "$(ok "$MB" push)" "$(wr "$MB" workflow_dispatch 9 completed '"failure"')"
run mqgate "$M11" 11
check "ci.yml releasability: a failed dispatched scan newer than the push scan is refused" 1 \
	"FAIL Releasability (workflow_dispatch): 'failure' on the base ${MB:0:12}"
mqbasedispatch '200 {"workflow_runs":[]}' "$(wr "$MB" workflow_dispatch 5 completed '"failure"')"
run mqgate "$M11" 11
check "ci.yml releasability: a failed dispatched scan is refused" 1 \
	"FAIL Releasability (workflow_dispatch): 'failure' on the base ${MB:0:12}"
expect "ci.yml releasability: a failed dispatched scan is not waited for" test "$(mqsleeps)" = 0
mqbasedispatch '200 {"workflow_runs":[]}' "$(wr "$MB" workflow_dispatch 5 completed '"cancelled"')"
run mqgate "$M11" 11
check "ci.yml releasability: a cancelled dispatched scan is refused" 1 \
	"FAIL Releasability (workflow_dispatch): 'cancelled' on the base ${MB:0:12}"
mqbasedispatch '200 {"workflow_runs":[]}' "$(ok "$MR0" workflow_dispatch)"
run mqgate "$M11" 11
check "ci.yml releasability: a dispatched scan at another commit is refused" 1 \
	"FAIL merge_group: after the 30s deadline, not yet scanned: the base ${MB:0:12} (push: 'none');"
wrbranch=topic
mqbasedispatch '200 {"workflow_runs":[]}' "$(ok "$MB" workflow_dispatch)"
run mqgate "$M11" 11
check "ci.yml releasability: a dispatched scan on a branch other than main is refused" 1 \
	"not yet scanned: the base ${MB:0:12} (push: 'none');"
mqbasedispatch "$(ok "$MB" push)" '200 {"workflow_runs":[]}'
run mqgate "$M11" 11
check "ci.yml releasability: a push run off main is refused too" 1 \
	"not yet scanned: the base ${MB:0:12} (push: 'none');"
wrbranch=
mqbasedispatch '200 {"workflow_runs":[]}' "$(wrpath=.github/workflows/other.yml ok "$MB" workflow_dispatch)"
run mqgate "$M11" 11
check "ci.yml releasability: a dispatched run of another workflow file is refused" 1 \
	"not yet scanned: the base ${MB:0:12} (push: 'none');"
mqbasedispatch '200 {"workflow_runs":[]}' '200 {"workflow_runs":[]}'
route "runs-$MB-workflow_dispatch" "$(wr "$MB" workflow_dispatch 5 in_progress null)" "$(ok "$MB" workflow_dispatch)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group waits for a dispatched scan still running" 0 "OK   merge_group:"
mqbasedispatch '200 {"workflow_runs":[]}' "$(ok "$MB" workflow_dispatch)"
route "runs-$MB-workflow_dispatch" '500 {}'
run mqgate "$M11" 11
check "ci.yml releasability: unreadable dispatched runs of the base fail" 1 \
	"FAIL the Releasability runs of ${MB:0:12} cannot be read"
mqbasedispatch '200 {"workflow_runs":[]}' "$(wr "$MB" workflow_dispatch 7 completed '"success"')"
run mqgate "$M11" 11
check "ci.yml releasability: a dispatched scan without a readable digest is refused" 1 \
	"FAIL merge_group: the scan of the base ${MB:0:12} (run 7, attempt 1) publishes no readable digest"
mqreset
wrpath=.github/workflows/other.yml
route "runs-$MH11-pull_request_target" "$(ok "$MH11" pull_request_target)"
wrpath=
run mqgate "$M11" 11
check "ci.yml releasability: merge_group counts only runs of releasability.yml" 1 "(pull_request_target: 'none')"
route "runs-$MH11-pull_request_target" "$(ok "$MH11" pull_request)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group counts only the head's pull_request_target run" 1 "(pull_request_target: 'none')"
mqreset
route "runs-$MH11-pull_request_target" '500 {}'
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with unreadable scan runs fails closed" 1 "FAIL the Releasability runs of ${MH11:0:12} cannot be read"
mqreset
route pull-11 '500 {}'
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with an unreadable pull request fails closed" 1 "FAIL pull request #11 cannot be read"
mqreset
route refs '500 {}'
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with unreadable queue refs fails closed" 1 "FAIL the merge queue's refs cannot be read"
mqreset
route pull-11 "$(pull 11 "$MH11" fork/r)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with a fork's pull request fails" 1 "FAIL pull request #11 is from a fork"
mqreset
route pull-11 "$(pull 11 0123456789abcdef0123456789abcdef01234567)"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group with a head that cannot be read fails" 1 "FAIL the head 0123456789ab of #11 cannot be read"
# What the queue commit holds must be the merge, exactly.
mqreset
route pull-11 "$(pull 11 "$MH12")"
run mqgate "$M11" 11
check "ci.yml releasability: merge_group fails when the pull request's head is not the one merged" 1 \
	"FAIL the tree of ${M11:0:12} is not the clean merge of ${MB:0:12} and #11's head ${MH12:0:12}"
mqreset
run mqgate "$MEXTRA" 11
check "ci.yml releasability: merge_group fails on a queue commit holding more than the merge" 1 \
	"FAIL the tree of ${MEXTRA:0:12} is not the clean merge"
mqreset
route pull-13 "$(pull 13 "$MH13")"
route "runs-$MH13-pull_request_target" "$(ok "$MH13" pull_request_target)"
run mqgate "$M13" 13
check "ci.yml releasability: merge_group fails on a head that does not merge cleanly" 1 \
	"FAIL #13's head ${MH13:0:12} does not merge cleanly onto ${MB:0:12}"
# Parent shapes: a merge queue's commit (the base and the head) is read too;
# any other shape fails.
mqreset
run mqgate "$MMERGE" 11
check "ci.yml releasability: merge_group passes a merge commit of the base and the scanned head" 0 "OK   merge_group:"
run mqgate "$MWRONG2" 11
check "ci.yml releasability: merge_group fails a merge commit whose second parent is not the head" 1 \
	"FAIL the second parent of ${MWRONG2:0:12} is not #11's head"
run mqgate "$MOCTO" 11
check "ci.yml releasability: merge_group fails a queue commit with more parents than it reads" 1 \
	"FAIL the queue commit ${MOCTO:0:12} has 3 parents"
# A group of several pull requests: #12 queued behind #11 is read down the
# chain of queue refs to the base, every head's scan needed.
mqreset
route refs "200 [$(qref 11 "$MB" "$M11"),$(qref 12 "$M11" "$M12")]"
route pull-12 "$(pull 12 "$MH12")"
route "runs-$MH12-pull_request_target" "$(ok "$MH12" pull_request_target)"
run mqgate "$M12" 12
check "ci.yml releasability: merge_group reads a group of two pull requests down to the base" 0 \
	"${M12:0:12} is the clean merge of ${M11:0:12} and #12's head" \
	"${M11:0:12} is the clean merge of ${MB:0:12} and #11's head" \
	"scans of 3 commits" "OK   merge_group:"
route "runs-$MH11-pull_request_target" "$(wr "$MH11" pull_request_target 5 completed '"failure"')"
run mqgate "$M12" 12
check "ci.yml releasability: merge_group fails a group when a pull request ahead has a failed scan" 1 \
	"'failure' on #11's head ${MH11:0:12}"
# #11 has landed: its queue ref is gone and its commit is main's, read as
# the base by its push scan.
mqreset
route refs "200 [$(qref 12 "$M11" "$M12")]"
route pull-12 "$(pull 12 "$MH12")"
route "runs-$MH12-pull_request_target" "$(ok "$MH12" pull_request_target)"
route "runs-$M11-push" "$(ok "$M11" push)"
run mqgate "$M12" 12
check "ci.yml releasability: merge_group reads a landed entry ahead as the base, by its push scan" 0 \
	"OK   Releasability (push): success on the base ${M11:0:12}"
# More queued entries than the ruleset's limit fail.
mqreset
mqcur=$M11 mqrefs=$(qref 11 "$MB" "$M11")
for mqk in 21 22 23 24 25; do
	mg checkout -q -b "pr$mqk" "$MB"
	printf '%s\n' "$mqk" >"$mq/f$mqk.txt"
	mg add -A && mg commit -qm "pr$mqk"
	mqh=$(mg rev-parse HEAD)
	mqn=$(sq "$mqcur" "$mqh")
	mqrefs+=",$(qref "$mqk" "$mqcur" "$mqn")"
	route "pull-$mqk" "$(pull "$mqk" "$mqh")"
	route "runs-$mqh-pull_request_target" "$(ok "$mqh" pull_request_target)"
	mqcur=$mqn
done
mg checkout -q main
route refs "200 [$mqrefs]"
mqmax=5
run mqgate "$mqcur" 25
mqmax=
check "ci.yml releasability: merge_group fails a chain of more queued entries than it reads" 1 \
	"FAIL more than 5 queued pull requests below ${mqcur:0:12}"
run mqgate "$mqcur" 25
check "ci.yml releasability: by default merge_group passes a chain of 6 queued entries" 0 \
	"OK   merge_group: ${mqcur:0:12} is the clean merge of scanned commits"
if [[ "$OUT" != *"queued pull requests below"* ]]; then
	pass "ci.yml releasability: by default a chain of 6 queued entries is under the ruleset's 20"
else
	fail "ci.yml releasability: by default a chain of 6 queued entries is under the ruleset's 20" "$OUT"
fi
if grep -qF "max=\${REL_QUEUE_MAX:-20} " "$ROOT/.github/workflows/ci.yml"; then
	pass "ci.yml releasability: the queue chain limit is the ruleset's 20 entries"
else
	fail "ci.yml releasability: the queue chain limit is the ruleset's 20 entries" "max is not \${REL_QUEUE_MAX:-20}"
fi
mqreset
mqbadref() { (cd "$mq" && env PATH="$mqstub:$PATH" MQ_ROUTES="$mqr" REL_LOG="$TMP_ROOT/mq.log" EVENT=merge_group \
	SERVER=https://github.com HEAD_SHA="$M11" BASE_SHA="$MB" REPO=o/r HEAD_REF=refs/heads/main BASE_REF=refs/heads/main \
	REPO_API=https://forge.example/api/v1/repos/o/r GH_API=https://api.github.example/repos/o/r \
	JOB_TOKEN=tok-not-printed RUNNER_TEMP="$TMP_ROOT" bash "$TMP_ROOT/relgate.sh"); }
run mqbadref
check "ci.yml releasability: merge_group on a ref that is not a queue ref fails" 1 "FAIL the queue ref 'refs/heads/main' names no pull request"
run mqgate "$M11" 11 https://forge.example
check "ci.yml releasability: merge_group off github.com fails" 1 "FAIL merge_group is read on github.com only"
relwait=x
run mqgate "$M11" 11
check "ci.yml releasability: a deadline that is not whole seconds fails" 1 "must be whole seconds"
relwait='' relpoll=''
run mqgate "$M11" 11
check "ci.yml releasability: merge_group states its default deadline" 0 "waiting up to 600s (every 15s)"
unset relwait relpoll
relbase=404
fx r4-base-404 mqgate "$M11" 11
check "ci.yml releasability: merge_group on a base without releasability.yml fails: it has no bootstrap" 1 \
	"FAIL merge_group: the queue's base ${MB:0:12} has no .github/workflows/releasability.yml"
relbase=
# What the scan sees (Codex, round 4 on #366): the parents' scans are reused
# only where git grep -I reads the queue commit's files as it read them on
# the parents. Each case is one pull request queued alone, both scans
# successful.
mqone() { # mqone <pr> <base> <head> <queue commit>
	rm -f "${mqr:?}"/*
	route refs "200 [$(qref "$1" "$2" "$4")]"
	route "pull-$1" "$(pull "$1" "$3")"
	route "runs-$3-pull_request_target" "$(ok "$3" pull_request_target)"
	route "runs-$2-push" "$(ok "$2" push)"
	scanroute 5 1 "$(note "$(mqdg 1 2 "$(mqattrs "$2")")")"
}
mqcommit() { # mqcommit <branch> <from> <message>: commits the index on a new branch; prints its sha
	mg checkout -q -b "$1" "$2" && mg add -A && mg commit -qm "$3" && mg rev-parse HEAD
}
mqreset
fx pass-each-path-one-side mqgate "$M11" 11
check "ci.yml releasability: merge_group passes a merge whose every path is one side's, with no attribute change" 0 \
	"merge_group: the .gitattributes files of all 3 commits read are the base's" \
	"merge_group: every path of ${M11:0:12} is ${MB:0:12}'s or #11's head's" "OK   merge_group:"
# The Codex case: #31's file is -diff (binary) in .gitattributes, so its
# scan skipped it; main drops the attribute; the merge holds it as text.
mg checkout -q -b va0 "$MB"
printf 'secret.txt -diff\n' >"$mq/.gitattributes"
mg add -A && mg commit -qm attrs
MA0=$(mg rev-parse HEAD)
printf 'see host-17.corp.example\n' >"$mq/secret.txt"
MAH=$(mqcommit va-head "$MA0" pr31)
mg checkout -q va0
mg rm -q .gitattributes
mg commit -qm 'main drops the attribute'
MAB=$(mg rev-parse HEAD)
MAQ=$(sq "$MAB" "$MAH")
mqone 31 "$MAB" "$MAH" "$MAQ"
run mqgate "$MAQ" 31
check "ci.yml releasability: merge_group fails a head whose file its scan skipped by an attribute main dropped" 1 \
	"FAIL merge_group: #31's head ${MAH:0:12} and the base ${MAB:0:12} differ in their .gitattributes files" \
	"land it another way (an owner bypass)"
# A pull request that adds a .gitattributes file, at the top or below.
mg checkout -q main
printf '*.dat binary\n' >"$mq/.gitattributes"
MGH=$(mqcommit vg-head "$MB" pr32)
MGQ=$(sq "$MB" "$MGH")
mqone 32 "$MB" "$MGH" "$MGQ"
run mqgate "$MGQ" 32
check "ci.yml releasability: merge_group fails a pull request that changes .gitattributes" 1 \
	"FAIL merge_group: the queue commit ${MGQ:0:12} and the base ${MB:0:12} differ in their .gitattributes files"
mg checkout -q main
mkdir -p "$mq/docs"
printf '*.md -diff\n' >"$mq/docs/.gitattributes"
MGH2=$(mqcommit vg2-head "$MB" pr33)
MGQ2=$(sq "$MB" "$MGH2")
mqone 33 "$MB" "$MGH2" "$MGQ2"
run mqgate "$MGQ2" 33
check "ci.yml releasability: merge_group fails a .gitattributes change in any directory" 1 \
	"the queue commit ${MGQ2:0:12} and the base ${MB:0:12} differ in their .gitattributes files"
# Main and the pull request add the same .gitattributes: the merge base differs.
mg checkout -q main
printf '*.bin -diff\n' >"$mq/.gitattributes"
MSB=$(mqcommit vs-base "$MB" 'main adds attributes')
mg checkout -q main
printf '*.bin -diff\n' >"$mq/.gitattributes"
printf 'c\n' >"$mq/c.txt"
MSH=$(mqcommit vs-head "$MB" pr34)
MSQ=$(sq "$MSB" "$MSH")
mqone 34 "$MSB" "$MSH" "$MSQ"
run mqgate "$MSQ" 34
check "ci.yml releasability: merge_group fails when the merge base's .gitattributes differ from both sides" 1 \
	"FAIL merge_group: the merge base of #34's head and ${MSB:0:12}, ${MB:0:12} and the base ${MSB:0:12} differ"
# Binary on a side (a NUL in git's first 8000 bytes), text in the merge.
# git's own merge never merges such a file (it conflicts), so these merges
# take a merge driver that forces text, as another merge engine might; the
# job merges with the same driver, through the environment. The driver is
# git merge-file on the files with each NUL as \001 (git merge-file takes a
# NUL for binary and refuses the file), the NULs put back after: tr, mv and
# git, which the devcontainer image has (it has no diff3).
# shellcheck disable=SC2016 # the driver's text, for git's shell
txmdriver='for f in %A %O %B; do tr "\000" "\001" <"$f" >"$f.t" && mv "$f.t" "$f" || exit 2; done; git merge-file -q %A %O %B && tr "\001" "\000" <%A >%A.t && mv %A.t %A'
txm() {
	GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=merge.default GIT_CONFIG_VALUE_0=txm \
		GIT_CONFIG_KEY_1=merge.txm.driver GIT_CONFIG_VALUE_1="$txmdriver" "$@"
}
mg checkout -q main
printf '\0\nl1\nl2\nl3\nl4\n' >"$mq/d.dat"
MN0=$(mqcommit vn0 "$MB" 'a binary file')
printf '\0\nl1\nl2\nl3\nl4\nsee host-17.corp.example\n' >"$mq/d.dat"
MNH=$(mqcommit vn-head "$MN0" pr35)
mg checkout -q vn0
printf 'l1\nl2\nl3\nl4\n' >"$mq/d.dat"
MNB=$(mqcommit vn-base "$MN0" 'main makes it text')
MNQ=$(txm sq "$MNB" "$MNH")
mqone 35 "$MNB" "$MNH" "$MNQ"
run mqgate "$MNQ" 35
check "ci.yml releasability: merge_group: git's own merge of a side with a NUL conflicts" 1 \
	"FAIL #35's head ${MNH:0:12} does not merge cleanly onto ${MNB:0:12}"
txm run mqgate "$MNQ" 35
check "ci.yml releasability: merge_group fails a file binary in the head's scan and text in the merge: its blob is neither side's" 1 \
	"FAIL merge_group: ${MNQ:0:12} holds paths whose blob and mode are in neither ${MNB:0:12} nor #35's head ${MNH:0:12} at that path, so no scan read them: d.dat (a NUL byte in the merge or a parent)." \
	"merge the base branch into #35's branch, so its own scan reads the merged text, and queue it again"
mg checkout -q vn0
printf 'l1\nl2\nl3\nl4\n' >"$mq/d.dat"
MNH2=$(mqcommit vn2-head "$MN0" pr36)
mg checkout -q vn0
printf '\0\nl1\nl2\nl3\nl4\nsee host-17.corp.example\n' >"$mq/d.dat"
MNB2=$(mqcommit vn2-base "$MN0" 'main adds to the binary file')
MNQ2=$(txm sq "$MNB2" "$MNH2")
mqone 36 "$MNB2" "$MNH2" "$MNQ2"
txm run mqgate "$MNQ2" 36
check "ci.yml releasability: merge_group fails a file binary in the base's scan and text in the merge: its blob is neither side's" 1 \
	"nor #36's head ${MNH2:0:12} at that path, so no scan read them: d.dat (a NUL byte in the merge or a parent)."
# The line rule's NUL test (iii): the merge is NUL-free text and each of its
# lines is a line of main's blob, but main's scan skipped that blob as binary.
expect "ci.yml releasability: the NUL fixture's merge is NUL-free and every line of it is main's" \
	test "$(mg cat-file -p "$MNQ2:d.dat" | tr -d '\000' | wc -c)" -eq "$(mg cat-file -s "$MNQ2:d.dat")" -a \
	"$(mg cat-file -p "$MNQ2:d.dat" | tr -d '\000')" = "$(mg cat-file -p "$MNB2:d.dat" | tr -d '\000' | tail -n +2)"
mg checkout -q vn0
printf '\0\nother\n' >"$mq/d.dat"
MNH3=$(mqcommit vn3-head "$MN0" pr37)
MNQ3=$(sq "$MN0" "$MNH3")
mqone 37 "$MN0" "$MNH3" "$MNQ3"
run mqgate "$MNQ3" 37
check "ci.yml releasability: merge_group passes a binary file one side alone changes" 0 "OK   merge_group:"
# Identity (Codex, round 6 on #366): every path of a queue commit must hold
# the blob and mode of that path in one of its parents. The Codex case: an
# unchanged `old.txt -diff` rule, main adds a line to old.txt (its scan skips
# the file), #41 renames old.txt to new.txt, and the clean merge holds main's
# line in new.txt, which is text: no scan read it.
mg checkout -q main
printf 'old.txt -diff\n' >"$mq/.gitattributes"
printf 'r1\nr2\nr3\nr4\nr5\nr6\n' >"$mq/old.txt"
MV0=$(mqcommit vr0 "$MB" 'a file the scan skips')
printf 'r1\nr2\nr3\nr4\nr5\nr6\nsee host-17.corp.example\n' >"$mq/old.txt"
mg commit -qam 'main adds to the skipped file'
MVB=$(mg rev-parse HEAD)
mg checkout -q -b vr-head "$MV0"
mg mv old.txt new.txt
mg commit -qm pr41
MVH=$(mg rev-parse HEAD)
MVQ=$(sq "$MVB" "$MVH")
mqone 41 "$MVB" "$MVH" "$MVQ"
fx r5-rename mqgate "$MVQ" 41
check "ci.yml releasability: merge_group fails a rename on the head merged with main's change to the old path" 1 \
	"FAIL merge_group: ${MVQ:0:12} holds paths whose blob and mode are in neither ${MVB:0:12} nor #41's head ${MVH:0:12} at that path, so no scan read them: new.txt (absent from a parent)." \
	"merge the base branch into #41's branch, so its own scan reads the merged text, and queue it again"
expect "ci.yml releasability: the rename fixture's merge holds main's line in new.txt" \
	test "$(mg cat-file -p "$MVQ:new.txt" | tail -n 1)" = "see host-17.corp.example"
# A line merge of one file: main and #42 change different lines of a.txt.
mg checkout -q -b vl-head "$MR0"
printf 'one, on 42\ntwo\nthree\n' >"$mq/a.txt"
mg commit -qam pr42
MLH=$(mg rev-parse HEAD)
MLQ=$(sq "$MB" "$MLH")
mqone 42 "$MB" "$MLH" "$MLQ"
# The line rule (2026-12-06): every line of the merged a.txt is a line of
# main's blob or #42's, each read by that side's scan, so the merge passes.
fx pass-line-merge mqgate "$MLQ" 42
check "ci.yml releasability: merge_group passes a line merge of disjoint hunks of one file" 0 \
	"::notice::merge_group: a.txt is a line merge whose every line is in a parent's scanned blob" \
	"merge_group: every path of ${MLQ:0:12} is ${MB:0:12}'s or #42's head's, or one of 1 line merges of the two" "OK   merge_group:"
expect "ci.yml releasability: the line-merge fixture's a.txt is in neither side" \
	test "$(mg rev-parse "$MLQ:a.txt")" != "$(mg rev-parse "$MB:a.txt")" -a "$(mg rev-parse "$MLQ:a.txt")" != "$(mg rev-parse "$MLH:a.txt")"
fx pass-line-merge-no-grep-z nozgrepon mqgate "$MLQ" 42
check "ci.yml releasability: merge_group passes the line merge with a -z-refusing grep (BusyBox)" 0 "OK   merge_group:"
# #43 copies c.txt to d.txt, changes the copy and drops c.txt; main changes
# c.txt; the merge carries main's change into d.txt.
mg checkout -q main
printf 'c1\nc2\nc3\nc4\nc5\nc6\n' >"$mq/c.txt"
MC0=$(mqcommit vc0 "$MB" 'a file to copy')
printf 'c1, on main\nc2\nc3\nc4\nc5\nc6\n' >"$mq/c.txt"
mg commit -qam 'main changes the file'
MCB=$(mg rev-parse HEAD)
mg checkout -q -b vc-head "$MC0"
printf 'c1\nc2\nc3\nc4\nc5\nc6, on 43\n' >"$mq/d.txt"
mg rm -q c.txt
mg add -A && mg commit -qm pr43
MCH=$(mg rev-parse HEAD)
MCQ=$(sq "$MCB" "$MCH")
mqone 43 "$MCB" "$MCH" "$MCQ"
fx r5-copy-modify mqgate "$MCQ" 43
check "ci.yml releasability: merge_group fails a copy that is changed and merged with main's change" 1 \
	"in neither ${MCB:0:12} nor #43's head ${MCH:0:12} at that path, so no scan read them: d.txt (absent from a parent)."
# #44 keeps c.txt: each path is one side's, read by that side's scan.
mg checkout -q -b vc2-head "$MC0"
printf 'c1\nc2\nc3\nc4\nc5\nc6, on 44\n' >"$mq/d.txt"
mg add -A && mg commit -qm pr44
MC2H=$(mg rev-parse HEAD)
MC2Q=$(sq "$MCB" "$MC2H")
mqone 44 "$MCB" "$MC2H" "$MC2Q"
fx pass-copy-kept mqgate "$MC2Q" 44
check "ci.yml releasability: merge_group passes a copy whose every path is one side's" 0 "OK   merge_group:"
# #45 makes c.txt executable; main changes its text: the merge's mode is
# #45's and its blob main's, a path in neither side. Under the line rule it
# passes: its mode is #45's, and every line is main's (git grep reads a
# regular file whatever its mode).
mg checkout -q -b vx-head "$MC0"
chmod +x "$mq/c.txt"
mg commit -qam pr45
MXH=$(mg rev-parse HEAD)
MXQ=$(sq "$MCB" "$MXH")
mqone 45 "$MCB" "$MXH" "$MXQ"
fx pass-mode-and-text mqgate "$MXQ" 45
check "ci.yml releasability: merge_group passes a mode change merged with main's change to the file, as a line merge" 0 \
	"::notice::merge_group: c.txt is a line merge whose every line is in a parent's scanned blob" "OK   merge_group:"
# #46 merged main in first: the queue commit's tree is its head's, read by
# its own scan.
mg checkout -q -b vj-head "$MR0"
printf 'one, on 46\ntwo\nthree\n' >"$mq/a.txt"
mg commit -qam pr46
mg merge -q --no-edit main
MJH=$(mg rev-parse HEAD)
MJQ=$(sq "$MB" "$MJH")
mqone 46 "$MB" "$MJH" "$MJQ"
fx pass-main-merged-in mqgate "$MJQ" 46
check "ci.yml releasability: merge_group passes a pull request that merged main in" 0 \
	"merge_group: every path of ${MJQ:0:12} is ${MB:0:12}'s or #46's head's" "OK   merge_group:"
mg checkout -q main
# The line rule fails closed (2026-12-06). (ii) A merge driver adds a line
# neither side has: the job merges with the same driver, through the
# environment, so the tree is the clean merge, and the line rule refuses it.
# shellcheck disable=SC2016 # the driver's text, for git's shell
drvadd='git merge-file -q %A %O %B && printf "added by the driver\n" >>%A'
drv() {
	GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=merge.default GIT_CONFIG_VALUE_0=drvadd \
		GIT_CONFIG_KEY_1=merge.drvadd.driver GIT_CONFIG_VALUE_1="$drvadd" "$@"
}
printf 'e1\ne2\ne3\ne4\ne5\ne6\n' >"$mq/e.txt"
ME0=$(mqcommit ve0 "$MB" 'a file both sides change')
printf 'e1, on main\ne2\ne3\ne4\ne5\ne6\n' >"$mq/e.txt"
mg commit -qam 'main changes line 1'
MEB=$(mg rev-parse HEAD)
mg checkout -q -b ve-head "$ME0"
printf 'e1\ne2\ne3\ne4\ne5\ne6, on 48\n' >"$mq/e.txt"
mg commit -qam pr48
MEH=$(mg rev-parse HEAD)
MEQ=$(drv sq "$MEB" "$MEH")
mqone 48 "$MEB" "$MEH" "$MEQ"
expect "ci.yml releasability: the driver fixture's merge holds the driver's line" \
	test "$(mg cat-file -p "$MEQ:e.txt" | tail -n 1)" = "added by the driver"
drv fx r6-driver-line mqgate "$MEQ" 48
check "ci.yml releasability: merge_group fails a merge driver's line that is in neither side" 1 \
	"FAIL merge_group: ${MEQ:0:12} holds paths whose blob and mode are in neither ${MEB:0:12} nor #48's head ${MEH:0:12} at that path, so no scan read them: e.txt (a line in neither parent's blob)." \
	"merge the base branch into #48's branch, so its own scan reads the merged text, and queue it again"
mg checkout -q main
# Crafted trees: git's merge never makes these, so a git shim answers the
# job's merge-tree with the crafted tree ($MQ_FAKE_TREE) and each case
# reaches the line rule. Every other git command is git's.
gshim=$TMP_ROOT/gshim
mkdir -p "$gshim"
# shellcheck disable=SC2016 # the shim's text
printf '#!/usr/bin/env bash\nif [ "${1:-}" = merge-tree ] && [ -n "${MQ_FAKE_TREE:-}" ]; then printf "%%s\\n" "$MQ_FAKE_TREE"; exit 0; fi\nexec %q "$@"\n' "$(command -v git)" >"$gshim/git"
chmod +x "$gshim/git"
mqfake() { MQ_FAKE_TREE=$(mg rev-parse "$1^{tree}") PATH="$gshim:$PATH" "${@:2}"; } # mqfake <queue commit> <cmd>...
mqtree() { # mqtree <commit> <mode> <path> < content: <commit>'s tree, its top-level <path> the content at <mode>
	local o t
	o=$(mg hash-object -w --stdin) || return 1
	t=$(mg ls-tree "$1" | awk -F '\t' -v p="$3" '$2 != p')
	{ [ -z "$t" ] || printf '%s\n' "$t"; printf '%s blob %s\t%s\n' "$2" "$o" "$3"; } | mg mktree
}
mqcraft() { # mqcraft <pr> <path> <base mode> <base text> <head mode> <head text> <queue mode> <queue text>: sets CB CH CQ
	CB=$(mg commit-tree -m base -p "$MB" "$(printf '%b' "$4" | mqtree "$MB" "$3" "$2")")
	CH=$(mg commit-tree -m "pr$1" -p "$MB" "$(printf '%b' "$6" | mqtree "$MB" "$5" "$2")")
	CQ=$(mg commit-tree -m queue -p "$CB" "$(printf '%b' "$8" | mqtree "$CB" "$7" "$2")")
	mqone "$1" "$CB" "$CH" "$CQ"
}
# The shim itself: a crafted line merge of awkward lines passes. Bash keys
# take each line as data: an empty line, brackets, an expansion, glob and
# array characters, a backslash, a tab; the last line counts with or
# without its LF.
# shellcheck disable=SC2016 # lines that must stay text
mqcraft 51 w.txt 100644 '\nx]y\n$(touch pwned)\n*\n@\nback\\\\slash\nend' 100644 'tab\there\n\nend\n' \
	100644 '*\n\ntab\there\n$(touch pwned)\nx]y\n@\nback\\\\slash\nend\n'
mqfake "$CQ" fx pass-crafted-lines mqgate "$CQ" 51
check "ci.yml releasability: merge_group passes a line merge of empty, bracket, expansion, glob and backslash lines" 0 \
	"::notice::merge_group: w.txt is a line merge whose every line is in a parent's scanned blob" "OK   merge_group:"
expect "ci.yml releasability: the line rule runs no line as code" test ! -e "$mq/pwned"
# (ii) A line in neither side, in a crafted tree.
mqcraft 52 w.txt 100644 'a\nb\n' 100644 'a\nc\n' 100644 'a\nb\nc\nd\n'
mqfake "$CQ" fx r6-crafted-line mqgate "$CQ" 52
check "ci.yml releasability: merge_group fails a crafted merge holding a line in neither side" 1 \
	"so no scan read them: w.txt (a line in neither parent's blob)."
# A CR is part of its line: "a" is not "a<CR>".
mqcraft 53 w.txt 100644 'a\r\nb\n' 100644 'a\r\nc\n' 100644 'a\nb\nc\n'
mqfake "$CQ" fx r6-crafted-cr mqgate "$CQ" 53
check "ci.yml releasability: merge_group fails a merged line that differs from a side's by its CR" 1 \
	"so no scan read them: w.txt (a line in neither parent's blob)."
# (iii) A NUL in the merged blob, every line otherwise a side's.
mqcraft 54 w.txt 100644 'a\nb\n' 100644 'a\nc\n' 100644 'a\nb\0\nc\n'
mqfake "$CQ" fx r6-crafted-nul mqgate "$CQ" 54
check "ci.yml releasability: merge_group fails a crafted merge holding a NUL" 1 \
	"so no scan read them: w.txt (a NUL byte in the merge or a parent)."
# (v) A symlink in all three, its target's lines each a side's.
mqcraft 55 l 120000 'x' 120000 'y' 120000 'x\ny'
mqfake "$CQ" fx r6-symlink mqgate "$CQ" 55
check "ci.yml releasability: merge_group fails a symlink in neither side, as a line merge" 1 \
	"so no scan read them: l (not a regular file in the merge and both parents)."
# A type change: the head's path is a symlink, the merge a regular file.
mqcraft 56 w.txt 100644 'x\n' 120000 'y' 100644 'x\ny\n'
mqfake "$CQ" fx r6-type-change mqgate "$CQ" 56
check "ci.yml releasability: merge_group fails a line merge of a file and a symlink" 1 \
	"so no scan read them: w.txt (not a regular file in the merge and both parents)."
# (vi) A mode neither side has.
mqcraft 57 w.txt 100644 'a\nb\n' 100644 'a\nc\n' 100755 'a\nb\nc\n'
mqfake "$CQ" fx r6-mode mqgate "$CQ" 57
check "ci.yml releasability: merge_group fails a line merge whose mode is neither side's" 1 \
	"so no scan read them: w.txt (a mode neither parent has)."
# The same merge at a side's mode passes.
mqcraft 58 w.txt 100644 'a\nb\n' 100755 'a\nc\n' 100755 'a\nb\nc\n'
mqfake "$CQ" fx pass-crafted-mode mqgate "$CQ" 58
check "ci.yml releasability: merge_group passes a line merge at one side's mode" 0 "OK   merge_group:"
# The scans' digests. A base whose releasability.yml publishes one needs
# every scan's: one pattern digest, one script digest, the base's attributes.
mkdir -p "$mq/.github/workflows"
# shellcheck disable=SC2016 # the fixture's text
printf 'echo "::notice title=releasability-scan::patterns=$pd code=$sd attrs=$ad"\n' >"$mq/.github/workflows/releasability.yml"
MDB=$(mqcommit vd-base "$MB" 'releasability.yml with the digest')
printf 'one, on 38\ntwo\nthree, on main\n' >"$mq/a.txt"
MDH=$(mqcommit vd-head "$MDB" pr38)
MDQ=$(sq "$MDB" "$MDH")
mg checkout -q main
mqd() { # mqd <head's annotations reply> [base's]: #38 queued alone on MDB, both scans successful
	mqone 38 "$MDB" "$MDH" "$MDQ"
	route "runs-$MDH-pull_request_target" "$(wr "$MDH" pull_request_target 41 completed '"success"')"
	route "runs-$MDB-push" "$(wr "$MDB" push 42 completed '"success"')"
	scanroute 41 1 "$1"
	scanroute 42 1 "${2:-$(note "$(mqdg 1 2)")}"
}
mqd "$(note "$(mqdg 1 2)")"
fx pass-digests-match mqgate "$MDQ" 38
check "ci.yml releasability: merge_group passes scans with one pattern digest, one script digest and the base's attributes" 0 \
	"OK   Releasability (pull_request_target): success on #38's head ${MDH:0:12} (run 41, attempt 1)" \
	"merge_group: all 2 scans read the same patterns, script and attributes" "OK   merge_group:"
expect "ci.yml releasability: merge_group reads each scan's digest from its run attempt's job" \
	grep -qxF "url https://api.github.example/repos/o/r/actions/runs/41/attempts/1/jobs?per_page=100" "$TMP_ROOT/mq.log"
expect "ci.yml releasability: merge_group reads the digest from that job's annotations" \
	grep -qxF "url https://api.github.example/repos/o/r/check-runs/411/annotations?per_page=100" "$TMP_ROOT/mq.log"
mqd "$(note "$(mqdg 3 2)")"
run mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails scans of different pattern sets" 1 \
	"FAIL merge_group: the scans of #38's head ${MDH:0:12} and the base ${MDB:0:12} read different private pattern sets"
mqd "$(note "$(mqdg 1 4)")"
run mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails scans of different scan scripts" 1 "ran different scan scripts"
mqd "$(note "$(mqdg 1 2 "$(mqattrs "$MA0")")")"
run mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails a scan that read other attributes than the base's" 1 \
	"FAIL merge_group: the scan of #38's head ${MDH:0:12} read .gitattributes files other than the base's"
mqd '200 []'
fx r4-no-digest-head mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails when one of two scans published no digest" 1 \
	"FAIL merge_group: the scan of #38's head ${MDH:0:12} (run 41, attempt 1) publishes no readable digest" \
	"a re-run repeats the old workflow" "land the entry another way (an owner bypass)"
mqd "$(note "$(mqdg 1 2)")" '200 []'
fx r4-no-digest-base mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails when the base's scan published no digest" 1 \
	"FAIL merge_group: the scan of the base ${MDB:0:12} (run 42, attempt 1) publishes no readable digest"
mqd "$(note "$(mqdg 1 2)")" '500 {}'
run mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails a digest it cannot read" 1 "FAIL merge_group: the scan of the base ${MDB:0:12} (run 42, attempt 1) publishes no readable digest"
mqd "200 [{\"title\":\"releasability-scan\",\"message\":\"$(mqdg 1 2)\"},{\"title\":\"releasability-scan\",\"message\":\"$(mqdg 3 2)\"}]"
run mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails a run with two digests" 1 "FAIL merge_group: the scan of #38's head ${MDH:0:12} (run 41, attempt 1) publishes no readable digest"
mqd "$(note "patterns=1 code=2 attrs=3")"
run mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails a malformed digest" 1 "FAIL merge_group: the scan of #38's head ${MDH:0:12} (run 41, attempt 1) publishes no readable digest"
mqd "$(note "$(mqdg 1 2)")"
scanroute 41 1 "$(note "$(mqdg 1 2)")" failure
fx r4-job-not-success mqgate "$MDQ" 38
check "ci.yml releasability: merge_group reads no digest from an attempt whose Releasability job did not succeed" 1 \
	"FAIL merge_group: the scan of #38's head ${MDH:0:12} (run 41, attempt 1) publishes no readable digest"
mqd "$(note "$(mqdg 1 2)")"
route "jobs-41-1" '200 {"jobs":[{"id":411,"name":"Releasability","status":"completed","conclusion":"success"},{"id":413,"name":"Releasability","status":"completed","conclusion":"success"}]}'
fx r4-two-jobs mqgate "$MDQ" 38
check "ci.yml releasability: merge_group reads no digest from an attempt with two Releasability jobs" 1 \
	"FAIL merge_group: the scan of #38's head ${MDH:0:12} (run 41, attempt 1) publishes no readable digest"
mqd "$(note "$(mqdg 1 2)")"
route "runs-$MDH-pull_request_target" "$(wratt=null wr "$MDH" pull_request_target 41 completed '"success"')"
fx r4-no-attempt mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails a run reply with no attempt" 1 \
	"FAIL the Releasability run of #38's head ${MDH:0:12} names no run id and attempt"
# No bootstrap (Codex, round 5 on #366): scans that publish no digest are
# never reused, even on a base whose releasability.yml publishes none.
mqreset
rm -f "$mqr"/jobs-* "$mqr"/ann-*
fx r4-no-digest-all mqgate "$M11" 11
check "ci.yml releasability: merge_group fails when no scan published a digest, on a base that publishes none" 1 \
	"FAIL merge_group: the scan of #11's head ${MH11:0:12} (run 5, attempt 1) publishes no readable digest"
# No cached success (Codex, round 5 on #366): every poll reads each scan's
# newest attempt again; a re-run undoes an earlier success. Poll 1 sees the
# head's attempt 1 succeed and the base's scan running; poll 2 sees the
# head's attempt 2.
mqre() { # mqre <head's poll-2 runs reply>: #38 on MDB, the base's scan running at poll 1
	mqd "$(note "$(mqdg 1 2)")"
	route "runs-$MDH-pull_request_target" "$(wr "$MDH" pull_request_target 41 completed '"success"')" "$1"
	route "runs-$MDB-push" "$(wr "$MDB" push 42 in_progress null)" "$(wr "$MDB" push 42 completed '"success"')"
}
mqre "$(wratt=2 wr "$MDH" pull_request_target 41 completed '"failure"')"
fx r4-rerun-fails mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails when a scan that succeeded is re-run and fails" 1 \
	"FAIL Releasability (pull_request_target): 'failure' on #38's head ${MDH:0:12}"
expect "ci.yml releasability: merge_group read the head's scan again after its success" \
	test "$(mqreads "$MDH" pull_request_target) $(mqsleeps)" = "2 1"
mqre "$(wratt=2 wr "$MDH" pull_request_target 41 completed '"cancelled"')"
fx r4-rerun-cancelled mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails when a scan that succeeded is re-run and cancelled" 1 \
	"FAIL Releasability (pull_request_target): 'cancelled' on #38's head ${MDH:0:12}"
mqre "$(wratt=2 wr "$MDH" pull_request_target 41 in_progress null)"
fx r4-rerun-running mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails when a scan that succeeded is re-run and still runs at the deadline" 1 \
	"FAIL merge_group: after the 30s deadline, not yet scanned: #38's head ${MDH:0:12} (pull_request_target: 'in_progress');"
mqre "$(wratt=2 wr "$MDH" pull_request_target 41 in_progress '"success"')"
fx r4-rerun-stale-success mqgate "$MDQ" 38
check "ci.yml releasability: merge_group reads a running attempt as running, whatever conclusion it still shows" 1 \
	"not yet scanned: #38's head ${MDH:0:12} (pull_request_target: 'in_progress');"
mqre "$(wratt=2 wr "$MDH" pull_request_target 41 completed '"success"')"
scanroute 41 2 "$(note "$(mqdg 3 2)")"
fx r4-rerun-other-digest mqgate "$MDQ" 38
check "ci.yml releasability: merge_group fails when a re-run succeeds with another digest" 1 \
	"read different private pattern sets"
expect "ci.yml releasability: merge_group read the re-run attempt's digest" \
	grep -qxF "url https://api.github.example/repos/o/r/check-runs/412/annotations?per_page=100" "$TMP_ROOT/mq.log"
mqre "$(wratt=2 wr "$MDH" pull_request_target 41 completed '"success"')"
scanroute 41 2 "$(note "$(mqdg 1 2)")"
fx pass-rerun-same-digest mqgate "$MDQ" 38
check "ci.yml releasability: merge_group passes a re-run that succeeds with the same digest" 0 \
	"success on #38's head ${MDH:0:12} (run 41, attempt 2)" "OK   merge_group:"
# Two queue refs at one commit fail.
mqreset
route refs "200 [$(qref 11 "$MB" "$M11"),$(qref 12 "$M11" "$M12"),$(qref 14 "$MB" "$M11")]"
route pull-12 "$(pull 12 "$MH12")"
route "runs-$MH12-pull_request_target" "$(ok "$MH12" pull_request_target)"
fx r4-two-refs mqgate "$M12" 12
check "ci.yml releasability: merge_group fails when two queue refs point at one commit" 1 \
	"FAIL more than one queue ref points at ${M11:0:12}"
# The gate's digest of the base's .gitattributes, with a -z-refusing grep
# (BusyBox's): a base that publishes digests and holds a .gitattributes file.
mg checkout -q main
printf '*.bin -diff\n' >"$mq/.gitattributes"
MZB=$(mqcommit vz-base "$MDB" 'attributes, with the digest')
printf 'z\n' >"$mq/z.txt"
MZH=$(mqcommit vz-head "$MZB" pr47)
MZQ=$(sq "$MZB" "$MZH")
mg checkout -q main
mqone 47 "$MZB" "$MZH" "$MZQ"
run mqgate "$MZQ" 47
check "ci.yml releasability: merge_group passes scans that read the base's .gitattributes file" 0 \
	"merge_group: all 2 scans read the same patterns, script and attributes" "OK   merge_group:"
fx pass-no-grep-z nozgrepon mqgate "$MZQ" 47
check "ci.yml releasability: merge_group computes the same attribute digest with a -z-refusing grep (BusyBox)" 0 \
	"merge_group: all 2 scans read the same patterns, script and attributes" "OK   merge_group:"
# shellcheck disable=SC2016 # the workflow's text
relsame() { # the gate's attribute digest is the scan's, and releasability.yml publishes the digest the gate reads
	local d='attrsnul() { while IFS= read -r -d '\'''\'' e; do case $e in *$'\''\t'\''.gitattributes | */.gitattributes) printf '\''%s\0'\'' "$e" ;; esac; done; }'
	grep -qF "$d" "$rel" && grep -qF "$d" "$ROOT/.github/workflows/ci.yml" &&
		grep -qF 'ad=$(git ls-tree -r -z HEAD | attrsnul | sha256sum | cut -c1-64)' "$rel" &&
		grep -qF 'attrsnul < "$tmp/mq-lt" | sha256sum | cut -c1-64' "$ROOT/.github/workflows/ci.yml" &&
		grep -qF 'echo "::notice title=releasability-scan::patterns=$pd code=$sd attrs=$ad"' "$rel"
}
expect "releasability.yml and ci.yml: one attribute digest, and the scan publishes the digest the gate reads" relsame
# The job, as written.
# shellcheck disable=SC2016 # workflow expressions, not shell ones
mgbase='BASE_SHA: ${{ github.event.pull_request.base.sha || github.event.merge_group.base_sha || github.sha }}'
expect "ci.yml releasability: merge_group reads releasability.yml at the queue's base, not its tree" \
	grep -qF "$mgbase" "$ROOT/.github/workflows/ci.yml"
relgatejob() { # the job: the deadline fits its timeout; the checkout is merge_group only, its token unkept
	python3 - "$ROOT/.github/workflows/ci.yml" <<'EOF'
import re, sys
t = open(sys.argv[1]).read()
j = re.search(r"\n  releasability:\n(.*?)\n  [a-z][-a-z_]*:\n", t, re.S).group(1)
to = int(re.search(r"\n    timeout-minutes: (\d+)\n", j).group(1))
w = int(re.search(r"\n          REL_WAIT_SECONDS: (\d+)\n", j).group(1))
p = int(re.search(r"\n          REL_POLL_SECONDS: (\d+)\n", j).group(1))
co = re.findall(r"\n      - if: \$\{\{ github.event_name == 'merge_group' \}\}\n        uses: actions/checkout@[0-9a-f]{40} # v\S+\n"
                r"        with:\n          fetch-depth: 0\n          persist-credentials: false\n", j)
ok = 1 <= p <= w and w + 120 <= to * 60 and len(co) == 1 and j.count("actions/checkout@") == 1
sys.exit(0 if ok else 1)
EOF
}
expect "ci.yml releasability: the deadline fits the job timeout; one checkout, merge_group only, no kept token" relgatejob

finish
