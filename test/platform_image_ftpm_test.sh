#!/usr/bin/env bash
# Offline checks of the firmware TPM image configuration (SPEC row ftpm,
# approved; issue #378): the revision pins match
# docs/secure-world/build.md, the NV storage follows TRUSTED_IMX95_FTPM_NV (REE FS
# by default, RPMB only under rpmb), and the debug image
# installs tpm2-tools by name; the production image gets it through the EK package.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

odir=$ROOT/platform-image/recipes-security/optee
ftpm_bb=$odir/optee-ftpm_4.10.0.bb
os_app=$odir/optee-os_%.bbappend
kit_app=$odir/optee-os-tadevkit_%.bbappend
flags=$odir/optee-ftpm-flags.inc
bsp=$ROOT/secure-world/bsp.lock
swdoc=$ROOT/docs/secure-world/build.md
img=$ROOT/platform-image/recipes-core/images/trusted-imx95-image.bb
dbg=$ROOT/platform-image/recipes-core/images/trusted-imx95-image-debug.bb
doc=$ROOT/docs/ftpm/build.md

# has FILE STRING: FILE contains STRING (fixed text, comments included).
has() {
	local t
	t=$(<"$1")
	[[ $t == *"$2"* ]]
}
# nc FILE REGEX: a non-comment line of FILE matches REGEX (extended).
nc() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '' | '#'*) continue ;; esac
		[[ $l =~ $2 ]] && return 0
	done <"$1"
	return 1
}
# ncstr FILE STRING: a non-comment line of FILE contains STRING.
ncstr() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '' | '#'*) continue ;; esac
		[[ $l == *"$2"* ]] && return 0
	done <"$1"
	return 1
}
# lockval NAME: the value of NAME in secure-world/bsp.lock.
lockval() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "$1="*) printf '%s\n' "${l#*=}"; return 0 ;; esac
	done <"$bsp"
	return 1
}
# none STRING FILE...: no FILE contains STRING.
none() {
	local s=$1 f
	shift
	for f in "$@"; do
		! has "$f" "$s" || return 1
	done
}
# has_in TEXT STRING: TEXT contains STRING.
has_in() { [[ $1 == *"$2"* ]]; }
# tree_none STRING DIR: no tracked file under DIR contains STRING.
tree_none() {
	local f
	while IFS= read -r f; do
		! has "$ROOT/$f" "$1" || return 1
	done < <(git -C "$ROOT" ls-files -co --exclude-standard "$2")
}

for f in "$ftpm_bb" "$os_app" "$kit_app" "$flags"; do
	expect "exists: ${f#"$ROOT"/}" test -s "$f"
done

ftpm_rev=$(lockval FTPM_COMMIT)
mstpm_rev=$(lockval MSTPM_COMMIT)
expect "optee-ftpm pins optee_ftpm at the bsp.lock commit" nc "$ftpm_bb" "^SRCREV_ftpm = \"$ftpm_rev\""
expect "optee-ftpm pins ms-tpm-20-ref at the bsp.lock commit" nc "$ftpm_bb" "^SRCREV_mstpm = \"$mstpm_rev\""
expect "docs/secure-world/build.md names the same optee_ftpm commit" has "$swdoc" "$ftpm_rev"
expect "docs/secure-world/build.md names the same ms-tpm-20-ref commit" has "$swdoc" "$mstpm_rev"
expect "no floating revision (no AUTOREV)" none AUTOREV "$ftpm_bb"

expect "optee-os: early TAs on" ncstr "$os_app" 'CFG_EARLY_TA=y'
expect "optee-os: EARLY_TA_PATHS names the fTPM TA UUID" nc "$os_app" 'EARLY_TA_PATHS=.*\$\{FTPM_TA_UUID\}'
expect "the fTPM TA UUID is the one the secure-world doc gives" ncstr "$os_app" 'FTPM_TA_UUID = "bc50d971-d4c9-42c4-82cb-343fb7f37896"'
# ta_uuid FILE: the value of FTPM_TA_UUID in the recipe FILE; fails without one.
ta_uuid() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in 'FTPM_TA_UUID = "'?*\") l=${l#*\"}; printf '%s\n' "${l%\"}"; return 0 ;; esac
	done <"$1"
	return 1
}
same_ta_uuid() {
	local a b
	a=$(ta_uuid "$ftpm_bb") && b=$(ta_uuid "$os_app") && [ "$a" = "$b" ]
}
expect "optee-ftpm and optee-os name the same fTPM TA UUID" same_ta_uuid
expect "optee-os: the PKCS#11 TA is an in-tree early TA (as secure-world-build.sh)" ncstr "$os_app" 'CFG_IN_TREE_EARLY_TAS=pkcs11/fd02c9da-306c-48c7-a49c-bbd827ae86ee'

# tee-supplicant and the persistent NV (SPEC row ftpm, #378).
nv=$odir/trusted-imx95-tee-nv_1.0.bb
nvf=$odir/trusted-imx95-tee-nv
wks=$ROOT/platform-image/files/wic/trusted-imx95.wks.in

