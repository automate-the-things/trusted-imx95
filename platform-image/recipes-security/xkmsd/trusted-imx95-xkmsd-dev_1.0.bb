SUMMARY = "xkmsd development profile: software keys made on the device, debug image only"
# The development xkmsd profile (docs/platform-image/xkmsd.md, "The
# development profile"). Only trusted-imx95-image-debug.bb installs it; the
# production image never does (test/platform_image_xkmsd_test.sh fails a
# production image recipe that names it, and the rootfs audit fails a
# production rootfs that carries its configuration).
#
# It installs dev/xkmsd-dev.yaml as /etc/xkms/xkmsd-dev.yaml (0640 root:xkmsd,
# as xkmsd_git.bb installs the production one), a drop-in that points
# xkmsd.service at it and runs dev/xkmsd-dev-provision.sh
# (${libexecdir}/xkmsd-dev-provision: `xkmsd init` on an empty state only)
# before each start, and the multi-user.target.wants link that enables the
# unit. xkmsd_git.bb and its unit are unchanged: the production package still
# ships the unit disabled and never names the development file. The
# configuration holds no key: xkmsd generates software keys under
# /var/lib/xkms on the device.
#
# The package is trusted-imx95-xkmsd-dev, not xkmsd-dev: it fetches only the
# three local files below and builds nothing, so it is outside the xkmsd and
# go-xkms recipes whose go-xkms pin hdp-boundary-check B5 reads.
# test/platform_image_xkmsd_test.sh fails this recipe if it ever fetches
# anything but file:// entries or adds a compile step.
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

FILESEXTRAPATHS:prepend := "${THISDIR}/dev:"
SRC_URI = "file://xkmsd-dev.yaml \
           file://50-xkmsd-dev.conf \
           file://xkmsd-dev-provision.sh"

inherit useradd

# The configuration's group is xkmsd_git.bb's xkmsd group; groupadd skips a
# group that already exists.
USERADD_PACKAGES = "${PN}"
GROUPADD_PARAM:${PN} = "--system xkmsd"

RDEPENDS:${PN} = "xkmsd"

do_install() {
    install -d -m 0750 -g xkmsd ${D}${sysconfdir}/xkms
    install -m 0640 -g xkmsd ${UNPACKDIR}/xkmsd-dev.yaml ${D}${sysconfdir}/xkms/xkmsd-dev.yaml
    install -d ${D}${systemd_system_unitdir}/xkmsd.service.d
    install -m 0644 ${UNPACKDIR}/50-xkmsd-dev.conf ${D}${systemd_system_unitdir}/xkmsd.service.d/50-xkmsd-dev.conf
    install -d ${D}${libexecdir}
    install -m 0755 ${UNPACKDIR}/xkmsd-dev-provision.sh ${D}${libexecdir}/xkmsd-dev-provision
    install -d ${D}${sysconfdir}/systemd/system/multi-user.target.wants
    ln -s ${systemd_system_unitdir}/xkmsd.service ${D}${sysconfdir}/systemd/system/multi-user.target.wants/xkmsd.service
}

FILES:${PN} = "${sysconfdir}/xkms/xkmsd-dev.yaml \
               ${systemd_system_unitdir}/xkmsd.service.d/50-xkmsd-dev.conf \
               ${libexecdir}/xkmsd-dev-provision \
               ${sysconfdir}/systemd/system/multi-user.target.wants/xkmsd.service"
CONFFILES:${PN} = "${sysconfdir}/xkms/xkmsd-dev.yaml"
