#!/usr/bin/env bash
# The recipe text holds literal ${...} expressions; the single quotes are meant.
# shellcheck disable=SC2016
# Static check of the xkmsd recipe (docs/SPEC.md, `platform-image`: "It runs
# xkmsd from go-xkms on its Linux side") and of the production image that
# installs it. No bitbake, no network.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

recipe_rel=platform-image/recipes-security/xkmsd/xkmsd_git.bb
image_rel=platform-image/recipes-core/images/trusted-imx95-image.bb
unit_rel=platform-image/recipes-security/xkmsd/files/xkmsd.service
conf_rel=platform-image/recipes-security/xkmsd/files/xkmsd.yaml
dev_rel=platform-image/recipes-security/xkmsd/dev/xkmsd-dev.yaml
netface_rel=scripts/platform-image-xkmsd-netface.sh
build_rel=platform-image/recipes-security/xkmsd/files/xkmsd-build.sh
mount_rel=platform-image/recipes-security/xkmsd/files/var-lib-xkms.mount
wks_rel=platform-image/files/wic/trusted-imx95.wks.in
devrec_rel=platform-image/recipes-security/xkmsd/trusted-imx95-xkmsd-dev_1.0.bb
debug_rel=platform-image/recipes-core/images/trusted-imx95-image-debug.bb
devpkg=trusted-imx95-xkmsd-dev

scratch=$(mktemp -d)
trap 'rm -rf "$scratch" "$TMP_ROOT"' EXIT

# val FILE NAME: the value of the first active `NAME = "value"` line.
val() {
	local f=$1 name=$2 l v
	while IFS= read -r l; do
		case $l in "$name = \""*'"')
			v=${l#"$name = \""}
			printf '%s' "${v%\"}"
			return 0
			;;
		esac
	done <"$f"
	return 1
}

# has FILE TEXT: an active (not comment) line holds TEXT.
has() {
	local l s
	while IFS= read -r l; do
		s=${l#"${l%%[![:space:]]*}"}
		case $s in '#'*) continue ;; esac
		case $l in *"$2"*) return 0 ;; esac
	done <"$1"
	return 1
}

# recipe_ok FILE: a tagged go-xkms release, its commit, the PV of the tag,
# AGPL-3.0-only, a sha256-checked Go archive, the pinned toolchain only,
# modules verified against go.sum, aarch64 only, the binary packaged.
recipe_ok() {
	local f=$1 tag pv rev sha
	tag=$(val "$f" XKMS_TAG) || { echo "no XKMS_TAG"; return 1; }
	[[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || { echo "XKMS_TAG '$tag' is not a release tag"; return 1; }
	pv=$(val "$f" PV) || { echo "no PV"; return 1; }
	[ "$pv" = "${tag#v}" ] || { echo "PV '$pv' is not the tag '$tag' without its v"; return 1; }
	rev=$(val "$f" SRCREV) || { echo "no SRCREV"; return 1; }
	[[ $rev =~ ^[0-9a-f]{40}$ ]] || { echo "SRCREV '$rev' is not a full commit"; return 1; }
	[ "$(val "$f" LICENSE)" = AGPL-3.0-only ] || { echo "LICENSE is not AGPL-3.0-only"; return 1; }
	has "$f" 'git://github.com/jeremyhahn/go-xkms;' || { echo "SRC_URI is not go-xkms"; return 1; }
	has "$f" "nobranch=1;tag=$tag;" || { echo "SRC_URI does not pin the tag XKMS_TAG names"; return 1; }
	if has "$f" 'branch=' && ! has "$f" 'nobranch=1'; then echo "SRC_URI follows a branch"; return 1; fi
	sha=$(val "$f" 'SRC_URI[go.sha256sum]') || { echo "no Go archive sha256"; return 1; }
	[[ $sha =~ ^[0-9a-f]{64}$ ]] || { echo "Go archive sha256 '$sha' is malformed"; return 1; }
	has "$f" 'file://xkmsd-build.sh' || { echo "the build script is not in SRC_URI"; return 1; }
	has "$f" 'sh "${UNPACKDIR}/xkmsd-build.sh" "${S}" "${B}/xkmsd" "${PV}" "${SRCREV}"' ||
		{ echo "do_compile does not run the build script (the go build command is gone)"; return 1; }
	[ "$(val "$f" COMPATIBLE_HOST)" = 'aarch64.*-linux' ] || { echo "COMPATIBLE_HOST is not aarch64 Linux"; return 1; }
	[ "$(val "$f" 'FILES:${PN}')" = '${bindir}/xkmsd ${systemd_system_unitdir}/xkmsd.service ${systemd_system_unitdir}/var-lib-xkms.mount ${localstatedir}/lib/xkms ${sysconfdir}/xkms' ] ||
		{ echo "the package does not hold the binary, the units, /var/lib/xkms and /etc/xkms"; return 1; }
	return 0
}

# build_ok FILE: the build script the recipe and the smoke test share keeps the
# local toolchain only, verifies modules, never rewrites go.mod, and runs
# go build with go-xkms's server tags for ./cmd/xkmsd.
build_ok() {
	local f=$1
	has "$f" 'export GOTOOLCHAIN=local' || { echo "go may fetch another toolchain"; return 1; }
	has "$f" 'go mod verify' || { echo "modules are not verified"; return 1; }
	has "$f" '-mod=readonly' || { echo "go.mod may be rewritten"; return 1; }
	has "$f" '-buildvcs=false -buildmode=pie"' || { echo "the binary is not built as PIE (package QA fails it: textrel)"; return 1; }
	has "$f" 'go mod download' || { echo "modules are not downloaded"; return 1; }
	has "$f" 'go build -tags "$XKMS_TAGS"' || { echo "there is no go build command"; return 1; }
	has "$f" '-o "$out" ./cmd/xkmsd' || { echo "go build does not build ./cmd/xkmsd"; return 1; }
	has "$f" 'XKMS_TAGS="pkcs8,tpm2,awskms,gcpkms,azurekv,vault,pkcs11,noui"' || { echo "the build tags are not go-xkms's server tags plus noui (the web console stays out of the image)"; return 1; }
	return 0
}

# state_ok UNIT MOUNT WKS RECIPE IMAGE: xkmsd's state is on the persistent
# partition: the unit needs the mount and fails closed without it, the mount
# unit mounts the layout's xkms-state partition, the recipe ships the mount
# unit, and the image builds that layout.
state_ok() {
	local unit=$1 mnt=$2 wks=$3 rec=$4 img=$5 want
	for want in 'RequiresMountsFor=/var/lib/xkms' 'After=var-lib-xkms.mount' \
		'AssertPathIsMountPoint=/var/lib/xkms' 'AssertPathIsReadWrite=/var/lib/xkms'; do
		grep_line "$unit" "$want" || { echo "the unit lacks '$want'"; return 1; }
	done
	for want in 'What=/dev/disk/by-label/xkms-state' 'Where=/var/lib/xkms' 'Type=ext4'; do
		grep_line "$mnt" "$want" || { echo "the mount unit lacks '$want'"; return 1; }
	done
	has "$mnt" 'Options=rw,' || { echo "the state mount is not read-write"; return 1; }
	has "$wks" '--label xkms-state' || { echo "the layout has no xkms-state partition"; return 1; }
	has "$wks" 'part /var/lib/xkms ' || { echo "the xkms-state partition is not for /var/lib/xkms"; return 1; }
	has "$wks" 'part /boot ' || { echo "the layout has no /boot partition"; return 1; }
	has "$wks" 'part / ' || { echo "the layout has no root partition"; return 1; }
	local pl
	while IFS= read -r pl; do
		case $pl in
		'part /'*)
			case $pl in
			*'--label xkms-state'*) ;;
			# the fTPM NV partition: tee-data-mount mounts it by GPT name (#140)
			*'--label tee-data --part-name tee-data '*'--no-fstab-update'*) ;;
			*'--use-uuid'* | *'--use-label'*) ;;
			*) echo "the mounted partition '$pl' is not mounted by uuid or label"; return 1 ;;
			esac
			;;
		esac
	done <"$wks"
	has "$rec" 'file://var-lib-xkms.mount' || { echo "the mount unit is not in SRC_URI"; return 1; }
	has "$rec" '${UNPACKDIR}/var-lib-xkms.mount ${D}${systemd_system_unitdir}/var-lib-xkms.mount' || { echo "the mount unit is not installed"; return 1; }
	has "$rec" 'install -d -m 0750 ${D}${localstatedir}/lib/xkms' || { echo "the mount point is not created"; return 1; }
	has "$img" 'WKS_FILE = "trusted-imx95.wks.in"' || { echo "the image does not use the layout"; return 1; }
	has "$img" 'IMAGE_FSTYPES += "wic"' || { echo "the image does not build the layout"; return 1; }
	return 0
}

