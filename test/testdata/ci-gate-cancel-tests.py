"""ci-gate-cancel-tests.py -- evaluates the real `if:` of ci.yml's ci-gate job
(ci-template v1.53/v1.54, #159; v1.67) under GitHub's status-function semantics.

It reads ci.yml from the parent of its own directory (test/ci_gate_cancel_test.sh
runs it on a copy laid out that way) and takes the job-level `if:` straight from
the file; no copy of the expression lives here.

Semantics: always() is true; cancelled() is true when the run was cancelled;
success() is true when no needed job failed or was cancelled; failure() is true
when one failed. A job `if:` with a status function replaces the implicit
success() check, so the gate's condition alone decides whether it runs.

Cases:
  G1 pull_request, run cancelled        -> gate runs (always()), then fails
  G2 pull_request_target, cancelled     -> gate runs
  G3 push to main, run cancelled        -> gate skipped (!cancelled())
  G4 push, a need failed, not cancelled -> gate runs (and fails closed)
  G5 push, everything green             -> gate runs
  G6 schedule, verdict busy             -> gate skipped
  G7 schedule, verdict proven / empty   -> gate runs
  G8 schedule, busy, cancelled          -> gate skipped
  G9 pull_request, verdict busy         -> gate runs (busy only skips schedule)
  G10 pull_request, need failed         -> gate runs
  G11 merge_group, run cancelled        -> gate runs (always(), v1.64)
  G12 merge_group, need failed          -> gate runs
  v1.67, the repository variable CI_MERGE_QUEUE `true`:
  G13 pull_request(_target), cancelled  -> gate skipped (!cancelled())
  G14 pull_request(_target), not cancelled, need failed -> gate runs
  G15 merge_group, cancelled            -> gate runs (always() either way)

Run: python3 -I test/testdata/ci-gate-cancel-tests.py
"""
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORKFLOW = os.path.join(os.path.dirname(HERE), "ci.yml")

TOKEN = re.compile(r"\s*(&&|\|\||==|!=|!|\(|\)|,|'(?:[^']|'')*'|[A-Za-z_][A-Za-z0-9_.*-]*)")
# The gating jobs whose failure cancels a pull_request or merge_group run
# (the cancel-on-red jobs), and the job that reacts to each.
GATING = ("preflight", "row", "lint", "releasability")
CANCEL_JOBS = {"cancel-on-red": ("preflight", "lint", "releasability"),
               "cancel-on-red-row": ("preflight", "row")}


def job_block(path, job):
    """The lines of one job of ci.yml, from its key to the next job's key."""
    lines = open(path, encoding="utf-8").read().split("\n")
    out, inside = [], False
    for line in lines:
        if re.match(r"^  " + re.escape(job) + r":\s*(#.*)?$", line):
            inside = True
            continue
        if inside and re.match(r"^  [a-z][a-z0-9-]*:\s*(#.*)?$", line):
            break
        if inside:
            out.append(line)
    if not out:
        raise SystemExit(job + ": no job in " + path)
    return out


def job_if(path, job):
    for line in job_block(path, job):
        m = re.match(r"^    if: (.*)$", line)
        if m:
            expr = m.group(1).strip()
            if expr.startswith("${{") and expr.endswith("}}"):
                expr = expr[3:-2]
            return expr.strip()
    raise SystemExit(job + ": no job-level if: in " + path)


def job_needs(path, job):
    for line in job_block(path, job):
        m = re.match(r"^    needs: \[([^\]]*)\]", line)
        if m:
            return [n.strip() for n in m.group(1).split(",") if n.strip()]
    raise SystemExit(job + ": no needs: [...] list in " + path)


def gate_if(path):
    return job_if(path, "ci-gate")


