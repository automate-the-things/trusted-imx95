#!/usr/bin/env bash
# Offline checks of scripts/platform-image-repro-compare.sh (provisional,
# issue #14): synthetic output directories in
# $TMP_ROOT. No network, no bitbake.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export LC_ALL=C

script=$ROOT/scripts/platform-image-repro-compare.sh
tmp=$TMP_ROOT

# mk DIR [SECONDS] [SDE]: two artefacts, SHA256SUMS and build-info.txt.
mk() {
	rm -rf "$1"
	mkdir -p "$1"
	echo wic >"$1/img-m.wic.zst"
	echo tar >"$1/img-m.rootfs.tar.zst"
	(cd "$1" && sha256sum -- img-m.* >SHA256SUMS)
	printf '%s\n' "# build-info" "machine=m" "targets=img" "SOURCE_DATE_EPOCH=${3:-1700000000}" \
		"build_seconds=${2:-10}" "checkout_commit=abc" "layer_x_commit=def" >"$1/build-info.txt"
}
# rehash DIR: rewrite DIR/SHA256SUMS from the files.
rehash() { (cd "$1" && sha256sum -- img-m.* >SHA256SUMS); }
sum() { local s; s=$(sha256sum <"$1"); echo "${s%% *}"; }

a=$tmp/a
b=$tmp/b

mk "$a"
mk "$b" 99
run bash "$script" "$a" "$b"
check "identical dirs (build_seconds differs only)" 0 "platform-image-repro: OK, 2 artefacts identical"

mk "$a"
mk "$b"
echo other >"$b/img-m.wic.zst"
rehash "$b"
ha=$(sum "$a/img-m.wic.zst")
hb=$(sum "$b/img-m.wic.zst")
run bash "$script" "$a" "$b"
check "one artefact differs" 1 "img-m.wic.zst differs" "$ha" "$hb"
expect "the identical artefact is not named" test "${OUT##*img-m.rootfs.tar.zst*}" = "$OUT"

run bash "$script" --allow img-m.wic.zst "$a" "$b"
check "--allow is an unknown option" 2 "unknown option --allow"

# The plain rootfs .tar (the image recipe's IMAGE_FSTYPES "tar") alongside the .tar.zst.
for x in "$a" "$b"; do
	mk "$x"
	echo plaintar >"$x/img-m.rootfs.tar"
	rehash "$x"
done
run bash "$script" "$a" "$b"
check "a plain .tar alongside the .tar.zst: identical" 0 "platform-image-repro: OK, 3 artefacts identical"
echo other >"$b/img-m.rootfs.tar"
rehash "$b"
ha=$(sum "$a/img-m.rootfs.tar")
hb=$(sum "$b/img-m.rootfs.tar")
run bash "$script" "$a" "$b"
check "the plain .tar alone differs" 1 "img-m.rootfs.tar differs" "$ha" "$hb"
expect "the plain .tar differs: the identical .tar.zst is not named" test "${OUT##*img-m.rootfs.tar.zst*}" = "$OUT"
# A plain .tar is an image of its own for the target.
for x in "$a" "$b"; do
	mk "$x"
	rm "$x/img-m.wic.zst" "$x/img-m.rootfs.tar.zst"
	echo plaintar >"$x/img-m.rootfs.tar"
	rehash "$x"
done
run bash "$script" "$a" "$b"
check "a plain .tar as the only image" 0 "platform-image-repro: OK, 1 artefacts identical"

mk "$a"
mk "$b"
echo more >"$b/img-m.extra.zst"
rehash "$b"
run bash "$script" "$a" "$b"
check "an artefact only in one dir" 1 "img-m.extra.zst: only in $b"

mk "$a"
mk "$b"
echo tampered >"$b/img-m.wic.zst"
run bash "$script" "$a" "$b"
check "bytes no longer match the dir's SHA256SUMS" 1 "img-m.wic.zst: bytes do not match"

mk "$a"
mk "$b"
echo loose >"$b/unlisted.bin"
run bash "$script" "$a" "$b"
check "a file not listed in SHA256SUMS" 1 "unlisted.bin: in $b but not listed"

mk "$a"
mk "$b"
rm "$b/img-m.rootfs.tar.zst"
run bash "$script" "$a" "$b"
check "a listed file is missing" 1 "img-m.rootfs.tar.zst: listed in"

