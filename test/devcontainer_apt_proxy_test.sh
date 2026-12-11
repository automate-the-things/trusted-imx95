#!/usr/bin/env bash
# test/devcontainer_apt_proxy_test.sh: the package caches never enter an image
# (issue #580). The secure-world stage's apt-get goes through the runner's apt
# cache only as the BuildKit secret apt_proxy, read inside its one apt RUN;
# the Go module proxy (GO_BUILD_PROXY) reaches only the Go fetch RUNs of the
# gosec and go-tools stages, as the BuildKit secret go_build_proxy (issue #178);
# no Dockerfile ARG, ENV or LABEL, and no --build-arg in the Makefile or
# ci.yml, carries the apt or Go proxy; ci.yml checks the built image.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# Fake proxies, made at run time from a documentation range (RFC 5737) and an
# .example host, so this file holds no address.
fake_ip=$(printf '%s.%s.%s.%s' 192 0 2 7)
fake_host=gocache.$(printf '%s%s' exam ple)
fake_apt="http://$fake_ip:3142"
fake_go="http://$fake_host:3000|https://proxy.golang.org"

# proxy_decls <file>...: print each ARG/ENV/LABEL instruction that names a
# proxy or a DEVCACHE_* cache (file:line only).
proxy_decls() {
	local f n line up
	for f in "$@"; do
		n=0
		while IFS= read -r line; do
			n=$((n + 1))
			up=${line^^}
			case $up in
			ARG\ * | ENV\ * | LABEL\ * | [[:space:]]ARG\ * | [[:space:]]ENV\ * | [[:space:]]LABEL\ *)
				case $up in *PROXY* | *DEVCACHE*) echo "${f#"$ROOT"/}:$n" ;; esac ;;
			esac
		done <"$f"
	done
}
# build_args <file>...: print each line that passes a proxy as --build-arg.
build_args() {
	local f n line up
	for f in "$@"; do
		n=0
		while IFS= read -r line; do
			n=$((n + 1))
			case ${line#"${line%%[![:space:]]*}"} in "#"*) continue ;; esac # a comment passes nothing
			up=${line^^}
			case $up in *--BUILD-ARG*PROXY* | *--BUILD-ARG*DEVCACHE*) echo "${f#"$ROOT"/}:$n" ;; esac
		done <"$f"
	done
}

# The scanners themselves catch what they must (and pass a clean file).
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf 'FROM scratch\nARG APT_PROXY=\n' >"$tmp/arg.Dockerfile"
printf 'FROM scratch\nENV GOPROXY=http://%s:3000\n' "$fake_ip" >"$tmp/env.Dockerfile"
printf 'FROM scratch\nLABEL go_build_proxy=x\n' >"$tmp/label.Dockerfile"
printf 'FROM scratch\nARG SW_UV_VERSION=1\nRUN true\n' >"$tmp/clean.Dockerfile"
# shellcheck disable=SC2016 # literal Makefile text
printf '\tdocker build --build-arg "APT_PROXY=$(APT_PROXY)" .\n' >"$tmp/Makefile"
expect "scanner: an ARG APT_PROXY is found" [ -n "$(proxy_decls "$tmp/arg.Dockerfile")" ]
expect "scanner: an ENV GOPROXY is found" [ -n "$(proxy_decls "$tmp/env.Dockerfile")" ]
expect "scanner: a LABEL naming a proxy is found" [ -n "$(proxy_decls "$tmp/label.Dockerfile")" ]
expect "scanner: a clean Dockerfile passes" [ -z "$(proxy_decls "$tmp/clean.Dockerfile")" ]
expect "scanner: a --build-arg APT_PROXY is found" [ -n "$(build_args "$tmp/Makefile")" ]

# Every Dockerfile under build/: no ARG, ENV or LABEL carries a proxy.
dockerfiles=()
while IFS= read -r -d '' f; do dockerfiles+=("$f"); done \
	< <(find "$ROOT/build" -type f \( -name 'Dockerfile*' -o -name '*.Dockerfile' \) -print0)
