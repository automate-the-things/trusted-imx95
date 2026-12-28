# secure-key-handling: the library pin against the image's BSP layers

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

[`secure-key-handling/ele-lib.lock`](../../secure-key-handling/ele-lib.lock)
pins NXP's public secure-enclave user library (ELE_REPO, ELE_BRANCH,
ELE_COMMIT, ELE_ARCHIVE_SHA256, ELE_PLAT) and names the file that pins the
cross toolchain (TOOLCHAIN_LOCK). `scripts/ele-lib-build.sh` builds
that source, and the client in `secure-key-handling/client/` links against it
([client.md](client.md#the-library-pinned)). The platform image builds the same
library from its BSP layers, at the commits
[`platform-image/manifest.lock`](../../platform-image/manifest.lock) pins:
meta-imx's imx-secure-enclave bbappend sets the branch and commit, and
meta-freescale's recipe sets the source URL and the platform.

The lock's values come from those two layers; its header comment names the
files.
[`scripts/ele-lib-pins-check.py`](../../scripts/ele-lib-pins-check.py) checks
that the lock and the layers agree, offline, and changes no pin.
`make ele-lib-check` checks the lock's own form, then runs this script with
`--tree-only`, and fails when either fails.

## Why the two have to agree

The client is built and tested against the lock's library; the board runs the
image's. If `manifest.lock` moves to a new meta-imx release and the lock does
not, the client's tests pass against one library while the board loads
another. A change of API or behaviour between the two (a return code, a
structure layout, a key-store or nonce rule) then shows up on the board, not
in the tests. The behaviour the client relies on, with file and line in the
pinned tree, is the table in
[client.md, "The library contract the backend relies on"](client.md#the-library-contract-the-backend-relies-on);
that table only holds for the image if both name the same commit.

The in-tree checks catch a release or a layer commit that moved in
`manifest.lock` without the lock. A difference from the values the layers
themselves set shows only when the check is run with the layer checkouts.

## The checks

Each check prints `PASS|FAIL|INFO <check>: <detail>`; the last line is
`SUMMARY ele-lib-pins: PASS|FAIL`. Exit 0 on pass, 1 on any FAIL, 2 on a usage
error or input the script cannot read without guessing. On exit 2 the reason is
on standard error and there is no `SUMMARY` line. These exit 2 as well:

- a malformed `manifest.lock`;
- `--tree-only` together with a layer option;
- a layer path that is not a directory;
- a meta-freescale checkout without exactly one `imx-secure-enclave_*.bb`.

In-tree checks, always run (alone with `--tree-only`):

| Check | Rule | What a PASS proves |
|---|---|---|
| `lock-form` | ele-lib.lock parses with `ele-lib-build.sh`'s `parse_lock` rules (NAME=value, each name once, no unknown name, no empty or `UNREAD` value) and `--check-lock`'s value shapes. A malformed lock exits 2. The script reads the file itself; it never sources or calls the shell script. | The lock is the file the build reads. |
| `release` | ELE_BRANCH `lf-<ver>` and manifest.lock's `layer_meta_imx_ref` `refs/tags/rel_imx_<ver>` name the same `<ver>`. A `layer_meta_imx_ref` of another form FAILs. | The lock names the library branch of the BSP release the image pins. |
| `header-meta-imx`, `header-meta-freescale` | In the lock's header comment, the first commit prefix (7 to 40 lower-case hex digits, at least one a decimal digit) after each mention of the word meta-imx (meta-freescale), before the next mention of either, is a prefix of manifest.lock's `layer_meta_imx_commit` (`layer_meta_freescale_commit`). A stale prefix FAILs naming both; none found is INFO. | The comment that says where the values were read still names the layer commits the image builds. |
| `layer-overrides` | No file under `platform-image/` is an `imx-secure-enclave*.bbappend`, and no line there assigns SRCREV, SRCBRANCH, SRC_URI, PV, PLAT or PREFERRED_VERSION for `imx-secure-enclave` (for example `SRCREV:pn-imx-secure-enclave` or `PREFERRED_VERSION_imx-secure-enclave`). A replacement recipe there (`imx-secure-enclave.bb` or `imx-secure-enclave_<version>.bb`, which `conf/layer.conf` includes at priority 9, ahead of meta-freescale's) FAILs, as does each SRCREV, SRCBRANCH, SRC_URI, PV or PLAT line in it, a PROVIDES or RPROVIDES naming `imx-secure-enclave`, and a `PREFERRED_PROVIDER_imx-secure-enclave` (or `PREFERRED_RPROVIDER_`) line. A configuration file (a `.conf`, a `.bbclass`, any file under `conf/` or `classes*/`, and every layer file one of them requires or includes) is read for every recipe, so there each SRCREV, SRCBRANCH, BRANCH, SRC_URI, PV or PLAT assignment FAILs, bare, suffixed (`SRCREV_<name>`, `SRCREV_FORMAT`) or under any override (`SRCREV:fsl`, which the distro's `DISTROOVERRIDES = "fsl"` puts ahead of the recipe's plain SRCREV), unless an override or suffix is another recipe's `pn-<name>`; so do a bare or overridden `PREFERRED_VERSION`, a `PREFERRED_VERSION_pn-imx-secure-enclave`, a `PREFERRED_PROVIDERS` entry naming the library, an `unset` of any of these, a `setVar`-family call on any of them, any `renameVar`, and, failing closed, a variable name, a datastore-call argument (a concatenation, `%` format, escape or expansion in it, or a name held in a variable) or a require/include path the check cannot resolve (an expansion in it), a write method taken without a call (`sv = d.setVar`), and `getattr`, `exec`, `eval` or similar in a Python function, `def` or `${@...}`. A configuration file also decides which recipe and append files BitBake parses, so there any `BBMASK` or `BBFILES_DYNAMIC` write FAILs (a mask can drop meta-imx's bbappend, and BitBake then builds meta-freescale's older base values; the check does not resolve masks), as does a `BBFILES` entry other than `${LAYERDIR}/...` inside the layer, a `BBFILES` assignment that replaces or removes entries rather than adding them (an empty `?=` default passes), a `BBPATH` entry other than `${LAYERDIR}` or `${TOPDIR}`, and an `unset`, datastore call or expanded name on any of them. A bbappend whose `%` matches the library's name (`imx-%.bbappend`, `%.bbappend`) is a library bbappend, and a recipe that sets `PN` to `imx-secure-enclave`, or to a value with an expansion, FAILs as a replacement. A line ending in a backslash is joined with the next, as BitBake reads it. Each hit is a FAIL naming file and its first line. | The project's own layer does not move the library away from the BSP layers' pin. |

Recipe checks, each enabled by its layer checkout:

| Check | Needs | Rule |
|---|---|---|
| `bbappend-count` | `--meta-imx` | Exactly one bbappend in meta-imx applies to the library recipe, by BitBake's rule (same file name; a `%` matches any rest of the recipe's name). Zero or more than one FAILs, naming the files. bbappends of other recipes (`imx-secure-enclave-prime`) are listed as INFO. With `--meta-freescale`, a bbappend there that applies to the recipe FAILs (BitBake applies it; the check reads meta-imx's only). With `--meta-imx`, a recipe of the library there (`imx-secure-enclave.bb` or `imx-secure-enclave_<version>.bb`) exits 2: BitBake may build it in place of meta-freescale's, which the check reads as the base. |
| `srcrev` | `--meta-imx` | ELE_COMMIT is the SRCREV the bbappend sets. BitBake takes a fetcher's revision from `SRCREV_<name>` before SRCREV (the name is `default` when SRC_URI gives none), and the check compares SRCREV only, so any `SRCREV_<name>` in the files read, or a `name=` parameter on the git URL in SRC_URI, FAILs naming it. A `tag=` on the git URL FAILs (BitBake resolves the tag when it fetches), and so does a `rev=` other than ELE_COMMIT (BitBake fetches it in place of SRCREV). |
| `srcbranch` | `--meta-imx` | ELE_BRANCH is the SRCBRANCH the bbappend sets. Where SRC_URI is read, its git URL's `branch=` is ELE_BRANCH: a different `branch=`, none, or any `nobranch=` (BitBake then does not check that the revision is on the branch) FAILs. |
| `repo` | `--meta-imx`, and `--meta-freescale` where the bbappend does not set SRC_URI | SRC_URI is exactly one entry, a URL of the `git` scheme: any other entry (a patch of the `file` scheme, an archive, a second URL, a URL of the `gitsm` scheme, which also fetches the submodules' repositories) FAILs, because the lock pins one git commit and the check allows no other source. ELE_REPO and that URL name the same host, port and path, once the scheme, user, `;` parameters, a trailing `.git` and the host's case are removed; the organisation and path are compared exactly, and a difference FAILs naming both. The URL's `protocol=` (`git` when absent) is ELE_REPO's scheme. Its parameters are `protocol=`, `branch=`, `rev=`, `tag=`, `name=` and `nobranch=`, each at most once and each with a value; any other (`subpath=`, `destsuffix=`, `usehead=`, `bareclone=`, `lfs=`, `user=`, ...) FAILs, because it changes what is fetched or where it lands in a way the check does not follow. Without meta-freescale and with no SRC_URI in the bbappend, INFO. With both checkouts and no SRC_URI in the files read (a class, which the reader skips, may set it), FAIL: the repository the image builds is not established. |
| `plat` | `--meta-freescale` | ELE_PLAT is the PLAT the recipe sets for the i.MX 95 machine override the lock's comment names (`mx95` or `mx9-nxp-bsp`), or its plain PLAT when it sets none; the detail says which it used. |

With both checkouts, the reader takes meta-freescale's recipe and its
`require`d files, then applies meta-imx's bbappend on top, as BitBake does, so
each value is the one the image's build resolves. With `--meta-imx` alone, a
SRCREV or SRCBRANCH the bbappend sets with `?=` is flagged in the detail: the
base recipe's value would win.

### The recipe reader

The script resolves only plain `=`, `?=` and `:=` assignments, `require` and
`include` of files inside the given layer directory, and `${VAR}` expansion of
variables set in the files it reads. Any other construct on a variable a check
needs exits 2 and names it: `+=`, `.=`, `=+`, `=.`, `??=`, `${@...}`, an
override (on PLAT, one other than the named machine override), a `require` or
`include` of a file that is missing or outside the directory, a `${VAR}` no file read sets, or a Python function or a line it
cannot parse that names the variable. Python the recipe runs (a Python
function or `def`, however `python` and `fakeroot` are ordered in its header,
every `${@...}` in any variable's value, flag or name, a shell function or an
`inherit` line, and a line the reader does not parse) also exits 2 when it writes the datastore
(`setVar` and its family) on the variable, bare, under an override or
suffixed (`SRCREV_default`), or on a name the check cannot establish: a name
built by concatenation or `%`, held in a variable, written with an escape or
as an f-string, any `renameVar`, a write method taken without a call
(`sv = d.setVar`), and `getattr`, `exec`, `eval` or similar, which reach a
method or code by a name the reader does not see. So does an assignment to a
variable name with a `${...}` in it that may expand to the variable
(`SRC${X}`). It never guesses a value.
Shell function text and `inherit` are otherwise skipped: a shell function
sets no BitBake variable, and classes are not read.

The reader is written in this script and reads only the library recipe, its
`require`d files and the bbappend.

## How to run it

Without the layers, offline:

```sh
python3 scripts/ele-lib-pins-check.py            # the in-tree checks
python3 scripts/ele-lib-pins-check.py --tree-only
```

With the layers: check out meta-imx and meta-freescale at manifest.lock's
commits outside the clone (blob-filtered sparse checkouts are enough, a few
megabytes), then give both:

```sh
t=$(mktemp -d)
git -C "$t" init -q mi
git -C "$t/mi" fetch -q --depth 1 --filter=blob:none \
    https://github.com/nxp-imx/meta-imx <layer_meta_imx_commit>
git -C "$t/mi" sparse-checkout set --no-cone meta-imx-bsp/recipes-bsp/imx-secure-enclave/
git -C "$t/mi" checkout -q FETCH_HEAD
git -C "$t" init -q mf
git -C "$t/mf" fetch -q --depth 1 --filter=blob:none \
    https://github.com/Freescale/meta-freescale <layer_meta_freescale_commit>
git -C "$t/mf" sparse-checkout set --no-cone recipes-bsp/imx-secure-enclave/
git -C "$t/mf" checkout -q FETCH_HEAD
python3 scripts/ele-lib-pins-check.py --meta-imx "$t/mi" --meta-freescale "$t/mf"
```

`--root DIR` points the in-tree checks at another tree (the default is this
repository). The tests are `bash test/ele_lib_pins_check_test.sh`: every
fixture is built at run time, with invented commits.

## What the pinned layers say

At the commits manifest.lock pins:

- meta-imx `2eb758f42cfb96042344815b7dd7755b06ba1e3b`:
  `meta-imx-bsp/recipes-bsp/imx-secure-enclave/imx-secure-enclave%.bbappend`
  lines 3-4 (SRCBRANCH `lf-6.18.37_2.1.0`, SRCREV
  `463845060a79dd9a6d39db3b3d8dff60225b9dfd`). The same directory holds
  `imx-secure-enclave-prime_git.bbappend`, which applies to another recipe.
- meta-freescale `ca31f33c5b5e433939c5f8442d2de56925d638bd`:
  `recipes-bsp/imx-secure-enclave/imx-secure-enclave_git.bb` line 1 (the
  `require` of the `.inc`), line 8 (PLAT `ele`, a plain assignment; no i.MX 95
  machine override), line 18 (COMPATIBLE_MACHINE, which includes
  `mx9-nxp-bsp`); `imx-secure-enclave.inc` lines 17-18 (SRC_URI through
  SECURE_ENCLAVE_LIB_SRC, `git://github.com/NXP/imx-secure-enclave.git` with
  `protocol=https`), lines 19-20 (the base SRCBRANCH and SRCREV, an older
  release, which the meta-imx bbappend replaces) and line 22 (PLAT's `?=`
  default).

With both layers at these commits every check passes: the lock and the layers
agree.

Lines 19-20 of the `.inc` are why `srcrev` reads the bbappend and why
`bbappend-count` matters: without meta-imx's bbappend the image would build
the older library the base recipe names, and the lock would not describe it.

## What it does not cover

The layer checkouts are sparse (the library's recipe directory only), so
the check reads no `BBMASK`, `BBFILES` or `BBFILES_DYNAMIC` that meta-imx's
or meta-freescale's own configuration sets: those layers are pinned by
manifest.lock. After a change to their commits, run the check with the layers
again.

`make ele-lib-check` and `test/ele_lib_pins_check_test.sh`, which `make test`
and CI run, make the in-tree checks on this repository. The checks against the
layers need the network for the checkouts and are run by hand.
`scripts/ele-lib-build.sh` does not call this script.
