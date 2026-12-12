# The production root filesystem of the FRDM-IMX95-PRO image.
# Provisional default, pending the owner's answer on #14 (docs/platform-image/build.md).
# Parsed by bitbake under both NV selections
# (docs/ftpm/rpmb-parse.md) and built (reproducibly, twice) under `reefs`
# (docs/ftpm/build.md, "Reproducible build"); no build used `rpmb`.
#
# This recipe signs nothing and holds no key: AHAB signing is a separate step
# after the build (docs/boot-container/signing-pipeline.md).
#
# Not installed here, on purpose (docs/platform-image/build.md): shells, debug
# tools, test suites and a package manager. They live in
# trusted-imx95-image-debug.bb, which never holds production keys. No image
# feature that relaxes root login is set either; that policy is MISSING and
# left at OE-core's default.
#
# firmware-ele-imx is not named: the machine adds it for the i.MX95.
# xkmsd is installed from the xkmsd recipe
# (recipes-security/xkmsd, a tagged go-xkms release; docs/SPEC.md,
# `platform-image`: "It runs xkmsd from go-xkms on its Linux side"), with its
# system user, its systemd unit (installed, disabled until the image-build
# row's enclave backend exists) and its default configuration. The
# enclave access policy recipe (recipes-security/enclave-access) restricts the
# enclave node to the xkmsd group and the xkmsd unit; the network recipe
# (recipes-security/gbe-network) configures the two 1 GbE ports. Neither is
# xkmsd.

# docs/platform-image/build.md: the project image is built from
# OE-core's core-image-minimal pattern, not an fsl-image-* or imx-image-* one.
require recipes-core/images/core-image-minimal.bb

# MISSING: documentation only.
SUMMARY = "trusted-imx95 production image (provisional default, pending #14)"

# docs/platform-image/build.md: the root filesystem is mounted read-only
# (dm-verity comes later).
IMAGE_FEATURES += "read-only-rootfs"

# MISSING: the boot-device layout is open (docs/platform-image/emmc-layout.md).
# The read-only root (above) needs one persistent writable
# partition, xkms-state, for xkmsd's state: the wic image builds it.
IMAGE_FSTYPES += "wic"
# MISSING: the layout file itself, platform-image/files/wic/trusted-imx95.wks.in, is
# the smallest layout for this image.
WKS_FILE = "trusted-imx95.wks.in"

# docs/platform-image/build.md: add only the boot packagegroup (kernel, systemd
# through INIT_MANAGER); the machine adds firmware-ele-imx. docs/SPEC.md,
# `platform-image`: xkmsd runs on the Linux side.
IMAGE_INSTALL = "packagegroup-core-boot xkmsd ${CORE_IMAGE_EXTRA_INSTALL}"
# docs/hsm-device-protocol/xkmsd-node.md, R6 and R7, owner decision
# (ruling 1873, queue item 479): the enclave node only for the xkmsd unit,
# and the two 1 GbE ports on DHCP for IPv4, IPv6 off, no forwarding, no
# discovery responder.
IMAGE_INSTALL:append = " enclave-access gbe-network"
# Issue #204: systemd arms the hardware watchdog (wdog3), so a hung image
# resets itself (docs/platform-image/build.md, "Hardware watchdog").
IMAGE_INSTALL:append = " systemd-watchdog"

