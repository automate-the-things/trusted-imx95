# Boot image on the test PKI

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-26
> Conflicts with this document are defects. Fix them here first.

This page describes the layout of the boot image of the `boot-container` row of
[docs/SPEC.md](../SPEC.md), its inputs, and the checks each build runs. Every value marked *default*
below is proposed, not decided. The signing tool is SPSDK 3.15.0
([signing-pipeline.md](signing-pipeline.md)) and the chip is the i.MX 95 B0 (SPSDK family `mimx9596`,
revision `b0`). Every command, option, default and exit code is in [cli.md](cli.md); which code paths
send the enclave's commit request is in [ele-commit-path.md](ele-commit-path.md).

`make boot-image-test` assembles the full boot image from its inputs, signs it with a throwaway
test PKI, verifies it and tamper-tests it. It never touches a board, a real block device, a fuse, the
life cycle or RPMB, and it publishes no key. The PKI is eight ECDSA test keys, four OEM SRKs (`srk0` to
`srk3`) and four vendor SRKs (`vnd0` to `vnd3`), on the curve `AHAB_TEST_CURVE` names (`secp256r1` or
`secp384r1`, default `secp384r1`). They are generated in a `mktemp -d` directory outside the clone and
deleted on exit. `nxpimage ahab export` runs with `--no-fuse-scripts`; a `.bcf` fuse script found after it
fails the run. The parse that follows writes `.bcf` files, which are deleted unread. The SRK table hash
the run prints belongs to the test PKI only.

```sh
make boot-image-test                  # inputs, image, verify, tamper; out/boot-image/current/
make boot-image-test BI_M7=<file>     # trusted-firmware's Cortex-M7 image, on an m7_sha256 line
make boot-image-test BI_PLATFORM_IMAGE=<dir>               # U-Boot, SPL and OEI of a platform-image build
make boot-image-test BI_ELE=<file> BI_ELE_LICENCE=accepted # the ELE container, licence accepted
make boot-image-inputs                # only collect the inputs (pins checked first)
```

The image, `inputs.txt` and a `SHA256SUMS` over both go to `out/boot-image/current/`
(`BI_OUT/current/`; `BI_OUT` is git-ignored), published the way `make boot-image` publishes its set
(below), so both targets write one layout. The pinned SPSDK venv is the one of [signing-pipeline.md](signing-pipeline.md).

For a release image, `make boot-image` signs the same layout through an external signer instead of
the test PKI: real, pinned inputs only, O1 and O2 signed through `BI_SIGNER` over the SRK public keys in
`BI_SRK_PUBKEYS`, V1 included as delivered, and the image accepted by `scripts/ahab/accept.sh` against
the reviewed policy file in `BI_POLICY` (no default) before the image, its SRK table hash and a record
of every input digest and tool version are written to `BI_OUT`. Readers read them from
`BI_OUT/current/` (`out/boot-image/current/boot-image.bin`): `current` is a link to a version
directory in `BI_OUT`, and a run publishes its whole set with one rename, of the new link over
`current` (or of a new `BI_OUT` whole). Only then are the old version directory and a set written
straight into `BI_OUT` by an earlier layout removed; a run that cannot remove them fails, with the
new set published. To read one whole set, resolve the `current` link once and read every file from
the version directory it names: a reader that opens files through `current/` one by one can mix two
sets when a run publishes between them. The old version directory is removed right after the
rename, so a reader still in it can get "No such file or directory"; it then resolves `current`
again and starts over. A run that fails before the rename,
or is stopped by a signal at any point, leaves no staging directory behind and never removes the set
`current` names. `make boot-image-sign-test` tests it
with `scripts/ahab/test-hsm.py` as the signer. See [signing-pipeline.md](signing-pipeline.md),
"External signer".

```sh
BI_SIGNER='type=proxy;...' BI_SRK_PUBKEYS='srk0.pub srk1.pub srk2.pub srk3.pub' BI_POLICY=<policy file> \
  make boot-image BI_PLATFORM_IMAGE=<dir> BI_M7=<file> BI_ELE=<file> BI_ELE_LICENCE=accepted
make boot-image-sign-test             # the test HSM on loopback, throwaway keys
```

## The signed container in the platform image

```sh
make boot-image-place BI_WIC=<image file> BI_CONTAINER=<signed container> BI_POLICY=<policy file> [BI_MANIFEST=<manifest>]
make ahab-wic-place-test              # the same on a small image file made at run time
```

