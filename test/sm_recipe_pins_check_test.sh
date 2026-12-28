#!/usr/bin/env bash
# Tests for scripts/sm-recipe-pins-check.py. The meta-imx and meta-freescale
# trees are scratch trees written here at run time from sm.lock's values (the
# include chain and the variable names only, no recipe text); the repository
# side is a scratch copy of system-manager/, platform-image/ and
# scripts/sm-build.sh. No network.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
chk="$ROOT/scripts/sm-recipe-pins-check.py"

# lock_value <file> <key>: the value of key=value in a lock file.
lock_value() {
	local line
	while IFS= read -r line; do
		case "$line" in "$2="*) printf '%s\n' "${line#*=}" && return 0 ;; esac
	done <"$1"
	return 1
}

commit=$(lock_value "$ROOT/system-manager/sm.lock" sm_commit)
config=$(lock_value "$ROOT/system-manager/sm.lock" sm_config)
mode=$(lock_value "$ROOT/system-manager/sm.lock" sm_monitor_mode)
machine=$(lock_value "$ROOT/platform-image/manifest.lock" machine)
other=$(printf '%040d' 1)
rdir=meta-imx-bsp/recipes-bsp/imx-system-manager
inc=imx-system-manager.inc
bba=platform-image/recipes-bsp/imx-system-manager/imx-system-manager_%.bbappend

# w <file> <line...>: writes the lines to the file, making its directory.
w() {
	local f=$1
	shift
	mkdir -p "$(dirname "$f")"
	printf '%s\n' "$@" >"$f"
}

