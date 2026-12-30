#!/usr/bin/env bash
# test/boot_image_test.sh: the boot image inputs (scripts/boot-image-inputs.sh)
# and, from the assembly slice on, the signed image. Offline; no board.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCRIPT=$ROOT/scripts/boot-image-inputs.sh
LOCK=$ROOT/boot-container/inputs.lock
# the test must not pick up a real make system-manager / secure-world output
export SM_OUT=$TMP_ROOT/no-sm SW_OUT=$TMP_ROOT/no-sw

# --- the committed lock ---
run "$SCRIPT" --check
check "check: the committed pins are valid" 0 "pins OK"

# --- a fixture tree: the script, the lock and the two BSP lock files ---
fx=$TMP_ROOT/fx
mkdir -p "$fx/scripts" "$fx/boot-container" "$fx/secure-world" "$fx/system-manager"
cp "$SCRIPT" "$fx/scripts/"
cp "$LOCK" "$fx/boot-container/"
cp "$ROOT/secure-world/bsp.lock" "$fx/secure-world/"
cp "$ROOT/system-manager/sm.lock" "$fx/system-manager/"
chmod -R u+w "$fx" # a read-only checkout gives read-only copies
FX=$fx/scripts/boot-image-inputs.sh
FXLOCK=$fx/boot-container/inputs.lock

# count_in <file> <substring>: the number of lines holding <substring>.
count_in() {
	local n=0 l
	while IFS= read -r l; do [[ "$l" != *"$2"* ]] || n=$((n + 1)); done <"$1"
	echo "$n"
}

# variant <out> <key> <new line>: write the lock with one line changed.
variant() { # variant <out> <key> <new line, or empty to drop the key>
	local out=$1 key=$2 new=$3 line
	: >"$out"
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in
		"$key="*) [ -z "$new" ] || echo "$new" >>"$out" ;;
		*) echo "$line" >>"$out" ;;
		esac
	done <"$LOCK"
}

v=$TMP_ROOT/v.lock
variant "$v" uboot_commit "uboot_commit=abc"
run "$SCRIPT" --check --lock "$v"
check "check: a short commit is refused" nonzero "not 40 hex"

variant "$v" uboot_archive_sha256 "uboot_archive_sha256=UNREAD"
run "$SCRIPT" --check --lock "$v"
check "check: UNREAD is refused" nonzero "UNREAD"

variant "$v" ele_installer_sha256 "ele_installer_sha256=${LOCK}"
run "$SCRIPT" --check --lock "$v"
check "check: a non-hex digest is refused" nonzero "not 64 hex"

variant "$v" ele_installer_sha256 ""
run "$SCRIPT" --check --lock "$v"
check "check: a missing name is refused" nonzero "ele_installer_sha256 missing"

variant "$v" uboot_branch "uboot_branch=x
uboot_branch=y"
run "$SCRIPT" --check --lock "$v"
check "check: a repeated name is refused" nonzero "twice"

variant "$v" ele_installer_url "ele_installer_url=http://example.invalid/x.bin"
run "$SCRIPT" --check --lock "$v"
check "check: a non-https URL is refused" nonzero "not an https URL"

variant "$v" uboot_branch "bogus_name=1"
run "$SCRIPT" --check --lock "$v"
check "check: an unknown name is refused" nonzero "unknown name"

run "$SCRIPT" --check --lock "$TMP_ROOT/none.lock"
check "check: a missing lock is refused" nonzero "no lock file"

variant "$FXLOCK" meta_imx_commit "meta_imx_commit=0000000000000000000000000000000000000000"
run "$FX" --check
check "check: meta-imx pin differing from secure-world/bsp.lock is refused" nonzero "differs from META_IMX_COMMIT"
cp "$LOCK" "$FXLOCK"

# --- collect ---
out=$TMP_ROOT/in
run "$SCRIPT" --collect "$out" --system-manager "$TMP_ROOT/none.bin"
check "collect: a named file that is missing is refused" nonzero "no such file"

: >"$TMP_ROOT/empty.bin"
run "$SCRIPT" --collect "$out" --m7 "$TMP_ROOT/empty.bin"
check "collect: an empty file is refused" nonzero "empty file"

printf 'real m7 bytes' >"$TMP_ROOT/m7.bin"
# --m7 takes only an image whose SHA-256 is an m7_sha256 line of the lock.
run "$SCRIPT" --collect "$TMP_ROOT/m7-unpinned" --m7 "$TMP_ROOT/m7.bin"
check "collect: an M7 image on no m7_sha256 line is refused" nonzero "is not an m7_sha256 line"
m7lock=$TMP_ROOT/m7.lock
nom7lock=$TMP_ROOT/nom7.lock
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in m7_*=*) ;; *) echo "$line" ;; esac
done <"$LOCK" >"$nom7lock"
# The pin of a Cortex-M7 image is its source and its digest: m7_repo, m7_commit
# and an m7_sha256 line stand together or not at all.
m7_repo_line=m7_repo=https://example.invalid/trusted-firmware
m7_commit_line=m7_commit=1111111111111111111111111111111111111111
m7_digest_line=m7_sha256=$(sha256sum "$TMP_ROOT/m7.bin" | cut -d' ' -f1)
m7_case() { # m7_case <label> <0 or nonzero> <message> <lock line...>
	local label=$1 rc=$2 msg=$3
	shift 3
	cp "$nom7lock" "$TMP_ROOT/m7case.lock"
	[ $# -eq 0 ] || printf '%s\n' "$@" >>"$TMP_ROOT/m7case.lock"
	run "$SCRIPT" --check --lock "$TMP_ROOT/m7case.lock"
	check "check: $label" "$rc" "$msg"
}
m7_case "a lock with no Cortex-M7 pin passes" 0 "pins OK"
m7_case "a Cortex-M7 digest with its source passes" 0 "pins OK" "$m7_repo_line" "$m7_commit_line" "$m7_digest_line"
m7_case "a Cortex-M7 digest without m7_commit is refused" nonzero "m7_commit missing" "$m7_repo_line" "$m7_digest_line"
m7_case "a Cortex-M7 digest without m7_repo is refused" nonzero "m7_repo missing" "$m7_commit_line" "$m7_digest_line"
m7_case "a Cortex-M7 source without a digest is refused" nonzero "m7_sha256 missing" "$m7_repo_line" "$m7_commit_line"
m7_case "an m7_repo line alone is refused" nonzero "m7_commit missing" "$m7_repo_line"
m7_case "an empty m7_commit is refused" nonzero "m7_commit missing or empty" "$m7_repo_line" m7_commit= "$m7_digest_line"
m7_case "a short m7_commit is refused" nonzero "m7_commit is not 40 hex" "$m7_repo_line" m7_commit=1111111 "$m7_digest_line"
m7_case "a tag in m7_commit is refused" nonzero "m7_commit is not 40 hex" "$m7_repo_line" m7_commit=v1.0.0 "$m7_digest_line"
m7_case "a repeated m7_commit is refused" nonzero "m7_commit appears twice" "$m7_repo_line" "$m7_commit_line" "$m7_commit_line" "$m7_digest_line"
m7_case "an m7_repo that is not https is refused" nonzero "m7_repo is not an https URL" \
	m7_repo=http://example.invalid/trusted-firmware "$m7_commit_line" "$m7_digest_line"
cp "$nom7lock" "$m7lock"
printf '%s\n' "$m7_repo_line" "$m7_commit_line" >>"$m7lock"
echo "m7_sha256=$(printf 'other m7 bytes' | sha256sum | cut -d' ' -f1)" >>"$m7lock"
run "$SCRIPT" --collect "$TMP_ROOT/m7-wrong" --m7 "$TMP_ROOT/m7.bin" --lock "$m7lock"
check "collect: an M7 image with a wrong digest is refused" nonzero "Cortex-M7 image" "is not an m7_sha256 line"
if [ ! -e "$TMP_ROOT/m7-wrong/inputs.txt" ]; then
	pass "collect: a refused M7 image leaves no inputs.txt"
else
	fail "collect: a refused M7 image leaves no inputs.txt"
fi
echo "$m7_digest_line" >>"$m7lock"
run "$SCRIPT" --check --lock "$m7lock" --m7 "$TMP_ROOT/m7.lock.none"
check "check: a missing --m7 file is refused" nonzero "no such file"
printf 'm7_sha256=%s\n' 0123 >"$TMP_ROOT/m7bad.lock"
cat "$LOCK" >>"$TMP_ROOT/m7bad.lock"
run "$SCRIPT" --check --lock "$TMP_ROOT/m7bad.lock"
check "check: a malformed m7_sha256 line is refused" nonzero "m7_sha256 is not 64 hex digits"
run env SM_OUT="$TMP_ROOT/no-sm" SW_OUT="$TMP_ROOT/no-sw" "$SCRIPT" --collect "$out" --m7 "$TMP_ROOT/m7.bin" --lock "$m7lock"
check "collect: one real input, seven stand-ins" 0 "System Manager: STAND-IN" "ELE firmware: STAND-IN"
if [ "$(cat "$out/m7_image.bin")" = "real m7 bytes" ] &&
	[ "$(wc -l <"$out/inputs.txt")" -eq 8 ] &&
	[[ "$(cat "$out/inputs.txt")" == *"m7_image.bin real $(sha256sum "$TMP_ROOT/m7.bin" | cut -d' ' -f1)"* ]] &&
	[ "$(count_in "$out/inputs.txt" STAND-IN)" -eq 7 ]; then
	pass "collect: inputs.txt names each source and digest"
else
	fail "collect: inputs.txt names each source and digest" "$(cat "$out/inputs.txt")"
fi
if [[ "$(head -c 8 "$out/bl31.bin")" == STAND-IN* ]]; then
	pass "collect: a stand-in payload is labelled in its own bytes"
else
	fail "collect: a stand-in payload is labelled in its own bytes"
fi

# defaults from the make system-manager and make secure-world output dirs
mkdir -p "$TMP_ROOT/sm" "$TMP_ROOT/sw"
printf 'sm' >"$TMP_ROOT/sm/m33_image.bin"
printf 'bl31' >"$TMP_ROOT/sw/bl31.bin"
printf 'tee' >"$TMP_ROOT/sw/tee.bin"
# what make secure-world publishes: SHA256SUMS and build-info.txt with the lock: and tee-sha256: lines
(cd "$TMP_ROOT/sw" && sha256sum bl31.bin tee.bin >SHA256SUMS)
printf 'lock: %s\nrelease: test\ntfa-posture: DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0 ENABLE_STACK_PROTECTOR=none(open)\ntee-sha256: %s\n' \
	"$(sha256sum "$ROOT/secure-world/bsp.lock" | cut -d' ' -f1)" \
	"$(sha256sum "$TMP_ROOT/sw/tee.bin" | cut -d' ' -f1)" >"$TMP_ROOT/sw/build-info.txt"
# what make system-manager publishes: SHA256SUMS and sm-manifest.txt (the sm.lock lines, then the build lines)
(cd "$TMP_ROOT/sm" && sha256sum m33_image.bin >SHA256SUMS)
{
	while IFS= read -r l || [ -n "$l" ]; do
		case "$l" in '' | '#'*) ;; *) echo "$l" ;; esac
	done <"$ROOT/system-manager/sm.lock"
	printf 'source_date_epoch=1\nbuild1_sha256=%s\nbuild2_sha256=%s\nreproducible=yes\n' x x
} >"$TMP_ROOT/sm/sm-manifest.txt"
run env SM_OUT="$TMP_ROOT/sm" SW_OUT="$TMP_ROOT/sw" "$SCRIPT" --collect "$TMP_ROOT/in2"
check "collect: System Manager, BL31 and tee.bin come from their make outputs" 0
if [ "$(count_in "$TMP_ROOT/in2/inputs.txt" ' real ')" -eq 3 ] && [ "$(cat "$TMP_ROOT/in2/tee.bin")" = tee ]; then
	pass "collect: three real inputs, three stand-ins"
