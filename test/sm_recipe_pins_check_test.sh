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
		"SYSTEM_MANAGER_MONITOR_MODE ??= \"$mode\"" \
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

# full: runs the check on $T with both trees.
full() {
	run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale"
}

start=$SECONDS

fresh good
full
check "good trees pass" 0 \
	"PASS srcrev: SRCREV $commit (meta-imx:$rdir/imx-system-manager_2026q3.bb:5) equals sm_commit" \
	"PASS config: SYSTEM_MANAGER_CONFIG $config (meta-imx:meta-imx-bsp/conf/machine/$machine.conf:4)" \
	"PASS monitor-mode: SYSTEM_MANAGER_MONITOR_MODE $mode (meta-imx:$rdir/$inc:4)" \
	"INFO branch: master (meta-imx:$rdir/imx-system-manager_2026q3.bb:4)" \
	"PASS recipe-path:" "PASS lock:" "PASS layer-override:" \
	"INFO recipe-selection: bitbake selects meta-imx:$rdir/imx-system-manager_2026q3.bb" \
	"whether or not arm-toolchain is in BBLAYERS" \
	"INFO parse: conf/machine/include/arm/armv8-2a/tune-cortexa55.inc (require at meta-freescale:conf/machine/include/imx95-evk.inc:2) is not in the given trees" \
	"SUMMARY sm-recipe-pins: PASS"

run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx"
check "meta-imx alone passes, selection not run" 0 \
	"INFO recipe-selection: not run: needs --meta-freescale too" \
	"INFO parse: conf/machine/include/imx95-evk.inc (require at meta-imx:meta-imx-bsp/conf/machine/$machine.conf:3) is not in the given trees" \
	"SUMMARY sm-recipe-pins: PASS"

