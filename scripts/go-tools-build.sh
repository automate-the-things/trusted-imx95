#!/bin/sh
# go-tools-build.sh <pin-file> <out-dir>: builds the SOURCE_TOOLS of the pin file
# (actionlint, gitleaks, trivy) from source with the Go on PATH and installs them in
# <out-dir>; any failure names the tool and installs nothing for it.
#
# Each tool is built in a throwaway module whose one `go get` takes the tool's
# module at v<T>_VERSION and raises each pinned dependency (<T>_<DEP>_VERSION) to
# its pin. The build fails closed unless go.sum holds every pinned h1: module
# sum (<T>_SUM, <T>_<DEP>_SUM) and the built binary records every pinned module
# at its version and sum (`go version -m`). GOTOOLCHAIN=local, CGO_ENABLED=0,
# -trimpath. The Dockerfile's go-tools stage and `make tools` both run it.
set -eu

pins=${1:?usage: go-tools-build.sh <pin-file> <out-dir>}
out=${2:?usage: go-tools-build.sh <pin-file> <out-dir>}
# shellcheck disable=SC1090
. "$pins"

case $out in
/*) ;;
*) out=$(pwd)/$out ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
export GOTOOLCHAIN=local CGO_ENABLED=0 GOFLAGS=-trimpath

die() {
	echo "go-tools-build: $*" >&2
	exit 1
}

# build <NAME> <module> <package> <binary> [<DEP>=<module>]...: <package> of
# <module> at v<NAME>_VERSION (sum <NAME>_SUM), each <DEP> module raised to
# <DEP>_VERSION (sum <DEP>_SUM), linked with $ldflags when set.
build() {
	name=$1 mod=$2 pkg=$3 bin=$4
	shift 4
	eval "ver=\${${name}_VERSION:-} sum=\${${name}_SUM:-}"
	# shellcheck disable=SC2154 # set by the eval above
	if [ -z "$ver" ] || [ -z "$sum" ]; then
		die "$name: ${name}_VERSION or ${name}_SUM missing from $pins"
	fi
	dir=$work/$name
	mkdir -p "$dir/bin"
	printf '%s v%s %s\n' "$mod" "$ver" "$sum" >"$dir/want.sum"
	printf ' mod %s v%s %s\n' "$mod" "$ver" "$sum" >"$dir/want.bin"
	gets="$pkg@v$ver"
	for d in "$@"; do
		dep=${d%%=*} dmod=${d#*=}
		eval "dver=\${${dep}_VERSION:-} dsum=\${${dep}_SUM:-}"
		# shellcheck disable=SC2154 # set by the eval above
		if [ -z "$dver" ] || [ -z "$dsum" ]; then
			die "$name: ${dep}_VERSION or ${dep}_SUM missing from $pins"
		fi
		printf '%s %s %s\n' "$dmod" "$dver" "$dsum" >>"$dir/want.sum"
		printf ' dep %s %s %s\n' "$dmod" "$dver" "$dsum" >>"$dir/want.bin"
		gets="$gets $dmod@$dver"
	done
	# shellcheck disable=SC2086 # $gets is module@version words, no spaces in any
	if ! (cd "$dir" && go mod init "$bin-build" && go get $gets) >"$dir/get.log" 2>&1; then
		cat "$dir/get.log" >&2
		die "$name: go get $gets failed"
	fi
	while IFS= read -r line; do
		grep -qxF "$line" "$dir/go.sum" || die "$name: go.sum lacks the pinned '$line' ($pins)"
	done <"$dir/want.sum"
	if ! (cd "$dir" && GOBIN="$dir/bin" go install ${ldflags:+"-ldflags=$ldflags"} "$pkg"); then
		die "$name: go install $pkg failed"
	fi
	go version -m "$dir/bin/$bin" >"$dir/version.raw" || die "$name: go version -m $bin failed"
	tr '\t' ' ' <"$dir/version.raw" >"$dir/version.txt" || die "$name: cannot convert the go version -m output of $bin"
	while IFS= read -r line; do
		grep -qxF "$line" "$dir/version.txt" || die "$name: the built $bin does not record the pinned '$line'"
	done <"$dir/want.bin"
	install -m 0755 "$dir/bin/$bin" "$out/$bin"
}

ldflags=
build ACTIONLINT github.com/rhysd/actionlint github.com/rhysd/actionlint/cmd/actionlint actionlint
# The release binaries carry the version gitleaks prints; set it the same way.
ldflags="-X=github.com/zricethezav/gitleaks/v8/version.Version=${GITLEAKS_VERSION:-}"
build GITLEAKS github.com/zricethezav/gitleaks/v8 github.com/zricethezav/gitleaks/v8 gitleaks \
	GITLEAKS_COMPRESS=github.com/klauspost/compress \
	GITLEAKS_XCRYPTO=golang.org/x/crypto \
	GITLEAKS_XTEXT=golang.org/x/text
# trivy's release binaries print the version set here; set it the same way.
ldflags="-X=github.com/aquasecurity/trivy/pkg/version/app.ver=${TRIVY_VERSION:-}"
build TRIVY github.com/aquasecurity/trivy github.com/aquasecurity/trivy/cmd/trivy trivy \
	TRIVY_XNET=golang.org/x/net
