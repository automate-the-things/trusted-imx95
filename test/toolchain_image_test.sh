#!/usr/bin/env bash
# ci.yml v1.77's toolchain image cache on github.com: toolchain-image.yml,
# the pull steps in ci.yml and scripts/ci-image-cache.sh v5, checked by the
# template's own tests, copied unchanged to test/testdata/toolchain-image-tests.py
# from handbook commit ebe5a6f. That script reads ci.yml, toolchain-image.yml
# and ci-image-cache.sh from the parent of its own directory, so it runs here
# on a copy laid out that way.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay="$TMP_ROOT/toolchain-image"
mkdir -p "$lay/testdata"
cp "$ROOT/.github/workflows/ci.yml" "$lay/ci.yml"
cp "$ROOT/.github/workflows/toolchain-image.yml" "$lay/toolchain-image.yml"
cp "$ROOT/scripts/ci-image-cache.sh" "$lay/ci-image-cache.sh"
cp "$ROOT/test/testdata/toolchain-image-tests.py" "$lay/testdata/"

run python3 -I -B "$lay/testdata/toolchain-image-tests.py"
check "toolchain-image: the v1.77 toolchain image cache passes the template's tests" 0

# The build steps' conditions (lint, coverage, lint-gates; local fix 4) per event: a
# cache hit skips the build on a pull request only. On a push, merge_group,
# schedule or dispatch run the step runs and records the pulled ID.
run python3 -I - "$ROOT/.github/workflows/ci.yml" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
conds = re.findall(r"\n      - name: Build the toolchain image\n        if: \$\{\{ (.*) \}\}   # v1\.77\n", text)
def ev(expr, event, hit, probe):
    py = (expr.replace("steps.tcache.outputs.hit", "hit").replace("steps.probe.outputs.has_target", "probe")
              .replace("github.event_name", "event").replace("!startsWith(", " not startsWith(")
              .replace("&&", " and ").replace("||", " or "))
    return eval(py, {"__builtins__": {}}, {"hit": hit, "probe": probe, "event": event,
                                          "startsWith": lambda a, b: a.startswith(b)})
bad = []
for c in conds:
    for event in ("push", "merge_group", "schedule", "workflow_dispatch", "pull_request", "pull_request_target"):
        for hit in ("true", "false", ""):
            want = hit != "true" or not event.startswith("pull_request")
            if ev(c, event, hit, "true") != want:
                bad.append(f"{c}: {event} hit={hit!r}")
            if "probe" in c and ev(c, event, hit, "false"):
                bad.append(f"{c}: {event} hit={hit!r} without the target")
print(f"conds={len(conds)} bad={bad}")
sys.exit(0 if len(conds) == 3 and not bad else 1)
PY
check "toolchain-image: the three build steps run on push, merge_group, schedule and dispatch, hit or not, and skip on a pull request's hit only" 0 "conds=3 bad=[]"

# scripts/ci-image-cache.sh pull on github.com, against stub make, curl and
# docker: a trusted run (push, merge_group) never takes the daemon's tag; it
# pulls by digest and records TOOLCHAIN_VERIFIED_ID. A pull request takes the
# daemon's tag, or pulls, tags and untags with no ID recorded.
sb="$TMP_ROOT/ghcrbin"
mkdir -p "$sb"
cat > "$sb/make" <<'SH'
#!/bin/sh
echo trusted-imx95-toolchain:abc123
SH
cat > "$sb/curl" <<'SH'
#!/bin/sh
cat >/dev/null
case "$*" in
  *"/token?scope=repository:o/r/toolchain:pull"*) printf '{"token":"%s"}\n' "$STUB_REG" ;;
  *"/v2/o/r/toolchain/manifests/abc123-main"*) printf 'HTTP/2 200\r\ndocker-content-digest: sha256:%s\r\n\r\n' "$STUB_DIGEST" ;;
  *) exit 22 ;;
