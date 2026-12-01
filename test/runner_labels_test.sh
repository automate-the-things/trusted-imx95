#!/usr/bin/env bash
# The "Runner labels (ruling 633)" step of ci.yml (ci-template v1.54, #159),
# run on fixture workflows. The step is a python script inside ci.yml; it is
# extracted here and run in a directory holding the fixtures.
#
# This repository departs from the template at handbook 1ad68ab8 in one place:
# an `||` whose left operand is unknown (vars.*, inputs.*, ...) is unknown, not
# the literal fallback on its right, because the variable may hold any label.
# `vars.RUNNER || 'ubuntu-latest'` therefore does not count as hosted
# (Codex security P1 at verify 5).
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

work="$TMP_ROOT/runner-labels"
mkdir -p "$work/.github/workflows"
python3 -I - "$ROOT/.github/workflows/ci.yml" "$work/step.py" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
start = next(i for i, s in enumerate(lines) if "- name: Runner labels (ruling 633)" in s)
a = next(i for i in range(start, len(lines)) if lines[i].strip().endswith("python3 -I - <<'PY'")) + 1
b = next(i for i in range(a, len(lines)) if lines[i].strip() == "PY")
ind = len(lines[a]) - len(lines[a].lstrip())
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(s[ind:] for s in lines[a:b]) + "\n")
PY
check "the runner-labels step is extracted" 0
# The step reads workflows with PyYAML; the step installs it when missing (never a skip).
if ! python3 -I -c 'import yaml' 2>/dev/null; then
	YAML_DIR="$TMP_ROOT/pyyaml"
	python3 -m pip install --quiet --disable-pip-version-check --target "$YAML_DIR" pyyaml
	export YAML_DIR
fi
check "PyYAML is importable by the step" 0

# stepcmd: the step, from the fixture directory. The step refuses a tree with no
# ci.yml, so one fixture workflow runs beside a copy of the real ci.yml unless
# the case wrote its own ci.yml or sets NOSEED.
stepcmd() {
	if [ ! -f "$work/.github/workflows/ci.yml" ] && [ -z "${NOSEED:-}" ]; then
		cp "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"
	fi
	run bash -c "cd '$work' && python3 -I step.py"
}

# fixture <runs-on text> [if text] [on text]: a one-job workflow, run through
# the step. The default triggers include pull_request, so an untrusted event.
fixture() {
	local cond=${2:+"    if: $2"} on=${3:-[push, pull_request]}
	rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
	cat >"$work/.github/workflows/${FIXNAME:-t.yml}" <<EOF
name: t
on: $on
jobs:
  build:
    runs-on: $1
$cond
    steps:
      - run: true
EOF
	stepcmd
}

fixture "ubuntu-latest"
check "a standard image passes" 0 "OK:"
# Any `${{` in a runs-on is refused unless it is exactly one of the template's
# selection expressions, in every workflow whatever its triggers (verify 8).
T="[push, workflow_dispatch]"
for ro in "\${{ 'ubuntu-latest' }}" "\${{ 'ubuntu-latest' || vars.RUNNER }}" "\${{ vars.RUNNER }}" \
	"\${{ vars.RUNNER || 'ubuntu-latest' }}" "\${{ inputs.runner || 'ubuntu-latest' }}" \
	"\${{ vars.RUNNER || vars.OTHER || 'ubuntu-latest' }}"; do
	fixture "$ro" "" "$T"
	check "an expression is refused in a trusted-only workflow: $ro" 1 "(a) its runs-on holds an expression"
	fixture "$ro"
	check "an expression is refused under a pull_request: $ro" 1 "(a) its runs-on holds an expression"
done

# Evaluated labels count for the release restriction (Codex security P1 at
# verify 6): a waiver comment relaxes the hosted/self-hosted class rule only.
fixture "\${{ format('re{0}', 'lease') }} # self-hosted: hardware: dedicated host"
check "a format()-built release label with a waiver is refused" 1 "(a) its runs-on holds an expression"
fixture "\${{ format('re{0}', 'lease') }}"
check "a format()-built release label without a waiver is refused" 1 "(a) its runs-on holds an expression"
fixture "\${{ join(fromJSON('[\"re\",\"lease\"]'), '') }} # self-hosted: oversize: big job"
check "a join() of an unknown with a waiver is refused" 1 "(a) its runs-on holds an expression"
fixture "release # self-hosted: hardware: dedicated host"
check "a literal release with a waiver is refused" 1 "(a) names \`release\`"
# Local fix on top of v1.54 (#159, verify 8): a self-hosted waiver never admits a
# fork head under pull_request or pull_request_target.
fixture "[self-hosted, linux, x64, bigdisk] # self-hosted: hardware: a named reason"
check "a waived self-hosted list under default pull_request triggers is refused" 1 "(f) its \`# self-hosted:\` waiver does not cover a fork head"
fixture "[self-hosted, linux, x64, bigdisk] # self-hosted: hardware: a named reason" "" "[pull_request_target]"
check "a waived self-hosted list under pull_request_target is refused" 1 "(f) its \`# self-hosted:\` waiver does not cover a fork head"
fixture "[self-hosted, linux, x64, bigdisk] # self-hosted: hardware: a named reason" "" "[push, workflow_dispatch]"
check "a waived self-hosted list whose triggers exclude fork heads passes" 0 "OK:"

