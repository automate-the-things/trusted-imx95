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
dropin_rel=platform-image/recipes-security/xkmsd/dev/50-xkmsd-dev.conf
provision_rel=platform-image/recipes-security/xkmsd/dev/xkmsd-dev-provision.sh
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
	has "$f" 'file://xkmsd-dev-provision.sh' || { echo "the provisioning step is not in SRC_URI"; return 1; }
	has "$f" '${libexecdir}/xkmsd-dev-provision' || { echo "the provisioning step is not installed"; return 1; }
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
		'dropin=$root/platform-image/recipes-security/xkmsd/dev/50-xkmsd-dev.conf' 'unit_pre "$work"' '"${main_cmd[@]}"' \
		'the provisioning step changed the existing state on the second start' 'the second start changed the node' \
		'"$bin" --config "$work/prod/xkmsd.yaml"' 'refuses the production config' 'Server shutdown complete' \
		'chmod -R a-w "$work/ro/state"' 'the read-only check proves nothing' "refuses to start on a read-only state directory" \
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
# The shipped debug profile asks for client certificates (client_auth:
# verify), so it must name the board CA itself, not leave it to the runtime
# checks to add.
t "the development config verifies client certificates against the board CA" clientca_ok "$ROOT/$dev_rel"
printf '%s\n' "${d0/$'\n  ca_file: "'"$board_ca"'"'/}" >"$scratch/devnoca.yaml"
neg "negative: the development config without its tls.ca_file line" clientca_ok "$scratch/devnoca.yaml"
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
cp "$ROOT/scripts/platform-image-xkmsd-smoke.sh" "$ROOT/$netface_rel" "$smk/scripts/"
cp "$ROOT/$recipe_rel" "$sx/"
cp "$ROOT/$conf_rel" "$ROOT/$unit_rel" "$ROOT/$mount_rel" "$sx/files/"
cp "$ROOT/$dev_rel" "$ROOT/$dropin_rel" "$ROOT/$provision_rel" "$sx/dev/"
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
# Stand-in sync, alone in a directory for the runs without the other stubs: the
# provisioning step runs on this host, whose disks it must not flush.
mkdir -p "$scratch/syncbin"
printf '#!/bin/sh\necho sync >>"%s"\nexit 0\n' "$scratch/sync.log" >"$scratch/syncbin/sync"
chmod +x "$scratch/syncbin/sync"
cp "$scratch/syncbin/sync" "$smk/bin/sync"
cat >"$sx/files/xkmsd-build.sh" <<'EOF'
#!/bin/sh
if [ "${FAKE_BUILD:-}" = fail ]; then echo "stub: build failed" >&2; exit 1; fi
cp "$FAKE_DAEMON_SRC" "$2"
chmod +x "$2"
EOF
# The stand-in daemon (test/fixtures/fake_xkmsd.py): init, -version, and a
# TLS REST listener with the barrier that verifies the admin client
# certificate against the client CA init writes.
cp "$ROOT/test/fixtures/fake_xkmsd.py" "$smk/fake-xkmsd.py"
chmod +x "$smk/bin/"* "$sx/files/xkmsd-build.sh" "$smk/fake-xkmsd.py"
spv=$(val "$ROOT/$recipe_rel" PV)
srev=$(val "$ROOT/$recipe_rel" SRCREV)
# smoke_run NAME [VAR=value...]: the copied script with a cache of its own.
# free_port: a loopback TCP port nothing listens on now.
free_port() {
	python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'
}
# boot_after_unseal NAME DIR: the fixture's DIR/conn.log shows the unseal
# and no request answered after it: with FAKE_TLS=keep-bootstrap only a
# client that trusts the bootstrap certificate completes one.
boot_after_unseal() {
	if [ ! -s "$2/conn.log" ] || ! grep -q '^accept .* 1$' "$2/conn.log"; then
		fail "$1" "the fixture recorded no connection after the unseal (the check is vacuous)"
	elif grep -q '^get .* 1$' "$2/conn.log"; then
		fail "$1" "$(grep '^get .* 1$' "$2/conn.log")"
	else
		pass "$1"
	fi
}
# none_after_deadline NAME DIR: with FAKE_TLS=hang-after-unseal the first
# connection after the unseal is held until the client gives up at the
# deadline; DIR/conn.log must show it closed and no connection accepted
# after that.
none_after_deadline() {
	local n
	n=$(awk '$1 == "close" && c == "" { c = $2 } $1 == "accept" && $3 == 1 { a[k++] = $2 }
		END { if (c == "") { print "noclose"; exit } m = 0; for (i = 0; i < k; i++) if (a[i] + 0 > c + 0) m++; print m }' "$2/conn.log" 2>/dev/null)
	case $n in
	0) pass "$1" ;;
	noclose | '') fail "$1" "the fixture recorded no held connection closed by the client (the check is vacuous)" ;;
	*) fail "$1" "$n connection(s) accepted after the deadline: $(<"$2/conn.log")" ;;
	esac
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