def fail_closed_script(path):
    """The run body of CI Gate's `Fail closed on any non-success` step."""
    block = job_block(path, "ci-gate")
    start = None
    for i, line in enumerate(block):
        if line.strip() == "- name: Fail closed on any non-success":
            start = i
            break
    if start is None:
        raise SystemExit("ci-gate: no `Fail closed on any non-success` step")
    body, inside = [], False
    for line in block[start + 1:]:
        if not inside:
            if line.strip() == "run: |":
                inside = True
            elif line.startswith("      - "):
                break
            continue
        if line.strip() and not line.startswith(" " * 10):
            break
        body.append(line[10:])
    if not body:
        raise SystemExit("ci-gate: the fail-closed step has no run: | body")
    return "\n".join(body)


def gate_exit(script, results):
    """Run the fail-closed step with each need's result substituted, as Actions does."""
    def sub(m):
        if m.group(1) not in results:
            raise SystemExit("ci-gate: the step reads a result the case does not set: " + m.group(1))
        return results[m.group(1)]
    text_ = re.sub(r"\$\{\{\s*needs\.([a-z][a-z0-9-]*)\.result\s*\}\}", sub, script)
    if "${{" in text_:
        raise SystemExit("ci-gate: the fail-closed step reads an expression the test does not model")
    env = dict(PATH=os.environ.get("PATH", "/usr/bin:/bin"), FULL_TIER="true", NIGHTLY="true",
               DRAFT="false", SCHEDULE="false", SCHEDULE_GUARD="run", PROOF="",
               DOCS_ONLY="false", LINT_GATES_SEL="true", SECURE_WORLD_SEL="true", PULL="true")
    p = subprocess.run(["bash", "-c", text_], env=env, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, universal_newlines=True)
    return p.returncode, p.stdout


def tokens(expr):
    out, pos = [], 0
    while pos < len(expr):
        m = TOKEN.match(expr, pos)
        if not m:
            if expr[pos:].strip():
                raise ValueError("cannot read expression: " + expr)
            break
        out.append(m.group(1))
        pos = m.end()
    return out


def truthy(v):
    return v not in (None, False, "", 0)


def text(v):
    if v is None:
        return ""
    if v is True or v is False:
        return "true" if v else "false"
    return str(v).lower()


class Eval:
    def __init__(self, ctx, status):
        self.ctx, self.status = ctx, status

    def __call__(self, expr):
        self.t, self.i = tokens(expr), 0
        v = self.or_()
        if self.i != len(self.t):
            raise ValueError("trailing tokens in: " + expr)
        return v

    def peek(self):
        return self.t[self.i] if self.i < len(self.t) else None

    def take(self):
        self.i += 1
        return self.t[self.i - 1]

    def or_(self):
        v = self.and_()
        while self.peek() == "||":
            self.take()
            r = self.and_()
            v = v if truthy(v) else r
        return v

    def and_(self):
        v = self.unary()
        while self.peek() == "&&":
            self.take()
            r = self.unary()
            v = r if truthy(v) else v
        return v

    def unary(self):
        if self.peek() == "!":
            self.take()
            return not truthy(self.unary())
        v = self.primary()
        if self.peek() in ("==", "!="):
            op, r = self.take(), self.primary()
            same = text(v) == text(r)
            return same if op == "==" else not same
        return v

    def primary(self):
        t = self.take()
        if t == "(":
            v = self.or_()
            self.take()
            return v
        if t.startswith("'"):
            return t[1:-1].replace("''", "'")
        if t in ("true", "false"):
            return t == "true"
        if t == "null":
            return None
        if self.peek() == "(":
            self.take()
            args = []
            while self.peek() != ")":
                args.append(self.or_())
                if self.peek() == ",":
                    self.take()
            self.take()
            return self.call(t, args)
        return self.ctx(t)

    def call(self, name, args):
        if name in self.status:
            return self.status[name]
        if name == "startsWith":
            return text(args[0]).startswith(text(args[1]))
        raise ValueError("unknown function " + name)