# user_ok FILE: the recipe adds the xkmsd system user and group, no login shell.
user_ok() {
	local f=$1 u
	has "$f" 'inherit pkgconfig useradd systemd' || { echo "no inherit useradd"; return 1; }
	[ "$(val "$f" USERADD_PACKAGES)" = '${PN}' ] || { echo "USERADD_PACKAGES is not \${PN}"; return 1; }
	[ "$(val "$f" 'GROUPADD_PARAM:${PN}')" = '--system xkmsd' ] || { echo "group xkmsd is not added"; return 1; }
	u=$(val "$f" 'USERADD_PARAM:${PN}') || { echo "no USERADD_PARAM"; return 1; }
	case " $u " in *' --system '*) ;; *) echo "user is not a system user"; return 1 ;; esac
	case " $u " in *' --shell /sbin/nologin '*) ;; *) echo "user has a login shell"; return 1 ;; esac
	case " $u " in *' --gid xkmsd '*) ;; *) echo "user is not in group xkmsd"; return 1 ;; esac
	case $u in *' xkmsd') ;; *) echo "the user is not named xkmsd"; return 1 ;; esac
	return 0
}

# cleanbroken_ok FILE: go-xkms's Makefile clean target calls go, which is not
# on the PATH at do_configure; base_do_configure runs `make clean` unless the
# recipe sets CLEANBROKEN = "1" (a rebuild failed there with Error 127).
cleanbroken_ok() {
	[ "$(val "$1" CLEANBROKEN)" = 1 ] || { echo "no CLEANBROKEN = \"1\": do_configure runs the Makefile's clean, which needs go"; return 1; }
}

# install_ok FILE: the recipe installs the unit and the config, and ships the
# unit DISABLED (fail-safe): SYSTEMD_AUTO_ENABLE must say
# "disable" (the systemd class enables a unit when it is unset), and the recipe
# makes no wants link and writes no preset that would enable it another way.
install_ok() {
	local f=$1
	[ "$(val "$f" 'SYSTEMD_SERVICE:${PN}')" = xkmsd.service ] || { echo "no SYSTEMD_SERVICE xkmsd.service"; return 1; }
	[ "$(val "$f" 'SYSTEMD_AUTO_ENABLE:${PN}')" = disable ] || { echo "the unit is not shipped disabled"; return 1; }
	! has "$f" '.wants' || { echo "the recipe makes a wants link"; return 1; }
	! has "$f" 'preset' || { echo "the recipe writes a systemd preset"; return 1; }
	! has "$f" 'systemctl' || { echo "the recipe runs systemctl"; return 1; }
	has "$f" 'file://xkmsd.service' || { echo "the unit is not in SRC_URI"; return 1; }
	has "$f" 'file://xkmsd.yaml' || { echo "the config is not in SRC_URI"; return 1; }
	has "$f" '${UNPACKDIR}/xkmsd.service ${D}${systemd_system_unitdir}/xkmsd.service' || { echo "the unit is not installed"; return 1; }
	has "$f" 'install -m 0640 -g xkmsd ${UNPACKDIR}/xkmsd.yaml ${D}${sysconfdir}/xkms/xkmsd.yaml' ||
		{ echo "the config is not installed 0640 root:xkmsd"; return 1; }
	[ "$(val "$f" 'CONFFILES:${PN}')" = '${sysconfdir}/xkms/xkmsd.yaml' ] || { echo "the config is not a conffile"; return 1; }
	# The development config (software key custody) is never packaged.
	if has "$f" 'xkmsd-dev'; then echo "the recipe names the development config: it must not be packaged"; return 1; fi
	return 0
}

# unit_ok FILE: the unit runs xkmsd as xkmsd with the shipped config, starts at
# boot, restarts on failure and carries the sandbox lines.
unit_ok() {
	local f=$1 want
	for want in 'User=xkmsd' 'Group=xkmsd' 'ExecStart=/usr/bin/xkmsd --config /etc/xkms/xkmsd.yaml' \
		'Restart=on-failure' 'StateDirectory=xkms' 'NoNewPrivileges=yes' 'PrivateTmp=yes' \
		'ProtectSystem=strict' 'ProtectHome=yes' 'CapabilityBoundingSet=' 'SystemCallFilter=@system-service' \
		'UMask=0077' 'WantedBy=multi-user.target'; do
		grep_line "$f" "$want" || { echo "the unit lacks '$want'"; return 1; }
	done
	unit_limits_ok "$f" || return 1
	return 0
}

# grep_line FILE LINE: FILE holds LINE exactly.
grep_line() {
	local l
	while IFS= read -r l; do [ "$l" != "$2" ] || return 0; done <"$1"
	return 1
}

# unit_limits_ok FILE: the [Unit] section bounds the restarts: both
# StartLimitIntervalSec and StartLimitBurst are plain positive integers (0
# would switch the limit off, so the unit would restart for ever).
unit_limits_ok() {
	local l sec='' iv='' burst=''
	while IFS= read -r l; do
		case $l in
		'['*) sec=$l ;;
		StartLimitIntervalSec=*) [ "$sec" = '[Unit]' ] && iv=${l#*=} ;;
		StartLimitBurst=*) [ "$sec" = '[Unit]' ] && burst=${l#*=} ;;
		esac
	done <"$1"
	[ -n "$iv" ] || { echo "the unit has no StartLimitIntervalSec in [Unit]"; return 1; }
	[ -n "$burst" ] || { echo "the unit has no StartLimitBurst in [Unit]"; return 1; }
	[[ $iv =~ ^[1-9][0-9]*$ ]] || { echo "StartLimitIntervalSec '$iv' is not a positive number of seconds"; return 1; }
	[[ $burst =~ ^[1-9][0-9]*$ ]] || { echo "StartLimitBurst '$burst' is not a finite positive count"; return 1; }
	return 0
}

# config_ok FILE: every top-level key is one of the sections of go-xkms's own
# minimal configuration at the pinned tag (a key the daemon does not know is
# not set: the old `storage:` section was one, and the daemon refused the file
# for lack of datastore.path), the state and socket paths are the unit's, and
# no secret-looking key is set. The smoke test starts the real daemon on it.
config_ok() {
	local f=$1 l k
	while IFS= read -r l; do
		case $l in '#'* | ' '* | '') continue ;; esac
		k=${l%%:*}
		case $k in
		server | protocols | unix | logging | tls | auth | barrier | ratelimit | metrics | health | datastore | rng | default_backend | backends | ca) ;;
		*) echo "the config sets '$k', which go-xkms's configuration does not take"; return 1 ;;
		esac
	done <"$f"
	grep_line "$f" 'datastore:' || { echo "no datastore section"; return 1; }
	grep_line "$f" '  path: "/var/lib/xkms/storage"' || { echo "datastore.path is not under the state mount"; return 1; }
	grep_line "$f" '  socket_path: "/run/xkms/xkms.sock"' || { echo "unix.socket_path is not in the unit's RuntimeDirectory"; return 1; }
	while IFS= read -r l; do
		case $l in '#'*) continue ;; esac
		case $l in *password* | *secret* | *token* | *private_key* | *PRIVATE*) echo "the config holds '$l'"; return 1 ;; esac
		case $l in *'path: '*) case $l in *'"/var/lib/xkms/'* | *'"/run/xkms/'* | *'"/health"'*) ;; *) echo "'$l' is a path outside the state mount and the run directory"; return 1 ;; esac ;; esac
	done <"$f"
	return 0
}

# custody_ok FILE: the production config configures no software key custody. An
# active line outside the rng section that names `software` or `pkcs8` (the file
# backends of go-xkms, whatever the key: default_backend, a backends entry, a
# keystore-type) fails. The rng section is the entropy source, not custody. With
# no enclave backend at the pinned tag, production configures no backend at all
# and the daemon refuses it (the smoke test runs that).
custody_ok() {
	local l s sect=
	while IFS= read -r l; do
		s=${l#"${l%%[![:space:]]*}"}
		case $s in '#'* | '') continue ;; esac
		case $l in [!\ ]*) sect=${l%%:*} ;; esac
		[ "$sect" != rng ] || continue
		case ${l,,} in *software* | *pkcs8*) echo "the config sets software key custody: '$l'"; return 1 ;; esac
	done <"$1"
	return 0
}