expect "image installs the OP-TEE client (tee-supplicant)" nc "$img" 'IMAGE_INSTALL:append = ".* optee-client( |")'
expect "image installs the NV recipe" nc "$img" 'IMAGE_INSTALL:append = ".* trusted-imx95-tee-nv( |")'
expect "the NV recipe enables tee-supplicant at boot" ncstr "$nv" 'basic.target.wants/tee-supplicant@teepriv0.service'
expect "the supplicant stores under /data/tee" ncstr "$nvf/tee-supplicant" '--fs-parent-path=/data/tee'
# /data is the tee-data partition of the root's own disk, never a global by-partlabel path
# (Codex P1: with an eMMC and a microSD image that can mount the other medium's NV).
mnt=$nvf/tee-data-mount
expect "no data.mount unit (it named a global partlabel)" test ! -e "$nvf/data.mount"
expect "no by-partlabel path in the NV files" none 'by-partlabel' "$nvf/tee-data-mount" "$nvf/tee-data-mount.service" "$nvf/10-nv.conf"
expect "the mount service runs the resolver" ncstr "$nvf/tee-data-mount.service" 'ExecStart=/usr/sbin/tee-data-mount'
expect "the mount service has no default dependencies" ncstr "$nvf/tee-data-mount.service" 'DefaultDependencies=no'
expect "the mount service is before tee-supplicant" ncstr "$nvf/tee-data-mount.service" 'Before=tee-supplicant@teepriv0.service'
expect "the mount service is stopped before shutdown" ncstr "$nvf/tee-data-mount.service" 'Conflicts=shutdown.target'
expect "tee-supplicant requires the mount service, and only it" nc "$nvf/10-nv.conf" '^Requires=tee-data-mount\.service$'
expect "tee-supplicant is ordered after the mount service, and only it" nc "$nvf/10-nv.conf" '^After=tee-data-mount\.service$'
# The resolver, on a fake sysfs and mountinfo with two disks that each carry tee-data.
fk=$(mktemp -d)
mkdir -p "$fk/dev" "$fk/sys/dev/block"
# fakedisk DISK MAJOR: a disk with partitions p1 boot, p2 root, p3 tee-data (names via PARTNAME)
fakedisk() {
	local d=$fk/sys/devices/$1 i n
	mkdir -p "$d"
	for i in 1 2 3; do
		case $i in 1) n=boot ;; 2) n=root ;; 3) n=tee-data ;; esac
		mkdir -p "$d/$1p$i"
		: >"$d/$1p$i/partition"
		printf 'MAJOR=%s\nMINOR=%s\nDEVNAME=%sp%s\nPARTNAME=%s\n' "$2" "$i" "$1" "$i" "$n" >"$d/$1p$i/uevent"
		ln -sfn "../../devices/$1/$1p$i" "$fk/sys/dev/block/$2:$i"
		: >"$fk/dev/$1p$i"
	done
}
fakedisk mmcblk0 179
fakedisk mmcblk1 180
printf '1 0 0:1 / /proc rw - proc proc rw\n20 1 179:2 / / ro - ext4 /dev/root ro\n' >"$fk/mi-emmc"
printf '20 1 180:2 / / ro - ext4 /dev/root ro\n' >"$fk/mi-sd"
printf '#!/bin/sh\necho "$@" >"%s/mounted"\n' "$fk" >"$fk/mountstub"
chmod +x "$fk/mountstub"
resolve() { # MOUNTINFO: prints the exit status; the stub records its arguments
	local r=0
	rm -f "$fk/mounted"
	TEE_NV_MOUNTINFO=$1 TEE_NV_SYS=$fk/sys TEE_NV_DEV=$fk/dev TEE_NV_DATA=/data TEE_NV_MOUNT=$fk/mountstub sh "$mnt" 2>/dev/null || r=$?
	echo "$r"
}
expect "resolver: root on the eMMC mounts the eMMC's tee-data" test "$(resolve "$fk/mi-emmc")$(<"$fk/mounted")" = "0-t ext4 -o rw,nosuid,nodev,noexec $fk/dev/mmcblk0p3 /data"
expect "resolver: root on the microSD mounts the microSD's tee-data" test "$(resolve "$fk/mi-sd")$(<"$fk/mounted")" = "0-t ext4 -o rw,nosuid,nodev,noexec $fk/dev/mmcblk1p3 /data"
# Ambiguous: a second tee-data on the root's disk.
mkdir -p "$fk/sys/devices/mmcblk1/mmcblk1p4"
: >"$fk/sys/devices/mmcblk1/mmcblk1p4/partition"
printf 'DEVNAME=mmcblk1p4\nPARTNAME=tee-data\n' >"$fk/sys/devices/mmcblk1/mmcblk1p4/uevent"
: >"$fk/dev/mmcblk1p4"
expect "resolver: two tee-data on the root's disk is refused" test "$(resolve "$fk/mi-sd")" -ne 0
expect "resolver: nothing was mounted when ambiguous" test ! -e "$fk/mounted"
expect "resolver: the other disk is still resolved on its own" test "$(resolve "$fk/mi-emmc")" -eq 0
# Missing: rename the root disk's tee-data away; the other disk's tee-data must not be used.
printf 'DEVNAME=mmcblk0p3\nPARTNAME=other\n' >"$fk/sys/devices/mmcblk0/mmcblk0p3/uevent"
expect "resolver: no tee-data on the root's disk is refused" test "$(resolve "$fk/mi-emmc")" -ne 0
expect "resolver: nothing was mounted when missing" test ! -e "$fk/mounted"
printf '1 0 0:1 / /proc rw - proc proc rw\n' >"$fk/mi-none"
expect "resolver: no mount on / is refused" test "$(resolve "$fk/mi-none")" -ne 0
printf 'DEVNAME=mmcblk0p3\nPARTNAME=tee-data x\n' >"$fk/sys/devices/mmcblk0/mmcblk0p3/uevent"
expect "resolver: a name that is not exactly tee-data is refused" test "$(resolve "$fk/mi-emmc")" -ne 0
expect "the wks has a writable tee-data partition" ncstr "$wks" '--part-name tee-data'
expect "the wks tee-data line writes no fstab entry (only tee-data-mount.service mounts /data)" nc "$wks" '^part /data .*--part-name tee-data .*--no-fstab-update'
expect "the distro selects that wks" ncstr "$ROOT/platform-image/conf/distro/trusted-imx95.conf" 'WKS_FILE = "trusted-imx95.wks.in"'
expect "the image's WKS_FILE names that same wks" ncstr "$img" 'WKS_FILE = "trusted-imx95.wks.in"'
expect "the root file system stays read-only" ncstr "$img" 'IMAGE_FEATURES += "read-only-rootfs"'
expect "the wks keeps the BSP boot partition (kernel, DTBs)" ncstr "$wks" 'part /boot --source bootimg-partition'
expect "the wks keeps main's raw imx-boot entry" nc "$wks" '^part u-boot --source rawcopy --sourceparams="file=imx-boot\.tagged"'
expect "the NV recipe installs the /data mountpoint" ncstr "$nv" 'D}/data'
expect "the NV recipe packages /data" ncstr "$nv" '+= "/data '
# No automatic NV wipe (owner, 2026-11-25): the NV is kept on tee-data when the root
# partition is rewritten, and a full-image flash, which recreates tee-data empty, erases it.
# The removed names are assembled so this file does not itself carry them.
trap 'rm -rf "$fk"' EXIT
wname="tee-nv-""wipe"
mname="root-""marker"
expect "no wipe script in the NV recipe's files" test ! -e "$nvf/$wname"
expect "no wipe unit in the NV recipe's files" test ! -e "$nvf/$wname.service"
expect "the NV recipe installs no wipe" none "$wname" "$nv"
expect "the NV recipe adds no other requirement to tee-supplicant" none 'service.requires' "$nv"
expect "the supplicant drop-in names no wipe" none "$wname" "$nvf/10-nv.conf"
expect "no marker script in the layer" test ! -e "$ROOT/platform-image/files/$mname.sh"
expect "no rootfs identity script in the layer" test ! -e "$ROOT/platform-image/files/rootfs-id.sh"
expect "no marker check script" test ! -e "$ROOT/scripts/platform-image-check-$mname.sh"
expect "the image writes no rootfs identity" none 'rootfs_id' "$img"
expect "the image appends nothing to the wic command" none 'IMAGE_CMD:wic' "$img"
expect "the wks passes no mkfs option to the root" none 'mkfs-extraopts' "$wks"
expect "the layer names no wipe" tree_none "$wname" platform-image
expect "the layer names no marker" tree_none "$mname" platform-image
expect "README: a root-partition rewrite keeps the NV" has "$ROOT/docs/ftpm/README.md" 'A rewrite of the root partition keeps the NV'
expect "README: a full .wic flash is the reprovisioning path" has "$ROOT/docs/ftpm/README.md" 'the reprovisioning path'
expect "README keeps the no-rollback-protection caveat" has "$ROOT/docs/ftpm/README.md" 'no rollback protection'
expect "README has no automatic wipe" none "$wname" "$ROOT/docs/ftpm/README.md"
expect "build.md has no automatic wipe" none "$wname" "$doc"

