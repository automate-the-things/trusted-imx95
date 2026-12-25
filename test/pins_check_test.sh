#!/usr/bin/env bash
# test/pins_check_test.sh: scripts/pins-check.sh passes on the real pin files
# and fails, naming the variable and the rule, on scratch copies that each
# break one rule. Offline; temp files only.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK=${PINS_CHECK_SCRIPT:-$ROOT/scripts/pins-check.sh}
PINS=$ROOT/scripts/tool-pins.sh
REQS=$ROOT/scripts/ahab/requirements.txt
PINS_TEXT=$(<"$PINS")
REQS_TEXT=$(<"$REQS")
BUILD=$ROOT/scripts/ahab/build-requirements.txt
BUILD_TEXT=$(<"$BUILD")
WFDIR=$ROOT/.github/workflows
N=0

# bad_pins <name> <from> <to> <substring...>: a copy of the pin file with the
# first <from> replaced by <to> must fail, naming each substring.
bad_pins() {
	local name=$1 from=$2 to=$3 f
	shift 3
	N=$((N + 1))
	f=$TMP_ROOT/pins.$N
	[[ "$PINS_TEXT" == *"$from"* ]] || { fail "$name" "fixture text '$from' not in the pin file"; return; }
	printf '%s\n' "${PINS_TEXT/"$from"/"$to"}" >"$f"
	run bash "$CHECK" "$f" "$REQS"
	check "$name" 1 "$@"
}

# bad_reqs <name> <from> <to> <substring...>: the same for requirements.txt.
bad_reqs() {
	local name=$1 from=$2 to=$3 f
	shift 3
	N=$((N + 1))
	f=$TMP_ROOT/reqs.$N
	[[ "$REQS_TEXT" == *"$from"* ]] || { fail "$name" "fixture text '$from' not in requirements.txt"; return; }
	printf '%s\n' "${REQS_TEXT/"$from"/"$to"}" >"$f"
	run bash "$CHECK" "$PINS" "$f"
	check "$name" 1 "$@"
}

run bash "$CHECK"
check "real files pass" 0 "pins-check: OK (1 tools, 3 source tools, 9 module sums,"
run bash "$CHECK" "$PINS" "$REQS"
check "explicit real files pass" 0 "workflow actions)"
run bash "$CHECK" "$PINS" "$REQS" "$BUILD" "$WFDIR"
check "explicit real files and workflows pass" 0 "workflow actions)"

# bad_build <name> <from> <to> <substring...>: a copy of build-requirements.txt.
bad_build() {
	local name=$1 from=$2 to=$3 f
	shift 3
	N=$((N + 1))
	f=$TMP_ROOT/build.$N
	[[ "$BUILD_TEXT" == *"$from"* ]] || { fail "$name" "fixture text '$from' not in build-requirements.txt"; return; }
	printf '%s\n' "${BUILD_TEXT/"$from"/"$to"}" >"$f"
	run bash "$CHECK" "$PINS" "$REQS" "$f"
	check "$name" 1 "$@"
}

