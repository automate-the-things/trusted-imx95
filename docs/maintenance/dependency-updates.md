# Dependency updates

How a pin moves on `row/178-maintenance` (the standing maintenance row). It applies to a dependabot bump, a `deps/*` branch and a manual one. Every step is offline except where it says so.

## Two checks, two questions

- `make pins-check` (`scripts/pins-check.sh`, also run by `make build`) says whether a pin is **well formed**: the tool entries of `scripts/tool-pins.sh`, the two requirements files, and the workflow action pins. It needs no network and no pip.
- `make deps-check` (`scripts/deps-check.sh`) says whether a pin is **behind** the latest release. It needs the network, so it is not part of `make build` or `make test`. A pin with a `<TOOL>_HOLD` reason is reported, not failed.

Read `make pins-report` (`scripts/pins-report.sh`) before the network `make deps-check`: it prints, from the files in the tree only, every tool with its version, repo, release tag (`v<VERSION> (src)` for a tool built from source) and `_HOLD` reason, the Alpine, Python, uv and Debian snapshot pins, the requirement count of each requirements file, and every workflow action as `owner/repo@<12 hex> # <tag>`. It reports and does not judge; it exits 1 only when a file is missing.

`make build` and `make pins-check` also run `scripts/pins-drift-check.sh` (rule j): every `python:<ver>-slim` and `alpine:<ver>` restated in `docs/**/*.md`, `scripts/` and `test/` must agree with `SW_PYTHON_VERSION` and `ALPINE_VERSION` (a dotted prefix such as `alpine:3.24` agrees). It fails naming file, line and the pin, so after moving one of those two pins, fix the prose it names. The script lists its few excluded files by name.

A bump is done when `make pins-check` passes and `make deps-check` no longer lists the pin (or the pin carries a `_HOLD` reason).

## A tool in `scripts/tool-pins.sh`

The pin file names two kinds of tool:

