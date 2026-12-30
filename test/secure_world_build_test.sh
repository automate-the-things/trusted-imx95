#!/usr/bin/env bash
# Unit tests of scripts/secure-world-build.sh: the committed lock file checks,
# a bad lock file or argument fails naming the fault, and the work directory
# rule holds. Offline: no source, toolchain or wheel is fetched; a stub curl
# fails the first fetch, after the work directory is set up.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

sw=$ROOT/scripts/secure-world-build.sh
good=$ROOT/secure-world/bsp.lock
# The boot container description, and a copy of it whose tee.bin entry loads and
# enters at <base>: the window-logic cases below use other bases than the
# container's, and give the script a container that matches (container_for).
ctr=$ROOT/scripts/ahab/boot-image.yaml
container_for() { # <base> -> path of a copy of $ctr with the tee.bin address <base>
	local t o=$TMP_ROOT/container-$1.yaml
	t=$(<"$ctr")
	printf '%s\n' "${t//\'0x8C000000\'/\'$1\'}" >"$o"
	echo "$o"
}

run bash "$sw" --help
check "help prints the usage" 0 "usage: secure-world-build.sh"

run bash "$sw" --check-lock
check "the committed bsp.lock checks" 0 "bsp.lock OK" "lf-6.18.37-2.1.0" "TF-A lf-6.18.37-2.1.0 af9eb2c1748e" "toolchain 15.2.rel1"

# Owner ruling 1234 and docs/SPEC.md: BL31 is NXP's imx-atf, which counts as upstream TF-A.
tfa_repo=$(sed -n 's/^TFA_REPO=//p' "$good")
case "$tfa_repo" in
https://github.com/nxp-imx/imx-atf.git)
	tfa_ok=0 ;;
*) tfa_ok=1 ;;
esac
expect "bsp.lock's TFA_REPO is NXP's imx-atf (ruling 1234): $tfa_repo" test "$tfa_ok" -eq 0

# The documents agree: no tag of upstream Arm TF-A pins BL31, and the
# release criterion names imx-atf and secure-world/bsp.lock.
file_has() { local l; while IFS= read -r l || [ -n "$l" ]; do [[ "$l" == *$2* ]] && return 0; done <"$1"; return 1; }
file_lacks() { ! file_has "$@"; }
criterion_ok() { # <file>: the BL31 release criterion line names imx-atf and secure-world/bsp.lock
	local l
	while IFS= read -r l || [ -n "$l" ]; do
		[[ "$l" == "- BL31 is pinned"* && "$l" == *imx-atf* && "$l" == *"secure-world/bsp.lock"* && "$l" != *"tagged upstream"* ]] && return 0
	done <"$1"
	return 1
}
expect "docs/SPEC.md has no 'tagged upstream Arm TF-A' text" file_lacks "$ROOT/docs/SPEC.md" "tagged upstream Arm TF-A"
expect "docs/SPEC.md's BL31 release criterion names imx-atf and secure-world/bsp.lock" criterion_ok "$ROOT/docs/SPEC.md"
expect "docs/secure-world/architecture.md has no 'tagged upstream release'" file_lacks "$ROOT/docs/secure-world/architecture.md" "tagged upstream release"
expect "ROADMAP.md has no 'tagged upstream release'" file_lacks "$ROOT/ROADMAP.md" "tagged upstream release"
planted=$TMP_ROOT/planted-spec.md
# shellcheck disable=SC2016 # literal Markdown backticks
printf '%s\n' '- BL31 is pinned to a tagged upstream Arm TF-A release, imx-atf, `secure-world/bsp.lock`.' >"$planted"
expect "a planted 'tagged upstream Arm TF-A' criterion is flagged by the wording check" file_has "$planted" "tagged upstream Arm TF-A"
criterion_flagged() { ! criterion_ok "$1"; }
expect "a planted 'tagged upstream' criterion fails the criterion check" criterion_flagged "$planted"

run bash "$sw" --frobnicate
check "an unknown argument fails" nonzero "unknown argument: --frobnicate"

run bash "$sw" --jobs 0 --check-lock
check "--jobs 0 fails" nonzero "--jobs must be a positive number"

run bash "$sw" --lock "$TMP_ROOT/absent.lock" --check-lock
check "a missing lock file fails" nonzero "no such lock file"

