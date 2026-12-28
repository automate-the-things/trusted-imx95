# secure-world — the lock pins against the meta-imx recipes

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

How `scripts/bsp-recipe-pins-check.py` shows that the standalone pins and the platform image's recipes name the same
firmware. The build it checks is [build.md](build.md); every flag is in [cli.md](cli.md).

## Why the two routes have to agree

The Cortex-A firmware reaches this project by two routes:

- **The standalone pins.** `make secure-world` builds TF-A BL31 and OP-TEE OS from
  [secure-world/bsp.lock](../../secure-world/bsp.lock) (`TFA_COMMIT`, `OPTEE_COMMIT`), and the test-PKI boot image takes
  U-Boot and the EdgeLock Enclave firmware from [boot-container/inputs.lock](../../boot-container/inputs.lock)
  (`uboot_commit`, `ele_installer_url`, `ele_installer_sha256`). These are the builds this repository reviews, tests
  and documents.
- **The platform image.** `make platform-image` builds the same four components with BitBake, from NXP's meta-imx
  recipes at the commit [platform-image/manifest.lock](../../platform-image/manifest.lock) pins
  (`layer_meta_imx_commit`), plus the bbappends of this repository's own layer, `platform-image/`.

The review, the tests and the documents of the first route describe what the board runs only when the second route
fetches the very same commits and the very same ELE binary. Nothing in BitBake reads the two lock files, so a new
meta-imx pin or a bbappend in `platform-image/` could move the image to other firmware silently. The check makes the
agreement a mechanical, offline fact instead of a comment in a lock file.

## What each check proves