else
	fail "collect: three real inputs, three stand-ins" "$(cat "$TMP_ROOT/in2/inputs.txt")"
fi

if [ "$(count_in "$TMP_ROOT/in2/inputs.txt" 'm7_image.bin STAND-IN')" -eq 1 ]; then
	pass "collect: with no --m7 the M7 image is a labelled stand-in (it is trusted-firmware's)"
else
	fail "collect: with no --m7 the M7 image is a labelled stand-in" "$(cat "$TMP_ROOT/in2/inputs.txt")"
fi

# BL31 and tee.bin from make secure-world are checked against that build
sw_case() { # sw_case <name> <mutation command run in the copy>
	rm -rf "$TMP_ROOT/swx" "$TMP_ROOT/inx"
	cp -R "$TMP_ROOT/sw" "$TMP_ROOT/swx"
	(cd "$TMP_ROOT/swx" && eval "$2")
	run env SM_OUT="$TMP_ROOT/sm" SW_OUT="$TMP_ROOT/swx" "$SCRIPT" --collect "$TMP_ROOT/inx"
}
sw_case x ':'
check "collect: a matching SHA256SUMS and build-info.txt keep bl31.bin and tee.bin real" 0
if [ "$(count_in "$TMP_ROOT/inx/inputs.txt" 'bl31.bin real')" -eq 1 ] && [ "$(count_in "$TMP_ROOT/inx/inputs.txt" 'tee.bin real')" -eq 1 ]; then
	pass "collect: bl31.bin and tee.bin are real after the build check"
else
	fail "collect: bl31.bin and tee.bin are real after the build check" "$(cat "$TMP_ROOT/inx/inputs.txt")"
fi
sw_refused() { # sw_refused <label> <mutation> <message>
	sw_case x "$2"
	check "collect: $1 is refused" nonzero "$3"
	if [ ! -e "$TMP_ROOT/inx/inputs.txt" ]; then
		pass "collect: $1 leaves no inputs.txt"
	else
		fail "collect: $1 leaves no inputs.txt" "$(cat "$TMP_ROOT/inx/inputs.txt")"
	fi
}

# The System Manager from make system-manager is checked against that build; a --system-manager file is not
sm_case() { # sm_case <name> <mutation command run in the copy>
	rm -rf "$TMP_ROOT/smx" "$TMP_ROOT/inx"
	cp -R "$TMP_ROOT/sm" "$TMP_ROOT/smx"
	(cd "$TMP_ROOT/smx" && eval "$2")
	run env SM_OUT="$TMP_ROOT/smx" SW_OUT="$TMP_ROOT/sw" "$SCRIPT" --collect "$TMP_ROOT/inx"
}
# sm_line <key> [replacement]: in sm-manifest.txt, replace the <key>= line, or drop it with no replacement
sm_line() {
	local l
	mv sm-manifest.txt sm-manifest.old
	while IFS= read -r l || [ -n "$l" ]; do
		case "$l" in "$1="*) [ -z "${2:-}" ] || echo "$2" ;; *) echo "$l" ;; esac
	done <sm-manifest.old >sm-manifest.txt
}
sm_case x ':'
check "collect: a matching SHA256SUMS and sm-manifest.txt keep the System Manager real" 0
expect "collect: the System Manager is real after the build check" [ "$(count_in "$TMP_ROOT/inx/inputs.txt" 'm33_image.bin real')" -eq 1 ]
sm_refused() { # sm_refused <label> <mutation> <message>
	sm_case x "$2"
	check "collect: $1 is refused" nonzero "m33_image.bin" "$3"
	expect "collect: $1 leaves no inputs.txt" [ ! -e "$TMP_ROOT/inx/inputs.txt" ]
}
sm_refused "a changed System Manager byte" "printf 'X' | dd of=m33_image.bin bs=1 seek=1 conv=notrunc 2>/dev/null" "SHA-256"
sm_refused "a System Manager with no SHA256SUMS" "rm SHA256SUMS" "SHA256SUMS missing"
sm_refused "a System Manager SHA256SUMS with no m33_image.bin entry" ": >SHA256SUMS" "no entry for m33_image.bin"
sm_refused "a System Manager with no sm-manifest.txt" "rm sm-manifest.txt" "sm-manifest.txt missing"
sm_refused "a System Manager built from a different sm.lock value" "sm_line sm_tag sm_tag=other" "sm.lock pins sm_tag="
sm_refused "a System Manager manifest without an sm.lock key" "sm_line sm_commit" "has no sm_commit line"
sm_refused "a System Manager that is not reproducible" "sm_line reproducible reproducible=no" "does not say reproducible=yes"
sm_refused "a System Manager manifest without a reproducible line" "sm_line reproducible" "does not say reproducible=yes"
rm -rf "$TMP_ROOT/smx" "$TMP_ROOT/inx"
cp -R "$TMP_ROOT/sm" "$TMP_ROOT/smx"
printf 'X' | dd of="$TMP_ROOT/smx/m33_image.bin" bs=1 seek=1 conv=notrunc 2>/dev/null
run env SM_OUT="$TMP_ROOT/no-sm" SW_OUT="$TMP_ROOT/sw" "$SCRIPT" --collect "$TMP_ROOT/inx" --system-manager "$TMP_ROOT/smx/m33_image.bin"
check "collect: a --system-manager file is not checked against SM_OUT" 0
expect "collect: a --system-manager file is taken as real" [ "$(count_in "$TMP_ROOT/inx/inputs.txt" 'm33_image.bin real')" -eq 1 ]
sw_refused "a changed bl31.bin byte" "printf 'X' | dd of=bl31.bin bs=1 seek=1 conv=notrunc 2>/dev/null" "bl31.bin: SHA-256"
sw_refused "a changed tee.bin byte" "printf 'X' | dd of=tee.bin bs=1 seek=1 conv=notrunc 2>/dev/null" "tee.bin: SHA-256"
sw_refused "a missing SHA256SUMS" "rm SHA256SUMS" "SHA256SUMS: missing"
sw_refused "a missing build-info.txt" "rm build-info.txt" "build-info.txt: missing"
sw_refused "a lock: line for a different bsp.lock" "printf 'lock: %064d\n' 0 >build-info.txt" "is not the SHA-256 of secure-world/bsp.lock"
sw_refused "a SHA256SUMS with no entry for tee.bin" "sha256sum bl31.bin >SHA256SUMS" "no entry for tee.bin"

# --- fetch fails closed on a digest mismatch (curl stubbed, no network) ---
stub=$TMP_ROOT/stub
mkdir -p "$stub"
cat >"$stub/curl" <<'EOF'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
	[ "$1" != -o ] || { shift; out=$1; }
	shift
done
printf 'not the pinned bytes' >"$out"
EOF
chmod +x "$stub/curl"
run env PATH="$stub:$PATH" "$SCRIPT" --fetch "$TMP_ROOT/fetch"
check "fetch: a download whose SHA-256 differs fails closed" nonzero "SHA-256 mismatch"
if [ -z "$(ls "$TMP_ROOT/fetch")" ]; then
	pass "fetch: nothing is left behind after a mismatch"
else
	fail "fetch: nothing is left behind after a mismatch" "$(ls "$TMP_ROOT/fetch")"
fi

# --- the ELE installer is fetched only once the licence is accepted ---
# The stub records each URL and writes fixed bytes; the lock below pins the
# U-Boot archive to those bytes, so the U-Boot download is accepted.
cat >"$stub/curl" <<'EOF'
#!/usr/bin/env bash
url=
while [ $# -gt 0 ]; do
	case "$1" in
	-o) shift; out=$1 ;;
	https://*) url=$1 ;;
	esac
	shift
done
echo "$url" >>"$CURL_LOG"
printf 'stub bytes' >"$out"
EOF
fetchlock=$TMP_ROOT/fetch.lock
stubsum=$(printf 'stub bytes' | sha256sum | cut -d' ' -f1)
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in uboot_archive_sha256=*) echo "uboot_archive_sha256=$stubsum" ;; *) echo "$line" ;; esac
done <"$LOCK" >"$fetchlock"
run env PATH="$stub:$PATH" CURL_LOG="$TMP_ROOT/curl1.log" BI_ELE_LICENCE= "$SCRIPT" --fetch "$TMP_ROOT/fetch1" --lock "$fetchlock"
check "fetch: without licence acceptance only the U-Boot archive is fetched" 0 "ELE installer not fetched: the NXP licence is not accepted"
expect "fetch: no ELE URL was requested without licence acceptance" [ "$(count_in "$TMP_ROOT/curl1.log" https://)$(count_in "$TMP_ROOT/curl1.log" firmware-ele)" = 10 ]
run env PATH="$stub:$PATH" CURL_LOG="$TMP_ROOT/curl2.log" "$SCRIPT" --fetch "$TMP_ROOT/fetch2" --lock "$fetchlock" --accept-ele-licence
check "fetch: with --accept-ele-licence the ELE installer is fetched and checked" nonzero "SHA-256 mismatch for https://www.nxp.com/"
expect "fetch: the ELE URL was requested after licence acceptance" [ "$(count_in "$TMP_ROOT/curl2.log" firmware-ele)" -eq 1 ]
run env PATH="$stub:$PATH" CURL_LOG="$TMP_ROOT/curl3.log" BI_ELE_LICENCE=yes "$SCRIPT" --fetch "$TMP_ROOT/fetch3" --lock "$fetchlock"
check "fetch: BI_ELE_LICENCE other than 'accepted' is no acceptance" 0 "ELE installer not fetched"

# --- U-Boot, SPL and OEI from a platform-image build output (a fixture) ---
pi=$TMP_ROOT/pi
mkdir -p "$pi"
printf 'u-boot fixture bytes' >"$pi/u-boot.bin"
printf 'spl fixture bytes' >"$pi/u-boot-spl.bin"
# The joined OEI: sizes that need padding after the plain OEI and at the end.
parts=$TMP_ROOT/oei-parts
mkdir "$parts"
printf 'plain-oei-x' >"$parts/oei-m33-ddr.bin"
printf 'imem-fixture1' >"$parts/fx_imem.bin"
printf 'dmem-fixtu' >"$parts/fx_dmem.bin"
printf 'imemqb-fi' >"$parts/fx_imem_qb.bin"
printf 'dmemqb-fixture' >"$parts/fx_dmem_qb.bin"
joined_oei "$pi/oei.bin" "$parts/oei-m33-ddr.bin" "$parts/fx_imem.bin" "$parts/fx_dmem.bin" \
	"$parts/fx_imem_qb.bin" "$parts/fx_dmem_qb.bin" >"$TMP_ROOT/oei-lines"
(cd "$pi" && sha256sum u-boot.bin u-boot-spl.bin oei.bin >SHA256SUMS)
uboot_pin=
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in uboot_commit=*) uboot_pin=${line#*=} ;; esac
done <"$LOCK"
{
	echo "distro=fixture"
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in machine=* | manifest_commit=* | layer_*_commit=*) echo "$line" ;; esac
	done <"$ROOT/platform-image/manifest.lock"
	echo "uboot_commit=$uboot_pin"
	echo "uboot_ftpm_nv=reefs"
	echo "platform_image_dirty=no"
	cat "$TMP_ROOT/oei-lines"
} >"$pi/build-info.txt"
run "$SCRIPT" --collect "$TMP_ROOT/pi-in" --platform-image "$pi"
check "platform-image: a build output whose revisions equal the locks is accepted" 0 "collected into"
expect "platform-image: u-boot.bin, oei.bin and spl.bin are real" [ "$(count_in "$TMP_ROOT/pi-in/inputs.txt" 'u-boot.bin real')$(count_in "$TMP_ROOT/pi-in/inputs.txt" 'oei.bin real')$(count_in "$TMP_ROOT/pi-in/inputs.txt" 'spl.bin real')" = 111 ]
expect "platform-image: spl.bin holds u-boot-spl.bin" cmp -s "$pi/u-boot-spl.bin" "$TMP_ROOT/pi-in/spl.bin"
run env BI_PLATFORM_IMAGE="$pi" "$SCRIPT" --check
check "check: BI_PLATFORM_IMAGE marks U-Boot real and the rest STAND-IN" 0 "u-boot.bin real $pi/u-boot.bin" "spl.bin real" "oei.bin real" "ele.bin STAND-IN" "m7_image.bin STAND-IN"

