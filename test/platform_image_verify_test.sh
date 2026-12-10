#!/usr/bin/env bash
# Offline test of scripts/platform-image-verify.sh: a stub output directory is
# built from the real platform-image/manifest.lock, then broken one way at a time.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export LC_ALL=C

script=$ROOT/scripts/platform-image-verify.sh
lock=$ROOT/platform-image/manifest.lock
tmp=$TMP_ROOT
d=$tmp/out
t=trusted-imx95-image
machine=$(sed -n 's/^machine=//p' "$lock")

# sbom FILE: a minimal valid SPDX 2.3 JSON document (the compare normalises
# an SBOM and fails closed on one that is not JSON).
sbom() {
	printf '%s\n' '{"spdxVersion":"SPDX-2.3","dataLicense":"CC0-1.0","SPDXID":"SPDXRef-DOCUMENT","name":"sbom","documentNamespace":"https://example.invalid/spdx/sbom","creationInfo":{"created":"2023-11-14T22:13:20Z","creators":["Tool: test"]},"packages":[]}' >"$1"
}

# mk DIR [DIRTY]: an image, a manifest and an SBOM for one target, SHA256SUMS,
# and a build-info.txt carrying the lock's pins.
mk() {
	rm -rf "$1"
	mkdir -p "$1"
	echo wic >"$1/$t-$machine.rootfs-20261123000001.wic.zst"
	echo mf >"$1/$t-$machine.rootfs-20261123000001.manifest"
	sbom "$1/$t-$machine.rootfs-20261123000001.spdx.json"
	echo marker >"$1/.platform-image-out"
	(cd "$1" && sha256sum -- * >SHA256SUMS)
	{
		echo "# platform-image build-info (provisional, pending #14)"
		echo "machine=$machine"
		echo "distro=d"
		echo "targets=$t"
		echo "SOURCE_DATE_EPOCH=1700000000"
		echo "build_seconds=1"
		echo "checkout_commit=abc"
		echo "platform_image_dirty=${2:-no}"
		echo "platform_image_dirty_sha256=-"
		echo "manifest_commit=$(sed -n 's/^manifest_commit=//p' "$lock")"
		sed -n 's/^\(layer_[A-Za-z0-9_]*_commit=.*\)$/\1/p' "$lock"
	} >"$1/build-info.txt"
}
info=$d/build-info.txt

mk "$d"
run bash "$script" "$d"
check "a matching output directory" 0 "platform-image-verify: OK, 3 artefacts, pins match"

run bash "$script" "$d" "$lock"
check "LOCK given explicitly" 0 "OK, 3 artefacts"

mk "$d"
echo changed >"$d/$t-$machine.rootfs-20261123000001.wic.zst"
run bash "$script" "$d"
check "one changed byte" 1 "bytes do not match" "does not match"

mk "$d"
echo loose >"$d/unlisted.bin"
run bash "$script" "$d"
check "an unlisted file" 1 "unlisted.bin: in $d but not listed"

mk "$d"
k=layer_bitbake_commit
sed -i "s/^$k=.*/$k=0000000000000000000000000000000000000000/" "$info"
run bash "$script" "$d"
check "a changed layer commit" 1 "$k differs"

mk "$d"
sed -i "/^$k=/d" "$info"
run bash "$script" "$d"
check "a missing layer key" 1 "$k: in " "but missing from build-info.txt"

mk "$d"
echo layer_extra_commit=abc >>"$info"
run bash "$script" "$d"
check "an extra layer key" 1 "layer_extra_commit: in build-info.txt but not in "

mk "$d"
sed -i "s/^machine=.*/machine=other/" "$info"
run bash "$script" "$d"
check "a different machine" 1 "machine differs" "other"

mk "$d"
sed -i "s/^manifest_commit=.*/manifest_commit=bad/" "$info"
run bash "$script" "$d"
check "a different manifest commit" 1 "manifest_commit differs"

mk "$d"
echo "$k=dup" >>"$info"
run bash "$script" "$d"
check "a key twice" 1 "key $k appears twice"

mk "$d"
sed -i "/^distro=/d" "$info"
run bash "$script" "$d"
check "a missing key" 1 "key distro is missing"

mk "$d"
rm "$info"
run bash "$script" "$d"
check "no build-info.txt" 1 "no build-info.txt"

mk "$d" yes
run bash "$script" "$d"
check "dirty without --allow-dirty" 1 "platform_image_dirty=yes"
run bash "$script" --allow-dirty "$d"
check "dirty with --allow-dirty" 0 "OK, 3 artefacts"