- `PINNED_TOOLS`, the release binaries `scripts/fetch-tools.sh` downloads and checks by SHA-256: SHELLCHECK and TRIVY. Steps 1 to 4 below.
- `SOURCE_TOOLS`, the Go tools `scripts/go-tools-build.sh` builds from source with the pinned Go (`GO_VERSION`, `GO_DIGEST`): ACTIONLINT and GITLEAKS. See [A tool built from source](#a-tool-built-from-source). Their release binaries are linked with older Go releases and dependencies that the toolchain image scan reports.

1. Set `<TOOL>_VERSION` to the new release.
2. Set `<TOOL>_URL` to the linux amd64 release asset of that version. It keeps the `/<TOOL>_REPO/releases/download/` form and carries the release tag of `<TOOL>_VERSION` (with or without a leading `v`).
3. Set `<TOOL>_SHA256` to the digest in the checksum file the release itself publishes, never one computed from a download of unknown origin. It is 64 lowercase hex.
4. If the new release is not adopted, keep the old pin and put the reason in `<TOOL>_HOLD`, single-quoted; leave it empty otherwise. `<TOOL>_HOLD` must stay defined.
5. For the Alpine, Python and uv pins (`ALPINE_VERSION`, `ALPINE_DIGEST`, `SW_PYTHON_VERSION`, `SW_PYTHON_DIGEST`, `SW_UV_VERSION`, `SW_UV_SHA256`) and for `SW_DEBIAN_SNAPSHOT`, change the matching `ARG` lines of the Dockerfile in the same commit: `make build` fails when the Dockerfile lacks the `ARG ALPINE_IMAGE=`, `ARG SW_IMAGE=`, `ARG SW_DEBIAN_SNAPSHOT=`, `ARG SW_UV_VERSION=` or `ARG SW_UV_SHA256=` line the pin file implies. A base image digest is `sha256:` plus 64 hex; the snapshot is `YYYYMMDDTHHMMSSZ`.
6. Run, in order: `make pins-check`, `make build`, `make lint`, `make test`.

A new tool also needs its name in `PINNED_TOOLS`, or `make pins-check` fails (rule f) because the tool has a `_URL` that `make deps-check` would never compare.

## A tool built from source

ACTIONLINT and GITLEAKS (`SOURCE_TOOLS`) are built in the Dockerfile's `go-tools` stage, on the same Go image as gosec, by `scripts/go-tools-build.sh`; `make tools` runs the same script on the host (it needs Go). Each tool is built in a throwaway module with `GOTOOLCHAIN=local`, `CGO_ENABLED=0` and `-trimpath`. The build fails unless `go.sum` holds every pinned module sum and the built binary records every pinned module at its version and sum (`go version -m`).

1. Set `<TOOL>_VERSION` to the new release, without a leading `v`, and `<TOOL>_COMMIT` to the commit its tag names in `<TOOL>_REPO` (40 lowercase hex).
2. Set `<TOOL>_SUM` to the module's `h1:` sum: the line for `<module> v<TOOL>_VERSION` in the `go.sum` that `go get <module>@v<TOOL>_VERSION` writes in an empty module, checked against the public Go checksum database.
3. Build the binary and scan it as the toolchain image scan does (`trivy rootfs --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed` on a directory holding it). For each module with a fixed HIGH or CRITICAL finding, raise it as a dependency pin, below.
4. `<TOOL>_HOLD` works as for a release binary.
5. Run, in order: `make pins-check`, `make tools`, `make build`, `make lint`, `make test`.

To raise a dependency of a source tool (as `GITLEAKS_COMPRESS`, `GITLEAKS_XCRYPTO` and `GITLEAKS_XTEXT` do):

1. Add `<TOOL>_<DEP>_VERSION` (with the leading `v`, as the module version) and `<TOOL>_<DEP>_SUM` (its `h1:` sum) to `scripts/tool-pins.sh`.
2. Add `<TOOL>_<DEP>=<module path>` to the tool's `build` line in `scripts/go-tools-build.sh`; the build then fails closed unless the binary links that module at that version and sum.
3. Drop a dependency pin once the tool's own `go.mod` requires that version or later.

`make pins-check` fails (rules k and l) when a `SOURCE_TOOLS` tool lacks `_VERSION`, `_REPO`, `_COMMIT`, `_SUM` or `_HOLD`, when a `_SUM` is not an `h1:` sum or has no `_VERSION`, or when a dependency version lacks its `v`.

## The Python closure

`scripts/ahab/requirements.txt` is SPSDK and its whole dependency closure, each as `name==version` with a `--hash=sha256:` line for every file pip may pick. `scripts/ahab/build-requirements.txt` is the build backend for the sdists; its header says the pins it shares with `requirements.txt` are equal.

1. Re-resolve the closure for the new version on a machine with network access, then re-hash every file for each pin (all the wheels and the sdist the header of `requirements.txt` lists).
2. Keep a name that appears in both files at one version and one hash set; `make pins-check` fails (rule h) when they differ.
3. Every requirement has at least one hash and no name repeats within a file (rule g).
4. Upgrading SPSDK itself is a reviewed PR, as the header of `requirements.txt` says: re-resolve, re-hash, and run the `ahab_*` tests, which install the closure into the venv cache with `--require-hashes`.
5. A pin may override an SPSDK cap only when the capped releases have a fixed vulnerability and no SPSDK release allows the fix; the header of `requirements.txt` names each override (now `cryptography` and `filelock`). `scripts/ahab/spsdk-venv.sh` installs the lock with `--no-deps` and fails unless `pip check` reports nothing but SPSDK's cap on an overridden package, so add the name there too. Remove both when SPSDK allows the fixed version.
6. Run `make pins-check`, `make build`, `make lint`, `make test`.

## A workflow action

Every `uses:` in `.github/workflows/*.yml` is `owner/repo@<40 lowercase hex> # <tag>`: the commit, never the tag, and the tag it came from as a comment.

1. Take the commit the new tag points to, from the action's own repository.
2. Move **every** workflow to it in one commit: one action repository (for example `actions/checkout`) names one commit across the directory, or `make pins-check` fails (rule i) naming both places.
3. A `uses: ./...` local action is not checked.
4. Editing `.github/` needs `LANE_POLICY_ALLOW` set to `.github/*` for a lane; a maintainer does it by hand.
5. Run `make pins-check`, `make lint` (actionlint reads the workflows), then `make test`.

## Landing it

A `dependabot/*` or `deps/*` branch is merged into `row/178-maintenance` and then deleted; it is never force-pushed, rebased away or lost. The PR from the row carries the checks above; the commit message says `Refs #178`, never a closing keyword.