expect "build/: at least one Dockerfile is scanned" [ "${#dockerfiles[@]}" -ge 1 ]
decls=$(proxy_decls "${dockerfiles[@]}")
expect "build/: no Dockerfile ARG, ENV or LABEL carries the apt or Go proxy${decls:+ ($decls)}" [ -z "$decls" ]

# The Makefile and ci.yml pass no proxy as a build argument.
ci=$ROOT/.github/workflows/ci.yml
bargs=$(build_args "$ROOT/Makefile" "$ci")
expect "Makefile, ci.yml: no --build-arg carries the apt or Go proxy${bargs:+ ($bargs)}" [ -z "$bargs" ]

dockerfile=$ROOT/build/docker/devcontainer/Dockerfile
# run_of <stage> [dockerfile]: run_block becomes the stage's first RUN, its
# continuation lines joined into one string.
run_of() {
	local f=${2:-$dockerfile} stage=0 inrun=0 line
	run_block=
	while IFS= read -r line; do
		case $line in
		"FROM "*" AS $1") stage=1; continue ;;
		"FROM "*) [ "$stage" = 1 ] && break ;;
		esac
		[ "$stage" = 1 ] || continue
		if [ "$inrun" = 0 ] && [ -z "$run_block" ]; then
			case $line in "RUN "*) inrun=1 ;; esac
		fi
		if [ "$inrun" = 1 ]; then
			run_block+="$line"$'\n'
			case $line in *\\) ;; *) inrun=0 ;; esac
		fi
	done <"$f"
}
# The secure-world stage's apt RUN.
run_of secure-world

# pos <needle>: the byte offset of needle's first occurrence in run_block, or -1.
pos() {
	local rest=${run_block%%"$1"*}
	if [ "$rest" = "$run_block" ]; then echo -1; else echo "${#rest}"; fi
}
# pos_after <needle> <offset>: the offset of needle's first occurrence after offset, or -1.
pos_after() {
	local tail=${run_block:$2+1} rest
	rest=${tail%%"$1"*}
	if [ "$rest" = "$tail" ]; then echo -1; else echo "$(($2 + 1 + ${#rest}))"; fi
}
# ordered <a> <b>: a was found and b comes after it.
ordered() { [ "$1" -ge 0 ] && [ "$2" -gt "$1" ]; }
# The needles below are literal Dockerfile text: the $ in them must not expand.
expect "Dockerfile: the apt RUN mounts the apt_proxy secret, optional" \
	[ "$(pos 'RUN --mount=type=secret,id=apt_proxy,required=false ')" = 0 ]