# smoke_ready NAME [VAR=value...]: smoke_run for a case whose node must become
# ready: a readiness deadline that a slow build host does not reach.
smoke_ready() {
	local name=$1
	shift
	smoke_run "$name" XKMSD_SMOKE_UNSEAL_WAIT=60 "$@"
}
if [ "$(id -u)" = 0 ]; then
	fail "the smoke script runs under stubs" "run as a non-root user: the script refuses root"
else
	: >"$scratch/sync.log"
	smoke_ready clean
	check "smoke: a stubbed clean build-and-start passes" 0 "xkmsd-smoke: all passed" \
		"ok   xkmsd reaches its ready state" \
		"ok   a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line" \
		"ok   a second start over the existing state: the provisioning step leaves it byte-identical, the node keeps its CA and keys" \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory"
	if [ -s "$scratch/sync.log" ]; then
		pass "smoke: the provisioning step flushes the new state to disk"
	else
		fail "smoke: the provisioning step flushes the new state to disk" "sync was not called"
	fi
	# SIGTERM (go-xkms v0.67.0-alpha): a sealed node exits 0 with the exact
	# sealed-wait line, an unsealed one exits 0 with 'Server shutdown
	# complete'; anything else fails. A failed stop must not hide the two
	# refusal checks: each run still prints their ok lines (steps 3b and 4
	# ran) and fails afterwards.
	smoke_ready sigdie FAKE_DAEMON=sigterm-die
	check "smoke: an unexpected exit (the SIGTERM kills it, status 143) fails both stops, after the refusal checks ran" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM with status 143, not 0" \
		"FAIL: unsealed: xkmsd stopped on SIGTERM with status 143, not 0" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory" \
		"FAIL: the SIGTERM stop failed"
	smoke_ready sigsilent FAKE_DAEMON=sigterm-silent
	check "smoke: a daemon that stops with status 0 but logs nothing fails both stops, after the refusal checks ran" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM without logging 'Shutdown signal received before the server was up (sealed wait ended); exiting'" \
		"FAIL: unsealed: xkmsd stopped on SIGTERM without logging 'Server shutdown complete'" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory"
	smoke_ready signonzero FAKE_DAEMON=sigterm-nonzero
	check "smoke: a daemon that logs the right line but exits non-zero fails, after the refusal checks ran" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM with status 1, not 0" \
		"FAIL: unsealed: xkmsd stopped on SIGTERM with status 1, not 0" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory"
	smoke_ready sealedtext FAKE_DAEMON=sealed-text
	check "smoke: a sealed stop with other words for the sealed wait fails (exact text); the unsealed stop passes" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM without logging 'Shutdown signal received before the server was up (sealed wait ended); exiting'" \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'"
	smoke_run sealedshutdown FAKE_DAEMON=sealed-shutdown
	check "smoke: a sealed stop that logs 'Server shutdown complete' (the pre-v0.67 behaviour) fails" nonzero \
		"FAIL: sealed: xkmsd stopped on SIGTERM without logging 'Shutdown signal received before the server was up (sealed wait ended); exiting'"
	# The message is compared whole: 'Server shutdown complete with errors'
	# is another message, as a plain line and as a JSON line's msg; the
	# exact text as a JSON msg passes.
	for m in shutdown-qualified shutdown-json-qualified; do
		smoke_ready "$m" FAKE_DAEMON=$m
		check "smoke: an unsealed stop that logs 'Server shutdown complete with errors' ($m) fails; the sealed stop passes" nonzero \
			"FAIL: unsealed: xkmsd stopped on SIGTERM without logging 'Server shutdown complete'" \
			"ok   a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line"
	done
	smoke_ready shutdown-json FAKE_DAEMON=shutdown-json
	check "smoke: an unsealed stop that logs 'Server shutdown complete' as a JSON line's msg passes" 0 \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'" "xkmsd-smoke: all passed"
	smoke_run nounseal FAKE_UI=sealed
	check "smoke: a node that refuses the unseal (503) fails the unsealed stop; the sealed stop passes" nonzero \
		"FAIL: unsealed: the unseal answered 503, not 2xx" \
		"ok   a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line"
	# The unseal must take the node from sealed to unsealed: a node that
	# starts unsealed, or whose unseal is answered with an error, fails even
	# when it ends unsealed.
	smoke_run openstart FAKE_UNSEAL=open-at-start
	check "smoke: a node that starts unsealed fails" nonzero \
		"FAIL: unsealed: /v1/barrier/status answered 200 before the unseal, not 503 or \"sealed\": true (top-level \"sealed\" is false, not true): the node did not start sealed"
	smoke_run rejectopen FAKE_UNSEAL=reject-open
	check "smoke: an unseal answered 500 fails, though the node opened" nonzero \
		"FAIL: unsealed: the unseal answered 500, not 2xx"
	# Readiness: /health and /v1/barrier/status polled within one deadline;
	# a status that fails for a while is retried, one that never reports
	# "sealed": false fails at the deadline.
	smoke_ready statusdelay FAKE_STATUS_DELAY=3
	check "smoke: a status endpoint that answers 503 for its first 3 requests passes" 0 "xkmsd-smoke: all passed" \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'"
	smoke_run neverready FAKE_STATUS_DELAY=100000
	check "smoke: a status endpoint that never answers 200 fails at the deadline" nonzero \
		"FAIL: unsealed: the node was not ready 5s after the unseal (/health 200, /v1/barrier/status 503"
	smoke_run statussealed FAKE_UNSEAL=status-sealed
	check "smoke: a status that still reports sealed after the unseal fails at the deadline" nonzero \
		"FAIL: unsealed: the node was not ready 5s after the unseal (/health 200, /v1/barrier/status 200"
	# The status is decoded as JSON: only a top-level boolean "sealed":
	# false is ready. Each body below holds the text a match would take for
	# it, and fails at the deadline.
	for b in truncated string number nested array invalid dup nan inf neginf; do
		smoke_run "statusbody-$b" FAKE_STATUS_BODY=$b
		check "smoke: a 200 status with the $b body, not a top-level \"sealed\": false, fails at the deadline" nonzero \
			"FAIL: unsealed: the node was not ready 5s after the unseal (/health 200, /v1/barrier/status 200" \
			"; the status body: "
	done
	# Before the unseal a 200 is sealed only with a top-level "sealed": true.
	smoke_ready sealedbody-ok FAKE_SEALED_BODY=ok
	check "smoke: a 200 status before the unseal with a top-level \"sealed\": true counts as sealed" 0 \
		"xkmsd-smoke: all passed"
	for b in truncated string nested invalid dup nan inf; do
		smoke_run "sealedbody-$b" FAKE_SEALED_BODY=$b
		check "smoke: a 200 status before the unseal with the $b body fails: the node did not start sealed" nonzero \
			"FAIL: unsealed: /v1/barrier/status answered 200 before the unseal, not 503 or \"sealed\": true ("
	done
	# The readiness deadline is hard: a status that answers 200 "sealed":
	# false but only after the deadline fails; one inside it passes.
	smoke_ready statusslow FAKE_STATUS_SLOW=2
	check "smoke: a ready status answered 2s late, inside the deadline, passes" 0 "xkmsd-smoke: all passed" \
		"ok   an unsealed xkmsd stops on SIGTERM with status 0 and 'Server shutdown complete'"
	smoke_run statuslate FAKE_STATUS_SLOW=8
	check "smoke: a ready status answered 8s late, past the 5s deadline, fails" nonzero \
		"FAIL: unsealed: the node was not ready 5s after the unseal (/health 200, /v1/barrier/status 000"
	# Certificate per window: sealed requests trust the bootstrap
	# unified-tls/cert.pem, requests after the unseal trust only the server CA
	# bundle the unseal writes (unified-tls/ca-bundle.pem), with no fallback.
	smoke_run nobundle FAKE_TLS=no-bundle
	check "smoke: a node that writes no server CA bundle at the unseal fails" nonzero \
		"FAIL: unsealed: the node wrote no server CA bundle (unified-tls/ca-bundle.pem) in the 5s after the unseal"
	mkdir -p "$scratch/rec-keepboot"
	smoke_run keepboot FAKE_TLS=keep-bootstrap FAKE_RECORD="$scratch/rec-keepboot"
	check "smoke: a node that keeps its bootstrap certificate after the unseal fails" nonzero \
		"FAIL: unsealed: the node's server certificate did not verify against its server CA bundle (unified-tls/ca-bundle.pem) on the last request before the deadline, 5s after the unseal"
	boot_after_unseal "smoke: no request trusts the bootstrap certificate after the unseal" "$scratch/rec-keepboot"
	# No request after the readiness deadline: a node that holds every
	# connection after the unseal (bundle written) lets the first request
	# run to the deadline; nothing reaches it after that.
	mkdir -p "$scratch/rec-hang"
	smoke_run hang FAKE_TLS=hang-after-unseal FAKE_RECORD="$scratch/rec-hang"
	check "smoke: a node that hangs after the unseal fails at the deadline" nonzero \
		"FAIL: unsealed: the node was not ready 5s after the unseal (/health 000, /v1/barrier/status 000" \
		"the last request: no answer before the deadline (curl exit 28))"
	none_after_deadline "smoke: no request reaches a hung node after the readiness deadline" "$scratch/rec-hang"
	# A curl configuration file that turns verification off changes nothing:
	# with an untrusted server certificate the unseal is never sent.
	mkdir -p "$scratch/curlhome"
	printf 'insecure\n' >"$scratch/curlhome/.curlrc"
	printf 'insecure\n' >"$scratch/curlhome/curlrc"
	curlrc=(HOME="$scratch/curlhome" CURL_HOME="$scratch/curlhome" XDG_CONFIG_HOME="$scratch/curlhome" FAKE_TLS=untrusted)
	mkdir -p "$scratch/rec-curlrc"
	smoke_run curlrc "${curlrc[@]}" FAKE_RECORD="$scratch/rec-curlrc"
	check "smoke: a .curlrc with 'insecure' does not get an untrusted node unsealed" nonzero \
		"FAIL: unsealed: /v1/barrier/status answered 000 before the unseal"
	if [ -e "$scratch/rec-curlrc/unseal.posted" ]; then
		fail "smoke: the untrusted node got no unseal request" "the unseal was posted to a node whose certificate is untrusted"
	else
		pass "smoke: the untrusted node got no unseal request"
	fi
	# SIGTERM proves the signal: a daemon gone before the signal, with the
	# shutdown line already in its log, fails the unsealed stop.
	smoke_ready exitearly FAKE_DAEMON=exit-early
	check "smoke: a daemon that exits 0 before the SIGTERM, shutdown line already logged, fails the unsealed stop" nonzero \
		"FAIL: unsealed: xkmsd" \
		"ok   a sealed xkmsd stops on SIGTERM with status 0 and the sealed-wait line" \
		"ok   xkmsd refuses the production config" \
		"ok   xkmsd refuses to start on a read-only state directory" \
		"FAIL: the SIGTERM stop failed"
	if [[ $OUT == *"ok   an unsealed xkmsd stops on SIGTERM"* ]]; then
		fail "smoke: an early exit is not counted as a SIGTERM stop" "$OUT"
	else
		pass "smoke: an early exit is not counted as a SIGTERM stop"
	fi
	smoke_run prodserve FAKE_DAEMON=serve-any
	check "smoke: a daemon that serves the production config (no key custody) fails" nonzero \
		"FAIL: xkmsd keeps running on the production config"
	# The production refusal proves missing key custody and nothing else:
	# a refusal for a missing CA, in other words, or not as go-xkms's JSON
	# log line fails.
	for r in ca near plain; do
		smoke_run "refuse-$r" FAKE_REFUSE=$r
		check "smoke: a production-config refusal other than the missing key backend fails ($r)" nonzero \
			"FAIL: xkmsd refused the production config (status 1) without go-xkms's refusal of a file with no key backend"
	done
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
	smoke_ready cache FAKE_GIT_LOG="$gl"
	check "smoke: a first run fetches once" 0 "xkmsd-smoke: all passed"
	smoke_ready cache FAKE_GIT_LOG="$gl"
	check "smoke: a clean private cache is reused" 0 "xkmsd-smoke: all passed"
	want_fetches 1 "smoke: the clean cache was not fetched again"
	smoke_ready cache FAKE_GIT_LOG="$gl" FAKE_STATUS=$'?? planted.go\n'
	check "smoke: a cache with a modified tree is replaced" 0 "xkmsd-smoke: all passed"
	want_fetches 2 "smoke: the modified tree was fetched again"
	smoke_ready cache FAKE_GIT_LOG="$gl" FAKE_STATUS=$'!! ignored.o\n'
	check "smoke: a cache with an ignored file in the tree is replaced" 0 "xkmsd-smoke: all passed"
	want_fetches 3 "smoke: the tree with an ignored file was fetched again"
	chmod 0755 "$scratch/cache-cache"
	smoke_ready cache FAKE_GIT_LOG="$gl"
	check "smoke: a cache of mode 0755 is emptied" 0 "xkmsd-smoke: all passed" "not 0700: emptied"
	want_fetches 4 "smoke: the mode-0755 cache was fetched again"
	smoke_run cache FAKE_GIT_LOG="$gl" FAKE_FETCH=fail FAKE_STATUS=$'?? planted.go\n'
	check "smoke: a modified tree whose refetch fails fails, it is not used" nonzero "FAIL: cannot fetch go-xkms"
	# The unit and the state mount: checked by systemd-analyze when it is there,
	# offline (the same lines) when not or when XKMSD_SMOKE_OFFLINE_UNITS=1.
	smoke_ready offline XKMSD_SMOKE_OFFLINE_UNITS=1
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
	# The fixture verifies the admin client certificate: without one a
	# protected route answers 401 (/health stays open, as on the real node),
	# a certificate the client CA did not issue fails the handshake, and the
	# admin certificate gets the route.
	fx=$scratch/fx
	mkdir -p "$fx/st"
	fport=$(free_port)
	XKMS_SO_PIN=fixture python3 "$smk/fake-xkmsd.py" init -data-dir "$fx/st" >/dev/null
	printf '%s\n' 'default_backend: "software"' 'datastore:' "  path: \"$fx/st\"" "socket_path: \"$fx/s.sock\"" \
		'  rest: true' "rest_port: $fport" "ca_file: \"$fx/st/ca-bundle.pem\"" >"$fx/c.yaml"
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=other \
		-keyout "$fx/other-key.pem" -out "$fx/other-cert.pem" >/dev/null 2>&1
	: >"$fx/log"
	FAKE_UNSEAL=open-at-start python3 "$smk/fake-xkmsd.py" --config "$fx/c.yaml" >"$fx/log" 2>&1 &
	fpid=$!
	for ((i = 0; i < 100; i++)); do
		[[ $(<"$fx/log") == *"REST server started"* ]] && break
		sleep 0.1
	done
	# fx_get PATH [CURL ARGS...]: the status of a GET on the fixture, 000 for
	# no answer.
	fx_get() {
		local p=$1
		shift
		curl -sS --noproxy '*' --max-time 10 --cacert "$fx/st/unified-tls/cert.pem" -o /dev/null \
			-w '%{http_code}' "$@" "https://127.0.0.1:$fport$p" 2>/dev/null || true
	}
	got="$(fx_get /v1/barrier/status) $(fx_get /health)"
	got+=" $(fx_get /v1/barrier/status --cert "$fx/other-cert.pem" --key "$fx/other-key.pem")"
	got+=" $(fx_get /v1/barrier/status --cert "$fx/st/admin-cert.pem" --key "$fx/st/admin-key.pem")"
	kill -KILL "$fpid" 2>/dev/null || true
	wait "$fpid" 2>/dev/null || true
	if [ "$got" = "401 200 000 200" ]; then
		pass "fixture: no client certificate gets 401, another CA's certificate fails the handshake, the admin certificate gets 200"
	else
		fail "fixture: client certificate verification" "no cert, /health, other cert, admin cert: $got, want 401 200 000 200"
	fi
	# The listener measurement, against the stub daemon (a real TLS listener
	# verifying the admin client certificate; init, unseal and the routes
	# stubbed) and burn-in scripts that print their arguments: the node is
	# initialised and unsealed first, then /ui/, then every burn-in phase.
	mkdir -p "$scratch/nfbin" "$scratch/nfburnin"
	cp "$smk/fake-xkmsd.py" "$scratch/nfbin/xkmsd"
	chmod +x "$scratch/nfbin/xkmsd"
	for s in netface.sh tlsposture.sh; do
		printf '%s\n' '#!/usr/bin/env bash' 'echo "stub-burnin: ${0##*/} $* | $XKMS_CTL_ARGS"' >"$scratch/nfburnin/$s"
	done
	nf_run() {
		run env PATH="$scratch/syncbin:$PATH" XKMSD_NETFACE_BIN_DIR="$scratch/nfbin" XKMSD_NETFACE_BURNIN="$scratch/nfburnin" \
			XKMSD_NETFACE_ISOLATE=env XKMSD_NETFACE_UNSEAL_WAIT=5 \
			XKMSD_NETFACE_REST_PORT="$(free_port)" XKMSD_NETFACE_GRPC_PORT="$(free_port)" "$@" \
			bash "${NF_TREE:-$smk}/scripts/platform-image-xkmsd-netface.sh"
	}
	# nf_ready [VAR=value...]: nf_run for a case whose node must become ready.
	nf_ready() {
		nf_run XKMSD_NETFACE_UNSEAL_WAIT=60 "$@"
	}
	# no_burnin NAME: the last run never reached the burn-in.
	no_burnin() {
		if [[ $OUT == *stub-burnin* ]]; then fail "$1" "the burn-in ran: $OUT"; else pass "$1"; fi
	}
	nf_pass=("ok   xkmsd is initialised and unsealed: /health 200, /v1/barrier/status 200 with the admin client certificate, \"sealed\": false"
		"ok   an unsealed node with an admin client certificate gets /ui/ as an unknown route (404)"
		"--phases inventory,rest,grpc,flood localhost |"
		"--tls-cert "
		"stub-burnin: tlsposture.sh"
		"ok   xkmsd answers GET /health (200) after the burn-in"
		"xkmsd-netface: PASS an initialised, unsealed node")
	nf_ready
	check "netface: an initialised, unsealed node passes /ui/ and every burn-in phase with the admin certificate" 0 "${nf_pass[@]}"
	# No partial run: the retired XKMSD_NETFACE_UI_CHECK shortens nothing.
	for v in only skip; do
		nf_ready XKMSD_NETFACE_UI_CHECK=$v
		check "netface: XKMSD_NETFACE_UI_CHECK=$v still runs bring-up, /ui/ and every burn-in phase" 0 "${nf_pass[@]}"
	done
	nf_ready FAKE_UI=console
	check "netface ui-absent: a 200 console page fails" nonzero \
		"ui-absent(/ui/ answered 200, not 404: the console is served)"
	nf_ready FAKE_UI=body
	check "netface ui-absent: a 404 whose body differs from the unknown route's fails" nonzero \
		"ui-absent(/ui/ answered 404 with a body other than an unknown route's)"
	nf_run FAKE_UI=sealed
	check "netface: a node that refuses the unseal (503) fails before the burn-in" nonzero \
		"bring-up(the unseal answered 503, not 2xx)"
	no_burnin "netface: a node left sealed gets no burn-in"
	nf_run FAKE_INIT=fail
	check "netface: a failed init fails, it does not skip" nonzero "bring-up(the provisioning step (ExecStartPre=" "xkmsd-netface: FAIL:"
	no_burnin "netface: a failed init gets no burn-in"
	nf_run FAKE_UNSEAL=open-at-start
	check "netface: a node that starts unsealed fails" nonzero \
		"bring-up(/v1/barrier/status answered 200 before the unseal without \"sealed\": true (top-level \"sealed\" is false, not true): the node did not start sealed)"
	nf_run FAKE_UNSEAL=reject-open
	check "netface: an unseal answered 500 fails, though the node opened" nonzero \
		"bring-up(the unseal answered 500, not 2xx)"
	nf_ready FAKE_STATUS_DELAY=3
	check "netface: a status endpoint that answers 503 for its first 3 requests passes" 0 "${nf_pass[@]}"
	nf_run FAKE_STATUS_DELAY=100000
	check "netface: a status endpoint that never answers 200 fails at the deadline" nonzero \
		"bring-up(not ready 5s after the unseal: /health 200, /v1/barrier/status 503"
	nf_run FAKE_UNSEAL=status-sealed
	check "netface: a status that still reports sealed after the unseal fails at the deadline" nonzero \
		"bring-up(not ready 5s after the unseal: /health 200, /v1/barrier/status 200"
	for b in truncated string number nested array invalid dup nan inf neginf; do
		nf_run FAKE_STATUS_BODY=$b
		check "netface: a 200 status with the $b body, not a top-level \"sealed\": false, fails at the deadline" nonzero \
			"bring-up(not ready 5s after the unseal: /health 200, /v1/barrier/status 200" \
			"; the status body: "
		no_burnin "netface: a 200 status with the $b body gets no burn-in"
	done
	nf_ready FAKE_SEALED_BODY=ok
	check "netface: a 200 status before the unseal with a top-level \"sealed\": true counts as sealed" 0 "${nf_pass[@]}"
	for b in truncated string nested invalid dup nan inf; do
		nf_run FAKE_SEALED_BODY=$b
		check "netface: a 200 status before the unseal with the $b body fails: the node did not start sealed" nonzero \
			"bring-up(/v1/barrier/status answered 200 before the unseal without \"sealed\": true ("
		no_burnin "netface: a node that answers the $b body before the unseal gets no burn-in"
	done
	nf_ready FAKE_STATUS_SLOW=2
	check "netface: a ready status answered 2s late, inside the deadline, passes" 0 "${nf_pass[@]}"
	nf_run FAKE_STATUS_SLOW=8
	check "netface: a ready status answered 8s late, past the 5s deadline, fails" nonzero \
		"bring-up(not ready 5s after the unseal: /health 200, /v1/barrier/status 000"
	no_burnin "netface: a late ready status gets no burn-in"
	nf_run FAKE_TLS=no-bundle
	check "netface: a node that writes no server CA bundle at the unseal fails" nonzero \
		"bring-up(the node wrote no server CA bundle (unified-tls/ca-bundle.pem) in the 5s after the unseal)"
	no_burnin "netface: a node with no server CA bundle gets no burn-in"
	mkdir -p "$scratch/rec-nfkeepboot"
	nf_run FAKE_TLS=keep-bootstrap FAKE_RECORD="$scratch/rec-nfkeepboot"
	check "netface: a node that keeps its bootstrap certificate after the unseal fails" nonzero \
		"bring-up(the node's server certificate did not verify against its server CA bundle (unified-tls/ca-bundle.pem) on the last request before the deadline, 5s after the unseal)"
	no_burnin "netface: a node on its bootstrap certificate gets no burn-in"
	boot_after_unseal "netface: no request trusts the bootstrap certificate after the unseal" "$scratch/rec-nfkeepboot"
	mkdir -p "$scratch/rec-nfhang"
	nf_run FAKE_TLS=hang-after-unseal FAKE_RECORD="$scratch/rec-nfhang"
	check "netface: a node that hangs after the unseal fails at the deadline" nonzero \
		"bring-up(not ready 5s after the unseal: /health 000, /v1/barrier/status 000" \
		"the last request: no answer before the deadline (curl exit 28))"
	no_burnin "netface: a node that hangs after the unseal gets no burn-in"
	none_after_deadline "netface: no request reaches a hung node after the readiness deadline" "$scratch/rec-nfhang"
	mkdir -p "$scratch/rec-nfcurlrc"
	nf_run "${curlrc[@]}" FAKE_RECORD="$scratch/rec-nfcurlrc"
	check "netface: a .curlrc with 'insecure' does not get an untrusted node unsealed" nonzero \
		"bring-up(/v1/barrier/status answered 000 before the unseal"
	if [ -e "$scratch/rec-nfcurlrc/unseal.posted" ]; then
		fail "netface: the untrusted node got no unseal request" "the unseal was posted to a node whose certificate is untrusted"
	else
		pass "netface: the untrusted node got no unseal request"
	fi
	# The request helpers must send the admin client certificate: with the
	# --cert/--key pair taken out of either, the positive run fails.
	certs='--cert "$st/admin-cert.pem" --key "$st/admin-key.pem"'
	# mut_tree NAME FILE [FROM TO]: a copy of the smoke tree whose FILE has
	# every FROM replaced by TO (default: the request helper's
	# client-certificate pair removed); prints the tree.
	mut_tree() {
		local t=$scratch/mut-$1 f c from=${3-$certs} to=${4-}
		cp -R "$smk" "$t"
		f=$t/$2
		c=$(<"$f")
		[[ $c == *"$from"* ]] || return 1
		printf '%s\n' "${c//"$from"/"$to"}" >"$f"
		printf '%s' "$t"
	}
	if t=$(mut_tree smoke scripts/platform-image-xkmsd-smoke.sh); then
		SMOKE_TREE=$t smoke_run mut-smoke
		check "smoke: the request helper without the admin certificate fails" nonzero \
			"FAIL: unsealed: /v1/barrier/status answered 401 before the unseal"
	else
		fail "smoke: the request helper sends the admin certificate" "no '$certs' line in the smoke script"
	fi
	if t=$(mut_tree netface scripts/platform-image-xkmsd-netface.sh); then
		NF_TREE=$t nf_run
		check "netface: the request helper without the admin certificate fails" nonzero \
			"bring-up(/v1/barrier/status answered 401 before the unseal"
	else
		fail "netface: the request helper sends the admin certificate" "no '$certs' line in the netface script"
	fi
	# The .curlrc cases above fail because of curl -q: without it the same
	# curlrc turns verification off and the untrusted node gets unsealed.
	if t=$(mut_tree smoke-noq scripts/platform-image-xkmsd-smoke.sh 'curl -q -sS ' 'curl -sS '); then
		mkdir -p "$scratch/rec-noq"
		SMOKE_TREE=$t smoke_run noq "${curlrc[@]}" FAKE_RECORD="$scratch/rec-noq"
		if [ -e "$scratch/rec-noq/unseal.posted" ]; then
			pass "smoke: without curl -q the .curlrc reaches curl (the .curlrc check is not vacuous)"
		else
			fail "smoke: without curl -q the .curlrc reaches curl (the .curlrc check is not vacuous)" "$OUT"
		fi
	else
		fail "smoke: the request helper ignores curl configuration files" "no 'curl -q -sS ' in the smoke script"
	fi
	if t=$(mut_tree netface-noq scripts/platform-image-xkmsd-netface.sh 'curl -q -sS ' 'curl -sS '); then
		mkdir -p "$scratch/rec-nfnoq"
		NF_TREE=$t nf_run "${curlrc[@]}" FAKE_RECORD="$scratch/rec-nfnoq"
		if [ -e "$scratch/rec-nfnoq/unseal.posted" ]; then
			pass "netface: without curl -q the .curlrc reaches curl (the .curlrc check is not vacuous)"
		else
			fail "netface: without curl -q the .curlrc reaches curl (the .curlrc check is not vacuous)" "$OUT"
		fi
	else
		fail "netface: the request helper ignores curl configuration files" "no 'curl -q -sS ' in the netface script"
	fi
	# The runtime checks use the shipped debug profile's client-CA file: a
	# profile without it fails both, nothing adds it back.
	noca=$'\n  ca_file: "'"$board_ca"'"'
	if t=$(mut_tree devnoca "$dev_rel" "$noca" ''); then
		SMOKE_TREE=$t smoke_run devnoca
		check "smoke: a debug profile without tls.ca_file fails" nonzero \
			"FAIL: unsealed: dev/xkmsd-dev.yaml lacks the line '  ca_file: \"$board_ca\"'"
		NF_TREE=$t nf_run
		check "netface: a debug profile without tls.ca_file fails" nonzero \
			"bring-up(dev/xkmsd-dev.yaml lacks the line '  ca_file: \"$board_ca\"')"
		no_burnin "netface: a debug profile without tls.ca_file gets no burn-in"
	else
		fail "the debug profile in the smoke tree names the board CA" "no '$noca' in $dev_rel"
	fi
	# Both scripts start xkmsd the debug image's way: the drop-in's
	# provisioning step, then its ExecStart, from an empty state directory.
	# A drop-in without the provisioning step fails both: nothing else
	# initialises the node.
	nopre=$'\nExecStartPre=/usr/libexec/xkmsd-dev-provision /usr/bin/xkmsd /etc/xkms/xkmsd-dev.yaml /var/lib/xkms'
	if t=$(mut_tree nopre "$dropin_rel" "$nopre" ''); then
		SMOKE_TREE=$t smoke_run nopre
		check "smoke: a drop-in without the provisioning step fails" nonzero \
			"xkmsd-smoke: FAIL: xkmsd did not reach its ready state"
		NF_TREE=$t nf_run
		check "netface: a drop-in without the provisioning step fails" nonzero \
			"xkmsd-netface: FAIL:" "bring-up("
		no_burnin "netface: a drop-in without the provisioning step gets no burn-in"
	else
		fail "the drop-in runs the provisioning step" "no '$nopre' in $dropin_rel"
	fi
	# The second start over the existing state: a provisioning step that
	# writes to it, or that runs init again, fails; so does a daemon that
	# changes the node's keys.
	keep=$'\techo "xkmsd-dev-provision: $storage exists: nothing changed"\n\texit 0'
	if t=$(mut_tree provtouch "$provision_rel" "$keep" $'\tdate >"$state/last-start"\n\texit 0'); then
		SMOKE_TREE=$t smoke_run provtouch
		check "smoke: a provisioning step that writes to the existing state fails" nonzero \
			"xkmsd-smoke: FAIL: the provisioning step changed the existing state on the second start"
	else
		fail "the provisioning step leaves existing state alone" "no exists branch in $provision_rel"
	fi
	again='if [ -e "$storage" ] || [ -L "$storage" ]; then'
	if t=$(mut_tree provagain "$provision_rel" "$again" 'if false; then'); then
		SMOKE_TREE=$t smoke_run provagain
		check "smoke: a provisioning step that runs init over the existing state fails" nonzero \
			"xkmsd-smoke: FAIL: the provisioning step (ExecStartPre=" "failed on the second start over the existing state"
	else
		fail "the provisioning step tests for existing state" "no '$again' in $provision_rel"
	fi
	smoke_run rekey FAKE_DAEMON=rekey
	check "smoke: a second start that changes the node's keys fails" nonzero \
		"xkmsd-smoke: FAIL: the second start changed the node's CA or keys"
	# The production file names no ports and go-xkms refuses port 0 before
	# it reads the key backend: without the loopback ports from the
	# environment the refusal is the port's, and the check fails.
	# shellcheck disable=SC1003 # the closing \ is the script's line continuation
	noports='XKMS_SERVER_HOST=127.0.0.1 XKMS_SERVER_REST_PORT=$rest_port XKMS_SERVER_GRPC_PORT=$((rest_port + 1)) \'$'\n\t'
	if t=$(mut_tree noports scripts/platform-image-xkmsd-smoke.sh "$noports" ''); then
		SMOKE_TREE=$t smoke_run noports
		check "smoke: the production config without listener ports is refused for the port, which fails" nonzero \
			"FAIL: xkmsd refused the production config (status 1) without go-xkms's refusal"
	else
		fail "smoke: the production check gives the listeners loopback ports" "no '$noports' in the smoke script"
	fi
