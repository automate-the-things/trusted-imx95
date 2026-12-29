# OP-TEE flags the firmware TPM needs, shared by the optee-os and
# optee-os-tadevkit bbappends so the TA dev kit and tee.bin are built with the
# same flags (docs/secure-world/build.md, "The flags"; docs/ftpm/build.md).
# SPEC row ftpm, issue #378; the design is docs/ftpm/README.md. Parsed
# by bitbake (docs/ftpm/build.md).
#
# NV storage is chosen by one selector, by the owner's decision (docs/ftpm/README.md):
#   reefs  development boards (default): the NV is in the REE file system, on
#          the tee-data partition. No rollback protection. The NV is kept when
#          the root file system is rewritten; a full-image flash erases it.
#   rpmb   production: the NV is in the eMMC RPMB, written only after OEM close.
# Neither set lets OP-TEE program the RPMB key: the key options are off, so RPMB
# writes fail until the provisioning station has programmed the key after OEM
# close (docs/ftpm/README.md). The
# debug image refuses rpmb. The TA recipe takes its storage ID from the same
# selector. With rpmb the secure world (bl31.bin, tee.bin) was built and the
# image parse passed, but no image was built and no board has run it
# (docs/ftpm/build.md, docs/ftpm/rpmb-parse.md).
TRUSTED_IMX95_FTPM_NV ?= "reefs"
#
# CFG_INSECURE follows the selection, not the hardening set below. Without RPMB
# the REE FS has no rollback counter: at OPTEE_COMMIT the i.MX tree has only
# the weak nv_counter_get_ree_fs/nv_counter_incr_ree_fs_to, which return
# TEE_ERROR_NOT_IMPLEMENTED (core/kernel/nv_counter.c:9-17), and open_dirh and
# commit_dirh_writes go on past that only with CFG_INSECURE=y
# (core/tee/tee_ree_fs.c:627-633, :666-675). With n every REE FS object open
# and commit fails, so reefs is a development configuration: CFG_INSECURE=y.
# rpmb keeps the hash of dirf.db in the RPMB instead (CFG_REE_FS_INTEGRITY_RPMB,
# the default when the RPMB FS is on, mk/config.mk:174;
# core/tee/tee_ree_fs.c:548-619) and is built CFG_INSECURE=n.
# TRUSTED_IMX95_FTPM_NV_CONF is what the generated conf.mk must show for each.
TRUSTED_IMX95_FTPM_NV_FLAGS[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=n CFG_INSECURE=y"
TRUSTED_IMX95_FTPM_NV_FLAGS[rpmb] = "CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_INSECURE=n"
TRUSTED_IMX95_FTPM_NV_CONF[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=n CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y"
TRUSTED_IMX95_FTPM_NV_CONF[rpmb] = "CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=y CFG_INSECURE=n"
EXTRA_OEMAKE += "${@d.getVarFlag('TRUSTED_IMX95_FTPM_NV_FLAGS', d.getVar('TRUSTED_IMX95_FTPM_NV')) or bb.fatal('TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not %s' % d.getVar('TRUSTED_IMX95_FTPM_NV'))}"
TRUSTED_IMX95_OPTEE_NV_CONF = "${@d.getVarFlag('TRUSTED_IMX95_FTPM_NV_CONF', d.getVar('TRUSTED_IMX95_FTPM_NV')) or bb.fatal('TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not %s' % d.getVar('TRUSTED_IMX95_FTPM_NV'))}"
# No TA is loaded from the file system; the PTA that installs TAs into REE FS
# storage would not link without REE FS TA support.
EXTRA_OEMAKE += "CFG_REE_FS_TA=n CFG_SECSTOR_TA_MGMT_PTA=n"

# A production OP-TEE, not a developer one (#306, #315; docs/secure-world/build.md,
# "Production configuration"): no embedded test code (CFG_ENABLE_EMBEDDED_TESTS
# for the core, CFG_TA_MBEDTLS_SELF_TEST for the mbedTLS self-test functions
# in the TA library, default y in mk/config.mk and tied to no other flag), no
# core debug, ASLR and stack protection on, the ELE-seeded software PRNG
# stated. The enclave ECC and RSA drivers, CFG_IMX_ELE_ECC_DRV and
# CFG_IMX_ELE_RSA_DRV, are off in both NV selections: OP-TEE's own ECC and RSA
# code is used.
# CFG_INSECURE is not in it: the NV selection above sets it, and
# nothing here may. scripts/secure-world-build.sh reads both lines below from
# here, so the boot container's tee.bin and the image's OP-TEE take one set.
TRUSTED_IMX95_OPTEE_HARDENING = "CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_TEE_CORE_DEBUG=n CFG_CORE_ASLR=y CFG_CORE_STACK_PROTECTOR_STRONG=y CFG_TA_STACK_PROTECTOR_STRONG=y CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y"
EXTRA_OEMAKE += "${TRUSTED_IMX95_OPTEE_HARDENING}"
# The measured-boot event log at a build-time address, off or on, set here only.
# On builds OP-TEE without device-tree support; off adds no flag.
TRUSTED_IMX95_OPTEE_EVENT_LOG = "on"
TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[off] = ""
TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[on] = "CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000"
# The fTPM TA's flags of the same selection, used by optee-ftpm_4.10.0.bb. The TA
# copies the whole log into its buffer, whose size in bytes is therefore at
# least CFG_TPM_MAX_LOG_SIZE; the TA's default is 1024.
TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[off] = ""
TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on] = "CFG_TA_MEASURED_BOOT=y CFG_TA_EVENT_LOG_SIZE=4096"
TRUSTED_IMX95_OPTEE_EVENT_LOG_CONF = "${@bb.fatal('TRUSTED_IMX95_OPTEE_EVENT_LOG must be off or on, not %s' % d.getVar('TRUSTED_IMX95_OPTEE_EVENT_LOG')) if d.getVarFlag('TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS', d.getVar('TRUSTED_IMX95_OPTEE_EVENT_LOG')) is None else d.getVarFlag('TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS', d.getVar('TRUSTED_IMX95_OPTEE_EVENT_LOG'))}"
EXTRA_OEMAKE += "${TRUSTED_IMX95_OPTEE_EVENT_LOG_CONF}"
# The production gate: the conf.mk OP-TEE generated in ${B}, after its platform
# and upstream defaults, must show each of these, each word of the NV
# selection's TRUSTED_IMX95_OPTEE_NV_CONF and each setting of the selected
# event-log set, or the build stops. A pin or platform default that turns one
# back on cannot reach the image. optee-os also refuses a TA deployed for the
# other event-log selection.
TRUSTED_IMX95_OPTEE_CONF_REQUIRED = "CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n"
trusted_imx95_optee_conf_check() {
	# The TA recipe takes this file for its selectors and has no conf.mk of OP-TEE.
	[ "${PN}" != optee-ftpm ] || return 0
	conf="${B}/conf.mk"
	[ -f "$conf" ] || bbfatal "$conf: OP-TEE wrote no conf.mk"
	for want in ${TRUSTED_IMX95_OPTEE_CONF_REQUIRED}; do
		name="${want%%=*}"
		v=$(sed -n "s/^$name=//p" "$conf" | tail -n 1)
		[ "$name=$v" = "$want" ] || bbfatal "$conf: $name=${v:-<unset>}, a production OP-TEE needs $want"
	done
	for want in ${TRUSTED_IMX95_OPTEE_NV_CONF}; do
		name="${want%%=*}"
		v=$(sed -n "s/^$name=//p" "$conf" | tail -n 1)
		[ "$name=$v" = "$want" ] || bbfatal "$conf: $name=${v:-<unset>}, the ${TRUSTED_IMX95_FTPM_NV} NV storage needs $want"
	done
	event_log="${TRUSTED_IMX95_OPTEE_EVENT_LOG_CONF}"
	for want in $event_log; do
		name="${want%%=*}"
		v=$(sed -n "s/^$name=//p" "$conf" | tail -n 1)
		[ "$name=$v" = "$want" ] || bbfatal "$conf: $name=${v:-<unset>}, the event log needs $want"
	done
	if [ "${PN}" = optee-os ]; then
		f="${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-measured-boot"
		[ -f "$f" ] || bbfatal "$f: optee-ftpm deployed no measured-boot statement"
		ta=$(cat "$f")
		[ "$ta" = "ftpm-measured-boot: ${TRUSTED_IMX95_OPTEE_EVENT_LOG}" ] || bbfatal "$f: ${ta:-<empty>}, but OP-TEE is built with TRUSTED_IMX95_OPTEE_EVENT_LOG=${TRUSTED_IMX95_OPTEE_EVENT_LOG}: one value must reach both recipes"
	fi
}
do_compile[postfuncs] += "trusted_imx95_optee_conf_check"
