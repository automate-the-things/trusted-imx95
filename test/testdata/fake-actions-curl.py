#!/usr/bin/env python3
"""A stand-in for curl in the tree-proof tests of test/ci_scripts_test.sh.

It answers the GitHub REST reads of ci.yml's preflight guard step from JSON
files in $FAKE_API_DIR, keyed by what the URL asks for:

  .../git/commits/<sha>                      commit-<sha>
  .../actions/workflows/ci.yml/runs?...head_sha=...   pending
  .../actions/workflows/ci.yml/runs?...      runs
  .../actions/runs/<id>/jobs?...             jobs-<id>

The n-th read (from 0) of a key is answered from <key>.<n>.json when that
file exists, else from <key>.json; with neither, the reply is a 404. The body
goes to the -o file and the status code to stdout, as `-w '%{http_code}'`
asks. Every URL read is appended to $FAKE_API_DIR/log.
"""
import os
import re
import shutil
import sys


def key_of(url):
    path = url.split("?", 1)[0]
    m = re.search(r"/git/commits/([0-9a-f]+)$", path)
    if m:
        return "commit-" + m.group(1)
    if path.endswith("/actions/workflows/ci.yml/runs"):
        return "pending" if "head_sha=" in url else "runs"
    m = re.search(r"/actions/runs/([0-9]+)/jobs$", path)
    if m:
        return "jobs-" + m.group(1)
    return None


def main(argv):
    out, url, i = None, None, 0
    while i < len(argv):
        a = argv[i]
        if a in ("-o", "-w", "-H", "--max-time"):
            if a == "-o":
                out = argv[i + 1]
            i += 2
            continue
        if not a.startswith("-"):
            url = a
        i += 1
    d = os.environ["FAKE_API_DIR"]
    with open(os.path.join(d, "log"), "a", encoding="utf-8") as f:
        f.write("%s\n" % url)
    key = key_of(url or "")
    body = None
    if key:
        counter = os.path.join(d, "count-" + key)
        n = int(open(counter, encoding="utf-8").read()) if os.path.exists(counter) else 0
        with open(counter, "w", encoding="utf-8") as f:
            f.write(str(n + 1))
        for name in ("%s.%d.json" % (key, n), key + ".json"):
            if os.path.exists(os.path.join(d, name)):
                body = os.path.join(d, name)
                break
    if out:
        if body:
            shutil.copyfile(body, out)
        else:
            with open(out, "w", encoding="utf-8") as f:
                f.write('{"message":"Not Found"}')
    sys.stdout.write("200" if body else "404")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
