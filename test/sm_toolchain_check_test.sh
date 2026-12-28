#!/usr/bin/env bash
# test/sm_toolchain_check_test.sh: scripts/sm-toolchain-check.sh takes the first
# line of a command that writes more than a pipe holds. Offline: make, find, the
# compiler and the placement check are stubs in a scratch root.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

r="$TMP_ROOT/root"
bin="$TMP_ROOT/bin"
out="$TMP_ROOT/out"
mkdir -p "$r/scripts" "$bin" "$out/tree-1/build"
cp "$ROOT/scripts/sm-toolchain-check.sh" "$r/scripts/"
printf '#!/bin/sh\nexit 0\n' >"$bin/make"
cp "$bin/make" "$r/scripts/sm-perf-placement-check.sh"

# long <first line>: a stub that prints the line, then about 1 MB more.
long() {
	printf '%s\n' '#!/bin/sh' "echo '$1'" \
		"exec awk 'BEGIN { for (i = 0; i < 20000; i++) print \"a later line that is not the first one, number \" i }'"
}
long "gcc stub 1.0" >"$out/arm-none-eabi-gcc"
long "$out/arm-none-eabi-gcc" >"$TMP_ROOT/find-gcc"
long "$out/tree-1/build/sm.elf" >"$TMP_ROOT/find-elf"
cat >"$bin/find" <<EOF
#!/bin/sh
case "\$*" in
*arm-none-eabi-gcc*) exec "$TMP_ROOT/find-gcc" ;;
*) exec "$TMP_ROOT/find-elf" ;;
esac
EOF
chmod +x "$bin/make" "$bin/find" "$out/arm-none-eabi-gcc" "$TMP_ROOT/find-gcc" "$TMP_ROOT/find-elf" \
	"$r/scripts/sm-perf-placement-check.sh"
echo image >"$out/m33_image.bin"
echo manifest >"$out/sm-manifest.txt"
# The ELF magic, zeros up to offset 18, then e_machine 0x28.
printf '\177ELF\0\0\0\0\0\0\0\0\0\0\0\0\0\0\050\0' >"$out/tree-1/build/sm.elf"

run env PATH="$bin:$PATH" SM_OUT="$out" "$r/scripts/sm-toolchain-check.sh"
check "sm-toolchain-check.sh: long output of find and of the compiler passes" 0 \
	"gcc stub 1.0" "sm-toolchain-check: OK ($out/m33_image.bin, $out/tree-1/build/sm.elf)"
expect "sm-toolchain-check.sh: only the first line of the compiler's version is printed" \
	[ "${OUT#*a later line}" = "$OUT" ]

printf '#!/bin/sh\necho "gcc stub 1.0"\nexit 3\n' >"$out/arm-none-eabi-gcc"
run env PATH="$bin:$PATH" SM_OUT="$out" "$r/scripts/sm-toolchain-check.sh"
check "sm-toolchain-check.sh: a compiler that fails still fails the check" 3

finish
