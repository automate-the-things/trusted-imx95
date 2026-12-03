# shellcheck shell=sh disable=SC2034
# The one pin file, read by fetch-tools.sh, the Makefile and deps-check.sh: plain NAME=value lines.
# Per tool: <TOOL>_VERSION, _REPO, _URL (linux amd64 asset), _SHA256, and optional single-quoted _HOLD reason for a pin held behind the latest release.

ALPINE_VERSION=3.24.4
ALPINE_DIGEST=sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf

# The secure-world stage's glibc base (python:<version>-slim-bookworm, glibc 2.36),
# the Debian snapshot its packages come from, and uv from its manylinux wheel.
# Changing one means changing the Dockerfile's ARG defaults to match.
SW_PYTHON_VERSION=3.13
SW_PYTHON_DIGEST=sha256:a5a7017efc5969e00ae2b91c8eb0631049a569652aa4ffc4501769049ae45c72
SW_DEBIAN_SNAPSHOT=20261122T000000Z
SW_UV_VERSION=0.13.9
SW_UV_SHA256=d7f459fe4fd247d830351c75686d3996ace3c6f3f728eb0e85a30b7ada0cef19

SHELLCHECK_VERSION=0.11.0
SHELLCHECK_REPO=koalaman/shellcheck
SHELLCHECK_URL=https://github.com/koalaman/shellcheck/releases/download/v0.11.0/shellcheck-v0.11.0.linux.x86_64.tar.gz
SHELLCHECK_SHA256=b7af85e41cc99489dcc21d66c6d5f3685138f06d34651e6d34b42ec6d54fe6f6
SHELLCHECK_HOLD=

ACTIONLINT_VERSION=1.7.12
ACTIONLINT_REPO=rhysd/actionlint
ACTIONLINT_URL=https://github.com/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz
ACTIONLINT_SHA256=8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8
ACTIONLINT_HOLD=

GITLEAKS_VERSION=8.30.1
GITLEAKS_REPO=gitleaks/gitleaks
GITLEAKS_URL=https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz
GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
GITLEAKS_HOLD=

TRIVY_VERSION=0.77.0
TRIVY_REPO=aquasecurity/trivy
TRIVY_URL=https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz
TRIVY_SHA256=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
TRIVY_HOLD=

# gosec has no release binary here: the Dockerfile's gosec stage builds it from
# source on the Go image below (GO_VERSION-alpine<ALPINE_VERSION major.minor>@GO_DIGEST),
# in a throwaway module whose one `go get` takes gosec at GOSEC_VERSION and
# raises golang.org/x/net to GOSEC_XNET_VERSION (v2.30.0's go.mod names v0.61.0).
# The _SUM values are the sum.golang.org h1: module sums go.sum must hold;
# GOSEC_COMMIT is the commit the GOSEC_VERSION tag names. test/pins_check_test.sh
# holds gosec at 2.30.0 and x/net at v0.63.0 or later. Changing one means
# changing the Dockerfile's ARG defaults to match (`make build` checks).
GO_VERSION=1.27.4
GO_DIGEST=sha256:70bd7ddea8b6cbe5d6943cde279d6b67feb10cc924fb9100d1d8757c1575b280
GOSEC_VERSION=2.30.0
GOSEC_REPO=securego/gosec
GOSEC_COMMIT=5eb1d104ef85ff2c905c877eb600e8c1dee33a22
GOSEC_SUM=h1:67aF6LHa7SAL6QEc4es857GrXTT50gUqmrl0XPhtDx0=
GOSEC_XNET_VERSION=v0.63.0
GOSEC_XNET_SUM=h1:HCoTmNh9EpD1PpK8gBNFY4gcTY4N+KQEO8ylfIKqFJ0=

# The tools deps-check compares with their latest release, comma separated.
PINNED_TOOLS=SHELLCHECK,ACTIONLINT,GITLEAKS,TRIVY
