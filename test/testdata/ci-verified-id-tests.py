#!/usr/bin/env python3
"""trusted-imx95 (#19, #178): a trusted run takes its images by ID.

A trusted run (any event but a pull request) never names an image by a tag
the shared daemon holds: each pull scripts/ci-image-cache.sh verifies exports
the image's ID (TOOLCHAIN_VERIFIED_ID, IT_VERIFIED_ID), which
`make -s toolchain-ref` and `make -s it-ref` print. A pull request's pull
exports none.

  L1  a trusted run's pull, from the handover or by digest, exports the
      image's verified ID; a pull request's exports none.

These cases are this repository's own. The template's ci-v185-tests.py is
copied unchanged (ci-template v1.86.0), so they live here and take its stub
make, docker and curl and its run_cache: the part of that file above its
first test section, run as it stands. No daemon, no network.

Run: python3 -I test/testdata/ci-verified-id-tests.py
"""
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TEMPLATE = os.path.join(HERE, "ci-v185-tests.py")
FIRST_SECTION = "\n# ---- T1 preflight resolves once"
PULL_STUB = 'echo "sha256:pulled"'

source = open(TEMPLATE).read()
cut = source.find(FIRST_SECTION)
if cut < 0:
    sys.exit("ci-verified-id-tests: ci-v185-tests.py has no T1 section to stop its fixture at")
fixture = {"__file__": TEMPLATE, "__name__": "ci_v185_fixture"}
exec(compile(source[:cut], TEMPLATE, "exec"), fixture)
if fixture["DOCKER"].count(PULL_STUB) != 1:
    sys.exit("ci-verified-id-tests: the docker stub's pull no longer records " + PULL_STUB)
# A pull by digest records the ID the registry's image has.
fixture["DOCKER"] = fixture["DOCKER"].replace(PULL_STUB, 'echo "${STUB_PULLED_ID:-sha256:pulled}"')
check, run_cache, DIGEST, FAILS = fixture["check"], fixture["run_cache"], fixture["DIGEST"], fixture["FAILS"]

TC_ID = "sha256:" + "c" * 64
IT_ID = "sha256:" + "d" * 64
with tempfile.TemporaryDirectory() as e:
    def exported(name, **kw):
        envf = os.path.join(e, name)
        rc, out, err, log = run_cache(GITHUB_ENV=envf, **kw)
        return rc, (open(envf).read() if os.path.exists(envf) else ""), err
    rc, got, err = exported("tc-tar", args=["pull"], GITHUB_EVENT_NAME="push",
                            TAR_CONTENT="repo-toolchain:abc " + TC_ID + "\n", IMAGE_ID=TC_ID)
    check(rc == 0 and got == "TOOLCHAIN_VERIFIED_ID=" + TC_ID + "\n",
          f"L1 a trusted run's handed-over toolchain image is named by its ID ({rc}, {got!r}, {err})")
    rc, got, err = exported("it-tar", args=["pull", "it"], GITHUB_EVENT_NAME="merge_group",
                            TAR_CONTENT="repo-ci-it:def " + IT_ID + "\n", IMAGE_ID=IT_ID)
    check(rc == 0 and got == "IT_VERIFIED_ID=" + IT_ID + "\n",
          f"L1 a trusted run's handed-over integration image is named by its ID ({rc}, {got!r}, {err})")
    rc, got, err = exported("tc-digest", args=["pull"], GITHUB_EVENT_NAME="push",
                            IMAGE_REF="ghcr.io/org/repo/toolchain@" + DIGEST, STUB_PULLED_ID=TC_ID)
    check(rc == 0 and got == "TOOLCHAIN_VERIFIED_ID=" + TC_ID + "\n",
          f"L1 a trusted run's pull by digest names the image by its ID ({rc}, {got!r}, {err})")
    rc, got, err = exported("pr-tar", args=["pull"], GITHUB_EVENT_NAME="pull_request",
                            TAR_CONTENT="repo-toolchain:abc " + TC_ID + "\n", IMAGE_ID=TC_ID)
    check(rc == 0 and got == "", f"L1 a pull request's pull exports no verified ID ({rc}, {got!r})")

print(f"ci-verified-id-tests: {len(FAILS)} failure(s)")
sys.exit(1 if FAILS else 0)
