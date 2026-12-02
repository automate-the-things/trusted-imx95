#!/usr/bin/env python3
"""Check the VENDOR_TREES CUSTOMIZE block of code-review.yml (#271).

Usage:
  code_review_vendor_check.py check WORKFLOW REPO_ROOT
  code_review_vendor_check.py budget WORKFLOW
  code_review_vendor_check.py extract WORKFLOW fetch|prompt|lib|api|more|refresh|prep OUT
  code_review_vendor_check.py extract WORKFLOW chain OUT-DIR
  code_review_vendor_check.py worst ARGS-FILE

check: every tree has a github.com/nxp-imx https URL, a 40-hex pin, and the
pin equals the value of the file:key it cites in REPO_ROOT. The review step
runs, after the module fetch with no step between (#373, the review keeps
main's margin), its parts in order: the vendor trees (the block and its
check), the review's preparation, the vendor fetch and the review. The fetch
takes the base pin, names a pin that file:key holds in the PR head's checkout
after checking it is 40 hex, passes no secret and no token, never dies, runs
in the background under a hard stop of VENDOR_S, and the review waits for it
whatever it ends; the review step's condition does not depend on it. Prints
one line per failure and exits 1 on any; exits 0 and prints the trees when
all hold.

extract: writes the vendor fetch's script (lib.sh, the fetch part, its
status), the prompt's vendor-context block, lib.sh's budget (JOB_BUDGET
through lock_wait), lib.sh's api(), the continuation pass's time lines
(more=), the login refresh or the review's preparation (the review step
without its vendor trees and fetch, up to codex_pass), dedented, to OUT, for
the test to run; chain writes the way to codex_pass's lock as any revision
runs it (see chain()).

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
DEPS_STEP = "- name: Fetch the first-party modules the change requires"
REVIEW_STEP = "- name: Review the head with codex as uid 1000"
# The vendor steps of older revisions (9623f59b and before), which chain()
# still runs for the timeline; this workflow has them in the review step.
CHECK_STEP = "- name: Check the vendor trees"
FETCH_STEP = "- name: Fetch the pinned vendor sources"
PREP_STEP = "- name: Prepare the review as uid 1000"
# The review step's parts, in this order (#373: one step, as main's review).
TREES_PART = "# The vendor trees to fetch (#271)."
PREP_PART = "# The review's preparation."
FETCH_PART = "# The vendor fetch (#271)."
FETCH_END = "# End of vendor fetch."
REVIEW_PART = "# The review."
PARTS = (TREES_PART, PREP_PART, FETCH_PART, FETCH_END, REVIEW_PART)
# The review step's env: nothing that is a credential.
REVIEW_ENV = ("SRC", "MODEL", "EFFORT")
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
           for n in (DEPS_STEP, REVIEW_STEP)}
    errs = [f"step '{n}' appears {len(h)} times, not once" for n, h in idx.items() if len(h) != 1]
    return {n: h[0] for n, h in idx.items() if len(h) == 1}, errs


def dedent(body):
    """BODY's lines dedented by their least indent, as one text."""
    ind = min((len(l) - len(l.lstrip()) for l in body if l.strip()), default=0)
    return "\n".join(l[ind:] for l in body) + "\n"


def parts(step):
    """The review step's run body in its parts: head (before the vendor
    trees), trees, prep, fetch (through its end line) and review (up to
    codex_pass), each a list of lines, or None and the errors."""
    at, errs = {}, []
    for p in PARTS:
        hits = [i for i, l in enumerate(step) if l.strip() == p]
        if len(hits) != 1:
            errs.append(f"the review step has the line '{p}' {len(hits)} times, not once")
        else:
            at[p] = hits[0]
    if errs:
        return None, errs
    run = next((i for i, l in enumerate(step) if l.strip() == "run: |"), None)
    cp = [i for i, l in enumerate(step) if l.strip().startswith("codex_pass() {")]
    if run is None or len(cp) != 1 or not \
            run < at[TREES_PART] < at[PREP_PART] < at[FETCH_PART] < at[FETCH_END] < at[REVIEW_PART] < cp[0]:
        return None, ["the review step's parts are not, in order: the vendor trees, the review's"
                      " preparation, the vendor fetch, the review, one codex_pass"]
    # Nothing runs between the fetch's end and the review: every line of the
    # step after the fetch is in the review part, and checked as such.
    if any(l.strip() for l in step[at[FETCH_END] + 1:at[REVIEW_PART]]):
        return None, [f"the review step has lines between '{FETCH_END}' and '{REVIEW_PART}'"]
    return {"head": step[run + 1:at[TREES_PART]],
            "trees": step[at[TREES_PART]:at[PREP_PART]],
            "prep": step[at[PREP_PART]:at[FETCH_PART]],
            "fetch": step[at[FETCH_PART]:at[FETCH_END] + 1],
            "review": step[at[REVIEW_PART]:cp[0]]}, []


