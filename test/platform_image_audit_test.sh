#!/usr/bin/env bash
# Offline test of scripts/platform-image-audit.sh: an output directory of two
# targets is built at run time (rootfs archives, GPT images, manifests, SPDX 3.0
# SBOMs, the boot files, SHA256SUMS and build-info.txt from the real
# platform-image/manifest.lock), then broken one checker at a time. The four
# checkers run for real; only the wks is a scaled-down one.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
export LC_ALL=C

script=$ROOT/scripts/platform-image-audit.sh
lock=$ROOT/platform-image/manifest.lock
unit=$ROOT/platform-image/recipes-security/xkmsd/files/xkmsd.service
machine=$(sed -n 's/^machine=//p' "$lock")
stamp=20261123000001
P=trusted-imx95-image
D=trusted-imx95-image-debug
for tool in python3 gzip sha256sum; do
	command -v "$tool" >/dev/null || fail "$tool is not on PATH"
done

# The wks: the repository's part order and options, scaled down to 1 MiB parts
# on 8 MiB alignment so the environment at 7 MiB stays clear.
wks=$TMP_ROOT/small.wks
cat >"$wks" <<'EOF'
part u-boot --source rawcopy --sourceparams="file=imx-boot.tagged" --ondisk mmcblk --no-table --align ${IMX_BOOT_SEEK} --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000001
part /boot --source bootimg-partition --ondisk mmcblk --fstype=vfat --label boot --use-uuid --active --align 8192 --fixed-size 1 --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000002 --fsuuid 0x12345678
part / --source rootfs --ondisk mmcblk --fstype=ext4 --label root --use-uuid --align 8192 --fixed-size 1 --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000003 --part-name root
part /data --ondisk mmcblk --fstype=ext4 --label tee-data --part-name tee-data --no-fstab-update --fixed-size 1 --uuid 3f6c1d52-0a1b-4c2d-8e3f-000000000004
bootloader --ptable gpt --diskid 3f6c1d52-0a1b-4c2d-8e3f-000000000000
EOF
export PLATFORM_IMAGE_AUDIT_WKS=$wks

# mkgpt.py LAYOUT WKS OUT [guid]: a sparse GPT image from the layout script's
# own plan; guid changes the first entry's partition GUID.
cat >"$TMP_ROOT/mkgpt.py" <<'PY'
import argparse, importlib.util, struct, sys, uuid, zlib

script, wks, out = sys.argv[1:4]
mutation = sys.argv[4] if len(sys.argv) > 4 else ""
spec = importlib.util.spec_from_file_location("wl", script)
wl = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wl)
ns = argparse.Namespace(wks=wks, var=["IMX_BOOT_SEEK=32"], uboot_size=4096,
                        env_offset=0x700000, env_size=0x4000)
_r, table, boot, disk_end, _f, _n = wl.plan(ns)
S = 512
total = disk_end // S
last = total - 1
rows = [[t["guid"], t["name"], t["start"], t["sectors"]] for t in table]
if mutation == "guid":
    rows[0][0] = "3f6c1d52-0a1b-4c2d-8e3f-0000000000ff"
linux = uuid.UUID("0fc63daf-8483-4772-8e79-3d69d8477de4").bytes_le
N = 128
ents = bytearray(N * 128)
for i, (g, n, s, c) in enumerate(rows):
    struct.pack_into("<16s16sQQQ72s", ents, i * 128, linux, uuid.UUID(g).bytes_le,
                     s, s + c - 1, 0, n.encode("utf-16-le"))
ecrc = zlib.crc32(ents)


def header(my, alt, at):
    h = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0,
                              my, alt, 34, total - 34,
                              uuid.UUID(boot["diskid"]).bytes_le, at, N, 128, ecrc))
    struct.pack_into("<I", h, 16, zlib.crc32(bytes(h)))
    return h


mbr = bytearray(S)
mbr[446 + 4] = 0xEE
struct.pack_into("<II", mbr, 446 + 8, 1, total - 1)
mbr[510:512] = b"\x55\xaa"
barr = last - N // 4
with open(out, "wb") as f:
    f.truncate(total * S)
    f.write(mbr)
    f.seek(S)
    f.write(header(1, last, 2))
    f.seek(2 * S)
    f.write(ents)
    f.seek(barr * S)
    f.write(ents)
    f.seek(last * S)
    f.write(header(last, 1, barr))
PY

