# Dependency updates

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

How a pin moves on `row/178-maintenance`, the standing maintenance branch. It applies to a dependabot bump, a `deps/*` branch and a manual one. Every step is offline except where it says so.

## Two checks, two questions

- `make pins-check` (`scripts/pins-check.sh`, also run by `make build`) says whether a pin is **well formed**: the tool entries of `scripts/tool-pins.sh`, the two requirements files, and the workflow action pins. It needs no network and no pip.
- `make deps-check` (`scripts/deps-check.sh`) says whether a pin is **behind** the latest release. It needs the network, so it is not part of `make build` or `make test`. A pin with a `<TOOL>_HOLD` reason is reported, not failed. See [What `make deps-check` reports](#what-make-deps-check-reports).

Read `make pins-report` (`scripts/pins-report.sh`) before the network `make deps-check`: it prints, from the files in the tree only, every tool with its version, repo, release tag (`v<VERSION> (src)` for a tool built from source) and `_HOLD` reason, the Alpine, Python, uv and Debian snapshot pins, the requirement count of each requirements file, and every workflow action as `owner/repo@<12 hex> # <tag>`. It does not print the Go and gosec pins, nor the dependency pins of a source tool. It reports and does not judge; it exits 1 only when a file is missing.

`make build` and `make pins-check` also run `scripts/pins-drift-check.sh` (rule j): every `python:<ver>-slim` and `alpine:<ver>` restated in `docs/**/*.md`, `scripts/` and `test/` must agree with `SW_PYTHON_VERSION` and `ALPINE_VERSION` (a dotted prefix such as `alpine:3.25` agrees). It fails naming file, line and the pin, so after moving one of those two pins, fix the prose it names. The script lists its few excluded files by name. It does not check them, so look at those files by hand. `test/pins_drift_check_test.sh` is one of them; it reads the current versions from the pin file and needs no change.

A bump is done when `make pins-check` passes and `make deps-check` prints `OK` for the pin (or `HELD`, when the pin carries a `_HOLD` reason).

Every bump also moves the pin's row in `sbom/pin-licences.txt`: read the licence file at the new value, then change the row. `make pin-licences-check` fails while a pin and its row disagree. This holds for every kind of pin below, and for a pin in a lock file (`boot-container/inputs.lock`, `secure-world/bsp.lock`, `system-manager/sm.lock`, `secure-key-handling/ele-lib.lock` and `platform-image/manifest.lock`), in the xkmsd recipe or in `scripts/platform-image-hosttools.sh`. `SW_DEBIAN_SNAPSHOT` has no row. See [the licences of the pins](../sbom/README.md) and [Lock files and other pins moved by hand](#lock-files-and-other-pins-moved-by-hand).

### What `make deps-check` reports

- It compares the tools of `PINNED_TOOLS` and `SOURCE_TOOLS`, the Alpine base, the packages of `scripts/ahab/requirements.txt` and the workflow actions. It does not compare the Go, gosec, Python, uv or Debian snapshot pins, the dependency pins of a source tool (such as `TRIVY_XNET`), `scripts/ahab/build-requirements.txt`, or any pin under [Lock files and other pins moved by hand](#lock-files-and-other-pins-moved-by-hand); look those up by hand.
- A newer release fails the check once it is 7 days old. A younger one prints `REPORT`.
- A hold works for a tool (`<TOOL>_HOLD`) and for Alpine (`ALPINE_HOLD`, which you add to the pin file when you need it). A Python package or a workflow action cannot be held.
- A Python pin whose newer release another package of the closure excludes prints `CAPPED` and does not fail.
- A GitHub release lookup that gets HTTP 403, 429, 5xx or no reply is tried 3 times, with less than a minute of waiting in all. If it still cannot be read, the pin "could not be checked": a warning on a `pull_request`, `pull_request_target` or `merge_group` run, a failure on every other run.
- `scripts/deps-check.sh --fetch <dir>` writes the latest release of each tool and action to files. A run with `DEPS_RELEASES_DIR=<dir>` reads them instead of GitHub and fails when one is missing. The Alpine and Python lookups stay live.
- `GITHUB_TOKEN`, or `GH_TOKEN` when the first is empty, is optional. The GitHub lookups use it for a higher rate limit. When GitHub refuses the token, the lookup is tried again without it, unless the refusal is the rate limit.
- `DEPS_REQUIREMENTS` names the requirements file and `DEPS_WORKFLOWS` the workflow directory. `make deps-check` sets both. When you run `scripts/deps-check.sh` yourself without them, the Python packages and the workflow actions are not compared. `--fetch` reads `.github/workflows` when `DEPS_WORKFLOWS` is unset.

## A tool in `scripts/tool-pins.sh`

The pin file names two kinds of tool, and gosec, which has [its own steps](#go-and-gosec):

- `PINNED_TOOLS`, the release binaries `scripts/fetch-tools.sh` downloads and checks by SHA-256: SHELLCHECK. Steps 1 to 4 below.
- `SOURCE_TOOLS`, the Go tools `scripts/go-tools-build.sh` builds from source with the pinned Go (`GO_VERSION`, `GO_DIGEST`): ACTIONLINT, GITLEAKS and TRIVY. See [A tool built from source](#a-tool-built-from-source). Their release binaries are linked with older Go releases and dependencies that the toolchain image scan reports.

1. Set `<TOOL>_VERSION` to the new release.
2. Set `<TOOL>_URL` to the linux amd64 release asset of that version. It keeps the `/<TOOL>_REPO/releases/download/` form and carries the release tag of `<TOOL>_VERSION` (with or without a leading `v`).
3. Set `<TOOL>_SHA256` to the digest in the checksum file the release itself publishes, never one computed from a download of unknown origin. It is 64 lowercase hex.
4. If the new release is not adopted, keep the old pin and put the reason in `<TOOL>_HOLD`, single-quoted; leave it empty otherwise. `<TOOL>_HOLD` must stay defined.
5. For the Alpine, Python and uv pins (`ALPINE_VERSION`, `ALPINE_DIGEST`, `SW_PYTHON_VERSION`, `SW_PYTHON_DIGEST`, `SW_UV_VERSION`, `SW_UV_SHA256`) and for `SW_DEBIAN_SNAPSHOT`, change the matching `ARG` lines of the Dockerfile (`build/docker/devcontainer/Dockerfile`) in the same commit: `make build` fails when the Dockerfile lacks the `ARG ALPINE_IMAGE=`, `ARG SW_IMAGE=`, `ARG SW_DEBIAN_SNAPSHOT=`, `ARG SW_UV_VERSION=` or `ARG SW_UV_SHA256=` line the pin file implies. The same holds for the Go and gosec lines, [below](#go-and-gosec). A base image digest is `sha256:` plus 64 hex; the snapshot is `YYYYMMDDTHHMMSSZ`.
6. Move the row of the tool or the base image in `sbom/pin-licences.txt`. The row of a base image holds the whole `ARG` value.
7. Run, in order: `make pins-check`, `make pin-licences-check`, `make build`, `make lint`, `make test`.

A new tool also needs its name in `PINNED_TOOLS`, or in `SOURCE_TOOLS` when it is built from source. Add its `fetch` line to `scripts/fetch-tools.sh`, or its `build` line to `scripts/go-tools-build.sh`; without that line the tool is pinned but not installed. `make pins-check` fails (rule f) on a `_URL` whose tool is not in `PINNED_TOOLS`, because `make deps-check` would never compare it.

## A tool built from source

ACTIONLINT, GITLEAKS and TRIVY (`SOURCE_TOOLS`) are built in the Dockerfile's `go-tools` stage, on the same Go image as gosec, by `scripts/go-tools-build.sh`; `make tools` runs the same script on the host (it needs Go). Each tool is built in a throwaway module with `GOTOOLCHAIN=local`, `CGO_ENABLED=0` and `-trimpath`. The build fails unless `go.sum` holds every pinned module sum and the built binary records every pinned module at its version and sum (`go version -m`).

1. Set `<TOOL>_VERSION` to the new release, without a leading `v`, and `<TOOL>_COMMIT` to the commit its tag names in `<TOOL>_REPO` (40 lowercase hex).
2. Set `<TOOL>_SUM` to the module's `h1:` sum: the line for `<module> v<TOOL>_VERSION` in the `go.sum` that `go get <module>@v<TOOL>_VERSION` writes in an empty module, checked against the public Go checksum database.
3. Build the binary and scan it at the severities the toolchain image scan refuses (`trivy rootfs --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed` on a directory holding it). For each module with a fixed HIGH or CRITICAL finding, raise it as a dependency pin, below.
4. `<TOOL>_HOLD` works as for a release binary.
5. Move the tool's row in `sbom/pin-licences.txt`. Its value is the version and the commit.
6. Run, in order: `make pins-check`, `make pin-licences-check`, `make tools`, `make build`, `make lint`, `make test`.

To raise a dependency of a source tool (as `GITLEAKS_COMPRESS`, `GITLEAKS_XCRYPTO`, `GITLEAKS_XTEXT` and `TRIVY_XNET` do):

1. Add `<TOOL>_<DEP>_VERSION` (with the leading `v`, as the module version) and `<TOOL>_<DEP>_SUM` (its `h1:` sum) to `scripts/tool-pins.sh`.
2. Add `<TOOL>_<DEP>=<module path>` to the tool's `build` line in `scripts/go-tools-build.sh`; the build then fails closed unless the binary links that module at that version and sum.
3. Add or move the row of `<TOOL>_<DEP>_VERSION` in `sbom/pin-licences.txt`, and run `make pin-licences-check`.
4. Drop a dependency pin, and its row, once the tool's own `go.mod` requires that version or later.

`make pins-check` fails (rules k and l) when a `SOURCE_TOOLS` tool lacks `_VERSION`, `_REPO`, `_COMMIT`, `_SUM` or `_HOLD`, when a `_SUM` is not an `h1:` sum or has no `_VERSION`, or when a dependency version lacks its `v`.

## Go and gosec

`GO_VERSION` and `GO_DIGEST` name the Go image that builds gosec and the source tools. The Dockerfile's `gosec` stage builds gosec from source and raises `golang.org/x/net` to `GOSEC_XNET_VERSION`.

1. For Go, set `GO_VERSION` and set `GO_DIGEST` to the digest of `golang:<GO_VERSION>-alpine<major.minor of ALPINE_VERSION>`. A move of Alpine to a new minor version changes this image too.
2. For gosec, set `GOSEC_VERSION`, `GOSEC_COMMIT` (the commit its tag names) and `GOSEC_SUM`. For `golang.org/x/net`, set `GOSEC_XNET_VERSION` (with the leading `v`) and `GOSEC_XNET_SUM`. Both sums are the modules' `h1:` sums in the public Go checksum database.
3. Change the matching `ARG GO_IMAGE=`, `ARG GOSEC_VERSION=`, `ARG GOSEC_SUM=`, `ARG GOSEC_XNET_VERSION=` and `ARG GOSEC_XNET_SUM=` lines of the Dockerfile in the same commit, or `make build` fails.
4. `test/pins_check_test.sh` holds gosec at 2.30.0 and `golang.org/x/net` at v0.64.0 or later. A new gosec version changes that test in the same commit.
5. Move the rows of `GO_VERSION`, `GO_IMAGE`, `GOSEC_VERSION` and `GOSEC_XNET_VERSION` that changed in `sbom/pin-licences.txt`.
6. Run, in order: `make pins-check`, `make pin-licences-check`, `make build`, `make lint`, `make test`.

## The Python closure

`scripts/ahab/requirements.txt` is SPSDK and its whole dependency closure, each as `name==version` with a `--hash=sha256:` line for every file pip may pick. `scripts/ahab/build-requirements.txt` is the build backend for the sdists; its header says the pins it shares with `requirements.txt` are equal.

1. Re-resolve the closure for the new version on a machine with network access, then re-hash every file for each pin (all the wheels and the sdist the header of `requirements.txt` lists).
2. Keep a name that appears in both files at one version and one hash set; `make pins-check` fails (rule h) when they differ.
3. Every requirement has at least one hash and no name repeats within a file (rule g).
4. Upgrading SPSDK itself is a reviewed PR, as the header of `requirements.txt` says: re-resolve, re-hash, set `SPSDK_PIN` in `scripts/ahab/spsdk-venv.sh`, and run the `ahab_*` tests, which install the closure into the venv cache with `--require-hashes`. Some tests and three pages of `docs/oem-key-provisioning/` name the SPSDK version too: `test/okp_spsdk_lock_test.sh` compares those pages with the lock, so change them in the same PR.
5. A pin may override an SPSDK cap only when the capped releases have a fixed vulnerability and no SPSDK release allows the fix; the header of `requirements.txt` names each override (now `cryptography` and `filelock`). `scripts/ahab/spsdk-venv.sh` installs the lock with `--no-deps` and fails unless `pip check` reports nothing but SPSDK's cap on an overridden package, so add the name there too. Remove both when SPSDK allows the fixed version.
6. Move the row of every changed package in `sbom/pin-licences.txt`, once for each requirements file that names it.
7. Run `make pins-check`, `make pin-licences-check`, `make build`, `make lint`, `make test`.

## A workflow action

Every remote `uses:` in `.github/workflows/*.yml` and `*.yaml` is `owner/repo@<40 lowercase hex> # <tag>`: the commit, never the tag, and the tag it came from as a comment. Write the exact release, such as `# v6.1.0`: `make deps-check` fails on a shorter tag such as `# v6`.

1. Take the commit the new tag points to, from the action's own repository.
2. Move **every** workflow to it in one commit: one action repository (for example `actions/checkout`) names one commit across the directory, or `make pins-check` fails (rule i) naming both places.
3. A `uses: ./...` local action and an action given as a Docker image are not checked.
4. Editing `.github/` is a reviewed change of its own; a maintainer makes it by hand.
5. Move the action's row in `sbom/pin-licences.txt`.
6. Run `make pins-check`, `make pin-licences-check`, `make lint` (actionlint reads the workflows), then `make test`.

## Lock files and other pins moved by hand

No check looks for a newer release of these pins. The linked page describes the pin and the checks that read it.

| File | What it pins | Page |
|---|---|---|
| `boot-container/inputs.lock` | meta-imx, U-Boot and the enclave firmware of the boot image | [Boot image](../boot-container/boot-image.md#inputs-and-their-pins) |
| `secure-world/bsp.lock` | The sources of TF-A, OP-TEE and the fTPM, their toolchain and the Python wheels of the build | [Secure-world build](../secure-world/build.md#the-pins), with what else changes when the release moves |
| `system-manager/sm.lock` | The System Manager source, its board configuration and its toolchain | [System Manager build](../system-manager-config/build.md) |
| `secure-key-handling/ele-lib.lock` | The secure-enclave user library | [The library pin](../secure-key-handling/ele-lib-pins.md) |
| `platform-image/manifest.lock` | The BSP manifest, the kernel and each layer | [Platform image build](../platform-image/build.md) |
| `platform-image/recipes-security/xkmsd/xkmsd_git.bb` | go-xkms and the Go archive that builds it | [xkmsd](../platform-image/xkmsd.md) |
| `scripts/platform-image-hosttools.sh` | The archive of the Yocto build tools | [Platform image commands](../platform-image/cli.md#platform-image-hosttools) |
| `public-surface/surfaces.lock` | The version of each public surface, with the go-xkms release of the xkmsd recipe | [Public surface](../public-surface-stability/README.md) |

- A move of any of these pins also changes its row in `sbom/pin-licences.txt`, except for `surfaces.lock`, which has no row there. Run `make pin-licences-check`.
- The first five files follow one BSP release. Some values stand in more than one of them, such as the meta-imx commit, so move them together.
- A new go-xkms release changes the recipe and `public-surface/surfaces.lock` in one commit. Run `make public-surface-check` and `make hdp-boundary-check`.

## Landing it

A `dependabot/*` or `deps/*` branch is merged into `row/178-maintenance` and then deleted; it is never force-pushed, rebased away or lost. The PR from the row carries the checks above; the commit message says `Refs #178`, never a closing keyword.
