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
	# as go-xkms does, the stub embeds web/dist/index.html unless the tag noui is
	# set; $gobin/noembed leaves it out and $gobin/embed puts it in whatever the tags
	ui=1
	[[ " \$* " != *" noui "* ]] || ui=0
	[ ! -e "$gobin/noembed" ] || ui=0
	[ ! -e "$gobin/embed" ] || ui=1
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
		# the failbuild file fails every build after it wrote its output
		[ ! -e "$gobin/failbuild" ] || exit 1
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
pins=$here/scripts/tool-pins.sh
pin=go$(sed -n 's/^GO_VERSION=//p' "$pins")
core='codec_cbor codec_json codec_msgpack pkcs8 frost qrdb_vlog'
printf 'module example.invalid/go-xkms\n\ngo %s\n\ntoolchain %s\n' "${pin#go}" "$pin" >"$gx/go.mod"
printf 'OTHER := x\nCORE_TAGS := %s\n\nall:\n\ttouch "%s/make-ran"\n' "$core" "$tmp" >"$gx/Makefile"
mkdir -p "$gx/web/dist"
printf '<!doctype html>\n<html><head><title>xKMS Test Console</title></head></html>\n' >"$gx/web/dist/index.html"
git -C "$gx" add VERSION go.mod Makefile web/dist/index.html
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
ok "build: tool-pins.sh names one Go release" [ -n "${pin#go}" ]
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
ok "build: the default build passes the core tags and webui" out_has "$gobin/build.args" "-tags $core webui -ldflags"
ok "build: the manifest records the embedded console" out_has "$tmp/bld-2/$gxc/manifest.txt" "ui: web/dist embedded in xkmsd (<title>xKMS Test Console</title>)"
touch "$gobin/noembed"
BLD "$tmp/bld-noembed.log" "$tmp/bld-noembed" "$pin"
rm -f "$gobin/noembed"
ok "build: webui but no console in the binary is refused" [ "$RC" != 0 ]
ok "build: and the gap is named" out_has "$tmp/bld-noembed.log" "does not embed web/dist"
ok "build: and no binary is left" [ ! -e "$tmp/bld-noembed/$gxc/xkmsd" ]
gx2=$tmp/go-xkms-nodist
git init -q "$gx2"
echo 0.1.0 >"$gx2/VERSION"
cp "$gx/go.mod" "$gx/Makefile" "$gx2/"
git -C "$gx2" add VERSION go.mod Makefile
git -C "$gx2" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init
set +e
env PATH="$gobin:$PATH" XKMS_REPO="$gx2" XKMS_SRC="$tmp/gosrc2" XKMS_OUT="$tmp/bld-nodist" \
	"$here/scripts/xkms/xkmsd-build.sh" "$(git -C "$gx2" rev-parse HEAD)" >"$tmp/bld-nodist.log" 2>&1
RC=$?
set -e
ok "build: webui on a checkout without web/dist is refused" [ "$RC" != 0 ]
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
ok "build dry-run: the default tags are the core tags and webui" out_has "$tmp/xb-dry.log" "-tags '$core webui'"
ok "build dry-run: plans the web/dist embed check" out_has "$tmp/xb-dry.log" "plan: tags include webui: refuse unless the built xkmsd embeds"
ok "build dry-run: names the pin and its owner" out_has "$tmp/xb-dry.log" "unless go version is $pin (GO_VERSION of scripts/tool-pins.sh)"
ok "build dry-run: plans the core tag check" out_has "$tmp/xb-dry.log" "CORE_TAGS := line"
XB_DRY "$tmp/xb-dry-headless.log" XKMSD_TAGS="$core"
ok "build dry-run: without webui the plan is headless, with noui" out_has "$tmp/xb-dry-headless.log" "-tags '$core noui'"
ok "build dry-run: the headless plan refuses an embedded console" out_has "$tmp/xb-dry-headless.log" "plan: tags do not include webui, headless: refuse if"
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

