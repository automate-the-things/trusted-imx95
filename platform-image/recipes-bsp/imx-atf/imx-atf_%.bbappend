# imx-atf (BL31) with the TF-A release set of imx-atf-flags.inc (#377, slice 1
# of docs/plans/377.md), the set scripts/secure-world-build.sh passes on its
# BL31 make call. The source, revision and branch stay meta-imx's: this file
# changes no SRC_URI, SRCREV or SRCBRANCH (scripts/bsp-recipe-pins-check.py).
require recipes-bsp/imx-atf/imx-atf-flags.inc

EXTRA_OEMAKE += "${TRUSTED_IMX95_TFA_RELEASE}"
