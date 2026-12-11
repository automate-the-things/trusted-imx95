"""ci-template v1.81 (Tenant Agent order 2026-12-04 12:40Z).

The workflows are read as text from the template directory; the shell steps
are read out of them and run under bash against a fake `gh` (a script in a
temporary PATH directory that logs each call and answers from a fixture).
Nothing reaches the network.

  V  govulncheck in the lint job on a pull request that changes go.mod or
     go.sum: the step exists once, in the lint job, with the network; its
     `if:` runs it only on pull_request with gomod true; a finding (a
     non-zero govulncheck) fails the step, a clean run passes.
  C  ci.yml's concurrency: a pull request's group carries its number and
     cancels; cancel-in-progress is false on push, merge_group and schedule.
  K  (template only, not carried: see the K banner below.)
  F  failure issues: ci.yml, nightly.yml, codeql.yml and toolchain-image.yml
     (the template's fuzz.yml is not in this repository) each have a `failure-issue` job that needs every
     other job, calls failure-issue.yml with `issues: write`, and whose
     `if:` is always() on the workflow's own events (so a green run reaches
     it) and false on pull_request, pull_request_target and merge_group.
     failure-issue.yml's step keeps ONE issue per workflow: a failed run
     opens it listing every failed job (labels main-fix and task:ready,
     milestone "Dev complete"), a later failed run updates it (body and
     comment, never a second issue), a green run closes it, a cancelled run
     leaves it; a failed job with its own issue (output `issue`) is linked,
     not reported twice; the gate job is listed only alone; it opens without
     a milestone and says so, re-adds a label that did not stick, writes
     nothing on a pull request or queue run, and its job has a concurrency
     group on the repository and workflow that never cancels.
  P  pr-closed.yml: on pull_request_target closed only, `actions: write`
     only, no checkout; cancels THIS pull request's ci.yml pull_request
     runs and code-review.yml pull_request_target runs, each by the PR
     number in its run-name (never by the run's pull_requests list),
     and no push, merge_group, other pull_request_target or own run, and no
     run of another open pull request on the same head sha.

A repository's copy (Tenant Agent order 14:06Z, 2026-12-05): run from any
directory but the handbook's template directory, the suite checks only the
optional workflows the repository carries (automerge.yml, docs-ci.yml,
codeql.yml, fuzz.yml) and prints a skip line for each one it does not; a
scans.yml whose line 1 says "(customized)" skips the two scans.yml F0 checks;
and pr-closed.yml may write its empty workflow permissions in block form
(`contents: none`), which grants the same nothing. In the
handbook every workflow is required, as before. K4 accepts code-review v5.16.0
or later.

Run: python3 -I software/templates/github-actions/testdata/ci-v181-tests.py

This repository's copy: taken from the handbook's
software/templates/github-actions/testdata/ci-v181-tests.py at handbook main
dd1bd55 (the v1.81.1 / code-review v5.16.0 carry; the template has no release
tag), cut to this repository's workflow set. test/ci_v181_test.sh lays
.github/workflows/*.yml out beside a testdata/ directory and runs it there.
"""
import json
import os
import re
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DIR = os.path.dirname(HERE)
FAILS = []
PASSES = [0]
IN_HANDBOOK = os.path.normpath(DIR).endswith(os.path.join("software", "templates", "github-actions"))
OPTIONAL = ("automerge.yml", "docs-ci.yml", "codeql.yml", "fuzz.yml", "code-review-claude.yml")
SKIPPED = set()


def carried(name):
    """False (with one skip line) for an optional workflow a repository's copy does not carry."""
    if IN_HANDBOOK or name not in OPTIONAL or os.path.isfile(os.path.join(DIR, name)):
        return True
    if name not in SKIPPED:
        SKIPPED.add(name)
        print(f"skip {name}: the repository does not carry it")
    return False


def check(cond, msg):
    print(("ok   " if cond else "FAIL ") + msg)
    if cond:
        PASSES[0] += 1
    else:
        FAILS.append(msg)


def read(name):
    return open(os.path.join(DIR, name)).read()


def jobs_of(text):
    """Top-level job ids, in order."""
    body = text.split("\njobs:\n", 1)[1]
    return re.findall(r"^  ([a-z][\w-]*):\n", body, re.M)


def job_block(text, job):
    body = text.split("\njobs:\n", 1)[1]
    m = re.search(r"^  " + re.escape(job) + r":\n", body, re.M)
    if not m:
        return None
    n = re.compile(r"^  [a-z][\w-]*:\n", re.M).search(body, m.end())
    return body[m.start():n.start() if n else len(body)]


def step_block(text, name):
    i = text.find("- name: " + name + "\n")
    if i < 0:
        return None
    m = re.compile(r"\n      - (name|uses): ").search(text, i + 1)
    n = re.compile(r"\n  [a-z][\w-]*:\n").search(text, i + 1)
    ends = [x.start() for x in (m, n) if x]
    return text[i:min(ends) if ends else len(text)]