# mkroot.py OUT UNIT [setuid] [debug]: a rootfs archive the production audit
# passes (members ./..., modes and owners set in the TarInfo); setuid adds a
# 4755 file; debug adds the development xkmsd profile the debug audit requires.
cat >"$TMP_ROOT/mkroot.py" <<'PY'
import io, os, sys, tarfile

out, unit_path = sys.argv[1:3]
muts = sys.argv[3:]
ELF = b"\x7fELF\x02\x01\x01\x00" + bytes(8)
with open(unit_path, "rb") as fh:
    unit = fh.read()
entries = {}


def d(p, mode=0o755, uid=0, gid=0):
    entries[p] = ("dir", mode, uid, gid, None)


def f(p, data, mode=0o644, uid=0, gid=0):
    entries[p] = ("file", mode, uid, gid, data)


def ln(p, target):
    entries[p] = ("sym", 0o777, 0, 0, target)


for p in ("", "bin", "etc", "etc/systemd", "etc/systemd/system",
          "etc/systemd/system/multi-user.target.wants", "usr", "usr/bin", "usr/sbin", "usr/lib",
          "usr/lib/systemd", "usr/lib/systemd/system", "var", "var/lib"):
    d(p)
d("root", 0o700)
d("tmp", 0o1777)
d("etc/xkms", 0o750, 0, 999)
d("var/lib/xkms", 0o750, 999, 999)
f("bin/busybox", ELF, 0o755)
ln("bin/sh", "busybox")
f("usr/bin/xkmsd", ELF, 0o755)
f("usr/lib/systemd/system/xkmsd.service", unit)
ln("etc/systemd/system/multi-user.target.wants/tee-supplicant.service",
   "/usr/lib/systemd/system/tee-supplicant.service")
d("usr/lib/systemd/system-preset")
f("usr/lib/systemd/system-preset/99-default.preset", b"disable *\n")
f("etc/xkms/xkmsd.yaml", b"log:\n  level: info\n", 0o640, 0, 999)
f("etc/passwd", b"root:x:0:0:root:/root:/bin/sh\ndaemon:x:1:1:daemon:/usr/sbin:/sbin/nologin\n"
  b"xkmsd:x:999:999::/var/lib/xkms:/sbin/nologin\n")
f("etc/shadow", b"root:*:20000:0:99999:7:::\ndaemon:*:20000:0:99999:7:::\nxkmsd:!:20000::::::\n", 0o400)
f("etc/group", b"root:x:0:\ndaemon:x:1:\nxkmsd:x:999:\n")
if "setuid" in muts:
    f("usr/bin/newtool", ELF, 0o4755)
if "debug" in muts:
    # The development xkmsd profile the debug image installs: its
    # configuration, its provisioning step, the repository's drop-in that
    # starts xkmsd on it, and the link that enables the unit.
    with open(os.path.join(os.path.dirname(unit_path), "..", "dev", "50-xkmsd-dev.conf"), "rb") as fh:
        dropin = fh.read()
    f("etc/xkms/xkmsd-dev.yaml", b"log:\n  level: debug\n", 0o640, 0, 999)
    d("usr/libexec")
    f("usr/libexec/xkmsd-dev-provision", b"#!/bin/sh\n", 0o755)
    d("usr/lib/systemd/system/xkmsd.service.d")
    f("usr/lib/systemd/system/xkmsd.service.d/50-xkmsd-dev.conf", dropin)
    ln("etc/systemd/system/multi-user.target.wants/xkmsd.service", "/usr/lib/systemd/system/xkmsd.service")
with tarfile.open(out, "w", format=tarfile.PAX_FORMAT) as tf:
    for p in sorted(entries):
        kind, perm, uid, gid, data = entries[p]
        ti = tarfile.TarInfo("./" + p if p else ".")
        ti.mode, ti.uid, ti.gid, ti.mtime = perm, uid, gid, 0
        if kind == "dir":
            ti.type = tarfile.DIRTYPE
            tf.addfile(ti)
        elif kind == "sym":
            ti.type, ti.linkname = tarfile.SYMTYPE, data
            tf.addfile(ti)
        else:
            ti.size = len(data)
            tf.addfile(ti, io.BytesIO(data))
PY

