# Toolchain images

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The three container images of this repository: what each holds, when it is rebuilt, and how to run a command in one.
Call every target on this page on the host. Building an image needs Docker with BuildKit. A first build needs the network.

## The images

All three are stages of [build/docker/devcontainer/Dockerfile](../../build/docker/devcontainer/Dockerfile).

| Image | Stage | What it holds | Used by |
|---|---|---|---|
| toolchain | `toolchain` | Alpine, the pinned lint and scan tools, a C compiler, `dtc`, `openssl`, `uv`, SPSDK in `/opt/spsdk`, the secure-enclave library source in `/opt/ele-src` | `make docker-run` |
| integration | `integration` | Alpine with `bash`, `make`, `git` and `python3`, and a copy of the checkout in `/src` | `make integration-test` |
| secure-world | `secure-world` | Debian with CPython, for the vendor toolchain that needs glibc | the [secure-world build](../secure-world/build.md) |

[.dockerignore](../../.dockerignore) names what stays out of the copy: `.git`, `cst-*` directories, build output and
vendor images. Keep keys and passwords outside the checkout.

## Targets

| Target | What it does |
|---|---|
| `docker-build-toolchain`, `docker-build-it`, `docker-build-sw` | Build one image, only if Docker does not have its tag |
| `docker-build` | Builds the toolchain and the integration image in the same way |
| `toolchain-image`, `it-image`, `sw-image` | Print the name and tag; build nothing |
| `docker-run` | Builds the toolchain image if needed, then runs `CMD` in it |
| `integration-test` | Builds both images if needed, then runs the integration tests in the integration image |

`toolchain-ref`, `it-ref` and `sw-ref` are for CI. On your host they print the same tag as the `-image` targets.

## Tags and rebuilds

The tag is a hash of the image's inputs, so a changed input gives a new tag and the next target builds it. There is no
rebuild command. [scripts/image-tag.sh](../../scripts/image-tag.sh) computes the tag.

| Image | Tag | Inputs |
|---|---|---|
| toolchain | `trusted-imx95-toolchain:<16 hex>` | the Dockerfile; in `scripts/`: `tool-pins.sh`, `fetch-tools.sh`, `go-tools-build.sh`, `ele-lib-build.sh`, and `spsdk-venv.sh` and the two requirements files of `ahab/`; `secure-key-handling/ele-lib.lock`; `secure-world/bsp.lock` |
| secure-world | `trusted-imx95-secure-world:<16 hex>` | the Dockerfile and `scripts/tool-pins.sh` |
| integration | `trusted-imx95-ci-it:<16 hex>` | the tree of the current commit, your uncommitted changes, untracked files that `.gitignore` does not exclude, and `APK_INDEX_SUM`, which only CI sets |

Every edit gives a new integration tag, so old integration images pile up. No target on your host removes them. List
them with `docker image ls trusted-imx95-ci-it` and remove the ones you do not need with `docker image rm`.

To force a rebuild with unchanged inputs, remove the image and build again:

```sh
docker image rm "$(make -s toolchain-image)"
make docker-build-toolchain
```

Docker still reuses its build cache. The version pins, not the date of the build, decide which tool versions you get.
[Dependency updates](dependency-updates.md) says how to move a pin.

## Run a command

```sh
make docker-run CMD='make test'
```

- The checkout is mounted read-write at `/src`, which is the working directory. Files the command writes there are yours:
  it runs as your user and group.
- `HOME` is `/tmp` in the container. The container is removed at the end, so only files under `/src` stay.
- The container has Docker's default network. `make docker-run` does not cut it off.
- Your host's environment does not reach the container. Put a variable inside the command:
  `CMD='make coverage COVERAGE_THRESHOLD=90'`.
- `CST_PATH` is the exception. When it is set, that directory is mounted read-only at `/cst`. It must be a directory
  outside the checkout; see [the vendor documents](../references/README.md).
- `make` pastes `CMD` into shell source. Use no quotes and no dollar sign in it. For a longer command, write a script
  in the checkout and run that: `CMD='bash <script>'`.
- Only the checkout is mounted. In a linked `git worktree` the repository data lies outside it, so targets that need
  git, such as `make build` and `make lint`, fail there. Use a clone.

### Run a command on a copy of the checkout

CI does not use `make docker-run`. It runs a command with
[scripts/in-toolchain-image.sh](../../scripts/in-toolchain-image.sh), which you can also use on your host:

```sh
make docker-build-toolchain
CI_CACHE=off scripts/in-toolchain-image.sh "$(make -s toolchain-image)" 'make lint'
```