# The boot ordering point for TPM users (docs/ftpm/README.md, component 7).
tpmt=$nvf/trusted-imx95-tpm.target
expect "the TPM target requires dev-tpmrm0.device" ncstr "$tpmt" 'Requires=dev-tpmrm0.device'
expect "the TPM target is ordered after dev-tpmrm0.device" ncstr "$tpmt" 'After=dev-tpmrm0.device'
expect "the TPM target is ordered after the supplicant" ncstr "$tpmt" 'After=tee-supplicant@teepriv0.service'
expect "the recipe fetches the TPM target" ncstr "$nv" 'file://trusted-imx95-tpm.target'
# shellcheck disable=SC2016 # bitbake variables, literal
expect "the recipe installs the TPM target" ncstr "$nv" 'trusted-imx95-tpm.target ${D}${systemd_system_unitdir}/trusted-imx95-tpm.target'
expect "the recipe enables the TPM target from multi-user.target" ncstr "$nv" 'multi-user.target.wants/trusted-imx95-tpm.target'
expect "the TPM target is wanted by multi-user.target" ncstr "$tpmt" 'WantedBy=multi-user.target'

# SPEC row ftpm: the NV is kept on tee-data and erased by a full-image flash.
# shellcheck disable=SC2016 # the backquotes are SPEC text, not an expansion
expect "SPEC row ftpm carries the owner's NV lifecycle clause" ncstr "$ROOT/docs/SPEC.md" 'the NV is kept on the `tee-data` partition and erased by a full-image flash (owner, 2026-11-25);'
expect "SPEC row ftpm no longer says a reflash loses the NV" none 'loses the NV when the root file system is reflashed' "$ROOT/docs/SPEC.md"
expect "README says the NV cannot live on the read-only root" ncstr "$ROOT/docs/ftpm/README.md" 'why the NV cannot live on it'

# The EULA is accepted (#14, local.conf.template); the wks's u-boot part needs imx-boot deployed.
expect "the image keeps imx-boot in the wks dependencies" none 'WKS_FILE_DEPENDS:remove' "$img"
expect "the boot partition lists no imx-m7-demos binary" ncstr "$img" 'IMAGE_BOOT_FILES:remove = "mcore-demos/'
expect "the image depends on optee-os:do_deploy (the firmware with the fTPM TA)" ncstr "$img" 'do_image_complete[depends] += "optee-os:do_deploy"'
expect "optee-os depends on the fTPM TA deploy" ncstr "$os_app" 'do_compile[depends] += "optee-ftpm:do_deploy"'
expect "the layer carries the EULA acceptance (#14)" ncstr "$ROOT/platform-image/conf/local.conf.template" 'ACCEPT_FSL_EULA = "1"'
# NV storage selector (docs/ftpm/README.md, question 1): reefs by default, rpmb for production.
sel=TRUSTED_IMX95_FTPM_NV
expect "the selector defaults to reefs" ncstr "$flags" "$sel ?= \"reefs\""
expect "the reefs set holds REE FS on" ncstr "$flags" "${sel}_FLAGS[reefs] = \"CFG_REE_FS=y CFG_RPMB_FS=n CFG_INSECURE=y\""
rpset=$(git -C "$ROOT" grep -h "^${sel}_FLAGS\[rpmb\]" -- platform-image || true)
expect "the rpmb set holds RPMB FS on" has_in "$rpset" 'CFG_RPMB_FS=y'
expect "the rpmb set keeps REE FS on" has_in "$rpset" 'CFG_REE_FS=y'
# The key option names are assembled so this file does not itself carry them.
wk="CFG_RPMB_WRITE""_KEY"
tk="CFG_RPMB_TEST""KEY"
expect "the rpmb set turns the write-key option off explicitly" has_in "$rpset" "$wk=n"
expect "the rpmb set turns the test-key option off explicitly" has_in "$rpset" "$tk=n"
expect "an unknown selector value reaches bb.fatal" ncstr "$flags" "or bb.fatal('$sel must be reefs or rpmb"
expect "the TA maps reefs to the REE storage ID" ncstr "$ftpm_bb" 'FTPM_TA_STORAGE_ID[reefs] = "TEE_STORAGE_PRIVATE_REE"'
expect "the TA maps rpmb to the RPMB storage ID" ncstr "$ftpm_bb" 'FTPM_TA_STORAGE_ID[rpmb] = "TEE_STORAGE_PRIVATE_RPMB"'
expect "the TA storage ID comes from the selector" ncstr "$ftpm_bb" "CFG_FTPM_TA_TEE_STORAGE_ID=\${@d.getVarFlag('FTPM_TA_STORAGE_ID', d.getVar('$sel'))"
expect "the TA recipe's unknown value reaches bb.fatal" ncstr "$ftpm_bb" "or bb.fatal('$sel must be reefs or rpmb"
expect "the TA recipe defaults the selector to reefs" ncstr "$ftpm_bb" "$sel ?= \"reefs\""
expect "the debug image skips itself under rpmb with SkipRecipe" nc "$dbg" "raise bb\\.parse\\.SkipRecipe\\(.*$sel = \"rpmb\""
no_fatal() { ! nc "$1" 'bb\.fatal'; }
expect "the debug image never calls bb.fatal (production must still parse)" no_fatal "$dbg"
expect "the debug image tests the selector for rpmb" ncstr "$dbg" "d.getVar('$sel') == 'rpmb'"
expect "optee-os takes the shared flags" ncstr "$os_app" 'optee-ftpm-flags.inc'
expect "the TA dev kit takes the shared flags" ncstr "$kit_app" 'optee-ftpm-flags.inc'

