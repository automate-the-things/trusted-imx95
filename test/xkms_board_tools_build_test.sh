#!/usr/bin/env bash
# Tests of scripts/xkms/xkmsd-build.sh with a stub go and a local one-commit
# go-xkms repository (the helpers of test/xkms_board_tools_lib.sh).
# shellcheck source=test/xkms_board_tools_lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/xkms_board_tools_lib.sh"

# --- xkmsd-build.sh pins its toolchain and its environment -----------------------
# A stub go reports the release in $gobin/release and records the environment
# it is built in; the go-xkms repository is a local one-commit repository.
gobin=$tmp/gobin
mkdir -p "$gobin"
cat >"$gobin/go" <<EOF
#!/bin/bash
case \$1 in
version) echo "go version \$(cat "$gobin/release") linux/amd64" ;;
build)
	env | LC_ALL=C sort >>"$gobin/build.env"
	echo "\$*" >>"$gobin/build.args"
	find . -type f -not -path './.git/*' | LC_ALL=C sort >>"$gobin/build.files"
	# with the ui tag the stub embeds web/dist/index.html, unless $gobin/noembed
	ui=0
	[[ " \$* " != *" ui "* ]] || [ -e "$gobin/noembed" ] || ui=1
	while [ \$# -gt 0 ]; do case \$1 in -o)
		printf 'stub binary\n' >"\$2"
		[ "\$ui" = 0 ] || cat web/dist/index.html >>"\$2"
		# the nondet file makes the stub's output depend on its build cache, as a
		# nondeterministic toolchain's would
		[ ! -e "$gobin/nondet" ] || printf '%s\n' "\$GOCACHE" >>"\$2"
		# the gopathdet file makes it depend on its GOPATH instead
		[ ! -e "$gobin/gopathdet" ] || printf '%s\n' "\$GOPATH" >>"\$2"
		# a repro build fills its GOPATH as go's module download does: read-only
		case \$GOPATH in *-repro-[12])
			mkdir -p "\$GOPATH/pkg/mod/example.invalid/m@v1" "\$HOME/.config"
			chmod 0555 "\$GOPATH/pkg/mod/example.invalid/m@v1" "\$GOPATH/pkg/mod/example.invalid"
			;; esac
		# the fail2 file fails the second repro build
		case "\$GOCACHE" in *-repro-2) [ ! -e "$gobin/fail2" ] || exit 1 ;; esac
		pwd >>"$gobin/build.pwd"
		shift ;; esac; shift; done
	;;
env) printf 'linux\namd64\n' ;;
*) exit 2 ;;
esac
EOF
chmod +x "$gobin/go"
gx=$tmp/go-xkms
mkdir -p "$gx"
git -C "$gx" init -q
echo 0.1.0 >"$gx/VERSION"
mkdir -p "$gx/web/dist"
printf '<!doctype html>\n<html><head><title>xKMS Test Console</title></head></html>\n' >"$gx/web/dist/index.html"
git -C "$gx" add VERSION web/dist/index.html
GIT_AUTHOR_DATE=2026-01-02T03:04:05Z GIT_COMMITTER_DATE=2026-01-02T03:04:05Z \
	git -C "$gx" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
