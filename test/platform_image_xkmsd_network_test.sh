#!/usr/bin/env bash
# The recipe text holds a literal ${PN} and ${systemd_unitdir}; the single quotes are meant.
# shellcheck disable=SC2016
# Static check of the gbe-network recipe (R7, owner decision (ruling 1873, queue item 479);
# docs/plans/24.md slices S3 and S6): the two systemd-networkd files (DHCP for
# IPv4, IPv6 off, no forwarding, no discovery responder), the recipe that
# installs only them, and that the image recipe installs it once. No bitbake.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
FAILS=0

dir_rel=platform-image/recipes-security/gbe-network
recipe_rel=$dir_rel/gbe-network.bb
port0_rel=$dir_rel/files/10-xkmsd-port0.network
port1_rel=$dir_rel/files/10-xkmsd-port1.network

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# Every [Section]/Key=value each file must hold, and no other value for the key.
REQUIRED='Link/RequiredForOnline=no
Network/DHCP=ipv4
Network/LinkLocalAddressing=no
Network/IPv6AcceptRA=no
Network/LLMNR=no
Network/MulticastDNS=no
Network/LLDP=no
Network/EmitLLDP=no
Network/IPv4Forwarding=no
Network/IPv6Forwarding=no
DHCPv4/SendHostname=no
DHCPv4/UseHostname=no
DHCPv4/UseDomains=no'

# active FILE: the file's settings as Section/Key=value lines (comments, blank
# lines and section headers dropped; surrounding blanks trimmed).
active() {
	local f=$1 l sec=''
	while IFS= read -r l || [ -n "$l" ]; do
		l=${l#"${l%%[![:space:]]*}"}
		l=${l%"${l##*[![:space:]]}"}
		case $l in '' | '#'* | ';'*) continue ;; '['*']')
			sec=${l#[}
			sec=${sec%]}
			continue
			;;
		esac
		printf '%s/%s\n' "$sec" "$l"
	done <"$f"
}

# files_ok DIR: exactly two .network files, port0 and port1.
files_ok() {
	local d=$1 f n=0 names=''
	for f in "$d"/*.network; do
		[ -e "$f" ] || continue
		n=$((n + 1))
		names="$names ${f##*/}"
	done
	[ "$n" -eq 2 ] || {
		echo "want two .network files, got $n:$names"
		return 1
	}
	case $names in *' 10-xkmsd-port0.network'*' 10-xkmsd-port1.network'*) ;; *)
		echo "unexpected .network files:$names"
		return 1
		;;
	esac
	return 0
}

# path_of FILE: the single Path= value of [Match], else fails.
path_of() {
	local a l n=0 v=''
	a=$(active "$1")
	while IFS= read -r l; do
		case $l in Match/Path=*)
			n=$((n + 1))
			v=${l#Match/Path=}
			;;
		esac
	done <<<"$a"
	[ "$n" -eq 1 ] && [ -n "$v" ] || {
		echo "want one Path= in [Match], got $n"
		return 1
	}
	case $v in *' '*)
		echo "Path= holds more than one value"
		return 1
		;;
	esac
	printf '%s\n' "$v"
}

# match_ok FILE: [Match] holds exactly one Path= and no Name=, Type= or Driver=.
match_ok() {
	local a l
	path_of "$1" >/dev/null || {
		path_of "$1"
		return 1
	}
	a=$(active "$1")
	while IFS= read -r l; do
		case $l in Match/Name=* | Match/Type=* | Match/Driver=* | Match/OriginalName=* | Match/MACAddress=* | Match/PermanentMACAddress=*)
			echo "match by other than Path: $l"
			return 1
			;;
		esac
	done <<<"$a"
	return 0
}

# keys_ok FILE: every REQUIRED setting is present in its section, and no other
# value is set for any of those keys (DHCP is ipv4 and only ipv4).
keys_ok() {
	local a r l key
	a=$(active "$1")
	while IFS= read -r r; do
		key=${r%%=*}
		case $'\n'$a$'\n' in *$'\n'"$r"$'\n'*) ;; *)
			echo "missing $r"
			return 1
			;;
		esac
		while IFS= read -r l; do
			case $l in "$key="*)
				[ "$l" = "$r" ] || {
					echo "wrong value: $l (want $r)"
					return 1
				}
				;;
			esac
		done <<<"$a"
	done <<<"$REQUIRED"
	return 0
}