# yval FILE SECTION KEY: the value of `  KEY:` in top-level SECTION (quotes,
# blanks and a trailing comment dropped); fails if the key is not there.
yval() {
	local f=$1 s=$2 k=$3 l sect='' v
	while IFS= read -r l; do
		case $l in '#'* | '') continue ;; [!\ ]*)
			sect=${l%%:*}
			continue
			;;
		esac
		[ "$sect" = "$s" ] || continue
		case $l in "  $k:"*)
			v=${l#*:}
			v=${v%%#*}
			v=${v//[\" ]/}
			printf '%s\n' "$v"
			return 0
			;;
		esac
	done <"$f"
	return 1
}

# net_on FILE: the network protocols (rest, grpc, quic, mcp) FILE turns on.
net_on() {
	local p
	for p in rest grpc quic mcp; do
		[ "$(yval "$1" protocols "$p")" != true ] || printf '%s ' "$p"
	done
}

# protocols_ok CONF SCRIPT: the network protocols CONF turns on are exactly
# MEASURED_PROTOCOLS of SCRIPT, the set the listener measurement turns on
# (scripts/platform-image-xkmsd-netface.sh, docs/plans/24.md S4 and S6).
protocols_ok() {
	local l want='' on p
	while IFS= read -r l; do
		case $l in MEASURED_PROTOCOLS=*) want=${l#MEASURED_PROTOCOLS=} ;; esac
	done <"$2"
	want=${want//\"/}
	[ -n "$want" ] || {
		echo "$2 sets no MEASURED_PROTOCOLS"
		return 1
	}
	on=$(net_on "$1")
	for p in $want; do
		case " $on" in *" $p "*) ;; *)
			echo "measured protocol $p is not on in the config (on: ${on:-none})"
			return 1
			;;
		esac
	done
	for p in $on; do
		case " $want " in *" $p "*) ;; *)
			echo "the config turns on $p, which the measurement does not (measured: $want)"
			return 1
			;;
		esac
	done
	return 0
}

# secure_ok CONF: whenever a network protocol is on, tls.enabled and
# auth.enabled are true.
secure_ok() {
	[ -n "$(net_on "$1")" ] || return 0
	[ "$(yval "$1" tls enabled)" = true ] || {
		echo "a network protocol is on with tls.enabled not true"
		return 1
	}
	[ "$(yval "$1" auth enabled)" = true ] || {
		echo "a network protocol is on with auth.enabled not true"
		return 1
	}
	return 0
}

# clientcert_ok CONF: TLS requires and verifies a client certificate (mutual
# TLS; go-xkms's tls.client_auth require_and_verify).
clientcert_ok() {
	local v
	v=$(yval "$1" tls client_auth) || {
		echo "tls.client_auth is not set"
		return 1
	}
	[ "$v" = require_and_verify ] || {
		echo "tls.client_auth is '$v', not require_and_verify"
		return 1
	}
	return 0
}

# The board's client-CA root on the device: <datastore.path>/ca-bundle.pem,
# which `xkmsd init` writes at the pinned tag (cmd/xkmsd persistCABundle) and
# which issues the admin client certificate (docs/xkms-board/README.md). Not
# unified-tls/ca-bundle.pem: that root verifies the server, not clients.
board_ca=/var/lib/xkms/storage/ca-bundle.pem

# clientca_ok CONF: when tls.client_auth asks for client certificates, they
# verify against the board CA, not the system roots: tls.ca_file (the key
# go-xkms reads at the pinned tag, pkg/config TLSConfig.CAFile, into the
# server's client-CA pool) names $board_ca, and no tls.client_cas list widens
# the pool. With neither key go-xkms leaves the pool empty and Go verifies
# client certificates against the system roots.
clientca_ok() {
	local v
	v=$(yval "$1" tls client_auth) || v=''
	case $v in '' | none) return 0 ;; esac
	v=$(yval "$1" tls ca_file) || {
		echo "tls.client_auth is '$(yval "$1" tls client_auth)' with no tls.ca_file: client certificates verify against the system roots"
		return 1
	}
	[ "$v" = "$board_ca" ] || {
		echo "tls.ca_file is '$v', not the board CA $board_ca"
		return 1
	}
	if yval "$1" tls client_cas >/dev/null; then
		echo "tls.client_cas adds client CAs beyond the board CA"
		return 1
	fi
	return 0
}

# ratelimit_ok CONF: the rate limit is on, with a positive sustained rate and
# burst (a zero rate refuses every client).
ratelimit_ok() {
	local k v
	[ "$(yval "$1" ratelimit enabled)" = true ] || {
		echo "ratelimit.enabled is not true"
		return 1
	}
	for k in requests_per_min burst; do
		v=$(yval "$1" ratelimit "$k") || v=''
		[[ $v =~ ^[1-9][0-9]*$ ]] || {
			echo "ratelimit.$k is '$v', not a positive number"
			return 1
		}
	done
	return 0
}

