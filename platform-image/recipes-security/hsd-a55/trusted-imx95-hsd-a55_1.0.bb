# The Cortex-A55 tamper detector, hsd-a55-detect, its collector and a boot
# unit (the row's detector document, a55-detector.md, "The image recipe";
# docs/plans/26.md slice 12; refs #26). Not parsed or built yet: no bitbake
# run on a build host has used this file.
#
# Opt-in. No image recipe names it and CORE_IMAGE_EXTRA_INSTALL is empty by
# default, so no image installs it. A builder takes it with
#   CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-hsd-a55"
# Installing it by default waits on plan 26 open question 4.
#
# The unit runs once, early at boot: the collector writes its snapshots to
# /run/hsd-a55, then hsd-a55-detect writes the record to /run/hsd-a55/record.
# The record lives in RAM only and is gone at the next boot; nothing reads it
# yet and nothing is sent anywhere (log only).
#
# MISSING: what a build would have to confirm is marked MISSING below.
SUMMARY = "Cortex-A55 tamper detector hsd-a55-detect and its boot unit (opt-in)"
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

# The detector's own sources, from this repository, not from a copy: THISDIR
# is platform-image/recipes-security/hsd-a55, so three levels up is the
# repository root. A file:// path only; no network fetch. Each source is
# named by its full path from the root, and unpacks under it in UNPACKDIR.
FILESEXTRAPATHS:prepend := "${THISDIR}/../../..:"

SRC_URI = "file://hsm-self-defence/a55/detector.c \
           file://hsm-self-defence/a55/detector.h \
           file://hsm-self-defence/a55/reader.c \
           file://hsm-self-defence/a55/reader.h \
           file://hsm-self-defence/a55/detector_main.c \
           file://hsm-self-defence/a55/detector-collect.sh \
           file://trusted-imx95-hsd-a55.service \
"

S = "${UNPACKDIR}"

inherit systemd

SYSTEMD_SERVICE:${PN} = "trusted-imx95-hsd-a55.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

# gpioget, which the collector runs to read the case-open line, is in the
# tools package of meta-oe's libgpiod recipe.
# MISSING: the packages of dmesg and dmsetup on the image are not confirmed
# by a build. A missing or failing dmesg is a collector fault: the collector
# exits 1 and the unit fails with no record. No dmsetup on PATH, no gpioget,
# or gpioget's answer for an unknown line is recorded as not available, and
# the detector reads that input as absent.
RDEPENDS:${PN} = "libgpiod-tools"

# The translation units are the ones test/hsd_a55_detect_test.sh links, with
# its warning flags (test/platform_image_hsd_a55_test.sh compares them).
do_compile() {
    cd ${S}
    for f in hsm-self-defence/a55/detector.c hsm-self-defence/a55/detector.h \
        hsm-self-defence/a55/reader.c hsm-self-defence/a55/reader.h \
        hsm-self-defence/a55/detector_main.c hsm-self-defence/a55/detector-collect.sh; do
        [ -f "$f" ] || bbfatal "$f was not unpacked"
    done
    ${CC} ${CFLAGS} -std=c99 -Wall -Wextra -Werror \
        -o ${B}/hsd-a55-detect hsm-self-defence/a55/detector_main.c \
        hsm-self-defence/a55/reader.c hsm-self-defence/a55/detector.c ${LDFLAGS}
}

do_install() {
    install -d ${D}${sbindir}
    install -m 0755 ${B}/hsd-a55-detect ${D}${sbindir}/hsd-a55-detect
    install -m 0755 ${S}/hsm-self-defence/a55/detector-collect.sh ${D}${sbindir}/hsd-a55-collect
    install -d ${D}${systemd_system_unitdir}
    sed -e 's,@SBINDIR@,${sbindir},g' \
        ${S}/trusted-imx95-hsd-a55.service \
        >${D}${systemd_system_unitdir}/trusted-imx95-hsd-a55.service
    chmod 0644 ${D}${systemd_system_unitdir}/trusted-imx95-hsd-a55.service
}

FILES:${PN} += "${sbindir}/hsd-a55-detect ${sbindir}/hsd-a55-collect ${systemd_system_unitdir}/trusted-imx95-hsd-a55.service"
