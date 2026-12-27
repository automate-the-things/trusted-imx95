SUMMARY = "root's authorized_keys for the debug image (key-only ssh), from a key file outside the tree"
# Plan 204, slice 9 (docs/platform-image/build.md, "Reaching the debug image").
# The debug image, and only it, installs OpenSSH's server with password and
# keyboard-interactive login off and root login by key only
# (trusted-imx95-image-debug.bb). This recipe installs root's authorized_keys.
#
# No key is in the tree. A builder names a file outside it, holding one or
# more OpenSSH public keys, in local.conf:
#   TRUSTED_IMX95_DEBUG_SSH_PUBKEY = "<absolute path of a .pub file>"
# Unset, not an absolute path, inside the repository, or naming no readable
# file, the recipe skips itself at parse (SkipRecipe, not a fatal error, so a
# parse of the layer's other recipes and of both images goes on) and a build
# of the debug image, which names it, stops with the reason. do_install reads
# the file again and stops on a line that is not an OpenSSH public key.
#
# The production image does not name this recipe and installs no ssh server.
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

TRUSTED_IMX95_DEBUG_SSH_PUBKEY ??= ""

inherit allarch

python () {
    import os
    v = 'TRUSTED_IMX95_DEBUG_SSH_PUBKEY'
    path = d.getVar(v)
    if not path:
        raise bb.parse.SkipRecipe('%s is not set: the debug image has no authorised ssh key; set it in local.conf to a public key file outside the tree (docs/platform-image/build.md)' % v)
    if not os.path.isabs(path):
        raise bb.parse.SkipRecipe('%s = "%s" is not an absolute path' % (v, path))
    # The recipe is <repository>/platform-image/recipes-core/debug-ssh/: the
    # key file must not be in the repository.
    repo = os.path.realpath(os.path.join(os.path.dirname(d.getVar('FILE')), '..', '..', '..'))
    real = os.path.realpath(path)
    if real == repo or real.startswith(repo + os.sep):
        raise bb.parse.SkipRecipe('%s names a file inside the repository; the key file stays outside the tree' % v)
    if not os.path.isfile(real) or not os.access(real, os.R_OK):
        raise bb.parse.SkipRecipe('%s = "%s" names no readable file' % (v, path))
}

# A changed key file rebuilds the package.
do_install[file-checksums] += "${TRUSTED_IMX95_DEBUG_SSH_PUBKEY}:True"

do_install () {
	key="${TRUSTED_IMX95_DEBUG_SSH_PUBKEY}"
	[ -f "$key" ] && [ -r "$key" ] || bbfatal "TRUSTED_IMX95_DEBUG_SSH_PUBKEY = \"$key\" names no readable file"
	n=0
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in
		'' | '#'*) continue ;;
		'ssh-ed25519 '* | 'ssh-rsa '* | 'ecdsa-sha2-nistp256 '* | 'ecdsa-sha2-nistp384 '* | 'ecdsa-sha2-nistp521 '* | 'sk-ssh-ed25519@openssh.com '* | 'sk-ecdsa-sha2-nistp256@openssh.com '*)
			n=$(expr "$n" + 1) ;;
		*) bbfatal "TRUSTED_IMX95_DEBUG_SSH_PUBKEY ($key): a line that is not an OpenSSH public key (give the .pub file, never a private key, and no key options)" ;;
		esac
	done <"$key"
	[ "$n" -gt 0 ] || bbfatal "TRUSTED_IMX95_DEBUG_SSH_PUBKEY ($key): no public key in the file"
	install -d -m 0700 ${D}${ROOT_HOME}/.ssh
	install -m 0600 "$key" ${D}${ROOT_HOME}/.ssh/authorized_keys
}

FILES:${PN} = "${ROOT_HOME}/.ssh ${ROOT_HOME}/.ssh/authorized_keys"
