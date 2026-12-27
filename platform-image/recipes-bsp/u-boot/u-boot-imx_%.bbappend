# U-Boot SPL writes a TCG event log of TF-A BL31, OP-TEE and U-Boot proper
# (docs/ftpm/measured-boot.md, "U-Boot SPL").
#
# files/<commit>/ holds the patches for the U-Boot commit of that name. A recipe of any
# other commit is skipped, so a build that needs it stops. The recipe is not a parse
# error because meta-freescale has a u-boot-imx of its own, which is parsed and not built.
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
TRUSTED_IMX95_UBOOT_FILES := "${THISDIR}/files"
# The SHA-256 of the patches of the directory, concatenated in name order.
TRUSTED_IMX95_UBOOT_PATCH_SHA256 = "8eeb9fd3a0f7139ffffefcead227438fc6038b50a4eaebc70a9d537e40d6748a"

# The digests of the log: one or more of sha256, sha384 and sha512, separated by spaces.
TRUSTED_IMX95_MEASURED_BOOT_ALGS ?= "sha256"

python () {
    import hashlib
    import os

    algs = (d.getVar('TRUSTED_IMX95_MEASURED_BOOT_ALGS') or '').split()
    unknown = [a for a in algs if a not in ('sha256', 'sha384', 'sha512')]
    if unknown or not algs:
        bb.fatal('TRUSTED_IMX95_MEASURED_BOOT_ALGS must name one or more of sha256, sha384 and sha512, not "%s"' % ' '.join(algs))

    commit = d.getVar('SRCREV') or ''
    patches = os.path.join(d.getVar('TRUSTED_IMX95_UBOOT_FILES'), commit)
    if not commit or not os.path.isdir(patches):
        raise bb.parse.SkipRecipe('U-Boot commit "%s" has no measured-boot patches in recipes-bsp/u-boot/files' % commit)

    bb.parse.mark_dependency(d, patches)
    names = sorted(n for n in os.listdir(patches) if n.endswith('.patch'))
    digest = hashlib.sha256()
    for name in names:
        bb.parse.mark_dependency(d, os.path.join(patches, name))
        with open(os.path.join(patches, name), 'rb') as f:
            digest.update(f.read())
    want = d.getVar('TRUSTED_IMX95_UBOOT_PATCH_SHA256')
    if digest.hexdigest() != want:
        bb.fatal('the U-Boot patches have the SHA-256 %s, u-boot-imx_%%.bbappend pins %s' % (digest.hexdigest(), want))

    files = ['%s/%s' % (commit, n) for n in names] + ['measured-boot.cfg'] + ['measured-boot-%s.cfg' % a for a in algs]
    d.appendVar('SRC_URI', ''.join(' file://' + n for n in files))
}