def lib_text(lines):
    """lib.sh's budget block, JOB_BUDGET through lock_wait, dedented."""
    b = [i for i, l in enumerate(lines) if l.strip() == "JOB_BUDGET=$(( 75 * 60 ))"]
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
    # codex_pass's fin is main's 440 s unless the vendor fetch ran, and the
    # fetch runs only when limit + 30 + its fin fit (final_s, Codex round 10
    # on #373).
    names["fin"] = 440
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
    more = 'more=$(( $(cat "$WORK/job-start") + JOB_BUDGET - $(date +%s) - 30 - fin - LOCK_SLACK_S ))'
    if rv.count(more) != 1 or rv.find('} > "$WORK/prompt2.md"') > rv.find(more):
        errs.append("the continuation pass does not read the time left last and keep LOCK_SLACK_S")
    # Once the vendor fetch ran, the continuation keeps the finalization's
    # worst case the fetch reserved, not main's 440 s (Codex round 10 on
    # #373), in its more= and in codex_pass's lock_wait.
    for need in ("fin=440\n",
                 'f=$(cat "$WORK/vendor.final" 2>/dev/null) || f=""\n',
                 'if [[ $f =~ ^[0-9]{1,9}$ ]] && [ "$f" -gt 440 ]; then fin=$f; fi\n',
                 'codex_pass "$WORK/prompt2.md" "$more" "$WORK/findings2.json" "$fin"\n',
                 "local prompt=$1 limit=$2 dest=$3 fin=${4:-440} ",
                 "wait_s=$(lock_wait $(( limit + 30 + fin )))\n"):
        if need not in rv:
            errs.append(f"the continuation pass lacks '{need.strip()}' (it spends the finalization's"
                        " slack after a vendor fetch)")
    errs.extend(final_parts(lines))
    return errs


SHRED_STEP = "- name: Shred codex's per-job login"
API_DIR_STEP = "- name: Remove the API steps' directory"
# The counts of reviews and comments final_parts checks final_s at.
FINAL_COUNTS = ((0, 0), (1, 1), (100, 100), (101, 250), (150, 30), (1000, 1000), (12345, 678))


def pages(n):
    """The GETs api_all makes over N items: 100 a page, the empty page that
    ends it, and one page for up to 100 items added while the review runs."""
    return (n + 99) // 100 + 2


def lib_start(lines):
    return next((i for i, l in enumerate(lines) if l.strip() == "cat > \"$WORK/lib.sh\" <<'LIB'"), None)