gxc=$(git -C "$gx" rev-parse HEAD)
BLD() { # BLD <log> <outdir> <go release> [VAR=value...]: build the fake commit with the stub go; set RC
	local log=$1 out=$2
	echo "$3" >"$gobin/release"
	shift 3
	: >"$gobin/build.env"
	: >"$gobin/build.files"
	: >"$gobin/build.args"
	set +e
	env "$@" PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$out" \
		"$here/scripts/xkms/xkmsd-build.sh" "$gxc" >"$log" 2>&1
	RC=$?
	set -e
}
pin=$(while read -r l; do case $l in go_pin=*) echo "${l#go_pin=}"; break ;; esac; done <"$here/scripts/xkms/xkmsd-build.sh")
ok "build: the script names one pinned release" [ -n "$pin" ]
BLD "$tmp/bld-old.log" "$tmp/bld-old" go1.0.1
ok "build: a go that is not the pinned release is refused" [ "$RC" != 0 ]
ok "build: the refusal names the pin and the go found" out_has "$tmp/bld-old.log" "pinned to $pin, found: go version go1.0.1"
ok "build: refused before any build ran" [ ! -s "$gobin/build.env" ]
ok "build: refused before anything was written" [ ! -e "$tmp/bld-old/$gxc" ]
BLD "$tmp/bld-1.log" "$tmp/bld-1" "$pin" GOFLAGS=-mod=mod GOEXPERIMENT=boringcrypto GOAMD64=v3 GOARM64=v9.0 CGO_ENABLED=1 GOTOOLCHAIN=auto
ok "build: the pinned release builds" [ "$RC" = 0 ]
ok "build: the build ran" [ -s "$gobin/build.env" ]
ok "build: the caller's GOFLAGS did not reach the build" out_lacks "$gobin/build.env" "mod=mod"
ok "build: the caller's GOEXPERIMENT did not reach the build" out_lacks "$gobin/build.env" "boringcrypto"
ok "build: GOFLAGS is empty" out_has "$gobin/build.env" $'\nGOFLAGS=\n'
ok "build: GOEXPERIMENT is empty" out_has "$gobin/build.env" $'\nGOEXPERIMENT=\n'
ok "build: GOTOOLCHAIN=local whatever the caller set" out_has "$gobin/build.env" "GOTOOLCHAIN=local"
ok "build: CGO_ENABLED=0 whatever the caller set" out_has "$gobin/build.env" "CGO_ENABLED=0"
ok "build: GOAMD64 is the default" out_has "$gobin/build.env" $'\nGOAMD64=v1\n'
ok "build: GOARM64 is the default" out_has "$gobin/build.env" $'\nGOARM64=v8.0\n'
ok "build: GOPATH is fixed, outside the source tree" out_has "$gobin/build.env" "GOPATH=$here/build/go-xkms/gopath"
ok "build: GOCACHE is fixed, outside the source tree" out_has "$gobin/build.env" "GOCACHE=$here/build/go-xkms/gocache"
ok "build: the manifest records the pin" out_has "$tmp/bld-1/$gxc/manifest.txt" "go-pinned: $pin"
ok "build: the manifest records GOTOOLCHAIN=local" out_has "$tmp/bld-1/$gxc/manifest.txt" "GOTOOLCHAIN=local"
ok "build: the manifest records the clean GOFLAGS" out_has "$tmp/bld-1/$gxc/manifest.txt" "GOFLAGS= GOEXPERIMENT="
ok "build: the manifest holds no host path" out_lacks "$tmp/bld-1/$gxc/manifest.txt" "$here"
BLD "$tmp/bld-2.log" "$tmp/bld-2" "$pin"
ok "build: a second build of the commit succeeds" [ "$RC" = 0 ]
# The records must carry the pin and the environment, not merely agree: two
# records that both lack them are identical too.
same_pinned_records() {
	local m1=$tmp/bld-1/$gxc/manifest.txt m2=$tmp/bld-2/$gxc/manifest.txt m
	for m in "$m1" "$m2"; do
		out_has "$m" "go-pinned: $pin" || { echo "$m: no go-pinned line"; return 1; }
		out_has "$m" "go-version: go version $pin " || { echo "$m: no go-version line"; return 1; }
		out_has "$m" "env: " || { echo "$m: no env line"; return 1; }
		out_has "$m" "GOTOOLCHAIN=local" || { echo "$m: no GOTOOLCHAIN=local"; return 1; }
		out_has "$m" "GOFLAGS= GOEXPERIMENT=" || { echo "$m: no clean GOFLAGS/GOEXPERIMENT"; return 1; }
	done
	cmp -s "$m1" "$m2"
}
ok "build: two builds of one commit give identical records that carry the pin and the environment" same_pinned_records
ok "build: the pinned build lists the files it was built from" out_has "$gobin/build.files" "./VERSION"
ok "build: the default build passes the ui tag" out_has "$gobin/build.args" " ui -ldflags"
ok "build: the manifest records the embedded console" out_has "$tmp/bld-2/$gxc/manifest.txt" "ui: web/dist embedded in xkmsd (<title>xKMS Test Console</title>)"
touch "$gobin/noembed"
BLD "$tmp/bld-noembed.log" "$tmp/bld-noembed" "$pin"
rm -f "$gobin/noembed"
ok "build: ui tag but no console in the binary is refused" [ "$RC" != 0 ]
ok "build: and the gap is named" out_has "$tmp/bld-noembed.log" "does not embed web/dist"
ok "build: and no binary is left" [ ! -e "$tmp/bld-noembed/$gxc/xkmsd" ]
gx2=$tmp/go-xkms-nodist
git init -q "$gx2"
echo 0.1.0 >"$gx2/VERSION"
git -C "$gx2" add VERSION
git -C "$gx2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
set +e
env PATH="$gobin:$PATH" XKMS_REPO="$gx2" XKMS_SRC="$tmp/gosrc2" XKMS_OUT="$tmp/bld-nodist" \
	"$here/scripts/xkms/xkmsd-build.sh" "$(git -C "$gx2" rev-parse HEAD)" >"$tmp/bld-nodist.log" 2>&1
