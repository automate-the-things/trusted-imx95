#!/usr/bin/env bash
# Offline checks of platform-image/ (provisional default, issue #14): the lock parses, every commit is 40 hex, the machine matches
# sm.lock, and the distro configuration names no signing step.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
FAILS=0

lock=$ROOT/platform-image/manifest.lock
distro=$ROOT/platform-image/conf/distro/trusted-imx95.conf

bad=0 n=0 commits=0 machine=
declare -A seen=()
while IFS= read -r line || [ -n "$line" ]; do
	case $line in '' | '#'*) continue ;; esac
	if [[ ! $line =~ ^([a-z0-9_]+)=(.+)$ ]]; then bad=$((bad + 1)); continue; fi
	k=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
	[ -z "${seen[$k]+x}" ] || bad=$((bad + 1))
	seen[$k]=$v
	n=$((n + 1))
	case $k in
	manifest_commit | layer_*_commit)
		commits=$((commits + 1))
		[[ $v =~ ^[0-9a-f]{40}$ ]] || bad=$((bad + 1))
		;;
	machine) machine=$v ;;
	esac
done <"$lock"

expect "lock parses, no duplicate key" test "$bad" -eq 0 -a "$n" -gt 0
expect "lock has the manifest and at least one layer commit" test "$commits" -gt 1
expect "manifest file named" test "${seen[manifest_file]:-}" = imx-6.18.37-2.1.0.xml
for k in "${!seen[@]}"; do
	if [[ $k =~ ^layer_(.+)_(repo|path|commit)$ ]]; then
		for f in repo path commit; do
			[ -n "${seen[layer_${BASH_REMATCH[1]}_$f]:-}" ] || { bad=$((bad + 1)); echo "missing $f of ${BASH_REMATCH[1]}"; }
		done
	fi
done
expect "every layer has a repo and a path" test "$bad" -eq 0

sm_machine_found=0
while IFS= read -r line; do
	case $line in '#'*"$machine"*) sm_machine_found=1 ;; esac
done <"$ROOT/system-manager/sm.lock"
expect "machine is set" test -n "$machine"
expect "machine matches the sm.lock comment" test "$sm_machine_found" -eq 1

signs=0 derives=0 fslreq=0 obsolete=0
while IFS= read -r line; do
	case $line in
	'#'*) ;;
	require*conf/distro/poky.conf) derives=1 ;;
	require*fsl-imx-*) fslreq=1 ;;
	*DISTRO_FEATURES_DEFAULT:* | *DISTRO_FEATURES_DEFAULT[\ =]* | *DISTRO_FEATURES_BACKFILL_CONSIDERED*) obsolete=1 ;;
	*[Ss][Ii][Gg][Nn]* | *[Cc][Ss][Tt]* | *spsdk* | *SPSDK* | *ahab* | *AHAB* | *fuse* | *rpmb*) signs=1 ;;
	esac
done <"$distro"
expect "distro requires poky's conf/distro/poky.conf" test "$derives" -eq 1
expect "distro does not require an fsl-imx-* distro (the release's fsl-imx-fb-minimal.conf sets the obsolete DISTRO_FEATURES_DEFAULT)" test "$fslreq" -eq 0
expect "distro sets neither DISTRO_FEATURES_DEFAULT nor DISTRO_FEATURES_BACKFILL_CONSIDERED (obsolete on wrynose)" test "$obsolete" -eq 0
expect "distro names no signing step" test "$signs" -eq 0

# The image recipes (provisional default, docs/platform-image/build.md).
img=$ROOT/platform-image/recipes-core/images/trusted-imx95-image.bb
dbg=$ROOT/platform-image/recipes-core/images/trusted-imx95-image-debug.bb
layer=$ROOT/platform-image/conf/layer.conf
banned='(debug-tweaks|allow-empty-password|allow-root-login|empty-root-password|package-management|tools-debug|bash|gdb|strace|imx-test)'

# matches FILE ERE: true when a line of FILE matches the ERE (whole word).
matches() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		[[ $l =~ (^|[^A-Za-z0-9_-])$2([^A-Za-z0-9_-]|$) ]] && return 0
	done <"$1"
	return 1
}
# noncomment FILE ERE: as matches, ignoring comment lines.
noncomment() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '#'*) continue ;; esac
		[[ $l =~ (^|[^A-Za-z0-9_-])$2([^A-Za-z0-9_-]|$) ]] && return 0
	done <"$1"
	return 1
}

expect "production image exists" test -f "$img"
expect "production image requires core-image-minimal" noncomment "$img" 'require[[:space:]]+.*core-image-minimal'
! noncomment "$img" '(fsl-image-[a-z0-9-]*|imx-image-[a-z0-9-]*)' && r=0 || r=1
expect "production image requires no fsl-image-* or imx-image-*" test "$r" -eq 0
expect "production image has read-only-rootfs" noncomment "$img" 'IMAGE_FEATURES[[:space:]]*\+?=.*read-only-rootfs'
! matches "$img" "$banned" && r=0 || r=1
expect "production image names no banned feature or package" test "$r" -eq 0
expect "debug image exists" test -f "$dbg"
expect "debug image requires the production image" noncomment "$dbg" 'require[[:space:]]+trusted-imx95-image\.bb'
expect "debug image names the banned features and packages" noncomment "$dbg" "$banned"
expect "debug image says it never holds production keys" matches "$dbg" 'NEVER holds production keys'
only=1
for f in "$ROOT"/platform-image/conf/layer.conf "$ROOT"/platform-image/conf/distro/*.conf \
	"$ROOT"/platform-image/conf/*.template "$img"; do
	! matches "$f" "$banned" || only=0
done
expect "the debug image is the only file naming the banned features" test "$only" -eq 1
expect "layer.conf has the BBFILES line" noncomment "$layer" 'BBFILES[[:space:]]*\+=.*recipes-\*/\*/\*\.bb'

# Root-login relaxations are in no image recipe, conf or template (comments aside).
# login_clean DIR: true when no non-comment line under DIR names one.
login_clean() {
	local f
	while IFS= read -r f; do
		noncomment "$f" '(debug-tweaks|empty-root-password|allow-empty-password|allow-root-login)' && return 1
	done <<EOF
$(find "$1" -type f)
EOF
	return 0
}
expect "no platform-image file relaxes root login" login_clean "$ROOT/platform-image"
expect "the debug image does not enable debug-tweaks" test "$(noncomment "$dbg" 'debug-tweaks' && echo yes || echo no)" = no
nt=$(mktemp -d)
trap 'rm -rf "$nt"' EXIT
cp -R "$ROOT/platform-image" "$nt/pi"
printf 'IMAGE_FEATURES += "debug-tweaks"\n' >>"$nt/pi/recipes-core/images/trusted-imx95-image-debug.bb"
expect "negative: debug-tweaks in the debug image is caught" test "$(login_clean "$nt/pi" && echo clean || echo caught)" = caught
rm -rf "$nt/pi"
cp -R "$ROOT/platform-image" "$nt/pi"
printf 'EXTRA_IMAGE_FEATURES += "empty-root-password"\n' >>"$nt/pi/conf/local.conf.template"
expect "negative: empty-root-password in a template is caught" test "$(login_clean "$nt/pi" && echo clean || echo caught)" = caught
rm -rf "$nt/pi"

