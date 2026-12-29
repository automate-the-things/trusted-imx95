# secure-world — the pinned, reproducible build

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

How BL31 and OP-TEE are built here. The design is [architecture.md](architecture.md) and
[ftpm/README.md](../ftpm/README.md); every target, flag and exit code is in [cli.md](cli.md).

`make secure-world` builds the Cortex-A secure world from public sources pinned in
[secure-world/bsp.lock](../../secure-world/bsp.lock): TF-A BL31 for i.MX 95 with the OP-TEE dispatcher, and OP-TEE
OS with the fTPM TA and the PKCS#11 TA linked in as early TAs. Nothing is flashed or signed for the board. No RPMB key
is programmed and no fuse is touched. The board check is [below](#step-c-on-the-board).

## The command

```sh
make secure-world
# or, choosing the directories:
make secure-world SW_WORK=/path/to/work SW_OUT=/path/to/out SW_CACHE=/path/to/cache
```

`scripts/secure-world-build.sh` does the work. By default it uses `trusted-imx95/secure-world/` under
`$XDG_CACHE_HOME` (or `~/.cache`) for `work/` (sources and build trees, recreated on every run) and `cache/` (the
toolchain tarball and the wheels, reused only after their SHA-256 matches again). It writes the artefacts to
`.secure-world/out/` in the checkout, which git ignores. The sources stay outside the checkout because `make security`'s
tree scan reads every file under it, ignored or not, and the fetched TF-A tree carries test private keys. A non-empty
work directory that the script did not make (it has no `.secure-world-build-work` marker) is refused.

`make secure-world-check-lock` runs the offline checks and builds nothing; `test/secure_world_build_test.sh` runs them
in `make test`. They cover:

- the lock file: names, value forms, allowed hosts and the allowed source repositories;
- the windows: `BL32_BASE`, `BL32_SIZE`, `SM_SECURE_BASE` and `SM_SECURE_END + 1` are 2 MiB aligned; the BL32 and BL31
  windows lie inside the secure window and do not overlap; the BL31 window is `0x8A200000`, size `0x00040000`, the
  pinned TF-A's own constants;
- the System Manager grant: the secure window equals the one `DDR EXEC` line of `system-manager/ap-s-grants.txt`;
- the boot container (`scripts/ahab/boot-image.yaml`): `tee.bin` is loaded and entered at `BL32_BASE`, and `bl31.bin`
  at `BL31_BASE`;
- the fTPM NV selection, the OP-TEE hardening set, the event-log setting and the TF-A release set read from `platform-image/`.

The output directory holds:

| File | What it is |
|---|---|
| `bl31.bin` | TF-A BL31, `PLAT=imx95 SPD=opteed`, release build |
| `tee.bin` | OP-TEE OS, `core/tee-raw.bin` of the build, which the release's recipe also deploys as `tee.bin` |
| `SHA256SUMS` | `sha256sum` of the two, checkable with `sha256sum -c SHA256SUMS` |
| `build-info.txt` | One line each: `lock` (its digest), `release`, `tfa`, `tfa-posture`, `optee`, `ftpm`, `ftpm-nv`, `tee-sha256` (the SHA-256 of `tee.bin`), `toolchain`, `ta-signing`, `optee-hardening`, `optee-board`, `optee-cves`, `vendor-make-env`, `SOURCE_DATE_EPOCH`, `reproducible`, and the SHA-256 of each artefact |

**Host.** x86_64 Linux with glibc, with `git`, `curl`, `make`, `tar`, `xz`, `sha256sum`, CPython 3.13 and `uv` on
`PATH`, and network access to the pinned URLs only: github.com, developer.arm.com and PyPI. The lock check refuses
any `*_REPO` or `*_URL` pin whose host is not github.com or developer.arm.com (exact host names; a user, a port or a
lookalike name is refused), before anything is fetched. The script checks the
architecture and each tool and stops at the first that is missing, naming it. The project's Alpine (musl) `toolchain` stage cannot
run Arm's glibc-hosted toolchain or install the lock's glibc wheels, so `make docker-run` does not build this. CI uses
the Dockerfile's `secure-world` stage instead (`make docker-build-sw`; below).

**Vendor make environment.** Every vendor `make` (BL31, the OP-TEE dev kit, the fTPM TA, OP-TEE) runs under
`env -i` with only `PATH=<work>/venv/bin:/usr/local/bin:/usr/bin:/bin`, `HOME=<work>/home`, `LC_ALL=C`, `TZ=UTC` and
`SOURCE_DATE_EPOCH`; `make` is the one on the caller's `PATH`, by absolute path. A caller's `CFLAGS`, `MAKEFLAGS`,
`CC`, `CROSS_COMPILE` or any other variable does not reach a vendor build; the compiler is named only by
`CROSS_COMPILE` on each make command line. `build-info.txt` records this (`vendor-make-env:`), and the unit test
checks the variables every stubbed make starts with.

## The pins

The release is the accepted BSP baseline ([plan 377](../plans/377.md#owner-questions)). Changing the release means
re-reading every value below from the new release's manifest and recipes and editing the lock file. These follow the
pins too:

- the BL31 constants and the cited TF-A lines in `scripts/secure-world-build.sh`;
- the load addresses in `scripts/ahab/boot-image.yaml` and the grant in `system-manager/ap-s-grants.txt`, if a window moves;
- the OP-TEE revision table of `scripts/secure-world-bootlog-check.py`;
- the configuration digest and the hashes under [Reproducibility](#reproducibility);
- the recipe pins of the platform image ([recipe-pins.md](recipe-pins.md)).

| Pin | Value | Read from |
|---|---|---|
| NXP Linux BSP release | `lf-6.18.37-2.1.0`; `imx-manifest` commit `0c44ab18abe471b4326037b61893f4e69b6fc182` | The tag, peeled |
| meta-imx | commit `2eb758f42cfb96042344815b7dd7755b06ba1e3b`, which the public repository tags `rel_imx_6.18.37_2.1.0_v1` | `imx-6.18.37-2.1.0.xml` in that manifest names the tag `rel_imx_6.18.37_2.1.0`. That tag is at commit `840f8da0f3350bf389067f84922c7436efde0653`, two commits before the pin; the two change only CA certificate and `python3-certifi` files, so every recipe named here is the same at both |
| TF-A BL31 | `nxp-imx/imx-atf`, commit `af9eb2c1748ee3abc0ead7dc76e462f50c573036` (branch `lf_v2.14`; the pin is the commit) | `meta-imx-bsp/recipes-bsp/imx-atf/imx-atf_2.14.bb` in meta-imx: its `SRCREV`. The release manifest itself lists no imx-atf entry. Its tree has `plat/imx/imx9/imx95`. The lock pins the release tag too (`TFA_TAG`, `lf-6.18.37-2.1.0`), and the build fetches it and fails unless it peels to the commit; it then prints `imx-atf: tag <TFA_TAG> peels to <TFA_COMMIT>`. After the fetch the build also reads the lines the docs cite in the fetched tree, `plat/imx/imx9/imx95/platform.mk:63-64` (`BL32_BASE ?= 0x8C000000`, `BL32_SIZE ?= 0x02000000`) and `plat/imx/imx9/imx95/include/platform_def.h:33-34` (`BL31_BASE U(<BL31_BASE>)`, `BL31_LIMIT U(<BL31_BASE + BL31_SIZE>)`), blanks squeezed, prints `imx-atf cites: OK` and fails naming the first line that differs. The public repository's tag is annotated and peels to `af9eb2c` (`git ls-remote`). The lock check takes only this repository and requires `TFA_TAG` to equal `LF_RELEASE` |
| OP-TEE OS 4.10 | `nxp-imx/imx-optee-os`, branch `lf-6.18.37_2.1.0`, commit `99f40897dd1fc28b4c792773b167e3db629db2ff` | `optee-os_4.10.0.imx.bb` in meta-imx |
| `SM_SECURE_BASE` `0x8A000000`, `SM_SECURE_END` `0x8DFFFFFF` (inclusive; the A55 secure window) | The vendor defaults and the System Manager window's end | TF-A assumes the SM made the window secure-only and does not check it, so on the board the vendor defaults are unconfirmed against the System Manager configuration that runs there. The script refuses a `BL32_BASE`/`BL32_SIZE` window that is not inside this one, so a BL32 move outside it is an offline error, and refuses a pair that differs from the `DDR EXEC` grant in `system-manager/ap-s-grants.txt`, also offline. Against the real SM configuration, every `make system-manager` build (`scripts/sm-build.sh`, after the patches apply and before `make`) checks two things: the `AP-S` agent's grants equal that allowlist (`scripts/sm-grants-check.sh --ap-s`), and no other DDR grant, of `AP-NS`, of any other agent or LM, of a `DOMn` domain (`ELE`, `V2X`), or before the first LM, overlaps `SM_SECURE_BASE` to `SM_SECURE_END` (`scripts/sm-grants-check.sh --secure-window`, which also fails on any DDR line whose range it cannot read). Either failure stops the build. The pinned file grants the `ELE` and `V2X` domains DDR over the window, so the third System Manager patch splits those grants around it ([SM build.md section 7b](../system-manager-config/build.md#7b-this-repositorys-third-delta-no-ddr-grant-over-the-secure-window)) |
| fTPM TA | `OP-TEE/optee_ftpm`, tag `4.10.0`, commit `a09269b15de635e1816fe832e26adfbfb44c5455` | The tag, peeled |
| TPM 2.0 reference | `microsoft/ms-tpm-20-ref`, commit `98b60a44aba79b15fcce1c0d1e46cf5918400f6a` | The commit `optee_ftpm`'s README names |
| Toolchain | Arm GNU Toolchain 15.2.Rel1 (GCC 15.2.1), `aarch64-none-linux-gnu`, tarball SHA-256 `9a685b335bd709d683a8c782253c37e8c36c10e6924e59e39d4769b02132eb43` | Arm's published `.sha256asc`. GCC 15 matches the release's Yocto (`GCCVERSION 15.%`) |
| Python wheels | `cryptography` 50.0.2, `cffi` 2.1.1, `pycparser` 3.12, `pyelftools` 0.33, each by SHA-256 | PyPI |

OP-TEE 4.10 has no fTPM TA in its own tree, so the TA is `optee_ftpm` at the tag matching that version, as
[ftpm/README.md](../ftpm/README.md) question 2 asks. `optee_ftpm` uses OP-TEE's crypto and `libmbedtls`, so
`ms-tpm-20-ref`'s `wolfssl` submodule is not fetched. `uv` only installs the hash-checked wheels. It is pinned in the CI image
(`scripts/tool-pins.sh`); on a host it is the one on `PATH`.

Two choices to know:

- **BL31 is NXP's `imx-atf`** at the commit the BSP release's recipe names, with `PLAT=imx95 SPD=opteed`. This repository counts `imx-atf` as upstream TF-A ([SPEC.md](../SPEC.md), `secure-world` row). `make secure-world` builds this BL31 with the pinned OP-TEE. That the BL31 boots and starts this
  OP-TEE on the board is not checked. The pin is a commit on NXP's `lf_v2.14` branch; the tag `TFA_TAG` only names it, and the build checks that the tag peels to it.
- **The OP-TEE platform is `imx-mx95evk`.** This OP-TEE tree has no FRDM-IMX95-PRO flavour: `mx95evk` is the only
  i.MX 95 flavour in `core/arch/arm/plat-imx/conf.mk`, and the release's OP-TEE recipe maps the `mx95` machines to
  it. The FRDM-Pro machine is one of them through the shared `imx95-evk.inc`; that this mapping applies was not
  checked further. Whether its DDR size and console UART suit the FRDM-IMX95-PRO is checked on the board in
  step (c).

### BSP-only TF-A services

What NXP's `imx-atf` carries that upstream `v2.15.0` lacks on the i.MX 95, from its public sources, each
with its consumer. The pinned BL31 is `imx-atf`, so the
first three are **provided by the pin** (the tree has `imx95_m7.c` and `imx95_lmm.c`); that a consumer needs them
on the board is not checked:

| Service | Consumer | State |
|---|---|---|
| SRC SiP call for the Cortex-M7 (`imx95_m7.c`: set reset address, prepare, start, stop, query) | Linux remoteproc for the M7, on NXP's BSP (by the fork's code comments; not checked against the kernel) | Provided by the pin; use on the board open |
| LMM SiP call (`imx95_lmm.c`: boot or force-shutdown a logical machine) | A Linux-side start or stop of another logical machine over the secure SCMI agent; no consumer found in this repository | Provided by the pin; use on the board open |
| SCMI base protocol compiled in | Agent discovery for the M7 code; no other consumer found | Provided by the pin; use on the board open |
| FF-A shared-memory helper with `SPD=trusty` | none found: this build uses `SPD=opteed` | Not needed |

Still open: whether the M7 is driven from Linux, and that this BL31 boots and starts OP-TEE on the
board.

## The flags

TF-A: `PLAT=imx95 SPD=opteed BL32_BASE=0x8C000000 BL32_SIZE=0x02000000 bl31`, the `imx-atf` platform `imx95` build arguments this repository uses. The `BL32_BASE`/`BL32_SIZE` pair is the lock's, and OP-TEE gets the same values below as `CFG_TZDRAM_START`/`CFG_TZDRAM_SIZE`.

TF-A release set, on the same `bl31` make line: `DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0`, the `TRUSTED_IMX95_TFA_RELEASE` line of [imx-atf-flags.inc](../../platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc). The image's `imx-atf` bbappend requires the same file, so both builds take one set. The script refuses a set that is not `NAME=value` words, repeats a name, lacks `DEBUG=0` or names `PLAT`, `SPD`, `BL32_BASE`, `BL32_SIZE`, `CROSS_COMPILE` or `BUILD_BASE`. The posture these arguments resolve to is measured in [tfa-posture.md](tfa-posture.md).

BL31 posture gate: each build also prints make's own database of the `bl31` line (`-p -n` in place of `-j`) and
judges it with `tfa-posture-check.py --make-db`, the stack protector open by name; a setting not met stops the build
before anything is published, and `build-info.txt` records the judged values on its `tfa-posture:` line.

OP-TEE, set on each OP-TEE make:

| Flag | Why |
|---|---|
| `PLATFORM=imx-mx95evk CFG_ARM64_core=y` | The i.MX 95 flavour; a 64-bit core |
| `CFG_TEE_CORE_LOG_LEVEL=0 CFG_TEE_TA_LOG_LEVEL=0` | The release recipe's log levels |
| `CFG_REE_FS=y CFG_RPMB_FS=n CFG_INSECURE=y` | Secure storage on the REE file system by default. RPMB needs its key programmed, once and irreversibly: the owner's decision ([ftpm/README.md](../ftpm/README.md#nv-storage)). Without RPMB the REE FS has no rollback counter in this tree and opens no object unless `CFG_INSECURE=y`, so the default selection carries it ([Production configuration](#production-configuration)); the `rpmb` selection carries `CFG_INSECURE=n` |
| `CFG_REE_FS_TA=n CFG_SECSTOR_TA_MGMT_PTA=n` | No TA is loaded from the file system. The PTA that installs TAs into REE FS storage needs REE FS TA support and would not link |
| `CFG_PKCS11_TA=y` | The PKCS#11 TA (already the default; stated) |
| `CFG_TZDRAM_START=0x8C000000 CFG_TZDRAM_SIZE=0x02000000` | OP-TEE's secure DRAM window, from the lock's `BL32_BASE` and `BL32_SIZE`, the same pair the BL31 make call gets as `BL32_BASE=` and `BL32_SIZE=`. The values are NXP's vendor defaults. The two builds must agree, or OP-TEE would run in memory the normal world can reach; the unit test checks every make call carries the lock's pair. Offline, the window must lie inside `SM_SECURE_BASE` to `SM_SECURE_END`; that no non-secure DDR grant of the SM configuration reaches into that range is checked by every `make system-manager` build (the `SM_SECURE_BASE` row above), not offline |
| `CFG_TEE_CORE_DEBUG=n` | The core's debug code off; the pinned tree's `mk/config.mk:69` defaults it to `y` |
| `CFG_CORE_ASLR=y` | Core address-space layout randomisation (`mk/config.mk:346`, default `y`; stated so no platform default drops it). Where the seed comes from on the board is checked in step (c) |
| `CFG_CORE_STACK_PROTECTOR_STRONG=y CFG_TA_STACK_PROTECTOR_STRONG=y` | `-fstack-protector-strong` for the core and the TAs (`mk/config.mk:363`, `:369`); the fTPM TA gets the TA setting through the dev kit. `plat-imx/conf.mk` sets none of these four. `build-info.txt` records them (`optee-hardening:`) and the unit test checks every OP-TEE make call carries them |
| `CFG_INSECURE`, from the NV selection | `n` for `rpmb`, a production configuration, not a developer one; `y` for the default `reefs`, whose REE FS needs it. Not in the shared hardening set. Defaulted `y` twice in the pinned tree: `core/arch/arm/plat-imx/conf.mk:8` and `mk/config.mk:1026` (comment at `:1007-1016`: products override it once the stubs are replaced). What it changes is in [Production configuration](#production-configuration) |
| `CFG_ENABLE_EMBEDDED_TESTS=n` | No test code in the core. `core/arch/arm/plat-imx/conf.mk:743-744` sets it `y` for every i.MX ("Enable embedded tests by default"); upstream's default is `n` (`mk/config.mk:586`). It drives `CFG_TEE_CORE_EMBED_INTERNAL_TESTS` (`mk/config.mk:589`: the core's test PTAs, `core/sub.mk:7`, `core/pta/sub.mk:1`) and `CFG_TA_BGET_TEST` (`mk/config.mk:595`) |
| `CFG_TA_MBEDTLS_SELF_TEST=n` | No mbedTLS self-test functions in the TA library. `mk/config.mk:774` defaults it to `y`, and `CFG_ENABLE_EMBEDDED_TESTS` does not turn it off |
| `CFG_WITH_SOFTWARE_PRNG=y` | Kept, stated: the i.MX 95's ELE driver default (`core/drivers/crypto/ele/crypto.mk:26`), seeded from the ELE TRNG at boot. The ELE runtime RNG does not build with `CFG_INSECURE=n` at this pin; an open item, see [Production configuration](#production-configuration) |
| `CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n` | The enclave ECC and RSA drivers off, in both NV selections: OP-TEE's own ECC and RSA code is used |
| `CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000` | OP-TEE takes the event log of the boot at this address and hands it to the fTPM TA ([measured-boot.md](../ftpm/measured-boot.md#the-build-time-address-of-the-log)). From `TRUSTED_IMX95_OPTEE_EVENT_LOG`, which is `on`; `off` adds none of them |
| `CFG_EARLY_TA=y` | Early TAs, linked into `tee.bin` |
| `EARLY_TA_PATHS=<fTPM TA's stripped ELF>` | The fTPM TA, UUID `bc50d971-d4c9-42c4-82cb-343fb7f37896`, as an early TA |
| `CFG_IN_TREE_EARLY_TAS=pkcs11/fd02c9da-306c-48c7-a49c-bbd827ae86ee` | The PKCS#11 TA as an early TA too, so `tee.bin` carries both and neither depends on the root file system |

The fTPM TA is built against the TA dev kit of a first OP-TEE build with the same flags. The NV
selection sets its `CFG_FTPM_TA_TEE_STORAGE_ID`: `TEE_STORAGE_PRIVATE_REE` for `reefs`, `TEE_STORAGE_PRIVATE_RPMB` for
`rpmb`.
The event-log setting adds `CFG_TA_MEASURED_BOOT=y CFG_TA_EVENT_LOG_SIZE=4096` to the TA, which then extends the events of
the log into its PCRs ([ftpm/README.md](../ftpm/README.md#measured-boot)). This has not run on the board.

The release's BSP installs the PKCS#11 TA as a file under `/lib/optee_armtz` on the root file system. Here it is
early instead. If an image also ships that file, which copy OP-TEE loads is to be checked in step (c).

**TA signing key.** The TAs are signed with the upstream OP-TEE default test key, `keys/default_ta.pem` in the
fetched `optee_os` tree. Its private half is public, so the signature proves nothing. An early TA is part of `tee.bin`
and is not loaded through the signature check. The build sets `CFG_REE_FS_TA=n`, so OP-TEE rejects every TA
loaded from the file system and the public key is trusted for nothing. No key is in this repository and the build writes none to it. Replacing the key belongs to the
`secure-key-handling` and `boot-container` rows.

### Production configuration

The platform and upstream defaults are `CFG_INSECURE=y`, `CFG_ENABLE_EMBEDDED_TESTS=y` and
`CFG_WITH_SOFTWARE_PRNG=y`. The make line states all three. The citations below are
`nxp-imx/imx-optee-os` at `OPTEE_COMMIT` (`99f40897`). Where a C file is named, what it does was checked on the built
objects of a `CFG_INSECURE=n` build (their symbol tables, and the disassembly of `plat_rng_init`), not by quoting it.

**`CFG_INSECURE`, `n` only with RPMB.** In this tree, for the `imx-mx95evk` flavour:

- `y` marks the boot as a developer configuration (`core/arch/arm/kernel/boot.c:1047`);
- `y` provides weak fallbacks that only an insecure build may link: an RNG seed without a hardware source
  (`core/tee/tee_cryp_utl.c:208`) and a fixed hardware unique key (`core/kernel/otp_stubs.c:21`). With `n` the
  i.MX 95 links the ELE driver's own instead (`core/drivers/crypto/ele/ele.c`: `plat_rng_init`,
  `tee_otp_get_hw_unique_key`, `tee_otp_get_die_id`, `plat_get_aslr_seed`), and a platform without them would fail to
  link rather than fall back;
- `n` stops the REE FS without RPMB. With `CFG_RPMB_FS=n`, `CFG_REE_FS_INTEGRITY_RPMB` is `n` too (`mk/config.mk:170`,
  `:174`), and the REE FS then reads and raises a rollback counter (`nv_counter_get_ree_fs`,
  `nv_counter_incr_ree_fs_to`) when it opens its directory file and commits a write. This tree defines both only as
  weak stubs returning `TEE_ERROR_NOT_IMPLEMENTED` (`core/kernel/nv_counter.c:8-16`); `core/tee/tee_ree_fs.c:626-632`
  and `:665-675` carry on past that error only with `CFG_INSECURE=y`. With `n` every REE FS object open and commit
  fails, the fTPM NV and the PKCS#11 tokens included. What `n` does on the board for the `rpmb` build, before its
  RPMB key is programmed, is checked in step (c);
- `n` refuses a fixed ASLR seed, `CFG_CORE_ASLR_SEED` (`mk/config.mk:1028-1032`); this build sets none;
- it changes nothing else for this flavour: the `plat-imx/conf.mk:686-699` uses are for i.MX 6 and i.MX 8M only.

So `CFG_INSECURE` is not in the shared hardening set: each NV selection of `optee-ftpm-flags.inc` sets it
(`TRUSTED_IMX95_FTPM_NV_FLAGS`). `rpmb`, the production selection, has `n`. `reefs`, the default, has `y`: a
development configuration, which the boot marks as such, whose REE FS objects are encrypted and integrity-checked
but have no rollback protection. The ELE driver's own definitions still win the link: in the `tee.elf` of
a `reefs` build, `plat_rng_init`, `tee_otp_get_hw_unique_key`, `tee_otp_get_die_id` and `plat_get_aslr_seed` are strong
symbols, and the two rollback-counter functions are the weak stubs.
`scripts/secure-world-build.sh` refuses a flag set with `CFG_RPMB_FS=y` and not `CFG_INSECURE=n`, or one without
it and not `CFG_INSECURE=y`.

It does not refuse the upstream default TA signing key: the `n` build signs the PKCS#11 TA with `keys/default_ta.pem`
too (see **TA signing key** above: early TAs only, `CFG_REE_FS_TA=n`). No owner key is needed. The ELE derives the hardware unique key (`core/drivers/crypto/ele/ele.c:723-742`), and OP-TEE panics if that fails; that the call succeeds on the board, and that the key is unique to the device, are **unconfirmed**.

**`CFG_ENABLE_EMBEDDED_TESTS=n`.** Removes the core's internal test PTAs and the TA heap allocator test (the table
above). `CFG_TA_MBEDTLS_SELF_TEST` (`mk/config.mk:774`, default `y`, not tied to this flag) compiles mbedTLS's
self-test functions into the TA library, though nothing calls them at run time. The hardening set turns it off, and the generated `conf.mk` shows `CFG_TA_MBEDTLS_SELF_TEST=n`.

**`CFG_WITH_SOFTWARE_PRNG=y`.** OP-TEE keeps its software generator while Linux uses the enclave's; the enclave seeds it
once at boot, and OP-TEE stops when that fails. The pinned tree has a hardware RNG driver for the i.MX 95: the ELE
driver's `hw_get_random_bytes`, compiled when `CFG_WITH_SOFTWARE_PRNG=n`. It is not used, for two reasons:

1. It does not build with `CFG_INSECURE=n` at this pin. With the software PRNG off, the ELE driver does not define
   `plat_rng_init`, and `tee_cryp_init` (`core/tee/tee_cryp_utl.c:220`) still calls it. Only the insecure weak default
   (`:208`) would satisfy the link: `undefined reference to 'plat_rng_init'`.
2. NXP's makefile (`core/drivers/crypto/ele/crypto.mk:21-26`) says defects in the ELE firmware stop OP-TEE and the
   Linux ELE driver from using the RNG at the same time, and so keeps the software PRNG; the ELE runtime RNG is safe
   only with the Linux ELE driver off.

With `y` the RNG is OP-TEE's software PRNG (`core/crypto.mk:80`), seeded once at boot by the ELE driver's
`plat_rng_init`: it reads the seed from the ELE TRNG (`imx_ele_rng_get_random`), panics if that fails, and passes it
to `crypto_rng_init`. So the seed is hardware entropy,
fail-closed, with no reseeding from the ELE afterwards. Switching to the ELE runtime RNG needs both a `plat_rng_init`
for the `n` case (an OP-TEE patch or a later pin) and the Linux ELE driver's RNG use settled on the board.

**The gate.** After the dev kit and the OP-TEE image are built, `scripts/secure-world-build.sh` reads each generated
`conf.mk` and publishes nothing unless it shows `CFG_IMX_ELE_ECC_DRV=n`, `CFG_IMX_ELE_RSA_DRV=n`, `CFG_ENABLE_EMBEDDED_TESTS=n`,
`CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n` and `CFG_TA_MBEDTLS_SELF_TEST=n`, and the NV selection's storage set, `TRUSTED_IMX95_FTPM_NV_CONF` of the inc:
`CFG_REE_FS=y CFG_RPMB_FS=n CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y` for `reefs`,
`CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=y CFG_INSECURE=n` for `rpmb`. While the event log is on, it must also show
`CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000`. `CFG_TZDRAM_START` and
`CFG_TZDRAM_SIZE` must equal the lock's `BL32_BASE` and `BL32_SIZE`. A pin or platform default that changes one stops
the build. For `reefs` it prints the line below, which does not list the event-log flags:
`secure-world-build: optee conf.mk: CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_REE_FS=y CFG_RPMB_FS=n CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y`;
`build-info.txt` lists the hardening flags on its `optee-hardening:` line and the selection's flags on its `ftpm-nv:`
line. `test/secure_world_build_test.sh` covers a passing `conf.mk` fixture per selection and fixtures with a test flag
or an enclave driver option set to `y`, an enclave driver option empty, `CFG_INSECURE` or `CFG_REE_FS_INTEGRITY_RPMB`
of the other selection, `CFG_INSECURE` empty, or an RPMB key setting set to `y` or absent.

**OP-TEE advisories.** Before OP-TEE is built, `scripts/optee-cve-check.py` reads the fetched tree against
`secure-world/optee-cves.txt`. An open CVE is recorded on the `optee-cves:` line and does not stop the build; a check
that cannot run does ([optee-cves.md](optee-cves.md)).

**The platform image takes the same set.** The hardening flags (`CFG_TEE_CORE_DEBUG=n` to `CFG_IMX_ELE_RSA_DRV=n` in
the table above, `CFG_INSECURE` not among them) and the gate's five flags are `TRUSTED_IMX95_OPTEE_HARDENING` and
`TRUSTED_IMX95_OPTEE_CONF_REQUIRED` in `platform-image/recipes-security/optee/optee-ftpm-flags.inc`, which the
`optee-os` and `optee-os-tadevkit` bbappends require. The inc adds the first to `EXTRA_OEMAKE` and runs the gate on
`${B}/conf.mk` after `do_compile`, so the image's OP-TEE stops on the same values. `scripts/secure-world-build.sh`
reads both lines from the inc and stops if either lacks `CFG_IMX_ELE_ECC_DRV=n`, `CFG_IMX_ELE_RSA_DRV=n`,
`CFG_ENABLE_EMBEDDED_TESTS=n` or
`CFG_TA_MBEDTLS_SELF_TEST=n` (the gate also `CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n`) or carries `CFG_INSECURE`. The inc's gate also checks the selection's
`TRUSTED_IMX95_FTPM_NV_CONF` set, and the script stops if that set's `CFG_INSECURE` differs from its flag set's. `test/secure_world_build_test.sh` builds from a repository copy whose inc
is edited; `test/platform_image_ftpm_test.sh` and `test/platform_image_optee_flags_test.sh` run the inc's check on `conf.mk`
fixtures. The image was parsed with the `rpmb` selection
([ftpm/rpmb-parse.md](../ftpm/rpmb-parse.md)), never built with it.

## Reproducibility

`SOURCE_DATE_EPOCH` defaults to the pinned OP-TEE commit's committer time (`1788777083`).

Both OP-TEE builds set `CFG_REE_FS_TA=n` and
`CFG_SECSTOR_TA_MGMT_PTA=n`. The second flag is needed because `core/pta/secstor_ta_mgmt.c` (`install_ta`) references
`ree_fs_check_update_ta_version`, which `CFG_REE_FS_TA=n` leaves out, so the image does not link without it. The secure
storage TA management PTA installs TAs into REE FS storage, which this build does not load from.

`make secure-world` checks this itself. It runs the build twice, each in its own clean directory
(`work/build-1`, `work/build-2`; the work directory is recreated on each run, the pinned source and toolchain cache is
shared and hash-checked), and compares `bl31.bin` and `tee.bin` by SHA-256. Only when both are byte-identical does it
publish them, with `SHA256SUMS` (the agreed hashes) and `build-info.txt` (which ends with the `reproducible: yes` line
and both hashes). On a difference it publishes nothing and fails naming the artefact and both hashes:

```text
secure-world-build: tee.bin build 1 <sha256-of-build-1>, build 2 <sha256-of-build-2>
secure-world-build: tee.bin differs: build 1 <sha256-of-build-1>, build 2 <sha256-of-build-2>
secure-world-build: not reproducible: the two clean builds differ; nothing published
```

On a match the end of the output is:

```text
secure-world-build: bl31.bin build 1 <sha256>, build 2 <sha256>
secure-world-build: tee.bin build 1 <sha256>, build 2 <sha256>
secure-world-build: reproducible, two clean builds identical, <out>:
<sha256>  bl31.bin
<sha256>  tee.bin
```

`test/secure_world_build_test.sh` covers a match and a difference with stubbed builds (no network). The table
has one row per fTPM NV selection (`TRUSTED_IMX95_FTPM_NV=reefs`, the default, and `=rpmb`). Each hash is from a run
that printed `reproducible, two clean builds identical`. The generated `conf.mk` of both OP-TEE builds
(`<work dir>/build-{1,2}/build/optee/conf.mk` and `optee-devkit/conf.mk`) reads `CFG_IMX_ELE_ECC_DRV=n`,
`CFG_IMX_ELE_RSA_DRV=n`, `CFG_ENABLE_EMBEDDED_TESTS=n`,
`CFG_TA_MBEDTLS_SELF_TEST=n`, `CFG_WITH_SOFTWARE_PRNG=y` and the four event-log flags, and `CFG_INSECURE=y` with `CFG_REE_FS_INTEGRITY_RPMB=n`
for `reefs`, `CFG_INSECURE=n` with `CFG_REE_FS_INTEGRITY_RPMB=y` for `rpmb`
([Production configuration](#production-configuration)). The build trees hold no `ecc.o` or `rsa.o` under
`core/drivers/crypto/ele/acipher/`.

| fTPM NV | Builds | `bl31.bin` SHA-256 | `tee.bin` SHA-256 |
|---|---|---|---|
| `reefs` | 1 and 2 | `8bdf5e89f3470f8bc5dbc2dd1062be4b1dbecde8d52995d9a80f648c80ed8bba` | `fd6eea8c161a833e45be6e87a02cd57af029f6b3c7f1f79c7a9706fbfa740386` |
| `rpmb` | 1 and 2 | `8bdf5e89f3470f8bc5dbc2dd1062be4b1dbecde8d52995d9a80f648c80ed8bba` | `2b82f58b58fa2aa3e161848059708313ec595c14d56ea18216d1e238a7551f72` |

`bl31.bin` does not depend on the OP-TEE flags or the NV selection, so it is the same in both rows.

The hashes belong to one build configuration, pinned by a digest that `test/secure_world_build_test.sh` recomputes:
every non-comment, non-blank line of `secure-world/bsp.lock` but `TFA_TAG` (it names `TFA_COMMIT`, is checked at
fetch and reaches no build step), the script's two UUID assignments, its `optee_flags`
and `bl31_args` arrays, the `vmake` environment allow-list and every `vmake` build step (`bl31`, `optee-devkit`, `ftpm` with its flags, and `optee`), whitespace squeezed,
and the fTPM NV storage sets the script reads: the `TRUSTED_IMX95_FTPM_NV` lines of
`platform-image/recipes-security/optee/optee-ftpm-flags.inc` and the `FTPM_TA_STORAGE_ID` lines of the
`optee-ftpm` recipe (the boot container's `tee.bin` and the image's OP-TEE select the same
storage), and the inc's `TRUSTED_IMX95_OPTEE_HARDENING` line, which the `optee_flags` array expands, its event-log lines while the log is on
(`TRUSTED_IMX95_OPTEE_EVENT_LOG` and `TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS`), and the `TRUSTED_IMX95_TFA_RELEASE` line of
`platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc`, the TF-A release set the `bl31` step carries.
[ftpm/build.md](../ftpm/build.md#the-rpmb-selection-built) lists the effective OP-TEE flags of the `rpmb`
build; the hashes are only in the table above.
The test fails when any pin, toolchain or wheel line of the lock, or any build argument or flag, differs from the
configuration recorded here, so hashes cannot outlive a pin or flag change. Record the new digest together with new
hashes.

Build configuration digest: `6ebbf4a5b7542758bc0c9da9a74807033f3800b8422c2d931c567e4f9ed1974d`

Not tested: a second host, another `uv` or Python patch release, and a different `SOURCE_DATE_EPOCH`.

**In CI as its own job, not in `make test`.** The build fetches about 150 MB, runs twice (about two minutes
each) and needs the network, so the `secure-world-build` job in `ci.yml` runs it in the project's devcontainer
Dockerfile, its `secure-world` stage (docs/SPEC.md: CI runs in the project's devcontainer image). The stage is on
`python:3.13-slim-bookworm` pinned by digest (glibc 2.36, CPython 3.13), takes its Debian packages from a dated
snapshot.debian.org archive, and installs `uv` from a hash-pinned wheel; every pin is in `scripts/tool-pins.sh` (`SW_*`),
and `make build` checks the Dockerfile matches. No setup step runs on the runner: the job builds the image
(`make docker-build-sw`) and runs `make secure-world` in it through `scripts/in-toolchain-image.sh`, with sources, build
trees and output under the container's `$TMPDIR`.

*Scope.* `preflight` selects the inputs: its `secure_world` output is `false` only on a pull request whose changed files
all miss `SECURE_WORLD_PATTERN` (`secure-world/`, the script, the pin file, the Dockerfile, `in-toolchain-image.sh`,
`image-tag.sh`, the unit test, `tfa-posture-check.py`, `optee-cve-check.py`, `scripts/ahab/boot-image.yaml`,
`system-manager/ap-s-grants.txt`, `ftpm-nv-select.sh`, `optee-ftpm-flags.inc`, `optee-ftpm_4.10.0.bb`,
`imx-atf-flags.inc`, `platform-image/conf/local.conf.template`, the `Makefile`, `ci.yml`). The job's own `if:` ends in
`needs.preflight.outputs.secure_world != 'false'`, so a README-only PR skips the whole job (image build, setup and
build) and the CI Gate counts it passed (mode `sw`). The pattern decides nothing on a push, schedule, manual or merge queue
run, nor on a `ci:full` pull request unless the repository variable `CI_MERGE_QUEUE` is `true`. A draft pull request
skips the job.
`make test` runs only the offline lock check and the script's unit tests.

*The allowed BL31 and OP-TEE sources.* The lock check refuses a `TFA_REPO` other than NXP's `imx-atf`
(`github.com/nxp-imx/imx-atf.git`; upstream Arm TF-A, from `git.trustedfirmware.org` or its
`ARM-software` GitHub mirror, is refused); a `TFA_TAG` other than `LF_RELEASE`; and an `OPTEE_REPO` other than NXP's
`github.com/nxp-imx/imx-optee-os.git`. `make secure-world-check-lock` (`SW_LOCK=<file>`) runs that check alone, offline,
and `make integration-test-secure-world` drives it and `make secure-world` end to end on a fixture copy of the
repository, offline: the committed lock passes, and each such lock is refused before any fetch, with no work directory
made and nothing published.

*Wheel platform tags.* The lock's wheels (identified by SHA-256 on PyPI) are `cryptography-50.0.2-cp311-abi3-
manylinux_2_28_x86_64`, `cffi-2.1.1-cp313-cp313-manylinux2014_x86_64`, and `pycparser` and `pyelftools` as `py3-none-any`.
Offline check on a CPython 3.13.5, x86_64, glibc 2.41 host, run as `python3 -I -m pip debug --verbose` and looking up
each tag in the compatible-tags list: all three tags are accepted. The image's glibc 2.36 is above the 2.28 floor, but
that host is not the image. The authoritative check is in the `secure-world` stage: a `RUN` runs the same
`pip debug --verbose` in the image and fails the image build if any of the three tags is missing, on every image
build.

## Board fit of the `mx95evk` flavour

The pinned OP-TEE has no FRDM-IMX95-PRO flavour (`bsp.lock`), so `tee.bin` is built for `mx95evk`. The build writes
what that flavour gives to one `optee-board:` line of `build-info.txt`: the DDR size, the console UART base and the
non-secure shared memory, read from the generated `conf.mk`. A sum such as `CFG_SHMEM_START`'s is worked out; a UART
base that names a register is read from the flavour's register header in the fetched tree. A value in any other form
is written as `unread`. The line gates nothing. For the pinned sources it reads:

```text
optee-board: PLATFORM=imx-mx95evk ddr-size=0x80000000 console-uart=0x44380000 nsec-shm=0x8E000000-0x8E1FFFFF (console-uart from UART1_BASE in core/arch/arm/plat-imx/registers/imx95.h)
```

The values compared with the board's device tree at linux-imx `6e694eda40aabd6671fca82b5416dbd76beeebb9` (the kernel
the platform image pins, [linux-reservations.md](linux-reservations.md#real-read-of-linux-imx-6e694eda)). OP-TEE
lines are in imx-optee-os `OPTEE_COMMIT` (`99f40897`), device tree lines under `arch/arm64/boot/dts/freescale/`:

| Value | OP-TEE (`mx95evk`) | Board device tree | Verdict |
| --- | --- | --- | --- |
| DDR size | `0x80000000`, `core/arch/arm/plat-imx/conf.mk:625` | `/memory`: `0x80000000` bytes at `0x80000000`, `imx95-19x19-frdm-pro.dts:55-58` | match |
| Console UART | `UART1_BASE` (`conf.mk:626`), `0x44380000` (`core/arch/arm/plat-imx/registers/imx95.h:11`) | `stdout-path = &lpuart1` (`imx95-19x19-frdm-pro.dts:38`), enabled as the console at `:576-581`; `lpuart1` is `serial@44380000`, `reg` `0x44380000` (`imx95.dtsi:1574,1577`) | match |
| Non-secure shared memory | `0x8E000000`-`0x8E1FFFFF`: `CFG_SHMEM_SIZE` and `CFG_SHMEM_START` (TZDRAM end plus size), `conf.mk:740-741` | not named: no node reserves it; it lies inside `/memory` and inside the default CMA pool's `alloc-ranges` (`imx95-19x19-frdm-pro.dts:65-71`) | open: Linux may hand these pages out. Whether the kernel's OP-TEE driver uses this static range at all is checked in step (c) |
| Second non-secure DDR bank | `CFG_NSEC_DDR_1_BASE` `0x100000000`, `CFG_NSEC_DDR_1_SIZE` `0x380000000` (`conf.mk:627-628`) | no `/memory` range there; the board's DDR is the one 2 GiB range above | differs: OP-TEE's map names DDR the board does not have; whether that matters is checked in step (c) |

Not read here: the live device tree after firmware fixups, and whether OP-TEE adds a `reserved-memory` or
`/firmware/optee` node at boot. Those are step (c) item 6.

## Step (c) on the board

Step (c) is not done here. It needs the boot container to carry these images (`boot-container` row). It runs on the
lab's board host, and any boot-media change is announced first. It will check:

1. The boot log shows these builds: TF-A's banner names its commit, and the Linux driver's `optee: revision` line
   names OP-TEE's. OP-TEE prints no version line of its own at the log level `0` set above.
2. `/dev/tee0` and `/dev/teepriv0` are present.
3. The PKCS#11 TA answers: `pkcs11-tool --module <OP-TEE's libckteec> --list-slots` lists OP-TEE's slots.
4. The fTPM TA answers (the image's kernel sets `CONFIG_TCG_FTPM_TEE`): `/dev/tpmrm0` appears after
   `tee-supplicant` starts, and a TPM2 `GetRandom` or `GetCapability` succeeds.
5. The TPM's NV and the PKCS#11 tokens survive a reboot in REE FS storage, which is the supplicant's storage
   directory `/data/tee` on the `tee-data` partition.
6. The live tree against the `optee-board:` line ([Board fit](#board-fit-of-the-mx95evk-flavour)): the `/memory`
   size and the `stdout-path` console, and the two open rows there, the shared memory range and the second DDR bank.
7. `xtest`, if the image ships it.

The capture and the host check are in [board-check.md](board-check.md).