# bad_wf <name> <workflow> <from> <to> <substring...>: a scratch copy of the
# workflows directory with <from> replaced by <to> in one file.
bad_wf() {
	local name=$1 wf=$2 from=$3 to=$4 d text
	shift 4
	N=$((N + 1))
	d=$TMP_ROOT/wf.$N
	mkdir -p "$d"
	cp "$WFDIR"/*.yml "$d"/
	text=$(<"$d/$wf")
	[[ "$text" == *"$from"* ]] || { fail "$name" "fixture text '$from' not in $wf"; return; }
	printf '%s\n' "${text/"$from"/"$to"}" >"$d/$wf"
	run bash "$CHECK" "$PINS" "$REQS" "$BUILD" "$d"
	check "$name" 1 "$@"
}

# A missing input fails and is named; it never counts as an empty one.
run bash "$CHECK" "$TMP_ROOT/none.pins"
check "missing pin file" 1 "none.pins: no such file"
run bash "$CHECK" "$PINS" "$TMP_ROOT/none.reqs"
check "missing requirements file" 1 "pins-check: $TMP_ROOT/none.reqs: no such file"
run bash "$CHECK" "$PINS" "$REQS" "$TMP_ROOT/none.build"
check "missing build requirements file" 1 "pins-check: $TMP_ROOT/none.build: no such file"
run bash "$CHECK" "$PINS" "$REQS" "$BUILD" "$TMP_ROOT/none.wf"
check "missing workflows directory" 1 "none.wf" "rule i: no such directory" "(1 problems)"
printf '# no requirement here\n' >"$TMP_ROOT/empty.reqs"
run bash "$CHECK" "$PINS" "$TMP_ROOT/empty.reqs"
check "requirements file with no requirement" 1 "empty.reqs: no requirement found (rule g)" "(1 problems)"
run bash "$CHECK" "$PINS" "$REQS" "$TMP_ROOT/empty.reqs"
check "build requirements file with no requirement" 1 "empty.reqs: no requirement found (rule g)" "(1 problems)"
bad_pins "PINNED_TOOLS empty" "PINNED_TOOLS=SHELLCHECK" "PINNED_TOOLS=" "PINNED_TOOLS: must name at least one tool"

bad_pins "URL on the old version" "download/v0.12.0/" "download/v0.11.0/" "SHELLCHECK_URL" "rule b"
bad_pins "URL repo mismatch" "SHELLCHECK_REPO=koalaman/shellcheck" "SHELLCHECK_REPO=other/shellcheck" "SHELLCHECK_URL" "rule b"
bad_pins "63-hex SHA256" "SHELLCHECK_SHA256=11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294e" \
	"SHELLCHECK_SHA256=11b3672390576d2dc9d7172d52d51a90f917100b07e0f840a1a96bcc6bc9294" "SHELLCHECK_SHA256" "rule c"
bad_pins "uppercase hex SHA256" "SHELLCHECK_SHA256=11b3" "SHELLCHECK_SHA256=11B3" "SHELLCHECK_SHA256" "rule c"
bad_pins "uv SHA256 short" "SW_UV_SHA256=d7f4" "SW_UV_SHA256=d7" "SW_UV_SHA256" "rule c"
bad_pins "digest without sha256:" "ALPINE_DIGEST=sha256:" "ALPINE_DIGEST=" "ALPINE_DIGEST" "rule d"
bad_pins "python digest short" "SW_PYTHON_DIGEST=sha256:a5a7" "SW_PYTHON_DIGEST=sha256:" "SW_PYTHON_DIGEST" "rule d"
bad_pins "bad snapshot" "SW_DEBIAN_SNAPSHOT=20261122T000000Z" "SW_DEBIAN_SNAPSHOT=2026-11-22" "SW_DEBIAN_SNAPSHOT" "rule e"
bad_pins "PINNED_TOOLS name with no URL" "PINNED_TOOLS=SHELLCHECK" \
	"PINNED_TOOLS=SHELLCHECK,NOSUCH" "NOSUCH_URL" "rule a"
bad_pins "tool with a URL missing from PINNED_TOOLS" "PINNED_TOOLS=SHELLCHECK" \
	"PINNED_TOOLS=NOSUCH" "SHELLCHECK_URL" "rule f"
bad_pins "tool without HOLD" "SHELLCHECK_HOLD=" "SHELLCHECK_X=" "SHELLCHECK_HOLD" "rule a"
bad_pins "source tool without HOLD" "TRIVY_HOLD=" "TRIVY_X=" "TRIVY_HOLD" "rule k"

# The from-source tools (SOURCE_TOOLS): a malformed or missing module sum, for
# each tool and each raised dependency, fails closed.
for s in ACTIONLINT_SUM GITLEAKS_SUM GITLEAKS_COMPRESS_SUM GITLEAKS_XCRYPTO_SUM GITLEAKS_XTEXT_SUM TRIVY_SUM TRIVY_XNET_SUM; do
	bad_pins "$s not an h1: sum" "$s=h1:" "$s=h2:" "$s" "rule l"
	bad_pins "$s one character long" "$s=h1:" "$s=h1:x" "$s" "rule l"
	bad_pins "$s empty" "$s=h1:" "$s=" "$s"
done
bad_pins "ACTIONLINT_SUM missing" "ACTIONLINT_SUM=" "ACTIONLINT_X=" "ACTIONLINT_SUM" "rule k"
bad_pins "GITLEAKS_SUM missing" "GITLEAKS_SUM=" "GITLEAKS_X=" "GITLEAKS_SUM" "rule k"
bad_pins "TRIVY_SUM missing" "TRIVY_SUM=" "TRIVY_X=" "TRIVY_SUM" "rule k"
bad_pins "TRIVY_COMMIT short" "TRIVY_COMMIT=4443" "TRIVY_COMMIT=443" "TRIVY_COMMIT" "rule k"
bad_pins "trivy x/net version without v" "TRIVY_XNET_VERSION=v" "TRIVY_XNET_VERSION=" "TRIVY_XNET_VERSION" "rule l"
bad_pins "trivy back on a release URL" "TRIVY_HOLD=" \
	"TRIVY_HOLD=
TRIVY_URL=https://github.com/aquasecurity/trivy/releases/download/v0.77.0/trivy_0.77.0_Linux-64bit.tar.gz" "TRIVY_URL" "rule f"
bad_pins "dependency sum without a version" "GITLEAKS_XTEXT_VERSION=" "GITLEAKS_XTEXT_V=" \
	"GITLEAKS_XTEXT_VERSION" "rule l"
bad_pins "dependency version without v" "GITLEAKS_COMPRESS_VERSION=v" "GITLEAKS_COMPRESS_VERSION=" \
	"GITLEAKS_COMPRESS_VERSION" "rule l"
bad_pins "source tool version with v" "ACTIONLINT_VERSION=1" "ACTIONLINT_VERSION=v1" "ACTIONLINT_VERSION" "rule k"
bad_pins "source tool commit short" "GITLEAKS_COMMIT=83d9" "GITLEAKS_COMMIT=83d" "GITLEAKS_COMMIT" "rule k"
bad_pins "source tool without COMMIT" "ACTIONLINT_COMMIT=" "ACTIONLINT_X=" "ACTIONLINT_COMMIT" "rule k"
bad_pins "SOURCE_TOOLS name with no pins" "SOURCE_TOOLS=ACTIONLINT,GITLEAKS,TRIVY" \
	"SOURCE_TOOLS=ACTIONLINT,GITLEAKS,TRIVY,NOSUCH" "NOSUCH_SUM" "rule k"

# The Dockerfile builds the source tools in its go-tools stage from the pin
# file, and the image takes actionlint, gitleaks and trivy from there only.
DF_TEXT=$(<"$ROOT/build/docker/devcontainer/Dockerfile")
# shellcheck disable=SC2016 # the Dockerfile's own ${GO_IMAGE}, not expanded here
for want in 'FROM ${GO_IMAGE} AS go-tools' 'COPY scripts/tool-pins.sh scripts/go-tools-build.sh /pins/' \
	'    sh /pins/go-tools-build.sh /pins/tool-pins.sh /out/bin' 'COPY --from=go-tools /out/bin/ /usr/local/bin/'; do
	if [[ $'\n'"$DF_TEXT"$'\n' == *$'\n'"$want"$'\n'* ]]; then pass "Dockerfile: $want"; else fail "Dockerfile: $want" "line missing"; fi
done
# Each SOURCE_TOOLS tool has a build line in go-tools-build.sh and no fetch line
# in fetch-tools.sh, so no release binary of it reaches the image.
GTB_TEXT=$(<"$ROOT/scripts/go-tools-build.sh")
FT_TEXT=$(<"$ROOT/scripts/fetch-tools.sh")
IFS=',' read -r -a SRC_TOOLS <<<"$(bash -c '. "$1"; echo "$SOURCE_TOOLS"' _ "$PINS")"
for t in "${SRC_TOOLS[@]}"; do
	if [[ $'\n'"$GTB_TEXT" == *$'\n'"build $t "* ]]; then pass "go-tools-build.sh builds $t"; else fail "go-tools-build.sh builds $t" "no 'build $t' line"; fi
	if [[ $'\n'"$FT_TEXT" == *$'\n'"fetch $t "* ]]; then fail "fetch-tools.sh does not fetch $t" "a 'fetch $t' line"; else pass "fetch-tools.sh does not fetch $t"; fi
done
if [[ "$DF_TEXT" == *actionlint_*.tar.gz* || "$DF_TEXT" == *gitleaks_*.tar.gz* ]]; then
	fail "no release tarball of actionlint or gitleaks in the Dockerfile"
else
	pass "no release tarball of actionlint or gitleaks in the Dockerfile"
fi

first_hash=--hash=sha256:48b70ecd719054fcb0d7e6f25a1fecc13607aac61d446e83f47d211b4ead0d61
bad_reqs "requirement without --hash" "argparse-addons==0.12.0 \\
    $first_hash" "argparse-addons==0.12.0" "argparse-addons" "--hash"
bad_reqs "requirement with >=" "asn1crypto==1.5.1" "asn1crypto>=1.5.1" "asn1crypto" "name==version"
bad_reqs "requirement with a short hash" "${first_hash}" "${first_hash%?}" "argparse-addons"
bad_reqs "duplicate requirement" "asn1crypto==1.5.1" "argparse-addons==0.12.0 \\
    $first_hash
asn1crypto==1.5.1" "duplicate requirement 'argparse-addons'"

pk_hash=--hash=sha256:81383611a09c1bc0b08b76e0fd5829d7c6824c65b27a6aee339da133f4233ea2
bad_build "build requirement without --hash" "packaging==26.4 \\
    $pk_hash" "packaging==26.4" "build." "line 6" "rule g" "packaging"
bad_build "duplicate build requirement" "setuptools-scm==9.2.2" "packaging==26.4 \\
    $pk_hash
setuptools-scm==9.2.2" "duplicate requirement 'packaging'" "rule g"
bad_build "shared pin with another version" "packaging==26.4" "packaging==26.2" \
	"rule h" "packaging" "26.2"
bad_build "shared pin with another hash set" "$pk_hash" "${pk_hash%?}0" "rule h" "packaging" "hash set"

# The checkout pin is read from the workflow, so a bump does not break these fixtures.
sha="" tag=""
if [[ $(<"$WFDIR/signatures.yml") =~ actions/checkout@([0-9a-f]{40})\ \#\ (v[^[:space:]]+) ]]; then
	sha=${BASH_REMATCH[1]} tag=${BASH_REMATCH[2]}
fi
[[ -n "$sha" ]] || { echo "pins_check_test: signatures.yml has no 'actions/checkout@<sha> # <tag>' pin" >&2; exit 1; }
co=actions/checkout@$sha
bad_wf "action pinned to a tag" signatures.yml "$co # $tag" "actions/checkout@v6" "signatures.yml" "rule i" "40-hex"
bad_wf "action commit in uppercase hex" signatures.yml "$co" "actions/checkout@${sha^^}" "rule i"
bad_wf "action without a tag comment" signatures.yml "$co # $tag" "$co" "rule i" "no '# <tag>' comment"
bad_wf "two workflows, two checkout commits" releasability.yml "$co" \
	"actions/checkout@0000000000000000000000000000000000000001" "rule i" "actions/checkout" "is pinned to"
# A workflow named *.yaml is read as a *.yml one is.
mkdir -p "$TMP_ROOT/wf.yaml"
printf 'steps:\n  - uses: actions/checkout@v6\n' >"$TMP_ROOT/wf.yaml/only.yaml"
run bash "$CHECK" "$PINS" "$REQS" "$BUILD" "$TMP_ROOT/wf.yaml"
check "action pinned to a tag in a .yaml workflow" 1 "only.yaml: line 2: rule i" "40-hex"

# gosec_pins <pins> <dockerfile>: gosec is pinned at 2.30.0 and golang.org/x/net
# at v0.64.0 or later, every gosec source pin is well formed, and the
# Dockerfile's gosec stage takes its ARG defaults from the pins and is the only
# source of the image's gosec binary. Each problem is printed.
DOCKERFILE=$ROOT/build/docker/devcontainer/Dockerfile
gosec_pins() {
	local bad=0 line want found df
	local -A p=()
	# Split at the first '=' by hand: read with IFS='=' drops an h1: sum's final '='.
	while IFS= read -r line; do
		[[ "${line%%=*}" =~ ^(ALPINE_VERSION|GO_VERSION|GO_DIGEST|GOSEC_[A-Z_]+)$ ]] && p[${line%%=*}]=${line#*=}
	done <"$1"
	[ "${p[GOSEC_VERSION]:-}" = 2.30.0 ] || { echo "GOSEC_VERSION is '${p[GOSEC_VERSION]:-}', not 2.30.0"; bad=1; }
	if [[ "${p[GOSEC_XNET_VERSION]:-}" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
		local maj=${BASH_REMATCH[1]} min=${BASH_REMATCH[2]}
		((10#$maj > 0 || 10#$min >= 64)) || { echo "GOSEC_XNET_VERSION ${p[GOSEC_XNET_VERSION]} is below v0.64.0"; bad=1; }
	else
		echo "GOSEC_XNET_VERSION '${p[GOSEC_XNET_VERSION]:-}' is not vMAJOR.MINOR.PATCH"; bad=1
	fi
	[[ "${p[GO_DIGEST]:-}" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "GO_DIGEST is not sha256:<64 hex>"; bad=1; }
	[[ "${p[GOSEC_COMMIT]:-}" =~ ^[0-9a-f]{40}$ ]] || { echo "GOSEC_COMMIT is not 40 hex"; bad=1; }
	[ "${p[GOSEC_REPO]:-}" = securego/gosec ] || { echo "GOSEC_REPO is not securego/gosec"; bad=1; }
	local s
	for s in GOSEC_SUM GOSEC_XNET_SUM; do
		[[ "${p[$s]:-}" =~ ^h1:[A-Za-z0-9+/]{43}=$ ]] || { echo "$s is not an h1: module sum"; bad=1; }
	done
	df=$(<"$2")
	for want in "ARG GO_IMAGE=golang:${p[GO_VERSION]:-}-alpine${p[ALPINE_VERSION]%.*}@${p[GO_DIGEST]:-}" \
		"FROM \${GO_IMAGE} AS gosec" "ARG GOSEC_VERSION=${p[GOSEC_VERSION]:-}" "ARG GOSEC_SUM=${p[GOSEC_SUM]:-}" \
		"ARG GOSEC_XNET_VERSION=${p[GOSEC_XNET_VERSION]:-}" "ARG GOSEC_XNET_SUM=${p[GOSEC_XNET_SUM]:-}" \
		"COPY --from=gosec /out/gosec /usr/local/bin/gosec"; do
		found=0
		while IFS= read -r line; do [ "$line" != "$want" ] || found=1; done <<<"$df"
		[ "$found" = 1 ] || { echo "the Dockerfile lacks '$want'"; bad=1; }
	done
	return "$bad"
}
# gosec_bad <name> <from> <to> <substring...>: gosec_pins on a pin-file copy.
gosec_bad() {
	local name=$1 from=$2 to=$3 f
	shift 3
	N=$((N + 1))
	f=$TMP_ROOT/gosec-pins.$N
	[[ "$PINS_TEXT" == *"$from"* ]] || { fail "$name" "fixture text '$from' not in the pin file"; return; }
	printf '%s\n' "${PINS_TEXT/"$from"/"$to"}" >"$f"
	run gosec_pins "$f" "$DOCKERFILE"
	check "$name" 1 "$@"
}
run gosec_pins "$PINS" "$DOCKERFILE"
check "gosec 2.30.0, x/net >= v0.64.0, Dockerfile stage matches the pins" 0
gosec_bad "x/net below the floor" "GOSEC_XNET_VERSION=v0.64.0" "GOSEC_XNET_VERSION=v0.63.0" "below v0.64.0"
gosec_bad "gosec 2.29.0" "GOSEC_VERSION=2.30.0" "GOSEC_VERSION=2.29.0" "not 2.30.0"
gosec_bad "gosec 2.31.0" "GOSEC_VERSION=2.30.0" "GOSEC_VERSION=2.31.0" "not 2.30.0"
gosec_bad "x/net without v" "GOSEC_XNET_VERSION=v0.64.0" "GOSEC_XNET_VERSION=0.64.0" "not vMAJOR.MINOR.PATCH"
gosec_bad "Go image digest short" "GO_DIGEST=sha256:116c" "GO_DIGEST=sha256:" "GO_DIGEST"
gosec_bad "gosec sum not h1" "GOSEC_SUM=h1:" "GOSEC_SUM=h2:" "GOSEC_SUM is not"
gosec_bad "pin moved without the Dockerfile" "GOSEC_XNET_SUM=h1:53if" "GOSEC_XNET_SUM=h1:X3if" \
	"lacks 'ARG GOSEC_XNET_SUM="
N=$((N + 1))
printf '%s\n' "${PINS_TEXT/GOSEC_XNET_VERSION=v0.64.0/GOSEC_XNET_VERSION=v0.100.0}" >"$TMP_ROOT/gosec-pins.$N"
run gosec_pins "$TMP_ROOT/gosec-pins.$N" "$DOCKERFILE"
# Only the Dockerfile mismatch is reported: the floor compares numbers, not text.
check "x/net v0.100.0 is above the floor" 1 "lacks 'ARG GOSEC_XNET_VERSION=v0.100.0'"
if [[ "$OUT" == *"below v0.64.0"* ]]; then
	fail "x/net v0.100.0 is not below the floor" "output: $OUT"
else
	pass "x/net v0.100.0 is not below the floor"
fi

# doc_names <file>: the update procedure names every PINNED_TOOLS tool and the
# files and targets an update touches; each missing one is printed.
DOC=$ROOT/docs/maintenance/dependency-updates.md
doc_names() {
	local w text missing=0 tools
	[ -f "$1" ] || { echo "no such file: $1"; return 1; }
	text=$(<"$1")
	tools=$(bash -c '. "$1"; echo "$PINNED_TOOLS,$SOURCE_TOOLS"' _ "$PINS")
	IFS=',' read -r -a want <<<"$tools,scripts/tool-pins.sh,scripts/go-tools-build.sh,scripts/ahab/requirements.txt,scripts/ahab/build-requirements.txt,make pins-check,make deps-check"
	for w in "${want[@]}"; do
		[[ "$text" == *"$w"* ]] || { echo "the procedure does not name $w"; missing=1; }
	done
	return "$missing"
}
run doc_names "$DOC"
check "update procedure names every tool, file and target" 0
if [ -f "$DOC" ]; then
	DOC_TEXT=$(<"$DOC")
	printf '%s\n' "${DOC_TEXT//TRIVY/}" >"$TMP_ROOT/doc.md"
	run doc_names "$TMP_ROOT/doc.md"
	check "procedure without TRIVY fails" 1 "does not name TRIVY"
fi

finish