def run_script(block):
    lines = block.split("\n")
    k = next(i for i, l in enumerate(lines) if l.strip() == "run: |")
    body = []
    for l in lines[k + 1:]:
        if l.strip() and not l.startswith(" " * 10):
            break
        body.append(l[10:])
    return "\n".join(body) + "\n"


def evaluate(expr, ctx):
    """A GitHub expression of ==, !=, &&, ||, !, () over github.*,
    needs.preflight.outputs.*, env.* and failure(), as Python."""
    def val(m):
        return repr(ctx.get(m.group(0), ""))
    py = expr.replace("failure()", repr(ctx.get("failure()", False)))
    py = py.replace("always()", repr(ctx.get("always()", True)))
    py = py.replace("!cancelled()", repr(not ctx.get("cancelled()", False)))
    # Context paths outside quoted strings only ('https://github.com' stays).
    py = re.sub(r"'[^']*'|(?:github|needs|env)\.[\w.-]+",
                lambda m: m.group(0) if m.group(0).startswith("'") else val(m), py)
    py = py.replace("&&", " and ").replace("||", " or ")
    py = re.sub(r"!(?!=)", " not ", py)
    return eval(py, {"__builtins__": {}})


def if_of(block):
    m = re.search(r"^    if: \$\{\{ (.*) \}\}\n", block, re.M)
    return m.group(1) if m else None


def concurrency(text):
    m = re.search(r"\nconcurrency:\n  group: (.*)\n  cancel-in-progress: (.*)\n", text)
    return (m.group(1), m.group(2)) if m else (None, None)


def cancel_value(cancel, event, action=""):
    if cancel in ("true", "false"):
        return cancel == "true"
    m = re.fullmatch(r"\$\{\{ (.*) \}\}", cancel)
    return bool(evaluate(m.group(1), {"github.event_name": event, "github.event.action": action})) if m else None


def render(group, ctx):
    """A concurrency group string with each ${{ }} evaluated in ctx."""
    def one(m):
        e = re.sub(r"format\('([^']*)', ([\w.]+)\)",
                   lambda f: repr(f.group(1).replace("{0}", str(ctx.get(f.group(2), "")))), m.group(1))
        return str(evaluate(e, ctx))
    return re.sub(r"\$\{\{ (.*?) \}\}", one, group)


def triggers(text):
    on = text.split("\non:\n", 1)[1]
    on = re.split(r"\n(?=\S)", on, 1)[0]
    return re.findall(r"^  ([a-z_]+):", on, re.M)


CI = read("ci.yml")

# --- V: govulncheck ------------------------------------------------------------
step = step_block(CI, "govulncheck (go.mod or go.sum changed, v1.81)")
check(step is not None, "V0 the step `govulncheck (go.mod or go.sum changed, v1.81)` exists")
check(CI.count("- name: govulncheck (") == 1, "V0 exactly one govulncheck step in ci.yml")
check(step is not None and step in (job_block(CI, "lint") or ""), "V0 the step is in the lint job")
_v = re.match(r"# ci-template: v1\.(\d+)(?:\.\d+)? ", CI)
check(_v is not None and int(_v.group(1)) >= 81, "V0 line 1 is ci-template v1.81 or later")
if step:
    check("IN_IMAGE_NETWORK: bridge" in step, "V1 the step has the network for the vulnerability database")
    check("continue-on-error" not in step and "|| true" not in step, "V1 a finding is not swallowed")
    cond = re.search(r"if: \$\{\{ (.*) \}\}", step).group(1)
    base = {"env.TOOLCHAIN_IMAGE": "img", "github.event_name": "pull_request", "needs.preflight.outputs.gomod": "true"}
    check(evaluate(cond, base) is True, "V2 pull_request with gomod true: runs")
    check(evaluate(cond, dict(base, **{"needs.preflight.outputs.gomod": "false"})) is False,
          "V3 pull_request that does not touch go.mod or go.sum: skipped")
    for ev in ("push", "merge_group", "schedule", "workflow_dispatch"):
        check(evaluate(cond, dict(base, **{"github.event_name": ev})) is False, f"V4 {ev}: skipped")
    check(evaluate(cond, dict(base, **{"cancelled()": True})) is False, "V4 a cancelled run: skipped")
    script = run_script(step)
    for rc_want, gv_rc, label in ((True, 3, "V5 a finding (govulncheck exit 3) fails the step"),
                                  (False, 0, "V6 no finding passes the step")):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "scripts"))
            os.makedirs(os.path.join(d, "bin"))
            itc = os.path.join(d, "scripts", "in-toolchain-image.sh")
            open(itc, "w").write('#!/bin/bash\nshift\nexec bash -c "$1"\n')
            gv = os.path.join(d, "bin", "govulncheck")
            open(gv, "w").write(f'#!/bin/bash\necho "$@" > "{d}/args"\nexit {gv_rc}\n')
            for f in (itc, gv):
                os.chmod(f, 0o755)
            env = dict(os.environ, PATH=os.path.join(d, "bin") + ":" + os.environ["PATH"],
                       GO_BUILD_TAGS="fips  pkcs11", TOOLCHAIN_IMAGE="img")
            r = subprocess.run(["bash", "-e", "-c", script], cwd=d, env=env, capture_output=True, text=True)
            check((r.returncode != 0) == rc_want, label + f" (rc {r.returncode})")
            args = open(os.path.join(d, "args")).read().strip() if os.path.exists(os.path.join(d, "args")) else ""
            check(args == "-tags fips,pkcs11 ./...", f"V7 the tags pass with commas, got {args!r}")