# pi_refused <label> <command run in a copy of $pi> <message>
pi_refused() {
	rm -rf "$TMP_ROOT/pi2" "$TMP_ROOT/pi2-in"
	cp -R "$pi" "$TMP_ROOT/pi2"
	(cd "$TMP_ROOT/pi2" && eval "$2")
	run "$SCRIPT" --collect "$TMP_ROOT/pi2-in" --platform-image "$TMP_ROOT/pi2"
	check "platform-image: $1 is refused" nonzero "$3"
	expect "platform-image: $1 leaves no inputs.txt" [ ! -e "$TMP_ROOT/pi2-in/inputs.txt" ]
}
# set_info <key> <value>: rewrite one build-info.txt line in the current directory.
set_info() {
	local line
	while IFS= read -r line; do
		case "$line" in "$1="*) echo "$1=$2" ;; *) echo "$line" ;; esac
	done <build-info.txt >build-info.new
	mv build-info.new build-info.txt
}
pi_refused "a U-Boot whose recorded revision differs from the lock" "set_info uboot_commit $(printf '%040d' 0)" "uboot_commit is $(printf '%040d' 0), boot-container/inputs.lock pins $uboot_pin"
pi_refused "a build of a different meta-imx commit" "set_info layer_meta_imx_commit $(printf '%040d' 1)" "layer_meta_imx_commit is $(printf '%040d' 1), platform-image/manifest.lock pins"
pi_refused "a build of a different manifest" "set_info manifest_commit $(printf '%040d' 2)" "manifest_commit is $(printf '%040d' 2), platform-image/manifest.lock pins"
pi_refused "a build for a different machine" "set_info machine other-machine" "machine is other-machine"
pi_refused "a build-info.txt with no layer_meta_arm_commit line" "set_info layer_meta_arm_commit x; while IFS= read -r l; do case \"\$l\" in layer_meta_arm_commit=*) ;; *) echo \"\$l\" ;; esac; done <build-info.txt >b.new; mv b.new build-info.txt" "no layer_meta_arm_commit line"
pi_refused "a build-info.txt with no uboot_commit line" "while IFS= read -r l; do case \"\$l\" in uboot_commit=*) ;; *) echo \"\$l\" ;; esac; done <build-info.txt >b.new; mv b.new build-info.txt" "no uboot_commit line"
pi_refused "a dirty build" "set_info platform_image_dirty yes" "platform_image_dirty is 'yes'"
pi_refused "a changed u-boot.bin byte" "printf 'X' | dd of=u-boot.bin bs=1 seek=1 conv=notrunc 2>/dev/null" "u-boot.bin: SHA-256"
pi_refused "a SHA256SUMS with no oei.bin entry" "sha256sum u-boot.bin u-boot-spl.bin >SHA256SUMS" "no entry for oei.bin"
pi_refused "a build output with no build-info.txt" "rm build-info.txt" "build-info.txt: missing"
# The joined OEI: each case makes SHA256SUMS again, so only the part check can refuse it.
resum() { sha256sum u-boot.bin u-boot-spl.bin oei.bin >SHA256SUMS; }
# put_byte <offset>: write an X over the byte of oei.bin at that offset.
put_byte() { printf 'X' | dd of=oei.bin bs=1 seek="$1" conv=notrunc 2>/dev/null; }
# drop_info <pattern>: remove the build-info.txt lines that start with it.
drop_info() {
	local line
	while IFS= read -r line; do
		case "$line" in "$1"*) ;; *) echo "$line" ;; esac
	done <build-info.txt >build-info.new
	mv build-info.new build-info.txt
}
pi_refused "a build-info.txt with no uboot_ftpm_nv line" "drop_info uboot_ftpm_nv=" "no uboot_ftpm_nv line"
for value in "" RPMB "reefs rpmb"; do
	pi_refused "the fTPM storage selection '$value'" "set_info uboot_ftpm_nv '$value'" "uboot_ftpm_nv is '$value', not reefs or rpmb"
done

# U-Boot from the platform-image output with tee.bin from the make secure-world output.
# nv_case <selection of U-Boot> <ftpm-nv lines of the secure-world record> [option...]
nv_case() {
	local uboot=$1 record=$2
	shift 2
	rm -rf "${TMP_ROOT:?}/pi-nv" "${TMP_ROOT:?}/sw-nv" "${TMP_ROOT:?}/nv-in"
	cp -R "$pi" "$TMP_ROOT/pi-nv"
	cp -R "$TMP_ROOT/sw" "$TMP_ROOT/sw-nv"
	(cd "$TMP_ROOT/pi-nv" && set_info uboot_ftpm_nv "$uboot")
	printf '%s' "$record" >>"$TMP_ROOT/sw-nv/build-info.txt"
	run env SW_OUT="$TMP_ROOT/sw-nv" "$SCRIPT" --collect "$TMP_ROOT/nv-in" --platform-image "$TMP_ROOT/pi-nv" "$@"
}
for value in reefs rpmb; do
	nv_case "$value" "ftpm-nv: $value (TRUSTED_IMX95_FTPM_NV; CFG_REE_FS=y)
"
	check "fTPM storage: U-Boot and tee.bin of $value are accepted" 0 "collected into"
	expect "fTPM storage: tee.bin and u-boot.bin of $value are real" [ "$(count_in "$TMP_ROOT/nv-in/inputs.txt" 'tee.bin real')$(count_in "$TMP_ROOT/nv-in/inputs.txt" 'u-boot.bin real')" = 11 ]
done
# nv_refused <label> <selection of U-Boot> <ftpm-nv lines> <message>
nv_refused() {
	nv_case "$2" "$3"
	check "fTPM storage: $1 is refused" nonzero "$4"
	expect "fTPM storage: $1 leaves no inputs.txt" [ ! -e "$TMP_ROOT/nv-in/inputs.txt" ]
}
nv_refused "a U-Boot of reefs with a tee.bin of rpmb" reefs "ftpm-nv: rpmb (x)
" "uboot_ftpm_nv is reefs, but tee.bin has ftpm-nv: rpmb ("
nv_refused "a U-Boot of rpmb with a tee.bin of reefs" rpmb "ftpm-nv: reefs (x)
" "uboot_ftpm_nv is rpmb, but tee.bin has ftpm-nv: reefs ("
nv_refused "a secure-world record without the ftpm-nv: line" reefs "" "sw-nv/build-info.txt: no ftpm-nv: line"
nv_refused "a secure-world record with two ftpm-nv: lines" reefs "ftpm-nv: rpmb (x)
ftpm-nv: reefs (x)
" "sw-nv/build-info.txt: ftpm-nv: appears twice"
nv_refused "a secure-world record with an empty ftpm-nv: line before another" reefs $'ftpm-nv: \nftpm-nv: reefs (x)\n' "sw-nv/build-info.txt: ftpm-nv: appears twice"
nv_case rpmb "" --tee "$TMP_ROOT/sw/tee.bin"
check "fTPM storage: a --tee file has no record to compare" 0 "collected into"
run env SW_OUT="$TMP_ROOT/no-sw" "$SCRIPT" --collect "$TMP_ROOT/nv-in2" --platform-image "$pi"
check "fTPM storage: a stand-in tee.bin has no record to compare" 0 "collected into"
zeros=$(printf '%064d' 0)
# The digest of tee.bin in the record of the make secure-world output.
sw_refused "a secure-world record with no tee-sha256: line" "drop_info tee-sha256:" "no tee-sha256: line; the build must record the SHA-256 of tee.bin; rebuild with make secure-world"
sw_refused "a secure-world record with two tee-sha256: lines" "echo \"tee-sha256: \$(sha256sum tee.bin | cut -d' ' -f1)\" >>build-info.txt" "tee-sha256: appears twice"
sw_refused "a secure-world record with an empty tee-sha256: line before another" "{ echo tee-sha256:; cat build-info.txt; } >b.new; mv b.new build-info.txt" "tee-sha256: appears twice"
sw_refused "a secure-world record of another tee.bin" "drop_info tee-sha256:; echo 'tee-sha256: $zeros' >>build-info.txt" "tee-sha256: $zeros is not the tee.bin entry of"
# The storage line is counted without --platform-image too.
sw_refused "without --platform-image, a secure-world record with two ftpm-nv: lines" \
	"printf 'ftpm-nv: %s (x)\\n' rpmb reefs >>build-info.txt" "swx/build-info.txt: ftpm-nv: appears twice"
sw_refused "without --platform-image, a secure-world record with an empty ftpm-nv: line before another" \
	"printf 'ftpm-nv: \\nftpm-nv: reefs (x)\\n' >>build-info.txt" "swx/build-info.txt: ftpm-nv: appears twice"
rm -rf "${TMP_ROOT:?}/swx" "${TMP_ROOT:?}/inx"
cp -R "$TMP_ROOT/sw" "$TMP_ROOT/swx"
(cd "$TMP_ROOT/swx" && drop_info tee-sha256:)
run env SW_OUT="$TMP_ROOT/swx" "$SCRIPT" --collect "$TMP_ROOT/inx" --tee "$TMP_ROOT/sw/tee.bin"
check "collect: a --tee file needs no tee-sha256: line" 0 "collected into"
pi_refused "a plain oei.bin" "cp '$parts/oei-m33-ddr.bin' oei.bin; resum" "the padding after the plain OEI is cut short: the file ends at 11"
pi_refused "a plain oei.bin, padded" "{ cat '$parts/oei-m33-ddr.bin'; head -c 1 /dev/zero; } >oei.bin; resum" "the memory training firmware is missing"
pi_refused "a build-info.txt with no part lines" "drop_info oei_part_" "no oei_part_oei line"
pi_refused "a build-info.txt with no dmem_qb part line" "drop_info oei_part_dmem_qb=" "no oei_part_dmem_qb line"
pi_refused "a part with another digest" "set_info oei_part_dmem 'fx_dmem.bin 33 10 $zeros'" "the dmem part has SHA-256"
pi_refused "a changed training byte" "put_byte 52; resum" "the imem_qb part has SHA-256"
pi_refused "a part line with a malformed offset" "set_info oei_part_imem 'fx_imem.bin 0x14 13 $zeros'" "oei_part_imem is 'fx_imem.bin 0x14 13"
pi_refused "a part line with a malformed size" "set_info oei_part_imem 'fx_imem.bin 20 013 $zeros'" "oei_part_imem is 'fx_imem.bin 20 013"
pi_refused "a part line with an upper-case digest" "set_info oei_part_imem 'fx_imem.bin 20 13 A${zeros#0}'" "oei_part_imem is 'fx_imem.bin 20 13 A"
pi_refused "a part at another offset" "set_info oei_part_imem 'fx_imem.bin 24 13 $zeros'" "oei_part_imem is at offset 24, the layout puts it at 20"
pi_refused "a first header with another size" "put_byte 12; resum" "the header at offset 12 gives imem 88 bytes"
pi_refused "a second header with another size" "put_byte 47; resum" "the header at offset 43 gives dmem_qb 88 bytes"
pi_refused "a byte in the padding of the plain OEI" "put_byte 11; resum" "the padding after the plain OEI is not zero"
pi_refused "a byte in the last padding" "put_byte 79; resum" "the padding after the dmem_qb part is not zero"
pi_refused "a trailing byte" "printf '\\0' >>oei.bin; resum" "1 bytes after the last part and its padding"
# A range of oei.bin that cannot be read. A tail first on PATH fails, or gives
# only READ_KEEP bytes, for the range at READ_AT; an od first on PATH gives its
# digits and fails.
readbin=$TMP_ROOT/readbin
mkdir -p "$readbin"
cat >"$readbin/tail" <<'SH'
#!/bin/bash
if [ "${2:-}" = "+$((READ_AT + 1))" ]; then
	case "$READ_CASE" in
	fail) exit 1 ;;
	short) "$REAL_TAIL" "$@" | { head -c "$READ_KEEP"; cat >/dev/null; }; exit 0 ;;
	esac