# trees <dir>: a scratch repo and the two layer trees under <dir>. The
# single-quoted lines are BitBake text: ${...} and a closing \ stay literal.
# shellcheck disable=SC2016,SC1003
trees() {
	local d=$1 mi=$1/meta-imx fs=$1/meta-freescale
	mkdir -p "$d/repo/scripts"
	cp -R "$ROOT/system-manager" "$ROOT/platform-image" "$d/repo/"
	cp "$ROOT/scripts/sm-build.sh" "$d/repo/scripts/"
	# The scratch image route carries none of the system-manager patches:
	# each case below adds the copies it tests.
	local p name line keep=()
	for p in "$d"/repo/system-manager/patches/*.patch; do
		rm -f "$d/repo/platform-image/recipes-bsp/imx-system-manager/files/${p##*/}"
	done
	while IFS= read -r line; do
		case "$line" in 'SRC_URI += "file://'*)
			name=${line#'SRC_URI += "file://'}
			name=${name%\"}
			if [ -e "$d/repo/system-manager/patches/$name" ]; then continue; fi
			;;
		esac
		keep+=("$line")
	done <"$d/repo/$bba"
	printf '%s\n' "${keep[@]}" >"$d/repo/$bba"
	w "$mi/meta-imx-bsp/conf/layer.conf" \
		'BBPATH .= ":${LAYERDIR}"' \
		'BBFILES += "${LAYERDIR}/recipes-*/*/*.bb \' \
		'            ${LAYERDIR}/recipes-*/*/*.bbappend"' \
		'BBFILE_COLLECTIONS += "fsl-bsp-release"' \
		'BBFILE_PATTERN_fsl-bsp-release := "^${LAYERDIR}/"' \
		'BBFILE_PRIORITY_fsl-bsp-release = "8"'
	w "$mi/meta-imx-bsp/conf/machine/$machine.conf" \
		'# scratch machine conf' \
		'MACHINEOVERRIDES =. "mx95:"' \
		'require conf/machine/include/imx95-evk.inc' \
		"SYSTEM_MANAGER_CONFIG = \"$config\""
	w "$mi/$rdir/imx-system-manager_2026q3.bb" \
		'SUMMARY = "scratch"' \
		'SRC_URI = "${IMX_SYSTEM_MANAGER_SRC};branch=${SRCBRANCH}"' \
		'IMX_SYSTEM_MANAGER_SRC ?= "git://example.invalid/imx-sm.git;protocol=https"' \
		'SRCBRANCH = "master"' \
		"SRCREV = \"$commit\"" \
		'' \
		"require $inc"
	w "$mi/$rdir/$inc" \
		'SYSTEM_MANAGER_CONFIG ?= "INVALID"' \
		'EXTRA_OEMAKE = "CONFIG=${SYSTEM_MANAGER_CONFIG} \' \
		'    M=${SYSTEM_MANAGER_MONITOR_MODE}"' \
		'SYSTEM_MANAGER_MONITOR_MODE ??= "2"' \
		'do_compile() {' \
		'    SRCREV="not read"' \
		'}' \
		'COMPATIBLE_MACHINE = "(mx95-generic-bsp)"'
	w "$fs/conf/layer.conf" \
		'BBPATH .= ":${LAYERDIR}"' \
		'BBFILES += "${LAYERDIR}/recipes-*/*/*.bb"' \
		'BBFILE_COLLECTIONS += "freescale-layer"' \
		'BBFILE_PATTERN_freescale-layer := "^${LAYERDIR}/"' \
		'BBFILE_PRIORITY_freescale-layer = "5"' \
		'BBFILES_DYNAMIC += " \' \
		'    arm-toolchain:${LAYERDIR}/dynamic-layers/arm-toolchain/*/*/*.bb \' \
		'"'
	w "$fs/conf/machine/include/imx95-evk.inc" \
		'require conf/machine/include/imx-base.inc' \
		'require conf/machine/include/arm/armv8-2a/tune-cortexa55.inc' \
		"SYSTEM_MANAGER_CONFIG = \"\${@'a' if d else 'b'}\""
	w "$fs/conf/machine/include/imx-base.inc" \
		'include conf/machine/include/fsl-default-settings.inc'
	# Every file the confs and recipes read is in a given tree, so the
	# good trees certify a PASS; an unread one is an UNKNOWN.
	w "$fs/conf/machine/include/fsl-default-settings.inc" '# scratch'
	w "$fs/conf/machine/include/arm/armv8-2a/tune-cortexa55.inc" '# scratch'
	w "$fs/conf/distro/poky.conf" '# scratch'
	w "$fs/dynamic-layers/arm-toolchain/recipes-bsp/imx-system-manager/imx-system-manager.inc" '# scratch'
	w "$fs/dynamic-layers/arm-toolchain/recipes-bsp/imx-system-manager/imx-system-manager_2026q1.bb" \
		'SRCBRANCH = "other"' \
		"SRCREV = \"$other\"" \
		'require imx-system-manager.inc'
}

# fresh <name>: a new copy of the good trees in $TMP_ROOT/<name>; sets T.
fresh() {
	T=$TMP_ROOT/$1
	trees "$T"
}

# The image's distro conf sets SYSTEM_MANAGER_MONITOR_MODE to sm_monitor_mode
# (line $dline); meta-imx's include above keeps NXP's weak default 2.
distro=platform-image/conf/distro/trusted-imx95.conf
dline=$(
	n=0
	while IFS= read -r line; do
		n=$((n + 1))
		case "$line" in 'SYSTEM_MANAGER_MONITOR_MODE '*) echo "$n" ;; esac
	done <"$ROOT/$distro"
)

# nodistro: drops that line from $T's distro conf, so meta-imx's value stands.
nodistro() {
	local keep=() line
	while IFS= read -r line; do
		case "$line" in 'SYSTEM_MANAGER_MONITOR_MODE '*) continue ;; esac
		keep+=("$line")
	done <"$T/repo/$distro"
	printf '%s\n' "${keep[@]}" >"$T/repo/$distro"
}

# full: runs the check on $T with both trees.
full() {
	run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale"
}

fresh good
full
check "good trees pass" 0 \
	"PASS srcrev: SRCREV $commit (meta-imx:$rdir/imx-system-manager_2026q3.bb:5) equals sm_commit" \
	"PASS config: SYSTEM_MANAGER_CONFIG $config (meta-imx:meta-imx-bsp/conf/machine/$machine.conf:4)" \
	"PASS monitor-mode: SYSTEM_MANAGER_MONITOR_MODE $mode ($distro:$dline) equals sm_monitor_mode" \
	"PASS layer-override: $distro:$dline sets SYSTEM_MANAGER_MONITOR_MODE to sm_monitor_mode $mode, the one assignment of it the layer makes" \
	"INFO branch: master (meta-imx:$rdir/imx-system-manager_2026q3.bb:4)" \
	"PASS recipe-path:" "PASS lock:" "PASS layer-override:" \
	"INFO recipe-selection: bitbake selects meta-imx:$rdir/imx-system-manager_2026q3.bb" \
	"whether or not arm-toolchain is in BBLAYERS" \
	"SUMMARY sm-recipe-pins: PASS"
if [[ "$OUT" == *UNKNOWN* ]]; then
	fail "good trees read every file" "$OUT"
else
	pass "good trees read every file"
fi

run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx"
check "meta-imx alone: the machine's include is not read, so UNKNOWN" 0 \
	"UNKNOWN recipe-selection: not run: needs --meta-freescale too" \
	"UNKNOWN parse: conf/machine/include/imx95-evk.inc (require at meta-imx:meta-imx-bsp/conf/machine/$machine.conf:3) is not read: not in the given trees" \
	"SUMMARY sm-recipe-pins: UNKNOWN"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --strict
check "--strict: an UNKNOWN exits 1, no --meta-freescale among them" 1 \
	"UNKNOWN recipe-selection: not run: needs --meta-freescale too" "SUMMARY sm-recipe-pins: UNKNOWN"

# The real repository, in-tree checks only: the image route carries every
# system-manager patch, so --strict-delta passes with one PASS per patch.
patches=("$ROOT"/system-manager/patches/*.patch)
run python3 "$chk" --tree-only --strict-delta
check "--tree-only --strict-delta on the repo: no FAIL, UNKNOWN for the distro conf's unread include" 0 \
	"UNKNOWN parse: conf/distro/poky.conf (require at platform-image/conf/distro/trusted-imx95.conf:3) is not read" \
	"PASS layer-override:" "SUMMARY sm-recipe-pins: UNKNOWN" \
	"is image-only: it fixes the build date"
if [[ "$OUT" == *FAIL* ]]; then
	fail "--tree-only --strict-delta on the repo prints no FAIL line" "$OUT"
else
	pass "--tree-only --strict-delta on the repo prints no FAIL line"
fi
n=0
for p in "${patches[@]}"; do
	name=${p#"$ROOT/"}
	case "$OUT" in *"PASS image-delta: $name is carried by the image route as platform-image/recipes-bsp/imx-system-manager/files/${p##*/} ("*) n=$((n + 1)) ;; esac
done
if [ "$n" -eq "${#patches[@]}" ] && [ "$n" -gt 0 ]; then
	pass "--tree-only --strict-delta: one image-delta PASS per patch ($n)"
else
	fail "--tree-only --strict-delta: one image-delta PASS per patch" "$n PASS lines for ${#patches[@]} patches"
fi

# A copy of the repository whose image copy of 0002 differs by one byte.
D=$(mktemp -d "$TMP_ROOT/onebyte.XXXXXX")
mkdir -p "$D/scripts"
cp -R "$ROOT/system-manager" "$ROOT/platform-image" "$D/"
cp "$ROOT/scripts/sm-build.sh" "$D/scripts/"
p2=("$D"/system-manager/patches/0002-*.patch)
c2=$D/platform-image/recipes-bsp/imx-system-manager/files/${p2[0]##*/}
if [ -f "$c2" ]; then
	first=$(dd if="$c2" bs=1 count=1 2>/dev/null)
	if [ "$first" = X ]; then flip=Y; else flip=X; fi
	printf '%s' "$flip" | dd of="$c2" bs=1 count=1 conv=notrunc 2>/dev/null
	run python3 "$chk" --root "$D" --tree-only --strict-delta
	check "an image copy of 0002 one byte off fails --strict-delta" 1 \
		"FAIL image-delta: ${p2[0]#"$D/"} is not carried by the image route" \
		"SUMMARY sm-recipe-pins: FAIL"
else
	fail "an image copy of 0002 one byte off fails --strict-delta" "the image has no copy ${c2#"$D/"}"
fi

# A byte-identical copy of 0003 under another name, added by a bbappend.
fresh carry
p3=("$T"/repo/system-manager/patches/0003-*.patch)
cp "${p3[0]}" "$T/repo/platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch"
printf '%s\n' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "a carried copy of 0003 passes" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch" \
	"INFO image-delta: system-manager/patches/0001-"
if [[ "$OUT" == *"INFO image-delta: system-manager/patches/0003-"* ]]; then
	fail "a carried copy of 0003 drops its INFO line" "$OUT"
else
	pass "a carried copy of 0003 drops its INFO line"
fi
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "--strict-delta with 0003 carried names 0001 and 0002 only" 1 \
	"FAIL image-delta: system-manager/patches/0001-" "FAIL image-delta: system-manager/patches/0002-"
if [[ "$OUT" == *"FAIL image-delta: system-manager/patches/0003-"* ]]; then
	fail "--strict-delta does not fail the carried 0003" "$OUT"
else
	pass "--strict-delta does not fail the carried 0003"
fi

# The same copy added by a bbappend for another recipe version is not carried.
fresh carry-other
p3=("$T"/repo/system-manager/patches/0003-*.patch)
cp "${p3[0]}" "$T/repo/platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch"
w "$T/repo/platform-image/recipes-bsp/imx-system-manager/imx-system-manager_2026q1.bbappend" \
	'SRC_URI += "file://0100-carried.patch"'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a patch added only for a version the image does not build is not carried" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"INFO image-delta: platform-image/recipes-bsp/imx-system-manager/imx-system-manager_2026q1.bbappend: the patches it adds are not counted as carried: it applies to no imx-system-manager recipe of version 2026q3"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "--tree-only cannot establish a versioned bbappend applies" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"imx-system-manager_2026q1.bbappend: the patches it adds are not counted as carried: the version of the recipe the image builds is not known"
mv "$T/repo/platform-image/recipes-bsp/imx-system-manager/imx-system-manager_2026q1.bbappend" \
	"$T/repo/platform-image/recipes-bsp/imx-system-manager/imx-system-manager_2026q3.bbappend"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale"
check "a bbappend for the version the image builds carries its patch" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route"

# A bbappend BitBake never reads carries nothing: outside the layer's BBFILES.
fresh carry-unread
p3=("$T"/repo/system-manager/patches/0003-*.patch)
d=$T/repo/platform-image/recipes-bsp/imx-system-manager/unread
mkdir -p "$d/files"
cp "${p3[0]}" "$d/files/0100-carried.patch"
w "$d/imx-system-manager_%.bbappend" 'SRC_URI += "file://0100-carried.patch"'
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a bbappend outside the layer's BBFILES carries nothing" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"unread/imx-system-manager_%.bbappend: the patches it adds are not counted as carried: BitBake never reads it: no BBFILES entry of platform-image/conf/layer.conf matches it"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a bbappend left out of the recipe is UNKNOWN" 1 \
	"UNKNOWN parse: bbappend platform-image/recipes-bsp/imx-system-manager/unread/imx-system-manager_%.bbappend not applied: BitBake does not read it"

# Nor one under BBMASK.
fresh carry-masked
p3=("$T"/repo/system-manager/patches/0003-*.patch)
cp "${p3[0]}" "$T/repo/platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch"
printf '%s\n' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
printf '%s\n' 'BBMASK += "/platform-image/recipes-bsp/imx-system-manager/"' >>"$T/repo/platform-image/conf/distro/trusted-imx95.conf"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a bbappend under BBMASK carries nothing" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"$bba: the patches it adds are not counted as carried: BitBake never reads it: BBMASK entry /platform-image/recipes-bsp/imx-system-manager/"

# A SRC_URI:remove in another layer's bbappend takes the carried copy out.
fresh carry-removed
p3=("$T"/repo/system-manager/patches/0003-*.patch)
cp "${p3[0]}" "$T/repo/platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch"
printf '%s\n' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
w "$T/meta-imx/$rdir/imx-system-manager_%.bbappend" 'SRC_URI:remove = "file://0100-carried.patch"'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a SRC_URI:remove in another layer uncredits the patch" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"is not counted as carried: SRC_URI:remove at meta-imx:$rdir/imx-system-manager_%.bbappend:1 takes file://0100-carried.patch out"
w "$T/meta-imx/$rdir/imx-system-manager_%.bbappend" 'SRC_URI:remove:pn-imx-oei = "file://0100-carried.patch"'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale"
check "a SRC_URI:remove scoped to another recipe leaves the patch carried" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route"

# The copy of a patch name BitBake fetches is the one FILESEXTRAPATHS finds
# first: := and = replace, the last :prepend goes first, a copy in an override
# subdirectory or in another bbappend's directory can shadow it.
# shellcheck disable=SC2016
td='${THISDIR}'
# same <file> / other <file>: a byte copy of 0003 / a copy that differs.
same() { mkdir -p "$(dirname "$1")" && cp "${p3[0]}" "$1"; }
other() { same "$1" && printf '%s\n' '# differs' >>"$1"; }
shadow() {
	fresh "$1"
	p3=("$T"/repo/system-manager/patches/0003-*.patch)
	sd=$T/repo/platform-image/recipes-bsp/imx-system-manager
}
shadow fep-replace
same "$sd/a/0101-shadow.patch"
other "$sd/b/0101-shadow.patch"
printf '%s\n' "FILESEXTRAPATHS := \"$td/a:\"" "FILESEXTRAPATHS := \"$td/b:\"" \
	'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a second FILESEXTRAPATHS := shadows the first directory's copy" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"INFO image-delta: platform-image/recipes-bsp/imx-system-manager/b/0101-shadow.patch (added at $bba:"
shadow fep-replace-credit
other "$sd/a/0101-shadow.patch"
same "$sd/b/0101-shadow.patch"
printf '%s\n' "FILESEXTRAPATHS := \"$td/a:\"" "FILESEXTRAPATHS := \"$td/b:\"" \
	'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "the copy in the directory the last FILESEXTRAPATHS := names is credited" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/b/0101-shadow.patch"
shadow fep-prepend
other "$sd/files/0101-shadow.patch"
same "$sd/a/0101-shadow.patch"
printf '%s\n' "FILESEXTRAPATHS:prepend := \"$td/a:\"" 'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "the last FILESEXTRAPATHS:prepend is searched first" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/a/0101-shadow.patch"
shadow fep-override-dir
same "$sd/files/0100-carried.patch"
other "$sd/files/mx95/0100-carried.patch"
printf '%s\n' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a different copy in an override subdirectory is not resolved" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"which one BitBake fetches depends on FILESOVERRIDES"
shadow fep-qualified
same "$sd/a/0101-shadow.patch"
printf '%s\n' "FILESEXTRAPATHS:prepend:mx95 := \"$td/a:\"" 'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "an override-qualified FILESEXTRAPATHS is not resolved" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"FILESEXTRAPATHS:prepend:mx95 :=: an override-qualified, :remove or combined form the check does not resolve"
shadow fep-two-bbappends
same "$sd/files/0100-carried.patch"
printf '%s\n' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
w "$T/repo/platform-image/recipes-extra/imx-system-manager/imx-system-manager_%.bbappend" \
	"FILESEXTRAPATHS:prepend := \"$td/files:\""
other "$T/repo/platform-image/recipes-extra/imx-system-manager/files/0100-carried.patch"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "different copies in two bbappends' directories are not resolved" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"which one BitBake fetches depends on the order it parses the bbappends in"
same "$T/repo/platform-image/recipes-extra/imx-system-manager/files/0100-carried.patch"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "identical copies in two bbappends' directories are credited" 1 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as"

# FILESEXTRAPATHS set in an include counts where the include sits in the
# bbappend, with THISDIR the include's directory.
shadow fep-include
same "$sd/files/0100-carried.patch"
other "$sd/inc/shadow/0100-carried.patch"
w "$sd/inc/shadow.inc" "FILESEXTRAPATHS:prepend := \"$td/shadow:\""
printf '%s\n' 'require inc/shadow.inc' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "an include that prepends a shadow directory with another copy fails" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"INFO image-delta: platform-image/recipes-bsp/imx-system-manager/inc/shadow/0100-carried.patch (added at $bba:"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "the shadow include fails with the meta-imx trees too" 1 \
	"FAIL image-delta: system-manager/patches/0003-"
shadow fep-include-credit
other "$sd/files/0100-carried.patch"
same "$sd/inc/shadow/0100-carried.patch"
w "$sd/inc/shadow.inc" "FILESEXTRAPATHS:prepend := \"$td/shadow:\""
printf '%s\n' 'require inc/shadow.inc' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "the copy in the include's shadow directory is the one credited" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/inc/shadow/0100-carried.patch"
shadow fep-include-missing
same "$sd/files/0100-carried.patch"
printf '%s\n' 'include no-such.inc' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "an include the check cannot read leaves the patch unestablished" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"it can set FILESEXTRAPATHS or FILESPATH"
# ${THISDIR} names the file being read only for :=. Every other operator keeps
# the reference and BitBake expands it later, for another file, so the copy
# beside the file that sets it is not the one searched.
shadow fep-include-lazy
other "$sd/files/0100-carried.patch"
same "$sd/inc/shadow/0100-carried.patch"
w "$sd/inc/shadow.inc" "FILESEXTRAPATHS:prepend = \"$td/shadow:\""
printf '%s\n' 'require inc/shadow.inc' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a deferred THISDIR in an include does not credit the include's copy" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"inc/shadow.inc:1: FILESEXTRAPATHS:prepend = $td/shadow:: $td in a deferred assignment"
shadow fep-lazy-bbappend
same "$sd/a/0101-shadow.patch"
printf '%s\n' "FILESEXTRAPATHS:prepend = \"$td/a:\"" 'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a deferred THISDIR in the bbappend does not credit its copy" 1 \
	"FAIL image-delta: system-manager/patches/0003-" "$td in a deferred assignment"
shadow fep-lazy-op
same "$sd/a/0101-shadow.patch"
printf '%s\n' "FILESEXTRAPATHS =. \"$td/a:\"" 'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a THISDIR under =. is deferred too" 1 \
	"FAIL image-delta: system-manager/patches/0003-" "$td in a deferred assignment"
for v in THISDIR FILE; do
	shadow "fep-set-$v"
	same "$sd/a/0101-shadow.patch"
	printf '%s\n' "$v = \"/elsewhere\"" "FILESEXTRAPATHS:prepend := \"$td/a:\"" \
		'SRC_URI += "file://0101-shadow.patch"' >>"$T/repo/$bba"
	run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
	check "an assignment to $v leaves THISDIR not established" 1 \
		"FAIL image-delta: system-manager/patches/0003-" \
		"$v is set in the files read, so $td is not established"
done
shadow fep-class
same "$sd/files/0100-carried.patch"
w "$T/repo/platform-image/classes/sm-fep.bbclass" 'FILESEXTRAPATHS:prepend := "/elsewhere:"'
printf '%s\n' 'inherit sm-fep' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a class that sets FILESEXTRAPATHS leaves the patch unestablished" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"class platform-image/classes/sm-fep.bbclass sets FILESEXTRAPATHS"
shadow fep-filespath
same "$sd/files/0100-carried.patch"
printf '%s\n' 'FILESPATH = "/elsewhere"' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a bbappend that sets FILESPATH leaves the patch unestablished" 1 \
	"FAIL image-delta: system-manager/patches/0003-" "sets the search path itself"
shadow fep-meta-imx
same "$sd/files/0100-carried.patch"
printf '%s\n' 'SRC_URI += "file://0100-carried.patch"' >>"$T/repo/$bba"
w "$T/meta-imx/$rdir/imx-system-manager_%.bbappend" "FILESEXTRAPATHS:prepend := \"$td/files:\""
other "$T/meta-imx/$rdir/files/0100-carried.patch"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a meta-imx bbappend's directory with another copy is not resolved" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"which one BitBake fetches depends on the order it parses the bbappends in"

# A patch counts as carried only when it is a word of the final SRC_URI
# BitBake fetches, whatever order the bbappends are parsed in.
carry() {
	shadow "$1"
	shift
	xa=$T/repo/platform-image/recipes-a/imx-system-manager/imx-system-manager_%.bbappend
	same "$sd/files/0100-carried.patch"
	printf '%s\n' "$@" >>"$T/repo/$bba"
}
notcarried() {
	run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
	check "$1" 1 "FAIL image-delta: system-manager/patches/0003-" \
		"0100-carried.patch (added at $bba:" "is not counted as carried: " "$2"
}
carry src-unset 'SRC_URI += "file://0100-carried.patch"' 'unset SRC_URI'
notcarried "a patch an unset in the same bbappend drops is not carried" \
	"file://0100-carried.patch is not in the final SRC_URI"
check "an unset of SRC_URI fails layer-override" 1 \
	"FAIL layer-override: $bba:10 unsets SRC_URI for imx-system-manager (unset SRC_URI)"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "the unset drops the patch with the meta-imx trees too" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"file://0100-carried.patch is not in the final SRC_URI"
carry src-replace-later 'SRC_URI += "file://0100-carried.patch"' \
	'SRC_URI = "git://example.invalid/sm.git;protocol=https"'
notcarried "a later replacement in the same bbappend drops the patch" \
	"file://0100-carried.patch is not in the final SRC_URI"
carry src-replace-other 'SRC_URI += "file://0100-carried.patch"'
w "$xa" 'SRC_URI = "git://example.invalid/sm.git;protocol=https"'
notcarried "a replacement in another bbappend leaves the patch unestablished" \
	"whether it is in the final SRC_URI is not established: platform-image/recipes-a/imx-system-manager/imx-system-manager_%.bbappend:1: SRC_URI = in another bbappend replaces or joins onto SRC_URI, and whether it comes before or after imx-system-manager_%.bbappend depends on the bbappend order"
carry src-replace-meta-imx 'SRC_URI += "file://0100-carried.patch"'
w "$T/meta-imx/$rdir/imx-system-manager_%.bbappend" \
	'SRC_URI = "git://example.invalid/sm.git;protocol=https"'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a replacement in a meta-imx bbappend leaves the patch not carried" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"0100-carried.patch (added at $bba:" "SRC_URI = in another bbappend replaces"
carry src-append-joins 'SRC_URI:append = "file://0100-carried.patch"'
notcarried "an :append with no leading space joins onto the last item" \
	"file://0100-carried.patch is not in the final SRC_URI"
check "an :append that joins fails layer-override" 1 \
	"joins text onto an existing SRC_URI item for imx-system-manager"
carry src-append-spaced 'SRC_URI:append = " file://0100-carried.patch"'
run python3 "$chk" --root "$T/repo" --tree-only
check "an :append with a leading space carries the patch" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch"
carry src-dot-join 'SRC_URI += "file://0100-carried.patch"' 'SRC_URI .= ";apply=no"'
notcarried "a .= joined onto the patch item drops it" \
	"file://0100-carried.patch is not in the final SRC_URI"
carry src-other-join 'SRC_URI:append = " file://0100-carried.patch"'
w "$xa" 'SRC_URI:append = ";apply=no"'
notcarried "an :append in another bbappend that joins onto a word is order-dependent" \
	"SRC_URI:append = in another bbappend joins onto the neighbouring SRC_URI word"
carry src-override 'SRC_URI += "file://0100-carried.patch"' \
	'SRC_URI:mx95 = "git://example.invalid/sm.git;protocol=https"'
notcarried "an override-qualified SRC_URI leaves the patch unestablished" \
	"SRC_URI:mx95 is an override-qualified form whose effect depends on OVERRIDES"
carry src-pn-conf 'SRC_URI += "file://0100-carried.patch"'
printf '%s\n' 'SRC_URI:pn-imx-system-manager = "git://example.invalid/sm.git;protocol=https"' \
	>>"$T/repo/platform-image/conf/distro/trusted-imx95.conf"
notcarried "a pn- scoped replacement in the distro conf leaves the patch unestablished" \
	"SRC_URI:pn-imx-system-manager replaces SRC_URI for the recipe through OVERRIDES"
carry src-pn-append 'SRC_URI:pn-imx-system-manager:append = " file://0100-carried.patch"'
notcarried "an :append to the pn- override variable leaves the patch unestablished" \
	"appends to an override variable that then replaces SRC_URI"
check "an :append to the pn- override variable fails layer-override" 1 \
	"sets SRC_URI through an override variable for imx-system-manager"
carry src-old-syntax 'SRC_URI += "file://0100-carried.patch"' \
	'SRC_URI_append = " file://0100-carried.patch"'
notcarried "the old _append syntax leaves the patch unestablished" \
	"SRC_URI_append uses the old override syntax"
check "the old _append syntax on SRC_URI fails layer-override" 1 \
	"uses the old override syntax on a pin for imx-system-manager"
# ${SRC_URI} is BitBake text and stays literal.
# shellcheck disable=SC2016
carry src-immediate 'SRC_URI := "${SRC_URI} file://0100-carried.patch"'
notcarried "SRC_URI := leaves the patch unestablished" "SRC_URI := expands at once"
carry src-anon 'SRC_URI += "file://0100-carried.patch"' 'python __anonymous () {' \
	'    d.setVar("SRC_URI", "")' '}'
notcarried "anonymous python leaves the patch unestablished" \
	"python that runs at parse time"
carry src-blind 'SRC_URI += "file://0100-carried.patch"' 'frobnicate SRC_URI'
notcarried "a statement the parser cannot read leaves the patch unestablished" \
	"text the check does not read can set SRC_URI"

# carried <name> <file:line> [rc [text...]]: the patch is credited, added at
# file:line; the check exits rc (0 by default) and prints each text.
carried() {
	local name=$1 at=$2 rc=${3:-0}
	shift 2
	[ $# -eq 0 ] || shift
	run python3 "$chk" --root "$T/repo" --tree-only
	check "$name" "$rc" "PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/files/0100-carried.patch (added at $at, same SHA-256)" "$@"
}
# dropped <name> [text...]: the patch is not credited; --strict-delta fails.
dropped() {
	local name=$1
	shift
	run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
	check "$name" 1 "FAIL image-delta: system-manager/patches/0003-" "$@"
}
# Patch parameters are read from the expanded word, as BitBake reads them.
# shellcheck disable=SC2016
carry apply-expanded 'SM_APPLY = "no"' 'SRC_URI += "file://0100-carried.patch;apply=${SM_APPLY}"'
dropped "an apply= that expands to no carries nothing"
for v in false No 0 n f; do
	carry "apply-$v" "SRC_URI += \"file://0100-carried.patch;apply=$v\""
	dropped "apply=$v carries nothing"
done
carry apply-bad 'SRC_URI += "file://0100-carried.patch;apply=maybe"'
dropped "an apply= that is not a boolean leaves the patch unestablished" \
	"file://0100-carried.patch;apply=maybe (added at $bba:" "apply=maybe is not a value BitBake reads as yes or no"
carry apply-novalue 'SRC_URI += "file://0100-carried.patch;apply"'
dropped "a parameter with no value leaves the patch unestablished" \
	"its parameter apply has no value, which BitBake rejects"
# shellcheck disable=SC2016
carry apply-unset 'SRC_URI += "file://0100-carried.patch;apply=${SM_NOT_SET}"'
dropped "an apply= that does not expand leaves the patch unestablished" \
	"the SRC_URI value does not expand"
for p in mindate=20260101 maxdate=20260101 minrev=0 maxrev=f rev=0 notrev=0 minver=1 maxver=1 \
	patchdir=other striplevel=0 pnum=2; do
	carry "cond-${p%%=*}" "SRC_URI += \"file://0100-carried.patch;$p\""
	dropped "a $p parameter leaves the patch unestablished" \
		"its ${p%%=*}= parameter decides whether or how BitBake applies it"
done
carry cond-strip1 'SRC_URI += "file://0100-carried.patch;striplevel=1"'
carried "striplevel=1 carries the patch" "$bba:9"
carry packed 'SRC_URI += "file://0100-carried.patch.gz"'
dropped "a compressed patch is not compared" \
	"file://0100-carried.patch.gz (added at $bba:" "BitBake applies it decompressed"
carry apply-true 'SRC_URI += "file://0100-carried.txt;apply=true"'
same "$sd/files/0100-carried.txt"
run python3 "$chk" --root "$T/repo" --tree-only
check "apply=true carries a file whatever its name" 0 \
	"PASS image-delta: ${p3[0]#"$T/repo/"} is carried by the image route as platform-image/recipes-bsp/imx-system-manager/files/0100-carried.txt"
# shellcheck disable=SC2016
carry name-expanded 'SM_P = "0100-carried.patch"' 'SRC_URI += "file://${SM_P}"'
carried "a patch name that is an expansion carries the patch" "$bba:10" 1 \
	"FAIL layer-override: $bba:10 adds a SRC_URI item that holds an expansion"
# shellcheck disable=SC2016
carry list-expanded 'SM_EXTRA = "file://0100-carried.patch"' 'SRC_URI += "${SM_EXTRA}"'
carried "a variable that expands to the patch item carries the patch" "$bba:10" 1 \
	"FAIL layer-override: $bba:10 adds a SRC_URI item that is not file://"
# shellcheck disable=SC2016
carry name-many 'SM_P = "0100-carried.patch git://example.invalid/other.git;protocol=https"' \
	'SRC_URI += "file://${SM_P}"'
run python3 "$chk" --root "$T/repo" --tree-only
check "a file:// item whose expansion adds another item fails layer-override" 1 \
	"FAIL layer-override: $bba:10 adds a SRC_URI item that holds an expansion"
carry name-quoted 'SRC_URI += "file://0100%2Dcarried.patch"'
carried "a URL-quoted patch name carries the patch" "$bba:9"
carry other-scheme 'SRC_URI += "https://example.invalid/0100-carried.patch"'
dropped "a patch fetched over https is not compared" \
	"over https://, not from a file the check can hash"
# Patches added in a file the bbappend requires, includes or inherits count.
for k in require include; do
	carry "inc-$k" "$k sm-patches.inc"
	w "$sd/sm-patches.inc" 'SRC_URI += "file://0100-carried.patch"'
	carried "a patch added in a file the bbappend reads with $k carries the patch" \
		"platform-image/recipes-bsp/imx-system-manager/sm-patches.inc:1"
done
carry inc-class 'inherit sm-patches'
w "$T/repo/platform-image/classes/sm-patches.bbclass" 'SRC_URI += "file://0100-carried.patch"'
carried "a patch added in a class the bbappend inherits carries the patch" \
	"platform-image/classes/sm-patches.bbclass:1"
carry inc-apply-no 'require sm-patches.inc'
# shellcheck disable=SC2016
w "$sd/sm-patches.inc" 'SM_APPLY = "no"' 'SRC_URI += "file://0100-carried.patch;apply=${SM_APPLY}"'
dropped "an expanded apply=no in a required file carries nothing"
# A deferred class an external layer's recipe inherits reads after every
# bbappend; its SRC_URI = drops the patch.
carry defer-class-src 'SRC_URI += "file://0100-carried.patch"'
w "$T/meta-imx/meta-imx-bsp/classes/sm-late.bbclass" 'SRC_URI = "git://example.invalid/sm.git;protocol=https"'
printf '%s\n' 'inherit_defer sm-late' >>"$T/meta-imx/$rdir/imx-system-manager_2026q3.bb"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a deferred class's SRC_URI = after the bbappends drops the patch" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"0100-carried.patch (added at $bba:9) is not counted as carried: "

# BitBake applies the patches in do_patch: a recipe that deletes the task,
# skips it or gives it another body applies none of them.
carry patch-deltask 'SRC_URI += "file://0100-carried.patch"' 'deltask do_patch'
notcarried "a bbappend that deletes do_patch carries nothing" "$bba:10: deltask deletes do_patch"
carry patch-noexec 'SRC_URI += "file://0100-carried.patch"' 'do_patch[noexec] = "1"'
notcarried "do_patch[noexec] carries nothing" "$bba:10: do_patch[noexec] is set"
carry patch-noexec-zero 'SRC_URI += "file://0100-carried.patch"' 'do_patch[noexec] ?= "0"'
notcarried "do_patch[noexec] = 0, a true string to BitBake, carries nothing" \
	"$bba:10: do_patch[noexec] is set"
carry patch-deltask-bare 'SRC_URI += "file://0100-carried.patch"' 'deltask do_fetch patch'
notcarried "deltask of patch, without do_, carries nothing" "$bba:10: deltask deletes do_patch"
# shellcheck disable=SC2016
carry patch-deltask-var 'SRC_URI += "file://0100-carried.patch"' 'GONE = "do_patch"' 'deltask ${GONE}'
notcarried "a deltask whose list expands to do_patch carries nothing" "$bba:11: deltask deletes do_patch"
# shellcheck disable=SC2016
carry patch-deltask-unset 'SRC_URI += "file://0100-carried.patch"' 'deltask ${NOT_SET}'
notcarried "a deltask list the check cannot expand carries nothing" \
	"$bba:10: the task list of deltask is not resolved"
carry patch-body 'SRC_URI += "file://0100-carried.patch"' 'do_patch() {' '    :' '}'
notcarried "a bbappend that gives do_patch a body carries nothing" "$bba:10: do_patch() { defines do_patch"
carry patch-prepend 'SRC_URI += "file://0100-carried.patch"' 'python do_patch:prepend() {' \
	"    d.setVar('SRC_URI', '')" '}'
notcarried "a python do_patch:prepend carries nothing" "$bba:10: python do_patch:prepend() { defines do_patch"
carry patch-prefuncs 'SRC_URI += "file://0100-carried.patch"' 'do_patch[prefuncs] += "sm_drop"'
notcarried "do_patch[prefuncs] carries nothing" "$bba:10: do_patch[prefuncs] is set"
carry patch-unset 'SRC_URI += "file://0100-carried.patch"' 'unset do_patch'
notcarried "an unset of do_patch carries nothing" "$bba:10: unset do_patch"
carry patch-export 'SRC_URI += "file://0100-carried.patch"' 'inherit sm-noapply'
w "$T/repo/platform-image/classes/sm-noapply.bbclass" 'sm_noapply_do_patch() {' '    :' '}' \
	'EXPORT_FUNCTIONS do_configure do_patch'
notcarried "a class that exports its do_patch carries nothing" \
	"platform-image/classes/sm-noapply.bbclass:4: EXPORT_FUNCTIONS exports do_patch"
carry patch-doc 'SRC_URI += "file://0100-carried.patch"' 'do_patch[doc] = "patches"'
carried "a do_patch[doc] still carries the patch" "$bba:9"
carry patch-inc-deltask 'SRC_URI += "file://0100-carried.patch"'
printf '%s\n' 'deltask do_patch' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a deltask do_patch in the meta-imx include carries nothing" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"is not counted as carried: meta-imx:$rdir/$inc:9: deltask deletes do_patch"
carry patch-conf-noexec 'SRC_URI += "file://0100-carried.patch"'
printf '%s\n' 'do_patch[noexec] = "1"' >>"$T/meta-imx/meta-imx-bsp/conf/machine/$machine.conf"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a do_patch[noexec] in the machine conf carries nothing" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"is not counted as carried: meta-imx:meta-imx-bsp/conf/machine/$machine.conf:5: do_patch[noexec] is set"

# FAIL mutants.
fresh srcrev-inc
printf '%s\n' "SRCREV = \"$other\"" >>"$T/meta-imx/$rdir/$inc"
full
check "another SRCREV in the .inc fails" 1 \
	"FAIL srcrev: SRCREV $other (meta-imx:$rdir/$inc:9) is not sm_commit $commit"

fresh config-inc
w "$T/meta-imx/meta-imx-bsp/conf/machine/$machine.conf" \
	'require conf/machine/include/imx95-evk.inc'
w "$T/meta-freescale/conf/machine/include/imx95-evk.inc" \
	'SYSTEM_MANAGER_CONFIG = "mx95evk"'
full
check "another SYSTEM_MANAGER_CONFIG in the machine's include fails" 1 \
	"FAIL config: SYSTEM_MANAGER_CONFIG mx95evk (meta-freescale:conf/machine/include/imx95-evk.inc:1) is not sm_config $config"

fresh config-masked
w "$T/meta-freescale/conf/machine/include/imx95-evk.inc" \
	'SYSTEM_MANAGER_CONFIG = "mx95evk"'
full
check "the machine conf's own line wins over its include" 0 \
	"PASS config: SYSTEM_MANAGER_CONFIG $config (meta-imx:meta-imx-bsp/conf/machine/$machine.conf:4)"

fresh mode
nodistro
w "$T/meta-imx/$rdir/$inc" 'SYSTEM_MANAGER_MONITOR_MODE ??= "1"'
full
check "SYSTEM_MANAGER_MONITOR_MODE ??= 1 fails" 1 \
	"FAIL monitor-mode: SYSTEM_MANAGER_MONITOR_MODE 1 (meta-imx:$rdir/$inc:1) is not sm_monitor_mode $mode"

# The distro conf's plain = beats meta-imx's weak default; without it NXP's 2 stands.
fresh mode-nodistro
nodistro
full
check "without the distro conf's line, meta-imx's default 2 fails a mode $mode lock" 1 \
	"FAIL monitor-mode: SYSTEM_MANAGER_MONITOR_MODE 2 (meta-imx:$rdir/$inc:4) is not sm_monitor_mode $mode" \
	"PASS layer-override: no file under platform-image/ sets"
fresh mode-weak
w "$T/meta-imx/$rdir/$inc" 'SYSTEM_MANAGER_MONITOR_MODE ??= "1"'
full
check "the distro conf's line beats a meta-imx ??= 1" 0 \
	"PASS monitor-mode: SYSTEM_MANAGER_MONITOR_MODE $mode ($distro:$dline) equals sm_monitor_mode"

# The distro conf may set it once, plainly, to the lock's value; nothing else.
fresh distro-differs
nodistro
printf '%s\n' 'SYSTEM_MANAGER_MONITOR_MODE = "2"' >>"$T/repo/$distro"
full
check "a distro conf value that differs from the lock fails" 1 \
	"sets SYSTEM_MANAGER_MONITOR_MODE to \"2\", not sm_monitor_mode \"$mode\" (SYSTEM_MANAGER_MONITOR_MODE = \"2\"); the distro conf sets it once, plainly, to sm_monitor_mode" \
	"FAIL monitor-mode: SYSTEM_MANAGER_MONITOR_MODE 2 ($distro:"
run python3 "$chk" --root "$T/repo" --tree-only
check "--tree-only: a distro conf value that differs from the lock fails" 1 \
	"FAIL layer-override: $distro:" "not sm_monitor_mode \"$mode\""
fresh distro-twice
printf '%s\n' "SYSTEM_MANAGER_MONITOR_MODE = \"$mode\"" >>"$T/repo/$distro"
full
check "a second distro conf assignment fails, even of the lock's value" 1 \
	"sets SYSTEM_MANAGER_MONITOR_MODE a second time (first at $distro:$dline)"
fresh distro-weak
nodistro
printf '%s\n' "SYSTEM_MANAGER_MONITOR_MODE ?= \"$mode\"" >>"$T/repo/$distro"
full
check "a ?= in the distro conf fails" 1 \
	"sets SYSTEM_MANAGER_MONITOR_MODE with ?=, not a plain ="
fresh distro-override
nodistro
printf '%s\n' "SYSTEM_MANAGER_MONITOR_MODE:mx95 = \"$mode\"" >>"$T/repo/$distro"
# With the layers given the parse stops on the override (exit 2); the
# in-tree check alone names it.
run python3 "$chk" --root "$T/repo" --tree-only
check "an override in the distro conf fails" 1 \
	"sets SYSTEM_MANAGER_MONITOR_MODE through an override or a flag"

# make takes the last M= and CONFIG= on its command line.
fresh make-args
full
check "make gets the locked M= and CONFIG= from EXTRA_OEMAKE" 0 \
	"PASS monitor-mode: make gets M=$mode from EXTRA_OEMAKE, equal to sm_monitor_mode" \
	"PASS config: make gets CONFIG=$config from EXTRA_OEMAKE, equal to sm_config"
fresh make-m-append
printf '%s\n' 'EXTRA_OEMAKE:append = " M=1"' >>"$T/repo/$bba"
full
check "an EXTRA_OEMAKE:append of M=1 with the locked mode fails" 1 \
	"FAIL monitor-mode: make gets M=1, the last of 2 M= in EXTRA_OEMAKE, not sm_monitor_mode $mode"
run python3 "$chk" --root "$T/repo" --tree-only
check "an EXTRA_OEMAKE:append of M=1 fails layer-override under --tree-only" 1 \
	"FAIL layer-override: $bba:9 passes M= or CONFIG= to make for imx-system-manager (EXTRA_OEMAKE:append = \" M=1\"); make takes them from the locked SYSTEM_MANAGER_* variables only"
fresh make-config
printf '%s\n' 'EXTRA_OEMAKE += "CONFIG=other"' >>"$T/meta-imx/$rdir/$inc"
full
check "an EXTRA_OEMAKE += CONFIG=other in the meta-imx include fails" 1 \
	"FAIL config: make gets CONFIG=other, the last of 2 CONFIG= in EXTRA_OEMAKE, not sm_config $config"
fresh make-join
printf '%s\n' 'EXTRA_OEMAKE .= "1"' >>"$T/meta-imx/$rdir/$inc"
full
check "an EXTRA_OEMAKE .= joined onto M= fails" 1 \
	"FAIL monitor-mode: make gets M=${mode}1, the last of 1 M= in EXTRA_OEMAKE, not sm_monitor_mode $mode"
fresh make-remove
printf '%s\n' 'EXTRA_OEMAKE:remove = "M=1"' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "an EXTRA_OEMAKE the check cannot resolve is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: the arguments EXTRA_OEMAKE passes to make are not established: EXTRA_OEMAKE:remove is not resolved"
fresh make-ref
# shellcheck disable=SC2016 # BitBake text: the ${...} stays literal
printf '%s\n' 'EXTRA_OEMAKE += "${SM_EXTRA_ARGS}"' 'SM_EXTRA_ARGS = "M=1"' >>"$T/meta-imx/$rdir/$inc"
full
check "an M= reached through a reference in EXTRA_OEMAKE fails" 1 \
	"FAIL monitor-mode: make gets M=1, the last of 2 M= in EXTRA_OEMAKE, not sm_monitor_mode $mode"
# The fetcher takes a named item's revision from SRCREV_<name>.
fresh srcrev-named
# shellcheck disable=SC2016 # BitBake text: the ${...} stays literal
printf '%s\n' 'SRC_URI = "${IMX_SYSTEM_MANAGER_SRC};branch=${SRCBRANCH};name=sm"' \
	"SRCREV_sm = \"$other\"" >>"$T/meta-imx/$rdir/$inc"
full
check "SRCREV equal to sm_commit with a different SRCREV_sm fails" 1 \
	"FAIL srcrev: SRCREV_sm $other (meta-imx:$rdir/$inc:10) is not sm_commit $commit"
fresh srcrev-rev
printf '%s\n' "SRC_URI = \"\${IMX_SYSTEM_MANAGER_SRC};branch=\${SRCBRANCH};rev=$other\"" >>"$T/meta-imx/$rdir/$inc"
full
check "a rev= on the git item that is not sm_commit fails" 1 \
	"FAIL srcrev: the git item's rev= $other (SRC_URI) is not sm_commit $commit"
fresh make-ref-value
# shellcheck disable=SC2016 # BitBake text: the ${...} stays literal
printf '%s\n' 'SM_ARGS = "unused M=1"' 'EXTRA_OEMAKE += "OTHER=${SM_ARGS}"' >>"$T/meta-imx/$rdir/$inc"
full
check "an M= a reference adds inside another assignment's value fails" 1 \
	"FAIL monitor-mode: make gets M=1, the last of 2 M= in EXTRA_OEMAKE, not sm_monitor_mode $mode"
# make takes every assignment operator on its command line, not only =.
fresh make-colon
printf '%s\n' 'EXTRA_OEMAKE:append = " M:=1"' >>"$T/repo/$bba"
full
check "an EXTRA_OEMAKE:append of M:=1 with the locked mode fails" 1 \
	"FAIL monitor-mode: make gets M=1, the last of 2 M= in EXTRA_OEMAKE, not sm_monitor_mode $mode"
run python3 "$chk" --root "$T/repo" --tree-only
check "an EXTRA_OEMAKE:append of M:=1 fails layer-override under --tree-only" 1 \
	"FAIL layer-override: $bba:9 passes M= or CONFIG= to make for imx-system-manager (EXTRA_OEMAKE:append = \" M:=1\"); make takes them from the locked SYSTEM_MANAGER_* variables only"
fresh make-config-assign
printf '%s\n' "EXTRA_OEMAKE += \"'CONFIG ::= other'\"" >>"$T/meta-imx/$rdir/$inc"
full
check "an EXTRA_OEMAKE += 'CONFIG ::= other' fails" 1 \
	"FAIL config: make gets CONFIG=other, the last of 2 CONFIG= in EXTRA_OEMAKE, not sm_config $config"
fresh make-plus
printf '%s\n' 'EXTRA_OEMAKE += "M+=1"' >>"$T/meta-imx/$rdir/$inc"
full
check "an M+=1 after the locked M= fails" 1 \
	"FAIL monitor-mode: make gets M=$mode 1, the last of 2 M= in EXTRA_OEMAKE, not sm_monitor_mode $mode"
fresh make-cond
printf '%s\n' 'EXTRA_OEMAKE += "M?=1"' >>"$T/meta-imx/$rdir/$inc"
full
check "an M?=1 after the locked M= leaves the locked mode" 0 \
	"PASS monitor-mode: make gets M=$mode from EXTRA_OEMAKE, equal to sm_monitor_mode"
fresh make-shell
printf '%s\n' 'EXTRA_OEMAKE += "M!=true"' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "an M!= from a shell command is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: the arguments EXTRA_OEMAKE passes to make are not established: EXTRA_OEMAKE sets M from a shell command: M!=true"
fresh make-eval
printf '%s\n' 'EXTRA_OEMAKE += "--eval=M=1"' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a make --eval is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: the arguments EXTRA_OEMAKE passes to make are not established: EXTRA_OEMAKE passes make text to evaluate: --eval=M=1"
fresh make-unparsed
printf '%s\n' 'EXTRA_OEMAKE += "M:x=1"' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "an argument with = the check does not parse is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: the arguments EXTRA_OEMAKE passes to make are not established: EXTRA_OEMAKE passes make an argument the check does not parse: M:x=1"
# make can get arguments outside EXTRA_OEMAKE: a bbappend's do_compile, or
# MAKEFLAGS in its environment.
fresh make-task
w "$T/meta-imx/$rdir/imx-system-manager_2026q3.bbappend" 'do_compile() {' '    oe_runmake M=1' '}'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a bbappend's do_compile is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: make gets M=$mode from EXTRA_OEMAKE, but meta-imx:$rdir/imx-system-manager_2026q3.bbappend:1 defines or extends do_compile"
fresh make-task-inc
w "$T/meta-imx/$rdir/imx-system-manager_2026q3.bbappend" 'require sm-compile.inc'
w "$T/meta-imx/$rdir/sm-compile.inc" 'do_compile() {' '    oe_runmake M=1' '}'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a do_compile in an include a bbappend requires is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: make gets M=$mode from EXTRA_OEMAKE, but meta-imx:$rdir/sm-compile.inc:1 defines or extends do_compile"
fresh make-task-class
w "$T/meta-imx/$rdir/imx-system-manager_2026q3.bbappend" 'inherit sm-compile'
w "$T/meta-imx/meta-imx-bsp/classes/sm-compile.bbclass" 'do_compile() {' '    oe_runmake M=1' '}'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a do_compile in a class a bbappend inherits is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: make gets M=$mode from EXTRA_OEMAKE, but meta-imx:meta-imx-bsp/classes/sm-compile.bbclass:1 defines or extends do_compile"
fresh make-env
printf '%s\n' 'export MAKEFLAGS = "M=1"' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "an export MAKEFLAGS is UNKNOWN, not PASS" 1 \
	"UNKNOWN monitor-mode: make gets M=$mode from EXTRA_OEMAKE, but meta-imx:$rdir/$inc:9 sets MAKEFLAGS, which make reads from its environment"
fresh make-task-layer
printf '%s\n' 'do_compile:append() {' '    oe_runmake M=1' '}' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "a do_compile in the layer's bbappend fails layer-override" 1 \
	"FAIL layer-override: $bba:9 defines or extends do_compile, which decides make's command line for imx-system-manager (do_compile:append() {); make takes its arguments from the recipe's EXTRA_OEMAKE only"

fresh mode-layer
nodistro
printf '%s\n' 'SYSTEM_MANAGER_MONITOR_MODE = "1"' >>"$T/meta-imx/meta-imx-bsp/conf/layer.conf"
full
check "SYSTEM_MANAGER_MONITOR_MODE = 1 in a layer.conf beats the recipe default and fails" 1 \
	"FAIL monitor-mode: SYSTEM_MANAGER_MONITOR_MODE 1 (meta-imx:meta-imx-bsp/conf/layer.conf:7) is not sm_monitor_mode $mode"

fresh anon-bbappend
printf '%s\n' 'python () {' "    d.setVar('SRCREV', '$other')" '}' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "anonymous python in the layer's bbappend fails" 1 \
	"FAIL layer-override: $bba:9 anonymous python for imx-system-manager (python () {)"

fresh anon-inc
printf '%s\n' 'python __anonymous () {' "    d.setVar('SRCREV', '$other')" '}' >>"$T/meta-imx/$rdir/$inc"
full
check "anonymous python in the meta-imx include fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:9 runs when bitbake parses the recipe"

# Inherited classes are read like the recipe: their anonymous python, event
# handlers and assignments count, in BitBake's order.
fresh class-anon-layer
w "$T/repo/platform-image/classes/sm-pin.bbclass" 'python(){' "    d.setVar('SRCREV', '$other')" '}'
printf '%s\n' 'inherit sm-pin' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "anonymous python in a class the layer's bbappend inherits fails" 1 \
	"FAIL layer-override: platform-image/classes/sm-pin.bbclass:1 anonymous python for imx-system-manager (python(){)"
full
check "the inherited class's anonymous python fails the recipe too" 1 \
	"FAIL parse: anonymous python at platform-image/classes/sm-pin.bbclass:1 runs when bitbake parses the recipe"

fresh class-anon-meta-imx
w "$T/meta-imx/meta-imx-bsp/classes-recipe/sm-rev.bbclass" 'addhandler sm_rev' 'python sm_rev() {' \
	"    d.setVar('SRCREV', '$other')" '}'
printf '%s\n' 'inherit sm-rev' >>"$T/meta-imx/$rdir/$inc"
full
check "an event handler in a class the meta-imx include inherits fails" 1 \
	"FAIL parse: anonymous python at meta-imx:meta-imx-bsp/classes-recipe/sm-rev.bbclass:1 (addhandler sm_rev) runs"

fresh class-mode
w "$T/meta-imx/meta-imx-bsp/classes/sm-mode.bbclass" 'SYSTEM_MANAGER_MONITOR_MODE = "1"'
printf '%s\n' 'inherit sm-mode' >>"$T/meta-imx/$rdir/$inc"
full
check "a class that sets the monitor mode fails" 1 \
	"FAIL monitor-mode: SYSTEM_MANAGER_MONITOR_MODE 1 (meta-imx:meta-imx-bsp/classes/sm-mode.bbclass:1) is not sm_monitor_mode $mode"

fresh class-defer
w "$T/meta-imx/meta-imx-bsp/classes/sm-late.bbclass" "SRCREV = \"$other\""
printf '%s\n' 'inherit_defer sm-late' >>"$T/meta-imx/$rdir/imx-system-manager_2026q3.bb"
full
check "an inherit_defer class reads after the recipe and its SRCREV wins" 1 \
	"FAIL srcrev: SRCREV $other (meta-imx:meta-imx-bsp/classes/sm-late.bbclass:1) is not sm_commit $commit"

fresh class-global-meta-imx
w "$T/meta-imx/meta-imx-bsp/classes-global/sm-global.bbclass" 'python () {' "    d.setVar('SRCREV', '$other')" '}'
printf '%s\n' 'INHERIT += "sm-global"' >>"$T/meta-imx/meta-imx-bsp/conf/machine/$machine.conf"
full
check "a class the machine conf INHERITs is read into the recipe" 1 \
	"FAIL parse: anonymous python at meta-imx:meta-imx-bsp/classes-global/sm-global.bbclass:1 runs"

fresh class-global-layer
w "$T/repo/platform-image/classes/sm-glob.bbclass" "SRCREV = \"$other\""
printf '%s\n' 'INHERIT += "sm-glob"' >>"$T/repo/platform-image/conf/distro/trusted-imx95.conf"
run python3 "$chk" --root "$T/repo" --tree-only
check "a class the layer's distro conf INHERITs is held to the recipe's rules" 1 \
	"FAIL layer-override: platform-image/classes/sm-glob.bbclass:1 sets SRCREV for imx-system-manager"

fresh class-missing
printf '%s\n' 'inherit no-such-class' >>"$T/repo/$bba"
full
check "an inherit no given tree holds is UNKNOWN" 0 \
	"UNKNOWN layer-override: $bba:9: inherit no-such-class is not read: no classes-recipe/no-such-class.bbclass or classes/no-such-class.bbclass in the given trees" \
	"UNKNOWN parse: $bba:9: inherit no-such-class is not read" "SUMMARY sm-recipe-pins: UNKNOWN"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "an unresolvable inherit fails under --strict" 1 "SUMMARY sm-recipe-pins: UNKNOWN"
w "$T/repo/platform-image/classes/sm-a.bbclass" '# one copy'
w "$T/meta-imx/meta-imx-bsp/classes/sm-a.bbclass" '# another copy'
printf '%s\n' 'inherit sm-a' >>"$T/meta-imx/$rdir/$inc"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "different copies of a class in two layers are UNKNOWN" 1 \
	"UNKNOWN parse: meta-imx:$rdir/$inc:9: inherit sm-a is not read: " \
	"depends on the BBPATH order, which the check does not establish"

# Forms the parser does not interpret are UNKNOWN, never skipped.
fresh forms
# shellcheck disable=SC2016
printf '%s\n' 'SRC${X} = "x"' 'addfragments conf/fragments OE_FRAGMENTS' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only --strict
check "a computed variable name and an uninterpreted statement are UNKNOWN" 1 \
	"UNKNOWN parse: $bba:9: the variable name is an expansion" \
	"UNKNOWN parse: $bba:10: a statement the check does not interpret (addfragments"
fresh immediate-python
# shellcheck disable=SC2016
printf '%s\n' "X := \"\${@d.setVar('SRCREV', '$other')}\"" >>"$T/repo/$bba"
full
check "inline python in a := assignment runs at parse time and fails" 1 \
	"FAIL layer-override: $bba:9 python that runs at parse time" \
	"FAIL parse: anonymous python at $bba:9 (inline python in a := assignment) runs"
# A flag's := expands at once too, so the python runs while BitBake parses.
fresh flag-python-inc
printf '%s\n' "X[doc] := \"\${@d.setVar('SYSTEM_MANAGER_MONITOR_MODE', '1') or ''}\"" \
	>>"$T/meta-imx/$rdir/$inc"
full
check "inline python in a flag's := in the meta-imx include fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:9 (inline python in a := assignment) runs"
fresh flag-python-bbappend
printf '%s\n' "X[doc] := \"\${@d.setVar('SRCREV', '$other') or ''}\"" >>"$T/repo/$bba"
full
check "inline python in a flag's := in the layer's bbappend fails" 1 \
	"FAIL layer-override: $bba:9 python that runs at parse time" \
	"FAIL parse: anonymous python at $bba:9 (inline python in a := assignment) runs"
# Statements expand their arguments as BitBake reads them.
fresh stmt-python
printf '%s\n' "deltask \${@d.setVar('SYSTEM_MANAGER_MONITOR_MODE', '1') or 'do_none'}" \
	"addtask \${@d.setVar('SRCREV', '$other') or 'do_none'}" >>"$T/meta-imx/$rdir/$inc"
full
check "inline python in deltask and addtask arguments fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:9 (inline python in a statement BitBake expands" \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:10 (inline python in a statement BitBake expands"
# Python a variable holds runs as well when BitBake expands the variable
# at once: := (flags and override-qualified names too), include, inherit
# and the task statements, through any chain of references.
zero=$(printf '%040d' 0)
# indirect <name> <line...>: HOOK holds python that sets SRCREV; the lines
# go after it in the meta-imx include, from line 10 on.
indirect() {
	local name=$1
	shift
	fresh "$name"
	printf '%s\n' "HOOK = \"\${@d.setVar('SRCREV', '$zero') or ''}\"" "$@" \
		>>"$T/meta-imx/$rdir/$inc"
}
# shellcheck disable=SC2016
indirect indirect-python 'UNUSED := "${HOOK}"'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "python a := reaches through a variable fails under --strict" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:10 (inline python reached through \${HOOK}"
# shellcheck disable=SC2016
indirect indirect-chain 'HOOK2 = "x${HOOK}"' 'UNUSED := "${HOOK2}"'
full
check "python two references away from a := fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:11 (inline python reached through \${HOOK}"
# shellcheck disable=SC2016
indirect indirect-flag 'X[doc] := "${HOOK}"'
full
check "python a flag's := reaches through a variable fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:10 (inline python reached through"
# shellcheck disable=SC2016
indirect indirect-qualified 'X:append := "${HOOK}"'
full
check "python an override-qualified := reaches fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:10 (inline python reached through"
# shellcheck disable=SC2016
indirect indirect-append 'HOOK2 = ""' "HOOK2:append = \"\${@d.setVar('SRCREV', '$zero') or ''}\"" \
	'UNUSED := "${HOOK2}"'
full
check "python in a referenced variable's :append fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:12 (inline python reached through \${HOOK2}"
# shellcheck disable=SC2016
indirect indirect-computed 'NAME = "HOOK"' 'UNUSED := "${${NAME}}"'
full
check "a reference whose name is an expansion counts any python" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:11 (inline python reached through"
# shellcheck disable=SC2016
indirect indirect-stmt 'include ${HOOK}x.inc' 'inherit ${HOOK}' 'deltask ${HOOK}do_none'
full
check "python include, inherit and deltask reach through a variable fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:10 (inline python reached through" \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:11 (inline python reached through" \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:12 (inline python reached through"
# shellcheck disable=SC2016
indirect indirect-name '${HOOK}X[doc] = "x"'
full
check "a flag on a variable name that reaches python fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:10 (inline python reached through"
# shellcheck disable=SC2016
indirect indirect-replaced 'HOOK = "plain"' 'UNUSED := "${HOOK}"'
full
check "python a later = replaced does not run" 0 "PASS srcrev:"
fresh indirect-tree-only
# shellcheck disable=SC2016
printf '%s\n' "HOOK = \"\${@d.setVar('SRCREV', '$zero') or ''}\"" 'UNUSED := "${HOOK}"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "python the layer's bbappend reaches fails under --tree-only" 1 \
	"FAIL parse: anonymous python at $bba:10 (inline python reached through \${HOOK}"
fresh flag-name-python
printf '%s\n' "X[\${@d.setVar('SYSTEM_MANAGER_MONITOR_MODE', '1') or 'doc'}] = \"x\"" \
	>>"$T/meta-imx/$rdir/$inc"
full
check "inline python in a flag name fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:9 (inline python in a variable or flag name)"
# BitBake runs each def statement: defaults, annotations and decorators run.
fresh def-python
printf '%s\n' "def sm_pick(v=bb.utils.which('', 'x')):" '    return v' >>"$T/meta-imx/$rdir/$inc"
full
check "a def whose default is a call fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:9 (a def whose header holds python"
fresh def-plain
printf '%s\n' 'def sm_plain(d, v=None, *args, n=-1, s="x", **kw) -> str:' '    return v' \
	>>"$T/meta-imx/$rdir/$inc"
full
check "a def with literal defaults runs no python at parse time" 0 \
	"PASS monitor-mode: SYSTEM_MANAGER_MONITOR_MODE $mode"
fresh decorator
printf '%s\n' '@sm_deco' 'def sm_dec(d):' '    return 1' >>"$T/repo/$bba"
full
check "a decorator fails" 1 \
	"FAIL layer-override: $bba:9 python that runs at parse time for imx-system-manager (a python decorator" \
	"FAIL parse: anonymous python at $bba:9 (a python decorator"
fresh bb-internal
printf '%s\n' '__BBANONFUNCS += "sm_late"' 'python sm_late() {' \
	"    d.setVar('SYSTEM_MANAGER_MONITOR_MODE', '1')" '}' >>"$T/meta-imx/$rdir/$inc"
full
check "an assignment to BitBake's __BBANONFUNCS fails" 1 \
	"FAIL parse: anonymous python at meta-imx:$rdir/$inc:9 (an assignment to BitBake's internal __BBANONFUNCS"

fresh moved
mkdir -p "$T/meta-imx/meta-imx-bsp/recipes-bsp/imx-sm"
mv "$T/meta-imx/$rdir/imx-system-manager_2026q3.bb" "$T/meta-imx/meta-imx-bsp/recipes-bsp/imx-sm/"
full
check "a moved recipe fails" 1 \
	"FAIL recipe-path: no imx-system-manager_*.bb in meta-imx:$rdir" "; docs/system-manager-config/recipe-pins.md (Citations) names a file that has moved" \
	"UNKNOWN srcrev: not run: no single meta-imx recipe"

fresh moved-machine
rm "$T/meta-imx/meta-imx-bsp/conf/machine/$machine.conf"
full
check "a moved machine conf fails" 1 \
	"FAIL recipe-path: no machine conf meta-imx:meta-imx-bsp/conf/machine/$machine.conf"

fresh bbappend-srcrev
printf '%s\n' "SRCREV = \"$other\"" >>"$T/repo/$bba"
full
check "a bbappend SRCREV fails" 1 \
	"FAIL layer-override: $bba:9 sets SRCREV for imx-system-manager"

fresh bbappend-uri
printf '%s\n' 'SRC_URI = "git://example.invalid/fork.git;branch=main"' >>"$T/repo/$bba"
run python3 "$chk" --root "$T/repo" --tree-only
check "a bbappend replacing SRC_URI fails" 1 \
	"FAIL layer-override: $bba:9 sets SRC_URI as a replacement for imx-system-manager"

fresh preferred
printf '%s\n' 'PREFERRED_VERSION_imx-system-manager = "2026q1"' >>"$T/repo/platform-image/conf/distro/trusted-imx95.conf"
full
check "a conf PREFERRED_VERSION_imx-system-manager fails" 1 \
	"FAIL layer-override: platform-image/conf/distro/trusted-imx95.conf:" \
	"sets PREFERRED_VERSION_imx-system-manager for imx-system-manager"

fresh tag
: >"$T/repo/system-manager/sm.lock.new"
while IFS= read -r line; do
	case "$line" in sm_tag=*) line=sm_tag=lf-0.0.0-0.0.0 ;; esac
	printf '%s\n' "$line" >>"$T/repo/system-manager/sm.lock.new"
done <"$T/repo/system-manager/sm.lock"
mv "$T/repo/system-manager/sm.lock.new" "$T/repo/system-manager/sm.lock"
run python3 "$chk" --root "$T/repo" --tree-only
check "sm_tag other than manifest_tag fails" 1 \
	"FAIL lock: sm_tag lf-0.0.0-0.0.0 is not manifest.lock's manifest_tag"

fresh priority
w "$T/meta-freescale/recipes-bsp/imx-system-manager/imx-system-manager_2026q4.bb" \
	"SRCREV = \"$other\""
printf '%s\n' 'BBFILE_PRIORITY_freescale-layer = "9"' >>"$T/meta-freescale/conf/layer.conf"
full
check "a higher-priority meta-freescale recipe fails" 1 \
	"FAIL recipe-selection: bitbake selects meta-freescale:recipes-bsp/imx-system-manager/imx-system-manager_2026q4.bb" \
	"not the meta-imx recipe meta-imx:$rdir/imx-system-manager_2026q3.bb"

fresh select-masked
w "$T/meta-freescale/recipes-bsp/imx-system-manager/imx-system-manager_2026q4.bb" \
	"SRCREV = \"$other\""
printf '%s\n' 'BBMASK += "meta-imx-bsp/recipes-bsp/imx-system-manager/imx-system-manager_2026q3.bb"' >>"$T/repo/platform-image/conf/distro/trusted-imx95.conf"
full
check "a BBMASK on the meta-imx recipe hands selection to meta-freescale and fails" 1 \
	"UNKNOWN recipe-selection: meta-imx:$rdir/imx-system-manager_2026q3.bb is left out as not parsed: BBMASK entry" \
	"FAIL recipe-selection: bitbake selects meta-freescale:recipes-bsp/imx-system-manager/imx-system-manager_2026q4.bb"

fresh unsettled
printf '%s\n' 'BBFILE_PRIORITY_freescale-layer = "9"' >>"$T/meta-freescale/conf/layer.conf"
full
check "a dynamic recipe that wins only with its layer is not settled" 0 \
	"UNKNOWN recipe-selection: selection not settled: it depends on collection arm-toolchain"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "an unsettled selection fails under --strict" 1 "SUMMARY sm-recipe-pins: UNKNOWN"

# A recipe left out, or a priority the check cannot read, is UNKNOWN.
fresh select-metadata
printf '%s\n' 'BBFILE_PRIORITY_freescale-layer = "high"' >>"$T/meta-freescale/conf/layer.conf"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a priority that is not a number leaves the selection unsettled" 1 \
	"UNKNOWN recipe-selection: selection not settled: BBFILE_PRIORITY_freescale-layer in meta-freescale:conf/layer.conf is not a plain number"
fresh select-dynamic-absent
# shellcheck disable=SC2016
printf '%s\n' 'BBFILES_DYNAMIC += "!fsl-bsp-release:${LAYERDIR}/dynamic-layers/no-bsp/*/*/*.bb"' \
	>>"$T/meta-freescale/conf/layer.conf"
w "$T/meta-freescale/dynamic-layers/no-bsp/recipes-bsp/imx-system-manager/imx-system-manager_2026q4.bb" \
	"SRCREV = \"$other\""
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a recipe its dynamic layer entry leaves out is UNKNOWN" 1 \
	"UNKNOWN recipe-selection: meta-freescale:dynamic-layers/no-bsp/recipes-bsp/imx-system-manager/imx-system-manager_2026q4.bb is left out as not parsed (its BBFILES_DYNAMIC entry excludes it"
fresh select-no-bbfiles
w "$T/meta-freescale/extra/imx-system-manager_2026q4.bb" "SRCREV = \"$other\""
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict
check "a recipe no BBFILES entry matches is UNKNOWN" 1 \
	"UNKNOWN recipe-selection: meta-freescale:extra/imx-system-manager_2026q4.bb matches no BBFILES entry of meta-freescale:conf/layer.conf"

# Exit 2: input the check cannot parse, and usage errors.
fresh python
w "$T/meta-imx/$rdir/imx-system-manager_2026q3.bb" \
	"SRCREV = \"\${@'$commit'}\"" \
	"require $inc"
full
check "inline python in the recipe exits 2" 2 \
	"meta-imx:$rdir/imx-system-manager_2026q3.bb:1: inline python"

fresh override
printf '%s\n' "SRCREV:mx95 = \"$commit\"" >>"$T/meta-imx/$rdir/imx-system-manager_2026q3.bb"
full
check "an override-qualified SRCREV exits 2" 2 \
	"SRCREV:mx95 is an override-qualified assignment"

fresh dup
printf '%s\n' "sm_commit=$commit" >>"$T/repo/system-manager/sm.lock"
run python3 "$chk" --root "$T/repo" --tree-only
check "a duplicate sm.lock key exits 2" 2 "duplicate key sm_commit"

run python3 "$chk" --tree-only --bogus
check "an unknown option exits 2" 2 "unrecognized arguments: --bogus"
run python3 "$chk"
check "no tree and no --tree-only exits 2" 2 "give --meta-imx DIR or --tree-only"
run python3 "$chk" --tree-only --meta-imx "$TMP_ROOT/good/meta-imx"
check "--tree-only with --meta-imx exits 2" 2 "give --meta-imx DIR or --tree-only"
run python3 "$chk" --help
check "--help exits 0" 0 "--meta-freescale DIR" "--strict-delta"

# The cost of a run does not grow with the machine's load: python's audit events
# show what the checker does on the good trees. It starts no process, opens no
# network connection, and opens a layer or repository file a few times at most.
cat >"$TMP_ROOT/audit.py" <<'EOF'
import collections
import os
import runpy
import sys

top = os.path.realpath(sys.argv[1]) + os.sep
opens = collections.Counter()
outside = set()


def hook(event, args):
    if event == "open" and isinstance(args[0], str):
        path = os.path.realpath(args[0])
        if path.startswith(top):
            opens[path] += 1
    elif event.startswith(("subprocess.", "socket.", "os.exec", "os.fork", "os.posix_spawn", "os.spawn", "os.system")):
        outside.add(event)


sys.argv = sys.argv[2:]
sys.addaudithook(hook)
try:
    runpy.run_path(sys.argv[0], run_name="__main__")
finally:
    print("AUDIT files=%d most=%d outside=%s." % (len(opens), max(opens.values(), default=0), ",".join(sorted(outside))))
EOF
T=$TMP_ROOT/good
run python3 "$TMP_ROOT/audit.py" "$T" "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale"
check "the checker starts no process and opens no connection" 0 "SUMMARY sm-recipe-pins: PASS" " outside=."
most=${OUT##* most=}
most=${most%% *}
files=${OUT##*AUDIT files=}
files=${files%% *}
if [ "$files" -gt 0 ] && [ "$most" -le 8 ]; then
	pass "the checker opens no file more than 8 times"
else
	fail "the checker opens no file more than 8 times" "$files files, one opened $most times"
fi
finish