# --- one --repro run at a time in a clone ----------------------------------------
repro_lock=$here/build/go-xkms/repro.lock
mkdir -p "$tmp/rp-lock/repro-1"
echo marker >"$tmp/rp-lock/repro-1/marker"
exec 8>>"$repro_lock"
ok "repro lock: the test holds the lock" flock -n 8
RP "$tmp/rp-lock.log" "$tmp/rp-lock" "$pin"
ok "repro lock: a second run is refused" [ "$RC" = 1 ]
ok "repro lock: the refusal names the active run" out_has "$tmp/rp-lock.log" "another --repro run of this clone is active"
ok "repro lock: no build ran" [ ! -s "$gobin/build.args" ]
ok "repro lock: nothing was removed" [ -s "$tmp/rp-lock/repro-1/marker" ]
set +e
env PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$tmp/rp-lock" \
	"$here/scripts/xkms/xkmsd-build.sh" --repro --dry-run "$gxc" >"$tmp/rp-lock-dry.log" 2>&1
RC=$?
set -e
ok "repro lock: --dry-run takes no lock" [ "$RC" = 0 ]
exec 8>&-
RP "$tmp/rp-lock2.log" "$tmp/rp-lock" "$pin"
ok "repro lock: a run passes after the lock is released" [ "$RC" = 0 ]
ok "repro lock: the lock file stays" [ -e "$repro_lock" ]
ok "repro lock: no per-run directory is left" no_repro_dirs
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

# --- the console follows the tag webui, in both directions -----------------------
BLD "$tmp/bld-hl.log" "$tmp/bld-hl" "$pin" XKMSD_TAGS="$core"
ok "headless: a build without webui passes" [ "$RC" = 0 ]
ok "headless: noui is added to the tags" out_has "$gobin/build.args" "-tags $core noui -ldflags"
ok "headless: the manifest says ui: none" out_has "$tmp/bld-hl/$gxc/manifest.txt" $'\nui: none\n'
ok "headless: the manifest records the tags of the build" out_has "$tmp/bld-hl/$gxc/manifest.txt" "-tags '$core noui'"
BLD "$tmp/bld-hl2.log" "$tmp/bld-hl2" "$pin" XKMSD_TAGS="$core noui"
ok "headless: a noui of the caller is not added twice" out_has "$gobin/build.args" "-tags $core noui -ldflags"
BLD "$tmp/bld-hle0.log" "$tmp/bld-hle" "$pin" XKMSD_TAGS="$core" XKMSCTL_HOST=1
ok "headless: a build with the host client comes before the wrong console" test "$RC" = 0 -a -s "$tmp/bld-hle/$gxc/host/xkmsctl"
touch "$gobin/embed"
BLD "$tmp/bld-hle.log" "$tmp/bld-hle" "$pin" XKMSD_TAGS="$core"
rm -f "$gobin/embed"
ok "headless: a binary that embeds the console is refused" [ "$RC" != 0 ]
ok "headless: and the console is named" out_has "$tmp/bld-hle.log" "tags do not include webui but the built xkmsd embeds web/dist (<title>xKMS Test Console</title>"
ok "headless: and no binary is left" [ ! -e "$tmp/bld-hle/$gxc/xkmsd" ]
for f in host xkmsctl manifest.txt; do
	ok "headless: a wrong console leaves no $f of the earlier build" [ ! -e "$tmp/bld-hle/$gxc/$f" ]
done
BLD "$tmp/bld-hls0.log" "$tmp/bld-hls" "$pin" XKMSD_TAGS="$core" XKMSCTL_HOST=1
ok "headless: a build with the host client comes before the failed scan" test "$RC" = 0 -a -s "$tmp/bld-hls/$gxc/host/xkmsctl"
# a grep that cannot read the built xkmsd: the console is neither present nor absent
realgrep=$(command -v grep)
cat >"$gobin/grep" <<EOF
#!/bin/bash
for a; do case \$a in */xkmsd) exit 2 ;; esac; done
exec "$realgrep" "\$@"
EOF
chmod +x "$gobin/grep"
BLD "$tmp/bld-hls.log" "$tmp/bld-hls" "$pin" XKMSD_TAGS="$core"
rm -f "${gobin:?}/grep"
ok "headless: a console scan that fails refuses the build" [ "$RC" != 0 ]
ok "headless: and the failed scan is named" out_has "$tmp/bld-hls.log" "the scan of the built xkmsd for the console (<title>xKMS Test Console</title>) failed (grep exit 2)"
for f in host xkmsd xkmsctl manifest.txt; do
	ok "headless: a failed scan leaves no $f" [ ! -e "$tmp/bld-hls/$gxc/$f" ]