fi
exec "$REAL_TAIL" "$@"
SH
cat >"$readbin/od" <<'SH'
#!/bin/bash
"$REAL_OD" "$@" || exit 1
[ "$READ_CASE" != od ]
SH
chmod +x "$readbin/tail" "$readbin/od"
# read_refused <what> <READ_CASE> <READ_AT> <READ_KEEP> <message>
read_refused() {
	rm -rf "${TMP_ROOT:?}/read-in"
	run env READ_CASE="$2" READ_AT="$3" READ_KEEP="$4" REAL_TAIL="$(command -v tail)" REAL_OD="$(command -v od)" \
		PATH="$readbin:$PATH" "$SCRIPT" --collect "$TMP_ROOT/read-in" --platform-image "$pi"
	check "platform-image: $1 is refused" nonzero "$pi/oei.bin: $5"
	expect "platform-image: $1 leaves no inputs.txt" [ ! -e "$TMP_ROOT/read-in/inputs.txt" ]
}
read_refused "a failed read of the padding of the plain OEI" fail 11 0 "the padding after the plain OEI at offset 11 could not be read"
read_refused "a failed read of the first header" fail 12 0 "the header at offset 12 could not be read"
read_refused "a failed read of the last padding" fail 74 0 "the padding after the dmem_qb part at offset 74 could not be read"
read_refused "an empty read of the padding of the plain OEI" short 11 0 "the padding after the plain OEI at offset 11 could not be read"
read_refused "a short read of the first header" short 12 4 "the header at offset 12 could not be read"
read_refused "a short read of the second header" short 43 7 "the header at offset 43 could not be read"
read_refused "a short read of the last padding" short 74 3 "the padding after the dmem_qb part at offset 74 could not be read"
read_refused "an od that fails after its digits" od 0 0 "the padding after the plain OEI at offset 11 could not be read"
run "$SCRIPT" --collect "$TMP_ROOT/pi3-in" --uboot "$pi/u-boot.bin"
check "collect: --uboot outside a platform-image build output is refused" nonzero "come only from a platform-image build output"
# make boot-image-inputs hands BI_PLATFORM_IMAGE to --platform-image, never --uboot
run make -s -C "$ROOT" -n boot-image-inputs BI_PLATFORM_IMAGE="$pi" BI_OUT="$TMP_ROOT/mk-out"
check "make: boot-image-inputs passes BI_PLATFORM_IMAGE as --platform-image" 0 "--platform-image \"\$BI_PLATFORM_IMAGE\""
mk_recipe=$(make -s -C "$ROOT" -n boot-image-inputs BI_PLATFORM_IMAGE="$pi" BI_OUT="$TMP_ROOT/mk-out" 2>&1)
expect "make: boot-image-inputs passes no --uboot" [ "${mk_recipe//--uboot/}" = "$mk_recipe" ]

