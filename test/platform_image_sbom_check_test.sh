#!/usr/bin/env bash
# test/platform_image_sbom_check_test.sh: scripts/platform-image-sbom-check.py
# against synthetic manifests and SPDX 3.0 graphs in the OE-core image SBOM
# shape (docs/platform-image/sbom-check.md). Offline; every input is written
# at run time under TMP_ROOT with example.invalid ids.
set -euo pipefail
# shellcheck source=test/lib.sh
source "$(dirname "$0")/lib.sh"

SC="$ROOT/scripts/platform-image-sbom-check.py"
command -v python3 >/dev/null || { fail "python3 present"; finish; }

# pair DIR STEM SPEC...: writes DIR/STEM.manifest and DIR/STEM.spdx.json.
# SPEC is NAME|MANIFEST-VERSION|SBOM-VERSION|LICENCE: MANIFEST-VERSION "-"
# leaves the package out of the manifest, SBOM-VERSION "-" leaves it out of the
# SBOM, LICENCE "-" gives it no hasDeclaredLicense relationship. The rootfs
# package (purpose archive), its build (hasOutput) and the build's hasInput to
# every package follow create_rootfs_spdx and collect_build_package_inputs.
# NAME@K gives a second SBOM record of NAME its own element id; SBOM-VERSION
# "~V" writes the package at version V but leaves it out of the build's
# hasInput (present, not installed); NO_ROOTFS=1 omits the build's hasOutput
# to the rootfs, so the SBOM has no rootfs build.
pair() {
	local dir=$1 stem=$2 ns=https://example.invalid/spdxdocs/$2 spec n mv sv lic src inputs=
	shift 2
	mkdir -p "$dir"
	: >"$dir/$stem.manifest"
	{
		printf '{"@context":"https://spdx.org/rdf/3.0.1/spdx-context.jsonld","@graph":['
		printf '{"@id":"_:C1","type":"CreationInfo","created":"2026-01-01T00:00:00Z"},'
		printf '{"spdxId":"%s/sbom","type":"software_Sbom","rootElement":["%s/rootfs"],"creationInfo":"_:C1"},' "$ns" "$ns"
		printf '{"spdxId":"%s/rootfs","type":"software_Package","name":"img","software_primaryPurpose":"archive","creationInfo":"_:C1"},' "$ns"
		printf '{"spdxId":"%s/build/rootfs","type":"build_Build","build_buildType":"https://example.invalid/bitbake/do_create_rootfs_spdx/rootfs","creationInfo":"_:C1"},' "$ns"
		[ -n "${NO_ROOTFS:-}" ] ||
			printf '{"spdxId":"%s/relationship/out","type":"LifecycleScopedRelationship","relationshipType":"hasOutput","scope":"build","from":"%s/build/rootfs","to":["%s/rootfs"],"creationInfo":"_:C1"},' "$ns" "$ns" "$ns"
		# SHARED_IN=1: every recipe build also takes one shared input element
		# (a download or patch two recipes both use).
		[ -z "${SHARED_IN:-}" ] ||
			printf '{"spdxId":"%s/file/shared","type":"software_File","name":"shared.patch","creationInfo":"_:C1"},' "$ns"
		for spec in "$@"; do
			src=
			IFS='|' read -r id mv sv lic src <<<"$spec"
			n=${id%@*}
			# The package's own recipe build takes its source: the fifth field,
			# else SRC_LOC for every package. Another package's source is not it.
			src=${src:-${SRC_LOC:-}}
			if [ -n "$src" ] && [ "$sv" != - ]; then
				printf '{"spdxId":"%s/source/%s","type":"software_Package","name":"src","software_downloadLocation":"%s","software_primaryPurpose":"source","creationInfo":"_:C1"},' "$ns" "$id" "$src"
				printf '{"spdxId":"%s/build/%s","type":"build_Build","build_buildType":"https://example.invalid/bitbake/do_create_spdx/%s","creationInfo":"_:C1"},' "$ns" "$id" "$n"
				printf '{"spdxId":"%s/relationship/src-%s","type":"LifecycleScopedRelationship","relationshipType":"hasInput","scope":"build","from":"%s/build/%s","to":["%s/source/%s"],"creationInfo":"_:C1"},' "$ns" "$id" "$ns" "$id" "$ns" "$id"
				printf '{"spdxId":"%s/relationship/pout-%s","type":"LifecycleScopedRelationship","relationshipType":"hasOutput","scope":"build","from":"%s/build/%s","to":["%s/package/%s"],"creationInfo":"_:C1"},' "$ns" "$id" "$ns" "$id" "$ns" "$id"
				[ -z "${SHARED_IN:-}" ] ||
					printf '{"spdxId":"%s/relationship/shared-%s","type":"LifecycleScopedRelationship","relationshipType":"hasInput","scope":"build","from":"%s/build/%s","to":["%s/file/shared"],"creationInfo":"_:C1"},' "$ns" "$id" "$ns" "$id" "$ns"
			fi
			[ "$mv" = - ] || printf '%s aarch64 %s\n' "$n" "$mv" >>"$dir/$stem.manifest"
			[ "$sv" != - ] || continue
			case $sv in
			'~'*) sv=${sv#\~} ;;
			*) inputs+="${inputs:+,}\"$ns/package/$id\"" ;;
			esac
			printf '{"spdxId":"%s/package/%s","type":"software_Package","name":"%s","software_packageVersion":"%s","software_primaryPurpose":"install","creationInfo":"_:C1"},' "$ns" "$id" "$n" "$sv"
			[ "$lic" != - ] || continue
			printf '{"spdxId":"%s/license/%s","type":"simplelicensing_LicenseExpression","simplelicensing_licenseExpression":"%s","creationInfo":"_:C1"},' "$ns" "$id" "$lic"
			printf '{"spdxId":"%s/relationship/lic-%s","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/%s","to":["%s/license/%s"],"creationInfo":"_:C1"},' "$ns" "$id" "$ns" "$id" "$ns" "$id"
		done
		printf '{"spdxId":"%s/relationship/in","type":"LifecycleScopedRelationship","relationshipType":"hasInput","scope":"build","from":"%s/build/rootfs","to":[%s],"creationInfo":"_:C1"}]}\n' "$ns" "$ns" "$inputs"
	} >"$dir/$stem.spdx.json"
}

