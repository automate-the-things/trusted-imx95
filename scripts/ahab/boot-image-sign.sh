#!/usr/bin/env bash
# boot-image-sign.sh: sign the i.MX 95 B0 boot image with an external signer
# and accept it against a reviewed policy file
# (docs/boot-container/signing-pipeline.md, "External signer";
# docs/boot-container/boot-image.md; PROVISIONAL).
#
#   BI_SIGNER=<provider> BI_SRK_PUBKEYS="<k0> <k1> <k2> <k3>" BI_POLICY=<file> \
#   BI_OUT=<dir> boot-image-sign.sh [INPUT OPTIONS]
#
#   BI_SIGNER       the SPSDK signature provider of the OEM signing key, as
#                   nxpimage takes it ("type=<name>;<key>=<value>..."), for
#                   example the proxy of an HSM. The key never reaches this
#                   script: a type=file provider, a provider naming a file that
#                   holds a private key (or that cannot be read), or a key
#                   file given as BI_SIGNER is refused. Unset: refused.
#   BI_SRK_PUBKEYS  the four OEM SRK public keys, in SRK table order,
#                   separated by spaces. A file holding a private key, or
#                   one that cannot be read, is refused. The signer signs with SRK 0 (used_srk_id 0).
#   BI_POLICY       the reviewed policy file scripts/ahab/accept.sh reads.
#                   There is no default; unset or missing: refused.
#   BI_OUT          where boot-image.bin, srk-table-hash.txt, inputs.txt,
#                   record.txt and SHA256SUMS go.
#   INPUT OPTIONS   passed to scripts/boot-image-inputs.sh (--platform-image,
#                   --m7, --ele, --system-manager, --bl31, --tee,
#                   --accept-ele-licence, --lock).
#
# The inputs are checked with boot-image-inputs.sh --check --require-real and
# collected with --require-real: any STAND-IN stops the run before anything is
# signed. V1 is the ELE firmware container as the vendor delivered it, taken
# whole (SPSDK binary_container) and never signed here; O1 and O2 are laid out
# as scripts/ahab/boot-image.yaml lays them out and signed through BI_SIGNER by
# nxpimage ahab export (--no-fuse-scripts). Before the export the SRK table
# and its hash are checked against scripts/ahab/srk-denylist.txt. The image is
# then run through scripts/ahab/accept.sh with BI_POLICY and
# scripts/ahab/boot-image-manifest.yaml; only "accept: OK" lets anything into
# BI_OUT. record.txt holds the digest of every input, SRK public key,
# configuration, manifest, policy file and of the image, and the tool
# versions. Nothing is written into the tree but BI_OUT: no key, no fuse
# script, no policy value. No board, no fuse, no life cycle.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
MANIFEST=$here/boot-image-manifest.yaml
CONFIG=$here/boot-image.yaml
# The payloads of O1 and O2, in image order; ele.bin is V1, taken whole.
OEM_PAYLOADS="oei.bin m33_image.bin m7_image.bin spl.bin bl31.bin u-boot.bin tee.bin"

die() {
	echo "boot-image-sign: $*" >&2
	exit 1
}

for a in "$@"; do
	case "$a" in
	--check | --collect | --fetch) die "$a: the inputs are checked and collected here; give only INPUT OPTIONS" ;;
	-h | --help)
		echo "usage: BI_SIGNER=... BI_SRK_PUBKEYS=... BI_POLICY=... BI_OUT=... boot-image-sign.sh [INPUT OPTIONS]"
		exit 0
		;;
	esac
done

# --- what the run is given, before anything else ---
[ -n "${BI_SIGNER:-}" ] || die "BI_SIGNER is not set: no signature provider, nothing signed"
[ -n "${BI_POLICY:-}" ] || die "BI_POLICY is not set: there is no default policy, nothing signed"
[ -n "${BI_SRK_PUBKEYS:-}" ] || die "BI_SRK_PUBKEYS is not set: no SRK public keys, nothing signed"
[ -n "${BI_OUT:-}" ] || die "BI_OUT is not set"
[ -f "$BI_POLICY" ] && [ -r "$BI_POLICY" ] || die "BI_POLICY: no such (or unreadable) policy file: $BI_POLICY"
policy=$(realpath "$BI_POLICY")
[ -e "$BI_SIGNER" ] && die "BI_SIGNER names a file: give a signature provider, never a key file"
[[ "$BI_SIGNER" =~ ^type=[A-Za-z0-9_-]+(\;[A-Za-z0-9_]+=[^\;]*)*$ ]] ||
	die "BI_SIGNER is not a signature provider (type=<name>;<key>=<value>...)"