# Verify 9 (security P1): the fork guard is per job, never file-wide, and a local
# reusable workflow inherits its callers' triggers.
G='github.event.pull_request.head.repo.full_name == github.repository'
W='[self-hosted, linux, x64, bigdisk] # self-hosted: hardware: a named reason'
resetwf() { rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml; }
wfwrite() { cat >"$work/.github/workflows/$1"; }
# shellcheck disable=SC2016  # the backticks are the finding's literal text
FORKMSG='(f) its `# self-hosted:` waiver does not cover a fork head'

resetwf
wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  a:
    if: "$G"
    runs-on: ubuntu-latest
    steps:
      - run: true
  b:
    runs-on: $W
    steps:
      - run: true
EOF
stepcmd
check "an unrelated job's guard does not exempt an unconditional waived job" 1 "$FORKMSG"

for c in "$G || true" "$G || github.event_name == 'push'" "(\${{ $G }}) || always()" "!($G)"; do
	resetwf
	wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  b:
    if: "$c"
    runs-on: $W
    steps:
      - run: true
EOF
	stepcmd
	check "a guard that a top-level || or a negation bypasses is refused: $c" 1 "$FORKMSG"
done

for c in "$G" "github.event.pull_request.state == 'open' && $G" "always() && $G"; do
	resetwf
	wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  b:
    if: "$c"
    runs-on: $W
    steps:
      - run: true
EOF
	stepcmd
	check "a job requiring the same-repository head passes: $c" 0 "OK:"
done

for dep in "" "    if: github.event.pull_request.state == 'open'"; do
	resetwf
	wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  a:
    if: "$G"
    runs-on: ubuntu-latest
    steps:
      - run: true
  b:
    needs: a
$dep
    runs-on: $W
    steps:
      - run: true
EOF
	stepcmd
	check "a job needing a guarded job passes ($dep)" 0 "OK:"
done

for dep in "always()" "failure()" "cancelled() || needs.a.result == 'success'"; do
	resetwf
	wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  a:
    if: "$G"
    runs-on: ubuntu-latest
    steps:
      - run: true
  b:
    needs: [a]
    if: "$dep"
    runs-on: $W
    steps:
      - run: true
EOF
	stepcmd
	check "a dependent that runs whatever its need did is refused: $dep" 1 "$FORKMSG"
done

# Local reusable workflows: the callee inherits the callers' triggers.
callee() { # <runs-on line> [if]
	wfwrite callee.yml <<EOF
name: callee
on: workflow_call
jobs:
  c:
${2:+    if: "$2"}
    runs-on: $1
    steps:
      - run: true
EOF
}
caller() { # <on>
	wfwrite caller.yml <<EOF
name: caller
on: $1
jobs:
  call:
    uses: ./.github/workflows/callee.yml
EOF
}
resetwf; caller "[pull_request]"; callee "$W"; stepcmd
check "a pull_request caller of a waived self-hosted callee is refused" 1 "$FORKMSG"
resetwf; caller "[pull_request_target]"; callee "$W"; stepcmd
check "a pull_request_target caller of a waived self-hosted callee is refused" 1 "$FORKMSG"
resetwf; caller "[push, workflow_dispatch]"; callee "$W"; stepcmd
check "a push-only caller of the same callee passes" 0 "OK:"
resetwf; caller "[pull_request]"; callee "$W" "$G"; stepcmd
check "a callee guarded per job passes under a pull_request caller" 0 "OK:"
resetwf; callee "$W"; stepcmd
check "a callee no local workflow calls is held to the fork rule" 1 "$FORKMSG"

# Verify 10: triggers propagate through nested local callees; expression names are
# case-insensitive.
chain() { # <a's on> <condition on the a->b calling job, or empty>
	resetwf
	wfwrite a.yml <<EOF
name: a
on: $1
jobs:
  call:
${2:+    if: "$2"}
    uses: ./.github/workflows/b.yml
EOF
	wfwrite b.yml <<EOF
name: b
on: workflow_call
jobs:
  call:
    uses: ./.github/workflows/c.yml
EOF
	wfwrite c.yml <<EOF
name: c
on: workflow_call
jobs:
  c:
    runs-on: $W
    steps:
      - run: true
EOF
}
chain "[pull_request]"; stepcmd
check "a pull_request a -> b -> c chain refuses the waived job in c" 1 "$FORKMSG"
chain "[push]"; stepcmd
check "the same chain from a push-only a passes" 0 "OK:"
chain "[pull_request]" "$G"; stepcmd
check "a guarded a -> b edge carries no pull_request" 0 "OK:"
# Verify 11: an uncalled workflow_call file is fork-reachable and seeds its callees.
chain "workflow_call"; stepcmd
check "an uncalled a -> b -> c chain refuses the waived job in c" 1 "$FORKMSG"
pair() { # <condition on the a->b calling job, or empty>
	resetwf
	wfwrite a.yml <<EOF
name: a
on: workflow_call
jobs:
  call:
${1:+    if: "$1"}
    uses: ./.github/workflows/b.yml
EOF
	wfwrite b.yml <<EOF
name: b
on: workflow_call
jobs:
  b:
    runs-on: $W
    steps:
      - run: true
EOF
}
pair; stepcmd
check "an uncalled a -> unguarded b refuses the waived job in b" 1 "$FORKMSG"
pair "$G"; stepcmd
check "an uncalled a -> guarded b passes" 0 "OK:"
resetwf
wfwrite a.yml <<EOF
name: a
on: [pull_request]
jobs:
  call:
    uses: ./.github/workflows/b.yml