RC=$?
set -e
ok "build: ui tag on a checkout without web/dist is refused" [ "$RC" != 0 ]
ok "build: and names the missing web/dist/index.html" out_has "$tmp/bld-nodist.log" "has no web/dist/index.html"
no_build_dirs() { # no build.* checkout is left next to the source cache
	local d
	for d in "$tmp"/build.*; do [ ! -e "$d" ] || return 1; done
}
ok "build: no temporary checkout is left behind" no_build_dirs
# The cached source directory holds a stray untracked .go file, an ignored
# one and a modified tracked file: none may reach the build or the record.
echo 'package evil' >"$tmp/gosrc/evil.go"
echo 'package ign' >"$tmp/gosrc/ign.go"
echo 'ign.go' >>"$tmp/gosrc/.git/info/exclude"
echo '9.9.9' >"$tmp/gosrc/VERSION"
BLD "$tmp/bld-3.log" "$tmp/bld-3" "$pin"
ok "build: a cache with stray files still builds, from the commit alone" [ "$RC" = 0 ]
ok "build: the build ran" [ -s "$gobin/build.files" ]
ok "build: the untracked .go file was not in the build tree" out_lacks "$gobin/build.files" "evil.go"
ok "build: the ignored .go file was not in the build tree" out_lacks "$gobin/build.files" "ign.go"
ok "build: the modified VERSION did not reach the record" cmp -s "$tmp/bld-2/$gxc/manifest.txt" "$tmp/bld-3/$gxc/manifest.txt"
ok "build: the record says the source was a fresh checkout" out_has "$tmp/bld-3/$gxc/manifest.txt" "source: fresh checkout of the commit"

