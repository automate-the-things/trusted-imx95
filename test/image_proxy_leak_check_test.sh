#!/usr/bin/env bash
# test/image_proxy_leak_check_test.sh: scripts/image-proxy-leak-check.sh
# against a stub docker (issue #580). A clean image passes; a proxy value, an
# RFC 1918 address or a .internal/.lan host in the history, Config.Env or
# Config.Labels fails, naming the field and never the value.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# The stub prints $STUB_HISTORY for `image history` and $STUB_INSPECT for
# `image inspect`; STUB_FAIL=1 makes both fail.
cat >"$tmp/bin/docker" <<'EOF'
#!/usr/bin/env bash
[ -z "${STUB_FAIL:-}" ] || exit 1
case "$1 ${2:-}" in
"image history") printf '%s\n' "${STUB_HISTORY:-}" ;;
"image inspect") printf '%s\n' "${STUB_INSPECT:-[]}" ;;
*) echo "stub docker: unexpected $*" >&2; exit 3 ;;
esac
EOF
chmod +x "$tmp/bin/docker"
script=$ROOT/scripts/image-proxy-leak-check.sh

clean_history='"RUN |0 /bin/sh -c set -eu; apt-get \"$@\" update -qq # buildkit"
"ENV HOME=/tmp"'
inspect() { # inspect <env json> <labels json>
	printf '[{"Id":"sha256:1","Config":{"Env":%s,"Labels":%s,"Cmd":["bash"]}}]' "$1" "$2"
}
clean_inspect=$(inspect '["HOME=/tmp","PATH=/usr/bin"]' '{"ci.reap.repository":"trusted-imx95-secure-world"}')
# The fixture addresses and hosts are built here, at run time, so no committed
# line holds a private address or a private host name: an RFC 1918 address for
# the apt proxy and the label, a .lan and a .internal host the check flags.
priv=$(printf '%d.%d.%d.%d' 10 0 0 1)
label_addr=$(printf '%d.%d.%d.%d' 192 168 1 20)
lan_tld=lan internal_tld=internal
lan_host=cache.example.$lan_tld
internal_host=pkg.example.$internal_tld
proxy=http://$priv:3142
goproxy=$(printf 'http://%s:3000' "$lan_host")

# lc <history> <inspect> [VAR=value...]: run the check with the stub, the
# proxies of a pool runner set unless the caller overrides them.
lc() {
	local h=$1 i=$2
	shift 2
	run env -u APT_PROXY -u GO_BUILD_PROXY PATH="$tmp/bin:$PATH" STUB_HISTORY="$h" STUB_INSPECT="$i" \
		DEVCACHE_APT_PROXY="$proxy" DEVCACHE_GOPROXY="$goproxy" "$@" bash "$script" img:1
}
# never_prints <name> <value>...: none of the values is in OUT.
never_prints() {
	local name=$1 v
	shift
	for v in "$@"; do
		if [[ "$OUT" == *"$v"* ]]; then fail "$name" "$OUT"; return; fi
	done
	pass "$name"
}

run env PATH="$tmp/bin:$PATH" bash "$script"
check "image-proxy-leak-check: no image is a usage error" 2 "usage:"

lc "$clean_history" "$clean_inspect"
check "image-proxy-leak-check: a clean image passes" 0 "no proxy or private address"

lc "$clean_history" "$clean_inspect" STUB_FAIL=1
check "image-proxy-leak-check: an image it cannot read fails" 1 "cannot read"

# The proxy value in a history entry (a build argument recorded in a RUN).
lc "$clean_history"$'\n'"\"RUN |1 APT_PROXY=$proxy /bin/sh -c apt-get update\"" "$clean_inspect"
check "image-proxy-leak-check: the apt proxy in the history fails" 1 "history entry 3 carries"
never_prints "image-proxy-leak-check: the history leak never prints the value" "$proxy" "$priv"

# A .lan host (the Go proxy's) in Config.Env.
lc "$clean_history" "$(inspect "[\"GOPROXY=$goproxy|https://proxy.golang.org\"]" '{}')"
check "image-proxy-leak-check: the Go proxy in Config.Env fails" 1 "Config.Env carries"
never_prints "image-proxy-leak-check: the Env leak never prints the value" "$goproxy" "$lan_host"

# An RFC 1918 address in Config.Labels, with no proxy variable set.
lc "$clean_history" "$(inspect '[]' "{\"cache\":\"$label_addr:3142\"}")" DEVCACHE_APT_PROXY= DEVCACHE_GOPROXY=
check "image-proxy-leak-check: a private address in Config.Labels fails" 1 "Config.Labels carries"
never_prints "image-proxy-leak-check: the Label leak never prints the value" "$label_addr"

# A .internal host anywhere else in the config (here, the command).
lc "$clean_history" "[{\"Config\":{\"Env\":[],\"Labels\":null,\"Cmd\":[\"curl\",\"http://$internal_host/\"]}}]"
check "image-proxy-leak-check: a .internal host in the config fails" 1 "Config carries"
never_prints "image-proxy-leak-check: the config leak never prints the value" "$internal_host"

# ContainerConfig, where an older daemon still reports it.
lc "$clean_history" "[{\"Config\":{},\"ContainerConfig\":{\"Env\":[\"http_proxy=$proxy\"]}}]"
check "image-proxy-leak-check: a private address in ContainerConfig fails" 1 "ContainerConfig carries"

# GO_BUILD_PROXY's whole value, set alone (a public host it would not flag).
lc "$clean_history"$'\n''"RUN |1 GO_BUILD_PROXY=https://athens.example.com|https://proxy.golang.org /bin/sh -c go build"' \
	"$clean_inspect" DEVCACHE_APT_PROXY= DEVCACHE_GOPROXY= GO_BUILD_PROXY='https://athens.example.com|https://proxy.golang.org'
check "image-proxy-leak-check: the GO_BUILD_PROXY value in the history fails" 1 "history entry 3 carries"
never_prints "image-proxy-leak-check: the GO_BUILD_PROXY leak never prints the value" athens.example.com

# Look-alikes pass: a version string, a .lang word, a /internal/ path.
lc '"RUN /bin/sh -c pip install x==3.10.12.1 && go build ./internal/... golang.org/x/text/language"' "$clean_inspect"
check "image-proxy-leak-check: version strings, .lang and /internal/ paths pass" 0 "no proxy or private address"

finish
