# secure-world — the board check of a captured boot log

> **Status: REFERENCE** · Scope: trusted-imx95 `secure-world` step (c), the capture and the host-side check · Last verified: 2026-12-09
> How a captured boot of the board is checked against [bsp.lock](../../secure-world/bsp.lock). The build is
> [build.md](build.md), the design [architecture.md](architecture.md); conflicts with them are defects in this file.

**Step B1 ran on the stock image on 2026-12-09; steps B2 and B3 are not run yet.** Plan 377's step B1 (the board as
it runs, [plan 377](../plans/377.md#board-steps)) ran the capture script without `--ta` on the development board's
stock image and this host script on the capture; its verdicts are in
[Observed on the stock image](#observed-on-the-stock-image-step-b1-2026-12-09). It shows the stock firmware's state,
not this repository's build. B2 (this build in RAM over serial download) and B3 (step (c) on B2, with `--ta`) are not
run yet: they wait for the `boot-container` row's (#376) document stating that starting the unsigned `imx-boot`
changes no fuse word (open). Beyond B1 the checker, the capture script and the host script are proven only against
fixtures that `test/secure_world_bootlog_test.sh` and `test/secure_world_board_check_test.sh` write at run time from
the lock's tokens.

`scripts/secure-world-bootlog-check.py` reads one boot's console capture and, optionally, a runtime transcript, and
checks them against `secure-world/bsp.lock`. It is offline and read only: it opens no connection and changes nothing.

```text
python3 scripts/secure-world-bootlog-check.py [--lock secure-world/bsp.lock] --log boot.log [--runtime runtime.txt]
```

Each check prints `PASS|FAIL|INFO|SKIP <check>: <detail>`; the last line is
`SUMMARY secure-world-bootlog: PASS|FAIL`, followed by `; skipped: <checks>` when any check was skipped. A check
whose input is absent is SKIP, never PASS. The exit status is 0 with no FAIL, 1 with one, 2 on a usage error or an
unreadable or malformed input.

## The checks

The pinned trees are read at the lock's commits: `imx-atf` at `TFA_COMMIT`, `imx-optee-os` at `OPTEE_COMMIT`,
`meta-imx` at `META_IMX_COMMIT`, and `linux-imx` at `6e694eda40aabd6671fca82b5416dbd76beeebb9`, the `SRCREV` of
`meta-imx-bsp/recipes-kernel/linux/linux-imx_6.18.bb:22-24` at `META_IMX_COMMIT` (the commit
`platform-image/manifest.lock`'s `meta-imx` layer carries). The public tags `lf-6.18.37-2.1.0` of `imx-atf` and of
`imx-optee-os` peel to `TFA_COMMIT` and `OPTEE_COMMIT` (read with `git ls-remote` on 2026-12-01).

| Check | Proves | Pattern and source |
|---|---|---|
| `bl31-version` | The running BL31 is the pinned one. FAIL when the banner is absent, names another tag or commit, or ends in `-dirty` | `BL31: v<version>(<build type>):<build string>`: `imx-atf` `bl31/bl31_main.c:133-134` prints the version string and the build message; `Makefile:147-150` sets the build string to `git describe --always --dirty --tags` and the version string to `v<VERSION>(<BUILD_TYPE>):<BUILD_STRING>`, and `Makefile:180` passes it in. PASS when the build string is `TFA_TAG` or ends in a prefix (7 or more hex digits) of `TFA_COMMIT`; `scripts/secure-world-build.sh` fetches the commit and the tag only as `FETCH_HEAD`, so its build string is likely the bare abbreviated commit |
| `optee-version` | The running OP-TEE is the pinned one. FAIL when no line names `OPTEE_COMMIT`, or any line names another revision or commit | Two sources, either one enough. OP-TEE core's `I/TC: OP-TEE version: <describe>` line (`core_v_str`, built from `TEE_IMPL_VERSION`, OP-TEE's `git describe --always --dirty=-dev`): PASS on `LF_RELEASE` or a prefix of `OPTEE_COMMIT`, FAIL on a `-dev` suffix. The Linux driver's `optee: revision <major>.<minor> (<build id>)` line (`drivers/tee/optee/smc_abi.c`, from the OS revision call, whose build id is OP-TEE's `TEE_IMPL_GIT_SHA1`): the revision equals the one the script records for `OPTEE_COMMIT` (4.10, the `optee-os_4.10.0.imx.bb` recipe at `META_IMX_COMMIT`) and the build id, a zero-padded number, equals a prefix of `OPTEE_COMMIT`. A line without a build id names no commit |
| `optee-insecure` | OP-TEE was built with `CFG_INSECURE=n`, the production `rpmb` NV selection. FAIL when the warning appears, as it does for the default `reefs` selection, which needs `CFG_INSECURE=y` for its REE FS storage ([build.md](build.md#production-configuration-306)) | The token `configuration might be insecure` of OP-TEE core's warning, printed at info level next to the version line when `CFG_INSECURE=y`. SKIP when OP-TEE core printed no info-level (`I/TC:`, `D/TC:`, `F/TC:`) line; TA lines (`/TA:`) do not count, since a TA's log level is set apart from the core's: the warning cannot print below core log level 2, so its absence proves nothing |
| `optee-debug-markers` | How verbose the running OP-TEE is (INFO, the count) | OP-TEE's trace prefixes `D/TC:`, `F/TC:`, `D/TA:`, `F/TA:` (debug and flow levels, `CFG_TEE_CORE_LOG_LEVEL` 3 and 4) |
| `optee-driver` | Linux found OP-TEE and its driver probed. FAIL on a probe failure or no probe | `optee: initialized driver`, printed at the end of the probe in `drivers/tee/optee/smc_abi.c`; a FAIL on an `optee` line with `mismatch` (API UID, revision or capabilities) or a probe that `failed` |
| `tee-devices` | The TEE device nodes exist. FAIL unless both are character devices | `ls -l` lines ending in `/dev/tee0` and `/dev/teepriv0` whose mode starts with `c` |
| `pkcs11-slot` | OP-TEE's PKCS#11 TA answers through `libckteec`. FAIL with no such slot | A `Slot <n> (0x<n>):` line of `pkcs11-tool --list-slots` whose description, or whose `token model` or `token manufacturer` line, names `OP-TEE` or the TA's UUID `fd02c9da-306c-48c7-a49c-bbd827ae86ee` ([build.md](build.md#the-flags)) |
| `ftpm-device` | The fTPM TA answers through the kernel's TPM device. FAIL when `/dev/tpmrm0` is not listed as a character device, or a TPM read has no section, no exit status, or a non-zero one; SKIP when the transcript has no TPM part | The `ls -l` line ending in `/dev/tpmrm0`, and the `exit status: <n>` lines after the `$ tpm2_getrandom` and `$ tpm2_getcap` prompts (read only: random bytes, a capability read) |
| `xtest` | The OP-TEE test suite's summary (INFO, never PASS; `SKIP xtest: not captured` when absent) | `<n> subtests of which <m> failed`, `<n> test cases of which <m> failed` |

The script keeps only the short tokens above; it copies no source text. The `imx-atf` and `meta-imx` lines above
were read at the pinned commits. The OP-TEE and Linux line numbers are not given: the vendor C source was not
read, so those patterns follow the upstream symbols named and are confirmed only when the board
run passes. A reader with the trees adds the lines.

## The capture (read only)

`scripts/secure-world-board-capture.sh` captures one booted board, read only: no write to the board's storage, no
reflash, no fuse, no `tee-supplicant` restart. It runs on the board with the tools of a stock BSP image (POSIX `sh`,
`mkdir`, `cp`, `ls`, `tar`, `rm`, `dmesg`; with `--ta` also `pkcs11-tool` and tpm2-tools).

```text
secure-world-board-capture.sh [--root DIR] [--work DIR] [--ta] [--tee-storage DIR] [--build-info FILE] > capture.tar
```

It copies `dmesg`, `/proc/cmdline`, `/proc/config.gz`, `/sys/firmware/fdt` and `/sys/firmware/devicetree/base`, and
writes the runtime transcript (`runtime.txt`: each command after a `$ ` prompt line, its output, and an
`exit status: <n>` line) into one working directory under `--work` (default `/run`). procfs files report no size,
so they are copied, never archived in place. The script refuses to start unless that directory is on tmpfs, writes
the directory as one tar stream to standard output, and removes it. `--root` (default `/`) prefixes every path it
reads; the tests use it on a scratch root.

- **Without `--ta`** (the default) the transcript is `ls -l /dev/tee0 /dev/teepriv0 /dev/tpmrm0` only. No session
  with a trusted application is opened, so `pkcs11-slot` and `ftpm-device` are SKIP.
- **`--ta`** adds `pkcs11-tool --module /usr/lib/libckteec.so.0 --list-slots`, `tpm2_getrandom --hex 16` and
  `tpm2_getcap properties-fixed` on `/dev/tpmrm0`. A first session can create objects in OP-TEE's secure storage,
  so `--ta` is refused unless tee-supplicant's storage directory (`--tee-storage`, default `/data/tee`) is on tmpfs.
  It is also refused unless `--build-info FILE` (read under `--root`; copy the booted build's `build-info.txt` to the
  board's tmpfs) records `ftpm-nv: reefs`: on an `ftpm-nv: rpmb` image secure storage is RPMB, and an unreadable file
  or one without the line is refused too, before any session opens.
- `xtest` is never run: it creates and deletes objects in secure storage, so it is not read only, and the check
  reports `SKIP xtest: not captured`. A run of `xtest -l 0` needs the owner's approval; its output goes in the
  transcript after a `$ xtest -l 0` line.

On the host, unpack the stream, add the Cortex-A55 serial console log of the same boot, from power-on to the login
prompt, as `boot.log` (`dmesg` alone has no BL31 or OP-TEE core lines, which print before Linux, so `bl31-version`
FAILs on it), and optionally the `build-info.txt` of the build that was booted, then run the host script:

```sh
mkdir cap && tar -C cap -xf capture.tar
cp boot.log build-info.txt cap/secure-world-capture/
make secure-world-board-check SW_CAPTURE=cap/secure-world-capture
```

## The host script

`scripts/secure-world-board-check.sh [--lock FILE] <capture dir>` (the `make` target above) is offline and read only.
It needs `boot.log`, `runtime.txt`, `dmesg.txt`, `cmdline`, `config.gz`, `fdt` and `devicetree/` in the directory, and runs, each
under a `--- <part>` header:

| Part | Runs |
|---|---|
| `bootlog` | `secure-world-bootlog-check.py --log boot.log --runtime runtime.txt` |
| `dmesg` | `secure-world-bootlog-check.py --driver-only --log dmesg.txt`: `optee-driver` (the driver's `optee: initialized driver` line, no failure line) and `optee-driver-revision`, which requires every `optee: revision` line to carry the lock's revision and a non-zero build id naming `OPTEE_COMMIT` (no build id, or a zero one, names no commit and FAILs) |
| `window-tree`, `window-blob` | `dtb-secure-window-check.py --stage live` on `devicetree/` and on `fdt` ([linux-reservations.md](linux-reservations.md)) |
| `dma-tree` | `dma-posture-check.py --dt-dir devicetree --cmdline cmdline --kconfig` (the unpacked `config.gz`) ([dma-posture.md](dma-posture.md)) |
| `dma-blob` | `dma-posture-check.py --dtb fdt`, whose command line is the blob's `/chosen/bootargs` |
| `board-fit` | With `build-info.txt`, `dtb-secure-window-check.py --board-fit` on `devicetree/`: the live tree's `/memory` size (every available `/memory` node, read with the root's `#address-cells` and `#size-cells`; a root without them is an error) and the console `/chosen/stdout-path` names (an alias resolved, by unit address) against the `ddr-size` and `console-uart` of the `optee-board:` line ([build.md](build.md#board-fit-of-the-mx95evk-flavour)). `SKIP board-fit` without it |

The last line is `SUMMARY secure-world-board: PASS|FAIL|ERROR; <part>=<verdict> ...`. The exit status is 0 with no
FAIL, 1 with one, 2 on a usage error or a missing or malformed input (a missing file, or a `build-info.txt` without
an `optee-board:` line).

`test/secure_world_board_check_test.sh` builds capture directories and blobs at run time and runs the capture script
on a scratch `--root` with stub commands.

## What decides each step (c) check

[build.md](build.md#step-c-on-the-board) lists seven checks for step (c). The line that decides each:

| Step (c) check | Decided by |
| --- | --- |
| 1, the two banners | `bl31-version`, `optee-version` |
| 2, `/dev/tee0` and `/dev/teepriv0` | `tee-devices` |
| 3, the PKCS#11 slot list | `pkcs11-slot` (`--ta`) |
| 4, the fTPM answers | `ftpm-device` (`--ta`); needs the image's fTPM kernel driver, the `ftpm` row's |
| 5, TPM NV and PKCS#11 tokens survive a reboot | not decidable on tmpfs storage; the `ftpm` row (#378) |
| 6, the `mx95evk` flavour's memory map and console suit the board | the board boots, `optee-driver` passes, `board-fit` passes |
| 7, `xtest` | accepted (owner decision 1873, queue item 456): only on a B2 boot with tee-supplicant storage on tmpfs; never on the board's own storage. `xtest` stays SKIP until such a run is captured |

## Expected result on today's board

- **OP-TEE prints nothing on the console, so `optee-insecure` is SKIP.** NXP's release recipe sets
  `CFG_TEE_CORE_LOG_LEVEL=0` (`meta-imx-bsp/dynamic-layers/meta-arm/recipes-security/optee/optee-os-common-imx.inc:45-47`
  at `META_IMX_COMMIT`), and this repository's build keeps it ([build.md](build.md#the-flags)). At level 0
  OP-TEE prints neither its version line nor the insecure warning. The stock BSP and a pre-#309 image (both
  `CFG_INSECURE=y`) therefore do not FAIL this check as one might expect: they SKIP it, as do this repository's
  default `reefs` build (`CFG_INSECURE=y`) and its `rpmb` build (`CFG_INSECURE=n`). The board log cannot show the setting at that level; the build's own record of its flags
  (`build-info.txt`) is the evidence until a build with core log level 2 or more boots.
- `optee-version` rests on the driver's revision line and build id; `bl31-version` on the BL31 banner. Both PASS
  only when the running images come from this release's pinned commits; a stock image of another release FAILs.
- With the runtime transcript, `tee-devices` is expected to PASS. With `--ta`, `pkcs11-slot` is expected to PASS on
  an image that ships `libckteec` and `pkcs11-tool`, and `ftpm-device` on one whose kernel has the fTPM driver; `xtest`
  is SKIP.

### Observed on the stock image (step B1, 2026-12-09)

The board booted NXP's stock image, not this repository's build: U-Boot `2026.04-lf_v2026.04` (the live tree's
`/chosen/u-boot,version`), Linux `6.18.20-2.0.0`, a release older than the lock's `lf-6.18.37-2.1.0`. The booted blob
is the `NXP FRDM-IMX95-PRO` tree (compatible `fsl,frdm-imx95-pro`); its command line is
`console=ttyLP0,115200 earlycon root=/dev/mmcblk0p2 rootwait rw`, the same in `/proc/cmdline` and in the blob's
`/chosen/bootargs`. As Linux sees it: `optee_core` 0x8C000000-0x8DFFFFFF (32 MiB, no-map) and `optee_shm`
0x8E000000-0x8E1FFFFF (2 MiB, no-map) are reserved, the firmware reports PSCI v1.1, `/dev/tee0` and `/dev/teepriv0`
exist and `/dev/tpmrm0` does not. Fuse words read before and after the session were equal (their sha256 matched).

There was no serial console log (the board's console transmit is unreliable), so `boot.log` is the kernel log,
`dmesg`. The BL31 banner prints before Linux and is not in it: `bl31-version` cannot pass on this input, and its FAIL
records the missing console log, not a property of any build.

| Part | Check | Verdict | Reason |
|---|---|---|---|
| `bootlog` | `bl31-version` | FAIL | no BL31 version banner in the log (kernel log only, no console capture) |
| `bootlog` | `optee-version` | FAIL | driver revision 4.10, build id `37c7fbf84c40eb9e`: not `OPTEE_COMMIT` (the stock release's OP-TEE) |
| `bootlog` | `optee-insecure` | SKIP | OP-TEE printed no info-level core line |
| `bootlog` | `optee-debug-markers` | INFO | no debug or flow-level OP-TEE line |
| `bootlog`, `dmesg` | `optee-driver` | PASS | the Linux `optee` driver probed |
| `bootlog` | `tee-devices` | PASS | `/dev/tee0` and `/dev/teepriv0` are character devices |
| `bootlog` | `pkcs11-slot`, `ftpm-device` | SKIP | no `--ta`: no slot list and no TPM part in the transcript |
| `bootlog` | `xtest` | SKIP | not captured |
| `dmesg` | `optee-driver-revision` | FAIL | the same build id, not `OPTEE_COMMIT` |
| `window-tree`, `window-blob` | `reservation` | PASS | `optee_core@8c000000` (static, no-map) keeps 0x8C000000-0x8DFFFFFF of the window out of Linux |
| `window-tree`, `window-blob` | `pool` | FAIL | the dynamic `linux,cma` pool, 0x80000000-0xFEFFFFFF, may be placed in the window 0x8A000000-0x8DFFFFFF |
| `window-tree`, `window-blob` | `device`, `coverage` | PASS | every `memory-region` is outside the window; the booted tree's `/memory` starts at 0x90000000 |
| `dma-tree`, `dma-blob` | `dt-smmu`, `cmdline` | PASS | the SMMUv3 is enabled; no argument turns it off, into passthrough or lazy invalidation |
| `dma-tree`, `dma-blob` | `dt-master` | FAIL | `rcec@1,0` on the NETC bus, requester ID 0x8, is in no `iommu-map` entry; both PCIe hosts, both enabled ENETC functions and both USB controllers PASS |
| `dma-tree` | `kconfig`, `dma-strict` | PASS | SMMUv3 built in, no default passthrough, strict invalidation |
| `board-fit` | `board-fit` | SKIP | no `build-info.txt`: no build of this repository was booted |

The summary is `SUMMARY secure-world-board: FAIL` (exit 1), with `board-fit=SKIP` and every other part FAIL. Each
FAIL is a stock-image property already expected above or recorded for the BSP blobs in
[dma-posture.md](dma-posture.md#42-image-gate-verdict-on-the-recorded-inputs) (`pool`, `dt-master` on `rcec@1,0`),
except `bl31-version`, which needs a console log.
