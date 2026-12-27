# System Manager recipe pins check

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

`scripts/sm-recipe-pins-check.py` checks, offline, that the platform image's System Manager recipe
builds the firmware `system-manager/sm.lock` pins, and reports which of
`system-manager/patches/` the image route does not carry. It reads recipe, conf and lock files as
text. It never runs bitbake, fetches nothing and writes nothing.

## Why the two routes have to agree

The repository builds the Cortex-M33 System Manager two ways:

- `make system-manager` runs `scripts/sm-build.sh`, which clones imx-sm at `sm.lock`'s
  `sm_commit`, applies `system-manager/patches/` and builds the `sm_config` board config.
- The platform image builds meta-imx's `imx-system-manager` recipe, at
  `platform-image/manifest.lock`'s `layer_meta_imx_commit`, with the `platform-image/` layer on top.

`sm.lock` pins imx-sm as the NXP release the image is built from ships it, with the board config
meta-imx's machine conf names. If the recipe moved to another commit, config or monitor mode, the
firmware on the board would differ from the firmware this repository reviews and tests, and nothing
would say so. The check makes that drift a FAIL.

| `sm.lock` field   | What it is compared with                                              |
|-------------------|-----------------------------------------------------------------------|
| `sm_commit`       | the revision the recipe fetches, normally `SRCREV` (see **srcrev**)   |
| `sm_tag`          | `manifest.lock`'s `manifest_tag`; shown beside the recipe's `SRCBRANCH` |
| `sm_config`       | the resolved `SYSTEM_MANAGER_CONFIG` (machine conf over the recipe's include) |
| `sm_config_file`  | ends in `<sm_config>.cfg`                                             |
| `sm_monitor_mode` | the resolved `SYSTEM_MANAGER_MONITOR_MODE`                            |

## What it reads

The parser covers the part of BitBake syntax these files use:

- It joins backslash continuations and drops comments. It skips shell and python function bodies.
  Python that BitBake runs while parsing is the exception, because it can set any variable and the
  check never evaluates python: anonymous python in any header form (`python () {`, `python(){`,
  `python __anonymous () {`, with or without `fakeroot`), an event handler named by `addhandler`,
  inline python (`${@...}`) in a `:=` assignment (a variable flag's `X[f] :=` too), in a variable or
  flag name, or in any statement other than an assignment (`include`, `inherit`, `addtask`,
  `deltask`, `addpylib` and the like expand their arguments as they are read), a `def` whose header
  holds code (a default other than a literal, an annotation other than a name), a decorator, and an
  assignment to one of BitBake's internal `__` variables (it reads `__BBANONFUNCS` and
  `__BBHANDLERS` as python to run). Python reached through a variable counts the same: when one of
  those immediate expansions (a `:=` value on a variable, flag or override-qualified name, a
  statement's arguments, a variable name holding `${...}`) refers, at any depth, to a variable one
  of whose values in force holds `${@...}` (a plain `=` value a later `=` replaced does not count;
  an `:append`, `??=` or override-qualified value does), as with `HOOK = "${@...}"` then
  `X := "${HOOK}"`. A reference whose name is itself an expansion (`${${NAME}}`) counts when any variable
  holds python. The check fails on each, before it skips any form (see layer-override and parse
  below); with `--tree-only` the bbappends' are `FAIL parse` too.
- It reads `=`, `?=`, `??=`, `:=`, `+=`, `=+`, `.=` and `=.` in parse order. It also follows
  `require` and `include` (first the including file's directory, then every layer root, a directory
  holding `conf/layer.conf`) and `include_all`. An `include_all` that finds the file in more than
  one layer is `UNKNOWN parse`.
- It reads inherited classes where BitBake does: `inherit` looks for
  `classes-recipe/<name>.bbclass`, then `classes/<name>.bbclass`, in every layer root, and reads
  each class once per recipe. A class that `inherit_defer` names, or an inherited class that
  `BB_DEFER_BBCLASSES` lists, is read after the recipe and every bbappend. The classes in `INHERIT`
  (from the configuration files, looked up in `classes-global/`, then `classes/`) are read after all
  the configuration files, and after the `base` class when a given tree holds one. Their anonymous
  python, event handlers and assignments count like the recipe's own.
- It expands `${VAR}` for variables set plainly, and, with `--meta-imx`, `${MACHINE}` from
  `manifest.lock`'s `machine`.
- It treats the given trees as every layer BitBake reads. A `require`, `include` or class that no
  given tree holds (oe-core's tune files, poky's distro conf), or that two layers hold in different
  copies (which one BitBake reads depends on the `BBPATH` order, which the check does not
  establish), is not read, and the check prints `UNKNOWN parse` naming file:line. An `include` of a
  missing file is UNKNOWN too, since the check cannot tell that the file is absent from every layer.
  A statement the check does not interpret (`addfragments`, for example) and an assignment whose
  variable name is an expansion are UNKNOWN as well. The check never skips them silently.
- Values are resolved lazily, as BitBake does. A later plain `=` replaces an earlier value that holds
  inline python, so the machine conf's `SYSTEM_MANAGER_CONFIG` hides the inline python default of
  the include it requires. It does not hide an earlier unquoted value, or a `:=` value that does not
  expand: those still count as unresolved.
- It never guesses. A pin whose value holds inline python (`${@...}`), has an override-qualified
  assignment (`SRCREV:mx95`, `...:append`), is not quoted or refers to a variable no file read sets
  stops it with exit 2, naming file:line. A pin that no file read sets at all is a FAIL of its
  check. `SRC_URI` and `EXTRA_OEMAKE` do not stop it: a value that does not resolve there gives the
  UNKNOWN or INFO described under [Checks](#checks). The one exception is a recipe with no
  `SRCBRANCH`: the branch check then reads `SRC_URI`, and exits 2 when it does not resolve.

Conf files go in this order: every `conf/layer.conf` of the given trees and of `platform-image/`,
read as if all were in `BBLAYERS` (BitBake reads them before the machine and distro confs, so a
plain `=` there beats a recipe's `?=` or `??=` default); then the machine conf
(`meta-imx-bsp/conf/machine/<machine>.conf`) and the files it requires, then the image's distro conf
`platform-image/conf/distro/trusted-imx95.conf`. The recipe store is a copy of that, then the
recipe, then every bbappend whose name matches the recipe's version, in the given trees and under
`platform-image/`, and that BitBake reads.

BitBake reads a bbappend only when its own layer's `BBFILES` matches it, or a `BBFILES_DYNAMIC`
entry does whose collection a `layer.conf` read declares (or, for an entry with `!`, does not
declare), and no `BBMASK` entry masks it. `BBMASK` is taken from the confs above (layer confs,
machine conf, distro conf). Each entry is a regular expression searched in the file's path, as
BitBake does, and it masks recipes and bbappends alike. A bbappend BitBake does not read is neither
applied nor credited. It is UNKNOWN in the recipe store (`UNKNOWN parse`), since a configuration
file the check does not read can change `BBFILES` or `BBMASK`, and INFO in image-delta, where
leaving its patches uncredited can only fail.

`SRC_URI:remove` is recorded from every file the recipe store reads, wherever it is: a layer conf,
the machine or distro conf, the recipe or its includes, or any bbappend applied. With `--tree-only`
(no recipe), every `imx-system-manager` bbappend BitBake reads counts. A `:remove` scoped to another
recipe (`pn-<other>`) is skipped. BitBake drops every word of the final `SRC_URI` equal to a removed
word, so a patch whose `SRC_URI` item is removed is not credited. A `:remove` value the check cannot
expand credits no patch at all.

## Checks

Each check prints `PASS`, `FAIL`, `UNKNOWN` or `INFO <check>: <detail>`. UNKNOWN means the check
could not read or resolve something that can change a pin, so it does not certify the result. The
last line, unless the check stops with exit 2, is `SUMMARY sm-recipe-pins: PASS|UNKNOWN|FAIL`: FAIL
if any check fails, else UNKNOWN if any line is UNKNOWN, else PASS.

In-tree checks (always run):

- **lock**: `sm.lock` and `manifest.lock` are `key=value` lines with no duplicate key, read as
  `scripts/sm-build.sh` reads them (a duplicate or missing key, or a malformed line, is exit 2).
  FAIL if `sm_config_file` does not end in `<sm_config>.cfg`, if `sm_tag` is not `manifest_tag`, or
  if `sm_commit` is not 40 hex.
- **layer-override**: under `platform-image/` (`.bb`, `.bbappend`, `.inc`, `.bbclass`, `.conf`,
  `.conf.template`), FAIL, naming file:line, on:
  - any assignment, with any operator, override or flag, or an `unset`, of `SYSTEM_MANAGER_CONFIG`,
    `SYSTEM_MANAGER_MONITOR_MODE`, `IMX_SYSTEM_MANAGER_SRC`, `PREFERRED_VERSION_imx-system-manager`
    or a `PREFERRED_PROVIDER` for it, plain or `virtual/`. There is one exception: the distro conf
    (`platform-image/conf/distro/trusted-imx95.conf`) may set `SYSTEM_MANAGER_MONITOR_MODE` once,
    with a plain `=`, to the quoted `sm_monitor_mode` (a PASS naming the line). The distro conf is
    read after the layer confs and the machine conf and before the recipe, so that line beats
    meta-imx's `??=` default. A second assignment there, an `export`, an override or flag, another
    operator, or a value other than the lock's is a FAIL;
  - in an `imx-system-manager` bbappend, or with a `pn-imx-system-manager` override anywhere: any
    `SRCREV`, `SRCREV_<name>`, `SRCBRANCH` or `PV`; a `SRC_URI` set as a replacement (`=`, `:=`,
    `?=`, `:remove`, an override such as `SRC_URI:<machine>`) or through an override variable
    (`SRC_URI:pn-imx-system-manager:append`); a `SRC_URI` addition that joins onto an existing item
    (an `:append` or `.=` whose value does not start with a space, a `:prepend` or `=.` whose value
    does not end with one; `:append +=` and `:prepend =+` add the space themselves); a `SRC_URI` addition carrying anything other than local files (the
    `file` fetcher), or an item holding a `${...}` the check does not expand there (a `file` item
    whose path is `${X}` can expand to several items); an `unset` of any of these variables; an
    anonymous python function;
  - the old override syntax (`SRC_URI_append`, `SRCREV_append`) on any variable named above but the
    `PREFERRED_VERSION` and `PREFERRED_PROVIDER` ones (INFO only), in an `imx-system-manager` file
    or on a line that names the recipe. Elsewhere, for example
    `SYSTEM_MANAGER_CONFIG_append` in the distro conf, the check does not report it.

  The same rules hold for the files the layer's `imx-system-manager` files include or inherit, and
  for the classes a layer `.conf` or `.conf.template` adds to `INHERIT`, followed transitively
  wherever they sit, since BitBake reads them into the recipe. In those files every other form of
  python that runs at parse time (listed above) is a FAIL too, except python reached through a
  variable, which is a `FAIL parse`. A file in that chain the check cannot resolve is
  `UNKNOWN layer-override`. Every other line of an `imx-system-manager` file, or that names the recipe, is
  INFO.
- **image-delta**: for each `system-manager/patches/*.patch`, PASS if a bbappend under
  `platform-image/` adds a patch with the same SHA-256 (any name), else INFO. With `--strict-delta`
  it is a FAIL. The copy of a bbappend patch that counts is the one BitBake fetches: the first
  directory, in search order, of the `FILESEXTRAPATHS` that the bbappends BitBake reads for the
  recipe leave (with `${THISDIR}`). The check evaluates the value with BitBake's operator order: `=`
  and `:=` replace it, `.=`, `=.`, `+=` and `=+` change it in place, and `:prepend` and `:append`
  (and the old `_prepend` and `_append`) apply last, the last `:prepend` first. A patch is not
  counted as carried, with an INFO giving the reason, when that copy is not established: no named
  directory holds it ahead of the value the variable had before the bbappend (the recipe's and the
  configuration's, not read); a `FILESEXTRAPATHS` that is override-qualified, a `:remove`, holds an
  unexpanded `${...}` or is a `?=`/`??=` default with no plain assignment before it; a different
  copy in a subdirectory of a search directory (BitBake looks in `<dir>/<override>/` for each
  `FILESOVERRIDES` entry first); or different copies in the directories of two bbappends that both
  set the variable, or two that set it where one does more than put directories ahead of the
  earlier value (as `:prepend` and `=.` do), since the check does not establish their parse order. The operations in a file a bbappend includes count where the
  include sits, with `${THISDIR}` the included file's directory, as BitBake parses it. That holds
  for `:=` only, which expands `${THISDIR}` while the file is read: any other operator keeps the
  reference, which BitBake expands later for another file, so a `${THISDIR}` in a deferred
  assignment leaves the copy not established, as does an assignment to `THISDIR` or `FILE` in any
  file read. The copy is not established either when an include or class in the bbappend cannot be
  read, when a class it inherits sets `FILESEXTRAPATHS`, when the bbappend or a file it includes
  unsets that variable, when any file the recipe store reads sets or unsets `FILESPATH`, or when a
  deferred class sets either variable after every bbappend. For the search path, the bbappends of
  every given tree count, meta-imx's among them, not only the layer's. When every search path
  resolves, a patch file that is in no directory the bbappends name, nor in `files/` or
  `imx-system-manager/` beside the bbappend, nor in a direct subdirectory of one of these, is exit 2. Only a bbappend that BitBake reads
  (`BBFILES`, `BBFILES_DYNAMIC`, `BBMASK`, above) and that applies to the recipe the image builds
  counts: `imx-system-manager_%.bbappend`, or one whose version matches the meta-imx recipe's file
  name. Any other bbappend gets an INFO saying its patches are not counted as carried; with
  `--tree-only` the recipe's version is not known, so a versioned bbappend never counts there. A
  patch that a `SRC_URI:remove` takes out (above) is not counted either. The patches a bbappend adds
  are its `SRC_URI` additions and those of every file it requires, includes or inherits, as the
  recipe store parsed them; a deferred class's additions do not count. Each value is expanded before
  its words and their parameters are read, as BitBake reads them. A word is a patch when OE's patch
  step applies it: `apply=` read as a boolean (`yes`, `y`, `true`, `t`, `1`; `no`, `n`, `false`,
  `f`, `0`; any case), else a `.patch` or `.diff` name. A patch is not counted, with an INFO, when
  its value does not expand, its `apply=` is not a boolean, a parameter has no value, it has a
  `mindate`, `maxdate`, `minrev`, `maxrev`, `rev`, `notrev`, `minver`, `maxver` or `patchdir`
  parameter or a strip level other than 1, it is compressed, or a fetcher other than `file` fetches
  it. A patch counts only when its `SRC_URI` item is a word of the final `SRC_URI`, resolved from
  every operation the recipe store reads in parse order: `=`, `?=`, `??=`, `+=`, `=+`, `.=`, `=.`
  and `unset`, then every `:prepend` and `:append` (BitBake adds no space, so one that does not
  start or end with a space joins onto the neighbouring word), then every `:remove`. With
  `--tree-only` the recipe's own value stands as one word no patch item equals. A later assignment
  or `unset` in the same file, or a `.=` or `:append` that joins onto the item, leaves the patch not
  carried. The final `SRC_URI` is not established, and no patch counts, when any file the recipe
  store reads holds python that runs at parse time; when an include, class or statement in the
  recipe, a bbappend or a deferred class cannot be read; or when it has a `SRC_URI :=`, an unquoted
  value or one that does not expand, the old `_append` syntax, an operator other than `=`, `+=` or
  `=+` on an `:append` or `:prepend`, an `unset` of a `:remove`, or an override-qualified `SRC_URI`
  other than `:append`, `:prepend` and `:remove`. An `:append` or `:prepend` may carry
  `:pn-imx-system-manager` after it. Before it, or alone, that override is not resolved:
  `SRC_URI:pn-imx-system-manager = ...` replaces the value through `OVERRIDES`, and
  `SRC_URI:pn-imx-system-manager:append` sets that override. A form scoped to another recipe
  (`pn-<other>`) is skipped. A patch is not established either when another bbappend replaces
  `SRC_URI` (any operator but `+=` and `=+`) or joins text onto a neighbouring word, since whether
  that happens before or after the patch's bbappend depends on the bbappend parse order, which the
  check does not establish. BitBake applies the patches in `do_patch`, so none counts, with an INFO
  naming the line, when any file the recipe store reads deletes that task (`deltask do_patch` or
  `deltask patch`, among other tasks or through a variable; a `deltask` list that does not expand
  counts too), sets `do_patch[noexec]` (any value: BitBake reads any non-empty string, `"0"` among
  them, as true) or `do_patch[prefuncs]`, defines `do_patch` or an `:append`, `:prepend` or override
  of it, exports a class's `do_patch` with `EXPORT_FUNCTIONS`, or unsets it. Each image-only patch
  gets an INFO with a one-line reason. For the build-date patch the reason cites the
  `scripts/sm-build.sh` lines the script finds when it runs; for any other it says that no
  standalone counterpart is recorded.

Recipe checks (with `--meta-imx`):

- **recipe-path**: FAIL if `meta-imx-bsp/recipes-bsp/imx-system-manager/` holds no
  `imx-system-manager_*.bb` or more than one, or if `meta-imx-bsp/conf/machine/<machine>.conf` is
  missing. The FAIL says that `sm.lock`'s comment and this page's [Citations](#citations) name a
  file that has moved.
- **srcrev**: the revision BitBake fetches equals `sm_commit`: the `rev=` of the one git item in the
  final `SRC_URI`, else `SRCREV_<name>` for an item with a `name=`, else `SRCREV`. It is UNKNOWN
  when the final `SRC_URI` is not established (as in image-delta), holds no git item or more than
  one, or the item has a `tag=`. With no single meta-imx recipe it is UNKNOWN (not run), beside the
  recipe-path FAIL.
- **branch**: INFO only. It shows `SRCBRANCH` (or `SRC_URI`'s `branch=`) beside `sm_tag`, and does
  not compare them: a branch and a tag can name one commit.
- **config**: the resolved `SYSTEM_MANAGER_CONFIG` equals `sm_config`.
- **monitor-mode**: the resolved `SYSTEM_MANAGER_MONITOR_MODE` equals `sm_monitor_mode`.
- **config** and **monitor-mode** also read `EXTRA_OEMAKE` as make gets it (`+=`, `.=`, `:append`,
  `:prepend` and references followed): the last `CONFIG=` and `M=` there must equal `sm_config` and
  `sm_monitor_mode`, a missing one fails, and a value the check cannot resolve (`:remove`, another
  override, inline python, an unset reference, a `$` or backquote left for the shell, no
  `EXTRA_OEMAKE` at all) is UNKNOWN. make takes every assignment operator on its command line: `=`,
  `:=`, `::=` and `:::=` set the value, `+=` appends to an earlier one and `?=` after an earlier one
  keeps it; `!=`, `+=` or `?=` with no earlier value, `--eval` or `-E`, and an argument holding `=`
  that does not parse as an assignment are UNKNOWN. A layer bbappend whose `EXTRA_OEMAKE` passes `M`
  or `CONFIG` with any assignment operator, or a reference, fails layer-override. make can also get
  arguments outside `EXTRA_OEMAKE`: a bbappend that defines, extends, unsets, deletes, exports or
  flags `do_compile`, `oe_runmake` or `oe_runmake_call`, or any `MAKEFLAGS`, `MFLAGS`,
  `GNUMAKEFLAGS`, `MAKEOVERRIDES` or exported `M` or `CONFIG`, turns an `EXTRA_OEMAKE` verdict
  that would pass into UNKNOWN (a wrong or missing value still fails), and fails layer-override in this layer's System Manager files.
- **parse**: FAIL, naming file:line, for each anonymous python function, event handler, `:=` inline
  python or other python that runs at parse time (listed above) in the recipe, the files it
  requires, the classes it, its bbappends or the configuration inherit, the configuration files, or
  the bbappends applied to it. The values above cannot be vouched for past it.
- **recipe-selection** (with `--meta-freescale` too):
  - It lists every `imx-system-manager_*.bb` in the trees and under `platform-image/`, with its `PV`
    (from the file, else the file name). A recipe a `BBMASK` entry masks, that no `BBFILES` entry
    matches, or that its `BBFILES_DYNAMIC` entry excludes is left out, with an UNKNOWN naming why: a
    configuration file the check does not read can change any of them.
  - For each, it gives the layer's collection and `BBFILE_PRIORITY_<collection>`, and whether
    `BBFILES` or `BBFILES_DYNAMIC` parses it.
  - It reads `PREFERRED_VERSION_imx-system-manager` from the machine and distro confs and the layer
    confs.
  - Then it picks what BitBake would pick: among the recipes of the preferred version if one is set,
    else among all of them, the highest layer priority, then the highest version.
  - A dynamic-layer recipe whose collection no given `layer.conf` declares may or may not be parsed.
    The check tries both cases. INFO names the selected recipe when all cases agree.
  - FAIL if the selected recipe is not the meta-imx one whose `SRCREV` the srcrev check read.
  - UNKNOWN "selection not settled", naming what is missing, when the files do not decide it (a
    priority that is not a plain number, a layer's collections that cannot be read, a winner that
    depends on a collection no given `layer.conf` declares, two recipes of equal priority and
    version, or no recipe left to select).
  - Without `--meta-freescale` the check does not run, and says so with an UNKNOWN: which recipe
    BitBake selects is not established. With `--tree-only` the recipe checks are INFO "not run".

## Citations

meta-imx at `layer_meta_imx_commit` `2eb758f42cfb96042344815b7dd7755b06ba1e3b`. The lock names the tag
`rel_imx_6.18.37_2.1.0`; upstream now tags this commit `rel_imx_6.18.37_2.1.0_v1`
([build.md](../secure-world/build.md)):

- `meta-imx-bsp/recipes-bsp/imx-system-manager/imx-system-manager_2026q3.bb`
  - lines 14-15: `SRC_URI`, `IMX_SYSTEM_MANAGER_SRC`
  - line 16: `SRCBRANCH`
  - line 17: `SRCREV`
  - line 19: `require` of the include
- `meta-imx-bsp/recipes-bsp/imx-system-manager/imx-system-manager.inc`
  - line 13: `SYSTEM_MANAGER_CONFIG` default
  - lines 17-23: `EXTRA_OEMAKE`, passing the config and the monitor mode to make
  - line 24: `SYSTEM_MANAGER_MONITOR_MODE` weak default
- `meta-imx-bsp/conf/machine/imx95-19x19-lpddr5-frdm-pro.conf`
  - line 9: `require` of `imx95-evk.inc`
  - line 29: `SYSTEM_MANAGER_CONFIG`
- `meta-imx-bsp/conf/layer.conf`
  - lines 5-6: `BBFILES`
  - lines 8-10: collection `fsl-bsp-release`, priority 8

meta-freescale at `layer_meta_freescale_commit` `ca31f33c5b5e433939c5f8442d2de56925d638bd`:

- `conf/machine/include/imx95-evk.inc`
  - lines 1-2: `require`s
  - lines 34-39: `SYSTEM_MANAGER_CONFIG` as inline python, replaced by the machine conf's line 29
- `conf/layer.conf`
  - lines 8-10: collection `freescale-layer`, priority 5
  - lines 42-81: `BBFILES_DYNAMIC`, the `arm-toolchain` entry at line 60
- `dynamic-layers/arm-toolchain/recipes-bsp/imx-system-manager/imx-system-manager_2026q1.bb`
  - lines 18-19: `SRCBRANCH`, `SRCREV` (another imx-sm commit)
  - line 21: `require`
  - line 23: monitor mode through `PACKAGECONFIG`, not `SYSTEM_MANAGER_MONITOR_MODE`

In this repository:

- `system-manager/sm.lock`: the pins.
- `platform-image/manifest.lock`: `manifest_tag`, `machine` and the layer commits.
- `platform-image/recipes-bsp/imx-system-manager/imx-system-manager_%.bbappend`
  - line 7: `FILESEXTRAPATHS`
  - line 8: the build-date patch added to `SRC_URI`
  - lines 9-12: patches 0001 to 0004 added to `SRC_URI`
- [build.md](build.md)
  - section 1: the pins
  - section 4: how this repository carries its own changes

## Findings

Run on meta-imx `2eb758f` and meta-freescale `ca31f33`, the pins agree:

- `SRCREV` is `sm_commit` (`eec2328`).
- `SYSTEM_MANAGER_CONFIG` resolves to `mx95frdm-pro` from the machine conf.
- `SYSTEM_MANAGER_MONITOR_MODE` is 0, equal to `sm_monitor_mode=0`: the image's distro conf assigns it once, over the
  weak default of 2 in the recipe's include.
- The platform-image layer overrides none of the others.

The run as a whole ends in `SUMMARY sm-recipe-pins: FAIL`, exit 1, because the check does not evaluate python:

- Three `FAIL parse` lines name python in meta-freescale classes that runs at parse time:
  `classes/machine-overrides-extender.bbclass` lines 60 and 82 (event handlers) and
  `classes/fsl-dynamic-packagearch.bbclass` line 32.
- `srcrev`, and the `EXTRA_OEMAKE` part of `config` and `monitor-mode`, are UNKNOWN. So are the files outside the two
  trees: poky's distro conf, and oe-core's tune file and `deploy` class.
- `image-delta` counts no patch as carried, since that python could set `SRC_URI`. So `--strict-delta` fails with
  these trees.

`--tree-only` on this repository exits 0 with UNKNOWN, for poky's distro conf alone, and finds all four patches
carried.

**Recipe selection.** BitBake selects meta-imx's `imx-system-manager_2026q3.bb`:

- Its layer, `fsl-bsp-release`, has priority 8.
- meta-freescale's `imx-system-manager_2026q1.bb` sits in a layer of priority 5.
- That meta-freescale recipe is only parsed when the `arm-toolchain` collection is in `BBLAYERS`
  (the image's `bblayers.conf.template` lists `meta-arm-toolchain`).
- Either way the meta-imx recipe wins. No conf read sets `PREFERRED_VERSION_imx-system-manager`.
- The selection does not depend on the conf files the check does not read: `local.conf` and
  poky's distro conf. A `PREFERRED_VERSION` set there would change it.

**Image delta.** The image carries the four patches in `system-manager/patches/` (0001 to
0004). The bbappend adds byte-identical copies from its `files/` directory, one `SRC_URI` line
each, after the build-date patch, so `make system-manager` and the platform image apply the same
patches to the same commit. `--strict-delta` fails when a copy drifts from its source by a single
byte. The bbappend changes only `FILESEXTRAPATHS` and `SRC_URI`: the configuration name stays the recipe's, and the
layer-override check still reports any `SYSTEM_MANAGER_CONFIG` line in the layer as a FAIL.

The one image-only patch, the build-date patch in the bbappend, fixes the firmware's build date
for bitbake. `scripts/sm-build.sh` gets the same result another way, with a `date` shim; the INFO
line cites its lines.

## How to run it

```sh
# In-tree checks only (no layer trees needed):
python3 scripts/sm-recipe-pins-check.py --tree-only

# Fail on every system-manager patch the image does not carry:
python3 scripts/sm-recipe-pins-check.py --tree-only --strict-delta

# Exit 1 on UNKNOWN too (a file not read, a form not resolved):
python3 scripts/sm-recipe-pins-check.py --tree-only --strict

# Recipe checks, with meta-imx and meta-freescale checked out at manifest.lock's commits
# in a directory outside the clone:
python3 scripts/sm-recipe-pins-check.py --meta-imx <meta-imx> --meta-freescale <meta-freescale>
```

`--root DIR` points at another checkout of this repository (default: the script's own). The check
does not verify the layer trees' commits; check them out at `manifest.lock`'s commits first. Exit
0 is a pass or UNKNOWN, 1 is any FAIL, 2 is a usage error or input it cannot parse. With
`--strict`, an UNKNOWN exits 1 too, so a result the check cannot certify never passes.

The tests are in `test/sm_recipe_pins_check_test.sh`. They build scratch trees at run time from
`sm.lock`'s values.
