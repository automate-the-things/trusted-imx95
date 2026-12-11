#!/usr/bin/env python3
"""Tests for ci-image-history.sh.

A pool build takes the LAN caches as BuildKit secrets, which no layer and no
history entry keeps; a build argument's value is recorded in every RUN of the
image history. (This copy differs from the template's in its publish
fixtures only, adapted to this repository's ci-image-cache.sh; see #159.)
ci-image-history.sh reads each image's history and config and
fails on any RFC 1918 address, naming the image and the entry, never the
address. A stub docker on PATH stands in for the daemon.

  python3 -I software/templates/github-actions/testdata/ci-image-history-tests.py
"""
import os
import re
import secrets
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(os.path.dirname(HERE), "ci-image-history.sh")

# The stub answers `docker history` with $STUB_DIR/<n>.history and `docker
# image inspect` with $STUB_DIR/<n>.config, n being the image name with ":"
# and "/" turned to "_"; a missing file is a docker failure.
STUB = """#!/bin/sh
for a; do image=$a; done
n=$(printf '%s' "$image" | tr ':/' '__')
case "$1 $2" in
"history --no-trunc") f="$STUB_DIR/$n.history" ;;
"image inspect") f="$STUB_DIR/$n.config" ;;
*) echo "stub docker: unexpected $*" >&2; exit 99 ;;
esac
[ -f "$f" ] || { echo "Error: No such image: $image" >&2; exit 1; }
cat "$f"
"""

CLEAN_HISTORY = "\n".join([
    "RUN |0 /bin/sh -c apk-mirror add --no-cache git # buildkit",
    "RUN /bin/sh -c go install golang.org/x/tools@v0.30.1 # go1.27.4, libfoo 1.10.2.3",
    "ENV PATH=/usr/local/go/bin:/usr/bin",
    "ADD alpine-minirootfs-3.22.1-x86_64.tar.gz / # buildkit",
])
CLEAN_CONFIG = '{"Env":["PATH=/usr/bin","LISTEN=127.0.0.1:8080","PEER=172.32.0.5"],"Labels":{"v":"10.2"}}'
ADDRESSES = ["192.168.", "10.20.30.40", "10.0.0.7", "172.20.0.5"]  # lab-string-ok: synthetic private address the masking test needs

failures = []


def check(cond, msg):
    if not cond:
        failures.append(msg)


