#!/usr/bin/env bash
# make ahab-sign-test: (a) the container verifies; (b) a flipped signature or payload byte is rejected; (c) the clone is unchanged and holds no key; (d) a wrong SPSDK version fails; (f) every export runs with --no-fuse-scripts, and a fuse script found after it fails the run; (g) the nxpele-ro.sh option table agrees with the pinned nxpele --help; (h) AHAB_TEST_CURVE secp256r1 and secp384r1 both sign and verify with the key set's hash_type, any other curve is refused.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=test/ahab_test_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/ahab_test_lib.sh"

SIGN="$ROOT/scripts/ahab/sign-test.sh"
out="$TMP_ROOT/out"
mkdir -p "$out"

# u16 <file> <offset>: the little-endian 16-bit word at <offset>.
u16() {
	local lo hi
	lo=$(od -An -tu1 -j"$2" -N1 "$1" | tr -d ' ')
	hi=$(od -An -tu1 -j"$(($2 + 1))" -N1 "$1" | tr -d ' ')
	echo $((lo + 256 * hi))
}

stamp="$TMP_ROOT/stamp"
touch "$stamp"

# (a) the target builds, signs and verifies; the container it hands back
# verifies again through the same step.
run env AHAB_OUT_DIR="$out" make -C "$ROOT" --no-print-directory ahab-sign-test
check "(a) make ahab-sign-test builds, signs and verifies a mimx9596 b0 container" 0 \
	"nxpimage, version 3.15.0" "verify: OK" "SRK table hash (test PKI only):" "ahab-sign-test: OK"
bin="$out/container.bin"
if [ -s "$bin" ]; then
	run "$SIGN" verify "$bin"
	check "(a) the handed-back container passes nxpimage ahab verify" 0 "verify: OK"

	# (b) The container header's word at 12 is the signature block's offset;
	# the block's word at 8 is the signature's offset in it; the signature
	# data starts 8 bytes into its record. The payload is the image's last
	# bytes: its hash is in the signed image array.
	sb=$(u16 "$bin" 12)
	so=$(u16 "$bin" $((sb + 8)))
	flip "$bin" "$TMP_ROOT/sig.bin" $((sb + so + 8))
	run "$SIGN" verify "$TMP_ROOT/sig.bin"
	check "(b) a container with one signature byte flipped is rejected" nonzero "verify: FAILED"
	flip "$bin" "$TMP_ROOT/payload.bin" $(($(stat -c %s "$bin") - 1))
	run "$SIGN" verify "$TMP_ROOT/payload.bin"
	check "(b) a container with one payload byte flipped is rejected" nonzero "verify: FAILED"
else
	fail "(a) the run handed back no container in AHAB_OUT_DIR"
fi

# (e) make ahab-m7-test: the parsed core, load and entry address match m7-container.yaml; a flipped payload byte is rejected. yaml_val <key> reads the image entry.
yaml_val() {
	local l
	while IFS= read -r l; do
		case "$l" in
		*"$1:"*) l=${l#*"$1:"}; l=${l//[\' ]/}; echo "${l,,}"; return ;;
		esac
	done <"$ROOT/scripts/ahab/m7-container.yaml"
}
# field_eq <key> <parsed> <yaml>: exact equality; addresses compare numerically
# (SPSDK prints 0x0 for 0x00000000), core_id as an exact string.
field_eq() {
	case "$1" in
	core_id) [ "$2" = "$3" ] ;;
	*) [[ "$2" =~ ^0x[0-9a-f]+$ && "$3" =~ ^0x[0-9a-f]+$ ]] && [ $(($2)) -eq $(($3)) ] ;;
	esac
}
m7out="$TMP_ROOT/m7out"
mkdir -p "$m7out"
run env AHAB_OUT_DIR="$m7out" make -C "$ROOT" --no-print-directory ahab-m7-test
check "(e) make ahab-m7-test builds, signs and verifies a Cortex-M7 container" 0 \
	"verify: OK" "M7 image entry (nxpimage ahab parse):" "ahab-m7-test: OK"
