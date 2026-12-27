#!/usr/bin/env bash
# Offline checks of the case-open switch overlay source and its note (issue
# #307, part of #26 and #283): the overlay parses, muxes one free J15 pad to a
# GPIO input with the pull-up, names the line case-open, agrees with
# docs/hsm-self-defence/case-switch.md, names nothing it may not, and the
# kernel append builds the second device tree only when the variable is set
# (TRUSTED_IMX95_CASE_SWITCH = "1", #26 slice 13): it names the overlay source
# in a plain SRC_URI line, and only the task that places it and the
# KERNEL_DEVICETREE entry follow the variable, which defaults off and which no
# other file in the layer names. No network. The dtc compile of the overlay is
# required where REQUIRE_DTC=1 (the toolchain image sets it) and skipped with a
# note elsewhere.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

DTSO_REL=platform-image/recipes-kernel/linux/files/imx95-frdm-pro-case-switch.dtso
DOC_REL=docs/hsm-self-defence/case-switch.md
DTSO_NAME=${DTSO_REL##*/}

# The GPIO_IO pads any node muxes in the board device tree of nxp-imx/linux-imx
# at tag lf-6.18.37-2.1.0 (arch/arm64/boot/dts/freescale/imx95-19x19-frdm-pro.dts
# and the one file it includes, imx95.dtsi, which muxes none).
USED_PADS=(04 05 08 09 10 11 28 29 30 31 32 34 35)
# GPIO_IO pads the stock System Manager configuration grants to the M7 (tamper
# survey, "A cover switch Linux can read").
M7_PADS=(14 15 36 37)
# Pads that reach J15 only through 0-ohm resistors (IMX95RM §7.1.2).
RES_PADS=(00 01)
# The J15 pin of every SoC pad wired straight to it (UM12527 Rev. 1.0, p. 7;
# design files 95794 rev B1, netlist).
declare -A J15=([02]=3 [03]=5 [04]=7 [14]=8 [15]=10 [17]=11 [18]=12 [27]=13
	[22]=15 [23]=16 [24]=18 [25]=22 [07]=26 [05]=29 [06]=31 [12]=32 [13]=33
	[19]=35 [16]=36 [26]=37 [20]=38 [21]=40)
J15_GND=(6 9 14 20 25 30 34 39)
# J15 pins behind the analog switch shared with SPI3 (design files 95794 rev B1).
MUX_PINS=(19 21 23 24)
# The pin function the overlay names, and its value in imx95-pinfunc.h at the
# same tag (for the dtc step only).
PINFUNC_NAME=IMX95_PAD_GPIO_IO24__GPIO2_IO_BIT24
PINFUNC_VALUE="0x0070 0x0274 0x0000 0x00 0x00"
# Words the overlay may not hold, in any case.
FORBIDDEN=(tamper bbsm ocotp fuse rpmb snvs gpio-hog)
# The kernel append (relative to platform-image/), the one BitBake file that may
# name the overlay, and the second device tree it builds from it (#26 slice 13).
KAPPEND_REL=recipes-kernel/linux/linux-imx_%.bbappend
DTB_NAME=imx95-19x19-frdm-pro-case-switch.dtb
SWITCH_VAR=TRUSTED_IMX95_CASE_SWITCH
# The overlay source inside the layer (the overlay itself, not a user of it).
DTSO_LAYER_REL=${DTSO_REL#platform-image/}
# The default (off), the plain SRC_URI line naming the overlay source, the
# guard of the one assignment naming the case-switch dtb and that assignment,
# the task that places the overlay in the kernel tree, and the line that adds
# that task.
DEFAULT_LINE="$SWITCH_VAR ??= \"\""
SRC_LINE="SRC_URI += \"file://$DTSO_NAME\""
GUARD="oe.utils.conditional('$SWITCH_VAR', '1', "
KDT_LINE="KERNEL_DEVICETREE:append = \"\${@${GUARD}' freescale/$DTB_NAME', '', d)}\""
TASK=do_case_switch_dts
TASK_GUARD="if d.getVar('$SWITCH_VAR') == '1':"
# The kernel's overlay rule: the image's own board tree, the trusted tree (the
# secure-window reservation and the CMA change), with the overlay applied.
BASE_DTB=imx95-19x19-frdm-pro-trusted.dtb
COMPOSITE="${DTB_NAME%.dtb}-dtbs := $BASE_DTB ${DTSO_NAME%.dtso}.dtbo"
# The Makefile line that builds the case-switch dtb, and the task's guard line,
# which names the rule but is not one.
DTB_LINE="dtb-\$(CONFIG_ARCH_MXC) += $DTB_NAME"
RULE_GUARD="if ! grep -q '^${DTB_NAME%.dtb}-dtbs :=' \$dts/Makefile; then"

# in_list WORD LIST...: WORD is one of LIST.
in_list() {
	local w=$1 x
	shift
	for x in "$@"; do [ "$x" = "$w" ] && return 0; done
	return 1
}

# strip_comments TEXT: TEXT without /* */ and // comments; "UNTERMINATED" when a
# block comment does not close.
strip_comments() {
	local t=$1 pre rest out="" line
	while [[ $t == *'/*'* ]]; do
		pre=${t%%'/*'*}
		rest=${t#*'/*'}
		if [[ $rest != *'*/'* ]]; then
			echo UNTERMINATED
			return
		fi
		t=$pre${rest#*'*/'}
	done
	while IFS= read -r line; do
		out+=${line%%//*}$'\n'
	done <<<"$t"
	printf '%s' "$out"
}

# structure BODY: prints a reason per structural fault of comment-free BODY.
structure() {
	local body=$1 line t depth=0 incells=0 c i flat
	[[ $body == *"/dts-v1/;"*"/plugin/;"* ]] || echo "structure: no /dts-v1/; then /plugin/;"
	for ((i = 0; i < ${#body}; i++)); do
		c=${body:i:1}
		if [ "$c" = "{" ]; then
			depth=$((depth + 1))
		elif [ "$c" = "}" ]; then
			depth=$((depth - 1))
			[ "$depth" -ge 0 ] || { echo "structure: a } closes nothing"; return; }
		fi
	done
	[ "$depth" -eq 0 ] || echo "structure: unbalanced braces ($depth open)"
	while IFS= read -r line; do
		t=${line#"${line%%[![:space:]]*}"}
		t=${t%"${t##*[![:space:]]}"}
		[ -n "$t" ] || continue
		[[ $t == "#include "* ]] && continue
		if [ "$incells" -eq 1 ]; then
			[[ $t == *">"* ]] || continue
			incells=0
			[[ $t == *">;" || $t == *">," ]] || echo "structure: a cell list is not terminated: $t"
			continue
		fi
		if [[ $t == *"<"* && $t != *">"* ]]; then
			incells=1
			continue
		fi
		case $t in
		*"{" | *";" | *",") ;;
		*) echo "structure: a statement is not terminated: $t" ;;
		esac
	done <<<"$body"
	[ "$incells" -eq 0 ] || echo "structure: a cell list never closes"
	flat=${body//[[:space:]]/}
	[[ $flat != *"}"[!\;]* && $flat != *"}" ]] || echo "structure: a node is not closed with };"
}

# build_check PIROOT: prints a reason per way the layer under PIROOT could
# compile, install or ship anything of the overlay with the switch off:
# (a) the kernel append defaults SWITCH_VAR off with one DEFAULT_LINE and no
# other file in the layer names SWITCH_VAR (no image recipe, no conf, no
# yaml); (b) the overlay source is named only by the one plain SRC_LINE and
# inside the task body, and no other file names the overlay; (c) the
# case-switch dtb is named, outside the task, only by the one guarded
# KDT_LINE; (d) the task is added only under the SWITCH_VAR guard, and adds
# exactly one overlay rule, COMPOSITE, and the DTB_LINE.
build_check() {
	local piroot=$1 f rel txt line t prev="" n=0 intask=0 src=0 kdt=0 comp=0 rules=0 dtbl=0 added=0 def=0
	local stem=${DTSO_NAME%.dtso} dstem=${DTB_NAME%.dtb} tname=${TASK#do_}
	while IFS= read -r -d '' f; do
		rel=${f#"$piroot"/}
		[ "$rel" = "$KAPPEND_REL" ] && continue
		[ "$rel" = "$DTSO_LAYER_REL" ] && continue
		txt=$(<"$f")
		[[ $txt == *"$SWITCH_VAR"* ]] &&
			echo "$rel names $SWITCH_VAR: only the kernel append sets it, and the default is off"
		[[ $txt == *"$stem"* || $txt == *"$dstem"* ]] &&
			echo "named by $rel: only the kernel append builds the overlay"
	done < <(find "$piroot" -type f -print0)

	f=$piroot/$KAPPEND_REL
	if [ ! -f "$f" ]; then
		echo "no kernel append $KAPPEND_REL"
		return
	fi
	while IFS= read -r line; do
		n=$((n + 1))
		t=${line#"${line%%[![:space:]]*}"}
		t=${t%"${t##*[![:space:]]}"}
		[[ $t == "#"* ]] && continue
		if [ "$intask" -eq 1 ]; then
			if [ "$t" = "}" ]; then
				intask=0
			elif [[ $t == *"$dstem-dtbs"* && $t != "$RULE_GUARD" ]]; then
				rules=$((rules + 1))
				[ "$t" = "'$COMPOSITE' \\" ] && comp=1
			elif [ "$t" = "'$DTB_LINE' >>\$dts/Makefile" ]; then
				dtbl=$((dtbl + 1))
			fi
			continue
		fi
		if [ "$t" = "$TASK() {" ]; then
			intask=1
			continue
		fi
		if [[ $t == *"$tname"* ]]; then
			if [ "$t" = "bb.build.addtask('$TASK', 'do_configure', 'do_patch', d)" ] && [ "$prev" = "$TASK_GUARD" ]; then
				added=$((added + 1))
			else
				echo "line $n of the kernel append adds $TASK outside the $SWITCH_VAR guard: $t"
			fi
		fi
		if [[ $t == *"$SWITCH_VAR"* ]]; then
			if [ "$t" = "$DEFAULT_LINE" ]; then
				def=$((def + 1))
			elif [ "$t" != "$TASK_GUARD" ] && [ "$t" != "$KDT_LINE" ]; then
				echo "line $n of the kernel append names $SWITCH_VAR other than in its default, the task guard or the KERNEL_DEVICETREE guard: $t"
			fi
		fi
		if [[ $t == *"$stem"* ]]; then
			if [ "$t" = "$SRC_LINE" ]; then
				src=$((src + 1))
			else
				echo "line $n of the kernel append names $DTSO_NAME outside the plain SRC_URI line and the task: $t"
			fi
		fi
		if [[ $t == *"$dstem"* ]]; then
			if [ "$t" = "$KDT_LINE" ]; then
				kdt=$((kdt + 1))
			else
				echo "line $n of the kernel append names $DTB_NAME outside the $SWITCH_VAR guard: $t"
			fi
		fi
		[ -n "$t" ] && prev=$t
	done <"$f"
	[ "$intask" -eq 0 ] || echo "$TASK in the kernel append never closes"
	[ "$def" -eq 1 ] || echo "the kernel append does not default $SWITCH_VAR off with one line: $DEFAULT_LINE"
	[ "$src" -eq 1 ] || echo "the kernel append does not put $DTSO_NAME in SRC_URI with one plain line: $SRC_LINE"
	[ "$kdt" -eq 1 ] || echo "the kernel append does not add freescale/$DTB_NAME to KERNEL_DEVICETREE, once and only when $SWITCH_VAR is 1"
	[ "$comp" -eq 1 ] || echo "$TASK does not add the kernel's overlay rule: $COMPOSITE"
	[ "$rules" -eq 1 ] || echo "$TASK holds $rules overlay rules for $DTB_NAME, want exactly 1"
	[ "$dtbl" -eq 1 ] || echo "$TASK does not add the line that builds the dtb, once: $DTB_LINE"
	[ "$added" -eq 1 ] || echo "the kernel append does not add $TASK once, when $SWITCH_VAR is 1"
}

# case_check DTSO DOC PIROOT: the whole check; prints the reasons, fails on any.
case_check() {
	local dtso=$1 doc=$2 piroot=$3 raw body lower w n=0 pad="" func="" cfg="" bit=""
	local rest names line dpad="" dpin="" dgnd="" dbit="" f txt gp
	local reasons=()
	raw=$(<"$dtso")
	lower=${raw,,}
	for w in "${FORBIDDEN[@]}"; do
		[[ $lower == *"$w"* ]] && reasons+=("forbidden word: $w")
	done
	body=$(strip_comments "$raw")
	if [ "$body" = UNTERMINATED ]; then
		reasons+=("structure: a block comment never closes")
		body=""
	fi
	while IFS= read -r line; do
		[ -n "$line" ] && reasons+=("$line")
	done < <(structure "$body")

	rest=$body
	while [[ $rest =~ IMX95_PAD_([A-Z0-9_]+)__([A-Z0-9_]+)[[:space:]]+(0x[0-9a-fA-F]+) ]]; do
		n=$((n + 1))
		pad=${BASH_REMATCH[1]} func=${BASH_REMATCH[2]} cfg=${BASH_REMATCH[3]}
		rest=${rest#*"${BASH_REMATCH[0]}"}
	done
	if [ "$n" -ne 1 ]; then
		reasons+=("the overlay muxes $n pads, want exactly 1")
	fi
	if [ "$n" -ge 1 ]; then
		if [[ $pad =~ ^GPIO_IO([0-9][0-9])$ ]]; then
			gp=${BASH_REMATCH[1]}
			[[ $func =~ ^GPIO2_IO_BIT([0-9]+)$ ]] && bit=${BASH_REMATCH[1]}
			[ -n "$bit" ] && [ "$((10#$bit))" -eq "$((10#$gp))" ] ||
				reasons+=("$pad is muxed to $func, not to its GPIO2 bit")
			in_list "$gp" "${USED_PADS[@]}" &&
				reasons+=("$pad is used by the pinned board device tree (lf-6.18.37-2.1.0)")
			in_list "$gp" "${M7_PADS[@]}" &&
				reasons+=("$pad is granted to the M7 by the stock System Manager configuration")
			in_list "$gp" "${RES_PADS[@]}" &&
				reasons+=("$pad reaches J15 only through 0-ohm resistors")
			if [ -z "${J15[$gp]:-}" ]; then
				reasons+=("$pad is not wired straight to J15")
			elif in_list "${J15[$gp]}" "${MUX_PINS[@]}"; then
				reasons+=("$pad is on J15 pin ${J15[$gp]}, behind the SPI3 analog switch")
			fi
		else
			reasons+=("$pad is not a GPIO_IO pad")
		fi
		if ((!(cfg & 0x200) || (cfg & 0x400))); then
			reasons+=("pin config $cfg does not set the pull-up alone (bit 9 set, bit 10 clear)")
		fi
	fi

	# The line name: on &gpio2, at the pad's bit, and nowhere else.
	if [[ $body =~ \&gpio2[[:space:]]*\{([^\}]*)\} ]]; then
		txt=${BASH_REMATCH[1]}
		[[ $txt == *"pinctrl-0"*"&pinctrl_case_switch"* ]] ||
			reasons+=("&gpio2 does not select pinctrl_case_switch")
		if [[ $txt =~ gpio-line-names[[:space:]]*=([^\;]*)\; ]]; then
			names=${BASH_REMATCH[1]}
			local idx=0 at=-1 count=0
			while [[ $names =~ \"([^\"]*)\" ]]; do
				if [ -n "${BASH_REMATCH[1]}" ]; then
					count=$((count + 1))
					[ "${BASH_REMATCH[1]}" = case-open ] && at=$idx
				fi
				idx=$((idx + 1))
				names=${names#*"${BASH_REMATCH[0]}"}
			done
			[ "$count" -eq 1 ] && [ "$at" -ge 0 ] ||
				reasons+=("gpio-line-names does not name exactly one line, case-open")
			[ -z "$bit" ] || [ "$at" -eq "$((10#$bit))" ] ||
				reasons+=("case-open is line $at, the pad is GPIO2 bit $bit")
			[ "$idx" -eq 32 ] || reasons+=("gpio-line-names has $idx names, gpio2 has 32 lines")
		else
			reasons+=("&gpio2 has no gpio-line-names")
		fi
	else
		reasons+=("no &gpio2 node")
	fi

	# The note's table agrees with the overlay.
	while IFS= read -r line; do
		[[ $line =~ ^\|\ Pad\ \|\ \`(GPIO_IO[0-9]+)\`\ \|$ ]] && dpad=${BASH_REMATCH[1]}
		[[ $line =~ ^\|\ J15\ pin\ \|\ ([0-9]+)\ \|$ ]] && dpin=${BASH_REMATCH[1]}
		[[ $line =~ ^\|\ GND\ pin\ \|\ ([0-9]+)\ \|$ ]] && dgnd=${BASH_REMATCH[1]}
		[[ $line =~ ^\|\ GPIO\ \|\ GPIO2\ bit\ ([0-9]+)\ \|$ ]] && dbit=${BASH_REMATCH[1]}
	done <"$doc"
	[ "$dpad" = "$pad" ] || reasons+=("the note's pad '$dpad' is not the overlay's '$pad'")
	[ -n "$bit" ] && [ "$dbit" = "$((10#$bit))" ] ||
		reasons+=("the note's GPIO2 bit '$dbit' is not the overlay's '$bit'")
	if [ -n "${gp:-}" ] && [ "$dpin" != "${J15[$gp]:-}" ]; then
		reasons+=("the note's J15 pin '$dpin' is not the overlay pad's '${J15[$gp]:-none}'")
	fi
	in_list "$dpin" "${MUX_PINS[@]}" && reasons+=("the note's J15 pin $dpin is behind the SPI3 analog switch")
	if ! in_list "$dgnd" "${J15_GND[@]}"; then
		reasons+=("the note's GND pin '$dgnd' is not a J15 GND pin")
	elif [ -n "$dpin" ] && ! { [ $((dpin - dgnd)) -eq 2 ] || [ $((dgnd - dpin)) -eq 2 ] ||
		{ [ $((dpin % 2)) -eq 1 ] && [ "$dgnd" -eq $((dpin + 1)) ]; } ||
		{ [ $((dgnd % 2)) -eq 1 ] && [ "$dpin" -eq $((dgnd + 1)) ]; }; }; then
		reasons+=("the note's GND pin $dgnd is not next to J15 pin $dpin")
	fi

	while IFS= read -r line; do
		[ -n "$line" ] && reasons+=("$line")
	done < <(build_check "$piroot")

	if [ "${#reasons[@]}" -ne 0 ]; then
		printf '%s\n' "${reasons[@]}"
		return 1
	fi
	echo "case-switch: OK ($pad, J15 pin ${J15[$gp]}, GPIO2 bit $((10#$bit)))"
}

DTSO=$ROOT/$DTSO_REL
DOC=$ROOT/$DOC_REL
PI=$ROOT/platform-image

run case_check "$DTSO" "$DOC" "$PI"
check "case-switch: the overlay and the note pass" 0 \
	"case-switch: OK (GPIO_IO24, J15 pin 18, GPIO2 bit 24)"

# dtc: compile a copy with the pin function macro replaced, and show the step
# fails on a broken copy. Required where REQUIRE_DTC=1 (the toolchain image sets
# it); skipped with a note elsewhere. DTC names the compiler (default dtc).
DTC=${DTC:-dtc}
if command -v "$DTC" >/dev/null 2>&1; then
	t=$(<"$DTSO")
	t=${t//"#include \"imx95-pinfunc.h\""/}
	[[ $t == *"$PINFUNC_NAME"* ]] || fail "case-switch: dtc copy" "$PINFUNC_NAME not in the overlay"
	printf '%s\n' "${t//"$PINFUNC_NAME"/"$PINFUNC_VALUE"}" >"$TMP_ROOT/cs.dts"
	run "$DTC" -@ -q -I dts -O dtb -o "$TMP_ROOT/cs.dtbo" "$TMP_ROOT/cs.dts"
	check "case-switch: dtc compiles the overlay with the macro replaced" 0
	# The same copy with its last closing "};" removed: the compile must fail.
	t=$(<"$TMP_ROOT/cs.dts")
	[[ $t == *"};"* ]] || fail "case-switch: dtc broken copy" "no closing }; in the overlay"
	printf '%s\n' "${t%"};"*}${t##*"};"}" >"$TMP_ROOT/cs-broken.dts"
	run "$DTC" -@ -q -I dts -O dtb -o "$TMP_ROOT/cs-broken.dtbo" "$TMP_ROOT/cs-broken.dts"
	check "case-switch: dtc refuses a broken overlay copy" nonzero
elif [ "${REQUIRE_DTC:-}" = 1 ]; then
	fail "case-switch: dtc" "dtc is required (REQUIRE_DTC=1) and is not on PATH: $DTC"
else
	echo "note: dtc is not on PATH; the compile step is skipped (the structural checks ran)"
fi

# mut NAME FROM TO [doc]: a copy of the overlay (or of the note, with "doc")
# with FROM replaced by TO.
mut() {
	local name=$1 from=$2 to=$3 which=${4:-dtso} src t
	mkdir -p "$TMP_ROOT/$name"
	cp "$DTSO" "$TMP_ROOT/$name/o.dtso"
	cp "$DOC" "$TMP_ROOT/$name/n.md"
	if [ "$which" = doc ]; then src=$TMP_ROOT/$name/n.md; else src=$TMP_ROOT/$name/o.dtso; fi
	t=$(<"$src")
	[[ $t == *"$from"* ]] || { echo "mutant $name: '$from' not found" >&2; return 1; }
	printf '%s\n' "${t/"$from"/"$to"}" >"$src"
}

# negative NAME WANT: the check fails on the mutant NAME, saying WANT.
negative() {
	run case_check "$TMP_ROOT/$1/o.dtso" "$TMP_ROOT/$1/n.md" "$PI"
	check "case-switch: mutant $1 fails" nonzero "$2"
}

mut used-pad "IMX95_PAD_GPIO_IO24__GPIO2_IO_BIT24" "IMX95_PAD_GPIO_IO04__GPIO2_IO_BIT4"
negative used-pad "GPIO_IO04 is used by the pinned board device tree"
mut m7-pad "IMX95_PAD_GPIO_IO24__GPIO2_IO_BIT24" "IMX95_PAD_GPIO_IO14__GPIO2_IO_BIT14"
negative m7-pad "GPIO_IO14 is granted to the M7"
mut resistor-pad "IMX95_PAD_GPIO_IO24__GPIO2_IO_BIT24" "IMX95_PAD_GPIO_IO00__GPIO2_IO_BIT0"
negative resistor-pad "GPIO_IO00 reaches J15 only through 0-ohm resistors"
mut mux-pin "| J15 pin | 18 |" "| J15 pin | 19 |" doc
negative mux-pin "the note's J15 pin 19 is behind the SPI3 analog switch"
mut pull-down "0x31e" "0x51e"
negative pull-down "does not set the pull-up alone"
mut no-pull "0x31e" "0x11e"
negative no-pull "does not set the pull-up alone"
mut hog '"case-open", "", "", "", "", "", "", "";' \
	'"case-open", "", "", "", "", "", "", "";
	case-hog { gpio-hog; gpios = <24 0>; input; };'
negative hog "forbidden word: gpio-hog"
mut tamper-word "Built only" "TAMPER0 note. Built only"
negative tamper-word "forbidden word: tamper"
mut ocotp-node "&gpio2 {" "&ocotp { };
&gpio2 {"
negative ocotp-node "forbidden word: ocotp"
mut fuse-word "Built only" "Fuse note. Built only"
negative fuse-word "forbidden word: fuse"
mut doc-pin "| J15 pin | 18 |" "| J15 pin | 16 |" doc
negative doc-pin "the note's J15 pin '16' is not the overlay pad's '18'"
# shellcheck disable=SC2016 # the backticks are the note's Markdown, not a command
mut doc-pad '| Pad | `GPIO_IO24` |' '| Pad | `GPIO_IO23` |' doc
negative doc-pad "the note's pad 'GPIO_IO23' is not the overlay's 'GPIO_IO24'"
mut doc-gnd "| GND pin | 20 |" "| GND pin | 9 |" doc
negative doc-gnd "the note's GND pin 9 is not next to J15 pin 18"
mut line-name '"case-open", ""' '"case_open", ""'
negative line-name "does not name exactly one line, case-open"
mut line-index '"case-open", "",' '"", "case-open",'
negative line-index "case-open is line 25, the pad is GPIO2 bit 24"
mut two-pads "0x31e" "0x31e
			IMX95_PAD_GPIO_IO25__GPIO2_IO_BIT25		0x31e"
negative two-pads "the overlay muxes 2 pads, want exactly 1"
mut no-semicolon 'pinctrl-names = "default";' 'pinctrl-names = "default"'
negative no-semicolon "structure: a statement is not terminated"
mut brace "&gpio2 {" "&gpio2 { {"
negative brace "structure: unbalanced braces"
mut no-plugin "/plugin/;" ""
negative no-plugin "structure: no /dts-v1/; then /plugin/;"

# The kernel append builds the second device tree only when the variable is
# set. pimut NAME FILE FROM TO: a copy of platform-image/ with FROM replaced by
# TO in FILE (relative to it); an empty FROM appends TO.
pimut() {
	local name=$1 rel=$2 from=$3 to=$4 t
	mkdir -p "$TMP_ROOT/pi-$name"
	cp -R "$PI/." "$TMP_ROOT/pi-$name/"
	if [ -z "$from" ]; then
		printf '%s\n' "$to" >>"$TMP_ROOT/pi-$name/$rel"
		return
	fi
	t=$(<"$TMP_ROOT/pi-$name/$rel")
	[[ $t == *"$from"* ]] || { echo "mutant pi-$name: '$from' not found" >&2; return 1; }
	printf '%s\n' "${t/"$from"/"$to"}" >"$TMP_ROOT/pi-$name/$rel"
}

# pinegative NAME WANT: the check fails on the platform-image mutant NAME.
pinegative() {
	run case_check "$DTSO" "$DOC" "$TMP_ROOT/pi-$1"
	check "case-switch: build mutant $1 fails" nonzero "$2"
}

# (a) The switch defaults off, and only the kernel append names it.
pimut weak-default "$KAPPEND_REL" "$DEFAULT_LINE" "$SWITCH_VAR ??= \"1\""
pinegative weak-default "does not default $SWITCH_VAR off with one line"
pimut no-default "$KAPPEND_REL" "$DEFAULT_LINE" ""
pinegative no-default "does not default $SWITCH_VAR off with one line"
pimut override-set "$KAPPEND_REL" "" "$SWITCH_VAR:pn-linux-imx = \"1\""
pinegative override-set "names $SWITCH_VAR other than in its default, the task guard or the KERNEL_DEVICETREE guard"
pimut set-local-conf conf/local.conf.template "" "$SWITCH_VAR = \"1\""
pinegative set-local-conf "conf/local.conf.template names $SWITCH_VAR: only the kernel append sets it"
pimut set-distro conf/distro/trusted-imx95.conf "" "$SWITCH_VAR ?= \"1\""
pinegative set-distro "conf/distro/trusted-imx95.conf names $SWITCH_VAR: only the kernel append sets it"
pimut set-image recipes-core/images/trusted-imx95-image.bb "" "$SWITCH_VAR = \"1\""
pinegative set-image "recipes-core/images/trusted-imx95-image.bb names $SWITCH_VAR: only the kernel append sets it"
pimut set-yaml recipes-security/xkmsd/files/xkmsd.yaml "" "# $SWITCH_VAR = \"1\""
pinegative set-yaml "recipes-security/xkmsd/files/xkmsd.yaml names $SWITCH_VAR: only the kernel append sets it"

# (b) The overlay source: one plain SRC_URI line, else only the task body.
pimut no-src "$KAPPEND_REL" "file://$DTSO_NAME" "file://other.dtso"
pinegative no-src "does not put $DTSO_NAME in SRC_URI with one plain line"
pimut dup-src "$KAPPEND_REL" "" "$SRC_LINE"
pinegative dup-src "does not put $DTSO_NAME in SRC_URI with one plain line"
pimut guarded-src "$KAPPEND_REL" "$SRC_LINE" "SRC_URI += \"\${@${GUARD}'file://$DTSO_NAME', '', d)}\""
pinegative guarded-src "names $DTSO_NAME outside the plain SRC_URI line and the task"
pimut ship-src "$KAPPEND_REL" "" "FILES:\${KERNEL_PACKAGE_NAME}-devicetree += \"/boot/$DTSO_NAME\""
pinegative ship-src "names $DTSO_NAME outside the plain SRC_URI line and the task"
pimut other-recipe recipes-core/images/trusted-imx95-image.bb "" "IMAGE_BOOT_FILES += \"$DTB_NAME\""
pinegative other-recipe "named by recipes-core/images/trusted-imx95-image.bb: only the kernel append builds the overlay"
pimut other-wks files/wic/trusted-imx95.wks.in "" "# ${DTSO_NAME%.dtso}.dtbo"
pinegative other-wks "named by files/wic/trusted-imx95.wks.in: only the kernel append builds the overlay"

# (c) The case-switch dtb reaches KERNEL_DEVICETREE only under the switch.
pimut unguarded-dt "$KAPPEND_REL" "\${@${GUARD}' freescale/$DTB_NAME', '', d)}" " freescale/$DTB_NAME"
pinegative unguarded-dt "names $DTB_NAME outside the $SWITCH_VAR guard"
pimut no-dt "$KAPPEND_REL" "$KDT_LINE" ""
pinegative no-dt "does not add freescale/$DTB_NAME to KERNEL_DEVICETREE, once and only when $SWITCH_VAR is 1"

# (d) The task is added only when the switch is "1", and adds the overlay rule.
pimut unguarded-task "$KAPPEND_REL" "" "addtask case_switch_dts after do_patch before do_configure"
pinegative unguarded-task "adds $TASK outside the $SWITCH_VAR guard"
pimut no-task-guard "$KAPPEND_REL" "$TASK_GUARD" "if True:"
pinegative no-task-guard "adds $TASK outside the $SWITCH_VAR guard"
pimut prefunc-task "$KAPPEND_REL" "" "do_configure[prefuncs] += \"$TASK\""
pinegative prefunc-task "adds $TASK outside the $SWITCH_VAR guard"
pimut no-rule "$KAPPEND_REL" "$COMPOSITE" "${COMPOSITE% *}"
pinegative no-rule "$TASK does not add the kernel's overlay rule"
pimut bsp-base "$KAPPEND_REL" "$COMPOSITE" "${COMPOSITE/"$BASE_DTB"/imx95-19x19-frdm-pro.dtb}"
pinegative bsp-base "$TASK does not add the kernel's overlay rule: $COMPOSITE"
pimut second-rule "$KAPPEND_REL" "'$COMPOSITE' \\" "'$COMPOSITE' \\
			'${COMPOSITE/"$BASE_DTB"/imx95-19x19-frdm-pro.dtb}' \\"
pinegative second-rule "$TASK holds 2 overlay rules for $DTB_NAME, want exactly 1"
pimut no-dtb-line "$KAPPEND_REL" "$DTB_LINE" ""
pinegative no-dtb-line "$TASK does not add the line that builds the dtb, once: $DTB_LINE"

finish