def run(files, *images, env_extra=None):
    with tempfile.TemporaryDirectory() as stub:
        path = os.path.join(stub, "docker")
        with open(path, "w") as f:
            f.write(STUB)
        os.chmod(path, 0o700)
        for name, body in files.items():
            with open(os.path.join(stub, name), "w") as f:
                f.write(body + "\n")
        env = {"PATH": stub + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"), "STUB_DIR": stub, **(env_extra or {})}
        out = subprocess.run(["bash", SCRIPT, *images], env=env, capture_output=True, text=True)
        return out.returncode, out.stdout + out.stderr


def image(history, config):
    return {"a_1.history": history, "a_1.config": config}


# ---- ci.yml v1.45 and ci-image-cache.sh v4 ---------------------------------
# Every pool-routable job that builds an image checks the images it will use,
# after its last build step and before its first use, on a pool runner; and
# publish (ci-image-cache.sh, the release runner) checks the toolchain image
# before it logs in and pushes it beyond the LAN.

CI = os.path.join(os.path.dirname(HERE), "ci.yml")
CACHE = os.path.join(os.path.dirname(HERE), "ci-image-cache.sh")
# v1.80: the scheduled `trivy image` gate moved out of ci.yml into scans.yml,
# which nightly.yml's `security` job calls.
SCANS = os.path.join(os.path.dirname(HERE), "scans.yml")
CHECK = "scripts/ci-image-history.sh"
POOL_ONLY = "runner.environment != 'github-hosted'"
# The images each job uses: the toolchain image the build step exports, the
# integration image the lease step exports.
IMAGE_JOBS = {
    "lint": ["$TOOLCHAIN_IMAGE"],
    "lint-gates": ["$TOOLCHAIN_IMAGE"],
    # v1.85.0: the image job uses the toolchain image alone; the
    # integration-image job builds the integration image once per run.
    # CUSTOMIZE (trusted-imx95, #19): it checks the integration image by
    # `make -s it-ref` ($IT_REF), the recorded ID on a trusted run.
    "image": ["$TOOLCHAIN_IMAGE"],
    "integration-image": ["$TOOLCHAIN_IMAGE", "$IT_REF"],
    "integration": ["$IT_LEASE_ID"],
    "soak": ["$IT_LEASE_ID"],
}


def steps_of(text):
    """{job: [(if, run)]} from the template's ci.yml, steps in order."""
    import yaml
    out = {}
    for name, job in (yaml.safe_load(text).get("jobs") or {}).items():
        out[name] = [(str(st.get("if") or ""), st.get("run") or "") for st in job.get("steps") or []]
    return out


def is_build(run):
    # v1.85.0: `ci-image-cache.sh save` hands a built image over; v1.85.2:
    # `ci-image-cache.sh hash` prints the content hash. Neither builds.
    for verb in ("save", "hash"):
        run = run.replace("ci-image-cache.sh " + verb, "")
    return "docker-build" in run or "ci-image-cache.sh" in run


def is_use(run):
    return "in-toolchain-image.sh" in run or 'IT_IMAGE="$IT_IMAGE"' in run


def wiring_problems(text):
    probs = []
    jobs = steps_of(text)
    for job, images in IMAGE_JOBS.items():
        steps = jobs.get(job)
        if steps is None:
            probs.append(f"ci.yml has no {job} job")
            continue
        at = [i for i, (_, r) in enumerate(steps) if CHECK in r]
        if not at:
            probs.append(f"{job} never runs {CHECK}")
            continue
        c = at[0]
        cond, run = steps[c]
        last_build = max((i for i, (_, r) in enumerate(steps) if is_build(r)), default=-1)
        first_use = min((i for i, (_, r) in enumerate(steps) if is_use(r) and not is_build(r)), default=len(steps))
        if not last_build < c < first_use:
            probs.append(f"{job}: the image check is not after the last build and before the first use")
        # v1.85.3: on every runner kind, GitHub-hosted included.
        if POOL_ONLY in cond:
            probs.append(f"{job}: the image check runs under {cond!r}, on pool runners alone")
        for img in images:
            if f'"{img}"' not in run:
                probs.append(f"{job}: the image check does not read {img}")
    return probs


def wiring_cases():
    text = open(CI).read()
    for p in wiring_problems(text):
        failures.append(p)
    lines = text.split("\n")
    # A job that loses its check, or checks after a use, is caught.
    gone = text.replace(f"        run: {CHECK} \"$TOOLCHAIN_IMAGE\"\n", "        run: echo gone\n", 1)
    check(gone != text and wiring_problems(gone), "removing an image check passes the template check")
    late = text.replace('scripts/in-toolchain-image.sh "$TOOLCHAIN_IMAGE" "make lint ', f'{CHECK} "$TOOLCHAIN_IMAGE"; scripts/in-toolchain-image.sh "$TOOLCHAIN_IMAGE" "make lint ', 1)
    late = late.replace(f"        run: {CHECK} \"$TOOLCHAIN_IMAGE\"\n", "        run: echo moved\n", 1)
    check(late != text and wiring_problems(late), "an image check after the first use passes the template check")


# Adapted by this repository (#159, #178); the rest of this file is the
# template's, unchanged. ci-image-cache.sh v5 (ci-template v1.77) publishes on
# github.com as the template does: on a push or dispatch on main only, it logs
# in to ghcr.io with GHCR_TOKEN, stops when ghcr.io holds the tag, runs `make
# docker-build-toolchain` and `docker save`, gates the saved archive with the
# template's `trivy image` invocation, runs ci-image-history.sh, and only then
# makes its one `docker tag` and `docker push`. Local hardening (#178): a push
# or dispatch is a trusted run, where scripts/in-toolchain-image.sh starts
# containers by image ID only, so publish reads the ID the build recorded
# (`make -s toolchain-ref`) and saves, scans, checks and tags that ID, never
# the daemon's tag. These fixtures run that path: make prints the toolchain
# tag, prints $TOOLCHAIN_REF (default IMAGE_ID) for toolchain-ref and logs
# both that call and any other; docker logs each call
# to $STUB_DIR/log, answers `docker manifest inspect` with a miss unless
# $STUB_DIR/held exists, and writes the archive `docker save` names; the trivy
# (in-toolchain-image.sh) stub keeps the real script's rule (a trusted run's
# image that is not sha256:<64 hex> exits 2 and logs "trivy-in-image-refused"),
# and it and the history stub log their arguments and exit with
# $TRIVY_RC and $HIST_RC. The forge path keeps #159's order (history, trivy,
# the crane upload, the promotion by digest, no daemon tag or push); its
# behaviour is test/ci_publish_test.sh's, and publish_cases reads its order.
GHCR_REF = "ghcr.io/owner/repo/toolchain:abc-main"
IMAGE_ID = "sha256:" + "d" * 64
TRIVY_FLAGS = "--ignore-unfixed --skip-dirs /opt/go/mod --severity CRITICAL,HIGH --exit-code 1"
TRIVY_GATE = f"trivy-in-image {IMAGE_ID} trivy image --input toolchain-image.tar " + TRIVY_FLAGS
CACHE_MAKE = """#!/bin/sh
case "$*" in
*toolchain-ref*) echo "make $*" >> "$STUB_DIR/log"; echo "${TOOLCHAIN_REF-@ID@}"; exit "${REF_RC:-0}" ;;
*toolchain-image*) echo repo-toolchain:abc; exit 0 ;;
esac
echo "make $*" >> "$STUB_DIR/log"
""".replace("@ID@", IMAGE_ID)
CACHE_DOCKER = """#!/bin/sh
echo "docker $*" >> "$STUB_DIR/log"
case "$1 $2" in
"manifest inspect") [ -f "$STUB_DIR/held" ]; exit $? ;;
"image inspect") echo "ghcr.io/owner/repo/toolchain@sha256:@DIGEST@"; exit 0 ;;
esac
case $1 in
login) cat >/dev/null ;;
save) while [ $# -gt 1 ]; do [ "$1" = -o ] && : > "$2"; shift; done ;;
esac
exit 0
""".replace("@DIGEST@", "c" * 64)
# scripts/in-toolchain-image.sh's rule: a trusted run (any event but a pull
# request, set) names its image as sha256:<64 lower-case hex>, or exits 2.
CACHE_TRIVY = """#!/bin/sh
case ${GITHUB_EVENT_NAME:-} in
'' | pull_request | pull_request_target) ;;
*)
  hex=${1#sha256:}
  case $1 in sha256:*) ;; *) hex=bad ;; esac
  case $hex in *[!0-9a-f]* | '') hex=bad ;; esac
  if [ "$hex" = bad ] || [ ${#hex} -ne 64 ]; then
    echo "trivy-in-image-refused $1" >> "$STUB_DIR/log"
    echo "in-toolchain-image: a trusted run ($GITHUB_EVENT_NAME) starts containers by image ID (sha256:...), never by a tag: $1" >&2
    exit 2
  fi ;;
esac
echo "trivy-in-image $*" >> "$STUB_DIR/log"
exit "${TRIVY_RC:-0}"
"""
CACHE_HISTORY = """#!/bin/sh
echo "history $*" >> "$STUB_DIR/log"
exit "${HIST_RC:-0}"
"""


def publish_run(held=False, **extra):
    """One v5 github.com publish on stubs: (rc, log lines, output, token seen)."""
    with tempfile.TemporaryDirectory() as d:
        repo = os.path.join(d, "repo")
        scripts = os.path.join(repo, "scripts")
        os.makedirs(scripts)
        os.makedirs(os.path.join(d, "bin"))
        shutil.copy(CACHE, os.path.join(scripts, "ci-image-cache.sh"))
        if held:
            open(os.path.join(d, "held"), "w").close()
        for path, body in [
            (os.path.join(d, "bin", "make"), CACHE_MAKE),
            (os.path.join(d, "bin", "docker"), CACHE_DOCKER),
            (os.path.join(scripts, "in-toolchain-image.sh"), CACHE_TRIVY),
            (os.path.join(scripts, "ci-image-history.sh"), CACHE_HISTORY),
        ]:
            with open(path, "w") as f:
                f.write(body)
            os.chmod(path, 0o755)
        token = secrets.token_hex(16)  # made at run time; no token is written here
        env = {"PATH": os.path.join(d, "bin") + os.pathsep + os.environ.get("PATH", "/usr/bin:/bin"), "STUB_DIR": d,
               "HOME": d, "GITHUB_SERVER_URL": "https://github.com", "GITHUB_REPOSITORY": "Owner/Repo",
               "GITHUB_EVENT_NAME": "push", "GITHUB_REF": "refs/heads/main", "GHCR_TOKEN": token}
        env.update(extra)
        out = subprocess.run(["bash", "scripts/ci-image-cache.sh", "publish"], cwd=repo, env=env, capture_output=True, text=True)
        log = open(os.path.join(d, "log")).read().splitlines() if os.path.exists(os.path.join(d, "log")) else []
        text = out.stderr + out.stdout
        return out.returncode, log, text, token in text or any(token in l for l in log)


def publish_steps(log):
    """The publish steps in the order they ran, one name each."""
    names = [("login", "docker login ghcr.io "), ("probe", "docker manifest inspect " + GHCR_REF),
             ("build", "make docker-build-toolchain"), ("ref", "make -s toolchain-ref"), ("save", "docker save "),
             ("trivy", "trivy-in-image "), ("history", "history "), ("tag", "docker tag "), ("push", "docker push ")]
    return [name for line in log for name, prefix in names if line.startswith(prefix)]


def stub_rule_cases():
    """The in-toolchain-image stub keeps the real script's image-ID rule."""
    real = open(os.path.join(os.path.dirname(HERE), "in-toolchain-image.sh")).read()
    check("^sha256:[0-9a-f]{64}$" in real and "exit 2" in real,
          "scripts/in-toolchain-image.sh no longer refuses a trusted run's non-ID image with exit 2; update CACHE_TRIVY")
    with tempfile.TemporaryDirectory() as d:
        stub = os.path.join(d, "in-toolchain-image.sh")
        with open(stub, "w") as f:
            f.write(CACHE_TRIVY)
        os.chmod(stub, 0o755)
        for event, image, want in [("push", "repo-toolchain:abc", 2), ("workflow_dispatch", "repo-toolchain:abc", 2),
                                   ("push", "sha256:" + "d" * 63, 2), ("push", "sha256:" + "D" * 64, 2),
                                   ("push", IMAGE_ID, 0), ("pull_request", "repo-toolchain:abc", 0)]:
            env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "STUB_DIR": d, "GITHUB_EVENT_NAME": event}
            rc = subprocess.run([stub, image, "true"], env=env, capture_output=True).returncode
            check(rc == want, f"the in-toolchain-image stub gives {rc}, not {want}, for {image} on {event}")