mk "$a"
mk "$b" 10 1700000001
run bash "$script" "$a" "$b"
check "SOURCE_DATE_EPOCH differs" 1 "build-info SOURCE_DATE_EPOCH differs" "1700000000" "1700000001"

mk "$a"
mk "$b"
printf 'layer_y_commit=zzz\n' >>"$b/build-info.txt"
run bash "$script" "$a" "$b"
check "build-info has an extra line" 1 "build-info.txt has"

# build-info.txt that cannot be read or lacks a required key fails the compare
# (it never skips the metadata comparison and prints OK).
# Only the compare script's success line counts: at line start, its exact
# wording. The letters OK elsewhere (random mktemp directory names) do not.
nl=$'\n'
has_success_line() {
	[[ "$nl$1" =~ $nl"platform-image-repro: OK, "[0-9]+" artefacts identical"($nl|$) ]]
}
no_success_line() { ! has_success_line "$1"; }
noinfo() { expect "$1: no OK line printed" no_success_line "$OUT"; }
# Self-checks: a path holding OK is no success line; the success line is.
expect "noinfo self-check: OK inside a path passes" \
	no_success_line "platform-image-repro: /tmp/tmp.OKab12/a/build-info.txt: missing"
expect "noinfo self-check: OK in a path after a line passes" \
	no_success_line "first line${nl}/tmp/OK/b: missing"
expect "noinfo self-check: the success line fails" \
	has_success_line "platform-image-repro: OK, 3 artefacts identical"
expect "noinfo self-check: the success line after another line fails" \
	has_success_line "note: /tmp/OK${nl}platform-image-repro: OK, 12 artefacts identical"
expect "noinfo self-check: the success line indented passes" \
	no_success_line " platform-image-repro: OK, 3 artefacts identical"
mk "$a"
mk "$b"
rm "$b/build-info.txt"
run bash "$script" "$a" "$b"
check "build-info.txt missing" 1 "$b/build-info.txt: missing"
noinfo "build-info.txt missing"
mkdir "$b/build-info.txt"
run bash "$script" "$a" "$b"
check "build-info.txt is a directory" 1 "$b/build-info.txt: not a regular file"
noinfo "build-info.txt is a directory"
# run_unreadable: runs the compare of $a and $b for the mode 000 cases. As
# root, mode 000 denies nothing, so the compare runs as uid/gid 65534 with no
# supplementary groups and sees a real EACCES: the temp tree is made searchable
# by that uid and the script is a readable copy in it. A failure to drop the
# privileges fails the case (exit 125, or 127 with no python3); it never skips.
run_unreadable() {
	if [ "$(id -u)" -ne 0 ]; then
		run bash "$script" "$a" "$b"
		return
	fi
	chmod o+x "$tmp" "$a" "$b"
	cp "$script" "$tmp/repro-compare.sh"
	chmod 644 "$tmp/repro-compare.sh"
	run python3 -I -c '
import os, sys
try:
    os.chdir("/")
    os.setgroups([])
    os.setgid(65534)
    os.setuid(65534)
except OSError as e:
    print("run_unreadable: cannot drop privileges: %s" % e, file=sys.stderr)
    sys.exit(125)
if 0 in (os.getuid(), os.geteuid(), os.getgid(), os.getegid()):
    print("run_unreadable: still root", file=sys.stderr)
    sys.exit(125)
os.execvp(sys.argv[1], sys.argv[1:])
' bash "$tmp/repro-compare.sh" "$a" "$b"
}
mk "$b"
chmod 000 "$b/build-info.txt"
run_unreadable
check "build-info.txt unreadable" 1 "$b/build-info.txt: cannot be read"
noinfo "build-info.txt unreadable"
chmod 644 "$b/build-info.txt"
: >"$b/build-info.txt"
run bash "$script" "$a" "$b"
check "build-info.txt empty" 1 "$b/build-info.txt: empty"
noinfo "build-info.txt empty"
mk "$b"
printf '%s\n' "# build-info" "build_seconds=1" "layer_x_commit=def" >"$b/build-info.txt"
run bash "$script" "$a" "$b"
check "build-info.txt without SOURCE_DATE_EPOCH" 1 "$b/build-info.txt: no SOURCE_DATE_EPOCH"
noinfo "build-info.txt without SOURCE_DATE_EPOCH"
printf '%s\n' "# build-info" "SOURCE_DATE_EPOCH=1700000000" "checkout_commit=abc" >"$b/build-info.txt"
run bash "$script" "$a" "$b"
check "build-info.txt without a layer revision" 1 "$b/build-info.txt: no layer_<name>_commit"
noinfo "build-info.txt without a layer revision"
mk "$a"
chmod 000 "$a/build-info.txt"
mk "$b"
run_unreadable
check "first dir's build-info.txt unreadable" 1 "$a/build-info.txt: cannot be read"
chmod 644 "$a/build-info.txt"

