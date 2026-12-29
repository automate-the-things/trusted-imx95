# U-Boot SPL writes a TCG event log of TF-A BL31, OP-TEE and U-Boot proper
# (docs/ftpm/measured-boot.md, "U-Boot SPL"). With the firmware TPM's NV in the RPMB,
# U-Boot proper has the driver of that TPM (the same page, "U-Boot proper").
#
# files/<commit>/ holds the patches for the U-Boot commit of that name. The check below
# stops the build of any other commit. It is no parse error, because meta-freescale has a
# u-boot-imx of another commit, which is parsed and not built.
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
SRC_URI += "file://bb41975aeb4cbd153b49c9fd62da1d64cd65968d/0001-spl-imx-measure-the-container-images.patch"
SRC_URI += "file://bb41975aeb4cbd153b49c9fd62da1d64cd65968d/0002-arm-dts-imx95-frdm-pro-add-a-firmware-TPM-fragment.patch"
SRC_URI += "file://bb41975aeb4cbd153b49c9fd62da1d64cd65968d/0003-tee-optee-pass-on-only-RPMB-reads-and-writes.patch"
SRC_URI += "file://measured-boot.cfg"

# The digests of the log: sha256, sha384, sha512, or two or three of them in this order
# with a hyphen between them. Each selection has its fragment; another value stops the parse.
TRUSTED_IMX95_MEASURED_BOOT_ALGS ?= "sha256"
SRC_URI += "file://measured-boot-${TRUSTED_IMX95_MEASURED_BOOT_ALGS}.cfg"
OVERRIDES .= "${@'' if d.getVar('TRUSTED_IMX95_MEASURED_BOOT_ALGS') in ('sha256', 'sha384', 'sha512', 'sha256-sha384', 'sha256-sha512', 'sha384-sha512', 'sha256-sha384-sha512') else bb.fatal('TRUSTED_IMX95_MEASURED_BOOT_ALGS: %r is not a selection of sha256, sha384 and sha512' % d.getVar('TRUSTED_IMX95_MEASURED_BOOT_ALGS'))}"

# The NV storage of the firmware TPM, the selector of optee-ftpm-flags.inc: reefs (the
# default) or rpmb. Each has its fragment; another value stops the parse.
TRUSTED_IMX95_FTPM_NV ?= "reefs"
SRC_URI += "file://ftpm-${TRUSTED_IMX95_FTPM_NV}.cfg"
OVERRIDES .= "${@'' if d.getVar('TRUSTED_IMX95_FTPM_NV') in ('reefs', 'rpmb') else bb.fatal('TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not %s' % d.getVar('TRUSTED_IMX95_FTPM_NV'))}"

# U-Boot is built only for the NV storage of the deployed TA. optee-ftpm deploys the
# TRUSTED_IMX95_FTPM_NV it was built with beside the TA; a value set for one recipe alone
# (:pn-optee-ftpm, :pn-u-boot-imx) stops here, before the compile. optee-os has the same check.
do_compile[depends] += "optee-ftpm:do_deploy"
trusted_imx95_ftpm_nv_match() {
	f="${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv"
	[ -f "$f" ] || bbfatal "$f: optee-ftpm deployed no NV selection"
	ta=
	read -r ta <"$f" || true
	[ "$ta" = "${TRUSTED_IMX95_FTPM_NV}" ] || bbfatal "the fTPM TA was built with TRUSTED_IMX95_FTPM_NV=${ta:-<empty>}, U-Boot with TRUSTED_IMX95_FTPM_NV=${TRUSTED_IMX95_FTPM_NV}: one value must reach both recipes"
}
do_compile[prefuncs] += "trusted_imx95_ftpm_nv_match"

# The SHA-256 of the patches of the commit's directory, concatenated in name order.
TRUSTED_IMX95_UBOOT_PATCH_SHA256 = "6b0aff0d2cd5dada3cb70f23907017a2e152355b0a9b2a9735da57a10d33ab7c"
TRUSTED_IMX95_UBOOT_FILES := "${THISDIR}/files"
trusted_imx95_uboot_patch_check() {
	dir="${TRUSTED_IMX95_UBOOT_FILES}/${SRCREV}"
	[ -n "${SRCREV}" ] && [ -d "$dir" ] || bbfatal "U-Boot commit ${SRCREV} has no measured-boot patches"
	got=$(cat "$dir"/*.patch | sha256sum)
	got="${got%% *}"
	[ "$got" = "${TRUSTED_IMX95_UBOOT_PATCH_SHA256}" ] || bbfatal "the U-Boot patches have the SHA-256 $got, the pin is ${TRUSTED_IMX95_UBOOT_PATCH_SHA256}"
}
trusted_imx95_uboot_patch_check[vardepsexclude] = "TRUSTED_IMX95_UBOOT_FILES"
do_fetch[prefuncs] += "trusted_imx95_uboot_patch_check"
