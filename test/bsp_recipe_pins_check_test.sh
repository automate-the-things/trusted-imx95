#!/usr/bin/env bash
# Tests scripts/bsp-recipe-pins-check.py (docs/secure-world/recipe-pins.md):
# the in-tree checks on this repository, then a scratch meta-imx tree whose
# four recipes the test writes from the lock values at run time (no recipe
# text is committed), with a scratch copy of the three locks and of
# platform-image/. The good tree passes; each mutant fails or exits 2.
# Offline, no network.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

script=$ROOT/scripts/bsp-recipe-pins-check.py
W=$TMP_ROOT/w

# The recipe paths the lock comments name (inputs.lock names the last two
# from recipes-bsp/, inside meta-imx-bsp).
ATF=meta-imx-bsp/recipes-bsp/imx-atf/imx-atf_2.14.bb
OPD=meta-imx-bsp/dynamic-layers/meta-arm/recipes-security/optee
OPTEE=$OPD/optee-os_4.10.0.imx.bb
OPTEE_INC=$OPD/optee-os-imx.inc
OPTEE_COMMON=$OPD/optee-os-common-imx.inc
UBOOT=meta-imx-bsp/recipes-bsp/u-boot/u-boot-imx-common_2026.04.inc
ELE=meta-imx-bsp/recipes-bsp/firmware-imx/firmware-ele-imx_2.0.7.bb

# lockval <file> <key>: the value of key=value in a lock.
lockval() {
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in "$2="*)
			printf '%s\n' "${line#*=}"
			return 0
			;;
		esac
	done <"$1"
	echo "lockval: no $2 in $1" >&2
	return 1
}

# setlock <file> <key> <value>: rewrite key's line.
setlock() {
	local line out=
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in "$2="*) line="$2=$3" ;; esac
		out+="$line"$'\n'
	done <"$1"
	printf '%s' "$out" >"$1"
}

# put <path under W/meta> <line>...: write a recipe file.
put() {
	local f=$W/meta/$1
	shift
	mkdir -p "$(dirname "$f")"
	printf '%s\n' "$@" >"$f"
}

# add <path under W> <line>...: append lines to a file.
add() {
	local f=$W/$1
	shift
	mkdir -p "$(dirname "$f")"
	printf '%s\n' "$@" >>"$f"
}