# The version stamp: -X on the variables go-xkms defines, for both binaries.
gxs=${gxc:0:12}
XB_DRY() { # XB_DRY <log> [VAR=value...]: the build script's --dry-run on the fake repository; set RC
	local log=$1
	shift
	set +e
	env "$@" PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$tmp/dry-out" \
		"$here/scripts/xkms/xkmsd-build.sh" --dry-run "$gxc" >"$log" 2>&1
	RC=$?
	set -e
}
XB_DRY "$tmp/xb-dry.log"
ok "build dry-run: exits 0" [ "$RC" = 0 ]
ok "build dry-run: the default tags include ui" out_has "$tmp/xb-dry.log" "-tags 'codec_cbor codec_json codec_msgpack pkcs8 frost ui'"
ok "build dry-run: plans the web/dist embed check" out_has "$tmp/xb-dry.log" "plan: tags include ui:"
ok "build dry-run: the plan line names the version ldflags" out_has "$tmp/xb-dry.log" "plan: -ldflags '-w -X main.Version=<git describe --tags --always --abbrev=12 of the commit> -X main.GitCommit=<full commit sha> -X main.BuildDate=<commit date, UTC, RFC 3339>' on both binaries"
ok "build dry-run: no host client unless asked" out_lacks "$tmp/xb-dry.log" "host/xkmsctl"
XB_DRY "$tmp/xb-dry-host.log" XKMSCTL_HOST=1
ok "build dry-run: XKMSCTL_HOST=1 plans the host client" out_has "$tmp/xb-dry-host.log" "$tmp/dry-out/<commit>/host/xkmsctl"
ok "build dry-run: wrote nothing" [ ! -e "$tmp/dry-out" ]
BLD "$tmp/bld-bad.log" "$tmp/bld-bad" "$pin" XKMSCTL_HOST=yes
ok "build: XKMSCTL_HOST other than 0 or 1 is refused" [ "$RC" = 2 ]
BLD "$tmp/bld-4.log" "$tmp/bld-4" "$pin"
ok "build: ldflags stamp the full commit" out_has "$gobin/build.args" "-X main.GitCommit=$gxc"
ok "build: ldflags stamp the commit's own date" out_has "$gobin/build.args" "-X main.BuildDate=2026-01-02T03:04:05Z"
# the commit has no tag: describe falls back to the 12-character sha
ok "build: an untagged commit is versioned by its short sha" out_has "$gobin/build.args" "-X main.Version=$gxs "
ok "build: both binaries were stamped" [ "$(wc -l <"$gobin/build.args")" = 2 ]
ok "build: the manifest records the version ldflags" out_has "$tmp/bld-4/$gxc/manifest.txt" "-X main.GitCommit=$gxc -X main.BuildDate=2026-01-02T03:04:05Z"
git -C "$gx" -c user.name=t -c user.email=t@example.invalid -c tag.gpgsign=false tag -a -m rel v0.1.0 "$gxc"
BLD "$tmp/bld-5.log" "$tmp/bld-5" "$pin"
ok "build: a tagged commit is versioned by git describe" out_has "$gobin/build.args" "-X main.Version=v0.1.0 "
# the host client
ok "build: no host client by default" [ ! -e "$tmp/bld-5/$gxc/host" ]
ok "build: no host client in the default manifest" out_lacks "$tmp/bld-5/$gxc/manifest.txt" "host/xkmsctl"
BLD "$tmp/bld-6.log" "$tmp/bld-6" "$pin" XKMSCTL_HOST=1 GOOS=windows GOARCH=s390x
ok "build: XKMSCTL_HOST=1 builds" [ "$RC" = 0 ]
ok "build: the host xkmsctl is in host/" [ -s "$tmp/bld-6/$gxc/host/xkmsctl" ]
ok "build: three go builds ran" [ "$(wc -l <"$gobin/build.args")" = 3 ]
ok "build: the host client is built for the host's GOARCH" out_has "$gobin/build.env" $'\nGOARCH=amd64\n'
ok "build: the board binaries stay linux/arm64" out_has "$gobin/build.env" $'\nGOARCH=arm64\n'
ok "build: the caller's GOOS/GOARCH did not reach the build" out_lacks "$gobin/build.env" "s390x"
ok "build: the host client is still CGO-free" out_lacks "$gobin/build.env" "CGO_ENABLED=1"
ok "build: the host client carries the same stamp" [ "$(grep -c -- "-X main.GitCommit=$gxc" "$gobin/build.args")" = 3 ]
ok "build: the manifest records the host platform" out_has "$tmp/bld-6/$gxc/manifest.txt" "host-xkmsctl: GOOS/GOARCH linux/amd64, CGO_ENABLED=0"
ok "build: the manifest has the host client's sha256" out_has "$tmp/bld-6/$gxc/manifest.txt" "  host/xkmsctl"
ok "build: that sha256 is the file's" out_has "$tmp/bld-6/$gxc/manifest.txt" "sha256: $(sha256sum "$tmp/bld-6/$gxc/host/xkmsctl" | cut -d' ' -f1)  host/xkmsctl"
ok "build: the manifest still holds no host path" out_lacks "$tmp/bld-6/$gxc/manifest.txt" "$here"