m7bin="$m7out/m7-container.bin"
if [ -s "$m7bin" ]; then
	for k in core_id load_address entry_point; do
		want=$(yaml_val "$k")
		got=""
		found=0
		while IFS= read -r l; do
			l=${l#"${l%%[![:space:]]*}"}
			case "$l" in
			"$k:"*) got=${l#"$k:"}; got=${got//[\' ]/}; got=${got,,}; found=1; break ;;
			esac
		done <<<"$OUT"
		if [ "$found" = 0 ]; then
			fail "(e) the parsed $k is missing from the nxpimage ahab parse output" "m7-container.yaml: $want"
		elif field_eq "$k" "$got" "$want"; then
			pass "(e) the parsed $k is exactly $got, as in m7-container.yaml"
		else
			fail "(e) the parsed $k differs from m7-container.yaml" "parsed: '$got' yaml: '$want'"
		fi
	done
	# Self-test of the comparison: a trailing extra digit must not match.
	if field_eq entry_point 0x303c00000 0x303c0000; then
		fail "(e) self-test: entry_point 0x303c00000 matched 0x303c0000"
	else
		pass "(e) self-test: entry_point 0x303c00000 does not match 0x303c0000"
	fi
	if field_eq core_id cortex-m70 cortex-m7; then
		fail "(e) self-test: core_id cortex-m70 matched cortex-m7"
	else
		pass "(e) self-test: core_id cortex-m70 does not match cortex-m7"
	fi
	run "$SIGN" verify "$m7bin"
	check "(e) the handed-back M7 container passes nxpimage ahab verify" 0 "verify: OK"
	flip "$m7bin" "$TMP_ROOT/m7-payload.bin" $(($(stat -c %s "$m7bin") - 1))
	run "$SIGN" verify "$TMP_ROOT/m7-payload.bin"
	check "(e) an M7 container with one payload byte flipped is rejected" nonzero "verify: FAILED"
else
	fail "(e) the M7 run handed back no container in AHAB_OUT_DIR"
fi

# (e2) M7_PAYLOAD reaches the script as one argument, with no shell
# interpretation: spaces, a semicolon, $(...) and a wildcard in the file name.
qdir="$TMP_ROOT/quote dir"
mkdir -p "$qdir" "$TMP_ROOT/m7qout"
qpayload="$qdir/a b;\$(touch PWNED)*.bin"
{ printf 'M7-QUOTE-MARKER-%s' "$$"; head -c 4000 /dev/urandom; } >"$qpayload"
qmarker="M7-QUOTE-MARKER-$$"
run env AHAB_OUT_DIR="$TMP_ROOT/m7qout" M7_PAYLOAD="$qpayload" make -C "$ROOT" --no-print-directory ahab-m7-test
check "(e2) make ahab-m7-test accepts a payload path with spaces and shell characters" 0 \
	"verify: OK" "ahab-m7-test: OK"
if [ -s "$TMP_ROOT/m7qout/m7-container.bin" ] && grep -q -a -F "$qmarker" "$TMP_ROOT/m7qout/m7-container.bin"; then
	pass "(e2) the container is built from that exact file"
else
	fail "(e2) the container does not carry the supplied payload"
fi
if [ -e "$qdir/PWNED" ] || [ -e "$ROOT/PWNED" ] || [ -e "$TMP_ROOT/PWNED" ] || [ -e PWNED ]; then
	fail "(e2) an injected command ran from M7_PAYLOAD"
else
	pass "(e2) no command injected through M7_PAYLOAD ran"
fi

# (h) AHAB_TEST_CURVE: a test PKI on secp256r1 and one on secp384r1 both sign
# and verify, and the M7 image entry's hash_type is the key set's (sha256,
# sha384); a curve outside the two is refused by name before SPSDK runs.
for curve in secp256r1 secp384r1; do
	case "$curve" in secp256r1) h=sha256 ;; *) h=sha384 ;; esac
	cout="$TMP_ROOT/curve-$curve"
	mkdir -p "$cout"
	run env AHAB_TEST_CURVE="$curve" AHAB_OUT_DIR="$cout" "$SIGN" m7
	check "(h) $curve: sign-test.sh m7 signs and verifies with image hash_type $h" 0 \
		"verify: OK" "hash_type: $h" "ahab-m7-test: OK"
	if [ -s "$cout/m7-container.bin" ]; then
		run "$SIGN" verify "$cout/m7-container.bin"
		check "(h) $curve: the handed-back M7 container passes nxpimage ahab verify" 0 "verify: OK"
	else
		fail "(h) $curve: the run handed back no container in AHAB_OUT_DIR"
	fi
