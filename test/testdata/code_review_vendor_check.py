#!/usr/bin/env python3
"""Check the VENDOR_TREES CUSTOMIZE block of code-review.yml (#271).

Usage:
  code_review_vendor_check.py check WORKFLOW REPO_ROOT
  code_review_vendor_check.py extract WORKFLOW fetch|prompt OUT

check: every tree has a github.com/nxp-imx https URL, a 40-hex pin, and the
pin equals the value of the file:key it cites in REPO_ROOT. The check step
holds the block; the fetch step after it fetches the pin that file:key holds
in the PR head's checkout, after checking it is 40 hex; it passes no secret and no token, is
continue-on-error and never dies, and the Codex review step's condition does
not depend on it. Prints one line per failure and exits 1 on any; exits 0
and prints the trees when all hold.

extract: writes the fetch step's run script, or the prompt's vendor-context
block, dedented, to OUT, for the test to run.
"""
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
           for n in (DEPS_STEP, CHECK_STEP, FETCH_STEP, REVIEW_STEP)}
    errs = [f"step '{n}' appears {len(h)} times, not once" for n, h in idx.items() if len(h) != 1]
    return {n: h[0] for n, h in idx.items() if len(h) == 1}, errs


def budget(text, review):
    """GitHub's JOB_BUDGET and the value of every lock_wait reservation.

    lib.sh sets JOB_BUDGET=$(( M * 60 )) and takes S seconds off it on GitHub;
    each `lock_wait $(( a + b ... ))` is summed with VENDOR_S and REVIEW_NEED
    from lib.sh and limit as the largest codex pass in the review step. A
    reservation must stay below the budget, or lock_wait always dies.
    """
    errs = []
    base = re.findall(r"^\s*JOB_BUDGET=\$\(\( (\d+) \* 60 \)\)$", text, re.M)
    cut = re.findall(r'^\s*\[ "\$\{FORGE:-\}" != github \] \|\| JOB_BUDGET=\$\(\( JOB_BUDGET - (\d+) \)\)$',
                     text, re.M)
    if len(base) != 1 or len(cut) != 1:
        return 0, [], ["lib.sh does not set JOB_BUDGET once and take the gate steps off it on GitHub once"]
    gh = int(base[0]) * 60 - int(cut[0])
    names = {}
    for name, pat in (("VENDOR_S", r"^\s*VENDOR_S=(\d+)$"),
                      ("REVIEW_NEED", r"^\s*REVIEW_NEED=\$\(\( ([\d +]+) \)\)$"),
                      ("VENDOR_MARGIN", r"^\s*VENDOR_MARGIN=\$\(\( ([\d +]+) \)\)$")):
        vals = re.findall(pat, text, re.M)
        if len(vals) == 1:
            names[name] = sum(int(v) for v in vals[0].split("+"))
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