# The image's OP-TEE is production (#306) as the boot container's tee.bin is:
# the shared flags carry the hardening set scripts/secure-world-build.sh reads,
# and both recipes stop unless the conf.mk OP-TEE generated shows the gate's
# flags. The check function is run here on conf.mk fixtures, as bitbake would
# run it after do_compile (B and the gate's value given, bbfatal stubbed).
# incval NAME: the quoted value of `NAME = "..."` in the shared flags.
incval() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "$1 = \""*\") l=${l#*\"}; printf '%s\n' "${l%\"}"; return 0 ;; esac
	done <"$flags"
	return 1
}
hard=$(incval TRUSTED_IMX95_OPTEE_HARDENING || true)
gate=$(incval TRUSTED_IMX95_OPTEE_CONF_REQUIRED || true)
for w in CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_TEE_CORE_DEBUG=n CFG_CORE_ASLR=y; do
	expect "the shared hardening set carries $w" has_in " $hard " " $w "
done
for w in CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n; do
	expect "the shared conf.mk gate requires $w" has_in " $gate " " $w "
done
expect "the shared flags pass the hardening set to make" nc "$flags" '^EXTRA_OEMAKE \+= "\$\{TRUSTED_IMX95_OPTEE_HARDENING\}"$'
expect "the conf.mk check runs after do_compile" nc "$flags" '^do_compile\[postfuncs\] \+= "trusted_imx95_optee_conf_check"$'
# REE FS storage under CFG_INSECURE (pinned OP-TEE, core/tee/tee_ree_fs.c:626-632
# and :665-675; the i.MX tree has only the weak NV counter of
# core/kernel/nv_counter.c, TEE_ERROR_NOT_IMPLEMENTED): without RPMB the REE FS
# opens and commits objects only with CFG_INSECURE=y. The make line holds the
# selection's set, then the hardening set; make keeps the last CFG_INSECURE.
# nv_make_insecure SEL: the CFG_INSECURE make gets for selection SEL.
nv_make_insecure() {
	local w got='' fset
	fset=$(incval "${sel}_FLAGS[$1]" || true)
	for w in $fset $hard; do [[ "$w" == CFG_INSECURE=* ]] && got=$w; done
	printf '%s\n' "${got:-CFG_INSECURE=<unset>}"
}
expect "reefs: make gets CFG_INSECURE=y, so the REE FS opens and commits objects without an RPMB counter" \
	test "$(nv_make_insecure reefs)" = CFG_INSECURE=y
expect "rpmb: make gets CFG_INSECURE=n, a production OP-TEE" test "$(nv_make_insecure rpmb)" = CFG_INSECURE=n
expect "the shared hardening set carries no CFG_INSECURE" test "${hard/CFG_INSECURE/}" = "$hard"
expect "the shared conf.mk gate carries no CFG_INSECURE" test "${gate/CFG_INSECURE/}" = "$gate"
expect "the reefs conf.mk gate requires REE FS without RPMB integrity and CFG_INSECURE=y" ncstr "$flags" \
	"${sel}_CONF[reefs] = \"CFG_REE_FS=y CFG_RPMB_FS=n CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y\""
expect "the rpmb conf.mk gate requires RPMB integrity for the REE FS and CFG_INSECURE=n" ncstr "$flags" \
	"${sel}_CONF[rpmb] = \"CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=y CFG_INSECURE=n\""
