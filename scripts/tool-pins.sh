# shellcheck shell=sh disable=SC2034
# The one pin file, read by fetch-tools.sh, go-tools-build.sh, the Makefile and deps-check.sh: plain NAME=value lines.
# Per release-binary tool (PINNED_TOOLS): <TOOL>_VERSION, _REPO, _URL (linux amd64 asset), _SHA256, and optional single-quoted _HOLD reason for a pin held behind the latest release.

ALPINE_VERSION=3.25.0
ALPINE_DIGEST=sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc

# The secure-world stage's glibc base (python:<version>-slim-bookworm, glibc 2.36),
# the Debian snapshot its packages come from, and uv from its manylinux wheel.
# Changing one means changing the Dockerfile's ARG defaults to match.
SW_PYTHON_VERSION=3.13
SW_PYTHON_DIGEST=sha256:a5a7017efc5969e00ae2b91c8eb0631049a569652aa4ffc4501769049ae45c72
SW_DEBIAN_SNAPSHOT=20261122T000000Z
SW_UV_VERSION=0.13.9
SW_UV_SHA256=d7f459fe4fd247d830351c75686d3996ace3c6f3f728eb0e85a30b7ada0cef19

SHELLCHECK_VERSION=0.12.0
SHELLCHECK_REPO=koalaman/shellcheck
SHELLCHECK_URL=https://github.com/koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.linux.x86_64.tar.gz
SHELLCHECK_SHA256=11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e
SHELLCHECK_HOLD=

# gosec has no release binary here: the Dockerfile's gosec stage builds it from
# source on the Go image below (GO_VERSION-alpine<ALPINE_VERSION major.minor>@GO_DIGEST),
# in a throwaway module whose one `go get` takes gosec at GOSEC_VERSION and
# raises golang.org/x/net to GOSEC_XNET_VERSION (v2.30.0's go.mod names v0.61.0).
# The _SUM values are the sum.golang.org h1: module sums go.sum must hold;
# GOSEC_COMMIT is the commit the GOSEC_VERSION tag names. test/pins_check_test.sh
# holds gosec at 2.30.0 and x/net at v0.64.0 or later. Changing one means
# changing the Dockerfile's ARG defaults to match (`make build` checks).
GO_VERSION=1.27.5
GO_DIGEST=sha256:116c17d8c68fa18fe4d06e6701246279c4640780f2b45d91282fa33b3bc8e3b1
GOSEC_VERSION=2.30.0
GOSEC_REPO=securego/gosec
GOSEC_COMMIT=5eb1d104ef85ff2c905c877eb600e8c1dee33a22
GOSEC_SUM=h1:67aF6LHa7SAL6QEc4es857GrXTT50gUqmrl0XPhtDx0=
GOSEC_XNET_VERSION=v0.64.0
GOSEC_XNET_SUM=h1:53ifrhEzp+ONK30skBCpjs0ucZyn/eIpWUhqQQjrFNM=

# actionlint, gitleaks and trivy have no release binary here either: their release
# binaries carry a Go standard library with fixed CVEs, which the toolchain
# image's trivy scan refuses. scripts/go-tools-build.sh builds them from source
# on the same Go (the Dockerfile's go-tools stage; `make tools` with the Go on
# PATH). Per tool: <TOOL>_VERSION (the tag without its v), _REPO, _COMMIT (the
# commit the tag names), _SUM (the sum.golang.org h1: sum of the tool's module)
# and _HOLD as above. A dependency raised over the tool's go.mod, to a version
# that fixes a HIGH or CRITICAL CVE, is <TOOL>_<DEP>_VERSION and _SUM; the
# module path is in go-tools-build.sh. gitleaks's module is
# github.com/zricethezav/gitleaks/v8, released from GITLEAKS_REPO.
ACTIONLINT_VERSION=1.7.12
ACTIONLINT_REPO=rhysd/actionlint
ACTIONLINT_COMMIT=914e7df21a07ef503a81201c76d2b11c789d3fca
ACTIONLINT_SUM=h1:vQ4GeJN86C0QH+gTUQcs8McmK62OLT3kmakPMtEWYnY=
ACTIONLINT_HOLD=

GITLEAKS_VERSION=8.30.1
GITLEAKS_REPO=gitleaks/gitleaks
GITLEAKS_COMMIT=83d9cd684c87d95d656c1458ef04895a7f1cbd8e
GITLEAKS_SUM=h1:PmEvCfVI7ti9dV3s5aMZUY7sS2GxRvG3yzih7E+cS3w=
GITLEAKS_HOLD=
# 8.30.1's go.mod names compress v1.17.11, x/crypto v0.35.0 and x/text v0.22.0.
GITLEAKS_COMPRESS_VERSION=v1.20.5
GITLEAKS_COMPRESS_SUM=h1:rJj5VjH4xQxbnLphg6eqUcDxRFCw1jpMdDY9qXlrwSs=
GITLEAKS_XCRYPTO_VERSION=v0.55.0
GITLEAKS_XCRYPTO_SUM=h1:+KWHjbgOaAQ66dh/YlkZKHlz9ZUlq61AFirAR9ntP8M=
GITLEAKS_XTEXT_VERSION=v0.41.0
GITLEAKS_XTEXT_SUM=h1:vz/seA0lnX87Othu2f/0L24RcgrXD9/YFTSuGjj3rH8=

# trivy's module is github.com/aquasecurity/trivy, built as cmd/trivy with the
# version its release binaries print (pkg/version/app.ver).
TRIVY_VERSION=0.77.0
TRIVY_REPO=aquasecurity/trivy
TRIVY_COMMIT=4443afacf0ed5869ea54462418ba06d9aaecdc0d
TRIVY_SUM=h1:B3EW+sy125g++U1Qp6L4WUd1Yw4JKMM1KI7hQxH+oIA=
TRIVY_HOLD=
# 0.77.0's go.mod names x/net v0.62.0.
TRIVY_XNET_VERSION=v0.64.0
TRIVY_XNET_SUM=h1:53ifrhEzp+ONK30skBCpjs0ucZyn/eIpWUhqQQjrFNM=

# The tools deps-check compares with their latest release, comma separated:
# PINNED_TOOLS (release binaries, fetch-tools.sh) and SOURCE_TOOLS (built from
# source, go-tools-build.sh).
PINNED_TOOLS=SHELLCHECK
SOURCE_TOOLS=ACTIONLINT,GITLEAKS,TRIVY
