#!/usr/bin/env bash
# Static checks of the opt-in ele_client recipe (docs/plans/380.md slice 5,
# docs/secure-key-handling/client.md "The image recipe"). No bitbake: the
# parse is make platform-image-parse on a build host, not run here.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PI="$ROOT/platform-image"
REL=recipes-security/secure-key-handling/trusted-imx95-ele-client_1.0.bb
NAME=trusted-imx95-ele-client
BUILD="$ROOT/scripts/ele-lib-build.sh"

# link_srcs BUILD-SCRIPT: the .c file names on the client link line (the
# compiler call with -o "$out/ele_client" and its continuation lines), sorted.
link_srcs() (
	set -f
	on=0
	while IFS= read -r l; do
		if [ "$on" -eq 0 ]; then
			# shellcheck disable=SC2016  # literal $ text, matched not expanded
			case $l in *'gcc"'*'-o "$out/ele_client"'*) on=1 ;; *) continue ;; esac
		fi
		for w in $l; do
			w=${w//\"/}
			case $w in *.c) echo "${w##*/}" ;; esac
		done
		case $l in *\\) ;; *) break ;; esac
	done <"$1" | sort
)

# var_srcs RECIPE: the words of ELE_CLIENT_SRCS, sorted.
var_srcs() (
	set -f
	while IFS= read -r l; do
		case $l in
		'ELE_CLIENT_SRCS = "'*)
			l=${l#*\"}
			l=${l%\"*}
			for w in $l; do echo "$w"; done
			;;
		esac
	done <"$1" | sort
)

# uri_c RECIPE: the .c file names of SRC_URI (a value continued with
# backslashes is read to its end), sorted.
uri_c() (
	set -f
	on=0
	while IFS= read -r l; do
		if [ "$on" -eq 0 ]; then
			case $l in 'SRC_URI = '* | 'SRC_URI ='*) on=1 ;; *) continue ;; esac
		fi
		for w in $l; do
			w=${w//\"/}
			case $w in file://*.c) echo "${w#file://}" ;; esac
		done
		case $l in *\\) ;; *) break ;; esac
	done <"$1" | sort
)

# check_sources RECIPE BUILD-SCRIPT: case 1, the recipe's source list equals
# the shipped link line. Prints the problems, one per line; empty is clean.
check_sources() {
	local rec=$1 build=$2 link var uri want
	link=$(link_srcs "$build")
	[ -n "$link" ] || { echo "no client link line found in $(basename "$build")"; return 0; }
	var=$(var_srcs "$rec")
	[ "$var" = "$link" ] || echo "ELE_CLIENT_SRCS (${var//$'\n'/ }) differs from the link line (${link//$'\n'/ })"
	uri=$(uri_c "$rec")
	want=$(printf '%s\nele_hsm_consts_check.c\n' "$link" | sort)
	[ "$uri" = "$want" ] || echo "SRC_URI .c files (${uri//$'\n'/ }) differ from the link line plus ele_hsm_consts_check.c (${want//$'\n'/ })"
	return 0
}

# link_line BUILD-SCRIPT OUT: the compiler call with -o "$out/OUT" and its
# continuation lines, joined on one line.
link_line() (
	on=0
	while IFS= read -r l; do
		if [ "$on" -eq 0 ]; then
			case $l in *'gcc"'*"-o \"\$out/$2\""*) on=1 ;; *) continue ;; esac
		fi
		printf '%s ' "$l"
		case $l in *\\) ;; *) break ;; esac
	done <"$1"
)

# bv_outside_optin BUILD-SCRIPT: the lines naming ele_client_bv that are not
# inside the script's `if [ "$board_validation" = 1 ]; then` ... `fi` block
# (comments aside). Empty when the board-validation client is opt-in only.
bv_outside_optin() (
	in=0
	while IFS= read -r l; do
		# shellcheck disable=SC2016 # the script's literal line, not an expansion
		case $l in
		'if [ "$board_validation" = 1 ]; then') in=1; continue ;;
		fi) in=0; continue ;;
		esac
		case $l in *'#'*ele_client_bv* | '#'*) continue ;; esac
		case $l in *ele_client_bv*) [ "$in" -eq 1 ] || printf '%s\n' "$l" ;; esac
	done <"$1"
)

