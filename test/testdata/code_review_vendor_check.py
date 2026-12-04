#!/usr/bin/env python3
"""Check the VENDOR_TREES CUSTOMIZE block of code-review.yml (#271).

Usage:
  code_review_vendor_check.py check WORKFLOW REPO_ROOT
  code_review_vendor_check.py budget WORKFLOW
  code_review_vendor_check.py extract WORKFLOW fetch|prompt|lib|api|more OUT
  code_review_vendor_check.py worst ARGS-FILE

check: every tree has a github.com/nxp-imx https URL, a 40-hex pin, and the
pin equals the value of the file:key it cites in REPO_ROOT. The check step
holds the block; the fetch step after it fetches the pin that file:key holds
in the PR head's checkout, after checking it is 40 hex; it passes no secret and no token, is
continue-on-error and never dies, and the Codex review step's condition does
not depend on it. Prints one line per failure and exits 1 on any; exits 0
and prints the trees when all hold.

extract: writes the fetch step's run script, the prompt's vendor-context
block, lib.sh's budget (JOB_BUDGET through lock_wait), lib.sh's api() or the
continuation pass's time lines (more=), dedented, to OUT, for the test to run.

worst: the longest one curl call can take, from its arguments (one a line):
"unbounded" when nothing bounds it.
"""
import ast
import os
import re
import sys

BEGIN = "# CUSTOMIZE vendor trees (per repository; keep everything below this block verbatim)."
END = "# End of CUSTOMIZE vendor trees."
PROMPT_BEGIN = "# Vendor context (#271)."
PROMPT_END = "# End of vendor context."
CHECK_STEP = "- name: Check the vendor trees"
FETCH_STEP = "- name: Fetch the pinned vendor sources"
DEPS_STEP = "- name: Fetch the first-party modules the change requires"
REVIEW_STEP = "- name: Review the head with codex as uid 1000"
PREP_STEP = "- name: Prepare the review as uid 1000"
GUARD_IF = ("if: steps.guard.outputs.requested == 'true' && steps.guard.outputs.skip == '' "
            "&& steps.guard.outputs.nocode != 'true'")
ALLOWED_URL = re.compile(r"^https://github\.com/nxp-imx/[A-Za-z0-9._-]+$")
PIN = re.compile(r"^[0-9a-f]{40}$")
# Anything that could hand a vendor step a credential.
FORBIDDEN = [
    "secrets.", "github.token", "${{", "GH_TOKEN", "GITHUB_TOKEN", "TOKEN_FILE",
    "$HDR", "Authorization", "extraheader", "http.extraHeader", "credential.helper=!",
    "CODEX_", "auth.json", "submodule update", "lfs pull", "lfs fetch",
]


def step_text(lines, start):
    """The lines of the step starting at index start, up to the next step."""
    indent = len(lines[start]) - len(lines[start].lstrip())
    out = [lines[start]]
    for line in lines[start + 1:]:
        stripped = line.lstrip()
        ind = len(line) - len(stripped)
        if stripped and ind <= indent and (stripped.startswith("- ") or ind < indent):
            break
        out.append(line)
    return out


def run_script(step):
    """The step's `run: |` body, dedented."""
    for i, line in enumerate(step):
        if line.strip() == "run: |":
            body = step[i + 1:]
            ind = min(len(l) - len(l.lstrip()) for l in body if l.strip())
            return "\n".join(l[ind:] for l in body) + "\n"
    return None


def code(step):
    return "\n".join(l for l in step if not l.lstrip().startswith("#"))


