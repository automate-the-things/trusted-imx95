# Platform image: operator guide

> **Status: NORMATIVE** · Scope: trusted-imx95 `platform-image` · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This guide takes you from a fresh checkout to an image on a microSD card and a checked boot log. The board is the
NXP FRDM-IMX95-PRO. Every target, option and exit code is in [cli.md](cli.md).

No boot of an image built from `main` is recorded. **The first boot is held back**: steps 1 to 5 can be done now, and
[step 6](#6-boot-the-board) says what it waits for.

## Before you start

You need:

- an x86_64 Linux host with `apt-get`, `dpkg`, `curl` and network access. Build as a normal user, not as root;
- an apt release that has the package `libmagic1t64`. The host-tools step fails without it;
- about 75 GB of free disk for the build tree, and about two hours at 16 threads for a first build;
- a microSD card you can erase, and a card reader;
- a serial connection to the board, and a terminal program that writes a log file.

The build configuration accepts NXP's EULA for you: `platform-image/conf/local.conf.template` sets
`ACCEPT_FSL_EULA = "1"`. Read the EULA before you build.

Choose the image:

| | Production | Debug |
|---|---|---|
| Name | `trusted-imx95-image` | `trusted-imx95-image-debug` |
| Built by | `make platform-image` | `make platform-image PI_DEBUG=1`, which builds both |
| Remote login | None: no ssh server | ssh as root, by key only |
| xkmsd | Installed, not started | Started at boot with development keys |
| Evidence of a boot | The serial log | The serial log and ssh |
| Production keys | See [xkmsd.md](xkmsd.md#key-custody) | Never |

## First run

Run every command from the top of the checkout, in one `bash` session.

### 1. Install the host tools

```sh
make platform-image-hosttools
```

It installs tools into a cache directory and needs no root. The last line is
`platform-image-hosttools: OK; source <dir>/env.sh`. Source the file it names:

```sh
source "${XDG_CACHE_HOME:-$HOME/.cache}/trusted-imx95/hosttools/env.sh"
```

Source it again in every new shell. It also sets the build directory, so a shell without it builds in another place.

### 2. Check the host

```sh
make platform-image ARGS=--check
```

This builds nothing. It names every missing tool. Install those and run it again.

### 3. Build

```sh
make platform-image
```

The last line is `platform-image-build: OK, <n> artefacts in <out>`. The output is in `.platform-image/out`. A
build deletes that directory when it publishes, so copy an output you want to keep.

To build the debug image too, follow [Build the debug image](#build-the-debug-image) instead of this step.

### 4. Verify the output

```sh
make platform-image-verify OUT=.platform-image/out
```

**Expect one failure on a production image:**

```text
platform-image-verify: FAIL: <file>.manifest: debug package tpm2-tools is in the production manifest
```

The production image uses `tpm2-tools` for the firmware TPM's endorsement key. The check still counts it as a
debug package, so the script exits 1 and `make` 2. Continue only when this is the only `FAIL` line. **Any other `FAIL` line is a
real failure: stop, and do not write the image.** Without a failure, the last line is
`platform-image-verify: OK, <n> artefacts, pins match <lock>`.

You can also run every offline check at once:

```sh
make platform-image-audit OUT=.platform-image/out
```

It fails for the same reason, in two places: in the verify step, and in the root file system audit of the production
image as `debug-tools` lines for `tpm2` and `tpm2_*`. Other `FAIL` lines are real.

### 5. Write the card

> **This step erases the whole card.** Everything on it is lost, including the data partitions of an earlier image.

Insert the card and find its device. Check the size and model. Do not guess.

```sh
lsblk -o NAME,SIZE,RM,RO,TYPE,TRAN,MODEL,MOUNTPOINTS
```

Name the whole disk (`/dev/sdX` or `/dev/mmcblkN`), not a partition. Unmount its partitions first. The command never
calls `sudo`, so your user needs write access to the device. For example, until the card is removed:

```sh
sudo chown "$USER" /dev/<disk>
```

Then write the production image. **This erases `/dev/<disk>`:**

```sh
make platform-image-write-sd OUT=.platform-image/out PI_SD_DEVICE=/dev/<disk>
```

The command checks the image against `SHA256SUMS`, writes it and reads it back. It refuses an eMMC, a mounted disk
and any other disk that is neither removable nor an SD card. The last line must be `SUMMARY platform-image-write-sd: PASS`. After a `FAIL`
during the write, do not boot the card.

This command does not repeat the checks of step 4. It checks only the hashes.

### 6. Boot the board

> **Do not start this step yet.** The card holds an unsigned `imx-boot`. The step waits until the boot-container
> documentation states that starting it on a board in its open life cycle changes no fuse word (open). The fuse words
> are also read before the first boot command and after the last one, read-only, and compared. The reads do not replace
> the statement. See [board-boot.md](board-boot.md#the-microsd-card-and-board-step-b3) and the
> [firmware TPM page](../ftpm/README.md#board-run).

1. Switch the board off and insert the card.
2. Set the boot switch SW4 to microSD (UM12527 Rev. 1.0, §2.3, Table 7). Note the old setting, so you can go back.
3. Connect the serial console. The debug UARTs are on J22, and which port is which is not fixed (UM12527 Rev. 1.0,
   §2.19). Open each port until you see Linux output. The board's stock Linux uses 115200 baud; that this image uses
   the same is **unconfirmed**.
4. Start the log before you switch the board on, for example:

   ```sh
   picocom -b 115200 --logfile boot.log /dev/<serial port>
   ```

5. Switch the board on. Wait until systemd reports the multi-user target, then close the terminal program.

The card holds an unsigned boot container. Signing is a separate step, described in
[signing-pipeline.md](../boot-container/signing-pipeline.md).

### 7. Check the boot

```sh
make platform-image-bootlog-check LOG=boot.log OUT=.platform-image/out
```

`OUT` must be the output you wrote to the card. The check prints one `STAGE` line for each boot stage it finds. The
last line must be `SUMMARY platform-image-bootlog-check: PASS (route media)`. A failed service fails the check. The
stages are described in [board-boot.md](board-boot.md#the-console-log-check).

To return to the earlier system, switch the board off, put SW4 back and switch it on.

## Common tasks

### Build the debug image

The debug image needs your ssh **public** key. The build stops if the key is not set.

Make a key pair outside the repository:

```sh
mkdir -p "$HOME/imx95-debug"
ssh-keygen -t ed25519 -f "$HOME/imx95-debug/debug-key"
```

Name the `.pub` file by its absolute path. Never name the private key. Run this after you source `env.sh`:

```sh
TRUSTED_IMX95_DEBUG_SSH_PUBKEY="$HOME/imx95-debug/debug-key.pub" \
BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} TRUSTED_IMX95_DEBUG_SSH_PUBKEY" \
	make platform-image PI_DEBUG=1
```

Both variables are needed: the second lets the build read the first. Do not put the key path in the build's
`local.conf`. The build refuses a `local.conf` that differs from the template.

Find the debug image's name and write it. **This erases `/dev/<disk>`:**

```sh
ls .platform-image/out/trusted-imx95-image-debug*.wic
make platform-image-write-sd OUT=.platform-image/out PI_SD_DEVICE=/dev/<disk> PI_SD_IMAGE=<name>.wic
```

Without `PI_SD_IMAGE` the command writes the production image.

### Log in to a debug image

Both 1 GbE ports use DHCP on IPv4. IPv6 is off, and the board does not announce its name, so take its address from
your DHCP server.

```sh
ssh -i "$HOME/imx95-debug/debug-key" root@<board>
```

The board makes new ssh host keys at each boot. After a reboot, ssh warns that the key changed. Remove the old one
with `ssh-keygen -R <board>`. Check a new key's fingerprint on the serial console before you accept it. That the console
shows it is **unconfirmed**, and the image sets no root password for a console login. If you cannot check the key, use
the board only on a network you trust.

### Check a running debug image

```sh
PI_TARGET_HOST=root@<board> PI_TARGET_SSH_OPTS="-i $HOME/imx95-debug/debug-key" make platform-image-target-check
```

Log in once by hand first: the check cannot answer the host-key question. It tests that the root file system is
read-only and that only the two data partitions are writable.

**Expect the xkmsd check to fail.** The command wants xkmsd disabled and stopped, as in the production image. The
debug image starts it. The production image has no ssh server, so the command cannot reach it. The results of the
other checks are still valid.

### Rebuild after a change

Run step 3 again. The build directory and its cache are reused.

If a file under `platform-image/` has changes you did not commit, or is untracked or ignored by git, the output is marked as a dirty build, and verify refuses it. Accept
it only for your own tests:

```sh
make platform-image-verify OUT=.platform-image/out ALLOW_DIRTY=1
```

### Prove that the build is reproducible

```sh
make platform-image ARGS=--repro
```

It builds twice in separate directories and publishes only when both outputs match. Plan for twice the time and
disk space. The current result is in [build.md](build.md#reproducibility-status).

### Write a new image to a card in use

`make platform-image-write-sd` always writes the whole image. **It erases both data partitions:**

| Mount | Size | Holds |
|---|---|---|
| `/var/lib/xkms` | 256 MiB | xkmsd's state, with its CA and keys |
| `/data` | 64 MiB | The secure world's storage, with the firmware TPM's state |

Save what you need first. No command in this repository replaces only the system and keeps the data.

### Start xkmsd over on a debug image

**This erases the node's development CA, its admin certificate and xkmsd's datastore.** On the board:

```sh
systemctl stop xkmsd
rm -r /var/lib/xkms/storage
systemctl start xkmsd
```

The next start makes a new PIN and runs `xkmsd init` again, which makes a new CA. The development configuration also
names two key directories outside `storage`: `keys/software` and `keys/pkcs8` under `/var/lib/xkms`. These commands do
not remove them, so do not count on them to erase every key. See [xkmsd.md](xkmsd.md#the-development-profile).

## Settings

Set these in the environment of `make platform-image`. The full list is in [cli.md](cli.md#build-variables).

| Setting | Default | Use |
|---|---|---|
| `PI_DEBUG` | unset | `1` builds the debug image too |
| `PLATFORM_IMAGE_DIR` | a directory in your cache | Where the build tree goes; outside the checkout |
| `PLATFORM_IMAGE_OUT` | `.platform-image/out` | Where the output goes; an absolute path |
| `BB_NUMBER_THREADS`, `PARALLEL_MAKE` | the CPU count, 16 at most | Lower them on a host with little memory. `PARALLEL_MAKE` takes the form `-j 8` |
| `TRUSTED_IMX95_FTPM_NV` | `reefs` | Where the firmware TPM keeps its state. Keep the default |

Do not set `TRUSTED_IMX95_FTPM_NV=rpmb` on a development board. The firmware TPM then needs an RPMB key that is not
programmed. See [the firmware TPM page](../ftpm/README.md).

## What this image does not do

- **No irreversible step.** Fuse, SRK, life-cycle and RPMB writes, and writes to an eMMC boot partition, need the
  owner's approval. None is scripted here. Do not run one by hand to make an image boot.
- **No eMMC install.** The commands write removable media only. The production boot medium is not chosen
  ([emmc-layout.md](emmc-layout.md#open-questions)).
- **No update or rollback.** A new image is a full rewrite.
- **No signing.** The build output is unsigned.
- **No verified root file system.** The root is mounted read-only, but the kernel does not verify its content.

Starting the image from RAM is not a first-run route. The bundle and its open points are in
[board-boot.md](board-boot.md#the-ram-boot-bundle-and-board-steps-b1-and-b2).

## Troubleshooting

`make` reports exit status 2 whenever a script fails. Read the script's own last lines for the reason.

| Symptom | Cause | What to do |
|---|---|---|
| The host-tools step cannot find `libmagic1t64` | The apt release does not have it | Use a newer release |
| `--check` names missing tools | `env.sh` is not sourced, or the host lacks a compiler or a base tool | Source `env.sh`, then install what is still named |
| The build says a conf file differs | The build's `local.conf` or `bblayers.conf` was edited, or the template changed | Set `PLATFORM_IMAGE_BUILD_FORCE=1` for one build. **This overwrites your edits** |
| The build refuses the output directory | It holds files and was not written by this build script, or its place is not allowed | Choose an empty directory with `PLATFORM_IMAGE_OUT` |
| The debug build stops and names `TRUSTED_IMX95_DEBUG_SSH_PUBKEY` | The variable is unset, not passed on, not an absolute path, or points into the repository, or it does not name a readable public key file | Use both variables as in [Build the debug image](#build-the-debug-image) |
| Verify fails on `tpm2-tools` | Known, see step 4 | Continue if it is the only `FAIL` |
| Verify fails on a dirty build | Files under `platform-image/` have uncommitted changes, or are untracked or ignored by git | Build from a clean checkout |
| Verify fails on a hash or an unlisted file | The output directory was changed after the build | Build again |
| `write-sd` says the disk is not removable | The device is an internal disk, or the reader reports itself as fixed | Check the device name first. Then try another card reader |
| `write-sd` says the disk is mounted or in use | The desktop mounted the card | Unmount every partition of it |
| `write-sd` finds more than one image | The output holds several production `.wic` files | Name one with `PI_SD_IMAGE` |
| No serial output | Wrong port or speed, SW4 not on microSD, or the card did not start | Try the other ports, then check SW4, then write the card again |
| The boot check fails on `kernel` | `OUT` is not the build on the card, or the board started another system | Check SW4, and use the matching output |
| The boot check fails on `root` or `cmdline` | The board did not take its root from the card | Check SW4. Keep the log |
| The boot check fails on `units` | A service failed | Read the `UNIT failed` lines. No failed service is accepted |
| ssh is refused | The production image is on the card, or the key is wrong | Write the debug image. Use the key named at build time |

When you report a fault, attach the failing command's output, `build-info.txt` and, for a boot, the serial log.