T=$TMP_ROOT
one() { run python3 "$SC" --manifest "$T/$1/img-m.rootfs-1.manifest" --sbom "$T/$1/img-m.rootfs-1.spdx.json"; }
S=img-m.rootfs-1

pair "$T/ok" "$S" 'busybox|1.36.1-r0|1.36.1|GPL-2.0-only' 'base-files|1:3.0.14-r0|3.0.14|GPL-2.0-only' 'libc6|2.40+git-r0|2.40+git|GPL-2.0-only AND LGPL-2.1-or-later'
one ok
check "agreeing pair passes" 0 "PASS manifest-in-sbom: 3 manifest packages" "PASS sbom-in-manifest" "PASS declared-licence" "INFO licence-summary: 2 GPL-2.0-only" "SUMMARY sbom: PASS"

pair "$T/miss" "$S" 'busybox|1.36.1-r0|1.36.1|MIT' 'zlib|1.3-r0|-|-'
one miss
check "manifest package missing from the SBOM fails" 1 "FAIL manifest-in-sbom: zlib 1.3-r0 is not in the SBOM" "SUMMARY sbom: FAIL"

pair "$T/ver" "$S" 'busybox|1.36.1-r0|1.35.0|MIT'
one ver
check "version mismatch fails with both versions" 1 "FAIL manifest-in-sbom: busybox: manifest version 1.36.1-r0, SBOM version 1.35.0"

# A git recipe's PKGV is PV plus bitbake's revision string (AUTOINC as 0, the
# first 10 characters of each SRCREV); the SBOM keeps PV and records the
# commit in the source's download location (a real build's glibc).
REV=e9517114acc77c0b8af9da6700107df16882b701
SRC_LOC="git+https://example.invalid/glibc.git@$REV" pair "$T/gitpv" "$S" 'libc6|2.43+git0+e9517114ac-r1|2.43+git|LGPL-2.1-or-later'
one gitpv
check "PKGV with the revision of a recorded git commit passes" 0 "PASS manifest-in-sbom: 1 manifest packages" "SUMMARY sbom: PASS"