# SPEC row ftpm, issue #378 (provisional): the BSP's OP-TEE client with
# tee-supplicant, started at boot, and the persistent /data partition its
# REE-FS storage (the fTPM NV) lives on, mounted before it starts. The root file
# system stays read-only.
# MISSING: not in build.md; docs/ftpm/README.md records the fTPM choice.
IMAGE_INSTALL:append = " optee-client trusted-imx95-tee-nv"
# Issue #284 (part of #26): the IMA measurement policy, /etc/ima/ima-policy,
# which systemd loads at boot; measurement only (issue #284's ima.md).
# MISSING: not in build.md; ima.md records the policy and its reasons.
IMAGE_INSTALL:append = " trusted-imx95-ima-policy"
# SPEC row ftpm, issue #378, plan slice 6: the first-boot fTPM endorsement key
# (RSA 2048 at 0x81010001: the answer plan 378 recommends to owner question 3,
# unless go-xkms endorse-01 requires the ECC P-256 template; accepted (owner
# decision 1873, queue item 456: every recommendation of the board-row plans
# accepted as written)). The package RDEPENDS on tpm2-tools, which owner
# decision 1873, queue item 463, allows on this image.
# MISSING: not in build.md; docs/ftpm/README.md, "EK lifecycle", records it.
IMAGE_INSTALL:append = " trusted-imx95-ftpm-ek"
# The production image installs the decided EK only: a handle or algorithm set in a
# conf, plain or for the EK package alone (:pn-trusted-imx95-ftpm-ek), to any other
# value skips this image with the variable, its value and the required one. Unset, the
# EK recipe's defaults apply. trusted-imx95-image-debug requires this file and may set
# other values, so the check acts for this image only; it skips the image and does not
# fail the parse, which would stop the debug image's build too. A bbappend to the EK
# recipe is out of this recipe's sight.
python () {
    want = (('TRUSTED_IMX95_FTPM_EK_HANDLE', '0x81010001'), ('TRUSTED_IMX95_FTPM_EK_ALG', 'rsa2048'))
    if d.getVar('PN') != 'trusted-imx95-image':
        want = ()
    for v, value in want:
        for name in (v, v + ':pn-trusted-imx95-ftpm-ek'):
            got = d.getVar(name)
            if got is not None and got != value:
                raise bb.parse.SkipRecipe("%s is '%s'; the production image needs '%s' (owner decision 1873, queue item 456, docs/ftpm/README.md)" % (name, got, value))
}
# The wks (WKS_FILE above, platform-image/files/wic/trusted-imx95.wks.in):
# its fixed identifiers keep the wic image reproducible (#160), and its
# tee-data partition holds /data. MISSING: the partition
# layout is open; the tee-data partition is provisional (docs/ftpm/README.md,
# "Where the NV lives").
# MISSING: provisional. A rootfs archive, the file-by-file input of the reproducible-build check
# (scripts/platform-image-repro-check.sh); the machine's own IMAGE_FSTYPES are unreadable without a build.
IMAGE_FSTYPES += "tar"
# MISSING: provisional. The archive keeps extended attributes, ACLs and file capabilities (POSIX/pax SCHILY.* records), which the
# repro check compares member by member. IMAGE_CMD_TAR is the tar command image_types.bbclass uses for IMAGE_CMD:tar.
IMAGE_CMD_TAR = "tar --format=posix --xattrs --xattrs-include='*' --acls"
# imx-boot stays in WKS_FILE_DEPENDS: the wks's u-boot part writes its
# imx-boot.tagged at IMX_BOOT_SEEK (the owner accepted the EULA on 2026-11-24, #14,
# local.conf.template). Without it in the deploy directory wic fails the
# build. optee-os, whose firmware (tee.bin) carries the fTPM early TA
# (optee-os bbappend: do_compile depends on optee-ftpm:do_deploy), is named
# explicitly as well, so the image never relies on imx-boot alone to build it. MISSING: not in build.md.
do_image_complete[depends] += "optee-os:do_deploy"
# The machine's boot partition also lists the M7 demo binaries of imx-m7-demos
# (EULA again); the M7 image comes from the boot-container flow. MISSING: not in build.md.
IMAGE_BOOT_FILES:remove = "mcore-demos/imx95-19x19-frdm_m7_TCM_hello_world.bin mcore-demos/imx95-19x19-frdm_m7_TCM_power_mode_switch.bin mcore-demos/imx95-19x19-frdm_m7_TCM_rpmsg_lite_pingpong_rtos_linux_remote.bin mcore-demos/imx95-19x19-frdm_m7_TCM_rpmsg_lite_str_echo_rtos.bin"

