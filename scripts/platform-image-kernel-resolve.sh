#!/usr/bin/env bash
# platform-image-kernel-resolve.sh: checks a kernel .config against the image's
# kernel fragments and platform-image/kernel-required.txt, one line per symbol;
# --resolve first resolves the fragments in a kernel source tree with the
# kernel's own Kconfig tooling (offline, no kernel build). Issue #314.
# The --check path uses bash builtins only (scripts/platform-image-kernel-config.sh
# runs it with a PATH of sed and dirname).
set -euo pipefail

me=platform-image-kernel-resolve
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

usage() {
	printf '%s\n' \
		"usage: $me --check CONFIG [--src DIR] [--required-only] [--table FILE] [--bbappend FILE]" \
		"       $me --resolve --src DIR --defconfig NAME --out DIR [--cross PREFIX] [--table FILE] [--bbappend FILE]" \
		"" \
		"--check compares CONFIG with every line of the required table and every" \
		"assignment of the fragments the bbappend's SRC_URI assignments list\" \\
		\"(a backslash continuation line belongs to its assignment), one line per symbol:" \
		"  KEPT     the .config has the wanted value (a missing symbol counts as n)" \
		"  DROPPED  wanted y, m or a value; the .config has it unset or missing" \
		"  CHANGED  the .config has another value" \
		"  UNKNOWN  (--src) no config or menuconfig entry in any Kconfig file under DIR" \
		"  DRIFT    a fragment assignment the table lacks or disagrees with, or a table" \
		"           line no fragment sets (not with --required-only)" \
		"With --src, a DROPPED symbol's definitions, depends on lines (and enclosing" \
		"if/menu conditions in the same file) and select lines are cited by file:line." \
		"--required-only checks the table's symbols alone, without DRIFT." \
		"--resolve runs, in order: make -C DIR ARCH=arm64 O=OUT NAME;" \
		"DIR/scripts/kconfig/merge_config.sh -m -O OUT OUT/.config <fragments in SRC_URI" \
		"order>; make -C DIR ARCH=arm64 O=OUT olddefconfig; then --check OUT/.config" \
		"--src DIR. --cross sets CROSS_COMPILE; without it toolchain-dependent symbols" \
		"resolve against the host compiler." \
		"Defaults: --table platform-image/kernel-required.txt, --bbappend" \
		"platform-image/recipes-kernel/linux/linux-imx_%.bbappend (fragments in files/)." \
		"Exit: 0 every symbol KEPT and no DRIFT, 1 findings, 2 usage or missing input."
}

die() { # die MESSAGE: a usage or input error
	echo "$me: $1" >&2
	exit 2
}

mode='' cfg='' src='' defconfig='' out='' cross='' required_only=0
table=$root/platform-image/kernel-required.txt
bbappend=$root/platform-image/recipes-kernel/linux/linux-imx_%.bbappend
need_arg() { [ "$2" -ge 2 ] || die "$1 needs an argument (see --help)"; }
while [ "$#" -gt 0 ]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	--check)
		need_arg "$1" "$#"
		[ -z "$mode" ] || die "--check and --resolve are exclusive"
		mode=check cfg=$2
		shift 2
		;;
	--resolve)
		[ -z "$mode" ] || die "--check and --resolve are exclusive"
		mode=resolve
		shift
		;;
	--src | --defconfig | --out | --cross | --table | --bbappend)
		need_arg "$1" "$#"
		case $1 in
		--src) src=$2 ;;
		--defconfig) defconfig=$2 ;;
		--out) out=$2 ;;
		--cross) cross=$2 ;;
		--table) table=$2 ;;
		--bbappend) bbappend=$2 ;;
		esac
		shift 2
		;;
	--required-only)
		required_only=1
		shift
		;;
	*) die "unknown argument: $1 (see --help)" ;;
	esac
done
[ -n "$mode" ] || die "give --check CONFIG or --resolve (see --help)"
[ -f "$table" ] || die "no required table: $table"
[ -f "$bbappend" ] || die "no bbappend: $bbappend"
[ -z "$src" ] || [ -d "$src" ] || die "no source directory: $src"

