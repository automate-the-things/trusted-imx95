#!/usr/bin/env bash
# test/ele_lib_pins_check_test.sh: scripts/ele-lib-pins-check.py on fixture
# trees built here at run time (an ele-lib.lock, a manifest.lock, a
# platform-image/ tree, a fake meta-imx and a fake meta-freescale; invented
# commits, no recipe text from any vendor layer), and on this repository with
# --tree-only. Offline. docs/secure-key-handling/ele-lib-pins.md.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/scripts/ele-lib-pins-check.py"

# hex40: an invented 40-hex commit; the first digit is a decimal digit, so
# its prefix reads as a commit prefix.
hex40() {
	local h
	h=$(od -An -N20 -tx1 /dev/urandom | tr -d ' \n')
	printf '1%s' "${h:1}"
}

MI=$(hex40)    # meta-imx commit
MF=$(hex40)    # meta-freescale commit
SR=$(hex40)    # the library commit
OLD=$(hex40)   # the base recipe's older library commit
STALE=$(hex40) # a meta-imx commit the manifest no longer names
SHA=$(hex40)$(hex40)
SHA=${SHA:0:64}
REL=1.2.3_4.0.0

# fill <text>: the text with the @NAME@ placeholders replaced.
fill() {
	local t=$1
	t=${t//@MI@/$MI}
	t=${t//@MF@/$MF}
	t=${t//@SR@/$SR}
	t=${t//@OLD@/$OLD}
	t=${t//@SHA@/$SHA}
	t=${t//@REL@/$REL}
	t=${t//@MI8@/${MI:0:8}}
	t=${t//@MF8@/${MF:0:8}}
	printf '%s\n' "$t"
}

# put <file> <text>: writes the filled text, making the directory.
put() {
	mkdir -p "$(dirname "$1")"
	fill "$2" >"$1"
}

LOCK_T=$(
	cat <<'EOF'
# Fixture lock for test/ele_lib_pins_check_test.sh.
#
# Read from: meta-imx at the manifest's commit (@MI8@...) has the library's
# bbappend with SRCBRANCH lf-@REL@; meta-freescale at the commit the
# manifest names (@MF8@...) sets PLAT for i.MX 95 (mx9-nxp-bsp).
ELE_REPO=https://example.org/Org/libenclave.git
ELE_BRANCH=lf-@REL@
ELE_COMMIT=@SR@
ELE_ARCHIVE_SHA256=@SHA@
ELE_PLAT=enc
TOOLCHAIN_LOCK=secure-world/bsp.lock
EOF
)

MANIFEST_T=$(
	cat <<'EOF'
# Fixture manifest.
layer_meta_freescale_repo=https://example.org/fsl/meta-freescale
layer_meta_freescale_commit=@MF@

layer_meta_imx_repo=https://example.org/imx/meta-imx
layer_meta_imx_ref=refs/tags/rel_imx_@REL@
layer_meta_imx_commit=@MI@
EOF
)

# A recipe of another package in the platform layer: its SRCREV and PLAT are
# not the library's.
OTHER_T=$(
	cat <<'EOF'
SUMMARY = "fixture recipe"
SRCREV = "@OLD@"
PLAT = "other"
EOF
)

INC_T=$(
	cat <<'EOF'
# fixture base include
SRC_URI = "${LIB_GIT};branch=${SRCBRANCH}"
LIB_GIT ?= "git://Example.ORG/Org/libenclave.git;protocol=https"
SRCBRANCH = "lf-0.0.0_0.0.0"
SRCREV = "@OLD@"
PLAT ?= "UNDEFINED"
EXTRA_FLAGS += "PLAT=${PLAT}"
EOF
)

BASE=$TMP_ROOT/base
APPEND=meta-imx-bsp/recipes-bsp/imx-secure-enclave/imx-secure-enclave%.bbappend
RECIPE_BB=recipes-bsp/imx-secure-enclave/imx-secure-enclave_git.bb
RECIPE_INC=recipes-bsp/imx-secure-enclave/imx-secure-enclave.inc

# write_append <case dir> <srcbranch> <srcrev>
write_append() {
	mkdir -p "$(dirname "$1/mi/$APPEND")"
	printf '# fixture append\nSRCBRANCH = "%s"\nSRCREV = "%s"\n' "$2" "$3" >"$1/mi/$APPEND"
}

# write_bb <case dir> <plat>
write_bb() {
	mkdir -p "$(dirname "$1/mf/$RECIPE_BB")"
	printf 'require imx-secure-enclave.inc\ninherit fixture\n\nPLAT = "%s"\n\ndo_install() {\n\techo PLAT\n}\n' \
		"$2" >"$1/mf/$RECIPE_BB"
}

put "$BASE/root/secure-key-handling/ele-lib.lock" "$LOCK_T"
put "$BASE/root/platform-image/manifest.lock" "$MANIFEST_T"
put "$BASE/root/platform-image/recipes-core/demo/demo_1.0.bb" "$OTHER_T"
write_append "$BASE" "lf-$REL" "$SR"
# A bbappend of another recipe (imx-secure-enclave-prime): not counted.
printf 'SRCREV = "%s"\n' "$OLD" >"$BASE/mi/meta-imx-bsp/recipes-bsp/imx-secure-enclave/imx-secure-enclave-prime_git.bbappend"
write_bb "$BASE" enc
put "$BASE/mf/$RECIPE_INC" "$INC_T"

# new_case <name>: a copy of the agreeing fixture in C.
new_case() {
	C=$TMP_ROOT/$1
	cp -R "$BASE" "$C"
}

chk() { run python3 "$CHECK" "$@"; }
both() { chk --root "$C/root" --meta-imx "$C/mi" --meta-freescale "$C/mf"; }

# only_fail <name> <check>: the last run exited 1 and every FAIL line is <check>'s.
only_fail() {
	local name=$1 want=$2 line n=0
	expect_rc "$name" 1 || return 0
	while IFS= read -r line; do
		case $line in
		"FAIL $want:"*) n=$((n + 1)) ;;
		FAIL*)
			fail "$name" "another check failed: $line"
			return 0
			;;
		esac
	done <<<"$OUT"
	[ "$n" -gt 0 ] || {
		fail "$name" "no FAIL $want line; output: $OUT"
		return 0
	}
	pass "$name"
}

# --- agreement -----------------------------------------------------------------

C=$BASE
chk --root "$C/root" --tree-only
check "all agree, --tree-only" 0 "PASS lock-form" "PASS release" "PASS header-meta-imx" \
	"PASS header-meta-freescale" "PASS layer-overrides" "SUMMARY ele-lib-pins: PASS"

both
check "all agree, both layer trees" 0 "PASS bbappend-count" "PASS srcrev" "PASS srcbranch" \
	"PASS repo" "PASS plat: ELE_PLAT enc = plain PLAT" "INFO bbappend-count: not counted" \
	"SUMMARY ele-lib-pins: PASS"

# git:// with ;protocol=https and an upper-case host agrees with the https ELE_REPO.
check "git:// SRC_URI with protocol=https agrees" 0 "name example.org/Org/libenclave"

chk --root "$C/root"
check "--root alone runs the tree checks" 0 "PASS lock-form" "PASS layer-overrides" \
	"SUMMARY ele-lib-pins: PASS"
[[ $OUT != *srcrev* ]] || fail "--root alone runs no recipe check" "$OUT"

chk --root "$C/root" --meta-imx "$C/mi"
check "--meta-imx alone: repo needs the base recipe" 0 "PASS srcrev" "INFO repo"

chk --root "$ROOT" --tree-only
check "the repository passes --tree-only" 0 "SUMMARY ele-lib-pins: PASS"

chk --help
check "--help" 0 "--meta-freescale"

# --- in-tree failures ------------------------------------------------------------

new_case release
put "$C/root/secure-key-handling/ele-lib.lock" "${LOCK_T//ELE_BRANCH=lf-@REL@/ELE_BRANCH=lf-9.9.9_9.0.0}"
chk --root "$C/root" --tree-only
only_fail "ELE_BRANCH on another release FAILs release" release
check "release names both" 1 "9.9.9_9.0.0" "$REL"

new_case stale
put "$C/root/secure-key-handling/ele-lib.lock" "${LOCK_T//@MI8@/${STALE:0:9}}"
chk --root "$C/root" --tree-only
only_fail "a stale header prefix FAILs header-meta-imx" header-meta-imx
check "the stale prefix FAIL names both values" 1 "${STALE:0:9}" "$MI"

new_case noprefix
put "$C/root/secure-key-handling/ele-lib.lock" "${LOCK_T//(@MF8@...)/(see the manifest)}"
chk --root "$C/root" --tree-only
check "no header prefix is INFO" 0 "INFO header-meta-freescale"

new_case pi-append
mkdir -p "$C/root/platform-image/recipes-bsp/imx-secure-enclave"
printf 'EXTRA = "1"\n' >"$C/root/platform-image/recipes-bsp/imx-secure-enclave/imx-secure-enclave_%.bbappend"
chk --root "$C/root" --tree-only
only_fail "a platform-image bbappend FAILs layer-overrides" layer-overrides
check "the bbappend is named" 1 "imx-secure-enclave_%.bbappend"

new_case pi-line
printf 'SRCREV:pn-imx-secure-enclave = "%s"\n' "$OLD" >"$C/root/platform-image/local.conf"
chk --root "$C/root" --tree-only
only_fail "a pn- override line FAILs layer-overrides" layer-overrides
check "the override line is named" 1 "platform-image/local.conf:1: sets SRCREV:pn-imx-secure-enclave"

new_case pi-preferred
printf 'PREFERRED_VERSION_imx-secure-enclave = "1.2%%"\n' >"$C/root/platform-image/local.conf"
chk --root "$C/root" --tree-only
only_fail "a PREFERRED_VERSION_ line FAILs layer-overrides" layer-overrides
check "the PREFERRED_VERSION_ line is named" 1 "platform-image/local.conf:1: sets PREFERRED_VERSION_imx-secure-enclave"

new_case pi-preferred-colon
printf 'PREFERRED_VERSION:pn-imx-secure-enclave ?= "1.2%%"\n' >"$C/root/platform-image/local.conf"
chk --root "$C/root" --tree-only
only_fail "a PREFERRED_VERSION:pn- line FAILs layer-overrides" layer-overrides

new_case pi-preferred-other
printf 'PREFERRED_VERSION_imx-secure-enclave-tools = "1.0"\nPREFERRED_VERSION_linux-imx = "6.6%%"\n' >"$C/root/platform-image/local.conf"
chk --root "$C/root" --tree-only
check "PREFERRED_VERSION_ for another recipe passes" 0 "PASS layer-overrides"

new_case pi-preferred-continued
printf '# a continued assignment\nPREFERRED_VERSION_imx-secure-enclave \\\n\t= "1.2%%"\n' >"$C/root/platform-image/local.conf"
chk --root "$C/root" --tree-only
only_fail "a PREFERRED_VERSION_ line continued with a backslash FAILs layer-overrides" layer-overrides
check "the continued line is named at its first line" 1 "platform-image/local.conf:2: sets PREFERRED_VERSION_imx-secure-enclave"

# A replacement recipe in the platform layer (priority 9) wins over
# meta-freescale's: its bare SRCREV, SRCBRANCH and PLAT are the library's.
PI_BB=platform-image/recipes-bsp/imx-secure-enclave
for bb in imx-secure-enclave_git.bb imx-secure-enclave_9.9.bb imx-secure-enclave.bb; do
	new_case "pi-recipe-$bb"
	put "$C/root/$PI_BB/$bb" "$OTHER_T"
	chk --root "$C/root" --tree-only
	only_fail "a replacement recipe $bb FAILs layer-overrides" layer-overrides
	check "the replacement $bb and its lines are named" 1 "$PI_BB/$bb: a replacement imx-secure-enclave recipe" \
		"$PI_BB/$bb:2: sets SRCREV" "$PI_BB/$bb:3: sets PLAT"
done

new_case pi-provides
printf 'SUMMARY = "fixture"\nPROVIDES += "imx-secure-enclave"\n' >"$C/root/platform-image/recipes-core/demo/demo_1.0.bb"
chk --root "$C/root" --tree-only
only_fail "a recipe that PROVIDES the library FAILs layer-overrides" layer-overrides
check "the PROVIDES line is named" 1 "recipes-core/demo/demo_1.0.bb:2: PROVIDES names imx-secure-enclave"

new_case pi-rprovides
printf "RPROVIDES:\${PN} = \"\${PN} imx-secure-enclave\"\n" >>"$C/root/platform-image/recipes-core/demo/demo_1.0.bb"
chk --root "$C/root" --tree-only
only_fail "an RPROVIDES naming the library FAILs layer-overrides" layer-overrides

new_case pi-preferred-provider
printf 'PREFERRED_PROVIDER_imx-secure-enclave = "demo"\n' >"$C/root/platform-image/local.conf"
chk --root "$C/root" --tree-only
only_fail "a PREFERRED_PROVIDER_ line FAILs layer-overrides" layer-overrides
check "the PREFERRED_PROVIDER_ line is named" 1 "platform-image/local.conf:1: sets PREFERRED_PROVIDER_imx-secure-enclave"

new_case pi-provides-other
put "$C/root/$PI_BB/imx-secure-enclave-tools_1.0.bb" "$OTHER_T"
printf 'PROVIDES += "imx-secure-enclave-tools"\nPREFERRED_PROVIDER_imx-secure-enclave-tools = "demo"\n' >>"$C/root/platform-image/recipes-core/demo/demo_1.0.bb"
chk --root "$C/root" --tree-only
check "another recipe of the name's prefix, and providing it, passes" 0 "PASS layer-overrides"

# --- configuration files ----------------------------------------------------------
# A configuration file is read for every recipe: a pin set there with no
# override, or under any override but another recipe's pn-<name>, reaches the
# library (the distro's DISTROOVERRIDES = "fsl" makes SRCREV:fsl beat the
# recipe's plain SRCREV).

# conf_fail <case> <file under platform-image/> <text> <expected output>
conf_fail() {
	new_case "$1"
	mkdir -p "$(dirname "$C/root/platform-image/$2")"
	printf '%s\n' "$3" >>"$C/root/platform-image/$2"
	chk --root "$C/root" --tree-only
	only_fail "$1 FAILs layer-overrides" layer-overrides
	check "$1 is named" 1 "$4"
}

D=conf/distro/trusted-imx95.conf
M=conf/machine/imx95-fixture.conf
conf_fail conf-distro-fsl "$D" "$(printf 'DISTROOVERRIDES = "fsl"\nSRCREV:fsl = "%s"' "$OLD")" \
	"platform-image/$D:2: sets SRCREV:fsl in a configuration file"
conf_fail conf-machine-bare "$M" "SRCREV = \"$OLD\"" "platform-image/$M:1: sets SRCREV in a configuration file"
conf_fail conf-machine-pn "$M" "SRCREV:pn-imx-secure-enclave = \"$OLD\"" \
	"platform-image/$M:1: sets SRCREV:pn-imx-secure-enclave"
conf_fail conf-old-pn "$D" "SRCREV_pn-imx-secure-enclave = \"$OLD\"" "sets SRCREV_pn-imx-secure-enclave"
conf_fail conf-named-srcrev "$D" "SRCREV_default = \"$OLD\"" "sets SRCREV_default"
conf_fail conf-src-uri-append "$D" 'SRC_URI:append = " file://pin.patch"' "sets SRC_URI:append"
conf_fail conf-pv-machine "$M" 'PV:mx95 = "9.9"' "sets PV:mx95"
conf_fail conf-branch "$D" 'BRANCH = "lf-0.0.1_0.0.0"' "sets BRANCH in"
conf_fail conf-srcbranch-recipe "$D" 'SRCBRANCH:imx-secure-enclave = "lf-0.0.1_0.0.0"' \
	"sets SRCBRANCH:imx-secure-enclave"
conf_fail conf-plat-class "$M" 'PLAT:class-target = "seco"' "sets PLAT:class-target"
conf_fail conf-preferred-bare "$D" 'PREFERRED_VERSION = "1.0"' "sets PREFERRED_VERSION in"
conf_fail conf-preferred-fsl "$D" 'PREFERRED_VERSION:fsl = "1.0"' "sets PREFERRED_VERSION:fsl"
conf_fail conf-preferred-pn "$D" 'PREFERRED_VERSION_pn-imx-secure-enclave = "1.0"' \
	"sets PREFERRED_VERSION_pn-imx-secure-enclave"
conf_fail conf-preferred-providers "$D" 'PREFERRED_PROVIDERS += "imx-secure-enclave:demo"' \
	"sets PREFERRED_PROVIDERS naming imx-secure-enclave"
conf_fail conf-unset "$D" 'unset SRCREV:fsl' "unsets SRCREV:fsl"
conf_fail conf-continued "$D" "$(printf 'SRCREV:fsl \\\n\t= "%s"' "$OLD")" "platform-image/$D:1: sets SRCREV:fsl"
# shellcheck disable=SC2016 # configuration text, not a shell expansion
conf_fail conf-expansion "$D" 'SRCREV:${FIXTURE_OVR} = "x"' "does not resolve"
# shellcheck disable=SC2016
conf_fail conf-expansion-preferred "$D" 'PREFERRED_VERSION_${FIXTURE_PN} = "1.0"' "does not resolve"
# shellcheck disable=SC2016
conf_fail conf-inline-setvar "$D" "FIXTURE = \"\${@d.setVar('SRCREV', 'x') or ''}\"" "setVar('SRCREV')"
# shellcheck disable=SC2016
conf_fail conf-include-unresolved "$D" 'require conf/distro/include/${FIXTURE}.inc' "is not resolved"
conf_fail class-bare "classes/fixture.bbclass" 'SRC_URI += "file://x.patch"' \
	"platform-image/classes/fixture.bbclass:1: sets SRC_URI"
conf_fail class-setvar "classes/fixture.bbclass" "$(printf 'python () {\n    d.setVar("SRCREV", "x")\n}')" \
	"classes/fixture.bbclass:2: setVar(\"SRCREV\")"
conf_fail class-setvar-name "classes/fixture.bbclass" "$(printf 'python () {\n    for v in ("SRCREV",):\n        d.setVar(v, "x")\n}')" \
	"setVar(v) in a configuration file"
conf_fail class-setvar-concat "classes/fixture.bbclass" \
	"$(printf 'python () {\n    d.setVar("PREFERRED_VERSION_" + d.getVar("X"), "1")\n}')" "setVar(\"PREFERRED_VERSION_\")"

# A layer file a configuration file requires is read as configuration too.
new_case conf-include
mkdir -p "$C/root/platform-image/conf/distro"
printf 'require files/pins.inc\n' >>"$C/root/platform-image/$D"
mkdir -p "$C/root/platform-image/files"
printf 'SRCREV:fsl = "%s"\n' "$OLD" >"$C/root/platform-image/files/pins.inc"
chk --root "$C/root" --tree-only
only_fail "a pin in a layer file a distro conf requires FAILs layer-overrides" layer-overrides
check "the required file's line is named" 1 "platform-image/files/pins.inc:1: sets SRCREV:fsl"

# Another recipe's pn-<name>, another recipe's preferred version and a
# configuration file of another layer pass.
new_case conf-other-recipes
mkdir -p "$C/root/platform-image/conf/distro"
# shellcheck disable=SC2016
printf '%s\n' 'DISTROOVERRIDES = "fsl"' 'require conf/distro/poky.conf' \
	"SRCREV:pn-linux-imx = \"$OLD\"" 'SRC_URI:append:pn-linux-imx = " file://x.patch"' \
	"SRCREV_pn-linux-imx:fsl = \"$OLD\"" 'PREFERRED_VERSION_linux-imx = "6.6%"' \
	'PREFERRED_VERSION:pn-linux-imx = "6.6%"' 'PREFERRED_PROVIDER_virtual/kernel = "linux-imx"' \
	'BBFILES += "${LAYERDIR}/recipes-*/*/*.bb"' >"$C/root/platform-image/$D"
mkdir -p "$C/root/platform-image/classes"
printf 'python () {\n    d.setVar("FILES:" + d.getVar("PN"), "/x")\n    d.setVar("EXTRA", "1")\n}\n' \
	>"$C/root/platform-image/classes/ok.bbclass"
chk --root "$C/root" --tree-only
check "configuration lines for other recipes pass" 0 "PASS layer-overrides"

# --- recipe failures -------------------------------------------------------------

new_case srcrev
write_append "$C" "lf-$REL" "$OLD"
both
only_fail "SRCREV differing FAILs srcrev alone" srcrev

new_case srcrev-named-var
printf 'SRCREV_default = "%s"\n' "$OLD" >>"$C/mi/$APPEND"
both
only_fail "an SRCREV_<name> beside a matching SRCREV FAILs srcrev" srcrev
check "the SRCREV_<name> line is named" 1 "FAIL srcrev: SRCREV_default at meta-imx:"

new_case srcrev-named-uri
put "$C/mf/$RECIPE_INC" "${INC_T//;branch=/;name=lib;branch=}"
printf 'SRCREV_lib = "%s"\n' "$OLD" >>"$C/mi/$APPEND"
both
only_fail "a named fetcher with SRCREV_<name> FAILs srcrev" srcrev
check "the fetcher name and the SRCREV_<name> line are named" 1 \
	"names its fetcher (lib)" "FAIL srcrev: SRCREV_lib at meta-imx:"

new_case srcbranch
write_append "$C" "lf-0.0.1_0.0.0" "$SR"
both
only_fail "SRCBRANCH differing FAILs srcbranch alone" srcbranch

new_case plat
write_bb "$C" seco
both
only_fail "PLAT differing FAILs plat alone" plat

new_case plat-override
write_bb "$C" seco
printf 'PLAT:mx9-nxp-bsp = "enc"\n' >>"$C/mf/$RECIPE_BB"
both
check "the named machine override is used and reported" 0 "PASS plat: ELE_PLAT enc = PLAT:mx9-nxp-bsp"

new_case org
put "$C/mf/$RECIPE_INC" "${INC_T//Example.ORG\/Org/example.org/Other}"
both
only_fail "another organisation FAILs repo" repo
check "repo names both" 1 "example.org/Org/libenclave" "example.org/Other/libenclave"

# uri_fail <case> <include text> <check> <expected output>: the library's
# SRC_URI is one git:// URL on ELE_REPO over its scheme, on branch=ELE_BRANCH,
# with no parameter that selects another revision or tree.
uri_fail() {
	new_case "$1"
	put "$C/mf/$RECIPE_INC" "$2"
	both
	only_fail "$1 FAILs $3" "$3"
	check "$1 is named" 1 "$4"
}
# shellcheck disable=SC2016 # recipe text, not a shell expansion
BR=';branch=${SRCBRANCH}'
GITURL='git://Example.ORG/Org/libenclave.git;protocol=https'
uri_fail uri-rev "${INC_T//"$BR"/;rev=@OLD@$BR}" srcrev "has rev=$OLD"
uri_fail uri-tag "${INC_T//"$BR"/;tag=v1.0$BR}" srcrev "has tag=v1.0"
uri_fail uri-branch "${INC_T//"$BR"/;branch=lf-0.0.1_0.0.0}" srcbranch \
	"ELE_BRANCH is lf-$REL, SRC_URI at meta-freescale:$RECIPE_INC:2 has branch=lf-0.0.1_0.0.0"
uri_fail uri-no-branch "${INC_T//"$BR"/}" srcbranch "has no branch="
uri_fail uri-nobranch "${INC_T//"$BR"/;nobranch=1$BR}" srcbranch "has nobranch=1"
uri_fail uri-patch "${INC_T//"$BR"/$BR file://0001-fix.patch}" repo "has file://0001-fix.patch, not a git:// URL"
uri_fail uri-tarball "${INC_T//"$BR"/$BR https://example.org/libenclave-1.0.tar.gz}" repo \
	"has https://example.org/libenclave-1.0.tar.gz, not a git:// URL"
uri_fail uri-gitsm "${INC_T//"git://Example"/gitsm://Example}" repo "has 0 git URLs"
uri_fail uri-subpath "${INC_T//"$BR"/;subpath=src$BR}" repo "subpath=src (a parameter the check does not resolve)"
uri_fail uri-destsuffix "${INC_T//"$BR"/;destsuffix=other$BR}" repo "destsuffix=other"
uri_fail uri-usehead "${INC_T//"$BR"/;usehead=1$BR}" repo "usehead=1"
uri_fail uri-dup "${INC_T//"$BR"/;branch=lf-0.0.1_0.0.0$BR}" repo "branch= given twice"
uri_fail uri-no-value "${INC_T//"$BR"/;nocheckout$BR}" repo "nocheckout (no value)"
uri_fail uri-protocol "${INC_T//protocol=https/protocol=ssh}" repo "over protocol=ssh"
uri_fail uri-no-protocol "${INC_T//";protocol=https"/}" repo "over protocol=git"
uri_fail uri-port "${INC_T//"$GITURL"/git://example.org:8443/Org/libenclave.git;protocol=https}" repo \
	"names example.org:8443/Org/libenclave"

new_case uri-rev-pinned
put "$C/mf/$RECIPE_INC" "${INC_T//"$BR"/;rev=@SR@$BR}"
both
check "rev= equal to ELE_COMMIT passes" 0 "PASS srcrev" "PASS repo" "SUMMARY ele-lib-pins: PASS"

new_case no-src-uri
put "$C/mf/$RECIPE_INC" "${INC_T//SRC_URI = /DOC_URI = }"
both
only_fail "no SRC_URI with both layers FAILs repo" repo
check "the missing SRC_URI is named, not left to INFO" 1 \
	"FAIL repo: SRC_URI is not set in the files read" "SUMMARY ele-lib-pins: FAIL"

new_case two-appends
write_append "$C" "lf-$REL" "$SR"
cp "$C/mi/$APPEND" "$C/mi/meta-imx-bsp/recipes-bsp/imx-secure-enclave/imx-secure-enclave_git.bbappend"
both
check "two bbappends FAIL bbappend-count" 1 "FAIL bbappend-count: 2 bbappend(s)" \
	"imx-secure-enclave_git.bbappend" "imx-secure-enclave%.bbappend"

# --- input the check does not resolve: exit 2 ----------------------------------

new_case dot-assign
printf 'SRCREV .= "x"\n' >>"$C/mi/$APPEND"
both
check "SRCREV .= exits 2 naming it" 2 "SRCREV .="

new_case inline-python
# shellcheck disable=SC2016 # the recipe text, not a shell expansion
write_bb "$C" '${@d.getVar("X")}'
both
# shellcheck disable=SC2016
check "PLAT = \${@...} exits 2 naming it" 2 '${@...}'

new_case other-override
printf 'SRCREV:mx8ulp = "%s"\n' "$SR" >>"$C/mi/$APPEND"
both
check "another override exits 2" 2 "SRCREV:mx8ulp"

new_case outside-require
printf 'require ../../../outside.inc\n' >>"$C/mi/$APPEND"
printf 'SRCREV = "%s"\n' "$SR" >"$C/outside.inc"
both
check "a require outside DIR exits 2" 2 "require ../../../outside.inc is outside meta-imx DIR"

new_case dup-name
printf 'ELE_PLAT=enc\n' >>"$C/root/secure-key-handling/ele-lib.lock"
chk --root "$C/root"
check "a duplicate lock name exits 2" 2 "ELE_PLAT appears twice"

new_case unread
put "$C/root/secure-key-handling/ele-lib.lock" "${LOCK_T//ELE_PLAT=enc/ELE_PLAT=UNREAD}"
chk --root "$C/root"
check "an UNREAD lock value exits 2" 2 "ELE_PLAT is UNREAD"

C=$BASE
chk --root "$C/root" --no-such-option
check "an unknown option exits 2" 2
chk --root "$C/root" --meta-imx "$C/no-such-dir"
check "a missing DIR exits 2" 2 "is not a directory"
chk --root "$C/root" --tree-only --meta-imx "$C/mi"
check "--tree-only with a layer tree exits 2" 2 "--tree-only takes no layer checkout"

finish
