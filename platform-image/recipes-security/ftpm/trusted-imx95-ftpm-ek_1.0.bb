SUMMARY = "Create the fTPM endorsement key on first boot (opt-in, no default)"
# Row 378, slice 2 (docs/plans/378.md). A oneshot unit, ordered after
# trusted-imx95-tpm.target, runs ftpm-ek-create with the handle and algorithm below.
# They are the values scripts/device-lifecycle/collect-evidence.sh takes as
# --ek-handle and --ek-template, and they are set here only.
#
# No default: the EK handle and template are owner question 3, open. A builder sets
#   TRUSTED_IMX95_FTPM_EK_HANDLE = "<owner persistent handle, 0x81000000 to 0x817FFFFF>"
#   TRUSTED_IMX95_FTPM_EK_ALG = "<rsa2048 or ecc256>"
# Without both, the recipe skips itself at parse (SkipRecipe, not a fatal error, so
# a parse of the layer's other recipes goes on) and an image that names it fails.
#
# Opt-in. No image recipe names it, so no image installs it. A builder takes it with
#   CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-ftpm-ek"
LICENSE = "MIT"
LIC_FILES_CHKSUM = "file://${COREBASE}/meta/COPYING.MIT;md5=3da9cfbcb788c80a0384361b4de20420"

SRC_URI = "file://ftpm-ek-create \
           file://trusted-imx95-ftpm-ek.service \
          "

inherit systemd

SYSTEMD_SERVICE:${PN} = "trusted-imx95-ftpm-ek.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

# tpm2-tools is meta-security's meta-tpm sublayer, as for the collector recipe.
RDEPENDS:${PN} = "tpm2-tools"

python () {
    for v in ('TRUSTED_IMX95_FTPM_EK_HANDLE', 'TRUSTED_IMX95_FTPM_EK_ALG'):
        if not d.getVar(v):
            raise bb.parse.SkipRecipe('%s is not set: the fTPM EK handle and algorithm have no default (owner question 3)' % v)
}

do_install() {
    install -d ${D}${sbindir}
    install -m 0755 ${UNPACKDIR}/ftpm-ek-create ${D}${sbindir}/ftpm-ek-create
    install -d ${D}${systemd_system_unitdir}
    sed -e 's,@SBINDIR@,${sbindir},g' \
        -e 's,@EK_HANDLE@,${TRUSTED_IMX95_FTPM_EK_HANDLE},g' \
        -e 's,@EK_ALG@,${TRUSTED_IMX95_FTPM_EK_ALG},g' \
        ${UNPACKDIR}/trusted-imx95-ftpm-ek.service \
        >${D}${systemd_system_unitdir}/trusted-imx95-ftpm-ek.service
    chmod 0644 ${D}${systemd_system_unitdir}/trusted-imx95-ftpm-ek.service
}

FILES:${PN} += "${sbindir}/ftpm-ek-create ${systemd_system_unitdir}/trusted-imx95-ftpm-ek.service"