# conf_check DIR [SEL]: the inc's trusted_imx95_optee_conf_check on DIR/conf.mk,
# for the NV selection SEL (reefs by default).
conf_check() {
	local l body='' on=0
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = 'trusted_imx95_optee_conf_check() {' ] && on=1
		[ "$on" = 1 ] && body+="$l"$'\n'
		[ "$on" = 1 ] && [ "$l" = '}' ] && break
	done <"$flags"
	[ -n "$body" ] || return 2
	(
		# The body reads both through eval, and calls bbfatal.
		# shellcheck disable=SC2329
		bbfatal() { echo "bbfatal: $*"; exit 1; }
		# shellcheck disable=SC2034
		B=$1 TRUSTED_IMX95_OPTEE_CONF_REQUIRED=$gate TRUSTED_IMX95_FTPM_NV=${2:-reefs} \
			PN=optee-os-tadevkit TRUSTED_IMX95_OPTEE_EVENT_LOG_CONF=$ev_conf
		# shellcheck disable=SC2034
		TRUSTED_IMX95_OPTEE_NV_CONF=$(incval "${sel}_CONF[${2:-reefs}]" || true)
		eval "$body"
		trusted_imx95_optee_conf_check
	)
}
ck=$(mktemp -d)
mkconf() { # mkconf NAME LINE...: a conf.mk fixture in $ck/NAME
	local d=$ck/$1
	shift
	mkdir -p "$d"
	printf '%s\n' "$@" >"$d/conf.mk"
}
reefs_conf="CFG_REE_FS=y CFG_RPMB_FS=n CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y"
rpmb_conf="CFG_REE_FS=y CFG_RPMB_FS=y CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=y CFG_INSECURE=n"
gate_ok="CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n"
ev_conf=$(incval 'TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[on]' || true)
gate_ok+=" $ev_conf"
# shellcheck disable=SC2086
{
	mkconf ok $reefs_conf $gate_ok
	mkconf rpmb-ok $rpmb_conf $gate_ok
	mkconf reefs-secure ${reefs_conf/CFG_INSECURE=y/CFG_INSECURE=n} $gate_ok
	mkconf reefs-rpmb-integrity ${reefs_conf/INTEGRITY_RPMB=n/INTEGRITY_RPMB=y} $gate_ok
	mkconf rpmb-insecure ${rpmb_conf/CFG_INSECURE=n/CFG_INSECURE=y} $gate_ok
	mkconf rpmb-late $rpmb_conf $gate_ok CFG_INSECURE=y
	mkconf tests $reefs_conf CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=y CFG_TEE_CORE_EMBED_INTERNAL_TESTS=y
	mkconf unset $reefs_conf CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=n
}
mkdir -p "$ck/none"
conf_ok() { conf_check "$1" >/dev/null; }
conf_refused() {
	local o r=0
	o=$(conf_check "$1") || r=$?
	[ "$r" = 1 ] && [[ $o == "bbfatal: "*"$2"* ]]
}
conf_refused_sel() { # conf_refused_sel DIR SEL TEXT
	local o r=0
	o=$(conf_check "$1" "$2") || r=$?
	[ "$r" = 1 ] && [[ $o == "bbfatal: "*"$3"* ]]
}
expect "the recipes' conf.mk check passes the reefs conf.mk" conf_ok "$ck/ok"
expect "the recipes' conf.mk check passes the rpmb conf.mk" conf_check "$ck/rpmb-ok" rpmb
expect "reefs: a conf.mk with CFG_INSECURE=n, whose REE FS refuses every object, stops the build" \
	conf_refused "$ck/reefs-secure" "CFG_INSECURE=n, the reefs NV storage needs CFG_INSECURE=y"
expect "reefs: a conf.mk with REE FS integrity in RPMB stops the build" \
	conf_refused "$ck/reefs-rpmb-integrity" "CFG_REE_FS_INTEGRITY_RPMB=y, the reefs NV storage needs CFG_REE_FS_INTEGRITY_RPMB=n"
expect "rpmb: the recipes' conf.mk check stops on CFG_INSECURE=y" \
	conf_refused_sel "$ck/rpmb-insecure" rpmb "CFG_INSECURE=y, the rpmb NV storage needs CFG_INSECURE=n"
expect "rpmb: the recipes' conf.mk check takes the last CFG_INSECURE line" conf_refused_sel "$ck/rpmb-late" rpmb "CFG_INSECURE=y"
expect "the recipes' conf.mk check stops on embedded tests" conf_refused "$ck/tests" "CFG_ENABLE_EMBEDDED_TESTS=y"
expect "the recipes' conf.mk check stops on an unset gate flag" conf_refused "$ck/unset" "CFG_TEE_CORE_EMBED_INTERNAL_TESTS=<unset>"
expect "the recipes' conf.mk check stops when OP-TEE wrote no conf.mk" conf_refused "$ck/none" "OP-TEE wrote no conf.mk"

# The NV protection level (plan 378 slice 8): the TA build states it, the image
# installs that statement, and optee-os refuses a TA of the other selection.
expect "the TA recipe fetches the level generator" ncstr "$ftpm_bb" 'file://ftpm-nv-level'
expect "the level generator is in the TA recipe's directory" test -s "$odir/optee-ftpm/ftpm-nv-level"
expect "the TA's do_deploy writes the level from the TA's own selection" nc "$ftpm_bb" \
	'^    sh \$\{UNPACKDIR\}/ftpm-nv-level "\$\{TRUSTED_IMX95_FTPM_NV\}" >\$\{DEPLOYDIR\}/optee-ftpm/ftpm-nv-level$'
expect "the TA's do_deploy writes the selection word beside the TA" nc "$ftpm_bb" \
	'^    printf .%s\\n. "\$\{TRUSTED_IMX95_FTPM_NV\}" >\$\{DEPLOYDIR\}/optee-ftpm/ftpm-nv$'
expect "optee-os runs the NV selection match before do_compile" nc "$os_app" '^do_compile\[prefuncs\] \+= "trusted_imx95_ftpm_nv_match"$'
# shellcheck disable=SC2016 # bitbake variables, literal
expect "optee-os reads the selection the TA deployed" ncstr "$os_app" 'f="${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv"'
# shellcheck disable=SC2016 # bitbake variables, literal
expect "optee-os's match stops the build naming both values" ncstr "$os_app" \
	'bbfatal "the fTPM TA was built with TRUSTED_IMX95_FTPM_NV=${ta:-<empty>}, OP-TEE with TRUSTED_IMX95_FTPM_NV=${TRUSTED_IMX95_FTPM_NV}'
# shellcheck disable=SC2016 # bitbake variables, literal
expect "the NV recipe installs the level from optee-ftpm's deploy, mode 0444" ncstr "$nv" \
	'install -m 0444 ${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv-level ${D}${datadir}/trusted-imx95/ftpm-nv-level'
