# ftpm — design

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-23
> Conflicts with this document are defects. Fix them here first.

The `ftpm` row of SPEC.md gives the board a firmware TPM 2.0, so that it is provisioned like any other system through
go-xkms's existing TPM 2.0 workflows: endorse-01, then enroll-01, then device-attest-01 in the `tpm` format. Issue #378.
This page is the detail of that row of [SPEC.md](../SPEC.md); where the two differ, SPEC.md is right. On main are:

- the image configuration ([build.md](build.md)): the kernel driver, the TA as an early TA of OP-TEE, the `tee-data`
  partition for its NV, the `trusted-imx95-tpm.target` ordering point and the unit that creates the endorsement key;
- the NV storage selector `TRUSTED_IMX95_FTPM_NV`, and the file in the image that states the NV protection level
  ([NV storage](#nv-storage));
- the host-side checkers ([Checking a capture](#checking-a-capture)) and an offline integration test on a TPM double.

The make targets, scripts, variables and exit codes are in [cli.md](cli.md).
What is tested, and what is not, is in [test-plan.md](test-plan.md).

Nothing has run on the board, and nothing provisions it. In particular, no RPMB key is programmed and no
fuse is touched; the RPMB key is a provisioning-station step after OEM close, a one-time, irreversible step that is the
owner's decision alone.

Sources are the documents in [references/](../references/README.md) and public upstream projects named in the
text. A version not yet chosen is marked **to be pinned**; a fact no source read here gives is marked
**unconfirmed**.

## Starting point

- The BSP's board image has no firmware TPM: the kernel's `CONFIG_TCG_FTPM_TEE` is off, and the
  BSP's OP-TEE (4.10) carries the PKCS#11 TA only. The BSP release is pinned, provisionally,
  under the `secure-world` row (`secure-world` step (a), [secure-world/build.md](../secure-world/build.md#the-pins)):
  `lf-6.18.37-2.1.0`, whose recipe builds OP-TEE 4.10.0 (`optee-os_4.10.0.imx.bb`).
- `secure-world` provides TF-A BL31 and OP-TEE ([secure-world/architecture.md](../secure-world/architecture.md)).
  This row owns what the firmware TPM adds on top: the TA, the kernel driver, the TPM's NV storage, the EK and
  measured boot.

## Components and boot order

The A55 boot path, in order. The stages before BL31 are the board's existing boot chain; how the boot container
hands the A55 its first image is in the `boot-container` row.

1. **Boot ROM and EdgeLock secure enclave.** AHAB verifies each signed container image before it runs
   ([SPEC.md](../SPEC.md), `boot-container` row).
2. **System Manager on the Cortex-M33.** NXP's firmware; the board boots on the M33 (UM12527 Rev. 1.0 §2.3).
3. **The A55 loader stage that starts BL31.** In NXP's i.MX flow this is U-Boot SPL loading BL31, OP-TEE and
   U-Boot proper from the boot container. The pinned sources confirm this for the FRDM-IMX95-PRO image, with no
   TF-A BL2 ([measured-boot.md](measured-boot.md#boot-flow)); that the deployed binary is that build is
   **unconfirmed (board)**.
4. **TF-A BL31** (`secure-world`).
5. **OP-TEE OS with the fTPM as an early TA.** The fTPM TA is OP-TEE's `optee_ftpm` project, which runs
   Microsoft's TPM 2.0 reference implementation (`ms-tpm-20-ref`); it is not part of `optee_os` itself. Built as an
   early TA, it is linked into the OP-TEE image, so the TA itself needs no file system to load. The TA is `optee_ftpm`
   4.10.0 on the `ms-tpm-20-ref` commit its README names, both pinned in `secure-world/bsp.lock`. `make secure-world`
   ([secure-world/build.md](../secure-world/build.md#the-flags)) and the image's `optee-ftpm` recipe build it, unchanged,
   against the BSP's OP-TEE 4.10, which carries no fTPM of its own.
6. **U-Boot proper.** Upstream U-Boot has a TEE-backed TPM 2.0 driver for the OP-TEE fTPM (`CONFIG_TPM2_FTPM_TEE`);
   the BSP's U-Boot does not build it for this board at the pinned commit
   ([measured-boot.md](measured-boot.md#u-boot-proper)). Without it U-Boot cannot extend PCRs.
7. **Linux with `tpm_ftpm_tee`.** The kernel's firmware-TPM driver (`CONFIG_TCG_FTPM_TEE`) finds the TA on the TEE
   bus and registers a TPM 2.0 device; the kernel's resource manager exposes it as `/dev/tpmrm0`. With REE FS
   storage the TA's NV needs `tee-supplicant`: the kernel lists the TA on the TEE bus only when the supplicant first
   opens `/dev/teepriv0`, and the driver's probe then opens the TA and registers the chip (read at the pinned
   kernel, OP-TEE and systemd commits). "`/dev/tpmrm0` present at boot" therefore means present once the supplicant has
   started. The pinned systemd's udev rules already provide `dev-tpmrm0.device`, but its `tpm2.target` is not held for
   a unit that does not name it, so the image carries `trusted-imx95-tpm.target` (`Requires=` and `After=`
   `dev-tpmrm0.device`, `After=tee-supplicant@teepriv0.service`, wanted by `multi-user.target`). A TPM user
   puts `Wants=` and `After=trusted-imx95-tpm.target` in its unit. The target sends no TPM command.
8. **Users.** go-xkms's TPM 2.0 workflows and go-trusted-platform reach the TPM through `/dev/tpmrm0`.

## NV storage

The TPM's NV memory (seeds, persistent handles, NV indices, counters) is kept as the TA's OP-TEE persistent
objects, in the storage `CFG_FTPM_TA_TEE_STORAGE_ID` selects.

| | RPMB on the board's eMMC | REE file system |
|---|---|---|
| Rollback | The eMMC's write counter anchors the state | None: root on Linux can restore an older copy of the files |
| Survives a rootfs reflash | Yes, unless the RPMB data is wiped too | Yes for a rewrite of the root partition (the NV is on `tee-data`, which it does not touch); no for a full-image flash, which recreates `tee-data` empty |
| Use from U-Boot | U-Boot can serve OP-TEE's RPMB requests itself (unconfirmed for this board) | No `tee-supplicant` before Linux, so U-Boot cannot reach the TPM's NV |
| Precondition | The eMMC's RPMB authentication key is programmed: once, irreversibly | None |
| Confidentiality | OP-TEE encrypts objects with keys derived from the hardware unique key | The same |

Both rest on OP-TEE's hardware unique key. The pinned i.MX 95 port has the enclave derive it: `CFG_IMX_ELE` is on by
default (imx-optee-os `99f4089`, `core/arch/arm/plat-imx/conf.mk:306`), and OP-TEE panics when the enclave does not
answer (`core/drivers/crypto/ele/ele.c:723-742`). That the board's key is unique to the device is **unconfirmed**. Wiping
the NV store destroys the TPM's seeds, and with them the EK the issued certificate names
([EK lifecycle](#ek-lifecycle)).

The `ftpm` row of SPEC.md sets the location: on production devices the NV is in the eMMC RPMB, written
only after OEM close; the REE file system (on the `tee-data` partition) holds it on development boards only. A
development board therefore has no rollback protection. Programming the RPMB key is open: the key is not programmed
on any board, and nothing in this repository programs it.

The build selects the location with `TRUSTED_IMX95_FTPM_NV`: `reefs` (default, development boards) or `rpmb`
(production). The image build, the image parse and the standalone secure-world build resolve it with one script, and
stop on any other value and when two sources disagree ([cli.md](cli.md#the-nv-selection)). `reefs` also sets
`CFG_INSECURE=y`: without RPMB this OP-TEE has no rollback counter for the REE file system and opens no object there
otherwise, so a `reefs` build is a development configuration. `rpmb` sets `CFG_INSECURE=n`.

Neither selection lets OP-TEE program the RPMB key, so RPMB writes fail until the provisioning station has
programmed it after OEM close. The secure world (`bl31.bin`, `tee.bin`) was built with `rpmb`, twice and
byte-identical, with `CFG_RPMB_WRITE_KEY=n` and `CFG_RPMB_TESTKEY=n` in its effective configuration. The Yocto parse
took `rpmb` ([rpmb-parse.md](rpmb-parse.md)), but no Yocto build built the image with it
([build.md](build.md#what-the-build-host-showed), [the `rpmb` selection](build.md#the-rpmb-selection-built)). The pinned OP-TEE 4.10 has
`CFG_REE_FS_INTEGRITY_RPMB`, and the `rpmb` build turns it on (it follows `CFG_RPMB_FS`).
With it OP-TEE keeps the hash of the REE FS directory in the RPMB. Read from source, not seen on a board: after a
full-image flash recreates `/data/tee`, that hash no longer matches, and OP-TEE opens and creates no REE FS object, the
PKCS#11 TA's included ([build.md](build.md#the-rpmb-selection-built)). The fTPM NV, in the RPMB itself, is not affected.
Open, all **unconfirmed**: how OP-TEE's RPMB frames reach the eMMC (`tee-supplicant`, or the kernel's in-kernel RPMB
routing and `CONFIG_RPMB`); U-Boot's RPMB path on this board; RPMB access at runtime (no board has run the
`rpmb` `tee.bin`).

**Where the NV lives.** `tee-supplicant` (the BSP's OP-TEE client, enabled in the image) keeps OP-TEE's
REE file system under `/data/tee` (`--fs-parent-path`). `/data` is a separate writable partition, GPT name `tee-data`
(`platform-image/files/wic/trusted-imx95.wks.in`), mounted by `tee-data-mount.service` before the supplicant starts; the root file system
stays read-only, which is why the NV cannot live on it. The NV therefore persists across a reboot.

**Lifecycle (as the SPEC.md row states it).** The NV is not wiped automatically:

- A rewrite of the root partition keeps the NV. It lives on `tee-data`, which a root update does not touch, so the
  TPM's seeds and EK and the PKCS#11 keys survive root updates. Nothing on the board erases the NV on its own.
- Writing the whole `.wic` is the reprovisioning path: it recreates `tee-data` empty, and so erases the fTPM NV
  (under `reefs`) and all of OP-TEE's REE-FS storage under `/data/tee`: every TA's private REE objects, PKCS#11 tokens
  and keys included, under both selections (the `rpmb` setting keeps the PKCS#11 TA's objects in REE FS). Under
  `reefs` the board then has a new EK ([EK lifecycle](#ek-lifecycle)); under `rpmb` the fTPM NV is in the RPMB,
  outside `tee-data` (table above), and the hash kept there stops new REE FS objects as well (above).
- There is no manual or emergency wipe command; that is not in scope.

`tee-data-mount.service` picks the `tee-data` partition on the same disk as `/` (never a global partition label, which
could name another medium's NV) and fails closed if there is none or more than one; `tee-supplicant` then does not
start. It mounts the partition as ext4, read-write, with `nosuid`, `nodev` and `noexec`. The NV is plain files that root
on Linux can copy or roll back.

**The level the image states.** Both images carry `/usr/share/trusted-imx95/ftpm-nv-level`, mode 0444, on the
read-only root file system. It holds one line, the NV protection level of the selection the image was built with:

| `TRUSTED_IMX95_FTPM_NV` | `/usr/share/trusted-imx95/ftpm-nv-level` |
|---|---|
| `reefs` (development boards) | `ftpm-nv-level: REE FS, no rollback protection` |
| `rpmb` (production) | `ftpm-nv-level: RPMB` |

The TA's own build writes the line: `do_deploy` of `optee-ftpm_4.10.0.bb` runs the recipe's `ftpm-nv-level` with its
`TRUSTED_IMX95_FTPM_NV` and deploys the line beside the selection (`optee-ftpm/ftpm-nv`), and
`trusted-imx95-tee-nv` installs it. `optee-os` stops before it compiles (`bbfatal`, naming both values) when the TA
was built with another selection than its own, so an image cannot state one level while its TA stores in the other.
The file states the build selection, nothing more. It observes nothing at run time, is bound to no evidence
(question 9 below) and is given to no appraiser (question 8 below): it is the build's word, not a measurement.

## EK lifecycle

1. **First boot.** The TPM has empty NV. The `trusted-imx95-ftpm-ek` unit, which the production image installs with
   tpm2-tools, creates the endorsement key from the endorsement primary seed with the RSA 2048 default template of the
   TCG EK Credential Profile (`rsa2048`) and makes it persistent at 0x81010001, the handle the device-lifecycle pages
   use. Endorsement authorisation is empty at creation; the hierarchy authorisations are set by go-xkms provisioning.
   A key already at the handle is kept; the unit never clears or replaces one. `TRUSTED_IMX95_FTPM_EK_ALG` and
   `TRUSTED_IMX95_FTPM_EK_HANDLE` hold the two values; the production image and `make platform-image-parse` accept
   these defaults only.
2. **No manufacturer certificate.** A discrete TPM ships an EK certificate from its maker; this fTPM has none, and
   nothing on the board vouches for the EK on its own.
3. **endorse-01.** go-xkms's endorse-01 issues the EK certificate, and certifies the fTPM EK only after an EdgeLock
   enclave attestation. What it checks before it signs is go-xkms's. go-xkms stores the certificate in the TPM, at the
   NV index the TCG EK Credential Profile gives the EK's type (`0x01C00002` for the RSA 2048 EK), and reads it back
   from there at enroll-01. That write goes to the fTPM's NV store, as the EK's own does.
4. **enroll-01**, then **device-attest-01** in the `tpm` format, as go-xkms defines them.
5. **Re-provisioning.** Anything that clears the endorsement hierarchy or wipes the NV store gives the board a new
   EK, and the issued certificate no longer matches it. A full-image flash is the only way this repository provides to
   clear the TPM; it ships no path that runs `TPM2_Clear`. Under `rpmb` that flash does not reach the NV
   ([NV storage](#nv-storage)), so the EK stays. The certificate is then reissued through endorse-01, against
   a fresh attestation statement of the enclave.

The EK, and any attestation key derived for device-attest-01, are fTPM keys in OP-TEE storage, not enclave keys.
They are the device's TPM identity, held outside the enclave, and not board keys. The `secure-key-handling` row's
requirement that the board's keys stay in the enclave's key store is unchanged, and no board key moves into the fTPM.

## Measured boot

A PCR can be extended only once something can talk to the TPM. The fTPM exists from OP-TEE's start, but a stage
reaches it only through OP-TEE, so the measurements of earlier stages reach the PCRs only as an event log handed
forward and replayed.

| Stage | Can it extend the fTPM PCRs? | Gap |
|---|---|---|
| Boot ROM, enclave (AHAB) | No: runs before OP-TEE | No TCG event log from the ROM or the enclave is known; AHAB verification is not a measurement. The enclave's own attestation (RM00284 §3.12) is a separate root |
| System Manager (M33) | No: runs before OP-TEE, on another core | No event log at the pinned imx-sm ([measured-boot.md](measured-boot.md#system-manager)); nothing measures it |
| Cortex-M7 image | No: another core | Loaded by the ROM and enclave flow, measured by no stage ([measured-boot.md](measured-boot.md#cortex-m7-image)) |
| U-Boot SPL | Not directly: runs before BL31 and OP-TEE | Loads BL31, OP-TEE and U-Boot and writes one event for each into a log, with this repository's patch; nothing measures SPL itself ([measured-boot.md](measured-boot.md#u-boot-spl)) |
| TF-A BL31 | Not directly | Measured by SPL's event. The i.MX 95 BL31 port does not build TF-A's own measured boot and there is no BL2 ([measured-boot.md](measured-boot.md#tf-a-bl31)) |
| OP-TEE OS and early TAs | Yes: OP-TEE hands SPL's log to the fTPM TA, which extends its events | Measured by SPL's event; the early TAs, the fTPM TA among them, are part of the measured `tee.bin` ([measured-boot.md](measured-boot.md#op-tee-os-and-early-tas)) |
| U-Boot proper | Yes, with `CONFIG_TPM2_FTPM_TEE` and reachable NV (RPMB only) | With REE FS, U-Boot has no NV path; the BSP does not build the driver ([measured-boot.md](measured-boot.md#u-boot-proper)) |
| Linux kernel, initramfs | Yes, once `/dev/tpmrm0` exists | Anything before the supplicant starts is measured only if U-Boot extended it; no firmware log reaches it ([measured-boot.md](measured-boot.md#linux-kernel-and-initramfs)) |
| Linux user space (IMA) | Yes | IMA starts in TPM-bypass ([measured-boot.md](measured-boot.md#linux-user-space-ima)) |

The per-stage reading at the pinned sources, with what closing each gap would take, is
[measured-boot.md](measured-boot.md). What source cannot settle is marked **unconfirmed (board)** there.

**The depth accepted for device-attest-01.** On development boards every stage before Linux user space is accepted as a
listed gap. The `hsm-self-defence` row decides the IMA anchor
([ima.md](../hsm-self-defence/ima.md#init-order-ima-starts-before-the-firmware-tpm-exists)). U-Boot measurement is taken
up again with the `rpmb` selection.

**The event log is on.** `TRUSTED_IMX95_OPTEE_EVENT_LOG` in
`platform-image/recipes-security/optee/optee-ftpm-flags.inc` is the one setting for both sides. With `on`, OP-TEE is
built with `CFG_CORE_TPM_EVENT_LOG=y`, and the fTPM TA with `CFG_TA_MEASURED_BOOT=y` and a buffer for the whole log.
`off` builds both without the log. No image has been built with `on`, and it has not run on the board. Which memory
holds the log until the TA replays it, and who can write there, is in
[measured-boot.md](measured-boot.md#the-build-time-address-of-the-log).

The image states the setting it was built with in `/usr/share/trusted-imx95/ftpm-measured-boot`, mode 0444: one line,
`ftpm-measured-boot: on` or `ftpm-measured-boot: off`. The TA's recipe writes it and `trusted-imx95-tee-nv` installs it.
`optee-os` stops the build when the TA was built with the other setting. Like `ftpm-nv-level`, the file is the word of
the build, not a measurement.

## Checking a capture

`make ftpm-capture-check FTPM_CAPTURE=<dir> [FTPM_NV=reefs|rpmb] [FTPM_MEASURED_BOOT=off|on]`
(`scripts/ftpm-capture-check.py`, [cli.md](cli.md#ftpm-capture-check)) checks, on the host, text and files captured on
the board from read-only tpm2-tools commands. It talks to no TPM and no board. The image
recipes now build with the event log on, so the caller must state `FTPM_MEASURED_BOOT=on` for a capture of a current
image; the default, `off`, is for an image without the log. `<dir>` holds:

| File | Command on the board |
|---|---|
| `properties-fixed.txt` | `tpm2_getcap properties-fixed > properties-fixed.txt` |
| `pcrs.txt` | `tpm2_getcap pcrs > pcrs.txt` |
| `ek-before.pub` | `tpm2_readpublic -c <EK handle> -f tss -o ek-before.pub` |
| `ek-after.pub` | the same command after a reboot, `-o ek-after.pub` |
| `device.txt` | `ls -l /dev/tpm0 /dev/tpmrm0 > device.txt` |
| `units.txt` | `systemctl is-active trusted-imx95-tpm.target tee-supplicant@teepriv0.service > units.txt` |
| `pcr-values.txt` | `tpm2_pcrread sha256 > pcr-values.txt` |
| `fuses-before.txt` | read-only fuse read; command not yet recorded. Read before the first boot command of the run |
| `fuses-after.txt` | the same read after the last boot command of the run |
| `nv-level.txt` | `cat /usr/share/trusted-imx95/ftpm-nv-level > nv-level.txt` |
| `measured-boot-level.txt` | `cat /usr/share/trusted-imx95/ftpm-measured-boot > measured-boot-level.txt`; only on an image that carries the file |

The image's EK is at 0x81010001 ([EK lifecycle](#ek-lifecycle)). Every capture
command is read-only: the capture uses only `tpm2_getcap`, `tpm2_readpublic`, `tpm2_pcrread`, `ls`,
`systemctl is-active`, `cat` and a fuse read that writes nothing; it never runs `tpm2_createek`, `tpm2_clear`, `tpm2_evictcontrol` or
any command that writes NV.

The checker prints one line per check, starting `PASS`, `FAIL` or `UNKNOWN`. It exits 0 only when every line is `PASS`,
1 when any is `FAIL` or `UNKNOWN`, and 2 on a usage error or when `<dir>` is not a directory:

- `tpm-identity`: the manufacturer and vendor strings are those the pinned `optee_ftpm` reports, so the TPM that
  answers is the fTPM TA and not another TPM;
- `firmware-version`: `TPM2_PT_FIRMWARE_VERSION_1` and `_2` are those of the pinned `optee_ftpm`;
- `sha256-bank`: a SHA-256 PCR bank is allocated;
- `ek-stable`: the EK public area is byte-for-byte the same after the reboot;
- `device-node`: `/dev/tpm0` and `/dev/tpmrm0` are both character devices;
- `tpm-target`: `trusted-imx95-tpm.target` and `tee-supplicant@teepriv0.service` are both `active`;
- `pcr-unextended`: SHA-256 PCRs 0 to 16 hold the reset value, as expected of an image built with the event log off; a
  `FAIL` names the extended PCRs;
- `pcr-measured`, in place of `pcr-unextended` with `FTPM_MEASURED_BOOT=on` (the checker's `--measured-boot on`), for
  an image that measures its boot: at least one of SHA-256 PCRs 0 to 16 is extended. It does not judge the values;
  that is for `make measured-boot-check` ([measured-boot-chain](../measured-boot-chain/README.md));
- `fuses-unchanged`: `fuses-after.txt` is byte-for-byte `fuses-before.txt`, so no fuse word changed during the run.
  Both reads must be `word <n>: 0x<8 hex digits>` lines, `<n>` counting up from 0, with `#` comment lines first; a
  read that does not parse makes the check `UNKNOWN` naming the file, a `FAIL` names the first differing line, and no
  message prints a fuse value;
- `nv-protection`: `nv-level.txt` is exactly the line `ftpm-nv-level` prints for the expected NV selection, the
  line the image carries at `/usr/share/trusted-imx95/ftpm-nv-level`, and one newline: `ftpm-nv-level: REE FS, no rollback protection` for `reefs` (the default), or
  `ftpm-nv-level: RPMB` for `rpmb` (`FTPM_NV=rpmb`, the checker's `--nv rpmb`). The other selection's line is a
  `FAIL` naming the level found and the level expected; a missing or empty file, more than one line or any other text
  is `UNKNOWN`. A `PASS` shows the statement the image was built with ([NV storage](#nv-storage)), not an appraised
  result: the file observes nothing at run time and is bound to no evidence;
- `measured-boot-level`: `measured-boot-level.txt` is exactly `ftpm-measured-boot: off` (the default) or
  `ftpm-measured-boot: on` (`FTPM_MEASURED_BOOT=on`), and one newline. The other line is a `FAIL`; any other text is
  `UNKNOWN`. A missing file is `UNKNOWN` with `on`; with `off` the check then prints no line. Like `nv-protection`,
  it shows the image's statement, not an appraised result.

A missing, empty, truncated or unparsable file makes its checks `UNKNOWN`, never `PASS`; the one
exception is a missing `measured-boot-level.txt` with `off`, above. The pin is read from the
`optee-ftpm` recipe (its version and `SRCREV_ftpm`). The pinned `optee_ftpm` 4.10.0 force-includes its own
`reference/include/VendorString.h` (its `sub.mk`), which sets the manufacturer, the vendor strings and the
firmware version; that firmware version is a date constant of the header, not the release number. A recipe that
moves to another revision fails both pinned checks until that revision's values are read and recorded in the
checker. The fixtures under `test/fixtures/ftpm-capture/` are synthetic.

## Board run

The procedure for the board steps 1 to 4 of [issue #378's plan](../plans/378.md#steps-that-need-the-board). No run
has taken place; the board result is recorded in [build.md](build.md) after the run. An image that carries
`/usr/share/trusted-imx95/ftpm-nv-level` also gives `nv-level.txt`, the plan's step 6, in the same capture.

- **Boot media.** The `reefs` debug image boots from a microSD card
  ([step B3](../platform-image/board-boot.md#the-microsd-card-and-board-step-b3)), or by serial download to RAM
  ([step B2](../platform-image/board-boot.md#the-ram-boot-bundle-and-board-steps-b1-and-b2)). The fTPM checks need the
  card: with the root in RAM, `tee-data-mount` finds no disk that holds `/` and fails, so `tee-supplicant` does not
  start, `/dev/tpmrm0` does not appear and no EK is created. The boot-switch position is in UM12527 Rev. 1.0 §2.3. The eMMC, its boot partitions and its RPMB are never written;
  no step writes a fuse, changes the life cycle or programs the RPMB key, and the `rpmb` build is never booted on
  the board. With the card, `tee-data-mount` takes the card's `tee-data` partition, so the fTPM NV is created on the
  card.
- **Step 1 is observation only.** Both routes start this build's unsigned `imx-boot`. Step 1 waits
  for the boot-container documentation to state that starting this `imx-boot` on a board in its open life cycle
  changes no fuse word (open), as [board-boot.md](../platform-image/board-boot.md#the-ram-boot-bundle-and-board-steps-b1-and-b2)
  says. The fuse words are also read before and after the run, below. Steps 2 to 4 follow this boot.
- **Fuse words.** The fuse words are read before and after the run (`fuses-before.txt` before the first boot
  command, `fuses-after.txt` after the last one), and both readings go into the run record. `fuses-unchanged`
  compares them.
- **The capture, read-only.** The console log of the boot and the runtime transcript of
  [board-check.md](../secure-world/board-check.md#the-capture-read-only), and the files of
  [Checking a capture](#checking-a-capture). The image creates the EK on its first boot, so
  `ek-before.pub` is read, the board rebooted, and `ek-after.pub` read (the plan's step 3). Without both files
  `ek-stable` is `UNKNOWN` and the other checks stand.
- **On the host.** `python3 scripts/secure-world-bootlog-check.py --log boot.log --runtime runtime.txt` and
  `make ftpm-capture-check FTPM_CAPTURE=<dir>`, the second from a checkout of the commit the image was built from
  (`checkout_commit` in the image's `build-info.txt`), as the plan's
  [slice 7](../plans/378.md#slice-7-board-result) says.
- **Never committed.** The capture carries the device's EK and fuse words; it is never committed to this
  repository.

## Later steps, not this design

On main: the image configuration ([build.md](build.md)) with the first-boot EK in the production image,
its parse under both NV selections ([rpmb-parse.md](rpmb-parse.md)), the capture checker
([Checking a capture](#checking-a-capture)), and `make integration-test-ftpm`, which runs the
capture checker on the fixtures, then the EK creation and the evidence collector on a TPM double. Left to issue #378: the board test
([plan 378](../plans/378.md#steps-that-need-the-board)), whose capture the checker reads. Provisioning through go-xkms
waits for a board run of the enclave attestation command of the `secure-key-handling` row. The measured-boot gaps stay
listed; none is closed. This row needs no redeploy to the eMMC. A write of the eMMC is a separate
approval, with the full image, after a backup of the stock contents.

## Open questions for the owner

1. **RPMB key programming. Open.** The RPMB key is not programmed on any board, and nothing in this repository
   programs it. The build option `TRUSTED_IMX95_FTPM_NV` selects where the NV lives; development boards hold it in the REE file system, with
   no rollback protection. A root rewrite keeps the NV; a full-image flash erases it, as the SPEC.md row states.
2. **fTPM TA source and revision. Settled.** `optee_ftpm` 4.10.0, as [the TA](#components-and-boot-order) states.

The numbers 3 to 7 are not used: what they asked is settled and stated above as rules
([the EK template, re-provisioning and the TPM identity](#ek-lifecycle), [measured-boot depth](#measured-boot),
[the eMMC](#later-steps-not-this-design)).

8. **How the level reaches the appraiser. Open.** The SPEC row says the NV protection level "is reported" and names
   no channel and no recipient. Recommendation, not an answer: the evidence collector of the `device-lifecycle` row
   reads `/usr/share/trusted-imx95/ftpm-nv-level` and carries it to go-xkms endorse-01 as a new field of the
   endorse-01 evidence bundle. That is a new version of the bundle ([evidence-bundle.md](../device-lifecycle/evidence-bundle.md))
   and a change of go-xkms's verifier; neither is planned.
9. **Whether the statement binds to evidence. Open.** The file is the build's own word: the level is fixed when
   `tee.bin` is built (the TA's `CFG_FTPM_TA_TEE_STORAGE_ID` and OP-TEE's `CFG_RPMB_FS`), and nothing a device
   presents today proves which `tee.bin` it runs. Recommendation, not an answer: on development boards accept the
   unbound statement and call it a statement, not evidence; on production devices bind it through the signed boot
   container that holds `tee.bin`, with the `boot-container` and `measured-boot-chain` rows.
10. **Whether "fTPM is the host TPM" joins the SPEC row. Open.** The row does not hold that sentence; it holds the
    result, "`platform-rooted` with no `vtpm.boundary`", and its text is the owner's. Recommendation, not an answer:
    nothing needs the sentence; whether the row states the reason beside the result is the owner's wording to choose.
