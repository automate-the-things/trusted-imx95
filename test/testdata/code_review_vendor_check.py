#!/usr/bin/env python3
"""Check the VENDOR_TREES CUSTOMIZE block of code-review.yml (#271).

Usage: code_review_vendor_check.py WORKFLOW REPO_ROOT

Every tree must have a public https URL on the allow-list, a 40-hex pin, and
the pin must equal the value of the file:key it cites in REPO_ROOT. The step
that fetches the trees must pass no secret and no token, and must run after
the module fetch and before the Codex review. Prints one line per failure and
exits 1 on any; exits 0 and prints the trees when all hold.
"""
import os
import re
import sys

BEGIN = "# CUSTOMIZE vendor trees (per repository; keep everything below this block verbatim)."
END = "# End of CUSTOMIZE vendor trees."
STEP = "- name: Fetch the pinned vendor sources"
DEPS_STEP = "- name: Fetch the first-party modules the change requires"
REVIEW_STEP = "- name: Review the head with codex as uid 1000"
ALLOWED_URL = re.compile(r"^https://github\.com/(nxp-imx/[A-Za-z0-9._-]+|jeremyhahn/go-xkms)$")
PIN = re.compile(r"^[0-9a-f]{40}$")
# Anything that could hand the step a credential.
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


def main():
    wf, root = sys.argv[1], sys.argv[2]
    with open(wf, encoding="utf-8") as fh:
        lines = fh.read().split("\n")
    errs = []
    idx = {name: [i for i, l in enumerate(lines) if l.strip() == name] for name in (STEP, DEPS_STEP, REVIEW_STEP)}
    for name, hits in idx.items():
        if len(hits) != 1:
            errs.append(f"step '{name}' appears {len(hits)} times, not once")
    if errs:
        print("\n".join(errs))
        return 1
    s, d, r = idx[STEP][0], idx[DEPS_STEP][0], idx[REVIEW_STEP][0]
    if not d < s < r:
        errs.append("the vendor step is not after the module fetch and before the Codex review")
    step = step_text(lines, s)
    body = "\n".join(l for l in step if not l.lstrip().startswith("#"))
    for f in FORBIDDEN:
        if f in body:
            errs.append(f"the vendor step contains '{f}'")
    if re.search(r"^\s*env:", "\n".join(step), re.M):
        errs.append("the vendor step has an env: block (it needs none)")
    for need in ("--depth 1", "--detach FETCH_HEAD", "rev-parse HEAD", 'rm -rf "$dest/.git"',
                 'chmod -R a-w "$dest"', "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_NOSYSTEM=1",
                 "credential.helper=", "GIT_TERMINAL_PROMPT=0", "GIT_LFS_SKIP_SMUDGE=1",
                 "timeout ", "ulimit -f", "max_kib", 'vendor="$DEPS/vendor"'):
        if need not in body:
            errs.append(f"the vendor step lacks '{need}'")
    if not re.search(r'\[ "\$got" = "\$pin" \] \|\| die', body):
        errs.append("the vendor step does not fail when the fetched HEAD is not the pin")
    begins = [i for i, l in enumerate(step) if l.strip() == BEGIN]
    ends = [i for i, l in enumerate(step) if l.strip() == END]
    if len(begins) != 1 or len(ends) != 1 or begins[0] > ends[0]:
        errs.append("the vendor step has no single CUSTOMIZE vendor trees block")
        print("\n".join(errs))
        return 1
    block = step[begins[0] + 1:ends[0]]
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
            errs.append(f"tree {name}: '{url}' is not a public https URL on the allow-list")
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


if __name__ == "__main__":
    sys.exit(main())