# Anything but exactly yes or no fails closed, --allow-dirty or not.
mk "$d" unknown
run bash "$script" --allow-dirty "$d"
check "dirty=unknown fails with --allow-dirty" 1 "platform_image_dirty=unknown: must be exactly yes or no"
run bash "$script" "$d"
check "dirty=unknown fails" 1 "platform_image_dirty=unknown: must be exactly yes or no"
mk "$d"
sed -i 's/^platform_image_dirty=.*/platform_image_dirty=/' "$d/build-info.txt"
run bash "$script" "$d"
check "dirty= (empty) fails" 1 "platform_image_dirty=: must be exactly yes or no"
mk "$d"
sed -i '/^platform_image_dirty=/d' "$d/build-info.txt"
run bash "$script" "$d"
check "no dirty line fails" 1 "must be exactly yes or no"
mk "$d" yes

# ALLOW_DIRTY through make: only exactly 1 accepts a dirty build.
run make -C "$ROOT" platform-image-verify OUT="$d" ALLOW_DIRTY=0
check "make ALLOW_DIRTY=0 stays strict" 2 "platform_image_dirty=yes"
run make -C "$ROOT" platform-image-verify OUT="$d"
check "make without ALLOW_DIRTY stays strict" 2 "platform_image_dirty=yes"
run make -C "$ROOT" platform-image-verify OUT="$d" ALLOW_DIRTY=1
check "make ALLOW_DIRTY=1 accepts" 0 "OK, 3 artefacts"
run make -C "$ROOT" platform-image-verify OUT="$d" ALLOW_DIRTY=yes
check "make ALLOW_DIRTY=yes errors" 2 "ALLOW_DIRTY must be 0, 1 or empty"

mk "$d"
rm "$d/$t-$machine.rootfs-20261123000001.spdx.json"
(cd "$d" && sha256sum -- * >SHA256SUMS)
run bash "$script" "$d"
check "a missing SBOM" 1 "$t: no .spdx.json listed"

# An SBOM that is not JSON fails closed: it cannot be normalised.
mk "$d"
printf 'not json\n' >"$d/$t-$machine.rootfs-20261123000001.spdx.json"
(cd "$d" && sha256sum -- * >SHA256SUMS)
run bash "$script" "$d"
check "an SBOM that is not JSON" 1 "not a readable JSON document"

# settargets VALUE: rewrite targets= in $d/build-info.txt.
settargets() {
	local line
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in targets=*) line="targets=$1" ;; esac
		printf '%s\n' "$line"
	done <"$d/build-info.txt" >"$d/build-info.new"
	mv "$d/build-info.new" "$d/build-info.txt"
}
mk "$d"
settargets ""
run bash "$script" "$d"
check "targets= empty" 1 "targets= is empty or lacks trusted-imx95-image"
mk "$d"
settargets "$t bogus-image"
run bash "$script" "$d"
check "an unknown target" 1 "unknown target bogus-image"
mk "$d"
settargets "$t-debug"
run bash "$script" "$d"
check "no production target" 1 "targets= is empty or lacks trusted-imx95-image"
mk "$d"
rm "$d/$t-$machine.rootfs-20261123000001.wic.zst"
echo bmap >"$d/$t-$machine.rootfs-20261123000001.wic.bmap"
(cd "$d" && sha256sum -- $t-* >SHA256SUMS)
run bash "$script" "$d"
check "a bmap and no image" 1 "$t: no wic or rootfs image listed"

# Only a testdata.json (named .rootfs-<ts>.), a manifest and an SBOM: no image.
mk "$d"
rm "$d/$t-$machine.rootfs-20261123000001.wic.zst"
echo td >"$d/$t-$machine.rootfs-20261123000001.testdata.json"
(cd "$d" && sha256sum -- $t-* >SHA256SUMS)
run bash "$script" "$d"
check "testdata.json, manifest and SBOM but no image" 1 "$t: no wic or rootfs image listed"

# The plain rootfs .tar (the image recipe's IMAGE_FSTYPES "tar") is an image.
pt=$t-$machine.rootfs-20261123000001.tar
mk "$d"
rm "$d/$t-$machine.rootfs-20261123000001.wic.zst"
echo plaintar >"$d/$pt"
(cd "$d" && sha256sum -- $t-* >SHA256SUMS)
run bash "$script" "$d"
check "a plain .tar as the only image" 0 "OK, 3 artefacts"
echo changed >"$d/$pt"
run bash "$script" "$d"
check "a listed plain .tar whose bytes changed" 1 "$pt" "does not match"