# Yocto's names carry the build timestamp (.rootfs-<14 digits>.<ext>): two
# builds made at different times compare by the name without it.
# mkts DIR TIMESTAMP [TAR-CONTENT]
mkts() {
	rm -rf "$1"
	mkdir -p "$1"
	echo wic >"$1/img-m.rootfs-$2.wic.zst"
	echo "${3:-tar}" >"$1/img-m.rootfs-$2.tar.zst"
	echo ext4 >"$1/img-m.rootfs-$2.ext4"
	(cd "$1" && sha256sum -- img-m.* >SHA256SUMS)
	printf '%s\n' "# build-info" "machine=m" "targets=img" "SOURCE_DATE_EPOCH=1700000000" "layer_x_commit=def" >"$1/build-info.txt"
}

# mksbom DIR TIMESTAMP [SPDX-CONTENT]: mkts, plus the package manifest and the
# SPDX SBOM under the same timestamped names, listed in SHA256SUMS.
mksbom() {
	mkts "$1" "$2"
	echo mf >"$1/img-m.rootfs-$2.manifest"
	printf '{"version":"%s"}\n' "${3:-spdx}" >"$1/img-m.rootfs-$2.spdx.json"
	(cd "$1" && sha256sum -- img-m.* >SHA256SUMS)
}
mkts "$a" 20261123000001
mkts "$b" 20261123000002
run bash "$script" "$a" "$b"
check "identical bytes, different timestamps" 0 "3 artefacts identical"
mkts "$b" 20261123000002 other
run bash "$script" "$a" "$b"
check "different bytes, different timestamps: names the member" 1 "img-m.rootfs.tar.zst differs"

# The boot files the build publishes under their undated names (no target
# prefix, no timestamp). mkboot DIR TIMESTAMP [IMX-BOOT-CONTENT]
mkboot() {
	mkts "$1" "$2"
	echo "${3:-boot}" >"$1/imx-boot.tagged"
	echo kernel >"$1/Image"
	echo dtb >"$1/imx95-19x19-frdm-pro.dtb"
	(cd "$1" && sha256sum -- img-m.* imx-boot.tagged Image imx95-19x19-frdm-pro.dtb >SHA256SUMS)
}
mkboot "$a" 20261123000001
mkboot "$b" 20261123000002
run bash "$script" "$a" "$b"
check "boot files identical, different timestamps" 0 "6 artefacts identical"
mkboot "$b" 20261123000002 other
ha=$(sum "$a/imx-boot.tagged")
hb=$(sum "$b/imx-boot.tagged")
run bash "$script" "$a" "$b"
check "the two builds' imx-boot.tagged differ" 1 "imx-boot.tagged differs" "$ha" "$hb"
expect "imx-boot.tagged differs: the identical Image is not named" test "${OUT##*Image*}" = "$OUT"
rm "$b/Image"
(cd "$b" && sha256sum -- img-m.* imx-boot.tagged imx95-19x19-frdm-pro.dtb >SHA256SUMS)
run bash "$script" "$a" "$b"
check "the kernel Image only in one build" 1 "Image: only in $a"
mkts "$b" 20261123000002
rm "$b/img-m.rootfs-20261123000002.ext4"
(cd "$b" && sha256sum -- img-m.* >SHA256SUMS)
run bash "$script" "$a" "$b"
check "a member missing from one build: named" 1 "img-m.rootfs.ext4: only in $a"

# The SBOM and the package manifest are compared like any artefact.
mksbom "$a" 20261123000001
mksbom "$b" 20261123000002
run bash "$script" "$a" "$b"
check "identical SBOM and manifest, different timestamps" 0 "5 artefacts identical"
mksbom "$b" 20261123000002 spdx-changed
run bash "$script" "$a" "$b"
check "an SBOM with one changed byte: names the .spdx.json member" 1 "img-m.rootfs.spdx.json differs"

