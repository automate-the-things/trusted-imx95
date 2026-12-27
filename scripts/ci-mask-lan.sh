#!/usr/bin/env bash
# scripts/ci-mask-lan.sh: mask the internal addresses a runner's environment
# names. CI logs of a public repository are public, a BuildKit build echoes its
# build arguments and `go env` prints GOPROXY, so run this before any step that
# builds.
#
# It scans the DEVCACHE_* package caches, GOPROXY, every variable whose name
# ends in _REGISTRY, and GITHUB_SERVER_URL. For each entry whose host is
# internal it prints ::add-mask:: for the entry, its host:port and its host, so
# the runner masks the address in every later line. A host is internal when it
# is a private IPv4 address, a single label with no dot, or a name under
# .internal, .lan, .local, .localdomain, .home.arpa, .corp or .intranet (the
# list of scripts/docs-check.py). Public hosts and keywords (proxy.golang.org,
# direct, off) are left.
#
# Never pass a registry address as a `vars` value: Actions prints a step's env in
# its log header before the run body, so no add-mask can cover it in time. The
# runner masks an Actions secret whole; this script adds the bare host name.
#
#   usage: scripts/ci-mask-lan.sh
set -euo pipefail

# Local difference from the template: the host is classified in its canonical form
# (lower case, one trailing root dot removed), since DNS ignores both and
# `https://FORGE.CORP:3000` or `https://forge.corp.:3000` is the same internal host.
# A host this script cannot classify (empty, a bracketed IPv6 literal, a character
# outside a-z 0-9 . _ -) fails closed: it is treated as internal and masked. An entry
# with userinfo before an @ is masked whatever its host. Every spelling that can
# appear later is masked: the entry, its authority (userinfo and port included), the
# host as written and the canonical host, with and without the port.
private() {
	local h=${1,,}
	h=${h%.}
	case $h in
	'' | \[*) return 0 ;;
	*[!a-z0-9._-]*) return 0 ;;
	10.* | 192.168.* | 172.1[6-9].* | 172.2[0-9].* | 172.3[01].*) return 0 ;;
	direct | off) return 1 ;;
	*.internal | *.lan | *.local | *.localdomain | *.home.arpa | *.corp | *.intranet) return 0 ;;
	*.*) return 1 ;;
	esac
	return 0
}

declare -A seen=()
mask() {
	if [ -n "$1" ] && [ -z "${seen[$1]:-}" ]; then
		seen[$1]=1
		echo "::add-mask::$1"
	fi
	return 0
}

for v in $(compgen -e); do
	case $v in
	DEVCACHE_* | GOPROXY | *_REGISTRY | GITHUB_SERVER_URL) ;;
	*) continue ;;
	esac
	IFS='|, ' read -ra entries <<<"${!v}"
	for entry in "${entries[@]}"; do
		[ -n "$entry" ] || continue
		authority=${entry#*://}
		authority=${authority%%[/?#]*}
		userinfo=
		hostport=$authority
		case $authority in
		*@*)
			userinfo=${authority%@*}
			hostport=${authority##*@}
			;;
		esac
		case $hostport in
		\[*)
			host=${hostport%%]*}]
			port=${hostport#"$host"}
			;;
		*)
			host=${hostport%%:*}
			port=${hostport#"$host"}
			;;
		esac
		# userinfo before an @ is a credential: masked whatever the host
		case $authority in
		*@*) ;;
		*) private "$host" || continue ;;
		esac
		chost=${host,,}
		chost=${chost%.}
		mask "$entry"
		mask "$authority"
		mask "$userinfo"
		mask "$hostport"
		mask "$host"
		mask "$chost"
		mask "$chost$port"
	done
done