# --- C: ci.yml concurrency ------------------------------------------------------
group, cancel = concurrency(CI)
check(group is not None, "C0 ci.yml has a workflow concurrency block")
if group:
    g = re.fullmatch(r"\$\{\{ github\.workflow \}\}-\$\{\{ (.*) \}\}", group).group(1)

    def grp(**kw):
        ctx = {"github.event_name": "push", "github.ref": "refs/heads/main", "github.sha": "a1",
               "github.repository": "o/r"}
        ctx.update(kw)
        py = re.sub(r"format\('([^']*)', (github\.\w+)\)", lambda m: repr(m.group(1).replace("{0}", ctx[m.group(2)])), g)
        return evaluate(py, ctx)
    pr = grp(**{"github.event_name": "pull_request", "github.ref": "refs/pull/7/merge"})
    check(pr == "refs/pull/7/merge" and "7" in pr, f"C1 a pull request's group is keyed on its number, got {pr!r}")
    check(pr == grp(**{"github.event_name": "pull_request", "github.ref": "refs/pull/7/merge", "github.sha": "b2"}),
          "C1 two heads of one pull request share the group")
    check(cancel_value(cancel, "pull_request") is True, "C2 a pull_request run cancels the superseded one")
    check(cancel_value(cancel, "push") is False, "C3 cancel-in-progress is false on a push to main")
    check(cancel_value(cancel, "merge_group") is False, "C4 cancel-in-progress is false on merge_group")
    check(cancel_value(cancel, "schedule") is False,
          "C5 cancel-in-progress is false on schedule: a schedule run waits in schedule-{repository}, never cancels")

# --- K: not carried here -------------------------------------------------------
# The template's part K covers the template's own PR-triggered set
# (docs-ci.yml, and codeql.yml and fuzz.yml for K5/K6), which this repository
# does not carry, and it holds releasability.yml to no rule. This copy runs
# V, C, F and P only.

# --- F: failure issues -------------------------------------------------------------
CALLERS = {
    "ci.yml": ("schedule", "refs/heads/main"),
    "nightly.yml": ("schedule", "refs/heads/main"),
    "codeql.yml": ("schedule", "refs/heads/main"),
    "toolchain-image.yml": ("push", "refs/heads/main"),
}
for f, (ev, ref) in CALLERS.items():
    if not carried(f):
        continue
    t = read(f)
    jb = job_block(t, "failure-issue")
    check(jb is not None, f"F0 {f} has a failure-issue job")
    if jb is None:
        continue
    others = [j for j in jobs_of(t) if j != "failure-issue"]
    check(jobs_of(t)[-1] == "failure-issue", f"F0 {f}: failure-issue is the last job")
    m = re.search(r"^    needs: \[(.*)\]", jb, re.M)
    needs_ = [x.strip() for x in m.group(1).split(",")] if m else []
    check(sorted(needs_) == sorted(others), f"F0 {f}: failure-issue needs every other job ({others}), got {needs_}")
    check(jb.count("uses: ./.github/workflows/failure-issue.yml") == 1, f"F0 {f}: calls failure-issue.yml once")
    check(t.count("uses: ./.github/workflows/failure-issue.yml") == 1, f"F0 {f}: no other job calls failure-issue.yml")
    check(re.search(r"permissions:\n      issues: write\n    uses:", jb) is not None, f"F0 {f}: issues: write and nothing else")
    check("needs: ${{ toJSON(needs) }}" in jb, f"F0 {f}: passes toJSON(needs)")
    cond = if_of(jb)
    check(cond is not None and cond.startswith("always() && "), f"F1 {f}: `if:` starts with always(), got {cond!r}")
    ctx = {"failure()": True, "always()": True, "github.server_url": "https://github.com", "github.event_name": ev, "github.ref": ref}
    check(cond is not None and evaluate(cond, ctx) is True, f"F1 {f}: a failed {ev} run on main reaches the issue job")
    check(evaluate(cond, dict(ctx, **{"failure()": False})) is True, f"F1 {f}: a green {ev} run reaches it too (to close the issue)")
    check(evaluate(cond, dict(ctx, **{"github.server_url": "https://gitea.example"})) is False, f"F1 {f}: github.com only")
    for bad in ("pull_request", "pull_request_target", "merge_group"):
        check(evaluate(cond, dict(ctx, **{"github.event_name": bad, "github.ref": "refs/pull/7/merge"})) is False
              and evaluate(cond, dict(ctx, **{"github.event_name": bad})) is False, f"F2 {f}: never on {bad}")
