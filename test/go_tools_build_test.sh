#!/usr/bin/env bash
# test/go_tools_build_test.sh: scripts/go-tools-build.sh builds the SOURCE_TOOLS
# of scripts/tool-pins.sh with a stand-in go, and fails closed, naming the tool
# and installing nothing for it, when go.sum lacks a pinned module sum, when the
# built binary does not record a pinned module, or when a pin is missing.
# Offline; temp files only.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BUILD=$ROOT/scripts/go-tools-build.sh
PINS=$ROOT/scripts/tool-pins.sh
PINS_TEXT=$(<"$PINS")
# shellcheck disable=SC1090
. "$PINS"

AL=github.com/rhysd/actionlint
GL=github.com/zricethezav/gitleaks/v8
COMPRESS=github.com/klauspost/compress XCRYPTO=golang.org/x/crypto XTEXT=golang.org/x/text
TV=github.com/aquasecurity/trivy XNET=golang.org/x/net

# The stand-in go: `mod init` writes go.mod, `get` copies $STUB/gosum.<module>
# to go.sum, `install` writes an empty binary into GOBIN (and logs the build
# environment), `version -m` prints $STUB/vm.<binary>. Every call is logged.
GOBIN_DIR=$TMP_ROOT/gobin
mkdir -p "$GOBIN_DIR"
# shellcheck disable=SC2016 # the stand-in's own shell text, expanded when it runs
printf '%s\n' '#!/bin/sh' \
	'echo "$*" >>"$STUB/calls"' \
	'case $1 in' \
	'mod) printf "module %s\n" "$3" >go.mod ;;' \
	'get)' \
	'	[ ! -e "$STUB/get-fails" ] || { echo "stub: go get refused"; exit 1; }' \
	'	read -r _ name <go.mod' \
	'	cp "$STUB/gosum.$name" go.sum ;;' \
	'install)' \
	'	[ ! -e "$STUB/install-fails" ] || { echo "stub: go install refused"; exit 1; }' \
	'	echo "GOTOOLCHAIN=$GOTOOLCHAIN CGO_ENABLED=$CGO_ENABLED GOFLAGS=$GOFLAGS" >>"$STUB/env"' \
	'	eval "pkg=\${$#}"' \
	'	b=${pkg##*/}' \
	'	case $b in v[0-9]*) p=${pkg%/*}; b=${p##*/} ;; esac' \
	'	printf "#!/bin/sh\n" >"$GOBIN/$b"' \
	'	chmod +x "$GOBIN/$b" ;;' \
	'version)' \
	'	[ ! -e "$STUB/version-fails" ] || { echo "stub: go version refused" >&2; exit 1; }' \
	'	printf "%s: go1.27.4\n" "$3"' \
	'	cat "$STUB/vm.${3##*/}" ;;' \
	'*) echo "stand-in go: unexpected $*" >&2; exit 2 ;;' \
	'esac' >"$GOBIN_DIR/go"
chmod +x "$GOBIN_DIR/go"

