# Access rule for the secure-enclave device node: one udev rule, one system
# group and one drop-in for xkmsd.service. Requirement R6
# (docs/hsm-device-protocol/xkmsd-node.md section 3) is the owner's decision, and
# the production image installs this recipe. The driver sets no mode on the
# node, so the image decides it here.
#
# It creates the group only: no user, no login, no home and no service unit.
# xkmsd and its unit are platform-image/recipes-security/xkmsd/xkmsd_git.bb;
# the drop-in 10-enclave.conf binds that unit to the node's device unit and
# closes its device policy to the node alone.
SUMMARY = "udev rule and xkmsd.service drop-in reserving the enclave node for xkmsd (R6, the owner's decision)"
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

SRC_URI = "file://90-enclave-access.rules file://10-enclave.conf"
S = "${UNPACKDIR}"

inherit useradd allarch

USERADD_PACKAGES = "${PN}"
GROUPADD_PARAM:${PN} = "--system xkmsd"

do_install() {
    install -d ${D}${nonarch_base_libdir}/udev/rules.d
    install -m 0644 ${UNPACKDIR}/90-enclave-access.rules ${D}${nonarch_base_libdir}/udev/rules.d/
    install -d ${D}${systemd_system_unitdir}/xkmsd.service.d
    install -m 0644 ${UNPACKDIR}/10-enclave.conf ${D}${systemd_system_unitdir}/xkmsd.service.d/
}

FILES:${PN} = "${nonarch_base_libdir}/udev/rules.d/90-enclave-access.rules \
    ${systemd_system_unitdir}/xkmsd.service.d/10-enclave.conf"