check("gate-job: ci-gate" in (job_block(CI, "failure-issue") or ""), "F0 ci.yml names ci-gate as the gate job")
# F0: the jobs that open their own issue hand its number to failure-issue.yml.
SC = read("scans.yml")
# This repository's scans.yml opens only the security issue (no scan issue).
check("value: ${{ jobs.security-issue.outputs.issue }}" in SC,
      "F0 scans.yml: the reusable workflow's output `issue` is the security issue")
check(SC.count('echo "number=$issue" >> "$GITHUB_OUTPUT"') == 1, "F0 scans.yml: the security issue step writes its number")

FI = read("failure-issue.yml")
check(FI.startswith("# failure-issue-template: v1.2 "), "F3 failure-issue.yml line 1 is v1.2")
# v1.2: optional `title` and `labels` inputs; a caller that passes neither keeps
# the stable per-workflow title and main-fix task:ready.
check(re.search(r"\n      title:\n        description: [^\n]*\n        type: string\n        default: ''\n", FI) is not None
      and re.search(r"\n      labels:\n        description: [^\n]*\n        type: string\n        default: ''\n", FI) is not None,
      "F3 v1.2 failure-issue.yml takes optional title and labels inputs, empty by default")
check("\n      ISSUE_TITLE: ${{ inputs.title }}\n" in FI
      and "\n      ISSUE_LABELS: ${{ inputs.labels || 'main-fix task:ready' }}\n" in FI,
      "F3 v1.2 the inputs reach the step through env; labels default to main-fix task:ready")
# v1.1: a called workflow may ask for no scope its caller does not grant; every caller grants
# issues: write alone (F0), so the workflow level grants nothing, in block form.
check("\npermissions:\n  contents: none\n\njobs:\n" in FI and re.search(r"^ *contents: read", FI, re.M) is None,
      "F3 failure-issue.yml's workflow permissions grant nothing (contents: none, block form)")
_fi_scopes = set(re.findall(r"^ {4,6}([a-z-]+): (?:read|write)$", FI, re.M))
check(_fi_scopes == {"issues"}, f"F3 failure-issue.yml asks for no scope beyond its callers' issues: write ({sorted(_fi_scopes)})")
check(re.search(r"^  workflow_call:\n", FI, re.M) is not None and not re.search(r"^  (pull_request|merge_group|push|schedule)", FI, re.M),
      "F3 failure-issue.yml is reusable only")
fij = job_block(FI, "issue")
fcond = if_of(fij)
for ev in ("pull_request", "pull_request_target", "merge_group"):
    check(evaluate(fcond, {"github.server_url": "https://github.com", "github.event_name": ev}) is False,
          f"F3 failure-issue.yml's job refuses {ev}")
check(evaluate(fcond, {"github.server_url": "https://github.com", "github.event_name": "schedule"}) is True,
      "F3 failure-issue.yml's job runs on schedule")
check(re.search(r"    permissions:\n      issues: write\n    env:", fij) is not None, "F3 the job's token is issues: write only")
check("actions/checkout" not in FI, "F3 failure-issue.yml checks out nothing")
check(re.search(r"\n    concurrency:\n      group: failure-issue-\$\{\{ github\.repository \}\}-\$\{\{ github\.workflow \}\}\n"
                r"      cancel-in-progress: false\n", fij) is not None,
      "F3 the job's concurrency group is the repository and workflow, never cancelling")
FSCRIPT = run_script(step_block(FI, "Open, update or close the workflow's one failure issue"))

FAKE_GH = r'''#!PY -I
import json, os, re, sys
d = os.environ["FAKE_DIR"]
st = json.load(open(os.path.join(d, "state.json")))
a = sys.argv[1:]
inp = sys.stdin.read() if "--input" in a else ""
open(os.path.join(d, "calls.jsonl"), "a").write(json.dumps({"argv": a, "input": inp}) + "\n")
assert a[0] == "api"
path = next(x for x in a[1:] if x.startswith("repos/"))
method = a[a.index("-X") + 1] if "-X" in a else ("POST" if ("--input" in a or "-f" in a) else "GET")
p = path.split("?")[0]
if re.fullmatch(r"repos/[^/]+/[^/]+/labels/.+", p):
    sys.exit(0 if st.get("labels_exist", True) else 1)
if p.endswith("/labels") and "/issues/" not in p:
    sys.exit(0)
if p.endswith("/milestones"):
    print(json.dumps(st.get("milestones", []))); sys.exit(0)
if re.fullmatch(r"repos/[^/]+/[^/]+/issues", p) and method == "GET":
    print(json.dumps(st.get("issues", []))); sys.exit(0)
if re.fullmatch(r"repos/[^/]+/[^/]+/issues", p):
    print(st.get("next_number", 900)); sys.exit(0)
if re.fullmatch(r"repos/[^/]+/[^/]+/issues/\d+", p) and method == "PATCH":
    sys.exit(0)
if p.endswith("/comments"):
    sys.exit(0)
if re.search(r"/issues/\d+/labels$", p) and method == "GET":
    if st.get("labels_stick", True):
        print("main-fix"); print("task:ready")
    sys.exit(0)
if re.search(r"/issues/\d+/labels$", p):
    sys.exit(0)
if p.endswith("/actions/runs"):
    s = re.search(r"status=(\w+)", path).group(1)
    print(json.dumps({"workflow_runs": [r for r in st.get("runs", []) if r["status"] == s]})); sys.exit(0)
if p.endswith("/cancel"):
    sys.exit(0)
sys.exit("fake gh: no route for " + " ".join(a))
'''.replace("PY", sys.executable)