# A compressed rootfs archive is an image; a name that only starts like one is not.
mk "$d"
rm "$d/$t-$machine.rootfs-20261123000001.wic.zst"
echo tz >"$d/$t-$machine.rootfs-20261123000001.tar.zst"
(cd "$d" && sha256sum -- $t-* >SHA256SUMS)
run bash "$script" "$d"
check "a .tar.zst as the only image" 0 "OK, 3 artefacts"
for e in tar.zst.sig tarball tar.bmap; do
	mk "$d"
	rm "$d/$t-$machine.rootfs-20261123000001.wic.zst"
	echo x >"$d/$t-$machine.rootfs-20261123000001.$e"
	(cd "$d" && sha256sum -- $t-* >SHA256SUMS)
	run bash "$script" "$d"
	check "a .$e is not an image" 1 "$t: no wic or rootfs image listed"
done

# The three scripts carry the same image-suffix list, with the plain .tar.
sfx() { sed -n 's/^IMAGE_SUFFIXES=//p' "$1"; }
v=$(sfx "$script")
c=$(sfx "$ROOT/scripts/platform-image-repro-compare.sh")
b=$(sfx "$ROOT/scripts/platform-image-build.sh")
if [ -n "$v" ] && [ "$v" = "$c" ] && [ "$v" = "$b" ]; then pass "build, verify and compare share the image suffix list"; else fail "build, verify and compare share the image suffix list"; fi
case " ${v//\"/} " in *" .tar "*) pass "the image suffix list has the plain .tar" ;; *) fail "the image suffix list has the plain .tar" ;; esac

# The production manifest holds no debug package (named in the debug recipe).
mf=$d/$t-$machine.rootfs-20261123000001.manifest
rehash() {
	local f l=()
	cd "$d"
	for f in *; do
		case $f in SHA256SUMS | build-info.txt) ;; *) l+=("$f") ;; esac
	done
	sha256sum -- "${l[@]}" >SHA256SUMS
	cd - >/dev/null
}
mk "$d"
printf 'busybox cortexa55 1.36\ngdb cortexa55 14.2\n' >"$mf"
rehash
run bash "$script" "$d"
check "gdb in the production manifest" 1 "debug package gdb is in the production manifest" "$t-$machine.rootfs-20261123000001.manifest"

mk "$d"
printf 'busybox cortexa55 1.36\nstrace cortexa55 6.8\nimx-test cortexa55 1\n' >"$mf"
rehash
run bash "$script" "$d"
check "two debug packages" 1 "debug package strace is" "debug package imx-test is"

# tpm2-tools is added by a second IMAGE_INSTALL:append in the debug recipe
# (SPEC row ftpm, #140): the verifier reads every assignment, so it is refused.
mk "$d"
printf 'busybox cortexa55 1.36\ntpm2-tools cortexa55 5.7\n' >"$mf"
rehash
run bash "$script" "$d"
check "tpm2-tools (second debug append) in the production manifest" 1 "debug package tpm2-tools is in the production manifest"

mk "$d"
printf 'busybox cortexa55 1.36\ngdbserver cortexa55 14.2\nbash-completion all 2\n' >"$mf"
rehash
run bash "$script" "$d"
check "a prefix of a debug package name" 0 "OK, 3 artefacts"

mk "$d"
: >"$mf"
rehash
run bash "$script" "$d"
check "an empty production manifest" 1 "the production manifest is empty"

mk "$d"
rm "$mf"
rehash
run bash "$script" "$d"
check "no production manifest" 1 "no .manifest listed"

# The debug target's manifest may hold them: only the production target is read.
mk "$d"
dm=$d/trusted-imx95-image-debug-$machine.rootfs-20261123000001
printf 'busybox cortexa55 1.36\ngdb cortexa55 14.2\n' >"$dm.manifest"
sbom "$dm.spdx.json"
echo wic >"$dm.wic.zst"
rehash
sed -i "s/^targets=.*/targets=$t trusted-imx95-image-debug/" "$info"
run bash "$script" "$d"
check "debug package in the debug target's manifest" 0 "OK, 6 artefacts"

# The boot files the build publishes under their undated names are covered by
# SHA256SUMS like the images.
mk "$d"
echo boot >"$d/imx-boot.tagged"
echo kernel >"$d/Image"
echo dtb >"$d/imx95-19x19-frdm-pro.dtb"
rehash
run bash "$script" "$d"
check "an output directory with the three boot files" 0 "OK, 6 artefacts"
for bf in imx-boot.tagged Image imx95-19x19-frdm-pro.dtb; do
	mk "$d"
	echo boot >"$d/imx-boot.tagged"
	echo kernel >"$d/Image"
	echo dtb >"$d/imx95-19x19-frdm-pro.dtb"
	rehash
	echo changed >"$d/$bf"
	run bash "$script" "$d"
	check "boot file $bf no longer matches SHA256SUMS" 1 "$bf" "does not match"
