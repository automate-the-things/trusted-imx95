#!/usr/bin/env bash
# Build xkmsd (and the xkmsctl client) from go-xkms for the board:
# a static linux/arm64 binary, versioned by the go-xkms commit.
#
#   scripts/xkms/xkmsd-build.sh [--repro] [<go-xkms commit>]
#
# With no argument the tip of go-xkms main is used. The commit chosen is
# printed. Output: build/xkms/<commit>/{xkmsd,xkmsctl,manifest.txt}.
# go-xkms is only read: it is cloned into build/go-xkms/src (gitignored) as an
# object cache, and every build runs in a fresh checkout of the commit (a
# temporary directory next to it, removed at the end), refused unless clean.
#
# Environment:
#   XKMS_REPO   go-xkms git URL (default https://github.com/jeremyhahn/go-xkms)
#   XKMSD_TAGS  Go build tags (default: the codec, pkcs8 and frost tags of
#               go-xkms's own CGO-free build, and `ui`, which embeds the
#               committed web/dist console served at /ui/)
#   XKMS_OUT    output root (default build/xkms under the repository)
#   XKMSCTL_HOST  1: also build xkmsctl for the build host into
#               build/xkms/<commit>/host/xkmsctl (default 0)
set -euo pipefail

# The Go release this build is pinned to; any other `go version` is refused
# before anything is built. Source: the Go toolchain of the project's CI build
# image (the go1.27 line of the ci-template in .github/workflows/ci.yml) and
# the release list at https://go.dev/dl/. go-xkms's own go.mod `go` and
# `toolchain` lines were not available when this was pinned; GOTOOLCHAIN=local
# below keeps go.mod from swapping the toolchain for another one. Raising the
# pin is an edit of this line, reviewed like any other change.
go_pin=go1.27.4

usage() {
	cat <<'EOF'
usage: xkmsd-build.sh [--help] [--dry-run] [--repro] [<go-xkms commit>]

Build a static linux/arm64 xkmsd and xkmsctl at a go-xkms commit (default:
the tip of go-xkms main) into build/xkms/<commit>/ with a manifest.txt of
the commit, the pinned and actual Go version, the build environment, the
build flags and each binary's SHA-256.

The build is reproducible only with one toolchain: it is refused unless
`go version` is the pinned release (go_pin at the top of this script), and
it runs in a clean environment (no GOFLAGS, no GOEXPERIMENT, GOTOOLCHAIN=local,
default GOAMD64/GOARM64, CGO_ENABLED=0, a fixed GOPATH and GOCACHE outside
the source tree).

Both binaries are stamped with the go-xkms commit through -ldflags -X on the
variables go-xkms defines (main.Version = git describe --tags --always of the
commit, main.GitCommit = the full sha, main.BuildDate = the commit's own date,
UTC, RFC 3339), so `xkmsd --version` says which go-xkms it runs and the build
stays reproducible.

With XKMSCTL_HOST=1 an xkmsctl for the build host's own GOOS/GOARCH (still
CGO_ENABLED=0) is also built into build/xkms/<commit>/host/xkmsctl, with its
SHA-256 in the manifest. Off by default.

  --dry-run   print the plan; clone and build nothing
  --repro     build the one commit twice, each time in its own fresh checkout
              (a different directory) with its own empty GOCACHE, its own
              empty GOPATH (so its own module download cache) and its own
              Go home, all three removed before and after the build, into
              build/xkms/repro-1/<commit>/ and build/xkms/repro-2/<commit>/,
              and fail unless every binary is byte-identical between the two.
              Prints each binary's two SHA-256 values.
