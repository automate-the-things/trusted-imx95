#!/usr/bin/env bash
# The template's helper scripts (ci-template v1.54, #159), run by the
# template's own tests, copied unchanged to test/testdata/. The tests find the
# scripts and ci.yml beside their own testdata/ directory, so they run on a
# copy laid out that way. ci-image-history-tests.py is the template's except
# its publish fixtures and cases (#159, #178): they run ci-image-cache.sh v5's
# github.com publish on stubs (main only, the trivy image gate on the saved
# archive and the history check before its one docker tag and push) and read
# the order of the forge publish, whose behaviour test/ci_publish_test.sh holds.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

lay="$TMP_ROOT/ci-helpers"
mkdir -p "$lay/testdata"
cp "$ROOT/.github/workflows/ci.yml" "$lay/ci.yml"
cp "$ROOT/.github/workflows/scans.yml" "$lay/scans.yml"
cp "$ROOT/scripts/ci-mask-lan.sh" "$ROOT/scripts/ci-image-history.sh" \
  "$ROOT/scripts/ci-image-cache.sh" "$ROOT/scripts/in-toolchain-image.sh" "$lay/"
cp "$ROOT/test/testdata/ci-mask-lan-tests.py" \
  "$ROOT/test/testdata/ci-image-history-tests.py" "$lay/testdata/"

run python3 -I "$lay/testdata/ci-mask-lan-tests.py"
check "ci-mask-lan: the template's tests pass" 0
# The ci-image-history wiring cases parse ci.yml with PyYAML (py3-yaml in the
# toolchain image). In CI (CI or GITHUB_ACTIONS is true) a missing PyYAML
# fails; elsewhere, outside the toolchain image, the suite is skipped with a
# named line. With PyYAML present the suite always runs and must pass. Only
# absence skips: the probe exits 3 only when the import raises
# ModuleNotFoundError for yaml itself; any other status (a broken PyYAML, a
# missing module PyYAML imports, an interpreter that fails) fails in and
# outside CI, with the probe's stderr.
yaml_probe='import sys
try:
    import yaml  # noqa: F401
except ModuleNotFoundError as e:
    if e.name != "yaml":
        raise
    sys.exit(3)'
history_suite() {
  local rc=0 err
  err=$(python3 -I -c "$yaml_probe" 2>&1 >/dev/null) || rc=$?
  if [ "$rc" -eq 0 ]; then
    run python3 -I "$lay/testdata/ci-image-history-tests.py"
    check "ci-image-history: the tests pass" 0 "0 failure(s)"
  elif [ "$rc" -ne 3 ]; then
    fail "ci-image-history: the PyYAML probe failed (exit $rc)" "${err//$'\n'/$'\n'     }"
  elif [ "${CI:-}" = true ] || [ "${GITHUB_ACTIONS:-}" = true ]; then
    run python3 -I -c "$yaml_probe"
    check "ci-image-history: PyYAML is installed" 0
  else
    echo "skip ci-image-history: PyYAML is not installed (required when CI is true)"
  fi
}
history_suite

# The suite against a python3 whose `import yaml` fails in-process. The stub
# runs any `python3 -I -c <code>` as the real interpreter running fault.py,
# which puts a sys.meta_path finder first and then runs <code>, so the probe's
# own logic meets the fault ($YAML_FAULT):
#   absent  ModuleNotFoundError for yaml itself (PyYAML is not installed)
#   broken  ImportError raised while importing yaml (a broken PyYAML)
#   dep     ModuleNotFoundError for a module yaml imports, not for yaml
#   exit127 the interpreter exits 127 before running the code
fake="$TMP_ROOT/fake-python"
mkdir -p "$fake"
real_py=$(command -v python3)
cat >"$fake/fault.py" <<'PY'
import sys

fault, code = sys.argv[1], sys.argv[2]
sys.argv[1:] = []
sys.argv[0] = "-c"


class Fault:
    def find_spec(self, name, path=None, target=None):
        if name != "yaml":
            return None
        if fault == "absent":
            raise ModuleNotFoundError("No module named 'yaml'", name="yaml")
        if fault == "dep":
            raise ModuleNotFoundError("No module named '_yaml'", name="_yaml")
        raise ImportError("cannot import name 'CParser' from 'yaml'", name="yaml")


sys.meta_path.insert(0, Fault())
exec(compile(code, "<string>", "exec"), {"__name__": "__main__"})
PY
# Unquoted heredoc: it must expand the real interpreter's path and $fake.
cat >"$fake/python3" <<SH
#!/bin/sh
if [ "\$1" = -I ] && [ "\$2" = -c ]; then
  [ "\$YAML_FAULT" != exit127 ] || exit 127
  exec "$real_py" -I "$fake/fault.py" "\$YAML_FAULT" "\$3"