# noaddr_ok FILE: no address, gateway, name server or host name key, and no IPv4
# or IPv6 address literal in any value other than the Path= device path.
noaddr_ok() {
	local a l v re4 re6
	re4='(^|[^0-9.])[0-9]{1,3}(\.[0-9]{1,3}){3}([^0-9.]|$)'
	re6='(^|[^0-9A-Fa-f:])[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,}'
	a=$(active "$1")
	while IFS= read -r l; do
		case $l in
		Match/Path=*) continue ;;
		*/Address=* | */Gateway=* | */DNS=* | */NTP=* | */Hostname=* | */Domains=* | Route/* | Address/*)
			echo "address setting: $l"
			return 1
			;;
		esac
		v=${l#*=}
		if [[ $v =~ $re4 ]]; then
			echo "IPv4 literal: $l"
			return 1
		fi
		if [[ $v =~ $re6 ]]; then
			echo "IPv6 literal: $l"
			return 1
		fi
	done <<<"$a"
	return 0
}

# differ_ok FILE0 FILE1: the two Path= values differ.
differ_ok() {
	local p0 p1
	p0=$(path_of "$1") || return 1
	p1=$(path_of "$2") || return 1
	[ "$p0" != "$p1" ] || {
		echo "both files match $p0"
		return 1
	}
	return 0
}

# recipe_ok FILE: allarch; fetches, installs and packages the two files and
# nothing else; no unit, user or package dependency.
recipe_ok() {
	local f=$1 t l nsrc=0 ninst=0 nfiles=0 files_line
	files_line='FILES:${PN} = "${systemd_unitdir}/network/10-xkmsd-port0.network ${systemd_unitdir}/network/10-xkmsd-port1.network"'
	t=$(<"$f")
	case $t in *'inherit allarch'*) ;; *)
		echo "not allarch"
		return 1
		;;
	esac
	case $t in *SYSTEMD_SERVICE* | *'inherit systemd'* | *useradd* | *USERADD* | *GROUPADD* | *RDEPENDS* | *RRECOMMENDS* | *pkg_postinst*)
		echo "recipe adds a unit, user or dependency"
		return 1
		;;
	esac
	while IFS= read -r l; do
		case $l in '#'*) continue ;; esac
		# the licence text of OE-core, not a fetched file
		[ "$l" != 'LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"' ] || continue
		case $l in *file://*)
			case $l in *file://10-xkmsd-port0.network* | *file://10-xkmsd-port1.network*) ;; *)
				echo "fetches another file: $l"
				return 1
				;;
			esac
			nsrc=$((nsrc + 1))
			;;
		esac
		case $l in *'install -m'*)
			case $l in *'/10-xkmsd-port0.network ${D}${systemd_unitdir}/network/' | *'/10-xkmsd-port1.network ${D}${systemd_unitdir}/network/') ;; *)
				echo "installs another file: $l"
				return 1
				;;
			esac
			ninst=$((ninst + 1))
			;;
		esac
		case $l in FILES*)
			[ "$l" = "$files_line" ] || {
				echo "FILES is not exactly the two .network files: $l"
				return 1
			}
			nfiles=$((nfiles + 1))
			;;
		esac
	done <"$f"
	[ "$nfiles" -eq 1 ] || {
		echo "want one FILES line, got $nfiles"
		return 1
	}
	[ "$nsrc" -eq 2 ] && [ "$ninst" -eq 2 ] || {
		echo "want two fetched and two installed files, got $nsrc and $ninst"
		return 1
	}
	return 0
}

# image_ok FILE: an active IMAGE_INSTALL line (=, += or :append) of the image
# recipe installs gbe-network, as a word, exactly once (R7, owner decision
# (ruling 1873, queue item 479)).
image_ok() {
	local f=$1 l v w n=0
	while IFS= read -r l; do
		[[ $l =~ ^IMAGE_INSTALL(:append)?\ *[+]?=\ *\"([^\"]*)\" ]] || continue
		v=${BASH_REMATCH[2]}
		for w in $v; do [ "$w" != gbe-network ] || n=$((n + 1)); done
	done <"$f"
	[ "$n" -eq 1 ] || {
		echo "$f installs gbe-network $n times, want once"
		return 1
	}
	return 0
}

t() {
	local name=$1 out
	shift
	if out=$("$@" 2>&1); then pass "$name"; else fail "$name" "$out"; fi
}
neg() {
	local name=$1 out
	shift
	if out=$("$@" 2>&1); then fail "$name" "expected a failure"; else pass "$name ($out)"; fi
}

t "exactly two .network files" files_ok "$ROOT/$dir_rel/files"
for p in "$port0_rel" "$port1_rel"; do
	n=${p##*/}
	t "$n: one Path= match, no Name/Type/Driver" match_ok "$ROOT/$p"
	t "$n: every required key and value" keys_ok "$ROOT/$p"
	t "$n: no address, gateway, name server or host name" noaddr_ok "$ROOT/$p"
done
t "the two Path= values differ" differ_ok "$ROOT/$port0_rel" "$ROOT/$port1_rel"
t "recipe: allarch, the two files only" recipe_ok "$ROOT/$recipe_rel"
t "the image recipe installs gbe-network once" image_ok "$ROOT/platform-image/recipes-core/images/trusted-imx95-image.bb"

# negative cases on scratch copies
p0=$(<"$ROOT/$port0_rel")
edit() { # FROM TO NEWFILE (literal replace on a copy of port0)
	printf '%s\n' "${p0//"$1"/"$2"}" >"$3"
}
add() { # NEWFILE LINE... (port0 with lines appended)
	local f=$1
	shift
	printf '%s\n' "$p0" "$@" >"$f"
}