esac
SH
cat > "$sb/docker" <<'SH'
#!/bin/sh
echo "$*" >> "$STUB_LOG"
case "$*" in
  "image inspect -f {{.Id}} ghcr.io/o/r/toolchain@sha256:"*) echo "sha256:$STUB_ID" ;;
  "image inspect -f {{.Id}} trusted-imx95-toolchain:abc123") [ "$STUB_HAS" = 1 ] && echo "sha256:$STUB_HELD" ;;
  login*) cat >/dev/null ;;
esac
SH
chmod +x "$sb/make" "$sb/curl" "$sb/docker"
hex() { python3 -I -c 'import secrets; print(secrets.token_hex(32))'; }
digest=$(hex)
imgid=$(hex)
ghcr_pull() { # <event> <daemon holds the tag: 0|1>
	: > "$TMP_ROOT/ghcr.log"
	: > "$TMP_ROOT/ghcr.env"
	run env PATH="$sb:$PATH" GITHUB_SERVER_URL=https://github.com GITHUB_REPOSITORY=O/R \
		GITHUB_EVENT_NAME="$1" GITHUB_ENV="$TMP_ROOT/ghcr.env" GHCR_TOKEN="$(hex)" STUB_REG="$(hex)" \
		STUB_DIGEST="$digest" STUB_ID="$imgid" STUB_HAS="$2" STUB_HELD="$(hex)" STUB_LOG="$TMP_ROOT/ghcr.log" \
		bash "$ROOT/scripts/ci-image-cache.sh" pull
}
for e in push merge_group; do
	ghcr_pull "$e" 1
	if [ "$RC" = 0 ] && grep -qx "pull -q ghcr.io/o/r/toolchain@sha256:$digest" "$TMP_ROOT/ghcr.log" &&
		grep -qx "TOOLCHAIN_VERIFIED_ID=sha256:$imgid" "$TMP_ROOT/ghcr.env" &&
		! grep -q "^image rm" "$TMP_ROOT/ghcr.log"; then
		pass "ci-image-cache ghcr pull, $e: the daemon's tag is not taken; the image is pulled by digest and its ID recorded"
	else
		fail "ci-image-cache ghcr pull, $e: the daemon's tag is not taken; the image is pulled by digest and its ID recorded" "rc=$RC $OUT"
	fi
done
ghcr_pull pull_request 1
if [ "$RC" = 0 ] && ! grep -q "^pull" "$TMP_ROOT/ghcr.log" && [ ! -s "$TMP_ROOT/ghcr.env" ]; then
	pass "ci-image-cache ghcr pull, pull_request: the daemon's tag is taken, nothing pulled or recorded"
else
	fail "ci-image-cache ghcr pull, pull_request: the daemon's tag is taken, nothing pulled or recorded" "rc=$RC $OUT"
fi
ghcr_pull pull_request 0
if [ "$RC" = 0 ] && grep -qx "pull -q ghcr.io/o/r/toolchain@sha256:$digest" "$TMP_ROOT/ghcr.log" &&
	grep -qx "tag ghcr.io/o/r/toolchain@sha256:$digest trusted-imx95-toolchain:abc123" "$TMP_ROOT/ghcr.log" &&
	grep -qx "image rm ghcr.io/o/r/toolchain@sha256:$digest" "$TMP_ROOT/ghcr.log" && [ ! -s "$TMP_ROOT/ghcr.env" ]; then
	pass "ci-image-cache ghcr pull, pull_request without the tag: pulled by digest, tagged, untagged, no ID recorded"
else
	fail "ci-image-cache ghcr pull, pull_request without the tag: pulled by digest, tagged, untagged, no ID recorded" "rc=$RC $OUT"
fi
STUB_DIGEST_SAVE=$digest
digest=short
ghcr_pull push 0
check "ci-image-cache ghcr pull, push: a malformed digest exits 1 and the job builds" 1 "the job builds"
digest=$STUB_DIGEST_SAVE

finish