# shellcheck disable=SC2016 # bitbake variables, literal
expect "the NV recipe stops when optee-ftpm deployed no level" ncstr "$nv" \
	'[ -f ${DEPLOY_DIR_IMAGE}/optee-ftpm/ftpm-nv-level ] || bbfatal'
expect "the NV recipe's do_install waits for optee-ftpm's deploy" nc "$nv" '^do_install\[depends\] \+= "optee-ftpm:do_deploy"$'
expect "the NV recipe is the machine's package" nc "$nv" '^PACKAGE_ARCH = "\$\{MACHINE_ARCH\}"$'
expect "the NV recipe packages the level" nc "$nv" '^FILES:\$\{PN\} \+= "\$\{datadir\}/trusted-imx95/ftpm-nv-level \$\{datadir\}/trusted-imx95/ftpm-measured-boot"$'
expect "the NV recipe sets no NV selector of its own" none 'TRUSTED_IMX95_FTPM_NV' "$nv"
expect "the NV recipe installs no generator" none 'UNPACKDIR}/ftpm-nv-level' "$nv"
expect "README: the image states the level at its path" has "$ROOT/docs/ftpm/README.md" '/usr/share/trusted-imx95/ftpm-nv-level'
expect "README: the development line" has "$ROOT/docs/ftpm/README.md" 'ftpm-nv-level: REE FS, no rollback protection'
expect "README: the production line" has "$ROOT/docs/ftpm/README.md" 'ftpm-nv-level: RPMB'
expect "README: the level is bound to no evidence" has "$ROOT/docs/ftpm/README.md" 'is bound to no evidence'
expect "README: the level is given to no appraiser" has "$ROOT/docs/ftpm/README.md" 'is given to no appraiser'