SRC_LOC="git+https://example.invalid/glibc.git@$REV" pair "$T/gitpv2" "$S" 'libc6|2:2.43+git3+e9517114ac_e9517114ac-r1|2.43+git|LGPL-2.1-or-later'
one gitpv2
check "epoch, a PR-server count and two revisions pass" 0 "PASS manifest-in-sbom: 1 manifest packages" "SUMMARY sbom: PASS"

SRC_LOC="git+https://example.invalid/glibc.git@$REV" pair "$T/gitbad" "$S" 'libc6|2.43+git0+0123456789-r1|2.43+git|LGPL-2.1-or-later'
one gitbad
check "a revision no recorded git commit starts with fails" 1 "FAIL manifest-in-sbom: libc6: manifest version 2.43+git0+0123456789-r1, SBOM version 2.43+git" "SUMMARY sbom: FAIL"

pair "$T/gitnosrc" "$S" 'libc6|2.43+git0+e9517114ac-r1|2.43+git|LGPL-2.1-or-later'
one gitnosrc
check "a revision with no git source in the SBOM fails" 1 "FAIL manifest-in-sbom: libc6: manifest version 2.43+git0+e9517114ac-r1" "SUMMARY sbom: FAIL"

# The revision must be in the package's own source, not any recipe's.
PEER=0123456789abcdef0123456789abcdef01234567
pair "$T/revown" "$S" "libc6|2.43+git0+e9517114ac-r1|2.43+git|LGPL-2.1-or-later|git+https://example.invalid/glibc.git@$REV" "zlib|1.3.1+git0+0123456789-r0|1.3.1+git|Zlib|git+https://example.invalid/zlib.git@$PEER"
one revown
check "each package with its own source revision passes" 0 "PASS manifest-in-sbom: 2 manifest packages" "SUMMARY sbom: PASS"

pair "$T/revpeer" "$S" "libc6|2.43+git0+0123456789-r1|2.43+git|LGPL-2.1-or-later|git+https://example.invalid/glibc.git@$REV" "zlib|1.3.1+git0+0123456789-r0|1.3.1+git|Zlib|git+https://example.invalid/zlib.git@$PEER"
one revpeer
check "a revision only another package's source has fails naming the package" 1 "FAIL manifest-in-sbom: libc6: manifest version 2.43+git0+0123456789-r1, SBOM version 2.43+git" "SUMMARY sbom: FAIL"

# Two recipe builds that share an input element: the walk stops at each
# build's own inputs, so libc6 does not take zlib's revision through it.
SHARED_IN=1 pair "$T/revshared" "$S" "libc6|2.43+git0+0123456789-r1|2.43+git|LGPL-2.1-or-later|git+https://example.invalid/glibc.git@$REV" "zlib|1.3.1+git0+0123456789-r0|1.3.1+git|Zlib|git+https://example.invalid/zlib.git@$PEER"
one revshared
check "a revision reached only through a shared build input fails" 1 "FAIL manifest-in-sbom: libc6: manifest version 2.43+git0+0123456789-r1, SBOM version 2.43+git" "SUMMARY sbom: FAIL"

SHARED_IN=1 pair "$T/revsharedok" "$S" "libc6|2.43+git0+e9517114ac-r1|2.43+git|LGPL-2.1-or-later|git+https://example.invalid/glibc.git@$REV" "zlib|1.3.1+git0+0123456789-r0|1.3.1+git|Zlib|git+https://example.invalid/zlib.git@$PEER"
one revsharedok
check "each package keeps its own revision beside a shared build input" 0 "PASS manifest-in-sbom: 2 manifest packages" "SUMMARY sbom: PASS"