def runs(expr, event, verdict="proven", cancelled=False, need_failed=False, queue=False,
         failed=(), server="https://github.com"):
    flat = {
        "github.event_name": event,
        "github.server_url": server,
        "needs.preflight.outputs.verdict": verdict,
        "vars.CI_MERGE_QUEUE": "true" if queue else "",
    }
    for job in GATING:
        flat["needs." + job + ".result"] = "failure" if job in failed else "success"
    red = need_failed or bool(failed)
    status = {
        "always": True,
        "cancelled": cancelled,
        "failure": red and not cancelled,
        "success": not cancelled and not red,
    }
    return truthy(Eval(lambda n: flat.get(n), status)(expr))


def main():
    expr = gate_if(WORKFLOW)
    cases = [
        ("G1 pull_request cancelled runs the gate", dict(event="pull_request", cancelled=True), True),
        ("G2 pull_request_target cancelled runs the gate", dict(event="pull_request_target", cancelled=True), True),
        ("G3 push cancelled skips the gate", dict(event="push", cancelled=True), False),
        ("G4 push with a failed need runs the gate", dict(event="push", need_failed=True), True),
        ("G5 push all green runs the gate", dict(event="push"), True),
        ("G6 schedule busy skips the gate", dict(event="schedule", verdict="busy"), False),
        ("G7a schedule proven runs the gate", dict(event="schedule", verdict="proven"), True),
        ("G7b schedule empty verdict runs the gate", dict(event="schedule", verdict=""), True),
        ("G8 schedule busy cancelled skips the gate", dict(event="schedule", verdict="busy", cancelled=True), False),
        ("G9 pull_request busy verdict still runs the gate", dict(event="pull_request", verdict="busy"), True),
        ("G10 pull_request with a failed need runs the gate", dict(event="pull_request", need_failed=True), True),
        # v1.64 (#347): a merge-queue run joins the always() branch, so a
        # cancelled queue run still reports a failing CI Gate.
        ("G11 merge_group cancelled runs the gate", dict(event="merge_group", cancelled=True), True),
        ("G12 merge_group with a failed need runs the gate", dict(event="merge_group", need_failed=True), True),
        # v1.67: with CI_MERGE_QUEUE a cancelled PR run posts no gate; the
        # merge_group run, which guards main, keeps always().
        ("G13a queue: pull_request cancelled skips the gate", dict(event="pull_request", cancelled=True, queue=True), False),
        ("G13b queue: pull_request_target cancelled skips the gate", dict(event="pull_request_target", cancelled=True, queue=True), False),
        ("G14a queue: pull_request with a failed need runs the gate", dict(event="pull_request", need_failed=True, queue=True), True),
        ("G14b queue: pull_request_target with a failed need runs the gate", dict(event="pull_request_target", need_failed=True, queue=True), True),
        ("G15 queue: merge_group cancelled runs the gate", dict(event="merge_group", cancelled=True, queue=True), True),
        # #178: a red gating job cancels the run; the gate still runs, on
        # every event, a queued repository's pull request included.
        ("G16 queue: pull_request cancelled by a red lint runs the gate", dict(event="pull_request", cancelled=True, queue=True, failed=("lint",)), True),
        ("G17 queue: pull_request cancelled by a red row runs the gate", dict(event="pull_request", cancelled=True, queue=True, failed=("row",)), True),
        ("G18 queue: pull_request cancelled by a red releasability runs the gate", dict(event="pull_request", cancelled=True, queue=True, failed=("releasability",)), True),
        ("G19 queue: pull_request cancelled by a red preflight runs the gate", dict(event="pull_request", cancelled=True, queue=True, failed=("preflight",)), True),
        ("G20 pull_request cancelled by a red lint runs the gate", dict(event="pull_request", cancelled=True, failed=("lint",)), True),
        ("G21 merge_group cancelled by a red lint runs the gate", dict(event="merge_group", cancelled=True, failed=("lint",)), True),
    ]
    bad = 0
    for name, kw, want in cases:
        got = runs(expr, **kw)
        ok = got == want
        bad += not ok
        print(("ok   " if ok else "FAIL ") + name + ("" if ok else f" (want {want}, got {got})"))
    # Mutation self-checks: without the always() branch the cancelled cases
    # must fail (M1), and without its merge_group term the queue case must
    # fail (M2), so G1, G2 and G11 are proven to bite. The mutants are built
    # in memory from the real expression; nothing is written.
    branch = "(github.event_name == 'merge_group' || (startsWith(github.event_name, 'pull_request') && vars.CI_MERGE_QUEUE != 'true')) && always() ||"
    if branch not in expr:
        print("FAIL M1 the pull_request/merge_group always() branch is not in the gate if:")
        return 1
    # A case with a red gating job also runs on the red-job term (M4).
    bites = [c for c in cases if c[1].get("cancelled") and c[2] and not c[1].get("failed")]
    mutant = expr.replace(branch, "")
    for name, kw, want in bites:
        if runs(mutant, **kw) == want:
            bad += 1
            print("FAIL M1 mutant without the always() branch still passes: " + name)
        else:
            print("ok   M1 mutant without the always() branch fails: " + name)
    queue = "github.event_name == 'merge_group' || "
    mutant = expr.replace(queue, "", 1)
    for name, kw, want in bites:
        if kw["event"] != "merge_group":
            continue
        if runs(mutant, **kw) == want:
            bad += 1
            print("FAIL M2 mutant without the merge_group term still passes: " + name)
        else:
            print("ok   M2 mutant without the merge_group term fails: " + name)
    # M3 (v1.67): without the CI_MERGE_QUEUE term a queued repository's
    # cancelled PR run would post a gate again, so G13 is proven to bite.
    qterm = " && vars.CI_MERGE_QUEUE != 'true'"
    mutant = expr.replace(qterm, "", 1)
    for name, kw, want in cases:
        if not (kw.get("queue") and kw.get("cancelled") and kw["event"] != "merge_group") or kw.get("failed"):
            continue
        if runs(mutant, **kw) == want:
            bad += 1
            print("FAIL M3 mutant without the CI_MERGE_QUEUE term still passes: " + name)
        else:
            print("ok   M3 mutant without the CI_MERGE_QUEUE term fails: " + name)
    # M4 (#178): without the red-gating-job term a queued repository's PR run
    # cancelled by a red gate would post no gate, so G16-G19 are proven to bite.
    red = "(" + " || ".join("needs.%s.result == 'failure'" % j for j in GATING) + ") && always() || "
    if red not in expr:
        print("FAIL M4 the red-gating-job always() term is not in the gate if:")
        return 1
    mutant = expr.replace(red, "", 1)
    for name, kw, want in cases:
        if not (kw.get("queue") and kw.get("failed") and kw["event"] != "merge_group"):
            continue
        if runs(mutant, **kw) == want:
            bad += 1
            print("FAIL M4 mutant without the red-gating-job term still passes: " + name)
        else:
            print("ok   M4 mutant without the red-gating-job term fails: " + name)

    # F (#178): the cancel-on-red jobs. A red gating job cancels a
    # pull_request or merge_group run on github.com; a push, a schedule or a
    # dispatch run, a green run and a Gitea run are never cancelled.
    gate_needs = job_needs(WORKFLOW, "ci-gate")
    for job, watched in CANCEL_JOBS.items():
        cexpr = job_if(WORKFLOW, job)
        needs = job_needs(WORKFLOW, job)
        ok = tuple(needs) == watched
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"F0 {job} needs exactly {', '.join(watched)}" + ("" if ok else f" (got {needs})"))
        ok = job not in gate_needs and all(j in gate_needs for j in watched)
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"F0 {job} is outside CI Gate's needs and the gate needs every job it watches")
        block = "\n".join(job_block(WORKFLOW, job))
        perms = re.search(r"\n    permissions:\n((?:      [^\n]*\n)+)", block + "\n")
        ok = perms is not None and perms.group(1).strip() == "actions: write" and "uses:" not in block
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"F0 {job} holds actions: write alone and checks nothing out")
        ok = "/actions/runs/${{ github.run_id }}/cancel" in block
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"F0 {job} cancels its own run and no other")
        red_job = watched[-1]
        fcases = [
            ("F1 pull_request with a red %s cancels" % red_job, dict(event="pull_request", failed=(red_job,)), True),
            # #460: a queue run is never cancelled; its jobs finish and
            # the run reports the red job as failure.
            ("F2 merge_group with a red %s never cancels" % red_job, dict(event="merge_group", failed=(red_job,)), False),
            ("F3 push with a red %s never cancels" % red_job, dict(event="push", failed=(red_job,)), False),
            ("F4 schedule with a red %s never cancels" % red_job, dict(event="schedule", verdict="run", failed=(red_job,)), False),
            ("F5 workflow_dispatch with a red %s never cancels" % red_job, dict(event="workflow_dispatch", failed=(red_job,)), False),
            ("F6 a green pull_request never cancels", dict(event="pull_request"), False),
            ("F7 a Gitea pull_request with a red %s never cancels" % red_job, dict(event="pull_request", failed=(red_job,), server="https://forge.invalid"), False),
            ("F8 pull_request_target with a red %s never cancels" % red_job, dict(event="pull_request_target", failed=(red_job,)), False),
            ("F9 pull_request with a red preflight cancels", dict(event="pull_request", failed=("preflight",)), True),
        ]
        if "lint" in watched:
            fcases += [
                ("F11 pull_request with a red lint cancels", dict(event="pull_request", failed=("lint",)), True),
                ("F12 push with a red lint never cancels", dict(event="push", failed=("lint",)), False),
            ]
        # F13 (#460): the job's if: names no merge_group, and the condition
        # before #460, which also cancelled a queue run, fails F2.
        ok = "merge_group" not in cexpr
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"F13 {job}'s if: names no merge_group" + ("" if ok else f" (got {cexpr})"))
        old = ("failure() && github.server_url == 'https://github.com' && "
               "(github.event_name == 'pull_request' || github.event_name == 'merge_group')")
        ok = runs(old, event="merge_group", failed=(red_job,)) is True
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"M5 {job}: the pre-#460 condition cancels a merge group (F2 catches it)")
        for name, kw, want in fcases:
            got = runs(cexpr, **kw)
            ok = got == want
            bad += not ok
            print(("ok   " if ok else "FAIL ") + f"{job}: {name}" + ("" if ok else f" (want {want}, got {got})"))
        # The gate's if: runs on always() for every job this one watches.
        for j in watched:
            ok = runs(expr, event="pull_request", cancelled=True, queue=True, failed=(j,))
            bad += not ok
            print(("ok   " if ok else "FAIL ") + f"F10 {job}: a run cancelled on a red {j} runs the gate")

    # C (#178): a cancelled job never makes CI Gate pass. The real
    # fail-closed step runs with every need green (it passes), then with
    # each need in turn cancelled (it must fail and name that job).
    script = fail_closed_script(WORKFLOW)
    green = {j: "success" for j in gate_needs}
    rc, out = gate_exit(script, green)
    ok = rc == 0
    bad += not ok
    print(("ok   " if ok else "FAIL ") + "C0 every need green passes the gate" + ("" if ok else f" (rc {rc}: {out.strip()[-300:]})"))
    for j in gate_needs:
        rc, out = gate_exit(script, dict(green, **{j: "cancelled"}))
        ok = rc != 0 and ("FAIL " + j + " (cancelled)") in out
        bad += not ok
        print(("ok   " if ok else "FAIL ") + f"C1 a cancelled {j} fails the gate" + ("" if ok else f" (rc {rc})"))
    rc, out = gate_exit(script, dict(green, lint="failure", **{j: "cancelled" for j in gate_needs if j not in ("preflight", "lint")}))
    ok = rc != 0 and "FAIL lint (failure)" in out
    bad += not ok
    print(("ok   " if ok else "FAIL ") + "C2 a red lint with the rest cancelled fails the gate")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