def fake_run(script, state, env):
    with tempfile.TemporaryDirectory() as d:
        os.makedirs(os.path.join(d, "bin"))
        gh = os.path.join(d, "bin", "gh")
        open(gh, "w").write(FAKE_GH)
        os.chmod(gh, os.stat(gh).st_mode | stat.S_IEXEC)
        json.dump(state, open(os.path.join(d, "state.json"), "w"))
        e = dict(os.environ, PATH=os.path.join(d, "bin") + ":" + os.environ["PATH"], FAKE_DIR=d,
                 GITHUB_STEP_SUMMARY=os.path.join(d, "summary.md"), **env)
        r = subprocess.run(["bash", "-c", script], env=e, capture_output=True, text=True)
        cp = os.path.join(d, "calls.jsonl")
        calls = [json.loads(l) for l in open(cp)] if os.path.exists(cp) else []
        sp = os.path.join(d, "summary.md")
        summ = open(sp).read() if os.path.exists(sp) else ""
        return r.returncode, r.stdout + r.stderr + summ, calls


def needs(**res):
    """job=result, or job=(result, own issue output)."""
    out = {}
    for k, v in res.items():
        r, o = (v, "") if isinstance(v, str) else v
        out[k.replace("_", "-")] = {"result": r, "outputs": ({"issue": o} if o else {})}
    return json.dumps(out)


FENV = {"REPO": "o/r", "WORKFLOW": "Nightly", "EVENT": "schedule", "REF_NAME": "main", "SHA": "abc123",
        "GATE_JOB": "", "MILESTONE_TITLE": "Dev complete", "ISSUE_LABELS": "main-fix task:ready", "ISSUE_TITLE": "",
        "RUN_URL": "https://github.com/o/r/actions/runs/1", "GH_TOKEN": "x"}
MS = [{"title": "Other", "number": 3}, {"title": "Dev complete", "number": 7}]
TITLE = "[failure-issue] Nightly failed on main"


def creates(calls):
    return [json.loads(c["input"]) for c in calls
            if re.fullmatch(r"repos/o/r/issues", c["argv"][1]) and c["input"]]


def comments(calls):
    return [c["argv"][1] for c in calls if c["argv"][1].endswith("/comments")]


def patches(calls):
    """(issue path, argv after it, input) for each PATCH of an issue."""
    return [(c["argv"][c["argv"].index("-X") + 2], c["argv"], c["input"]) for c in calls
            if "-X" in c["argv"] and c["argv"][c["argv"].index("-X") + 1] == "PATCH"]


def writes(calls):
    return [c for c in calls if "-X" in c["argv"] or c["input"] or "-f" in c["argv"]]


# F4: two failed jobs open ONE issue that lists both.
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, NEEDS_JSON=needs(fips="failure", trivy="failure", scans="success", lint_sweeps="skipped")))
cr = creates(calls)
check(rc == 0 and len(cr) == 1, f"F4 two failed jobs open ONE issue (rc {rc}, {len(cr)} created) {out[-300:] if rc else ''}")
if cr:
    check(cr[0]["title"] == TITLE, f"F4 the stable per-workflow title, got {cr[0]['title']!r}")
    check("- `fips`" in cr[0]["body"] and "- `trivy`" in cr[0]["body"] and "scans" not in cr[0]["body"].split("Run:")[0],
          "F4 the body lists every failed job and no other")
    check(cr[0]["labels"] == ["main-fix", "task:ready"], f"F4 labels main-fix and task:ready, got {cr[0]['labels']}")
    check(cr[0].get("milestone") == 7, f"F4 milestone \"Dev complete\" (7), got {cr[0].get('milestone')}")
    check("https://github.com/o/r/actions/runs/1" in cr[0]["body"], "F4 the body links the run")

# F5: an open issue with the title is updated (body and comment), never a second one.
existing = [{"number": 41, "title": TITLE},
            {"number": 42, "title": "[failure-issue] CI failed on main"},
            {"number": 43, "title": TITLE, "pull_request": {}}]
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": existing},
                          dict(FENV, NEEDS_JSON=needs(fips="failure", trivy="failure")))