# An SBOM is compared normalised: the same graph in another element order and
# with other CreationInfo numbering is equal; a changed package version is not.
sbom() { # DIR TIMESTAMP JSON
	mkts "$1" "$2"
	printf '%s\n' "$3" >"$1/img-m.rootfs-$2.spdx.json"
	(cd "$1" && sha256sum -- img-m.* >SHA256SUMS)
}
ci1='{"@id":"_:CreationInfo_1","type":"CreationInfo","created":"2026-11-23T00:00:00Z"}'
ci2='{"@id":"_:CreationInfo_2","type":"CreationInfo","created":"2026-11-24T00:00:00Z"}'
pa='{"spdxId":"urn:p:a","type":"software_Package","name":"a","software_packageVersion":"1.0","creationInfo":"_:CreationInfo_1"}'
pb='{"spdxId":"urn:p:b","type":"software_Package","name":"b","software_packageVersion":"2.0","creationInfo":"_:CreationInfo_2"}'
sbom "$a" 20261123000001 "{\"@graph\":[$ci1,$ci2,$pa,$pb],\"rootElement\":[\"urn:p:a\",\"urn:p:b\"]}"
# b: reversed graph, the two CreationInfo blank nodes numbered 7 and 3 instead of 1 and 2.
sbom "$b" 20261123000002 "{\"@graph\":[${pb//CreationInfo_2/CreationInfo_3},${pa//CreationInfo_1/CreationInfo_7},${ci2//CreationInfo_2/CreationInfo_3},${ci1//CreationInfo_1/CreationInfo_7}],\"rootElement\":[\"urn:p:b\",\"urn:p:a\"]}"
run bash "$script" "$a" "$b"
check "SBOMs differing only in element order and CreationInfo numbering compare equal" 0 "OK, 4 artefacts identical"
sbom "$b" 20261123000002 "{\"@graph\":[${pb//CreationInfo_2/CreationInfo_3},${pa//CreationInfo_1/CreationInfo_7},${ci2//CreationInfo_2/CreationInfo_3},${ci1//CreationInfo_1/CreationInfo_7}],\"rootElement\":[\"urn:p:b\",\"urn:p:a\"]}"
sed_v=${pa//1.0/1.1}
sbom "$b" 20261123000002 "{\"@graph\":[${pb//CreationInfo_2/CreationInfo_3},${sed_v//CreationInfo_1/CreationInfo_7},${ci2//CreationInfo_2/CreationInfo_3},${ci1//CreationInfo_1/CreationInfo_7}],\"rootElement\":[\"urn:p:b\",\"urn:p:a\"]}"
run bash "$script" "$a" "$b"
check "an SBOM with a changed package version differs" 1 "img-m.rootfs.spdx.json differs"

# The task hash in an id ("<prefix>/<pn>-<uuid>/<64 hex>/<suffix>", OE-core's
# sbom30.py new_spdxid) differs from build to build and is stripped from ids and
# references; the ids here are synthetic.
h1=$(printf 'a%.0s' $(seq 64))
h2=$(printf 'b%.0s' $(seq 64))
uid=12345678-1234-1234-1234-123456789abc
idsbom() { # PREFIX HASH VERSION: one package and a reference to it
	printf '{"@graph":[{"spdxId":"%s/%s/package/a","type":"software_Package","name":"a","software_packageVersion":"%s"}],"rootElement":["%s/%s/package/a"]}' \
		"$1" "$2" "$3" "$1" "$2"
}
sbom "$a" 20261123000001 "$(idsbom "https://example.invalid/spdx/pkg-$uid" "$h1" 1.0)"
sbom "$b" 20261123000002 "$(idsbom "https://example.invalid/spdx/pkg-$uid" "$h2" 1.0)"
run bash "$script" "$a" "$b"
check "SBOMs whose ids differ only in the task-hash segment compare equal" 0 "OK, 4 artefacts identical"
sbom "$b" 20261123000002 "$(idsbom "https://example.invalid/spdx/pkg-$uid" "$h2" 1.1)"
run bash "$script" "$a" "$b"
check "the same pair with a changed package version differs" 1 "img-m.rootfs.spdx.json differs"
# A 64-hex segment that does not follow a <pn>-<uuid> segment is not stripped.
sbom "$a" 20261123000001 "$(idsbom "https://example.invalid/spdx/pkg" "$h1" 1.0)"
sbom "$b" 20261123000002 "$(idsbom "https://example.invalid/spdx/pkg" "$h2" 1.0)"
run bash "$script" "$a" "$b"
check "a hex segment not after <pn>-<uuid> is kept: the SBOMs differ" 1 "img-m.rootfs.spdx.json differs"
# The same text in a non-id field (a download location) is not stripped.
locsbom() { # HASH: ids identical, only the download location digest varies
	printf '{"@graph":[{"spdxId":"https://example.invalid/spdx/pkg-%s/%s/package/a","type":"software_Package","name":"a","software_downloadLocation":"https://example.invalid/spdx/pkg-%s/%s/source.tar.gz"}]}' \
		"$uid" "$h1" "$uid" "$1"
}
sbom "$a" 20261123000001 "$(locsbom "$h1")"
sbom "$b" 20261123000002 "$(locsbom "$h2")"
run bash "$script" "$a" "$b"
check "a digest differing only in a non-id field (download location) differs" 1 "img-m.rootfs.spdx.json differs"

# A shared element is owned by the recipe whose task ran first: a licence id's
# <pn>-<uuid> owner segment, the hash ending a relationship id, the CreationInfo
# "created" time and the image build stamp differ between two builds of the same
# graph (the relationship hash is replaced by one derived from the relationship's
# content, the others by constants); the ids here are synthetic.
shbom() { # LICENCE-OWNER RELATIONSHIP-HASH CREATED STAMP LICENCE-EXPRESSION [DOWNLOAD-LOCATION]
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH lic=http://spdx.org/spdxdocs/$1/UNIHASH/license/3_28_0/MIT
	printf '{"@graph":[{"@id":"_:C1","type":"CreationInfo","created":"%s"},' "$3"
	printf '{"spdxId":"%s","type":"simplelicensing_LicenseExpression","simplelicensing_licenseExpression":"%s","creationInfo":"_:C1"},' "$lic" "$5"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/a","to":["%s"],"creationInfo":"_:C1"},' "$ns" "$2" "$ns" "$lic"
	printf '{"spdxId":"%s/image/img-m_rootfs-%s_wic","name":"img-m.rootfs-%s.wic","software_downloadLocation":"%s","type":"software_File"}]}' "$ns" "$4" "$4" "${6:-https://example.invalid/img.tar.gz}"
}
sbom "$a" 20261123000001 "$(shbom "acl-$uid" 0123456789abcdef0123456789abcdef 2025-02-27T16:29:06Z 20261123000001 MIT)"
sbom "$b" 20261123000002 "$(shbom "attr-87654321-4321-4321-4321-cba987654321" fedcba9876543210fedcba9876543210 2011-04-05T23:00:00Z 20261123000002 MIT)"
run bash "$script" "$a" "$b"
check "SBOMs differing only in licence owner, relationship hash, created time and build stamp compare equal" 0 "OK, 4 artefacts identical"
sbom "$b" 20261123000002 "$(shbom "attr-87654321-4321-4321-4321-cba987654321" fedcba9876543210fedcba9876543210 2011-04-05T23:00:00Z 20261123000002 Apache-2.0)"
run bash "$script" "$a" "$b"
check "the same pair with a changed licence expression differs" 1 "img-m.rootfs.spdx.json differs"
# A relationship id's hash is replaced by one derived from the relationship's
# own content, not by one constant: with two relationships R1 (a to l) and R2
# (b to l), the SBOMs differ when an element lists R1 in one and R2 in the other.
relbom() { # HASH-OF-R1 HASH-OF-R2 HASH-LISTED
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH
	printf '{"@graph":['
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/a","to":["%s/license/l"]},' "$ns" "$1" "$ns" "$ns"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/b","to":["%s/license/l"]},' "$ns" "$2" "$ns" "$ns"
	printf '{"spdxId":"%s/image/img-m_rootfs_wic","name":"img-m.rootfs.wic","type":"software_File","element":["%s/relationship/%s"]}]}' "$ns" "$ns" "$3"
}
sbom "$a" 20261123000001 "$(relbom aaaa1111 bbbb2222 aaaa1111)"
sbom "$b" 20261123000002 "$(relbom cccc3333 dddd4444 cccc3333)"
run bash "$script" "$a" "$b"
check "relationships with other hashes, the same one listed, compare equal" 0 "OK, 4 artefacts identical"
sbom "$b" 20261123000002 "$(relbom cccc3333 dddd4444 dddd4444)"
run bash "$script" "$a" "$b"
check "an element listing the other relationship differs" 1 "img-m.rootfs.spdx.json differs"
# A relationship that references another relationship is refused: ids derived
# for relationships that refer to one another need graph canonicalisation (a
# round-by-round derivation collapses distinct cycles and depends on the order
# of the old ids), and a gate that publishes on a pass must not guess.
relbom2() { # HASH-R1 HASH-R2 HASH-Q1 HASH-Q2 HASH-LISTED
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH
	printf '{"@graph":['
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/a","to":["%s/license/l"]},' "$ns" "$1" "$ns" "$ns"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/b","to":["%s/license/l"]},' "$ns" "$2" "$ns" "$ns"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/relationship/%s","to":["%s/license/l"]},' "$ns" "$3" "$ns" "$1" "$ns"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/relationship/%s","to":["%s/license/l"]},' "$ns" "$4" "$ns" "$2" "$ns"
	printf '{"spdxId":"%s/image/img-m_rootfs_wic","name":"img-m.rootfs.wic","type":"software_File","rootElement":["%s/relationship/%s"]}]}' "$ns" "$ns" "$5"
}
sbom "$a" 20261123000001 "$(relbom2 aaaa1111 bbbb2222 eeee5555 ffff6666 eeee5555)"
sbom "$b" 20261123000002 "$(relbom2 cccc3333 dddd4444 gggg7777 hhhh8888 gggg7777)"
run bash "$script" "$a" "$b"
check "a relationship referencing a relationship is refused" 1 "unsupported: relationship references relationship"
# Two relationships referencing each other (a cycle) are refused too.
relcyc() { # HASH-X HASH-Y HASH-LISTED
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH
	printf '{"@graph":['
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/relationship/%s","to":["%s/license/l"]},' "$ns" "$1" "$ns" "$2" "$ns"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"dependsOn","from":"%s/relationship/%s","to":["%s/license/l"]},' "$ns" "$2" "$ns" "$1" "$ns"
	printf '{"spdxId":"%s/image/img-m_rootfs_wic","name":"img-m.rootfs.wic","type":"software_File","rootElement":["%s/relationship/%s"]}]}' "$ns" "$ns" "$3"
}
sbom "$a" 20261123000001 "$(relcyc aaaa1111 bbbb2222 aaaa1111)"
sbom "$b" 20261123000002 "$(relcyc cccc3333 dddd4444 cccc3333)"
run bash "$script" "$a" "$b"
check "a relationship cycle is refused" 1 "unsupported: relationship references relationship"
# Four relationships in one 4-cycle against four in two 2-cycles, every other
# field equal, must never compare equal (they are refused).
rel4() { # MODE: one4 or two2; ids r1..r4 with one hash each
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH i n
	printf '{"@graph":['
	for i in 1 2 3 4; do
		case $1/$i in
		one4/*) n=$((i % 4 + 1)) ;;
		two2/1) n=2 ;;
		two2/2) n=1 ;;
		two2/3) n=4 ;;
		two2/4) n=3 ;;
		esac
		printf '{"spdxId":"%s/relationship/h%s%s","type":"Relationship","relationshipType":"contains","from":"%s/relationship/h%s%s","to":["%s/license/l"]},' "$ns" "$i" "$2" "$ns" "$n" "$2" "$ns"
	done
	printf '{"spdxId":"%s/image/img-m_rootfs_wic","name":"img-m.rootfs.wic","type":"software_File"}]}' "$ns"
}
sbom "$a" 20261123000001 "$(rel4 one4 x)"
sbom "$b" 20261123000002 "$(rel4 two2 y)"
run bash "$script" "$a" "$b"
check "a 4-cycle against two 2-cycles does not compare equal" 1 "unsupported: relationship references relationship"
# A relationship whose "to" array lists two relationships is refused, whichever
# order their old ids are in.
relto() { # HASH-R1 HASH-R2
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH
	printf '{"@graph":['
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/package/a","to":["%s/license/l"]},' "$ns" "$1" "$ns" "$ns"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/package/b","to":["%s/license/l"]},' "$ns" "$2" "$ns" "$ns"
	printf '{"spdxId":"%s/relationship/qqqq","type":"Relationship","relationshipType":"contains","from":"%s/package/c","to":["%s/relationship/%s","%s/relationship/%s"]}]}' "$ns" "$ns" "$ns" "$1" "$ns" "$2"
}
sbom "$a" 20261123000001 "$(relto aaaa1111 bbbb2222)"
sbom "$b" 20261123000002 "$(relto bbbb2222 aaaa1111)"
run bash "$script" "$a" "$b"
check "a relationship listing two relationships in its to array is refused" 1 "unsupported: relationship references relationship"
# Plain data is never read as a reference (#266): a relationship whose
# description equals another relationship's id (or ends like one) is not a
# relationship that references a relationship, so the SBOM compares equal to
# itself and to an identical copy.
reldesc() { # HASH-R1 HASH-R2
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH
	printf '{"@graph":['
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/package/a","to":["%s/license/l"],"description":"%s/relationship/%s","summary":"see relationship/%s"},' "$ns" "$1" "$ns" "$ns" "$ns" "$2" "$2"
	printf '{"spdxId":"%s/relationship/%s","type":"Relationship","relationshipType":"contains","from":"%s/package/b","to":["%s/license/l"],"name":"%s/relationship/%s"}]}' "$ns" "$2" "$ns" "$ns" "$ns" "$1"
}
sbom "$a" 20261123000001 "$(reldesc aaaa1111 bbbb2222)"
sbom "$b" 20261123000002 "$(reldesc aaaa1111 bbbb2222)"
run bash "$script" "$a" "$b"
check "a relationship description equal to a relationship id compares equal to an identical copy" 0 "OK, 4 artefacts identical"
run bash "$script" "$a" "$a"
check "a relationship description equal to a relationship id compares equal to itself" 0 "OK, 4 artefacts identical"
# The stamp is normalised only in names and ids: a download location that
# differs only in a rootfs-<14 digits> pattern is a real difference.
sbom "$a" 20261123000001 "$(shbom "acl-$uid" 0123456789abcdef0123456789abcdef 2025-02-27T16:29:06Z 20261123000001 MIT https://example.invalid/rootfs-20261123000001.tar.gz)"
sbom "$b" 20261123000002 "$(shbom "acl-$uid" 0123456789abcdef0123456789abcdef 2025-02-27T16:29:06Z 20261123000002 MIT https://example.invalid/rootfs-20261123000002.tar.gz)"
run bash "$script" "$a" "$b"
check "SBOMs differing in a download location by a rootfs stamp differ" 1 "img-m.rootfs.spdx.json differs"
# The stamp is normalised only for the image's own elements (document, sbom,
# image files): a package whose name (and id) differ only in the stamp is a
# real difference, and so is a package whose name alone differs.
pkgbom() { # STAMP-IN-ID STAMP-IN-NAME
	local ns=http://spdx.org/spdxdocs/img-$uid/UNIHASH
	printf '{"@graph":[{"spdxId":"%s/package/sdk_rootfs-%s","name":"sdk.rootfs-%s","type":"software_Package"}]}' "$ns" "$1" "$2"
}
sbom "$a" 20261123000001 "$(pkgbom 20261123000001 20261123000001)"
sbom "$b" 20261123000002 "$(pkgbom 20261123000002 20261123000002)"
run bash "$script" "$a" "$b"
check "packages named sdk.rootfs-<stamp> with different stamps differ" 1 "img-m.rootfs.spdx.json differs"
sbom "$a" 20261123000001 "$(pkgbom 20261123000001 20261123000001)"
sbom "$b" 20261123000002 "$(pkgbom 20261123000001 20261123000002)"
run bash "$script" "$a" "$b"
check "packages with the same id and names differing in the stamp differ" 1 "img-m.rootfs.spdx.json differs"
# A string that equals a relationship id in a field that is not a reference
# (a download location) is data: it is not rewritten to the canonical id, so
# changing it together with the relationship hash is a real difference.
sbom "$a" 20261123000001 "$(shbom "acl-$uid" 0123456789abcdef0123456789abcdef 2025-02-27T16:29:06Z 20261123000001 MIT "http://spdx.org/spdxdocs/img-$uid/UNIHASH/relationship/0123456789abcdef0123456789abcdef")"
sbom "$b" 20261123000002 "$(shbom "acl-$uid" fedcba9876543210fedcba9876543210 2025-02-27T16:29:06Z 20261123000002 MIT "http://spdx.org/spdxdocs/img-$uid/UNIHASH/relationship/fedcba9876543210fedcba9876543210")"
run bash "$script" "$a" "$b"
check "a download location equal to a relationship id is not rewritten and differs" 1 "img-m.rootfs.spdx.json differs"
# The same pair with a download location that does not change compares equal.
sbom "$a" 20261123000001 "$(shbom "acl-$uid" 0123456789abcdef0123456789abcdef 2025-02-27T16:29:06Z 20261123000001 MIT "http://spdx.org/spdxdocs/img-$uid/UNIHASH/relationship/same")"
sbom "$b" 20261123000002 "$(shbom "acl-$uid" fedcba9876543210fedcba9876543210 2025-02-27T16:29:06Z 20261123000002 MIT "http://spdx.org/spdxdocs/img-$uid/UNIHASH/relationship/same")"
run bash "$script" "$a" "$b"
check "the image element's stamped name and id and a constant look-alike location compare equal" 0 "OK, 4 artefacts identical"

# Nothing to compare is a failure, never "0 artefacts identical".
mk "$a"
mk "$b"
: >"$a/SHA256SUMS"
rm -f "$a"/img-m.*
: >"$b/SHA256SUMS"
rm -f "$b"/img-m.*
run bash "$script" "$a" "$b"
check "both SHA256SUMS empty" 1 "no artefact to compare: both SHA256SUMS are empty" "$a" "$b"
noinfo "both SHA256SUMS empty"
mk "$b"
run bash "$script" "$a" "$b"
check "one SHA256SUMS empty, the other populated" 1 "only in $b"
noinfo "one SHA256SUMS empty"

# A target with only a bmap, manifest and SBOM (identical in both) is no image.
for d in "$a" "$b"; do
	mk "$d"
	rm "$d"/img-m.*
	echo bmap >"$d/img-m.rootfs-20261123000001.wic.bmap"
	echo mf >"$d/img-m.rootfs-20261123000001.manifest"
	echo '{"version":"spdx"}' >"$d/img-m.rootfs-20261123000001.spdx.json"
	(cd "$d" && sha256sum -- img-m.* >SHA256SUMS)
done
run bash "$script" "$a" "$b"
check "metadata only, no image: fails" 1 "no wic or rootfs image listed for target img"
# A .rootfs-<ts>.testdata.json in place of the bmap is no image either.
for d in "$a" "$b"; do
	rm "$d/img-m.rootfs-20261123000001.wic.bmap"
	echo td >"$d/img-m.rootfs-20261123000001.testdata.json"
	(cd "$d" && sha256sum -- img-m.* >SHA256SUMS)
done
run bash "$script" "$a" "$b"
check "testdata.json, manifest and SBOM, no image: fails" 1 "no wic or rootfs image listed for target img"
# A requested debug target with no image at all, though the production one has.
for d in "$a" "$b"; do
	mk "$d"
	printf '%s\n' "# build-info" "machine=m" "targets=img img-debug" "SOURCE_DATE_EPOCH=1700000000" \
		"layer_x_commit=def" >"$d/build-info.txt"
done
run bash "$script" "$a" "$b"
check "a requested target with no image: fails" 1 "no wic or rootfs image listed for target img-debug"
# An empty targets= line.
for d in "$a" "$b"; do
	mk "$d"
	printf '%s\n' "# build-info" "machine=m" "targets=" "SOURCE_DATE_EPOCH=1700000000" \
		"layer_x_commit=def" >"$d/build-info.txt"
done
run bash "$script" "$a" "$b"
check "empty targets=: fails" 1 "targets= is empty or missing"

run bash "$script" "$a"
check "a missing argument" 2 "need exactly two output directories"
run bash "$script"
check "no arguments" 2 "usage:"
run bash "$script" --allow
check "--allow without a name" 2 "unknown option --allow"
run bash "$script" --bogus "$a" "$b"
check "an unknown option" 2 "unknown option --bogus"
run bash "$script" "$a" "$tmp/nodir"
check "a missing directory" 2 "is not a directory"

finish