done

# A package manager in the production manifest fails; the name is matched whole.
mk "$d"
printf 'busybox cortexa55 1.36\nopkg cortexa55 0.7\n' >"$mf"
rehash
run bash "$script" "$d"
check "opkg in the production manifest" 1 "package manager opkg is in the production manifest" "$t-$machine.rootfs-20261123000001.manifest"

mk "$d"
printf 'busybox cortexa55 1.36\nrpm cortexa55 4\ngdb cortexa55 14.2\n' >"$mf"
rehash
run bash "$script" "$d"
check "rpm and a debug package" 1 "package manager rpm is in" "debug package gdb is in"

mk "$d"
printf 'busybox cortexa55 1.36\nrpm-build-tools cortexa55 4\nlibdnf-conf cortexa55 1\n' >"$mf"
rehash
run bash "$script" "$d"
check "names that only contain a package manager name" 0 "OK, 3 artefacts"

mk "$d"
dm=$d/trusted-imx95-image-debug-$machine.rootfs-20261123000001
printf 'busybox cortexa55 1.36\nrpm cortexa55 4\n' >"$dm.manifest"
sbom "$dm.spdx.json"
echo wic >"$dm.wic.zst"
rehash
sed -i "s/^targets=.*/targets=$t trusted-imx95-image-debug/" "$info"
run bash "$script" "$d"
check "rpm in the debug target's manifest" 0 "OK, 6 artefacts"

# Several problems are all named.
mk "$d" yes
sed -i "s/^machine=.*/machine=other/" "$info"
echo loose >"$d/unlisted.bin"
run bash "$script" "$d"
check "every problem is named" 1 "machine differs" "platform_image_dirty=yes" "unlisted.bin"

mk "$d"
run make -s -C "$ROOT" platform-image-verify OUT="$d"
check "make platform-image-verify" 0 "OK, 3 artefacts"
run make -s -C "$ROOT" platform-image-verify
check "make without OUT" 2 "set OUT="

# OUT reaches the check as one literal argument, never as shell source: a
# double quote, a space and ;touch ...; in the path run no command (the marker
# would land in the make directory). A command-line OUT holding a dollar sign
# is refused before anything runs; the same path from the environment is
# passed on as it is.
vmark=pi-verify-meta-marker
rm -f "$ROOT/$vmark"
no_vmark() {
	if [ -e "$ROOT/$vmark" ]; then
		rm -f "$ROOT/$vmark"
		fail "$1: no command ran" "$vmark exists"
	else
		pass "$1: no command ran"
	fi
}
odd="$tmp/a\" ;touch $vmark; \`touch $vmark\` \"b"
run make -s -C "$ROOT" platform-image-verify OUT="$odd"
check "make: an OUT with shell syntax is one literal path" 2 "$odd is not a directory"
no_vmark "make: an OUT with shell syntax"
cp -R "$d" "$odd"
run make -s -C "$ROOT" platform-image-verify OUT="$odd"
check "make: an OUT with shell syntax is checked" 0 "OK, 3 artefacts"
no_vmark "make: an OUT with shell syntax, checked"
ds="$tmp/d\$(touch $vmark)x"
run make -s -C "$ROOT" platform-image-verify OUT="$ds"
check "make: a command-line OUT with a dollar sign is refused" 2 "a command-line OUT holding a dollar sign is refused" "set it in the environment"
no_vmark "make: a command-line OUT with a dollar sign"
cp -R "$d" "$ds"
run env OUT="$ds" make -s -C "$ROOT" platform-image-verify
check "make: an environment OUT with a dollar sign is passed on" 0 "OK, 3 artefacts"
no_vmark "make: an environment OUT with a dollar sign"
run make -s -C "$ROOT" platform-image-audit OUT="$odd.none"
check "make: platform-image-audit takes a literal OUT" nonzero "$odd.none"
no_vmark "make: platform-image-audit"
run make -C "$ROOT" help
check "make help lists the target" 0 "platform-image-verify"

run bash "$script"
check "no arguments" 2 "usage:"
run bash "$script" --bogus "$d"
check "an unknown option" 2 "unknown option --bogus"
run bash "$script" "$tmp/nodir"
check "a missing directory" 2 "is not a directory"
run bash "$script" "$d" "$tmp/nolock"
check "a missing lock" 2 "is not a file"

finish