# The fragments, in the order the bbappend's SRC_URI assignments list them. A
# physical line ending in a backslash is joined with the next one (backslash
# dropped, a space between) before the SRC_URI match, so a continuation belongs
# to the assignment it continues; one of another variable adds nothing.
frags=()
frag_words() { # frag_words LOGICAL_LINE: collect the file://*.cfg words of a SRC_URI assignment
	local w
	[[ $1 =~ ^[[:space:]]*SRC_URI([:+=. a-z_]*)= ]] || return 0
	for w in $1; do
		w=${w//\"/}
		[[ $w == file://*.cfg ]] && frags+=("${bbappend%/*}/files/${w#file://}")
	done
	return 0
}
joined=''
while IFS= read -r l || [ -n "$l" ]; do
	if [[ $l == *\\ ]]; then
		joined+="${l%\\} "
		continue
	fi
	frag_words "$joined$l"
	joined=''
done <"$bbappend"
[ -z "$joined" ] || frag_words "$joined" # a last line ending in a backslash
[ "${#frags[@]}" -gt 0 ] || die "the bbappend lists no .cfg fragment: $bbappend"
for f in "${frags[@]}"; do [ -f "$f" ] || die "fragment listed in the bbappend is missing: $f"; done

if [ "$mode" = resolve ]; then
	[ -n "$src" ] || die "--resolve needs --src DIR"
	[ -n "$defconfig" ] || die "--resolve needs --defconfig NAME"
	[ -n "$out" ] || die "--resolve needs --out DIR"
	[ -f "$src/Makefile" ] || die "no Makefile in $src"
	[ -f "$src/scripts/kconfig/merge_config.sh" ] || die "no scripts/kconfig/merge_config.sh in $src"
	mkdir -p "$out"
	out=$(cd "$out" && pwd -P)
	mk=(make -C "$src" ARCH=arm64 O="$out")
	if [ -n "$cross" ]; then
		mk+=(CROSS_COMPILE="$cross")
	else
		echo "WARN host compiler: toolchain-dependent symbols unreliable"
	fi
	# The tools' own output goes to OUT/kernel-resolve.log; this script's lines
	# stay readable.
	log=$out/kernel-resolve.log
	: >"$log"
	"${mk[@]}" "$defconfig" >>"$log" 2>&1 || { echo "$me: make $defconfig failed; see $log" >&2; exit 1; }
	ARCH=arm64 "$src/scripts/kconfig/merge_config.sh" -m -O "$out" "$out/.config" "${frags[@]}" >>"$log" 2>&1 ||
		{ echo "$me: merge_config.sh failed; see $log" >&2; exit 1; }
	"${mk[@]}" olddefconfig >>"$log" 2>&1 || { echo "$me: make olddefconfig failed; see $log" >&2; exit 1; }
	echo "resolved: $out/.config (tool output in $log)"
	cfg=$out/.config
fi
[ -f "$cfg" ] || die "no config file: $cfg"

# The required table: SYMBOL=VALUE lines, in order.
declare -A want=() fval=() fsrc=() got=()
syms=()
n=0
while IFS= read -r l || [ -n "$l" ]; do
	n=$((n + 1))
	case $l in '' | '#'*) continue ;; esac
	[[ $l =~ ^([A-Za-z0-9_]+)=(.*)$ ]] || die "${table##*/}:$n: not SYMBOL=VALUE: $l"
	want[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
	syms+=("${BASH_REMATCH[1]}")
done <"$table"
[ "${#syms[@]}" -gt 0 ] || { echo "$me: no required symbols in $table" >&2; exit 1; }

# The fragments' assignments ("# CONFIG_X is not set" is X=n).
for f in "${frags[@]}"; do
	n=0
	while IFS= read -r l || [ -n "$l" ]; do
		n=$((n + 1))
		if [[ $l =~ ^#\ CONFIG_([A-Za-z0-9_]+)\ is\ not\ set ]]; then
			s=${BASH_REMATCH[1]} v=n
		elif [[ $l =~ ^CONFIG_([A-Za-z0-9_]+)=(.*)$ ]]; then
			s=${BASH_REMATCH[1]} v=${BASH_REMATCH[2]}
		else
			continue
		fi
		fval[$s]=$v fsrc[$s]=${f##*/}:$n
	done <"$f"
done

# The .config.
while IFS= read -r l || [ -n "$l" ]; do
	if [[ $l =~ ^#\ CONFIG_([A-Za-z0-9_]+)\ is\ not\ set ]]; then
		got[${BASH_REMATCH[1]}]=n
	elif [[ $l =~ ^CONFIG_([A-Za-z0-9_]+)=(.*)$ ]]; then
		got[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
	fi
done <"$cfg"

# DRIFT between the fragments and the table; fragment-only symbols are checked
# too, with the fragment's value.
drift=0
declare -A kind=()
for s in "${syms[@]}"; do kind[$s]=required; done
if [ "$required_only" -eq 0 ]; then
	for s in "${syms[@]}"; do
		if [ -z "${fval[$s]+x}" ]; then
			echo "DRIFT    $s: ${table##*/} has ${want[$s]}, no fragment sets it"
			drift=$((drift + 1))
		elif [ "${fval[$s]}" != "${want[$s]}" ]; then
			echo "DRIFT    $s: ${fsrc[$s]} sets ${fval[$s]}, ${table##*/} has ${want[$s]}"
			drift=$((drift + 1))
		fi
	done
	for f in "${frags[@]}"; do
		n=0
		while IFS= read -r l || [ -n "$l" ]; do
			n=$((n + 1))
			if [[ $l =~ ^#\ CONFIG_([A-Za-z0-9_]+)\ is\ not\ set ]] || [[ $l =~ ^CONFIG_([A-Za-z0-9_]+)= ]]; then
				s=${BASH_REMATCH[1]}
				[ -z "${want[$s]+x}" ] || continue
				[ -z "${kind[$s]+x}" ] || continue
				echo "DRIFT    $s: ${f##*/}:$n sets ${fval[$s]}, ${table##*/} lacks it"
				drift=$((drift + 1))
				kind[$s]=fragment want[$s]=${fval[$s]}
				syms+=("$s")
			fi
		done <"$f"
	done
fi

# With --src: every Kconfig file under DIR, for definitions, depends on lines
# (the entry's own, and enclosing if and menu conditions in the same file) and
# select lines naming a checked symbol.
declare -A defs=() deps=() sels=()
scan_kconfig() { # scan_kconfig FILE REL
	local f=$1 rel=$2 l t ln=0 start=0 cur='' acc='' inhelp=0 helpind=-1 ws ind e s
	local -a stack=()
	while IFS= read -r l || [ -n "$l" ]; do
		ln=$((ln + 1))
		if [ -n "$acc" ]; then
			l="$acc ${l#"${l%%[![:space:]]*}"}" acc=''
		else
			start=$ln
		fi
		if [[ $l == *\\ ]]; then
			acc=${l%\\}
			acc=${acc%"${acc##*[![:space:]]}"}
			continue
		fi
		t=${l#"${l%%[![:space:]]*}"}
		if [ "$inhelp" -eq 1 ]; then
			[ -n "$t" ] || continue
			ws=${l%%[![:space:]]*}
			ws=${ws//$'\t'/        }
			ind=${#ws}
			if [ "$helpind" -lt 0 ]; then
				helpind=$ind
				continue
			fi
			[ "$ind" -lt "$helpind" ] || continue
			inhelp=0
		fi
		case $t in
		'' | '#'*) continue ;;
		help | help\ * | ---help---*)
			inhelp=1 helpind=-1
			continue
			;;
		esac
		if [[ $t =~ ^(config|menuconfig)[[:space:]]+([A-Za-z0-9_]+) ]]; then
			cur=${BASH_REMATCH[2]}
			if [ -n "${want[$cur]+x}" ]; then
				defs[$cur]+="$rel:$start"$'\n'
				for e in "${stack[@]}"; do [ "$e" = @menu ] || deps[$cur]+="$e"$'\n'; done
			fi
		elif [[ $t =~ ^depends[[:space:]]+on[[:space:]]+(.*)$ ]]; then
			if [ "$cur" = @menu ] && [ "${#stack[@]}" -gt 0 ]; then
				if [ "${stack[-1]}" = @menu ]; then
					stack[-1]="$rel:$start: menu depends on ${BASH_REMATCH[1]}"
				else
					stack[-1]+="; $rel:$start: menu depends on ${BASH_REMATCH[1]}"
				fi
			elif [ -n "$cur" ] && [ "${cur:0:1}" != @ ] && [ -n "${want[$cur]+x}" ]; then
				deps[$cur]+="$rel:$start: depends on ${BASH_REMATCH[1]}"$'\n'
			fi
		elif [[ $t =~ ^select[[:space:]]+([A-Za-z0-9_]+) ]]; then
			s=${BASH_REMATCH[1]}
			[ -z "${want[$s]+x}" ] || sels[$s]+="$rel:$start (config ${cur:-?})"$'\n'
		elif [[ $t =~ ^if[[:space:]]+(.*)$ ]]; then
			stack+=("$rel:$start: if ${BASH_REMATCH[1]}")
			cur=''
		elif [[ $t =~ ^menu([[:space:]]|$) ]]; then
			stack+=("@menu")
			cur=@menu
		elif [[ $t =~ ^(endif|endmenu)([[:space:]]|$) ]]; then
			[ "${#stack[@]}" -eq 0 ] || unset 'stack[-1]'
			cur=''
		elif [[ $t =~ ^(choice|endchoice|comment|source|rsource|osource|orsource|mainmenu)([[:space:]]|$) ]]; then
			cur=''
		fi
	done <"$f"
}
if [ -n "$src" ]; then
	src=$(cd "$src" && pwd -P)
	shopt -s globstar nullglob
	for k in "$src"/**/Kconfig*; do
		[ -f "$k" ] || continue
		case $k in *.orig | *.rej | *~) continue ;; esac
		scan_kconfig "$k" "${k#"$src"/}"
	done
	shopt -u globstar nullglob
fi

# One line per symbol.
kept=0 dropped=0 changed=0 unknown=0
for s in "${syms[@]}"; do
	w=${want[$s]} g=${got[$s]:-}
	if [ -n "$src" ] && [ -z "${defs[$s]:-}" ]; then
		st=UNKNOWN
	elif [ "$g" = "$w" ] || { [ "$w" = n ] && { [ -z "$g" ] || [ "$g" = n ]; }; }; then
		st=KEPT
	elif [ -z "$g" ] || [ "$g" = n ]; then
		st=DROPPED
	else
		st=CHANGED
	fi
	printf '%-8s %s %s: want %s, got %s\n' "$st" "${kind[$s]}" "$s" "$w" "${g:-missing}"
	case $st in
	KEPT) kept=$((kept + 1)) ;;
	DROPPED)
		dropped=$((dropped + 1))
		if [ -n "$src" ]; then
			while IFS= read -r l; do [ -z "$l" ] || echo "         defined at $l"; done <<<"${defs[$s]}"
			while IFS= read -r l; do [ -z "$l" ] || echo "         $l"; done <<<"${deps[$s]:-}"
			while IFS= read -r l; do [ -z "$l" ] || echo "         selected at $l"; done <<<"${sels[$s]:-}"
		fi
		;;
	CHANGED) changed=$((changed + 1)) ;;
	UNKNOWN) unknown=$((unknown + 1)) ;;
	esac
done
echo "SUMMARY kernel-resolve: $kept kept, $dropped dropped, $changed changed, $unknown unknown"
[ "$drift" -eq 0 ] || echo "SUMMARY kernel-resolve: $drift drift between the fragments and ${table##*/}"
[ $((dropped + changed + unknown + drift)) -eq 0 ] || exit 1
