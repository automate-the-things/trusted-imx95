# Proposed, pending owner approval on #14 (hardening-survey section 10, Q1 (c)): applies
# the kernel hardening fragment. The recipe is meta-imx-bsp's linux-imx_6.18.bb,
# which accepts kernel-yocto fragments and rejects DELTA_KERNEL_DEFCONFIG
# (hardening-survey section 5). Parsed by bitbake; the kernel .config check
# with ftpm.cfg passes (docs/ftpm/build.md).
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"
# ftpm.cfg: the firmware TPM driver (SPEC row ftpm, issue #378; provisional).
# ima.cfg: IMA measurement only, no appraisal or EVM (issue #284 and its
# ima.md).
SRC_URI += "file://hardening.cfg file://ftpm.cfg file://ima.cfg"
# xkmsd-node.cfg: the enclave driver (hsm0_ch0) and the 1 GbE port drivers,
# built in (issue #24, docs/plans/24.md S1).
SRC_URI += "file://xkmsd-node.cfg"

# Reproducibility (#160, docs/platform-image/build.md, seventh run): the kernel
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
