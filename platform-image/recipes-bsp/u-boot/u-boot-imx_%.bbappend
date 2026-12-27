# U-Boot SPL writes a TCG event log of TF-A BL31, OP-TEE and U-Boot proper
# (docs/ftpm/measured-boot.md, "U-Boot SPL").
#
# files/<commit>/ holds the patches for the U-Boot commit of that name. The check below
# stops the build of any other commit. It is no parse error, because meta-freescale has a
# u-boot-imx of another commit, which is parsed and not built.
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
SRC_URI += "file://bb41975aeb4cbd153b49c9fd62da1d64cd65968d/0001-spl-imx-measure-the-container-images.patch"
SRC_URI += "file://measured-boot.cfg"

# The digests of the log: sha256, sha384, sha512, or two or three of them in this order
# with a hyphen between them. Each selection has its fragment; another value stops the parse.
TRUSTED_IMX95_MEASURED_BOOT_ALGS ?= "sha256"
SRC_URI += "file://measured-boot-${TRUSTED_IMX95_MEASURED_BOOT_ALGS}.cfg"
OVERRIDES .= "${@'' if d.getVar('TRUSTED_IMX95_MEASURED_BOOT_ALGS') in ('sha256', 'sha384', 'sha512', 'sha256-sha384', 'sha256-sha512', 'sha384-sha512', 'sha256-sha384-sha512') else bb.fatal('TRUSTED_IMX95_MEASURED_BOOT_ALGS: %r is not a selection of sha256, sha384 and sha512' % d.getVar('TRUSTED_IMX95_MEASURED_BOOT_ALGS'))}"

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
