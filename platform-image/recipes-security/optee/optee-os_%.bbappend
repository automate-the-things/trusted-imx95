# OP-TEE OS with the fTPM TA linked in as an early TA, NV on the REE file system
# (SPEC row ftpm, issue #378; provisional, pending the owner's answers in
# docs/ftpm/README.md). The recipe is meta-imx's optee-os_4.10.0.imx.bb; parsed
# and built by bitbake with the early TA (docs/ftpm/build.md).
require recipes-security/optee/optee-ftpm-flags.inc

# The fTPM TA's UUID, as docs/secure-world/build.md gives it.
FTPM_TA_UUID = "bc50d971-d4c9-42c4-82cb-343fb7f37896"

# The TA is built by optee-ftpm and deployed; its stripped ELF is linked into
# tee.bin, so the TA needs no file system to load.
do_compile[depends] += "optee-ftpm:do_deploy"
# tee.bin links only a TA built for the NV storage of OP-TEE's own flags.
# optee-ftpm deploys the TRUSTED_IMX95_FTPM_NV it was built with beside the TA;
# a value set for one recipe alone (:pn-optee-ftpm, :pn-optee-os, or a bitbake
# run without the wrapper scripts) stops here, so the image's statement of the
# level (trusted-imx95-tee-nv) cannot differ from the storage its TA uses.
trusted_imx95_ftpm_nv_match() {
	f="${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv"
	[ -f "$f" ] || bbfatal "$f: optee-ftpm deployed no NV selection"
	ta=
	read -r ta <"$f" || true
	[ "$ta" = "${TRUSTED_IMX95_FTPM_NV}" ] || bbfatal "the fTPM TA was built with TRUSTED_IMX95_FTPM_NV=${ta:-<empty>}, OP-TEE with TRUSTED_IMX95_FTPM_NV=${TRUSTED_IMX95_FTPM_NV}: one value must reach both recipes"
}
do_compile[prefuncs] += "trusted_imx95_ftpm_nv_match"
EXTRA_OEMAKE += "CFG_EARLY_TA=y"
# The PKCS#11 TA is an early TA as well, in tree, as scripts/secure-world-build.sh
# embeds it next to the fTPM one (docs/secure-world/build.md).
EXTRA_OEMAKE += "CFG_IN_TREE_EARLY_TAS=pkcs11/fd02c9da-306c-48c7-a49c-bbd827ae86ee"
EXTRA_OEMAKE += "EARLY_TA_PATHS=${DEPLOY_DIR_IMAGE}/optee-ftpm/${FTPM_TA_UUID}.stripped.elf"