# --- --repro: two builds of one commit, each in its own checkout and its own
# empty GOCACHE, and every binary compared byte for byte ----------------------
RP() { # RP <log> <outdir> <go release> [VAR=value...]: the --repro build of the fake commit; set RC
	local log=$1 out=$2
	echo "$3" >"$gobin/release"
	shift 3
	: >"$gobin/build.env"
	: >"$gobin/build.args"
	: >"$gobin/build.pwd"
	set +e
	env "$@" PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$out" \
		"$here/scripts/xkms/xkmsd-build.sh" --repro "$gxc" >"$log" 2>&1
	RC=$?
	set -e
}
two_checkouts() { # four builds (two binaries, two runs) in exactly two different directories
	test "$(wc -l <"$gobin/build.pwd")" = 4 -a "$(LC_ALL=C sort -u "$gobin/build.pwd" | wc -l)" = 2
}
RP "$tmp/rp-wrong.log" "$tmp/rp-wrong" go1.0.1
ok "repro: a go that is not the pinned release is refused" [ "$RC" != 0 ]
ok "repro: refused before any build ran" [ ! -s "$gobin/build.env" ]
RP "$tmp/rp-1.log" "$tmp/rp-1" "$pin"
ok "repro: two identical builds pass" [ "$RC" = 0 ]
ok "repro: the verdict says OK" out_has "$tmp/rp-1.log" "repro: OK: the two builds of $gxc are byte-identical"
ok "repro: two builds of two binaries ran" [ "$(wc -l <"$gobin/build.args")" = 4 ]
ok "repro: the builds ran in two different checkouts" two_checkouts
ok "repro: the first build has its own GOCACHE" out_has "$gobin/build.env" "GOCACHE=$here/build/go-xkms/gocache-repro-1"
ok "repro: the second build has its own GOCACHE" out_has "$gobin/build.env" "GOCACHE=$here/build/go-xkms/gocache-repro-2"
ok "repro: neither used the shared GOCACHE" out_lacks "$gobin/build.env" $'/go-xkms/gocache\n'
ok "repro: both runs wrote their binaries" test -s "$tmp/rp-1/repro-1/$gxc/xkmsd" -a -s "$tmp/rp-1/repro-2/$gxc/xkmsctl"
ok "repro: nothing was written to the plain output" [ ! -e "$tmp/rp-1/$gxc" ]
ok "repro: the build caches are removed" test ! -e "$here/build/go-xkms/gocache-repro-1" -a ! -e "$here/build/go-xkms/gocache-repro-2"
ok "repro: the first build has its own GOPATH" out_has "$gobin/build.env" $'\nGOPATH='"$here/build/go-xkms/gopath-repro-1"$'\n'
ok "repro: the second build has its own GOPATH" out_has "$gobin/build.env" $'\nGOPATH='"$here/build/go-xkms/gopath-repro-2"$'\n'
ok "repro: neither used the shared GOPATH" out_lacks "$gobin/build.env" $'/go-xkms/gopath\n'
ok "repro: the first build has its own Go home" out_has "$gobin/build.env" $'\nHOME='"$here/build/go-xkms/home-repro-1"$'\n'
ok "repro: the second build has its own Go home" out_has "$gobin/build.env" $'\nHOME='"$here/build/go-xkms/home-repro-2"$'\n'
ok "repro: neither used the shared Go home" out_lacks "$gobin/build.env" $'/go-xkms/home\n'
no_repro_dirs() { # none of the six per-run directories is left
	local d n
	for n in 1 2; do
		for d in gocache gopath home; do
			[ ! -e "$here/build/go-xkms/$d-repro-$n" ] || { echo "left: $d-repro-$n"; return 1; }
		done
	done
}
ok "repro: every per-run GOCACHE, GOPATH and home is removed, read-only module cache included" no_repro_dirs
# a stale per-run GOPATH from an interrupted run is removed before the build
mkdir -p "$here/build/go-xkms/gopath-repro-1/pkg/mod/stale"
chmod 0555 "$here/build/go-xkms/gopath-repro-1/pkg/mod/stale"
touch "$gobin/gopathdet"
RP "$tmp/rp-gp.log" "$tmp/rp-gp" "$pin"
rm -f "$gobin/gopathdet"
ok "repro: a build that depends on its GOPATH fails the run" [ "$RC" = 1 ]
ok "repro: and xkmsd is named as differing" out_has "$tmp/rp-gp.log" "repro: xkmsd DIFFERS sha256 "
ok "repro: and no OK verdict" out_lacks "$tmp/rp-gp.log" "repro: OK"
ok "repro: the per-run directories are removed after a differing run" no_repro_dirs
touch "$gobin/fail2"
RP "$tmp/rp-f2.log" "$tmp/rp-f2" "$pin"
rm -f "$gobin/fail2"
ok "repro: a failing second build fails the run" [ "$RC" = 1 ]
ok "repro: and says build 2 failed" out_has "$tmp/rp-f2.log" "repro: build 2 failed"
ok "repro: and no OK verdict" out_lacks "$tmp/rp-f2.log" "repro: OK"
ok "repro: the per-run directories are removed after a failed build" no_repro_dirs
rpsha=$(sha256sum "$tmp/rp-1/repro-1/$gxc/xkmsd" | cut -d' ' -f1)
ok "repro: the log carries both SHA-256 values of xkmsd" out_has "$tmp/rp-1.log" "repro: xkmsd identical sha256 $rpsha $rpsha"
ok "repro: no host client unless asked" out_lacks "$tmp/rp-1.log" "host/xkmsctl"
touch "$gobin/nondet"
RP "$tmp/rp-2.log" "$tmp/rp-2" "$pin" XKMSCTL_HOST=1
rm -f "$gobin/nondet"
ok "repro: builds that differ fail the run" [ "$RC" = 1 ]
ok "repro: xkmsd is named as differing" out_has "$tmp/rp-2.log" "repro: xkmsd DIFFERS sha256 "
ok "repro: xkmsctl is named as differing" out_has "$tmp/rp-2.log" "repro: xkmsctl DIFFERS sha256 "
ok "repro: the host client is compared too" out_has "$tmp/rp-2.log" "repro: host/xkmsctl DIFFERS sha256 "
ok "repro: the verdict says FAIL" out_has "$tmp/rp-2.log" "repro: FAIL: the two builds of $gxc are not byte-identical"
RP "$tmp/rp-3.log" "$tmp/rp-3" "$pin" XKMSCTL_HOST=1
ok "repro: identical builds with the host client pass" [ "$RC" = 0 ]
ok "repro: the host client's two SHA-256 values are printed" out_has "$tmp/rp-3.log" "repro: host/xkmsctl identical sha256 "
# a run that left a binary behind from an earlier (differing) run starts clean
echo stale >"$tmp/rp-3/repro-1/$gxc/stale-file"
RP "$tmp/rp-4.log" "$tmp/rp-3" "$pin"
ok "repro: an earlier run's output is removed before the builds" test "$RC" = 0 -a ! -e "$tmp/rp-3/repro-1/$gxc/stale-file" -a ! -e "$tmp/rp-3/repro-1/$gxc/host"
set +e
env PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$tmp/rp-dry" \
	"$here/scripts/xkms/xkmsd-build.sh" --repro --dry-run "$gxc" >"$tmp/rp-dry.log" 2>&1
