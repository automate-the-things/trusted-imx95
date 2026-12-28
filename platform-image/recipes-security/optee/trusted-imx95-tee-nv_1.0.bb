SUMMARY = "Persistent storage and start-up of tee-supplicant for the fTPM NV"
# SPEC row ftpm, issue #378; the design is docs/ftpm/README.md. Under
# the reefs selection the fTPM's NV lives in OP-TEE's REE file system, which
# tee-supplicant keeps under /data/tee. The root file system is read-only, so
# /data is its own partition (platform-image/files/wic/trusted-imx95.wks.in, GPT name
# tee-data), mounted before tee-supplicant starts. No key is stored here.
# The NV is kept on tee-data when the root partition is rewritten; a full-image
# flash recreates tee-data empty and so erases it (owner, 2026-11-25; docs/ftpm/README.md).
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

SRC_URI = "file://tee-data-mount \
           file://tee-data-mount.service \
           file://10-nv.conf \
           file://tee-supplicant \
           file://trusted-imx95-tpm.target \
          "

inherit systemd

RDEPENDS:${PN} = "optee-client"

# The fTPM NV protection level and the measured-boot setting, one line each, come
# from optee-ftpm's deploy: the TA build states the selections it was built with
# (docs/ftpm/README.md, "NV storage" and "Measured boot"). This recipe sets no
# selector of its own. The files are statements of the build's selections; they
# observe nothing at run time. They come from a machine's deploy directory, so
# the package is the machine's.
do_install[depends] += "optee-ftpm:do_deploy"
PACKAGE_ARCH = "${MACHINE_ARCH}"

do_install() {
    # Mountpoint of /data; the root file system is read-only. The tee-data partition of
    # the disk holding / is mounted there by tee-data-mount.service (not by a global
    # by-partlabel path, which can name another medium's partition).
    install -d ${D}/data
    install -d ${D}${systemd_system_unitdir}
    install -d ${D}${sbindir}
    install -m 0755 ${UNPACKDIR}/tee-data-mount ${D}${sbindir}/tee-data-mount
    install -m 0644 ${UNPACKDIR}/tee-data-mount.service ${D}${systemd_system_unitdir}/tee-data-mount.service
    install -d ${D}${systemd_system_unitdir}/tee-supplicant@.service.d
    install -m 0644 ${UNPACKDIR}/10-nv.conf ${D}${systemd_system_unitdir}/tee-supplicant@.service.d/10-nv.conf
    install -d ${D}${sysconfdir}/default
    install -m 0644 ${UNPACKDIR}/tee-supplicant ${D}${sysconfdir}/default/tee-supplicant
    # Enable the supplicant (one instance, name unused by the unit) at boot.
    install -d ${D}${sysconfdir}/systemd/system/basic.target.wants
    ln -sf ${systemd_system_unitdir}/tee-supplicant@.service \
        ${D}${sysconfdir}/systemd/system/basic.target.wants/tee-supplicant@teepriv0.service
    # The ordering point for TPM users: waits for dev-tpmrm0.device, after the supplicant.
    install -m 0644 ${UNPACKDIR}/trusted-imx95-tpm.target ${D}${systemd_system_unitdir}/trusted-imx95-tpm.target
    install -d ${D}${sysconfdir}/systemd/system/multi-user.target.wants
    ln -sf ${systemd_system_unitdir}/trusted-imx95-tpm.target \
        ${D}${sysconfdir}/systemd/system/multi-user.target.wants/trusted-imx95-tpm.target
    # The NV protection level the image's TA was built for, read-only.
    [ -f ${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv-level ] || bbfatal "${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv-level: optee-ftpm deployed no NV protection level"
    install -d ${D}${datadir}/trusted-imx95
    install -m 0444 ${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv-level ${D}${datadir}/trusted-imx95/ftpm-nv-level
    # Whether the image's TA replays the event log of the boot, read-only.
    [ -f ${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-measured-boot ] || bbfatal "${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-measured-boot: optee-ftpm deployed no measured-boot statement"
    install -m 0444 ${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-measured-boot ${D}${datadir}/trusted-imx95/ftpm-measured-boot
}

FILES:${PN} += "${datadir}/trusted-imx95/ftpm-nv-level ${datadir}/trusted-imx95/ftpm-measured-boot"
FILES:${PN} += "/data ${sbindir}/tee-data-mount ${systemd_system_unitdir} ${sysconfdir}/systemd/system ${sysconfdir}/default"