done

# --- a build that stops leaves no manifest of an earlier build -------------------
BLD "$tmp/bld-rmh0.log" "$tmp/bld-rmh" "$pin" XKMSCTL_HOST=1
ok "stopped: a build with the host client comes before the failed removal" test "$RC" = 0 -a -s "$tmp/bld-rmh/$gxc/manifest.txt" -a -s "$tmp/bld-rmh/$gxc/host/xkmsctl"
# an rm that cannot remove host/, for root too
realrm=$(command -v rm)
cat >"$gobin/rm" <<EOF
#!/bin/bash
for a; do case \$a in */host) exit 1 ;; esac; done
exec "$realrm" "\$@"
EOF
chmod +x "$gobin/rm"
BLD "$tmp/bld-rmh.log" "$tmp/bld-rmh" "$pin"
"$realrm" -f "${gobin:?}/rm"
ok "stopped: a failed removal of host/ stops the build" [ "$RC" != 0 ]
ok "stopped: and no go build ran" [ ! -s "$gobin/build.args" ]
ok "stopped: and no manifest of the earlier build is left" [ ! -e "$tmp/bld-rmh/$gxc/manifest.txt" ]
BLD "$tmp/bld-gof0.log" "$tmp/bld-gof" "$pin" XKMSCTL_HOST=1
ok "stopped: a build with the host client comes before the failed go build" test "$RC" = 0 -a -s "$tmp/bld-gof/$gxc/manifest.txt" -a -s "$tmp/bld-gof/$gxc/host/xkmsctl"
touch "$gobin/failbuild"
BLD "$tmp/bld-gof.log" "$tmp/bld-gof" "$pin"
rm -f "${gobin:?}/failbuild"
ok "stopped: a failed go build stops the build" test "$RC" != 0 -a -s "$gobin/build.args"
for f in manifest.txt host xkmsctl; do
	ok "stopped: a failed go build leaves no $f of the earlier build" [ ! -e "$tmp/bld-gof/$gxc/$f" ]
done
RP "$tmp/rp-hl.log" "$tmp/rp-hl" "$pin" XKMSD_TAGS="$core"
ok "headless: --repro passes" [ "$RC" = 0 ]
ok "headless: --repro writes ui: none in both manifests" test "$(grep -cx 'ui: none' "$tmp/rp-hl/repro-1/$gxc/manifest.txt")$(grep -cx 'ui: none' "$tmp/rp-hl/repro-2/$gxc/manifest.txt")" = 11

# --- go.mod and the core tags are judged before the build ------------------------
# COMMIT <file> <text>: a go-xkms commit whose <file> holds <text>, or without
# <file> when <text> is empty; the commit is in $gxc until the next one.
gxgood=$gxc
COMMIT() {
	git -C "$gx" checkout -q --detach "$gxgood"
	if [ -n "$2" ]; then
		printf '%s\n' "$2" >"$gx/$1"
		git -C "$gx" add "$1"
	else
		git -C "$gx" rm -q "$1"
	fi
	git -C "$gx" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m "$1"
	git -C "$gx" branch -f case HEAD
	gxc=$(git -C "$gx" rev-parse HEAD)
}
REFUSED() { # REFUSED <case> <reason> [VAR=value...]: $gxc is refused with <reason>, and nothing is built
	local name=$1 reason=$2
	shift 2
	BLD "$tmp/ref.log" "$tmp/ref" "$pin" "$@"
	ok "refused: $name" [ "$RC" = 1 ]
	ok "refused: $name: the reason" out_has "$tmp/ref.log" "$reason"
	ok "refused: $name: before any build" [ ! -s "$gobin/build.args" ]
}
BUILDS() { # BUILDS <case>: $gxc builds
	BLD "$tmp/acc.log" "$tmp/acc" "$pin"
	ok "accepted: $1" [ "$RC" = 0 ]
}
IFS=. read -r major minor patch <<<"${pin#go}"
for newer in "$major.$minor.$((patch + 1))" "$major.$((minor + 1))" "$major.$((minor + 1))rc1" "$((major + 1)).0.0" "$major.${minor}0.0"; do
	COMMIT go.mod "go $newer"
	REFUSED "go $newer in go.mod" "asks for go$newer, newer than the pinned $pin"
