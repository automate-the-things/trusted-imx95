# systemd-networkd configuration for the two 1 GbE ports: DHCP on IPv4 only,
# no link-local, no router advertisements, no LLMNR, mDNS or LLDP, no
# forwarding, and no host name sent or taken. Requirement R7
# (docs/hsm-device-protocol/xkmsd-node.md) is the owner's decision, and
# platform-image/recipes-core/images/trusted-imx95-image.bb installs this
# recipe (docs/plans/24.md, slice S3).
#
# Needs systemd built with networkd: OE-core's systemd recipe at the pin
# (platform-image/manifest.lock) lists networkd in its default PACKAGECONFIG.
#
# The name carries no "xkmsd": scripts/hdp-boundary-check.py check B5 takes
# every xkmsd* or go-xkms* recipe for one that fetches go-xkms.
SUMMARY = "systemd-networkd configuration for the two 1 GbE ports (R7, the owner's decision)"
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

SRC_URI = "file://10-xkmsd-port0.network \
           file://10-xkmsd-port1.network"
S = "${UNPACKDIR}"

inherit allarch

do_install() {
    install -d ${D}${systemd_unitdir}/network
    install -m 0644 ${UNPACKDIR}/10-xkmsd-port0.network ${D}${systemd_unitdir}/network/
    install -m 0644 ${UNPACKDIR}/10-xkmsd-port1.network ${D}${systemd_unitdir}/network/
}

FILES:${PN} = "${systemd_unitdir}/network/10-xkmsd-port0.network ${systemd_unitdir}/network/10-xkmsd-port1.network"