def pin_value(root, src):
    if ":" not in src:
        return None, f"pin source '{src}' is not file:key"
    path, key = src.split(":", 1)
    full = os.path.normpath(os.path.join(root, path))
    if not full.startswith(os.path.normpath(root) + os.sep) or not os.path.isfile(full):
        return None, f"pin file '{path}' does not exist in the repository"
    found = []
    with open(full, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            if k.strip() == key:
                found.append(v.strip())
    if len(found) != 1:
        return None, f"pin key '{key}' appears {len(found)} times in {path}, not once"
    return found[0], None


def steps(lines):
    idx = {n: [i for i, l in enumerate(lines) if l.strip() == n]
           for n in (DEPS_STEP, CHECK_STEP, PREP_STEP, FETCH_STEP, REVIEW_STEP)}
    errs = [f"step '{n}' appears {len(h)} times, not once" for n, h in idx.items() if len(h) != 1]
    return {n: h[0] for n, h in idx.items() if len(h) == 1}, errs


def lib_text(lines):
    """lib.sh's budget block, JOB_BUDGET through lock_wait, dedented."""
    b = [i for i, l in enumerate(lines) if re.fullmatch(r"JOB_BUDGET=\$\(\( \d+ \* 60 \)\)", l.strip())]
    e = [i for i, l in enumerate(lines) if l.strip() == "lock_wait() {"]
    if len(b) != 1 or len(e) != 1 or b[0] > e[0]:
        return None, "lib.sh has no single JOB_BUDGET line before lock_wait"
    ind = len(lines[e[0]]) - len(lines[e[0]].lstrip())
    end = next((j for j in range(e[0] + 1, len(lines))
                if lines[j].strip() == "}" and len(lines[j]) - len(lines[j].lstrip()) == ind), None)
    if end is None:
        return None, "lock_wait has no end"
    return "\n".join(l[ind:] for l in lines[b[0]:end + 1]) + "\n", ""


def shell_func(lines, head, after=0):
    """The first shell function whose line starts with HEAD past line AFTER,
    dedented, or None."""
    b = next((i for i in range(after, len(lines)) if lines[i].lstrip().startswith(head)), None)
    if b is None:
        return None
    ind = len(lines[b]) - len(lines[b].lstrip())
    end = next((j for j in range(b + 1, len(lines))
                if lines[j].strip() == "}" and len(lines[j]) - len(lines[j].lstrip()) == ind), None)
    if end is None:
        return None
    return "\n".join(l[ind:] for l in lines[b:end + 1]) + "\n"


def lib_api(lines):
    """lib.sh's api(): the first in the codex job's lib.sh."""
    b = next((i for i, l in enumerate(lines) if l.strip() == "cat > \"$WORK/lib.sh\" <<'LIB'"), None)
    if b is None:
        return None
    return shell_func(lines, "api() { # method path [json-file]", b)


def arith(expr, names):
    """The value of a shell $(( )) expression of whole numbers and NAMES:
    + - * << and parentheses only."""
    tree = ast.parse(expr.strip(), mode="eval")

    def val(n):
        if isinstance(n, ast.Expression):
            return val(n.body)
        if isinstance(n, ast.Constant) and isinstance(n.value, int):
            return n.value
        if isinstance(n, ast.Name):
            if n.id not in names:
                raise ValueError(f"'{n.id}' is not set before it is used")
            return names[n.id]
        if isinstance(n, ast.BinOp):
            ops = {ast.Add: lambda a, b: a + b, ast.Sub: lambda a, b: a - b,
                   ast.Mult: lambda a, b: a * b, ast.LShift: lambda a, b: a << b}
            if type(n.op) in ops:
                return ops[type(n.op)](val(n.left), val(n.right))
        raise ValueError(f"'{expr.strip()}' is not a sum of whole numbers and names")
    return val(tree)


def lib_names(text):
    """Each NAME=N or NAME=$(( expr )) of lib.sh's budget block, in order.
    Returns the values and the expression text of each name; a name set
    twice is an error."""
    names, exprs, errs = {}, {}, []
    for name, num, expr in re.findall(r"^\s*([A-Z][A-Z_]*)=(?:(\d+)|\$\(\( (.*?) \)\))$", text, re.M):
        if name in exprs:
            errs.append(f"lib.sh sets {name} twice")
            continue
        try:
            names[name] = int(num) if num else arith(expr, names)
        except (ValueError, SyntaxError) as err:
            errs.append(f"lib.sh's {name}: {err}")
            continue
        exprs[name] = num or expr
    return names, exprs, errs


def curl_worst(args):
    """The longest a curl call with ARGS can take, in seconds, or None when
    nothing bounds it. --max-time bounds each try. A retry starts only before
    --retry-max-time has passed since the first try, after a backoff of at
    most --retry-delay or 2^(retries-1) s (curl doubles from 1 s, up to 600);
    a Retry-After that would pass --retry-max-time is refused. Without
    --retry-max-time a server's Retry-After sets the wait: no bound."""
    opts = {}
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("--max-time", "-m", "--retry", "--retry-max-time", "--retry-delay") and i + 1 < len(args):
            opts["--max-time" if a == "-m" else a] = args[i + 1]
            i += 2
            continue
        i += 1
    try:
        vals = {k: int(v) for k, v in opts.items()}
    except ValueError:
        return None
    m = vals.get("--max-time")
    if not m:
        return None
    n = vals.get("--retry", 0)
    if n == 0:
        return m
    r = vals.get("--retry-max-time")
    if not r:
        return None
    delay = vals["--retry-delay"] if "--retry-delay" in vals else min(1 << (n - 1), 600)
    return r + delay + m


def budget(text, review):
    """GitHub's JOB_BUDGET and the value of every lock_wait reservation.

    lib.sh sets JOB_BUDGET=$(( M * 60 )) and takes S seconds off it on GitHub;
    each `lock_wait $(( a + b ... ))` is summed with the names lib.sh's budget
    block sets (lib_names) and limit as the largest codex pass in the review
    step. A
    reservation must stay below the budget, or lock_wait always dies.
    """
    errs = []
    base = re.findall(r"^\s*JOB_BUDGET=\$\(\( (\d+) \* 60 \)\)$", text, re.M)
    cut = re.findall(r'^\s*\[ "\$\{FORGE:-\}" != github \] \|\| JOB_BUDGET=\$\(\( JOB_BUDGET - (\d+) \)\)$',
                     text, re.M)
    if len(base) != 1 or len(cut) != 1:
        return 0, [], ["lib.sh does not set JOB_BUDGET once and take the gate steps off it on GitHub once"]
    gh = int(base[0]) * 60 - int(cut[0])
    lib, err = lib_text(text.split("\n"))
    if lib is None:
        return gh, [], [err]
    names, _, errs = lib_names(lib)
    names.pop("JOB_BUDGET", None)
    limits = re.findall(r"^\s*limit=(\d+)$", "\n".join(review), re.M)
    if limits:
        names["limit"] = max(int(v) for v in limits)
    sums = []
    for expr in re.findall(r"lock_wait \$\(\( ([^()]*?) \)\)", text):
        total = 0
        for term in expr.split("+"):
            term = term.strip()
            if term.isdigit():
                total += int(term)
            elif term in names:
                total += names[term]
            else:
                errs.append(f"lock_wait reservation '{expr}': cannot value '{term}'")
                break
        else:
            sums.append((expr, total))
            if total >= gh:
                errs.append(f"lock_wait reservation '{expr}' is {total} s, not below GitHub's"
                            f" JOB_BUDGET of {gh} s: the lock wait always dies")
    if not sums:
        errs.append("no lock_wait reservation found")
    return gh, sums, errs


def time_parts(lines, review):
    """The vendor step's margin and every request before the review's lock
    (Codex round 3 on #373): named parts, each request's worst case its curl
    flags', and the continuation pass's own slack."""
    errs = []
    lib, err = lib_text(lines)
    if lib is None:
        return [err]
    names, exprs, nerrs = lib_names(lib)
    errs.extend(nerrs)
    m = re.findall(r"^\s*VENDOR_MARGIN=\$\(\( (.*?) \)\)$", lib, re.M)
    parts = m[0].split(" + ") if len(m) == 1 else []
    if not parts or not all(re.fullmatch(r"[A-Z][A-Z_]*", p) for p in parts):
        errs.append("lib.sh's VENDOR_MARGIN is not one sum of named parts (no bare seconds)")
    for need in ("VENDOR_STOP_S", "VENDOR_CHECK_S", "REVIEW_REST_S", "LOCK_SLACK_S"):
        if need not in parts:
            errs.append(f"lib.sh's VENDOR_MARGIN lacks {need}")
    # The preparation runs before the fetch (Codex round 5 on #373): the
    # margin holds nothing of it, so the fetch takes none of its time.
    for bad in ("API_GET_S", "REVIEW_PREP_S"):
        if bad in parts:
            errs.append(f"lib.sh's VENDOR_MARGIN holds {bad}: the preparation runs before the fetch")
    stop = exprs.get("VENDOR_STOP_S", "")
    for need in ("VENDOR_DU_S", "VENDOR_KILL_S", "2 * VENDOR_RM_S"):
        if need not in stop:
            errs.append(f"lib.sh's VENDOR_STOP_S does not count {need}")
    # The step keeps 60 s of its timeout-minutes for its stop work.
    if names.get("VENDOR_STOP_S", 61) > 60:
        errs.append("lib.sh's VENDOR_STOP_S is over the 60 s the fetch step keeps for it")
    if names.get("LOCK_SLACK_S", 0) < 1:
        errs.append("lib.sh's LOCK_SLACK_S leaves lock_wait no second")
    want = curl_worst(["--max-time", str(names.get("API_TRY_S", "")),
                       "--retry", str(names.get("API_RETRIES", "")),
                       "--retry-max-time", str(names.get("API_RETRY_S", ""))])
    if want is None or names.get("API_GET_S", -1) < want:
        errs.append(f"lib.sh's API_GET_S is below the worst case of a GET's curl flags ({want})")
    # Every curl of api() and pr_diff takes its flags from those names.
    for fn, head in (("api()", None), ("pr_diff", "pr_diff() {")):
        body = lib_api(lines) if head is None else shell_func(lines, head)
        if not body:
            errs.append(f"lib.sh has no {fn}")
            continue
        if '--max-time "$API_TRY_S"' not in body or \
                '--retry "$API_RETRIES" --retry-all-errors --retry-max-time "$API_RETRY_S"' not in body:
            errs.append(f"lib.sh's {fn} curl is not bounded by API_TRY_S, API_RETRIES and API_RETRY_S")
    # The continuation pass reads the clock after its prompt is written and
    # keeps LOCK_SLACK_S for codex_pass's lock_wait.
    rv = "\n".join(review)
    more = 'more=$(( $(cat "$WORK/job-start") + JOB_BUDGET - $(date +%s) - 30 - FINAL_S - LOCK_SLACK_S ))'
    if rv.count(more) != 1 or rv.find('} > "$WORK/prompt2.md"') > rv.find(more):
        errs.append("the continuation pass does not read the time left last and keep LOCK_SLACK_S")
    return errs


POST_STEP = "- name: Post the verdict"
CONFIRM_STEP = "- name: Confirm a codex verdict stands on this head"
ARM_STEP = "- name: Re-arm auto-merge on the approved head"
REPORT_STEP = "- name: Report a pipeline error on the pull request"
CLEAN_STEPS = ("- name: Shred codex's per-job login",
               "- name: Remove the credential header and the review files",
               "- name: Remove the API steps' directory")
# The gate steps after the review, on GitHub: lib.sh takes their
# timeout-minutes off JOB_BUDGET.
GATE_STEPS = ("- name: Require a Codex approval of the head, or a no-review change",
              "- name: Re-run a newer twin's failed gate on this head")
PAGE_CAP = '[ ! -e "$WORK/need" ] || API_PAGES=$FINAL_PAGES'
WRITES = r"\bapi (?:POST|PUT|PATCH|DELETE) "


def one_step(lines, name):
    hits = [i for i, l in enumerate(lines) if l.strip() == name]
    return step_text(lines, hits[0]) if len(hits) == 1 else None


def job_steps(lines):
    """The review job's steps as the runner runs them: its set-up, each step
    of the job, a post step for each `uses:` step and its completion."""
    try:
        first = lines.index("  review:")
    except ValueError:
        return 0
    end = next((i for i in range(first + 1, len(lines)) if re.fullmatch(r"  [a-z][a-z0-9_-]*:", lines[i])),
               len(lines))
    job = lines[first:end]
    steps = sum(1 for l in job if re.match(r"      - (name|uses|run|id|if):", l))
    uses = sum(1 for l in job if re.match(r"      (- |  )uses: ", l))
    return steps + uses + 2


def finalization(lines, at, text):
    """The work after codex, at the bound of each call it makes (Codex rounds
    10 to 15 on #373): every call of the posting, confirm, re-arm and error
    report steps is counted here, and lib.sh's POST_S, CONFIRM_S, ARM_S and
    REPORT_S must hold them; FINAL_S sums those with the three cleanup steps'
    timeout-minutes, and every list read in them keeps to FINAL_PAGES."""
    errs = []
    lib, err = lib_text(lines)
    if lib is None:
        return [err]
    names, exprs, _ = lib_names(lib)
    need = ("API_GET_S", "API_TRY_S", "FINAL_PAGES", "FINAL_STEP_S", "FINAL_LOCAL_S", "ARM_CALLS",
            "POST_S", "CONFIRM_S", "ARM_S", "REPORT_S", "FINAL_S", "FINAL_GROWTH", "API_PAGE_SIZE")
    miss = [n for n in need if n not in names]
    if miss:
        return [f"lib.sh does not set {', '.join(miss)} (the finalization's time)"]
    get, tri, pages, own = names["API_GET_S"], names["API_TRY_S"], names["FINAL_PAGES"], names["FINAL_STEP_S"]
    if exprs["FINAL_S"].replace(" ", "") != "POST_S+CONFIRM_S+ARM_S+REPORT_S+3*FINAL_LOCAL_S+STEP_GAPS_S":
        errs.append("lib.sh's FINAL_S is not POST_S + CONFIRM_S + ARM_S + REPORT_S + 3 * FINAL_LOCAL_S"
                    " + STEP_GAPS_S")
    # Every step boundary from the job's start to its end has its second.
    steps_n = job_steps(lines)
    if any(n not in names for n in ("STEP_GAP_S", "JOB_STEPS", "STEP_GAPS_S")):
        errs.append("lib.sh does not set STEP_GAP_S, JOB_STEPS and STEP_GAPS_S (the steps' boundaries)")
    elif (names["STEP_GAP_S"] < 1 or names["JOB_STEPS"] < steps_n
          or exprs["STEP_GAPS_S"].replace(" ", "") != "(JOB_STEPS+1)*STEP_GAP_S"):
        errs.append(f"lib.sh's JOB_STEPS is {names['JOB_STEPS']} and STEP_GAP_S {names['STEP_GAP_S']} s;"
                    f" the review job runs {steps_n} steps, each boundary at 1 s or more")
    if pages < 2:
        errs.append("lib.sh's FINAL_PAGES leaves no page for a list and its empty last page")
    # api_all stops past API_PAGES pages, when a step sets it.
    allf = shell_func(lines, "api_all() {")
    if not allf or not re.search(r'if \[ -n "\$\{API_PAGES:-\}" \] && \[ "\$page" -gt "\$API_PAGES" \]; then\n'
                                 r'\s*die ', allf) or "$API_PAGE_SIZE" not in allf:
        errs.append("lib.sh's api_all does not die past API_PAGES pages of API_PAGE_SIZE")
    bodies = {}
    for name in (POST_STEP, CONFIRM_STEP, ARM_STEP, REPORT_STEP) + CLEAN_STEPS:
        st = one_step(lines, name)
        if st is None:
            errs.append(f"step '{name}' does not appear once")
            return errs
        bodies[name] = st
    # The posting step on a codex review: from the live PR's read on (the
    # no-code branch before it runs only when codex did not).
    post = code(bodies[POST_STEP])
    cut = post.find('pr=$(api GET "/pulls/$PR_NUM")')
    if cut < 0:
        errs.append("the posting step does not read the live PR")
        cut = 0
    after = post[cut:]
    relabels = re.findall(r"^\s*relabel (.*)$", after, re.M)
    if any(not r.startswith('"" ') for r in relabels):
        errs.append("the posting step's relabel adds a label: its calls are not counted (POST_S)")
    gets = len(re.findall(r"\bapi GET ", after)) + len(re.findall(r"^\s*owner_hold$", after, re.M))
    lists = len(re.findall(r"\bmy_verdicts\b|\bapi_all\b", after))
    writes = len(re.findall(WRITES, after))
    want = ((gets + 2 * len(relabels)) * get + (lists + len(relabels)) * pages * get
            + (writes + len(relabels)) * tri + own)
    if names["POST_S"] < want:
        errs.append(f"lib.sh's POST_S is {names['POST_S']} s; the posting step's calls take up to {want} s")
    conf = code(bodies[CONFIRM_STEP])
    gets = len(re.findall(r"\bapi GET ", conf)) + len(re.findall(r"^\s*owner_hold$", conf, re.M))
    lists = len(re.findall(r"\bmy_verdicts\b|\bapi_all\b", conf))
    want = gets * get + lists * pages * get + len(re.findall(WRITES, conf)) * tri + own
    if names["CONFIRM_S"] < want:
        errs.append(f"lib.sh's CONFIRM_S is {names['CONFIRM_S']} s; the confirm step's calls take up to {want} s")
    arm = code(bodies[ARM_STEP])
    calls = len(re.findall(r"\$\(gh_call ", arm))
    gh = shell_func(bodies[ARM_STEP], "gh_call() {") or ""
    if '--max-time "$API_TRY_S"' not in gh or "--retry" in gh or gh.count("curl ") != 1:
        errs.append("the re-arm step's gh_call is not one curl bounded by API_TRY_S without retries")
    if calls > names["ARM_CALLS"] or names["ARM_S"] < calls * tri + own:
        errs.append(f"the re-arm step makes {calls} calls; lib.sh's ARM_CALLS and ARM_S do not hold them")
    rep = code(bodies[REPORT_STEP])
    if "comments=$(api_all \"/issues/$PR_NUM/comments?\") || comments='[]'" not in rep:
        errs.append("the error report does not post a new comment when its comment list passes its pages")
    if names["REPORT_S"] < pages * get + tri + own or len(re.findall(r"\bapi_all\b", rep)) != 1:
        errs.append("lib.sh's REPORT_S does not hold the error report's list and its one write")
    for name, body in ((POST_STEP, post), (CONFIRM_STEP, conf), (REPORT_STEP, rep)):
        cap = body.find(PAGE_CAP)
        first = min([i for i in (body.find("my_verdicts"), body.find("api_all"), body.find("relabel"))
                     if i >= 0] or [len(body)])
        if cap < 0 or cap > first:
            errs.append(f"step '{name[8:]}' reads a list before it keeps to FINAL_PAGES ({PAGE_CAP})")
    for name in CLEAN_STEPS:
        mins = [l.strip()[len("timeout-minutes:"):].strip() for l in bodies[name]
                if l.strip().startswith("timeout-minutes:")]
        if len(mins) != 1 or not mins[0].isdigit() or int(mins[0]) * 60 != names["FINAL_LOCAL_S"]:
            errs.append(f"step '{name[8:]}' has no timeout-minutes of FINAL_LOCAL_S")
    # The job's timeout-minutes, lib.sh's JOB_BUDGET and the login's life
    # are one number.
    job = [l.strip()[len("timeout-minutes:"):].strip() for l in lines[:at[REVIEW_STEP]]
           if re.fullmatch(r"    timeout-minutes: \d+", l)]
    base = re.findall(r"^\s*JOB_BUDGET=\$\(\( (\d+) \* 60 \)\)$", text, re.M)
    life = re.findall(r"need=\$\(\( \$\(date \+%s\) \+ (\d+) \* 60 \)\)", text)
    if not job or len(base) != 1 or len(life) != 1 or not job[-1] == base[0] == life[0]:
        errs.append("the review job's timeout-minutes, lib.sh's JOB_BUDGET and the login's life differ")
    # A PR whose reviews the finalization could not read is refused before
    # codex runs, on the count the guard leaves.
    pbody = "\n".join(step_text(lines, at[PREP_STEP]))
    refuse = ('[ "$reviews" -le $(( (FINAL_PAGES - 1) * API_PAGE_SIZE - FINAL_GROWTH )) ] ||')
    if refuse not in pbody or "[[ $reviews =~ ^[0-9]+$ ]] || die " not in pbody or \
            pbody.find(refuse) > pbody.find("need=$(( 1500 + 30 + FINAL_S ))"):
        errs.append("the preparation does not refuse, before codex, a PR whose reviews pass FINAL_PAGES")
    if text.count('jq length <<<"$all" > "$WORK/reviews-n"') != 1:
        errs.append("the guard does not leave the PR's review count")
    return errs


def check(wf, root):
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    at, errs = steps(lines)
    if errs:
        print("\n".join(errs))
        return 1
    if not at[DEPS_STEP] < at[CHECK_STEP] < at[PREP_STEP] < at[FETCH_STEP] < at[REVIEW_STEP]:
        errs.append("the vendor steps are not: module fetch, check, the review's preparation, fetch,"
                    " Codex review")
    chk = step_text(lines, at[CHECK_STEP])
    fetch = step_text(lines, at[FETCH_STEP])
    review = step_text(lines, at[REVIEW_STEP])
    prepst = step_text(lines, at[PREP_STEP])
    if not any(l.strip() == GUARD_IF for l in prepst) or \
            any(l.strip() == "continue-on-error: true" for l in prepst):
        errs.append("the review's preparation step does not run on the review's own condition,"
                    " or is continue-on-error")
    for name, st in (("check", chk), ("fetch", fetch)):
        body = code(st)
        for f in FORBIDDEN:
            if f in body:
                errs.append(f"the vendor {name} step contains '{f}'")
        if re.search(r"^\s*env:", "\n".join(st), re.M):
            errs.append(f"the vendor {name} step has an env: block (it needs none)")
        if not any(l.strip() == GUARD_IF for l in st):
            errs.append(f"the vendor {name} step does not run on the review's own condition")
    fbody = code(fetch)
    if not any(l.strip() == "continue-on-error: true" for l in fetch):
        errs.append("the vendor fetch step is not continue-on-error: a failed fetch would stop the review")
    if any(l.strip() == "continue-on-error: true" for l in chk):
        errs.append("the vendor check step is continue-on-error: a bad VENDOR_TREES entry must fail the job")
    if re.search(r"\bdie\b", fbody):
        errs.append("the vendor fetch step calls die (it records a pipeline error; use miss)")
    if not any(l.strip() == GUARD_IF for l in review) or "steps.vendor" in "\n".join(review):
        errs.append("the Codex review step's condition is not the guard's alone")
    for need in ("--depth 1", "--detach FETCH_HEAD", "rev-parse HEAD", "rm -rf .git || exit 1",
                 "chmod -R a-w . || exit 1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
                 "credential.helper=", "GIT_TERMINAL_PROMPT=0", "GIT_LFS_SKIP_SMUDGE=1",
                 "timeout ", "ulimit -f", "max_kib", 'vendor="$DEPS/vendor"', "umask 022",
                 "::error title=Vendor context::"):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}'")
    if not re.search(r'if \[ "\$got" != "\$3" \]; then\n\s*echo "fetched HEAD [^\n]*\n\s*exit 1\n', fbody):
        errs.append("the vendor fetch step does not drop a tree whose HEAD is not the pin")
    # The base pin is the one fetched (Tenant security read on #273): a pin
    # the PR head writes is named in the prompt, never fetched.
    if 'src_root=$(realpath -e "$GITHUB_WORKSPACE/src")' not in fbody or \
            'if ! hp=$(head_pin "$src"); then' not in fbody or \
            'elif [ "$hp" != "$pin" ]; then' not in fbody or \
            fbody.count('>> "$WORK/vendor.pins"') != 2 or \
            re.search(r"\bpin=\"?\$\{?hp\b", fbody):
        errs.append("the vendor fetch step does not fetch the base pin and name a pin the PR head"
                    " moves in $WORK/vendor.pins")
    if 'cat "$WORK/vendor.pins"' not in code(review) or \
            "the provenance of the new pin is not verified." not in fbody:
        errs.append("the prompt does not name the pins the PR moves, or not as unverified")
    # The git calls run with no environment and no configuration but these.
    m = re.search(r"\n(\s*)vgit\(\) \{\n(.*?)\n\1\}", fbody, re.S)
    vgit = m.group(2) if m else ""
    if not re.match(r"\s*env -i PATH=", vgit):
        errs.append("the vendor git calls do not start from env -i")
    for need in ("-c protocol.allow=never", "-c protocol.https.allow=always",
                 "-c core.hooksPath=/dev/null", "-c submodule.recurse=false",
                 "-c transfer.fsckObjects=true", "-c fetch.fsckObjects=true"):
        if need not in vgit:
            errs.append(f"the vendor git calls lack '{need}'")
    # One budget for all trees together, and no scratch under /tmp.
    for need in ("total_kib=", "cap=$(( total_kib - used_kib ))", "used_kib=$(( used_kib + tree_kib ))"):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}' (no cap on all vendor trees together)")
    if 'scratch="$DEPS.vendor-scratch"' not in fbody or "mktemp" in fbody or "/tmp" in fbody:
        errs.append("the vendor fetch step's scratch directory is not beside $DEPS (it is under /tmp)")
    # The aggregate budget (Codex round 2 on #273): a watchdog over the whole
    # tree while git runs, and a measure with .git in it when git ends.
    for need in ('if ! fetch_bounded "$tree" "$url" "$pin" "$cap"; then', 'killtree "$pid"',
                 'kib=$(timeout -s KILL "$VENDOR_DU_S" du -sk "$tree" 2>/dev/null | cut -f1 || true)'):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}' (the tree's total size is not bounded while git runs)")
    if not re.search(r'elif \[ "\$kib" -gt "\$cap" \]; then\n\s*why="[^"\n]+"\n', fbody) or \
            not re.search(r'if ! \[\[ \$kib =~ \^\[0-9\]\+\$ \]\]; then\n\s*why="[^"\n]+"\n\s*elif', fbody) or \
            not re.search(r'if \[ -n "\$why" \]; then\n\s*killtree "\$pid"\n', fbody):
        errs.append("the vendor fetch step's watchdog does not kill git when the tree passes its cap"
                    " or cannot be measured")
    # The finish (.git and links removed, chown, chmod) runs in the watched
    # subshell (Codex round 3 on #373): nothing of a tree runs after the
    # step's deadline but its bounded removal.
    m = re.search(r"\n(\s*)fetch_bounded\(\) \{\n(.*?)\n\1\}", fbody, re.S)
    fb = m.group(2) if m else ""
    sub = re.search(r"\n(\s*)\(\n(.*?)\n\1\) &\n", fb, re.S)
    sub = sub.group(2) if sub else ""
    final = 'kib=$(du -sk . | cut -f1) || kib=""'
    for need in (final, "rm -rf .git || exit 1", "find . -type l -delete || exit 1",
                 "chown -R 0:0 . || exit 1", "chmod -R a-w . || exit 1"):
        if need not in sub:
            errs.append(f"the vendor fetch step's watched subshell lacks '{need}' (a tree is finished"
                        " outside the watchdog's deadline)")
    if final not in sub or sub.find(final) > sub.find("rm -rf .git"):
        errs.append("the vendor fetch step does not measure the tree with .git in it before removing .git")
    loop = fbody[fbody.find('if ! fetch_bounded "$tree"'):]
    for bad in ("rm -rf", "chown", "chmod -R", "du -sk", "find "):
        if bad in loop[:loop.find('done < "$WORK/vendor.trees"')]:
            errs.append(f"the vendor fetch step runs '{bad}' on a tree after fetch_bounded (unbounded"
                        " by the deadline)")
    for need in ('timeout -s KILL "$VENDOR_RM_S" rm -rf "$scratch" || true',
                 'timeout -s KILL "$VENDOR_RM_S" rm -rf "${scratch:?}/$1" || true',
                 "by=$(( $(date +%s) + VENDOR_KILL_S ))"):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}' (its stop work is not within VENDOR_STOP_S)")
    if "seq 50" in fbody:
        errs.append("killtree waits by count, not by VENDOR_KILL_S")
    if not re.search(r"\[\[ \$\{vals\[0\]\} =~ \^\[0-9a-f\]\{40\}\$ \]\]", fbody):
        errs.append("the vendor fetch step does not check the head pin is 40 hex")
    if not re.search(r'\[ "\$\{#missing\[@\]\}" -eq 0 \] && \[ -z "\$pinbad" \]\n', fbody):
        errs.append("the vendor fetch step does not fail on a head pin it cannot read")
    # The vendor fetch is in the job's time (Codex round 4 on #273): VENDOR_S
    # is the step's timeout-minutes, the refresh's lock wait reserves it with
    # the review's REVIEW_NEED, and the step stops short of REVIEW_NEED.
    text = "\n".join(lines)
    vs = re.findall(r"^\s*VENDOR_S=(\d+)$", text, re.M)
    mins = [l.strip()[len("timeout-minutes:"):].strip() for l in fetch
            if l.strip().startswith("timeout-minutes:")]
    if len(vs) != 1 or len(mins) != 1 or not mins[0].isdigit() or int(mins[0]) * 60 != int(vs[0]):
        errs.append("the vendor fetch step's timeout-minutes is not VENDOR_S (lib.sh) in minutes")
    if len(re.findall(r"^\s*REVIEW_NEED=\$\(\( 2700 \+ 30 \+ FINAL_S \)\)$", text, re.M)) != 1:
        errs.append("lib.sh does not set REVIEW_NEED to the largest codex pass, its kill grace and the"
                    " finalization (FINAL_S)")
    errs.extend(finalization(lines, at, text))
    # The vendor fetch is optional and ends VENDOR_MARGIN before the
    # review's REVIEW_NEED, so the refresh reserves what main reserved: the
    # review alone, no vendor time (Codex rounds 1 and 4 on #373), and every
    # lock wait's reservation fits in GitHub's JOB_BUDGET.
    refresh = re.findall(r"wait_s=\$\(lock_wait \$\(\( 130 \+ 360 \+ (.*?) \)\)\)", text)
    if len(refresh) != 1 or refresh[0] != "REVIEW_NEED":
        errs.append("the login refresh's lock wait does not reserve the review (REVIEW_NEED) alone,"
                    " as main did")
    errs.extend(time_parts(lines, review))
    _, _, berrs = budget(text, prepst + review)
    errs.extend(berrs)
    for need in ("step_end=$(( $(date +%s) + VENDOR_S - 60 ))",
                 'n=$(cat "$WORK/need" 2>/dev/null) || n=""',
                 'case "$n" in "$(( 1500 + 30 + FINAL_S ))" | "$(( 2700 + 30 + FINAL_S ))") need=$n ;; esac',
                 "review_end=$(( job_start + JOB_BUDGET - need - VENDOR_MARGIN ))",
                 '[ "$review_end" -ge "$step_end" ] || step_end=$review_end',
                 'late=$(( step_end - $(date +%s) ))\n          if [ "$late" -lt 30 ]; then\n'
                 '            echo "::warning title=Vendor context::the vendor fetch is skipped for time',
                 'if [ "$(date +%s)" -ge "$step_end" ]; then\n                why="stopped for time',
                 'if [ $(( step_end - $(date +%s) )) -lt 30 ]; then\n              miss "$name" "skipped for time'):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need.split(chr(10))[0]}' (it can take the review's time)")
    # The review's preparation has the job's clock (Codex round 4 on #373):
    # each long step of it is killed once codex_pass's lock_wait could not
    # start, and the vendor trees' check has VENDOR_CHECK_S and drops them.
    rbody = "\n".join(review)
    pbody = "\n".join(prepst)
    lib, _ = lib_text(lines)
    if "t=$(( start + JOB_BUDGET - $(date +%s) - need ))" not in (lib or ""):
        errs.append("lib.sh's prep_t does not keep the head's need of the job's time")
    for need in ('bounded chown -R 1000:1000 "$SRC" ||',
                 'found=$(bounded find "$DEPS" -path "$DEPS/vendor" -prune -o ',
                 '"$(bounded as_codex git rev-parse HEAD)"',
                 "bounded as_codex git cat-file -e ",
                 "base=$(bounded as_codex git merge-base ",
                 "files=$(bounded as_codex git diff --name-only ",
                 "need=$(( limit + 30 + FINAL_S ))",
                 'printf \'%s\\n\' "$need" > "$WORK/need"',
                 '} > "$WORK/prompt.md"',
                 "for _ in 1 2; do as_codex bash -c 'kill -KILL -1' 2>/dev/null || true; done"):
        if need not in pbody:
            errs.append(f"the review's preparation step lacks '{need.strip()}' (its preparation is not"
                        " bounded by the job's time, or leaves the fetch no need)")
    for need in ("need=$(( limit + 30 + FINAL_S ))",
                 'case "$limit" in 1500 | 2700) ;; *) die ',
                 't=$(( t - REVIEW_REST_S - LOCK_SLACK_S ))',
                 '[ "$t" -le "$VENDOR_CHECK_S" ] || t=$VENDOR_CHECK_S',
                 'found=$(timeout -s KILL "$t" find "$vendor" ',
                 'chmod 0700 "$vendor"',
                 ': > "$WORK/vendor.md"',
                 '} >> "$WORK/prompt.md"'):
        if need not in rbody:
            errs.append(f"the review step lacks '{need.strip()}' (its preparation is not bounded by the job's time)")
    prep = pbody + "\n" + rbody.split("codex_pass() {")[0]
    if re.search(r"^\s*chown -R|[^d] as_codex git (rev-parse|merge-base|diff|cat-file)", prep, re.M):
        errs.append("the review's preparation runs a chown or git with no bound")
    # Nothing slow is left after the fetch: the review step neither walks
    # the modules nor asks the forge before its lock.
    rprep = rbody.split("codex_pass() {")[0]
    for bad in ("api GET", 'find "$DEPS"', "chown -R", "as_codex git"):
        if bad in rprep:
            errs.append(f"the review step runs '{bad}' after the vendor fetch, in the fetch's margin")
    begins = [i for i, l in enumerate(chk) if l.strip() == BEGIN]
    ends = [i for i, l in enumerate(chk) if l.strip() == END]
    if len(begins) != 1 or len(ends) != 1 or begins[0] > ends[0]:
        errs.append("the vendor check step has no single CUSTOMIZE vendor trees block")
        print("\n".join(errs))
        return 1
    block = chk[begins[0] + 1:ends[0]]
    m = re.search(r"VENDOR_TREES='\n(.*?)\n\s*'\s*$", "\n".join(block), re.S)
    if not m:
        errs.append("the CUSTOMIZE block does not set VENDOR_TREES='...'")
        print("\n".join(errs))
        return 1
    trees = [l.split() for l in m.group(1).split("\n") if l.strip()]
    if not trees:
        errs.append("VENDOR_TREES lists no tree")
    names = set()
    for t in trees:
        if len(t) != 4:
            errs.append(f"tree line '{' '.join(t)}' is not: name url pin file:key")
            continue
        name, url, pin, src = t
        if name in names:
            errs.append(f"tree {name} is listed twice")
        names.add(name)
        if not ALLOWED_URL.match(url):
            errs.append(f"tree {name}: '{url}' is not a github.com/nxp-imx https URL")
        if not PIN.match(pin):
            errs.append(f"tree {name}: pin '{pin}' is not 40 hex")
        val, err = pin_value(root, src)
        if err:
            errs.append(f"tree {name}: {err}")
        elif val != pin:
            errs.append(f"tree {name}: pin {pin} is not {src}'s {val}")
    if errs:
        print("\n".join(errs))
        return 1
    for t in trees:
        print(" ".join(t))
    return 0