# lockcopy <name> <edit>: prints the path of a copy of the good lock with
# each line passed through the function <edit>, which changes one pin.
lockcopy() {
	local f=$TMP_ROOT/$1.lock line
	: >"$f"
	while IFS= read -r line || [ -n "$line" ]; do
		"$2" "$line" >>"$f"
	done <"$good"
	printf '%s\n' "$f"
}
edit_unread() { [[ "$1" == TFA_COMMIT=* ]] && echo TFA_COMMIT=UNREAD || printf '%s\n' "$1"; }
edit_branch() { [[ "$1" == TFA_COMMIT=* ]] && echo TFA_COMMIT=lf_v2.14 || printf '%s\n' "$1"; }
edit_short() { [[ "$1" == OPTEE_COMMIT=* ]] && echo OPTEE_COMMIT=99f40897 || printf '%s\n' "$1"; }
edit_digest() { [[ "$1" == TOOLCHAIN_SHA256=* ]] && echo TOOLCHAIN_SHA256=abc || printf '%s\n' "$1"; }
edit_url() { [[ "$1" == FTPM_REPO=* ]] && echo FTPM_REPO=http://example.org/x.git || printf '%s\n' "$1"; }
edit_chars() { [[ "$1" == TFA_PLAT=* ]] && echo 'TFA_PLAT=imx95;true' || printf '%s\n' "$1"; }
edit_unknown() { [[ "$1" == TFA_PLAT=* ]] && printf '%s\nEXTRA_FLAG=y\n' "$1" || printf '%s\n' "$1"; }
edit_twice() { [[ "$1" == TFA_PLAT=* ]] && printf '%s\n%s\n' "$1" "$1" || printf '%s\n' "$1"; }
edit_b32missing() { [[ "$1" == BL32_BASE=* ]] || printf '%s\n' "$1"; }
edit_b32hex() { [[ "$1" == BL32_BASE=* ]] && echo BL32_BASE=8C000000 || printf '%s\n' "$1"; }
edit_b32zero() { [[ "$1" == BL32_SIZE=* ]] && echo BL32_SIZE=0x0 || printf '%s\n' "$1"; }
edit_b32align() { [[ "$1" == BL32_BASE=* ]] && echo BL32_BASE=0x8C000001 || printf '%s\n' "$1"; }
edit_b32sizealign() { [[ "$1" == BL32_SIZE=* ]] && echo BL32_SIZE=0x02000001 || printf '%s\n' "$1"; }
edit_b32wrap() { if [[ "$1" == BL32_BASE=* ]]; then echo BL32_BASE=0x7FFFFFFFFFE00000; elif [[ "$1" == BL32_SIZE=* ]]; then echo BL32_SIZE=0x00400000; else printf '%s\n' "$1"; fi; }

edit_smabove() { [[ "$1" == BL32_BASE=* ]] && echo BL32_BASE=0x8E000000 || printf '%s\n' "$1"; }
edit_smbelow() { [[ "$1" == BL32_BASE=* ]] && echo BL32_BASE=0x89E00000 || printf '%s\n' "$1"; }
edit_smlong() { [[ "$1" == BL32_SIZE=* ]] && echo BL32_SIZE=0x02200000 || printf '%s\n' "$1"; }
edit_smbasemissing() { [[ "$1" == SM_SECURE_BASE=* ]] || printf '%s\n' "$1"; }
edit_smendmissing() { [[ "$1" == SM_SECURE_END=* ]] || printf '%s\n' "$1"; }
edit_smbasehex() { [[ "$1" == SM_SECURE_BASE=* ]] && echo SM_SECURE_BASE=8A000000 || printf '%s\n' "$1"; }
edit_smendhex() { [[ "$1" == SM_SECURE_END=* ]] && echo SM_SECURE_END=0x8DFFFFFZ || printf '%s\n' "$1"; }
edit_smorder() { [[ "$1" == SM_SECURE_BASE=* ]] && echo SM_SECURE_BASE=0x8E000000 || printf '%s\n' "$1"; }
edit_smbasealign() { [[ "$1" == SM_SECURE_BASE=* ]] && echo SM_SECURE_BASE=0x8A000001 || printf '%s\n' "$1"; }
edit_smendalign() { [[ "$1" == SM_SECURE_END=* ]] && echo SM_SECURE_END=0x8DFFFFFE || printf '%s\n' "$1"; }
# Inside the SM window: the exact fit, and the lowest base with the default size.
edit_smexact() { if [[ "$1" == BL32_BASE=* ]]; then echo BL32_BASE=0x8A400000; elif [[ "$1" == BL32_SIZE=* ]]; then echo BL32_SIZE=0x03C00000; else printf '%s\n' "$1"; fi; }
edit_smlow() { [[ "$1" == BL32_BASE=* ]] && echo BL32_BASE=0x8A400000 || printf '%s\n' "$1"; }

# The lock's SM window against the System Manager's DDR EXEC grant (the reviewer's
# example: the lock's end raised to 0x8FFFFFFF with BL32 at 0x8E000000 stays inside
# the pinned window, but not inside what the System Manager grants).
edit_grantend() {
	if [[ "$1" == SM_SECURE_END=* ]]; then echo SM_SECURE_END=0x8FFFFFFF
	elif [[ "$1" == BL32_BASE=* ]]; then echo BL32_BASE=0x8E000000
	else printf '%s\n' "$1"; fi
}
# A grants file with the DDR EXEC line replaced by $2 (one line, or none when empty).
grantscopy() {
	local f=$TMP_ROOT/grants-$1.txt line
	: >"$f"
	while IFS= read -r line || [ -n "$line" ]; do
		if [[ "$line" == "DDR EXEC"* ]]; then
			[ -z "$2" ] || printf '%b\n' "$2" >>"$f"
		else
			printf '%s\n' "$line" >>"$f"
		fi
	done <"$sm_grants"
	printf '%s\n' "$f"
}

# BL32 against BL31 (default BL31 window 0x8A200000, 256 KiB). W holds the
# values a fixture overrides; lockset applies them to a lock line.
declare -A W=()
lockset() { local k=${1%%=*}; if [[ "$1" == *=* && -n "${W[$k]:-}" ]]; then echo "$k=${W[$k]}"; else printf '%s\n' "$1"; fi; }
edit_ovstart() { lockset "$1"; }
edit_ovend() { lockset "$1"; }
edit_ovcontain() { lockset "$1"; }
edit_ovdefault() { lockset "$1"; }
edit_ovadjacent() { lockset "$1"; }
edit_b31zero() { lockset "$1"; }
edit_b31wrap() { lockset "$1"; }
edit_b31outside() { lockset "$1"; }
edit_b31missing() { [[ "$1" == BL31_BASE=* ]] || printf '%s\n' "$1"; }
edit_b31moved() { lockset "$1"; }
edit_b31size() { lockset "$1"; }
edit_missing() { [[ "$1" == MSTPM_COMMIT=* ]] || printf '%s\n' "$1"; }
edit_nowheel() { [[ "$1" == PYWHEEL=* ]] || printf '%s\n' "$1"; }
edit_badwheel() { [[ "$1" == PYWHEEL=cffi* ]] && echo PYWHEEL=cffi==2.1.1 || printf '%s\n' "$1"; }
edit_shape() { [[ "$1" == TFA_PLAT=* ]] && printf '%s\nnot a pin\n' "$1" || printf '%s\n' "$1"; }
# Owner rulings 771 and 1234: the script itself refuses a TF-A source that is
# not NXP's imx-atf (an upstream Arm TF-A lock included), an imx-atf tag that
# is not a release tag or not LF_RELEASE, and an OP-TEE that is not NXP's BSP
# OP-TEE.
edit_forkrepo() { [[ "$1" == TFA_REPO=* ]] && echo TFA_REPO=https://github.com/example/atf.git || printf '%s\n' "$1"; }
edit_rctag() { [[ "$1" == TFA_TAG=* ]] && echo TFA_TAG=lf-6.18.37-rc0 || printf '%s\n' "$1"; }
edit_branchtag() { [[ "$1" == TFA_TAG=* ]] && echo TFA_TAG=master || printf '%s\n' "$1"; }
edit_uptag() { [[ "$1" == TFA_TAG=* ]] && echo TFA_TAG=v2.15.0 || printf '%s\n' "$1"; }
edit_notag() { [[ "$1" == TFA_TAG=* ]] || printf '%s\n' "$1"; }
edit_uprepo() {
	if [[ "$1" == TFA_REPO=* ]]; then echo TFA_REPO=https://git.trustedfirmware.org/TF-A/trusted-firmware-a.git
	elif [[ "$1" == TFA_TAG=* ]]; then echo TFA_TAG=v2.15.0
	else printf '%s\n' "$1"; fi
}
edit_armrepo() { [[ "$1" == TFA_REPO=* ]] && echo TFA_REPO=https://github.com/ARM-software/arm-trusted-firmware.git || printf '%s\n' "$1"; }
edit_othertag() { [[ "$1" == TFA_TAG=* ]] && echo TFA_TAG=lf-6.12.20-2.0.0 || printf '%s\n' "$1"; }
# Hosts outside the allow-list (github.com, developer.arm.com), in any URL pin.
edit_hostlook() { [[ "$1" == TOOLCHAIN_URL=* ]] && echo TOOLCHAIN_URL=https://github.com.example.net/t.tar.xz || printf '%s\n' "$1"; }
edit_hostmirror() { [[ "$1" == MSTPM_REPO=* ]] && echo MSTPM_REPO=https://gitlab.com/microsoft/ms-tpm-20-ref.git || printf '%s\n' "$1"; }
edit_hostuser() { [[ "$1" == OPTEE_REPO=* ]] && echo OPTEE_REPO=https://u@github.com/nxp-imx/imx-optee-os.git || printf '%s\n' "$1"; }
edit_hostport() { [[ "$1" == FTPM_REPO=* ]] && echo FTPM_REPO=https://github.com:8443/OP-TEE/optee_ftpm.git || printf '%s\n' "$1"; }
edit_hostbare() { [[ "$1" == META_IMX_REPO=* ]] && echo META_IMX_REPO=https://github.com || printf '%s\n' "$1"; }
edit_upoptee() { [[ "$1" == OPTEE_REPO=* ]] && echo OPTEE_REPO=https://github.com/OP-TEE/optee_os.git || printf '%s\n' "$1"; }

for c in \
	"unread|is marked UNREAD" \
	"branch|must be a 40-hex commit" \
	"short|must be a 40-hex commit" \
	"digest|must be a 64-hex SHA-256" \
	"url|must be an https URL" \
	"chars|has characters outside" \
	"unknown|unknown name EXTRA_FLAG" \
	"twice|TFA_PLAT is set twice" \
	"missing|MSTPM_COMMIT is missing" \
	"nowheel|no PYWHEEL line" \
	"badwheel|PYWHEEL must be" \
	"shape|not NAME=value" \
	"b32missing|BL32_BASE is missing" \
	"b32hex|BL32_BASE must be hex with a 0x prefix" \
	"b32zero|BL32_SIZE must be nonzero" \
	"b32align|BL32_BASE must be 2 MiB aligned" \
	"b32sizealign|BL32_SIZE must be 2 MiB aligned" \
	"b32wrap|wraps past 64 bits" \
	"smabove|is not inside the SM secure window" \
	"smbelow|is not inside the SM secure window" \
	"smlong|is not inside the SM secure window" \
	"smbasemissing|SM_SECURE_BASE is missing" \
	"smendmissing|SM_SECURE_END is missing" \
	"smbasehex|SM_SECURE_BASE must be hex with a 0x prefix" \
	"smendhex|SM_SECURE_END must be hex with a 0x prefix" \
	"smorder|SM_SECURE_BASE 0x8E000000 must be below SM_SECURE_END" \
	"smbasealign|SM_SECURE_BASE must be 2 MiB aligned" \
	"smendalign|SM_SECURE_END + 1 must be 2 MiB aligned" \
	"forkrepo|is not NXP's imx-atf" \
	"uprepo|TFA_REPO host git.trustedfirmware.org is not on the allow-list" \
	"hostlook|TOOLCHAIN_URL host github.com.example.net is not on the allow-list" \
	"hostmirror|MSTPM_REPO host gitlab.com is not on the allow-list" \
	"hostuser|OPTEE_REPO must be an https URL with a path" \
	"hostport|FTPM_REPO must be an https URL with a path" \
	"hostbare|META_IMX_REPO must be an https URL with a path" \
	"armrepo|is not NXP's imx-atf, https://github.com/nxp-imx/imx-atf.git, the only BL31 source" \
	"othertag|TFA_TAG lf-6.12.20-2.0.0 is not the BSP release LF_RELEASE lf-6.18.37-2.1.0" \
	"rctag|TFA_TAG lf-6.18.37-rc0 is not an imx-atf release tag" \
	"branchtag|TFA_TAG master is not an imx-atf release tag" \
	"uptag|TFA_TAG v2.15.0 is not an imx-atf release tag" \
	"notag|TFA_TAG is missing" \
	"upoptee|is not NXP's BSP OP-TEE"; do
	name=${c%%|*} want=${c#*|}
	f=$(lockcopy "$name" "edit_$name")
	run bash "$sw" --lock "$f" --check-lock
	check "a lock with $name fails" nonzero "$want"
done

ovmsg="overlaps the BL31 window"
# BL32 starts inside BL31 (BL31 moved to 0x8A100000, 2 MiB, so 0x8A200000 is inside it).
W=([BL31_BASE]=0x8A100000 [BL31_SIZE]=0x00200000 [BL32_BASE]=0x8A200000 [BL32_SIZE]=0x00200000)
f=$(lockcopy ovstart edit_ovstart)
run bash "$sw" --lock "$f" --check-lock
check "a BL32 window starting inside BL31 fails" nonzero "$ovmsg"
# BL32 ends inside BL31.
W=([BL31_BASE]=0x8A100000 [BL31_SIZE]=0x00200000 [BL32_BASE]=0x8A000000 [BL32_SIZE]=0x00200000)
f=$(lockcopy ovend edit_ovend)
run bash "$sw" --lock "$f" --check-lock
check "a BL32 window ending inside BL31 fails" nonzero "$ovmsg"
# BL32 contains BL31 (the case a containment-only check accepted).
W=([BL32_BASE]=0x8A000000 [BL32_SIZE]=0x04000000)
f=$(lockcopy ovcontain edit_ovcontain)
run bash "$sw" --lock "$f" --check-lock
check "a BL32 window containing BL31 fails" nonzero "$ovmsg"
# The reviewer's case: BL32_BASE 0x8A000000 with the default 32 MiB size.
W=([BL32_BASE]=0x8A000000)
f=$(lockcopy ovdefault edit_ovdefault)
run bash "$sw" --lock "$f" --check-lock
check "BL32_BASE 0x8A000000 with the default size fails" nonzero "$ovmsg"
# BL32 ending exactly at BL31_BASE does not intersect: passes.
W=([BL32_BASE]=0x8A000000 [BL32_SIZE]=0x00200000)
f=$(lockcopy ovadjacent edit_ovadjacent)
run bash "$sw" --lock "$f" --container "$(container_for 0x8A000000)" --check-lock
check "a BL32 window ending exactly at BL31_BASE passes" 0 "OK"
# The BL31 pins are validated like BL32's.
W=([BL31_SIZE]=0x0)
f=$(lockcopy b31zero edit_b31zero)
run bash "$sw" --lock "$f" --check-lock
check "BL31_SIZE zero fails" nonzero "BL31_SIZE must be nonzero"
W=([BL31_BASE]=0x7FFFFFFFFFFFF000 [BL31_SIZE]=0x00002000)
f=$(lockcopy b31wrap edit_b31wrap)
run bash "$sw" --lock "$f" --check-lock
check "a wrapping BL31 window fails" nonzero "BL31_BASE 0x7FFFFFFFFFFFF000 + BL31_SIZE 0x00002000 wraps"
W=([BL31_BASE]=0x90000000)
f=$(lockcopy b31outside edit_b31outside)
run bash "$sw" --lock "$f" --check-lock
check "a BL31 window outside the SM window fails" nonzero "BL31 window (BL31_BASE 0x90000000"
f=$(lockcopy b31missing edit_b31missing)
run bash "$sw" --lock "$f" --check-lock
check "a lock without BL31_BASE fails" nonzero "BL31_BASE is missing"
# The reviewer's case: a BL31 window that is sane, inside the SM window and clear
# of BL32, but not where the pinned TF-A links BL31 (0x8A200000). BL32 at
# 0x8A000000 (default 32 MiB) then covers the resident BL31.
bl31msg="differs from the BL31 the pinned TF-A links at"
W=([BL31_BASE]=0x8D000000 [BL32_BASE]=0x8A000000)
f=$(lockcopy b31moved edit_b31moved)
run bash "$sw" --lock "$f" --check-lock
check "BL31_BASE 0x8D000000 with BL32_BASE 0x8A000000 is refused" nonzero "$bl31msg"
W=([BL31_SIZE]=0x00200000)
f=$(lockcopy b31size edit_b31size)
run bash "$sw" --lock "$f" --check-lock
check "a BL31_SIZE other than the platform's is refused" nonzero "$bl31msg"
W=()

for c in "smexact|a BL32 window from above BL31 to the SM window end" "smlow|BL32_BASE just above BL31 with the default size"; do
	name=${c%%|*}
	f=$(lockcopy "$name" "edit_$name")
	run bash "$sw" --lock "$f" --container "$(container_for 0x8A400000)" --check-lock
	check "$name: ${c#*|} passes" 0 "OK"
done

# The boot container loads and enters tee.bin at one fixed address; a BL32_BASE
# that differs from it would send BL31 to an address where OP-TEE was not loaded.
# The committed lock and container agree (the committed lock passes above). With
# the committed container, another BL32_BASE is refused, and a container whose
# tee.bin load address or entry point is not BL32_BASE is refused.
ctrmsg="differs from the boot container's tee.bin"
f=$(lockcopy smlow edit_smlow)
run bash "$sw" --lock "$f" --check-lock
check "BL32_BASE 0x8A400000 against the committed container (tee.bin at 0x8C000000) is refused" nonzero "$ctrmsg"
ctr_t=$(<"$ctr")
printf '%s\n' "${ctr_t//\'0x8C000000\'/\'0x8A400000\'}" >"$TMP_ROOT/ctr-moved.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-moved.yaml" --check-lock
check "a container moved to 0x8A400000 against the committed lock (BL32_BASE 0x8C000000) is refused" nonzero "$ctrmsg"
printf '%s\n' "${ctr_t/entry_point: \'0x8C000000\'/entry_point: \'0x8C200000\'}" >"$TMP_ROOT/ctr-entry.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-entry.yaml" --check-lock
check "a container whose tee.bin entry point alone differs from BL32_BASE is refused" nonzero "$ctrmsg"
printf '%s\n' "${ctr_t/load_address: \'0x8C000000\'/load_address: \'0x8C200000\'}" >"$TMP_ROOT/ctr-load.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-load.yaml" --check-lock
check "a container whose tee.bin load address alone differs from BL32_BASE is refused" nonzero "$ctrmsg"
printf '%s\n' "${ctr_t//image_path: tee.bin/image_path: tee-other.bin}" >"$TMP_ROOT/ctr-notee.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-notee.yaml" --check-lock
check "a container with no tee.bin entry is refused" nonzero "0 tee.bin entries"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/no-such-container.yaml" --check-lock
check "a missing container description is refused" nonzero "cannot read the boot container description"

# The atf entry (#377 slice 3): the SPSDK shorthand at SPSDK's default, or an
# explicit bl31.bin entry whose load_address and entry_point equal BL31_BASE.
# atf_ctr <name> <load> <entry>: a copy of $ctr whose atf shorthand is an
# explicit entry at <load>/<entry>.
atf_ctr() {
	local o=$TMP_ROOT/ctr-atf-$1.yaml e
	e="- image_path: bl31.bin
          load_address: '$2'
          entry_point: '$3'
          image_type: executable
          core_id: cortex-a55"
	printf '%s\n' "${ctr_t/- atf: bl31.bin/$e}" >"$o"
	echo "$o"
}
bl31_lock=$(sed -n 's/^BL31_BASE=//p' "$good")
bl31_off=$(printf '0x%08X' $((bl31_lock + 0x1000)))
atfmsg="differs from the boot container's bl31.bin"
run bash "$sw" --lock "$good" --container "$(atf_ctr same "$bl31_lock" "$bl31_lock")" --check-lock
check "a container with an explicit bl31.bin entry at BL31_BASE passes" 0 "OK"
run bash "$sw" --lock "$good" --container "$(atf_ctr load "$bl31_off" "$bl31_lock")" --check-lock
check "a container whose bl31.bin load address differs from BL31_BASE is refused, naming both" nonzero \
	"$atfmsg" "BL31_BASE $bl31_lock" "load_address $bl31_off"
run bash "$sw" --lock "$good" --container "$(atf_ctr entry "$bl31_lock" "$bl31_off")" --check-lock
check "a container whose bl31.bin entry point alone differs from BL31_BASE is refused" nonzero \
	"$atfmsg" "entry_point $bl31_off"
printf '%s\n' "${ctr_t/- atf: bl31.bin/}" >"$TMP_ROOT/ctr-noatf.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-noatf.yaml" --check-lock
check "a container with no atf entry is refused" nonzero "0 atf (bl31.bin) entries"
printf '%s\n' "${ctr_t/- atf: bl31.bin/- atf: bl31.bin
        - atf: bl31.bin}" >"$TMP_ROOT/ctr-twoatf.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-twoatf.yaml" --check-lock
check "a container with two atf entries is refused" nonzero "2 atf (bl31.bin) entries"
printf '%s\n' "${ctr_t/- atf: bl31.bin/- atf: other.bin}" >"$TMP_ROOT/ctr-atfother.yaml"
run bash "$sw" --lock "$good" --container "$TMP_ROOT/ctr-atfother.yaml" --check-lock
check "an atf entry in a form the script does not read is refused" nonzero "in a form this script does not read"

sm_grants=$ROOT/system-manager/ap-s-grants.txt
f=$(lockcopy grantend edit_grantend)
run bash "$sw" --lock "$f" --check-lock
check "the lock's SM window raised to 0x8FFFFFFF with BL32 at 0x8E000000 fails" nonzero "differs from the System Manager's DDR EXEC grant"
run bash "$sw" --lock "$good" --grants "$sm_grants" --check-lock
check "the committed lock passes against the committed DDR EXEC grant" 0 "OK"
for c in \
	"missing|" \
	"dup|DDR EXEC, begin=0x08A000000, end=0x08DFFFFFF\nDDR EXEC, begin=0x08A000000, end=0x08DFFFFFF" \
	"junk|DDR EXEC, begin=0x08A000000" \
	"size|DDR EXEC, begin=0x08A000000, size=64M" \
	"low|DDR EXEC, begin=0x089E00000, end=0x08DFFFFFF" \
	"high|DDR EXEC, begin=0x08A000000, end=0x08FFFFFFF"; do
	name=${c%%|*}
	g=$(grantscopy "$name" "${c#*|}")
	run bash "$sw" --lock "$good" --grants "$g" --check-lock
	case $name in
	missing) want="no DDR EXEC grant line" ;;
	dup) want="2 DDR EXEC grant lines" ;;
	junk | size) want="the DDR EXEC grant is not" ;;
	*) want="differs from the System Manager's DDR EXEC grant" ;;
	esac
	check "a grants file with the DDR EXEC line '$name' fails" nonzero "$want"
done
run bash "$sw" --lock "$good" --grants "$TMP_ROOT/no-such-grants.txt" --check-lock
check "a missing grants file fails" nonzero "no such AP-S grants file"

# The host and the work directory: stubs make the host look like x86_64
# Linux with every tool, and curl fail, so a run stops at the first fetch.
stubs=$TMP_ROOT/stubs
mkdir -p "$stubs"
cat >"$stubs/uname" <<'EOF'
#!/bin/sh
case "$1" in -s) echo Linux ;; -m) echo "${STUB_ARCH:-x86_64}" ;; esac
EOF
cat >"$stubs/curl" <<'EOF'
#!/bin/sh
echo "curl: stub, offline" >&2
exit 7
EOF
for t in git make tar xz sha256sum uv; do
	command -v "$t" >/dev/null 2>&1 || printf '#!/bin/sh\nexit 0\n' >"$stubs/$t"
done
chmod +x "$stubs"/*
sp=$stubs:$PATH

w=$TMP_ROOT/w
mkdir -p "$w/work"
: >"$w/work/foreign"
run env PATH="$sp" bash "$sw" --work "$w/work" --out "$w/out" --cache "$w/cache"
check "a non-empty work directory not made by the script is refused" nonzero "is not empty and was not made by this script"
expect "the refused work directory keeps its file" test -f "$w/work/foreign"

: >"$w/afile"
run env PATH="$sp" bash "$sw" --work "$w/afile" --out "$w/out" --cache "$w/cache"
check "a work path that is a file is refused" nonzero "is not a directory"

run env PATH="$sp" STUB_ARCH=aarch64 bash "$sw" --work "$w/new" --out "$w/out" --cache "$w/cache"
check "a host other than x86_64 Linux is refused" nonzero "this host is Linux-aarch64"

run env PATH="$sp" bash "$sw" --work "$w/new" --out "$w/out" --cache "$w/cache"
check "a new work directory is made, then the offline fetch fails" nonzero "toolchain failed"
expect "the new work directory holds the marker" test -f "$w/new/.secure-world-build-work"

: >"$w/new/stale"
run env PATH="$sp" bash "$sw" --work "$w/new" --out "$w/out" --cache "$w/cache"
check "a work directory the script made is recreated" nonzero "toolchain failed"
expect "the recreated work directory lost its stale file" test ! -e "$w/new/stale"

# --- A whole offline build ----------------------------------------------------
# Full stubs: curl serves a fixture toolchain tarball, git "fetches" the pinned
# commit, uv makes a venv, and make writes the artefacts and logs its arguments.
# Nothing is fetched and no key is used.
fs=$TMP_ROOT/fullstubs
mkdir -p "$fs" "$TMP_ROOT/fix/tc/bin"
cp "$stubs/uname" "$fs/uname"
printf '#!/bin/sh\necho "aarch64-none-linux-gnu-gcc (stub) 15.2.rel1"\n' >"$TMP_ROOT/fix/tc/bin/aarch64-none-linux-gnu-gcc"
chmod +x "$TMP_ROOT/fix/tc/bin/aarch64-none-linux-gnu-gcc"
tar -C "$TMP_ROOT/fix" -cJf "$TMP_ROOT/fix/toolchain.tar.xz" tc
tcsum=$(sha256sum "$TMP_ROOT/fix/toolchain.tar.xz" | cut -d' ' -f1)

cat >"$fs/curl" <<'EOF'
#!/bin/bash
out=
while [ $# -gt 0 ]; do
	case "$1" in -o) out=$2; shift 2 ;; *) shift ;; esac
done
cp "$STUB_TARBALL" "$out"
EOF
cat >"$fs/git" <<'EOF'
#!/bin/bash
dir=
while [ $# -gt 0 ]; do
	case "$1" in -C) dir=$2; shift 2 ;; -c) shift 2 ;; *) break ;; esac
done
cmd=$1
shift
case "$cmd" in
init) mkdir -p "${!#}" ;;
fetch)
	# A tag fetch moves FETCH_HEAD to the tag's commit: the pinned one, or
	# another when STUB_TAG_MOVED is set.
	case "${!#}" in
	refs/tags/*) echo "${!#}" >"$dir/.stubtag"; [ -z "${STUB_TAG_MOVED:-}" ] || echo 1111111111111111111111111111111111111111 >"$dir/.stubhead" ;;
	*)
		echo "${!#}" >"$dir/.stubhead"
		# The imx-atf lines the docs cite, at their lines (platform.mk:63-64,
		# platform_def.h:33-34); STUB_CITE_SIZE changes one, STUB_CITE_SHIFT
		# moves platform_def.h's up a line.
		if [ "${dir##*/}" = tfa ]; then
			p=$dir/plat/imx/imx9/imx95
			mkdir -p "$p/include"
			{ for i in $(seq 62); do echo "# $i"; done; printf 'BL32_BASE\t\t?=\t0x8C000000\nBL32_SIZE ?= %s\n$(eval $(call add_define,BL32_BASE))\n' "${STUB_CITE_SIZE:-0x02000000}"; } >"$p/platform.mk"
			{ for i in $(seq $((32 - ${STUB_CITE_SHIFT:-0}))); do echo "/* $i */"; done; printf '#define BL31_BASE\t\t\tU(0x8A200000)\n#define BL31_LIMIT\t\t\tU(0x8A240000)\n'; } >"$p/include/platform_def.h"
		elif [ "${dir##*/}" = optee ]; then
			# The flavour's register header the optee-board line reads.
			mkdir -p "$dir/core/arch/arm/plat-imx/registers"
			printf '#define UART1_BASE\t\t0x44380000\n' >"$dir/core/arch/arm/plat-imx/registers/imx95.h"
		fi ;;
	esac ;;
checkout) ;;
rev-parse)
	if [ "${STUB_GIT_BAD:-}" = "${dir##*/}" ]; then echo 0000000000000000000000000000000000000000; else cat "$dir/.stubhead"; fi ;;