`make boot-image-place` runs `scripts/ahab/wic-place.sh` on a built platform image file on the host. It
refuses a block or character device, a symbolic link and anything else that is not a regular file. The
image, the container and the policy file have no default. The place is the extent of the wks `u-boot`
part as `scripts/platform-image-wic-layout.py plan` computes it without `--uboot-size`: from
`IMX_BOOT_SEEK` up to the U-Boot environment ([emmc-layout.md](../platform-image/emmc-layout.md), M1 and
U1). `WP_WKS`, `WP_BOOT_SEEK`, `WP_ENV_OFFSET` and `WP_ENV_SIZE` override the wks and the three values.
The script refuses, leaving the file untouched, a container that `accept.sh` rejects, one larger than the
extent and an image that ends inside it. It then writes the container at the offset, zero-fills the rest
of the extent, reads the extent back, checks the bytes and the zero fill, and runs `accept.sh` on the
bytes read.

A failed or interrupted write, or a failed read-back check, puts the old extent back, and the script then
checks that the image's SHA-256 is the one it had before. If the restore fails, or the run fails after the
container is in place, the script exits 3 and says that the image is changed. The exit codes are in
[cli.md](cli.md#wic-placesh).

On success it prints, and writes to `<image file>.place` (`WP_RECORD`), the extent, the container's
SHA-256 and the image's SHA-256 before and after placement.

Which digest is which: the digest **before** placement is the platform-image build output, the one its
reproducibility checks record; placement changes nothing in the build. The **release** digest is taken
**after** placement, of the image that carries the signed container, and is the one published for the
image that is written to a device.

## Containers and order (default)

`scripts/ahab/boot-image.yaml` writes three containers, V1, O1, O2, in this order: V1 signed with key 0 of
a throwaway vendor test SRK table (`srk_set: nxp`), O1 and O2 with test SRK 0 of a four-key OEM table:

| # | Container | Image entries (SPSDK name, core) | Input |
|---|---|---|---|
| 1 | V1, NXP stand-in | `ele`, core `ele` | `ele.bin` |
| 2 | O1, OEM | `oei_tcm`, `cortex-m33`, type `oei`; `system_manager`, `cortex-m33`; `executable`, `cortex-m7-1`, load `0x00000000`, entry `0x303C0000`; `spl`, `cortex-a55` | `oei.bin`, `m33_image.bin`, `m7_image.bin`, `spl.bin` |
| 3 | O2, OEM | `atf`, `uboot`, `tee`, all `cortex-a55`; `atf` load and entry `0x8A200000`; `tee` load and entry `0x8C000000`; `uboot` at SPSDK's default | `bl31.bin`, `u-boot.bin`, `tee.bin` |

Container 3's addresses:

- `tee` `0x8C000000` is imx-atf `af9eb2c` `plat/imx/imx9/imx95/platform.mk:63` (`BL32_BASE ?= 0x8C000000`) and
  imx-optee-os `99f4089` `core/arch/arm/plat-imx/conf.mk:729` (`CFG_TZDRAM_START ?= ($(CFG_DRAM_BASE) + 0x0C000000)`).
  `CFG_DRAM_BASE ?= 0x80000000` for the mx95 flavours is `conf.mk:299` at that commit. The entry is
  written out in the yaml. SPSDK 3.15.0's `tee` shorthand produces the same fields and the same default
  address, and also accepts a `load_address` and an `entry_point`.
- `atf` `0x8A200000` is imx-atf `af9eb2c` `plat/imx/imx9/imx95/include/platform_def.h:33`
  (`BL31_BASE U(0x8A200000)`). SPSDK 3.15.0's `atf` default is the same address, so the shorthand stays.
- `uboot` is a stand-in with SPSDK's default address.

`test/boot_image_test.sh` reads the parse of the built image: container 3 holds three entries, all
`cortex-a55`, carrying `bl31.bin`, `u-boot.bin`, `tee.bin` in that order, and the `atf` and `tee`
load address and entry point equal the values above.

The M7 entry is laid out as `scripts/ahab/m7-container.yaml` lays it out. The order and the grouping into containers are a default; the
container set the image gives the boot ROM to load and verify follows IMX95RM §13.5 and IMX95RM §13.12.3. O1 follows the order of
SPSDK 3.15.0's `mimx9596` boot target (OEI, System Manager, M7, SPL); O2 is the set SPL loads.
`scripts/ahab/boot-image-manifest.yaml` is the one manifest, and the policy checker's default.

## Inputs and their pins

`scripts/boot-image-inputs.sh --collect DIR` copies the eight inputs into `DIR` and writes `inputs.txt`
(`name`, `real` or `STAND-IN`, SHA-256). [`boot-container/inputs.lock`](../../boot-container/inputs.lock)
holds the pins, for the BSP release `lf-6.18.37-2.1.0` that `system-manager/sm.lock` and
`secure-world/bsp.lock` pin (proposed, not decided). The lock is read as `key=value` lines and never sourced.

| Input | Source | Pin |
|---|---|---|
| System Manager `m33_image.bin` | `make system-manager`, `out/system-manager/` | `system-manager/sm.lock` |
| Cortex-M7 image `m7_image.bin` | external, trusted-firmware's: `BI_M7=<file>` (`--m7`) | an `m7_sha256=` line of `inputs.lock`, with the source commit in `m7_commit` (none committed yet) |
| BL31 `bl31.bin`, `tee.bin` | `make secure-world`, `.secure-world/out/` | `secure-world/bsp.lock` |
| U-Boot `u-boot.bin`, SPL `spl.bin`, OEI `oei.bin` | a platform-image build output, `BI_PLATFORM_IMAGE=<dir>` (`--platform-image`) | `platform-image/manifest.lock` and `uboot_commit` of `inputs.lock` |
| ELE container `ele.bin` | NXP's `firmware-ele-imx` 2.0.7, only after the licence is accepted | an `ele_container_sha256=` line of `inputs.lock` (one committed: `mx95b0-ahab-container.img` of `firmware-ele-imx` 2.0.7, a hash only); the installer's SHA-256 |

An input with no file is a stand-in (see [Stand-ins](#stand-ins)). Every refusal below fails closed,
names the file and writes no `inputs.txt`.

`bl31.bin` and `tee.bin` count as real only if they come from a verified `make secure-world` output: when
they are taken from `.secure-world/out/` (not given with `--bl31` or `--tee`), `--collect` requires
`SHA256SUMS` there to list both files with the files' SHA-256, and the `lock:` line of `build-info.txt` to
equal the SHA-256 of this tree's `secure-world/bsp.lock`. For `tee.bin`, `build-info.txt` must also have one
`tee-sha256:` line that equals the `SHA256SUMS` entry: a record without it fails with `no tee-sha256: line; the build
must record the SHA-256 of tee.bin; rebuild with make secure-world`, one with two with `tee-sha256: appears twice`, and
one with another digest with `tee-sha256: <digest> is not the tee.bin entry of <file>`. A record with two `ftpm-nv:`
lines fails with `ftpm-nv: appears twice`, also when one of them is empty. The copies are checked again,
because the output can change during the collection: `SHA-256 <digest> of the copy differs from <dir>/SHA256SUMS` for
`bl31.bin`, and `SHA-256 <digest> of the copy differs from tee-sha256: of <dir>/build-info.txt` for `tee.bin`. A refused
copy leaves no file of the collection. A file passed with `--bl31` or `--tee` is not checked.

`m33_image.bin` counts as real only if it comes from a verified `make system-manager` output: when it is
taken from `out/system-manager/` (not given with `--system-manager`), `--collect` reads, without sourcing
them, `SHA256SUMS` there, which must list `m33_image.bin` with the file's SHA-256, and `sm-manifest.txt`,
which must hold every `key=value` line of `system-manager/sm.lock` unchanged and the line
`reproducible=yes`. A file passed with `--system-manager` is not checked.

### U-Boot, SPL and OEI: a platform-image build output

U-Boot, SPL and OEI come only from a platform-image build output directory, given as
`--platform-image <dir>` or `BI_PLATFORM_IMAGE=<dir>`. `--uboot` is refused with
`come only from a platform-image build output`. The directory must hold `u-boot.bin`, `u-boot-spl.bin`
and `oei.bin` (collected as `u-boot.bin`, `spl.bin` and `oei.bin`), a `SHA256SUMS` that lists each with
its SHA-256, and a `build-info.txt` read as `key=value` lines:

- `machine`, `manifest_commit` and every `layer_*_commit` must equal `platform-image/manifest.lock`; a
  different value fails with `<key> is <value>, platform-image/manifest.lock pins <pin>`, a missing line
  with `no <key> line`. A layer the manifest lock does not pin is refused.
- `uboot_commit` must equal `uboot_commit` of `inputs.lock`: `uboot_commit is <value>,
  boot-container/inputs.lock pins <pin>`.
- `uboot_ftpm_nv`, the storage of the firmware TPM that U-Boot was built for, must be `reefs` or `rpmb`: `no uboot_ftpm_nv line`, or
  `uboot_ftpm_nv is '<value>', not reefs or rpmb`. The output of an older build has no such line and is refused.
- When `tee.bin` is taken from the `make secure-world` output, the `ftpm-nv:` line of that output's `build-info.txt`
  must name the same storage: `uboot_ftpm_nv is reefs, but tee.bin has ftpm-nv: rpmb (<file>); build both with one
  TRUSTED_IMX95_FTPM_NV`. A record without the line fails with `no ftpm-nv: line`; without
  `--platform-image` it is accepted. The line and `tee-sha256:` come from one reading of the
  record. A file given with `--tee` and a stand-in have no record and are not compared.
- `platform_image_dirty` must be `no`: `platform_image_dirty is 'yes', not no`.
- `oei_part_oei`, `oei_part_imem`, `oei_part_dmem`, `oei_part_imem_qb` and `oei_part_dmem_qb` must each be
  `<file name> <offset> <size> <sha256>`: `no oei_part_imem line`, or `oei_part_imem is '<value>', not ...`.
  They describe `oei.bin` as the OEI joined with its memory training firmware
  ([layout](../platform-image/build.md#the-oei-and-its-memory-training-firmware)).
- `oei.bin` must hold those five parts in that layout and nothing else. A plain OEI fails with
  `the padding after the plain OEI is cut short` or `the memory training firmware is missing`. A changed part
  fails with `the dmem part has SHA-256 ...`. An offset, a header size, padding or an extra byte that does not
  fit the layout is named in the same way. The output of an older build has no part lines and is refused.
- A missing `build-info.txt` fails with `build-info.txt: missing`, a changed byte with
  `u-boot.bin: SHA-256 ...`, a `SHA256SUMS` without a file with `no entry for oei.bin`.

`make platform-image` (`scripts/platform-image-build.sh`) publishes `u-boot.bin`, `u-boot-spl.bin` and
`oei.bin` in its output directory, lists them in its `SHA256SUMS` and records `uboot_commit`, `uboot_ftpm_nv` and the five
part lines in its `build-info.txt` ([platform-image build](../platform-image/build.md)). A platform build
has published the joined `oei.bin`; no boot image with it has been started on the board.

### The Cortex-M7 image

`--m7 <file>` (`BI_M7`) takes only a file whose SHA-256 is an `m7_sha256=<64 hex>` line of `inputs.lock`;
the line may repeat, one per accepted image, and no m7 line is committed yet. Any other file fails with
`Cortex-M7 image: <file>: SHA-256 <digest> is not an m7_sha256 line of <lock>`; a line that is not 64 hex
digits fails `--check` with `m7_sha256 is not 64 hex digits`.

A digest needs its source. `m7_repo` (an https URL), `m7_commit` (a full commit of 40 hex digits, not a tag) and at
least one `m7_sha256` line stand together or not at all: a lock that has some of them fails with
`m7_commit missing or empty in <lock>: m7_repo, m7_commit and m7_sha256 stand together`, or the same for the key that
is missing. A lock with none of them passes, and the image stays a stand-in.

To pin an image, build it in trusted-firmware, in that repository's pinned toolchain image:

```sh
make BOARD=frdm-imx95-m7 CRYPTO=ele IMX_BOOT=1 BUILD_DIR=build/imx95-imxboot firmware
```

Build it twice, in two fresh checkouts of the commit. Write the digest only when both builds give the same one, add the
row of `m7_commit` to `sbom/pin-licences.txt` ([licences](../sbom/README.md)), and never commit the image file. Neither
the build nor the comparison has been done for this repository yet.

### The ELE container and the NXP licence

The ELE firmware is under NXP's licence. Its acceptance is expressed by the person running the
script, never by default: `--accept-ele-licence`, or `BI_ELE_LICENCE=accepted` (exactly that value; any
other value is no acceptance).

- `--ele <file>` (`BI_ELE`) without acceptance fails with
  `ELE firmware: the NXP licence is not accepted (--accept-ele-licence or BI_ELE_LICENCE=accepted)`.
- With acceptance, the file's SHA-256 must be an `ele_container_sha256=<64 hex>` line of `inputs.lock`
  (repeatable), else `... is not an ele_container_sha256 line`. One line is committed: the SHA-256 of
  `mx95b0-ahab-container.img` from NXP's `firmware-ele-imx` 2.0.7, the installer `inputs.lock` pins.
  The enclave firmware is downloaded by hash and never stored in the repository: the lock holds the hash
  only, and the container itself is never committed.
- A file tracked by git is refused: `... is tracked by git; the ELE container is never committed`.

The script never unpacks the installer. On a device this position is NXP's own container; here it is
V1, signed by a throwaway vendor test SRK set that the OEM SRK hash never accepts (see "Containers").

### `--fetch`, `--check` and `--require-real`

- `--fetch DIR` downloads the pinned sources and fails closed on a SHA-256 mismatch
  (`SHA-256 mismatch for <url>`), removing the file that failed; a file fetched and checked before it
  stays in `DIR`. Without licence acceptance it fetches only
  the U-Boot source archive and prints `ELE installer not fetched: the NXP licence is not accepted ...`;
  with it, the ELE installer is fetched and checked against its pin too.
- `--check` validates the pins offline (it is in `make test`) and, after `pins OK`, prints one line per
  input: `<file> real <source>` or `<file> STAND-IN -`. `inputs.lock` also records that
  `meta_imx_commit` equals `META_IMX_COMMIT` of `secure-world/bsp.lock`; `--check` fails if the two
  differ.
- `--require-real`, with `--collect` or `--check`, fails on any stand-in before anything is written:
  `--require-real: STAND-IN inputs: <files>`. On the committed tree, with no build outputs, it names all
  eight.

## Stand-ins

An input with no file becomes a **STAND-IN** payload: a 4 KiB random blob whose first line says
`STAND-IN <name>: not a real image`. It is signed like a real payload, so the container, signature and
hash checks are real for it, but the image is not bootable. `inputs.txt` labels each input `real` or
`STAND-IN`, and the run prints how many stand-ins the image holds. The target uses
`make system-manager` and `make secure-world` output when it is there. The other five inputs stay
stand-ins until they are given with `BI_PLATFORM_IMAGE`, `BI_M7` and `BI_ELE`.

## The SBOM of the container

`make boot-image-cyclonedx` writes a CycloneDX 1.6 SBOM of a set that `make boot-image` published, with the
version, licence and SHA-256 of each payload. It refuses a stand-in, a payload that is missing or repeated, a
digest that differs between the files of the set, and a payload without a licence row. The committed tree pins no
Cortex-M7 image, so it refuses every set until one is pinned.
[The boot container SBOM](../sbom/README.md#the-boot-container-sbom) has the details.

## The Cortex-M7 image is external

The M7 image is trusted-firmware's `imx95` row's (`docs/SPEC.md`, the Cortex-M7 firmware bullet and the
firmware-split rule). This repository does not build one. `boot-image-inputs.sh` takes the file given as
`BI_M7=<file>` (`--m7`) when its digest is on an `m7_sha256` line, and otherwise signs the labelled
stand-in. No M7 image or M7 source from NXP is in this repository.

The entry's load address and entry point are those of `scripts/ahab/m7-container.yaml`: the load address is
the M7's own view of its TCM, the entry point the TCM in the Cortex-M33's view. The M7's view
is in IMX95RM §3.2 and the Cortex-M33's in IMX95RM §3.3. The load address departs from the manual: see
`m7-load-m7-view` in [Known deviations](#known-deviations-of-the-test-image). The TCM is split 256 KB / 256 KB by
default, which fuses may override (IMX95RM §32.5.1.42). An OEI must initialise the M7 TCM (IMX95RM §13.5);
whether the OEI given to this build does so is not checked here.

## What the test checks

Before anything is signed, `scripts/ahab/boot-image.sh` checks that:

- every container block of `boot-image.yaml` sets `fuse_version` and `sw_version`;
- every payload still has the SHA-256 `inputs.txt` recorded, and `inputs.txt` names the eight payloads and
  nothing else;
- the OEM and the vendor SRK table hashes differ, and no key or hash of either table is on the deny list
  (`scripts/ahab/srk-denylist.txt`); there is no override.

Then it signs the image, and:

1. `nxpimage ahab verify` accepts the whole image. Its log must show one container authenticating against
   the vendor test SRK (V1), two against the OEM test SRK (O1, O2), and three valid signatures.
2. `nxpimage ahab parse` writes V1 whole to one file, which must hold `ele.bin`, and the entries of O1 and
   O2 to seven files. Each of the seven inputs must be the prefix of its parsed payload: SPSDK pads the
   OEI, System Manager, SPL, BL31, U-Boot and tee entries to 1 KiB, and the U-Boot padding is not all zero
   bytes.
3. `scripts/ahab/policy-check.sh` runs on the whole image against `scripts/ahab/boot-image-manifest.yaml`
   and must print `policy: OK`. The manifest has one `nxp` position (V1) and two `oem` positions (O1, O2),
   in the order of `boot-image.yaml`. The `nxp` position holds only `sha256: policy`. The `oem` positions
   list their entries as `nxpimage ahab parse` reports them; every sha256, load address and entry point is
   a `policy:<NAME>_...` key, and no value is committed. Then `scripts/ahab/rm-layout-check.py` reads the
   same image without SPSDK and must print `rm-layout: OK` (see [Layout check](#layout-check)).
   `boot-image.sh` writes the policy file in its work directory (`--policy-out` keeps a copy). It holds:
   - the test-PKI SRK table hash, and 0 for `USED_SRK_ID`, `SRK_REVOKE_MASK`, `FUSE_VERSION_MIN` and
     `SW_VERSION_MIN`;
   - V1's own test record: the SHA-256 of V1 as parsed, the vendor test SRK table hash, and 0 for the other
     `NXP_` keys;
   - each O1 and O2 payload's SHA-256 as parsed. SPSDK pads the payload, so this is not the `inputs.txt`
     digest;
   - each O1 and O2 entry's addresses. The M7 and tee ones come from `boot-image.yaml`. The OEI, System
     Manager, SPL, BL31 and U-Boot entries are SPSDK shorthands with no address there, so theirs are read
     from the parse.

   The checker also requires that every non-zero byte lies in a container header, a signature block or a
   referenced payload. The manifest is the policy checker's default. The run fails on anything but `policy: OK`.
4. For each of the eight payloads, each of the three container headers (a byte past the 4-byte tag word)
   and each of the three signature blocks, one byte is flipped in a copy of the image and
   `nxpimage ahab verify` must fail. A payload is found by its bytes, which must occur once in the image;
   the header and signature-block offsets come from the parse. The run stops on the first accepted tamper.

`test/boot_image_test.sh` (in `make test`) runs these on stand-in inputs, with the pin checks, the
stand-in labelling, the fail-closed fetch and an independent byte flip through `boot-image.sh verify`.
It also checks `policy: OK`, checks that three mutated manifests are refused (atf and tee swapped, one
entry dropped, one container dropped), and runs five negative cases on scratch copies: (a) the image cut short by 1 KiB fails verify or the policy
check; (b) one non-zero byte planted in a gap that no header, signature block or payload covers fails the
policy check, naming the offset; (c) a second image on a fresh test PKI verifies, but fails the first
image's OEM policy values on the SRK table hash; (d) a policy file with `USED_SRK_ID` 1 fails; (e) a policy file
with `FUSE_VERSION_MIN` 1 fails, naming `fuse_version` (the same file at 0 prints `policy: OK`, as the control).
The test also reads `fuse_version` and `sw_version` of each of the three containers from the parse of the
built image and requires each to equal 0, the value `boot-image.yaml` sets (the test holds the constants, so
a yaml change must be made in the test too). The test checks this host side only. It also runs the layout
check on the written image against the committed profile and requires that a copy of the profile without
`m7-load-m7-view` fails, naming that deviation and the M7 entry.

## Layout check

```sh
python3 -I scripts/ahab/rm-layout-check.py <image> --profile <file> --srk-hash <hex> \
  [--nxp-srk-hash <hex>] [--pqc-srk-hash <hex>] [--offset <n>] \
  [--reference <file>] [--reference-offset <n>]
```

`scripts/ahab/rm-layout-check.py` is a second checker of the built image, independent of SPSDK: it reads the bytes with the Python standard library (`python3 -I`) and
checks them against the AHAB container layout with the rules below (IMX95RM Ch. 13). `boot-image.sh` runs it right after the policy check, with
`scripts/ahab/boot-image-rm-profile.txt` and the SRK table hashes `scripts/ahab/srk-hash.py` prints for the
same configuration (the OEM one from the `srk_set: oem` containers, the vendor one with `--srk-set nxp` from the
`srk_set: nxp` containers, never by container position; no container of a set, or two tables in one set, stops
the build before anything is signed), and stops on anything but `rm-layout: OK`. It prints one `ok <rule> <where>` or
`FAIL <rule> <where>: <why>` line per check (`<where>` is `c<k>/-` for container k, `c<k>/e<i>` for its
entry i) and exits 1 on any FAIL. `test/ahab_rm_layout_test.sh` (in `make test`) builds byte fixtures in
a temp dir and runs one mutant per rule.

It walks the containers from the image offset in 16 KB steps for as long as a container tag is found
and the slot's header starts before the earliest payload any container read so far points at, so payload
bytes are never read as a header (the test image puts every header in its own 16 KB slot). The rule names are those of the output.

- **Container header** (IMX95RM §13.5): `header-tag`, `header-version`, `header-length`; in the flags
  word `flags-srk-set`, `flags-reserved`, `flags-vdet` and `fast-boot` (IMX95RM §13.12.3);
  `header-reserved` and `image-array` (the image array ends before the signature block).
- **Image entries** (IMX95RM §13.5, IMX95RM §13.5.2): `entry-type`, `entry-core`, `entry-hash-type`, `entry-reserved`;
  `entry-bounds` (the payload lies inside the file and after its container's header and signature block);
  `image-hash` (recomputed with `hashlib`; a SHAKE hash fails closed, because the checker
  does not implement it; the manual gives the output length, 256 bits for SHAKE128 and 512 for SHAKE256);
  `image-iv` (zero); `entry-overlap` (no payload overlaps a header or another payload).
- **Signature block** (IMX95RM §13.6; the signature, IMX95RM §13.7): `sigblk-tag`, `sigblk-version`, `sigblk-length` (the signature
  block's offset plus its length is the container length), `sigblk-parts`, `sigblk-order`, `sigblk-align`
  (8-byte boundaries), `sigblk-overlap` (each part starts at or after the previous part's end),
  `sigblk-padding` (zero), `sigblk-bounds`, `signature-tag`, `signature-length` (for the selected SRK's
  curve; in an OEM container with two SRK tables also the second signature, for the ML-DSA parameter set).
- **SRK** (IMX95RM §13.6.1 and its subsections; the hash, IMX95RM §13.6.1.5): `srk-array-tag`, `srk-table-tag`, `srk-record-tag`, `srk-record-alg`,
  `srk-record-curve`, `srk-record-flags`, `srk-table-length`, `srk-data-tag`, `srk-data` (the SRK data
  names the selected key), `srk-array-length`, and `srk-hash`: its own SHA-512 over the first SRK table alone,
  compared with the value passed in. For an OEM container also `pqc-srk-hash` (the same over the second table; it
  fails when there are two tables and no `--pqc-srk-hash`, or one table and the option), `srk-table-count` (one or two
  tables), `srk-table-mixed` (one algorithm in a table), `srk-table-order` (an ML-DSA table is never the first, so a
  single one fails), `srk-table-alg` (of two tables, ECDSA first and ML-DSA second), `srk-table-curve` (P-384 in every
  record of the first of two) and `srk-table-param` (ML-DSA-65 or ML-DSA-87, the same in every record of the second).
  With one table, the count, mixing and order rules print a line only when they fail.
- **Profile** (the boot device, its page size, the known deviations; IMX95RM §13.5): `boot-offset`
  (including the second image set); `set-order`, `one-per-kind`, `oem-present`, `oem-m33` and `srk-set`
  (a container whose entries are all ELE firmware is the ELE container, all V2X dummy the V2X container,
  any other the OEM container); `header-size` and `oem-align` (on every container; `loader-set` is the one
  second OEM container, the A55 set SPL loads); `m7-tcm` (the M7 entry point in the M33-view ITCM, its
  load range in the M33-view ITCM or DTCM, as below); `profile`, `deviation` and `deviation-unused`.
- **Arguments**: `nxp-srk-hash` (the vendor SRK hash must be a SHA-512 in hex and differ from the OEM one), `pqc-srk-hash`
  (the hash of the second table must be a SHA-512 in hex and differ from both others), `image` and
  `reference` (the file cannot be read as a boot image).

For `m7-tcm` the checker uses two windows of 256 KB, the ITCM from `0x303C0000` and the DTCM from `0x30400000`.
In the manual the M33 sees the ITCM from `0x20380000` and the DTCM from `0x20400000`, each with a secure alias
`0x10000000` higher (IMX95RM §3.3). The DTCM window starts where the manual's does; the ITCM window starts
`0x40000` above the manual's ITCM base, so an entry point between the two
fails the check.

### Against the unsigned reference

`--reference <file>` (with `--reference-offset <n>`, default 0) compares the image with the unsigned
container the Yocto build assembled. It reads only the reference's headers (no signature checks) and
compares the number of containers (`reference-count`) and, per container, the set of entries as
(type, core, load address, entry point) (`reference-entries`). A difference fails, for example
`FAIL reference-entries c0/-: the image adds an entry type .. core .. load .. entry .. the reference does not hold`,
or `the image lacks an entry ... the reference holds`, or
`FAIL reference-count -: the image holds N containers, the reference M`. A difference passes only when
the profile names it on a line `reference_difference=c<k> missing|extra <type> <core> <load> <entry> <reason>`.
Each line names one occurrence, so a difference shown twice needs two identical lines;
a named difference the images do not show fails as `reference-unused`, and `reference_difference` lines
without `--reference` fail with `no --reference was given`.

It does not check the signature itself or the range it covers (`nxpimage ahab verify` does), the key
digests in the SRK records, or any per-life-cycle rule (the Security Reference Manual is not available).

### Known deviations of the test image

The profile lists each deviation as `deviation=<name> <class> <cite>`; the checker knows each name and
lifts one rule for that one shape only. A deviation the image shows that is not listed fails as
`deviation`, a listed one the image does not show fails as `deviation-unused`. *Simplification*: a
test-image choice a device image would not make. *Unconfirmed*: SPSDK's or NXP's usual output, which
departs from the reference manual rules cited here; a board run or the Security Reference Manual decides.

| Deviation | Class | What the test image does | Cite |
|---|---|---|---|
| `ele-core-6` | unconfirmed | The ELE firmware entry names core 0x6 (SPSDK's `ele`); the core values that the layout check holds are those of the M33, A55 and M7. No board run has confirmed that the enclave accepts it. | IMX95RM §13.5 |
| `m7-load-m7-view` | unconfirmed | The M7 entry loads at `0x0`, the M7's own view of its ITCM, with its entry at `0x303C0000` in the M33 view, as NXP's mkimage TCM target does. The manual says otherwise: the load address is a system-map address. No board run has confirmed that the enclave accepts `0x0`. | IMX95RM §3.2, IMX95RM §3.3, IMX95RM §13.5 |
| `sig-align-4` | unconfirmed | SPSDK 3.15.0 writes the signature directly after the SRK table array, on a 4-byte boundary of the signature block. The manual says otherwise: each part starts on an 8-byte boundary, with zero padding, which is what the layout check wants. `nxpimage ahab verify` accepts the 4-byte form; no board run has confirmed that the enclave does. | IMX95RM §13.6 |

Not deviations: the image has no separate entry for the DDR firmware, which the layout
check does not require (IMX95RM §13.5): an image with a real `oei.bin` carries that firmware inside the OEI
entry, and the layout check does not look into that entry; the order, the vendor container V1 first and then the OEM container O1, is the
ROM's; O1 carries OEI and the M33 System Manager; V1 is on its own SRK set, and the checker fails it on the OEM
SRK hash (`--nxp-srk-hash` must differ from `--srk-hash`); the headers fit their 16 KB and the OEM container
is 1 KB aligned. O2 is the A55 set SPL loads (`loader-set`: one A55-only OEM container right after an O1
that carries an A55 executable, on the OEM SRK set).

## What step (c) on the board would check

Step (c) is the on-board run: the accepted image loaded in the OEM open life cycle, and the enclave's
events and info read back afterwards. It would show only that this image starts on this board at its
silicon revision; it says nothing about the signing root, because an OEM-open device holds no SRK hash.
Nothing in this repository does it, and the test PKI image cannot pass a closed device, whose fuses hold
another SRK hash. What it would add to the host checks: whether the enclave accepts the container order and
entry layout chosen above, whether each core starts at the stated address, and what the event log says. The host
checks follow IMX95RM §13.5, IMX95RM §13.6, IMX95RM §13.7 and IMX95RM §13.12.3; the board run is still what confirms
them on this board. The
per-life-cycle rules are in the i.MX 95 Security Reference Manual, which this repository does not cite.

## Left open

- The container order, the grouping and the M7 addresses against the ROM's rules: answered by the
  [Layout check](#layout-check) (IMX95RM §13.5, IMX95RM §3.3). The order and the grouping are the ROM's, with O2 as the A55 set SPL
  loads and V1 on its own vendor test SRK set; the M7 entry point is in the
  M33-view ITCM, its load address in the M7's own view. Still open: the three *unconfirmed* deviations
  (`ele-core-6`, `m7-load-m7-view`, `sig-align-4`), for a board run or the Security Reference Manual.
- trusted-firmware's Cortex-M7 image in place of the stand-in, and whether the OEI given initialises the M7 TCM.
- `container_version` is SPSDK's default; `fuse_version` and `sw_version` are 0 for this test image only. The real anti-rollback floor and the fuse capacity for it are open;
  this test decides neither.