def review_prep(lines, review_at):
    """The review step's run body up to codex_pass, or None."""
    cut = (run_script(step_text(lines, review_at)) or "").split("\n")
    m = [i for i, l in enumerate(cut) if l.strip().startswith("codex_pass() {")]
    if len(m) != 1:
        return None
    return "\n".join(cut[:m[0]]) + "\n"


def chain(wf, out):
    """The way to codex_pass's lock as any version of the workflow runs it
    (this tip, 72a9c184 or main): out/lib.sh (lib.sh's budget), and in step
    order out/prep.sh, out/fetch.sh (each where the workflow has the step)
    and out/review.sh, the review step up to codex_pass."""
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    os.makedirs(out, exist_ok=True)
    lib, err = lib_text(lines)
    if lib is None:
        print(err)
        return 1
    parts = [("lib.sh", lib)]
    for name, st in (("prep.sh", PREP_STEP), ("fetch.sh", FETCH_STEP)):
        hits = [i for i, l in enumerate(lines) if l.strip() == st]
        if len(hits) > 1:
            print(f"step '{st}' appears {len(hits)} times")
            return 1
        if hits:
            parts.append((name, run_script(step_text(lines, hits[0]))))
    hits = [i for i, l in enumerate(lines) if l.strip() == REVIEW_STEP]
    text = review_prep(lines, hits[0]) if len(hits) == 1 else None
    if text is None:
        print("no single review step with one codex_pass")
        return 1
    parts.append(("review.sh", text))
    for name, body in parts:
        with open(os.path.join(out, name), "w", encoding="utf-8") as fh:
            fh.write(body)
    return 0