log) echo 1788777083 ;;
esac
EOF
cat >"$fs/uv" <<'EOF'
#!/bin/bash
[ "$1" != venv ] || mkdir -p "${!#}/bin"
exit 0
EOF
# The build runs make under env -i, so the stub reads its settings from
# make.env beside it (written by fullrun) and logs the names it was given.
cat >"$fs/make" <<'EOF'
#!/bin/bash
envnames=$(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' | sort -u | tr '\n' ' ')
# shellcheck disable=SC1091
. "${0%/*}/make.env"
# make -p -n (the BL31 posture gate, #377 slice 2): logged apart from the build
# calls; prints a make database whose Variables section holds every NAME=value
# argument as a command-line variable, the pinned tree's stack protector default
# (none), then STUB_TFA_DB_SET (NAME=value ...), which replaces a value.
if [[ " $* " == *" -p -n "* ]]; then
	echo "$*" >>"$STUB_LOG.db"
	echo "$envnames" >>"$STUB_LOG.env"
	declare -A dbv=([ENABLE_STACK_PROTECTOR]=none)
	for a in "$@" ${STUB_TFA_DB_SET:-}; do
		[[ "$a" =~ ^[A-Z_][A-Z0-9_]*= ]] && dbv[${a%%=*}]=${a#*=}
	done
	printf '# GNU Make 4.3\n\n# Make data base, printed on Thu Jan  1 00:00:00 1970\n\n# Variables\n\n'
	for a in "${!dbv[@]}"; do printf '# command line\n%s = %s\n' "$a" "${dbv[$a]}"; done
	printf '\n# Files\n\n# finished make data base\n'
	exit 0
fi
echo "$*" >>"$STUB_LOG"
echo "$envnames" >>"$STUB_LOG.env"
args=("$@")
# conf_mk <O dir>: the conf.mk fixture OP-TEE generates: every CFG_ argument
# (the last wins), CFG_TEE_CORE_EMBED_INTERNAL_TESTS following
# CFG_ENABLE_EMBEDDED_TESTS as mk/config.mk does, then STUB_CONF_SET
# (NAME=value ...), which stands for a platform default that overrides them.
conf_mk() {
	local a emb= rpmb=n tzs= tzz=
	mkdir -p "$1"
	{
		echo "# auto-generated TEE configuration file"
		# mk/config.mk sets both to n by default; STUB_CONF_DROP names one to leave out.
		for a in CFG_RPMB_WRITE_KEY CFG_RPMB_TESTKEY; do
			[ "$a" = "${STUB_CONF_DROP:-}" ] || echo "$a=n"
		done
		for a in "${args[@]}"; do
			[[ "$a" == CFG_*=* ]] || continue
			echo "$a"
			[[ "$a" == CFG_ENABLE_EMBEDDED_TESTS=* ]] && emb=${a#*=}
			[[ "$a" == CFG_RPMB_FS=* ]] && rpmb=${a#*=}
		done
		[ -z "$emb" ] || echo "CFG_TEE_CORE_EMBED_INTERNAL_TESTS=$emb"
		# mk/config.mk: CFG_REE_FS_INTEGRITY_RPMB ?= $(CFG_RPMB_FS)
		echo "CFG_REE_FS_INTEGRITY_RPMB=$rpmb"
		# The mx95evk board values, the shared memory right after the TZDRAM
		# window as plat-imx/conf.mk derives it, written as a sum.
		echo "CFG_DDR_SIZE=0x80000000"
		echo "CFG_UART_BASE=UART1_BASE"
		for a in "${args[@]}"; do
			[[ "$a" == CFG_TZDRAM_START=* ]] && tzs=${a#*=}
			[[ "$a" == CFG_TZDRAM_SIZE=* ]] && tzz=${a#*=}
		done
		echo "CFG_SHMEM_START=($tzs + $tzz)"
		echo "CFG_SHMEM_SIZE=0x00200000"
		for a in ${STUB_CONF_SET:-}; do echo "$a"; done
	} >"$1/conf.mk"
}
dir= o= bb= plat= target=
while [ $# -gt 0 ]; do
	case "$1" in
	-C) dir=$2; shift 2; continue ;;
	O=*) o=${1#O=} ;;
	BUILD_BASE=*) bb=${1#BUILD_BASE=} ;;
	PLAT=*) plat=${1#PLAT=} ;;
	-j* | *=*) ;;
	*) target=$1 ;;
	esac
	shift
done
key=${dir##*/}
[ "$key" = optee ] && [ "$target" = ta_dev_kit ] && key=optee-devkit
[ "${STUB_MAKE_FAIL:-}" != "$key" ] || { echo "make: *** $key stub failure" >&2; exit 2; }
case "$key" in
tfa) mkdir -p "$bb/$plat/release" && echo bl31 >"$bb/$plat/release/bl31.bin" ;;
ftpm) mkdir -p "$o" && echo ta >"$o/bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf" ;;
optee-devkit) conf_mk "$o" ;;
optee) conf_mk "$o" && mkdir -p "$o/core" && echo "tee${STUB_DIFF_TEE:+$([[ "$o" == */build-2/* ]] && echo -2)}" >"$o/core/tee-raw.bin" ;;
esac
EOF
cat >"$fs/cp" <<'EOF'
#!/bin/bash
/bin/cp "$@"
last=${!#}
if [ -n "${STUB_CORRUPT_CP:-}" ] && [[ "$last" == */stage/bl31.bin ]]; then echo corrupt >>"$last"; fi
EOF
# bash: logs its arguments when STUB_BASH_LOG is set, then runs the real bash, so
# the test can see how the driver starts its two --single children.
cat >"$fs/bash" <<'EOF'
#!/bin/bash
[ -z "${STUB_BASH_LOG:-}" ] || echo "$*" >>"$STUB_BASH_LOG"
exec /bin/bash "$@"
EOF
chmod +x "$fs"/*
fp=$fs:$PATH

edit_tcsum() { [[ "$1" == TOOLCHAIN_SHA256=* ]] && echo "TOOLCHAIN_SHA256=$tcsum" || printf '%s\n' "$1"; }
edit_badtcsum() { [[ "$1" == TOOLCHAIN_SHA256=* ]] && echo "TOOLCHAIN_SHA256=$(printf '0%.0s' {1..64})" || printf '%s\n' "$1"; }
oklock=$(lockcopy oklock edit_tcsum)
badlock=$(lockcopy badtclock edit_badtcsum)

# fullrun <name> <lock> [VAR=value...]: one stubbed build in its own directories.
fullrun() {
	local n=$1 l=$2
	shift 2
	mkdir -p "$TMP_ROOT/$n"
	: >"$TMP_ROOT/$n/make.log"
	: >"$TMP_ROOT/$n/make.log.env"
	: >"$TMP_ROOT/$n/make.log.db"
	: >"$TMP_ROOT/$n/bash.log"
	{
		printf 'STUB_LOG=%q\n' "$TMP_ROOT/$n/make.log"
		local a
		for a in "$@"; do
			case "$a" in STUB_MAKE_FAIL=* | STUB_DIFF_TEE=* | STUB_CONF_SET=* | STUB_CONF_DROP=* | STUB_TFA_DB_SET=*) printf '%s=%q\n' "${a%%=*}" "${a#*=}" ;; esac
		done
	} >"$fs/make.env"
	run env PATH="$fp" STUB_TARBALL="$TMP_ROOT/fix/toolchain.tar.xz" STUB_LOG="$TMP_ROOT/$n/make.log" \
		STUB_BASH_LOG="$TMP_ROOT/$n/bash.log" PLATFORM_IMAGE_DIR="$TMP_ROOT/pi-none" "$@" \
		bash "$sw" --lock "$l" ${FR_GRANTS:+--grants "$FR_GRANTS"} ${FR_CONTAINER:+--container "$FR_CONTAINER"} --work "$TMP_ROOT/$n/work" --out "$TMP_ROOT/$n/out" --cache "$TMP_ROOT/$n/cache"
}
nothing_published() { [ ! -e "$TMP_ROOT/$1/out/SHA256SUMS" ] && [ ! -e "$TMP_ROOT/$1/out/bl31.bin" ] && [ ! -e "$TMP_ROOT/$1/out/tee.bin" ]; }

fullrun ok "$oklock"
check "an offline build reaches publication" 0 "secure-world-build: OK" "bl31.bin" "tee.bin"
check "the build prints the imx-atf tag peel and cites lines" 0 \
	"imx-atf: tag lf-6.18.37-2.1.0 peels to af9eb2c1748ee3abc0ead7dc76e462f50c573036" \
	"imx-atf cites: OK (platform.mk:63-64 BL32_BASE 0x8C000000 BL32_SIZE 0x02000000, platform_def.h:33-34 BL31 0x8A200000 to 0x8A240000)"
expect "the artefacts are published" test -s "$TMP_ROOT/ok/out/bl31.bin" -a -s "$TMP_ROOT/ok/out/tee.bin" -a -s "$TMP_ROOT/ok/out/build-info.txt"
sums_verify() { (cd "$1" && sha256sum -c --quiet SHA256SUMS); }
expect "the published SHA256SUMS verifies" sums_verify "$TMP_ROOT/ok/out"
tee_records=$(while IFS= read -r l; do case "$l" in "tee-sha256:"*) echo "$l" ;; esac; done <"$TMP_ROOT/ok/out/build-info.txt")
expect "build-info.txt has one tee-sha256: line, the digest of the published tee.bin" \
	[ "$tee_records" = "tee-sha256: $(sha256sum <"$TMP_ROOT/ok/out/tee.bin" | cut -d' ' -f1)" ]

mlog=$(<"$TMP_ROOT/ok/make.log")
optee_line=$(printf '%s\n' "$mlog" | while IFS= read -r l; do [[ "$l" == *"/optee "* && "$l" == *" all" ]] && echo "$l"; done || true)
ftpm_line=$(printf '%s\n' "$mlog" | while IFS= read -r l; do [[ "$l" == *"/ftpm "* ]] && echo "$l"; done || true)
devkit_line=$(printf '%s\n' "$mlog" | while IFS= read -r l; do [[ "$l" == *ta_dev_kit* ]] && echo "$l"; done || true)
has() { [[ "$1" == *"$2"* ]]; }
expect "OP-TEE rejects REE FS TAs" has "$optee_line" "CFG_REE_FS_TA=n"
expect "the dev kit build rejects REE FS TAs too" has "$devkit_line" "CFG_REE_FS_TA=n"
# every OP-TEE make invocation (dev kit and image) carries CFG_REE_FS_TA=n
all_optee_reject_reefs() {
	local l n=0
	while IFS= read -r l; do
		[[ "$l" == *"/optee "* ]] || continue
		n=$((n + 1))
		[[ "$l" == *" CFG_REE_FS_TA=n "* && "$l" != *CFG_REE_FS_TA=y* ]] || return 1
	done <<<"$1"
	[ "$n" -ge 2 ]
}
expect "every OP-TEE make call sets CFG_REE_FS_TA=n" all_optee_reject_reefs "$mlog"
# without REE FS TAs the secure storage TA management PTA does not link
all_optee_no_secstor_pta() {
	local l n=0
	while IFS= read -r l; do
		[[ "$l" == *"/optee "* ]] || continue
		n=$((n + 1))
		[[ "$l" == *" CFG_SECSTOR_TA_MGMT_PTA=n "* && "$l" != *CFG_SECSTOR_TA_MGMT_PTA=y* ]] || return 1
	done <<<"$1"
	[ "$n" -ge 2 ]
}
expect "every OP-TEE make call sets CFG_SECSTOR_TA_MGMT_PTA=n" all_optee_no_secstor_pta "$mlog"
expect "early TAs are on" has "$optee_line" "CFG_EARLY_TA=y"
expect "the fTPM TA is an early TA" has "$optee_line" "EARLY_TA_PATHS=$TMP_ROOT/ok/work/build-1/build/ftpm/bc50d971-d4c9-42c4-82cb-343fb7f37896.stripped.elf"
expect "the PKCS#11 TA is an early TA" has "$optee_line" "CFG_IN_TREE_EARLY_TAS=pkcs11/fd02c9da-306c-48c7-a49c-bbd827ae86ee"
expect "the fTPM TA keeps its NV in REE FS storage" has "$ftpm_line" "CFG_FTPM_TA_TEE_STORAGE_ID=TEE_STORAGE_PRIVATE_REE"
expect "PKCS#11 is built" has "$optee_line" "CFG_PKCS11_TA=y"
# (e) every OP-TEE make call (dev kit and image, both builds) carries the
# hardening flags, and none carries the opposite value.
all_optee_hardened() {
	local l f n=0
	while IFS= read -r l; do
		[[ "$l" == *"/optee "* ]] || continue
		n=$((n + 1))
		for f in CFG_TEE_CORE_DEBUG=n CFG_CORE_ASLR=y CFG_CORE_STACK_PROTECTOR_STRONG=y CFG_TA_STACK_PROTECTOR_STRONG=y \
			CFG_ENABLE_EMBEDDED_TESTS=n CFG_WITH_SOFTWARE_PRNG=y CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n; do
			[[ " $l " == *" $f "* ]] || return 1
		done
		[[ "$l" != *CFG_TEE_CORE_DEBUG=y* && "$l" != *CFG_CORE_ASLR=n* ]] || return 1
		[[ "$l" != *CFG_ENABLE_EMBEDDED_TESTS=y* ]] || return 1
	done <<<"$1"
	[ "$n" -ge 4 ]
}
expect "every OP-TEE make call sets debug off, ASLR and the stack protector" all_optee_hardened "$mlog"
not_hardened() { ! all_optee_hardened "$1"; }
expect "a make log without CFG_CORE_ASLR=y fails the hardening check" not_hardened "${mlog//CFG_CORE_ASLR=y/}"
expect "a make log with CFG_ENABLE_EMBEDDED_TESTS=y fails the hardening check" not_hardened \
	"${mlog//CFG_ENABLE_EMBEDDED_TESTS=n/CFG_ENABLE_EMBEDDED_TESTS=y}"
expect "build-info records the OP-TEE hardening" has "$(<"$TMP_ROOT/ok/out/build-info.txt")" \
	"optee-hardening: CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_TEE_CORE_DEBUG=n CFG_CORE_ASLR=y CFG_CORE_STACK_PROTECTOR_STRONG=y CFG_TA_STACK_PROTECTOR_STRONG=y CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y (ELE-seeded)"
# CFG_INSECURE follows the NV selection: without RPMB the pinned OP-TEE's REE
# FS has no rollback counter (core/kernel/nv_counter.c) and opens or commits
# no object unless CFG_INSECURE=y (core/tee/tee_ree_fs.c), so the default
# reefs build is y; rpmb is n.
# optee_insecure <make log> <y|n>: every OP-TEE make call's last CFG_INSECURE
# word, the one make keeps, is the value.
optee_insecure() {
	local l w got n=0
	while IFS= read -r l; do
		[[ "$l" == *"/optee "* ]] || continue
		n=$((n + 1))
		got=
		for w in $l; do [[ "$w" == CFG_INSECURE=* ]] && got=${w#*=}; done
		[ "$got" = "$2" ] || return 1
	done <<<"$1"
	[ "$n" -ge 4 ]
}
expect "reefs: every OP-TEE make call ends with CFG_INSECURE=y, so the REE FS opens and commits objects" \
	optee_insecure "$mlog" y
not_insecure() { ! optee_insecure "$1" y; }
expect "a reefs make log with CFG_INSECURE=n fails the reefs check" not_insecure "${mlog//CFG_INSECURE=y/CFG_INSECURE=n}"

# (f) the production gate (#306) reads the conf.mk OP-TEE generated. Passing:
# the fixtures of a good build show no test code and the NV selection's
# storage flags (reefs: CFG_INSECURE=y, no RPMB integrity), and the build says
# it checked them.
check "the build checks the generated OP-TEE conf.mk" 0 \
	"secure-world-build: optee conf.mk: CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_REE_FS=y CFG_RPMB_FS=n CFG_RPMB_WRITE_KEY=n CFG_RPMB_TESTKEY=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y"
conf_has() { local c=$1 f; shift; for f in "$@"; do file_has "$c" "$f" || return 1; done; }
for c in optee optee-devkit; do
	expect "the passing $c conf.mk fixture is production with the reefs storage" conf_has "$TMP_ROOT/ok/work/build-1/build/$c/conf.mk" \
		CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y \
		CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n
done
# Failing: a conf.mk in which a platform default turned one back on.
for c in CFG_ENABLE_EMBEDDED_TESTS=y CFG_TEE_CORE_EMBED_INTERNAL_TESTS=y CFG_TA_MBEDTLS_SELF_TEST=y \
	CFG_IMX_ELE_ECC_DRV=y CFG_IMX_ELE_RSA_DRV=y; do
	n=conf-${c%%=*}
	fullrun "$n" "$oklock" STUB_CONF_SET="$c"
	check "a conf.mk with $c fails the build" nonzero "$c, a production OP-TEE needs ${c%=y}=n" "nothing published"
	expect "a conf.mk with $c publishes nothing" nothing_published "$n"
done
for d in CFG_IMX_ELE_ECC_DRV CFG_IMX_ELE_RSA_DRV; do
	fullrun "conf-unset-$d" "$oklock" STUB_CONF_SET="$d="
	check "a conf.mk with no value for $d fails the build" nonzero \
		"$d=<unset>, a production OP-TEE needs $d=n" "nothing published"
	expect "a conf.mk with no value for $d publishes nothing" nothing_published "conf-unset-$d"
done
# conf_refused <name> <selection> <conf.mk words> <message>: refused, nothing published.
conf_refused() {
	fullrun "$1" "$oklock" TRUSTED_IMX95_FTPM_NV="$2" STUB_CONF_SET="$3"
	check "$2: a conf.mk with $3 fails the build" nonzero "$4" "nothing published"
	expect "$2: a conf.mk with $3 publishes nothing" nothing_published "$1"
}
conf_refused conf-reefs-secure reefs CFG_INSECURE=n \
	"CFG_INSECURE=n, the reefs NV storage needs CFG_INSECURE=y"
conf_refused conf-reefs-rpmbint reefs CFG_REE_FS_INTEGRITY_RPMB=y \
	"CFG_REE_FS_INTEGRITY_RPMB=y, the reefs NV storage needs CFG_REE_FS_INTEGRITY_RPMB=n"
conf_refused conf-unset reefs CFG_INSECURE= \
	"CFG_INSECURE=<unset>, the reefs NV storage needs CFG_INSECURE=y"
for d in CFG_RPMB_WRITE_KEY CFG_RPMB_TESTKEY; do
	for v in reefs rpmb; do
		conf_refused "conf-$v-$d" "$v" "$d=y" "$d=y, the $v NV storage needs $d=n"
	done
	fullrun "conf-drop-$d" "$oklock" STUB_CONF_DROP="$d"
	check "a conf.mk without $d fails the build" nonzero "$d=<unset>, the reefs NV storage needs $d=n" "nothing published"
	expect "a conf.mk without $d publishes nothing" nothing_published "conf-drop-$d"
done
conf_refused conf-rpmb-insecure rpmb CFG_INSECURE=y \
	"CFG_INSECURE=y, the rpmb NV storage needs CFG_INSECURE=n"
conf_refused conf-rpmb-noint rpmb CFG_REE_FS_INTEGRITY_RPMB=n \
	"CFG_REE_FS_INTEGRITY_RPMB=n, the rpmb NV storage needs CFG_REE_FS_INTEGRITY_RPMB=y"

# OP-TEE's effective window (#377 slice 3): conf.mk's TZDRAM is the lock's BL32
# window, as numbers. The values come from the lock at run time.
tz_base=$(sed -n 's/^BL32_BASE=//p' "$oklock")
tz_size=$(sed -n 's/^BL32_SIZE=//p' "$oklock")
tz_base_off=$(printf '0x%08X' $((tz_base + 0x200000)))
tz_size_off=$(printf '0x%08X' $((tz_size - 0x200000)))
conf_refused conf-tz-start reefs "CFG_TZDRAM_START=$tz_base_off" \
	"CFG_TZDRAM_START=$tz_base_off differs from the lock's BL32_BASE $tz_base"
conf_refused conf-tz-size reefs "CFG_TZDRAM_SIZE=$tz_size_off" \
	"CFG_TZDRAM_SIZE=$tz_size_off differs from the lock's BL32_SIZE $tz_size"
conf_refused conf-tz-unset reefs "CFG_TZDRAM_START=" \
	"CFG_TZDRAM_START=<unset> is not a number"
conf_refused conf-tz-word reefs "CFG_TZDRAM_SIZE=SZ_32M" \
	"CFG_TZDRAM_SIZE=SZ_32M is not a number"
fullrun conf-tz-dec "$oklock" STUB_CONF_SET="CFG_TZDRAM_START=$((tz_base)) CFG_TZDRAM_SIZE=$((tz_size))"
check "a conf.mk giving the lock's window in decimal builds and publishes" 0 "secure-world-build: OK"

# The optee-board line (#377 slice 3): conf.mk's DDR size, the console UART
# base from the register header and the shared memory worked out from the sum.
oplat=$(sed -n 's/^OPTEE_PLATFORM=//p' "$oklock")
shm_end=$(printf '0x%08X-0x%08X' $((tz_base + tz_size)) $((tz_base + tz_size + 0x00200000 - 1)))
board_line() { local l; while IFS= read -r l; do [[ "$l" == "optee-board: "* ]] && echo "$l"; done <"$1"; }
expect "build-info records the board tee.bin was built for" [ "$(board_line "$TMP_ROOT/ok/out/build-info.txt")" = \
	"optee-board: PLATFORM=$oplat ddr-size=0x80000000 console-uart=0x44380000 nsec-shm=$shm_end (console-uart from UART1_BASE in core/arch/arm/plat-imx/registers/imx95.h)" ]
expect "build-info keeps the lock line check_sw_build reads" has "$(<"$TMP_ROOT/ok/out/build-info.txt")" "lock: "
fullrun board-num "$oklock" STUB_CONF_SET="CFG_UART_BASE=0x44380000 CFG_SHMEM_START=$((tz_base + tz_size))"
check "a conf.mk giving the board values as plain numbers builds" 0 "secure-world-build: OK"
expect "plain numbers: the line names conf.mk as the UART's source" [ "$(board_line "$TMP_ROOT/board-num/out/build-info.txt")" = \
	"optee-board: PLATFORM=$oplat ddr-size=0x80000000 console-uart=0x44380000 nsec-shm=$shm_end (console-uart from conf.mk)" ]
fullrun board-unread "$oklock" STUB_CONF_SET="CFG_DDR_SIZE= CFG_UART_BASE=UART9_BASE CFG_SHMEM_SIZE=SZ_2M"
check "board values this script cannot read do not stop the build" 0 "secure-world-build: OK"
expect "values this script cannot read are written as unread" [ "$(board_line "$TMP_ROOT/board-unread/out/build-info.txt")" = \
	"optee-board: PLATFORM=$oplat ddr-size=unread console-uart=unread nsec-shm=unread (console-uart from UART9_BASE)" ]

# The event-log selection line of the inc, with the log off and as committed.
ev_off='TRUSTED_IMX95_OPTEE_EVENT_LOG = "off"'
ev_on='TRUSTED_IMX95_OPTEE_EVENT_LOG = "on"'
# The hardening set and the gate's flags are the platform image's
# (TRUSTED_IMX95_OPTEE_HARDENING and TRUSTED_IMX95_OPTEE_CONF_REQUIRED of
# optee-ftpm-flags.inc, which optee-os and optee-os-tadevkit require), not a
# copy in the script: the build runs from a copy of the repository whose inc is
# edited, and follows it.
# inc_run <name> <from> <to> [VAR=value...]: fullrun of a repository copy with
# from -> to in the inc, with the event log selected off when INC_EVENT_LOG=off.
inc_run() {
	local n=$1 r=$TMP_ROOT/$1.repo l swsave=$sw inc
	mkdir -p "$r"
	cp -R "$ROOT/scripts" "$ROOT/platform-image" "$ROOT/system-manager" "$ROOT/secure-world" "$r/"
	inc=$r/platform-image/recipes-security/optee/optee-ftpm-flags.inc
	: >"$inc.new"
	while IFS= read -r l || [ -n "$l" ]; do
		if [ "$l" = "$ev_on" ] && [ "${INC_EVENT_LOG:-}" = off ]; then l=$ev_off; fi
		printf '%s\n' "${l//"$2"/"$3"}" >>"$inc.new"
	done <"$inc"
	if cmp -s "$inc" "$inc.new"; then
		RC=99 OUT="inc_run: '$2' is not in optee-ftpm-flags.inc"
		return 0
	fi
	mv "$inc.new" "$inc"
	sw=$r/scripts/secure-world-build.sh
	fullrun "$n" "$oklock" "${@:4}"
	sw=$swsave
}
hend='CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y"'
inc_run inc-extra "$hend" "${hend%\"} CFG_CORE_PAUTH=y\""
check "a flag added to the inc's hardening set builds and publishes" 0 "secure-world-build: OK"
inc_log=
[ ! -f "$TMP_ROOT/inc-extra/make.log" ] || inc_log=$(<"$TMP_ROOT/inc-extra/make.log")
inc_os=$(printf '%s\n' "$inc_log" | while IFS= read -r l; do [[ "$l" == *"/optee "* && "$l" == *" all"* ]] && echo "$l"; done | head -n 1 || true)
inc_kit=$(printf '%s\n' "$inc_log" | while IFS= read -r l; do [[ "$l" == *ta_dev_kit* ]] && echo "$l"; done | head -n 1 || true)
expect "OP-TEE OS takes the inc's hardening set" has "$inc_os" " CFG_TA_STACK_PROTECTOR_STRONG=y CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y CFG_CORE_PAUTH=y "
expect "the TA dev kit takes the inc's hardening set" has "$inc_kit" " CFG_TA_STACK_PROTECTOR_STRONG=y CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y CFG_CORE_PAUTH=y "
inc_info=
[ ! -f "$TMP_ROOT/inc-extra/out/build-info.txt" ] || inc_info=$(<"$TMP_ROOT/inc-extra/out/build-info.txt")
expect "build-info records the inc's hardening set" has "$inc_info" \
	"CFG_WITH_SOFTWARE_PRNG=y CFG_CORE_PAUTH=y (ELE-seeded)"
# CFG_INSECURE is the NV selection's, never the shared sets': a hardening set or
# gate that carries it, or a selection whose flag set or conf.mk set has the
# wrong value, stops the build.
for v in n y; do
	inc_run "inc-insecure-$v" "$hend" "${hend%\"} CFG_INSECURE=$v\""
	check "an inc hardening set carrying CFG_INSECURE=$v fails the build" nonzero \
		"TRUSTED_IMX95_OPTEE_HARDENING must not carry CFG_INSECURE"
	expect "an inc hardening set carrying CFG_INSECURE=$v publishes nothing" nothing_published "inc-insecure-$v"
done
inc_run inc-gate-insecure 'CFG_TA_MBEDTLS_SELF_TEST=n"' 'CFG_TA_MBEDTLS_SELF_TEST=n CFG_INSECURE=n"'
check "an inc gate carrying CFG_INSECURE fails the build" nonzero \
	"TRUSTED_IMX95_OPTEE_CONF_REQUIRED must not carry CFG_INSECURE"
expect "an inc gate carrying CFG_INSECURE publishes nothing" nothing_published inc-gate-insecure
inc_run inc-reefs-secure 'CFG_RPMB_FS=n CFG_INSECURE=y"' 'CFG_RPMB_FS=n CFG_INSECURE=n"'
check "a reefs flag set with CFG_INSECURE=n, whose REE FS refuses every object, fails the build" nonzero \
	"the reefs flag set must carry CFG_INSECURE=y"
expect "a reefs flag set with CFG_INSECURE=n publishes nothing" nothing_published inc-reefs-secure
inc_run inc-rpmb-insecure 'CFG_RPMB_TESTKEY=n CFG_INSECURE=n"' 'CFG_RPMB_TESTKEY=n CFG_INSECURE=y"' TRUSTED_IMX95_FTPM_NV=rpmb
check "an rpmb flag set with CFG_INSECURE=y fails the build" nonzero \
	"the rpmb flag set must carry CFG_INSECURE=n"
expect "an rpmb flag set with CFG_INSECURE=y publishes nothing" nothing_published inc-rpmb-insecure
inc_run inc-reefs-conf 'CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=y"' 'CFG_REE_FS_INTEGRITY_RPMB=n CFG_INSECURE=n"'
check "a reefs conf.mk set that disagrees with its flag set fails the build" nonzero \
	"TRUSTED_IMX95_FTPM_NV_CONF[reefs] must require CFG_INSECURE=y"
expect "a reefs conf.mk set that disagrees with its flag set publishes nothing" nothing_published inc-reefs-conf
inc_run inc-tests "$hend" 'CFG_ENABLE_EMBEDDED_TESTS=y CFG_TA_MBEDTLS_SELF_TEST=n CFG_WITH_SOFTWARE_PRNG=y"'
check "an inc hardening set with embedded tests fails the build" nonzero \
	"TRUSTED_IMX95_OPTEE_HARDENING must carry CFG_ENABLE_EMBEDDED_TESTS=n"
# The mbedTLS self-test (#315) is off in both sets as well.
inc_run inc-selftest "$hend" 'CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=y CFG_WITH_SOFTWARE_PRNG=y"'
check "an inc hardening set with the mbedTLS self-test fails the build" nonzero \
	"TRUSTED_IMX95_OPTEE_HARDENING must carry CFG_TA_MBEDTLS_SELF_TEST=n"
expect "an inc hardening set with the mbedTLS self-test publishes nothing" nothing_published inc-selftest
inc_run inc-gate-selftest 'CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n"' 'CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n"'
check "an inc gate without CFG_TA_MBEDTLS_SELF_TEST=n fails the build" nonzero \
	"TRUSTED_IMX95_OPTEE_CONF_REQUIRED must carry CFG_TA_MBEDTLS_SELF_TEST=n"
expect "an inc gate without CFG_TA_MBEDTLS_SELF_TEST=n publishes nothing" nothing_published inc-gate-selftest
inc_run inc-gate 'CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n"' 'CFG_ENABLE_EMBEDDED_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n"'
check "an inc gate without CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n fails the build" nonzero \
	"TRUSTED_IMX95_OPTEE_CONF_REQUIRED must carry CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n"
expect "an inc gate without CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n publishes nothing" nothing_published inc-gate
# The enclave ECC and RSA drivers are off in both sets as well.
nv_inc=$ROOT/platform-image/recipes-security/optee/optee-ftpm-flags.inc
for d in CFG_IMX_ELE_ECC_DRV CFG_IMX_ELE_RSA_DRV; do
	for v in HARDENING CONF_REQUIRED; do
		l=$(sed -n "s/^TRUSTED_IMX95_OPTEE_$v = //p" "$nv_inc")
		inc_run "inc-$v-no-$d" "$l" "${l/"$d=n "/}"
		check "an inc $v set without $d=n fails the build" nonzero \
			"TRUSTED_IMX95_OPTEE_$v must carry $d=n"
		expect "an inc $v set without $d=n publishes nothing" nothing_published "inc-$v-no-$d"
		inc_run "inc-$v-on-$d" "$l" "${l/"$d=n "/"$d=y "}"
		check "an inc $v set with $d=y fails the build" nonzero \
			"TRUSTED_IMX95_OPTEE_$v must carry $d=n"
		expect "an inc $v set with $d=y publishes nothing" nothing_published "inc-$v-on-$d"
	done
done
expect "build-info records the vendor make environment" has "$(<"$TMP_ROOT/ok/out/build-info.txt")" \
	"vendor-make-env: env -i PATH=<work>/venv/bin:/usr/local/bin:/usr/bin:/bin HOME=<work>/home LC_ALL=C TZ=UTC SOURCE_DATE_EPOCH"

# (d) the vendor makes run under env -i: a caller's CFLAGS, MAKEFLAGS, CC,
# CROSS_COMPILE or LD_PRELOAD-free junk never reaches make. The stub logs the
# names of the variables it was started with (bash adds PWD, SHLVL, _).
fullrun leak "$oklock" CFLAGS=-O0 MAKEFLAGS=-k CC=/leaked-by-caller/cc CROSS_COMPILE=/leaked-by-caller/ LEAKME=1
check "a build with CFLAGS, MAKEFLAGS and CC in the environment still builds" 0 "secure-world-build: OK"
only_allowed_env() {
	local l n=0
	while IFS= read -r l; do
		n=$((n + 1))
		[ "$l" = "HOME LC_ALL OLDPWD PATH PWD SHLVL SOURCE_DATE_EPOCH TZ _ " ] ||
			[ "$l" = "HOME LC_ALL PATH PWD SHLVL SOURCE_DATE_EPOCH TZ _ " ] || return 1
	done <"$1"
	[ "$n" -ge 8 ]
}
expect "every vendor make sees only the allow-listed variables" only_allowed_env "$TMP_ROOT/leak/make.log.env"
no_leaked_args() { [[ "$(<"$1")" != *"/leaked-by-caller/"* ]]; }
expect "no make command line carries the caller's CC or CROSS_COMPILE" no_leaked_args "$TMP_ROOT/leak/make.log"

# The OP-TEE the boot container ships takes its NV storage from the selector
# the platform image uses (optee-ftpm-flags.inc, the owner's decision): for each
# value, the same OP-TEE flag set on the dev kit and OS builds, and the fTPM
# TA's storage ID from optee-ftpm_*.bb. A script that hard-codes one set, or
# ignores the selector, fails here.
nv_bb=$ROOT/platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb
# flag_value <file> <name> <key>: the quoted value of `name[key] = "..."`.
flag_value() {
	local l
	while IFS= read -r l; do
		if [[ "$l" == "$2[$3] = \""*\" ]]; then
			l=${l#*\"}
			printf '%s\n' "${l%\"}"
			return 0
		fi
	done <"$1"
	return 1
}
# The measured-boot event log, TRUSTED_IMX95_OPTEE_EVENT_LOG of the inc.
# optee_words <make line>: its words from PLATFORM= on, without the paths of the run.
optee_words() {
	local w on=0 out=
	for w in $1; do
		[[ "$w" == PLATFORM=* ]] && on=1
		[ "$on" = 1 ] || continue
		case $w in CROSS_COMPILE=* | CROSS_COMPILE64=* | EARLY_TA_PATHS=*) continue ;; esac
		out+=" $w"
	done
	printf '%s\n' "${out# }"
}
# optee_calls_are <make log> <event-log words>: every OP-TEE make call, dev kit
# and OS, carries the known words and the event-log words, and nothing else.
optee_calls_are() {
	local l want n=0
	while IFS= read -r l; do
		[[ "$l" == *"/optee "* ]] || continue
		n=$((n + 1))
		want="$ev_known${2:+ $2} CFG_EARLY_TA=y CFG_IN_TREE_EARLY_TAS=pkcs11/fd02c9da-306c-48c7-a49c-bbd827ae86ee all"
		[[ "$l" == *" ta_dev_kit" ]] && want="$ev_known${2:+ $2} ta_dev_kit"
		[ "$(optee_words "$l")" = "$want" ] || { echo "got:  $(optee_words "$l")" "want: $want"; return 1; }
	done <"$1"
	[ "$n" = 4 ]
}
optee_calls_are_not() { ! optee_calls_are "$@" >/dev/null; }
ev_known="PLATFORM=$oplat CFG_ARM64_core=y CFG_TEE_CORE_LOG_LEVEL=0 CFG_TEE_TA_LOG_LEVEL=0"
ev_known+=" $(flag_value "$nv_inc" TRUSTED_IMX95_FTPM_NV_FLAGS reefs || true) CFG_REE_FS_TA=n CFG_SECSTOR_TA_MGMT_PTA=n CFG_PKCS11_TA=y"
ev_known+=" CFG_TZDRAM_START=$tz_base CFG_TZDRAM_SIZE=$tz_size $(sed -n 's/^TRUSTED_IMX95_OPTEE_HARDENING = "\(.*\)"$/\1/p' "$nv_inc")"
ev_words="CFG_DT=n CFG_CORE_TPM_EVENT_LOG=y CFG_TPM_LOG_BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000"
ta_words="CFG_TA_MEASURED_BOOT=y CFG_TA_EVENT_LOG_SIZE=4096"
# ta_calls_are <make log> <event-log words>: both fTPM TA make calls end with the
# TA's log level and the event-log words.
ta_calls_are() {
	local l n=0
	while IFS= read -r l; do
		[[ "$l" == *"/ftpm "* ]] || continue
		n=$((n + 1))
		[[ "$l" == *" CFG_TEE_TA_LOG_LEVEL=0${2:+ $2}" ]] || { echo "got:  $l"; return 1; }
	done <"$1"
	[ "$n" = 2 ]
}
expect "event log on: the dev kit and OP-TEE OS carry its four words" optee_calls_are "$TMP_ROOT/ok/make.log" "$ev_words"
expect "event log on: the known words alone do not match" optee_calls_are_not "$TMP_ROOT/ok/make.log" ""
expect "event log on: the fTPM TA takes measured boot and the buffer size" ta_calls_are "$TMP_ROOT/ok/make.log" "$ta_words"
expect "event log on: build-info records its words" file_has "$TMP_ROOT/ok/out/build-info.txt" "$ev_words"
inc_run ev-off "$ev_on" "$ev_off"
check "event log off: the build publishes" 0 "secure-world-build: OK"
expect "event log off: the OP-TEE make calls carry no further word" optee_calls_are "$TMP_ROOT/ev-off/make.log" ""
expect "event log off: the fTPM TA's make calls carry no further word" ta_calls_are "$TMP_ROOT/ev-off/make.log" ""
expect "event log off: build-info names no event log" file_lacks "$TMP_ROOT/ev-off/out/build-info.txt" TPM_LOG
# ev_refused <what> <name> <from> <to> <message> [VAR=value...]: refused, nothing published.
ev_refused() {
	inc_run "$2" "$3" "$4" "${@:6}"
	check "$1 fails the build" nonzero "$5"
	expect "$1 publishes nothing" nothing_published "$2"
}
ev_refused "an event-log selection that is neither off nor on" ev-other "$ev_on" "${ev_on/on/yes}" \
	"TRUSTED_IMX95_OPTEE_EVENT_LOG must be off or on, not yes"
ev_refused "an empty event-log selection" ev-empty "$ev_on" "${ev_on/on/}" \
	"TRUSTED_IMX95_OPTEE_EVENT_LOG must be off or on, not "
ev_refused "a file without the event-log selection" ev-none "$ev_on" "" \
	"no TRUSTED_IMX95_OPTEE_EVENT_LOG line"
INC_EVENT_LOG=off
ev_refused "a word in the off set" ev-offword 'OPTEE_EVENT_LOG_FLAGS[off] = ""' 'OPTEE_EVENT_LOG_FLAGS[off] = "CFG_DT=n"' \
	"TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[off] must be empty"
ev_refused "a word in the fTPM TA's off set" ev-taoff 'FTPM_EVENT_LOG_FLAGS[off] = ""' 'FTPM_EVENT_LOG_FLAGS[off] = "CFG_TA_MEASURED_BOOT=y"' \
	"TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[off] must be empty"
INC_EVENT_LOG=
fullrun ev-env "$oklock" TRUSTED_IMX95_OPTEE_EVENT_LOG=off
check "an environment value that differs from the file fails the build" nonzero \
	"TRUSTED_IMX95_OPTEE_EVENT_LOG is off in the environment and on in "
expect "an environment value that differs from the file publishes nothing" nothing_published ev-env
ev_refused "an on set that keeps device-tree support" ev-dt "\"$ev_words" "\"${ev_words/CFG_DT=n/CFG_DT=y}" \
	"TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS[on] is not CFG_DT=n"
# The fTPM TA follows OP-TEE's selection, with a buffer that holds the whole log.
ev_refused "an fTPM TA log buffer smaller than the event log" ev-tasmall CFG_TA_EVENT_LOG_SIZE=4096 CFG_TA_EVENT_LOG_SIZE=4095 \
	"log buffer (4095 bytes) is smaller than the event log (4096 bytes)"
ev_refused "an event log larger than the fTPM TA's buffer" ev-logbig CFG_TPM_MAX_LOG_SIZE=0x1000 CFG_TPM_MAX_LOG_SIZE=0x2000 \
	"log buffer (4096 bytes) is smaller than the event log (8192 bytes)"
ev_refused "an fTPM TA without measured boot while the event log is on" ev-taoffon "\"$ta_words\"" '""' \
	"TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on] is not CFG_TA_MEASURED_BOOT=y"
ev_refused "a file without the fTPM TA's on set" ev-tanone "TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on] = \"$ta_words\"" "" \
	"no TRUSTED_IMX95_FTPM_EVENT_LOG_FLAGS[on] line"
# ev_place <what> <name> <address> <size> <message>: the log at another place.
ev_place() {
	ev_refused "$1" "$2" 'BASE_ADDR=0x8A300000 CFG_TPM_MAX_LOG_SIZE=0x1000' "BASE_ADDR=$3 CFG_TPM_MAX_LOG_SIZE=$4" "$5"
}
ev_place "a log of size 0" ev-zero 0x8A300000 0x0 "must be whole 4 KiB pages"
ev_place "a log that starts inside a page" ev-base 0x8A300800 0x1000 "must be whole 4 KiB pages"
ev_place "a log that ends inside a page" ev-size 0x8A300000 0x1800 "must be whole 4 KiB pages"
ev_place "a log below the secure window" ev-below 0x89FFF000 0x1000 "not inside the SM secure window"
ev_place "a log that runs past the secure window" ev-past 0x8DFFF000 0x2000 "not inside the SM secure window"
ev_place "a log on BL31's last page" ev-bl31 0x8A23F000 0x1000 "overlaps the BL31 window"
ev_place "a log that runs into BL31" ev-bl31in 0x8A1FF000 0x2000 "overlaps the BL31 window"
ev_place "a log on BL32's last page" ev-bl32 0x8DFFF000 0x1000 "overlaps the BL32 window"
ev_place "a log that runs into BL32" ev-bl32in 0x8BFFF000 0x2000 "overlaps the BL32 window"
inc_run ev-edge 'BASE_ADDR=0x8A300000' 'BASE_ADDR=0x8A240000'
check "a log right after BL31 builds and publishes" 0 "secure-world-build: OK"
# A platform default that overrides an event-log word stops the build.
# conf_overridden <what> <name> <NAME=value> <message>
conf_overridden() {
	fullrun "$2" "$oklock" "STUB_CONF_SET=$3"
	check "$1 fails the build" nonzero "$4"
	expect "$1 publishes nothing" nothing_published "$2"
}
conf_overridden "a conf.mk that turns device-tree support back on" ev-confdt CFG_DT=y \
	"CFG_DT=y, the event log needs CFG_DT=n; nothing published"
conf_overridden "a conf.mk without the log's address" ev-confaddr CFG_TPM_LOG_BASE_ADDR= \
	"CFG_TPM_LOG_BASE_ADDR=<unset>, the event log needs CFG_TPM_LOG_BASE_ADDR=0x8A300000"
# carries_set <make line> <flags>: every K=V of the set, and no other K=.
carries_set() {
	local w line=" $1 "
	[ -n "$2" ] || return 1
	for w in $2; do
		[[ "$line" == *" $w "* ]] || return 1
		[[ "${line//" $w "/ }" != *" ${w%%=*}="* ]] || return 1
	done
}
for nv in reefs rpmb; do
	nv_set=$(flag_value "$nv_inc" TRUSTED_IMX95_FTPM_NV_FLAGS "$nv" || true)
	nv_sid=$(flag_value "$nv_bb" FTPM_TA_STORAGE_ID "$nv" || true)
	expect "optee-ftpm-flags.inc has a $nv flag set" test -n "$nv_set"
	expect "optee-ftpm_4.10.0.bb has a $nv storage ID" test -n "$nv_sid"
	fullrun "nv-$nv" "$oklock" TRUSTED_IMX95_FTPM_NV="$nv"
	check "TRUSTED_IMX95_FTPM_NV=$nv builds and publishes" 0 "secure-world-build: OK"
	nv_log=$(<"$TMP_ROOT/nv-$nv/make.log")
	nv_os=$(printf '%s\n' "$nv_log" | while IFS= read -r l; do [[ "$l" == *"/optee "* && "$l" == *" all" ]] && echo "$l"; done | head -n 1 || true)
	nv_kit=$(printf '%s\n' "$nv_log" | while IFS= read -r l; do [[ "$l" == *ta_dev_kit* ]] && echo "$l"; done | head -n 1 || true)
	nv_ta=$(printf '%s\n' "$nv_log" | while IFS= read -r l; do [[ "$l" == *"/ftpm "* ]] && echo "$l"; done | head -n 1 || true)
	expect "$nv: OP-TEE OS carries the inc's flag set ($nv_set)" carries_set "$nv_os" "$nv_set"
	expect "$nv: the TA dev kit carries the inc's flag set" carries_set "$nv_kit" "$nv_set"
	expect "$nv: the fTPM TA's storage ID is the recipe's ($nv_sid)" has "$nv_ta" " CFG_FTPM_TA_TEE_STORAGE_ID=$nv_sid"
	expect "$nv: build-info.txt names the NV selection" has "$(<"$TMP_ROOT/nv-$nv/out/build-info.txt")" "ftpm-nv: $nv"
	nv_ins=y
	[ "$nv" = reefs ] || nv_ins=n
	expect "$nv: every OP-TEE make call ends with CFG_INSECURE=$nv_ins" optee_insecure "$nv_log" "$nv_ins"
	nv_conf=$(flag_value "$nv_inc" TRUSTED_IMX95_FTPM_NV_CONF "$nv" || true)
	expect "optee-ftpm-flags.inc has a $nv conf.mk set" test -n "$nv_conf"
	check "$nv: the build checks the conf.mk set of the selection" 0 "secure-world-build: optee conf.mk: CFG_IMX_ELE_ECC_DRV=n CFG_IMX_ELE_RSA_DRV=n CFG_ENABLE_EMBEDDED_TESTS=n CFG_TEE_CORE_EMBED_INTERNAL_TESTS=n CFG_TA_MBEDTLS_SELF_TEST=n $nv_conf"
done
fullrun nv-bad "$oklock" TRUSTED_IMX95_FTPM_NV=emmc
check "an unknown TRUSTED_IMX95_FTPM_NV is refused" nonzero "TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not emmc"
expect "nothing is published for an unknown NV selection" nothing_published nv-bad

# One selection for both builds (the owner's decision): the image build's own
# configuration, the conf/*.conf of its build directory, selects the NV backend
# of this build when the environment does not, and a disagreement with the
# environment or between two files fails closed before anything is built.
pi=$TMP_ROOT/pi-conf
mkdir -p "$pi/build/conf"
for nv in reefs rpmb; do
	printf 'MACHINE = "x"\nTRUSTED_IMX95_FTPM_NV = "%s"\n' "$nv" >"$pi/build/conf/local.conf"
	fullrun "nvconf-$nv" "$oklock" PLATFORM_IMAGE_DIR="$pi"
	check "$nv in the image build's local.conf reaches this build" 0 "secure-world-build: OK"
	nvc_log=$(<"$TMP_ROOT/nvconf-$nv/make.log")
	nvc_set=$(flag_value "$nv_inc" TRUSTED_IMX95_FTPM_NV_FLAGS "$nv" || true)
	nvc_os=$(printf '%s\n' "$nvc_log" | while IFS= read -r l; do [[ "$l" == *"/optee "* && "$l" == *" all" ]] && echo "$l"; done | head -n 1 || true)
	expect "$nv in local.conf: OP-TEE OS carries the $nv flag set" carries_set "$nvc_os" "$nvc_set"
	expect "$nv in local.conf: build-info.txt names $nv" has "$(<"$TMP_ROOT/nvconf-$nv/out/build-info.txt")" "ftpm-nv: $nv"
	# the same value in the environment agrees
	fullrun "nvconf-env-$nv" "$oklock" PLATFORM_IMAGE_DIR="$pi" TRUSTED_IMX95_FTPM_NV="$nv"
	check "$nv in the environment and in local.conf agree" 0 "secure-world-build: OK"
done
printf 'TRUSTED_IMX95_FTPM_NV = "rpmb"\n' >"$pi/build/conf/local.conf"
fullrun nvconf-clash "$oklock" PLATFORM_IMAGE_DIR="$pi" TRUSTED_IMX95_FTPM_NV=reefs
check "reefs in the environment against rpmb in local.conf fails closed" nonzero "the fTPM NV backends disagree" "'reefs' in the environment" "'rpmb' in $pi/build/conf/local.conf"
expect "an environment/local.conf NV disagreement publishes nothing" nothing_published nvconf-clash
expect "an environment/local.conf NV disagreement builds nothing" test ! -s "$TMP_ROOT/nvconf-clash/make.log"
printf 'TRUSTED_IMX95_FTPM_NV = "reefs"\n' >"$pi/build/conf/auto.conf"
fullrun nvconf-two "$oklock" PLATFORM_IMAGE_DIR="$pi"
check "two conf files that select different backends fail closed" nonzero "the fTPM NV backends disagree" "make them equal"
expect "two disagreeing conf files publish nothing" nothing_published nvconf-two
rm -f "$pi/build/conf/auto.conf"

# BitBake's assignment semantics inside one conf file (Codex round 3, P1): a ?=
# applies only while nothing has set the value, = and := override, and the
# forms this script cannot resolve are refused. The build never picks a backend
# BitBake would not.
# nv_conf_case <name> <backend> <conf text>: the build runs and selects backend.
nv_conf_case() {
	printf '%b' "$3" >"$pi/build/conf/local.conf"
	fullrun "nvsem-$1" "$oklock" PLATFORM_IMAGE_DIR="$pi"
	check "conf semantics, $1: builds" 0 "secure-world-build: OK"
	expect "conf semantics, $1: the selection is $2" has "$(<"$TMP_ROOT/nvsem-$1/out/build-info.txt")" "ftpm-nv: $2"
}
# nv_conf_refused <name> <conf text>: the build is refused and builds nothing.
nv_conf_refused() {
	printf '%b' "$2" >"$pi/build/conf/local.conf"
	fullrun "nvsem-$1" "$oklock" PLATFORM_IMAGE_DIR="$pi"
	check "conf semantics, $1: refused" nonzero "refusing the line"
	expect "conf semantics, $1: nothing is published" nothing_published "nvsem-$1"
	expect "conf semantics, $1: nothing is built" test ! -s "$TMP_ROOT/nvsem-$1/make.log"
}
nv_conf_case eq-then-weak rpmb 'TRUSTED_IMX95_FTPM_NV = "rpmb"\nTRUSTED_IMX95_FTPM_NV ?= "reefs"\n'
nv_conf_case immediate-then-weak rpmb 'TRUSTED_IMX95_FTPM_NV := "rpmb"\nTRUSTED_IMX95_FTPM_NV ?= "reefs"\n'
nv_conf_case weak-then-eq rpmb 'TRUSTED_IMX95_FTPM_NV ?= "reefs"\nTRUSTED_IMX95_FTPM_NV = "rpmb"\n'
nv_conf_case weak-then-weak reefs 'TRUSTED_IMX95_FTPM_NV ?= "reefs"\nTRUSTED_IMX95_FTPM_NV ?= "rpmb"\n'
nv_conf_case eq-then-eq reefs 'TRUSTED_IMX95_FTPM_NV = "rpmb"\nTRUSTED_IMX95_FTPM_NV = "reefs"\n'
nv_conf_refused default-weak 'TRUSTED_IMX95_FTPM_NV ??= "reefs"\n'
nv_conf_refused eq-then-default-weak 'TRUSTED_IMX95_FTPM_NV = "rpmb"\nTRUSTED_IMX95_FTPM_NV ??= "reefs"\n'
nv_conf_refused default-weak-then-eq 'TRUSTED_IMX95_FTPM_NV ??= "reefs"\nTRUSTED_IMX95_FTPM_NV = "rpmb"\n'
nv_conf_refused append 'TRUSTED_IMX95_FTPM_NV = "rpmb"\nTRUSTED_IMX95_FTPM_NV:append = "x"\n'
nv_conf_refused single-quoted "TRUSTED_IMX95_FTPM_NV = 'reefs'\\n"
rm -f "$pi/build/conf/local.conf"

# Included configuration (Codex round 4): BitBake reads the files a conf file
# includes or requires, so this build does too. A selector only in an included
# file, absent from the environment, is the selection; one the environment
# contradicts fails closed; an include this build cannot resolve is refused.
mkdir -p "$pi/build/conf/sub"
printf 'TRUSTED_IMX95_FTPM_NV = "rpmb"\n' >"$pi/build/conf/sub/nv.inc"
printf 'require sub/nv.inc\n' >"$pi/build/conf/auto.conf"
fullrun nvinc-only "$oklock" PLATFORM_IMAGE_DIR="$pi"
check "auto.conf requiring an .inc that sets rpmb, nothing exported: builds" 0 "secure-world-build: OK"
expect "auto.conf requiring an .inc that sets rpmb: the selection is rpmb" has "$(<"$TMP_ROOT/nvinc-only/out/build-info.txt")" "ftpm-nv: rpmb"
fullrun nvinc-clash "$oklock" PLATFORM_IMAGE_DIR="$pi" TRUSTED_IMX95_FTPM_NV=reefs
check "reefs exported against rpmb in an included .inc fails closed" nonzero "the fTPM NV backends disagree" "'reefs' in the environment" "'rpmb' in $pi/build/conf/auto.conf"
expect "an included NV disagreement publishes nothing" nothing_published nvinc-clash
# Relative to the build directory (TOPDIR), and nested includes.
printf 'include conf/sub/mid.inc\n' >"$pi/build/conf/auto.conf"
printf 'require nv.inc\nTRUSTED_IMX95_FTPM_NV ?= "reefs"\n' >"$pi/build/conf/sub/mid.inc"
fullrun nvinc-nested "$oklock" PLATFORM_IMAGE_DIR="$pi"
check "a nested include from TOPDIR: builds" 0 "secure-world-build: OK"
expect "a nested include: the earlier = wins over a later ?=, rpmb" has "$(<"$TMP_ROOT/nvinc-nested/out/build-info.txt")" "ftpm-nv: rpmb"
# nv_inc_refused <name> <auto.conf text> <message>: refused, nothing built.
nv_inc_refused() {
	printf '%b' "$2" >"$pi/build/conf/auto.conf"
	fullrun "nvinc-$1" "$oklock" PLATFORM_IMAGE_DIR="$pi"
	check "included conf, $1: refused" nonzero "$3" "$pi/build/conf/"
	expect "included conf, $1: nothing is published" nothing_published "nvinc-$1"
	expect "included conf, $1: nothing is built" test ! -s "$TMP_ROOT/nvinc-$1/make.log"
}
nv_inc_refused missing 'include sub/absent.inc\n' "BitBake may find it elsewhere"
nv_inc_refused variable "require \${TOPDIR}/conf/sub/nv.inc\\n" "cannot be resolved here"
nv_inc_refused include-all 'include_all conf/sub/nv.inc\n' "cannot be resolved here"
printf 'TRUSTED_IMX95_FTPM_NV:append = "x"\n' >"$pi/build/conf/sub/nv.inc"
nv_inc_refused override-in-inc 'require sub/nv.inc\n' "refusing the line"
printf 'require nv.inc\n' >"$pi/build/conf/sub/nv.inc"
nv_inc_refused loop 'require sub/nv.inc\n' "nest deeper than 16"
rm -rf "$pi/build/conf/auto.conf" "$pi/build/conf/sub"

has_line() {
	local l
	while IFS= read -r l; do
		[[ "$l" == "$1"* ]] && return 0
	done <"$2"
	return 1
}
two_builds() { local n; n=$(printf '%s\n' "$mlog" | while IFS= read -r l; do [[ "$l" == *"/build-1/src/tfa "* || "$l" == *"/build-2/src/tfa "* ]] && echo x; done | wc -l); [ "$n" -eq 2 ]; }
expect "TF-A is built twice, once in each clean build directory" two_builds
expect "the reproducibility result is recorded" has_line 'reproducible: yes' "$TMP_ROOT/ok/out/build-info.txt"
expect "the work directory holds both clean builds" test -d "$TMP_ROOT/ok/work/build-1" -a -d "$TMP_ROOT/ok/work/build-2"
lock_value() { local l; while IFS= read -r l || [ -n "$l" ]; do [[ "$l" == "$2="* ]] && { printf '%s\n' "${l#"$2="}"; return 0; }; done <"$1"; return 1; }
tag_fetched() { [ "$(<"$TMP_ROOT/ok/work/build-1/src/tfa/.stubtag")" = "refs/tags/$(lock_value "$good" TFA_TAG)" ]; }
expect "the TF-A release tag is fetched from the pinned repository and checked" tag_fetched
expect "build-info.txt records the TF-A tag" has_line "tfa: $(lock_value "$good" TFA_COMMIT) tag $(lock_value "$good" TFA_TAG) PLAT=imx95 SPD=opteed BL32_BASE=$(lock_value "$good" BL32_BASE) BL32_SIZE=$(lock_value "$good" BL32_SIZE)" "$TMP_ROOT/ok/out/build-info.txt"

# The release tag peels to another commit than TFA_COMMIT: the build stops.
fullrun tagmoved "$oklock" STUB_TAG_MOVED=1
check "a TF-A tag that does not peel to TFA_COMMIT stops the build" nonzero "tfa-tag failed" "tag $(lock_value "$good" TFA_TAG) peels to 1111111111111111111111111111111111111111"
expect "a moved tag publishes nothing" nothing_published tagmoved
case $OUT in *"imx-atf: tag"*) fail "a moved tag prints no peel line" "it printed one" ;; *) pass "a moved tag prints no peel line" ;; esac
# The cited imx-atf lines: one that says another value, and lines moved off
# their cited numbers, each stop the build naming the line.
fullrun citesize "$oklock" STUB_CITE_SIZE=0x04000000
check "an imx-atf whose cited BL32_SIZE line differs stops the build" nonzero "tfa-cites failed" \
	"imx-atf cites: plat/imx/imx9/imx95/platform.mk:64 is 'BL32_SIZE ?= 0x04000000', want 'BL32_SIZE ?= 0x02000000'"
expect "a differing cite publishes nothing" nothing_published citesize
case $OUT in *"imx-atf cites: OK"*) fail "a differing cite prints no OK line" "it printed one" ;; *) pass "a differing cite prints no OK line" ;; esac
fullrun citeshift "$oklock" STUB_CITE_SHIFT=1
check "an imx-atf whose cited platform_def.h lines moved stops the build" nonzero "tfa-cites failed" \
	"imx-atf cites: plat/imx/imx9/imx95/include/platform_def.h:33 is '#define BL31_LIMIT U(0x8A240000)', want '#define BL31_BASE U(0x8A200000)'"
expect "moved cites publish nothing" nothing_published citeshift

# The BL31 build call (the only make call in the TF-A tree): its platform is the
# TFA_PLAT of the lock (read here with the script's NAME=value rule, not typed
# twice), the dispatcher is OP-TEE, the target is bl31, the output is under the
# build directory, and each clean build makes exactly one such call.
# lock_value <lock> <NAME>: the value of the one NAME=value line.
# tfa_call_ok <log> <work> <plat>: one correct BL31 call in each of build-1 and build-2
tfa_call_ok() {
	local log=$1 work=$2 plat=$3 base=${4:-$bl32_base} size=${5:-$bl32_size} n l c w
	for n in 1 2; do
		c=0 w=$work/build-$n
		while IFS= read -r l; do
			[[ "$l" == *"-C $w/src/tfa "* ]] || continue
			c=$((c + 1))
			[[ " $l " == *" PLAT=$plat "* && " $l " == *" SPD=opteed "* ]] || return 1
			[[ "$l" == *" BUILD_BASE=$w/build/"* && "$l" == *" bl31" ]] || return 1
			[[ "$l" != *" PLAT="*" PLAT="* && "$l" != *" SPD="*" SPD="* ]] || return 1
			[[ " $l " == *" BL32_BASE=$base "* && " $l " == *" BL32_SIZE=$size "* ]] || return 1
			[[ "$l" != *" BL32_BASE="*" BL32_BASE="* && "$l" != *" BL32_SIZE="*" BL32_SIZE="* ]] || return 1
		done <<<"$log"
		[ "$c" -eq 1 ] || return 1
	done
}
tfa_plat=$(lock_value "$good" TFA_PLAT)
bl32_base=$(lock_value "$good" BL32_BASE)
bl32_size=$(lock_value "$good" BL32_SIZE)
tfa_log_ok() { tfa_call_ok "$mlog" "$TMP_ROOT/ok/work" "$tfa_plat"; }
tfa_log_ok_with() { tfa_call_ok "$1" "$TMP_ROOT/ok/work" "$tfa_plat"; }
tfa_log_bad() { ! tfa_log_ok_with "$1"; }

# The TF-A release set (#377 slice 1) is TRUSTED_IMX95_TFA_RELEASE of
# imx-atf-flags.inc, which the image's imx-atf bbappend requires as well: one
# set, two readers. The script passes it on the BL31 make line, names it on the
# build-info tfa: line, and stops when the inc is missing or a name repeats.
tfa_inc=$ROOT/platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc
# tfa_set_of <inc>: the quoted value of the TRUSTED_IMX95_TFA_RELEASE line.
tfa_set_of() {
	local l
	[ -f "$1" ] || return 1
	while IFS= read -r l || [ -n "$l" ]; do
		if [[ "$l" == 'TRUSTED_IMX95_TFA_RELEASE = "'*'"' ]]; then
			l=${l#*\"}
			printf '%s\n' "${l%\"}"
			return 0
		fi
	done <"$1"
	return 1
}
tfa_set=$(tfa_set_of "$tfa_inc" || true)
expect "imx-atf-flags.inc has a TF-A release set" test -n "$tfa_set"
expect "the TF-A release set is the plan's" test "$tfa_set" = \
	"DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0"
# bl31_carries <log> <set>: every BL31 call carries the set, in order, once.
bl31_carries() {
	local l c=0
	while IFS= read -r l; do
		[[ "$l" == *"/src/tfa "* ]] || continue
		c=$((c + 1))
		[[ " $l " == *" $2 "* ]] || return 1
		[[ "$l" != *" DEBUG="*" DEBUG="* ]] || return 1
	done <<<"$1"
	[ "$c" -eq 2 ]
}
expect "the BL31 make line carries the inc's TF-A release set" bl31_carries "$mlog" "$tfa_set"
expect "build-info names the TF-A release set" has "$(<"$TMP_ROOT/ok/out/build-info.txt")" "release: $tfa_set"
# The BL31 posture gate (#377 slice 2): each build writes make's own database
# of the BL31 make line (its arguments, -p -n in place of -j), judges it with
# tfa-posture-check.py --make-db, the stack protector open by name, and stops
# before publishing on a FAIL.
# db_calls_ok <build log> <db log> <work>: one database call per build, with the
# BL31 build call's arguments.
db_calls_ok() {
	local n l b d c
	for n in 1 2; do
		b='' d='' c=0
		while IFS= read -r l; do [[ "$l" == *"-C $3/build-$n/src/tfa "* ]] && b=$l; done <<<"$1"
		while IFS= read -r l; do
			[[ "$l" == *"-C $3/build-$n/src/tfa "* ]] || continue
			d=$l
			c=$((c + 1))
		done <<<"$2"
		[ "$c" -eq 1 ] && [ -n "$b" ] || return 1
		[[ "$b" =~ ^(.*)\ -j[0-9]+(\ .*)$ ]] || return 1
		b=${BASH_REMATCH[1]}${BASH_REMATCH[2]}
		[ "${d/ -p -n / }" = "$b" ] || return 1
	done
}
expect "each build dumps make's database of the BL31 make line, -p -n in place of -j" \
	db_calls_ok "$mlog" "$(<"$TMP_ROOT/ok/make.log.db")" "$TMP_ROOT/ok/work"
db_calls_bad() { ! db_calls_ok "$@"; }
dblog=$(<"$TMP_ROOT/ok/make.log.db")
expect "a database call with another argument is refused by the check" db_calls_bad "$mlog" \
	"${dblog// SPD=opteed / SPD=tspd }" "$TMP_ROOT/ok/work"
expect "build-info carries the judged BL31 posture, the stack protector open" has \
	"$(<"$TMP_ROOT/ok/out/build-info.txt")" \
	"tfa-posture: DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0 ENABLE_STACK_PROTECTOR=none(open)"
fullrun tfadb-fail "$oklock" STUB_TFA_DB_SET=ENABLE_ASSERTIONS=0
check "a BL31 setting make's database does not meet stops the build" nonzero \
	"FAIL ENABLE_ASSERTIONS got=0 want=1" "BL31 posture"
expect "a BL31 posture FAIL publishes nothing" nothing_published tfadb-fail
# The OP-TEE advisory check (#377 slice 4): each build runs optee-cve-check.py
# on the fetched OP-TEE tree before it builds OP-TEE, and build-info.txt records
# the counts with the table's SHA-256. Open CVEs do not stop the build (the
# report is docs/secure-world/optee-cves.md); a check that cannot run does.
cve_sum=$(sha256sum "$ROOT/secure-world/optee-cves.txt" | cut -d' ' -f1)
cve_line() { local l; [ -f "$1" ] || return 0; while IFS= read -r l; do [[ "$l" == "optee-cves: "* ]] && echo "$l"; done <"$1"; }
# The stub OP-TEE tree carries none of the files the table names: every CVE open.
expect "build-info records the OP-TEE advisory result and the table's SHA-256" \
	[ "$(cve_line "$TMP_ROOT/ok/out/build-info.txt")" = "optee-cves: fixed=0 open=4 unread=0 table-sha256=$cve_sum" ]
# optee_image_built <name>: the run made the OP-TEE image (the optee ... all call).
optee_image_built() {
	local l
	while IFS= read -r l; do [[ "$l" == *"/optee "* && "$l" == *" all"* ]] && return 0; done <"$TMP_ROOT/$1/make.log"
	return 1
}
expect "an ok build makes the OP-TEE image" optee_image_built ok
# cve_run <name> <table text, or empty for no table>: a stubbed build from a copy
# of the repository whose secure-world/optee-cves.txt is replaced.
cve_run() {
	local n=$1 r=$TMP_ROOT/$1.repo swsave=$sw
	mkdir -p "$r/secure-world"
	cp -R "$ROOT/scripts" "$ROOT/platform-image" "$ROOT/system-manager" "$r/"
	[ -z "$2" ] || printf '%s\n' "$2" >"$r/secure-world/optee-cves.txt"
	sw=$r/scripts/secure-world-build.sh
	fullrun "$n" "$oklock"
	sw=$swsave
}
optee_image_not_built() { ! optee_image_built "$1"; }
cve_run cve-malformed "CVE-2026-33317 not-a-commit core/x.c pattern"
check "a malformed advisory table stops the build" nonzero "optee-cve-check" "OP-TEE advisory check"
expect "a malformed advisory table publishes nothing" nothing_published cve-malformed
expect "the advisory check runs before the OP-TEE image is built" optee_image_not_built cve-malformed
cve_run cve-missing ""
check "a missing advisory table stops the build" nonzero "OP-TEE advisory check"
expect "a missing advisory table publishes nothing" nothing_published cve-missing
cve_run cve-unread "CVE-2026-33317 UNREAD UNREAD UNREAD"
check "an unread advisory line is reported, not a stop" 0 "secure-world-build: OK" "FAIL unread: CVE-2026-33317"
expect "build-info counts the unread CVE" \
	[ "$(cve_line "$TMP_ROOT/cve-unread/out/build-info.txt")" = \
		"optee-cves: fixed=0 open=0 unread=1 table-sha256=$(sha256sum "$TMP_ROOT/cve-unread.repo/secure-world/optee-cves.txt" | cut -d' ' -f1)" ]
# tfa_inc_run <name> <from> <to>: fullrun of a repository copy with from -> to
# in imx-atf-flags.inc; an empty <from> removes the inc.
tfa_inc_run() {
	local n=$1 r=$TMP_ROOT/$1.repo l swsave=$sw inc
	mkdir -p "$r"
	cp -R "$ROOT/scripts" "$ROOT/platform-image" "$ROOT/system-manager" "$ROOT/secure-world" "$r/"
	inc=$r/platform-image/recipes-bsp/imx-atf/imx-atf-flags.inc
	if [ -z "$2" ]; then
		rm -f "$inc"
	else
		if [ ! -f "$inc" ]; then
			RC=99 OUT="tfa_inc_run: no imx-atf-flags.inc"
			return 0
		fi
		: >"$inc.new"
		while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "${l//"$2"/"$3"}" >>"$inc.new"; done <"$inc"
		if cmp -s "$inc" "$inc.new"; then
			RC=99 OUT="tfa_inc_run: '$2' is not in imx-atf-flags.inc"
			return 0
		fi
		mv "$inc.new" "$inc"
	fi
	sw=$r/scripts/secure-world-build.sh
	fullrun "$n" "$oklock"
	sw=$swsave
}
tfa_inc_run tfa-inc-missing '' ''
check "the build dies when the TF-A inc is missing" nonzero "imx-atf-flags.inc: no such file"
expect "a missing TF-A inc publishes nothing" nothing_published tfa-inc-missing
tfa_inc_run tfa-inc-twice 'SDEI_SUPPORT=0"' 'SDEI_SUPPORT=0 LOG_LEVEL=40"'
check "the build dies when a name appears twice in TRUSTED_IMX95_TFA_RELEASE" nonzero \
	"TRUSTED_IMX95_TFA_RELEASE sets LOG_LEVEL twice"
expect "a TF-A set with a repeated name publishes nothing" nothing_published tfa-inc-twice
tfa_inc_run tfa-inc-debug 'DEBUG=0 ' 'DEBUG=1 '
check "a TF-A set without DEBUG=0 fails the build" nonzero \
	"TRUSTED_IMX95_TFA_RELEASE must carry DEBUG=0"
expect "a TF-A set without DEBUG=0 publishes nothing" nothing_published tfa-inc-debug
tfa_inc_run tfa-inc-plat 'SDEI_SUPPORT=0"' 'SDEI_SUPPORT=0 SPD=none"'
check "a TF-A set that names SPD, which the lock and script set, fails the build" nonzero \
	"TRUSTED_IMX95_TFA_RELEASE must not carry SPD"
expect "a TF-A set that names SPD publishes nothing" nothing_published tfa-inc-plat
tfa_inc_run tfa-inc-shape 'SDEI_SUPPORT=0"' 'SDEI_SUPPORT=0 X=a;b"'
check "a TF-A set that is not NAME=value words fails the build" nonzero \
	"TRUSTED_IMX95_TFA_RELEASE is not NAME=value words"
expect "a malformed TF-A set publishes nothing" nothing_published tfa-inc-shape
expect "the BL31 build is one make call per clean build: PLAT=$tfa_plat (from bsp.lock) SPD=opteed bl31, output under the build dir" tfa_log_ok
bl31_line="-C $TMP_ROOT/ok/work/build-1/src/tfa -j1 BUILD_BASE=$TMP_ROOT/ok/work/build-1/build/tfa PLAT=$tfa_plat SPD=opteed BL32_BASE=$bl32_base BL32_SIZE=$bl32_size bl31"
bl31_line2=${bl31_line//build-1/build-2}
expect "the TF-A call check accepts a planted good log" tfa_log_ok_with "$(printf '%s\n%s\n' "$bl31_line" "$bl31_line2")"
expect "a planted SPD=trusty fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n' "${bl31_line//SPD=opteed/SPD=trusty}" "$bl31_line2")"
expect "a planted other PLAT fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n' "$bl31_line" "${bl31_line2//PLAT=$tfa_plat/PLAT=imx8mp}")"
expect "a planted missing bl31 target fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n' "${bl31_line% bl31}" "$bl31_line2")"
expect "a planted BUILD_BASE outside the build dir fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n' "${bl31_line//\/build\/tfa//elsewhere}" "$bl31_line2")"
expect "a planted second TF-A call fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n%s\n' "$bl31_line" "$bl31_line" "$bl31_line2")"
expect "a planted missing TF-A call fails the TF-A call check" tfa_log_bad "$bl31_line"
expect "a planted bl31 call without BL32_BASE fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n' "${bl31_line// BL32_BASE=$bl32_base/}" "$bl31_line2")"
expect "a planted other BL32_SIZE fails the TF-A call check" tfa_log_bad "$(printf '%s\n%s\n' "$bl31_line" "${bl31_line2//BL32_SIZE=$bl32_size/BL32_SIZE=0x04000000}")"

# The secure DRAM window: every OP-TEE make call (dev kit and image, in both
# clean builds) carries CFG_TZDRAM_START and CFG_TZDRAM_SIZE equal to the lock's
# BL32_BASE and BL32_SIZE, which the BL31 calls carry too (tfa_call_ok above).
# all_optee_window <log> <base> <size>: each OP-TEE call has the pair once.
all_optee_window() {
	local l n=0
	while IFS= read -r l; do
		[[ "$l" == *"/optee "* ]] || continue
		n=$((n + 1))
		[[ " $l " == *" CFG_TZDRAM_START=$2 "* && " $l " == *" CFG_TZDRAM_SIZE=$3 "* ]] || return 1
		[[ "$l" != *" CFG_TZDRAM_START="*" CFG_TZDRAM_START="* && "$l" != *" CFG_TZDRAM_SIZE="*" CFG_TZDRAM_SIZE="* ]] || return 1
	done <<<"$1"
	[ "$n" -ge 4 ]
}
optee_window_bad() { ! all_optee_window "$@"; }
expect "every OP-TEE make call carries CFG_TZDRAM_START/SIZE equal to the lock's BL32_BASE/BL32_SIZE" all_optee_window "$mlog" "$bl32_base" "$bl32_size"
expect "a planted other CFG_TZDRAM_START fails the OP-TEE window check" optee_window_bad "${mlog//CFG_TZDRAM_START=$bl32_base/CFG_TZDRAM_START=0x8E000000}" "$bl32_base" "$bl32_size"
expect "the published build-info records the window" has_line "tfa: $(lock_value "$good" TFA_COMMIT) tag $(lock_value "$good" TFA_TAG) PLAT=$tfa_plat SPD=opteed BL32_BASE=$bl32_base BL32_SIZE=$bl32_size" "$TMP_ROOT/ok/out/build-info.txt"

# A lock with another BL32_BASE changes the BL31 calls and the OP-TEE calls.
edit_altbase() { if [[ "$1" == BL32_BASE=* ]]; then echo BL32_BASE=0x8A400000; else edit_tcsum "$1"; fi; }
baselock=$(lockcopy altbase edit_altbase)
FR_CONTAINER=$(container_for 0x8A400000) fullrun altbase "$baselock"
check "a build with another BL32_BASE and a container that loads there reaches publication" 0 "secure-world-build: OK"
baselog=$(<"$TMP_ROOT/altbase/make.log")
base_tfa_ok() { tfa_call_ok "$baselog" "$TMP_ROOT/altbase/work" "$tfa_plat" 0x8A400000 "$bl32_size"; }
expect "another BL32_BASE is passed to the BL31 calls" base_tfa_ok
expect "another BL32_BASE is passed to every OP-TEE call" all_optee_window "$baselog" 0x8A400000 "$bl32_size"
expect "another BL32_BASE no longer matches the committed window" optee_window_bad "$baselog" "$bl32_base" "$bl32_size"
expect "the published build-info records the lock's platform" has_line "tfa: $(lock_value "$good" TFA_COMMIT) tag $(lock_value "$good" TFA_TAG) PLAT=$tfa_plat SPD=opteed BL32_BASE=$bl32_base BL32_SIZE=$bl32_size" "$TMP_ROOT/ok/out/build-info.txt"

# A non-default System Manager grant with a matching lock: the whole two-build
# driver must pass --grants to both --single children, or the children check the
# lock against the default grants file and refuse it.
edit_altsm() { if [[ "$1" == SM_SECURE_END=* ]]; then echo SM_SECURE_END=0x8FFFFFFF; else edit_tcsum "$1"; fi; }
altsmlock=$(lockcopy altsm edit_altsm)
altsmgrants=$(grantscopy altsm "DDR EXEC, begin=0x08A000000, end=0x08FFFFFFF")
FR_GRANTS=$altsmgrants fullrun altsm "$altsmlock"
check "a build with a non-default grants file and the matching lock reaches publication" 0 "secure-world-build: OK"
grants_passed() { # <bash.log> <grants>: two --single children, each given --grants <grants>
	local l n=0
	while IFS= read -r l; do
		[[ "$l" == *" --single "* ]] || continue
		n=$((n + 1))
		[[ "$l" == *" --grants $2 "* ]] || return 1
	done <"$1"
	[ "$n" -eq 2 ]
}
expect "both --single children got the driver's grants file" grants_passed "$TMP_ROOT/altsm/bash.log" "$altsmgrants"
grants_not_passed() { ! grants_passed "$@"; }
expect "the default lock's driver run gives the children another grants file than the alternative" grants_not_passed "$TMP_ROOT/ok/bash.log" "$altsmgrants"
# The lock alone, without the matching grants file, is refused by the driver.
fullrun altsmnog "$altsmlock"
check "the alternative lock against the default grants is refused" nonzero "differs from the System Manager's DDR EXEC grant"
expect "that refusal publishes nothing" nothing_published altsmnog

# The same for the boot container: the lock with another BL32_BASE, run with the
# committed container (tee.bin at 0x8C000000), is refused by the driver.
fullrun altbasenoctr "$baselock"
check "another BL32_BASE against the committed boot container is refused by the build" nonzero "$ctrmsg"
expect "that refusal publishes nothing too" nothing_published altbasenoctr

# A lock with another TFA_PLAT: the stub writes bl31.bin under that platform's
# release directory, so publication shows the script stages from the matching path.
edit_altplat() { if [[ "$1" == TFA_PLAT=* ]]; then echo TFA_PLAT=imx95x; else edit_tcsum "$1"; fi; }
altlock=$(lockcopy altplat edit_altplat)
fullrun altplat "$altlock"
check "a build with another TFA_PLAT reaches publication" 0 "secure-world-build: OK"
altlog=$(<"$TMP_ROOT/altplat/make.log")
alt_ok() { tfa_call_ok "$altlog" "$TMP_ROOT/altplat/work" imx95x; }
expect "another TFA_PLAT is passed to the TF-A make call" alt_ok
expect "the other platform's bl31.bin is published" test -s "$TMP_ROOT/altplat/out/bl31.bin"
expect "bl31.bin was staged from the other platform's release path" test -s "$TMP_ROOT/altplat/work/build-1/build/tfa/imx95x/release/bl31.bin" -a ! -e "$TMP_ROOT/altplat/work/build-1/build/tfa/imx95/release/bl31.bin"

# A difference between the two builds: the second build's tee.bin differs.
fullrun differ "$oklock" STUB_DIFF_TEE=1
check "builds that differ fail naming the artefact and both hashes" nonzero "tee.bin differs: build 1" "build 2" "not reproducible"
expect "builds that differ publish nothing" nothing_published differ
bl31_same() { [ "$(sha256sum <"$TMP_ROOT/differ/work/out-1/bl31.bin")" = "$(sha256sum <"$TMP_ROOT/differ/work/out-2/bl31.bin")" ]; }
expect "the matching artefact is not blamed" bl31_same
no_bl31_blame() { [[ "$OUT" != *"bl31.bin differs"* ]]; }
expect "bl31.bin is not reported as differing" no_bl31_blame

fullrun baddigest "$badlock"
check "a wrong archive digest stops the build" nonzero "toolchain failed" "toolchain SHA-256"
expect "a wrong archive digest publishes nothing" nothing_published baddigest

fullrun badcommit "$oklock" STUB_GIT_BAD=optee
check "a fetched commit that is not the pin stops the build" nonzero "src-optee failed" "pinned"
expect "a wrong commit publishes nothing" nothing_published badcommit

fullrun buildfail "$oklock" STUB_MAKE_FAIL=optee
check "a build failure stops the build" nonzero "optee failed"
expect "a build failure publishes nothing" nothing_published buildfail

fullrun badhash "$oklock" STUB_CORRUPT_CP=1
check "a wrong artefact hash stops the build" nonzero "differs from the build output" "nothing published"
expect "a wrong artefact hash publishes nothing" nothing_published badhash

# A sha256sum whose list of the staged artefacts has an unusable tee.bin entry
# (STUB_TEE_ENTRY) and still verifies; every other call is the real one.
sumstub=$TMP_ROOT/sumstub
mkdir -p "$sumstub"
cat >"$sumstub/sha256sum" <<'EOF'
#!/bin/bash
case "$*" in
"bl31.bin tee.bin")
	"$REAL_SHA256SUM" bl31.bin
	[ -z "$STUB_TEE_ENTRY" ] || echo "$STUB_TEE_ENTRY"
	;;
"-c --quiet SHA256SUMS") ;;
*) exec "$REAL_SHA256SUM" "$@" ;;
esac
EOF
chmod +x "$sumstub/sha256sum"
# teeentry <name> <label> <tee.bin entry of the staged SHA256SUMS>
teeentry() {
	fullrun "$1" "$oklock" PATH="$sumstub:$fp" REAL_SHA256SUM="$(command -v sha256sum)" STUB_TEE_ENTRY="$3"
	check "$2 stops the build" nonzero "SHA256SUMS: no single SHA-256 entry for tee.bin; nothing published"
	expect "$2 publishes nothing" nothing_published "$1"
}
zeros=$(printf '0%.0s' {1..64})
teeentry teenone "a staged SHA256SUMS without tee.bin" ""
teeentry teeempty "a staged SHA256SUMS with an empty digest of tee.bin" "  tee.bin"
teeentry teeshort "a staged SHA256SUMS with a short digest of tee.bin" "0123abcd  tee.bin"
teeentry teetwice "a staged SHA256SUMS with two entries of tee.bin" "$zeros  tee.bin
$zeros  tee.bin"

# --- build.md records the script's build configuration -------------------------
# The artefact hashes in docs/secure-world/build.md hold for one build
# configuration. build.md records the SHA-256 of that configuration: every
# non-comment, non-blank line of bsp.lock (all the source, toolchain and wheel
# pins), the uuid assignments, the optee_flags and bl31_args arrays and every make build step
# of the script (bl31, optee-devkit, ftpm and optee, with their flags and
# continuation lines), whitespace squeezed. This check recomputes it from the
# files, so a changed pin or flag cannot leave old hashes standing.
# The NV storage selection is part of it: the TRUSTED_IMX95_FTPM_NV lines of
# optee-ftpm-flags.inc and the FTPM_TA_STORAGE_ID lines of the fTPM recipe,
# which the script reads its OP-TEE storage flags and TA storage ID from, and
# the inc's TRUSTED_IMX95_OPTEE_HARDENING line, its hardening set.
# The TF-A release set (TRUSTED_IMX95_TFA_RELEASE of imx-atf-flags.inc, #377)
# is part of it as well: the BL31 make line takes it.
# The event log adds no word while it is off, so its inc lines, OP-TEE's and the
# fTPM TA's, and the word of the ftpm step are part of it only when it is not,
# and the script's optee_flags+= only when it adds more.
ev_add="optee_flags+=(\"\${optee_event_log[@]}\")"
ta_add=" \"\${ftpm_event_log[@]}\""
# optee_config_digest [lock [script [inc [recipe [tfa-inc]]]]]: defaults to the committed files.
optee_config_digest() {
	local lk=${1:-$good} sc=${2:-$sw} inc=${3:-$nv_inc} bb=${4:-$nv_bb} ti=${5:-$tfa_inc} l on=0 ev=0 acc=
	if [ -f "$ti" ]; then
		while IFS= read -r l || [ -n "$l" ]; do
			[[ "$l" == "TRUSTED_IMX95_TFA_RELEASE "* ]] && acc+="${l//[[:space:]]/ }"$'\n'
		done <"$ti"
	fi
	while IFS= read -r l || [ -n "$l" ]; do
		[[ "$l" == TRUSTED_IMX95_FTPM_NV* || "$l" == "TRUSTED_IMX95_OPTEE_HARDENING "* ]] && acc+="${l//[[:space:]]/ }"$'\n'
		[[ "$l" == "TRUSTED_IMX95_OPTEE_EVENT_LOG "* && "$l" != "$ev_off" ]] && ev=1
		[[ "$ev" = 1 && ("$l" == TRUSTED_IMX95_OPTEE_EVENT_LOG* || "$l" == TRUSTED_IMX95_FTPM_EVENT_LOG*) ]] && acc+="${l//[[:space:]]/ }"$'\n'
	done <"$inc"
	while IFS= read -r l || [ -n "$l" ]; do
		[[ "$l" == "FTPM_TA_STORAGE_ID["* || "$l" == "TRUSTED_IMX95_FTPM_NV ?="* ]] && acc+="${l//[[:space:]]/ }"$'\n'
	done <"$bb"
	while IFS= read -r l || [ -n "$l" ]; do
		# TFA_TAG names TFA_COMMIT (checked at fetch) and reaches no build step.
		[[ -z "${l//[[:space:]]/}" || "$l" == \#* || "$l" == TFA_TAG=* ]] && continue
		acc+="$l"$'\n'
	done <"$lk"
	while IFS= read -r l; do
		if [[ "$l" == "optee_flags=("* ]]; then on=1; fi
		if [[ "$l" == "bl31_args=("* ]]; then on=4; fi
		if [[ "$l" == *"optee_flags+="* && "$l" != "$ev_add" ]]; then acc+="$l"$'\n'; fi
		if [[ "$l" == "ftpm_uuid="* || "$l" == "pkcs11_uuid="* ]]; then acc+="$l"$'\n'; fi
		if [[ "$l" =~ ^step\ [a-z0-9-]+\ v?make\  ]]; then on=2; fi
		# vmake's body: the env -i allow-list every vendor make runs under.
		if [[ "$l" == "vmake_path="* || "$l" == "vmake() {" ]]; then on=3; fi
		if [ "$on" != 0 ]; then
			[ "$ev" = 1 ] || l=${l//"$ta_add"/}
			l=${l//$'\t'/ }
			while [[ "$l" == *"  "* ]]; do l=${l//  / }; done
			acc+="$l"$'\n'
		fi
		if [ "$on" = 1 ] && [[ "$l" == ")" ]]; then on=0; fi
		if [ "$on" = 2 ] && [[ "$l" != *"\\" ]]; then on=0; fi
		if [ "$on" = 3 ] && [[ "$l" == "vmake_path="* || "$l" == "}" ]]; then on=0; fi
		if [ "$on" = 4 ] && [[ "$l" == *")" ]]; then on=0; fi
	done <"$sc"
	printf '%s' "$acc" | sha256sum | cut -d' ' -f1
}
recorded_config_digest() {
	local l
	while IFS= read -r l; do
		if [[ "$l" =~ ^Build\ configuration\ digest:\ \`([0-9a-f]{64})\`$ ]]; then
			printf '%s\n' "${BASH_REMATCH[1]}"
			return 0
		fi
	done <"$ROOT/docs/secure-world/build.md"
	return 1
}
config_tied() { [ "$(recorded_config_digest)" = "$(optee_config_digest)" ]; }
expect "build.md records the digest of the lock file and the script's build steps" config_tied

# The guard fails when a pin the old digest left out, or an fTPM flag, changes.
edit_optee_pin() { [[ "$1" == OPTEE_COMMIT=* ]] && echo OPTEE_COMMIT=0123456789abcdef0123456789abcdef01234567 || printf '%s\n' "$1"; }
edit_ftpm_pin() { [[ "$1" == FTPM_COMMIT=* ]] && echo FTPM_COMMIT=0123456789abcdef0123456789abcdef01234567 || printf '%s\n' "$1"; }
edit_mstpm_pin() { [[ "$1" == MSTPM_COMMIT=* ]] && echo MSTPM_COMMIT=0123456789abcdef0123456789abcdef01234567 || printf '%s\n' "$1"; }
# Each case compares the digest of its changed input with the digest of the
# committed configuration.
committed_digest=$(optee_config_digest)
tied_with() { [ "$committed_digest" = "$(optee_config_digest "$@")" ]; }
not_tied_with() { ! tied_with "$@"; }
for n in optee_pin ftpm_pin mstpm_pin; do
	lk=$(lockcopy "dg$n" "edit_$n")
	expect "a changed ${n%_pin} commit in the lock fails the digest guard" not_tied_with "$lk" "$sw"
done
lk=$(lockcopy dgtag edit_rctag)
expect "the TF-A tag line, which no build step reads, leaves the digest" tied_with "$lk" "$sw"
lk=$(lockcopy dgtfa edit_unread)
expect "a changed TF-A commit in the lock fails the digest guard" not_tied_with "$lk" "$sw"
# edited_copy <name> <file> <from> <to>: a copy of the file with from -> to.
edited_copy() {
	local l c=$TMP_ROOT/$1
	: >"$c"
	while IFS= read -r l || [ -n "$l" ]; do
		printf '%s\n' "${l//"$3"/"$4"}" >>"$c"
	done <"$2"
	cmp -s "$c" "$2" && return 1
	printf '%s\n' "$c"
}
ftpm_script=$(edited_copy ftpm-script.sh "$sw" CFG_PKCS11_TA=y CFG_PKCS11_TA=n)
expect "a changed OP-TEE flag in the script fails the digest guard" not_tied_with "$good" "$ftpm_script"
# One argument of each line of the bl31_args array.
dg_spd=$(edited_copy bl31-spd.sh "$sw" 'SPD=opteed' 'SPD=tspd')
expect "a changed BL31 argument on the array's first line fails the digest guard" not_tied_with "$good" "$dg_spd"
# shellcheck disable=SC2016 # the script's own ${pin[...]} text, matched literally
dg_size=$(edited_copy bl31-size.sh "$sw" 'BL32_SIZE="${pin[BL32_SIZE]}"' 'BL32_SIZE="${pin[BL32_BASE]}"')
expect "a changed BL31 argument on the array's last line fails the digest guard" not_tied_with "$good" "$dg_size"
dg_inc=$(edited_copy flags.inc "$nv_inc" 'NV_FLAGS[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=n ' 'NV_FLAGS[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=y ')
dg_conf=$(edited_copy conf.inc "$nv_inc" 'NV_CONF[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=n ' 'NV_CONF[reefs] = "CFG_REE_FS=y CFG_RPMB_FS=y ')
expect "a changed conf.mk set in optee-ftpm-flags.inc fails the digest guard" not_tied_with "$good" "$sw" "$dg_conf"
expect "a changed NV flag set in optee-ftpm-flags.inc fails the digest guard" not_tied_with "$good" "$sw" "$dg_inc"
dg_hard=$(edited_copy hard.inc "$nv_inc" 'CFG_CORE_ASLR=y CFG_CORE_STACK' 'CFG_CORE_ASLR=n CFG_CORE_STACK')
expect "a changed hardening set in optee-ftpm-flags.inc fails the digest guard" not_tied_with "$good" "$sw" "$dg_hard"
dg_ev=$(edited_copy ev.inc "$nv_inc" "$ev_on" "$ev_off")
expect "the event log turned off in optee-ftpm-flags.inc fails the digest guard" not_tied_with "$good" "$sw" "$dg_ev"
dg_evw=$(edited_copy evw.inc "$nv_inc" 0x8A300000 0x8A400000)
expect "the event log's address is part of the digest while it is on" not_tied_with "$good" "$sw" "$dg_evw"
dg_evt=$(edited_copy evt.inc "$nv_inc" CFG_TA_EVENT_LOG_SIZE=4096 CFG_TA_EVENT_LOG_SIZE=8192)
expect "the fTPM TA's log buffer is part of the digest while the event log is on" not_tied_with "$good" "$sw" "$dg_evt"
dg_tas=$(edited_copy tas.sh "$sw" "$ta_add" "")
expect "an ftpm step without the event-log words fails the digest guard" not_tied_with "$good" "$dg_tas"
dg_add=$(edited_copy add.sh "$sw" "$ev_add" "${ev_add%)} CFG_CORE_PAUTH=y)")
expect "a word added next to the event log fails the digest guard" not_tied_with "$good" "$dg_add"
dg_bb=$(edited_copy ftpm.bb "$nv_bb" '[reefs] = "TEE_STORAGE_PRIVATE_REE"' '[reefs] = "TEE_STORAGE_PRIVATE_RPMB"')
expect "a changed fTPM storage ID in the recipe fails the digest guard" not_tied_with "$good" "$sw" "$nv_inc" "$dg_bb"
dg_tfa=$(edited_copy tfa.inc "$tfa_inc" 'LOG_LEVEL=20' 'LOG_LEVEL=40' || true)
expect "a changed TF-A release set in imx-atf-flags.inc fails the digest guard" \
	not_tied_with "$good" "$sw" "$nv_inc" "$nv_bb" "${dg_tfa:-$tfa_inc}"

# --- build.md's pin rows follow bsp.lock ----------------------------------------
# The pin table of build.md states each source's repository and commit as prose.
# pin_row_ok <md> <row-prefix> <REPO name> <COMMIT name>: the one row starting with
# the prefix names the repository path of the lock's REPO (github.com/<path>.git)
# and the lock's whole 40-hex commit. The lock is read with the script's rule.
pin_row_ok() {
	local md=$1 pre=$2 repo commit path l n=0 row=
	repo=$(lock_value "$good" "$3") commit=$(lock_value "$good" "$4") || return 1
	path=${repo#https://github.com/}
	path=${path%.git}
	[[ -n "$path" && "$path" != "$repo" && "$commit" =~ ^[0-9a-f]{40}$ ]] || return 1
	while IFS= read -r l || [ -n "$l" ]; do
		[[ "$l" == "$pre"* ]] && { n=$((n + 1)); row=$l; }
	done <"$md"
	[ "$n" -eq 1 ] || return 1
	[[ "$row" == *"\`$path\`"* && "$row" == *"\`$commit\`"* ]]
}
md=$ROOT/docs/secure-world/build.md
expect "build.md's TF-A BL31 row names TFA_REPO's path and TFA_COMMIT" pin_row_ok "$md" "| TF-A BL31 |" TFA_REPO TFA_COMMIT
expect "build.md's OP-TEE OS row names OPTEE_REPO's path and OPTEE_COMMIT" pin_row_ok "$md" "| OP-TEE OS" OPTEE_REPO OPTEE_COMMIT
expect "build.md's fTPM TA row names FTPM_REPO's path and FTPM_COMMIT" pin_row_ok "$md" "| fTPM TA |" FTPM_REPO FTPM_COMMIT
# scratch copies of build.md: the TF-A commit changed by one digit; a branch named instead
tfa_commit=$(lock_value "$good" TFA_COMMIT)
md_copy() { # <name> <from> <to>
	local f=$TMP_ROOT/$1.md l
	: >"$f"
	while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "${l//"$2"/"$3"}" >>"$f"; done <"$md"
	printf '%s\n' "$f"
}
off_by_one=$(md_copy md-onedigit "$tfa_commit" "${tfa_commit%?}0")
[ "${tfa_commit: -1}" != 0 ] || off_by_one=$(md_copy md-onedigit "$tfa_commit" "${tfa_commit%?}1")
branch_only=$(md_copy md-branch "\`$tfa_commit\`" "\`lf_v2.14\`")
pin_row_bad() { ! pin_row_ok "$@"; }
expect "a build.md with the TF-A commit changed by one digit fails the pin row check" pin_row_bad "$off_by_one" "| TF-A BL31 |" TFA_REPO TFA_COMMIT
expect "a build.md naming a branch only fails the pin row check" pin_row_bad "$branch_only" "| TF-A BL31 |" TFA_REPO TFA_COMMIT
expect "a build.md without the TF-A row fails the pin row check" pin_row_bad "$md" "| TF-A BL31X |" TFA_REPO TFA_COMMIT

finish
