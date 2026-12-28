# IMA measurement log in the platform image

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The platform image carries Linux IMA as a measurement log only. It has no
appraisal, no EVM and no keys: IMA records what ran and what was read, and it
refuses nothing. The image with IMA builds, and builds reproducibly
([Reproducibility inputs](#reproducibility-inputs)). It has not been run on a
board; the [board validation list](#board-validation-list) is what the first
board run checks.

## What is measured, and where it goes

The kernel side is the fragment
[`ima.cfg`](../../platform-image/recipes-kernel/linux/files/ima.cfg), applied
by the linux-imx bbappend next to `hardening.cfg`, `ftpm.cfg`,
`xkmsd-node.cfg` and `watchdog.cfg`. Its options
are listed in [`kernel-required.txt`](../../platform-image/kernel-required.txt):

| Option | Value | Why |
| --- | --- | --- |
| `INTEGRITY`, `IMA` | y | IMA itself |
| `IMA_MEASURE_PCR_IDX` | 10 | the PCR IMA extends (the usual one) |
| `IMA_NG_TEMPLATE` | y | the ima-ng template: a file hash with its algorithm name, and the path |
| `CRYPTO_SHA256`, `IMA_DEFAULT_HASH_SHA256` | y | sha256 file hashes, not the sha1 default |
| `IMA_READ_POLICY` | y | a verifier on the board can read the loaded policy back |
| `IMA_WRITE_POLICY` | not set | the policy is loaded once and cannot be replaced |
| `IMA_APPRAISE`, `IMA_ARCH_POLICY`, `EVM` | not set | measurement only |
| `IMA_KEXEC` | not set | the list is not carried over a kexec; the image has no kexec |

No `ima_appraise=` or `ima_policy=` boot argument is set.
`make hsm-self-defence-check` keeps it measurement only: it fails when
`ima.cfg` sets an `IMA_APPRAISE*`, `IMA_ARCH_POLICY` or `EVM*` option, or when
`ima-policy` has any rule other than `measure` or `dont_measure`.

The policy is [`ima-policy`](../../platform-image/recipes-security/ima/files/ima-policy).
It is installed at `/etc/ima/ima-policy` by the `trusted-imx95-ima-policy`
recipe, which the image installs. systemd's IMA setup loads it from PID 1 at
boot (systemd v259.5 `src/core/ima-setup.c:18`, `IMA_POLICY_PATH
"/etc/ima/ima-policy"`). OE-core 5d1aa5c builds systemd with that setup:
`meta/recipes-core/systemd/systemd_259.5.bb:137`, `PACKAGECONFIG[ima]`, with
`ima` in the default list at line 59. A systemd bbappend in the layer keeps
`ima` on whatever a distro sets. The policy has three rules:

| Rule | Measures |
| --- | --- |
| `measure func=BPRM_CHECK mask=MAY_EXEC` | every program executed, on any file system |
| `measure func=FILE_MMAP mask=MAY_EXEC` | every library or other file mapped executable |
| `measure func=FILE_CHECK mask=MAY_READ fsuuid=7c0b6f1e-…0004` | every file read on the read-only root, named by the fixed UUID the wks file gives it |

This covers xkmsd's binary `/usr/bin/xkmsd` (by the first and third rules) and
its configuration `/etc/xkms/xkmsd.yaml` (by the third). The writable
partitions are `/var/lib/xkms` (xkmsd's state) and `/data` (the fTPM NV). Files
read there are not measured: their contents change at run time and a hash would
only record that. A program run from them is measured, by the first two rules.

Why this policy and not `ima_policy=tcb`:

- An IMA rule cannot name a path, so "xkmsd's config" has to be reached through
  something a rule can match.
- The tcb policy measures file reads only for uid 0. xkmsd runs as its own
  system user, whose uid is given out at build time, so a `uid=` rule cannot
  name it either.
- The root file system is read-only and its UUID is fixed in
  `platform-image/files/wic/trusted-imx95.wks.in`, so `fsuuid=` names
  exactly the files the image ships. Each file is measured once per boot, the
  first time it is read.

## Init order: IMA starts before the firmware TPM exists

**Confirmed from source** at the pinned revisions: linux-imx 6e694eda
(meta-imx 2eb758f, `linux-imx_6.18.bb`), imx-optee-os 99f4089 and optee_ftpm
a09269b (`secure-world/bsp.lock`).

1. IMA picks its TPM once. `init_ima` runs as a `late_initcall`
   (`security/integrity/ima/ima_main.c:1312`, "Start IMA after the TPM is
   available"). `ima_init` sets `ima_tpm_chip = tpm_default_chip()`
   (`ima_init.c:122-124`); with no chip it logs "No TPM chip found, activating
   TPM-bypass!". That is the only assignment of `ima_tpm_chip`: IMA never looks
   for a TPM again.
2. The fTPM is a TEE-bus device. Its TA declares
   `TA_FLAG_DEVICE_ENUM_TEE_STORAGE_PRIVATE`
   (optee_ftpm `include/user_ta_header_defines.h:54-57`). OP-TEE's device PTA
   returns TAs with that flag for `PTA_CMD_GET_DEVICES_SUPP` when the REE file
   system is on (`core/pta/device.c:101-106`), and answers
   `PTA_CMD_GET_DEVICES_RPMB` only when it is off (lines 107-114). Both of the
   project's NV flag sets keep `CFG_REE_FS` on
   (`platform-image/recipes-security/optee/optee-ftpm-flags.inc`).
3. The kernel asks for the `_SUPP` list only when tee-supplicant opens the
   supplicant device: `optee_open` schedules `optee_bus_scan`
   (`drivers/tee/optee/core.c:99-135`), which calls
   `optee_enumerate_devices(PTA_CMD_GET_DEVICES_SUPP)` (line 68). The probe-time
   scan asks only for `PTA_CMD_GET_DEVICES` (`smc_abi.c:1937`).
4. tee-supplicant is a systemd service, so `tpm_ftpm_tee` probes and
   `/dev/tpmrm0` appears after userspace has started, long after
   `late_initcall`. Building the driver in (`ftpm.cfg`) does not change that.

What follows, also from source:

- IMA runs in TPM-bypass for the whole boot. `ima_pcr_extend`, the only caller
  of `tpm_pcr_extend` in IMA, returns before that call when `ima_tpm_chip` is
  NULL (`ima_queue.c:149`).
  **PCR 10 is never extended.**
- The `boot_aggregate` entry, which should hash the boot PCRs, is all zeros
  (`ima_init.c:74`, `ima_add_boot_aggregate` computes it only with a chip).
- The measurement list is still kept in kernel memory and readable in
  securityfs. It is a log, but **not anchored to the TPM**: nothing outside the
  running kernel vouches that it is complete or unaltered.

### Options

| Option | What it takes | Trade-off |
| --- | --- | --- |
| (a) RPMB-only fTPM storage | `CFG_REE_FS=n` and the kernel RPMB route, so the TA is enumerated by `PTA_CMD_GET_DEVICES_RPMB` once the eMMC RPMB device registers | A secure-world and NV change. The RPMB key is not programmed on development boards; programming it is irreversible and needs the owner's approval. Whether enumeration then lands before `late_initcall` is unconfirmed. |
| (b) Kernel patch: IMA takes the TPM late | a patch to IMA that attaches a TPM appearing after init and extends the entries logged before it | A local kernel patch to carry and review. The entries before the attach are only as good as the kernel that held them. |
| (c) Change the TA flag to `TA_FLAG_DEVICE_ENUM` | probe-time enumeration | Not viable: the fTPM's storage needs tee-supplicant, which is not running at probe. |
| (d) Userspace replay | a service extends a PCR from the list once `/dev/tpmrm0` exists | Weak: userspace becomes the anchor, and entries after the replay still are not extended unless it keeps polling. |

The image takes none of the options. Development boards stay in TPM-bypass, so
the list is a log only, checked against the built image (see [Checking the list
against the built image](#checking-the-list-against-the-built-image)). Option
(a) goes together with the RPMB key for production boards, which stays open.
Option (b) changes no hardware, so it is the way to an anchored log on
development boards if one is needed.

## How a verifier reads the list

On the board, as root:

- `/sys/kernel/security/ima/ascii_runtime_measurements`: one line per entry,
  `PCR template-hash template-name file-hash path`, for example
  `10 <hex> ima-ng sha256:<hex> /usr/bin/xkmsd`. The first entry is
  `boot_aggregate`.
- `/sys/kernel/security/ima/binary_runtime_measurements`: the same list in the
  binary form tools replay.
- `/sys/kernel/security/ima/policy`: the loaded policy (`IMA_READ_POLICY`).

With a TPM attached, a verifier replays the list: starting from zeros, each
entry extends the running value by its template hash, and the end value must
equal PCR 10 read from the TPM (`tpm2_pcrread sha256:10`), in a quote signed by
the TPM for freshness. The file hashes are then compared with the image's known
values (`/usr/bin/xkmsd`, `/etc/xkms/xkmsd.yaml` and the rest of the root file
system are fixed per build).

On this image the replay cannot match: PCR 10 stays at its reset value and
`boot_aggregate` is zeros. A verifier can still compare the file hashes in the
list with the image's, and should treat a PCR 10 that is not all zeros as a
sign that something else extended it. Neither check is evidence that the list
is complete.

### Checking the list against the built image

[`scripts/ima-log-check.py`](../../scripts/ima-log-check.py) (Python 3, no
dependencies) does board validation item 4 offline. Its flags are in
[cli.md](cli.md#scriptsima-log-checkpy):

1. Copy `ascii_runtime_measurements` and `binary_runtime_measurements` off the
   board, and note `tpm2_pcrread sha1:10` (after tee-supplicant).
2. List the built root file system from the image build (the rootfs archive of
   the same build, extracted):
   `python3 scripts/ima-log-check.py manifest <rootfs dir> > manifest.txt`.
   It prints `sha256:<hex> <path>` for every regular file, the path absolute
   from the root, sorted bytewise; symlinks and special files are not listed.
3. Check each copy:
   `python3 scripts/ima-log-check.py check --log ascii_runtime_measurements
   --manifest manifest.txt --expect-bypass --require /usr/bin/xkmsd
   --require /etc/xkms/xkmsd.yaml --pcr10 <PCR 10>` (and the same with
   `--log binary_runtime_measurements`). Both must pass with the same replay
   value.

What `check` does: it accepts `ima-ng` and `ima-sig` entries on PCR 10 and
fails on any other template, PCR, bad hex, short or overlong record, naming
the entry. The kernel writes a space in a path as `_`, so manifest paths are
compared in that form; a list entry that two manifest paths match in that form
fails. An empty list is an unreadable input. A violation entry (a template
digest of zeros) always fails. It
recomputes every template digest from the entry's data (in bypass that is the
only integrity the list carries), replays the list and prints the value. The
first entry must be `boot_aggregate`. With `--expect-bypass` its hash must be
zeros, and a `--pcr10` that is not zeros fails as "something else extended
PCR 10"; without that flag the replay must equal `--pcr10`. No PCR value is
compared when `--pcr10` is not given. Against the manifest, a listed file
with another sha256, or a file hash that is not sha256, fails; a path not in
the manifest (a program on `/data`, say) is a `note: ... unknown` line, a
failure with `--strict`; each `--require` path must be in the list with the
manifest's hash, and `--require` without `--manifest` is a usage error. Exit 0 is a pass, 1 a failed check, 2 a usage error or an
unreadable input.

The legacy files carry SHA-1 template digests; newer kernels add per-bank
files such as `ascii_runtime_measurements_sha256`. The ASCII form shows its
bank by the hash length; for a binary file other than the legacy one, pass
`--bank sha256` (default `sha1`).

What it proves: the files the kernel reported reading have the hashes of the
built image, and the list is internally consistent. What it does not prove:
that the list is what ran. A compromised kernel can still report a made-up
list with the right hashes, and nothing anchors it (see
[What IMA cannot show](#what-ima-cannot-show)).

Source of the binary layout: the pinned linux-imx tree, revision
6e694eda40aabd6671fca82b5416dbd76beeebb9 (tag lf-6.18.37-2.1.0, the
`kernel_commit` of `platform-image/manifest.lock`), checked file by file in
[ima-log-layout.md](ima-log-layout.md): `ima_measurements_show` in
`security/integrity/ima/ima_fs.c` writes the PCR index, the template digest
in the file's bank (`sha1` for `binary_runtime_measurements`), the name
length and name, the data length and data, each u32 little-endian on arm64;
the `ima-ng` and `ima-sig` fields come from `ima_template_lib.c` (`d-ng` is
`<algo>:` and a NUL then the digest, `n-ng` the path and a NUL, `sig` the
file signature), each a u32 length then its bytes. The checker matches that
layout. The test
[`test/ima_log_check_test.sh`](../../test/ima_log_check_test.sh) holds a
fixture written byte by byte from that description, with its template
digests and PCR 10 value worked out by `sha1sum`, not by the checker.

## What IMA cannot show

- The A55 is a witness, not a guard. A compromised kernel can stop measuring,
  drop or rewrite entries, or report a list it made up. IMA only records what
  a trustworthy kernel saw; the kernel itself is measured by the boot chain,
  not by IMA.
- Without the TPM anchor (above), even an honest list cannot be told apart from
  a forged one by a remote verifier.
- Measurement only: a changed file is recorded, then runs anyway.
- Files read on the writable partitions are not measured, only programs and
  libraries run from them.
- Files read before the policy loads are not measured: the kernel's default
  policy is empty, so the earliest userspace, up to systemd's IMA setup, is not
  in the list. The gap is accepted: the image sets no built-in policy on the kernel command line to cover those files
  ([plan 284](../plans/284.md#options-not-taken)).
- Files read again after a change on the same inode are measured again only
  when IMA sees the change; on the read-only root that does not arise.

## Reproducibility inputs

- `ima.cfg` changes the kernel `.config`, so the embedded configuration
  (`CONFIG_IKCONFIG`, `kernel/config_data.gz`) and the kernel `Image` change.
- `/etc/ima/ima-policy` is a file in the root file system, so it changes the
  rootfs archive and the wic image.
- The systemd bbappend changes systemd's `PACKAGECONFIG` text; `ima` is already
  in the default list, so the built files are the same.

A `--repro` run of the image with these inputs gives two identical builds
([Reproducibility status](../platform-image/build.md#reproducibility-status)).

## Board validation list

1. `zcat /proc/config.gz` shows the `ima.cfg` values and no
   `CONFIG_IMA_APPRAISE=y` or `CONFIG_EVM=y`.
2. The kernel log has "No TPM chip found, activating TPM-bypass!" (the
   finding above), or, if not, record which TPM IMA found.
3. `/sys/kernel/security/ima/policy` reads back the three rules of
   `/etc/ima/ima-policy`, with `func=FILE_MMAP` shown as `func=MMAP_CHECK`;
   the kernel log shows systemd loaded it (item 3 of
   [Checking a capture](#checking-a-capture)).
4. `ascii_runtime_measurements` has `boot_aggregate` (zeros in bypass),
   `/usr/bin/xkmsd` and `/etc/xkms/xkmsd.yaml` with sha256 hashes equal to the
   files in the built rootfs: run `scripts/ima-log-check.py` on both
   securityfs copies ([Checking the list against the built
   image](#checking-the-list-against-the-built-image)).
5. `tpm2_pcrread sha256:10` (after tee-supplicant) gives the reset value.
6. xkmsd starts and serves as before; the boot time and the list length after
   an hour of service are recorded.
7. No file is refused: an edited copy of a binary on a tmpfs (RAM) still runs
   (measurement only).
8. The fuse words read at the boot loader prompt before the run equal those
   read after it. Test images boot from a microSD card or a serial download
   to RAM, observation only, and no fuse word changes; this check confirms it by comparing the fuse words read
   before the run with those read after it. The reads are read-only; no step
   writes a fuse.

## Checking a capture

[`scripts/ima-capture-check.py`](../../scripts/ima-capture-check.py) (Python 3,
no dependencies) judges the board validation list on the host, from files
copied off the board into one directory:

`make ima-capture-check IMA_CAPTURE=<dir> IMA_MANIFEST=<manifest.txt>`

The manifest is the output of `scripts/ima-log-check.py manifest <rootfs dir>`
for the same build. The two variables reach the script through the
environment. The capture directory holds these files:

| File | Content | Board validation item |
| --- | --- | --- |
| `config` | the running kernel's configuration, uncompressed | 1 |
| `dmesg` | the kernel log of this boot | 2, 3 |
| `policy` | securityfs `ima/policy` | 3 |
| `ascii_runtime_measurements` | securityfs, the legacy file, as read | 4 |
| `binary_runtime_measurements` | securityfs, the legacy file, as read | 4 |
| `pcr10-sha1` | PCR 10 of the sha1 bank, hex; left out when the TPM has no such bank | 4 |
| `pcr10-sha256` | PCR 10 of the sha256 bank, hex | 5 |
| `count`, `violations` | securityfs `ima/runtime_measurements_count`, `ima/violations` | 4, 6 |
| `uptime`, `boot-time` | `/proc/uptime`; the output of `systemd-analyze time` | 6 |
| `edited-run` | lines `path=`, `sha256=` and `status=` of the edited program | 7 |
| `fuses-before.txt`, `fuses-after.txt` | the fuse words read at the boot loader prompt before the run and after it, copied in by the operator | 8 |

It prints one `PASS`, `FAIL` or `UNKNOWN` line per item, numbered as the list:

1. Every `IMA*` line of `platform-image/kernel-required.txt` holds in
   `config`, and no symbol that the measurement-only gate refuses is set.
2. `dmesg` has the TPM-bypass line; when it does not, the check fails and
   prints the kernel's IMA and TPM lines, which name the TPM IMA found.
3. The rules of `policy`, white space normalised, equal the rules of
   `ima-policy` in order; `dmesg` has systemd's policy-load line,
   "Successfully loaded the IMA custom policy /etc/ima/ima-policy."
   (systemd v259.5 `src/core/ima-setup.c:86`). A difference in the rules is
   `FAIL`, and both sets are printed. When only the load line is absent, the
   item is `UNKNOWN`. Two details follow from the pinned sources (not run on a
   board):
   - The kernel stores `FILE_MMAP` and `MMAP_CHECK` as one hook and prints it
     as `func=MMAP_CHECK` (`ima_policy.c:1512-1514`, `:2039-2045`). The check
     takes these two names as equal. It accepts no other alias.
   - systemd writes the load line to the kernel log, before journald runs, so
     the check looks for it in `dmesg`. The capture has no journal file.

   The load line alone does not show that the rules are active. systemd logs it
   when its write succeeds; the kernel accepts or drops the rules later, when
   the file is closed. The rules read back from `policy` do show it.
4. Both lists pass `scripts/ima-log-check.py check` with `--expect-bypass`,
   the manifest, the two required paths and `--pcr10` from `pcr10-sha1` when
   present; its output is passed through. Both lists and `count` must agree on
   the length (else `UNKNOWN`: capture again) and the lists on the replay.
5. `pcr10-sha256` is the reset value, all zeros.
6. `violations` is 0; `count`, `uptime` and `boot-time` are printed as
   recorded values.
7. `edited-run` has status 0, and the ASCII list holds its path with its
   sha256.
8. `fuses-before.txt` and `fuses-after.txt` both parse, and then hold the same
   words. Each file may start with comment lines beginning `#`; every other
   line is `word <n>: 0x<8 hex digits>`, lowercase hex, with `<n>` counting 0,
   1, 2, ... in order and at least one word. Any other line makes the item
   `UNKNOWN`, naming the file and line number, even when both files hold the
   same text. A word that differs is `FAIL` naming the first differing word
   index; if only the word counts differ, it is `FAIL` naming both counts. No message prints a fuse value or
   the text of a refused line.

A file that is missing, empty or does not parse makes its item `UNKNOWN`,
never `PASS`; only a missing `pcr10-sha1` is allowed, and item 4 then compares
no PCR value. The script exits 0 only when every item passes, 1 otherwise,
and 2 on a usage error; `make` itself exits 2 for either failure. Captures are never committed: the test
[`test/ima_capture_check_test.sh`](../../test/ima_capture_check_test.sh)
builds synthetic ones at run time.

## Capturing on a board

[`scripts/ima-capture.sh`](../../scripts/ima-capture.sh) writes that directory
from a booted image over ssh, as root:

`make ima-capture IMA_TARGET_HOST=<host> IMA_CAPTURE=<dir>`

`IMA_TARGET_HOST` is required and has no default; it is refused, before any
ssh runs, when empty, starting with `-` or holding white space.
`IMA_TARGET_SSH_OPTS` adds ssh options (for example `-i <key> -p <port>`).
ssh always runs with `BatchMode=yes` and `ConnectTimeout=15`. `IMA_CAPTURE`
must be new or empty, so a capture is never mixed with an older one; it is
created when missing, and a symlink is refused. Then judge it with `make ima-capture-check`.

The fuse words of item 8 are read by a person at the boot loader prompt, not
by this script, and only with the boot loader's read-only fuse read command.
Test images boot from a microSD card or a serial download to RAM, observation
only, and no fuse word changes; comparing
the reads taken before and after the run is how item 8 confirms it:

1. Before the image under test boots, read the fuse words at the boot loader
   prompt and save them as `fuses-before.txt`, one line per word in the form
   of item 8 of [Checking a capture](#checking-a-capture).
2. Boot the image and run `make ima-capture`.
3. After the capture, reboot to the boot loader prompt, read the same words in
   the same order and save them as `fuses-after.txt`.
4. Copy both files into the capture directory (`make ima-capture` takes a new
   directory, so this comes after it), then run `make ima-capture-check`.

This document names no fuse bank or word: the same words are read both times
and are chosen by the operator. No step writes a fuse.

Each read is one ssh call running POSIX `sh -s` fed on standard input (the
production image has no bash). The board side only reads: `gzip -dc /proc/config.gz`,
`dmesg`, `systemd-analyze time`, the securityfs files
of the table, `/proc/uptime`, and PCR 10 of both banks from the TPM's sysfs PCR
files (`/sys/class/tpm/tpm0/pcr-<bank>/10`) where the kernel has them, else from
`tpm2_pcrread` (both images carry `tpm2-tools`). PCR values are stored
as one line of lowercase hex. With neither source for the sha256 bank,
`pcr10-sha256` is left out and item 5 is `UNKNOWN`. With neither source for the
sha1 bank, `pcr10-sha1` is left out with a note, which alone does not change the
exit code.

One step writes, in RAM only. It looks in `/proc/mounts` for a tmpfs that is
neither `noexec` nor read-only, makes a fresh directory on it, copies `true`
from the root there, appends one byte, runs it, records the copy's path, its
sha256 and the exit status in `edited-run`, and removes the directory. With no
such tmpfs it writes no `edited-run`, and item 7 is `UNKNOWN`. Nothing is
written to eMMC, RPMB or any persistent store, nothing is remounted, and no
service is restarted.

The lists are read after that step, so they hold the edited run: `count`, the
ASCII list, the binary list, then `count` again, up to five times until the two
counts agree. If they never agree, the script keeps the last lists and count and
exits 1: capture again. The binary list is copied byte for byte.

A remote step that fails, or prints nothing, leaves its file out; a failed read
of either list leaves out both lists and `count`. The script
names every file left out and exits 1 (except for `pcr10-sha1`, above), and
exits 2 on a usage error; `make` itself exits 2 for either. The test
[`test/ima_capture_test.sh`](../../test/ima_capture_test.sh) runs it against a
fake ssh that answers from synthetic files and keeps every remote script, and
checks that each is one of the allowed reads or the tmpfs step.