def check(wf, root):
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    at, errs = steps(lines)
    if errs:
        print("\n".join(errs))
        return 1
    if not at[DEPS_STEP] < at[CHECK_STEP] < at[FETCH_STEP] < at[REVIEW_STEP]:
        errs.append("the vendor steps are not: module fetch, check, fetch, Codex review")
    chk = step_text(lines, at[CHECK_STEP])
    fetch = step_text(lines, at[FETCH_STEP])
    review = step_text(lines, at[REVIEW_STEP])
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
    for need in ("--depth 1", "--detach FETCH_HEAD", "rev-parse HEAD", 'rm -rf "$tree/.git"',
                 'chmod -R a-w "$dest"', "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
                 "credential.helper=", "GIT_TERMINAL_PROMPT=0", "GIT_LFS_SKIP_SMUDGE=1",
                 "timeout ", "ulimit -f", "max_kib", 'vendor="$DEPS/vendor"', "umask 022",
                 "::error title=Vendor context::"):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}'")
    if not re.search(r'if \[ "\$got" != "\$pin" \]; then\n\s*miss ', fbody):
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
    for need in ("total_kib=", "cap=$(( total_kib - used_kib ))", "used_kib=$(( used_kib + kib ))"):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}' (no cap on all vendor trees together)")
    if 'scratch="$DEPS.vendor-scratch"' not in fbody or "mktemp" in fbody or "/tmp" in fbody:
        errs.append("the vendor fetch step's scratch directory is not beside $DEPS (it is under /tmp)")
    # The aggregate budget (Codex round 2 on #273): a watchdog over the whole
    # tree while git runs, and a measure with .git in it when git ends.
    for need in ('if ! fetch_bounded "$tree" "$url" "$pin" "$cap"; then', 'killtree "$pid"',
                 'kib=$(du -sk "$tree" 2>/dev/null | cut -f1 || true)'):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need}' (the tree's total size is not bounded while git runs)")
    if not re.search(r'if \[ "\$\{kib:-0\}" -gt "\$cap" \]; then\n\s*killtree "\$pid"\n', fbody):
        errs.append("the vendor fetch step's watchdog does not kill git when the tree passes its cap")
    final = 'kib=$(du -sk "$tree" | cut -f1) || kib=""'
    if final not in fbody or fbody.find(final) > fbody.find('rm -rf "$tree/.git"'):
        errs.append("the vendor fetch step does not measure the tree with .git in it before removing .git")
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
    if len(re.findall(r"^\s*REVIEW_NEED=\$\(\( 2700 \+ 30 \+ 440 \)\)$", text, re.M)) != 1:
        errs.append("lib.sh does not set REVIEW_NEED to the largest codex pass, its kill grace and posting")
    # The vendor fetch stops at REVIEW_NEED, so the refresh reserves the
    # review alone (Codex round 1 on #373), and every lock wait's reservation
    # fits in GitHub's JOB_BUDGET.
    refresh = re.findall(r"wait_s=\$\(lock_wait \$\(\( 130 \+ 360 \+ (.*?) \)\)\)", text)
    if len(refresh) != 1 or refresh[0] != "VENDOR_MARGIN + REVIEW_NEED":
        errs.append("the login refresh's lock wait does not reserve the vendor step's margin and the"
                    " review (VENDOR_MARGIN + REVIEW_NEED) alone")
    if len(re.findall(r"^\s*VENDOR_MARGIN=\$\(\( [\d +]+ \)\)$", text, re.M)) != 1:
        errs.append("lib.sh does not set VENDOR_MARGIN once, a sum of seconds")
    _, _, berrs = budget(text, review)
    errs.extend(berrs)
    for need in ("step_end=$(( $(date +%s) + VENDOR_S - 60 ))",
                 "review_end=$(( job_start + JOB_BUDGET - REVIEW_NEED - VENDOR_MARGIN ))",
                 '[ "$review_end" -ge "$step_end" ] || step_end=$review_end',
                 'if [ "$(date +%s)" -ge "$step_end" ]; then\n                killtree "$pid"',
                 'if [ $(( step_end - $(date +%s) )) -lt 30 ]; then\n              miss "$name" "skipped for time'):
        if need not in fbody:
            errs.append(f"the vendor fetch step lacks '{need.split(chr(10))[0]}' (it can take the review's time)")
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


def extract(wf, what, out):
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
        b = [i for i, l in enumerate(lines) if l.strip() == "JOB_BUDGET=$(( 75 * 60 ))"]
        e = [i for i, l in enumerate(lines) if l.strip() == "lock_wait() {"]
        if len(b) != 1 or len(e) != 1 or b[0] > e[0]:
            print("lib.sh has no single JOB_BUDGET line before lock_wait")
            return 1
        ind = len(lines[e[0]]) - len(lines[e[0]].lstrip())
        end = next((j for j in range(e[0] + 1, len(lines))
                    if lines[j].strip() == "}" and len(lines[j]) - len(lines[j].lstrip()) == ind), None)
        if end is None:
            print("lock_wait has no end")
            return 1
        text = "\n".join(l[ind:] for l in lines[b[0]:end + 1]) + "\n"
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
    sys.exit(extract(sys.argv[2], sys.argv[3], sys.argv[4]))
