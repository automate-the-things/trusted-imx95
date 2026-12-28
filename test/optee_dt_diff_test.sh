#!/usr/bin/env bash
# Offline checks of scripts/optee-dt-diff.py on synthetic conf.mk files: every
# setting that differs is listed, equal files give an empty list with exit 0,
# and a missing, empty or malformed input fails instead of passing.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

diff_py=$ROOT/scripts/optee-dt-diff.py
c=$TMP_ROOT/conf
mkdir -p "$c"

# mk NAME LINE...: the conf.mk fixture $c/NAME.
mk() {
	local f=$c/$1
	shift
	printf '%s\n' "$@" >"${f:?}"
}
# out_is LINE...: the whole output of the last run is these lines.
out_is() {
	local want
	want=$(printf '%s\n' "$@")
	[ "$OUT" = "$want" ] || { printf 'got:\n%s\n' "$OUT"; return 1; }
}

mk before "# auto-generated TEE configuration file" "" "CFG_DT=y" "CFG_SAME=y" "CFG_GONE=0x20000" \
	"CFG_SUM=(0x1000 + 0x2000)" "CFG_ZERO=n"
mk after "# auto-generated TEE configuration file" "" "CFG_SAME=y" "CFG_DT=n" "CFG_NEW=0x1000" \
	"CFG_SUM=(0x1000 + 0x3000)"

run python3 -I "$diff_py" "$c/before" "$c/after"
check "two configurations that differ are compared" 0
expect "each changed, lost and added setting is listed, by name, and no equal one" out_is \
	"CHANGED CFG_DT: y -> n" "LOST CFG_GONE=0x20000" "ADDED CFG_NEW=0x1000" \
	"CHANGED CFG_SUM: (0x1000 + 0x2000) -> (0x1000 + 0x3000)" "LOST CFG_ZERO=n" \
	"SUMMARY optee-dt-diff: 2 changed, 2 lost, 1 added"

run python3 -I "$diff_py" "$c/before" "$c/before"
check "equal configurations are compared" 0
expect "equal configurations give only the summary" out_is "SUMMARY optee-dt-diff: 0 changed, 0 lost, 0 added"

mk twice "CFG_DT=y" "CFG_SAME=y" "CFG_DT=n"
mk once "CFG_DT=n" "CFG_SAME=y"
run python3 -I "$diff_py" "$c/twice" "$c/once"
check "the last line of a repeated setting counts" 0 "0 changed, 0 lost, 0 added"

# An input that cannot be compared fails, on either side, and lists nothing.
: >"$c/empty"
mk comments "# auto-generated TEE configuration file" "" "# CFG_DT is not set"
mk malformed "CFG_DT=y" "CFG_SAME"
printf 'CFG_DT=\377\n' >"$c/binary"
mkdir -p "$c/dir"
no_list() { case $OUT in *SUMMARY* | *CHANGED* | *LOST* | *ADDED*) return 1 ;; esac; }
bad() {
	run python3 -I "$diff_py" "$c/$1" "$c/after"
	check "$2 as the first input fails" 2 "$c/$1" "$3"
	expect "$2 as the first input lists nothing" no_list
	run python3 -I "$diff_py" "$c/before" "$c/$1"
	check "$2 as the second input fails" 2 "$c/$1" "$3"
	expect "$2 as the second input lists nothing" no_list
}
bad missing "a missing file" "cannot read it"
bad dir "a directory" "cannot read it"
bad binary "a file that is not text" "cannot read it"
bad empty "an empty file" "no setting in it"
bad comments "a file of comments alone" "no setting in it"
bad malformed "a file with a line that is not a setting" "not NAME=value: CFG_SAME"

run python3 -I "$diff_py" "$c/before"
check "one argument is a usage error" 2 "usage:"
run python3 -I "$diff_py" "$c/before" "$c/after" "$c/once"
check "three arguments are a usage error" 2 "usage:"
run "$diff_py" --help
check "the script runs by its own path and prints its help" 0 "usage: optee-dt-diff.py BEFORE AFTER"

finish