# The real repository, in-tree checks only: one image-delta INFO per patch.
patches=("$ROOT"/system-manager/patches/*.patch)
run python3 "$chk" --tree-only
check "--tree-only on the repo passes" 0 "SUMMARY sm-recipe-pins: PASS" \
	"is image-only: it fixes the build date"
n=0
while IFS= read -r line; do
	case "$line" in "INFO image-delta: system-manager/patches/"*" is not carried by the image route"*) n=$((n + 1)) ;; esac
done <<<"$OUT"
if [ "$n" -eq "${#patches[@]}" ] && [ "$n" -gt 0 ]; then
	pass "--tree-only: one image-delta INFO per patch ($n)"
else
	fail "--tree-only: one image-delta INFO per patch" "$n INFO lines for ${#patches[@]} patches"
fi

run python3 "$chk" --tree-only --strict-delta
check "--strict-delta on the repo fails on each patch" 1 \
	"FAIL image-delta: system-manager/patches/0001-" \
	"FAIL image-delta: system-manager/patches/0002-" \
	"FAIL image-delta: system-manager/patches/0003-" \
	"pending owner approval (#13)" "SUMMARY sm-recipe-pins: FAIL"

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

# carry_in <version> [dir]: copies of every system-manager patch, added by an
# imx-system-manager_<version>.bbappend in dir (default: beside the image's own).
carry_in() {
	local d=${2:-$T/repo/platform-image/recipes-bsp/imx-system-manager} p b
	mkdir -p "$d/files"
	for p in "$T"/repo/system-manager/patches/*.patch; do
		b=carried-$(basename "$p")
		cp "$p" "$d/files/$b"
		printf '%s\n' "SRC_URI += \"file://$b\"" >>"$d/imx-system-manager_$1.bbappend"
	done
}

# Patches carried only for the unselected 2026q1 recipe are not credited:
# BitBake selects meta-imx's 2026q3, which never sees that bbappend.
fresh q1-only
carry_in 2026q1
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "patches in a 2026q1-only bbappend fail --strict-delta" 1 \
	"FAIL image-delta: system-manager/patches/0001-" \
	"FAIL image-delta: system-manager/patches/0002-" \
	"FAIL image-delta: system-manager/patches/0003-" \
	"is not credited: it applies to version 2026q1, not the selected recipe meta-imx:$rdir/imx-system-manager_2026q3.bb" \
	"SUMMARY sm-recipe-pins: FAIL"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a 2026q1-only bbappend is not credited without a selection" 1 \
	"FAIL image-delta: system-manager/patches/0001-" \
	"is not credited: it applies only to version 2026q1, and the selected recipe is not known (--tree-only)"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --strict-delta
check "a 2026q1-only bbappend is not credited when selection is not run" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"the selected recipe is not known (recipe-selection needs --meta-freescale)"

# The same patches in a bbappend for the selected 2026q3 recipe are credited.
fresh q3-carry
carry_in 2026q3
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "patches in the selected 2026q3 recipe's bbappend pass --strict-delta" 0 \
	"PASS image-delta: system-manager/patches/0001-" \
	"PASS image-delta: system-manager/patches/0002-" \
	"PASS image-delta: system-manager/patches/0003-" \
	"SUMMARY sm-recipe-pins: PASS"

# A bbappend BitBake never reads carries nothing. Outside the layer's BBFILES
# globs (one directory too deep):
fresh deep-append
deep=platform-image/recipes-bsp/imx-system-manager/extra
carry_in % "$T/repo/$deep"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "patches in a bbappend outside BBFILES fail --strict-delta" 1 \
	"FAIL image-delta: system-manager/patches/0001-" \
	"FAIL image-delta: system-manager/patches/0002-" \
	"FAIL image-delta: system-manager/patches/0003-" \
	"is not credited: BitBake never reads $deep/imx-system-manager_%.bbappend: no BBFILES entry of platform-image/conf/layer.conf matches it" \
	"SUMMARY sm-recipe-pins: FAIL"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a bbappend outside BBFILES is not credited with --tree-only" 1 \
	"FAIL image-delta: system-manager/patches/0003-" \
	"BitBake never reads $deep/imx-system-manager_%.bbappend"

# With the layer's *.bbappend BBFILES entry removed. The single-quoted lines
# are BitBake text: ${LAYERDIR} stays literal.
fresh no-append-glob
carry_in %
# shellcheck disable=SC2016
w "$T/repo/platform-image/conf/layer.conf" \
	'BBPATH .= ":${LAYERDIR}"' \
	'BBFILES += "${LAYERDIR}/recipes-*/*/*.bb"' \
	'BBFILE_COLLECTIONS += "trusted-imx95"' \
	'BBFILE_PATTERN_trusted-imx95 = "^${LAYERDIR}/"' \
	'BBFILE_PRIORITY_trusted-imx95 = "9"'
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "no *.bbappend BBFILES entry: nothing is credited" 1 \
	"FAIL image-delta: system-manager/patches/0001-" \
	"FAIL image-delta: system-manager/patches/0003-" \
	"BitBake never reads $bba: no BBFILES entry of platform-image/conf/layer.conf matches it" \
	"INFO parse: bbappend $bba not applied: no BBFILES entry"
if [[ "$OUT" == *"PASS image-delta"* ]]; then
	fail "no *.bbappend BBFILES entry: no PASS image-delta" "$OUT"
else
	pass "no *.bbappend BBFILES entry: no PASS image-delta"
fi

# Masked by a BBMASK entry in the distro conf:
fresh masked
carry_in %
printf '%s\n' 'BBMASK += "platform-image/recipes-bsp/imx-system-manager/"' >>"$T/repo/platform-image/conf/distro/trusted-imx95.conf"
run python3 "$chk" --root "$T/repo" --meta-imx "$T/meta-imx" --meta-freescale "$T/meta-freescale" --strict-delta
check "a BBMASKed bbappend fails --strict-delta" 1 \
	"FAIL image-delta: system-manager/patches/0002-" \
	"BitBake never reads $bba: BBMASK entry platform-image/recipes-bsp/imx-system-manager/ (platform-image/conf/distro/trusted-imx95.conf:"
run python3 "$chk" --root "$T/repo" --tree-only --strict-delta
check "a BBMASKed bbappend is not credited with --tree-only" 1 \
	"FAIL image-delta: system-manager/patches/0002-" \
	"BitBake never reads $bba: BBMASK entry"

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
w "$T/meta-imx/$rdir/$inc" 'SYSTEM_MANAGER_MONITOR_MODE ??= "1"'
full
check "SYSTEM_MANAGER_MONITOR_MODE ??= 1 fails" 1 \
	"FAIL monitor-mode: SYSTEM_MANAGER_MONITOR_MODE 1 (meta-imx:$rdir/$inc:1) is not sm_monitor_mode $mode"

fresh moved
mkdir -p "$T/meta-imx/meta-imx-bsp/recipes-bsp/imx-sm"
mv "$T/meta-imx/$rdir/imx-system-manager_2026q3.bb" "$T/meta-imx/meta-imx-bsp/recipes-bsp/imx-sm/"
full
check "a moved recipe fails" 1 \
	"FAIL recipe-path: no imx-system-manager_*.bb in meta-imx:$rdir" "name a file that has moved"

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

fresh unsettled
printf '%s\n' 'BBFILE_PRIORITY_freescale-layer = "9"' >>"$T/meta-freescale/conf/layer.conf"
full
check "a dynamic recipe that wins only with its layer is not settled" 0 \
	"INFO recipe-selection: selection not settled: it depends on collection arm-toolchain"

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

if [ $((SECONDS - start)) -lt 60 ]; then
	pass "under one minute ($((SECONDS - start)) s)"
else
	fail "under one minute" "$((SECONDS - start)) s"
fi
finish