[[ "$BI_SIGNER" =~ ^type=file(\;|$) ]] && die "BI_SIGNER is a type=file provider: the private key would be in the build; use the HSM's provider"
signer_type=${BI_SIGNER%%;*}
signer_type=${signer_type#type=}
read -r -a pubkeys <<<"$BI_SRK_PUBKEYS"
[ "${#pubkeys[@]}" -eq 4 ] || die "BI_SRK_PUBKEYS holds ${#pubkeys[@]} files, want the four SRK public keys"
for k in "${pubkeys[@]}"; do
	[ -f "$k" ] || die "BI_SRK_PUBKEYS: no such file: $k"
done

venv=$("$here/spsdk-venv.sh")
nxpimage=$venv/bin/nxpimage
py=$venv/bin/python

# keycheck <public|signer|tree> <file, provider or directory>: for "public",
# fail unless the file is a public key and no private key; for "signer", fail
# when a value of the provider names a file that holds a private key, or a
# path stat(2) fails on with any error but ENOENT (only ENOENT means "not a
# path"); for "tree", fail when any file under the directory holds one, or is
# a link to a directory or a dangling link. A private key is
# one in PEM (any "BEGIN ... PRIVATE KEY"), OpenSSH or DER (PKCS#8 or
# traditional) form. A file the check cannot read fails, in every mode.
keycheck() {
	"$py" -I - "$@" <<'PY'
import os
import re
import stat
import sys

from cryptography.exceptions import UnsupportedAlgorithm
from cryptography.hazmat.primitives import serialization as s

# Every PEM private key header (PKCS#8, ENCRYPTED, RSA, EC, DSA, OPENSSH, ...)
# and the unarmoured form of an OpenSSH private key.
PEM_PRIVATE = re.compile(rb"BEGIN [A-Z0-9 ]*PRIVATE KEY")
OPENSSH_MAGIC = b"openssh-key-v1\x00"


class Unchecked(Exception):
    """A file the check cannot read: it fails, never passes as "no key"."""


def unchecked(path, err):
    return Unchecked("cannot read %s: not checked (%s)" % (path, err.strerror or err))


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as err:
        raise unchecked(path, err)


def private(path):
    """True when the file holds a private key in PEM, OpenSSH or DER
    (PKCS#8 or traditional) form; Unchecked when it cannot be read."""
    data = read(path)
    if PEM_PRIVATE.search(data) or OPENSSH_MAGIC in data:
        return True
    for load in (s.load_pem_private_key, s.load_der_private_key):
        try:
            load(data, None)
            return True
        except (TypeError, UnsupportedAlgorithm):
            # encrypted (no password given) or of an algorithm this
            # cryptography does not load: a private key all the same
            return True
        except Exception:
            pass
    return False


def tree(top):
    """Fail when any file under top, nested directories and dotfiles
    included, holds a private key or cannot be checked."""

    def walk_error(err):
        raise unchecked(err.filename or top, err)

    for d, dirs, files in os.walk(top, onerror=walk_error):
        for name in sorted(dirs + files):
            path = os.path.join(d, name)
            rel = os.path.relpath(path, top)
            try:
                st = os.stat(path)
            except OSError as err:
                if os.path.islink(path):
                    raise Unchecked("%s is a dangling or looping link: not checked (%s)" % (path, err.strerror or err))
                raise unchecked(path, err)
            if stat.S_ISDIR(st.st_mode):
                if os.path.islink(path):
                    raise Unchecked("%s is a link to a directory: not checked" % path)
                continue
            if not stat.S_ISREG(st.st_mode):
                raise Unchecked("%s is not a regular file: not checked" % path)
            if private(path):
                sys.exit("the work directory holds a private key (%s)" % rel)


def signer(provider):
    for field in provider.split(";")[1:]:
        key, _, value = field.partition("=")
        if not value:
            continue
        try:
            st = os.stat(value)
        except FileNotFoundError:
            # ENOENT alone means the value names no file (a host, a port, a
            # URL prefix): not a path, nothing to check
            continue
        except OSError as err:
            # EIO, ELOOP, ENOTDIR, ENAMETOOLONG, EACCES, ...: a path the
            # check cannot follow fails, never passes as "not a path"
            raise unchecked(value, err)
        except ValueError as err:
            raise Unchecked("%s cannot be checked as a path: not checked (%s)" % (key, err))
        if stat.S_ISREG(st.st_mode) and private(value):
            sys.exit("the signature provider names a private key file (%s)" % key)


def public(path):
    if private(path):
        sys.exit("%s holds a private key" % path)
    data = read(path)
    for load in (s.load_pem_public_key, s.load_der_public_key):
        try:
            load(data)
            return
        except Exception:
            pass
    sys.exit("%s is not a public key" % path)


mode, arg = sys.argv[1], sys.argv[2]
try:
    {"public": public, "signer": signer, "tree": tree}[mode](arg)
except Unchecked as err:
    sys.exit(str(err))
PY
}
keycheck signer "$BI_SIGNER" || die "BI_SIGNER: a private key file is never given to the build"
for k in "${pubkeys[@]}"; do
	keycheck public "$k" || die "BI_SRK_PUBKEYS: only public keys are given to the build"
done

umask 077
work=$(mktemp -d)
stage=
trap 'rm -rf "$work"; [ -z "$stage" ] || rm -rf "$stage"' EXIT
case "$(cd "$work" && pwd -P)/" in "$root"/*) die "the work directory $work is inside the clone; set TMPDIR outside it" ;; esac

# no_private_key <dir> <when>: fail when any file anywhere under <dir> holds a
# private key (PEM, OpenSSH or DER) or cannot be read (keycheck tree).
no_private_key() {
	keycheck tree "$1" || die "$2: the work directory failed the private key check: nothing signed"
}

# --- the inputs: every one real, or nothing is signed ---
"$root/scripts/boot-image-inputs.sh" --check --require-real "$@" >"$work/check.log" 2>&1 ||
	{ tail -n 5 "$work/check.log" >&2; die "the inputs are not all real and pinned: nothing signed"; }
"$root/scripts/boot-image-inputs.sh" --collect "$work/inputs" --require-real "$@" >"$work/collect.log" 2>&1 ||
	{ tail -n 5 "$work/collect.log" >&2; die "the inputs could not be collected: nothing signed"; }
inputs=$work/inputs
while read -r name label digest; do
	[ -n "$name" ] || continue
	[ "$label" = real ] || die "inputs.txt labels $name $label: nothing signed"
	[[ "$digest" =~ ^[0-9a-f]{64}$ ]] || die "inputs.txt: $name has no SHA-256"
	[ "$(sha256sum "$inputs/$name" | cut -d' ' -f1)" = "$digest" ] || die "$name changed since collection: nothing signed"
done <"$inputs/inputs.txt"
for f in ele.bin $OEM_PAYLOADS; do
	[ -s "$inputs/$f" ] || die "the collected inputs have no $f"
	cp "$inputs/$f" "$work/$f"
done
echo "inputs: real (boot-image-inputs.sh --require-real)"

# --- the configuration: boot-image.yaml with V1 taken whole, O1 and O2 signed
# through BI_SIGNER over the four public SRKs ---
for i in 0 1 2 3; do cp "${pubkeys[$i]}" "$work/srk$i.pub"; done
"$py" -I - "$CONFIG" "$work/sign.yaml" "$work/srk-hash.yaml" "$BI_SIGNER" <<'PY' || die "cannot write the signing configuration from boot-image.yaml"
import sys

import yaml

base, out, hashcfg, signer = sys.argv[1:5]
conf = yaml.safe_load(open(base))
cs = conf["containers"]
if len(cs) != 3 or cs[0]["container"]["srk_set"] != "nxp":
    sys.exit("boot-image.yaml is not V1, O1, O2")
if [img.get("image_path") for img in cs[0]["container"]["images"]] != ["ele.bin"]:
    sys.exit("V1 of boot-image.yaml is not ele.bin alone")
cs[0] = {"binary_container": {"path": "ele.bin"}}
srks = ["srk0.pub", "srk1.pub", "srk2.pub", "srk3.pub"]
for c in cs[1:]:
    cc = c["container"]
    if cc.get("srk_set") != "oem" or "fuse_version" not in cc or "sw_version" not in cc:
        sys.exit("O1 and O2 of boot-image.yaml must be srk_set oem with both version keys")
    cc["used_srk_id"] = 0
    cc["signer"] = signer
    cc["srk_table"] = {"srk_array": list(srks)}
conf["output"] = "boot-image.bin"
yaml.safe_dump(conf, open(out, "w"), sort_keys=False)
# The SRK table hash comes from the public keys alone: no signer, no V1.
for c in cs[1:]:
    del c["container"]["signer"]
conf["containers"] = cs[1:]
yaml.safe_dump(conf, open(hashcfg, "w"), sort_keys=False)
PY

# Before anything is signed: no key of the SRK table and not its hash may be a
# public test SRK (scripts/ahab/srk-denylist.txt). There is no override.
srk_hash=$(cd "$work" && "$py" -I "$here/srk-hash.py" --srk-set oem srk-hash.yaml) || die "no OEM SRK table hash, nothing signed"
[[ "$srk_hash" =~ ^[0-9A-F]{64}([0-9A-F]{64})?$ ]] || die "srk-hash.py gave no SRK table hash"
rm -f "$work/srk-hash.yaml"
"$py" -I "$here/srk-denylist.py" check --srk-hash "$srk_hash" "$work"/srk[0-3].pub >"$work/denylist.log" 2>&1 ||
	{ cat "$work/denylist.log" >&2; die "the SRK table holds a deny-listed public test SRK: nothing signed"; }

no_private_key "$work" "before export"
nxpimage_version=$("$nxpimage" --version 2>/dev/null) || die "nxpimage --version failed"
if ! (cd "$work" && "$nxpimage" ahab export -c sign.yaml --no-fuse-scripts) >"$work/export.log" 2>&1; then
	tail -n 3 "$work/export.log" >&2
	die "nxpimage ahab export failed: O1 and O2 were not signed through BI_SIGNER"
fi
for f in "$work"/*.bcf; do
	[ ! -e "$f" ] || die "nxpimage ahab export left a fuse script ($(basename "$f")) despite --no-fuse-scripts: nothing written"
done
image=$work/boot-image.bin
[ -s "$image" ] || die "nxpimage ahab export wrote no boot-image.bin"
no_private_key "$work" "after export"
echo "export: O1 and O2 signed through the $signer_type signature provider"

# --- acceptance: the three stages against the reviewed policy file ---
if ! "$here/accept.sh" "$image" "$policy" "$MANIFEST" >"$work/accept.log" 2>&1; then
	while IFS= read -r l; do case "$l" in "stage "* | "  "*) echo "$l" >&2 ;; esac; done <"$work/accept.log"
	die "accept.sh rejected the signed image: nothing written"
fi
while IFS= read -r l; do case "$l" in "stage "*) echo "$l" ;; esac; done <"$work/accept.log"
[ "$(tail -n 1 "$work/accept.log")" = "accept: OK" ] || die "accept.sh did not end with accept: OK"
echo "accept: OK"

# --- the outputs ---
sha() { sha256sum "$1" | cut -d' ' -f1; }
{
	echo "# boot-image-sign.sh record: every digest is SHA-256"
	echo "tool nxpimage $nxpimage_version"
	echo "tool python $("$py" -I -c 'import platform; print(platform.python_version())')"
	echo "tool spsdk-venv $(basename "$venv")"
	echo "signer type=$signer_type"
	echo "config scripts/ahab/boot-image.yaml $(sha "$CONFIG")"
	echo "manifest scripts/ahab/boot-image-manifest.yaml $(sha "$MANIFEST")"
	echo "policy $(sha "$policy")"
	for i in 0 1 2 3; do echo "srk_pubkey $i $(sha "$work/srk$i.pub")"; done
	echo "srk_table_hash $srk_hash"
	while read -r name label digest; do
		[ -z "$name" ] || echo "input $name $label $digest"
	done <"$inputs/inputs.txt"
	echo "image boot-image.bin $(sha "$image")"
} >"$work/record.txt"
# The five files are published as one set by exactly one rename(2), so a reader
# never sees a partial or mixed set. They live in a version directory,
# BI_OUT/v.XXXXXX, named by the symlink BI_OUT/current: readers read
# BI_OUT/current/. A new BI_OUT is staged beside itself (version directory and
# link) and renamed whole. Into an existing BI_OUT the new version directory is
# written inside BI_OUT, a new link to it is made in it, and that link is renamed
# over BI_OUT/current: the one rename that publishes. Only after it are the old
# version directory and a flat set left by the layout before this one removed;
# a failure before it removes the new directory (the EXIT trap) and leaves the
# old set untouched.
# Why a link and not renameat2(RENAME_EXCHANGE) of a staging directory with
# BI_OUT: the exchange needs coreutils 9.5 (mv --exchange), which the BusyBox
# tools CI runs do not have, and a file system that supports it, and it would
# swap out everything else BI_OUT holds (inputs/ from make boot-image-inputs).
# Renaming one link over another is plain POSIX rename(2) on any file system.
out=${BI_OUT%/}
[ -n "$out" ] || out=/
rename() { "$py" -I -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2"; }
old=
if [ -e "$out" ] || [ -L "$out" ]; then
	[ -d "$out" ] || die "BI_OUT is not a directory: $BI_OUT"
	if [ -L "$out/current" ]; then
		old=$(readlink "$out/current") || die "cannot read the link $BI_OUT/current: nothing written"
	elif [ -e "$out/current" ]; then
		die "$BI_OUT/current is not a symlink: nothing written"
	fi
	stage=$(mktemp -d "$out/v.XXXXXX") || die "cannot make a version directory in $BI_OUT: nothing written"
	ver=$stage
else
	mkdir -p "$(dirname -- "$out")" || die "cannot make the parent of $BI_OUT: nothing written"
	stage=$(mktemp -d "$out.tmp.XXXXXX") || die "cannot make a staging directory beside $BI_OUT: nothing written"
	ver=$(mktemp -d "$stage/v.XXXXXX") || die "cannot make a version directory beside $BI_OUT: nothing written"
fi
{
	cp "$image" "$ver/boot-image.bin" &&
		printf '%s\n' "$srk_hash" >"$ver/srk-table-hash.txt" &&
		cp "$inputs/inputs.txt" "$ver/inputs.txt" &&
		cp "$work/record.txt" "$ver/record.txt" &&
		(cd "$ver" && sha256sum boot-image.bin srk-table-hash.txt inputs.txt record.txt >SHA256SUMS)
} || die "cannot write the outputs: nothing written to $BI_OUT"
if [ "$ver" = "$stage" ]; then
	ln -s "${ver##*/}" "$ver/.current" || die "cannot make the new link: nothing written to $BI_OUT"
	rename "$ver/.current" "$out/current" || die "cannot rename the new link over $BI_OUT/current: nothing written"
	stage=
	# published: only now does the old set go
	case "$old" in
	*/* | '') ;;
	v.*) rm -rf "${out:?}/$old" || echo "boot-image-sign: warning: cannot remove the old set $BI_OUT/$old" >&2 ;;
	esac
	if [ -f "$out/record.txt" ] && [ ! -L "$out/record.txt" ]; then
		rm -f "$out/boot-image.bin" "$out/srk-table-hash.txt" "$out/inputs.txt" "$out/record.txt" "$out/SHA256SUMS" ||
			echo "boot-image-sign: warning: cannot remove the old flat set in $BI_OUT" >&2
	fi
else
	ln -s "${ver##*/}" "$stage/current" || die "cannot make the link: nothing written to $BI_OUT"
	rename "$stage" "$out" || die "cannot rename the staging directory to $BI_OUT: nothing written"
	stage=
fi
echo "SRK table hash: $srk_hash"
echo "image: $out/current/boot-image.bin"
echo "boot-image-sign: OK"
