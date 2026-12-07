#!/usr/bin/env bash
# platform-image-audit.sh OUT: every image checker on one output directory of
# `make platform-image`, with the arguments docs/platform-image/real-build-checks.md
# records:
#
#   platform-image-verify.sh OUT
#   per target of build-info.txt targets=:
#     platform-image-rootfs-audit.py --tar <stem>.tar --profile production|debug --repo <checkout>
#     platform-image-wic-layout.py check --wic <stem>.wic --wks <wks> --var IMX_BOOT_SEEK=32
#       --uboot-size <size of OUT/imx-boot.tagged> --env-offset 0x700000 --env-size 0x4000
#   platform-image-sbom-check.py --out OUT (every target in OUT)
#
# trusted-imx95-image is audited with --profile production, trusted-imx95-image-debug
# with --profile debug. A compressed .wic is decompressed to a temporary file
# outside the checkout (mktemp, removed on exit). Every checker runs even after
# one fails; a missing input is a FAIL, never a skip. The last line is
# `SUMMARY platform-image-audit: PASS|FAIL`; exit 0 on PASS, 1 on FAIL, 2 on a
# usage error.
#
# PLATFORM_IMAGE_AUDIT_WKS names another wks for the wic layout check (the test
# uses a scaled-down one); the default is the repository's.
set -u
LC_ALL=C
export LC_ALL

self=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$self/.." && pwd)
wks=${PLATFORM_IMAGE_AUDIT_WKS:-$repo/platform-image/files/wic/trusted-imx95.wks.in}
lock=$repo/platform-image/manifest.lock

usage() {
	echo "platform-image-audit: $*" >&2
	echo "usage: platform-image-audit.sh OUT" >&2
	exit 2
}
[ "$#" -eq 1 ] || usage "expected one output directory"
case $1 in -*) usage "unknown option $1" ;; esac
out=$1
[ -d "$out" ] || usage "$out is not a directory"

bad=0
tmpfiles=()
# shellcheck disable=SC2329 # runs from the EXIT trap
cleanup() {
	[ "${#tmpfiles[@]}" -eq 0 ] || rm -f -- "${tmpfiles[@]}"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP

fail() {
	echo "FAIL $*"
	bad=1
}

# check NAME CMD...: run one checker, its output as it comes, then PASS or FAIL.
check() {
	local name=$1 rc
	shift
	echo "CHECK $name: $*"
	"$@" 2>&1
	rc=$?
	if [ "$rc" -eq 0 ]; then
		echo "PASS $name"
	else
		fail "$name: exit $rc"
	fi
}

# key FILE KEY: the value of the last KEY= line of FILE, empty if none.
key() {
	local line v=
	[ -f "$1" ] || return 0
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in "$2="*) v=${line#*=} ;; esac
	done <"$1"
	printf '%s' "$v"
}

# pick PREFIX SUFFIX...: sets $picked to the one regular file
# OUT/PREFIX.rootfs*SUFFIX for the first suffix that has any; more than one
# file with that suffix sets $picked_err.
picked=
picked_err=
pick() {
	local p=$1 s f n
	shift
	picked=
	picked_err=
	for s in "$@"; do
		n=0
		for f in "$out/$p.rootfs"*"$s"; do
			[ -f "$f" ] && [ ! -L "$f" ] || continue
			n=$((n + 1))
			picked=$f
		done
		if [ "$n" -gt 1 ]; then
			picked=
			picked_err="more than one $p.rootfs*$s in $out"
			return
		fi
		[ "$n" -eq 0 ] || return
	done
}

check verify "$self/platform-image-verify.sh" "$out"

machine=$(key "$out/build-info.txt" machine)
[ -n "$machine" ] || machine=$(key "$lock" machine)
targets=$(key "$out/build-info.txt" targets)
if [ -z "$targets" ]; then
	fail "targets: $out/build-info.txt names no targets; auditing trusted-imx95-image"
	targets=trusted-imx95-image
fi

usize=
if [ -f "$out/imx-boot.tagged" ]; then
	usize=$(wc -c <"$out/imx-boot.tagged")
	usize=$((usize + 0))
fi

for t in $targets; do
	case $t in
	trusted-imx95-image) profile=production ;;
	trusted-imx95-image-debug) profile=debug ;;
	*)
		fail "target $t: unknown target, no profile"
		continue
		;;
	esac
	stem=$t-$machine

	pick "$stem" .tar .tar.zst .tar.gz .tar.xz .tar.bz2
	if [ -n "$picked_err" ]; then
		fail "rootfs-audit $t: $picked_err"
	elif [ -z "$picked" ]; then
		fail "rootfs-audit $t: no $stem.rootfs*.tar[.zst|.gz|.xz|.bz2] in $out"
	else
		check "rootfs-audit $t" python3 "$self/platform-image-rootfs-audit.py" \
			--tar "$picked" --profile "$profile" --repo "$repo"
	fi

	pick "$stem" .wic .wic.zst .wic.gz .wic.xz .wic.bz2
	wic=$picked
	if [ -n "$picked_err" ]; then
		fail "wic-layout $t: $picked_err"
		continue
	elif [ -z "$wic" ]; then
		fail "wic-layout $t: no $stem.rootfs*.wic[.zst|.gz|.xz|.bz2] in $out"
		continue
	fi
	if [ -z "$usize" ]; then
		fail "wic-layout $t: no imx-boot.tagged in $out (--uboot-size is measured from it)"
		continue
	fi
	case $wic in
	*.wic) ;;
	*)
		case $wic in
		*.zst) dec=zstd ;;
		*.gz) dec=gzip ;;
		*.xz) dec=xz ;;
		*.bz2) dec=bzip2 ;;
		esac
		if ! command -v "$dec" >/dev/null; then
			fail "wic-layout $t: $dec is not on PATH to decompress $wic"
			continue
		fi
		tmp=$(mktemp "${TMPDIR:-/tmp}/platform-image-audit.XXXXXX") || {
			fail "wic-layout $t: mktemp failed"
			continue
		}
		tmpfiles+=("$tmp")
		if ! "$dec" -dc <"$wic" >"$tmp"; then
			fail "wic-layout $t: $dec -dc $wic failed"
			continue
		fi
		echo "INFO wic-layout $t: $wic decompressed to a temporary file"
		wic=$tmp
		;;
	esac
	check "wic-layout $t" python3 "$self/platform-image-wic-layout.py" check --wic "$wic" --wks "$wks" \
		--var IMX_BOOT_SEEK=32 --uboot-size "$usize" --env-offset 0x700000 --env-size 0x4000
done

check sbom-check python3 "$self/platform-image-sbom-check.py" --out "$out"

if [ "$bad" -eq 0 ]; then
	echo "SUMMARY platform-image-audit: PASS"
	exit 0
fi
echo "SUMMARY platform-image-audit: FAIL"
exit 1