# The ssh server (plan 204 slice 9; docs/platform-image/build.md, "Reaching the
# debug image"): the debug image, and only it, installs OpenSSH's server,
# key-only, with root's key from a file outside the tree.
sshd_re='(openssh|openssh-sshd|dropbear|ssh-server-openssh|ssh-server-dropbear|packagegroup-core-ssh-openssh|packagegroup-core-ssh-dropbear)'
# no_ssh_server FILE: true when no non-comment line of FILE names an ssh server.
no_ssh_server() { ! noncomment "$1" "$sshd_re"; }
# key_only FILE: true when the debug recipe FILE installs openssh-sshd and the
# authorised-key recipe, writes the three key-only settings first in the sshd
# configuration, and names no password login, dropbear or login relaxation.
key_only() {
	noncomment "$1" 'IMAGE_INSTALL:append[[:space:]]*=.*openssh-sshd' &&
		noncomment "$1" 'IMAGE_INSTALL:append[[:space:]]*=.*trusted-imx95-debug-ssh-key' &&
		noncomment "$1" 'ROOTFS_POSTPROCESS_COMMAND[[:space:]]*\+=[[:space:]]*"trusted_imx95_sshd_key_only"' &&
		noncomment "$1" "'PermitRootLogin prohibit-password'" &&
		noncomment "$1" "'PasswordAuthentication no'" &&
		noncomment "$1" "'KbdInteractiveAuthentication no'" &&
		! noncomment "$1" '(dropbear|ssh-server-dropbear|ssh-server-openssh|debug-tweaks|empty-root-password|allow-empty-password|allow-root-login|PasswordAuthentication[[:space:]]+yes|KbdInteractiveAuthentication[[:space:]]+yes|PermitRootLogin[[:space:]]+yes)'
}
only=1
for f in "$img" "$layer" "$ROOT"/platform-image/conf/distro/*.conf "$ROOT"/platform-image/conf/*.template; do
	no_ssh_server "$f" || only=0
done
expect "the production image, the distro and the templates name no ssh server" test "$only" -eq 1
expect "the debug image installs a key-only OpenSSH server" key_only "$dbg"
dk=$ROOT/platform-image/recipes-core/debug-ssh/trusted-imx95-debug-ssh-key_1.0.bb
expect "the authorised-key recipe exists" test -f "$dk"
expect "the authorised-key recipe has no key by default" noncomment "$dk" 'TRUSTED_IMX95_DEBUG_SSH_PUBKEY[[:space:]]*\?\?=[[:space:]]*""'
expect "the authorised-key recipe skips itself naming the variable" noncomment "$dk" "raise bb.parse.SkipRecipe\('%s is not set"
expect "the template names the key variable, commented out" matches "$ROOT/platform-image/conf/local.conf.template" '#TRUSTED_IMX95_DEBUG_SSH_PUBKEY'
! noncomment "$ROOT/platform-image/conf/local.conf.template" 'TRUSTED_IMX95_DEBUG_SSH_PUBKEY' && r=0 || r=1
expect "the template sets no key file" test "$r" -eq 0
keys=0
while IFS= read -r f; do
	matches "$f" '(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp[0-9]+|ssh-dss)[[:space:]]+AAAA' && keys=$((keys + 1))
done <<EOF
$(find "$ROOT/platform-image" -type f)
EOF
expect "no file of the layer holds an ssh public key" test "$keys" -eq 0
# Bitbake's shell parser raises NotImplementedError on arithmetic expansion,
# so a recipe, append, class, include or conf holding one fails the parse
# (the authorised-key recipe did, whenever the key was set). arith_files DIR:
# the bitbake-parsed files under DIR that hold one.
arith_files() {
	local f l
	while IFS= read -r f; do
		case $f in *.bb | *.bbappend | *.bbclass | *.inc | *.conf) ;; *) continue ;; esac
		while IFS= read -r l || [ -n "$l" ]; do
			# shellcheck disable=SC2016 # the literal text $((, not an expansion
			[[ $l == *'$(('* ]] && { printf '%s\n' "$f"; break; }
		done <"$f"
	done <<EOF
$(find "$1" -type f)
EOF
}
expect "no bitbake-parsed file of the layer uses shell arithmetic expansion" test -z "$(arith_files "$ROOT/platform-image")"
mkdir -p "$nt/arith"
cp "$dk" "$nt/arith/k.bb"
# shellcheck disable=SC2016 # the arithmetic is the text under test
printf '\tn=$((n + 1))\n' >>"$nt/arith/k.bb"
expect "negative: a recipe with shell arithmetic expansion is caught" test "$(arith_files "$nt/arith")" = "$nt/arith/k.bb"
cp "$img" "$nt/prod.bb"
printf 'IMAGE_INSTALL:append = " openssh-sshd"\n' >>"$nt/prod.bb"
expect "negative: a production recipe naming openssh-sshd is caught" test "$(no_ssh_server "$nt/prod.bb" && echo clean || echo caught)" = caught
cp "$img" "$nt/prod.bb"
printf 'IMAGE_FEATURES += "ssh-server-dropbear"\n' >>"$nt/prod.bb"
expect "negative: a production recipe with ssh-server-dropbear is caught" test "$(no_ssh_server "$nt/prod.bb" && echo clean || echo caught)" = caught
cp "$dbg" "$nt/dbg.bb"
printf 'IMAGE_FEATURES += "allow-empty-password"\n' >>"$nt/dbg.bb"
expect "negative: a debug recipe with a password feature is caught" test "$(key_only "$nt/dbg.bb" && echo ok || echo caught)" = caught
# The debug recipe without its PasswordAuthentication no line.
while IFS= read -r l || [ -n "$l" ]; do
	case $l in *"'PasswordAuthentication no'"*) continue ;; esac
	printf '%s\n' "$l"
done <"$dbg" >"$nt/dbg.bb"
expect "negative: a debug recipe without PasswordAuthentication no is caught" test "$(key_only "$nt/dbg.bb" && echo ok || echo caught)" = caught
cp "$dbg" "$nt/dbg.bb"
printf "\t\t'PasswordAuthentication yes'\n" >>"$nt/dbg.bb"
expect "negative: a debug recipe with PasswordAuthentication yes is caught" test "$(key_only "$nt/dbg.bb" && echo ok || echo caught)" = caught
rm -f "$nt/prod.bb" "$nt/dbg.bb"

# The templates agree with the lock and the distro (POSIX sed on the copies).
localt=$ROOT/platform-image/conf/local.conf.template
bblt=$ROOT/platform-image/conf/bblayers.conf.template
# conf_val FILE KEY: the quoted value BitBake gives KEY after the whole file:
# the last `=` or `:=` wins; else the first `?=` (a later `?=` finds it set);
# else the first `??=` (the weakest). Fails when KEY is never assigned.
conf_val() {
	local l strong='' soft='' weak='' hs=0 hf=0 hw=0 op v
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '#'*) continue ;; esac
		if [[ $l =~ ^$2[[:space:]]*(\?\?=|\?=|:=|=)[[:space:]]*\"([^\"]*)\" ]]; then
			op=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
			case $op in
			'=' | ':=') strong=$v hs=1 ;;
			'?=') [ "$hf" -eq 1 ] || { soft=$v hf=1; } ;;
			'??=') [ "$hw" -eq 1 ] || { weak=$v hw=1; } ;;
			esac
		fi
	done <"$1"
	if [ "$hs" -eq 1 ]; then printf '%s\n' "$strong"
	elif [ "$hf" -eq 1 ]; then printf '%s\n' "$soft"
	elif [ "$hw" -eq 1 ]; then printf '%s\n' "$weak"
	else return 1; fi
}
# check_local LOCAL DISTRODIR: MACHINE is the lock's, DISTRO names an existing distro conf.
check_local() {
	local m d
	m=$(conf_val "$1" MACHINE) || return 1
	[ -n "$machine" ] && [ "$m" = "$machine" ] || return 1
	d=$(conf_val "$1" DISTRO) || return 1
	[ -n "$d" ] && [ -f "$2/$d.conf" ]
}
# The layers the image lists, as full paths under the fetch directory. Each is
# a pinned path or lies inside one.
expected_layers=' sources/openembedded-core/meta sources/meta-openembedded/meta-oe sources/meta-openembedded/meta-python sources/meta-openembedded/meta-perl sources/meta-openembedded/meta-multimedia sources/meta-openembedded/meta-networking sources/meta-openembedded/meta-filesystems sources/meta-yocto/meta-poky sources/meta-arm/meta-arm sources/meta-arm/meta-arm-toolchain sources/meta-freescale sources/meta-freescale-3rdparty sources/meta-freescale-distro sources/meta-imx/meta-imx-bsp sources/meta-security/meta-tpm sources/meta-imx/meta-imx-sdk '
# Pinned paths that are not listed in BBLAYERS, and why:
#   sources/bitbake                 not a layer: the BitBake tool itself
#   sources/base                    not a layer: fsl-community-bsp-base, the setup scripts
#   sources/meta-clang, meta-freescale-ml, meta-qt6, meta-browser, meta-security,
#   meta-timesys, meta-virtualization, meta-nxp-connectivity, meta-nxp-demo-experience
#                                   optional, not in LAYERDEPENDS of meta-imx-bsp/meta-imx-sdk
#                                   (a claim from the manifest's layer set; this offline
#                                   test does not read the pinned conf/layer.conf files.
#                                   The build-host check is scripts/platform-image-layer-check.sh
#                                   (make platform-image-layer-check) on a fetched tree: it
#                                   checks LAYERDEPENDS and LAYERSERIES_COMPAT of the
#                                   listed layers, not that the optional ones are unneeded.
#                                   Run on the tree make platform-image-fetch
#                                   checked out (2026-11-24): OK, 16 layers, series wrynose.)
# sources/meta-yocto is not exempt: its meta-poky sublayer is listed.
notlisted=' sources/bitbake sources/base sources/meta-clang sources/meta-freescale-ml sources/meta-qt6 sources/meta-browser sources/meta-security sources/meta-timesys sources/meta-virtualization sources/meta-nxp-connectivity sources/meta-nxp-demo-experience '
# check_layers BBLAYERS: the listed set is exactly expected_layers (full paths),
# each inside a pinned path; every pinned path is the root of a listed layer or
# exempt; the repo's platform-image layer is listed.
check_layers() {
	local l p q k listed=' ' pinned=' ' repo=0 ok
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '#'*) continue ;; esac
		if [[ $l =~ \#\#FETCH_DIR\#\#/(sources/[A-Za-z0-9._/-]+) ]]; then
			p=${BASH_REMATCH[1]}
			listed="$listed${p%/} "
		fi
		[[ $l =~ ^[[:space:]]*\#\#REPO_DIR\#\#/platform-image[[:space:]]*\\?$ ]] && repo=1
	done <"$1"
	[ "$repo" -eq 1 ] || return 1
	[ "$listed" != ' ' ] || return 1
	for k in "${!seen[@]}"; do
		[[ $k =~ ^layer_.+_path$ ]] && pinned="$pinned${seen[$k]} "
	done
	for p in $listed; do
		case $expected_layers in *" $p "*) ;; *) return 1 ;; esac
		ok=0
		for q in $pinned; do
			case $p in "$q" | "$q"/*) ok=1 ;; esac
		done
		[ "$ok" -eq 1 ] || return 1
	done
	for p in $expected_layers; do
		case $listed in *" $p "*) ;; *) return 1 ;; esac
	done
	for q in $pinned; do
		case $notlisted in *" $q "*) continue ;; esac
		ok=0
		for p in $listed; do
			case $p in "$q" | "$q"/*) ok=1 ;; esac
		done
		[ "$ok" -eq 1 ] || return 1
	done
	return 0
}
# check_distro FILE: keeps its base require/include and the last effective
# INIT_MANAGER is systemd.
check_distro() {
	local l base=0
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'#'*) continue ;;
		require[[:space:]]* | include[[:space:]]*) base=1 ;;
		esac
	done <"$1"
	[ "$base" -eq 1 ] && [ "$(conf_val "$1" INIT_MANAGER || true)" = systemd ]
}
# check_target RECIPEDIR NAME FILE...: the recipe exists and every FILE names it.
check_target() {
	local d=$1 t=$2 f
	shift 2
	[ -f "$d/$t.bb" ] || return 1
	for f in "$@"; do matches "$f" "$t" || return 1; done
}
# neg DESC CMD...: the check must fail.
neg() {
	local d=$1 r=0
	shift
	"$@" && r=1
	expect "negative: $d" test "$r" -eq 0
}

# Finding 1 of docs/platform-image/real-build-checks.md: the
# production recipe clears the setuid and setgid bits of the fifteen files real builds carry
# in a rootfs post-process step, which fails the build when a listed path is missing or keeps
# a bit; the audit's allow-list stays empty. suid_cleared RECIPE: the step is hooked, defined
# with chmod ug-s and bbfatal, and the list holds exactly the fifteen paths: the seven of
# finding 1 and the eight setuid tools of shadow, which useradd.bbclass makes a dependency.
suid_paths='/usr/bin/busybox.suid /usr/bin/mount.util-linux /usr/bin/umount.util-linux /usr/bin/newgrp.shadow /usr/bin/su.shadow /usr/libexec/dbus-daemon-launch-helper /usr/sbin/unix_chkpwd'
suid_paths+=' /usr/bin/chage /usr/bin/chfn.shadow /usr/bin/chsh.shadow /usr/bin/expiry /usr/bin/gpasswd /usr/bin/newgidmap /usr/bin/newuidmap /usr/bin/passwd.shadow'
suid_cleared() {
	local l t p hook=0 fn=0 inlist=0 n=0 chm=0 fatal=0 want
	local -A listed=()
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '#'*) continue ;; esac
		[[ $l =~ ^ROOTFS_POSTPROCESS_COMMAND[[:space:]]*\+=[[:space:]]*\"[[:space:]]*trusted_imx95_clear_suid[[:space:]]*\"[[:space:]]*$ ]] && hook=1
		[[ $l =~ ^trusted_imx95_clear_suid\(\)[[:space:]]*\{ ]] && fn=1
		[[ $l =~ chmod[[:space:]]+ug-s[[:space:]] ]] && chm=1
		[[ $l =~ bbfatal ]] && fatal=$((fatal + 1))
		if [[ $l =~ ^TRUSTED_IMX95_SUID_CLEAR[[:space:]]*=[[:space:]]*\"\\$ ]]; then
			inlist=1
			continue
		fi
		[ "$inlist" -eq 1 ] || continue
		t=${l%\\}
		t=${t//[[:space:]]/}
		if [ "$t" = '"' ]; then
			inlist=0
			continue
		fi
		listed[$t]=1
		n=$((n + 1))
	done <"$1"
	[ "$hook" -eq 1 ] && [ "$fn" -eq 1 ] && [ "$chm" -eq 1 ] && [ "$fatal" -ge 2 ] || return 1
	want=0
	for p in $suid_paths; do
		[ -n "${listed[$p]:-}" ] || return 1
		want=$((want + 1))
	done
	[ "$n" -eq "$want" ]
}
expect "the production recipe clears the setuid and setgid bits of the fifteen files" suid_cleared "$img"
expect "the debug image requires the production recipe, so the same step runs there" noncomment "$dbg" 'require trusted-imx95-image\.bb'
sed '/^ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_clear_suid"/d' "$img" >"$nt/img.nohook"
neg "a recipe without the post-process step is caught" suid_cleared "$nt/img.nohook"
sed '/^    \/usr\/bin\/su\.shadow \\$/d' "$img" >"$nt/img.nosu"
neg "a recipe whose list leaves out su.shadow is caught" suid_cleared "$nt/img.nosu"
sed '/^    \/usr\/bin\/passwd\.shadow \\$/d' "$img" >"$nt/img.nopasswd"
neg "a recipe whose list leaves out passwd.shadow is caught" suid_cleared "$nt/img.nopasswd"
sed 's/chmod ug-s/chmod u-s/' "$img" >"$nt/img.ukeepsg"
neg "a recipe that clears only the setuid bit is caught" suid_cleared "$nt/img.ukeepsg"

# The image build fails on any setuid or setgid file left in the rootfs, not
# only on the fifteen listed paths. suid_none RECIPE: trusted_imx95_no_suid() is
# defined, finds every non-directory with the setuid or the setgid bit and calls
# bbfatal, and its post-process line comes after the clear step's line.
suid_none() {
	local l n=0 infn=0 fn=0 findok=0 fatal=0 clear=0 hook=0
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		case $l in '#'*) continue ;; esac
		if [[ $l =~ ^trusted_imx95_no_suid\(\)[[:space:]]*\{ ]]; then
			fn=1
			infn=1
			continue
		fi
		if [ "$infn" -eq 1 ]; then
			if [ "$l" = '}' ]; then
				infn=0
				continue
			fi
			# shellcheck disable=SC2016 # the recipe's text, not an expansion
			[[ $l == *'find "${IMAGE_ROOTFS}" -xdev ! -type d \( -perm -4000 -o -perm -2000 \)'* ]] && findok=1
			[[ $l =~ bbfatal ]] && fatal=1
		fi
		[[ $l =~ ^ROOTFS_POSTPROCESS_COMMAND[[:space:]]*\+=[[:space:]]*\"[[:space:]]*trusted_imx95_clear_suid[[:space:]]*\"[[:space:]]*$ ]] && clear=$n
		[[ $l =~ ^ROOTFS_POSTPROCESS_COMMAND[[:space:]]*\+=[[:space:]]*\"[[:space:]]*trusted_imx95_no_suid[[:space:]]*\"[[:space:]]*$ ]] && hook=$n
	done <"$1"
	[ "$fn" -eq 1 ] && [ "$findok" -eq 1 ] && [ "$fatal" -eq 1 ] && [ "$clear" -gt 0 ] && [ "$hook" -gt "$clear" ]
}
expect "the production recipe fails the build on any setuid or setgid file in the rootfs" suid_none "$img"
sed '/^ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_no_suid"/d' "$img" >"$nt/img.nonone"
neg "a recipe without the no-setuid post-process step is caught" suid_none "$nt/img.nonone"
while IFS= read -r l || [ -n "$l" ]; do
	case $l in
	'ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_no_suid"') continue ;;
	'ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_clear_suid"') printf '%s\n' 'ROOTFS_POSTPROCESS_COMMAND += "trusted_imx95_no_suid"' ;;
	esac
	printf '%s\n' "$l"
done <"$img" >"$nt/img.noneearly"
neg "a recipe that runs the no-setuid step before the clear step is caught" suid_none "$nt/img.noneearly"
sed 's/ -o -perm -2000//' "$img" >"$nt/img.nonesg"
neg "a recipe whose no-setuid step misses setgid files is caught" suid_none "$nt/img.nonesg"

# The step itself, run on fixture rootfs trees with a bbfatal stub, as bitbake
# runs it (set -e). nosuid_check DIR pass|fail [PATH]: fail also needs PATH,
# relative to the rootfs, in the message.
nosuid_fn=$(sed -n '/^trusted_imx95_no_suid() {$/,/^}$/p' "$img")
expect "the no-setuid step's function body is found in the recipe" test -n "$nosuid_fn"
nosuid_check() {
	local out rc=0
	out=$(IMAGE_ROOTFS=$1 bash -c 'set -e
bbfatal() { printf "%s\n" "$*"; exit 1; }
'"$nosuid_fn"'
trusted_imx95_no_suid' 2>&1) || rc=$?
	if [ "$2" = pass ]; then
		[ "$rc" -eq 0 ]
	else
		[ "$rc" -ne 0 ] && [[ $out == *" $3"* ]] && [[ $out != *"$1"* ]] && [[ $out == *trusted_imx95_no_suid* ]]
	fi
}
for d in clean suid sgid sgdir; do
	mkdir -p "$nt/rfs-$d/usr/bin" "$nt/rfs-$d/var/mail"
	printf 'x\n' >"$nt/rfs-$d/usr/bin/tool"
	chmod 755 "$nt/rfs-$d/usr/bin/tool"
done
printf 'x\n' >"$nt/rfs-suid/usr/bin/extra-su"
chmod 755 "$nt/rfs-suid/usr/bin/extra-su"
chmod u+s "$nt/rfs-suid/usr/bin/extra-su"
printf 'x\n' >"$nt/rfs-sgid/usr/bin/extra-sg"
chmod 755 "$nt/rfs-sgid/usr/bin/extra-sg"
chmod g+s "$nt/rfs-sgid/usr/bin/extra-sg"
chmod g+s "$nt/rfs-sgdir/var/mail"
expect "the fixture files carry their setuid and setgid bits" test -u "$nt/rfs-suid/usr/bin/extra-su" -a -g "$nt/rfs-sgid/usr/bin/extra-sg" -a -g "$nt/rfs-sgdir/var/mail"
expect "a rootfs with no setuid or setgid file passes the no-setuid step" nosuid_check "$nt/rfs-clean" pass
expect "a setuid file fails the no-setuid step, which names it" nosuid_check "$nt/rfs-suid" fail /usr/bin/extra-su
expect "a setgid file fails the no-setuid step, which names it" nosuid_check "$nt/rfs-sgid" fail /usr/bin/extra-sg
expect "a setgid directory alone passes the no-setuid step" nosuid_check "$nt/rfs-sgdir" pass
# nosuid_whole FN DIR PATH PART: the step body FN fails on DIR, and its message
# has a line that is PATH whole and none that is PART alone (one path per line).
nosuid_whole() {
	local out rc=0
	out=$(IMAGE_ROOTFS=$2 bash -c 'set -e
bbfatal() { printf "%s\n" "$*"; exit 1; }
'"$1"'
trusted_imx95_no_suid' 2>&1) || rc=$?
	local nl=$'\n'
	[ "$rc" -ne 0 ] && [[ $out == *trusted_imx95_no_suid* ]] && [[ $out != *"$2"* ]] &&
		[[ "$nl$out$nl" == *"$nl $3$nl"* ]] && [[ "$nl$out$nl" != *"$nl $4$nl"* ]]
}
mkdir -p "$nt/rfs-space/sub"
printf 'x\n' >"$nt/rfs-space/sub/a b"
chmod 4755 "$nt/rfs-space/sub/a b"
expect "the fixture file with a space in its name carries its setuid bit" test -u "$nt/rfs-space/sub/a b"
expect "a setuid file named with a space fails the no-setuid step, which names it whole" nosuid_whole "$nosuid_fn" "$nt/rfs-space" "/sub/a b" /sub/a
# A find fault fails the step. nosuid_fault FN DIR [STUBDIR]: run the step body
# FN on DIR, STUBDIR first on PATH; it must exit non-zero with the find-failure
# message, not a setuid list. No mode-000 tree, so the cases hold under any uid.
nosuid_fault() {
	local out rc=0
	out=$(PATH=${3:+$3:}$PATH IMAGE_ROOTFS=$2 bash -c 'set -e
bbfatal() { printf "%s\n" "$*"; exit 1; }
'"$1"'
trusted_imx95_no_suid' 2>&1) || rc=$?
	[ "$rc" -ne 0 ] && [[ $out == *"trusted_imx95_no_suid: find failed in the rootfs"* ]] &&
		[[ $out != *"setuid or setgid files in the rootfs"* ]]
}
mkdir -p "$nt/findstub"
cat >"$nt/findstub/find" <<'EOF'
#!/bin/sh
printf '%s\n' "$IMAGE_ROOTFS/usr/bin/fake-su"
exit 2
EOF
chmod 755 "$nt/findstub/find"
expect "a rootfs path that does not exist fails the no-setuid step as a find fault" nosuid_fault "$nosuid_fn" "$nt/rfs-missing"
expect "a find that prints a path and exits 2 fails the no-setuid step as a find fault" nosuid_fault "$nosuid_fn" "$nt/rfs-clean" "$nt/findstub"
nosuid_nofault=${nosuid_fn/ || bbfatal \"trusted_imx95_no_suid: find failed in the rootfs\"/}
expect "the step body without its find-failure bbfatal differs from the recipe's" test "$nosuid_nofault" != "$nosuid_fn"
neg "a no-setuid step without its find-failure bbfatal is caught" nosuid_fault "$nosuid_nofault" "$nt/rfs-missing"
export LC_ALL=C
expect "local.conf.template MACHINE is the lock's machine" check_local "$localt" "$ROOT/platform-image/conf/distro"
sed 's/^MACHINE = .*/MACHINE = "other-machine"/' "$localt" >"$nt/local.machine"
neg "a changed MACHINE is caught" check_local "$nt/local.machine" "$ROOT/platform-image/conf/distro"
sed 's/^DISTRO = .*/DISTRO = "no-such-distro"/' "$localt" >"$nt/local.distro"
neg "a DISTRO with no conf file is caught" check_local "$nt/local.distro" "$ROOT/platform-image/conf/distro"
expect "bblayers.conf.template lists the pinned layers and only those" check_layers "$bblt"
sed '/sources\/meta-freescale-distro/d' "$bblt" >"$nt/bbl.removed"
neg "a removed layer entry is caught" check_layers "$nt/bbl.removed"
sed 's|^\(  ##FETCH_DIR##/sources/meta-arm/meta-arm \\\)$|\1\
  ##FETCH_DIR##/sources/meta-unpinned \\|' "$bblt" >"$nt/bbl.extra"