fi
exec "$real_py" "\$@"
SH
chmod +x "$fake/python3"
history_case() { # <fault> <CI value> [<GITHUB_ACTIONS value>]; runs in run's subshell
  export YAML_FAULT=$1
  PATH="$fake:$PATH" CI=$2 GITHUB_ACTIONS=${3:-""} FAILS=0
  history_suite
  echo "fails=$FAILS"
}
run history_case absent ""
check "ci-image-history: without PyYAML, outside CI, the suite is skipped with a named line" 0 \
  "skip ci-image-history: PyYAML is not installed (required when CI is true)" "fails=0"
run history_case absent true
check "ci-image-history: without PyYAML, CI=true fails" 0 \
  "FAIL ci-image-history: PyYAML is installed" "fails=1"
run history_case absent "" true
check "ci-image-history: without PyYAML, GITHUB_ACTIONS=true fails" 0 \
  "FAIL ci-image-history: PyYAML is installed" "fails=1"
run history_case broken ""
check "ci-image-history: a broken PyYAML, outside CI, fails with the probe's error" 0 \
  "FAIL ci-image-history: the PyYAML probe failed (exit 1)" "ImportError: cannot import name 'CParser'" "fails=1"
run history_case broken true
check "ci-image-history: a broken PyYAML, CI=true, fails with the probe's error" 0 \
  "FAIL ci-image-history: the PyYAML probe failed (exit 1)" "ImportError: cannot import name 'CParser'" "fails=1"
run history_case dep ""
check "ci-image-history: a module PyYAML imports is missing, outside CI, fails" 0 \
  "FAIL ci-image-history: the PyYAML probe failed (exit 1)" "No module named '_yaml'" "fails=1"
run history_case exit127 ""
check "ci-image-history: a probe that exits 127, outside CI, fails" 0 \
  "FAIL ci-image-history: the PyYAML probe failed (exit 127)" "fails=1"

# The scripts themselves, run through bash and sh on PATH (check-script-tests
# counts a script tested only so). docker and go are stubs.
stubs="$TMP_ROOT/stubs"
mkdir -p "$stubs"
cat >"$stubs/docker" <<'EOF'
#!/bin/sh
case $1 in
history) printf '%s\n' "${STUB_HISTORY:-/bin/sh -c apk add curl}" ;;
image) printf '%s\n' "${STUB_CONFIG:-{\"Env\":[\"PATH=/usr/bin\"]\}}" ;;
esac
EOF
cat >"$stubs/go" <<'EOF'
#!/bin/sh
echo p/a.go
if [ "${STUB_GO_SAME:-}" = 1 ]; then exit 0; fi
case "$*" in
*"-tags a b"*) echo p/ab.go ;;
esac
EOF
chmod +x "$stubs/docker" "$stubs/go"

# ci-mask-lan.sh
run env -i PATH="$PATH" bash "$ROOT/scripts/ci-mask-lan.sh"
check "ci-mask-lan.sh: no registry or cache variable masks nothing" 0
if [ -z "$OUT" ]; then
	pass "ci-mask-lan.sh: prints nothing for an empty environment"
else
	fail "ci-mask-lan.sh: prints nothing for an empty environment" "$OUT"
fi
LAN_IP=10.11.12.13  # lab-string-ok: synthetic private address the masking test needs
run env -i PATH="$PATH" DEVCACHE_GOPROXY="http://$LAN_IP:8080/go" \
	CI_IMAGE_REGISTRY=registry.internal:5000 GOPROXY="https://proxy.golang.org,direct" \
	bash "$ROOT/scripts/ci-mask-lan.sh"
check "ci-mask-lan.sh: an internal address and host name are masked" 0 \
	"::add-mask::http://$LAN_IP:8080/go" "::add-mask::$LAN_IP:8080" \
	"::add-mask::$LAN_IP" "::add-mask::registry.internal"
if [[ "$OUT" != *proxy.golang.org* ]]; then
	pass "ci-mask-lan.sh: a public host is left"
else
	fail "ci-mask-lan.sh: a public host is left" "$OUT"
fi

