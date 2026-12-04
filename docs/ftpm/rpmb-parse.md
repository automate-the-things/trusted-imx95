# ftpm — the image parse under `rpmb`

> **Status: PROPOSED** · Scope: trusted-imx95 `ftpm`, `make platform-image-parse` (metadata only) · Last verified: 2026-12-04
> How the image parse takes the NV selector. The configuration is [build.md](build.md); the design is
> [README.md](README.md). Issue #378. Nothing here builds an image, programs a key, a fuse, a life-cycle state or the
> RPMB key.

## What the parse does with the selector

`scripts/platform-image-parse.sh` takes `TRUSTED_IMX95_FTPM_NV` (`reefs`, the default, or `rpmb`) from the environment
and passes it through to BitBake (`BB_ENV_PASSTHROUGH_ADDITIONS`), as `scripts/platform-image-build.sh` does. After
`bitbake -p` it:

1. reads the value BitBake holds for the `optee-ftpm` recipe (`bitbake -e optee-ftpm`, which includes the recipe default)
   and stops unless it is `reefs` or `rpmb`;
2. resolves the selection the standalone secure-world build would use (`scripts/ftpm-nv-select.sh`: the environment, the
   templates, the build's `conf/*.conf`) and stops if the two differ;
3. prints `fTPM NV backend <value> (TRUSTED_IMX95_FTPM_NV, <where it came from>)`;
4. runs the effective-value checks (`MACHINE`, `DISTRO`, `INIT_MANAGER`, `IMAGE_FEATURES`) for each image. Under `rpmb`
   the debug image skips itself (`bb.parse.SkipRecipe`, [build.md](build.md#the-defaults-each-provisional)), so the parse
   checks the production image only and prints `trusted-imx95-image-debug skipped under TRUSTED_IMX95_FTPM_NV=rpmb`.

| Selection | Images checked | Result |
|---|---|---|
| unset or `reefs` | `trusted-imx95-image`, `trusted-imx95-image-debug` | `OK` |
| `rpmb` | `trusted-imx95-image` | `OK`, debug image reported skipped |
| any other value | none | stops, naming the value |
| environment and BitBake differ | none | stops, naming both |

The parse sets no OP-TEE option: the RPMB key options stay `n` in every set ([build.md](build.md)), and the parse does
not touch a board.

## What was checked

`test/platform_image_parse_test.sh` runs the script with a stub fetcher and a stub `bitbake` for each row of the table,
and checks that the selector is in the passed-through variables. `test/platform_image_ftpm_test.sh` checks this
document. Both run offline.

## Still open

The Yocto parse with `rpmb` on a build host is not recorded here; [build.md](build.md) still says no Yocto build parsed
or built the image with `rpmb`. The command is:

```
TRUSTED_IMX95_FTPM_NV=rpmb make platform-image-parse
```

Its result, with the date and the pinned manifest it ran against, goes in this file when it has run. Runtime RPMB access
stays unconfirmed (no board ran it, no RPMB key is programmed).