# --- the ELE container: licence, digest line, never a tracked file ---
printf 'ele fixture bytes' >"$TMP_ROOT/ele.bin"
run env BI_ELE_LICENCE= "$SCRIPT" --collect "$TMP_ROOT/ele-in1" --ele "$TMP_ROOT/ele.bin"
check "collect: --ele without licence acceptance is refused" nonzero "ELE firmware: the NXP licence is not accepted"
run "$SCRIPT" --collect "$TMP_ROOT/ele-in2" --ele "$TMP_ROOT/ele.bin" --accept-ele-licence
check "collect: an ELE container on no ele_container_sha256 line is refused" nonzero "is not an ele_container_sha256 line"
run "$SCRIPT" --check --ele "$ROOT/boot-container/inputs.lock" --accept-ele-licence
check "check: a tracked file given as the ELE container is refused" nonzero "is tracked by git; the ELE container is never committed"
# The tracked lock pins one ELE container (firmware-ele-imx 2.0.7) and no M7
# image: one ele_container_sha256 line of 64 lower-case hex digits, no m7_sha256.
tracked_lock=$ROOT/boot-container/inputs.lock
ele_lines=0
ele_ok=0
m7_lines=0
while IFS= read -r line || [ -n "$line" ]; do
	case "$line" in
	ele_container_sha256=*)
		ele_lines=$((ele_lines + 1))
		[[ ${line#*=} =~ ^[0-9a-f]{64}$ ]] && ele_ok=$((ele_ok + 1))
		;;
	m7_sha256=*) m7_lines=$((m7_lines + 1)) ;;
	esac
done <"$tracked_lock"
expect "lock: the tracked inputs.lock has exactly one ele_container_sha256 line ($ele_lines)" [ "$ele_lines" -eq 1 ]
expect "lock: its ele_container_sha256 is 64 lower-case hex digits" [ "$ele_ok" -eq 1 ]
expect "lock: the tracked inputs.lock has no m7_sha256 line ($m7_lines)" [ "$m7_lines" -eq 0 ]
run "$SCRIPT" --check --lock "$tracked_lock"
check "check: the tracked lock passes, and without --ele the ELE container is a STAND-IN" 0 "pins OK" "ele.bin STAND-IN" "m7_image.bin STAND-IN"
run "$SCRIPT" --check --ele "$TMP_ROOT/ele.bin" --accept-ele-licence --lock "$tracked_lock"
check "check: a run-time file that is not the pinned ELE container is refused" nonzero "is not an ele_container_sha256 line"
expect "lock: no ELE container is tracked by git" [ -z "$(git -C "$ROOT" ls-files -- '*ahab-container*')" ]
reallock=$TMP_ROOT/real.lock
cp "$m7lock" "$reallock"
echo "ele_container_sha256=$(sha256sum "$TMP_ROOT/ele.bin" | cut -d' ' -f1)" >>"$reallock"
# The tracked-file check reads the path it digests: resolved once, from the
# caller's directory, through symlinks and .. components.
ln -s "$ROOT/boot-container/inputs.lock" "$TMP_ROOT/ele-link.bin"
run "$SCRIPT" --check --ele "$TMP_ROOT/ele-link.bin" --accept-ele-licence
check "check: a symlink outside the tree to a tracked file is refused as tracked" nonzero "$TMP_ROOT/ele-link.bin is tracked by git"
pushd "$ROOT/boot-container" >/dev/null
run "$SCRIPT" --check --ele inputs.lock --accept-ele-licence
popd >/dev/null
check "check: a tracked file given by a path relative to another directory is refused" nonzero "inputs.lock is tracked by git"
pushd "$ROOT/test" >/dev/null
run "$SCRIPT" --check --ele ../boot-container/inputs.lock --accept-ele-licence
popd >/dev/null
check "check: a .. path into the tree to a tracked file is refused" nonzero "../boot-container/inputs.lock is tracked by git"
run "$SCRIPT" --check --ele "$TMP_ROOT/no-such-dir/../ele.bin" --accept-ele-licence
check "check: an ELE path that does not resolve is refused" nonzero "ELE firmware: "
# A git-ignored container given by a relative path passes when pinned. The
# script judges "tracked" against its own work tree, so the case runs a copy
# of it in a scratch repository under the temp dir: nothing is written into
# the checkout (CI runs the suite as a user that cannot write it).
ele_repo=$TMP_ROOT/ele-repo
mkdir -p "$ele_repo"
cp -R "$ROOT/scripts" "$ROOT/boot-container" "$ROOT/secure-world" "$ROOT/system-manager" "$ROOT/platform-image" "$ele_repo/"
chmod -R u+w "$ele_repo"
printf '/.ele-lib/\n' >"$ele_repo/.gitignore"
git -C "$ele_repo" init -q
git -C "$ele_repo" add -A
mkdir -p "$ele_repo/.ele-lib/c"
cp "$TMP_ROOT/ele.bin" "$ele_repo/.ele-lib/c/ele.bin"
pushd "$ele_repo/.ele-lib" >/dev/null
run "$ele_repo/scripts/boot-image-inputs.sh" --check --lock "$reallock" --ele c/ele.bin --accept-ele-licence
popd >/dev/null
check "check: a git-ignored ELE container given by relative path passes when pinned (scratch repository)" 0 "ele.bin real "
# The same case in the checkout itself, only where the checkout is writable.
if [ -w "$ROOT" ] && { [ ! -e "$ROOT/.ele-lib" ] || [ -w "$ROOT/.ele-lib" ]; }; then
	ele_lib_new=0
	[ -e "$ROOT/.ele-lib" ] || ele_lib_new=1
	ign=$ROOT/.ele-lib/boot-image-test.$$
	mkdir -p "$ign"
	cp "$TMP_ROOT/ele.bin" "$ign/ele.bin"
	pushd "$ROOT/.ele-lib" >/dev/null
	run "$SCRIPT" --check --lock "$reallock" --ele "boot-image-test.$$/ele.bin" --accept-ele-licence
	popd >/dev/null
	rm -rf "$ign"
	[ "$ele_lib_new" -eq 0 ] || rmdir "$ROOT/.ele-lib" 2>/dev/null || true
	check "check: a git-ignored ELE container given by relative path passes when pinned" 0 "ele.bin real "
else
	echo "skip: the in-checkout git-ignored ELE case ($ROOT is not writable; the scratch-repository case covers it)"
fi

# --- --require-real ---
printf 'sm' >"$TMP_ROOT/sm.bin"
printf 'bl31' >"$TMP_ROOT/bl31.bin"
printf 'tee' >"$TMP_ROOT/tee.bin"
allreal=(--platform-image "$pi" --m7 "$TMP_ROOT/m7.bin" --system-manager "$TMP_ROOT/sm.bin" --bl31 "$TMP_ROOT/bl31.bin" --tee "$TMP_ROOT/tee.bin" --lock "$reallock")
run "$SCRIPT" --collect "$TMP_ROOT/rr1" --require-real "${allreal[@]}"
check "require-real: one stand-in (ele.bin) is refused" nonzero "--require-real: STAND-IN inputs: ele.bin"
expect "require-real: the refused run leaves no inputs.txt" [ ! -e "$TMP_ROOT/rr1/inputs.txt" ]
run "$SCRIPT" --check --require-real "${allreal[@]}"
check "require-real: --check names the one stand-in" nonzero "ele.bin STAND-IN" "--require-real: STAND-IN inputs: ele.bin"
run "$SCRIPT" --collect "$TMP_ROOT/rr2" --require-real --accept-ele-licence --ele "$TMP_ROOT/ele.bin" "${allreal[@]}"
check "require-real: eight real inputs are collected" 0 "collected into"
expect "require-real: inputs.txt has eight real lines" [ "$(count_in "$TMP_ROOT/rr2/inputs.txt" ' real ')" -eq 8 ]
run "$SCRIPT" --check --require-real
check "require-real: the committed tree, all stand-ins, is refused" nonzero "STAND-IN inputs: m33_image.bin m7_image.bin bl31.bin tee.bin u-boot.bin ele.bin oei.bin spl.bin"

# --- collect re-checks each pinned copy against its pin ---
# A cp first on PATH appends a byte to the source as it copies $SWAP_NAME: the
# file the check step digested is not the file copied. The refused run removes
# every file it wrote.
swapbin=$TMP_ROOT/swapbin
mkdir -p "$swapbin"
cat >"$swapbin/cp" <<'SH'
#!/bin/bash
for last; do :; done
if [ "${last##*/}" = "$SWAP_NAME" ]; then printf 'X' >>"${@: -2:1}"; fi
exec "$REAL_CP" "$@"
SH
chmod +x "$swapbin/cp"
swap_collect() { # swap_collect <out dir> <name to swap>
	cp "$TMP_ROOT/m7.bin" "$TMP_ROOT/swap-m7.bin"
	cp "$TMP_ROOT/ele.bin" "$TMP_ROOT/swap-ele.bin"
	run env SWAP_NAME="$2" REAL_CP="$(command -v cp)" PATH="$swapbin:$PATH" "$SCRIPT" --collect "$1" \
		--accept-ele-licence --m7 "$TMP_ROOT/swap-m7.bin" --ele "$TMP_ROOT/swap-ele.bin" --lock "$reallock"
}
for spec in "m7 m7_image.bin m7_sha256" "ele ele.bin ele_container_sha256"; do
	read -r k nm pin <<<"$spec"
	swap_collect "$TMP_ROOT/swap-$k" "$nm"
	check "collect: an $k copy that differs from the checked source is refused" nonzero "of the copy is not an $pin line"
	left=$(ls -A "$TMP_ROOT/swap-$k" 2>/dev/null || true)
	expect "collect: a refused $k copy leaves no file (found: ${left//$'\n'/ })" [ -z "$left" ]
done
swap_collect "$TMP_ROOT/swap-ok" none
check "collect: ELE and M7 copies equal to their pins are collected" 0 "collected into"
expect "collect: inputs.txt lists the pinned ELE and M7 copies as real" \
	[ "$(count_in "$TMP_ROOT/swap-ok/inputs.txt" 'ele.bin real')" -eq 1 -a "$(count_in "$TMP_ROOT/swap-ok/inputs.txt" 'm7_image.bin real')" -eq 1 ]

# The files of a platform-image build output, against its SHA256SUMS.
for spec in "u-boot.bin u-boot.bin" "u-boot-spl.bin spl.bin" "oei.bin oei.bin"; do
	read -r f nm <<<"$spec"
	rm -rf "${TMP_ROOT:?}/swap-pi"
	cp -R "$pi" "$TMP_ROOT/swap-pi"
	run env SWAP_NAME="$nm" REAL_CP="$(command -v cp)" PATH="$swapbin:$PATH" "$SCRIPT" \
		--collect "$TMP_ROOT/swap-pi-$nm" --platform-image "$TMP_ROOT/swap-pi"
	check "collect: a $f copy that differs from the checked source is refused" nonzero \
		"$TMP_ROOT/swap-pi/$f: SHA-256" "of the copy differs from $TMP_ROOT/swap-pi/SHA256SUMS"
	left=$(ls -A "$TMP_ROOT/swap-pi-$nm" 2>/dev/null || true)
	expect "collect: a refused $f copy leaves no file (found: ${left//$'\n'/ })" [ -z "$left" ]
done

# bl31.bin and tee.bin of a make secure-world output, against its record.
for spec in "bl31.bin SHA256SUMS" "tee.bin tee-sha256:"; do
	read -r nm by <<<"$spec"
	rm -rf "${TMP_ROOT:?}/swap-sw"
	cp -R "$TMP_ROOT/sw" "$TMP_ROOT/swap-sw"
	run env SW_OUT="$TMP_ROOT/swap-sw" SWAP_NAME="$nm" REAL_CP="$(command -v cp)" PATH="$swapbin:$PATH" "$SCRIPT" \
		--collect "$TMP_ROOT/swap-sw-$nm"
	check "collect: a $nm copy that differs from the checked source is refused" nonzero \
		"$TMP_ROOT/swap-sw/$nm: SHA-256" "of the copy differs from" "$by"
	left=$(ls -A "$TMP_ROOT/swap-sw-$nm" 2>/dev/null || true)
	expect "collect: a refused $nm copy leaves no file (found: ${left//$'\n'/ })" [ -z "$left" ]
done

# A complete new make secure-world output replaces the checked one. The cp on
# PATH does it before it copies $NEW_AT, the sha256sum before it hashes bsp.lock.
newbin=$TMP_ROOT/newbin
mkdir -p "$newbin" "$TMP_ROOT/sw-old" "$TMP_ROOT/sw-new"
cat >"$newbin/cp" <<'SH'
#!/bin/bash
for last; do :; done
if [ "${last##*/}" = "$NEW_AT" ]; then "$REAL_CP" "$NEW_SW"/* "$SW_OUT/"; fi
exec "$REAL_CP" "$@"
SH
cat >"$newbin/sha256sum" <<'SH'
#!/bin/bash
for last; do :; done
if [ "$NEW_AT ${last##*/}" = "bsp.lock bsp.lock" ]; then "$REAL_CP" "$NEW_SW"/* "$SW_OUT/"; fi
exec "$REAL_SHA" "$@"
SH
chmod +x "$newbin/cp" "$newbin/sha256sum"
sw_output() { # sw_output <dir> <text of the files> <fTPM storage>
	printf 'bl31 %s' "$2" >"$1/bl31.bin"
	printf 'tee %s' "$2" >"$1/tee.bin"
	(cd "$1" && sha256sum bl31.bin tee.bin >SHA256SUMS)
	printf 'lock: %s\nftpm-nv: %s (x)\ntee-sha256: %s\n' "$(sha256sum "$ROOT/secure-world/bsp.lock" | cut -d' ' -f1)" \
		"$3" "$(sha256sum "$1/tee.bin" | cut -d' ' -f1)" >"$1/build-info.txt"
}
sw_output "$TMP_ROOT/sw-old" old reefs
sw_output "$TMP_ROOT/sw-new" new rpmb
new_output() { # new_output <file at which the output is replaced> <selection of U-Boot>
	rm -rf "${TMP_ROOT:?}/new-pi" "${TMP_ROOT:?}/new-sw" "${TMP_ROOT:?}/new-in"
	cp -R "$pi" "$TMP_ROOT/new-pi"
	cp -R "$TMP_ROOT/sw-old" "$TMP_ROOT/new-sw"
	(cd "$TMP_ROOT/new-pi" && set_info uboot_ftpm_nv "$2")
	run env SW_OUT="$TMP_ROOT/new-sw" NEW_SW="$TMP_ROOT/sw-new" NEW_AT="$1" REAL_CP="$(command -v cp)" \
		REAL_SHA="$(command -v sha256sum)" PATH="$newbin:$PATH" "$SCRIPT" \
		--collect "$TMP_ROOT/new-in" --platform-image "$TMP_ROOT/new-pi"
}
new_output none reefs
check "collect: a secure-world output that is not replaced is collected" 0 "collected into"
for nm in bl31.bin tee.bin; do
	new_output "$nm" reefs
	check "collect: a new secure-world output before the copy of $nm is refused" nonzero \
		"$TMP_ROOT/new-sw/$nm: SHA-256" "of the copy differs from"
	left=$(ls -A "$TMP_ROOT/new-in" 2>/dev/null || true)
	expect "collect: a new output before the copy of $nm leaves no file (found: ${left//$'\n'/ })" [ -z "$left" ]
done
new_output bsp.lock rpmb
check "collect: the storage selection is compared from the record that was checked" nonzero \
	"uboot_ftpm_nv is rpmb, but tee.bin has ftpm-nv: reefs ("
expect "collect: a new output during the check leaves no inputs.txt" [ ! -e "$TMP_ROOT/new-in/inputs.txt" ]

# --- a copy that fails removes what the collection wrote ---
# A cp first on PATH writes part of $FAIL_NAME and exits 1 (a full disk, an
# unreadable source). The M7 copy and the stand-ins before ele.bin are
# already written; the failed run removes them, the partial file and
# inputs.txt.
failbin=$TMP_ROOT/failbin
mkdir -p "$failbin"
cat >"$failbin/cp" <<'SH'
#!/bin/bash
for last; do :; done
if [ "${last##*/}" = "$FAIL_NAME" ]; then
	head -c 16 -- "${@: -2:1}" >"$last"
	echo "cp: error writing '$last': No space left on device" >&2
	exit 1
fi
exec "$REAL_CP" "$@"
SH
chmod +x "$failbin/cp"
run env FAIL_NAME=ele.bin REAL_CP="$(command -v cp)" PATH="$failbin:$PATH" "$SCRIPT" --collect "$TMP_ROOT/cpfail" \
	--accept-ele-licence --m7 "$TMP_ROOT/m7.bin" --ele "$TMP_ROOT/ele.bin" --lock "$reallock"
check "collect: a cp that fails is refused" nonzero "No space left on device"
left=$(ls -A "$TMP_ROOT/cpfail" 2>/dev/null || true)
expect "collect: a failed cp leaves no input file and no inputs.txt (found: ${left//$'\n'/ })" [ -z "$left" ]

# --- assembly, signing, verification and tamper (scripts/ahab/boot-image.sh) ---
BI=$ROOT/scripts/ahab/boot-image.sh
img_out=$TMP_ROOT/img
run "$BI" --inputs "$TMP_ROOT/none" --out "$img_out"
check "image: a missing inputs directory is refused" nonzero "has no ele.bin"

run "$SCRIPT" --collect "$TMP_ROOT/in3"
expect "image: stand-in inputs collected" [ -s "$TMP_ROOT/in3/inputs.txt" ]
run "$BI" --inputs "$TMP_ROOT/in3" --out "$img_out" --policy-out "$TMP_ROOT/img.policy"
check "image: assemble, verify every container, check the whole image, tamper payloads, headers, signature blocks" 0 \
	"3 of 3 containers authenticate" "8 payloads equal their inputs" "policy: OK" \
	"rm-layout: OK, containers 3, known deviations: ele-core-6(unconfirmed) m7-load-m7-view(unconfirmed) sig-align-4(unconfirmed)" \
	"tamper: ele.bin" "tamper: m33_image.bin" "tamper: m7_image.bin" \
	"tamper: bl31.bin" "tamper: u-boot.bin" "tamper: tee.bin" \
	"tamper: container 0 header" "tamper: container 0 signature block" \
	"tamper: container 1 header" "tamper: container 1 signature block" \
	"tamper: container 2 header" "tamper: container 2 signature block" \
	"STAND-IN payloads in this image: 8 (see $img_out/current/inputs.txt)" \
	"image: $img_out/current/boot-image.bin" "boot-image-test: OK"
# The set is published as make boot-image publishes it: BI_OUT/current, a
# relative link to one version directory v.*, and nothing flat in BI_OUT.
# is_current <link>: a relative link to a version directory v.* beside it
is_current() {
	local t
	[ -L "$1" ] && t=$(readlink "$1") || return 1
	case "$t" in */*) return 1 ;; v.*) [ -d "$1" ] ;; *) return 1 ;; esac
}
# no_flat <BI_OUT>: no boot-image.bin, inputs.txt or SHA256SUMS straight in it
no_flat() {
	local f
	for f in boot-image.bin inputs.txt SHA256SUMS; do [ ! -e "$1/$f" ] && [ ! -L "$1/$f" ] || return 1; done
}
# nothing_published <BI_OUT>: no image and no current link
nothing_published() { [ ! -e "$1/boot-image.bin" ] && [ ! -e "$1/current" ] && [ ! -L "$1/current" ]; }
# one_version <BI_OUT>: exactly one version directory, the one current names
one_version() {
	local f n=0
	for f in "$1"/v.*; do [ ! -e "$f" ] || n=$((n + 1)); done
	[ "$n" -eq 1 ] && [ -d "$1/$(readlink "$1/current")" ]
}
# sums_ok <dir>: the SHA256SUMS in <dir> verifies
sums_ok() { (cd "$1" && sha256sum -c SHA256SUMS >/dev/null 2>&1); }
expect "image: current is a relative link to a version directory v.*" is_current "$img_out/current"
expect "image: boot-image.bin written under current/" [ -s "$img_out/current/boot-image.bin" ]
expect "image: SHA256SUMS written under current/" [ -s "$img_out/current/SHA256SUMS" ]
expect "image: SHA256SUMS verifies" sums_ok "$img_out/current"
expect "image: BI_OUT holds no flat boot-image.bin, inputs.txt or SHA256SUMS" no_flat "$img_out"
expect "image: BI_OUT holds one version directory" one_version "$img_out"
extra=0
for f in "$img_out/current"/*; do
	case "${f##*/}" in boot-image.bin | inputs.txt | SHA256SUMS) ;; *) extra=$((extra + 1)) ;; esac
done
for f in "$img_out"/* "$img_out"/.[!.]*; do
	[ -e "$f" ] || [ -L "$f" ] || continue
	case "${f##*/}" in current | v.*) ;; *) extra=$((extra + 1)) ;; esac
