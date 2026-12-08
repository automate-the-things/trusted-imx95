#!/usr/bin/env bash
# The secure-world stage's apt-get through the runner's apt cache (issue #580):
# the Dockerfile's APT_PROXY argument writes the apt proxy file before
# apt-get update and removes it in the same RUN; the Makefile passes the
# argument on both docker-build-sw lines; every ci.yml step that builds the
# secure-world image probes DEVCACHE_APT_PROXY before passing it.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

dockerfile=$ROOT/build/docker/devcontainer/Dockerfile

# The secure-world stage's first RUN (the apt one), joined into one string,
# and whether APT_PROXY is declared in that stage before it.
stage=0 arg=0 inrun=0 run_block=
while IFS= read -r line; do
	case $line in
	"FROM "*" AS secure-world") stage=1; continue ;;
	"FROM "*) [ "$stage" = 1 ] && break ;;
	esac
	[ "$stage" = 1 ] || continue
	if [ "$inrun" = 0 ] && [ -z "$run_block" ]; then
		[ "$line" = "ARG APT_PROXY=" ] && arg=1
		case $line in "RUN "*) inrun=1 ;; esac
	fi
	if [ "$inrun" = 1 ]; then
		run_block+="$line"$'\n'
		case $line in *\\) ;; *) inrun=0 ;; esac
	fi
done <"$dockerfile"

expect "Dockerfile: the secure-world stage declares ARG APT_PROXY= before its apt RUN" [ "$arg" = 1 ]

# pos <needle>: the byte offset of needle's first occurrence in run_block, or -1.
pos() {
	local rest=${run_block%%"$1"*}
	if [ "$rest" = "$run_block" ]; then echo -1; else echo "${#rest}"; fi
}
# The needles below are literal Dockerfile, Makefile and ci.yml text: the
# $ and ${...} in them must not expand.
# shellcheck disable=SC2016 # literal Dockerfile text
write=$(pos 'printf '\''Acquire::http::Proxy "%s";\n'\'' "$APT_PROXY" > /etc/apt/apt.conf.d/01proxy')
# shellcheck disable=SC2016 # literal Dockerfile text
guard=$(pos 'if [ -n "$APT_PROXY" ]; then')
update=$(pos 'apt-get update')
install=$(pos 'apt-get install')
remove=$(pos 'rm -f /etc/apt/apt.conf.d/01proxy')
# ordered <a> <b>: a was found and b comes after it.
ordered() { [ "$1" -ge 0 ] && [ "$2" -gt "$1" ]; }
expect "Dockerfile: the apt RUN writes the proxy file only for a non-empty APT_PROXY" ordered "$guard" "$write"
expect "Dockerfile: the proxy file is written before apt-get update" ordered "$write" "$update"
expect "Dockerfile: the same RUN removes the proxy file after apt-get install" ordered "$install" "$remove"
# shellcheck disable=SC2016 # literal Dockerfile text
expect "Dockerfile: with a proxy the snapshot sources are http:// (Acquire::http::Proxy)" \
	ordered "$(pos 'if [ -n "$APT_PROXY" ]; then scheme=http; fi')" "$(pos 'URIs: %s://snapshot.debian.org')"

# Makefile: both docker-build-sw lines carry the argument, and a dry run
# passes the value given on the command line (and an empty one by default).
sw_args=0
while IFS= read -r line; do
	# shellcheck disable=SC2016 # literal Makefile text
	case $line in *'--build-arg "APT_PROXY=$(APT_PROXY)"'*) sw_args=$((sw_args + 1)) ;; esac
done <"$ROOT/Makefile"
expect "Makefile: both docker-build-sw docker build lines pass APT_PROXY" [ "$sw_args" = 2 ]
run make -n -s -C "$ROOT" --no-print-directory docker-build-sw TRUSTED_RUN= APT_PROXY=http://apt-cache.invalid:3142
check "make -n docker-build-sw passes the APT_PROXY given" 0 '--build-arg "APT_PROXY=http://apt-cache.invalid:3142"'
run make -n -s -C "$ROOT" --no-print-directory docker-build-sw TRUSTED_RUN= APT_PROXY=
check "make -n docker-build-sw passes an empty APT_PROXY by default" 0 '--build-arg "APT_PROXY="'

# ci.yml: every step that runs make docker-build-sw probes DEVCACHE_APT_PROXY
# with a 5-second curl and passes it only then; no step echoes the value.
ci=$ROOT/.github/workflows/ci.yml
steps=0 good=0 step='' echoes=0
# shellcheck disable=SC2016 # literal ci.yml text
flush() {
	case $step in *"make docker-build-sw"*) ;; *) return 0 ;; esac
	steps=$((steps + 1))
	case $step in *'if [ -n "${DEVCACHE_APT_PROXY:-}" ] && curl -s -o /dev/null --max-time 5 "$DEVCACHE_APT_PROXY/"; then'*) ;; *) return 0 ;; esac
	case $step in *'ap="APT_PROXY=$DEVCACHE_APT_PROXY"'*) ;; *) return 0 ;; esac
	case $step in *'make docker-build-sw ${ap:+"$ap"}'*) good=$((good + 1)) ;; esac
}
while IFS= read -r line; do
	case $line in
	*"- name: "*) flush; step= ;;
	esac
	case $line in *echo*DEVCACHE_APT_PROXY*) echoes=$((echoes + 1)) ;; esac
	step+="$line"$'\n'
done <"$ci"
flush
expect "ci.yml: at least one step builds the secure-world image" [ "$steps" -ge 1 ]
expect "ci.yml: each secure-world image build probes and passes DEVCACHE_APT_PROXY ($good of $steps)" [ "$good" = "$steps" ]
expect "ci.yml: no line echoes DEVCACHE_APT_PROXY" [ "$echoes" = 0 ]

finish