EOF
}

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
repo=${XKMS_REPO:-https://github.com/jeremyhahn/go-xkms}
tags=${XKMSD_TAGS:-codec_cbor codec_json codec_msgpack pkcs8 frost ui}
# go-xkms web/embed.go is `//go:build ui`: without the tag xkmsd answers 404
# on /ui/. With it, the build refuses unless the console is really embedded.
ui=0
case " $tags " in *" ui "*) ui=1 ;; esac
outroot=${XKMS_OUT:-$root/build/xkms}
# The build later runs from its own checkout: a relative XKMS_OUT is taken
# from the directory the script was started in, before any cd.
case $outroot in /*) ;; *) outroot=$PWD/$outroot ;; esac
src=${XKMS_SRC:-$root/build/go-xkms/src}

# Every variable that changes the output is set here, and go runs under
# `env -i` with only these (plus PATH, HOME and the proxy/CA variables the
# module download needs), so nothing from the caller's shell or the user's
# `go env -w` file reaches the build. GOPATH and GOCACHE are fixed and outside
# the source tree. The values are recorded in the manifest, with the two paths
# relative to the repository.
gobase_rel=build/go-xkms
# XKMS_REPRO_RUN is set by --repro for the two builds it runs: each gets its own
# empty build cache, its own empty GOPATH (so its own module download cache)
# and its own Go home, so the second build cannot reuse anything of the first.
gocache_rel=gocache
gopath_rel=gopath
home_rel=home
case ${XKMS_REPRO_RUN:-} in
"") ;;
1 | 2)
	gocache_rel=gocache-repro-$XKMS_REPRO_RUN
	gopath_rel=gopath-repro-$XKMS_REPRO_RUN
	home_rel=home-repro-$XKMS_REPRO_RUN
	;;
*)
	echo "xkmsd-build: XKMS_REPRO_RUN is set by --repro only, 1 or 2" >&2
	exit 2
	;;
esac
buildenv=(
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64
	GOAMD64=v1 GOARM64=v8.0
	GOFLAGS= GOEXPERIMENT= GODEBUG= GOFIPS140=off
	GOTOOLCHAIN=local GOWORK=off GOENV=off
	"GOPROXY=https://proxy.golang.org,direct" GOSUMDB=sum.golang.org
	GOPATH="$root/$gobase_rel/$gopath_rel" GOCACHE="$root/$gobase_rel/$gocache_rel"
)
buildenv_record=$(printf '%s ' "${buildenv[@]}")
buildenv_record=${buildenv_record//"$root/"/}
passenv=()
for v in HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy SSL_CERT_FILE SSL_CERT_DIR; do
	[ -z "${!v:-}" ] || passenv+=("$v=${!v}")
done
# cleango <go args>: go in the clean environment
cleango() {
	env -i PATH="$PATH" HOME="$root/$gobase_rel/$home_rel" ${passenv[@]+"${passenv[@]}"} "${buildenv[@]}" go "$@"
}
# cleango_host <goos> <goarch> <go args>: the same, for another target (a
# later NAME=value of env wins over the arm64 one in buildenv)
cleango_host() {
	local os=$1 arch=$2
	shift 2
	env -i PATH="$PATH" HOME="$root/$gobase_rel/$home_rel" ${passenv[@]+"${passenv[@]}"} "${buildenv[@]}" \
		GOOS="$os" GOARCH="$arch" go "$@"
}

dry=0
repro=0
want=""
hostctl=${XKMSCTL_HOST:-0}
case $hostctl in 0 | 1) ;; *)
	echo "xkmsd-build: XKMSCTL_HOST must be 0 or 1, not '$hostctl'" >&2
	exit 2
	;;
esac
while [ $# -gt 0 ]; do
	case $1 in
	-h | --help)
		usage
		exit 0
		;;
	--dry-run) dry=1 ;;
	--repro) repro=1 ;;
	-*)
		echo "xkmsd-build: unknown option $1" >&2
		exit 2
		;;
	*) want=$1 ;;
	esac
	shift
done

if [ -z "$want" ]; then
	want=$(git ls-remote "$repo" refs/heads/main | cut -f1)
	[ -n "$want" ] || {
		echo "xkmsd-build: cannot resolve main of $repo" >&2
		exit 1
	}
	echo "xkmsd-build: go-xkms main resolves to $want"
fi

if [ "$dry" = 1 ]; then
	echo "plan: clone $repo into $src (object cache), build in a fresh checkout of $want, refused unless git status --ignored is empty"
	echo "plan: refuse to build unless go version is $go_pin"
	echo "plan: env -i $buildenv_record go build -trimpath -buildvcs=false -tags '$tags' ./cmd/xkmsd ./cmd/xkmsctl"
	echo "plan: -ldflags '-w -X main.Version=<git describe --tags --always --abbrev=12 of the commit> -X main.GitCommit=<full commit sha> -X main.BuildDate=<commit date, UTC, RFC 3339>' on both binaries"
	if [ "$ui" = 1 ]; then
		echo "plan: tags include ui: refuse unless the checkout has web/dist/index.html, and unless the built xkmsd embeds its <title>"
	fi
	echo "plan: write $outroot/<commit>/{xkmsd,xkmsctl,manifest.txt}"
	if [ "$hostctl" = 1 ]; then
		echo "plan: XKMSCTL_HOST=1: also build xkmsctl for the build host's own GOOS/GOARCH (CGO_ENABLED=0, same flags) into $outroot/<commit>/host/xkmsctl"
	fi
	if [ "$repro" = 1 ]; then
		echo "plan: --repro: build the commit twice, each in its own fresh checkout with its own empty GOCACHE, GOPATH and Go home (removed before and after), into $outroot/repro-1/<commit> and $outroot/repro-2/<commit>; fail unless every binary is byte-identical between the two"
	fi
	exit 0
fi

# Refuse any other toolchain before the clone and before anything is built.
# The check runs in the build environment, so GOTOOLCHAIN=local decides which
# go answers.
goversion=$(cleango version 2>&1) || {
	echo "xkmsd-build: go does not run: $goversion" >&2
	exit 1
}
case $goversion in
"go version $go_pin "*) ;;
*)
	echo "xkmsd-build: refusing to build: pinned to $go_pin, found: $goversion" >&2
	exit 1
	;;
esac

mkdir -p "$(dirname "$src")"
if [ ! -d "$src/.git" ]; then
	git clone -q "$repo" "$src"
fi
git -C "$src" fetch -q origin
commit=$(git -C "$src" rev-parse --verify -q "$want^{commit}" || git -C "$src" rev-parse --verify -q "origin/$want^{commit}") || {
	echo "xkmsd-build: $want is not a commit of $repo" >&2
	exit 1
}
# --repro: this script again, twice, on the one resolved commit (not a ref that
# could move between the runs). Each run makes its own fresh checkout in a
# different directory and uses its own empty GOCACHE, GOPATH (with the module
# download cache in it) and Go home (XKMS_REPRO_RUN), so only the commit, the
# toolchain and the environment are shared. A binary that differs, or is
# missing from either run, fails the whole run.
# rm_repro_dirs <n>: remove the three per-run directories of build <n>. Go
# writes its module download cache read-only, so make it writable first.
rm_repro_dirs() {
	local d
	for d in gocache gopath home; do
		d=$root/$gobase_rel/$d-repro-$1
		[ -e "$d" ] || continue
		chmod -R u+w "$d" 2>/dev/null || true
		rm -rf "$d"
	done
}
if [ "$repro" = 1 ]; then
	echo "xkmsd-build: repro: go-xkms $commit with $go_pin, two builds"
	for n in 1 2; do
		rm -rf "$outroot/repro-$n"
		rm_repro_dirs "$n"
		echo "xkmsd-build: repro: build $n of 2 into $outroot/repro-$n/$commit"
		XKMS_OUT="$outroot/repro-$n" XKMS_REPRO_RUN=$n XKMS_SRC="$src" XKMS_REPO="$repo" \
			"${BASH_SOURCE[0]}" "$commit" || {
			echo "xkmsd-build: repro: build $n failed" >&2
			rm_repro_dirs "$n"
			exit 1
		}
		rm_repro_dirs "$n"
	done
	files=(xkmsd xkmsctl)
	[ "$hostctl" = 0 ] || files+=(host/xkmsctl)
	differ=0
	for f in "${files[@]}"; do
		a=$outroot/repro-1/$commit/$f
		b=$outroot/repro-2/$commit/$f
		if [ ! -f "$a" ] || [ ! -f "$b" ]; then
			echo "xkmsd-build: repro: $f MISSING from a run"
			differ=1
			continue
		fi
		ha=$(sha256sum "$a" | cut -d' ' -f1)
		hb=$(sha256sum "$b" | cut -d' ' -f1)
		if [ "$ha" = "$hb" ] && cmp -s "$a" "$b"; then
			echo "xkmsd-build: repro: $f identical sha256 $ha $hb"
		else
			echo "xkmsd-build: repro: $f DIFFERS sha256 $ha $hb"
			differ=1
		fi
	done
	if [ "$differ" != 0 ]; then
		echo "xkmsd-build: repro: FAIL: the two builds of $commit are not byte-identical" >&2
		exit 1
	fi
	echo "xkmsd-build: repro: OK: the two builds of $commit are byte-identical"
	exit 0
fi
echo "xkmsd-build: building go-xkms $commit"

# The cached clone is only an object store. A `checkout --force` there leaves
# untracked and ignored files in place, and a stray .go file would be compiled
# into a binary whose manifest names only the commit. So build in a fresh
# directory that holds exactly the commit, and refuse unless git sees it clean,
# ignored files included.
work=$(mktemp -d "$(dirname "$src")/build.XXXXXX")
trap 'rm -rf "$work"' EXIT
git -C "$work" init -q
git -C "$work" fetch -q --no-tags "$src" '+refs/*:refs/src/*'
git -C "$work" fetch -q --no-tags "$src" '+refs/tags/*:refs/tags/*'
git -C "$work" -c advice.detachedHead=false checkout -q --detach "$commit"
[ "$(git -C "$work" rev-parse HEAD)" = "$commit" ] || {
	echo "xkmsd-build: the fresh checkout is not at $commit" >&2
	exit 1
}
dirty=$(git -C "$work" status --porcelain --ignored)
[ -z "$dirty" ] || {
	echo "xkmsd-build: refusing to build: the source tree is not exactly the commit:" >&2
	printf '%s\n' "$dirty" >&2
	exit 1
}

# Version is git describe of the commit (the tags came with the fetch above);
# --abbrev=12 fixes the length, which would otherwise depend on the object count.
version=$(git -C "$work" describe --tags --always --abbrev=12 HEAD)
# The commit date, not the wall clock, so a rebuild is byte-identical.
bdate=$(TZ=UTC git -C "$work" show -s --format=%cd --date=format-local:%Y-%m-%dT%H:%M:%SZ HEAD)
# -w drops DWARF; no -s, so the symbol table stays and
# scripts/xkmsd-build-check.py can bind the -X stamps to their variables.
ldflags="-w -X main.Version=$version -X main.GitCommit=$commit -X main.BuildDate=$bdate"

# The `ui` tag embeds web/dist; a checkout without it cannot serve /ui/.
uititle=""
if [ "$ui" = 1 ]; then
	[ -f "$work/web/dist/index.html" ] || {
		echo "xkmsd-build: refusing to build: tags include ui but go-xkms $commit has no web/dist/index.html (the console the ui tag embeds)" >&2
		exit 1
	}
	uititle=$(tr -d '\r\n' <"$work/web/dist/index.html")
	if [[ $uititle =~ \<title\>[^\<]*\</title\> ]]; then
		uititle=${BASH_REMATCH[0]}
	else
		echo "xkmsd-build: refusing to build: go-xkms $commit web/dist/index.html has no <title>" >&2
		exit 1
	fi
fi

out=$outroot/$commit
mkdir -p "$out" "$root/$gobase_rel/$home_rel" "$root/$gobase_rel/$gopath_rel" "$root/$gobase_rel/$gocache_rel"
for b in xkmsd xkmsctl; do
	(
		cd "$work"
		cleango build -trimpath -buildvcs=false -tags "$tags" \
			-ldflags "$ldflags" -o "$out/$b" "./cmd/$b"
	)
done
if [ "$ui" = 1 ] && ! grep -qaF -- "$uititle" "$out/xkmsd"; then
	echo "xkmsd-build: refusing: tags include ui but the built xkmsd does not embed web/dist (no $uititle in the binary)" >&2
	rm -f "$out/xkmsd" "$out/xkmsctl" "$out/manifest.txt"
	exit 1
fi

# The host client, for the burn-in driver: the same source, flags and
# stamp, built for the build host's own GOOS/GOARCH, still without cgo.
hostplat=""
shas=(xkmsd xkmsctl)
rm -rf "$out/host"
if [ "$hostctl" = 1 ]; then
	hostplat=$(cleango env GOHOSTOS GOHOSTARCH | tr '\n' '/')
	hostplat=${hostplat%/}
	mkdir -p "$out/host"
	(
		cd "$work"
		cleango_host "${hostplat%/*}" "${hostplat#*/}" build -trimpath -buildvcs=false -tags "$tags" \
			-ldflags "$ldflags" -o "$out/host/xkmsctl" ./cmd/xkmsctl
	)
	shas+=(host/xkmsctl)
fi

{
	echo "go-xkms-commit: $commit"
	echo "version: $version"
	echo "build-date: $bdate"
	echo "source: fresh checkout of the commit, git status --ignored empty"
	echo "go-pinned: $go_pin"
	echo "go-version: $goversion"
	echo "env: $buildenv_record"
	echo "flags: -trimpath -buildvcs=false -tags '$tags' -ldflags '$ldflags'"
	[ "$ui" = 0 ] || echo "ui: web/dist embedded in xkmsd ($uititle), served at /ui/"
	[ -z "$hostplat" ] || echo "host-xkmsctl: GOOS/GOARCH $hostplat, CGO_ENABLED=0, same flags and ldflags"
	(cd "$out" && sha256sum "${shas[@]}" | while read -r h f; do echo "sha256: $h  $f"; done)
} >"$out/manifest.txt"

echo "xkmsd-build: output $out"
echo "xkmsd-build: $(grep '^sha256: .* xkmsd$' "$out/manifest.txt")"