done
if [ "$extra" -eq 0 ]; then
	pass "image: the out directory holds no key or fuse script"
else
	fail "image: the out directory holds no key or fuse script" "$(ls -A "$img_out" "$img_out/current/")"
fi
# a second run into the same BI_OUT, one that also holds a flat set of the
# layout before current, replaces the set: one version directory, nothing flat
cp -a "$img_out" "$TMP_ROOT/img-again"
cp "$img_out/current/"* "$TMP_ROOT/img-again/"
old_ver=$(readlink "$TMP_ROOT/img-again/current")
run "$BI" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/img-again"
check "image: a second run into the same BI_OUT succeeds" 0 "image: $TMP_ROOT/img-again/current/boot-image.bin" "boot-image-test: OK"
expect "image: the second run's current is a link to a version directory" is_current "$TMP_ROOT/img-again/current"
expect "image: the second run's current names a new version directory" [ "$(readlink "$TMP_ROOT/img-again/current")" != "$old_ver" ]
expect "image: the second run leaves one version directory" one_version "$TMP_ROOT/img-again"
expect "image: the second run removes the flat set" no_flat "$TMP_ROOT/img-again"
expect "image: the second run's SHA256SUMS verifies" sums_ok "$TMP_ROOT/img-again/current"
rm -rf "$TMP_ROOT/img-again"