def publish_cases():
    stub_rule_cases()
    # v5 on github.com: main only, and the trivy image gate before any tag or push.
    rc, log, out, leaked = publish_run()
    check(rc == 0 and "published" in out, f"publish of a clean image fails ({rc}): {out}")
    check(publish_steps(log) == ["login", "probe", "build", "ref", "save", "trivy", "history", "tag", "push"],
          f"publish does not run login, probe, build, the image ID, save, trivy, history, then tag and push in order: {log}")
    check(TRIVY_GATE in log, f"publish does not gate the saved archive of {IMAGE_ID} with the template's trivy image invocation: {log}")
    check(not any(l.startswith("trivy-in-image-refused") for l in log), f"publish passes in-toolchain-image.sh a tag: {log}")
    check(any("trivy image " in l and TRIVY_FLAGS in l for l in open(SCANS).read().splitlines()),
          "scans.yml's trivy image gate does not take the publish gate's flags")
    check(f"docker save -o toolchain-image.tar {IMAGE_ID}" in log and f"history {IMAGE_ID}" in log,
          f"publish does not save and history-check the image ID {IMAGE_ID}: {log}")
    check(f"docker tag {IMAGE_ID} {GHCR_REF}" in log and f"docker push -q {GHCR_REF}" in log,
          f"publish does not tag {IMAGE_ID} as {GHCR_REF} and push it: {log}")
    check(not leaked, "publish prints or logs GHCR_TOKEN")
    # The image is the recorded ID or nothing: a tag, a short or empty ID, or a
    # failed toolchain-ref stops publish before the save, the scan and any push.
    for name, extra in [("toolchain-ref printing a tag", {"TOOLCHAIN_REF": "repo-toolchain:abc"}),
                        ("toolchain-ref printing a short ID", {"TOOLCHAIN_REF": "sha256:" + "d" * 63}),
                        ("toolchain-ref printing nothing", {"TOOLCHAIN_REF": ""}),
                        ("a failed toolchain-ref", {"REF_RC": "1"})]:
        rc, log, out, _ = publish_run(**extra)
        check(rc != 0 and "refusing the push" in out, f"{name}: publish does not refuse ({rc}): {out}")
        check(publish_steps(log) == ["login", "probe", "build", "ref"], f"{name}: publish saves, scans or pushes: {log}")
    for name, extra, want in [("a trivy finding", {"TRIVY_RC": "1"}, "trivy image found"),
                              ("a history finding", {"HIST_RC": "1"}, "private address")]:
        rc, log, out, _ = publish_run(**extra)
        check(rc != 0 and want in out and "refusing the push" in out, f"{name}: publish does not refuse the push ({rc}): {out}")
        check(not any(l.startswith(("docker tag ", "docker push ")) for l in log), f"{name}: publish tags or pushes: {log}")
    rc, log, out, _ = publish_run(TRIVY_RC="1")
    check("history" not in publish_steps(log), f"a trivy finding still runs the history check: {log}")
    for name, extra in [("a pull request", {"GITHUB_EVENT_NAME": "pull_request"}),
                        ("a push to another branch", {"GITHUB_REF": "refs/heads/feature"}),
                        ("a dispatch on another branch", {"GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_REF": "refs/heads/feature"}),
                        ("no GHCR_TOKEN", {"GHCR_TOKEN": ""})]:
        rc, log, out, _ = publish_run(**extra)
        check(rc != 0 and not log, f"{name}: publish runs ({rc}) or calls docker or make: {log} {out}")
    rc, log, out, _ = publish_run(GITHUB_EVENT_NAME="workflow_dispatch")
    check(rc == 0 and "push" in publish_steps(log), f"a dispatch on main does not publish ({rc}): {out}")
    rc, log, out, _ = publish_run(held=True)
    check(rc == 0 and "nothing to publish" in out and publish_steps(log) == ["login", "probe"],
          f"a tag ghcr.io holds is rebuilt or pushed ({rc}): {log}")
    src = open(CACHE).read()
    gh = re.search(r"^    publish\)\n(.*?)^    \*\)", src, re.S | re.M)
    check(gh is not None and "type=registry" not in gh.group(1) and "--push" not in gh.group(1),
          "the github.com publish builds with type=registry or --push")
    # #159 (verify 16): the forge publish loads, checks, then uploads and
    # promotes by digest; its behaviour is held by test/ci_publish_test.sh.
    # Here: that path's order.
    forge = re.search(r"^  publish\)\n(.*?)^  \*\)", src, re.S | re.M)
    check(forge is not None, "ci-image-cache.sh has no forge publish branch")
    body = forge.group(1) if forge else ""
    code = "\n".join(l for l in body.split("\n") if not l.lstrip().startswith("#"))
    check("type=registry" not in code and "--push" not in code, "the forge publish builds with type=registry or --push")
    check("docker push" not in code and "docker tag" not in code,
          "the forge publish calls docker push or docker tag (a daemon tag can be retagged)")
    hist, trivy = code.find("ci-image-history.sh"), code.find("trivy image")
    upload, promote = code.find('"$crane" push'), code.find("imagetools create")
    check(0 < hist < trivy < upload < promote,
          "the forge publish does not run history, trivy, the crane upload, then the digest promotion in order")


