SUMMARY = "IMA measurement policy of the trusted-imx95 image"
# Issue #284 (part of #26): the boot-time IMA policy, measurement only (no
# appraisal, no EVM). systemd's IMA setup (PACKAGECONFIG ima, set for systemd
# by systemd_%.bbappend in this layer) loads /etc/ima/ima-policy from PID 1
# at boot. The kernel side is recipes-kernel/linux/files/ima.cfg.
# The issue's ima.md records what is measured and why.
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

SRC_URI = "file://ima-policy"

do_install() {
    install -d ${D}${sysconfdir}/ima
    install -m 0644 ${UNPACKDIR}/ima-policy ${D}${sysconfdir}/ima/ima-policy
}

FILES:${PN} = "${sysconfdir}/ima/ima-policy"
