# ftpm — the image parse under `rpmb`

> **Status: NORMATIVE** · Scope: trusted-imx95 `ftpm`, `make platform-image-parse` (metadata only) · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

How the image parse takes the NV selector. The configuration is [build.md](build.md); the design is
[README.md](README.md), which also lists [what is not decided](README.md#open-questions-for-the-owner). The variables
are in [cli.md](cli.md#build-variables). Nothing here builds an image, programs a key, a fuse, a life-cycle state or
the RPMB key. No image was built with `rpmb` and no board has run one ([Still open](#still-open)).

## What the parse does with the selector

`scripts/platform-image-parse.sh` takes `TRUSTED_IMX95_FTPM_NV` (`reefs`, the default, or `rpmb`) from the environment
and passes it through to BitBake (`BB_ENV_PASSTHROUGH_ADDITIONS`), as `scripts/platform-image-build.sh` does. After
`bitbake -p` it:

1. reads the value BitBake holds for the `optee-ftpm` recipe (`bitbake -e optee-ftpm`, which includes the recipe default)
   and stops unless it is `reefs` or `rpmb`;
2. resolves the selection the standalone secure-world build would use (`scripts/ftpm-nv-select.sh`: the environment, the
   templates, the build's `conf/*.conf`) and stops if the two differ;
3. prints `fTPM NV backend <value> (TRUSTED_IMX95_FTPM_NV, <where it came from>)`;
4. checks that `optee-os` uses the same selection as the TA, and prints the protection level line the image will carry,
   `fTPM NV protection level '<line>' (optee-ftpm)`;
5. stops unless the endorsement key's handle and algorithm are the defaults, 0x81010001 and `rsa2048`
   ([EK lifecycle](README.md#ek-lifecycle)), and prints them;
6. runs the effective-value checks (`MACHINE`, `DISTRO`, `INIT_MANAGER`, `IMAGE_FEATURES`,
   `EXTRA_IMAGE_FEATURES`) for each image. Under `rpmb`
   the debug image skips itself (`bb.parse.SkipRecipe`, [build.md](build.md#the-defaults-each-provisional)), so the parse
   checks the production image only. The skip is proved: `bitbake -e trusted-imx95-image-debug` must fail with the
   recipe's own reason, and any other outcome stops the parse. It then prints
   `trusted-imx95-image-debug skipped under TRUSTED_IMX95_FTPM_NV=rpmb`.

| Selection | Images checked | Result |
|---|---|---|
| unset or `reefs` | `trusted-imx95-image`, `trusted-imx95-image-debug` | `OK` |
| `rpmb` | `trusted-imx95-image` | `OK`, debug image reported skipped |
| any other value | none | stops, naming the value |
| environment and BitBake differ | none | stops, naming both |

The parse sets no OP-TEE option: the `rpmb` set holds the RPMB key options at `n` and no set turns them on
([build.md](build.md)), and the parse does
not touch a board.

## What was checked

`test/platform_image_parse_test.sh` runs the script with a stub fetcher and a stub `bitbake` for each row of the table,
and checks that the selector is in the passed-through variables. `test/platform_image_ftpm_test.sh` checks this
document. Both run offline.

## The parses on a build host

Both selections were parsed from a clean clone, with the fetched tree and the build directory outside it and the host's
own tools. The host had no `en_US.UTF-8` locale, so BitBake was given a copy of the host's C.UTF-8 locale under that
name through `LOCPATH`. The debug image needs `TRUSTED_IMX95_DEBUG_SSH_PUBKEY`
([build.md](../platform-image/build.md)). It named a throwaway public key outside the clone and came from the
environment, because the parse refuses a `conf/local.conf` that differs from the template. Both variables were added to
`BB_ENV_PASSTHROUGH_ADDITIONS`. In one build directory:

```
make platform-image-parse
TRUSTED_IMX95_FTPM_NV=rpmb make platform-image-parse
```

Each exit status 0. The fetch checked out the `platform-image/manifest.lock` pins (NXP manifest
`imx-6.18.37-2.1.0.xml`), among them:

| Layer | Commit |
|---|---|
| `bitbake` | `acfe02fa38b5da9e6a36c6cedcf91d4fcbefbfbd` |
| `openembedded-core` | `5d1aa5c806c061a2994f4decb59016610f093213` |
| `meta-freescale` | `ca31f33c5b5e433939c5f8442d2de56925d638bd` |
| `meta-imx` | `2eb758f42cfb96042344815b7dd7755b06ba1e3b` |
| `meta-security` | `c0d1d6200e7a84c39fb940cb1f22aad4b0b3d808` |

The default selection's output after the fetch (`platform-image-fetch: OK (19 layers ...)`; `<clone>` is the
checkout); BitBake printed no warning:

```
Parsing of 3643 .bb files complete (0 cached, 3643 parsed). 6131 targets, 651 skipped, 1 masked, 0 errors.
platform-image-parse: fTPM NV backend reefs (TRUSTED_IMX95_FTPM_NV, the recipe default (<clone>/platform-image/recipes-security/optee/optee-ftpm-flags.inc))
platform-image-parse: fTPM NV protection level 'ftpm-nv-level: REE FS, no rollback protection' (optee-ftpm)
platform-image-parse: fTPM EK handle 0x81010001, algorithm rsa2048 (trusted-imx95-ftpm-ek)
platform-image-parse: trusted-imx95-image MACHINE=imx95-19x19-lpddr5-frdm-pro DISTRO=trusted-imx95 INIT_MANAGER=systemd
platform-image-parse: trusted-imx95-image-debug MACHINE=imx95-19x19-lpddr5-frdm-pro DISTRO=trusted-imx95 INIT_MANAGER=systemd
platform-image-parse: OK
```

The `rpmb` output after the fetch; BitBake printed no warning:

```
Parsing of 3643 .bb files complete (0 cached, 3643 parsed). 6131 targets, 652 skipped, 1 masked, 0 errors.
platform-image-parse: fTPM NV backend rpmb (TRUSTED_IMX95_FTPM_NV, the environment)
platform-image-parse: fTPM NV protection level 'ftpm-nv-level: RPMB' (optee-ftpm)
platform-image-parse: fTPM EK handle 0x81010001, algorithm rsa2048 (trusted-imx95-ftpm-ek)
platform-image-parse: trusted-imx95-image MACHINE=imx95-19x19-lpddr5-frdm-pro DISTRO=trusted-imx95 INIT_MANAGER=systemd
platform-image-parse: trusted-imx95-image-debug skipped under TRUSTED_IMX95_FTPM_NV=rpmb (development boards only)
platform-image-parse: OK
```

Under `rpmb` the script prints the skip line only after `bitbake -e trusted-imx95-image-debug` failed with the recipe's
own reason. Run by hand in the same build directory and environment, that command exits nonzero with
`Nothing PROVIDES 'trusted-imx95-image-debug'` and:

```
trusted-imx95-image-debug was skipped: the debug image is for development boards only: TRUSTED_IMX95_FTPM_NV = "rpmb" (production) is refused
```

So the default selection parses both images, and `rpmb` the production image, with the expected `MACHINE`, `DISTRO` and
`INIT_MANAGER`; each run prints its own selection's protection level line; and under `rpmb` the debug image is skipped
by its own recipe.

## Still open

The image was not built with `rpmb`: this was a parse only. Runtime RPMB access stays unconfirmed (no board ran it, no
RPMB key is programmed).