# --no-tamper is not an option: the tamper checks cannot be skipped
run "$BI" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/img-nt" --no-tamper
check "image: --no-tamper is rejected as an unknown option" nonzero "usage: boot-image.sh"
# A container block of boot-image.yaml without fuse_version or sw_version is
# refused before anything is signed (nxpimage would take 0 for it).
for vkey in sw_version fuse_version; do
	bifx=$TMP_ROOT/bifx-$vkey/scripts/ahab
	mkdir -p "$bifx"
	for f in "$ROOT/scripts/ahab"/*; do [ ! -f "$f" ] || cp -p "$f" "$bifx/"; done
	chmod -R u+w "$bifx"
	seen=0
	while IFS= read -r l; do
		if [[ "$l" =~ ^[[:space:]]+$vkey: ]]; then
			seen=$((seen + 1))
			[ "$seen" -ne 2 ] || continue
		fi
		printf '%s\n' "$l"
	done <"$ROOT/scripts/ahab/boot-image.yaml" >"$bifx/boot-image.yaml"
	run "$bifx/boot-image.sh" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/bifx-$vkey/out"
	check "image: a configuration whose container block 1 has no $vkey is refused before signing" nonzero \
		"container block 1 of boot-image.yaml has no $vkey" "lacks a version key, nothing signed"
	expect "image: no image is published for a configuration without $vkey" nothing_published "$TMP_ROOT/bifx-$vkey/out"
done
expect "image: --no-tamper published no image" nothing_published "$TMP_ROOT/img-nt"

# a payload changed after collection, inputs.txt left alone: refused, nothing written
cp -R "$TMP_ROOT/in3" "$TMP_ROOT/in4"
printf 'X' >>"$TMP_ROOT/in4/bl31.bin"
run "$BI" --inputs "$TMP_ROOT/in4" --out "$TMP_ROOT/img-ch"
check "image: a payload changed after collection is refused" nonzero "bl31.bin" "changed since collection"
expect "image: the refused run published no image" nothing_published "$TMP_ROOT/img-ch"
# a missing inputs.txt entry is refused too
cp -R "$TMP_ROOT/in3" "$TMP_ROOT/in5"
: >"$TMP_ROOT/in5/inputs.txt.new"
while IFS= read -r l; do case "$l" in tee.bin*) ;; *) echo "$l" >>"$TMP_ROOT/in5/inputs.txt.new" ;; esac; done <"$TMP_ROOT/in3/inputs.txt"
mv "$TMP_ROOT/in5/inputs.txt.new" "$TMP_ROOT/in5/inputs.txt"
run "$BI" --inputs "$TMP_ROOT/in5" --out "$TMP_ROOT/img-ms"
check "image: an inputs.txt without an entry for a payload is refused" nonzero "no entry for tee.bin"

run "$BI" verify "$img_out/current/boot-image.bin"
check "verify: the written image verifies" 0 "verify: OK"

# The whole-image policy check, and two mutations of its manifest (each in the temp dir).
PC=$ROOT/scripts/ahab/policy-check.sh
BIM=$ROOT/scripts/ahab/boot-image-manifest.yaml
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/img.policy" "$BIM"
check "policy: the whole image passes against boot-image-manifest.yaml" 0 "policy: OK"

# The SPSDK-free layout check (scripts/ahab/rm-layout-check.py): the build above printed
# rm-layout: OK; the same image fails a copy of boot-image-rm-profile.txt without
# m7-load-m7-view, naming the deviation and the M7 entry. The SRK table hash is the one
# the policy file carries (nxpimage's hash file).
RMC=$ROOT/scripts/ahab/rm-layout-check.py
RMP=$ROOT/scripts/ahab/boot-image-rm-profile.txt
rm_srk='' rm_nsrk=''
while IFS='=' read -r k v; do
	if [ "$k" = SRK_TABLE_HASH ]; then rm_srk=$v; fi
	if [ "$k" = NXP_SRK_TABLE_HASH ]; then rm_nsrk=$v; fi
done <"$TMP_ROOT/img.policy"
run python3 -I "$RMC" "$img_out/current/boot-image.bin" --profile "$RMP" --srk-hash "$rm_srk" --nxp-srk-hash "$rm_nsrk"
check "rm-layout: the written image passes boot-image-rm-profile.txt" 0 "rm-layout: OK, containers 3"
while IFS= read -r l; do
	[[ "$l" == deviation=m7-load-m7-view* ]] || echo "$l"
done <"$RMP" >"$TMP_ROOT/rm-no-m7.profile"
run python3 -I "$RMC" "$img_out/current/boot-image.bin" --profile "$TMP_ROOT/rm-no-m7.profile" --srk-hash "$rm_srk" --nxp-srk-hash "$rm_nsrk"
check "rm-layout: the image fails a profile without m7-load-m7-view" 1 \
	"FAIL deviation c1/e2: m7-load-m7-view (rule m7-tcm)" "rm-layout: FAIL (1)"
man=$(<"$BIM")
swapped=${man//ATF_/@@_}
swapped=${swapped//TEE_/ATF_}
swapped=${swapped//@@_/TEE_}
printf '%s\n' "$swapped" >"$TMP_ROOT/man-swap.yaml"
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/img.policy" "$TMP_ROOT/man-swap.yaml"
check "policy: a manifest with the atf and tee entries swapped is refused" nonzero "policy: FAILED"
mapfile -t man_lines <"$BIM"
# The last image entry starts at the last "- core_id:" line and runs to the end of the file;
# cutting from there removes one whole, well formed entry (so the manifest still validates and
# only the entry-count comparison can refuse it). The first container starts at the first
# "- role:" line and ends before the second one.
last_entry=-1 role_first=-1 role_second=-1
for i in "${!man_lines[@]}"; do
	case ${man_lines[$i]} in
	*"- core_id:"*) last_entry=$i ;;
	*"- role:"*)
		if [ "$role_first" -lt 0 ]; then role_first=$i; elif [ "$role_second" -lt 0 ]; then role_second=$i; fi
		;;
	esac
done
printf '%s\n' "${man_lines[@]:0:$last_entry}" >"$TMP_ROOT/man-drop.yaml"
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/img.policy" "$TMP_ROOT/man-drop.yaml"
check "policy: a manifest with one entry dropped is refused" nonzero "policy: FAILED" "image entries, the manifest lists 2"
printf '%s\n' "${man_lines[@]:0:$role_first}" "${man_lines[@]:$role_second}" >"$TMP_ROOT/man-dropc.yaml"
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/img.policy" "$TMP_ROOT/man-dropc.yaml"
check "policy: a manifest with one container dropped is refused" nonzero "policy: FAILED" "the image holds"

# The M7 execution metadata of the built image, read back with nxpimage ahab parse.
# The constants are docs/boot-container/boot-image.md:31 (container 2, entry "executable"):
# core cortex-m7-1, load 0x00000000, entry 0x303C0000. The container offset is the place of
# container 2 in the image: containers start at 0x0, 0x4000 and 0x8000 (AHAB tag 0x87 at +3).
WANT_M7_CORE=cortex-m7-1
WANT_M7_TYPE=executable
WANT_M7_LOAD=0x00000000
WANT_M7_ENTRY=0x303c0000
WANT_M7_CONTAINER_OFFSET=$((0x4000))
spsdk_venv=$("$ROOT/scripts/ahab/spsdk-venv.sh")
mkdir -p "$TMP_ROOT/m7parse"
run "$spsdk_venv/bin/nxpimage" ahab parse -f mimx9596 -r b0 -b "$img_out/current/boot-image.bin" -o "$TMP_ROOT/m7parse"
expect "m7: nxpimage ahab parse reads the full image" [ "$RC" -eq 0 -a -f "$TMP_ROOT/m7parse/parsed_config.yaml" ]
# m7_field <key>: <key> of the third image of the second container in parsed_config.yaml
# (V1 is parsed as a binary_container, O1 a container)
m7_field() {
	local l ci=-1 ii=-1
	while IFS= read -r l; do
		l=${l%$'\r'}
		case "$l" in
		"    container:"* | "    binary_container:"*) ci=$((ci + 1)); ii=-1 ;;
		*"image_path:"*) ii=$((ii + 1)) ;;
		*"$1:"*)
			if [ "$ci" -eq 1 ] && [ "$ii" -eq 2 ] && [[ "$l" != "#"* && "$l" != *"# "* ]]; then
				l=${l#*"$1:"}; l=${l//[\'\" ]/}; echo "${l,,}"; return
			fi ;;
		esac
	done <"$TMP_ROOT/m7parse/parsed_config.yaml"
}
# m7_num_eq <got> <want>: numeric equality of two 0x addresses (SPSDK prints 0x0 for 0x00000000)
m7_num_eq() { [[ "$1" =~ ^0x[0-9a-f]+$ && "$2" =~ ^0x[0-9a-f]+$ ]] && [ $(($1)) -eq $(($2)) ]; }
got=$(m7_field core_id)
expect "m7: the M7 entry's core is $WANT_M7_CORE (parsed '$got')" [ "$got" = "$WANT_M7_CORE" ]
got=$(m7_field image_type)
expect "m7: the M7 entry's image type is $WANT_M7_TYPE (parsed '$got')" [ "$got" = "$WANT_M7_TYPE" ]
got=$(m7_field load_address)
expect "m7: the M7 entry's load address is $WANT_M7_LOAD (parsed '$got')" m7_num_eq "$got" "$WANT_M7_LOAD"
got=$(m7_field entry_point)
expect "m7: the M7 entry's entry point is $WANT_M7_ENTRY (parsed '$got')" m7_num_eq "$got" "$WANT_M7_ENTRY"
# the container offsets: the container headers sit below the first image payload, so walk only
# [0, first image_offset) from the parse output, 0x400-aligned, version 2 at +0 and AHAB tag 0x87 at +3;
# no payload byte is ever read
first_payload=0
all_image_offsets=()
while IFS= read -r l; do
	if [[ "$l" =~ image_offset:\ \'(0x[0-9a-f]+)\' ]]; then
		m=${BASH_REMATCH[1]}
		v=$((m))
		all_image_offsets+=("$m")
		if [ "$first_payload" -eq 0 ] || [ "$v" -lt "$first_payload" ]; then first_payload=$v; fi
	fi
done <"$TMP_ROOT/m7parse/parsed_config.yaml"
echo "# m7: parsed image_offset values: ${all_image_offsets[*]}"
expect "m7: the parse output records the first payload offset (got '$first_payload')" [ "${first_payload:-0}" -gt 0 ]
# walk_containers <image> <bound>: the 0x400-aligned offsets below <bound> that start a container header
walk_containers() {
	python3 -I - "$1" "$2" <<'PY'
import sys
f = open(sys.argv[1], "rb")
out = []
for o in range(0, int(sys.argv[2]), 0x400):
    f.seek(o)
    h = f.read(4)
    if len(h) == 4 and h[0] == 2 and h[3] == 0x87:
        out.append(str(o))
print(" ".join(out))
PY
}
offsets=$(walk_containers "$img_out/current/boot-image.bin" "${first_payload:-0}")
read -r -a offs <<<"$offsets"
WANT_LAST_CONTAINER_OFFSET=$((0x8000))
# the bound must lie past the last container header, or the walk could not see it
expect "m7: the walk bound $first_payload lies past the last container header $WANT_LAST_CONTAINER_OFFSET (offsets: ${all_image_offsets[*]}; headers: $offsets)" \
	[ "$first_payload" -gt "$WANT_LAST_CONTAINER_OFFSET" ]
m7_offsets_ok() { [ "$#" -eq 3 ] && [ "$2" -eq "$WANT_M7_CONTAINER_OFFSET" ]; }
expect "m7: the image holds three containers, the M7 one second, at $WANT_M7_CONTAINER_OFFSET (found: $offsets)" \
	m7_offsets_ok "${offs[@]}"
# patch_image <in> <out> <offset> <hex bytes>: a scratch copy with bytes written at <offset>
patch_image() {
	python3 -I - "$1" "$2" "$3" "$4" <<'PY'
import sys
d = bytearray(open(sys.argv[1], "rb").read())
b = bytes.fromhex(sys.argv[4])
d[int(sys.argv[3]):int(sys.argv[3]) + len(b)] = b
open(sys.argv[2], "wb").write(d)
PY
}
m7_refused() { ! m7_offsets_ok "$@"; }
# (a) a header-shaped 0x02 ?? ?? 0x87 inside a payload, past the bound, is not a container
planted=$((0x10000))
patch_image "$img_out/current/boot-image.bin" "$TMP_ROOT/plant.bin" "$planted" "02a1b287"
read -r -a poffs <<<"$(walk_containers "$TMP_ROOT/plant.bin" "$first_payload")"
expect "m7: a planted 02 ?? ?? 87 at $planted, past the bound $first_payload, is not counted (found: ${poffs[*]})" \
	m7_offsets_ok "${poffs[@]}"
# (b) the M7 container header dropped, or moved off its offset, is refused
patch_image "$img_out/current/boot-image.bin" "$TMP_ROOT/nom7.bin" "$WANT_M7_CONTAINER_OFFSET" "00000000"
read -r -a doffs <<<"$(walk_containers "$TMP_ROOT/nom7.bin" "$first_payload")"
expect "m7: a dropped M7 container header is refused (found: ${doffs[*]})" m7_refused "${doffs[@]}"
patch_image "$img_out/current/boot-image.bin" "$TMP_ROOT/mv.bin" "$WANT_M7_CONTAINER_OFFSET" "00000000"
patch_image "$TMP_ROOT/mv.bin" "$TMP_ROOT/mv2.bin" "$((WANT_M7_CONTAINER_OFFSET + 0x400))" "02ac0387"
read -r -a moffs <<<"$(walk_containers "$TMP_ROOT/mv2.bin" "$first_payload")"
expect "m7: an M7 container header moved off its offset is refused (found: ${moffs[*]})" m7_refused "${moffs[@]}"
# --- the Cortex-A55 container (the third, index 2) read back from the parse ---
# field <container> <image> <key>: the value of <key> of that entry in the parse,
# lower-cased, quotes stripped; comment lines skipped. Same walk as m7_field.
field() {
	local l ci=-1 ii=-1
	while IFS= read -r l; do
		l=${l%$'\r'}
		case "$l" in
		"    container:"* | "    binary_container:"*) ci=$((ci + 1)); ii=-1 ;;
		*"image_path:"*) ii=$((ii + 1)) ;;
		*"$3:"*)
			if [ "$ci" -eq "$1" ] && [ "$ii" -eq "$2" ] && [[ "$l" != "#"* && "$l" != *"# "* ]]; then
				l=${l#*"$3:"}; l=${l//[\'\" ]/}; echo "${l,,}"; return
			fi ;;
		esac
	done <"$TMP_ROOT/m7parse/parsed_config.yaml"
}
# Entries of container 3, counted from the parse: three, in the order atf, uboot, tee
# (the parse names each payload file after its image type and core, so the order is
# read from the load addresses below, not from file names).
# a55_carries <extracted payload> <input>: the payload starts with the input's bytes
a55_carries() { [ -n "$1" ] && cmp -s -n "$(stat -c %s "$2")" "$2" "$1"; }
a55_entries=0
for ii in 0 1 2 3; do [ -n "$(field 2 "$ii" image_offset)" ] && a55_entries=$((a55_entries + 1)); done
expect "a55: container 3 holds exactly three entries (found $a55_entries)" [ "$a55_entries" -eq 3 ]
for ii in 0 1 2; do
	expect "a55: container 3 entry $ii runs on cortex-a55 (parsed '$(field 2 "$ii" core_id)')" [ "$(field 2 "$ii" core_id)" = cortex-a55 ]
done
# Cited constants (read at the pins of secure-world/bsp.lock, 2026-11-23):
#  tee: imx-atf af9eb2c plat/imx/imx9/imx95/platform.mk:63, the BL32_BASE default, and
#       imx-optee-os 99f40897 core/arch/arm/plat-imx/conf.mk:729, CFG_TZDRAM_START =
#       CFG_DRAM_BASE + 0x0C000000, with CFG_DRAM_BASE ?= 0x80000000 for the mx95
#       flavours at conf.mk:299.
#  atf: imx-atf af9eb2c plat/imx/imx9/imx95/include/platform_def.h:33,
#       BL31_BASE U(0x8A200000); SPSDK 3.15.0's atf default is the same address.
#  uboot: a stand-in, SPSDK's default, not asserted.
WANT_ATF_LOAD=0x8a200000 WANT_ATF_ENTRY=0x8a200000
WANT_TEE_LOAD=0x8c000000 WANT_TEE_ENTRY=0x8c000000
for spec in "0 atf $WANT_ATF_LOAD $WANT_ATF_ENTRY" "2 tee $WANT_TEE_LOAD $WANT_TEE_ENTRY"; do
	read -r ii nm wl we <<<"$spec"
	expect "a55: the $nm load_address is $wl (parsed '$(field 2 "$ii" load_address)')" m7_num_eq "$(field 2 "$ii" load_address)" "$wl"
	expect "a55: the $nm entry_point is $we (parsed '$(field 2 "$ii" entry_point)')" m7_num_eq "$(field 2 "$ii" entry_point)" "$we"
done
# the order atf, uboot, tee: the payload the parse extracts for each entry starts with
# that input's bytes
for spec in "0 bl31.bin" "1 u-boot.bin" "2 tee.bin"; do
	read -r ii nm <<<"$spec"
	pf=
	for f in "$TMP_ROOT/m7parse/container2_image${ii}_"*.bin; do [ -f "$f" ] && { pf=$f; break; }; done
	expect "a55: container 3 entry $ii carries $nm" a55_carries "$pf" "$TMP_ROOT/in3/$nm"
done
# One flipped byte in the first signed payload (the ELE entry): the standalone verify rejects it.
python3 -I - "$img_out/current/boot-image.bin" "$TMP_ROOT/bad.bin" <<'PY'
import sys
d = bytearray(open(sys.argv[1], "rb").read())
off = d.find(b"STAND-IN ELE firmware") + 100
d[off] ^= 0xFF
open(sys.argv[2], "wb").write(d)
PY
run "$BI" verify "$TMP_ROOT/bad.bin"
check "verify: an image with one changed payload byte is rejected" 1 "verify: FAILED"

# --- negatives beyond payload bytes, on scratch copies of the image ---
# (a) the image cut short by the last 1 KiB
cp "$img_out/current/boot-image.bin" "$TMP_ROOT/cut.bin"
truncate -s -1024 "$TMP_ROOT/cut.bin"
run "$BI" verify "$TMP_ROOT/cut.bin"
v_rc=$RC
run "$PC" "$TMP_ROOT/cut.bin" "$TMP_ROOT/img.policy" "$BIM"
expect "negative (a): a truncated image fails verify or the policy check" \
	[ "$v_rc" -ne 0 -o "$RC" -ne 0 ]
check "negative (a): the policy check on the truncated image prints policy: FAILED" nonzero "policy: FAILED"

# (v) fuse_version and sw_version of each container, from the parse of the built image, equal
# the values boot-image.yaml sets for that container (the yaml is read in file order)
yaml_vals() { # yaml_vals <key>: the values of <key>: in boot-image.yaml, space separated
	local l out=
	while IFS= read -r l; do
		case "$l" in *"$1:"*) l=${l#*"$1:"}; out="$out ${l//[ \'\"]/}" ;; esac
	done <"$ROOT/scripts/ahab/boot-image.yaml"
	echo "${out# }"
}
parsed_vals=$("$spsdk_venv/bin/python" -I - "$img_out/current/boot-image.bin" <<'PY'
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
img = AHABImage.parse(open(sys.argv[1], "rb").read(), FamilyRevision("mimx9596", "b0"))
print(" ".join(str(int(str(c.fuse_version), 0)) for c in img.ahab_containers))
print(" ".join(str(int(str(c.sw_version), 0)) for c in img.ahab_containers))
PY
)
mapfile -t pv_lines <<<"$parsed_vals"
read -r -a p_fuse <<<"${pv_lines[0]}"
read -r -a p_sw <<<"${pv_lines[1]}"
# the wanted values are constants here (0 for this test image only, scripts/ahab/boot-image.yaml:31-32,
# :51-52, :68-69), so a yaml change that is not made here too fails; the yaml is also read as a cross-check
y_fuse=(0 0 0)
y_sw=(0 0 0)
expect "version: boot-image.yaml sets fuse_version ${y_fuse[*]} and sw_version ${y_sw[*]}" \
	[ "$(yaml_vals fuse_version)" = "${y_fuse[*]}" -a "$(yaml_vals sw_version)" = "${y_sw[*]}" ]
for ci in 0 1 2; do
	echo "# container $ci: parsed fuse_version ${p_fuse[$ci]:-?} sw_version ${p_sw[$ci]:-?}, yaml ${y_fuse[$ci]:-?} ${y_sw[$ci]:-?}"
	expect "version: container $ci fuse_version and sw_version equal boot-image.yaml" \
		[ -n "${p_fuse[$ci]:-}" -a "${p_fuse[$ci]:-}" = "${y_fuse[$ci]:-x}" -a "${p_sw[$ci]:-}" = "${y_sw[$ci]:-x}" ]
done

# (b) one non-zero byte in a gap no header, signature block or payload covers: the first
# zero byte outside every span, read from the parse (not from the bytes)
gap=$("$spsdk_venv/bin/python" -I - "$img_out/current/boot-image.bin" <<'PY'
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
d = open(sys.argv[1], "rb").read()
img = AHABImage.parse(d, FamilyRevision("mimx9596", "b0"))
ok = bytearray(len(d))
for k, c in enumerate(img.ahab_containers):
    s = c.get_container_offset(k)
    ok[s:s + c.length] = b"\x01" * c.length
    for i in c.image_array:
        ok[i.image_offset:i.image_offset + i.image_size] = b"\x01" * i.image_size
print(next(o for o in range(len(d)) if not ok[o] and not d[o]))
PY
)
expect "negative (b): a gap offset was found in the parse (got '$gap')" [ -n "$gap" -a -z "${gap//[0-9]/}" ]
patch_image "$img_out/current/boot-image.bin" "$TMP_ROOT/gap.bin" "$gap" "01"
run "$PC" "$TMP_ROOT/gap.bin" "$TMP_ROOT/img.policy" "$BIM"
check "negative (b): a non-zero byte in a gap is refused, naming its offset" nonzero \
	"policy: FAILED" "$(printf 'non-zero byte at offset 0x%x' "$gap")"

# (c) a second image on a fresh test PKI: verify OK, policy FAILED on the SRK table hash
run "$BI" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/img2" --policy-out "$TMP_ROOT/img2.policy"
check "negative (c): a second image is built on a fresh test PKI" 0 "policy: OK"
run "$BI" verify "$TMP_ROOT/img2/current/boot-image.bin"
check "negative (c): the second image verifies on its own PKI" 0 "verify: OK"
# The second image has its own V1 (fresh vendor keys): take its NXP_* lines, so that only the
# OEM values of the first policy file differ.
{ grep -v '^NXP_' "$TMP_ROOT/img.policy"; grep '^NXP_' "$TMP_ROOT/img2.policy"; } >"$TMP_ROOT/img-c.policy"
run "$PC" "$TMP_ROOT/img2/current/boot-image.bin" "$TMP_ROOT/img-c.policy" "$BIM"
check "negative (c): the second image against the first policy file is refused on the SRK table hash" nonzero \
	"policy: FAILED" "srk_table_hash"

# (d) a policy file with USED_SRK_ID 1
pol=$(<"$TMP_ROOT/img.policy")
printf '%s\n' "${pol/USED_SRK_ID=0/USED_SRK_ID=1}" >"$TMP_ROOT/srk1.policy"
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/srk1.policy" "$BIM"
check "negative (d): a policy file with USED_SRK_ID 1 is refused" nonzero "policy: FAILED" "used_srk_id"

# (e) a floor above the image's fuse_version is refused; the same file at 0 is the control
printf '%s\n' "${pol/FUSE_VERSION_MIN=0/FUSE_VERSION_MIN=1}" >"$TMP_ROOT/fv1.policy"
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/fv1.policy" "$BIM"
check "negative (e): a policy file with FUSE_VERSION_MIN 1 is refused" nonzero "policy: FAILED" "fuse_version"
printf '%s\n' "${pol/FUSE_VERSION_MIN=0/FUSE_VERSION_MIN=0}" >"$TMP_ROOT/fv0.policy"
run "$PC" "$img_out/current/boot-image.bin" "$TMP_ROOT/fv0.policy" "$BIM"
check "negative (e) control: the same policy file with FUSE_VERSION_MIN 0 passes" 0 "policy: OK"

# --- V1, O1, O2 (docs/plans/376.md slice 2) ---
# Each container's SRK set and entries (image type/core from the flags, IMX95RM
# §13.5 as docs/boot-container/dev-boot-workflow-survey.md §8 records them:
# type 0x3 executable, 0x5 OEI, 0x6 ELE firmware; core 0x1 M33, 0x2 A55, 0xB M7), each
# container's SRK table hash, and whether each entry's payload starts with its input.
vo_out=$("$spsdk_venv/bin/python" -I - "$img_out/current/boot-image.bin" "$TMP_ROOT/in3" <<'PY'
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
d = open(sys.argv[1], "rb").read()
img = AHABImage.parse(d, FamilyRevision("mimx9596", "b0"))
names = [["ele.bin"], ["oei.bin", "m33_image.bin", "m7_image.bin", "spl.bin"], ["bl31.bin", "u-boot.bin", "tee.bin"]]
lay = []
for k, c in enumerate(img.ahab_containers):
    lay.append("c%d:%d:%s" % (k, c.flags & 0xF, ",".join("%x/%x" % (i.flags & 0xF, (i.flags >> 4) & 0xF) for i in c.image_array)))
    print("srk c%d %s" % (k, c.get_srk_hash().hex().lower()))
    for j, i in enumerate(c.image_array):
        name = names[k][j] if k < len(names) and j < len(names[k]) else "-"
        try:
            b = open(sys.argv[2] + "/" + name, "rb").read()
        except OSError:
            b = None
        ok = b is not None and d[i.image_offset:i.image_offset + len(b)] == b
        print("carries c%d/e%d %s: %s" % (k, j, name, "yes" if ok else "no"))
print("layout: " + " ".join(lay) + ";")
PY
)
vo_has() { [[ "$vo_out" == *"$1"* ]]; }
expect "v1o1o2: V1 on the NXP set (ELE), O1 OEI/M33/M7/SPL and O2 three A55 entries on the OEM set" \
	vo_has "layout: c0:1:6/6 c1:2:5/1,3/1,3/b,3/2 c2:2:3/2,3/2,3/2;"
for spec in "0 0 ele.bin" "1 0 oei.bin" "1 1 m33_image.bin" "1 2 m7_image.bin" "1 3 spl.bin" \
	"2 0 bl31.bin" "2 1 u-boot.bin" "2 2 tee.bin"; do
	read -r ci ii nm <<<"$spec"
	expect "v1o1o2: container $ci entry $ii carries $nm" vo_has "carries c$ci/e$ii $nm: yes"
done
for nm in oei.bin spl.bin; do
	in_line=
	while IFS= read -r l; do case "$l" in "$nm "*) in_line=$l ;; esac; done <"$TMP_ROOT/in3/inputs.txt"
	expect "v1o1o2: $nm is collected as a STAND-IN (inputs.txt: '$in_line')" [ "${in_line#"$nm STAND-IN "}" != "$in_line" ]
	expect "v1o1o2: the $nm stand-in is labelled" [ "$(dd if="$TMP_ROOT/in3/$nm" bs=9 count=1 2>/dev/null)" = "STAND-IN " ]
done
# V1 is not signed by the OEM SRK: its table hash is the policy's NXP_SRK_TABLE_HASH, not
# SRK_TABLE_HASH (the OEM anchor), and the layout check refuses the OEM hash as V1's anchor.
oem_srk='' nxp_srk=''
while IFS='=' read -r k v; do
	case $k in SRK_TABLE_HASH) oem_srk=${v,,} ;; NXP_SRK_TABLE_HASH) nxp_srk=${v,,} ;; esac
done <"$TMP_ROOT/img.policy"
expect "v1o1o2: the policy file carries two different SRK table hashes" [ -n "$oem_srk" -a -n "$nxp_srk" -a "$oem_srk" != "$nxp_srk" ]
expect "v1o1o2: O1 and O2 are signed by the OEM SRK table" vo_has "srk c1 $oem_srk"
expect "v1o1o2: O2 is signed by the OEM SRK table" vo_has "srk c2 $oem_srk"
expect "v1o1o2: V1 is signed by the vendor SRK table" vo_has "srk c0 $nxp_srk"
vo_lacks() { ! vo_has "$1"; }
expect "v1o1o2: V1 is not signed by the OEM SRK table" vo_lacks "srk c0 $oem_srk"
run python3 -I "$RMC" "$img_out/current/boot-image.bin" --profile "$RMP" --srk-hash "$oem_srk" --nxp-srk-hash "$nxp_srk"
check "v1o1o2: the image passes the layout check with both anchors" 0 "ok srk-hash c0/-" "ok loader-set c2/-" "rm-layout: OK, containers 3"
run python3 -I "$RMC" "$img_out/current/boot-image.bin" --profile "$RMP" --srk-hash "$oem_srk" --nxp-srk-hash "$oem_srk"
check "v1o1o2: the OEM anchor never accepts V1" 1 "FAIL nxp-srk-hash -" "rm-layout: FAIL"
# The two SRK table hashes are selected by each container's srk_set (srk-hash.py), never by
# its position: a mislabelled container fails the build before anything is signed, instead
# of hashing the wrong table. mislabel <name> <srk_set line number, 1-based> <new value>
# writes a copy of scripts/ahab with that srk_set line of boot-image.yaml changed.
mislabel() {
	local d=$TMP_ROOT/srkset-$1/scripts/ahab l n=0
	mkdir -p "$d"
	for f in "$ROOT/scripts/ahab"/*; do [ ! -f "$f" ] || cp -p "$f" "$d/"; done
	chmod -R u+w "$d"
	while IFS= read -r l; do
		if [[ "$l" =~ ^[[:space:]]+srk_set: ]]; then
			n=$((n + 1))
			[ "$n" -ne "$2" ] || l=${l%%srk_set:*}"srk_set: $3"
		fi
		printf '%s\n' "$l"
	done <"$ROOT/scripts/ahab/boot-image.yaml" >"$d/boot-image.yaml"
}
mislabel v1-oem 1 oem
run "$TMP_ROOT/srkset-v1-oem/scripts/ahab/boot-image.sh" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/srkset-v1-oem/out"
check "srk-set: V1 labelled oem (no vendor-set container) is refused before signing" nonzero \
	"no container with srk_set nxp" "no vendor SRK table hash, nothing signed"
expect "srk-set: no image is published with V1 labelled oem" nothing_published "$TMP_ROOT/srkset-v1-oem/out"
mislabel o2-nxp 3 nxp
run "$TMP_ROOT/srkset-o2-nxp/scripts/ahab/boot-image.sh" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/srkset-o2-nxp/out"
check "srk-set: O2 labelled nxp (two vendor-set tables) is refused before signing" nonzero \
	"different SRK tables" "no vendor SRK table hash, nothing signed"
expect "srk-set: no image is published with O2 labelled nxp" nothing_published "$TMP_ROOT/srkset-o2-nxp/out"
mislabel o1-nxp 2 nxp
run "$TMP_ROOT/srkset-o1-nxp/scripts/ahab/boot-image.sh" --inputs "$TMP_ROOT/in3" --out "$TMP_ROOT/srkset-o1-nxp/out"
check "srk-set: O1 labelled nxp (O1 read as a vendor table) is refused before signing" nonzero \
	"different SRK tables" "no vendor SRK table hash, nothing signed"
expect "srk-set: no image is published with O1 labelled nxp" nothing_published "$TMP_ROOT/srkset-o1-nxp/out"
# One manifest: no tracked file names the retired container manifest (the plan records the
# change and is left as written).
cm=container-manifest
retired=$(cd "$ROOT" && git grep -l "$cm.yaml" -- . ':!docs/plans/' 2>/dev/null || true)
expect "manifest: no tracked file names $cm.yaml (found: ${retired//$'\n'/ })" [ -z "$retired" ]
expect "manifest: $cm.yaml is gone" [ ! -e "$ROOT/scripts/ahab/$cm.yaml" ]

finish