# fixtures <dir>: go.sum and `go version -m` output that hold every real pin,
# plus an unpinned module each, as a real build would.
fixtures() {
	local d=$1 t=$'\t'
	mkdir -p "$d"
	printf '%s v%s %s\n%s v1.0.0 %s\n' "$AL" "$ACTIONLINT_VERSION" "$ACTIONLINT_SUM" \
		example.com/other "$GOSEC_XNET_SUM" >"$d/gosum.actionlint-build"
	printf '%s v%s %s\n%s %s %s\n%s %s %s\n%s %s %s\n' "$GL" "$GITLEAKS_VERSION" "$GITLEAKS_SUM" \
		"$COMPRESS" "$GITLEAKS_COMPRESS_VERSION" "$GITLEAKS_COMPRESS_SUM" \
		"$XCRYPTO" "$GITLEAKS_XCRYPTO_VERSION" "$GITLEAKS_XCRYPTO_SUM" \
		"$XTEXT" "$GITLEAKS_XTEXT_VERSION" "$GITLEAKS_XTEXT_SUM" >"$d/gosum.gitleaks-build"
	printf '%spath%s%s/cmd/actionlint\n%smod%s%s%sv%s%s%s\n%sdep%sexample.com/other%sv1.0.0%s%s\n' \
		"$t" "$t" "$AL" "$t" "$t" "$AL" "$t" "$ACTIONLINT_VERSION" "$t" "$ACTIONLINT_SUM" \
		"$t" "$t" "$t" "$t" "$GOSEC_XNET_SUM" >"$d/vm.actionlint"
	printf '%spath%s%s\n%smod%s%s%sv%s%s%s\n' "$t" "$t" "$GL" "$t" "$t" "$GL" "$t" "$GITLEAKS_VERSION" "$t" "$GITLEAKS_SUM" >"$d/vm.gitleaks"
	printf '%sdep%s%s%s%s%s%s\n' "$t" "$t" "$COMPRESS" "$t" "$GITLEAKS_COMPRESS_VERSION" "$t" "$GITLEAKS_COMPRESS_SUM" \
		"$t" "$t" "$XCRYPTO" "$t" "$GITLEAKS_XCRYPTO_VERSION" "$t" "$GITLEAKS_XCRYPTO_SUM" \
		"$t" "$t" "$XTEXT" "$t" "$GITLEAKS_XTEXT_VERSION" "$t" "$GITLEAKS_XTEXT_SUM" >>"$d/vm.gitleaks"
	printf '%s v%s %s\n%s %s %s\n' "$TV" "$TRIVY_VERSION" "$TRIVY_SUM" \
		"$XNET" "$TRIVY_XNET_VERSION" "$TRIVY_XNET_SUM" >"$d/gosum.trivy-build"
	printf '%spath%s%s/cmd/trivy\n%smod%s%s%sv%s%s%s\n%sdep%s%s%s%s%s%s\n' \
		"$t" "$t" "$TV" "$t" "$t" "$TV" "$t" "$TRIVY_VERSION" "$t" "$TRIVY_SUM" \
		"$t" "$t" "$XNET" "$t" "$TRIVY_XNET_VERSION" "$t" "$TRIVY_XNET_SUM" >"$d/vm.trivy"
}

# edit <file> <from> <to>: replace the first <from> in the file, or fail.
edit() {
	local text
	text=$(<"$1")
	[[ "$text" == *"$2"* ]] || { echo "go_tools_build_test: '$2' not in $1" >&2; exit 1; }
	printf '%s\n' "${text/"$2"/"$3"}" >"$1"
}

N=0
# build_case <pins> : runs the build with the fixtures in $CASE, output in $CASE/out.
build_case() {
	run env PATH="$GOBIN_DIR:$PATH" STUB="$CASE" sh "$BUILD" "$1" "$CASE/out"
}
new_case() {
	N=$((N + 1))
	CASE=$TMP_ROOT/case.$N
	fixtures "$CASE"
}
# pins_with <from> <to>: a copy of the pin file with <from> replaced.
pins_with() {
	local f=$CASE/pins.sh
	printf '%s\n' "$PINS_TEXT" >"$f"
	edit "$f" "$1" "$2"
	echo "$f"
}
# absent <name> <file>: the build installed nothing at <file>.
absent() {
	if [ -e "$2" ]; then fail "$1" "$2 was installed"; else pass "$1"; fi
}

# The real pins build every tool, each with its pins on the one `go get`.
new_case
build_case "$PINS"
check "real pins build every tool" 0
expect "actionlint installed" test -x "$CASE/out/actionlint"
expect "gitleaks installed" test -x "$CASE/out/gitleaks"
expect "trivy installed" test -x "$CASE/out/trivy"
CALLS=$(<"$CASE/calls")
for want in "get $AL/cmd/actionlint@v$ACTIONLINT_VERSION" \
	"get $GL@v$GITLEAKS_VERSION $COMPRESS@$GITLEAKS_COMPRESS_VERSION $XCRYPTO@$GITLEAKS_XCRYPTO_VERSION $XTEXT@$GITLEAKS_XTEXT_VERSION" \
	"install -ldflags=-X=$GL/version.Version=$GITLEAKS_VERSION $GL" \
	"get $TV/cmd/trivy@v$TRIVY_VERSION $XNET@$TRIVY_XNET_VERSION" \
	"install -ldflags=-X=$TV/pkg/version/app.ver=$TRIVY_VERSION $TV/cmd/trivy"; do
	if [[ $'\n'"$CALLS"$'\n' == *$'\n'"$want"$'\n'* ]]; then pass "go $want"; else fail "go $want" "calls: $CALLS"; fi
