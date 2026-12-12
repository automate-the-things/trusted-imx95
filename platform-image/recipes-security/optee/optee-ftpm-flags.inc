# OP-TEE flags the firmware TPM needs, shared by the optee-os and
# optee-os-tadevkit bbappends so the TA dev kit and tee.bin are built with the
# same flags (docs/secure-world/build.md, "The flags"; docs/ftpm/build.md).
# SPEC row ftpm, issue #140. Provisional, pending the owner's answers in
# docs/ftpm/README.md. Parsed by bitbake (docs/ftpm/build.md).
#
# NV storage is chosen by one selector, per owner ruling 1234 (question 1):
#   reefs  development boards (default): the NV is in the REE file system. No
#          rollback protection, and the NV is lost on a rootfs reflash.
#   rpmb   production: the NV is in the eMMC RPMB, written only after OEM close.
# Neither set lets OP-TEE program the RPMB key: the key options are off, so RPMB
# writes fail until the provisioning station has programmed the key after OEM
# close (docs/secure-key-handling/rpmb-survey.md, sections 5 and 10). The
# debug image refuses rpmb. The TA recipe takes its storage ID from the same
# selector. Nothing was parsed or built with rpmb.
TRUSTED_IMX95_FTPM_NV ?= "reefs"
TRUSTED_IMX95_FTPM_NV_FLAGS[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=n"
TRUSTED_IMX95_FTPM_NV_FLAGS[rpmb] = "CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n"
EXTRA_OEMAKE += "${@d.getVarFlag('TRUSTED_IMX95_FTPM_NV_FLAGS', d.getVar('TRUSTED_IMX95_FTPM_NV')) or bb.fatal('TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not %s' % d.getVar('TRUSTED_IMX95_FTPM_NV'))}"
# No TA is loaded from the file system; the PTA that installs TAs into REE FS
# storage would not link without REE FS TA support.
EXTRA_OEMAKE += "CFG_REE_FS_TA=n CFG_SECSTOR_TA_MGMT_PTA=n"

# A production OP-TEE, not a developer one (#306; docs/secure-world/build.md,
# "Production configuration"): the core not marked insecure, no embedded test
# code, no core debug, ASLR and stack protection on, the ELE-seeded software
# PRNG stated. scripts/secure-world-build.sh reads both lines below from here,
# so the boot container's tee.bin and the image's OP-TEE take one set.
TRUSTED_IMX95_OPTEE_HARDENING = "CFG_TEE_CORE_DEBUG=n CFG_CORE_ASLR=y CFG_CORE_STACK_PROTECTOR_STRONG=y CFG_TA_STACK_PROTECTOR_STRONG=y CFG_INSECURE=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_WITH_SOFTWARE_PRNG=y"
EXTRA_OEMAKE += "${TRUSTED_IMX95_OPTEE_HARDENING}"
# The production gate: the conf.mk OP-TEE generated in ${B}, after its platform
# and upstream defaults, must show each of these, or the build stops. A pin or
# platform default that turns one back on cannot reach the image.
TRUSTED_IMX95_OPTEE_CONF_REQUIRED = "CFG_INSECURE=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n"
trusted_imx95_optee_conf_check() {
	conf="${B}/conf.mk"
	[ -f "$conf" ] || bbfatal "$conf: OP-TEE wrote no conf.mk"
	for want in ${TRUSTED_IMX95_OPTEE_CONF_REQUIRED}; do
		name="${want%%=*}"
		v=$(sed -n "s/^$name=//p" "$conf" | tail -n 1)
		[ "$name=$v" = "$want" ] || bbfatal "$conf: $name=${v:-<unset>}, a production OP-TEE needs $want"
	done
}
do_compile[postfuncs] += "trusted_imx95_optee_conf_check"