neg "an unpinned layer entry is caught" check_layers "$nt/bbl.extra"
sed '/sources\/meta-imx\/meta-imx-sdk/d' "$bblt" >"$nt/bbl.nosdk"
neg "a removed meta-imx-sdk entry is caught while meta-imx-bsp stays" check_layers "$nt/bbl.nosdk"
sed '/sources\/meta-yocto\/meta-poky/d' "$bblt" >"$nt/bbl.nopoky"
neg "a removed meta-poky entry is caught" check_layers "$nt/bbl.nopoky"
sed '/##REPO_DIR##\/platform-image/d' "$bblt" >"$nt/bbl.norepo"
neg "a removed ##REPO_DIR##/platform-image entry is caught" check_layers "$nt/bbl.norepo"
sed 's|##FETCH_DIR##/sources/meta-imx/meta-imx-sdk|##FETCH_DIR##/sources/meta-imx/meta-other|' "$bblt" >"$nt/bbl.other"
neg "a sibling path under a pinned layer is caught" check_layers "$nt/bbl.other"
# BitBake semantics: a later assignment wins over an earlier one.
conf_val_is() { [ "$(conf_val "$1" "$2" || echo none)" = "$3" ]; }
cp "$localt" "$nt/local.append.machine"
printf 'MACHINE = "other"\n' >>"$nt/local.append.machine"
neg "an appended MACHINE = other is caught" check_local "$nt/local.append.machine" "$ROOT/platform-image/conf/distro"
cp "$localt" "$nt/local.append.distro"
printf 'DISTRO = "other"\n' >>"$nt/local.append.distro"
neg "an appended DISTRO = other is caught" check_local "$nt/local.append.distro" "$ROOT/platform-image/conf/distro"
cp "$distro" "$nt/distro.append.init"
printf 'INIT_MANAGER = "sysvinit"\n' >>"$nt/distro.append.init"
neg "an appended INIT_MANAGER = sysvinit is caught" check_distro "$nt/distro.append.init"
printf 'A = "1"\nA ?= "2"\nA = "3"\nB ??= "w"\nB ?= "s"\nC ??= "w"\nC = "x"\nD = "1"\nD := "2"\n' >"$nt/sem.conf"
expect "conf_val: a later = wins over an earlier one" conf_val_is "$nt/sem.conf" A 3
expect "conf_val: ?= beats ??= whatever the order" conf_val_is "$nt/sem.conf" B s
expect "conf_val: = beats ??=" conf_val_is "$nt/sem.conf" C x
expect "conf_val: a later := wins over =" conf_val_is "$nt/sem.conf" D 2
printf 'M = "1"\nM ?= "2"\n' >"$nt/sem2.conf"
expect "conf_val: a later ?= does not override a set value" conf_val_is "$nt/sem2.conf" M 1
expect "the distro keeps its base require and selects systemd" check_distro "$distro"
sed '/^require /d' "$distro" >"$nt/distro.norequire"
neg "a dropped require is caught" check_distro "$nt/distro.norequire"
sed '/^INIT_MANAGER/d' "$distro" >"$nt/distro.nosystemd"
neg "a dropped INIT_MANAGER is caught" check_distro "$nt/distro.nosystemd"
imgdir=$ROOT/platform-image/recipes-core/images
for t in trusted-imx95-image trusted-imx95-image-debug; do
	expect "image target $t is a recipe named by the Makefile and the docs" \
		check_target "$imgdir" "$t" "$ROOT/Makefile" "$ROOT/docs/platform-image/build.md"
	sed "s/$t/$t-renamed/g" "$ROOT/Makefile" >"$nt/Makefile.renamed"
	neg "a Makefile naming $t differently is caught" check_target "$imgdir" "$t" "$nt/Makefile.renamed"