# ci-mask-lan.sh classifies the canonical host name (lower case, one trailing root
# dot), and fails closed on a host it cannot classify (Codex security P1 at verify 15;
# a local change to the template file). Each case masks the spelling that appears later.
masklan() { run env -i PATH="$PATH" "$@" bash "$ROOT/scripts/ci-mask-lan.sh"; }
masklan GITHUB_SERVER_URL=https://FORGE.CORP:3000
check "ci-mask-lan.sh: an upper-case internal host is masked as written and canonically" 0 \
	"::add-mask::https://FORGE.CORP:3000" "::add-mask::FORGE.CORP:3000" \
	"::add-mask::FORGE.CORP" "::add-mask::forge.corp" "::add-mask::forge.corp:3000"
masklan GITHUB_SERVER_URL=https://forge.corp.:3000
check "ci-mask-lan.sh: a trailing-dot internal host is masked as written and canonically" 0 \
	"::add-mask::https://forge.corp.:3000" "::add-mask::forge.corp.:3000" \
	"::add-mask::forge.corp." "::add-mask::forge.corp" "::add-mask::forge.corp:3000"
masklan GITHUB_SERVER_URL=https://Forge.Corp.
check "ci-mask-lan.sh: a mixed-case trailing-dot host with no port is masked" 0 \
	"::add-mask::https://Forge.Corp." "::add-mask::Forge.Corp." "::add-mask::forge.corp"
masklan CI_REGISTRY=https://user:secret@Registry.Example.
check "ci-mask-lan.sh: a userinfo URL fails closed, userinfo included" 0 \
	"::add-mask::https://user:secret@Registry.Example." "::add-mask::user:secret" \
	"::add-mask::Registry.Example." "::add-mask::registry.example"
masklan GITHUB_SERVER_URL='https://[fd00::1]:3000'
check "ci-mask-lan.sh: a bracketed IPv6 host fails closed" 0 \
	"::add-mask::https://[fd00::1]:3000" "::add-mask::[fd00::1]:3000" "::add-mask::[fd00::1]"
masklan GITHUB_SERVER_URL='https://'
check "ci-mask-lan.sh: an empty host fails closed" 0 "::add-mask::https://"
masklan GITHUB_SERVER_URL='https://bad_host!x.example'
check "ci-mask-lan.sh: an unparseable host fails closed" 0 "::add-mask::https://bad_host!x.example"
masklan GITHUB_SERVER_URL=https://GitHub.Com.
if [ -z "$OUT" ]; then
	pass "ci-mask-lan.sh: a public host in any case, with a trailing dot, is left"
else
	fail "ci-mask-lan.sh: a public host in any case, with a trailing dot, is left" "$OUT"
fi

# ci-image-history.sh
run env PATH="$stubs:$PATH" bash "$ROOT/scripts/ci-image-history.sh"
check "ci-image-history.sh: no image is a usage error" 2 "usage:"
run env PATH="$stubs:$PATH" bash "$ROOT/scripts/ci-image-history.sh" img:1
check "ci-image-history.sh: a clean image passes" 0
HIST_IP=10.1.2.3  # lab-string-ok: synthetic private address the masking test needs
run env PATH="$stubs:$PATH" STUB_HISTORY="ARG X=http://$HIST_IP:8080" \
	bash "$ROOT/scripts/ci-image-history.sh" img:1
check "ci-image-history.sh: a private address in the history fails" 1 \
	"history entry 1 carries a private address"
if [[ "$OUT" != *"$HIST_IP"* ]]; then
	pass "ci-image-history.sh: the address is never printed"
else
	fail "ci-image-history.sh: the address is never printed" "$OUT"
fi
CONF_IP=192.168.0.5  # lab-string-ok: synthetic private address the masking test needs
run env PATH="$stubs:$PATH" STUB_CONFIG="{\"Env\":[\"P=$CONF_IP\"]}" \
	bash "$ROOT/scripts/ci-image-history.sh" img:1
check "ci-image-history.sh: a private address in the config fails" 1 "its config"

# assert-build-tags.sh
run env PATH="$stubs:$PATH" GO_BUILD_TAGS= sh "$ROOT/scripts/assert-build-tags.sh"
check "assert-build-tags.sh: no tags asserts nothing" 0 "nothing to assert"
run env PATH="$stubs:$PATH" GO_BUILD_TAGS="a b" sh "$ROOT/scripts/assert-build-tags.sh"
check "assert-build-tags.sh: tags that select code pass" 0 "every declared tag selects code"
run env PATH="$stubs:$PATH" GO_BUILD_TAGS="a b" STUB_GO_SAME=1 \
	sh "$ROOT/scripts/assert-build-tags.sh"
check "assert-build-tags.sh: tags that change nothing fail" 1 "changed nothing"

finish