done
ENVS=$(<"$CASE/env")
E1='GOTOOLCHAIN=local CGO_ENABLED=0 GOFLAGS=-trimpath'
if [ "$ENVS" = "$E1"$'\n'"$E1"$'\n'"$E1" ]; then
	pass "every install runs with GOTOOLCHAIN=local CGO_ENABLED=0 GOFLAGS=-trimpath"
else
	fail "every install runs with GOTOOLCHAIN=local CGO_ENABLED=0 GOFLAGS=-trimpath" "env: $ENVS"
fi

# A pinned module sum go.sum does not hold fails the build for that tool.
for s in ACTIONLINT_SUM GITLEAKS_SUM GITLEAKS_COMPRESS_SUM GITLEAKS_XCRYPTO_SUM GITLEAKS_XTEXT_SUM TRIVY_SUM TRIVY_XNET_SUM; do
	tool=${s%%_*}
	bin=${tool,,}
	new_case
	build_case "$(pins_with "$s=h1:" "$s=h1:A")"
	check "wrong $s fails" 1 "$tool: go.sum lacks the pinned"
	absent "wrong $s installs no $bin" "$CASE/out/$bin"
done

# A built binary that does not record a pinned module fails the build.
new_case
edit "$CASE/vm.actionlint" "$ACTIONLINT_SUM" "h1:A${ACTIONLINT_SUM#h1:}"
build_case "$PINS"
check "actionlint recording another module sum fails" 1 "the built actionlint does not record the pinned ' mod $AL v$ACTIONLINT_VERSION"
absent "actionlint with another sum is not installed" "$CASE/out/actionlint"
new_case
edit "$CASE/vm.gitleaks" "v$GITLEAKS_VERSION" "v8.30.0"
build_case "$PINS"
check "gitleaks recording another version fails" 1 "the built gitleaks does not record the pinned ' mod $GL v$GITLEAKS_VERSION"
absent "gitleaks at another version is not installed" "$CASE/out/gitleaks"
new_case
edit "$CASE/vm.gitleaks" "$GITLEAKS_COMPRESS_VERSION" "v1.17.11"
build_case "$PINS"
check "gitleaks linking an older dependency fails" 1 "the built gitleaks does not record the pinned ' dep $COMPRESS $GITLEAKS_COMPRESS_VERSION"
absent "gitleaks with an older dependency is not installed" "$CASE/out/gitleaks"
new_case
edit "$CASE/vm.trivy" "$TRIVY_SUM" "h1:A${TRIVY_SUM#h1:}"
build_case "$PINS"
check "trivy recording another module sum fails" 1 "the built trivy does not record the pinned ' mod $TV v$TRIVY_VERSION"
absent "trivy with another sum is not installed" "$CASE/out/trivy"
new_case
edit "$CASE/vm.trivy" "$TRIVY_XNET_VERSION" "v0.62.0"
build_case "$PINS"
check "trivy linking the old x/net fails" 1 "the built trivy does not record the pinned ' dep $XNET $TRIVY_XNET_VERSION"
absent "trivy with the old x/net is not installed" "$CASE/out/trivy"

# A missing pin, a failing go command and missing arguments fail.
new_case
build_case "$(pins_with "GITLEAKS_XCRYPTO_SUM=" "GITLEAKS_XCRYPTO_X=")"
check "missing dependency sum fails" 1 "GITLEAKS: GITLEAKS_XCRYPTO_VERSION or GITLEAKS_XCRYPTO_SUM missing"
absent "missing dependency sum installs no gitleaks" "$CASE/out/gitleaks"
new_case
build_case "$(pins_with "ACTIONLINT_SUM=" "ACTIONLINT_X=")"
check "missing tool sum fails" 1 "ACTIONLINT: ACTIONLINT_VERSION or ACTIONLINT_SUM missing"
new_case
: >"$CASE/get-fails"
build_case "$PINS"
check "failing go get fails" 1 "stub: go get refused" "ACTIONLINT: go get"
new_case
: >"$CASE/install-fails"
build_case "$PINS"
check "failing go install fails" 1 "stub: go install refused" "ACTIONLINT: go install $AL/cmd/actionlint failed"
absent "failing go install installs no actionlint" "$CASE/out/actionlint"
new_case
: >"$CASE/version-fails"
build_case "$PINS"
check "failing go version -m fails" 1 "stub: go version refused" "ACTIONLINT: go version -m actionlint failed"
absent "failing go version -m installs no actionlint" "$CASE/out/actionlint"
run sh "$BUILD"
check "no arguments fails" 2 "usage: go-tools-build.sh"

finish
