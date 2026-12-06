# systemd-networkd configuration for the two 1 GbE ports: DHCP on IPv4 only,
# no link-local, no router advertisements, no LLMNR, mDNS or LLDP, no
# forwarding, and no host name sent or taken. Requirement R7
# (docs/hsm-device-protocol/xkmsd-node.md) is proposed, pending owner
# approval; this recipe is its proposed default (docs/plans/24.md, slice S3)
# and no image recipe installs it.
#
# Needs systemd built with networkd: OE-core's systemd recipe at the pin
# (platform-image/manifest.lock) lists networkd in its default PACKAGECONFIG.
#
# The name carries no "xkmsd": scripts/hdp-boundary-check.py check B5 takes
# every xkmsd* or go-xkms* recipe for one that fetches go-xkms.
SUMMARY = "systemd-networkd configuration for the two 1 GbE ports (proposed, pending owner approval)"
# MISSING: no license is chosen for image configuration; documentation only.
LICENSE = "CLOSED"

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