# image_ok FILE [PACKAGE]: an active IMAGE_INSTALL line installs PACKAGE
# (default xkmsd; a word, not a substring of another package name).
image_ok() {
	local l v w pkg=${2:-xkmsd}
	while IFS= read -r l; do
		case $l in '#'*) continue ;; esac
		[[ $l =~ ^IMAGE_INSTALL(:append)?\ *[+]?=\ *\"([^\"]*)\" ]] || continue
		v=${BASH_REMATCH[2]}
		for w in $v; do [ "$w" != "$pkg" ] || return 0; done
	done <"$1"
	echo "$1 does not install $pkg"
	return 1
}

# dev_recipe_ok FILE: the development profile recipe fetches only its local
# files and builds nothing. Its name keeps it out of the xkmsd and go-xkms
# recipes whose go-xkms release pin hdp-boundary-check B5 reads, so this is
# what holds it to that: every URL on an active line is file://, it names no
# go-xkms, SRCREV, build script, compile or configure step or binary, inherits
# useradd only, and depends on the xkmsd package for the daemon.
dev_recipe_ok() {
	local f=$1 l s w ws
	while IFS= read -r l; do
		s=${l#"${l%%[![:space:]]*}"}
		case $s in '#'* | '') continue ;; esac
		read -ra ws <<<"$s"
		for w in "${ws[@]}"; do
			w=${w#\"}
			w=${w%\"}
			case $w in *://*) case $w in file://*) ;; *) echo "the recipe fetches '$w': only file:// entries"; return 1 ;; esac ;; esac
		done
		case $s in inherit\ * | inherit) [ "$s" = 'inherit useradd' ] || { echo "the recipe has '$s': it inherits useradd only"; return 1; } ;; esac
	done <"$f"
	for w in go-xkms SRCREV xkmsd-build.sh do_compile do_configure '${bindir}'; do
		! has "$f" "$w" || { echo "the recipe names '$w': it fetches and builds nothing"; return 1; }
	done
	has "$f" 'file://xkmsd-dev.yaml' || { echo "the development config is not in SRC_URI"; return 1; }
	has "$f" 'file://50-xkmsd-dev.conf' || { echo "the drop-in is not in SRC_URI"; return 1; }
	[ "$(val "$f" 'RDEPENDS:${PN}')" = xkmsd ] || { echo "RDEPENDS is not the xkmsd package"; return 1; }
	return 0
}

# nodev_ok FILE...: no active line of any FILE names the development package.
nodev_ok() {
	local f
	for f in "$@"; do
		! has "$f" "$devpkg" || { echo "$f names $devpkg: only the debug image installs it"; return 1; }
	done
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

t "the xkmsd recipe" recipe_ok "$ROOT/$recipe_rel"
t "the production image installs xkmsd" image_ok "$ROOT/$image_rel"
t "the xkmsd recipe adds the xkmsd system user" user_ok "$ROOT/$recipe_rel"
t "the xkmsd recipe installs and enables the unit and the config" install_ok "$ROOT/$recipe_rel"
t "do_configure does not run go-xkms's make clean" cleanbroken_ok "$ROOT/$recipe_rel"
t "the xkmsd unit" unit_ok "$ROOT/$unit_rel"
t "the xkmsd production config" config_ok "$ROOT/$conf_rel"
t "the xkmsd production config holds no software key custody" custody_ok "$ROOT/$conf_rel"
t "the production config's network protocols are the measured ones" protocols_ok "$ROOT/$conf_rel" "$ROOT/$netface_rel"
t "the production config's network listeners have TLS and auth on" secure_ok "$ROOT/$conf_rel"
t "the production config requires client certificates" clientcert_ok "$ROOT/$conf_rel"
t "the production config verifies client certificates against the board CA" clientca_ok "$ROOT/$conf_rel"
t "the production config's rate limit is on" ratelimit_ok "$ROOT/$conf_rel"
t "the xkmsd development config" config_ok "$ROOT/$dev_rel"
neg "negative: the development config is software custody (the check is not vacuous)" custody_ok "$ROOT/$dev_rel"
t "the xkmsd build script" build_ok "$ROOT/$build_rel"
# smoke_ok SCRIPT MAKEFILE: the smoke test reads the pin from the recipe, builds
# with the recipe's script, starts the packaged config, checks the read-only
# state dir, and the integration target runs it.
smoke_ok() {
	local s=$1 mk=$2 want
	for want in 'rev=$(val SRCREV)' 'build=$root/platform-image/recipes-security/xkmsd/files/xkmsd-build.sh' \
		'sh "$build" "$src" "$bin" "$pv" "$rev"' 'conf=$root/platform-image/recipes-security/xkmsd/files/xkmsd.yaml' \
		'devconf=$root/platform-image/recipes-security/xkmsd/dev/xkmsd-dev.yaml' \
		'"$bin" --config "$work/xkmsd.yaml"' '"$bin" --config "$work/prod/xkmsd.yaml"' 'refuses the production config' 'Server shutdown complete' \
		'chmod 0555 "$work/ro/state"' "refuses to start on a read-only state directory" \
		'status --porcelain --ignored' "stat -c '%u %a'" 'systemd-analyze verify' 'systemd-analyze condition'; do
		has "$s" "$want" || { echo "the smoke test lacks '$want'"; return 1; }
	done
	has "$mk" '$(MAKE) --no-print-directory platform-image-xkmsd-smoke' || { echo "integration-test-platform-image does not run the smoke test"; return 1; }
	has "$mk" '@scripts/platform-image-xkmsd-smoke.sh' || { echo "no platform-image-xkmsd-smoke target"; return 1; }
	return 0
}
t "the xkmsd smoke test is wired into the integration target" smoke_ok "$ROOT/scripts/platform-image-xkmsd-smoke.sh" "$ROOT/Makefile"
neg "negative: the smoke test with a pin of its own" smoke_ok "$(printf '%s\n' 'rev=abc' >"$scratch/s1.sh"; printf '%s' "$scratch/s1.sh")" "$ROOT/Makefile"
printf '%s\n' 'x:' '	@scripts/platform-image-xkmsd-smoke.sh' >"$scratch/mk"
neg "negative: the integration target does not run the smoke test" smoke_ok "$ROOT/scripts/platform-image-xkmsd-smoke.sh" "$scratch/mk"

t "the xkmsd state is on the persistent partition and the unit fails closed without it" \
	state_ok "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"

r0=$(<"$ROOT/$recipe_rel")
rcopy() { # FROM TO NAME: a copy of the recipe with FROM replaced by TO
	printf '%s\n' "${r0//"$1"/"$2"}" >"$scratch/$3.bb"
	printf '%s' "$scratch/$3.bb"
}
neg "negative: PV is not the tag" recipe_ok "$(rcopy 'PV = "0.67.0-alpha"' 'PV = "0.64.1"' pv)"
neg "negative: short SRCREV" recipe_ok "$(rcopy 'SRCREV = "4a5fda982150c44a082cc7a88427efd3935f72cf"' 'SRCREV = "4a5fda98"' rev)"
neg "negative: branch tag" recipe_ok "$(rcopy 'XKMS_TAG = "v0.67.0-alpha"' 'XKMS_TAG = "main"' tag)"
neg "negative: other license" recipe_ok "$(rcopy 'LICENSE = "AGPL-3.0-only"' 'LICENSE = "MIT"' lic)"
neg "negative: no tag in SRC_URI" recipe_ok "$(rcopy 'nobranch=1;tag=v0.67.0-alpha' 'branch=main' src)"
neg "negative: SRC_URI tag is not XKMS_TAG" recipe_ok "$(rcopy 'nobranch=1;tag=v0.67.0-alpha' 'nobranch=1;tag=v0.64.1' srctag)"
neg "negative: malformed Go sha256" recipe_ok "$(rcopy '7226736c' 'zz' sha)"
neg "negative: any host" recipe_ok "$(rcopy 'COMPATIBLE_HOST = "aarch64.*-linux"' 'COMPATIBLE_HOST = ".*-linux"' host)"
neg "negative: the recipe's go build command removed" recipe_ok "$(rcopy '    sh "${UNPACKDIR}/xkmsd-build.sh" "${S}" "${B}/xkmsd" "${PV}" "${SRCREV}"' '    true' nobuild)"
neg "negative: the build call only in a comment" recipe_ok "$(rcopy '    sh "${UNPACKDIR}/xkmsd-build.sh"' '    # sh "${UNPACKDIR}/xkmsd-build.sh"' cbuild)"
neg "negative: the build script not in SRC_URI" recipe_ok "$(rcopy 'file://xkmsd-build.sh' 'file://other.sh' nobsrc)"

b0=$(<"$ROOT/$build_rel")
bcopy() { # FROM TO NAME: a copy of the build script with FROM replaced by TO
	printf '%s\n' "${b0//"$1"/"$2"}" >"$scratch/$3.sh"
	printf '%s' "$scratch/$3.sh"
}
neg "negative: GOTOOLCHAIN not local" build_ok "$(bcopy 'export GOTOOLCHAIN=local' 'export GOTOOLCHAIN=auto' tc)"
neg "negative: not built as PIE (textrel in the CGO-linked binary)" build_ok "$(bcopy ' -buildmode=pie"' '"' nopie)"
neg "negative: no go mod verify" build_ok "$(bcopy 'go mod verify' 'true' verify)"
neg "negative: verify only in a comment" build_ok "$(bcopy 'go mod verify' '# go mod verify' cverify)"
neg "negative: the script's go build command removed" build_ok "$(bcopy 'go build -tags' 'true -tags' nogobuild)"
neg "negative: go build of another package" build_ok "$(bcopy './cmd/xkmsd' './cmd/xkms' otherpkg)"
neg "negative: other build tags" build_ok "$(bcopy 'XKMS_TAGS="pkcs8,tpm2,' 'XKMS_TAGS="' tags)"
neg "negative: no noui tag (the web console is embedded)" build_ok "$(bcopy ',pkcs11,noui"' ',pkcs11"' noui)"

neg "negative: no USERADD_PARAM" user_ok "$(rcopy 'USERADD_PARAM:${PN}' 'X_PARAM:${PN}' nouser)"
neg "negative: user with a login shell" user_ok "$(rcopy '/sbin/nologin' '/bin/sh' shell)"
neg "negative: no useradd class" user_ok "$(rcopy 'inherit pkgconfig useradd systemd' 'inherit pkgconfig systemd' noua)"
neg "negative: unit enabled" install_ok "$(rcopy 'SYSTEMD_AUTO_ENABLE:${PN} = "disable"' 'SYSTEMD_AUTO_ENABLE:${PN} = "enable"' enabled)"
neg "negative: no SYSTEMD_AUTO_ENABLE (the class default enables)" install_ok "$(rcopy 'SYSTEMD_AUTO_ENABLE:${PN} = "disable"' '' noautoen)"
neg "negative: wants link in do_install" install_ok "$(rcopy 'install -d ${D}${systemd_system_unitdir}' 'install -d ${D}${systemd_system_unitdir}/multi-user.target.wants' wants)"
neg "negative: systemd preset enables the unit" install_ok "$(rcopy 'CONFFILES:${PN}' 'FILES:${PN} += "${systemd_unitdir}/system-preset/90-xkmsd.preset"
CONFFILES:${PN}' preset)"
neg "negative: no SYSTEMD_SERVICE" install_ok "$(rcopy 'SYSTEMD_SERVICE:${PN}' 'X_SERVICE:${PN}' nosvc)"
neg "negative: config world-readable" install_ok "$(rcopy 'install -m 0640 -g xkmsd' 'install -m 0644' confmode)"
neg "negative: config not in SRC_URI" install_ok "$(rcopy 'file://xkmsd.yaml' 'file://other.yaml' confsrc)"
neg "negative: no CLEANBROKEN (do_configure runs make clean)" cleanbroken_ok "$(rcopy 'CLEANBROKEN = "1"' '' nocleanbroken)"

u0=$(<"$ROOT/$unit_rel")
ucopy() { # FROM TO NAME: a copy of the unit with FROM replaced by TO
	printf '%s\n' "${u0//"$1"/"$2"}" >"$scratch/$3.service"
	printf '%s' "$scratch/$3.service"
}
neg "negative: unit runs as root" unit_ok "$(ucopy 'User=xkmsd' 'User=root' root)"
neg "negative: unit allows new privileges" unit_ok "$(ucopy 'NoNewPrivileges=yes' 'NoNewPrivileges=no' nnp)"
neg "negative: unit without a private /tmp" unit_ok "$(ucopy 'PrivateTmp=yes' '#PrivateTmp=yes' tmp)"
neg "negative: unit without a state directory" unit_ok "$(ucopy 'StateDirectory=xkms' '' state)"
neg "negative: unit restarts always" unit_ok "$(ucopy 'Restart=on-failure' 'Restart=no' restart)"
neg "negative: unit without a start limit interval" unit_ok "$(ucopy 'StartLimitIntervalSec=300' '' sli)"
neg "negative: unit without a start limit burst" unit_ok "$(ucopy 'StartLimitBurst=5' '' slb)"
neg "negative: unit with the start limit switched off" unit_ok "$(ucopy 'StartLimitIntervalSec=300' 'StartLimitIntervalSec=0' sl0)"
neg "negative: unit with an infinite start burst" unit_ok "$(ucopy 'StartLimitBurst=5' 'StartLimitBurst=infinity' slinf)"
neg "negative: unit with a zero start burst" unit_ok "$(ucopy 'StartLimitBurst=5' 'StartLimitBurst=0' slz)"
neg "negative: unit with another config" unit_ok "$(ucopy '--config /etc/xkms/xkmsd.yaml' '--config /tmp/x.yaml' exec)"
neg "negative: unit not wanted at boot" unit_ok "$(ucopy 'WantedBy=multi-user.target' '' install)"

neg "negative: unit without RequiresMountsFor" state_ok "$(ucopy 'RequiresMountsFor=/var/lib/xkms' '' norm)" \
	"$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
neg "negative: unit without the mount-point check" state_ok "$(ucopy 'AssertPathIsMountPoint=/var/lib/xkms' '' nomp)" \
	"$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
neg "negative: unit without the read-write check" state_ok "$(ucopy 'AssertPathIsReadWrite=/var/lib/xkms' '' norw)" \
	"$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
neg "negative: the mount-point check only in a comment" state_ok "$(ucopy 'AssertPathIsMountPoint=/var/lib/xkms' '#AssertPathIsMountPoint=/var/lib/xkms' cmp)" \
	"$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
neg "negative: unit not ordered after the mount" state_ok "$(ucopy 'After=var-lib-xkms.mount' '' noafter)" \
	"$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
m0=$(<"$ROOT/$mount_rel")
printf '%s\n' "${m0//Options=rw,/Options=ro,}" >"$scratch/ro.mount"
neg "negative: state mounted read-only" state_ok "$ROOT/$unit_rel" "$scratch/ro.mount" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
printf '%s\n' "${m0//xkms-state/other}" >"$scratch/label.mount"
neg "negative: state mount of another label" state_ok "$ROOT/$unit_rel" "$scratch/label.mount" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
w0=$(<"$ROOT/$wks_rel")
printf '%s\n' "${w0//--label xkms-state/--label data}" >"$scratch/nolabel.wks"
neg "negative: layout without the xkms-state partition" state_ok "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$scratch/nolabel.wks" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
printf '%s\n' "${w0//--label boot --use-uuid/--label boot}" >"$scratch/noboot-uuid.wks"
neg "negative: a mounted /boot partition without a uuid or label mount" state_ok "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$scratch/noboot-uuid.wks" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
printf '%s\n' "${w0//--label root --use-uuid/--label root}" >"$scratch/noroot-uuid.wks"
neg "negative: a mounted / partition without a uuid or label mount" state_ok "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$scratch/noroot-uuid.wks" "$ROOT/$recipe_rel" "$ROOT/$image_rel"
neg "negative: recipe without the mount unit" state_ok "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$ROOT/$wks_rel" "$(rcopy 'file://var-lib-xkms.mount' 'file://x.mount' nomount)" "$ROOT/$image_rel"
i0=$(<"$ROOT/$image_rel")
printf '%s\n' "${i0//WKS_FILE = /X_FILE = }" >"$scratch/nowks.bb"
neg "negative: image without the layout" state_ok "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$ROOT/$wks_rel" "$ROOT/$recipe_rel" "$scratch/nowks.bb"

c0=$(<"$ROOT/$conf_rel")
printf '%s\n' "${c0//\/var\/lib\/xkms/\/tmp\/xkms}" >"$scratch/path.yaml"
neg "negative: config state path elsewhere" config_ok "$scratch/path.yaml"
printf '%s\n' "$c0" 'storage:' '  path: /var/lib/xkms' >"$scratch/unsupported.yaml"
neg "negative: config names a key go-xkms does not take (storage:)" config_ok "$scratch/unsupported.yaml"
printf '%s\n' "${c0//datastore:/datastor:}" >"$scratch/nods.yaml"
neg "negative: config without its datastore section" config_ok "$scratch/nods.yaml"
printf '%s\n' "${c0//\"\/run\/xkms\/xkms.sock\"/\"\/tmp\/xkms.sock\"}" >"$scratch/sock.yaml"
neg "negative: config socket outside /run/xkms" config_ok "$scratch/sock.yaml"
d0=$(<"$ROOT/$dev_rel")
printf '%s\n' "${d0//\"\/var\/lib\/xkms\/keys\/pkcs8\"/\"\/etc\/keys\"}" >"$scratch/keys.yaml"
neg "negative: config key path off the state mount" config_ok "$scratch/keys.yaml"
# Software key custody in the production file: each form fails custody_ok.
printf '%s\n' "$c0" 'default_backend: "software"' >"$scratch/cust-default.yaml"
neg "negative: production config selects the software backend" custody_ok "$scratch/cust-default.yaml"
printf '%s\n' "$c0" 'backends:' '  software:' '    enabled: true' >"$scratch/cust-backends.yaml"
neg "negative: production config enables the software backend" custody_ok "$scratch/cust-backends.yaml"
printf '%s\n' "$c0" 'backends:' '  pkcs8:' '    enabled: true' >"$scratch/cust-pkcs8.yaml"
neg "negative: production config enables the pkcs8 backend" custody_ok "$scratch/cust-pkcs8.yaml"
printf '%s\n' "$c0" 'ca:' '  identity:' '    - keystore-type: "Software"' >"$scratch/cust-ca.yaml"
neg "negative: production config has a software CA keystore" custody_ok "$scratch/cust-ca.yaml"
neg "negative: the pre-split config (software custody in the production file)" custody_ok "$ROOT/$dev_rel"
printf '%s\n' "$c0" '# software custody is not configured here' >"$scratch/cust-comment.yaml"
t "a comment that names software custody is not a setting" custody_ok "$scratch/cust-comment.yaml"
# The listener posture (docs/plans/24.md S6): one negative per assertion.
printf '%s\n' "${c0/  grpc: true/  grpc: false}" >"$scratch/nogrpc.yaml"
neg "negative: a measured protocol (grpc) is off" protocols_ok "$scratch/nogrpc.yaml" "$ROOT/$netface_rel"
printf '%s\n' "${c0/  quic: false/  quic: true}" >"$scratch/quic.yaml"
neg "negative: an unmeasured protocol (quic) is on" protocols_ok "$scratch/quic.yaml" "$ROOT/$netface_rel"
printf '%s\n' 'MEASURED_PROTOCOLS="rest"' >"$scratch/netface-rest.sh"
neg "negative: the measurement covers fewer protocols than the config opens" protocols_ok "$ROOT/$conf_rel" "$scratch/netface-rest.sh"
printf '%s\n' "${c0/$'tls:\n  enabled: true'/$'tls:\n  enabled: false'}" >"$scratch/notls.yaml"
neg "negative: network listeners with tls off" secure_ok "$scratch/notls.yaml"
printf '%s\n' "${c0/$'auth:\n  enabled: true'/$'auth:\n  enabled: false'}" >"$scratch/noauth.yaml"
neg "negative: network listeners with auth off" secure_ok "$scratch/noauth.yaml"
nl=$(<"$scratch/notls.yaml")
nl=${nl/  rest: true/  rest: false}
printf '%s\n' "${nl/  grpc: true/  grpc: false}" >"$scratch/local-notls.yaml"
t "tls off with no network protocol on is not a network posture" secure_ok "$scratch/local-notls.yaml"
printf '%s\n' "${c0/require_and_verify/none}" >"$scratch/noclient.yaml"
neg "negative: client certificates not required" clientcert_ok "$scratch/noclient.yaml"
printf '%s\n' "${c0/  client_auth: \"require_and_verify\"/}" >"$scratch/noclientkey.yaml"
neg "negative: tls.client_auth left to go-xkms's default" clientcert_ok "$scratch/noclientkey.yaml"
# The client CA, from a copy with any tls.ca_file line taken out and the line
# under test put back after client_auth, so each case holds whatever the
# production file says.
ca0=${c0/$'\n  ca_file: "'"$board_ca"'"'/}
ca_at='  client_auth: "require_and_verify"'
printf '%s\n' "${ca0/"$ca_at"/"$ca_at"$'\n  ca_file: "'"$board_ca"'"'}" >"$scratch/boardca.yaml"
t "client certificates verified against the board CA" clientca_ok "$scratch/boardca.yaml"
printf '%s\n' "$ca0" >"$scratch/nocafile.yaml"
neg "negative: client certificates with no tls.ca_file (the system roots)" clientca_ok "$scratch/nocafile.yaml"
printf '%s\n' "${ca0/"$ca_at"/"$ca_at"$'\n  ca_file: "/etc/ssl/certs/ca-certificates.crt"'}" >"$scratch/sysca.yaml"
neg "negative: tls.ca_file is the system bundle" clientca_ok "$scratch/sysca.yaml"
printf '%s\n' "${ca0/"$ca_at"/"$ca_at"$'\n  ca_file: "'"$board_ca"$'"\n  client_cas: "/etc/ssl/certs/ca-certificates.crt"'}" >"$scratch/clientcas.yaml"
neg "negative: tls.client_cas widens the pool beyond the board CA" clientca_ok "$scratch/clientcas.yaml"
printf '%s\n' "${c0/$'ratelimit:\n  enabled: true'/$'ratelimit:\n  enabled: false'}" >"$scratch/norl.yaml"
neg "negative: the rate limit is off" ratelimit_ok "$scratch/norl.yaml"
printf '%s\n' "${c0/  requests_per_min: 60/  requests_per_min: 0}" >"$scratch/rl0.yaml"
neg "negative: the rate limit refuses every client (rate 0)" ratelimit_ok "$scratch/rl0.yaml"
neg "negative: the recipe packages the development config" install_ok "$(rcopy 'file://xkmsd.yaml' 'file://xkmsd.yaml file://xkmsd-dev.yaml' devpkg)"
printf '%s\n' "$c0" 'auth:' '  password: x' >"$scratch/secret.yaml"
neg "negative: config holds a password" config_ok "$scratch/secret.yaml"

printf '%s\n' 'IMAGE_INSTALL = "packagegroup-core-boot ${CORE_IMAGE_EXTRA_INSTALL}"' >"$scratch/noxkmsd.bb"
neg "negative: image without xkmsd" image_ok "$scratch/noxkmsd.bb"
printf '%s\n' '# IMAGE_INSTALL = "packagegroup-core-boot xkmsd"' 'IMAGE_INSTALL = "packagegroup-core-boot"' >"$scratch/comment.bb"
neg "negative: xkmsd only in a comment" image_ok "$scratch/comment.bb"
printf '%s\n' 'IMAGE_INSTALL = "packagegroup-core-boot xkmsd-tools"' >"$scratch/prefix.bb"
neg "negative: another package named xkmsd-*" image_ok "$scratch/prefix.bb"
printf '%s\n' 'IMAGE_INSTALL:append = " xkmsd"' >"$scratch/append.bb"
t "an IMAGE_INSTALL:append installs xkmsd" image_ok "$scratch/append.bb"

# The development profile: a config-only recipe, installed by the debug image
# and named by nothing else under platform-image/.
t "the development profile recipe fetches only local files and builds nothing" dev_recipe_ok "$ROOT/$devrec_rel"
t "the debug image installs the development profile" image_ok "$ROOT/$debug_rel" "$devpkg"
pifiles=()
while IFS= read -r pf; do
	case $pf in "$ROOT/$devrec_rel" | "$ROOT/$debug_rel") ;; *) pifiles+=("$pf") ;; esac
done < <(find "$ROOT/platform-image" -type f \( -name '*.bb' -o -name '*.bbappend' -o -name '*.bbclass' -o -name '*.inc' -o -name '*.conf' \))
t "no production recipe, class or config names the development profile (${#pifiles[@]} files)" nodev_ok "${pifiles[@]}"
printf '%s\n' "$i0" "IMAGE_INSTALL:append = \" $devpkg\"" >"$scratch/proddev.bb"
neg "negative: the production image installs the development profile" nodev_ok "$scratch/proddev.bb"
g0=$(<"$ROOT/$debug_rel")
printf '%s\n' "${g0//\" $devpkg\"/\" xkmsd-dev\"}" >"$scratch/debugold.bb"
neg "negative: the debug image installs another package (the old xkmsd-dev name)" image_ok "$scratch/debugold.bb" "$devpkg"
e0=$(<"$ROOT/$devrec_rel")
dcopy() { # NAME LINE...: a copy of the development recipe with LINEs appended
	local n=$1
	shift
	printf '%s\n' "$e0" "$@" >"$scratch/dev-$n.bb"
	printf '%s' "$scratch/dev-$n.bb"
}
neg "negative: the development recipe fetches go-xkms" dev_recipe_ok "$(dcopy git 'SRC_URI += "git://github.com/jeremyhahn/go-xkms;protocol=https;nobranch=1;tag=v0.67.0-alpha"')"
neg "negative: the development recipe fetches over https" dev_recipe_ok "$(dcopy https 'SRC_URI += "https://example.org/xkmsd.tar.gz"')"
neg "negative: the development recipe compiles" dev_recipe_ok "$(dcopy compile 'do_compile() {' '    go build -o ${B}/xkmsd ./cmd/xkmsd' '}')"
neg "negative: the development recipe inherits go" dev_recipe_ok "$(dcopy go 'inherit go')"
printf '%s\n' "${e0//RDEPENDS:\$\{PN\} = \"xkmsd\"/}" >"$scratch/dev-nordep.bb"
neg "negative: the development recipe without RDEPENDS on xkmsd" dev_recipe_ok "$scratch/dev-nordep.bb"
printf '%s\n' "$e0" '# SRC_URI += "git://github.com/jeremyhahn/go-xkms"' >"$scratch/dev-comment.bb"
t "a go-xkms fetch only in a comment is not a fetch" dev_recipe_ok "$scratch/dev-comment.bb"

# The smoke script itself (scripts/platform-image-xkmsd-smoke.sh), run on a copy
# of its tree with the fetch, the build and the daemon stubbed: git, go, gcc and
# pkg-config are stubs on PATH, the tree's build script copies a stub daemon, and
# the stub daemon serves a socket, stops on SIGTERM and refuses a read-only state
# directory. The real fetch and build are the integration target's job (make
# platform-image-xkmsd-smoke). A stubbed failure must fail the script, never skip.
smk=$scratch/smk
sx=$smk/platform-image/recipes-security/xkmsd
mkdir -p "$smk/scripts" "$smk/bin" "$sx/files" "$sx/dev"
cp "$ROOT/scripts/platform-image-xkmsd-smoke.sh" "$smk/scripts/"
cp "$ROOT/$recipe_rel" "$sx/"
cp "$ROOT/$conf_rel" "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$sx/files/"
cp "$ROOT/$dev_rel" "$sx/dev/"
cat >"$smk/bin/git" <<'EOF'
#!/bin/sh
d=.
if [ "$1" = -C ]; then d=$2; shift 2; fi
case $1 in
init) mkdir -p "$d/.git" ;;
fetch)
	echo fetch >>"${FAKE_GIT_LOG:-/dev/null}"
	if [ "${FAKE_FETCH:-}" = fail ]; then echo "stub: fetch refused" >&2; exit 128; fi
	;;