done
run env AHAB_TEST_CURVE=secp256r1 "$SIGN"
check "(h) secp256r1: sign-test.sh signs and verifies container.yaml" 0 "verify: OK" "ahab-sign-test: OK"
for s in sign-test.sh boot-image.sh; do
	run env AHAB_TEST_CURVE=secp521r1 "$ROOT/scripts/ahab/$s" --out "$TMP_ROOT/curve-refused"
	check "(h) $s: AHAB_TEST_CURVE=secp521r1 is refused by name" nonzero "AHAB_TEST_CURVE=secp521r1"
	if [[ "$OUT" == *"nxpimage, version"* ]] || [ -e "$TMP_ROOT/curve-refused" ]; then
		fail "(h) $s: the refused curve reached SPSDK" "$OUT"
	fi
done

# (f) No export leaves a fuse script. An SPSDK shim runs the real nxpimage,
# records the arguments of each "ahab export", and after a real export puts a
# stand-in .bcf file (plain text, no fuse command) in the export's work
# directory: the run must pass --no-fuse-scripts and still fail on the file it
# finds, since an option alone may change at a later SPSDK pin.
venv=$("$ROOT/scripts/ahab/spsdk-venv.sh")
shim=$TMP_ROOT/fuse-shim
fuse_shim "$venv" "$shim" "$TMP_ROOT/export-args"
for args in "sign-test.sh" "sign-test.sh m7" "boot-image.sh --out $TMP_ROOT/fuse-bi"; do
	rm -f "$TMP_ROOT/export-args"
	lbl=${args%% --out*}
	# shellcheck disable=SC2086 # args is a script name and its arguments
	run env SPSDK_VENV="$shim" AHAB_OUT_DIR="$TMP_ROOT/fuse-out" "$ROOT/scripts/ahab/"$args
	check "(f) $lbl: a fuse script left after the export fails the run" nonzero \
		"left a fuse script" "ahab_oem0_srk0_hash_nxpele.bcf"
	if [ -s "$TMP_ROOT/export-args" ] && [[ "$(<"$TMP_ROOT/export-args")" == *" --no-fuse-scripts"* ]]; then
		pass "(f) $lbl: nxpimage ahab export is called with --no-fuse-scripts"
	else
		fail "(f) $lbl: nxpimage ahab export is called with --no-fuse-scripts" \
			"$(cat "$TMP_ROOT/export-args" 2>/dev/null || echo 'export not reached')"
	fi
done
if [ -e "$TMP_ROOT/fuse-out" ] || [ -e "$TMP_ROOT/fuse-bi" ]; then
	fail "(f) a run that found a fuse script handed back a container or image"
else
	pass "(f) a run that found a fuse script hands back nothing"
fi