# Finding 1 of docs/platform-image/real-build-checks.md, owner decision 1873, queue item 463:
# every setuid or setgid file the boot does not need leaves the image. Booting
# this image (systemd from packagegroup-core-boot, tee-supplicant, xkmsd) runs
# no setuid or setgid program, and it has no interactive non-root login, so none
# of the fifteen files a real build carries is needed: each one keeps its package
# and loses its setuid and setgid bits here, after every package is installed.
# The shadow package cannot leave the image: useradd.bbclass adds it to the
# runtime dependencies of every recipe that creates a user (xkmsd, optee-client,
# systemd, dbus, udev). Its eight further setuid tools, one reason each:
#   chage, expiry: show or change password ageing, for a non-root login (none);
#   chfn.shadow, chsh.shadow: change a non-root user's finger data or shell (none);
#   gpasswd: administers group passwords for non-root members (none);
#   newgidmap, newuidmap: map ids for a non-root user's namespaces (no service needs it);
#   passwd.shadow: changes a non-root user's password; root needs no setuid bit.
# The audit's allow-list (SETUID_ALLOW in scripts/platform-image-rootfs-audit.py)
# stays empty; the reasons, file by file, are in docs/platform-image/rootfs-audit.md.
# A listed path that is missing, is not a regular file, or keeps a bit fails the
# build, so a package change cannot take a path off this list unnoticed.
# trusted-imx95-image-debug.bb requires this recipe, so the step runs there too.
TRUSTED_IMX95_SUID_CLEAR = "\
    /usr/bin/busybox.suid \
    /usr/bin/mount.util-linux \
    /usr/bin/umount.util-linux \
    /usr/bin/newgrp.shadow \
    /usr/bin/su.shadow \
    /usr/libexec/dbus-daemon-launch-helper \
    /usr/sbin/unix_chkpwd \
    /usr/bin/chage \
    /usr/bin/chfn.shadow \
    /usr/bin/chsh.shadow \
    /usr/bin/expiry \
    /usr/bin/gpasswd \
    /usr/bin/newgidmap \
    /usr/bin/newuidmap \
    /usr/bin/passwd.shadow \
"
trusted_imx95_clear_suid() {
	for p in ${TRUSTED_IMX95_SUID_CLEAR}; do
		f="${IMAGE_ROOTFS}$p"
		if [ -L "$f" ] || [ ! -f "$f" ]; then
			bbfatal "trusted_imx95_clear_suid: $p is not a regular file in the rootfs"
		fi
		chmod ug-s "$f"
		if [ -u "$f" ] || [ -g "$f" ]; then
			bbfatal "trusted_imx95_clear_suid: $p still has its setuid or setgid bit"
		fi
	done
}
# docs/platform-image/rootfs-audit.md, "The setuid and setgid allow-list": the step above.
ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_clear_suid"

# After the step above, no file in the rootfs may keep a setuid or setgid bit:
# any file other than a directory that has either bit fails the build, and the
# message lists each one by its path in the image, one path per line, so a
# path with a space stays one name. The allow-list is empty, so
# no file is exempt; a setgid directory does not fail it.
# trusted-imx95-image-debug.bb requires this recipe, so the step runs there too.
trusted_imx95_no_suid() {
	hits=$(find "${IMAGE_ROOTFS}" -xdev ! -type d \( -perm -4000 -o -perm -2000 \) -print) || bbfatal "trusted_imx95_no_suid: find failed in the rootfs"
	if [ -n "$hits" ]; then
		list=
		while IFS= read -r f; do
			list="$list
 ${f#${IMAGE_ROOTFS}}"
		done <<EOF
$hits
EOF
		bbfatal "trusted_imx95_no_suid: setuid or setgid files in the rootfs:$list"
	fi
}
# docs/platform-image/rootfs-audit.md, "The setuid and setgid allow-list": the step above.
ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_no_suid"
