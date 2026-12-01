# Boot image on the test PKI (provisional)

Status: **PROVISIONAL**, the assembly slice of issue #161 in the `boot-container` row of
[docs/SPEC.md](../SPEC.md). Every value marked *default* below is a lane's choice, not the owner's,
and is open to change. Signing tool: SPSDK 3.14.0, the owner's decision in
[signing-tool-options.md](signing-tool-options.md); chip: i.MX 95 B0 (SPSDK family `mimx9596`,
revision `b0`).

`make boot-image-test` assembles the full boot image from its inputs, signs it with a throwaway
test PKI, verifies it and tamper-tests it. It never touches a board, a real block device, a fuse, the
life cycle or RPMB, and it writes no key: the four ECDSA P-384 test SRKs are generated in a `mktemp -d`
directory outside the clone and deleted on exit, and the `.bcf` fuse script `nxpimage ahab export`
writes is deleted unread. The SRK table hash it prints belongs to the test PKI only.

```sh
make boot-image-test                  # inputs, image, verify, tamper; out/boot-image/
make boot-image-test BI_M7=<file>     # trusted-firmware's Cortex-M7 image for that entry (also BI_UBOOT, BI_ELE)
make boot-image-inputs                # only collect the inputs (pins checked first)
```

The image, `inputs.txt` and a `SHA256SUMS` over both go to `out/boot-image/` (`BI_OUT`), which is
git-ignored. The pinned SPSDK venv is the one of [signing-pipeline.md](signing-pipeline.md).

## Containers and order (default)

`scripts/ahab/boot-image.yaml` writes three OEM containers, in this order, each signed with test SRK 0 of
a four-key table:

| # | Container | Image entries (SPSDK name, core) | Input |
|---|---|---|---|
| 1 | ELE | `ele`, core `ele` | `ele.bin` |
| 2 | System Manager and M7 | `system_manager`, `cortex-m33`; `executable`, `cortex-m7-1`, load `0x00000000`, entry `0x303C0000` | `m33_image.bin`, `m7_image.bin` |
| 3 | Cortex-A55 | `atf`, `uboot`, `tee`, all `cortex-a55`; `atf` load and entry `0x8A200000`; `tee` load and entry `0x8C000000`; `uboot` at SPSDK's default | `bl31.bin`, `u-boot.bin`, `tee.bin` |

Container 3's addresses:

- `tee` `0x8C000000` is imx-atf `af9eb2c` `plat/imx/imx9/imx95/platform.mk:63` (`BL32_BASE ?= 0x8C000000`) and
  imx-optee-os `99f4089` `core/arch/arm/plat-imx/conf.mk:729` (`CFG_TZDRAM_START = CFG_DRAM_BASE + 0x0C000000`).
  `CFG_DRAM_BASE ?= 0x80000000` for the mx95 flavours is `conf.mk:299` at that commit. The entry is
  written out in the yaml, because the `tee` shorthand cannot carry an address; its other fields equal what
  the shorthand produced.
- `atf` `0x8A200000` is imx-atf `af9eb2c` `plat/imx/imx9/imx95/include/platform_def.h:33`
  (`BL31_BASE U(0x8A200000)`). SPSDK 3.14.0's `atf` default is the same address, so the shorthand stays.
- `uboot` is a stand-in with SPSDK's default address.

`test/boot_image_test.sh` reads the parse of the built image: container 3 holds three entries, all
`cortex-a55`, carrying `bl31.bin`, `u-boot.bin`, `tee.bin` in that order, and the `atf` and `tee`
load address and entry point equal the values above.

The M7 entry is laid out as `scripts/ahab/m7-container.yaml` lays it out
([m7-load-path-survey.md](m7-load-path-survey.md) §3, §5). The order and the grouping into containers
are a default. The boot ROM's order is now known: it loads a container set, has the enclave verify it, then
jumps. The set is the NXP/ELE container, an optional V2X container, then the mandatory OEM container (the
Cortex-M33 System Manager, OEI, DDR firmware, optional Cortex-A55 images, the Cortex-M7 image, which the M33 ROM
loads) (IMX95RM Rev. 7 §13.5, pp. 286-293, Tables 47-51; §13.12.3, pp. 305-308). `scripts/ahab/container-manifest.yaml` (the policy
checker's manifest, #12) describes a different split (an NXP container, then an M7-only OEM container,
then a data-only A55 container); this image does not satisfy it and is not checked against it.

## Inputs and their pins