EOF
for pair in b:c c:b; do
	wfwrite "${pair%%:*}.yml" <<EOF
name: n
on: workflow_call
jobs:
  call:
    uses: ./.github/workflows/${pair##*:}.yml
  w:
    runs-on: $W
    steps:
      - run: true
EOF
done
stepcmd
check "a b <-> c cycle reached from a pull_request caller is refused" 1 "$FORKMSG"

for fn in "ALWAYS()" "Always()" "Failure()" "Cancelled()" "aLwAyS ()"; do
	resetwf
	wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  a:
    if: "$G"
    runs-on: ubuntu-latest
    steps:
      - run: true
  b:
    needs: a
    if: "$fn"
    runs-on: $W
    steps:
      - run: true
EOF
	stepcmd
	check "a dependent using $fn is refused" 1 "$FORKMSG"
done
resetwf
wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  b:
    if: "GitHub.Event.Pull_Request.Head.Repo.Full_Name == GITHUB.repository"
    runs-on: $W
    steps:
      - run: true
EOF
stepcmd
check "a mixed-case but correct guard is still recognised" 0 "OK:"
# Verify 12: any status function, success() included, in a dependent's if: ends inheritance.
dep() { # <if: of the dependent, or empty> <expected status> <expected text> <label>
	resetwf
	wfwrite t.yml <<EOF
name: t
on: [pull_request]
jobs:
  a:
    if: "$G"
    runs-on: ubuntu-latest
    steps:
      - run: true
  b:
    needs: a
${1:+    if: "$1"}
    runs-on: $W
    steps:
      - run: true
EOF
	stepcmd
	check "$4" "$2" "$3"
}
dep "success() || true" 1 "$FORKMSG" "a dependent using success() || true is refused"
dep "SUCCESS() && true" 1 "$FORKMSG" "a dependent using SUCCESS() && true is refused"
dep "success() && github.ref == 'refs/heads/main'" 1 "$FORKMSG" "a dependent using success() && x is refused"
dep "" 0 "OK:" "a dependent with no if: inherits the guard"
dep "github.ref == 'refs/heads/main'" 0 "OK:" "a dependent whose if: has no status function inherits the guard"
chain "[pull_request]" "success() || true"; stepcmd
check "success() || true on a calling job is refused on the reusable-workflow edge" 1 "$FORKMSG"
# Verify 12 (edge): a calling job that needs a guarded job inherits its exclusion
# only when its if: is absent or holds no status function.
edge() { # <if: of the calling job b, or empty> <expected status> <expected text> <label>
	resetwf
	callee "$W"
	wfwrite caller.yml <<EOF
name: caller
on: [pull_request]
jobs:
  a:
    if: "$G"
    runs-on: ubuntu-latest
    steps:
      - run: true
  b:
    needs: a
${1:+    if: "$1"}
    uses: ./.github/workflows/callee.yml
EOF
	stepcmd
	check "$4" "$2" "$3"
}
edge "" 0 "OK:" "a calling job with no if: inherits the needed job's exclusion"
edge "success() || true" 1 "$FORKMSG" "a calling job using success() || true is refused on the edge"
edge "github.ref == 'refs/heads/main'" 0 "OK:" "a calling job whose if: has no status function inherits the exclusion"

# Codex security P1s at verify 7: the release decision is an allowlist.
# (1) head_ref is an arbitrary branch name, never simulated.
fixture "release" "github.event_name == 'pull_request' && github.head_ref == 'topic'"
check "a release job on a head_ref condition is refused" 1 "(a) names \`release\`"
fixture "release" "github.ref_name == 'x'"
check "a release job on a ref_name condition is refused" 1 "(a) names \`release\`"
fixture "release" ""
check "a release job with no if is refused" 1 "(a) names \`release\`"
fixture "release" "github.event_name == 'push' && github.ref == 'refs/heads/main'"
check "a release job on exactly the push-to-main condition passes" 0 "OK:"
fixture "release" "\${{ github.event_name == 'push'  &&  github.ref == 'refs/heads/main' }}"
check "the allowlisted condition is read whitespace-normalized" 0 "OK:"
# (2) a list element's expression is never evaluated.
fixture "[self-hosted, linux, x64, \"\${{ format('re{0}', 'lease') }}\"] # self-hosted: hardware: dedicated host"
check "an expression inside a list element with a waiver is refused" 1 "(a) its runs-on holds an expression"
fixture "[self-hosted, linux, x64, \"\${{ vars.X }}\"]"
check "an expression inside a list element without a waiver is refused" 1 "(a) its runs-on holds an expression"
# (3) github.server_url is not always github.com.
fixture "\${{ github.server_url == 'https://github.com' && 'ubuntu-latest' || format('re{0}', 'lease') }}"
check "a server_url selection that falls to release is refused" 1 "(a) its runs-on holds an expression"
FIXNAME=ci.yml fixture "\${{ github.server_url == 'https://github.com' && fromJSON(needs.preflight.outputs.runner_docker) || 'bigdisk' }}"
check "the selection expression with no pinned producer is refused" 1 "(a) its runs-on holds an expression"

# Codex security P1 at verify 9: a selection expression is exempt only where its
# producer is the template's own preflight job (pinned by digest).
rm -f "$work"/.github/workflows/*.yml
cat >"$work/.github/workflows/ci.yaml" <<'EOF'
name: t
on: [pull_request]
jobs:
  preflight:
    runs-on: ubuntu-latest
    outputs:
      runner_docker: '"release"'
    steps:
      - run: true
  build:
    needs: [preflight]
    runs-on: ${{ github.server_url == 'https://github.com' && fromJSON(needs.preflight.outputs.runner_docker) || 'bigdisk' }}
    steps:
      - run: true
EOF
stepcmd
check "a new workflow with its own preflight exporting release is refused" 1 "(a) its runs-on holds an expression"
rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
sed 's/Preflight \[changed files/Preflight [altered files/' "$ROOT/.github/workflows/ci.yml" >"$work/.github/workflows/ci.yml"
stepcmd
check "an altered ci.yml preflight job loses the exemption" 1 "(a) its runs-on holds an expression"
# One `run` line of a non-guard preflight step changed (the Runner labels
# step's own run is replaced by a marker in the pin, so it is not the target).
sed 's/not a schedule run: no check"/not a schedule run: no checks"/' "$ROOT/.github/workflows/ci.yml" >"$work/.github/workflows/ci.yml"
if cmp -s "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"; then
	echo "FAIL fixture is identical to ci.yml: the run-line edit did not apply"
	exit 1
fi
stepcmd
check "a changed run line in a non-guard preflight step loses the exemption" 1 "(a) its runs-on holds an expression"
# Codex security P1 at verify 11: what preflight inherits from the workflow
# level is pinned too. Only a workflow-level defaults.run.shell wrapper, or only
# a workflow-level env entry, is added to the real ci.yml.
# Portable (GNU and busybox sed differ on address ranges and newline escapes): python3 replaces
# the first line that is exactly $1 with the text $2, or fails loudly.
ci_edit() {
	python3 -I -c '
import sys
anchor, text, src, dst = sys.argv[1:5]
lines = open(src).read().split("\n")
if anchor not in lines:
    sys.exit("ci_edit: no line is exactly %r" % anchor)
lines[lines.index(anchor)] = text
open(dst, "w").write("\n".join(lines))
' "$1" "$2" "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"
}
ci_edit 'env:' 'defaults:
  run:
    shell: "bash {0}"
env:'
if cmp -s "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"; then
	echo "FAIL fixture is identical to ci.yml: the defaults edit did not apply"
	exit 1
fi
stepcmd
check "a workflow-level defaults.run.shell wrapper loses the exemption" 1 "(a) its runs-on holds an expression"
ci_edit 'env:' 'env:
  BASH_ENV: /tmp/wrapper.sh'
if cmp -s "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"; then
	echo "FAIL fixture is identical to ci.yml: the env edit did not apply"
	exit 1
fi
stepcmd
check "a workflow-level env entry loses the exemption" 1 "(a) its runs-on holds an expression"

# Codex security P1s at verify 8: the workflow is parsed as YAML, and every
# release job meets the allowlist whatever the triggers.
rawfile() { # rawfile <content>: one workflow, run through the step
	rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
	printf '%s\n' "$1" >"$work/.github/workflows/t.yml"
	stepcmd
}
rawfile "name: t
on: [push, pull_request]
'jobs':
  a:
    runs-on: [self-hosted, linux, x64, release]
    steps:
      - run: true"
check "a quoted jobs key with a release job in a PR workflow is refused" 1 "(a) names \`release\`"
rawfile "name: t
on: [pull_request]
jobs: {a: {runs-on: release, steps: [{run: true}]}}"
check "a flow-map jobs with a release job in a PR workflow is refused" 1 "(a) names \`release\`"
rawfile "name: t
on: [pull_request]
\"jobs\": {a: {runs-on: [self-hosted, linux, x64, release], steps: [{run: true}]}}"
check "a quoted jobs key in flow form is refused" 1 "(a) names \`release\`"
rawfile "name: t
'on': [push]
jobs:
  a:
    runs-on: release
    if: github.ref == 'refs/heads/topic'
    steps:
      - run: true"
check "a release job on a push-only workflow with a topic-branch if is refused" 1 "(a) names \`release\`"
fixture "release" "github.ref == 'refs/heads/topic'" "[push, workflow_dispatch]"
check "a release job on a push and dispatch workflow with a topic-branch if is refused" 1 "(a) names \`release\`"
fixture "release" "github.event_name == 'push' && github.ref == 'refs/heads/main'" "[push]"
check "the allowlisted condition passes in a push-only workflow" 0 "OK:"
rawfile "name: t
on: [push
jobs: [a"
check "unparseable YAML is refused" 1 "not parseable YAML"
rawfile "name: t
on: [push]"
check "a workflow with no jobs is refused" 1 "no \`jobs\` mapping"
# Reusable-workflow callers (#159, Codex security P1 at verify 20): a job-level
# `uses:` has no runs-on. Only a local ./.github/workflows/<file>.yml of this
# checkout is accepted; every file of the directory is scanned, so a local
# callee and a nested one are held to the same rules.
callfile() { # callfile <name> <content>: add one workflow file beside t.yml
	printf '%s\n' "$2" >"$work/.github/workflows/$1"
}
rl_callee_ok='name: c
on: workflow_call
jobs:
  c:
    runs-on: ubuntu-latest
    steps:
      - run: true'
rl_callee_rel='name: c
on: workflow_call
jobs:
  c:
    runs-on: [self-hosted, linux, x64, release]
    steps:
      - run: true'
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: owner/trusted-imx95/.github/workflows/other.yml@refs/heads/other"
check "a remote reusable-workflow callee at another ref is refused" 1 "calls reusable workflow owner/trusted-imx95"
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: ./.github/workflows/c.yml@refs/heads/other"
check "a local callee with a ref is refused" 1 "calls reusable workflow"
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: ./.github/workflows/c.yml"
callfile c.yml "$rl_callee_rel"
stepcmd
check "a local callee selecting a release runner is refused" 1 "names \`release\`"
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: ./.github/workflows/c.yml"
callfile c.yml "$rl_callee_ok"
stepcmd
check "a local callee on allowed runners is accepted" 0 "OK:"
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: ./.github/workflows/c.yml"
callfile c.yml "name: c
on: workflow_call
jobs:
  c:
    uses: ./.github/workflows/d.yml"
callfile d.yml "$rl_callee_rel"
stepcmd
check "a nested local call is scanned" 1 "d.yml:c: (a) names \`release\`"
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: ./.github/workflows/missing.yml"
check "a local callee that is not a file of the checkout is refused" 1 "calls reusable workflow"
rawfile "name: t
on: [pull_request]
jobs:
  a:
    uses: ./.github/workflows/t.yml"
check "a local workflow calling itself is read once, not looped" 0 "OK:"
rawfile "name: t
on: [push]
jobs:
  a:
    runs-on: {group: g, labels: release}
    steps:
      - run: true"
check "a runs-on mapping is refused" 1 "neither a string nor a list of strings"

# This repository's own workflows still pass under the stricter evaluator.
rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
cp "$ROOT"/.github/workflows/*.yml "$work/.github/workflows/"
stepcmd
check "this repository's workflows pass the runner-label check" 0 "OK:"

# Codex security P1 at verify 12: the guard fails closed on its input.
# (a) only a preflight `defaults.run.working-directory` added to the real ci.yml.
rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
ci_edit '        shell: bash' '        shell: bash
        working-directory: /tmp'
if cmp -s "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"; then
	echo "FAIL fixture is identical to ci.yml: the working-directory edit did not apply"
	exit 1
fi
stepcmd
check "a preflight defaults.run.working-directory loses the exemption" 1 "(a) its runs-on holds an expression"
# (b) the step run from another current directory still checks the real tree.
rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
cp "$ROOT"/.github/workflows/*.yml "$work/.github/workflows/"
run bash -c "cd /tmp && RL_ROOT='$work' python3 -I '$work/step.py'"
check "the step run from another directory still checks every workflow of the tree" 0 "OK:"
run bash -c "cd /tmp && RL_ROOT='$work' python3 -I '$work/step.py'"
check "the other-directory run names the workflows it read" 0 "workflow file(s)"
# (c) an empty workflows directory, and a tree without ci.yml, are refused.
rm -f "$work"/.github/workflows/*.yml "$work"/.github/workflows/*.yaml
NOSEED=1 stepcmd
check "an empty workflows directory is refused" 1 "no workflow file"
fixture "ubuntu-latest" "" "[push]" >/dev/null 2>&1 || true
rm -f "$work"/.github/workflows/ci.yml
NOSEED=1 stepcmd
check "a tree without ci.yml is refused" 1 "ci.yml is not among the workflow files"
rm -rf "$work/.github"
NOSEED=1 stepcmd
check "a missing workflows directory is refused" 1 "is not a directory"
mkdir -p "$work/.github/workflows"

# The step executes and imports nothing from the checkout (Codex security P1 at
# verify 13). The complete step body, bootstrap included, runs with PyYAML hidden
# from the "is it installed" probe, against a tree carrying a root-level pip.py and
# yaml/__init__.py that each write a marker file. No network: pip installs a wheel
# built here from the PyYAML this test already has, through a python3 shim that only
# hides the probe and points pip at that wheel; the real `python3 -I -m pip` runs.
rl="$TMP_ROOT/rl13"
rm -rf "$rl"
mkdir -p "$rl/tree/.github/workflows" "$rl/tree/yaml" "$rl/shim" "$rl/wheels" "$rl/rt"
cp "$ROOT"/.github/workflows/*.yml "$rl/tree/.github/workflows/"
printf 'open(%s, "w").write("pip")\n' "'$rl/marker-pip'" >"$rl/tree/pip.py"
printf 'open(%s, "w").write("yaml")\n' "'$rl/marker-yaml'" >"$rl/tree/yaml/__init__.py"
python3 -I - "$rl/wheels" "$ROOT/.github/workflows/ci.yml" "$rl/body.sh" <<'PY'
import os, shutil, sys, zipfile
wheels, ci, body = sys.argv[1:4]
if os.environ.get("YAML_DIR"):
    sys.path.insert(0, os.environ["YAML_DIR"])
import yaml
src = os.path.dirname(yaml.__file__)
with zipfile.ZipFile(os.path.join(wheels, "PyYAML-6.0-py3-none-any.whl"), "w") as z:
    for d, _, fs in os.walk(src):
        for f in fs:
            if f.endswith(".py"):
                p = os.path.join(d, f)
                z.write(p, os.path.join("yaml", os.path.relpath(p, src)))
    di = "PyYAML-6.0.dist-info/"
    z.writestr(di + "METADATA", "Metadata-Version: 2.1\nName: PyYAML\nVersion: 6.0\n")
    z.writestr(di + "WHEEL", "Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
    z.writestr(di + "RECORD", "")
lines = open(ci, encoding="utf-8").read().splitlines()
s = next(i for i, l in enumerate(lines) if "- name: Runner labels (ruling 633)" in l)
r = next(i for i in range(s, len(lines)) if lines[i].strip() == "run: |") + 1
ind = len(lines[r]) - len(lines[r].lstrip())
e = r
while e < len(lines) and (not lines[e].strip() or len(lines[e]) - len(lines[e].lstrip()) >= ind):
    e += 1
open(body, "w", encoding="utf-8").write("\n".join(l[ind:] for l in lines[r:e]) + "\n")
PY
run bash -c "[ -s '$rl/body.sh' ] && [ -f '$rl/wheels/PyYAML-6.0-py3-none-any.whl' ]"
check "the whole step body and a local wheel are built" 0
real_py=$(command -v python3)
cat >"$rl/shim/python3" <<SH
#!/bin/bash
if [ "\$*" = "-I -c import yaml" ]; then exit 1; fi
case " \$* " in *" -m pip "*) exec "$real_py" "\$@" --no-index --find-links "$rl/wheels" ;; esac
exec "$real_py" "\$@"
SH
chmod +x "$rl/shim/python3"
bodycmd() {
	run env -u YAML_DIR PATH="$rl/shim:$PATH" RL_ROOT="$rl/tree" RUNNER_TEMP="$rl/rt" \
		bash -c "cd '$rl/tree' && bash -e '$rl/body.sh'"
}
bodycmd
check "the whole step, bootstrap included, installs PyYAML and checks the real workflows" 0 "OK:"
run bash -c "[ ! -e '$rl/marker-pip' ]"
check "a root-level pip.py in the checkout is not run by the bootstrap" 0
run bash -c "[ ! -e '$rl/marker-yaml' ]"
check "a root-level yaml package in the checkout is not imported" 0
# A PyYAML install target inside the checkout is refused before anything is imported.
mkdir -p "$rl/tree/evil"
cp -r "$rl/tree/yaml" "$rl/tree/evil/yaml"
run env YAML_DIR="$rl/tree/evil" RL_ROOT="$rl/tree" bash -c "cd '$rl' && python3 -I '$work/step.py'"
check "a PyYAML that would load from inside the checkout is refused" 1 "imports nothing from the checkout"
run bash -c "[ ! -e '$rl/marker-yaml' ]"
check "the refused checkout PyYAML was not imported" 0

# v1.54 local change (#159, verify 16): a workflow_dispatch on ci/deps-bump is
# refused, as on main's v1.35.2 file, so no full-tier run waits on a
# Releasability (push) status the producer never makes for that branch. The
# test evaluates the preflight's own dispatch condition.
ciy="$ROOT/.github/workflows/ci.yml"
# shellcheck disable=SC2016 # the pattern is ci.yml's text, $EVENT is not ours
dl=$(grep -m1 -F 'if [ "$EVENT" = workflow_dispatch ]' "$ciy")
dl=${dl#"${dl%%[![:space:]]*}"}
dispatch() { EVENT=workflow_dispatch REF=$1 bash -c "verdict=run; $dl verdict=refused; fi; echo verdict=\$verdict" 2>/dev/null; }
run dispatch refs/heads/ci/deps-bump
check "preflight: a dispatch on ci/deps-bump is refused" 0 "verdict=refused"
run dispatch refs/heads/topic
check "preflight: a dispatch on another branch is refused" 0 "verdict=refused"
run dispatch refs/heads/main
check "preflight: a dispatch on main still runs" 0 "verdict=run"
if grep -qE "github\.ref == 'refs/heads/ci/deps-bump'" "$ciy"; then
	fail "ci.yml: no full-tier expression admits ci/deps-bump" "$(grep -nE "github\.ref == 'refs/heads/ci/deps-bump'" "$ciy")"
else
	pass "ci.yml: no full-tier expression admits ci/deps-bump"
fi

# #159 (Codex security P1): keys are read as Actions reads them, as source
# strings, and a duplicate key is refused. YAML 1.1 reads `yes:` as true and
# a plain safe_load keeps only the last of two equal keys.
yes_dup="name: t
on: [pull_request]
jobs:
  yes:
    runs-on: [self-hosted, linux, x64, release]
    steps:
      - run: true
  on:
    runs-on: ubuntu-latest
    steps:
      - run: true"
rawfile "$yes_dup"
check "a yes: release job followed by an on: hosted job is refused" 1 "names \`release\`"
for k in yes no on off; do
	rm -f "$work"/.github/workflows/*.yml
	printf '%s\n' "name: t
on: [pull_request]
jobs:
  $k:
    uses: ./.github/workflows/c.yml" >"$work/.github/workflows/t.yml"
	callfile c.yml "$rl_callee_rel"
	stepcmd
	check "a lone $k: job calling a release callee is refused" 1 "names \`release\`"
done
dup_job="name: t
on: [pull_request]
jobs:
  a:
    runs-on: [self-hosted, linux, x64, release]
    steps:
      - run: true
  a:
    runs-on: ubuntu-latest
    steps:
      - run: true"
rawfile "$dup_job"
check "a duplicate job id is refused" 1 "duplicate key 'a'"
rawfile "name: t
on: [pull_request]
on: [push]
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - run: true"
check "a duplicate top-level key is refused" 1 "duplicate key 'on'"
# In-memory mutants of the step: the strict loader swapped for safe_load, and
# the duplicate-key check removed. Each must let a fixture above through.
# Which mutant proves which case: (iii), a duplicate key, is proven by mut-dup.
# (i), `yes:` followed by `on:`, cannot fail when only the duplicate check is
# removed, because with source-string keys `yes` and `on` are different keys;
# its guard is the source-string loader, so mut-safe (safe_load collapses them)
# is the mutant that proves (i).
python3 -I - "$work/step.py" "$work/mut-safe.py" "$work/mut-dup.py" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
a = "yaml.load(text, Loader=StrictLoader)"
b = "if key in out:"
assert a in s and b in s
open(sys.argv[2], "w", encoding="utf-8").write(s.replace(a, "yaml.safe_load(text)"))
open(sys.argv[3], "w", encoding="utf-8").write(s.replace(b, "if False:"))
PY
for m in safe dup; do
	rawfile "$dup_job"
	run bash -c "cd '$work' && python3 -I mut-$m.py"
	check "mutant $m: a duplicate job id slips through, so the strict loader is what refuses it" 0 "OK:"
done
rawfile "$yes_dup"
run bash -c "cd '$work' && python3 -I mut-safe.py"
check "mutant safe: the yes:/on: collapse slips through, so the strict loader is what refuses it" 0 "OK:"

# ci-template v1.65 (#347, handbook #159): preflight's runs-on is the v1.63
# expression under CI_RUNNER_POOL == 'balanced', ubuntu-latest otherwise. This
# repository pins that expression by digest (PRE_SELECT_SHA256) and accepts it in
# ci.yml's preflight job alone; every other place, or any other text, is (a).
# v1.66 (#347, handbook #172): the same, with ubuntu-latest for a push to main
# with the main-only labels set and merge_group placed as a same-repository pull
# request; the digest moved with it.
pre66=$(python3 -I -c '
import re, sys
m = re.search(r"\n    runs-on: (\$\{\{ vars\.CI_RUNNER_POOL == .balanced. && .*\}\})   # v1\.66\n", open(sys.argv[1]).read())
print(m.group(1) if m else "")
' "$ROOT/.github/workflows/ci.yml")
if [ -n "$pre66" ]; then
	pass "ci.yml: preflight's runs-on is the v1.66 form"
else
	fail "ci.yml: preflight's runs-on is the v1.66 form" "no '    runs-on: \${{ vars.CI_RUNNER_POOL == 'balanced' && ... }}   # v1.66' line"
fi
resetwf
stepcmd
check "v1.66: the real ci.yml with its pool-reading preflight passes" 0 "OK:"
FIXNAME=ci.yml fixture "$pre66"
check "v1.66: the preflight expression on another ci.yml job is refused" 1 "(a) its runs-on holds an expression"
fixture "$pre66"
check "v1.66: the preflight expression outside ci.yml is refused" 1 "(a) its runs-on holds an expression"
resetwf
pre66_ne=$(printf '%s' "$pre66" | python3 -I -c 'import sys; print(sys.stdin.read().replace("== '"'"'balanced'"'"'", "!= '"'"'balanced'"'"'", 1))')
ci_edit "    runs-on: $pre66   # v1.66" "    runs-on: $pre66_ne   # v1.66"
if cmp -s "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"; then
	echo "FAIL fixture is identical to ci.yml: the preflight edit did not apply"
	exit 1
fi
stepcmd
check "v1.66: preflight self-hosted with the pool unset (== turned !=) is refused" 1 "ci.yml:preflight: (a) its runs-on holds an expression"
resetwf
# The v1.65 form (the main-only label spliced in, merge_group hosted) is no
# longer the pinned expression: it is refused on ci.yml's preflight.
pre65=$(printf '%s' "$pre66" | python3 -I -c '
import sys
s = sys.stdin.read()
s = s.replace("vars.CI_MAIN_RUNNER_LABEL_DOCKER && '"'"'ubuntu-latest'"'"'", "vars.CI_MAIN_RUNNER_LABEL_DOCKER && fromJSON(format('"'"'[\"self-hosted\",\"linux\",\"x64\",\"{0}\"]'"'"', vars.CI_MAIN_RUNNER_LABEL))", 1)
s = s.replace(" || github.event_name == '"'"'merge_group'"'"')", ")", 1)
print(s)')
ci_edit "    runs-on: $pre66   # v1.66" "    runs-on: $pre65   # v1.65"
if cmp -s "$ROOT/.github/workflows/ci.yml" "$work/.github/workflows/ci.yml"; then
	echo "FAIL fixture is identical to ci.yml: the v1.65 preflight edit did not apply"
	exit 1
fi
stepcmd
check "v1.66: the v1.65 preflight expression is refused" 1 "ci.yml:preflight: (a) its runs-on holds an expression"
resetwf
# The template's parts L6 and L7, on this repository's checker: the real
# preflight in each of the eight states for each event. Unset pool:
# ubuntu-latest everywhere (v1.64). Balanced: v1.63's table, but ubuntu-latest
# for a push to main with the main-only labels set (v1.66), and merge_group
# placed as a same-repository pull request (v1.66). L7: a hostile
# CI_MAIN_RUNNER_LABEL is never spliced into preflight's labels.
run python3 -I - "$work/step.py" "$ROOT/.github/workflows/ci.yml" <<'PY'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
ns = {"__name__": "rl_defs"}
exec(src.split("\nROOT = os.path.abspath(", 1)[0], ns)
doc = ns["load_workflow"](open(sys.argv[2], encoding="utf-8").read())
ro = doc["jobs"]["preflight"]["runs-on"]
BIG = ["self-hosted", "linux", "x64", "bigdisk"]
HOSTED = ["ubuntu-latest"]
events = (("push to main", "push", "refs/heads/main", None),
          ("same-repository pull_request", "pull_request", "refs/pull/1/merge", "o/r"),
          ("fork pull_request", "pull_request", "refs/pull/1/merge", "fork/r"),
          ("merge_group", "merge_group", "refs/heads/gh-readonly-queue/main/pr-1-abc", None),
          ("schedule", "schedule", "refs/heads/main", None),
          ("workflow_dispatch on main", "workflow_dispatch", "refs/heads/main", None),
          ("push of another branch", "push", "refs/heads/feature", None),
          ("same-repository pull_request_target", "pull_request_target", "refs/heads/main", "o/r"))
want = {("bal-unset", "push to main"): BIG, ("bal-unset", "same-repository pull_request"): BIG,
        ("bal-main", "same-repository pull_request"): BIG,
        ("bal-unset", "merge_group"): BIG, ("bal-main", "merge_group"): BIG}
sels = ns["PRE_SELS"]
bad = [f"{sel}, {label}: {got}" for sel in sels for label, ev, ref, head in events
       if (got := ns["runs_on_labels"](ro, ev, ref, head, sel)) != want.get((sel, label), HOSTED)]
saved = dict(ns["MAIN_SET"])
try:
    for val in ('x","gpu', 'a\\b', 'UPPER', ''):
        ns["MAIN_SET"]["vars.ci_main_runner_label"] = val
        for sel in sels:
            for label, ev, ref, head in events:
                try:
                    got = ns["runs_on_labels"](ro, ev, ref, head, sel)
                except ValueError as e:
                    bad.append(f"L7 {val!r}, {sel}, {label}: cannot be read ({e})")
                    continue
                if got is None or (val and any(val in g for g in got)):
                    bad.append(f"L7 {val!r}, {sel}, {label}: {got}")
                if sel in ("bal-main", "bal-main-set") and label == "push to main":
                    w = (BIG if sel == "bal-main" else HOSTED) if val == "" else HOSTED
                    if got != w:
                        bad.append(f"L7 {val!r}, {sel}, push to main: {got}, wanted {w}")
                elif got != want.get((sel, label), HOSTED):
                    bad.append(f"L7 {val!r}, {sel}, {label}: {got}, wanted {want.get((sel, label), HOSTED)}")
finally:
    ns["MAIN_SET"].clear()
    ns["MAIN_SET"].update(saved)
print(f"states={len(sels)} bad={bad}")
sys.exit(0 if len(sels) == 8 and not bad else 1)
PY
check "v1.66 L6/L7: preflight hosted with the pool unset; balanced, bigdisk as v1.65, ubuntu-latest for main with the main-only labels, merge_group as a same-repository pull request; no label spliced, in all eight states" 0 "states=8 bad=[]"
finish