rev-parse) echo "$FAKE_REV" ;;
status) printf '%s' "${FAKE_STATUS:-}" ;;
esac
EOF
for tool in go gcc pkg-config; do printf '#!/bin/sh\nexit 0\n' >"$smk/bin/$tool"; done
cat >"$sx/files/xkmsd-build.sh" <<'EOF'
#!/bin/sh
if [ "${FAKE_BUILD:-}" = fail ]; then echo "stub: build failed" >&2; exit 1; fi
cp "$FAKE_DAEMON_SRC" "$2"
chmod +x "$2"
EOF
cat >"$smk/fake-xkmsd.py" <<'EOF'
#!/usr/bin/env python3
import base64, json, os, re, shutil, signal, socket, ssl, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
if len(sys.argv) > 1 and sys.argv[1] == "init":
    # init: the SO PIN from the environment only; writes the admin client
    # certificate, the client-CA bundle and the server certificate (one
    # self-signed certificate made by openssl at run time, SAN 127.0.0.1).
    pin = os.environ.get("XKMS_SO_PIN", "")
    if not pin:
        print("stub: XKMS_SO_PIN is not set")
        sys.exit(1)
    st = sys.argv[sys.argv.index("-data-dir") + 1]
    os.makedirs(st + "/unified-tls", exist_ok=True)
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                    "-nodes", "-days", "1", "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
                    "-keyout", st + "/unified-tls/key.pem", "-out", st + "/unified-tls/cert.pem"],
                   check=True, capture_output=True)
    for a, b in (("cert.pem", "admin-cert.pem"), ("key.pem", "admin-key.pem"), ("cert.pem", "ca-bundle.pem")):
        shutil.copy(st + "/unified-tls/" + a, st + "/" + b)
    with open(st + "/stub-pin", "w") as f:
        f.write(pin)
    print("initialization completed")
    sys.exit(0)
