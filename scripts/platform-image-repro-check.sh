#!/usr/bin/env bash
# Reproducible-build check of the image (ROADMAP ftpm (b), docs/ftpm/build.md "Reproducible build").
#
# usage: platform-image-repro-check.sh DEPLOY_A DEPLOY_B
#
# DEPLOY_A and DEPLOY_B are the deploy directories of two clean builds of the same inputs.
# The root partition and the .wic digest are not compared byte for byte: that wic's ext4 image
# (UUID, hash seed, timestamps) is reproducible is unconfirmed; the root file system is compared
# file by file from the rootfs archive instead (docs/platform-image/build.md, "The
# image recipes"). Compared:
#   - the fTPM TA's stripped ELF, tee.bin, Image and the board's .dtb files, byte for byte;
#   - the .wic's boot and tee-data partitions, byte for byte (found by GPT name), and the GPT
#     entries' names, starts and sizes (not the GUIDs: unconfirmed whether wic draws them per build);
#   - the root file system from the rootfs archive: member names, types, modes, owners, link
#     targets and content hashes; the first differing member is named.
# Each image is compared by name: the .wic and the rootfs archive are grouped by image recipe name
# (the file name before the machine and date parts), and each image found in both directories is
# compared on its own. With more than one image (a PI_DEBUG=1 build: the production and the debug
# image) each of its lines starts with "<image>: "; an image in one directory only fails, as do
# none on a side and two files of one image in one format on a side.
# A .wic or rootfs archive name that is a dangling link (its target gone) fails, named relative to
# its deploy directory, whatever image it names; a glob that matches nothing is no file.
# A differing artefact prints both SHA-256s; the exit status is nonzero. A match prints one line
# per artefact and exits 0. A missing artefact on either side fails. A deploy directory that is
# not a directory, or that cannot be read and searched, exits 2 before anything is compared, as
# does a usage error. Nothing is written to either
# directory (scratch in mktemp -d, removed on exit). bitbake is never run.
set -euo pipefail

TA_UUID=bc50d971-d4c9-42c4-82cb-343fb7f37896

usage() { echo "usage: $0 DEPLOY_A DEPLOY_B" >&2; exit 2; }
[ $# -eq 2 ] || usage
A=$1
B=$2
for d in "$A" "$B"; do
	[ -d "$d" ] || { echo "platform-image-repro-check: $d is not a directory" >&2; exit 2; }
	# before any glob runs: an unreadable directory matches no glob, an unsearchable one no name
	[ -r "$d" ] && [ -x "$d" ] || { echo "platform-image-repro-check: $d cannot be read and searched" >&2; exit 2; }
done
command -v python3 >/dev/null 2>&1 || { echo "platform-image-repro-check: python3 is required" >&2; exit 2; }
# The GPT is read by the repository's own reader, from the same tree: no sfdisk.
wiclayout=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/platform-image-wic-layout.py

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0
bad() { echo "DIFF  $*"; fails=$((fails + 1)); }
ok() { echo "OK    $*"; }

cat >"$tmp/h.py" <<'PY'
import hashlib, json, sys, tarfile

def sha(f, off=0, size=None):
    h = hashlib.sha256()
    f.seek(off)
    left = size
    while left is None or left > 0:
        buf = f.read(1 << 20 if left is None else min(1 << 20, left))
        if not buf:
            break
        h.update(buf)
        if left is not None:
            left -= len(buf)
    return h.hexdigest()

cmd = sys.argv[1]
if cmd == "range":  # range IMG START SIZE SECTORSIZE -> sha256
    with open(sys.argv[2], "rb") as f:
        print(sha(f, int(sys.argv[3]) * int(sys.argv[5]), int(sys.argv[4]) * int(sys.argv[5])))
elif cmd == "firstdiff":  # firstdiff A.members B.members -> first member name whose line differs
    def load(p):
        d = {}
        for l in open(p, encoding="utf-8", errors="surrogateescape"):
            l = l.rstrip("\n")
            d.setdefault(l.split("\t", 1)[0], l)
        return d
    a, b = load(sys.argv[2]), load(sys.argv[3])
    for n in list(a) + [k for k in b if k not in a]:
        if a.get(n) != b.get(n):
            print(n)
            break
    else:
        sys.exit(1)
elif cmd == "tar":    # tar ARCHIVE -> one line per member
    with tarfile.open(sys.argv[2], "r:") as t:
        for m in t:
            n = m.name
            while n.startswith("./"):
                n = n[2:]
            n = n.rstrip("/")
            d = "-"
            if m.isreg():
                d = sha(t.extractfile(m))
            # Security state: xattrs (security.capability included), ACLs and device numbers.
            # Volatile PAX keys (mtime, atime, path, size) are left out.
            px = json.dumps(sorted((k, str(v)) for k, v in m.pax_headers.items()
                                   if k.startswith(("SCHILY.xattr.", "SCHILY.acl.", "LIBARCHIVE.xattr."))))
            dev = "%d:%d" % (m.devmajor, m.devminor) if (m.ischr() or m.isblk()) else "-"
            print("%s\t%s\t%o\t%d:%d\t%s:%s\t%s\t%s\t%s\t%s" % (n, m.type.decode("latin1"), m.mode, m.uid, m.gid,
                  m.uname, m.gname, m.linkname if (m.issym() or m.islnk()) else "-", d, dev, px))
PY

# deco FILE OUT: print the path of a plain copy (FILE itself when not compressed), the status of
# the decompressor tested (a pipeline would report the last command's status).
deco() {
	local f=$1 out=$2 dec
	case $f in
	*.gz) dec="gzip -dc" ;;
	*.bz2) dec="bzip2 -dc" ;;
	*.xz) dec="xz -dc" ;;
	*.zst) dec="zstd -dc" ;;
	*) printf '%s\n' "$f"; return 0 ;;
	esac
	# shellcheck disable=SC2086 # a word list chosen above
	$dec <"$f" >"$out" 2>/dev/null || { rm -f "$out"; return 1; }
	printf '%s\n' "$out"
}

