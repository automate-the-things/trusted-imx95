# The debug root filesystem: the production image plus shells and debug tools.
# Provisional default, pending the owner's answer on #14 (docs/platform-image/build.md). Parsed and built by bitbake with the default
# NV selection, reefs, with an earlier wks (docs/ftpm/build.md, "Image build").
#
# This image NEVER holds production keys: it is for bring-up on a development
# board only, and nothing signed for production is ever put on it
# (docs/platform-image/build.md).

require trusted-imx95-image.bb

# MISSING: documentation only.
SUMMARY = "trusted-imx95 debug image, never holds production keys (provisional default, pending #14)"

# docs/platform-image/build.md: debug tools and a package manager go in the
# separate debug image. Login policy is not relaxed in the debug image:
# debug-tweaks (empty-password root login) is deliberately left out
# (provisional default, pending #14).
IMAGE_FEATURES += "tools-debug package-management"

# docs/platform-image/build.md: the shells and debug tools the production image
# leaves out (bash, gdb, strace, imx-test).
IMAGE_INSTALL:append = " bash gdb strace imx-test"

# SPEC row ftpm, issue #378 (provisional; the fTPM design,
# docs/ftpm/build.md): tpm2-tools to talk to /dev/tpmrm0 during
# bring-up. Debug image only; the production image does not carry it.
IMAGE_INSTALL:append = " tpm2-tools"

# The development xkmsd profile (trusted-imx95-xkmsd-dev_1.0.bb,
# docs/platform-image/xkmsd.md): xkmsd enabled on software keys made on the
# device. Debug image only; the production image never names it
# (test/platform_image_xkmsd_test.sh).
IMAGE_INSTALL:append = " trusted-imx95-xkmsd-dev"

# By the owner's decision the fTPM NV is in RPMB on production devices only (docs/ftpm/README.md). This
# image is for development boards and never holds production keys, so it
# refuses the rpmb selection of optee-ftpm-flags.inc.
python () {
    if d.getVar('TRUSTED_IMX95_FTPM_NV') == 'rpmb':
        raise bb.parse.SkipRecipe('the debug image is for development boards only: TRUSTED_IMX95_FTPM_NV = "rpmb" (production) is refused')
}