# ---- ci-image-history v2 (ci-template v1.85.3) -------------------------------
# A runner-provided internal host NAME (the values ci-mask-lan.sh masks) and a
# credential's shape fail too, naming the class, never the value.
RUNNER_ENV = {
    "DEVCACHE_GOPROXY": "http://build-cache-1:3000",
    "DEVCACHE_APT_PROXY": "http://apt.example.internal:3142",
    "GOPROXY": "http://build-cache-1:3000|https://proxy.golang.org",
}
SECRETS = ["build-cache-1", "apt.example.internal", "ghp_", "s3cr3tpass", "AKIA"]


def v2_cases():
    rc, out = run(image(CLEAN_HISTORY + "\nRUN /bin/sh -c GOPROXY=https://proxy.golang.org go mod download", CLEAN_CONFIG), "a:1",
                  env_extra=RUNNER_ENV)
    check(rc == 0, f"v2: a clean image with the public proxy fails on a pool runner's environment ({rc}): {out}")
    for name, history, config, want in [
        ("a single-label cache host in a build argument", "RUN |1 GO_BUILD_PROXY=http://build-cache-1:3000 /bin/sh -c go mod download",
         CLEAN_CONFIG, "history entry 1 carries a runner-provided address"),
        ("an internal-suffix apt proxy", CLEAN_HISTORY + "\nRUN |1 APT_PROXY=http://apt.example.internal:3142 /bin/sh -c apt-get update",
         CLEAN_CONFIG, "history entry 5 carries a runner-provided address"),
        ("a cache host in the config env", CLEAN_HISTORY, '{"Env":["GOPROXY=http://BUILD-CACHE-1:3000"]}',
         "config (env, labels, command) carries a runner-provided address"),
        ("a GitHub token", "RUN |1 TOKEN=ghp_" + "a1" * 18 + " /bin/sh -c x", CLEAN_CONFIG, "history entry 1 carries a credential"),
        ("a URL with a password", CLEAN_HISTORY, '{"Env":["SRC=https://bot:s3cr3tpass@git.example.com/x"]}',
         "config (env, labels, command) carries a credential"),
        ("an AWS access key id", "ENV K=AKIA" + "ABCDEFGHIJKLMNOP", CLEAN_CONFIG, "history entry 1 carries a credential"),
    ]:
        rc, out = run(image(history, config), "a:1", env_extra=RUNNER_ENV)
        check(rc != 0, f"v2 {name}: the image passes: {out}")
        check(want in out, f"v2 {name}: the failure does not say {want!r}: {out}")
        for secret in SECRETS:
            check(secret.lower() not in out.lower(), f"v2 {name}: the failure prints {secret!r}: {out}")
    # On a GitHub-hosted runner the variables are unset: the host name alone is no finding.
    rc, out = run(image("RUN /bin/sh -c echo build-cache-1", CLEAN_CONFIG), "a:1")
    check(rc == 0, f"v2: with no runner-provided value a word is not a finding ({rc}): {out}")


