# Repository checks

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

What the general checks test, what a failure means, and what to do when you add a script, a test or a page. The
checks of one feature are in that feature's command reference.

## Before a pull request

```sh
make docker-run CMD='make build'
make docker-run CMD='make lint'
make docker-run CMD='make coverage'
make docker-run CMD='make security'
make integration-test
```

`make coverage` runs every unit test, so you do not need `make test` as well. Use a full clone: `build` and `lint`
need git, and `security` refuses a shallow clone. [Toolchain images](toolchain-images.md) explains `docker-run` and
`integration-test`. None of these checks touches a board.

| Target | What it does |
|---|---|
| `make all` | Runs `build`, `lint` and `test`, in this order |
| `make ci` | Runs the stages of a pull request's CI that need no runner, registry or secret: `spec-roadmap-check.py`, `lint`, `security`, `build`, `coverage` and `integration-test-local`, in the order `ci.yml` lists them. It always runs the integration tests; see [below](#integration-tests-in-ci). It leaves out the image builds, the `sm-toolchain-check` and `secure-world` builds, and the checks of the pull request itself. The integration tests run in the current environment, not in the integration image |
| `make coverage-report` | Runs the unit tests once and prints each project script as `tested` or `untested`, without a threshold. A failing test still fails it |
| `make clean` | Removes the build output that a make target can make again; see [below](#clean) |

### Integration tests in CI

`make ci` always runs the integration tests. The CI of a pull request runs them only when the pull request has the
`ci:full` label and changes a path that `INTEGRATION_PATTERN` in [ci.yml](../../.github/workflows/ci.yml) matches. The
merge queue runs them whatever the change touches.

### Scripts for CI

The workflows in `.github/workflows/` run these scripts from `scripts/`. No make target runs them, and you do not need
them for a check on your host.

| Script | What it does | Run by |
|---|---|---|
| `ci-budget.py` | Measures the longest chain of dependent jobs in a CI run, without the waits, against the time budget | `ci-budget.yml` |
| `ci-free-disk.sh` | Deletes unused tools from a GitHub-hosted runner in the background when its disk is short, and waits for that to end | `ci.yml` |
| `ci-image-cache.sh` | Pulls the CI images from the registry, saves them for the other jobs of a run, and publishes them from `main` | `ci.yml`, `scans.yml`, `toolchain-image.yml` |
| `ci-image-history.sh` | Fails when the history or settings of an image hold a private address, an internal host name or the form of a credential | `ci.yml`, `ci-image-cache.sh` |
| `ci-mask-lan.sh` | Hides the internal addresses of the runner's environment in the CI log | `ci.yml` |
| `reap-stale-ci-stacks.sh` | Removes old containers and images that earlier CI runs left on a runner | `ci.yml` |
| `trim-ci-caches.sh` | Removes the largest unused cache volumes while their total is over a limit, 32 GiB by default | `ci.yml` |
| `apk-index-sum.sh` | Prints a checksum of the Alpine package indexes, so that a new package release changes the integration image tag | `ci.yml`, `scans.yml` |
| `assert-build-tags.sh` | Fails when a Go build tag in `GO_BUILD_TAGS` selects no file | `ci.yml`, which skips it while `GO_BUILD_TAGS` is empty, as it is now |
| `ci-affected.py` | Selects the Go packages that a change can reach | no workflow; only its unit test runs it |

CI also runs most checks through `in-toolchain-image.sh`; see
[toolchain images](toolchain-images.md#run-a-command-on-a-copy-of-the-checkout).

### clean

`make clean` removes only these paths of the checkout, and prints each one it removes:

- `out/system-manager`, `.secure-world/out`, `.ele-lib/out` and `.tools/bin`;
- `.platform-image/out`, and `out.repro-a` and `out.repro-b` beside it. A new platform image takes hours to build.

`out/system-manager` also holds the cached Arm toolchain and System Manager sources, and `.tools/bin` the tools that
`make tools` installs. After `make clean`, the next `make system-manager` or `make tools` needs the network.

`make clean` keeps `out/boot-image`, which can hold an image signed by an external signer, and `build/xkms`, `build/go-xkms` and
`build/board-rescue`, which no make target builds. An output directory that you set yourself, for example with
`SW_OUT`, stays too. If a path to remove goes through a symbolic link, or git tracks a file under it, the command fails
and removes nothing.

## build

- Every shell and Python script that git tracks parses.
- The `ARG` lines of the Dockerfile equal the pins of `scripts/tool-pins.sh`.
- `make pins-check` passes; see [dependency updates](dependency-updates.md#two-checks-two-questions).

It compiles nothing. A script is a `.sh` or `.py` file, or a file whose first line names `sh`, `bash`, `dash` or
`python`. Files under `.github/` are not included. A new script counts once git tracks it (`git add`).
`make lint-files` prints the list, one `SH <path>` or `PY <path>` per line.

## lint

| Part | What it checks | Tool |
|---|---|---|
| `lint-shell` | Every tracked shell script | `shellcheck -x` |
| `lint-python` | Every tracked Python script parses | `python3` |
| `lint-workflows` | The GitHub workflows and their shell steps | `actionlint` |
| `lint-docs` | Links in every tracked Markdown file | `python3` |
| `docs-check` | The published pages; see below | `python3` |

Each part can run alone.

### Rules for a page

| Rule | Applies to | Checked by |
|---|---|---|
| A relative link names a file in the repository, an anchor names a heading, and a reference link has a definition | every tracked Markdown file, and the published pages | `lint-docs`, `docs-check` |
| No internal host: a URL with a one-word host other than `localhost`, or a name that ends in `.internal`, `.local`, `.lan`, `.corp`, `.intranet`, `.localdomain` or `.home.arpa` | the published pages | `docs-check` |
| No IPv4 address, except the documentation ranges of RFC 5737 | the published pages | `docs-check` |
| No path into a user's home directory; write `~` or `$HOME` | the published pages | `docs-check` |
| No file name that ends in `-survey.md` | `docs/` | `docs-check` |
| None of the process words in `PROCESS_WORDS` of [doc-hygiene-check.py](../../scripts/doc-hygiene-check.py), and no "owner decision" or "queue item" followed by its number: state the rule itself. A phrase split over two lines is found too | `README.md`, `ROADMAP.md`, `AGENTS.md`, `CLAUDE.md` and `docs/`, except `docs/SPEC.md` and `docs/plans/` | `docs-check` |
| An NXP document that a page cites is in the [references list](../references/README.md), and a cited revision equals the one there | `README.md` and `docs/` | `references-check`, part of `docs-check` |

The published pages are `README.md`, `ROADMAP.md`, the agent guides `AGENTS.md` and `CLAUDE.md`, and every Markdown file under `docs/`, tracked or not.

- The host, address and path rules also read code blocks. The references check skips code blocks.
- External links are not opened. Check them yourself.
- A finding prints the file, the line and the rule; a `-survey.md` finding prints no line number. For the host, address and path rules it does not print the text.
- The revision check skips a document that the references list names only under "Missing documents".
- `INFO ... is indexed but no doc cites it` is not a failure.
- `python3 scripts/references-check.py --list .` also prints each revision that matches.

`python3 scripts/spec-roadmap-check.py` has no make target of its own. `make ci` and CI run it. It fails when a feature's status in
[docs/SPEC.md](../SPEC.md) does not fit its section in [ROADMAP.md](../../ROADMAP.md), when a feature is in only one of
the two files, or when a status is not in this table:

| Status in SPEC | Section in ROADMAP |
|---|---|
| shipped | Complete |
| in progress | Now or Next |
| standing | Now |
| planned | Later |
| future | Future |

## test and coverage

`make test` first checks that no file of the Code Signing Tool is tracked, then runs every `test/*_test.sh`. A failing
test does not stop the others. To run one test:

```sh
make docker-run CMD='bash test/<name>_test.sh'
```

`make coverage` runs the same tests once and then counts how many project scripts they ran. It is a share of
scripts, not of lines.

- It counts the `.sh` and `.py` files directly in `scripts/`, not those in its subdirectories. A few files are left out:
  the CI helpers that come from a shared template, and files that other scripts only read in.
- A script counts when a test, or a script the test starts, runs it as a file: `bash scripts/<name>.sh`,
  `python3 scripts/<name>.py`, or the path alone when its first line starts the interpreter through `env`. Reading it in with `source`, or a parse
  check with `bash -n`, does not count.
- `COVERAGE_THRESHOLD` is the share required, in percent. The default is `100`, so a new script directly in `scripts/`
  needs a test.
- When a test fails, the run fails and prints no share.

| Message | Meaning |
|---|---|
| `check-script-tests: <test> failed` | This test failed; its output is above |
| `check-script-tests: <script>: no test under test/ runs it` | Add a test that runs the script |
| `check-script-tests: <n> of <m> scripts tested (...)` | The result |

### Add a test

1. Name it `test/<name>_test.sh`, or `test/integration/<name>_test.sh` for an integration test. Both are found by
   name; there is no list to edit.
2. Make it work offline and write only to temporary files.
3. If a unit test takes much longer than 30 seconds, or uses SPSDK, add a line to
   [test/shard-weights.txt](../../test/shard-weights.txt): `<seconds> <test> [spsdk] [noisy]`. The top of the file
   explains the fields.
4. If you rename or delete a test, change its line there too. A line that names no test fails
   `test/check_script_tests_test.sh`.

CI splits the unit tests into parts with these weights (`coverage-shard`), and `coverage-fan-in` joins the results. A
test without a line counts as 30 seconds and still runs. This prints a split into 7 parts and runs no test:

```sh
bash scripts/check-script-tests.sh --plan 7
```

Each line is `<part> <seconds> <test>`; the planned time of each part goes to standard error.
`test/check_script_tests_test.sh` fails when, in this split, the longest part is more than 20 % above the shortest.

### Options of check-script-tests.sh

[scripts/check-script-tests.sh](../../scripts/check-script-tests.sh) does the work of the coverage targets. With a
percentage alone it runs every unit test and applies that threshold, as `make coverage` does. Its other forms:

| Option | What it does | Target |
|---|---|---|
| `--report` | Runs every unit test, then prints each project script as `tested` or `untested`. It has no threshold; a failing test still fails it | `make coverage-report` |
| `--plan <N>` | Prints the split into `<N>` parts and runs no test | none |
| `--shard <i>/<N>` | Runs part `<i>` of `<N>`. When every test of the part passes, it ends its output with the list of the tests it ran and the scripts they ran | `make coverage-shard SHARD=<i>/<N>` |
| `--fan-in <percent> <N> <log>...` | Reads the saved output of all `<N>` parts and runs no test. It fails when a part is missing or a test did not run in exactly one part, then applies the threshold to all parts together | `make coverage-fan-in SHARD_COUNT=<N> SHARD_LOGS="<log>..."` |

`CHECK_SCRIPT_TESTS_SPSDK_VENV` is the path of the program that `--shard` runs once before its tests, when one of them has
the `spsdk` tag. The default is `scripts/ahab/spsdk-venv.sh`, which prepares the SPSDK environment. The other forms do
not read the variable.

## security

| Target | What it runs |
|---|---|
| `check-tracked-cst` | Fails when git tracks a `cst-*.tgz` file or a file inside a `cst-*` directory |
| `secret-scan-tree` | `gitleaks` on the files on disk, ignored files included |
| `secret-scan-history` | `gitleaks` on every commit that a branch or tag of the clone reaches, merges included |
| `security` | All three |
| `gosec` | The first two. The name comes from the common CI layout; the target does not run the `gosec` tool |

A finding prints `secret-scan: <file>:<line>: <rule>`, with the commit in front for the history scan. It never prints
the secret.

- **A real secret.** Revoke it first. Deleting the line does not help: the commit stays in the history, and the
  history scan keeps failing.
- **A test value that looks like a secret.** Make the test generate the value when it runs, and do so before you commit it.
- **A false finding that is already in the history.** Add its exact fingerprint to
  [.gitleaksignore](../../.gitleaksignore), with a comment that says why it is not a secret. Never exclude a whole
  file or a rule. The fingerprint is `<commit>:<file>:<rule>:<line>` with the full 40-digit commit. The scan prints the
  same parts in another order and only the first 12 digits of the commit; `git rev-parse <commit>` prints all of it.
- **`... is a shallow clone`.** Run `git fetch --unshallow`.
