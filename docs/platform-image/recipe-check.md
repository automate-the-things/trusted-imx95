# The layer's recipe check (offline)

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

`scripts/platform-image-recipe-check.py` reads the text of the layer's own
recipes. It checks that each recipe fetches only what it names, that every
fetch is pinned, and that every recipe carries a licence. It never runs
bitbake, fetches nothing and sets no licence policy.

Some properties are already checked one recipe at a time:
[platform_image_ftpm_test.sh](../../test/platform_image_ftpm_test.sh) checks
the fTPM SRCREVs,
[platform_image_xkmsd_test.sh](../../test/platform_image_xkmsd_test.sh) checks
xkmsd's pin and
[platform_image_kernel_test.sh](../../test/platform_image_kernel_test.sh)
checks the kernel fragments. This check covers the whole layer, for the
errors that a full bitbake parse or fetch would otherwise find only hours
into a build.

## How to run it

```sh
python3 scripts/platform-image-recipe-check.py                 # the layer in platform-image/
python3 scripts/platform-image-recipe-check.py --layer <dir>   # another copy of it
bash test/platform_image_recipe_check_test.sh                  # its test
```

Each output line is `PASS|FAIL|INFO <check> <file>: <detail>`, with `<file>`
relative to the layer. The last line is
`SUMMARY platform-image-recipe-check: PASS` or `... FAIL`. The exit status is
0 on PASS and 1 on any FAIL. It is 2 on a usage error or on input the check
cannot read. That message goes to stderr and says where the problem is, with
the file and line when there is one; no check lines and no SUMMARY line are
printed. No make target runs the script on its own.

## What it reads

- **Recipes.** The `.bb` and `.bbappend` files that the BBFILES globs in
  `conf/layer.conf` select. The globs are read from the file, not written
  into the script. A `require`, `include` or `include_all` that resolves
  inside the layer is read as part of the recipe that names it, where the
  line stands, as bitbake does: a file required twice is read twice, and its
  second reading overrides what came between.
- **Syntax.** Backslash continuations are joined and comment lines dropped.
  The check reads `=`, `?=`, `??=`, `:=`, `+=`, `=+`, `.=` and `=.`
  assignments, `:append` and `:prepend`, and `VAR[flag]` flags. It skips
  shell function bodies and `addtask`, `deltask`, `addhandler`,
  `EXPORT_FUNCTIONS` and `export` lines. Each operator keeps bitbake's meaning
  (`bitbake/lib/bb/parse/ast.py`, `DataNode`): `:=` expands its value at
  once from what is set before it, so a later assignment does not change it;
  `+=` and `.=` ignore a `??=` default; on a flag, `?=` sets only an unset
  flag and `??=` is a plain set. The pieces of a value (`:prepend`, the
  assignments, `:append`) are joined before SRC_URI, LIC_FILES_CHKSUM and
  BBFILES are split on white space and FILESEXTRAPATHS on `:`, so a piece
  with no separator runs into its neighbour, as it does for bitbake.
  `unset VAR[flag]` removes that flag and `unset VAR` the variable with every
  flag, as bitbake does: a removed `SRC_URI[sha256sum]` is missing, and a
  removed variable (one a digest expands, or PV) is no longer expanded.
- **Variables.** `${THISDIR}` (the directory of the file being read),
  `${LAYERDIR}`, `${PN}`, `${PV}`, `${BPN}` and `${BP}` are expanded as
  bitbake derives them from the file name. A name like `name_version.bb`
  gives PN and PV. A recipe without a version gets bitbake.conf's PV default,
  1.0. A bbappend's `%` leaves PV unknown. A variable that the recipe sets
  without an override (or with a plain `:append` or `:prepend`) is expanded
  to its value; one that also carries any other override exits 2 (below).
  Any other `${...}` that a rule reads stays as it is and gets an INFO line
  (`INFO expand`). A rule fails only when it needs that value.