pt = patches(calls)
check(rc == 0 and creates(calls) == [], f"F5 a failing night with the issue open opens no second issue (rc {rc})")
check(comments(calls) == ["repos/o/r/issues/41/comments"], f"F5 the open issue (not a PR, not another workflow's) gets a comment, got {comments(calls)}")
check(len(pt) == 1 and pt[0][0] == "repos/o/r/issues/41" and "- `trivy`" in json.loads(pt[0][2])["body"],
      f"F5 its body is replaced with tonight's failed jobs, got {pt}")
check(not any("milestones" in c["argv"][1] for c in calls), "F5 an update reads no milestone")

# F6: no "Dev complete" milestone.
rc, out, calls = fake_run(FSCRIPT, {"milestones": [{"title": "Other", "number": 3}], "issues": []},
                          dict(FENV, NEEDS_JSON=needs(scans="failure")))
cr = creates(calls)
check(rc == 0 and len(cr) == 1 and "milestone" not in cr[0], "F6 no \"Dev complete\" milestone: opened without one")
check(bool(cr) and 'no open milestone "Dev complete"' in cr[0]["body"], "F6 the body says the milestone is missing")

# F7: the gate job is listed only alone.
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, WORKFLOW="CI", GATE_JOB="ci-gate",
                               NEEDS_JSON=needs(lint="failure", image="failure", ci_gate="failure", soak="skipped")))
cr = creates(calls)
check(len(cr) == 1 and cr[0]["title"] == "[failure-issue] CI failed on main" and "- `lint`" in cr[0]["body"]
      and "- `image`" in cr[0]["body"] and "ci-gate" not in cr[0]["body"],
      f"F7 one issue for CI listing lint and image, the gate left out beside them, got {cr}")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, WORKFLOW="CI", GATE_JOB="ci-gate", NEEDS_JSON=needs(lint="success", ci_gate="failure")))
cr = creates(calls)
check(len(cr) == 1 and "- `ci-gate`" in cr[0]["body"], f"F7 the gate alone is listed, got {cr}")

# F8: a green run closes the open issue; with none open it writes nothing.
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": existing},
                          dict(FENV, NEEDS_JSON=needs(fips="success", trivy="skipped", scans="success")))
pt = patches(calls)
check(rc == 0 and creates(calls) == [] and comments(calls) == ["repos/o/r/issues/41/comments"]
      and len(pt) == 1 and pt[0][0] == "repos/o/r/issues/41" and "state=closed" in pt[0][1],
      f"F8 a green run comments on and closes the open failure issue #41 only, got {pt} {comments(calls)} (rc {rc})")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, NEEDS_JSON=needs(fips="success")))
check(rc == 0 and writes(calls) == [], f"F8 a green run with no open issue writes nothing ({writes(calls)})")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": existing},
                          dict(FENV, NEEDS_JSON=needs(fips="cancelled", trivy="success")))
check(rc == 0 and writes(calls) == [], f"F8 a cancelled run (no failed job) is not green: it neither closes nor opens ({writes(calls)})")

# F9: labels that did not stick are added back.
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": [], "labels_stick": False},
                          dict(FENV, NEEDS_JSON=needs(fips="failure")))
added = [c["argv"] for c in calls if re.search(r"/issues/\d+/labels$", c["argv"][1]) and "-f" in c["argv"]]
check(rc == 0 and sorted(a[a.index("-f") + 1] for a in added) == ["labels[]=main-fix", "labels[]=task:ready"],
      f"F9 labels that did not stick are added back, got {added}")

# F10: a pull request or queue run writes nothing and reads nothing.
for ev in ("pull_request", "pull_request_target", "merge_group"):
    rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                              dict(FENV, EVENT=ev, NEEDS_JSON=needs(fips="failure")))
    check(rc == 0 and calls == [], f"F10 a {ev} run writes nothing (rc {rc}, {len(calls)} calls)")

# F11: a failed job that opened its own issue is linked, not reported twice.
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, WORKFLOW="Fuzz", NEEDS_JSON=needs(fuzz=("failure", "77"))))
check(rc == 0 and writes(calls) == [], f"F11 the only failed job has its own issue: no failure issue is opened ({writes(calls)})")
check("#77" in out, "F11 the run's summary links the job's own issue #77")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, NEEDS_JSON=needs(scans=("failure", " 55 56"), trivy="failure")))
cr = creates(calls)
check(len(cr) == 1 and "- `scans`: tracked in #55 #56" in cr[0]["body"] and "- `trivy`\n" in cr[0]["body"],
      f"F11 with another job failed, the ONE issue lists both and links scans' own issues, got {cr}")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": existing},
                          dict(FENV, NEEDS_JSON=needs(scans=("failure", "55"))))
check(creates(calls) == [] and comments(calls) == ["repos/o/r/issues/41/comments"],
      "F11 an open failure issue is updated (not closed) when tonight's only failure has its own issue")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(FENV, NEEDS_JSON=needs(scans=("failure", "x;rm -rf /"))))
cr = creates(calls)
check(len(cr) == 1 and "rm -rf" not in cr[0]["body"], "F11 an output that holds no number is not a link: the job is reported")