def final_calls(lines):
    """Every call from codex's end to the end of the codex job, as written
    (Codex round 10 on #373): the steps from the shred step through the API
    steps' directory, and codex_pass's tail. Returns the counts and errors:
    get (one GET each), get_r and get_c (an api_all over the reviews or the
    comments each), write (a POST, PATCH, DELETE or PUT), rearm (a gh_call),
    sleep (seconds), steps, rm (a removal bounded by VENDOR_RM_S), gate_s
    (the gate steps' timeouts) and rearm_s (gh_call's worst)."""
    errs = []
    c = dict(get=0, get_r=0, get_c=0, write=0, rearm=0, sleep=0, steps=0, rm=0, gate_s=0, rearm_s=None)
    lb = lib_start(lines)
    if lb is None:
        return c, ["the codex job has no lib.sh"]
    # The lib.sh functions the steps call, each with the calls final_s
    # counts for it.
    want = {"my_verdicts() {": {'api_all "/pulls/$PR_NUM/reviews?"': 1},
            "relabel() {": {"api GET ": 2, "api POST ": 1, "api DELETE ": 1},
            "owner_hold() {": {"api GET ": 1}}
    for head, calls in want.items():
        body = shell_func(lines, head, lb)
        if body is None:
            errs.append(f"lib.sh has no {head[:-4]}")
            continue
        body = code(body.split("\n"))
        for call, n in calls.items():
            if body.count(call) != n:
                errs.append(f"lib.sh's {head[:-4]} makes {body.count(call)} '{call.strip()}' calls, not {n}")
        if len(re.findall(r"\bapi(?:_all)? ", body)) != sum(calls.values()) or "curl" in body:
            errs.append(f"lib.sh's {head[:-4]} makes a call final_s does not count")
    api_all = shell_func(lines, "api_all() {", lb) or ""
    if '[ "$FORGE" != github ] || size=per_page=100' not in api_all:
        errs.append("lib.sh's api_all does not read GitHub's lists 100 to a page")
    cp = shell_func(lines, "codex_pass() {")
    if cp is None:
        errs.append("the review step has no codex_pass")
    else:
        tail = code(cp.split("\n")[next((i for i, l in enumerate(cp.split("\n")) if "|| rc=$?" in l), 0):])
        for m in re.finditer(r"^(.*)\bsleep (\d+)", tail, re.M):
            c["sleep"] += int(m.group(2)) * (2 if "for _ in 1 2; do" in m.group(1) else 1)
        if re.search(r"\b(api|api_all|curl|gh_call|my_verdicts|relabel|owner_hold)\b", tail):
            errs.append("codex_pass's tail makes a forge call final_s does not count")
    b = [i for i, l in enumerate(lines) if l.strip() == SHRED_STEP]
    e = [i for i, l in enumerate(lines) if l.strip() == API_DIR_STEP]
    if len(b) != 1 or len(e) != 1 or b[0] > e[0]:
        return c, errs + ["the codex job has no single shred step before the API steps' directory"]
    starts = [i for i in range(b[0], e[0] + 1) if lines[i].strip().startswith("- name: ")]
    for at in starts:
        st = step_text(lines, at)
        c["steps"] += 1
        tm = [l for l in st if l.strip().startswith("timeout-minutes:")]
        if tm:
            # A gate: its own timeout bounds it, and the 540 s it has are
            # outside JOB_BUDGET.
            c["gate_s"] += int(tm[0].split(":")[1]) * 60
        else:
            body = (run_script(st) or "").split("\n")
            gh = [i for i, l in enumerate(body) if l.strip().startswith("gh_call() {")]
            if gh:
                end = next(j for j in range(gh[0], len(body)) if body[j].strip() == "}")
                args = re.findall(r"--?[a-z-]+ \S+", " ".join(body[gh[0]:end]))
                c["rearm_s"] = curl_worst([w for a in args for w in a.split(" ", 1)])
                body = body[:gh[0]] + body[end + 1:]
            for line in code(body).split("\n"):
                s = re.sub(r"'[^']*'", "''", line)
                c["get"] += len(re.findall(r"\bapi GET\b", s))
                c["write"] += len(re.findall(r"\bapi (?:POST|PATCH|DELETE|PUT)\b", s))
                for path in re.findall(r'\bapi_all "([^"]*)"', s):
                    if path == "/pulls/$PR_NUM/reviews?":
                        c["get_r"] += 1
                    elif path == "/issues/$PR_NUM/comments?":
                        c["get_c"] += 1
                    else:
                        errs.append(f"the finalization pages '{path}', a list final_s does not count")
                c["get_r"] += len(re.findall(r"\bmy_verdicts\b(?!\(\))", s))
                for m in re.finditer(r"\brelabel((?: +(?:\"\"|[a-z][a-z-]*))+)", s):
                    labels = m.group(1).split()
                    c["get"] += 2
                    c["write"] += sum(1 for l in labels[:2] if l != '""')
                for m in re.finditer(r"\bowner_hold\b(?!\(\))( +\S+)?", s):
                    c["get"] += 0 if m.group(1) else 1
                c["rearm"] += len(re.findall(r"\bgh_call (?:GET|POST|PUT|PATCH|DELETE)\b", s))
                for m in re.finditer(r"\bsleep (\d+)", s):
                    c["sleep"] += int(m.group(1)) * (2 if "for _ in 1 2; do" in s else 1)
                c["rm"] += len(re.findall(r'\btimeout -s KILL "\$rm_s" rm -rf ', s))
                for bad in ("curl", "get_all", "label_id", "wget", "gh api", "gh pr"):
                    if re.search(rf"(^|[\s$(]){re.escape(bad)}\b", s):
                        errs.append(f"the finalization runs '{bad}', a call final_s does not count")
    return c, errs


