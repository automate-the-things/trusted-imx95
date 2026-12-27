# The hardware watchdog (issue #204): one drop-in for the system manager that
# arms /dev/watchdog0 at runtime and across a reboot, so a hung platform image
# resets itself. The kernel side is the fragment
# platform-image/recipes-kernel/linux/files/watchdog.cfg. What the System
# Manager does on an A55 watchdog timeout is open (owner question 242;
# docs/platform-image/build.md, "Hardware watchdog"); this recipe changes no
# System Manager configuration and no fuse.
SUMMARY = "systemd drop-in arming the hardware watchdog"
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

SRC_URI = "file://watchdog.conf"
S = "${UNPACKDIR}"

inherit allarch

do_install() {
    install -d ${D}${systemd_unitdir}/system.conf.d
    install -m 0644 ${UNPACKDIR}/watchdog.conf ${D}${systemd_unitdir}/system.conf.d/
}

FILES:${PN} = "${systemd_unitdir}/system.conf.d/watchdog.conf"
