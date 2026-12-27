# U-Boot SPL writes a TCG event log of TF-A BL31, OP-TEE and U-Boot proper
# (docs/ftpm/measured-boot.md, "U-Boot SPL").
#
# files/<commit>/ holds the patches for the U-Boot commit of that name. The check below
# stops the build of any other commit. It is no parse error, because meta-freescale has a
# u-boot-imx of another commit, which is parsed and not built.
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
SRC_URI += "file://${SRCREV}/0001-spl-imx-measure-the-container-images.patch"
SRC_URI += "file://measured-boot.cfg"

# The digests of the log: one or more of sha256, sha384 and sha512, separated by spaces.
TRUSTED_IMX95_MEASURED_BOOT_ALGS ?= "sha256"
OVERRIDES .= "${@''.join(':measured-boot-' + a if a in ('sha256', 'sha384', 'sha512') else bb.fatal('TRUSTED_IMX95_MEASURED_BOOT_ALGS: %s is not sha256, sha384 or sha512' % a) for a in (d.getVar('TRUSTED_IMX95_MEASURED_BOOT_ALGS') or '').split()) or bb.fatal('TRUSTED_IMX95_MEASURED_BOOT_ALGS names no digest')}"
SRC_URI:append:measured-boot-sha256 = " file://measured-boot-sha256.cfg"
SRC_URI:append:measured-boot-sha384 = " file://measured-boot-sha384.cfg"
SRC_URI:append:measured-boot-sha512 = " file://measured-boot-sha512.cfg"

# The SHA-256 of the patches of the commit's directory, concatenated in name order.
TRUSTED_IMX95_UBOOT_PATCH_SHA256 = "8eeb9fd3a0f7139ffffefcead227438fc6038b50a4eaebc70a9d537e40d6748a"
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
