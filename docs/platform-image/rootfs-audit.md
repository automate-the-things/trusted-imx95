# Auditing the built root file system (offline)

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

The image recipes say what goes into the root file system, and the existing
tests check the recipe text; `make platform-image-verify` checks hashes, pins,
manifests and SBOMs. None of them reads what came out. A setuid binary, an
empty root password, a debug tool or a private key left in the rootfs of a
key-custody device would pass all of them.
`scripts/platform-image-rootfs-audit.py` reads the rootfs archive the build
already writes (`IMAGE_FSTYPES += "tar"` in
`platform-image/recipes-core/images/trusted-imx95-image.bb`) and reports what
is in it. It changes no recipe and decides no policy: where a check needs a
policy, it follows the rule this page states or the recipe's own setting, and
says so.

**Result on real builds.** On the rootfs archives of real builds of the
production and the debug image, the audit FAILs on setuid files only: the same
seven mode-4755 files in each
([real-build-checks.md](real-build-checks.md#checks-on-each-build), finding 1).
Those builds predate the recipe step that clears the bits
([the allow-list](#the-setuid-and-setgid-allow-list)). No audit of an image
built with that step is recorded.
Its fixture tests are `test/platform_image_rootfs_audit_test.sh`.

## Running it

```sh
python3 scripts/platform-image-rootfs-audit.py \
    --tar tmp/deploy/images/<machine>/<target>-<machine>.rootfs.tar \
    [--profile production|debug] [--repo .]
```

The archive is the one in the build's deploy directory
(`tmp/deploy/images/<machine>`), named `<target>-<machine>.rootfs*.tar*`, the
pattern `scripts/platform-image-repro-check.sh` picks; `<target>` is
`trusted-imx95-image` or `trusted-imx95-image-debug`. It reads `.tar`,
`.tar.gz`, `.tar.xz` and `.tar.bz2` with Python's `tarfile`, and `.tar.zst`
through `zstd -dc` when `zstd` is on `PATH` (exit 2 naming it when it is not).

`make platform-image-audit OUT=<output directory>` runs this audit on every
target of a published output directory, with the target's profile and with
`--repo`. It runs the output verification, the disk layout check and the
[SBOM check](sbom-check.md) too.

It never extracts anything to disk. It streams the archive once, keeping each
member's type, mode, owner and link target, the first 8 KiB of every regular
file, and the whole of the few small files a check reads (`/etc/passwd`,
`/etc/shadow`, `/etc/group`, `/etc/ssh/*`, every systemd unit file, every
`.preset` file and every `.conf` file, which covers the units' drop-ins and
files `sshd` includes). A file over 1 MiB is not kept whole.

`--profile production` (the default) is for `trusted-imx95-image`; `--profile
debug` is for `trusted-imx95-image-debug`, where debug tools and a root
password are reported as INFO and the development xkmsd profile is required
(check h). `--repo DIR` compares the image's `xkmsd.service` with the copy in
that checkout and reads `SYSTEMD_AUTO_ENABLE` from its recipe. Without it, the
unit text is not compared (INFO) and the recipe is read from the checkout that
holds the script.

Output is one line per finding, `PASS|FAIL|INFO <check>: <detail>`, a PASS line
for each check with no failure, and `SUMMARY rootfs-audit: PASS|FAIL`. Exit 0
when no check fails, 1 when one does, 2 on a usage error or an archive that
cannot be read (missing, not a tar, no member, `zstd` missing or failing,
`--repo` without the unit file). Paths are printed with control and non-ASCII
characters escaped; file contents are never printed.

## The checks

| Check | FAIL when | Source |
|---|---|---|
| a. `setuid` | a regular file (or hard link) has the setuid or setgid bit and is not in the allow-list; each one is listed | [the allow-list](#the-setuid-and-setgid-allow-list); xkmsd.service (`NoNewPrivileges`, `RestrictSUIDSGID`) |
| b. `accounts` | `/etc/passwd` is missing or malformed; `/etc/passwd`, `/etc/shadow` or `/etc/group` is in the archive but was not read (larger than 1 MiB, not a regular file, or reached through a link to a name the audit does not keep), so the accounts and password fields it holds are unknown and never read as locked; an account has an empty password field (in `passwd`, or in `shadow` behind an `x`); root has a usable password in the production profile (INFO in debug); an account other than root has uid 0; a `passwd` or `group` line whose uid or gid is not a decimal number. Ids are read as numbers, as glibc reads them, so `00` is uid 0. A password field is reported only by its class (empty, locked or usable), never with its value or anything derived from it. Login shells other than `nologin`, `false` and `sync` are INFO | trusted-imx95-image.bb (no image feature relaxes root login), trusted-imx95-image-debug.bb (sets none of `allow-empty-password`, `allow-root-login` and `empty-root-password`, the separate image features that once were part of `debug-tweaks`: OpenEmbedded-Core at `layer_openembedded_core_commit` of `platform-image/manifest.lock`, `meta/classes-recipe/core-image.bbclass` lines 49 to 53) |
| c. `debug-tools` | in the production profile, a file in `bin`, `sbin`, `usr/bin`, `usr/sbin` or `usr/local/{bin,sbin}` named `gdb`, `gdbserver`, `strace`, `ltrace`, `tcpdump`, `tpm2` or `tpm2_*` (tpm2-tools), `opkg`, `opkg-cl`, `rpm`, `dpkg`, `apt`, `apt-get`, `dnf`, `yum`, `apk`, a compiler (`cc`, `c++`, `tcc`, `gcc`, `g++`, `clang`, `clang++` with a target prefix or version suffix), or `imx-test*`; or a directory named `imx-test` anywhere, or `/unit_tests`. INFO in the debug profile. Shells present are INFO | rule: the production image carries no debugger, tracer, board test program, compiler or package manager; trusted-imx95-image-debug.bb (`IMAGE_INSTALL:append`, `tools-debug package-management`) |
| d. `private-keys` | a text file (no NUL byte in its first 8 KiB) has a PEM private-key header, or an OpenSSH one, at the start of a line in its first 8 KiB; the path is printed, never the contents | docs/SPEC.md secure-key-handling row: keys live in the enclave |
| e. `world-writable` | a regular file is world-writable, or a directory is world-writable without the sticky bit | trusted-imx95-image.bb (read-only root); a writable file or directory lets any process replace what another runs |
| f. `ownership` | a member's uid has no `/etc/passwd` entry or its gid no `/etc/group` entry, or either file is missing | the accounts the image defines (base-passwd, the `useradd` lines in xkmsd_git.bb) |
| g. `sshd` | in the production profile, an OpenSSH `sshd` is present at all. In either profile, an OpenSSH `sshd` is present and the effective global configuration of `/etc/ssh/sshd_config`, or of `/etc/ssh/sshd_config_readonly` when the archive holds it (the file `sshd` reads on a read-only root), leaves `PasswordAuthentication`, or `KbdInteractiveAuthentication` with `UsePAM`, at anything but `no`, or has `PermitRootLogin yes` with either; a value `sshd` does not support, a line or file `sshd` would refuse, an included file that was not read, or a `Match` block that sets a password option to anything but `no`; in the debug profile its presence and settings are INFO | trusted-imx95-image.bb installs no ssh server; trusted-imx95-image-debug.bb installs a key-only one (build.md, "Reaching the debug image") |
| h. `units` | the image does not match `SYSTEMD_AUTO_ENABLE` in `xkmsd_git.bb`: with `"disable"`, `xkmsd.service` is enabled (a link under `*.wants/`, `*.requires/` or `*.upholds/` in any unit directory, `/etc`, `/run` and `/usr/lib` included, either directory followed when it is a link, whose name, or a name it links through, is one of the unit's names, an alias among them; a link to `/dev/null` enables nothing), or may be started or enabled otherwise: another unit file or drop-in names it in `[Unit]` `Wants=`, `Requires=`, `BindsTo=`, `Upholds=`, `OnFailure=` or `OnSuccess=`, `[Socket]` `Service=`, `[Path]` or `[Timer]` `Unit=`, or `[Install]` `Also=` (systemd.unit(5) name specifiers `%n`, `%N`, `%p`, `%P`, `%i`, `%I`, `%j`, `%J`, `%f` and `%%` expanded in the unit that holds the line: a unit file under the name it is listed as and the name of the file it links to, a drop-in under the unit of its directory; a word with any other specifier, or a name specifier whose unit is not known (a template's instance, a type-wide or dash-prefix drop-in), fails closed as unknown when some expansion could make it one of the unit's names), a `.socket`, `.path` or `.timer` unit has its name, a unit file that was not read, or systemd's first-boot preset (`*.preset` in `/etc`, `/run`, `/usr/local/lib` and `/usr/lib` `systemd/system-preset/`, the first matching line deciding) enables it, no rule matching included; with `"enable"`, it is not; `xkmsd.service` is masked; no `xkmsd.service` unit file; with `--repo`, the effective unit (the first one found in systemd's unit search path, `/etc/systemd/system` before `/run/systemd/system` before `/usr/local/lib/systemd/system` before `/usr/lib/systemd/system`) differs from `platform-image/recipes-security/xkmsd/files/xkmsd.service`. Drop-ins are collected as systemd collects them, from `xkmsd.service.d/` (and the `.d/` of every name the unit has: an alias link to it in a unit directory, the name its unit file links to, and their dash prefixes) in every unit directory, then the shared `service.d/` in every unit directory; a same-named file in an earlier directory hides a later one, so a name-specific drop-in hides a shared one of its name wherever each lies, and a `/dev/null` link or an empty file masks it; between two names of the unit systemd's order is not fixed, so same-named drop-ins under each are all checked; a drop-in that sets anything but `[Unit]` `Description=` or `Documentation=`, or `[Service]` `TimeoutSec=`, `TimeoutStartSec=`, `TimeoutStopSec=`, `TimeoutAbortSec=`, `TimeoutStopFailureMode=` or `RestartSec=` fails, and so does one systemd could not parse; the allowed ones are INFO. The recipe is read from `--repo`, or from the checkout holding the script; a missing recipe or a value other than `enable`/`disable` exits 2. Every enabled unit is INFO. With `--profile debug` the image carries the development xkmsd profile (`trusted-imx95-xkmsd-dev_1.0.bb`, package `trusted-imx95-xkmsd-dev`): the unit must be enabled whatever `SYSTEMD_AUTO_ENABLE` says, `/etc/xkms/xkmsd-dev.yaml` must be a regular file, `/usr/libexec/xkmsd-dev-provision` must be a regular file owned by root with mode 0755, and the drop-in at `/usr/lib/systemd/system/xkmsd.service.d/50-xkmsd-dev.conf`, the one path the recipe installs it at, must set exactly `[Service]` `ExecStart=` (empty) then `ExecStart=/usr/bin/xkmsd --config /etc/xkms/xkmsd-dev.yaml` then `ExecStartPre=/usr/libexec/xkmsd-dev-provision /usr/bin/xkmsd /etc/xkms/xkmsd-dev.yaml /var/lib/xkms` (INFO); a missing one of the four fails, and any other drop-in setting fails as in production, a `50-xkmsd-dev.conf` of the same content anywhere else (the shared `service.d/`, `/etc/systemd/system/xkmsd.service.d/`, an alias's `.d/`) included. With `--profile production`, anything at `/etc/xkms/xkmsd-dev.yaml` or `/usr/libexec/xkmsd-dev-provision` fails whatever its type, a link that dangles or loops (or a dangling `/etc/xkms` link) included, named with the reason the path does not resolve; only a path that is not in the image passes; and that drop-in fails as any other | docs/SPEC.md `platform-image` (the board runs xkmsd); xkmsd_git.bb (`SYSTEMD_AUTO_ENABLE`); trusted-imx95-xkmsd-dev_1.0.bb (the debug image's development profile, docs/platform-image/xkmsd.md); xkmsd.service (the sandbox the unit carries) |
| i. `xkmsd-perms` | `/usr/bin/xkmsd` or `/etc/xkms` is missing, or it, anything under `/etc/xkms`, the development provisioning step when present, the archive root, a directory on the way to any of them, or a symbolic link they are reached through or its target (followed inside the archive, relative and absolute, chains included; a directory a link points to is checked with everything under it) is owned by a uid other than 0, group-writable or world-writable; a link whose target is not in the archive, a link loop (more than 40 links) or an archive without a root entry fails | xkmsd_git.bb `do_install` (0755 binary, `/etc/xkms` 0750 root:xkmsd, `xkmsd.yaml` 0640) |

The sshd configuration is read as `sshd` reads it (OpenSSH `servconf.c`
and `argv_split()` in `misc.c`): keywords are case-insensitive and end at a
space, a tab or one `=`; arguments are split on spaces and tabs with `''` and
`""` quotes removed and backslash escapes applied, and a word starting with
`#` ends the line; the first value of an option wins; `Include` is expanded
where it stands, quoted or not (relative paths under `/etc/ssh`), as glob(3)
expands it: one directory per component, links followed, a wildcard never
matching a `/` or a leading dot, matches in sorted order, nesting at most
16 deep. A file is read again at every `Include` that names it, in the
context of that `Include`: one inside a `Match` block belongs to the block,
and a `Match` ends with the file it stands in. A file that includes itself,
an `Include` path starting with `~`, and more than 4096 inclusions in all
fail. Only files under `/etc/ssh`, and `.conf` files elsewhere, of at most
1 MiB are read: any other included file, or a larger one, fails. An option not set takes OpenSSH's default
(`PasswordAuthentication yes`, `PermitRootLogin prohibit-password`,
`KbdInteractiveAuthentication yes`, `UsePAM no`). Only an explicit `no`
(any case) turns a password option off. Lines after a `Match` belong to its
block, which is not evaluated (INFO): they set no global value, and a
password option in one must be `no`.

## The setuid and setgid allow-list

Empty. Booting the production image (systemd from `packagegroup-core-boot`,
xkmsd, tee-supplicant) needs no setuid or setgid program, and xkmsd's unit
sets `NoNewPrivileges=yes` and `RestrictSUIDSGID=yes`, so no such program could
raise xkmsd's privileges. The image has no interactive login for any user but
root, and root needs no setuid bit.

The rule: a setuid or setgid file the boot does not need leaves the image, or
loses the bit when its package must stay. The rest is allowed one by one in
`SETUID_ALLOW`, each with its reason. The table below lists fifteen such files: seven that the
audit found on real builds
([real-build-checks.md](real-build-checks.md#findings), finding 1) and eight
setuid tools of the `shadow` package. `shadow` cannot leave the image:
`useradd.bbclass` makes it a runtime dependency of every recipe that creates a
user (xkmsd, optee-client, systemd, D-Bus, udev). The boot needs none of the
fifteen files, so `trusted-imx95-image.bb` clears the setuid and setgid bits of
each in a rootfs post-process step, `trusted_imx95_clear_suid`, run
after every package is installed. The packages stay: other files of theirs are
in use (BusyBox, `mount`, D-Bus), and only the privilege goes. The step fails
the build when a listed path is missing, is not a regular file, or keeps a
bit, so a package change cannot take a path off the list unnoticed.
`trusted-imx95-image-debug.bb` requires `trusted-imx95-image.bb`, so the same
step runs on the debug image, which carries the same files. A second
post-process step after it, `trusted_imx95_no_suid`, fails the build of either
image on any file other than a directory in the rootfs that still has the
setuid or setgid bit, and names each such file.

| Path | Handling | Reason |
|---|---|---|
| `/usr/bin/busybox.suid` | bits cleared | holds BusyBox's setuid applets (`su`, `passwd` and the like), which serve a non-root user; the image has none that logs in, and the boot runs no applet of it |
| `/usr/bin/mount.util-linux` | bits cleared | the setuid bit lets a non-root user mount an fstab entry marked `user`; systemd mounts every file system of the boot as root |
| `/usr/bin/umount.util-linux` | bits cleared | the same, for unmounting; systemd unmounts as root |
| `/usr/bin/newgrp.shadow` | bits cleared | changes a login session's group; no service of the boot calls it, and there is no non-root login |
| `/usr/bin/su.shadow` | bits cleared | switches user from a non-root login; no service of the boot calls it, and there is no non-root login |
| `/usr/libexec/dbus-daemon-launch-helper` (group `messagebus`, 999 on the audited builds; the D-Bus recipe sets no number, and the build assigns a free one of the system range, which ends at 999: `SYS_GID_MAX` in `etc/login.defs` of shadow 4.19.4) | bits cleared | lets the system bus start, as root, a bus-activated service whose activation file names no systemd unit (`SystemdService=`); the boot starts its services (tee-supplicant, xkmsd) through systemd, not through the bus. A service activated through the helper fails to start instead, which a boot log of this image would show |
| `/usr/sbin/unix_chkpwd` | bits cleared | lets a non-root program check its user's password against `/etc/shadow` through PAM; root reads `/etc/shadow` itself, and no non-root program of the boot checks a password |
| `/usr/bin/chage` | bits cleared | shows or changes a user's password ageing from a non-root login; no service of the boot calls it, and there is no non-root login |
| `/usr/bin/chfn.shadow` | bits cleared | changes a non-root user's finger data; no service of the boot calls it, and there is no non-root login |
| `/usr/bin/chsh.shadow` | bits cleared | changes a non-root user's login shell; no service of the boot calls it, and there is no non-root login |
| `/usr/bin/expiry` | bits cleared | checks and enforces password expiry for a non-root login; no service of the boot calls it, and there is no non-root login |
| `/usr/bin/gpasswd` | bits cleared | lets a non-root group administrator manage a group; no service of the boot calls it, and there is no non-root login |
| `/usr/bin/newgidmap` | bits cleared | writes the group id map of a non-root user's namespace; no service of the boot creates one |
| `/usr/bin/newuidmap` | bits cleared | writes the user id map of a non-root user's namespace; no service of the boot creates one |
| `/usr/bin/passwd.shadow` | bits cleared | lets a non-root user change their own password; root needs no setuid bit, and there is no non-root login |

A setuid or setgid file a later build adds FAILs check a until it is removed or
given an entry with its reason. The recipe step is tested in
`test/platform_image_test.sh`, and the seven files of finding 1 as the step leaves them, and
each with its bit, in `test/platform_image_rootfs_audit_test.sh`.

## xkmsd installed but not enabled in the production image

`xkmsd_git.bb` sets `SYSTEMD_AUTO_ENABLE:${PN} = "disable"`: the daemon
refuses the production configuration until go-xkms has an enclave backend
([xkmsd.md](xkmsd.md)), so the unit is installed disabled. Check h
follows the recipe rather than a fixed rule: with `"disable"` it passes when
`xkmsd.service` is installed and not enabled, and fails if something enables it
anyway; with `"enable"` it fails when the unit is not enabled.

The debug image enables the unit through its
[development profile](xkmsd.md#the-development-profile), which `--profile debug`
requires.

## Open: tpm2-tools in the production image

Check c fails a production image that carries `tpm2` or a `tpm2_*` program.
`trusted-imx95-image.bb` installs `trusted-imx95-ftpm-ek`, which depends on
tpm2-tools. A production image built from this tree is therefore expected to
FAIL check c. Whether the audit accepts these programs or the image drops them
is open.

## What it does not check

- File capabilities (the `security.capability` extended attribute, which the
  archive keeps in its pax records) are not read; a capability grants
  privilege as a setuid bit does.
- Device nodes and FIFOs are not checked for world-writability.
- `dropbear`, if present, is reported but its options (on its command line)
  are not read.
- `imx-test` is matched by name only: its install directory `/unit_tests`, a
  directory named `imx-test`, and programs whose name starts with `imx-test`.
  The recipe that installs to `/unit_tests` is
  `recipes-bsp/imx-test/imx-test_git.bb` of meta-freescale (lines 78 to 90, at
  `layer_meta_freescale_commit` of `platform-image/manifest.lock`); meta-imx
  only appends to it. The same programs in another directory are not found.
- A PEM key that starts after the first 8 KiB of a file, or inside a binary
  file, is not found.
- It audits one archive; it does not check that the archive matches the wic
  image (the reproducible-build check compares archives between builds).
