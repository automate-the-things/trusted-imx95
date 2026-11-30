SUMMARY = "IMA measurement policy of the trusted-imx95 image"
# Issue #284 (part of #26): the boot-time IMA policy, measurement only (no
# appraisal, no EVM). systemd's IMA setup (PACKAGECONFIG ima, set for systemd
# by systemd_%.bbappend in this layer) loads /etc/ima/ima-policy from PID 1
# at boot. The kernel side is recipes-kernel/linux/files/ima.cfg.
# docs/hsm-self-defence/ima.md records what is measured and why.
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COREBASE}/meta/COPYING.MIT;md5=3da9cfbcb788c80a0384361b4de20420"

SRC_URI = "file://ima-policy"

do_install() {
    install -d ${D}${sysconfdir}/ima
    install -m 0644 ${UNPACKDIR}/ima-policy ${D}${sysconfdir}/ima/ima-policy
}

FILES:${PN} = "${sysconfdir}/ima/ima-policy"