The command runs on a copy of the checkout, and nothing it writes comes back. The container has no capabilities and, by
default, no network. Set these variables in the environment of the script; `make docker-run` does not read them.

| Variable | Default | Effect |
|---|---|---|
| `IN_IMAGE_CPUS` | the CPU limit of the current control group, rounded up; without a limit, the number of processors | CPU limit of the container, a whole number. `GOMAXPROCS` and the `-p` flag of Go get the same number |
| `IN_IMAGE_MEMORY` | the memory limit of the current control group; without a limit, `8g` | Memory limit of the container, in bytes or with `m` or `g`. The container gets no swap beyond it |
| `IN_IMAGE_NETWORK` | `none` | `none` or `bridge`. With `bridge` the command can reach the network |
| `IN_IMAGE_SCRATCH` | `/var/tmp` | Absolute path in the container for temporary files (`TMPDIR` and `GOTMPDIR`), on a volume that is removed at the end. The user of the container must be able to write there |
| `IN_IMAGE_UID` | `10001` | User and group number that the command runs as; `0` is refused |
| `CI_CACHE` | `on` | `on` keeps the Go build, `golangci-lint` and Go module caches in Docker volumes between runs; `off` mounts no cache |
| `CI_CACHE_CLASS` | `pr` | `pr`, `mq` or `main`: which set of cache volumes to use. An empty or nearly empty `pr` or `mq` cache is first filled from the `main` one |
| `CI_GO_CACHE_DIR` | unset | Absolute path of a directory on the host that holds the caches in place of the volumes. The script changes the owner of the cache directories in it to `IN_IMAGE_UID`. `CI_CACHE=off` turns it off |
| `CI_STACK_PREFIX` | `<name of the current directory>-ci-` | First part of the names of the container and the cache volumes |
| `GOPRIVATE` | unset | Passed to the command, only with `IN_IMAGE_NETWORK=bridge`: the Go modules to fetch without the public proxy |

The module cache is mounted only with `IN_IMAGE_NETWORK=bridge`.

## Run the integration tests

```sh
make integration-test
```

The container has no network, no capabilities and a read-only file system with a writable `/tmp`. It runs as an
unprivileged user on the copy of the checkout inside the image, not on your files, and writes nothing back.

- Each test prints `--- <test>`; a failing one prints `FAIL <test>`, and the others still run.
- The container is named `trusted-imx95-local`. A second run at the same time fails on the name; give it another one with
  `IT_PROJECT=<name>`.
- `IT_IMAGE_ID=sha256:<64 hex>` runs an image you already have and builds nothing.
- Without a `docker` command on the host, the target runs `integration-test-local`: the same tests on your host,
  without that isolation.

## Variables

These are the variables of the make targets. Set them on the `make` command line or in the environment.

| Variable | Default | Meaning |
|---|---|---|
| `CMD` | none | The command of `docker-run`; required |
| `CST_PATH` | unset | Mounted at `/cst` by `docker-run` |
| `GO_BUILD_PROXY` | empty | Go module proxy for the toolchain image build, in the form `GOPROXY` takes |
| `APT_PROXY` | empty | Package proxy for the secure-world image build |
| `TOOLCHAIN_IMAGE`, `IT_IMAGE`, `SW_IMAGE` | the tag above | Use this image name instead; it is built under that name if Docker does not have it |
| `IT_IMAGE_ID` | empty | Image ID for `integration-test` |
| `IT_PROJECT` | `<REPO_NAME>-local` | Container name of `integration-test` |
| `REPO_NAME` | `trusted-imx95` | First part of each image name |

Leave `GITHUB_EVENT_NAME` unset on your host. CI sets it; for most events it makes the build targets rebuild without a
cache.

A proxy address reaches a build only as a BuildKit secret, so it is not stored in the image. After each build
[scripts/image-proxy-leak-check.sh](../../scripts/image-proxy-leak-check.sh) reads the image's history and settings
and fails if it finds a proxy address, a private network address or an internal host name.

## If a step fails

| Symptom | Cause and fix |
|---|---|
| `docker-run: set CMD, ...` although you set it | `CMD` holds double quotes around text with a space; move the command to a script |
| `docker-run: CST_PATH=... is inside this checkout` | Move the Code Signing Tool out of the checkout |
| `integration-test: IT_IMAGE_ID must be an image ID` | Give `sha256:` and 64 hex digits, not a tag |
| `image-proxy-leak-check` reports a finding | Remove the image, take the address out of the Dockerfile or build arguments, and build again |
| The container name is already in use | Another run is active; wait, or set `IT_PROJECT` |
| The image build rejects `--mount` | Docker is not using BuildKit; enable it |