done

# No file of ours overrides Yocto's reproducible or SBOM defaults (docs/platform-image/build.md, "Reproducibility status").
ovr=0
for f in "$ROOT"/platform-image/conf/layer.conf "$ROOT"/platform-image/conf/distro/*.conf \
	"$ROOT"/platform-image/conf/*.template "$img" "$dbg"; do
	noncomment "$f" '(SOURCE_DATE_EPOCH|REPRODUCIBLE_TIMESTAMP_ROOTFS)' && ovr=1
	noncomment "$f" 'INHERIT_DISTRO[^#]*(:remove|-=)[^#]*create-spdx' && ovr=1
	noncomment "$f" 'INHERIT:remove[^#]*create-spdx' && ovr=1
done
expect "no platform-image file overrides the epoch, the rootfs timestamp or create-spdx" test "$ovr" -eq 0

# Every assignment is preceded by a comment that cites docs/platform-image/build.md or another path ending .md, a page
# under https://docs.yoctoproject.org/ or a class of a layer manifest.lock pins (meta-x/classes/y.bbclass), or that says
# MISSING.
class_re='(^|[^A-Za-z0-9_/-])(meta-[a-z0-9-]+)/([a-z0-9-]+/)*classes[a-z-]*/[A-Za-z0-9_-]+\.bbclass'
cites() { # comment line: does it name a source or say MISSING
	case $1 in *.md* | *MISSING* | *https://docs.yoctoproject.org/[a-z0-9]*) return 0 ;; esac
	[[ $1 =~ $class_re ]] || return 1
	local name=${BASH_REMATCH[2]//-/_}
	[ -n "${seen[layer_${name}_commit]:-}" ]
}
assign_re='^[A-Za-z_][A-Za-z0-9_.:-]*[[:space:]]*[?:+.]*='
uncited_count() { # file: how many assignments lack a citing comment above them
	local l cited=0 uncited=0 prev=
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'#'*)
			if cites "$l"; then cited=1; fi
			prev=c
			continue
			;;
		'' | require* | inherit*) cited=0 prev= ; continue ;;
		esac
		if [[ $l =~ $assign_re ]]; then
			{ [ "$prev" = c ] && [ "$cited" -eq 1 ]; } || uncited=$((uncited + 1))
		fi
		cited=0 prev=
	done <"$1"
	echo "$uncited"
}
for f in "$img" "$dbg" "$distro"; do
	expect "every assignment in ${f##*/} cites a design note, a Yocto page, a pinned class or MISSING" test "$(uncited_count "$f")" -eq 0