RC=$?
set -e
ok "repro dry-run: exits 0" [ "$RC" = 0 ]
ok "repro dry-run: plans two builds and the byte comparison" out_has "$tmp/rp-dry.log" "plan: --repro: build the commit twice"
ok "repro dry-run: wrote nothing" [ ! -e "$tmp/rp-dry" ]
set +e
env XKMS_REPRO_RUN=3 PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$tmp/rp-bad" \
	"$here/scripts/xkms/xkmsd-build.sh" "$gxc" >"$tmp/rp-bad.log" 2>&1
RC=$?
set -e
ok "repro: XKMS_REPRO_RUN other than 1 or 2 is refused" [ "$RC" = 2 ]
ok "repro: a plain build has no repro build cache" [ ! -e "$here/build/go-xkms/gocache-repro-3" ]
BLD "$tmp/bld-plain.log" "$tmp/bld-plain" "$pin"
ok "repro: a plain build still uses the shared GOPATH" out_has "$gobin/build.env" $'\nGOPATH='"$here/build/go-xkms/gopath"$'\n'
ok "repro: a plain build still uses the shared Go home" out_has "$gobin/build.env" $'\nHOME='"$here/build/go-xkms/home"$'\n'

# --- a relative XKMS_OUT is taken from the directory the script was started in
mkdir -p "$tmp/rel-cwd"
cd "$tmp/rel-cwd"
BLD "$tmp/bld-rel.log" out/rel "$pin"
cd "$here"
ok "build: a relative XKMS_OUT builds" [ "$RC" = 0 ]
ok "build: a relative XKMS_OUT gets xkmsd under the starting directory" [ -s "$tmp/rel-cwd/out/rel/$gxc/xkmsd" ]
ok "build: a relative XKMS_OUT gets xkmsctl under the starting directory" [ -s "$tmp/rel-cwd/out/rel/$gxc/xkmsctl" ]
ok "build: a relative XKMS_OUT gets the manifest under the starting directory" [ -s "$tmp/rel-cwd/out/rel/$gxc/manifest.txt" ]
cd "$tmp/rel-cwd"
RP "$tmp/rp-rel.log" out/rp "$pin"
cd "$here"
ok "repro: a relative XKMS_OUT passes" [ "$RC" = 0 ]
ok "repro: a relative XKMS_OUT gets both runs under the starting directory" test -s "$tmp/rel-cwd/out/rp/repro-1/$gxc/xkmsd" -a -s "$tmp/rel-cwd/out/rp/repro-2/$gxc/xkmsd"
ok "repro: a relative XKMS_OUT gets both manifests" test -s "$tmp/rel-cwd/out/rp/repro-1/$gxc/manifest.txt" -a -s "$tmp/rel-cwd/out/rp/repro-2/$gxc/manifest.txt"
xbt_finish