- **What exits 2.** These constructs exit 2 and name the file:line; the check
  never guesses past them:
  - inline python (`${@...}`) in SRC_URI, a SRCREV, LICENSE,
    LIC_FILES_CHKSUM, FILESEXTRAPATHS or a require path;
  - a python function, a python `def` helper or inline python whose body
    names one of those variables, or AUTOREV or FILESPATH. A `def` is read
    like a function: any python in the recipe may call it;
  - python (a function, a `def` or inline python) that changes a variable a
    checked value reaches when it is expanded (`d.setVar('PIN', ...)` with
    `SRCREV = "${PIN}"`); that changes the data through a name other than one
    plain string literal (`d.setVar('SRC' + 'REV', ...)`), or through
    `renameVar` or `expandVarref`; that reaches the data or other code by a
    name built at run time (`getattr`, `setattr`, `exec`, `eval`, `__...__`
    names and the like); or that imports a module from the layer's `lib/`.
    An `addpylib` line exits 2 too: the check reads no python library;
  - an `:remove` or any other conditional override of SRC_URI, a SRCREV,
    FILESEXTRAPATHS, LICENSE or LIC_FILES_CHKSUM (in a `.bb`), or a flag set
    on such an override of the first three; an `:append` or `:prepend` under
    a condition (`:append:<override>`) counts as a conditional override;
  - the same on any variable that a checked value reaches when it is
    expanded, however deep: a helper behind a SRCREV, a SRC_URI entry or one
    of its parameters, a digest flag, a require path, or the `${BP}` and
    `${BPN}` search directories (PV and BPN included). BitBake applies the
    override when its condition holds, so the value cannot be read;
  - a `require` or `include` loop (a file that reaches itself again through
    its own inclusions), and a recipe that loads more than 512 files through
    `require` and `include` in all;
  - a recipe that sets or unsets FILESPATH (the check builds the search path
    from OE-core's defaults);
  - `unset` of SRC_URI, a SRCREV, FILESEXTRAPATHS, FILESPATH, LICENSE or
    LIC_FILES_CHKSUM, and an `unset` whose operand holds `${...}` or an
    override;
  - an `inherit` or `inherit_defer` of a class held in this layer
    (`classes/`, `classes-recipe/` or `classes-global/`), or of a class
    name that holds `${...}`;
  - an assignment to a name holding `${...}` (bitbake renames it when it
    finalizes the data, so it may set any variable);
  - a SRC_URI scheme other than `file`, `git`, `gitsm`, `https` and
    `http`;
  - any line that is none of the forms above.

  Inline python in a variable that no rule reads, and a python function or
  `def`, get an INFO line only once they pass the python checks above. The
  layer has anonymous python in both image recipes, the debug SSH key and
  fTPM EK recipes and the kernel append.

## The rules

A SRC_URI entry is named here by its scheme: a `file` entry is one with the
`file` scheme, a `git` entry one with the `git` scheme, and so on.

| Check | Rule | Result |
|---|---|---|
| `local-file` | Every `file` entry resolves in the recipe's search path (below). An entry that names a directory resolves to a directory; a glob needs one match. | A missing file is FAIL. |
| `unused-file` | A file under a recipe's `files/` or `${BPN}/` directory that no SRC_URI in the layer names. | INFO, never FAIL: open work adds files ahead of the SRC_URI line that names them. |
| `require` | Every `require` and `include` resolves, first next to the file that names it and then from the layer root. | An unresolved `require` is FAIL. An unresolved `include` is INFO, as bitbake treats it. A path that is not in the layer and is on the script's upstream list (`UPSTREAM_REQUIRES`; today `recipes-core/images/core-image-minimal.bb`) is INFO. |
| `git-pin` | Every `git` and `gitsm` entry has `protocol=https`. Its SRCREV is set in the recipe to 40 lowercase hex digits: `SRCREV_<name>` for a `name=<name>` entry, otherwise `SRCREV`; an entry without `name=` is named `default`, so a `SRCREV_default` the recipe sets, which bitbake reads first, must be pinned too. A `rev=` parameter, which bitbake takes in place of the SRCREV, must be 40 lowercase hex digits and the same as that SRCREV. AUTOREV anywhere in the recipe is FAIL. | `nobranch=1`, `branch=` or `tag=` is INFO: the revision is still the SRCREV, which must pin. A recipe or bbappend with no git entry and no AUTOREV is skipped. |
| `archive-checksum` | Every `http` entry is FAIL. Every `https` entry needs `SRC_URI[<name>.sha256sum]`, or `SRC_URI[sha256sum]` when it has no `name=`, as 64 lowercase hex digits. | An md5sum alone does not pass. |
| `licence` | Every `.bb` has LICENSE. Unless LICENSE is `CLOSED`, it needs LIC_FILES_CHKSUM, and each entry carries `md5=` (32 hex digits) or `sha256=` (64). | An image recipe that sets no SRC_URI and no LICENSE and requires an upstream image recipe is INFO (inherited). A bbappend that sets LICENSE is FAIL; one that sets LIC_FILES_CHKSUM is INFO. |

For each recipe, each check that applies to it prints one PASS line, or its
FAIL lines. `unused-file` prints one PASS line for each directory whose files
are all named.

## The search path for `file` entries

The search path is the FILESEXTRAPATHS directories, in order, followed by
OE-core's default FILESPATH bases next to the recipe. These are read from
OE-core at `layer_openembedded_core_commit` in
[manifest.lock](../../platform-image/manifest.lock),
5d1aa5c806c061a2994f4decb59016610f093213:

- `meta/classes-global/base.bbclass`, line 75. FILESPATH is built from three
  bases next to the recipe, in this order: `${FILE_DIRNAME}/${BP}`,
  `${FILE_DIRNAME}/${BPN}` and `${FILE_DIRNAME}/files`.
- `meta/classes-global/utils.bbclass`, lines 277-292 (`base_set_filespath`).
  FILESEXTRAPATHS is put before the bases, without its `__default:` marker.
  Each path is then repeated under every FILESOVERRIDES subdirectory, and the
  plain path comes last.
- `meta/conf/bitbake.conf`, lines 383-387. These define FILE_DIRNAME, say
  that FILESPATH is set in base.bbclass, and give FILESEXTRAPATHS its
  `__default:` value.

A bbappend's FILE_DIRNAME is the directory of the recipe it appends, which
lives in another layer. For a bbappend, the search path is therefore its
FILESEXTRAPATHS only.

## What it does not do

- **Override subdirectories.** It searches the plain bases only, not their
  FILESOVERRIDES subdirectories (machine, distro and architecture names). A
  file found only under such a subdirectory is reported missing.
- **Full variable expansion.** It does not do bitbake's full expansion. It
  reads no class (`inherit`), no configuration file and no other layer's
  recipe, so it cannot see a SRC_URI or LICENSE that comes from one; a class
  held in this layer exits 2. It runs no python. It reads no override other
  than `:append` and `:prepend`: on a variable a rule reads, or one a checked
  value expands, any other override exits 2.
- **Network fetches.** It fetches nothing. It does not check that a URL
  exists, that a SRCREV is on the remote or that a checksum matches the
  archive.
- **Vendor recipes.** It does not judge how this layer overrides vendor
  recipes (imx-atf, optee-os, u-boot-imx and firmware-ele-imx, for example).
  It does not judge the licence choices either.