sha_of() { local s; s=$(sha256sum "$1") || return 1; printf '%s\n' "${s%% *}"; }

# cmp_file NAME PATH_A PATH_B
cmp_file() {
	local n=$1 pa=$2 pb=$3 sa sb miss=0
	[ -f "$pa" ] || { bad "$n: missing in A ($pa)"; miss=1; }
	[ -f "$pb" ] || { bad "$n: missing in B ($pb)"; miss=1; }
	[ "$miss" -eq 0 ] || return 0
	sa=$(sha_of "$pa") || { bad "$n: cannot be read"; return 0; }
	sb=$(sha_of "$pb") || { bad "$n: cannot be read"; return 0; }
	if [ "$sa" = "$sb" ]; then ok "$n $sa"; else bad "$n: A=$sa B=$sb"; fi
}

for rel in "optee-ftpm/$TA_UUID.stripped.elf" tee.bin Image; do
	cmp_file "$rel" "$A/$rel" "$B/$rel"
done

# The board's .dtb files: the names found on either side. A name that ends in a 14-digit date
# ("...-<YYYYMMDDhhmmss>.dtb") is that build's dated copy (OE-core kernel-artifact-names.bbclass:
# IMAGE_VERSION_SUFFIX, "-${DATETIME}"), so it never names the same file in both builds; it is
# compared through the undated names that link to it, and a dated copy that no undated name in its
# own directory resolves to fails.
shopt -s nullglob
dtbs=()
dated=()
for f in "$A"/imx95-19x19-frdm-pro*.dtb "$B"/imx95-19x19-frdm-pro*.dtb; do
	if [[ ${f##*/} =~ -[0-9]{14}\.dtb$ ]]; then dated+=("$f"); else dtbs+=("${f##*/}"); fi
done
for f in "${dated[@]}"; do
	r=$(readlink -f "$f")
	linked=0
	for g in "${f%/*}"/imx95-19x19-frdm-pro*.dtb; do
		[[ ${g##*/} =~ -[0-9]{14}\.dtb$ ]] && continue
		if [ "$(readlink -f "$g")" = "$r" ]; then linked=1; break; fi
	done
	[ "$linked" -eq 1 ] || bad "${f##*/}: a dated copy no undated .dtb name links to ($f)"
done
if [ "${#dtbs[@]}" -eq 0 ]; then
	bad "imx95-19x19-frdm-pro*.dtb: none on either side"
else
	while IFS= read -r n; do cmp_file "$n" "$A/$n" "$B/$n"; done < <(printf '%s\n' "${dtbs[@]}" | sort -u)
fi

# The board's machine name: the part of a deploy file name between the image name and ".rootfs"
# (OE-core image.bbclass IMAGE_MACHINE_SUFFIX, "-${MACHINE}").
MACHINE=imx95-19x19-lpddr5-frdm-pro

# image_name FILE: the image recipe name of a deploy file: its name up to ".rootfs" (or up to the
# ".wic"/".tar" extension), less a "-<14-digit date>" and the "-<MACHINE>" part.
image_name() {
	local n=${1##*/}
	case $n in
	*.rootfs*) n=${n%%.rootfs*} ;;
	*.wic*) n=${n%%.wic*} ;;
	*.tar*) n=${n%%.tar*} ;;
	esac
	if [[ $n =~ ^(.+)-[0-9]{14}$ ]]; then n=${BASH_REMATCH[1]}; fi
	n=${n%-"$MACHINE"}
	printf '%s\n' "$n"
}

# names DIR GLOB...: the image names of the files the globs name (links followed), sorted, one per line.
names() {
	local dir=$1 g f
	shift
	for g in "$@"; do
		for f in "$dir"/$g; do
			case $f in *.bmap) continue ;; esac
			# An unmatched glob is absent; a link that does not resolve is skipped here too and
			# fails through dangling() in the main shell (this runs in a subshell, where bad
			# cannot count).
			[ -e "$f" ] || continue
			image_name "$(readlink -f "$f")"
		done
	done | sort -u
}

# in_list WORD LIST...: whether WORD is one of LIST.
in_list() {
	local w=$1 x
	shift
	for x in "$@"; do [ "$x" = "$w" ] && return 0; done
	return 1
}

# pick DIR NAME GLOB...: the one distinct regular file of image NAME the globs name (links
# followed), else fail.
# why: the reason pick last gave, as a suffix (empty when none).
why() { if [ -s "$tmp/why" ]; then printf ' (%s)' "$(<"$tmp/why")"; fi; }

pick() {
	local dir=$1 name=$2 g f r seen=" " stem fstem="" files=() i pa pb
	shift 2
	: >"$tmp/why"
	for g in "$@"; do
		for f in "$dir"/$g; do
			case $f in *.bmap) continue ;; esac
			# An unmatched glob is absent; a link that does not resolve is skipped here too and
			# fails through dangling() in the main shell (this runs in a subshell, where bad
			# cannot count).
			[ -e "$f" ] || continue
			r=$(readlink -f "$f")
			[ "$(image_name "$r")" = "$name" ] || continue
			case "$seen" in *" $r "*) continue ;; esac
			seen="$seen$r "
			# one build may emit several formats of one image: group by stem
			stem=$r
			case $stem in *.gz) stem=${stem%.gz} ;; *.bz2) stem=${stem%.bz2} ;; *.xz) stem=${stem%.xz} ;; *.zst) stem=${stem%.zst} ;; esac
			if [ -z "$fstem" ]; then fstem=$stem; elif [ "$fstem" != "$stem" ]; then return 1; fi
			files+=("$r")
		done
	done
	[ "${#files[@]}" -ge 1 ] || return 1
	# the plain file comes first in the callers' pattern order, then gz bz2 xz zst
	for ((i = 1; i < ${#files[@]}; i++)); do
		if ! pa=$(deco "${files[0]}" "$tmp/pk.0") || ! pb=$(deco "${files[i]}" "$tmp/pk.1"); then
			printf 'cannot decompress %s or %s' "${files[0]}" "${files[i]}" >"$tmp/why"
			rm -f "$tmp/pk.0" "$tmp/pk.1"
			return 1
		fi
		if ! cmp -s "$pa" "$pb"; then
			printf 'formats of one image differ after decompression: %s and %s' "${files[0]}" "${files[i]}" >"$tmp/why"
			rm -f "$tmp/pk.0" "$tmp/pk.1"
			return 1
		fi
		rm -f "$tmp/pk.0" "$tmp/pk.1"
	done
	printf '%s\n' "${files[0]}"
}

# cmp_wic PREFIX WIC_A WIC_B: the GPT entries and the boot and tee-data partitions of one image.
cmp_wic() {
	local p=$1 wa=$2 wb=$3 pa pb s img r part la lb ha hb wic_ok=1
	pa=$(deco "$wa" "$tmp/a.wic") || { bad "${p}wic: A ($wa) cannot be decompressed (corrupt or truncated)"; wic_ok=0; }
	if [ "$wic_ok" -eq 1 ]; then
		pb=$(deco "$wb" "$tmp/b.wic") || { bad "${p}wic: B ($wb) cannot be decompressed (corrupt or truncated)"; wic_ok=0; }
	fi
	if [ "$wic_ok" -eq 1 ]; then
		for s in a b; do
			img=$pa
			[ "$s" = b ] && img=$pb
			python3 -I -B "$wiclayout" entries --wic "$img" >"$tmp/$s.gpt" 2>"$tmp/$s.gpterr" || {
				bad "${p}wic: $s has no usable GPT"
				while IFS= read -r r; do echo "NOTE  ${p}wic $s: $r"; done <"$tmp/$s.gpterr"
				wic_ok=0
				break
			}
		done
	fi
	if [ "$wic_ok" -eq 1 ]; then
		# names, starts and sizes (sector counts); GUIDs are not compared
		if cmp -s "$tmp/a.gpt" "$tmp/b.gpt"; then
			ok "${p}wic GPT entries (names, starts, sizes)"
		else
			bad "${p}wic GPT entries differ: A=[$(tr '\n' ';' <"$tmp/a.gpt")] B=[$(tr '\n' ';' <"$tmp/b.gpt")]"
		fi
		for part in boot tee-data; do
			la=$(while read -r n st sz ss; do if [ "$n" = "$part" ]; then echo "$st $sz $ss"; fi; done <"$tmp/a.gpt")
			lb=$(while read -r n st sz ss; do if [ "$n" = "$part" ]; then echo "$st $sz $ss"; fi; done <"$tmp/b.gpt")
			if [ -z "$la" ] || [ -z "$lb" ]; then bad "${p}wic partition $part: not in the GPT of both images"; continue; fi
			# shellcheck disable=SC2086 # "start size sectorsize"
			ha=$(python3 -I "$tmp/h.py" range "$pa" $la) || { bad "${p}wic partition $part: A unreadable"; continue; }
			# shellcheck disable=SC2086
			hb=$(python3 -I "$tmp/h.py" range "$pb" $lb) || { bad "${p}wic partition $part: B unreadable"; continue; }
			if [ "$ha" = "$hb" ]; then ok "${p}wic partition $part $ha"; else bad "${p}wic partition $part: A=$ha B=$hb"; fi
		done
		echo "NOTE  ${p}wic root partition and .wic digest not compared: the root file system is compared from the rootfs archive"
	fi
	rm -f "$tmp/a.wic" "$tmp/b.wic"
	return 0
}

# cmp_rootfs PREFIX ARCHIVE_A ARCHIVE_B: the root file system of one image, member by member.
cmp_rootfs() {
	local p=$1 ra=$2 rb=$3 ta tb first rt_ok=1
	ta=$(deco "$ra" "$tmp/a.tar") || { bad "${p}rootfs archive: A ($ra) cannot be decompressed (corrupt or truncated)"; rt_ok=0; }
	if [ "$rt_ok" -eq 1 ]; then
		tb=$(deco "$rb" "$tmp/b.tar") || { bad "${p}rootfs archive: B ($rb) cannot be decompressed (corrupt or truncated)"; rt_ok=0; }
	fi
	if [ "$rt_ok" -eq 1 ]; then
		python3 -I "$tmp/h.py" tar "$ta" >"$tmp/a.members" 2>"$tmp/a.err" || { bad "${p}rootfs archive: A cannot be read: $(tr '\n' ' ' <"$tmp/a.err")"; rt_ok=0; }
		python3 -I "$tmp/h.py" tar "$tb" >"$tmp/b.members" 2>"$tmp/b.err" || { bad "${p}rootfs archive: B cannot be read: $(tr '\n' ' ' <"$tmp/b.err")"; rt_ok=0; }
	fi
	if [ "$rt_ok" -eq 1 ]; then
		if cmp -s "$tmp/a.members" "$tmp/b.members"; then
			ok "${p}rootfs members $(sha_of "$tmp/a.members")"
		else
			# not diff(1): its output format differs (BusyBox, in the Alpine CI image, prints unified)
			first=$(python3 -I "$tmp/h.py" firstdiff "$tmp/a.members" "$tmp/b.members") || first="(unknown)"
			bad "${p}rootfs members differ; first differing member: $first"
		fi
	fi
	rm -f "$tmp/a.tar" "$tmp/b.tar"
	return 0
}

# each_image LABEL NOUN FUNC GLOB...: FUNC PREFIX FILE_A FILE_B for each image name found in both
# directories. No image on a side, an image on one side only, or two files of one image on a side
# is a DIFF ("LABEL: NOUN in DIR" for the first and the last).
WIC_GLOBS=('*.wic' '*.wic.gz' '*.wic.bz2' '*.wic.xz' '*.wic.zst')
TAR_GLOBS=('*.rootfs*.tar' '*.rootfs*.tar.gz' '*.rootfs*.tar.bz2' '*.rootfs*.tar.xz' '*.rootfs*.tar.zst')
each_image() {
	local label=$1 noun=$2 fn=$3 n p fa fb have=1
	local -a na nb all
	shift 3
	mapfile -t na < <(names "$A" "$@")
	mapfile -t nb < <(names "$B" "$@")
	[ "${#na[@]}" -gt 0 ] || { bad "$label: $noun in $A"; have=0; }
	[ "${#nb[@]}" -gt 0 ] || { bad "$label: $noun in $B"; have=0; }
	[ "$have" -eq 1 ] || return 0
	mapfile -t all < <(printf '%s\n' "${na[@]}" "${nb[@]}" | sort -u)
	for n in "${all[@]}"; do
		p=
		[ "$multi" -eq 0 ] || p="$n: "
		if ! in_list "$n" "${na[@]}"; then bad "${p}$label: in B only, none in $A"; continue; fi
		if ! in_list "$n" "${nb[@]}"; then bad "${p}$label: in A only, none in $B"; continue; fi
		fa=$(pick "$A" "$n" "$@") || { bad "${p}$label: $noun in $A$(why)"; fa=; }
		fb=$(pick "$B" "$n" "$@") || { bad "${p}$label: $noun in $B$(why)"; fb=; }
		if [ -n "$fa" ] && [ -n "$fb" ]; then "$fn" "$p" "$fa" "$fb"; fi
	done
	return 0
}

# link_why LINK: why LINK does not resolve. "is missing" when its chain of links ends at a name
# absent from a directory that can be searched; "cannot be resolved" otherwise: a loop (more than
# 40 links, the kernel's limit), or a directory on the way that cannot be searched or is no
# directory. Plain readlink only (BusyBox has it).
link_why() {
	local p=$1 t a n=0
	while [ -L "$p" ]; do
		n=$((n + 1))
		[ "$n" -le 40 ] || { echo "cannot be resolved"; return 0; }
		t=$(readlink "$p") || { echo "cannot be resolved"; return 0; }
		case $t in /*) p=$t ;; *) p=${p%/*}/$t ;; esac
	done
	# the nearest ancestor of the last name that exists (or is a link)
	a=$p
	while :; do
		case $a in */*) a=${a%/*} ;; *) a=. ;; esac
		[ -n "$a" ] || a=/
		if [ -e "$a" ] || [ -L "$a" ]; then break; fi
	done
	if [ -d "$a" ] && [ -x "$a" ]; then echo "is missing"; else echo "cannot be resolved"; fi
}

# dangling DIR GLOB...: a DIFF for each link the globs name that does not resolve (a broken deploy
# link is a fault, not a missing image), named relative to DIR, with link_why's reason.
dangling() {
	local dir=$1 g f seen=" "
	shift
	for g in "$@"; do
		for f in "$dir"/$g; do
			case $f in *.bmap) continue ;; esac
			if ! [ -L "$f" ] || [ -e "$f" ]; then continue; fi
			case "$seen" in *" $f "*) continue ;; esac
			seen="$seen$f "
			bad "${f#"$dir"/}: a dangling link in $dir (its target $(readlink "$f") $(link_why "$f"))"
		done
	done
}
dangling "$A" "${WIC_GLOBS[@]}" "${TAR_GLOBS[@]}"
dangling "$B" "${WIC_GLOBS[@]}" "${TAR_GLOBS[@]}"

# With more than one image name (a PI_DEBUG=1 build: the production and the debug image), each
# OK/DIFF line of an image starts with its name.
mapfile -t allnames < <({ names "$A" "${WIC_GLOBS[@]}" "${TAR_GLOBS[@]}"; names "$B" "${WIC_GLOBS[@]}" "${TAR_GLOBS[@]}"; } | sort -u)
multi=0
[ "${#allnames[@]}" -le 1 ] || multi=1

# --- the .wic ---
each_image wic "not exactly one image" cmp_wic "${WIC_GLOBS[@]}"

# --- the root file system ---
each_image "rootfs archive" "not exactly one" cmp_rootfs "${TAR_GLOBS[@]}"

if [ "$fails" -ne 0 ]; then
	echo "platform-image-repro-check: $fails artefact(s) differ or are missing" >&2
	exit 1
fi
echo "platform-image-repro-check: all artefacts match"