if "-version" in sys.argv:
    # The daemon's version block (Version and Git Commit fields). FAKE_STAMP
    # breaks one field: wrongcommit, shortcommit, nocommit, wrongversion,
    # noversion; pvonly prints the PV and nothing else.
    stamp = os.environ.get("FAKE_STAMP", "")
    pv, rev = os.environ["FAKE_PV"], os.environ["FAKE_REV"]
    if stamp == "pvonly":
        print("xkmsd " + pv)
        sys.exit(0)
    print("xkmsd - xKMS Daemon")
    if stamp == "wrongversion":
        print("  Version:    0.0.1-alpha")
    elif stamp == "versionextra":
        print("  Version:    " + pv + " (modified)")
    elif stamp != "noversion":
        print("  Version:    " + pv + "  ")
    if stamp == "wrongcommit":
        print("  Git Commit: " + "0" * 40)
    elif stamp == "shortcommit":
        print("  Git Commit: " + rev[:12])
    elif stamp == "commitextra":
        print("  Git Commit: " + rev + " dirty")
    elif stamp != "nocommit":
        print("  Git Commit: " + rev)
    print("  Built:      unknown")
    sys.exit(0)
cfg = open(sys.argv[sys.argv.index("--config") + 1]).read()
state = os.path.dirname(re.search(r'datastore:.*?path: "([^"]+)"', cfg, re.S).group(1))
sock = re.search(r'socket_path: "([^"]+)"', cfg).group(1)
mode = os.environ.get("FAKE_DAEMON", "")
if mode == "noready":
    print("stub: never ready")
    sys.exit(1)
