# Proposed, pending owner approval on #14: applies the kernel hardening fragment. The recipe is
# meta-imx-bsp's linux-imx_6.18.bb, which accepts kernel-yocto fragments and
# rejects DELTA_KERNEL_DEFCONFIG (docs/platform-image/build.md). Parsed by
# bitbake; the kernel .config check with ftpm.cfg passes (docs/ftpm/build.md).
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
# ftpm.cfg: the firmware TPM driver (SPEC row ftpm, issue #378; provisional).
# ima.cfg: IMA measurement only, no appraisal or EVM (issue #284 and its
# ima.md).
SRC_URI += "file://hardening.cfg file://ftpm.cfg file://ima.cfg"
# xkmsd-node.cfg: the enclave driver (hsm0_ch0) and the 1 GbE port drivers,
# built in (issue #24, docs/plans/24.md S1).
SRC_URI += "file://xkmsd-node.cfg"
# watchdog.cfg: the hardware watchdog (wdog3, imx7ulp_wdt) systemd arms
# (issue #204).
SRC_URI += "file://watchdog.cfg"

# Reproducibility (#160, docs/platform-image/build.md, "Reproducibility
# status"): the kernel
# embeds its .config (CONFIG_IKCONFIG) as kernel/config_data.gz, compressed
# with the first `gzip` on PATH. kernel.bbclass stages gzip-native (pigz) only
# for do_deploy, so a first do_compile used the host's gzip and a rebuild used
# pigz: other compressed bytes, a shifted .rodata, another Image. Staging it
# from do_prepare_recipe_sysroot on makes every do_compile use the pinned pigz.
DEPENDS += "gzip-native"

# Reproducibility (#160, same section): the Vivante GPU driver embeds the
# build host's name ("%s built at %s"; drivers/mxc/gpu-viv/Kbuild sets
# `HOST := $(shell hostname)`, a container id here). A make command-line HOST
# overrides it; KBUILD_BUILD_HOST is the "oe-host" the version string uses.
EXTRA_OEMAKE += 'HOST="${KBUILD_BUILD_HOST}"'

# The board device tree of this image (#377, docs/plans/377.md slice 6).
# imx95-19x19-frdm-pro-trusted.dts includes the BSP's imx95-19x19-frdm-pro.dts
# and adds a no-map reservation over the secure window of
# secure-world/bsp.lock and the CMA pool's alloc-ranges above it.
# do_trusted_dts places it next to the board device tree with a plain
# "dtb-$(CONFIG_ARCH_MXC) +=" line in the freescale Makefile; the distro conf
# sets KERNEL_DEVICETREE to its dtb alone (docs/platform-image/build.md).
SRC_URI += "file://imx95-19x19-frdm-pro-trusted.dts"

do_trusted_dts() {
	dts=${S}/arch/arm64/boot/dts/freescale
	install -m 0644 ${UNPACKDIR}/imx95-19x19-frdm-pro-trusted.dts $dts/
	if ! grep -qxF 'dtb-$(CONFIG_ARCH_MXC) += imx95-19x19-frdm-pro-trusted.dtb' $dts/Makefile; then
		printf '%s\n' 'dtb-$(CONFIG_ARCH_MXC) += imx95-19x19-frdm-pro-trusted.dtb' >>$dts/Makefile
	fi
}
addtask trusted_dts after do_patch before do_configure

# The case-open switch (#26, docs/plans/26.md slice 13), opt-in.
# The overlay source is always named in SRC_URI: a local file, copied into the
# work directory with the others, no network. Nothing reads it there unless
# TRUSTED_IMX95_CASE_SWITCH = "1". Then do_case_switch_dts places it next to
# the board device trees with the kernel's own overlay rule (a "<name>-dtbs :="
# line in the freescale Makefile, applied with fdtoverlay at build time). The
# rule's base is this image's own board tree, imx95-19x19-frdm-pro-trusted.dtb
# of do_trusted_dts above, so the result keeps the secure-window reservation
# and the CMA change; imx95-19x19-frdm-pro-case-switch.dtb is built and
# deployed as a second device tree. Unset, the default, the task is not added and KERNEL_DEVICETREE
# is unchanged: nothing from the overlay is compiled, installed or deployed.
# Nothing selects the new file at boot: the board boots its own device tree
# either way.
TRUSTED_IMX95_CASE_SWITCH ??= ""
SRC_URI += "file://imx95-frdm-pro-case-switch.dtso"
KERNEL_DEVICETREE:append = "${@oe.utils.conditional('TRUSTED_IMX95_CASE_SWITCH', '1', ' freescale/imx95-19x19-frdm-pro-case-switch.dtb', '', d)}"

do_case_switch_dts() {
	dts=${S}/arch/arm64/boot/dts/freescale
	install -m 0644 ${UNPACKDIR}/imx95-frdm-pro-case-switch.dtso $dts/
	if ! grep -q '^imx95-19x19-frdm-pro-case-switch-dtbs :=' $dts/Makefile; then
		printf '%s\n' \
			'imx95-19x19-frdm-pro-case-switch-dtbs := imx95-19x19-frdm-pro-trusted.dtb imx95-frdm-pro-case-switch.dtbo' \
			'dtb-$(CONFIG_ARCH_MXC) += imx95-19x19-frdm-pro-case-switch.dtb' >>$dts/Makefile
	fi
}

python () {
    if d.getVar('TRUSTED_IMX95_CASE_SWITCH') == '1':
        bb.build.addtask('do_case_switch_dts', 'do_configure', 'do_patch', d)
}