`scripts/boot-image-inputs.sh --collect` copies the six inputs and writes `inputs.txt`
(`name`, `real` or `STAND-IN`, SHA-256). `--check` validates the pins offline (it is in `make test`);
`--fetch DIR` downloads the two pinned sources and fails closed on a SHA-256 mismatch.
[`boot-container/inputs.lock`](../../boot-container/inputs.lock) holds the pins, for the BSP release
`lf-6.18.37-2.1.0` that `system-manager/sm.lock` and `secure-world/bsp.lock` pin (provisional until
#14 Q2).

| Input | Source | Pin |
|---|---|---|
| System Manager `m33_image.bin` | `make system-manager`, `out/system-manager/` | `system-manager/sm.lock` |
| Cortex-M7 image `m7_image.bin` | external, trusted-firmware's: `BI_M7=<file>`, else a stand-in (see below) | none; not tied to a source |
| BL31 `bl31.bin`, `tee.bin` | `make secure-world`, `.secure-world/out/` | `secure-world/bsp.lock` |
| U-Boot `u-boot.bin` | a build of NXP's `uboot-imx`, branch `lf_v2026.04` | commit `bb41975a…` and the SHA-256 of its source archive, in `inputs.lock` |
| ELE firmware `ele.bin` | NXP's `firmware-ele-imx` 2.0.7 installer | the installer's SHA-256 in `inputs.lock` |

`bl31.bin` and `tee.bin` count as real only if they come from a verified `make secure-world` output: when
they are taken from `.secure-world/out/` (not given with `--bl31` or `--tee`), `--collect` requires
`SHA256SUMS` there to list both files with the files' SHA-256, and the `lock:` line of `build-info.txt` to
equal the SHA-256 of this tree's `secure-world/bsp.lock`. A miss fails closed, naming the file, and
writes no `inputs.txt`. A file passed with `--bl31` or `--tee` is not checked.

`m33_image.bin` counts as real only if it comes from a verified `make system-manager` output: when it is
taken from `out/system-manager/` (not given with `--system-manager`), `--collect` reads, without sourcing
them, `SHA256SUMS` there, which must list `m33_image.bin` with the file's SHA-256, and `sm-manifest.txt`,
which must hold every `key=value` line of `system-manager/sm.lock` unchanged and the line
`reproducible=yes`. A missing file, a missing or different line or a different digest fails closed,
naming `m33_image.bin`, and writes no `inputs.txt`. A file passed with `--system-manager` is not checked.

`inputs.lock` also records that `meta_imx_commit` equals `META_IMX_COMMIT` of `secure-world/bsp.lock`;
`--check` fails if the two differ. The U-Boot and ELE values were read from the meta-imx recipes at
that commit (`u-boot-imx-common_2026.04.inc`, `firmware-ele-imx_2.0.7.bb`) and each digest was also
computed from the downloaded file. A U-Boot or ELE binary you pass in is **not** checked against a pin:
the pins cover the sources, and nothing here ties a built binary to its source.

## Stand-ins

An input with no file becomes a **STAND-IN** payload: a 4 KiB random blob whose first line says
`STAND-IN <name>: not a real image`. It is signed like a real payload, so the container, signature and
hash checks are real for it, but the image is not bootable. `inputs.txt` and the run's last lines say
how many entries are stand-ins. The target uses `make system-manager` and `make secure-world` output
when it is there; the M7 image is only ever one you pass in. The run recorded here (2026-11-23, lane #161) had three real inputs and three stand-ins:

| Input | State | SHA-256 |
|---|---|---|
| `m33_image.bin` (System Manager) | **real**, `make system-manager`, reproducible over two builds | `83d1e019f10f5b285080e83207de1450a3e381346ff6d7c7c280a1c64c878d9b` |
| `bl31.bin` (TF-A) | **real**, `make secure-world` | `5a81a6f5d98f21724c578a9034f4dba29a14cf3aaccd63f12d493eb3e88be6d8` |
| `tee.bin` (OP-TEE, fTPM and PKCS#11 early TAs) | **real**, `make secure-world` | `224b0a6a71532fe63429ab3e6430bca85d3b39a4fa3981fd2796f0c7f1535fb0` |
| `m7_image.bin` | STAND-IN (trusted-firmware's image, external) | random per run |
| `u-boot.bin` | STAND-IN | random per run |
| `ele.bin` | STAND-IN | random per run |

All six entries, real and stand-in, were signed, verified (3 of 3 containers) and tamper-rejected. The
blockers of the two stand-ins:

- **U-Boot**: the pinned source archive downloads and matches its SHA-256 (checked in the lane), and the
  pinned Arm aarch64 toolchain of `secure-world/bsp.lock` is there, but `make imx95_19x19_frdm_pro_defconfig`
  stopped at `bison: not found`. The lane host has no bison, flex, bc, swig, setuptools or gnutls
  headers, no Docker, and an empty apt index; installing host packages was out of scope. The platform
  image's Yocto build (#14) is the intended builder. Until then pass `BI_UBOOT=<file>` (not tied to its
  source, see above).
- **ELE firmware**: the installer's SHA-256 matched when downloaded in the lane, but unpacking it needs a
  person to accept NXP's licence agreement, so the script never unpacks it. Pass `BI_ELE=<file>`. On a
  device this position is NXP's own container; here it is an OEM-signed `ele` entry (see "Containers").

## The Cortex-M7 image is external

The M7 image is trusted-firmware's `imx95` row's (`docs/SPEC.md`, the Cortex-M7 firmware bullet and the
firmware-split rule). This repository does not build one. `boot-image-inputs.sh` takes the file given as
`BI_M7=<file>` (`--m7`), and otherwise signs the labelled stand-in. An earlier slice of this lane added an
in-repo idle image and a `make m7-image` target; they were removed again because the M7 firmware is outside
this row. The lane also fetched NXP's `mcux-component` repository once while exploring a public M7 demo,
before reading its click-through licence; it built nothing from it and deleted it, and nothing from it or
from any other NXP-licensed repository is in this repository.

The address facts the entry relies on stay as before: load `0x00000000`, the M7's own view of its TCM, and
entry `0x303C0000` (survey §3, §5). The TCM is 256 KB ITCM plus 256 KB DTCM by default, ITCM at `0x303C0000`
in the M33's view; `M7_CFG` TCM_SIZE can change the split only while the M7 TCM-size fuse is unblown and the M7 is
held in reset (IMX95RM Rev. 7 §3.2 Table 13, pp. 63-64, p. 77; §32.5.1.42, pp. 1111-1112). Whether the TCM needs
ECC initialisation before it is written stays **unconfirmed** (not in the facts read from IMX95RM Rev. 7).

## What the test checks

1. `nxpimage ahab verify` accepts the whole image, and its log shows three containers authenticating
   against the OEM test SRK with one signature each.
2. `nxpimage ahab parse` writes six payloads, and each input is the prefix of its parsed payload (SPSDK pads
   the System Manager, BL31, U-Boot and tee entries to 1 KiB; the U-Boot padding is not all zero bytes).
3. `scripts/ahab/policy-check.sh` runs on the whole image against `scripts/ahab/boot-image-manifest.yaml`
   and must print `policy: OK`. The manifest has three `oem` positions in the order of `boot-image.yaml`
   and lists the entries as `nxpimage ahab parse` reports them; every sha256, load address and entry
   point is a `policy:<NAME>_...` key, and no value is committed. Then
   `scripts/ahab/rm-layout-check.py` reads the same image without SPSDK and must print `rm-layout: OK`
   (see [Layout check](#layout-check)). `boot-image.sh` writes the policy file
   in its work directory: the test-PKI SRK table hash, `USED_SRK_ID` 0, `SRK_REVOKE_MASK` 0,
   `FUSE_VERSION_MIN` 0, each payload's sha256 as parsed (SPSDK pads it, so it is not the `inputs.txt`
   digest), and the addresses (the ELE, M7 and tee ones from `boot-image.yaml`; the System Manager, BL31
   and U-Boot entries are SPSDK shorthands with no address there, so theirs are read from the parse).
   The checker also requires that every non-zero byte lies in a container header, a signature block or a
   referenced payload. The manifest is separate from #12's `container-manifest.yaml`, which stays as #12
   leaves it. The run fails on anything but `policy: OK`.
4. For each of the six signed payloads, each of the three container headers (a byte past the 4-byte tag
   word) and each of the three signature blocks, one byte is flipped in a copy of the image and
   `nxpimage ahab verify` must fail. The offsets come from the parse, not a byte-pattern scan. The run
   stops on the first accepted tamper.

`test/boot_image_test.sh` (in `make test`) runs these on stand-in inputs, with the pin checks, the
stand-in labelling, the fail-closed fetch and an independent byte flip through `boot-image.sh verify`.
It also checks `policy: OK`, refuses two mutated manifests (atf and tee swapped, one entry dropped), and
runs four negative cases on scratch copies: (a) the image cut short by 1 KiB fails verify or the policy
check; (b) one non-zero byte planted in a gap that no header, signature block or payload covers fails the
policy check, naming the offset; (c) a second image on a fresh test PKI verifies, but fails the first
image's policy file on the SRK table hash; (d) a policy file with `USED_SRK_ID` 1 fails; (e) a policy file
with `FUSE_VERSION_MIN` 1 fails, naming `fuse_version` (the same file at 0 prints `policy: OK`, as the control).
The test also reads `fuse_version` and `sw_version` of each of the three containers from the parse of the
built image and requires each to equal 0, the value `boot-image.yaml` sets (the test holds the constants, so
a yaml change must be made in the test too). The test checks this host side only. It also runs the layout
check on the written image against the committed profile and requires that a copy of the profile without
`m7-load-m7-view` fails, naming that deviation and the M7 entry.

## Layout check

`scripts/ahab/rm-layout-check.py <image> --profile <file> --srk-hash <hex>` is a second checker of the
built image, independent of SPSDK: it reads the bytes with the Python standard library (`python3 -I`) and
checks them against the AHAB 2.0 container layout of IMX95RM Rev. 7 Ch. 13, as the facts below state it in
our words. `boot-image.sh` runs it right after the policy check, with
`scripts/ahab/boot-image-rm-profile.txt` and the SRK table hash `scripts/ahab/srk-hash.py` prints for the
same configuration, and stops on anything but `rm-layout: OK`. It prints one `ok <rule> <where>` or
`FAIL <rule> <where>: <why>` line per check (`<where>` is `c<k>/-` for container k, `c<k>/e<i>` for its
entry i) and exits 1 on any FAIL. `test/ahab_rm_layout_test.sh` (in `make test`) builds byte fixtures in
a temp dir and runs one mutant per rule.

It walks the containers from the image offset in 16 KB steps for as long as a container tag is found
and the slot's header starts before the earliest payload any container read so far points at, so payload
bytes are never read as a header (the test image puts every header in its own 16 KB slot). The rule names are those of the output.

- **Container header** (IMX95RM Rev. 7 §13.5, Tables 47-48, pp. 288-291): `header-tag`,
  `header-version`, `header-length`; in the flags word `flags-srk-set`, `flags-reserved`, `flags-vdet`
  (the forbidden VDET value) and `fast-boot` (the invalid mode, and the NOR-only mode on any other boot
  device; §13.12.3, pp. 305-308); `header-reserved` and `image-array` (the image array ends before the
  signature block).
- **Image entries** (Tables 50-51, pp. 291-293): `entry-type`, `entry-core`, `entry-hash-type`,
  `entry-reserved`; `entry-bounds` (the payload lies inside the file and after its container's header
  and signature block); `image-hash` (recomputed with `hashlib`, the digest left-aligned with a zero
  tail; a SHAKE hash fails closed, as its output length is not in the facts held); `image-iv` (zero);
  `entry-overlap` (no payload overlaps a header or another payload).
- **Signature block** (Table 52, pp. 293-294; Table 56, p. 298): `sigblk-tag`, `sigblk-version`,
  `sigblk-length` (the signature block's offset plus its length is the container length),
  `sigblk-parts`, `sigblk-order`, `sigblk-align` (8-byte boundaries), `sigblk-overlap` (each part
  starts at or after the previous part's end), `sigblk-padding` (zero), `sigblk-bounds`, `signature-tag`, `signature-length` (ECDSA as r then s, for the selected SRK's curve).
- **SRK** (pp. 294-295, p. 298): `srk-array-tag`, `srk-table-tag`, `srk-record-tag`, `srk-record-alg`,
  `srk-record-curve`, `srk-record-flags`, `srk-table-length`, `srk-data-tag`, `srk-data` (the SRK data
  names the selected key), `srk-array-length`, and `srk-hash`: its own SHA-512 over the SRK table alone,
  compared with the value passed in.
- **Profile** (the boot device, its page size, the known deviations): `boot-offset` (Table 49, p. 291,
  including the second image set); `set-order`, `one-per-kind`, `oem-present`, `oem-m33` and `srk-set`
  (§13.5, pp. 286-287; a container whose entries are all ELE firmware is the ELE container, all V2X
  dummy the V2X container, any other the OEM container); `header-size` and `oem-align` (p. 287,
  on every container: the `a55-own-container` deviation lifts only `one-per-kind`);
  `m7-tcm` (the M7 entry point in the M33-view ITCM, its load range in the M33-view ITCM or DTCM;
  §3.2, Table 13, pp. 63-64; Table 14, p. 77); `profile`, `deviation` and `deviation-unused`.

It does not check the signature itself or the range it covers (`nxpimage ahab verify` does), the key
digests in the SRK records, or any per-life-cycle rule (the Security Reference Manual is not available).

### Known deviations of the test image

The profile lists each deviation as `deviation=<name> <class> <cite>`; the checker knows each name and
lifts one rule for that one shape only. A deviation the image shows that is not listed fails as
`deviation`, a listed one the image does not show fails as `deviation-unused`. *Simplification*: a
test-image choice a device image would not make. *Unconfirmed*: SPSDK's or NXP's usual output, which
departs from the RM facts as held here; a board run or the Security Reference Manual decides.

| Deviation | Class | What the test image does | Cite |
|---|---|---|---|
| `ele-oem-srk` | simplification | The ELE firmware container is signed with the OEM test SRK set; on a device it is NXP's own container. | IMX95RM Rev. 7 §13.5, pp. 286-287 |
| `ele-core-6` | unconfirmed | The ELE firmware entry names core 0x6 (SPSDK's `ele`); the core values held are the M33, A55 and M7 ones. | IMX95RM Rev. 7 §13.5, Table 51, pp. 292-293 |
| `a55-own-container` | simplification | BL31, U-Boot and tee sit in a third container after the OEM container. The ROM loads one container per kind, so it does not load them; they belong in the OEM container or a container a later loader reads. | IMX95RM Rev. 7 §13.5, pp. 286-287 |
| `m7-load-m7-view` | unconfirmed | The M7 entry loads at `0x0`, the M7's own view of its ITCM, with its entry at `0x303C0000` in the M33 view, as NXP's mkimage TCM target does ([m7-load-path-survey.md](m7-load-path-survey.md) §3). Which view the M33 ROM wants for the load address is not in the facts held. | IMX95RM Rev. 7 §3.2, Table 13, pp. 63-64; Table 14, p. 77; §13.5, p. 287 |
| `sig-align-4` | unconfirmed | SPSDK 3.14.0 writes the signature directly after the SRK table array, on a 4-byte boundary of the signature block, where the RM puts each part on an 8-byte boundary. `nxpimage ahab verify` accepts it; whether the enclave does is for a board run. | IMX95RM Rev. 7 §13.5, Table 52, pp. 293-294 |

Not deviations: the image carries no OEI and no DDR firmware, which the OEM container may carry but need
not (IMX95RM Rev. 7 §13.5, pp. 286-287); the order, ELE container first and then the OEM container, is the
ROM's; the OEM container carries the M33 System Manager; the headers fit their 16 KB and the OEM container
is 1 KB aligned. Nothing in the ROM's set initialises DDR, which the A55 images' addresses would need, but
those sit in the container the ROM does not load (`a55-own-container`).

## What step (c) on the board would check

The brief's "step (c)" is read here as the on-board run of
[dev-boot-workflow-survey.md](dev-boot-workflow-survey.md) §8 step 3: the accepted image loaded in the
OEM open life cycle, and the enclave's events and info read back afterwards. It would show only that this
image starts on this board at its silicon revision; it says nothing about the signing root, because an
OEM-open device holds no SRK hash (§7 there). Nothing in this repository does it, and the test PKI image
cannot pass a closed device, whose fuses hold another SRK hash. What it would add to the host checks:
whether the enclave accepts the container order and entry layout chosen above, whether each core starts
at the stated address, and what the event log says. IMX95RM Rev. 7 gives the container order and the ROM's
load, verify and jump sequence (§13.5, §13.12.3); the board run is still what confirms them on this board. The
per-life-cycle rules need the i.MX 95 Security Reference Manual, which is not yet available.

## Left open

- The container order, the grouping and the M7 addresses against the ROM's rules: answered by the
  [Layout check](#layout-check) (IMX95RM Rev. 7 §13.5, pp. 286-287; §3.2, Table 13, pp. 63-64; Table 14,
  p. 77). The order is the ROM's; the grouping is not, as the A55 container lies outside the set the ROM
  loads and the ELE container is OEM-signed (both simplifications); the M7 entry point is in the
  M33-view ITCM, its load address in the M7's own view. Still open: the three *unconfirmed* deviations
  (`ele-core-6`, `m7-load-m7-view`, `sig-align-4`), for a board run or the Security Reference Manual.
- trusted-firmware's Cortex-M7 image in place of the stand-in, and the TCM size and ECC.
- Real inputs for the two stand-ins (U-Boot, ELE), and a pin that ties a built U-Boot to its source.
- `container_version` is SPSDK's default; `fuse_version` and `sw_version` are 0 for this test image only. The real anti-rollback floor and the fuse capacity for it are open
  (`anti-rollback-survey.md`); this test decides neither.
- The relation to `scripts/ahab/container-manifest.yaml` (a different split) is for #12 to settle.