# shellcheck disable=SC2016 # literal Dockerfile text
read_secret=$(pos 'proxy=$(cat /run/secrets/apt_proxy)')
# shellcheck disable=SC2016 # literal Dockerfile text
opt=$(pos 'set -- -o "Acquire::http::Proxy=$proxy"')
# shellcheck disable=SC2016 # literal Dockerfile text
update=$(pos 'apt-get "$@" update')
# shellcheck disable=SC2016 # literal Dockerfile text
install=$(pos 'apt-get "$@" install')
# shellcheck disable=SC2016 # literal Dockerfile text
http=$(pos 'if [ -n "$proxy" ]; then sources http;')
restore=$(pos_after 'sources https;' "$install")
expect "Dockerfile: the RUN reads the proxy from the secret" ordered 0 "$read_secret"
expect "Dockerfile: the proxy reaches apt only as an -o option, set after the secret is read" ordered "$read_secret" "$opt"
expect "Dockerfile: apt-get update and install take that option" ordered "$opt" "$update"
expect "Dockerfile: apt-get install follows update" ordered "$update" "$install"
expect "Dockerfile: http:// sources only with a proxy, before apt-get update" ordered "$http" "$update"
expect "Dockerfile: the same RUN writes the https:// sources back after apt-get install" ordered "$install" "$restore"
expect "Dockerfile: no apt config file is written with the proxy" [ "$(pos 'Acquire::http::Proxy "')" = -1 ]
expect "Dockerfile: no 01proxy file" [ "$(pos '01proxy')" = -1 ]

# Makefile: a dry run with a proxy passes the secret by name only; without
# one it passes no secret; neither prints the address.
run make -n -s -C "$ROOT" --no-print-directory docker-build-sw TRUSTED_RUN= APT_PROXY="$fake_apt"
check "make -n docker-build-sw passes the apt proxy as a BuildKit secret" 0 '--secret id=apt_proxy,env=APT_PROXY' \
	'scripts/image-proxy-leak-check.sh'
if [[ "$OUT" == *"$fake_ip"* ]]; then fail "make -n docker-build-sw never prints the proxy address" "$OUT"; else pass "make -n docker-build-sw never prints the proxy address"; fi
run make -n -s -C "$ROOT" --no-print-directory docker-build-sw TRUSTED_RUN= APT_PROXY=
check "make -n docker-build-sw runs the leak check without a proxy" 0 'scripts/image-proxy-leak-check.sh'
if [[ "$OUT" == *--secret* ]]; then fail "make -n docker-build-sw passes no secret without a proxy" "$OUT"; else pass "make -n docker-build-sw passes no secret without a proxy"; fi
# go_mounts <dockerfile>: print, one per line, the stage of each line that
# mounts the go_build_proxy secret: "<stage>" for a RUN that opens with the
# optional secret mount, "<stage>:not-a-run" for any other form.
go_mounts() {
	local stage='' line
	while IFS= read -r line; do
		case $line in "FROM "*" AS "*) stage=${line##* AS } ;; esac
		case $line in *id=go_build_proxy*) ;; *) continue ;; esac
		case $line in
		"RUN --mount=type=secret,id=go_build_proxy,required=false "*) echo "$stage" ;;
		*) echo "$stage:not-a-run" ;;
		esac
	done <"$1"
}
want_mounts=$'gosec\ngo-tools'
# The scanner flags a mount in another stage and a mount that is not the RUN's own.
printf 'FROM g AS gosec\nRUN --mount=type=secret,id=go_build_proxy,required=false true\nFROM g AS go-tools\nRUN --mount=type=secret,id=go_build_proxy,required=false true\nFROM b AS toolchain\nRUN --mount=type=secret,id=go_build_proxy,required=false true\n' >"$tmp/stray.Dockerfile"
printf 'FROM g AS gosec\nRUN --mount=type=secret,id=go_build_proxy,env=GOPROXY true\nFROM g AS go-tools\nRUN --mount=type=secret,id=go_build_proxy,required=false true\n' >"$tmp/envmount.Dockerfile"
expect "scanner: a go_build_proxy mount in the toolchain stage is found" [ "$(go_mounts "$tmp/stray.Dockerfile")" != "$want_mounts" ]
expect "scanner: a go_build_proxy mount of another form is found" [ "$(go_mounts "$tmp/envmount.Dockerfile")" != "$want_mounts" ]
mounts=$(go_mounts "$dockerfile")
expect "Dockerfile: the go_build_proxy secret is mounted once each by the gosec and go-tools RUNs, by no other stage (got: ${mounts//$'\n'/ })" \
	[ "$mounts" = "$want_mounts" ]
# Each Go fetch RUN sets GOPROXY from the secret, only when it is non-empty,
# before its first Go command.
for st in gosec go-tools; do
	run_of "$st"
	case $st in
	gosec) first=$(pos 'go mod init gosec-build') ;;
	*) first=$(pos 'sh /pins/go-tools-build.sh') ;;
	esac
	# shellcheck disable=SC2016 # literal Dockerfile text
	read_go=$(pos 'if [ -s /run/secrets/go_build_proxy ]; then GOPROXY=$(cat /run/secrets/go_build_proxy); export GOPROXY; fi;')
	expect "Dockerfile $st: the Go fetch RUN mounts the go_build_proxy secret, optional" \
		[ "$(pos 'RUN --mount=type=secret,id=go_build_proxy,required=false ')" = 0 ]
	expect "Dockerfile $st: GOPROXY comes from a non-empty secret before the first Go command" ordered "$read_go" "$first"
