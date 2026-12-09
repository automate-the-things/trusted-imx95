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
# bring-up. The production image already carries tpm2-tools through the
# fTPM EK provisioning package (recipes-security/ftpm), which needs it; the
# debug image also names it directly for bring-up.
IMAGE_INSTALL:append = " tpm2-tools"

# The development xkmsd profile (trusted-imx95-xkmsd-dev_1.0.bb,
# docs/platform-image/xkmsd.md): xkmsd enabled on software keys made on the
# device. Debug image only; the production image never names it
# (test/platform_image_xkmsd_test.sh).
IMAGE_INSTALL:append = " trusted-imx95-xkmsd-dev"

# Plan 204, slice 9 (docs/platform-image/build.md, "Reaching the debug
# image"): the debug image, and only it, is reached over ssh, key-only.
# OpenSSH's server (openssh-sshd), and root's authorized_keys from the key
# file local.conf names in TRUSTED_IMX95_DEBUG_SSH_PUBKEY (the
# trusted-imx95-debug-ssh-key recipe; unset, the build of this image stops
# naming the variable). No image feature that allows a password or an empty
# one is set. The production image installs no ssh server.
IMAGE_INSTALL:append = " openssh-sshd trusted-imx95-debug-ssh-key"

# Key-only login: password and keyboard-interactive login off, root by key
# only. The settings go first in each sshd configuration the image holds:
# sshd_config, and sshd_config_readonly, the one sshd reads on this read-only
# root (OE-core's read_only_rootfs_hook points /etc/default/ssh at it). sshd
# takes the first value of a keyword, so no later line changes them. Without
# sshd_config the build stops (docs/platform-image/build.md).
ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_sshd_key_only"
trusted_imx95_sshd_key_only () {
	cfg=${IMAGE_ROOTFS}${sysconfdir}/ssh/sshd_config
	[ -f "$cfg" ] || bbfatal "trusted-imx95-image-debug: no $cfg, so key-only ssh login cannot be set"
	for f in "$cfg" "${cfg}_readonly"; do
		[ -f "$f" ] || continue
		printf '%s\n' '# trusted-imx95-image-debug: key-only login, read first (docs/platform-image/build.md).' \
			'PermitRootLogin prohibit-password' \
			'PasswordAuthentication no' \
			'KbdInteractiveAuthentication no' >"$f.key-only"
		cat "$f" >>"$f.key-only"
		cat "$f.key-only" >"$f"
		rm -f "$f.key-only"
	done
}

# By the owner's decision the fTPM NV is in RPMB on production devices only (docs/ftpm/README.md). This
# image is for development boards and never holds production keys, so it
# refuses the rpmb selection of optee-ftpm-flags.inc.
python () {
    if d.getVar('TRUSTED_IMX95_FTPM_NV') == 'rpmb':
        raise bb.parse.SkipRecipe('the debug image is for development boards only: TRUSTED_IMX95_FTPM_NV = "rpmb" (production) is refused')
}