# (i) A parse output with more after the first line of a field than a pipe
# holds: the M7 fields are still the first lines. The shim's nxpimage runs the
# real one and adds comment lines that name every field to the parsed file.
long=$TMP_ROOT/long-shim
fuse_shim "$venv" "$long" "$TMP_ROOT/long-args"
{
	printf '#!/usr/bin/env bash\nset -euo pipefail\nreal=%q\nsize=%q\n' "$venv/bin/nxpimage" "$TMP_ROOT/long-size"
	cat <<'EOF'
"$real" "$@"
[ "${1:-} ${2:-}" = "ahab parse" ] || exit 0
while [ "$1" != -o ]; do shift; done
for f in "$2"/*.yaml; do
	for ((i = 0; i < 4000; i++)); do
		echo "# core_id: load_address: entry_point: image_type: hash_type: later line"
	done >"$size"
	cat "$size" >>"$f"
done
EOF
} >"$long/bin/nxpimage"
run env SPSDK_VENV="$long" "$SIGN" m7
check "(i) sign-test.sh m7 reads the first line of each field of a long parse output" 0 \
	"core_id: $(yaml_val core_id)" "hash_type: sha384" "ahab-m7-test: OK"
if [ -s "$TMP_ROOT/long-size" ] && [ "$(stat -c %s "$TMP_ROOT/long-size")" -ge 200000 ] && [[ "$OUT" != *"later line"* ]]; then
	pass "(i) at least 200 kB followed the first lines, and none of it was printed"
else
	fail "(i) at least 200 kB followed the first lines, and none of it was printed" "$OUT"
fi

# (c) nothing in the clone is new or changed, and no file git would track
# (tracked, or untracked and not ignored) holds a private key in text form.
# Ignored tool directories such as .tools/ hold binaries whose strings
# include the PEM markers.
changed=$(find "$ROOT" -path "$ROOT/.git" -prune -o -newer "$stamp" -print)
if [ -z "$changed" ]; then pass "(c) the run wrote nothing inside the clone"; else
	fail "(c) the run wrote inside the clone" "$changed"; fi
keys=$(git -C "$ROOT" ls-files -z --cached --others --exclude-standard | xargs -0 -r -I{} grep -l -I -E 'BEGIN (EC |ENCRYPTED )?PRIVATE KEY' "$ROOT/{}" 2>/dev/null || true)
if [ -z "$keys" ]; then pass "(c) no private key under the clone"; else
	fail "(c) private key material under the clone" "$keys"; fi

# (d) a venv whose SPSDK is not 3.15.0 fails the run, naming the pin.
fake="$TMP_ROOT/fake-venv"
mkdir -p "$fake/bin"
printf '#!/bin/sh\necho "nxpimage, version 3.12.1"\n' >"$fake/bin/nxpimage"
chmod +x "$fake/bin/nxpimage"
: >"$fake/.spsdk-venv-complete"
run env SPSDK_VENV="$fake" "$SIGN"
check "(d) a run with SPSDK 3.12.1 in the venv fails naming the pin" nonzero "3.15.0" "3.12.1"

# (g) The option table of scripts/ahab/nxpele-ro.sh agrees with the pinned
# nxpele: a value option the wrapper skips with its value must take a value in
# nxpele, a flag must take none, and every --x=* form must be a value option.
# Only `nxpele --help` runs; no device is reached. nxpele options the wrapper
# does not list are refused by it (fail-closed) and only reported.

# help_opts: reads click `--help` text on stdin; prints "<name> value|flag"
# for each option name of the Options section (option lines are indented by
# exactly two spaces; the metavar follows the last name, up to a two-space gap).
help_opts() {
	local l spec w kind in=0
	local -a words names
	while IFS= read -r l; do
		case "$l" in
		Options:) in=1; continue ;;
		Commands:*) in=0 ;;
		esac
		[ "$in" = 1 ] || continue
		case "$l" in
		"  -"*) ;;
		*) continue ;;
		esac
		spec=${l:2}
		spec=${spec%%"  "*}
		read -ra words <<<"$spec"
		names=()
		kind=flag
		for w in "${words[@]}"; do
			if [ "${#names[@]}" -gt 0 ] && [[ "${names[-1]}" != *, ]]; then
				kind=value
				break
			fi
			names+=("$w")
		done
		for w in "${names[@]}"; do echo "${w%,} $kind"; done
	done
}

# wrapper_opts <file>: prints "<name> value|flag|eq" from the option case of
# nxpele-ro.sh: an arm whose body steps i by 2 lists value options; an arm
# stepping by 1 lists flags, or --x=* forms ("eq", printed as --x).
wrapper_opts() {
	local l buf="" pats="" body="" p
	local -a arr
	while IFS= read -r l; do
		l=${l#"${l%%[![:space:]]*}"}
		if [[ "$l" == *\\ ]]; then
			buf+="${l%\\}"
			continue
		fi
		l=$buf$l
		buf=""
		if [ -z "$pats" ]; then
			[[ "$l" == -*")" ]] && pats=${l%)}
			continue
		fi
		body+="$l;"
		[ "$l" = ";;" ] || continue
		IFS='|' read -ra arr <<<"$pats"
		for p in "${arr[@]}"; do
			p=${p// /}
			case "$body" in
			*"i=\$((i + 2))"*) echo "$p value" ;;
			*"i=\$((i + 1))"*) if [[ "$p" == *=\* ]]; then echo "${p%=\*} eq"; else echo "$p flag"; fi ;;
			esac
		done
		pats=""
		body=""
	done <"$1"
}

# compare_opts <wrapper-table> <help-table>: prints one line per disagreement
# and per nxpele option the wrapper does not list ("note:"); fails on any
# disagreement.
compare_opts() {
	local name kind bad=0
	local -A help=() listed=()
	while read -r name kind; do help[$name]=$kind; done <"$2"
	while read -r name kind; do
		listed[$name]=1
		case "$kind:${help[$name]:-}" in
		value:value | flag:flag | eq:value) ;;
		*:) echo "wrapper lists $name ($kind); nxpele has no such option"; bad=1 ;;
		*:flag) echo "wrapper lists $name ($kind); nxpele takes no value for it"; bad=1 ;;
		*:value) echo "wrapper lists $name as a flag; nxpele takes a value for it"; bad=1 ;;
		esac
	done <"$1"
	for name in "${!help[@]}"; do
		[ -n "${listed[$name]:-}" ] || echo "note: nxpele option $name (${help[$name]}) is not listed: the wrapper refuses it"
	done
	return "$bad"
}

wtab=$TMP_ROOT/nxpele-ro.table
wrapper_opts "$ROOT/scripts/ahab/nxpele-ro.sh" >"$wtab"
for k in value flag eq; do
	if [ -n "$(while read -r _ kind; do [ "$kind" != "$k" ] || echo y; done <"$wtab")" ]; then
		pass "(g) the wrapper's option case yields $k options"
	else
		fail "(g) the wrapper's option case yields $k options" "$(tr '\n' ' ' <"$wtab")"
	fi
done

# Self-test of the comparison: a canned help in which -d/--device is a flag,
# and one without --fb-size, must both fail it.
canned=$TMP_ROOT/canned-help
cat >"$canned" <<'EOF'
Usage: nxpele [OPTIONS] COMMAND [ARGS]...

Options:
  -t, --timeout <ms>              Sets timeout.
  -p, --port COM[,speed]          Serial port configuration.
  -u, --usb VID:PID|USB_PATH|DEV_NAME
                                  USB device identifier.
  -l, --lpcusbsio [usb,VID:PID|USB_PATH|SER_NUM,]spi|i2c
                                  USB-SIO bridge interface.
                                  - index ... a description line
  -b, --buspal spi[,speed,polarity,phase,lsb|msb] | i2c[,address,speed]
                                  Buspal settings
  --uboot-prompt TEXT             U-Boot prompt.
  -d, --device                    Select connection method.
  --buffer-addr INTEGER           Buffer address.
  --buffer-size INTEGER           Buffer size.
  --fb-addr INTEGER               Fastboot buffer address.
  --fb-size INTEGER               Fastboot buffer size.
  -v, --verbose                   Print more detailed information
  -vv, --debug                    Display more debugging information.
  -vvv, --trace                   Display raw communication data.
  --help                          Show this message and exit.
  -f, --family [mimx9596|..., and more. Use 'get-families' command to show all.]
                                  [required] Select the chip family.

Commands:
  get-info                        Get information.
EOF
help_opts <"$canned" >"$TMP_ROOT/canned.table"
run compare_opts "$wtab" "$TMP_ROOT/canned.table"
check "(g) self-test: a help in which -d/--device is a flag fails the comparison" nonzero \
	"wrapper lists -d (value); nxpele takes no value for it" "wrapper lists --device (value); nxpele takes no value for it" \
	"wrapper lists --device (eq); nxpele takes no value for it"
while IFS= read -r l; do
	case "$l" in
	*--fb-size*) ;;
	*) printf '%s\n' "$l" ;;
	esac
done <"$canned" | help_opts | while read -r n k; do
	if [ "$n" = -d ] || [ "$n" = --device ]; then echo "$n value"; else echo "$n $k"; fi
done >"$TMP_ROOT/canned2.table"
run compare_opts "$wtab" "$TMP_ROOT/canned2.table"
check "(g) self-test: a help without --fb-size fails the comparison" nonzero \
	"wrapper lists --fb-size (value); nxpele has no such option"

# The pinned nxpele, run from the scratch directory with --help only.
nxpele_help() { (cd "$TMP_ROOT" && "$venv/bin/nxpele" --help); }
run nxpele_help
check "(g) the pinned nxpele prints its help" 0 "Options:" "--family"
help_opts <<<"$OUT" >"$TMP_ROOT/nxpele.table"
run compare_opts "$wtab" "$TMP_ROOT/nxpele.table"
check "(g) the nxpele-ro.sh option table agrees with the pinned nxpele --help" 0
[ -z "$OUT" ] || echo "$OUT"

finish