def final_worst(c, names, r, n):
    """The finalization at its worst for R reviews and N comments, from the
    enumerated calls and lib.sh's bounds."""
    return ((c["get"] + c["get_r"] * pages(r) + c["get_c"] * pages(n)) * names["API_GET_S"]
            + c["write"] * names["API_TRY_S"] + c["rearm"] * (c["rearm_s"] or 0) + c["sleep"]
            + c["steps"] * names["STEP_S"] + c["rm"] * names["VENDOR_RM_S"])


def final_s_of(lib, forge, r, n):
    """lib.sh's final_s R N run by bash with FORGE, or None when it fails."""
    import subprocess
    p = subprocess.run(["bash", "-c", lib + '\nfinal_s "$1" "$2"', "_", str(r), str(n)],
                       env={"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "FORGE": forge},
                       capture_output=True, text=True, timeout=30, check=False)
    out = p.stdout.strip()
    return int(out) if p.returncode == 0 and out.isdigit() else None


def final_parts(lines):
    """final_s (lib.sh) covers every call of the finalization at its worst,
    at every count of reviews and comments in FINAL_COUNTS, and fails where
    no bound is known (Codex round 10 on #373)."""
    c, errs = final_calls(lines)
    lib, err = lib_text(lines)
    if lib is None:
        return errs + [err]
    names, _, nerrs = lib_names(lib)
    errs.extend(nerrs)
    for need in ("API_GET_S", "API_TRY_S", "STEP_S", "VENDOR_RM_S", "REARM_S", "FINAL_STEPS"):
        if need not in names:
            errs.append(f"lib.sh does not set {need}")
    if errs:
        return errs
    if c["rearm_s"] is None or names["REARM_S"] < c["rearm_s"]:
        errs.append(f"lib.sh's REARM_S is below the re-arm step's gh_call at its worst ({'unbounded' if c['rearm_s'] is None else c['rearm_s']})")
    if names["STEP_S"] < 1 or names["FINAL_STEPS"] < c["steps"]:
        errs.append(f"lib.sh's FINAL_STEPS ({names['FINAL_STEPS']}) is under the {c['steps']} steps"
                    " from the shred step to the API steps' directory")
    cut = re.findall(r'\|\| JOB_BUDGET=\$\(\( JOB_BUDGET - (\d+) \)\)', lib)
    if len(cut) != 1 or int(cut[0]) < c["gate_s"]:
        errs.append(f"the gates' {c['gate_s']} s are not all outside JOB_BUDGET")
    for r, n in FINAL_COUNTS:
        got = final_s_of(lib, "github", r, n)
        worst = final_worst(c, names, r, n)
        if got is None or got < worst:
            errs.append(f"lib.sh's final_s {r} {n} is {got}, under the finalization's {worst} s at its worst")
    for forge, r, n in (("gitea", 0, 0), ("", 0, 0), ("github", "", 0), ("github", 0, "x")):
        if final_s_of(lib, forge, r, n) is not None:
            errs.append(f"lib.sh's final_s gives a bound for FORGE='{forge}' and counts '{r}' '{n}'")
    # The counts final_s reads: the guard's reviews, the preparation's PR.
    text = "\n".join(lines)
    for need in ("jq 'length' <<<\"$all\" > \"$WORK/reviews-n\" 2>/dev/null || true",
                 "jq '.comments // empty' <<<\"$pr\" > \"$WORK/comments-n\" 2>/dev/null || true"):
        if text.count(need) != 1:
            errs.append(f"the workflow does not write '{need.split('> ')[1].split(' ')[0]}' once for final_s")
    # The vendor trees are not main's: the cleanup removes them within
    # VENDOR_RM_S (counted in final_s), the module step moves a leftover
    # aside, never into main's removal of $DEPS.
    aside = ('if [ -e "$DEPS/vendor" ] || [ -L "$DEPS/vendor" ]; then\n'
             '            left=$(mktemp -d "$DEPS.vendor-left.XXXXXXXXXX") && mv -T "$DEPS/vendor" "$left/vendor" || true\n'
             '          fi\n          rm -rf ')
    if text.count(aside) != 2:
        errs.append("the module step and the cleanup do not both move the vendor trees aside before"
                    " removing $DEPS")
    if 'timeout -s KILL "$rm_s" rm -rf "$DEPS.vendor-scratch" "$DEPS".vendor-left.* ||' not in text or \
            re.search(r'^\s*rm -rf [^\n]*vendor', text, re.M):
        errs.append("the cleanup removes the vendor trees with no bound")
    return errs


def check(wf, root):
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    at, errs = steps(lines)
    if errs:
        print("\n".join(errs))
        return 1
    review = step_text(lines, at[REVIEW_STEP])
    pt, errs = parts(review)
    if errs:
        print("\n".join(errs))
        return 1
    # ONE STEP, AS MAIN'S REVIEW (#373, the review's margin): the review
    # step comes right after the module fetch, so no step starts or ends
    # between them and codex_pass's lock that did not on main.
    if not at[DEPS_STEP] < at[REVIEW_STEP] or \
            at[DEPS_STEP] + len(step_text(lines, at[DEPS_STEP])) != at[REVIEW_STEP]:
        errs.append("a step runs between the module fetch and the review step: the review loses"
                    " the time of a step's end and start that main gave it")
    chk, prepst, fetch, rv = pt["trees"], pt["prep"], pt["fetch"], pt["review"]
    if not any(l.strip() == GUARD_IF for l in review) or "steps.vendor" in "\n".join(review):
        errs.append("the Codex review step's condition is not the guard's alone")
    if any(l.strip() == "continue-on-error: true" for l in review):
        errs.append("the review step is continue-on-error: a bad VENDOR_TREES entry must fail the job")
    # Nothing in the review step's env is a credential the vendor parts
    # could pass on.
    e = next((i for i, l in enumerate(review) if l.strip() == "env:"), None)
    if e is not None:
        ind = len(review[e]) - len(review[e].lstrip())
        for l in review[e + 1:]:
            if l.strip() and len(l) - len(l.lstrip()) <= ind:
                break
            key = l.strip().split(":", 1)[0]
            if l.strip() and key not in REVIEW_ENV:
                errs.append(f"the review step's env: sets {key} (only {', '.join(REVIEW_ENV)})")
    for name, st in (("trees", chk), ("fetch", fetch)):
        body = code(st)
        for f in FORBIDDEN:
            if f in body:
                errs.append(f"the vendor {name} part contains '{f}'")
    fbody = code(fetch)
    if re.search(r"\bdie\b", fbody):
        errs.append("the vendor fetch calls die (it records a pipeline error; use miss)")
    # The fetch never stops the review: it runs in the background, the
    # review waits for it whatever it ends, and VENDOR_S after it starts it
    # is killed (the hard stop its step's timeout-minutes was).
    for need in ("vendor_fetch() {", 'wait "$vpid" || vrc=$?', 'sleep "$VENDOR_S" &',
                 'kill -USR1 "$$"', 'killtree "$vpid"', '[ "$vrc" -eq 0 ] || echo'):
        if need not in fbody:
            errs.append(f"the vendor fetch lacks '{need}' (it can stop the review, or run past VENDOR_S)")
    if fbody.count("vendor_fetch &\n") != 1 or \
            re.search(r"^\s*vendor_fetch\s*($|;|\|\||&&|>)", fbody, re.M):
        errs.append("the vendor fetch does not run once, in the background: a failed fetch would stop the review")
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
    # (lib.sh, once) is its hard stop, and it stops short of the head's need.
    text = "\n".join(lines)
    if len(re.findall(r"^\s*VENDOR_S=(\d+)$", text, re.M)) != 1:
        errs.append("lib.sh does not set VENDOR_S, the vendor fetch's hard stop, once")
    if len(re.findall(r"^\s*REVIEW_NEED=\$\(\( 2700 \+ 30 \+ 440 \)\)$", text, re.M)) != 1:
        errs.append("lib.sh does not set REVIEW_NEED to the largest codex pass, its kill grace and posting")
    # The vendor fetch is optional and ends VENDOR_MARGIN before the
    # review's REVIEW_NEED, so the refresh reserves what main reserved: the
    # review alone, no vendor time (Codex rounds 1 and 4 on #373), and every
    # lock wait's reservation fits in GitHub's JOB_BUDGET.
    refresh = re.findall(r"wait_s=\$\(lock_wait \$\(\( 130 \+ 360 \+ (.*?) \)\)\)", text)
    if len(refresh) != 1 or refresh[0] != "REVIEW_NEED":
        errs.append("the login refresh's lock wait does not reserve the review (REVIEW_NEED) alone,"
                    " as main did")
    errs.extend(time_parts(lines, review))
    _, _, berrs = budget(text, review)
    errs.extend(berrs)
    for need in ("step_end=$(( $(date +%s) + VENDOR_S - 60 ))",
                 'n=$(cat "$WORK/need" 2>/dev/null) || n=""',
                 'case "$n" in "$(( 1500 + 30 + 440 ))" | "$(( 2700 + 30 + 440 ))") need=$n ;; esac',
                 'if ! fin=$(final_s "$(cat "$WORK/reviews-n" 2>/dev/null)" "$(cat "$WORK/comments-n" 2>/dev/null)"); then',
                 '[ "$fin" -ge 440 ] || fin=440',
                 "review_end=$(( job_start + JOB_BUDGET - (need - 440) - fin - VENDOR_MARGIN ))",
                 '[ "$review_end" -ge "$step_end" ] || step_end=$review_end',
                 'exit 1\n          fi\n          echo "$fin" > "$WORK/vendor.final"\n',
                 'timeout -s KILL "$VENDOR_RM_S" rm -rf "$vendor" || true',
                 'late=$(( step_end - $(date +%s) ))\n          if [ "$late" -lt 30 ]; then\n'
                 '            echo "::warning title=Vendor context::the vendor fetch is skipped for time',
                 'if [ "$(date +%s)" -ge "$step_end" ]; then\n                why="stopped for time',
                 'if [ $(( step_end - $(date +%s) )) -lt 30 ]; then\n              miss "$name" "skipped for time'):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need.split(chr(10))[0]}' (it can take the review's time)")
    # The review's preparation has the job's clock (Codex round 4 on #373):
    # each long step of it is killed once codex_pass's lock_wait could not
    # start, and the vendor trees' check has VENDOR_CHECK_S and drops them.
    rbody = "\n".join(rv)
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
                 "need=$(( limit + 30 + 440 ))",
                 'printf \'%s\\n\' "$need" > "$WORK/need"',
                 '} > "$WORK/prompt.md"',
                 "for _ in 1 2; do as_codex bash -c 'kill -KILL -1' 2>/dev/null || true; done"):
        if need not in pbody:
            errs.append(f"the review's preparation lacks '{need.strip()}' (it is not bounded by the"
                        " job's time, or leaves the fetch no need)")
    for need in ('t=$(( t - REVIEW_REST_S - LOCK_SLACK_S ))',
                 '[ "$t" -le "$VENDOR_CHECK_S" ] || t=$VENDOR_CHECK_S',
                 'found=$(timeout -s KILL "$t" find "$vendor" ',
                 'chmod 0700 "$vendor"',
                 ': > "$WORK/vendor.md"',
                 '} >> "$WORK/prompt.md"'):
        if need not in rbody:
            errs.append(f"the review lacks '{need.strip()}' (its check of the vendor trees is not"
                        " bounded by the job's time)")
    prep = "\n".join(pt["head"]) + "\n" + pbody + "\n" + rbody
    if re.search(r"^\s*chown -R|[^d] as_codex git (rev-parse|merge-base|diff|cat-file)", prep, re.M):
        errs.append("the review's preparation runs a chown or git with no bound")
    # Nothing slow is left after the fetch: the review neither walks the
    # modules nor asks the forge before its lock.
    for bad in ("api GET", 'find "$DEPS"', "chown -R", "as_codex git"):
        if bad in rbody:
            errs.append(f"the review runs '{bad}' after the vendor fetch, in the fetch's margin")
    begins = [i for i, l in enumerate(chk) if l.strip() == BEGIN]
    ends = [i for i, l in enumerate(chk) if l.strip() == END]
    if len(begins) != 1 or len(ends) != 1 or begins[0] > ends[0]:
        errs.append("the vendor trees part has no single CUSTOMIZE vendor trees block")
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
    (this tip, 9623f59b, 72a9c184 or main): out/lib.sh (lib.sh's budget),
    and in step order out/prep.sh, out/fetch.sh (each where the workflow has
    it) and out/review.sh, the review up to codex_pass. Where the review step
    holds them all (out/onestep), they run in one shell, as the step does:
    prep.sh is the step's head and preparation, fetch.sh its vendor fetch.
    Where the vendor trees were checked in a step of their own, out/check
    marks that step."""
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    os.makedirs(out, exist_ok=True)
    lib, err = lib_text(lines)
    if lib is None:
        print(err)
        return 1
    hits = [i for i, l in enumerate(lines) if l.strip() == REVIEW_STEP]
    if len(hits) != 1:
        print("no single review step")
        return 1
    review = step_text(lines, hits[0])
    out_parts = [("lib.sh", lib)]
    if any(l.strip() == FETCH_PART for l in review):
        pt, errs = parts(review)
        if errs:
            print("\n".join(errs))
            return 1
        out_parts += [("prep.sh", dedent(pt["head"] + pt["prep"])), ("fetch.sh", dedent(pt["fetch"])),
                      ("review.sh", dedent(pt["review"])), ("onestep", "")]
    else:
        for name, st in (("check", CHECK_STEP), ("prep.sh", PREP_STEP), ("fetch.sh", FETCH_STEP)):
            at = [i for i, l in enumerate(lines) if l.strip() == st]
            if len(at) > 1:
                print(f"step '{st}' appears {len(at)} times")
                return 1
            if at:
                out_parts.append((name, "" if name == "check" else run_script(step_text(lines, at[0]))))
        text = review_prep(lines, hits[0])
        if text is None:
            print("no single review step with one codex_pass")
            return 1
        out_parts.append(("review.sh", text))
    for name, body in out_parts:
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
    pt, errs = parts(step_text(lines, at[REVIEW_STEP]))
    if errs:
        print("\n".join(errs))
        return 1
    if what == "fetch":
        # The vendor fetch as the review step runs it, with lib.sh, ending
        # with the fetch's own status.
        text = ('# shellcheck source=/dev/null\n. "$WORK/lib.sh"\n\n' + dedent(pt["fetch"])
                + 'exit "$vrc"\n')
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
        # The continuation pass's time: its finalization reserve (fin=440
        # and what the vendor fetch left), its more= line and the cap after
        # it.
        review = step_text(lines, at[REVIEW_STEP])
        m = [i for i, l in enumerate(review) if l.strip().startswith("more=$((")]
        if len(m) != 1 or not review[m[0] + 1].strip().startswith('[ "$more" -le "$limit" ]'):
            print("the review step has no single more= line with its cap after it")
            return 1
        f = [i for i, l in enumerate(review[:m[0]]) if l.strip() == "fin=440"]
        if len(f) != 1 or m[0] - f[0] > 3:
            print("the review step's more= line has no fin=440 just before it")
            return 1
        text = "\n".join(l.strip() for l in review[f[0]:m[0] + 2]) + "\n"
    elif what == "prep":
        # The review's preparation and the review up to codex_pass, in one
        # shell: the review step without its vendor trees and fetch.
        text = dedent(pt["head"] + pt["prep"] + pt["review"])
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
        gh_s, rsv, berrs = budget("\n".join(wf_lines), step_text(wf_lines, at[REVIEW_STEP]))
        for e, v in rsv:
            print(f"{v} of {gh_s}: lock_wait $(( {e} ))")
        if berrs:
            print("\n".join(berrs))
        sys.exit(1 if berrs else 0)
    if sys.argv[1] == "final":
        # final WORKFLOW REVIEWS COMMENTS: the enumerated calls, then the
        # finalization's worst case and lib.sh's final_s for those counts.
        with open(sys.argv[2], encoding="utf-8") as fh:
            wf_lines = fh.read().split("\n")
        calls, ferrs = final_calls(wf_lines)
        lib_s, lerr = lib_text(wf_lines)
        if ferrs or lib_s is None:
            print("\n".join(ferrs + ([lerr] if lib_s is None else [])))
            sys.exit(1)
        lib_v, _, _ = lib_names(lib_s)
        print(" ".join(f"{k}={v}" for k, v in calls.items()))
        rn, cn = int(sys.argv[3]), int(sys.argv[4])
        print(f"worst {final_worst(calls, lib_v, rn, cn)} final_s {final_s_of(lib_s, 'github', rn, cn)}")
        sys.exit(0)
    if sys.argv[1] == "worst":
        with open(sys.argv[2], encoding="utf-8") as fh:
            w = curl_worst(fh.read().split("\n"))
        print("unbounded" if w is None else w)
        sys.exit(0)
    sys.exit(extract(sys.argv[2], sys.argv[3], sys.argv[4]))