fi

# The provisioning step on its own, with a stub xkmsd whose init writes the
# three files one by one and a node key (FAKE_INIT=die: the init is killed
# with the helper after the first file, as a power loss would leave it). An
# interrupted init (the pending mark, or storage without the CA bundle) is
# provisioned again on the next start; a completed one is never touched.
pv=$scratch/prov
mkdir -p "$pv"
cat >"$pv/xkmsd" <<'EOF'
#!/bin/sh
echo init >>"$PROV_LOG"
while [ $# -gt 0 ]; do
	case $1 in -data-dir) d=$2; shift ;; esac
	shift
done
mkdir -p "$d"
echo "admin cert" >"$d/admin-cert.pem"
if [ "${FAKE_INIT:-}" = die ]; then kill -9 "$PPID"; exit 1; fi
echo "admin key" >"$d/admin-key.pem"
echo "node key $$" >"$d/node-key.pem"
echo "ca bundle" >"$d/ca-bundle.pem"
EOF
chmod +x "$pv/xkmsd"
# prov_run DIR [VAR=value...]: one start of the helper over DIR/state.
prov_run() {
	local d=$1
	shift
	mkdir -p "$d/state"
	env PATH="$scratch/syncbin:$PATH" PROV_LOG="$d/log" "$@" sh "$ROOT/$provision_rel" "$pv/xkmsd" /dev/null "$d/state" >"$d/out" 2>&1
}
prov_inits() { [ -f "$1/log" ] && wc -l <"$1/log" | tr -d ' ' || echo 0; }
prov_done() { # DIR: the three files are there and no pending mark is left
	local f
	for f in admin-cert.pem admin-key.pem ca-bundle.pem; do [ -s "$1/state/storage/$f" ] || return 1; done
	[ ! -e "$1/state/dev-provision.pending" ]
}
d=$pv/fresh
if prov_run "$d" && [ "$(prov_inits "$d")" = 1 ] && prov_done "$d"; then
	pass "provision: an empty state is initialised, no pending mark left"