SRC_LOC="git+https://example.invalid/glibc.git@$REV" pair "$T/gitnoplus" "$S" 'zlib|1.3e9517114ac-r1|1.3|Zlib' 'libc6|2.44+git0+e9517114ac-r1|2.43+git|LGPL-2.1-or-later'
one gitnoplus
check "a PV with no + takes no suffix, and another PV fails" 1 "FAIL manifest-in-sbom: libc6: manifest version 2.44+git0+e9517114ac-r1" "FAIL manifest-in-sbom: zlib: manifest version 1.3e9517114ac-r1" "SUMMARY sbom: FAIL"

pair "$T/extra" "$S" 'busybox|1.36.1-r0|1.36.1|MIT' 'strace|-|6.9|LGPL-2.1-or-later'
one extra
check "extra SBOM package fails" 1 "FAIL sbom-in-manifest: strace is installed in the SBOM but not in the manifest" "PASS manifest-in-sbom"

pair "$T/nolic" "$S" 'busybox|1.36.1-r0|1.36.1|-' 'zlib|1.3-r0|1.3|Zlib'
one nolic
check "no declared licence fails" 1 "FAIL declared-licence: busybox has no declared licence"

pair "$T/noassert" "$S" 'busybox|1.36.1-r0|1.36.1|NOASSERTION'
one noassert
check "NOASSERTION fails" 1 "FAIL declared-licence: busybox declares NOASSERTION"

pair "$T/info" "$S" 'a|1-r0|1|GPL-3.0-only' 'b|1-r0|1|GPL-2.0-only & GPL-3.0-or-later' 'c|1-r0|1|CLOSED' 'd|1-r0|1|LicenseRef-x' 'e|1-r0|1|NONE' 'f|1-r0|1|AGPL-3.0-only'
one info
check "licence identifiers are INFO only" 0 "INFO licence-summary: gpl3: a GPL-3.0-only" "INFO licence-summary: gpl3: b GPL-2.0-only & GPL-3.0-or-later" "INFO licence-summary: closed: c CLOSED" "INFO licence-summary: licenseref: d LicenseRef-x" "INFO licence-summary: closed: e NONE" "INFO licence-summary: gpl3: f AGPL-3.0-only" "SUMMARY sbom: PASS"
case $OUT in *"gpl3: c"* | *"gpl3: d"* | *"gpl3: e"*) fail "only GPL-3.0/AGPL packages are listed as gpl3" "$OUT" ;; *) pass "only GPL-3.0/AGPL packages are listed as gpl3" ;; esac

pair "$T/notjson" "$S" 'busybox|1.36.1-r0|1.36.1|MIT'
printf 'not json\n' >"$T/notjson/$S.spdx.json"
one notjson
check "non-JSON SBOM exits 2" 2 "not JSON"

pair "$T/nograph" "$S" 'busybox|1.36.1-r0|1.36.1|MIT'
printf '{"@context":"https://example.invalid/ctx"}\n' >"$T/nograph/$S.spdx.json"
one nograph
check "SBOM with no @graph exits 2" 2 "no @graph"

pair "$T/out" img-a.rootfs-1 'busybox|1.36.1-r0|1.36.1|MIT'
pair "$T/out" img-b.rootfs-1 'busybox|1.36.1-r0|1.36.1|MIT' 'zlib|1.3-r0|-|-'
printf 'x\n' >"$T/out/img-a.rootfs-1.wic"
(cd "$T/out" && sha256sum -- img-* >SHA256SUMS)
before=$(cd "$T/out" && ls -la --time-style=+%s)
run python3 "$SC" --out "$T/out"
check "--out reports each target" 1 "TARGET img-a.rootfs-1" "TARGET img-b.rootfs-1" "SUMMARY sbom: PASS" "FAIL manifest-in-sbom: zlib" "SUMMARY sbom: FAIL"
after=$(cd "$T/out" && ls -la --time-style=+%s)
if [ "$before" = "$after" ]; then pass "--out writes nothing into the directory"; else fail "--out writes nothing into the directory"; fi

mkdir -p "$T/nosbom"
printf 'busybox aarch64 1.36.1-r0\n' >"$T/nosbom/img-c.rootfs-1.manifest"
run python3 "$SC" --out "$T/nosbom"
check ".manifest with no SBOM exits 2 naming it" 2 "img-c.rootfs-1.manifest has no img-c.rootfs-1.spdx.json"