# fresh: a good scratch repository (W/repo) and meta-imx tree (W/meta).
fresh() {
	rm -rf "$W"
	mkdir -p "$W/repo/secure-world" "$W/repo/boot-container" "$W/meta"
	cp "$ROOT/secure-world/bsp.lock" "$W/repo/secure-world/"
	cp "$ROOT/boot-container/inputs.lock" "$W/repo/boot-container/"
	cp -R "$ROOT/platform-image" "$W/repo/platform-image"

	local b=$W/repo/secure-world/bsp.lock i=$W/repo/boot-container/inputs.lock
	local tfa optee urev ubranch url sha abbrev
	tfa=$(lockval "$b" TFA_COMMIT)
	optee=$(lockval "$b" OPTEE_COMMIT)
	urev=$(lockval "$i" uboot_commit)
	ubranch=$(lockval "$i" uboot_branch)
	url=$(lockval "$i" ele_installer_url)
	sha=$(lockval "$i" ele_installer_sha256)
	abbrev=${url##*/}
	abbrev=${abbrev%.bin}
	abbrev=${abbrev##*-}

	# shellcheck disable=SC2016,SC1003 # bitbake ${...} references and a bitbake line continuation, literal
	put "$ATF" '# scratch imx-atf' \
		'SRC_URI = "git://example.invalid/atf.git;protocol=https;branch=${SRCBRANCH} \' \
		'           file://local.patch"' \
		'PV .= "+git${SRCPV}"' \
		'ATF_PLATFORM ??= "imx95"' \
		'SRCBRANCH = "lf_v2.14"' \
		"SRCREV = \"$tfa\"" \
		'inherit deploy' \
		'do_install() {' \
		'    install -d ${D}/firmware' \
		'}'
	# shellcheck disable=SC2016 # bitbake ${...} references, literal
	put "$OPTEE" 'require optee-os-imx.inc' \
		'SRCBRANCH = "lf-scratch"' \
		'SRCREV = "${OPTEE_IMX_REV}"'
	put "$OPTEE_INC" 'require optee-os-common-imx.inc'
	# shellcheck disable=SC2016 # bitbake ${...} references, literal
	put "$OPTEE_COMMON" 'require recipes-security/optee/optee-os.inc' \
		"OPTEE_IMX_REV = \"$optee\"" \
		'SRC_URI:prepend = "git://example.invalid/optee.git;branch=${SRCBRANCH} "'
	# shellcheck disable=SC2016 # bitbake ${...} references, literal
	put "$UBOOT" 'SRC_URI = "git://example.invalid/uboot.git;branch=${SRCBRANCH}"' \
		"SRCBRANCH = \"$ubranch\"" \
		'LOCALVERSION ?= "-${SRCBRANCH}"' \
		"SRCREV = \"$urev\""
	# shellcheck disable=SC2016 # bitbake ${...} references, literal
	put "$ELE" 'inherit deploy' \
		'SRC_URI = "https://example.invalid/${BP}-${IMX_SRCREV_ABBREV}.bin"' \
		"IMX_SRCREV_ABBREV = \"$abbrev\"" \
		"SRC_URI[sha256sum] = \"$sha\""
}

# chk <name> <rc> <substring>...: run the script on the scratch trees.
chk() {
	local name=$1 rc=$2
	shift 2
	run python3 "$script" --root "$W/repo" --meta-imx "$W/meta" "${EXTRA[@]}"
	check "$name" "$rc" "$@"
}
EXTRA=()

# --- the real repository, in-tree checks only.
run python3 "$script" --tree-only
check "--tree-only passes on this repository" 0 \
	"PASS meta-imx-commit:" "PASS tfa-tag:" "PASS manifest-tag:" "PASS ftpm-srcrev:" \
	"PASS mstpm-srcrev:" "PASS layer-overrides:" "SUMMARY bsp-recipe-pins: PASS"
check "--tree-only lists the optee-os bbappend's lines as INFO" 0 \
	"INFO layer-overrides: platform-image/recipes-security/optee/optee-os_%.bbappend:"
check "--tree-only lists the imx-atf bbappend's lines as INFO, the TF-A release set (#377)" 0 \
	"INFO layer-overrides: platform-image/recipes-bsp/imx-atf/imx-atf_%.bbappend:5 (imx-atf): require recipes-bsp/imx-atf/imx-atf-flags.inc" \
	"INFO layer-overrides: platform-image/recipes-bsp/imx-atf/imx-atf_%.bbappend:7 (imx-atf):" \
	"INFO layer-overrides: platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc:" \
	"SUMMARY bsp-recipe-pins: PASS"

# --- the good scratch tree.
fresh
chk "the good scratch tree passes" 0 "PASS tfa-srcrev:" "PASS optee-srcrev:" \
	"PASS uboot-srcrev:" "PASS uboot-srcbranch:" "PASS ele-version:" \
	"PASS ele-installer:" "PASS ele-sha256:" "PASS recipe-path: imx-atf:" \
	"INFO meta-imx-head: not a git tree" "SUMMARY bsp-recipe-pins: PASS"
chk "the optee-os SRCREV resolves through its require chain" 0 \
	"INFO optee-files: read $OPTEE, $OPTEE_INC, $OPTEE_COMMON"

# --- mutants that FAIL.
other=0123456789abcdef0123456789abcdef01234567

fresh
add "meta/$ATF" "SRCREV = \"$other\""
chk "another imx-atf SRCREV fails" 1 "FAIL tfa-srcrev:" "recipe has $other" "SUMMARY bsp-recipe-pins: FAIL"

fresh
add "meta/$OPTEE_COMMON" "OPTEE_IMX_REV = \"$other\""
chk "another OP-TEE SRCREV in a required .inc fails" 1 "FAIL optee-srcrev:" "recipe has $other"

fresh
add "meta/$UBOOT" 'SRCBRANCH = "lf_v2099.01"'
chk "another U-Boot branch fails" 1 "FAIL uboot-srcbranch:" "recipe has lf_v2099.01"

fresh
add "meta/$UBOOT" "SRCREV = \"$other\""
chk "another U-Boot SRCREV fails" 1 "FAIL uboot-srcrev:"

fresh
add "meta/$ELE" 'PV = "9.9.9"'
chk "another ELE PV fails" 1 "FAIL ele-version:" "recipe has 9.9.9" "FAIL ele-installer:"

fresh
add "meta/$ELE" 'IMX_SRCREV_ABBREV = "fffffff"'
chk "another ELE installer abbreviation fails" 1 "FAIL ele-installer:" "PASS ele-version:"

fresh
add "meta/$ELE" "SRC_URI[sha256sum] = \"${other}${other:0:24}\""
chk "another ELE installer SHA-256 fails" 1 "FAIL ele-sha256:"

fresh
ele_abbrev=$(lockval "$W/repo/boot-container/inputs.lock" ele_installer_url)
ele_abbrev=${ele_abbrev%.bin}
ele_abbrev=${ele_abbrev##*-}
# shellcheck disable=SC2016 # bitbake ${...} references, literal
put "$ELE" 'inherit deploy' \
	'SRC_URI = "https://example.invalid/${BP}-${IMX_SRCREV_ABBREV}.bin"' \
	"IMX_SRCREV_ABBREV = \"$ele_abbrev\""
chk "an ELE recipe without SRC_URI[sha256sum] fails" 1 \
	"FAIL ele-sha256: the recipe sets no SRC_URI[sha256sum]" "SUMMARY bsp-recipe-pins: FAIL"

fresh
mv "$W/meta/$ATF" "$W/meta/${ATF%_2.14.bb}_2.15.bb"
chk "a moved imx-atf recipe fails" 1 "FAIL recipe-path: imx-atf:" "names a moved or renamed file"

fresh
add repo/platform-image/recipes-bsp/scratch/scratch_%.bbappend "SRCREV:pn-optee-os = \"$other\""
chk "a bbappend setting SRCREV:pn-optee-os fails" 1 "FAIL layer-overrides:" "sets SRCREV for optee-os" \
	"INFO layer-overrides: platform-image/recipes-bsp/scratch/scratch_%.bbappend:1 (optee-os)"
run python3 "$script" --root "$W/repo" --tree-only
check "the same bbappend fails --tree-only" 1 "FAIL layer-overrides:"

# --- the fTPM revisions are the effective values, not any matching line.
FTPM_BB=repo/platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb
for var in SRCREV_ftpm SRCREV_mstpm; do
	what=${var#SRCREV_}
	fresh
	add "$FTPM_BB" "$var = \"$other\""
	run python3 "$script" --root "$W/repo" --tree-only
	check "a later $var to another commit in the recipe fails" 1 "FAIL $what-srcrev: $var in" "is $other"
	fresh
	add "$FTPM_BB" "$var:append = \"x\""
	run python3 "$script" --root "$W/repo" --tree-only
	check "an override on $var in the recipe fails" 1 "FAIL $what-srcrev:" "(an override) is not resolved"
	fresh
	add repo/platform-image/recipes-security/optee/optee-ftpm_%.bbappend "$var = \"$other\""
	run python3 "$script" --root "$W/repo" --tree-only
	check "an optee-ftpm bbappend setting $var fails" 1 "FAIL $what-srcrev:" "optee-ftpm_%.bbappend:1 may set it"
	fresh
	add repo/platform-image/conf/distro/trusted-imx95.conf "${var}:pn-optee-ftpm = \"$other\""
	run python3 "$script" --root "$W/repo" --tree-only
	check "a conf line setting $var for optee-ftpm fails" 1 "FAIL $what-srcrev:" "trusted-imx95.conf:"
	# The image build copies local.conf.template into build/conf (#309).
	fresh
	add repo/platform-image/conf/local.conf.template "${var}:pn-optee-ftpm = \"$other\""
	run python3 "$script" --root "$W/repo" --tree-only
	check "a local.conf.template line setting $var for optee-ftpm fails" 1 "FAIL $what-srcrev:" \
		"local.conf.template:" "may set it"
	fresh
	add repo/platform-image/conf/local.conf.template "SRCREV:pn-optee-ftpm = \"$other\""
	run python3 "$script" --root "$W/repo" --tree-only
	check "a local.conf.template SRCREV for optee-ftpm fails $what-srcrev" 1 "FAIL $what-srcrev:" \
		"local.conf.template:"
done
fresh
add "$FTPM_BB" 'require optee-ftpm-pins.inc'
add repo/platform-image/recipes-security/optee/optee-ftpm-pins.inc "SRCREV_ftpm = \"$other\""
run python3 "$script" --root "$W/repo" --tree-only
check "a required file setting SRCREV_ftpm later is the effective value and fails" 1 \
	"FAIL ftpm-srcrev: SRCREV_ftpm in" "optee-ftpm-pins.inc:1" "PASS mstpm-srcrev:"

fresh
add repo/platform-image/conf/distro/trusted-imx95.conf 'PREFERRED_VERSION_u-boot-imx = "2025.04%"'
chk "a PREFERRED_VERSION_u-boot-imx conf line fails" 1 "FAIL layer-overrides:" \
	"sets PREFERRED_VERSION_u-boot-imx for u-boot-imx"

fresh
add repo/platform-image/recipes-security/optee/optee-os_%.bbappend 'SRC_URI = "git://example.invalid/fork.git"'
chk "an optee-os bbappend replacing SRC_URI fails" 1 "FAIL layer-overrides:" "replaces SRC_URI for optee-os"

fresh
add repo/platform-image/recipes-bsp/u-boot/u-boot-imx_2026.%.bbappend 'SRC_URI += "file://local.cfg"'
chk "a u-boot-imx bbappend adding a local file passes, listed as INFO" 0 \
	"INFO layer-overrides: platform-image/recipes-bsp/u-boot/u-boot-imx_2026.%.bbappend:1 (u-boot-imx)" \
	"PASS layer-overrides:"

fresh
add repo/platform-image/recipes-bsp/u-boot/u-boot-imx_%.bbappend 'SRC_URI:append = " git://example.invalid/extra.git"'
chk "a u-boot-imx bbappend appending a remote SRC_URI fails" 1 "adds a non-local SRC_URI entry"

# --- code and constructs that may change a family recipe's source fail closed.
OPTEE_APPEND=repo/platform-image/recipes-security/optee/optee-os_%.bbappend
DISTRO_CONF=repo/platform-image/conf/distro/trusted-imx95.conf
fresh
add "$OPTEE_APPEND" 'python __anonymous() {' "    d.setVar('SRCREV', '$other')" '}'
chk "an optee-os bbappend setting SRCREV in anonymous Python fails" 1 "FAIL layer-overrides:" \
	"optee-os_%.bbappend:" "Python code runs in the context of optee-os"
fresh
add "$OPTEE_APPEND" 'def pick(d):' "    d.setVar('SRCREV', '$other')"
chk "a Python def in an optee-os bbappend fails" 1 "Python code runs in the context of optee-os"
fresh
add "$OPTEE_APPEND" "PINX = \"\${@d.setVar('SRCREV', '$other')}\""
chk "a \${@...} expression that writes fails" 1 "expression that calls setVar"
fresh
add "$OPTEE_APPEND" "PINX = \"\${@d.getVar('PN')\""
chk "a \${@...} expression whose braces do not close fails" 1 "braces do not close"
fresh
add "$OPTEE_APPEND" "PINX = \"\${@1 +}\""
chk "a \${@...} expression that does not parse fails" 1 "cannot parse"
fresh
add "$OPTEE_APPEND" "PINX = \"\${@d.__class__}\""
chk "a \${@...} expression reading a private attribute fails" 1 "expression that reads __class__"
fresh
add "$OPTEE_APPEND" "PINX = \"\${@bb.utils.contains('DISTRO_FEATURES', 'x', 'y', '', d)}\""
chk "a read-only \${@...} expression passes" 0 "PASS layer-overrides:"
fresh
add repo/platform-image/classes/pin-swap.bbclass "SRCREV = \"$other\""
add "$OPTEE_APPEND" 'inherit pin-swap'
chk "an optee-os bbappend inheriting a layer class that sets SRCREV fails" 1 \
	"classes/pin-swap.bbclass:1 sets SRCREV for optee-os"
fresh
add "$OPTEE_APPEND" "inherit \${PINCLASS}"
chk "an optee-os bbappend inheriting a computed class name fails" 1 "a class name this check cannot read"
fresh
add "$OPTEE_APPEND" 'unset SRCREV'
chk "an optee-os bbappend unsetting SRCREV fails" 1 "unsets SRCREV for optee-os"
fresh
add "$OPTEE_APPEND" 'addhandler pin_handler'
chk "an optee-os bbappend adding an event handler fails" 1 "adds an event handler that runs for optee-os"
fresh
add "$OPTEE_APPEND" "\${PINVAR} = \"$other\""
chk "an optee-os bbappend setting a computed variable name fails" 1 "a variable name built from"
fresh
add "$OPTEE_APPEND" "S = \"\${WORKDIR}/fork\""
chk "an optee-os bbappend setting S fails" 1 "sets S for optee-os"
fresh
add repo/platform-image/conf/local.conf.template 'EXTERNALSRC:pn-optee-os = "/src/fork"'
chk "a conf template setting EXTERNALSRC for optee-os fails" 1 "sets EXTERNALSRC for optee-os"
fresh
add repo/platform-image/recipes-security/optee/optee%.bbappend "SRCREV = \"$other\""
chk "a wildcard bbappend matching optee-os sets its SRCREV and fails" 1 \
	"optee%.bbappend:1 sets SRCREV for optee-os" "optee%.bbappend:1 sets SRCREV for optee-os-tadevkit" \
	"FAIL ftpm-srcrev:"
# A configuration file or class applies to every recipe.
fresh
add "$DISTRO_CONF" "SRCREV:forcevariable = \"$other\""
chk "a conf line forcing SRCREV for every recipe fails" 1 "sets SRCREV for every recipe"
fresh
add "$DISTRO_CONF" "SRCREV:pn-busybox = \"$other\""
chk "a conf line setting another recipe's SRCREV passes" 0 "PASS layer-overrides:"
fresh
add repo/platform-image/classes/pin-hook.bbclass 'python () {' "    d.setVar('SRCREV', '$other')" '}'
chk "Python code in a layer class fails" 1 "Python code runs in the context of every recipe"
fresh
add "$DISTRO_CONF" "require \${PINCONF}"
chk "a conf require of a computed path fails" 1 "this check cannot read what it sets"
# Another recipe in a family recipe's place.
fresh
add "$DISTRO_CONF" 'PREFERRED_PROVIDER_virtual/bootloader = "u-boot-fork"'
chk "a conf line making another recipe the bootloader fails" 1 "makes u-boot-fork the provider of virtual/bootloader"
fresh
add "$DISTRO_CONF" 'PREFERRED_PROVIDER_virtual/bootloader = "u-boot-imx"'
chk "a conf line keeping u-boot-imx the bootloader passes" 0 "PASS layer-overrides:"
fresh
add repo/platform-image/recipes-bsp/fork/fork_1.0.bb 'PROVIDES += "optee-os"'
chk "a layer recipe providing optee-os fails" 1 "lets this recipe provide optee-os"
fresh
add repo/platform-image/recipes-bsp/fork/imx-atf_9.9.bb 'SUMMARY = "fork"'
chk "a layer recipe named imx-atf fails" 1 "is a recipe named imx-atf"
fresh
add repo/platform-image/recipes-bsp/imx-atf/imx-atf_2.14.bb 'SUMMARY = "replacement"' "SRCREV = \"$other\""
chk "a layer imx-atf_2.14.bb replacing meta-imx's recipe fails" 1 \
	"imx-atf_2.14.bb" "is a recipe named imx-atf" "SUMMARY bsp-recipe-pins: FAIL"
run python3 "$script" --root "$W/repo" --tree-only
check "a layer imx-atf_2.14.bb replacing meta-imx's recipe fails --tree-only" 1 \
	"is a recipe named imx-atf" "SUMMARY bsp-recipe-pins: FAIL"
fresh
add "$OPTEE_APPEND" 'python () {' "    d.setVar('SRCREV', '$other')" '}'
chk "an optee-os bbappend setting SRCREV in a python () block fails" 1 "FAIL layer-overrides:" \
	"optee-os_%.bbappend:" "Python code runs in the context of optee-os"
run python3 "$script" --root "$W/repo" --tree-only
check "an optee-os bbappend setting SRCREV in a python () block fails --tree-only" 1 "FAIL layer-overrides:" \
	"Python code runs in the context of optee-os"
# The fTPM revisions: code in an optee-ftpm bbappend or a conf file may set them.
fresh
add repo/platform-image/recipes-security/optee/optee-ftpm_%.bbappend 'python () {' "    d.setVar('SRCREV_' + 'ftpm', '$other')" '}'
chk "Python code in an optee-ftpm bbappend fails ftpm-srcrev" 1 "FAIL ftpm-srcrev:" "optee-ftpm_%.bbappend:1 may set it"
fresh
add repo/platform-image/conf/local.conf.template 'unset SRCREV_ftpm'
chk "a conf template unsetting SRCREV_ftpm fails" 1 "FAIL ftpm-srcrev:" "local.conf.template:" "may set it"
fresh
add repo/platform-image/conf/local.conf.template "PINX = \"\${@d.setVar('SRCREV_mstpm', '$other')}\""
chk "a conf template \${@...} expression that writes fails mstpm-srcrev" 1 "FAIL mstpm-srcrev:" "local.conf.template:" "may set it"
# meta-imx recipes: code that may set the resolved variable exits 2.
fresh
add "meta/$ATF" 'python () {' "    d.setVar('SRC' + 'REV', '$other')" '}'
chk "Python setting a computed variable name in imx-atf exits 2" 2 "code may set a variable whose name this check cannot read, SRCREV"
fresh
add "meta/$ATF" "PINX = \"\${@d.setVar('SRCREV', '$other')}\""
chk "a \${@...} expression setting SRCREV in imx-atf exits 2" 2 "code names SRCREV"

fresh
setlock "$W/repo/boot-container/inputs.lock" meta_imx_commit "$other"
chk "meta_imx_commit differing from META_IMX_COMMIT fails" 1 "FAIL meta-imx-commit:"

fresh
setlock "$W/repo/secure-world/bsp.lock" TFA_TAG lf-0.0.0
chk "TFA_TAG differing from LF_RELEASE fails" 1 "FAIL tfa-tag:"

# --- --meta-imx-commit.
fresh
pinned=$(lockval "$W/repo/secure-world/bsp.lock" META_IMX_COMMIT)
EXTRA=(--meta-imx-commit "$pinned")
chk "--meta-imx-commit at META_IMX_COMMIT passes on an export" 0 "PASS meta-imx-head:"
EXTRA=(--meta-imx-commit "$other")
chk "--meta-imx-commit other than META_IMX_COMMIT fails" 1 "FAIL meta-imx-head:"
mkdir -p "$W/meta/.git/refs/heads"
printf 'ref: refs/heads/main\n' >"$W/meta/.git/HEAD"
printf '%s\n' "$other" >"$W/meta/.git/refs/heads/main"
EXTRA=(--meta-imx-commit "$pinned")
chk "--meta-imx-commit other than the tree's HEAD fails" 1 "FAIL meta-imx-head:" "HEAD is $other"
printf '%s\n' "$pinned" >"$W/meta/.git/refs/heads/main"
chk "--meta-imx-commit equal to the tree's HEAD passes" 0 "PASS meta-imx-head:"
EXTRA=()

# --- input the script does not resolve: exit 2.
fresh
add "meta/$ATF" "SRCREV = \"\${@'$other'}\""
chk "a \${@python} expression in a recipe exits 2" 2 "python expression in SRCREV"

fresh
add "meta/$UBOOT" "SRCREV:append = \"x\""
chk "an override on SRCREV exits 2" 2 "(an override) is not resolved"

fresh
add "meta/$ATF" 'SRCBRANCH .= "-x"'
run python3 "$script" --root "$W/repo" --meta-imx "$W/meta"
check "a .= on SRCBRANCH exits 2" 2 "'SRCBRANCH .=' is not resolved"

fresh
put "$OPTEE_COMMON" 'require recipes-security/optee/optee-os.inc' "OPTEE_IMX_REV ?= \"$other\""
chk "a ?= after a require outside the tree exits 2" 2 "may be set by 'require recipes-security/optee/optee-os.inc'"

# --- usage errors: exit 2.
run python3 "$script" --root "$W/repo"
check "neither --meta-imx nor --tree-only exits 2" 2 "exactly one of"
run python3 "$script" --root "$W/repo" --tree-only --meta-imx "$W/meta"
check "both --meta-imx and --tree-only exits 2" 2 "exactly one of"
run python3 "$script" --root "$W/repo" --tree-only --meta-imx-commit "$other"
check "--meta-imx-commit without --meta-imx exits 2" 2 "needs --meta-imx"
run python3 "$script" --root "$W/repo" --meta-imx "$W/meta" --meta-imx-commit abc
check "a short --meta-imx-commit exits 2" 2 "40-hex"
run python3 "$script" --root "$W/repo" --meta-imx "$W/nonexistent"
check "a missing --meta-imx directory exits 2" 2 "is not a directory"
run python3 "$script" --no-such-option
check "an unknown option exits 2" 2
run python3 "$script" --help
check "--help exits 0" 0 "--tree-only"

finish