done
uf=$(mktemp)
printf '# a comment that cites nothing\nFOO = "bar"\n' >"$uf"
neg "an assignment whose comment cites nothing is refused" test "$(uncited_count "$uf")" -eq 0
printf '# docs/platform-image/build.md: the reason\nFOO = "bar"\n' >"$uf"
expect "an assignment whose comment cites a docs/ path is accepted" test "$(uncited_count "$uf")" -eq 0
printf '# https://docs.yoctoproject.org/6.0/ref-manual/variables.html#term-FOO\nFOO = "bar"\n' >"$uf"
expect "an assignment whose comment cites a Yocto documentation page is accepted" test "$(uncited_count "$uf")" -eq 0
printf '# meta-virtualization/classes/foo.bbclass at the pinned commit\nFOO = "bar"\n' >"$uf"
expect "an assignment whose comment cites a class of a pinned layer is accepted" test "$(uncited_count "$uf")" -eq 0
printf '# meta-nosuch/classes/foo.bbclass\nFOO = "bar"\n' >"$uf"
neg "an assignment whose comment cites a class of a layer with no pin is refused" test "$(uncited_count "$uf")" -eq 0

# The six settings the distro takes from the Yocto documentation and the layers' own files, as whole lines.
settings=('DISTROOVERRIDES = "fsl"' 'DEFAULTTUNE:mx95-nxp-bsp ?= "armv8-2a-crypto"'
	'DISTRO_FEATURES:append = " pam"' 'SKIP_META_SECURITY_SANITY_CHECK = "1"'
	'SKIP_META_TPM_SANITY_CHECK = "1"' 'SKIP_META_VIRT_SANITY_CHECK = "1"')