# F12 (v1.2): a caller's title and labels replace the defaults; the issue is
# still ONE, found, updated and closed by that title.
BT = "ci: budget exceeded"
BENV = dict(FENV, WORKFLOW="CI Budget", EVENT="workflow_run", ISSUE_TITLE=BT, ISSUE_LABELS="ci task:ready")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": [{"number": 61, "title": "[failure-issue] CI Budget failed on main"}]},
                          dict(BENV, NEEDS_JSON=needs(report="failure", measure="success")))
cr = creates(calls)
check(rc == 0 and len(cr) == 1 and cr[0]["title"] == BT and cr[0]["labels"] == ["ci", "task:ready"],
      f"F12 the caller's title and labels open the issue, without main-fix (rc {rc}), got {cr}")
check(comments(calls) == [], "F12 an issue under the default title is not the caller's issue")
budget_open = [{"number": 62, "title": BT}, {"number": 63, "title": BT, "pull_request": {}}]
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": budget_open}, dict(BENV, NEEDS_JSON=needs(report="failure")))
check(rc == 0 and creates(calls) == [] and comments(calls) == ["repos/o/r/issues/62/comments"],
      f"F12 a later breach updates the open issue #62 by its title, got {comments(calls)}")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": budget_open}, dict(BENV, NEEDS_JSON=needs(report="success")))
pt = patches(calls)
check(rc == 0 and len(pt) == 1 and pt[0][0] == "repos/o/r/issues/62" and "state=closed" in pt[0][1],
      f"F12 a run within the budget closes #62, got {pt}")
rc, out, calls = fake_run(FSCRIPT, {"milestones": MS, "issues": []},
                          dict(BENV, ISSUE_LABELS="main-fix task:ready", NEEDS_JSON=needs(report="failure")))
cr = creates(calls)
check(len(cr) == 1 and cr[0]["title"] == BT and cr[0]["labels"] == ["main-fix", "task:ready"],
      f"F12 enforce passes main-fix: the issue carries it, got {cr}")

# --- P: pr-closed.yml ------------------------------------------------------------
PC = read("pr-closed.yml")
check(PC.startswith("# pr-closed-template: v1 "), "P0 pr-closed.yml line 1 is v1")
check(re.search(r"\non:\n  pull_request_target:\n    branches: \[main\]\n    types: \[closed\]\n\n", PC) is not None,
      "P0 triggered by pull_request_target closed only")
check(("\npermissions: {}\n" in PC or "\npermissions:\n  contents: none\n\n" in PC) and re.search(r"    permissions:\n      actions: write\n    env:", PC) is not None,
      "P0 the token is actions: write on the job only")
check("actions/checkout" not in PC, "P0 checks out nothing")
check("PR_NUMBER: ${{ github.event.pull_request.number }}" in PC, "P0 the step reads the PR number")
PSCRIPT = run_script(step_block(PC, "Cancel queued and running runs on the head"))
SHA = "0123456789abcdef0123456789abcdef01234567"


def cr_title(n):
    return f"Code Review: PR #{n} into main at {SHA}"


def ci_title(n, base="main"):
    return f"CI: PR #{n} into {base} at {SHA}"


A, B = 7, 70   # two open pull requests with one head sha; 70 also tests a prefix match
runs = [
    {"id": 1, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [{"number": A}],
     "display_title": ci_title(A)},
    # One branch with PRs into two bases: B's run lists both PRs, and its
    # run-name names B only. Closing A must not cancel it.
    {"id": 2, "status": "queued", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [{"number": A}, {"number": B}],
     "display_title": ci_title(B, "release")},
    {"id": 3, "status": "in_progress", "event": "pull_request_target", "path": ".github/workflows/code-review.yml", "display_title": cr_title(A)},
    {"id": 4, "status": "in_progress", "event": "pull_request_target", "path": ".github/workflows/automerge.yml", "display_title": cr_title(A)},
    {"id": 5, "status": "in_progress", "event": "push", "path": ".github/workflows/ci.yml", "pull_requests": []},
    {"id": 6, "status": "waiting", "event": "merge_group", "path": ".github/workflows/ci.yml", "pull_requests": []},
    {"id": 7, "status": "in_progress", "event": "pull_request_target", "path": ".github/workflows/pr-closed.yml", "display_title": "PR closed"},
    {"id": 8, "status": "in_progress", "event": "pull_request_target", "path": ".github/workflows/signatures.yml"},
    {"id": 9, "status": "in_progress", "event": "pull_request_target", "path": None},
    # PR B's runs on the same head sha.
    {"id": 11, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [{"number": B}],
     "display_title": ci_title(B)},
    {"id": 12, "status": "queued", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [{"number": B}],
     "display_title": ci_title(B)},
    {"id": 13, "status": "in_progress", "event": "pull_request_target", "path": ".github/workflows/code-review.yml", "display_title": cr_title(B)},
    # A code-review run that is not pull_request_target is never taken.
    {"id": 14, "status": "in_progress", "event": "workflow_dispatch", "path": ".github/workflows/code-review.yml", "display_title": cr_title(A)},
    # A ci.yml pull_request run without the CI run-name is not this PR's,
    # even when its pull_requests list holds A.
    {"id": 15, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [{"number": A}],
     "display_title": "Fix the thing (PR #7)"},
    # Another pull_request workflow whose title reads like the CI run-name is
    # never taken: only ci.yml runs are matched.
    {"id": 16, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/docs-ci.yml", "pull_requests": [{"number": A}],
     "display_title": ci_title(A)},
]
FAKE_GH_AUTH = "x" * 1
penv = {"REPO": "o/r", "HEAD_SHA": SHA, "SELF_RUN": "7", "PR_NUMBER": str(A),
        "HEAD_REPO": "o/r", "HEAD_REF": "feature"}