# pair DIR STEM: STEM.manifest and an SPDX 3.0 STEM.spdx.json, one package with
# its version and declared licence in both.
pair() {
	local ns=https://example.invalid/spdxdocs/$2
	printf 'busybox aarch64 1.36.1\n' >"$1/$2.manifest"
	{
		printf '{"@context":"https://spdx.org/rdf/3.0.1/spdx-context.jsonld","@graph":['
		printf '{"@id":"_:C1","type":"CreationInfo","created":"2026-01-01T00:00:00Z"},'
		printf '{"spdxId":"%s/sbom","type":"software_Sbom","rootElement":["%s/rootfs"],"creationInfo":"_:C1"},' "$ns" "$ns"
		printf '{"spdxId":"%s/rootfs","type":"software_Package","name":"img","software_primaryPurpose":"archive","creationInfo":"_:C1"},' "$ns"
		printf '{"spdxId":"%s/build/rootfs","type":"build_Build","build_buildType":"https://example.invalid/bitbake/do_create_rootfs_spdx/rootfs","creationInfo":"_:C1"},' "$ns"
		printf '{"spdxId":"%s/relationship/out","type":"LifecycleScopedRelationship","relationshipType":"hasOutput","scope":"build","from":"%s/build/rootfs","to":["%s/rootfs"],"creationInfo":"_:C1"},' "$ns" "$ns" "$ns"
		printf '{"spdxId":"%s/package/busybox","type":"software_Package","name":"busybox","software_packageVersion":"1.36.1","software_primaryPurpose":"install","creationInfo":"_:C1"},' "$ns"
		printf '{"spdxId":"%s/license/busybox","type":"simplelicensing_LicenseExpression","simplelicensing_licenseExpression":"GPL-2.0-only","creationInfo":"_:C1"},' "$ns"
		printf '{"spdxId":"%s/relationship/lic-busybox","type":"Relationship","relationshipType":"hasDeclaredLicense","from":"%s/package/busybox","to":["%s/license/busybox"],"creationInfo":"_:C1"},' "$ns" "$ns" "$ns"
		printf '{"spdxId":"%s/relationship/in","type":"LifecycleScopedRelationship","relationshipType":"hasInput","scope":"build","from":"%s/build/rootfs","to":["%s/package/busybox"],"creationInfo":"_:C1"}]}\n' "$ns" "$ns" "$ns"
	} >"$1/$2.spdx.json"
}

# rehash DIR: SHA256SUMS over every file but itself and build-info.txt.
rehash() {
	local f l=()
	for f in "$1"/* "$1"/.platform-image-out; do
		[ -f "$f" ] || continue
		case ${f##*/} in SHA256SUMS | build-info.txt) ;; *) l+=("${f##*/}") ;; esac
	done
	(cd "$1" && sha256sum -- "${l[@]}" >SHA256SUMS)
}

# fixture DIR: the output directory of a passing two-target build.
fixture() {
	local o=$1 t s m
	rm -rf "$o"
	mkdir -p "$o"
	for t in "$P" "$D"; do
		s=$t-$machine.rootfs-$stamp
		m=()
		[ "$t" = "$D" ] && m=(debug)
		python3 "$TMP_ROOT/mkroot.py" "$o/$s.tar" "$unit" "${m[@]}"
		python3 -I -B "$TMP_ROOT/mkgpt.py" "$ROOT/scripts/platform-image-wic-layout.py" "$wks" "$o/$s.wic"
		gzip -n "$o/$s.wic"
		pair "$o" "$s"
	done
	head -c 4096 /dev/zero >"$o/imx-boot.tagged"
	echo kernel >"$o/Image"
	echo dtb >"$o/imx95-19x19-frdm-pro.dtb"
	echo marker >"$o/.platform-image-out"
	{
		echo "# platform-image build-info (provisional, pending #14)"
		echo "machine=$machine"
		echo "distro=d"
		echo "targets=$P $D"
		echo "SOURCE_DATE_EPOCH=1700000000"
		echo "build_seconds=1"
		echo "checkout_commit=abc"
		echo "platform_image_dirty=no"
		echo "platform_image_dirty_sha256=-"
		echo "manifest_commit=$(sed -n 's/^manifest_commit=//p' "$lock")"
		sed -n 's/^\(layer_[A-Za-z0-9_]*_commit=.*\)$/\1/p' "$lock"
	} >"$o/build-info.txt"
	rehash "$o"
}

o=$TMP_ROOT/out
ps=$o/$P-$machine.rootfs-$stamp
ds=$o/$D-$machine.rootfs-$stamp
export TMPDIR=$TMP_ROOT/tmpdir
mkdir -p "$TMPDIR"

# lastline NAME WANT: the last output line is exactly WANT.
lastline() {
	[ "${OUT##*$'\n'}" = "$2" ] || fail "$1: last line is not '$2'" "$OUT"
}