# check_settings FILE: each line of settings is there exactly once, and no other line starts with its name as written
# there (override suffix included) followed by a space, a colon or an operator. Other spellings are not looked for.
check_settings() {
	local want l key n
	for want in "${settings[@]}"; do
		key=${want%% *} n=0
		while IFS= read -r l || [ -n "$l" ]; do
			case $l in
			"$want") n=$((n + 1)) ;;
			"$key"[\ :?+.=]*) return 1 ;;
			esac
		done <"$1"
		[ "$n" -eq 1 ] || return 1
	done
}
expect "the distro sets the six documented settings to their values" check_settings "$distro"
for want in "${settings[@]}"; do
	key=${want%% *} other="${want%%\"*}\"other\"" was=0 now=0
	while IFS= read -r l || [ -n "$l" ]; do
		if [ "$l" = "$want" ]; then l=$other; fi
		printf '%s\n' "$l"
	done <"$distro" >"$uf"
	while IFS= read -r l; do
		case $l in "$want") was=$((was + 1)) ;; "$other") now=$((now + 1)) ;; esac
	done <"$uf"
	expect "the copy has another value of $key" test "$was" -eq 0 -a "$now" -eq 1
	neg "a changed $key is caught" check_settings "$uf"
done

no_vendor_base() { # file: no comment names the vendor's base distro file
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '#'*fsl-imx-base.inc*) return 1 ;; esac
	done <"$1"
}
expect "no comment of the distro names fsl-imx-base.inc" no_vendor_base "$distro"
{ cat "$distro"; printf '# from fsl-imx-base.inc\n'; } >"$uf"
neg "a comment that names fsl-imx-base.inc is caught" no_vendor_base "$uf"
rm -f "$uf"

# scripts/platform-image-fetch.sh against a local file:// stub, no network.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp" "$nt"' EXIT
git init -q "$tmp/src"
git -C "$tmp/src" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
	commit -q --allow-empty -m stub
good=$(git -C "$tmp/src" rev-parse HEAD)
mklock() { # commit file
	printf 'layer_stub_repo=file://%s/src\nlayer_stub_path=sources/stub\nlayer_stub_commit=%s\n' "$tmp" "$1" >"$2"
}
mklock "$good" "$tmp/good.lock"
mklock aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$tmp/bad.lock"

rc=0
out=$("$ROOT/scripts/platform-image-fetch.sh" "$tmp/good.lock" "$tmp/out-good" 2>&1) || rc=$?
expect "fetch: a matching commit passes" test "$rc" -eq 0
expect "fetch: the layer is checked out at the pin" test "$(git -C "$tmp/out-good/sources/stub" rev-parse HEAD)" = "$good"
expect "fetch: it reports OK" test "${out##*OK*}" != "$out"

rc=0
out=$("$ROOT/scripts/platform-image-fetch.sh" "$tmp/bad.lock" "$tmp/out-bad" 2>&1) || rc=$?
expect "fetch: a differing commit fails" test "$rc" -ne 0
expect "fetch: the failure names the layer" test "${out##*layer stub*}" != "$out"

# The "checked out X, the lock pins Y" branch: the lock pins an annotated tag
# object, checkout peels it to the commit, so HEAD differs from the pin.
git -C "$tmp/src" -c user.name=t -c user.email=t@example.invalid -c tag.gpgsign=false \
	tag -a -m stub stub-tag "$good"
tagobj=$(git -C "$tmp/src" rev-parse stub-tag)
expect "stub tag object differs from its commit" test "$tagobj" != "$good"
mklock "$tagobj" "$tmp/tag.lock"
rc=0
out=$("$ROOT/scripts/platform-image-fetch.sh" "$tmp/tag.lock" "$tmp/out-tag" 2>&1) || rc=$?
expect "fetch: a tag object pin fails" test "$rc" -ne 0
expect "fetch: it says checked out <commit>, the lock pins <tag object>" \
	test "${out##*"checked out $good, the lock pins $tagobj"*}" != "$out"

rc=0
inside="$ROOT/.inside-clone.$$.$RANDOM" # an absent path; nothing is created or removed
[ ! -e "$inside" ] || { echo "FAIL: $inside exists" >&2; exit 1; }
out=$("$ROOT/scripts/platform-image-fetch.sh" "$tmp/good.lock" "$inside" 2>&1) || rc=$?
expect "fetch: a directory inside the clone is refused" test "$rc" -ne 0
expect "fetch: it says the directory is inside this clone" \
	test "${out##*"is inside this clone"*}" != "$out"
expect "fetch: the refused path was not created" test ! -e "$inside"

# A locally modified layer is refused on a re-fetch.
mkdir -p "$tmp/src/recipes"
printf 'A = "1"\n' >"$tmp/src/recipes/r.bb"
git -C "$tmp/src" add recipes/r.bb
git -C "$tmp/src" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
	commit -q -m recipe
rec=$(git -C "$tmp/src" rev-parse HEAD)
mklock "$rec" "$tmp/rec.lock"
tl="$tmp/out-dirty"
fetch_rc() { # prints the exit status of a fetch into the temp layer root
	local r=0
	"$ROOT/scripts/platform-image-fetch.sh" "$tmp/rec.lock" "$tl" >"$tmp/fetch.out" 2>&1 || r=$?
	echo "$r"
}
expect "fetch: first fetch of the recipe layer passes" test "$(fetch_rc)" -eq 0
expect "fetch: a clean re-fetch passes" test "$(fetch_rc)" -eq 0
layer="$tl/sources/stub"

printf 'A = "2"\n' >"$layer/recipes/r.bb"
expect "fetch: an unstaged edit to a tracked recipe fails" test "$(fetch_rc)" -ne 0
expect "fetch: the dirty failure names the layer" grep -q 'layer stub: .* is not clean' "$tmp/fetch.out"
git -C "$layer" add recipes/r.bb
expect "fetch: a staged edit to a tracked recipe fails" test "$(fetch_rc)" -ne 0
git -C "$layer" reset -q --hard
expect "fetch: a clean re-fetch passes after the edit is removed" test "$(fetch_rc)" -eq 0