done
COMMIT go.mod "go $major.$minor
toolchain go$major.$minor.$((patch + 1))"
REFUSED "a newer toolchain line" "the toolchain line of go.mod of go-xkms $gxc asks for go$major.$minor.$((patch + 1)), newer than the pinned $pin"
RP "$tmp/ref-rp.log" "$tmp/ref-rp" "$pin"
ok "refused: --repro refuses a newer toolchain line too" [ "$RC" = 1 ]
ok "refused: --repro: before any build" [ ! -s "$gobin/build.args" ]
# 9 is less than any two-digit minor release only when compared as a number
for older in "go $major.9.9" "go $major.${minor}rc1" "	go	$major.$minor // comment
toolchain default" "go $major.$minor
toolchain $pin-custom"; do
	COMMIT go.mod "$older"
	BUILDS "go.mod with ${older//$'\n'/, }"
done
COMMIT go.mod "go next"
REFUSED "a go line that is no release" "names no Go release: 'next'"
COMMIT go.mod "module example.invalid/go-xkms"
REFUSED "a go.mod without a go line" "has no go line"
COMMIT go.mod ""
REFUSED "a commit without go.mod" "has no go.mod"

gxc=$gxgood
REFUSED "a core tag missing from XKMSD_TAGS" "XKMSD_TAGS lacks core tags of go-xkms $gxc: qrdb_vlog" XKMSD_TAGS="${core% *} webui"
REFUSED "a core tag that is only part of another" "lacks core tags of go-xkms $gxc: frost" XKMSD_TAGS="${core/frost/frosty} webui"
COMMIT Makefile "CORE_TAGS := $core new_core"
REFUSED "a core tag the default set does not hold" "lacks core tags of go-xkms $gxc: new_core"
COMMIT Makefile "all:"
REFUSED "a Makefile without the line" "the Makefile of go-xkms $gxc has no CORE_TAGS := line"
COMMIT Makefile "CORE_TAGS = $core"
REFUSED "a CORE_TAGS line that is not :=" "has no CORE_TAGS := line"
COMMIT Makefile ""
REFUSED "a commit without a Makefile" "has no CORE_TAGS := line"
COMMIT Makefile "CORE_TAGS := $core
CORE_TAGS += more"
REFUSED "a second CORE_TAGS line" "sets CORE_TAGS more than once"
for odd in "frost \$(MORE)" "frost \\" "frost # note" ""; do
	COMMIT Makefile "CORE_TAGS := $odd"
	REFUSED "CORE_TAGS := $odd" "is not plain words"
done
gxc=$gxgood
ok "build: make was never run" [ ! -e "$tmp/make-ran" ]

# --- the pin is the one of tool-pins.sh: a tree with another pin builds with it ---
pt=$tmp/pintree
mkdir -p "$pt/scripts/xkms"
cp "$here/scripts/xkms/xkmsd-build.sh" "$pt/scripts/xkms/"
PINTREE() { # PINTREE <GO_VERSION> <go release>: the build in a tree with that pin; set RC
	sed "s/^GO_VERSION=.*/GO_VERSION=$1/" "$pins" >"$pt/scripts/tool-pins.sh"
	echo "$2" >"$gobin/release"
	set +e
	env PATH="$gobin:$PATH" XKMS_REPO="$gx" XKMS_SRC="$tmp/gosrc" XKMS_OUT="$tmp/pt-out" \
		"$pt/scripts/xkms/xkmsd-build.sh" "$gxc" >"$tmp/pt.log" 2>&1
	RC=$?
	set -e
}
raised=$major.$((minor + 1)).0
PINTREE "$raised" "go$raised"
ok "pin: a raised GO_VERSION raises the build" [ "$RC" = 0 ]
ok "pin: and the manifest records it" out_has "$tmp/pt-out/$gxc/manifest.txt" "go-pinned: go$raised"
PINTREE "$raised" "$pin"
ok "pin: the earlier release is then refused" out_has "$tmp/pt.log" "pinned to go$raised, found: go version $pin"
PINTREE "" "$pin"
ok "pin: an empty GO_VERSION is refused" [ "$RC" = 1 ]
ok "pin: and is named" out_has "$tmp/pt.log" "names no Go release in GO_VERSION"
xbt_finish
