# The production root filesystem of the FRDM-IMX95-PRO image.
# Provisional default, pending the owner's answer on #14 (hardening-survey
# question 7 (b)). Parsed by bitbake under both NV selections
# (docs/ftpm/rpmb-parse.md) and built (reproducibly, twice) under `reefs`
# (docs/ftpm/build.md, "Reproducible build"); no build used `rpmb`.
#
# This recipe signs nothing and holds no key: AHAB signing is a separate step
# after the build (docs/boot-container/signing-pipeline.md).
#
# Not installed here, on purpose (hardening-survey section 7): shells, debug
# tools, test suites and a package manager. They live in
# trusted-imx95-image-debug.bb, which never holds production keys. No image
# feature that relaxes root login is set either; that is a policy the survey
# does not cover, so it is MISSING and left at OE-core's default.
#
# firmware-ele-imx is not named: the machine adds it for the i.MX95
# (hardening-survey section 7). xkmsd is installed from the xkmsd recipe
# (recipes-security/xkmsd, a tagged go-xkms release; docs/SPEC.md,
# `platform-image`: "It runs xkmsd from go-xkms on its Linux side"), with its
# system user, its systemd unit (installed, disabled until the image-build
# row's enclave backend exists) and its default configuration. The
# enclave access policy recipe (a proposal, not installed here)
# would only restrict the enclave node to the xkmsd group; it is not xkmsd.

# hardening-survey section 7 and question 7 (b): the project image is built from
# OE-core's core-image-minimal pattern, not an fsl-image-* or imx-image-* one.
require recipes-core/images/core-image-minimal.bb

# MISSING: no survey names a summary string; documentation only.
SUMMARY = "trusted-imx95 production image (provisional default, pending #14)"

# hardening-survey section 7: the root filesystem is mounted read-only
# (verified-boot-survey section 3.6 and question 5 (a): dm-verity comes later).
IMAGE_FEATURES += "read-only-rootfs"

# MISSING: no survey names the disk layout (boot-device layout is open). The
# read-only root (survey section above) needs one persistent writable
# partition, xkms-state, for xkmsd's state: the wic image builds it.
IMAGE_FSTYPES += "wic"
# MISSING: the layout file itself, platform-image/files/wic/trusted-imx95.wks.in, is
# this row's smallest layout, not a survey's.
WKS_FILE = "trusted-imx95.wks.in"

# hardening-survey section 7: add only the boot packagegroup (kernel, systemd
# through INIT_MANAGER); the machine adds firmware-ele-imx. docs/SPEC.md,
# `platform-image`: xkmsd runs on the Linux side.
# R6 (xkmsd-node.md section 3) is proposed, pending owner approval: the access
# policy recipe stays out of the image until the owner decides.
IMAGE_INSTALL = "packagegroup-core-boot xkmsd ${CORE_IMAGE_EXTRA_INSTALL}"

# SPEC row ftpm, issue #378 (provisional): the BSP's OP-TEE client with
# tee-supplicant, started at boot, and the persistent /data partition its
# REE-FS storage (the fTPM NV) lives on, mounted before it starts. The root file
# system stays read-only.
# MISSING: no survey covers OP-TEE; docs/ftpm/README.md records the fTPM choice.
IMAGE_INSTALL:append = " optee-client trusted-imx95-tee-nv"
# Issue #284 (part of #26): the IMA measurement policy, /etc/ima/ima-policy,
# which systemd loads at boot; measurement only (issue #284's ima.md).
# MISSING: no survey covers IMA; ima.md records the policy and its reasons.
IMAGE_INSTALL:append = " trusted-imx95-ima-policy"
# The wks (WKS_FILE above, platform-image/files/wic/trusted-imx95.wks.in):
# its fixed identifiers keep the wic image reproducible (#160), and its
# tee-data partition holds /data. MISSING: no survey names the partition
# layout; the tee-data partition is provisional (docs/ftpm/README.md,
# "Where the NV lives").
# MISSING: provisional. A rootfs archive, the file-by-file input of the reproducible-build check
# (scripts/platform-image-repro-check.sh); the machine's own IMAGE_FSTYPES are unreadable without a build.
IMAGE_FSTYPES += "tar"
# MISSING: provisional; no survey covers the archive format. The archive keeps extended attributes, ACLs and file capabilities (POSIX/pax SCHILY.* records), which the
# repro check compares member by member. IMAGE_CMD_TAR is the tar command image_types.bbclass uses for IMAGE_CMD:tar.
IMAGE_CMD_TAR = "tar --format=posix --xattrs --xattrs-include='*' --acls"
# imx-boot stays in WKS_FILE_DEPENDS: the wks's u-boot part writes its
# imx-boot.tagged at IMX_BOOT_SEEK (the owner accepted the EULA on 2026-11-24,
# #14, local.conf.template). Without it in the deploy directory wic fails the
# build. optee-os, whose firmware (tee.bin) carries the fTPM early TA
# (optee-os bbappend: do_compile depends on optee-ftpm:do_deploy), is named
# explicitly as well, so the image never relies on imx-boot alone to build it. MISSING: no survey covers it.
do_image_complete[depends] += "optee-os:do_deploy"
# The machine's boot partition also lists the M7 demo binaries of imx-m7-demos
# (EULA again); the M7 image comes from the boot-container flow. MISSING: no survey covers it.
IMAGE_BOOT_FILES:remove = "mcore-demos/imx95-19x19-frdm_m7_TCM_hello_world.bin mcore-demos/imx95-19x19-frdm_m7_TCM_power_mode_switch.bin mcore-demos/imx95-19x19-frdm_m7_TCM_rpmsg_lite_pingpong_rtos_linux_remote.bin mcore-demos/imx95-19x19-frdm_m7_TCM_rpmsg_lite_str_echo_rtos.bin"