printf 'x\n' >"$layer/recipes/extra.bbappend"
expect "fetch: an untracked .bbappend fails" test "$(fetch_rc)" -ne 0
rm -f "$layer/recipes/extra.bbappend"
expect "fetch: a clean re-fetch passes after the file is removed" test "$(fetch_rc)" -eq 0

printf '*.bbappend\n' >"$layer/.git/info/exclude"
printf 'x\n' >"$layer/ignored.bbappend"
expect "fetch: an ignored .bbappend fails" test "$(fetch_rc)" -ne 0

# Incomplete layer records: a good layer plus one broken one, so the old
# commit-keyed discovery (which skipped the broken one) would still pass.
goodc=$(git -C "$tmp/src" rev-parse HEAD)
incomplete_rc() { # lock-body; prints the exit status, output in $tmp/inc.out
	local r=0
	rm -rf "$tmp/inc-out"
	{
		printf 'layer_stub_repo=file://%s/src\nlayer_stub_path=sources/stub\nlayer_stub_commit=%s\n' "$tmp" "$goodc"
		printf '%s\n' "$1"
	} >"$tmp/inc.lock"
	"$ROOT/scripts/platform-image-fetch.sh" "$tmp/inc.lock" "$tmp/inc-out" >"$tmp/inc.out" 2>&1 || r=$?
	echo "$r"
}
rr='layer_other_repo=file:///nonexistent'
pp='layer_other_path=sources/other'
cc='layer_other_commit=0000000000000000000000000000000000000001'
expect "fetch: a layer with repo and path but no commit fails" test "$(incomplete_rc "$rr"$'\n'"$pp")" -ne 0
expect "fetch: the missing-commit failure names the layer and key" grep -q 'layer other: no commit (layer_other_commit)' "$tmp/inc.out"
expect "fetch: a misspelled _commt key fails" test "$(incomplete_rc "$rr"$'\n'"$pp"$'\n'layer_other_commt=0000000000000000000000000000000000000001)" -ne 0
expect "fetch: the misspelled key failure names the missing commit" grep -q 'layer other: no commit' "$tmp/inc.out"
expect "fetch: a layer with repo and commit but no path fails" test "$(incomplete_rc "$rr"$'\n'"$cc")" -ne 0
expect "fetch: the missing-path failure names the layer and key" grep -q 'layer other: no path (layer_other_path)' "$tmp/inc.out"
expect "fetch: a missing path is refused before any layer is fetched" test ! -e "$tmp/inc-out/sources/stub"

# Two pins: pin B starts tracking a path that holds an ignored local file under
# pin A. The fetch of B must be refused and the file must survive byte for byte.
git init -q "$tmp/src2"
gc2() { git -C "$tmp/src2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
printf 'secret.txt\n' >"$tmp/src2/.gitignore"
git -C "$tmp/src2" add .gitignore
gc2 commit -q -m pinA
pa=$(git -C "$tmp/src2" rev-parse HEAD)
printf 'tracked by B\n' >"$tmp/src2/secret.txt"
git -C "$tmp/src2" add -f secret.txt
gc2 commit -q -m pinB
pb=$(git -C "$tmp/src2" rev-parse HEAD)
lockpin() { printf 'layer_stub_repo=file://%s/src2\nlayer_stub_path=sources/stub\nlayer_stub_commit=%s\n' "$tmp" "$1" >"$2"; }
lockpin "$pa" "$tmp/pa.lock"
lockpin "$pb" "$tmp/pb.lock"
t2=$tmp/out-two
rc=0
"$ROOT/scripts/platform-image-fetch.sh" "$tmp/pa.lock" "$t2" >"$tmp/two.out" 2>&1 || rc=$?
expect "fetch: pin A passes" test "$rc" -eq 0
printf 'local secret\n' >"$t2/sources/stub/secret.txt"
printf 'local secret\n' >"$tmp/secret.want"
rc=0
"$ROOT/scripts/platform-image-fetch.sh" "$tmp/pb.lock" "$t2" >"$tmp/two.out" 2>&1 || rc=$?
expect "fetch: pin B over an ignored file it tracks is refused" test "$rc" -ne 0
expect "fetch: the ignored file survives byte for byte" cmp -s "$tmp/secret.want" "$t2/sources/stub/secret.txt"
expect "fetch: the layer is still at pin A" test "$(git -C "$t2/sources/stub" rev-parse HEAD)" = "$pa"

# The wic image is reproducible (#160): the distro selects the project wks, and
# the wks fixes every partition's --uuid, the ext4 and vfat --fsuuid and the disk id.
wksname=$(conf_val "$distro" WKS_FILE || true)
wks=$ROOT/platform-image/files/wic/$wksname
expect "the distro sets WKS_FILE to a wks file of the layer" test -n "$wksname" -a -f "$wks"
# OE-core's sanity check fails the build when the layer root holds wic/ (it wants files/wic).
neg "the layer root has no wic/ directory (OE-core's sanity check refuses it)" test -e "$ROOT/platform-image/wic"
# wks_fixed FILE: every part line has --uuid (a GUID); an ext4 part has a --fsuuid
# (a UUID), a vfat part a 0x-prefixed 8-digit --fsuuid; the bootloader line a --diskid.
wks_fixed() {
	local l parts=0 disk=0 guid='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in
		'#'*) continue ;;
		part\ *)
			parts=$((parts + 1))
			[[ $l =~ --uuid[[:space:]]+$guid([[:space:]]|$) ]] || return 1
			case $l in
			*--fstype=ext4*) [[ $l =~ --fsuuid[[:space:]]+$guid([[:space:]]|$) ]] || return 1 ;;
			*--fstype=vfat*) [[ $l =~ --fsuuid[[:space:]]+0x[0-9a-f]{8}([[:space:]]|$) ]] || return 1 ;;
			esac
			# A filesystem partition without --fixed-size is sized from the
			# build host's directory (du), which differs between hosts.
			case $l in
			*--fstype=*) [[ $l =~ --fixed-size[[:space:]]+[0-9]+([[:space:]]|$) ]] || return 1 ;;
			esac
			;;
		bootloader*) [[ $l =~ --diskid[[:space:]]+$guid([[:space:]]|$) ]] && disk=1 ;;
		esac
	done <"$1"
	[ "$parts" -ge 3 ] && [ "$disk" -eq 1 ]
}
expect "the wks fixes every partition's --uuid, the ext4 and vfat --fsuuid and the disk id" wks_fixed "$wks"
sed 's/ --fsuuid 0x[0-9a-f]*//' "$wks" >"$nt/wks.novfat"
neg "a vfat partition without a fixed volume id is caught" wks_fixed "$nt/wks.novfat"
sed 's/ --uuid [0-9a-f-]*//' "$wks" >"$nt/wks.nouuid"
neg "a partition without --uuid is caught" wks_fixed "$nt/wks.nouuid"
sed '/--fstype=ext4/s/ --fixed-size [0-9]*//' "$wks" >"$nt/wks.nosize"
neg "an ext4 partition sized from the build host (no --fixed-size) is caught" wks_fixed "$nt/wks.nosize"

