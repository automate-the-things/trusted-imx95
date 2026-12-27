# hsm-device-protocol: commands

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

go-xkms defines the device protocol; this repository only builds and runs its server. The questions still open are
tracked in go-xkms#1573. The commands below check that the repository stays on its side of
[that boundary](xkmsd-node.md#2-the-boundary). They run on a host, work offline, and talk to no board and no xkmsd.

| Command | Runs on | Purpose |
|---|---|---|
| [`make hdp-boundary-check`](#make-hdp-boundary-check) | host | Check that a tree keeps the boundary |
| [`hdp-boundary-check.py`](#hdp-boundary-checkpy) | host | The script behind that target |
| [`make integration-test-hsm-device-protocol`](#make-integration-test-hsm-device-protocol) | host | Test the target on a good tree and on broken ones |

## make hdp-boundary-check

Run it from the repository root. It needs `python3`.

| Variable | Value | Default | Required |
|---|---|---|---|
| `HDP_TREE` | the tree to check | this repository | no |

A value with a dollar sign is refused on the command line. Set it in the environment instead:

```bash
HDP_TREE='<dir>' make hdp-boundary-check
```

The target exits 0 when the boundary holds. `make` returns 2 for every failure.

**Run it on a clean clone.** The check reads the files on disk, not only those git tracks. Of the build directories it
skips only `.tools`, `out` and `build/go-xkms` at the top of the tree. Other build output is read, so sources that a
build downloaded can fail the check, and a link to a directory ends the run with exit code 2.

## hdp-boundary-check.py

`python3 scripts/hdp-boundary-check.py <tree>`. It takes exactly one argument and no option.

### The rules

| Rule | Holds when | If it fails |
|---|---|---|
| B1 | [SPEC.md](../SPEC.md) has the `hsm-device-protocol` row, and the row states its facts: go-xkms defines the protocol, the board's network ports with their UM12527 cite, the expansion card that is not in the kit, that the HSM is an xkmsd node, and go-xkms#1573 (or the older go-xkms #1521) as the place of the open questions | Restore the fact in the row |
| B2 | the [references list](../references/README.md) has UM12527, and its missing documents name the 10 GbE expansion card documentation and this row | Restore the entry |
| B3 | the tree holds no wire protocol and no server source, as listed below | Move the file to go-xkms |
| B4 | every `.md` file under `docs/hsm-device-protocol/` names go-xkms#1573 or go-xkms #1521 | Name it on the page |
| B5 | every xkmsd recipe fetches go-xkms at a release tag: a literal `tag=`, no `branch=`, and no `AUTOREV` in `SRCREV`. A fetch entry that cannot be resolved fails. A tree with no xkmsd recipe passes, and the line says so | Name the release tag in the recipe |
| B6 | `public-surface/surfaces.lock` names the same release tag and commit as the recipe, in `hdp_device_side_release` and `hdp_device_side_commit`; both are `none` when no recipe has a tag. No key is there twice | Update the lock file ([guards](../public-surface-stability/README.md#guards)) |

B3 refuses:

- schema files: `.proto`, `.thrift`, `.capnp`, `.fbs`, `.avsc`, `.asn1`
- an OpenAPI, AsyncAPI or Swagger file, known by its name or by its top-level key
- a JSON file that cannot be parsed, because its content cannot be judged
- any `.go` file, a `go.mod`, and a `cmd/xkmsd` directory

### Output

One line for each rule, `ok <title>` or `FAIL <title>`, in the order B1 to B6. Each fault follows as an
indented `- <fault>` line. The last line starts `hdp-boundary-check: OK` when all six rules hold. Otherwise it gives the
number of rules that fail.

| Exit code | Meaning |
|---|---|
| 0 | Every rule holds |
| 1 | One or more rules fail |
| 2 | Usage, a tree that cannot be read, or a link to a directory in the tree |

## make integration-test-hsm-device-protocol

It runs `make hdp-boundary-check` on this repository, which must pass, and on two small trees, which must fail: one with a
protocol schema and one whose recipe fetches go-xkms without a tag. It also checks that `HDP_TREE` is used as a path and never run as a command. It takes no variable and writes only
temporary files. It exits 0 when all cases pass; `make` returns 2 otherwise.
