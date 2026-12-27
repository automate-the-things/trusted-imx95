# shellcheck shell=bash
# test/hsd_a55_cc_lib.sh: source it after test/lib.sh, because it uses TMP_ROOT. Call hsd_a55_cc_setup <label>
# plainly, because it sets cflags and mode for the caller and exits 1 without a compiler.
hsd_a55_cc_setup() {
	local label=$1
	if ! command -v cc >/dev/null 2>&1; then
		echo "FAIL $label: no C compiler (cc) on PATH; the host tests cannot run"
		exit 1
	fi

	cflags=(-std=c99 -Wall -Wextra -Werror -O1 -g)
	mode=plain
	printf 'int main(void){return 0;}\n' >"$TMP_ROOT/probe.c"
	if cc "${cflags[@]}" -fsanitize=address,undefined "$TMP_ROOT/probe.c" -o "$TMP_ROOT/probe" >/dev/null 2>&1 &&
		"$TMP_ROOT/probe" >/dev/null 2>&1; then
		cflags+=("-fsanitize=address,undefined" -fno-sanitize-recover=undefined)
		mode=sanitized
	fi
	echo "$label: compiler flags: ${cflags[*]} ($mode)"
}