# imx-boot reproducibility (#160): the imx-oei and imx-system-manager makefiles write the
# build time with plain date, which ignores SOURCE_DATE_EPOCH; each bbappend carries a patch
# that rewrites all three date calls of its build_info.mak.
fw_date_pinned() { # recipe-dir bbappend-name
	local d=$1 b=$2 p
	p=$d/files/0001-build-info-use-source-date-epoch.patch
	[ -f "$d/$b" ] && [ -f "$p" ] || return 1
	grep -Eq '^FILESEXTRAPATHS:prepend := "\$\{THISDIR\}/files:"$' "$d/$b" || return 1
	grep -Eq '^SRC_URI \+= "file://0001-build-info-use-source-date-epoch\.patch"$' "$d/$b" || return 1
	grep -Eq '^Upstream-Status: ' "$p" || return 1 # OE-core's patch-status QA fails do_patch without it
	[ "$(grep -Ec '^-.*\$\(AT\)date \+' "$p")" -eq 3 ] || return 1
	[ "$(grep -Ec '^\+.*\$\(AT\)date -u -d @\$\(SOURCE_DATE_EPOCH\) \+' "$p")" -eq 3 ] || return 1
	! grep -Eq '^\+.*\$\(AT\)date \+' "$p"
}
bsp=$ROOT/platform-image/recipes-bsp
expect "imx-oei builds its firmware time from SOURCE_DATE_EPOCH (bbappend + patch)" \
	fw_date_pinned "$bsp/imx-oei" 'imx-oei_%.bbappend'
expect "imx-system-manager builds its firmware time from SOURCE_DATE_EPOCH (bbappend + patch)" \
	fw_date_pinned "$bsp/imx-system-manager" 'imx-system-manager_%.bbappend'
rm -rf "$nt/bsp"
cp -R "$bsp" "$nt/bsp"
sed -i '/^SRC_URI/d' "$nt/bsp/imx-oei/imx-oei_%.bbappend"
neg "a bbappend that does not add the patch is caught" fw_date_pinned "$nt/bsp/imx-oei" 'imx-oei_%.bbappend'
sed -i 's/ -u -d @[$](SOURCE_DATE_EPOCH)//' "$nt/bsp/imx-system-manager/files/0001-build-info-use-source-date-epoch.patch"
neg "a patch that leaves a plain date call is caught" fw_date_pinned "$nt/bsp/imx-system-manager" 'imx-system-manager_%.bbappend'
rm -rf "$nt/bsp"

# imx-boot deploys the OEI joined with its memory training firmware (#376).
oei_joined_deployed() { # bbappend
	[ -f "$1" ] || return 1
	# shellcheck disable=SC2016 # BitBake variables, matched as text
	[ "$(sed -n '/^do_deploy:append() {$/,/^}$/p' "$1" |
		grep -Fxc '    install -m 0644 ${BOOT_STAGING}/m33-oei-ddrfw.bin ${DEPLOYDIR}/${BOOT_TOOLS}')" -eq 1 ]
}
expect "imx-boot deploys m33-oei-ddrfw.bin (bbappend)" oei_joined_deployed "$bsp/imx-mkimage/imx-boot_%.bbappend"
sed '/m33-oei-ddrfw/d' "$bsp/imx-mkimage/imx-boot_%.bbappend" >"$nt/imx-boot.noinstall"
neg "an imx-boot bbappend without the install line is caught" oei_joined_deployed "$nt/imx-boot.noinstall"

# OE-core's patch-status QA fails do_patch on any layer patch without an Upstream-Status
# line; a real build stopped in imx-system-manager do_patch on the four carried
# system-manager patches (#204).
patches_have_status() { # layer-dir
	local p n=0
	while IFS= read -r p; do
		n=$((n + 1))
		grep -Eq '^Upstream-Status: ' "$p" || return 1
	done < <(find "$1" -name '*.patch' -type f)
	[ "$n" -gt 0 ]
}
expect "every patch of the layer carries an Upstream-Status line" patches_have_status "$ROOT/platform-image"
# imx-test compiles with -g but sets CFLAGS to TOOLCHAIN_OPTIONS alone, so the
# build directory reached its build-ids and two --repro builds differed (#204);
# the bbappend puts DEBUG_PREFIX_MAP in LDFLAGS, which the recipe passes in CC.
maps_prefix() { # bbappend
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		# shellcheck disable=SC2016
		[ "$l" = 'LDFLAGS:append = " ${DEBUG_PREFIX_MAP}"' ] && return 0
	done <"$1"
	return 1
}
expect "the imx-test bbappend maps the build directory out of the build-ids" \
	maps_prefix "$ROOT/platform-image/recipes-bsp/imx-test/imx-test_%.bbappend"
printf '%s\n' '# no prefix map' 'LDFLAGS:append = " -g"' >"$nt/imx-test.bbappend"
neg "an imx-test bbappend without the prefix map is caught" maps_prefix "$nt/imx-test.bbappend"
rm -rf "$nt/layer"
mkdir -p "$nt/layer/files"
cp "$bsp"/imx-system-manager/files/*.patch "$nt/layer/files/"
printf '%s\n' '--- a/x' '+++ b/x' '@@ -1 +1 @@' '-a' '+b' >"$nt/layer/files/0100-no-status.patch"
neg "a layer patch without an Upstream-Status line is caught" patches_have_status "$nt/layer"
rm -rf "$nt/layer"

# The layer's own recipes are AGPL-3.0-only, with the checksum of that licence
# text in OE-core at layer_openembedded_core_commit of manifest.lock.
own_recipes='recipes-core/debug-ssh/trusted-imx95-debug-ssh-key_1.0.bb
recipes-core/device-lifecycle/trusted-imx95-collect-evidence_1.0.bb
recipes-core/systemd-watchdog/systemd-watchdog.bb
recipes-security/enclave-access/enclave-access.bb
recipes-security/ftpm/trusted-imx95-ftpm-ek_1.0.bb
recipes-security/gbe-network/gbe-network.bb
recipes-security/hsd-a55/trusted-imx95-hsd-a55_1.0.bb
recipes-security/ima/trusted-imx95-ima-policy_1.0.bb
recipes-security/optee/trusted-imx95-tee-nv_1.0.bb
recipes-security/secure-key-handling/trusted-imx95-ele-client_1.0.bb
recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb'
# shellcheck disable=SC2016 # a bitbake variable, literal
own_chksum='LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"'
# own_licence LAYER: true when no recipe says CLOSED or MIT, every AGPL-3.0-only
# recipe that names COMMON_LICENSE_DIR has the checksum line, and each of
# own_recipes is such a recipe.
own_licence() {
	local r l agpl common sum found=$'\n'
	while IFS= read -r r; do
		agpl=0 common=0 sum=0
		while IFS= read -r l || [ -n "$l" ]; do
			[[ ! $l =~ ^LICENSE[^=]*=.*(CLOSED|MIT) ]] || { echo "$r: $l"; return 1; }
			case $l in
			'#'*) ;;
			'LICENSE = "AGPL-3.0-only"') agpl=1 ;;
			"$own_chksum") common=1 sum=1 ;;
			*COMMON_LICENSE_DIR*) common=1 ;;
			esac
		done <"$r"
		[ "$agpl$common" = 11 ] || continue
		[ "$sum" -eq 1 ] || { echo "$r: another licence checksum"; return 1; }
		found+=${r#"$1"/}$'\n'
	done < <(find "$1" -name '*.bb' -type f)
	while IFS= read -r r; do
		case $found in *$'\n'"$r"$'\n'*) ;; *) echo "$r: not an AGPL-3.0-only recipe"; return 1 ;; esac
	done <<<"$own_recipes"
}
expect "the layer's own recipes are AGPL-3.0-only with the checksum of the licence text" own_licence "$ROOT/platform-image"
cp -R "$ROOT/platform-image" "$nt/pi"
sed -i 's/md5=73f1eb20/md5=73f1eb21/' "$nt/pi/recipes-security/gbe-network/gbe-network.bb"
neg "a licence checksum with one digit changed is caught" own_licence "$nt/pi"
rm -rf "$nt/pi"
cp -R "$ROOT/platform-image" "$nt/pi"
sed -i 's/^LICENSE = .*/LICENSE = "CLOSED"/' "$nt/pi/recipes-security/gbe-network/gbe-network.bb"
neg "a recipe that says CLOSED is caught" own_licence "$nt/pi"
rm -rf "$nt/pi"

finish