def extract(wf, what, out):
    if what == "chain":
        return chain(wf, out)
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    at, errs = steps(lines)
    if errs:
        print("\n".join(errs))
        return 1
    if what == "fetch":
        text = run_script(step_text(lines, at[FETCH_STEP]))
    elif what == "lib":
        # lib.sh's budget: JOB_BUDGET through the end of lock_wait.
        text, err = lib_text(lines)
        if text is None:
            print(err)
            return 1
    elif what == "api":
        text = lib_api(lines)
        if text is None:
            print("lib.sh has no api()")
            return 1
    elif what == "more":
        # The continuation pass's time: its more= line and the cap after it.
        review = step_text(lines, at[REVIEW_STEP])
        m = [i for i, l in enumerate(review) if l.strip().startswith("more=$((")]
        if len(m) != 1 or not review[m[0] + 1].strip().startswith('[ "$more" -le "$limit" ]'):
            print("the review step has no single more= line with its cap after it")
            return 1
        text = "\n".join(l.strip() for l in review[m[0]:m[0] + 2]) + "\n"
    elif what == "prep":
        # The review's preparation: the preparation step's run body, then
        # the review step's up to codex_pass, in one shell.
        text = review_prep(lines, at[REVIEW_STEP])
        if text is None:
            print("the review step has no single codex_pass")
            return 1
        text = (run_script(step_text(lines, at[PREP_STEP])) or "") + "\n" + text
    elif what == "refresh":
        # The login refresh: its directory, its lock wait and call, and the
        # checks of the call's end.
        b = [i for i, l in enumerate(lines) if l.strip().startswith("refresh_dir=$(mktemp -d)")]
        e = [i for i, l in enumerate(lines) if l.strip().startswith('die "the Codex refresh call')]
        if len(b) != 1 or len(e) != 1 or b[0] > e[0] or lines[e[0] + 1].strip() != "fi":
            print("the workflow has no single login refresh call")
            return 1
        body = lines[b[0]:e[0] + 2]
        ind = min(len(l) - len(l.lstrip()) for l in body if l.strip())
        text = "\n".join(l[ind:] for l in body) + "\n"
    else:
        review = step_text(lines, at[REVIEW_STEP])
        b = [i for i, l in enumerate(review) if l.strip() == PROMPT_BEGIN]
        e = [i for i, l in enumerate(review) if l.strip() == PROMPT_END]
        if len(b) != 1 or len(e) != 1 or b[0] > e[0]:
            print("the review step has no single vendor-context prompt block")
            return 1
        body = review[b[0]:e[0] + 1]
        ind = min(len(l) - len(l.lstrip()) for l in body if l.strip())
        text = "\n".join(l[ind:] for l in body) + "\n"
    if not text:
        print(f"no {what} script")
        return 1
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(text)
    return 0