def main():
    if not os.path.exists(SCRIPT):
        print("FAIL: no ci-image-history.sh beside the template")
        return 1
    rc, out = run(image(CLEAN_HISTORY, CLEAN_CONFIG), "a:1")
    check(rc == 0, f"a clean image fails ({rc}): {out}")
    for name, history, config, want in [
        ("an apk mirror build argument", "RUN |1 APK_MIRROR=http://192.168.77.7:3143/alpine /bin/sh -c apk-mirror add git", CLEAN_CONFIG, "history entry 1"),  # lab-string-ok: synthetic private address the masking test needs
        ("an apt proxy in a later entry", CLEAN_HISTORY + "\nRUN |1 APT_PROXY=http://10.20.30.40:3142 /bin/sh -c apt-get update", CLEAN_CONFIG, "history entry 5"),  # lab-string-ok: synthetic private address the masking test needs
        ("a 172.16/12 address", "ENV REG=172.20.0.5:5005", CLEAN_CONFIG, "history entry 1"),  # lab-string-ok: synthetic private address the masking test needs
        ("an address at the start of an entry", "10.11.12.14", CLEAN_CONFIG, "history entry 1"),  # lab-string-ok: synthetic private address the masking test needs
        ("an address in the config", CLEAN_HISTORY, '{"Env":["GOPROXY=http://10.0.0.7:3000|https://proxy.golang.org"]}', "config"),  # lab-string-ok: synthetic private address the masking test needs
        ("an address in a label", CLEAN_HISTORY, '{"Labels":{"cache":"192.168.77.7"}}', "config"),  # lab-string-ok: synthetic private address the masking test needs
    ]:
        rc, out = run(image(history, config), "a:1")
        check(rc != 0, f"{name}: the image passes: {out}")
        check("a:1" in out and want in out, f"{name}: the failure does not name the image and {want!r}: {out}")
        for addr in ADDRESSES:
            check(addr not in out, f"{name}: the failure prints the address {addr}: {out}")
    two = dict(image(CLEAN_HISTORY, CLEAN_CONFIG))
    two.update({"b_2.history": "RUN |1 APK_MIRROR=http://192.168.77.7:3143/alpine x", "b_2.config": CLEAN_CONFIG})  # lab-string-ok: synthetic private address the masking test needs
    rc, out = run(two, "a:1", "b:2")
    check(rc != 0 and "b:2" in out, f"a private address in the second image passes ({rc}): {out}")
    rc, out = run(image(CLEAN_HISTORY, CLEAN_CONFIG), "a:1", "missing:1")
    check(rc != 0 and "missing:1" in out, f"an image docker cannot read passes ({rc}): {out}")
    rc, out = run(image(CLEAN_HISTORY, CLEAN_CONFIG))
    check(rc != 0 and "usage" in out, f"no image passes ({rc}): {out}")
    v2_cases()
    wiring_cases()
    publish_cases()
    for f in failures:
        print("FAIL:", f)
    print(f"{len(failures)} failure(s)")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