Each line the script prints is `PASS`, `FAIL` or `INFO`, then `<check>: <detail>`; the last line is
`SUMMARY bsp-recipe-pins: PASS` or `FAIL`. It exits 0 on a pass, 1 on any `FAIL`, and 2 on a usage error or on input
it cannot read with certainty (see [Limits](#limits)).

### On this repository alone (`--tree-only` or `--meta-imx`)

Give exactly one of the two options. These checks run with either.

| Check | Compares | Proves |
|---|---|---|
| `meta-imx-commit` | `META_IMX_COMMIT` (bsp.lock), `meta_imx_commit` (inputs.lock), `layer_meta_imx_commit` (manifest.lock) | All three locks name one meta-imx commit |
| `manifest-tag` | `LF_RELEASE` (bsp.lock), `manifest_tag` (manifest.lock) | One NXP BSP release |
| `manifest-commit` | `MANIFEST_COMMIT` (bsp.lock), `manifest_commit` (manifest.lock) | One imx-manifest commit |
| `tfa-tag` | `TFA_TAG`, `LF_RELEASE` (bsp.lock) | The TF-A tag is the release tag |
| `ftpm-srcrev` | `FTPM_COMMIT` (bsp.lock), the effective `SRCREV_ftpm` of `platform-image/recipes-security/optee/optee-ftpm_*.bb` (its last plain assignment, through the files it requires; an override, `+=` or an unread include FAILs), and no optee-ftpm bbappend or other layer file setting it | The image's fTPM TA is the pinned one |
| `mstpm-srcrev` | `MSTPM_COMMIT` (bsp.lock), the effective `SRCREV_mstpm` of the same recipe, by the same rule | The image's TPM reference code is the pinned one |
| `layer-overrides` | every `.bb`, `.bbappend`, `.inc`, `.conf`, `.bbclass`, `.template` and `.sample` file under `platform-image/` | No file of this layer moves the source or version of `imx-atf`, `optee-os`, `optee-os-tadevkit`, `u-boot-imx` or `firmware-ele-imx` |

`layer-overrides` fails on an assignment to `SRCREV`, `SRCREV_<name>`, `SRCBRANCH`, `PV`, `SRCPV`, `S`, `UNPACKDIR`,
`EXTERNALSRC`, `EXTERNALSRC_BUILD` or `PREFERRED_VERSION*` that reaches one of those recipes, and on a `SRC_URI` that is
replaced, has an entry removed, has a flag set, or gains an entry outside the `file:` scheme (a local patch or file of
this layer). An assignment reaches a recipe when it is in a bbappend of the recipe (a `%` in the bbappend name matches
the rest of the recipe file name, as in BitBake), in a file that bbappend requires or a layer class it inherits, in a
`.conf`, `.bbclass`, `.template` or `.sample` file (these apply to every recipe unless a `:pn-<other>` override narrows
them), or anywhere through a `:pn-<recipe>` override or a `PREFERRED_VERSION_<recipe>` line.

In those same files, this check fails closed on what it does not read:

- Python code (`python`, `def`) and `addhandler`;
- a `${@...}` expression that calls anything but datastore reads, messages, the `bb.utils`/`oe.utils` selectors and
  string methods, reads a private attribute, does not parse, or does not close;
- `unset` of one of the variables above;
- a variable name, class name or `require` path built from `${...}`;
- in a family recipe's bbappend, or a file it requires, a `require` or `include` of a file that is not in
  `platform-image/`.

It also fails on another recipe put in a family recipe's place: a `PREFERRED_PROVIDER_<recipe>` or
`PREFERRED_PROVIDER_virtual/*` line whose value is not one of those recipes, a `PROVIDES` or `RPROVIDES` naming one, or a
layer `.bb` with one of their names. Every other line of a family bbappend, and of the files it requires, is listed as
`INFO`, so a reader sees what the layer does change (today the TF-A release set, and the storage,
hardening and early-TA flags and the event log setting of OP-TEE, which is `off` by default) without the check judging
it. Shell task code is not read: a task that edits the fetched tree is listed as `INFO` only.

`ftpm-srcrev` and `mstpm-srcrev` count, in an optee-ftpm bbappend (wildcards included) or a configuration file or class,
Python code, `addhandler`, a `${@...}` expression that may write, an `unset` of `SRCREV*` and a variable name built from
`${...}` as lines that may set the revision.

### Against a meta-imx tree (`--meta-imx DIR`)

| Check | Lock field | Recipe variable (file at meta-imx `2eb758f`, line) |
|---|---|---|
| `meta-imx-head` | `META_IMX_COMMIT` | the tree's git `HEAD`. `INFO` only, also when it differs from the lock; with `--meta-imx-commit SHA` it is `PASS` or `FAIL` ([How to run it](#how-to-run-it)) |
| `recipe-path` | the recipe path in each lock's comments | the file exists, in exactly one layer of the tree |
| `tfa-srcrev` | `TFA_COMMIT` (bsp.lock) | `SRCREV`, `meta-imx-bsp/recipes-bsp/imx-atf/imx-atf_2.14.bb:13` |
| `tfa-srcbranch` (`INFO`) | none; bsp.lock pins the commit | `SRCBRANCH`, same file, line 12 |
| `optee-srcrev` | `OPTEE_COMMIT` (bsp.lock) | `SRCREV`, `meta-imx-bsp/dynamic-layers/meta-arm/recipes-security/optee/optee-os_4.10.0.imx.bb:4` |
| `optee-srcbranch` (`INFO`) | none; bsp.lock pins the commit | `SRCBRANCH`, same file, line 3 |
| `optee-files` (`INFO`) | none | the recipe and every `.inc` it requires inside the tree |
| `uboot-srcrev` | `uboot_commit` (inputs.lock) | `SRCREV`, `meta-imx-bsp/recipes-bsp/u-boot/u-boot-imx-common_2026.04.inc:11` |
| `uboot-srcbranch` | `uboot_branch` (inputs.lock) | `SRCBRANCH`, same file, line 9 |
| `ele-version` | `ele_version` (inputs.lock) | `PV` of `meta-imx-bsp/recipes-bsp/firmware-imx/firmware-ele-imx_2.0.7.bb` (from the file name; an assignment wins) |
| `ele-installer` | the file name of `ele_installer_url` (inputs.lock) | `${PN}-${PV}-${IMX_SRCREV_ABBREV}.bin`, same file, line 11 |
| `ele-sha256` | `ele_installer_sha256` (inputs.lock) | `SRC_URI[sha256sum]`, same file, line 12 |

The script resolves each variable the way BitBake would for the subset these recipes use: `=`, `?=` and `:=`, `${VAR}`
expansion, line continuations, and `require` or `include` of files inside the tree (relative to the including file, to
the tree, or to one of its layers). A recipe path printed in `PASS` lines names the file and line of the assignment that
won. The lines cited above are those of meta-imx `2eb758f42cfb96042344815b7dd7755b06ba1e3b`; no recipe text is copied
here.

## Limits

- The script exits 2, and proves nothing, when a value it needs depends on anything outside that subset: an override
  (`SRCREV:append`, `SRCREV:mx95`), another operator (`+=`, `.=`, `??=`), inline Python (`${@...}`), `unset`, or a
  `?=` that follows a `require` of a file outside the tree. Python code or a `${@...}` expression anywhere in the files
  read stops the script the same way when it names the variable, or when it writes a variable whose name is not a
  string literal, calls `exec`, `eval`, `getattr` or the like, or does not parse. It never guesses.
- It also exits 2 on an unquoted value or a line it does not recognise in a recipe, a `require` cycle or nesting deeper
  than 20, a lock key that is missing or set twice, lock comments that do not name exactly one path for a recipe, and a
  recipe path found in several layers. A recipe path found in no layer is a `recipe-path` FAIL, exit 1.
- It assumes no class (`inherit`) sets the pinned variables, and it does not read meta-imx's own bbappends of these
  recipes in other meta-imx layers. At `2eb758f` none of those bbappends sets `SRCREV`,
  `SRCBRANCH`, `PV`, `SRC_URI` or a preferred version.
- It reads the layers it is given, not the whole BBLAYERS set of a build. The full proof is `bitbake -e <recipe>` on a
  build host, after `make platform-image-parse`; this check is the offline part that runs anywhere, in seconds.

## How to run it

On this repository alone, with no network:

```sh
python3 scripts/bsp-recipe-pins-check.py --tree-only
```

Against a public meta-imx clone, in a temporary directory outside the checkout (a blobless clone is enough):

```sh
tmp=$(mktemp -d)
git clone --filter=blob:none https://github.com/nxp-imx/meta-imx.git "$tmp/meta-imx"
git -C "$tmp/meta-imx" checkout --detach 2eb758f42cfb96042344815b7dd7755b06ba1e3b
python3 scripts/bsp-recipe-pins-check.py --meta-imx "$tmp/meta-imx" \
    --meta-imx-commit 2eb758f42cfb96042344815b7dd7755b06ba1e3b
```

Against the tree `make platform-image-fetch` leaves: it checks the layers out under `sources/` of its directory,
`$PLATFORM_IMAGE_DIR` or by default `trusted-imx95/platform-image/` under `$XDG_CACHE_HOME` (or `~/.cache`):

```sh
make platform-image-fetch
python3 scripts/bsp-recipe-pins-check.py \
    --meta-imx "${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/platform-image/sources/meta-imx"
```

`--meta-imx-commit SHA` (40 hex digits, only with `--meta-imx`) states the commit the tree must be at. The check FAILs
when the tree's git `HEAD` is another commit, or when SHA is not `META_IMX_COMMIT`. A tree without `.git` (an export or
an archive) is taken to be at SHA as stated. Without the option the script never fails on the tree's commit. `--root DIR` reads the locks and `platform-image/` from
another checkout of this repository. `test/bsp_recipe_pins_check_test.sh` runs the script on scratch trees built from
the lock values, a good tree and mutants that break each pin or add an override, in well under a minute and with
no network.

## Recorded result

The script ran against a blobless clone of `https://github.com/nxp-imx/meta-imx.git` at
`2eb758f42cfb96042344815b7dd7755b06ba1e3b`, with `--meta-imx-commit` set to that commit: every check passed and it
printed `SUMMARY bsp-recipe-pins: PASS` (exit 0). The `INFO` lines listed the release set this layer's `imx-atf` bbappend
adds, the storage, hardening and early-TA flags its `optee-os` and `optee-os-tadevkit` bbappends add, and the two
`SRCBRANCH` values (`lf_v2.14` for imx-atf, `lf-6.18.37_2.1.0` for OP-TEE). That run did not cover the OP-TEE event
log setting, `TRUSTED_IMX95_OPTEE_EVENT_LOG`, `off` by default. The check also lists it as `INFO`, for both OP-TEE
recipes.