# check_flavours BUILD-SCRIPT: the image's client (ele_client) is linked
# without -DELE_BOARD_VALIDATION; the board-validation client (ele_client_bv)
# is linked with it, and only under the --board-validation opt-in, so the
# default build neither builds nor publishes it. Prints the problems; empty
# is clean.
check_flavours() {
	local img bv out
	img=$(link_line "$1" ele_client)
	bv=$(link_line "$1" ele_client_bv)
	[ -n "$img" ] || echo "no ele_client link line"
	case $img in *ELE_BOARD_VALIDATION*) echo "the ele_client link line defines ELE_BOARD_VALIDATION" ;; esac
	[ -n "$bv" ] || echo "no ele_client_bv link line"
	case $bv in *-DELE_BOARD_VALIDATION*) ;; *) echo "the ele_client_bv link line lacks -DELE_BOARD_VALIDATION" ;; esac
	grep -qx $'\t--board-validation) board_validation=1 ;;' "$1" || echo "no --board-validation option"
	out=$(bv_outside_optin "$1")
	[ -z "$out" ] || echo "ele_client_bv outside the --board-validation opt-in: $out"
	return 0
}

# check_content RECIPE: case 2 and the recipe's own shape.
check_content() {
	local rec=$1 w
	# ELE_BOARD_VALIDATION and ele_client_bv: the image's client is built
	# without the board-validation probe and its key-store CREATE path.
	for w in ele_hsm_cli_double.c ele_hsm_fake.c ele_stub.c systemctl SYSTEMD_SERVICE USERADD blob IMAGE_INSTALL: \
		ELE_BOARD_VALIDATION ele_client_bv; do
		if grep -qF "$w" "$rec"; then echo "recipe names $w"; fi
	done
	if grep -E '^SRC_URI' "$rec" | grep -oE '[A-Za-z][A-Za-z0-9+.-]*://' | grep -vqx 'file://'; then
		echo "SRC_URI has a scheme other than file"
	fi
	grep -qE '^DEPENDS = "imx-secure-enclave"' "$rec" || echo "DEPENDS is not imx-secure-enclave"
	grep -qE '^RDEPENDS:\$\{PN\} = "imx-secure-enclave"' "$rec" || echo "RDEPENDS is not imx-secure-enclave"
	grep -qE 'install -m 0755 \$\{B\}/ele_client \$\{D\}\$\{sbindir\}/ele_client$' "$rec" || echo "ele_client not installed at 0755 in sbindir"
	# the constants check is compiled, and before the link
	local n=0 syn=0 lnk=0 l
	while IFS= read -r l; do
		n=$((n + 1))
		# shellcheck disable=SC2016  # literal $ text, matched not expanded
		case $l in
		*'-fsyntax-only'*ele_hsm_consts_check.c*) [ "$syn" -ne 0 ] || syn=$n ;;
		*'-o ${B}/ele_client'*) [ "$lnk" -ne 0 ] || lnk=$n ;;
		esac
	done <"$rec"
	if [ "$syn" -eq 0 ] || [ "$lnk" -eq 0 ] || [ "$syn" -gt "$lnk" ]; then
		echo "ele_hsm_consts_check.c is not compiled before the link"
	fi
	return 0
}