# A debug SBOM published without its manifest is a target too: never skipped.
pair "$T/nomf" img-a.rootfs-1 'busybox|1.36.1-r0|1.36.1|MIT'
pair "$T/nomf" img-a-debug.rootfs-1 'busybox|1.36.1-r0|1.36.1|MIT' 'strace|6.9-r0|6.9|LGPL-2.1-or-later'
rm "$T/nomf/img-a-debug.rootfs-1.manifest"
(cd "$T/nomf" && sha256sum -- img-* >SHA256SUMS)
run python3 "$SC" --out "$T/nomf"
check "SBOM with no manifest exits 2 naming the target" 2 "target img-a-debug.rootfs-1 has no img-a-debug.rootfs-1.manifest"

# An image alone (no manifest, no SBOM) is a target too.
pair "$T/imgonly" img-a.rootfs-1 'busybox|1.36.1-r0|1.36.1|MIT'
printf 'x\n' >"$T/imgonly/img-a-debug.rootfs-1.tar.zst"
run python3 "$SC" --out "$T/imgonly"
check "image with no manifest exits 2 naming the target" 2 "target img-a-debug.rootfs-1 has no img-a-debug.rootfs-1.manifest"

# --- the rootfs build's hasInput is what "installed" means -------------------

pair "$T/notinput" "$S" 'busybox|1.36.1-r0|1.36.1|MIT' 'zlib|1.3-r0|~1.3|Zlib'
one notinput
check "package present but not an input of the rootfs build fails" 1 "FAIL manifest-in-sbom: zlib 1.3-r0 is in the SBOM but not an input of the rootfs build" "SUMMARY sbom: FAIL"

pair "$T/unrelated" "$S" 'busybox|1.36.1-r0|1.36.1|MIT' 'gcc-source|-|~14.2|GPL-3.0-only' 'libfoo-dev|-|~2.0|-'
one unrelated
check "packages that are not rootfs inputs are ignored" 0 "PASS manifest-in-sbom: 1 manifest packages" "PASS sbom-in-manifest: 1 installed SBOM packages" "PASS declared-licence: 1 packages" "SUMMARY sbom: PASS"
case $OUT in *gcc-source* | *libfoo-dev*) fail "unrelated packages are not named" "$OUT" ;; *) pass "unrelated packages are not named" ;; esac

NO_ROOTFS=1 pair "$T/norootfs" "$S" 'busybox|1.36.1-r0|1.36.1|MIT'
one norootfs
check "SBOM with no rootfs build fails" 1 "FAIL sbom-in-manifest: no build_Build hasOutput a software_Package of purpose archive" "FAIL manifest-in-sbom: busybox 1.36.1-r0 is in the SBOM but not an input of the rootfs build" "SUMMARY sbom: FAIL"

# --- one installed record per package name -----------------------------------

pair "$T/dupver" "$S" 'busybox|1.36.1-r0|1.36.1|MIT' 'busybox@2|-|1.35.0|MIT'
one dupver
check "a matching record does not hide a conflicting one" 1 "FAIL manifest-in-sbom: busybox: 2 installed SBOM records (versions 1.35.0, 1.36.1), want one" "SUMMARY sbom: FAIL"

pair "$T/duplic" "$S" 'busybox|1.36.1-r0|1.36.1|MIT' 'busybox@2|-|1.36.1|-'
one duplic
check "an unlicensed duplicate record fails the licence check" 1 "FAIL manifest-in-sbom: busybox: 2 installed SBOM records" "FAIL declared-licence: busybox has no declared licence"

run python3 "$SC" --bogus
check "unknown option exits 2" 2 "unrecognized arguments"

run python3 "$SC" --out "$T/out" --sbom "$T/out/img-a.rootfs-1.spdx.json"
check "--out with --sbom exits 2" 2 "give --out DIR"

run python3 "$SC" --help
check "--help exits 0" 0 "--manifest FILE"

finish
