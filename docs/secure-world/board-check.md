# secure-world — the board check of a captured boot log

> **Status: REFERENCE** · Scope: trusted-imx95 `secure-world` step (c), the host-side check · Last verified: 2026-12-01
> How a captured boot of the board is checked against [bsp.lock](../../secure-world/bsp.lock). The build is
> [build.md](build.md), the design [architecture.md](architecture.md); conflicts with them are defects in this file.

**Not run on the board yet.** The checker is proven only against fixtures that
`test/secure_world_bootlog_test.sh` writes at run time from the lock's tokens.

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
| `xtest` | The OP-TEE test suite's summary (INFO, never PASS; `SKIP xtest: not captured` when absent) | `<n> subtests of which <m> failed`, `<n> test cases of which <m> failed` |

The script keeps only the short tokens above; it copies no source text. The `imx-atf` and `meta-imx` lines above
were read at the pinned commits. The OP-TEE and Linux line numbers are not given: the vendor C source was not
read, so those patterns follow the upstream symbols named and are confirmed only when the board
run passes. A reader with the trees adds the lines.

## The capture (read only)

The coordinator captures one boot later, read only: no write to the board's storage, no reflash, no fuse, no
`tee-supplicant` restart.

1. **Boot log.** The Cortex-A55 console capture of one boot, from power-on to the login prompt, saved as
   `boot.log`. `dmesg` output alone has no BL31 or OP-TEE core lines (they print before Linux), so
   `bl31-version` FAILs on it; it still covers `optee-version` (the driver line) and `optee-driver`.
2. **Runtime transcript**, on the booted board, each command after a `$ ` prompt line so the script finds its
   section:

   ```sh
   { echo '$ ls -l /dev/tee0 /dev/teepriv0'; ls -l /dev/tee0 /dev/teepriv0 2>&1
     echo '$ pkcs11-tool --module /usr/lib/libckteec.so.0 --list-slots'
     pkcs11-tool --module /usr/lib/libckteec.so.0 --list-slots 2>&1; } > runtime.txt
   ```

   `--list-slots` reads slot and token information only. `xtest` is left out: it creates and deletes objects in
   OP-TEE's secure storage, so it is not read only, and the check reports `SKIP xtest: not captured`. A run of
   `xtest -l 0` needs the owner's approval; its output goes in the transcript after a `$ xtest -l 0` line.
3. Run the script on a host with the two files.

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
- With the runtime transcript, `tee-devices` and `pkcs11-slot` are expected to PASS on an image that ships
  `libckteec` and `pkcs11-tool`; `xtest` is SKIP.