# check_images LAYERDIR: case 3, no image recipe and no conf file names the package.
check_images() {
	local pi=$1 f
	for f in "$pi"/recipes-core/images/*.bb; do
		if grep -qF "$NAME" "$f"; then echo "$(basename "$f") names $NAME"; fi
	done
	if grep -rqF "$NAME" "$pi/conf"; then echo "a conf file names $NAME"; fi
	return 0
}

# check_header RECIPE: case 4, the leading comment says opt-in and names the
# CORE_IMAGE_EXTRA_INSTALL line and MISSING; MISSING marks follow below it.
check_header() {
	local rec=$1 l head="" body=0 opt=0 miss=0
	while IFS= read -r l; do
		case $l in
		'#'*) [ "$body" -eq 1 ] || head="$head$l
" ;;
		*) body=1 ;;
		esac
		case $l in *MISSING:*) miss=$((miss + 1)) ;; esac
	done <"$rec"
	case $head in *"CORE_IMAGE_EXTRA_INSTALL += \"$NAME\""*) opt=1 ;; esac
	[ "$opt" -eq 1 ] || echo "header lacks the CORE_IMAGE_EXTRA_INSTALL line"
	case $head in *Opt-in*) ;; *) echo "header does not say opt-in" ;; esac
	case $head in *MISSING*) ;; *) echo "header does not name MISSING" ;; esac
	[ "$miss" -ge 3 ] || echo "fewer than three MISSING: marks"
	return 0
}

report() { # name problems
	if [ -z "$2" ]; then pass "$1"; else fail "$1" "$2"; fi
}

report "case 1: the recipe's source list equals the link line of ele-lib-build.sh" "$(check_sources "$PI/$REL" "$BUILD")"
report "case 2: no test double, no unit, account or storage path; file:// only; DEPENDS/RDEPENDS; install" "$(check_content "$PI/$REL")"
report "case 2b: ele_client is linked without the board-validation probe, ele_client_bv with it and only under --board-validation" "$(check_flavours "$BUILD")"
report "case 3: no image recipe or conf file names $NAME" "$(check_images "$PI")"
report "case 4: header comment: opt-in, CORE_IMAGE_EXTRA_INSTALL line, MISSING" "$(check_header "$PI/$REL")"
expect "the link line has four or more sources" test "$(link_srcs "$BUILD" | wc -l)" -ge 4
# shellcheck disable=SC2016  # literal $ text, matched not expanded
expect "every SRC_URI file exists in secure-key-handling/client" sh -c '
	for f in $(grep -oE "file://[^ \"\\\\]+" "$1"); do
		[ -f "$2/${f#file://}" ] || exit 1
	done' sh "$PI/$REL" "$ROOT/secure-key-handling/client"

# case 5: negatives in scratch copies; each must be reported
neg() { # name problems
	if [ -n "$2" ]; then pass "negative: $1"; else fail "negative: $1 was not caught"; fi
}
s=$(mktemp -d "$TMP_ROOT/ec.XXXXXX")
mkdir -p "$s/images" "$s/pi"
cp "$PI/$REL" "$s/stub.bb"
sed -E -i 's|^(ELE_CLIENT_SRCS = "[^"]*)"|\1 ele_stub.c"|' "$s/stub.bb"
neg "a recipe adding ele_stub.c fails case 2" "$(check_content "$s/stub.bb")"
neg "a recipe adding ele_stub.c fails case 1" "$(check_sources "$s/stub.bb" "$BUILD")"
cp "$PI/$REL" "$s/fake.bb"
sed -E -i 's|file://ele_secure.h|file://ele_secure.h file://ele_hsm_fake.c|' "$s/fake.bb"
neg "a SRC_URI with ele_hsm_fake.c fails case 2" "$(check_content "$s/fake.bb")"
cp "$BUILD" "$s/build.sh"
# shellcheck disable=SC2016  # literal $ text, matched not expanded
sed -E -i 's|("\$cdir/ele_client_cli\.c")|\1 "$cdir/ele_trace.c"|' "$s/build.sh"
neg "a link line with an extra source fails case 1" "$(check_sources "$PI/$REL" "$s/build.sh")"
cp "$PI/$REL" "$s/order.bb"
sed -E -i '/-fsyntax-only/d' "$s/order.bb"
neg "a recipe without the constants check fails" "$(check_content "$s/order.bb")"
cp "$PI/$REL" "$s/unit.bb"
# shellcheck disable=SC2016  # the text is a literal ${PN}
printf 'SYSTEMD_SERVICE:${PN} = "x.service"\n' >>"$s/unit.bb"
neg "a recipe with a unit fails case 2" "$(check_content "$s/unit.bb")"
cp "$PI/$REL" "$s/bv.bb"
# shellcheck disable=SC2016  # the replacement is a literal ${B}
sed -E -i 's|-o \$\{B\}/ele_client |-DELE_BOARD_VALIDATION -o ${B}/ele_client |' "$s/bv.bb"
neg "a recipe compiling the probe in (-DELE_BOARD_VALIDATION) fails case 2" "$(check_content "$s/bv.bb")"
cp "$BUILD" "$s/bvbuild.sh"
# shellcheck disable=SC2016  # literal $ text, matched not expanded
sed -E -i 's|-Werror -o "\$out/ele_client" |-Werror -DELE_BOARD_VALIDATION -o "$out/ele_client" |' "$s/bvbuild.sh"
neg "an ele_client link line with -DELE_BOARD_VALIDATION fails case 2b" "$(check_flavours "$s/bvbuild.sh")"
cp "$BUILD" "$s/nobv.sh"
sed -E -i 's|-Werror -DELE_BOARD_VALIDATION -o|-Werror -o|' "$s/nobv.sh"
neg "an ele_client_bv link line without -DELE_BOARD_VALIDATION fails case 2b" "$(check_flavours "$s/nobv.sh")"
# The default build must neither build nor publish ele_client_bv (Codex
# round 2 at 25f0b57e): building it unconditionally, or naming it in the
# default SHA256SUMS, fails case 2b.
cp "$BUILD" "$s/always.sh"
# shellcheck disable=SC2016  # literal $ text, matched not expanded
sed -E -i 's|^if \[ "\$board_validation" = 1 \]; then$|if true; then|' "$s/always.sh"
neg "an ele_client_bv build outside the --board-validation opt-in fails case 2b" "$(check_flavours "$s/always.sh")"
cp "$BUILD" "$s/sums.sh"
# shellcheck disable=SC2016  # literal $ text, matched not expanded
sed -E -i 's|sha256sum -- \*\.so\.\* "\$\{bins\[@\]\}"|sha256sum -- *.so.* ele_client ele_client_bv|' "$s/sums.sh"
neg "a default SHA256SUMS naming ele_client_bv fails case 2b" "$(check_flavours "$s/sums.sh")"
cp "$BUILD" "$s/noopt.sh"
sed -E -i '/--board-validation\) board_validation=1 ;;/d' "$s/noopt.sh"
neg "a build script without the --board-validation option fails case 2b" "$(check_flavours "$s/noopt.sh")"
cp -R "$PI/." "$s/pi/"
printf 'CORE_IMAGE_EXTRA_INSTALL += "%s"\n' "$NAME" >>"$s/pi/recipes-core/images/trusted-imx95-image-debug.bb"
neg "an image naming the package fails case 3" "$(check_images "$s/pi")"
cp "$PI/$REL" "$s/head.bb"
sed -E -i '/CORE_IMAGE_EXTRA_INSTALL/d' "$s/head.bb"
neg "a header without the opt-in line fails case 4" "$(check_header "$s/head.bb")"

# case 6: the recipe sets nothing on the library's recipe
out=$(cd "$ROOT" && python3 scripts/ele-lib-pins-check.py --tree-only 2>&1 || true)
case $out in
*'SUMMARY ele-lib-pins: PASS'*) pass "case 6: ele-lib-pins-check --tree-only PASS" ;;
*) fail "case 6: ele-lib-pins-check --tree-only" "$(echo "$out" | tail -n 5)" ;;
esac

finish