# The measured-boot statement: the TA build writes it, the image installs it.
# Both recipes' own lines run here, with their bitbake variables as shell ones.
mb=$(mktemp -d)
mb_lines() { # mb_lines FILE: the recipe lines that name the statement's file
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in "    "[!#]*ftpm-measured-boot*) printf '%s\n' "$l" ;; esac
	done <"$1"
}
mb_deploy() ( # mb_deploy SEL DIR: do_deploy's line for the selection SEL
	mkdir -p "$2/optee-ftpm"
	export DEPLOYDIR=$2 TRUSTED_IMX95_OPTEE_EVENT_LOG=$1
	bash -euc "$(mb_lines "$ftpm_bb")"
)
mb_install() ( # mb_install DEPLOY DIR: do_install's lines
	mkdir -p "$2/usr/share/trusted-imx95"
	export DEPLOY_DIR_IMAGE=$1 D=$2 datadir=/usr/share
	bash -euc "bbfatal() { echo \"bbfatal: \$*\"; exit 1; }
$(mb_lines "$nv")"
)
mb_states() { # mb_states SEL: the image's file is the one line, mode 0444
	local f=$mb/image-$1/usr/share/trusted-imx95/ftpm-measured-boot
	mb_deploy "$1" "$mb/deploy-$1" && mb_install "$mb/deploy-$1" "$mb/image-$1" || return 1
	printf 'ftpm-measured-boot: %s\n' "$1" | cmp - "$f" && [ "$(stat -c %a "$f")" = 444 ]
}
mb_missing() {
	local o r=0
	mkdir -p "$mb/deploy-none/optee-ftpm"
	o=$(mb_install "$mb/deploy-none" "$mb/image-none") || r=$?
	[ "$r" = 1 ] && [[ $o == "bbfatal: "*"/ftpm-measured-boot: optee-ftpm deployed no measured-boot statement" ]]
}
expect "event log on: the image states ftpm-measured-boot: on, mode 0444" mb_states on
expect "event log off: the image states ftpm-measured-boot: off, mode 0444" mb_states off
expect "the NV recipe stops when optee-ftpm deployed no measured-boot statement" mb_missing
expect "the NV recipe sets no event-log selector of its own" none 'EVENT_LOG' "$nv"
rm -rf "${mb:?}"
expect "README: the image states measured boot at its path" has "$ROOT/docs/ftpm/README.md" '/usr/share/trusted-imx95/ftpm-measured-boot'

# nv_match TA OS: optee-os's trusted_imx95_ftpm_nv_match with the TA's deployed
# selection TA ("-" for no file) and OP-TEE's TRUSTED_IMX95_FTPM_NV OS.
nv_match() {
	local l body='' on=0 dd
	while IFS= read -r l || [ -n "$l" ]; do
		[ "$l" = 'trusted_imx95_ftpm_nv_match() {' ] && on=1
		[ "$on" = 1 ] && body+="$l"$'\n'
		[ "$on" = 1 ] && [ "$l" = '}' ] && break
	done <"$os_app"
	[ -n "$body" ] || return 2
	dd=$(mktemp -d "$TMP_ROOT/deploy.XXXXXX")
	mkdir -p "$dd/optee-ftpm"
	[ "$1" = - ] || printf '%s\n' "$1" >"$dd/optee-ftpm/ftpm-nv"
	(
		# The body reads both through eval, and calls bbfatal.
		# shellcheck disable=SC2329
		bbfatal() { echo "bbfatal: $*"; exit 1; }
		# shellcheck disable=SC2034
		DEPLOY_DIR_IMAGE=$dd TRUSTED_IMX95_FTPM_NV=$2
		eval "$body"
		trusted_imx95_ftpm_nv_match
	)
}
nv_match_ok() { nv_match "$1" "$2" >/dev/null; }
nv_match_refused() { # nv_match_refused TA OS TEXT...
	local o r=0 t
	o=$(nv_match "$1" "$2") || r=$?
	[ "$r" = 1 ] && [[ $o == "bbfatal: "* ]] || return 1
	shift 2
	for t in "$@"; do [[ $o == *"$t"* ]] || return 1; done
}
expect "optee-os's NV match passes a reefs TA under reefs" nv_match_ok reefs reefs
expect "optee-os's NV match passes an rpmb TA under rpmb" nv_match_ok rpmb rpmb
expect "optee-os's NV match stops an rpmb TA under reefs, naming both values" \
	nv_match_refused rpmb reefs 'TRUSTED_IMX95_FTPM_NV=rpmb' 'TRUSTED_IMX95_FTPM_NV=reefs'
expect "optee-os's NV match stops a reefs TA under rpmb, naming both values" \
	nv_match_refused reefs rpmb 'TRUSTED_IMX95_FTPM_NV=reefs' 'TRUSTED_IMX95_FTPM_NV=rpmb'
expect "optee-os's NV match stops when the TA deployed no selection" nv_match_refused - reefs 'deployed no NV selection'
rm -rf "$ck"
expect "the TA's measured-boot flag is set in the shared inc" ncstr "$flags" 'TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on] = "CFG_TA_MEASURED_BOOT=y '
expect "the recipes set no measured-boot flag of their own" none CFG_TA_MEASURED_BOOT= "$ftpm_bb" "$os_app"

# No RPMB key option is assigned anything but n, in the layer or its docs: OP-TEE
# never programs the key, so RPMB writes fail until the provisioning station has.
for o in "$wk" "$tk"; do
	for v in y 1 Y; do
		expect "no $v assignment of a RPMB key option in platform-image" tree_none "$o=$v" platform-image
		expect "no $v assignment of a RPMB key option in docs/ftpm" tree_none "$o=$v" docs/ftpm
	done
	expect "no ?= or += of a RPMB key option in platform-image" tree_none "$o ?=" platform-image
done
# CFG_RPMB_FS=y only inside the rpmb set (exactly one line carries it).
rpfs=$(git -C "$ROOT" grep -h 'CFG_RPMB_FS=y' -- platform-image | grep -v "^${sel}_CONF\[rpmb\] = " || true)
expect "CFG_RPMB_FS=y occurs only in the rpmb set" test "$rpfs" = "$rpset"

# tpm2-tools (owner decision 1873, queue item 463; plan 378 slice 6): the production image installs
# the EK package, which brings tpm2-tools through its RDEPENDS; the debug image
# requires the production image and names tpm2-tools as well.
expect "the debug image installs tpm2-tools" nc "$dbg" 'IMAGE_INSTALL.*tpm2-tools'
expect "the debug image requires the production image" nc "$dbg" '^require trusted-imx95-image\.bb$'
expect "the production image installs the EK package" nc "$img" '^IMAGE_INSTALL:append = " trusted-imx95-ftpm-ek"$'
no_tools() { ! nc "$1" 'tpm2-tools'; }
expect "the production image takes tpm2-tools only through the EK package" no_tools "$img"
ek_rec=$ROOT/platform-image/recipes-security/ftpm/trusted-imx95-ftpm-ek_1.0.bb
expect "the EK package needs tpm2-tools" nc "$ek_rec" '^RDEPENDS:\$\{PN\} = "tpm2-tools"$'

# no_private FILE: docs-check.py's shared host, IP and path rules, and no /home/ inside a longer path.
no_private() {
	python3 "$ROOT/scripts/docs-check.py" --files "$1" || return 1
	! grep -HnE '[^[:space:]]/home/' "$1"
}
for l in "see /home/someone/notes" "see src/home/notes"; do
	{ cat "$doc"; printf '%s\n' "$l"; } >"$TMP_ROOT/private.md"
	run no_private "$TMP_ROOT/private.md"
	check "negative: a page with '$l' is refused" 1 "private.md:$(grep -c '' "$TMP_ROOT/private.md"):"
done

# The documentation: exists, marks its defaults provisional, no internal detail.
expect "docs/ftpm/build.md exists" test -s "$doc"
expect "docs/ftpm/build.md says provisional" has "$doc" 'rovisional'
expect "docs/ftpm/build.md links to the fTPM design" has "$doc" 'README.md'
expect "docs/ftpm/README.md points to build.md" has "$ROOT/docs/ftpm/README.md" '(build.md)'
expect "docs/platform-image/build.md points to docs/ftpm/build.md" has "$ROOT/docs/platform-image/build.md" 'ftpm/build.md'
expect "docs/ftpm/build.md names no /home path" no_private "$doc"
expect "docs/ftpm/build.md names the NV selector" has "$doc" "$sel"
# shellcheck disable=SC2016 # markdown backticks, literal
expect "docs/ftpm/build.md names the reefs value" has "$doc" '`reefs`'
# shellcheck disable=SC2016 # markdown backticks, literal
expect "docs/ftpm/build.md names the rpmb value" has "$doc" '`rpmb`'
expect "docs/ftpm/build.md ties the selector to the design's question 1" has "$doc" '[question 1](README.md#open-questions-for-the-owner)'
# shellcheck disable=SC2016 # markdown backticks, literal
expect "docs/ftpm/build.md says the Yocto parse took rpmb and no Yocto build used it" has "$doc" 'the Yocto parse took `rpmb`, but no Yocto build built the image with `rpmb`'
# The image parse takes the selector (issue #378): the script passes it through,
# checks the recipe's value, and the parse under rpmb skips the debug image.
pdoc=$ROOT/docs/ftpm/rpmb-parse.md
pscript=$ROOT/scripts/platform-image-parse.sh
expect "docs/ftpm/rpmb-parse.md exists" test -s "$pdoc"
expect "docs/ftpm/rpmb-parse.md says PROPOSED" has "$pdoc" '> **Status: PROPOSED**'
expect "docs/ftpm/rpmb-parse.md names the NV selector" has "$pdoc" "$sel"
expect "docs/ftpm/rpmb-parse.md links build.md" has "$pdoc" '(build.md)'
expect "docs/ftpm/rpmb-parse.md names no /home path" no_private "$pdoc"
expect "docs/ftpm/rpmb-parse.md records the Yocto parse with rpmb" has "$pdoc" 'TRUSTED_IMX95_FTPM_NV=rpmb make platform-image-parse'
expect "docs/ftpm/rpmb-parse.md quotes the parse's OK line" has "$pdoc" 'platform-image-parse: OK'
expect "docs/ftpm/rpmb-parse.md quotes the parse's rpmb protection level line" has "$pdoc" "platform-image-parse: fTPM NV protection level 'ftpm-nv-level: RPMB' (optee-ftpm)"
expect "docs/ftpm/rpmb-parse.md records the default Yocto parse" has "$pdoc" '
make platform-image-parse
'
expect "docs/ftpm/rpmb-parse.md quotes the parse's reefs protection level line" has "$pdoc" "platform-image-parse: fTPM NV protection level 'ftpm-nv-level: REE FS, no rollback protection' (optee-ftpm)"
expect "docs/ftpm/rpmb-parse.md quotes the default parse checking the debug image" has "$pdoc" 'platform-image-parse: trusted-imx95-image-debug MACHINE='
expect "docs/ftpm/rpmb-parse.md quotes the debug image skipped" has "$pdoc" 'trusted-imx95-image-debug skipped under TRUSTED_IMX95_FTPM_NV=rpmb'
# shellcheck disable=SC2016 # markdown backticks, literal
expect "docs/ftpm/rpmb-parse.md says the image was not built with rpmb" has "$pdoc" 'The image was not built with `rpmb`'
expect "the parse script passes the selector through to bitbake" ncstr "$pscript" "BB_NUMBER_THREADS PARALLEL_MAKE $sel\""
expect "the parse script reads the selector from the fTPM recipe" ncstr "$pscript" "bitbake -e optee-ftpm"
# shellcheck disable=SC2016 # a shell test, literal
expect "the parse script skips the debug image under rpmb" ncstr "$pscript" '[ "$effective_nv" = rpmb ]'
expect "the parse script resolves the selection with the shared helper" ncstr "$pscript" 'scripts/ftpm-nv-select.sh'
expect "docs/ftpm/README.md names the NV selector" has "$ROOT/docs/ftpm/README.md" "$sel"
expect "docs/ftpm/README.md marks the RPMB frame route unconfirmed" has "$ROOT/docs/ftpm/README.md" 'Open, all **unconfirmed**'

# The measured-boot gaps read at the pinned sources (issue #298): a proposal,
# linked from the README and build.md, with no local path in it.
mbdoc=$ROOT/docs/ftpm/measured-boot.md
expect "docs/ftpm/measured-boot.md exists" test -s "$mbdoc"
expect "docs/ftpm/measured-boot.md says PROPOSED" has "$mbdoc" '> **Status: PROPOSED**'
expect "docs/ftpm/measured-boot.md marks board-only items" has "$mbdoc" '**unconfirmed (board)**'
expect "docs/ftpm/README.md links measured-boot.md" has "$ROOT/docs/ftpm/README.md" '(measured-boot.md#'
expect "docs/ftpm/build.md links measured-boot.md" has "$doc" '(measured-boot.md)'
expect "docs/ftpm/measured-boot.md names no /home path" no_private "$mbdoc"

# IMA measurement policy (issue #284, docs/hsm-self-defence/ima.md): shipped in
# the image, loaded by systemd, its three measure rules present, no appraise
# rule, and its root-file-system UUID the wks file's.
imadir=$ROOT/platform-image/recipes-security/ima
imapol=$imadir/files/ima-policy
imarec=$imadir/trusted-imx95-ima-policy_1.0.bb
sdappend=$ROOT/platform-image/recipes-core/systemd/systemd_%.bbappend
expect "the IMA policy file exists" test -f "$imapol"
expect "the IMA policy recipe ships the file" nc "$imarec" '^SRC_URI = "file://ima-policy"$'
expect "the IMA policy recipe installs /etc/ima/ima-policy" nc "$imarec" 'install -m 0644 \$\{UNPACKDIR\}/ima-policy \$\{D\}\$\{sysconfdir\}/ima/ima-policy'
expect "the IMA policy recipe packages /etc/ima/ima-policy" nc "$imarec" '^FILES:\$\{PN\} = "\$\{sysconfdir\}/ima/ima-policy"$'
expect "image installs the IMA policy recipe" nc "$img" 'IMAGE_INSTALL:append = ".* trusted-imx95-ima-policy( |")'
expect "systemd is built with its IMA setup" nc "$sdappend" '^PACKAGECONFIG:append = ".* ima( |")'
expect "the policy measures executed programs" nc "$imapol" '^measure func=BPRM_CHECK mask=MAY_EXEC$'
expect "the policy measures executable mappings" nc "$imapol" '^measure func=FILE_MMAP mask=MAY_EXEC$'
expect "the policy measures reads on the root file system" nc "$imapol" '^measure func=FILE_CHECK mask=MAY_READ fsuuid=[0-9a-f-]+$'
# only_measure FILE: every rule line is a measure rule (no appraise,
# dont_measure, audit or hash rule).
only_measure() {
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in '' | '#'*) continue ;; 'measure '*) ;; *) echo "not a measure rule: $l"; return 1 ;; esac
	done <"$1"
}
expect "every policy rule is a measure rule, none appraises" only_measure "$imapol"
cp "$imapol" "$TMP_ROOT/ima-appraise-policy"
echo 'appraise func=BPRM_CHECK appraise_type=imasig' >>"$TMP_ROOT/ima-appraise-policy"
run only_measure "$TMP_ROOT/ima-appraise-policy"
check "negative: a policy with an appraise rule fails" nonzero "not a measure rule: appraise func=BPRM_CHECK"
root_uuid='' pol_uuid=''
while IFS= read -r l || [ -n "$l" ]; do
	[[ $l =~ ^part\ /\ .*--fsuuid\ ([0-9a-f-]+) ]] && root_uuid=${BASH_REMATCH[1]}
done <"$wks"
while IFS= read -r l || [ -n "$l" ]; do
	[[ $l =~ ^measure\ func=FILE_CHECK\ .*fsuuid=([0-9a-f-]+)$ ]] && pol_uuid=${BASH_REMATCH[1]}
done <"$imapol"
expect "the wks file gives the root file system a fixed UUID" test -n "$root_uuid"
expect "the policy's fsuuid is the root file system's in the wks" test "$pol_uuid" = "$root_uuid"

finish