# The fake gh never reads it; set apart so no line looks like a credential.
penv["GH_TOKEN"] = FAKE_GH_AUTH


def cancelled_ids(calls):
    return sorted(int(c["argv"][-1].split("/")[-2]) for c in calls if c["argv"][-1].endswith("/cancel"))


rc, out, calls = fake_run(PSCRIPT, {"runs": runs}, penv)
got = cancelled_ids(calls)
check(rc == 0 and got == [1, 3], f"P1 closing PR A cancels A's CI and code-review runs only, got {got} (rc {rc}) {out[-200:] if rc else ''}")
check(not set(got) & {2, 11, 12, 13}, "P1 closing PR A never cancels PR B's runs on the same head sha, even one whose list holds A")
rc, out, calls = fake_run(PSCRIPT, {"runs": runs}, dict(penv, PR_NUMBER=str(B)))
got = cancelled_ids(calls)
check(rc == 0 and got == [2, 11, 12, 13], f"P1 closing PR B cancels B's runs, never A's, got {got}")
check(all(f"head_sha={SHA}" in c["argv"][-1] for c in calls if "actions/runs?" in c["argv"][-1]), "P2 lists runs by the head sha")
rc, out, calls = fake_run(PSCRIPT, {"runs": runs}, dict(penv, HEAD_SHA="abc;rm -rf"))
check(rc != 0 and calls == [], "P3 a head that is not a hex sha stops before any call")
rc, out, calls = fake_run(PSCRIPT, {"runs": runs}, dict(penv, PR_NUMBER="7;x"))
check(rc != 0 and calls == [], "P3 a PR number that is not a number stops before any call")

# P4: a fork pull request's pull_request runs carry no PR list; they are
# matched by the run-name like any other, and another fork PR on the same
# sha (one fork branch into two bases) is not.
fork_runs = [
    {"id": 21, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [],
     "head_repository": {"full_name": "fork/r"}, "head_branch": "fix", "display_title": ci_title(A)},
    {"id": 22, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [],
     "head_repository": {"full_name": "fork/r"}, "head_branch": "fix", "display_title": ci_title(B, "release")},
    {"id": 23, "status": "in_progress", "event": "pull_request", "path": ".github/workflows/ci.yml", "pull_requests": [],
     "head_repository": {"full_name": "someone/r"}, "head_branch": "fix"},
    {"id": 24, "status": "in_progress", "event": "pull_request_target", "path": ".github/workflows/code-review.yml", "display_title": cr_title(A)},
]
rc, out, calls = fake_run(PSCRIPT, {"runs": fork_runs}, dict(penv, HEAD_REPO="fork/r", HEAD_REF="fix"))
got = cancelled_ids(calls)
check(rc == 0 and got == [21, 24], f"P4 a fork PR: its own CI run and its code review, not the other PR's, got {got}")

# P5: ci.yml's run-name names the PR number for pull_request and stays plain
# for every other event; pr-closed.yml matches exactly that text.
CI = read("ci.yml")
m = re.search(r'^run-name: "(.*)"$', CI, re.M)
check(m is not None, "P5 ci.yml has a run-name")
if m:
    rn = m.group(1)
    check("github.event_name == 'pull_request' && format('CI: PR #{0} into {1} at {2}', github.event.pull_request.number, "
          "github.event.pull_request.base.ref, github.event.pull_request.head.sha)" in rn,
          "P5 a pull_request run's run-name is CI: PR #<n> into <base> at <head>")
    check("|| format('CI: {0} on {1}', github.event_name, github.ref_name)" in rn, "P5 other events get CI: <event> on <ref>")
check('startswith("CI: PR #" + ($pr | tostring) + " into ")' in PC and 'endswith("/ci.yml")' in PC,
      "P5 pr-closed.yml matches ci.yml runs by that run-name")
check("pull_requests[]" not in PC and "HEAD_REPO" not in PC, "P5 pr-closed.yml no longer matches by the pull_requests list or head repository")

print(f"ci-v181-tests: {PASSES[0]} passed, {len(FAILS)} failed")
sys.exit(1 if FAILS else 0)