if __name__ == "__main__":
    if sys.argv[1] == "check":
        sys.exit(check(sys.argv[2], sys.argv[3]))
    if sys.argv[1] == "budget":
        with open(sys.argv[2], encoding="utf-8") as fh:
            wf_lines = fh.read().split("\n")
        at, serrs = steps(wf_lines)
        if serrs:
            print("\n".join(serrs))
            sys.exit(1)
        gh_s, rsv, berrs = budget("\n".join(wf_lines), step_text(wf_lines, at[PREP_STEP]) + step_text(wf_lines, at[REVIEW_STEP]))
        for e, v in rsv:
            print(f"{v} of {gh_s}: lock_wait $(( {e} ))")
        if berrs:
            print("\n".join(berrs))
        sys.exit(1 if berrs else 0)
    if sys.argv[1] == "jobsteps":
        # The review job's runner steps, its timeout-minutes, the runner steps
        # after codex's (their post steps and the completion among them) and
        # the gate steps' timeout-minutes in seconds.
        with open(sys.argv[2], encoding="utf-8") as fh:
            wf_lines = fh.read().split("\n")
        codex = [i for i, l in enumerate(wf_lines) if l.strip() == REVIEW_STEP]
        if len(codex) != 1:
            sys.exit("the codex step does not appear once")
        job = [l.strip()[len("timeout-minutes:"):].strip() for l in wf_lines[:codex[0]]
               if re.fullmatch(r"    timeout-minutes: \d+", l)]
        # Every step up to codex's and the set-up run before it; the post
        # steps run at the job's end.
        first = wf_lines.index("  review:") if "  review:" in wf_lines else 0
        upto = sum(1 for l in wf_lines[first:codex[0] + 1] if re.match(r"      - (name|uses|run|id|if):", l))
        after = job_steps(wf_lines) - upto - 1
        gate = 0
        for name in GATE_STEPS:
            # The review job's copy; the hosted gate job has the same steps.
            hits = [i for i in range(codex[0], len(wf_lines)) if wf_lines[i].strip() == name]
            body = step_text(wf_lines, hits[0]) if hits else []
            mins = [l.strip()[len("timeout-minutes:"):].strip() for l in body
                    if l.strip().startswith("timeout-minutes:")]
            gate += int(mins[0]) * 60 if len(mins) == 1 and mins[0].isdigit() else 0
        print(job_steps(wf_lines), job[-1] if job else 0, after, gate)
        sys.exit(0)
    if sys.argv[1] == "worst":
        with open(sys.argv[2], encoding="utf-8") as fh:
            w = curl_worst(fh.read().split("\n"))
        print("unbounded" if w is None else w)
        sys.exit(0)
    sys.exit(extract(sys.argv[2], sys.argv[3], sys.argv[4]))