done

# count <text> <needle>: how many times needle occurs in text.
count() {
	local s=$1 n=0
	while [[ $s == *"$2"* ]]; do s=${s#*"$2"}; n=$((n + 1)); done
	echo "$n"
}
# Makefile: with GO_BUILD_PROXY, as ci.yml passes it, each toolchain docker
# build (trusted and not) names the secret, the integration build none; the
# value is never printed. Without it, no go_build_proxy secret at all.
go_secret='--secret id=go_build_proxy,env=GO_BUILD_PROXY'
# each_build <builds> <secrets>: both toolchain builds are there, each with the secret.
each_build() { [ "$1" -ge 2 ] && [ "$2" = "$1" ]; }
for tgt in docker-build-toolchain docker-build; do
	run make -n -s -C "$ROOT" --no-print-directory "$tgt" TRUSTED_RUN= GO_BUILD_PROXY="$fake_go"
	check "make -n $tgt runs the leak check" 0 'scripts/image-proxy-leak-check.sh'
	builds=$(count "$OUT" '--target toolchain')
	secrets=$(count "$OUT" "$go_secret")
	expect "make -n $tgt: each toolchain docker build passes the Go proxy as a BuildKit secret ($secrets of $builds)" \
		each_build "$builds" "$secrets"
	if [[ "$OUT" == *"$fake_host"* ]]; then fail "make -n $tgt never prints the Go proxy" "$OUT"; else pass "make -n $tgt never prints the Go proxy"; fi
	run make -n -s -C "$ROOT" --no-print-directory "$tgt" TRUSTED_RUN= GO_BUILD_PROXY=
	check "make -n $tgt builds without a Go proxy" 0 '--target toolchain'
	if [[ "$OUT" == *go_build_proxy* ]]; then fail "make -n $tgt passes no go_build_proxy secret without a proxy" "$OUT"; else pass "make -n $tgt passes no go_build_proxy secret without a proxy"; fi
done

# ci.yml: every step that runs make docker-build-sw probes DEVCACHE_APT_PROXY
# with a 5-second curl and exports it as APT_PROXY only then; no step echoes
# the value; a step checks the built image.
steps=0 good=0 step='' echoes=0 checks=0
# shellcheck disable=SC2016 # literal ci.yml text
flush() {
	case $step in *'scripts/image-proxy-leak-check.sh "$SW_IMAGE"'*) checks=$((checks + 1)) ;; esac
	case $step in *"make docker-build-sw"*) ;; *) return 0 ;; esac
	steps=$((steps + 1))
	case $step in *'if [ -n "${DEVCACHE_APT_PROXY:-}" ] && curl -s -o /dev/null --max-time 5 "$DEVCACHE_APT_PROXY/"; then'*) ;; *) return 0 ;; esac
	case $step in *'APT_PROXY=$DEVCACHE_APT_PROXY'*) ;; *) return 0 ;; esac
	case $step in *'export APT_PROXY'*) good=$((good + 1)) ;; esac
}
while IFS= read -r line; do
	case $line in
	*"- name: "*) flush; step= ;;
	esac
	case $line in *echo*DEVCACHE_APT_PROXY* | *echo*APT_PROXY=*) echoes=$((echoes + 1)) ;; esac
	step+="$line"$'\n'
done <"$ci"
flush
expect "ci.yml: at least one step builds the secure-world image" [ "$steps" -ge 1 ]
expect "ci.yml: each secure-world image build probes and exports DEVCACHE_APT_PROXY ($good of $steps)" [ "$good" = "$steps" ]
expect "ci.yml: no line echoes the apt proxy" [ "$echoes" = 0 ]
expect "ci.yml: a step runs the leak check on the secure-world image" [ "$checks" -ge 1 ]

finish