mkdir -p "$scratch/three"
cp "$ROOT/$dir_rel"/files/*.network "$scratch/three/"
cp "$ROOT/$port0_rel" "$scratch/three/10-xkmsd-port2.network"
neg "negative: three .network files" files_ok "$scratch/three"

add "$scratch/twopath.network" '[Match]' 'Path=platform-4cb00000.pcie-pci-0003:00:00.0'
neg "negative: two Path= matches" match_ok "$scratch/twopath.network"
edit 'Path=' '#Path=' "$scratch/nopath.network"
neg "negative: no Path= match" match_ok "$scratch/nopath.network"
for k in Name=eth0 Type=ether Driver=fsl_enetc4; do
	add "$scratch/$k.network" '[Match]' "$k"
	neg "negative: match by ${k%%=*}" match_ok "$scratch/$k.network"
done

cp "$ROOT/$port0_rel" "$scratch/same.network"
neg "negative: both files match the same path" differ_ok "$ROOT/$port0_rel" "$scratch/same.network"

edit 'DHCP=ipv4' 'DHCP=yes' "$scratch/dhcp.network"
neg "negative: DHCP=yes" keys_ok "$scratch/dhcp.network"
while IFS= read -r r; do
	kv=${r#*/}
	edit "$kv" "#$kv" "$scratch/missing.network"
	neg "negative: missing ${kv%%=*}" keys_ok "$scratch/missing.network"
	add "$scratch/extra.network" "[${r%%/*}]" "${kv%%=*}=yes"
	neg "negative: second value for ${kv%%=*}" keys_ok "$scratch/extra.network"
done <<<"$REQUIRED"
edit '[DHCPv4]' '[Link]' "$scratch/section.network"
neg "negative: DHCPv4 keys in the wrong section" keys_ok "$scratch/section.network"

v4=$((RANDOM % 223 + 1)).$((RANDOM % 256)).$((RANDOM % 256)).$((RANDOM % 254 + 1))
v6=$(printf 'fd%02x:%x::%x' $((RANDOM % 256)) $((RANDOM % 65536)) $((RANDOM % 65535 + 1)))
add "$scratch/addr.network" '[Network]' "Address=$v4/24"
neg "negative: Address= key" noaddr_ok "$scratch/addr.network"
add "$scratch/v4.network" '[Network]' "Description=port at $v4"
neg "negative: IPv4 literal" noaddr_ok "$scratch/v4.network"
add "$scratch/v6.network" '[Network]' "Description=port at $v6"
neg "negative: IPv6 literal" noaddr_ok "$scratch/v6.network"
add "$scratch/host.network" '[DHCPv4]' "Hostname=xkmsd$RANDOM"
neg "negative: host name" noaddr_ok "$scratch/host.network"

t0=$(<"$ROOT/$recipe_rel")
printf '%s\n' "${t0//inherit allarch/inherit nopackages}" >"$scratch/arch.bb"
neg "negative: recipe not allarch" recipe_ok "$scratch/arch.bb"
printf '%s\n' "$t0" 'SRC_URI += "file://other.network"' >"$scratch/src.bb"
neg "negative: recipe fetches a third file" recipe_ok "$scratch/src.bb"
printf '%s\n' "${t0//73f1eb20/73f1eb21}" >"$scratch/lic.bb"
neg "negative: recipe names another licence checksum" recipe_ok "$scratch/lic.bb"
printf '%s\n' "$t0" '    install -m 0644 ${UNPACKDIR}/other.conf ${D}${sysconfdir}/' >"$scratch/inst.bb"
neg "negative: recipe installs another file" recipe_ok "$scratch/inst.bb"
printf '%s\n' "$t0" 'SYSTEMD_SERVICE:${PN} = "x.service"' >"$scratch/unit.bb"
neg "negative: recipe adds a unit" recipe_ok "$scratch/unit.bb"
printf '%s\n' "$t0" 'FILES:${PN} += "${sysconfdir}"' >"$scratch/files.bb"
neg "negative: FILES packages more" recipe_ok "$scratch/files.bb"

printf '%s\n' 'IMAGE_INSTALL = "packagegroup-core-boot xkmsd"' >"$scratch/none.bb"
neg "negative: image without gbe-network" image_ok "$scratch/none.bb"
printf '%s\n' 'IMAGE_INSTALL = "packagegroup-core-boot gbe-network"' 'IMAGE_INSTALL:append = " gbe-network"' >"$scratch/twice.bb"
neg "negative: image installs gbe-network twice" image_ok "$scratch/twice.bb"
printf '%s\n' '# IMAGE_INSTALL:append = " gbe-network"' 'IMAGE_INSTALL = "packagegroup-core-boot"' >"$scratch/comment.bb"
neg "negative: gbe-network only in a comment" image_ok "$scratch/comment.bb"
printf '%s\n' 'IMAGE_INSTALL:append = " gbe-network-tools"' >"$scratch/prefix.bb"
neg "negative: another package named gbe-network-*" image_ok "$scratch/prefix.bb"

finish