fixture "$o"
run bash "$script" "$o"
check "pass: every checker passes" 0 "PASS verify" "PASS rootfs-audit $P" "PASS rootfs-audit $D" \
	"--profile production" "--profile debug" "PASS wic-layout $P" "PASS wic-layout $D" \
	"--var IMX_BOOT_SEEK=32 --uboot-size 4096 --env-offset 0x700000 --env-size 0x4000" \
	"decompressed to a temporary file" "PASS sbom-check"
lastline "pass" "SUMMARY platform-image-audit: PASS"
[ -z "$(ls -A "$TMPDIR")" ] || fail "pass: the decompressed wic is left in TMPDIR" "$(ls -A "$TMPDIR")"

# One failing fixture per checker; every other checker still runs and passes.
fixture "$o"
echo changed >>"$o/Image"
run bash "$script" "$o"
check "verify fails: a file no longer matches SHA256SUMS" 1 "FAIL verify: exit" \
	"PASS rootfs-audit $P" "PASS wic-layout $P" "PASS sbom-check"
lastline "verify fails" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
python3 "$TMP_ROOT/mkroot.py" "$ps.tar" "$unit" setuid
rehash "$o"
run bash "$script" "$o"
check "rootfs audit fails: a setuid file" 1 "FAIL rootfs-audit $P: exit 1" "PASS rootfs-audit $D" \
	"PASS verify" "PASS wic-layout $P" "PASS sbom-check"
lastline "rootfs audit fails" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
printf 'extra aarch64 1.0\n' >>"$ps.manifest"
rehash "$o"
run bash "$script" "$o"
check "sbom check fails: a manifest package not in the SBOM" 1 "FAIL sbom-check: exit 1" \
	"PASS verify" "PASS rootfs-audit $P" "PASS wic-layout $P"
lastline "sbom check fails" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
rm "$ps.wic.gz"
python3 -I -B "$TMP_ROOT/mkgpt.py" "$ROOT/scripts/platform-image-wic-layout.py" "$wks" "$ps.wic" guid
rehash "$o"
run bash "$script" "$o"
check "wic layout fails: a changed partition GUID (uncompressed .wic)" 1 "FAIL wic-layout $P: exit 1" \
	"PASS wic-layout $D" "PASS verify" "PASS rootfs-audit $P" "PASS sbom-check"
lastline "wic layout fails" "SUMMARY platform-image-audit: FAIL"

# One missing input per checker: a FAIL, never a skip.
fixture "$o"
rm "$o/SHA256SUMS"
run bash "$script" "$o"
check "missing: SHA256SUMS" 1 "FAIL verify: exit" "PASS rootfs-audit $P" "PASS wic-layout $P" "PASS sbom-check"
lastline "missing SHA256SUMS" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
rm "$ds.tar"
rehash "$o"
run bash "$script" "$o"
check "missing: the debug rootfs archive" 1 "FAIL rootfs-audit $D: no $D-$machine.rootfs*.tar" \
	"PASS rootfs-audit $P" "PASS wic-layout $D"
lastline "missing rootfs archive" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
rm "$ds.spdx.json"
rehash "$o"
run bash "$script" "$o"
check "missing: the debug SBOM" 1 "FAIL sbom-check: exit 2" "PASS rootfs-audit $D" "PASS wic-layout $D"
lastline "missing SBOM" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
rm "$ds.wic.gz"
rehash "$o"
run bash "$script" "$o"
check "missing: the debug wic" 1 "FAIL wic-layout $D: no $D-$machine.rootfs*.wic" \
	"PASS wic-layout $P" "PASS rootfs-audit $D" "PASS sbom-check"
lastline "missing wic" "SUMMARY platform-image-audit: FAIL"

fixture "$o"
rm "$o/imx-boot.tagged"
rehash "$o"
run bash "$script" "$o"
check "missing: imx-boot.tagged" 1 "FAIL wic-layout $P: no imx-boot.tagged" \
	"FAIL wic-layout $D: no imx-boot.tagged" "PASS rootfs-audit $P" "PASS sbom-check"
lastline "missing imx-boot.tagged" "SUMMARY platform-image-audit: FAIL"

# Usage errors exit 2.
run bash "$script"
check "usage: no output directory" 2 "usage: platform-image-audit.sh OUT"
run bash "$script" "$o" "$o"
check "usage: two arguments" 2 "usage: platform-image-audit.sh OUT"
run bash "$script" "$TMP_ROOT/no-such-dir"
check "usage: not a directory" 2 "is not a directory"
run bash "$script" --verbose
check "usage: an option" 2 "unknown option --verbose"

finish