if mode != "serve-any" and not re.search(r"^default_backend:", cfg, re.M):
    print("stub: default_backend must be specified")
    sys.exit(1)
if not os.access(state, os.W_OK):
    if mode == "ignore-ro":
        sys.exit(0)
    print("stub: the state directory is read-only")
    sys.exit(1)
storage = re.search(r'datastore:.*?path: "([^"]+)"', cfg, re.S).group(1)
# FAKE_UI: noui (default: /ui/ is an unknown route), console (/ui/ serves a
# page), body (/ui/ is a 404 with a body of its own), sealed (the unseal is
# refused: 503 everywhere).
ui = os.environ.get("FAKE_UI", "noui")
unsealed = [False]
class H(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass
    def answer(self, code, body=b"", ctype="text/plain; charset=utf-8"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if unsealed[0] or self.path != "/v1/barrier/unseal" or ui == "sealed":
            return self.answer(503, b'{"error":"SEALED"}\n', "application/json")
        try:
            good = base64.b64decode(json.loads(data)["secret"]).decode() == open(storage + "/stub-pin").read()
        except Exception:
            good = False
        if not good:
            return self.answer(400, b'{"error":"bad secret"}\n', "application/json")
        unsealed[0] = True
        self.answer(204)
    def do_GET(self):
        if not unsealed[0]:
            return self.answer(503, b'{"error":"SEALED"}\n', "application/json")
        if self.path == "/health":
            return self.answer(200, b'{"status":"ok"}\n', "application/json")
        if self.path == "/v1/barrier/status":
            return self.answer(200, b'{"sealed":false}\n', "application/json")
        if self.path.startswith("/ui/") and ui == "console":
            return self.answer(200, b"<html><body>console</body></html>\n", "text/html")
        if self.path.startswith("/ui/") and ui == "body":
            return self.answer(404, b"the console is disabled\n")
        self.answer(404, b"404 page not found\n")
if re.search(r"^  rest: true", cfg, re.M) and os.path.exists(storage + "/unified-tls/cert.pem"):
    port = int(re.search(r"rest_port: (\d+)", cfg).group(1))
    srv = ThreadingHTTPServer(("127.0.0.1", port), H)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(storage + "/unified-tls/cert.pem", storage + "/unified-tls/key.pem")
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    print("REST server started addr=127.0.0.1:%d" % port, flush=True)
gport = re.search(r"grpc_port: (\d+)", cfg)
if re.search(r"^  grpc: true", cfg, re.M) and gport:
    print("gRPC server started addr=127.0.0.1:%s" % gport.group(1), flush=True)
s = socket.socket(socket.AF_UNIX)
s.bind(sock)
s.listen(1)
SEALED = "Shutdown signal received before the server was up (sealed wait ended); exiting"
def term(*_):
    # v0.67.0-alpha: a sealed node logs the sealed-wait line, an unsealed one
    # 'Server shutdown complete'; both exit 0. sigterm-silent logs nothing;
    # sigterm-nonzero logs the right line and exits 1; sealed-shutdown logs
    # the unsealed line while sealed (the v0.64.2-alpha behaviour);
    # sealed-text logs other words for the sealed wait.
    line = "Server shutdown complete" if unsealed[0] else SEALED
    if not unsealed[0] and mode == "sealed-shutdown":
        line = "Server shutdown complete"
    if not unsealed[0] and mode == "sealed-text":
        line = "Shutdown signal received while sealed; exiting"
    if mode != "sigterm-silent":
        print(line, flush=True)
    os._exit(1 if mode == "sigterm-nonzero" else 0)
if mode != "sigterm-die":  # sigterm-die: no handler, the signal kills it (status 143)
    signal.signal(signal.SIGTERM, term)
print("Unix socket server started", flush=True)
while True:
    time.sleep(1)
EOF
chmod +x "$smk/bin/"* "$sx/files/xkmsd-build.sh" "$smk/fake-xkmsd.py"
spv=$(val "$ROOT/$recipe_rel" PV)
srev=$(val "$ROOT/$recipe_rel" SRCREV)
# smoke_run NAME [VAR=value...]: the copied script with a cache of its own.
# free_port: a loopback TCP port nothing listens on now.
free_port() {
	python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}
smoke_run() {
	local name=$1
	shift
	run env PATH="$smk/bin:$PATH" XKMSD_SMOKE_REPO=file:///stub \
		XKMSD_SMOKE_REST_PORT="$(free_port)" XKMSD_SMOKE_UNSEAL_WAIT=5 \
		XKMSD_SMOKE_CACHE="$scratch/cache-$name" FAKE_REV="$srev" FAKE_PV="$spv" \
		FAKE_DAEMON_SRC="$smk/fake-xkmsd.py" "$@" \
		bash "${SMOKE_TREE:-$smk}/scripts/platform-image-xkmsd-smoke.sh"
}
if [ "$(id -u)" = 0 ]; then
	fail "the smoke script runs under stubs" "run as a non-root user: the script refuses root"
else
	smoke_run clean
	check "smoke: a stubbed clean build-and-start passes" 0 "xkmsd-smoke: all passed" \
		"ok   xkmsd reaches its ready state" \
		"ok   a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line" \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory"
	# SIGTERM (go-xkms v0.67.0-alpha): a sealed node exits 0 with the exact
	# sealed-wait line, an unsealed one exits 0 with 'Server shutdown
	# complete'; anything else fails. A failed stop must not hide the two
	# refusal checks: each run still prints their ok lines (steps 3b and 4
	# ran) and fails afterwards.
	smoke_run sigdie FAKE_DAEMON=sigterm-die
	check "smoke: an unexpected exit (the SIGTERM kills it, status 143) fails both stops, after the refusal checks ran" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM with status 143, not 0" \
		"FAIL: unsealed: xkmsd stopped on SIGTERM with status 143, not 0" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory" \
		"FAIL: the SIGTERM stop failed"
	smoke_run sigsilent FAKE_DAEMON=sigterm-silent
	check "smoke: a daemon that stops with status 0 but logs nothing fails both stops, after the refusal checks ran" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM without logging 'Shutdown signal received before the server was up (sealed wait ended); exiting'" \
		"FAIL: unsealed: xkmsd stopped on SIGTERM without logging 'Server shutdown complete'" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory"
	smoke_run signonzero FAKE_DAEMON=sigterm-nonzero
	check "smoke: a daemon that logs the right line but exits non-zero fails, after the refusal checks ran" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM with status 1, not 0" \
		"FAIL: unsealed: xkmsd stopped on SIGTERM with status 1, not 0" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory"
	smoke_run sealedtext FAKE_DAEMON=sealed-text
	check "smoke: a sealed stop with other words for the sealed wait fails (exact text); the unsealed stop passes" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM without logging 'Shutdown signal received before the server was up (sealed wait ended); exiting'" \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'"
	smoke_run sealedshutdown FAKE_DAEMON=sealed-shutdown
	check "smoke: a sealed stop that logs 'Server shutdown complete' (the pre-v0.67 behaviour) fails" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM without logging 'Shutdown signal received before the server was up (sealed wait ended); exiting'"
	smoke_run nounseal FAKE_UI=sealed
	check "smoke: a node the unseal leaves sealed fails the unsealed stop; the sealed stop passes" nonzero \
		"FAIL: unsealed: the node did not unseal" \
		"ok   a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line"
	smoke_run prodserve FAKE_DAEMON=serve-any
	check "smoke: a daemon that serves the production config (no key custody) fails" nonzero \
		"FAIL: xkmsd keeps running on the production config"
	smoke_run fetch FAKE_FETCH=fail
	check "smoke: a failed fetch fails, it does not skip" nonzero "FAIL: cannot fetch go-xkms $srev"
	smoke_run build FAKE_BUILD=fail
	check "smoke: a failed build fails, it does not skip" nonzero "FAIL: the recipe's build script failed"
	# The stamp: Go ignores an unknown -X symbol, so the built daemon's own
	# Version and Git Commit are compared to PV and the full SRCREV.
	smoke_run stamp-wrongcommit FAKE_STAMP=wrongcommit
	check "smoke: the right version with another commit fails" nonzero "FAIL: xkmsd -version reports Git Commit"
	smoke_run stamp-shortcommit FAKE_STAMP=shortcommit
	check "smoke: an abbreviated commit fails" nonzero "FAIL: xkmsd -version reports Git Commit"
	smoke_run stamp-nocommit FAKE_STAMP=nocommit
	check "smoke: the right version with no commit fails" nonzero "FAIL: xkmsd -version reports no Git Commit field"
	smoke_run stamp-wrongversion FAKE_STAMP=wrongversion
	check "smoke: another version fails" nonzero "FAIL: xkmsd -version reports Version 0.0.1-alpha"
	smoke_run stamp-noversion FAKE_STAMP=noversion
	check "smoke: no version fails" nonzero "FAIL: xkmsd -version reports no Version field"
	smoke_run stamp-versionextra FAKE_STAMP=versionextra
	check "smoke: the version with an extra token fails" nonzero "FAIL: xkmsd -version reports Version $spv (modified), not $spv"
	smoke_run stamp-commitextra FAKE_STAMP=commitextra
	check "smoke: the commit with an extra token fails" nonzero "FAIL: xkmsd -version reports Git Commit $srev dirty, not $srev"
	smoke_run stamp-pvonly FAKE_STAMP=pvonly
	check "smoke: a version output with only the PV fails" nonzero "FAIL: xkmsd -version reports no Version field"
	smoke_run noready FAKE_DAEMON=noready
	check "smoke: a daemon that never gets ready fails" nonzero "FAIL: xkmsd did not reach its ready state"
	smoke_run ro FAKE_DAEMON=ignore-ro
	check "smoke: a daemon that starts on a read-only state directory fails" nonzero \
		"FAIL: xkmsd exited 0 on a read-only state directory"
	# The cache of the checkout: reused only when clean and private.
	fetches() { local n=0 l; while IFS= read -r l; do n=$((n + 1)); done <"$1"; echo "$n"; }
	gl=$scratch/git-fetches
	want_fetches() {
		if [ "$(fetches "$gl")" = "$1" ]; then pass "$2"; else fail "$2" "fetches: $(fetches "$gl"), want $1"; fi
	}
	: >"$gl"
	smoke_run cache FAKE_GIT_LOG="$gl"
	check "smoke: a first run fetches once" 0 "xkmsd-smoke: all passed"
	smoke_run cache FAKE_GIT_LOG="$gl"
	check "smoke: a clean private cache is reused" 0 "xkmsd-smoke: all passed"
	want_fetches 1 "smoke: the clean cache was not fetched again"
	smoke_run cache FAKE_GIT_LOG="$gl" FAKE_STATUS=$'?? planted.go\n'
	check "smoke: a cache with a modified tree is replaced" 0 "xkmsd-smoke: all passed"
	want_fetches 2 "smoke: the modified tree was fetched again"
	smoke_run cache FAKE_GIT_LOG="$gl" FAKE_STATUS=$'!! ignored.o\n'
	check "smoke: a cache with an ignored file in the tree is replaced" 0 "xkmsd-smoke: all passed"
	want_fetches 3 "smoke: the tree with an ignored file was fetched again"
	chmod 0755 "$scratch/cache-cache"
	smoke_run cache FAKE_GIT_LOG="$gl"
	check "smoke: a cache of mode 0755 is emptied" 0 "xkmsd-smoke: all passed" "not 0700: emptied"
	want_fetches 4 "smoke: the mode-0755 cache was fetched again"
	smoke_run cache FAKE_GIT_LOG="$gl" FAKE_FETCH=fail FAKE_STATUS=$'?? planted.go\n'
	check "smoke: a modified tree whose refetch fails fails, it is not used" nonzero "FAIL: cannot fetch go-xkms"
	# The unit and the state mount: checked by systemd-analyze when it is there,
	# offline (the same lines) when not or when XKMSD_SMOKE_OFFLINE_UNITS=1.
	smoke_run offline XKMSD_SMOKE_OFFLINE_UNITS=1
	check "smoke: the offline unit check passes on the real unit and mount" 0 "xkmsd-smoke: all passed" "the offline unit check"
	# unit_tree NAME FILE FROM TO: a tree of its own whose FILE has FROM replaced.
	unit_tree() {
		local t=$scratch/smk-$1 f c
		cp -R "$smk" "$t"
		f=$t/platform-image/recipes-security/xkmsd/files/$2
		c=$(<"$f")
		printf '%s\n' "${c//"$3"/"$4"}" >"$f"
		printf '%s' "$t"
	}
	for mode in online offline; do
		o=()
		[ "$mode" = offline ] && o=(XKMSD_SMOKE_OFFLINE_UNITS=1)
		t=$(unit_tree "nomp-$mode" xkmsd.service 'AssertPathIsMountPoint=/var/lib/xkms' '')
		SMOKE_TREE=$t smoke_run "nomp-$mode" "${o[@]}"
		check "smoke ($mode): a unit that does not assert the state mount fails" nonzero "does not assert that /var/lib/xkms is a mount point"
		t=$(unit_tree "norw-$mode" xkmsd.service 'AssertPathIsReadWrite=/var/lib/xkms' '')
		SMOKE_TREE=$t smoke_run "norw-$mode" "${o[@]}"
		check "smoke ($mode): a unit that does not assert a writable state fails" nonzero "does not assert that /var/lib/xkms is writable"
		t=$(unit_tree "nomount-$mode" var-lib-xkms.mount 'Where=/var/lib/xkms' 'Where=/var/lib/other')
		SMOKE_TREE=$t smoke_run "nomount-$mode" "${o[@]}"
		check "smoke ($mode): a state mount that mounts elsewhere fails" nonzero "FAIL:"
		t=$(unit_tree "nofile-$mode" var-lib-xkms.mount 'x' 'x')
		rm "$t/platform-image/recipes-security/xkmsd/files/var-lib-xkms.mount"
		SMOKE_TREE=$t smoke_run "nofile-$mode" "${o[@]}"
		check "smoke ($mode): a missing state mount unit fails" nonzero "the state mount unit"
	done
	# The ui-absent step of the listener measurement, alone, against the stub
	# daemon (a real TLS listener; init, unseal and the routes stubbed): only
	# an unsealed node whose /ui/ is the unknown route's 404 passes.
	mkdir -p "$scratch/nfbin"
	cp "$smk/fake-xkmsd.py" "$scratch/nfbin/xkmsd"
	chmod +x "$scratch/nfbin/xkmsd"
	ui_run() {
		run env XKMSD_NETFACE_UI_CHECK=only XKMSD_NETFACE_BIN_DIR="$scratch/nfbin" \
			XKMSD_NETFACE_ISOLATE=env XKMSD_NETFACE_UNSEAL_WAIT=5 \
			XKMSD_NETFACE_REST_PORT="$(free_port)" XKMSD_NETFACE_GRPC_PORT="$(free_port)" "$@" \
			bash "$ROOT/$netface_rel"
	}
	ui_run
	check "netface ui-absent: /ui/ answering the unknown route's 404 passes" 0 \
		"ok   an unsealed node with an admin client certificate gets /ui/ as an unknown route (404)" \
		"xkmsd-netface: PASS ui-absent"
	ui_run FAKE_UI=console
	check "netface ui-absent: a 200 console page fails" nonzero \
		"ui-absent(/ui/ answered 200, not 404: the console is served)"
	ui_run FAKE_UI=sealed
	check "netface ui-absent: a node left sealed (503 everywhere) fails" nonzero \
		"ui-absent(/health 503, not 200: the node is not unsealed)"
	ui_run FAKE_UI=body
	check "netface ui-absent: a 404 whose body differs from the unknown route's fails" nonzero \
		"ui-absent(/ui/ answered 404 with a body other than an unknown route's)"
fi

finish