else
	fail "provision: an empty state is initialised, no pending mark left" "$(cat "$d/out")"
fi
k0=$(cat "$d/state/storage/node-key.pem" 2>/dev/null)
if prov_run "$d" && [ "$(prov_inits "$d")" = 1 ] && [ "$(cat "$d/state/storage/node-key.pem" 2>/dev/null)" = "$k0" ]; then
	pass "provision: a completed init is left alone on restart (no init, node key unchanged)"
else
	fail "provision: a completed init is left alone on restart (no init, node key unchanged)" "$(cat "$d/out")"
fi
d=$pv/killed
(prov_run "$d" FAKE_INIT=die) 2>/dev/null
if [ -d "$d/state/storage" ] && [ ! -e "$d/state/storage/ca-bundle.pem" ] && [ -e "$d/state/dev-provision.pending" ]; then
	if prov_run "$d" && [ "$(prov_inits "$d")" = 2 ] && prov_done "$d"; then
		pass "provision: an init killed after the storage directory exists is provisioned again on the next start"
	else
		fail "provision: an init killed after the storage directory exists is provisioned again on the next start" "$(cat "$d/out")"
	fi
else
	fail "provision: the killed init leaves a partial storage and the pending mark" "$(ls -A "$d/state" 2>&1)"
fi
d=$pv/partial
mkdir -p "$d/state/storage"
echo "admin cert" >"$d/state/storage/admin-cert.pem"
if prov_run "$d" && [ "$(prov_inits "$d")" = 1 ] && prov_done "$d"; then
	pass "provision: a storage directory without ca-bundle.pem (no pending mark) is provisioned again"
else
	fail "provision: a storage directory without ca-bundle.pem (no pending mark) is provisioned again" "$(cat "$d/out")"
fi
d=$pv/marked
prov_run "$d" >/dev/null
: >"$d/state/dev-provision.pending"
if prov_run "$d" && [ "$(prov_inits "$d")" = 2 ] && prov_done "$d"; then
	pass "provision: complete files under a pending mark (killed before the check) are provisioned again"
else
	fail "provision: complete files under a pending mark (killed before the check) are provisioned again" "$(cat "$d/out")"
fi

finish
