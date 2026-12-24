SUMMARY = "Create the fTPM endorsement key on first boot"
# Row 378, slices 2 and 6 (docs/plans/378.md). A oneshot unit, ordered after
# trusted-imx95-tpm.target, runs ftpm-ek-create with the handle and algorithm below.
# They are the values scripts/device-lifecycle/collect-evidence.sh takes as
# --ek-handle and --ek-template, and they are set here only.
#
# The defaults are owner question 3, the plan's recommended answer, accepted (owner
# decision 1873, queue item 456: every recommendation of the board-row plans accepted
# as written; docs/ftpm/README.md, "EK lifecycle"): the RSA 2048 default template of the TCG EK Credential Profile,
# persistent at 0x81010001. go-xkms endorse-01 takes an EK of either algorithm. A
# builder may still set either value (0x81000000 to 0x817FFFFF; rsa2048 or ecc256).
TRUSTED_IMX95_FTPM_EK_HANDLE ??= "0x81010001"
TRUSTED_IMX95_FTPM_EK_ALG ??= "rsa2048"
# A builder who empties either value makes the recipe skip itself at parse
# (SkipRecipe, not a fatal error), and an image that names it fails. A value set in
# another form (a platform handle, another algorithm, a ',') fails the parse.
#
# trusted-imx95-image installs it (owner decision 1873, queue item 463: tpm2-tools in
# the production image), and the debug image with it.
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

SRC_URI = "file://ftpm-ek-create \
           file://trusted-imx95-ftpm-ek.service \
          "

inherit systemd

SYSTEMD_SERVICE:${PN} = "trusted-imx95-ftpm-ek.service"
SYSTEMD_AUTO_ENABLE:${PN} = "enable"

# tpm2-tools is meta-security's meta-tpm sublayer, as for the collector recipe.
RDEPENDS:${PN} = "tpm2-tools"

python () {
    import re
    for v in ('TRUSTED_IMX95_FTPM_EK_HANDLE', 'TRUSTED_IMX95_FTPM_EK_ALG'):
        if not d.getVar(v):
            raise bb.parse.SkipRecipe('%s is not set: the fTPM EK handle and algorithm are both needed (owner question 3)' % v)
    # A set value has the form ftpm-ek-create checks, so a bad one fails the build here
    # and not the oneshot at first boot; the match also keeps a ',' out of the unit's sed.
    forms = (
        ('TRUSTED_IMX95_FTPM_EK_HANDLE', r'0x81[0-7][0-9a-fA-F]{5}', 'an owner persistent handle 0x81000000 to 0x817FFFFF'),
        ('TRUSTED_IMX95_FTPM_EK_ALG', r'rsa2048|ecc256', 'rsa2048 or ecc256'),
    )
    for v, form, want in forms:
        value = d.getVar(v)
        if not re.fullmatch(form, value):
            bb.fatal("%s '%s' is not %s" % (v, value, want))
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
