#!/usr/bin/env bash
# Offline checks of scripts/platform-image-parse.sh with a stub fetcher and bitbake.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
FAILS=0
export LC_ALL=C

script=$ROOT/scripts/platform-image-parse.sh
want=$(sed -n 's/^machine=//p' "$ROOT/platform-image/manifest.lock")
expect "the lock names a machine" test -n "$want"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
real_bash=$(command -v bash)

# A PATH with only the tools the script uses, and no bitbake of the host.
tools=$tmp/tools
mkdir -p "$tools" "$tmp/stub"
for t in env sed cp mkdir dirname basename cat rm rmdir git sh; do
	ln -s "$(command -v "$t")" "$tools/$t"
done

# Stub fetcher: lays out the layer root the script sources from.
cat >"$tmp/fetch" <<'EOF'
#!/bin/sh
mkdir -p "$2/sources/openembedded-core" "$2/sources/bitbake"
cat >"$2/sources/openembedded-core/oe-init-build-env" <<'INNER'
printf '%s|%s|%s\n' "$1" "$2" "$BITBAKEDIR" >"$BB_INIT_LOG"
: "$BB_UNSET_ON_SOURCE"
INNER
EOF
chmod +x "$tmp/fetch"
# Stub bitbake: `-p` exits BB_P_RC; `-e TARGET` logs the target and prints the
# variables the script checks (BB_MACHINE, BB_DISTRO, BB_INIT, BB_FEATURES).
cat >"$tmp/stub/bitbake" <<'EOF'
#!/bin/sh
case $1 in
-m) echo kill >>"$BB_KILL_LOG" ;;
-p)
	echo "$BB_NUMBER_THREADS|$PARALLEL_MAKE" >"$BB_KILL_LOG.env"
	echo "$BB_ENV_PASSTHROUGH_ADDITIONS" >"$BB_KILL_LOG.pass"
	exit "${BB_P_RC:-0}"
	;;
-e)
	echo "$2" >>"$BB_LOG"
	# BB_DBG_MODE: how the debug image answers under rpmb (skip is the real recipe).
	if [ "$2" = trusted-imx95-image-debug ] && [ "${TRUSTED_IMX95_FTPM_NV:-}" = rpmb ] && [ "${BB_DBG_MODE-skip}" != ok ]; then
		case ${BB_DBG_MODE-skip} in
		skip) echo "ERROR: trusted-imx95-image-debug was skipped: the debug image is for development boards only: TRUSTED_IMX95_FTPM_NV = \"rpmb\" (production) is refused" >&2 ;;
		*) echo "ERROR: ParseError in trusted-imx95-image-debug: syntax error" >&2 ;;
		esac
		exit 1
	fi
	# BB_DBG_KEY=unset: TRUSTED_IMX95_DEBUG_SSH_PUBKEY is unset, the key recipe
	# skips itself and the debug image, which installs it, does not parse.
	if [ "$2" = trusted-imx95-image-debug ] && [ "${BB_DBG_KEY-set}" = unset ]; then
		echo "ERROR: Nothing RPROVIDES 'trusted-imx95-debug-ssh-key' (but trusted-imx95-image-debug RDEPENDS on or otherwise requires it)" >&2
		exit 1
	fi
	# BB_OS_FAIL: OP-TEE's recipe (optee-os) fails to parse.
	if [ "$2" = optee-os ] && [ -n "${BB_OS_FAIL:-}" ]; then
		echo "ERROR: ParseError in optee-os: syntax error" >&2
		exit 1
	fi
	echo "MACHINE=\"$BB_MACHINE\""
	echo "DISTRO=\"${BB_DISTRO-trusted-imx95}\""
	echo "INIT_MANAGER=\"${BB_INIT-systemd}\""
	echo "IMAGE_FEATURES=\"${BB_FEATURES-read-only-rootfs tools-debug package-management}\""
	# What bitbake holds for the selector: the environment's value (it is passed
	# through) or the recipe default; BB_NV overrides both, and BB_OS_NV overrides
	# that for optee-os alone (a value set for one recipe, :pn-optee-os).
	nv=${BB_NV-${TRUSTED_IMX95_FTPM_NV:-reefs}}
	[ "$2" != optee-os ] || nv=${BB_OS_NV-$nv}
	echo "TRUSTED_IMX95_FTPM_NV=\"$nv\""
	# The EK recipe's defaults; BB_EK_HANDLE and BB_EK_ALG override them, and
	# BB_EK_FAIL makes the recipe fail to parse (as an emptied value skips it).
	if [ "$2" = trusted-imx95-ftpm-ek ] && [ -n "${BB_EK_FAIL:-}" ]; then
		echo "ERROR: Nothing PROVIDES 'trusted-imx95-ftpm-ek'" >&2
		exit 1
	fi
	echo "TRUSTED_IMX95_FTPM_EK_HANDLE=\"${BB_EK_HANDLE-0x81010001}\""
	echo "TRUSTED_IMX95_FTPM_EK_ALG=\"${BB_EK_ALG-rsa2048}\""
	;;
esac
EOF
chmod +x "$tmp/stub/bitbake"

run2() { # PATH-dir MACHINE [P-RC]: runs the script into $tmp/d as it is; sets rc and out
	rm -f "$tmp/log" "$tmp/kill"
	rc=0
	out=$(PATH=$1 PLATFORM_IMAGE_FETCH=${FETCH:-$tmp/fetch} FETCH_ST_LOG=$tmp/st.log BB_LOG=$tmp/log BB_KILL_LOG=$tmp/kill BB_INIT_LOG=$tmp/init.log \
		BB_MACHINE=$2 BB_P_RC=${3:-0} "$real_bash" "$script" "$tmp/d" 2>&1) || rc=$?
}
run() { # PATH-dir MACHINE [P-RC]: the same into a fresh dir
	rm -rf "$tmp/d"
	run2 "$@"
}

run "$tools" "$want"
expect "no bitbake: the script fails" test "$rc" -ne 0
expect "no bitbake: it says bitbake is not on PATH" test "${out##*bitbake is not on PATH*}" != "$out"

run "$tmp/stub:$tools" "$want"
expect "matching MACHINE: the script passes" test "$rc" -eq 0
expect "matching MACHINE: it reports OK" test "${out##*parse: OK*}" != "$out"
expect "the fTPM recipe, the EK recipe and both image targets were queried" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os
trusted-imx95-ftpm-ek
trusted-imx95-image
trusted-imx95-image-debug"
expect "the default NV backend is reefs and the run says so" test "${out##*fTPM NV backend reefs (TRUSTED_IMX95_FTPM_NV, the recipe default*}" != "$out"
expect "the default EK pair: the run says so" test "${out##*fTPM EK handle 0x81010001, algorithm rsa2048*}" != "$out"
expect "the selector is passed through to bitbake" test "$(cat "$tmp/kill.pass")" = " BB_NUMBER_THREADS PARALLEL_MAKE TRUSTED_IMX95_FTPM_NV"

# TRUSTED_IMX95_FTPM_NV=rpmb (production): the production image parses, the debug image skips itself.
TRUSTED_IMX95_FTPM_NV=rpmb run "$tmp/stub:$tools" "$want"
expect "rpmb: the parse passes" test "$rc" -eq 0
expect "rpmb: it reports OK" test "${out##*parse: OK*}" != "$out"
expect "rpmb: the run says the backend is rpmb, from the environment" test "${out##*fTPM NV backend rpmb (TRUSTED_IMX95_FTPM_NV, the environment)*}" != "$out"
expect "rpmb: the production image was checked, the debug image was only probed for its skip" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os
trusted-imx95-ftpm-ek
trusted-imx95-image
trusted-imx95-image-debug"
expect "rpmb: the production image line is printed" test "${out##*trusted-imx95-image MACHINE=*}" != "$out"
expect "rpmb: the debug image is reported skipped" test "${out##*trusted-imx95-image-debug skipped under TRUSTED_IMX95_FTPM_NV=rpmb*}" != "$out"
expect "rpmb: the debug image has no MACHINE line" test "${out##*trusted-imx95-image-debug MACHINE=*}" = "$out"

# The skip is proved: a debug image that parses under rpmb, or fails for another reason, fails the parse.
TRUSTED_IMX95_FTPM_NV=rpmb BB_DBG_MODE=ok run "$tmp/stub:$tools" "$want"
expect "rpmb: a debug image that no longer skips fails the parse" test "$rc" -ne 0
expect "rpmb: the regression is named" test "${out##*the recipe no longer skips itself*}" != "$out"
expect "rpmb: no OK line on the regression" test "${out##*parse: OK*}" = "$out"
TRUSTED_IMX95_FTPM_NV=rpmb BB_DBG_MODE=other run "$tmp/stub:$tools" "$want"
expect "rpmb: a debug image failing for another reason fails the parse" test "$rc" -ne 0
msg="but not with the recipe's 'was skipped' reason"
expect "rpmb: the missing skip reason is named" test "${out##*"$msg"*}" != "$out"

# TRUSTED_IMX95_DEBUG_SSH_PUBKEY unset (issue #834): the production image is
# checked, then the debug image stops the parse, as docs/platform-image/build.md says.
BB_DBG_KEY='unset' run "$tmp/stub:$tools" "$want"
expect "debug key unset: the parse fails" test "$rc" -ne 0
expect "debug key unset: bitbake's reason is shown" test "${out##*"Nothing RPROVIDES 'trusted-imx95-debug-ssh-key'"*}" != "$out"
expect "debug key unset: the production image was checked before the debug image" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os
trusted-imx95-ftpm-ek
trusted-imx95-image
trusted-imx95-image-debug"
expect "debug key unset: the production image line is printed" test "${out##*trusted-imx95-image MACHINE=*}" != "$out"
expect "debug key unset: no debug image line, no OK line" test "${out##*trusted-imx95-image-debug MACHINE=*}" = "$out" -a "${out##*parse: OK*}" = "$out"
doc=$ROOT/docs/platform-image/build.md
lacks() { ! grep -q "$1" "$2"; }
expect "build.md does not say the parse goes on for both images with the key unset" \
	lacks 'goes on for both images' "$doc"
expect "build.md says the parse stops on the debug image with the key unset" \
	grep -q "Nothing RPROVIDES 'trusted-imx95-debug-ssh-key'" "$doc"
# shellcheck disable=SC2016 # the documented command line, quoted as it is written
expect "build.md adds the throwaway key's variable to the passthrough list already set" \
	grep -qF 'BB_ENV_PASSTHROUGH_ADDITIONS="${BB_ENV_PASSTHROUGH_ADDITIONS:-} TRUSTED_IMX95_DEBUG_SSH_PUBKEY"' "$doc"
expect "build.md does not replace the passthrough list with the key's variable alone" \
	lacks 'BB_ENV_PASSTHROUGH_ADDITIONS=TRUSTED_IMX95_DEBUG_SSH_PUBKEY' "$doc"
# The documented form keeps the names the environment already passes through
# (LOCPATH on the build host of docs/ftpm/rpmb-parse.md) and the script adds its own.
BB_ENV_PASSTHROUGH_ADDITIONS="PLATFORM_IMAGE_DIR LOCPATH TRUSTED_IMX95_DEBUG_SSH_PUBKEY" \
	TRUSTED_IMX95_DEBUG_SSH_PUBKEY=/nonexistent/throwaway.pub run "$tmp/stub:$tools" "$want"
expect "an appended passthrough list: the parse passes" test "$rc" -eq 0
expect "an appended passthrough list keeps LOCPATH and the key's variable" \
	test "$(cat "$tmp/kill.pass")" = "PLATFORM_IMAGE_DIR LOCPATH TRUSTED_IMX95_DEBUG_SSH_PUBKEY BB_NUMBER_THREADS PARALLEL_MAKE TRUSTED_IMX95_FTPM_NV"

# reefs set explicitly parses both images, as the default does.
TRUSTED_IMX95_FTPM_NV=reefs run "$tmp/stub:$tools" "$want"
expect "reefs: the parse passes and queries both images" test "$rc" -eq 0 -a "$(cat "$tmp/log")" = "optee-ftpm
optee-os
trusted-imx95-ftpm-ek
trusted-imx95-image
trusted-imx95-image-debug"

# A value that is neither backend stops the parse, before any image is queried.
BB_NV=flash run "$tmp/stub:$tools" "$want"
expect "a bad backend: the script fails" test "$rc" -ne 0
msg="TRUSTED_IMX95_FTPM_NV is 'flash', not reefs or rpmb"
expect "a bad backend: it names the value" test "${out##*"$msg"*}" != "$out"
expect "a bad backend: no image was queried" test "$(cat "$tmp/log")" = "optee-ftpm"

# The EK handle and algorithm bitbake uses must be the documented pair.
BB_EK_HANDLE=0x81010002 run "$tmp/stub:$tools" "$want"
expect "another EK handle: the script fails" test "$rc" -ne 0
msg="trusted-imx95-ftpm-ek: TRUSTED_IMX95_FTPM_EK_HANDLE is '0x81010002', the documented EK handle is '0x81010001'"
expect "another EK handle: it names the variable, the value and the wanted value" test "${out##*"$msg"*}" != "$out"
expect "another EK handle: the EK recipe was asked for, no image was queried" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os
trusted-imx95-ftpm-ek"
expect "another EK handle: no OK line" test "${out##*parse: OK*}" = "$out"
BB_EK_ALG=ecc256 run "$tmp/stub:$tools" "$want"
expect "another EK algorithm: the script fails" test "$rc" -ne 0
msg="trusted-imx95-ftpm-ek: TRUSTED_IMX95_FTPM_EK_ALG is 'ecc256', the documented EK algorithm is 'rsa2048'"
expect "another EK algorithm: it names the variable, the value and the wanted value" test "${out##*"$msg"*}" != "$out"
BB_EK_HANDLE='' run "$tmp/stub:$tools" "$want"
expect "an empty EK handle: the script fails" test "$rc" -ne 0
msg="TRUSTED_IMX95_FTPM_EK_HANDLE is '', the documented EK handle is '0x81010001'"
expect "an empty EK handle: it names the empty value" test "${out##*"$msg"*}" != "$out"
BB_EK_ALG='' run "$tmp/stub:$tools" "$want"
expect "an empty EK algorithm: the script fails" test "$rc" -ne 0
BB_EK_FAIL=1 run "$tmp/stub:$tools" "$want"
expect "an EK recipe that does not parse: the script fails" test "$rc" -ne 0
expect "an EK recipe that does not parse: it says so" test "${out##*bitbake -e trusted-imx95-ftpm-ek failed*}" != "$out"
expect "an EK recipe that does not parse: no image was queried" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os
trusted-imx95-ftpm-ek"

# The environment and bitbake must agree.
TRUSTED_IMX95_FTPM_NV=rpmb BB_NV=reefs run "$tmp/stub:$tools" "$want"
expect "disagreeing backends: the script fails" test "$rc" -ne 0
expect "disagreeing backends: it says they disagree" test "${out##*the fTPM NV backends disagree*}" != "$out"

# The same the other way round.
TRUSTED_IMX95_FTPM_NV=reefs BB_NV=rpmb run "$tmp/stub:$tools" "$want"
expect "environment reefs, bitbake rpmb: the script fails" test "$rc" -ne 0

# OP-TEE's selection (bitbake -e optee-os) must be the TA's, the comparison the
# optee-os do_compile pre-function makes; the parse reports a disagreement
# before any image is queried, and prints the level line the image carries.
for nv in reefs rpmb; do
	TRUSTED_IMX95_FTPM_NV=$nv run "$tmp/stub:$tools" "$want"
	case $nv in
	reefs) level="ftpm-nv-level: REE FS, no rollback protection" ;;
	*) level="ftpm-nv-level: RPMB" ;;
	esac
	expect "$nv: OP-TEE agrees with the TA: the parse passes" test "$rc" -eq 0
	msg="platform-image-parse: fTPM NV protection level '$level' (optee-ftpm)"
	expect "$nv: the run prints the level line" test "${out##*"$msg"*}" != "$out"
	expect "$nv: optee-os was queried after optee-ftpm" test "$(sed -n 1,2p "$tmp/log")" = "optee-ftpm
optee-os"
done
for pair in reefs:rpmb rpmb:reefs; do
	TRUSTED_IMX95_FTPM_NV=${pair%%:*} BB_OS_NV=${pair##*:} run "$tmp/stub:$tools" "$want"
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: the parse fails" test "$rc" -ne 0
	msg="optee-os: TRUSTED_IMX95_FTPM_NV is '${pair##*:}', the TA (bitbake -e optee-ftpm) uses '${pair%%:*}'"
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: it names both values" test "${out##*"$msg"*}" != "$out"
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: no image was queried" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os"
	expect "TA ${pair%%:*}, optee-os ${pair##*:}: no level line, no OK line" test "${out##*protection level*}" = "$out" -a "${out##*parse: OK*}" = "$out"
done
BB_OS_FAIL=1 run "$tmp/stub:$tools" "$want"
expect "a failing bitbake -e optee-os: the parse fails" test "$rc" -ne 0
expect "a failing bitbake -e optee-os: it says so" test "${out##*bitbake -e optee-os failed*}" != "$out"
expect "a failing bitbake -e optee-os: no image was queried" test "$(cat "$tmp/log")" = "optee-ftpm
optee-os"
expect "the build conf was written from the templates" test -f "$tmp/d/build/conf/bblayers.conf" -a -f "$tmp/d/build/conf/local.conf"

run "$tmp/stub:$tools" other-machine
expect "differing MACHINE: the script fails" test "$rc" -ne 0
msg="trusted-imx95-image: MACHINE is 'other-machine', the lock pins '$want'"
expect "differing MACHINE: it names the target and the pin" test "${out##*"$msg"*}" != "$out"

run "$tmp/stub:$tools" "$want" 1
expect "a failing bitbake -p fails the script" test "$rc" -ne 0
expect "a failing bitbake -p queries no target" test ! -e "$tmp/log"

# oe-init-build-env is sourced with -u off, given the build dir and the pinned bitbake dir.
run "$tmp/stub:$tools" "$want"
expect "oe-init-build-env reading an unset variable does not stop the script" test "$rc" -eq 0
d=$(cd "$tmp/d" && pwd -P)
expect "oe-init-build-env got the build dir and the bitbake dir (argument 2 and BITBAKEDIR)" \
	test "$(cat "$tmp/init.log")" = "$d/build|$d/sources/bitbake|$d/sources/bitbake"

# Each effective-value check fails by name, with no further target queried.
BB_DISTRO=other run "$tmp/stub:$tools" "$want"
expect "differing DISTRO: the script fails" test "$rc" -ne 0
expect "differing DISTRO: it names the target and the policy" \
	test "${out##*"trusted-imx95-image: DISTRO is 'other', local.conf.template sets 'trusted-imx95'"*}" != "$out"
BB_INIT=sysvinit run "$tmp/stub:$tools" "$want"
expect "differing INIT_MANAGER: the script fails" test "$rc" -ne 0
expect "differing INIT_MANAGER: it names the target and the policy" \
	test "${out##*"trusted-imx95-image: INIT_MANAGER is 'sysvinit', the distro sets 'systemd'"*}" != "$out"
for bad in debug-tweaks empty-root-password allow-empty-password allow-root-login; do
	BB_FEATURES="read-only-rootfs $bad tools-debug" run "$tmp/stub:$tools" "$want"
	expect "IMAGE_FEATURES with $bad: the script fails" test "$rc" -ne 0
	expect "IMAGE_FEATURES with $bad: it names the feature" test "${out##*"IMAGE_FEATURES holds $bad"*}" != "$out"
done
BB_FEATURES="read-only-rootfs
tools-debug debug-tweaks" run "$tmp/stub:$tools" "$want"
expect "IMAGE_FEATURES with debug-tweaks on a continuation line: the script fails" test "$rc" -ne 0
BB_FEATURES="read-only-rootfs no-debug-tweaks-here" run "$tmp/stub:$tools" "$want"
expect "IMAGE_FEATURES naming only a longer word: the script passes" test "$rc" -eq 0
BB_FEATURES='' run "$tmp/stub:$tools" "$want"
expect "empty IMAGE_FEATURES: the script fails" test "$rc" -ne 0

# An existing conf that differs from the templates is refused, unless forced.
run "$tmp/stub:$tools" "$want"
printf '# local edit\n' >>"$tmp/d/build/conf/local.conf"
cp "$tmp/d/build/conf/local.conf" "$tmp/local.edited"
run2 "$tmp/stub:$tools" "$want"
expect "a differing local.conf: the script fails" test "$rc" -ne 0
expect "a differing local.conf: it says so and names the override" \
	test "${out##*PLATFORM_IMAGE_PARSE_FORCE=1*}" != "$out"
expect "a differing local.conf: it was not overwritten" cmp -s "$tmp/local.edited" "$tmp/d/build/conf/local.conf"
expect "a differing local.conf: bitbake did not run" test ! -e "$tmp/log"
PLATFORM_IMAGE_PARSE_FORCE=1 run2 "$tmp/stub:$tools" "$want"
expect "PLATFORM_IMAGE_PARSE_FORCE=1: the script passes" test "$rc" -eq 0
expect "PLATFORM_IMAGE_PARSE_FORCE=1: local.conf is the template again" \
	cmp -s "$ROOT/platform-image/conf/local.conf.template" "$tmp/d/build/conf/local.conf"
printf '# local edit\n' >>"$tmp/d/build/conf/bblayers.conf"
run2 "$tmp/stub:$tools" "$want"
expect "a differing bblayers.conf: the script fails" test "$rc" -ne 0
run "$tmp/stub:$tools" "$want"
run2 "$tmp/stub:$tools" "$want"
expect "unchanged confs on a re-run: the script passes" test "$rc" -eq 0

# bitbake's generated pyshtables.py: removed only when git reports it as an ignored,
# untracked file of the bitbake checkout; the fetch directory is checked first.
py=$tmp/d/sources/bitbake/lib/bb/pysh/pyshtables.py
mkbb() { # a bitbake checkout whose pyshtables.py is git-ignored, as bitbake's is
	rm -rf "$tmp/d"
	mkdir -p "$tmp/d/sources/bitbake/lib/bb/pysh"
	git init -q "$tmp/d/sources/bitbake"
	echo pyshtables.py >"$tmp/d/sources/bitbake/.git/info/exclude"
}
mkbb
: >"$py"
run2 "$tmp/stub:$tools" "$want"
expect "a repeat run passes" test "$rc" -eq 0
expect "an ignored, untracked pyshtables.py is removed before the fetch" test ! -e "$py"

mkbb
printf 'mine\n' >"$py"
git -C "$tmp/d/sources/bitbake" add -f lib/bb/pysh/pyshtables.py
printf 'edited\n' >"$py"
run2 "$tmp/stub:$tools" "$want"
expect "a tracked, edited pyshtables.py: the run fails closed" test "$rc" -ne 0
expect "a tracked, edited pyshtables.py: it is preserved" test "$(cat "$py")" = edited
expect "a tracked, edited pyshtables.py: the message says why" test "${out##*not removing it*}" != "$out"

mkbb
echo '!pyshtables.py' >"$tmp/d/sources/bitbake/.git/info/exclude"
printf 'mine\n' >"$py"
run2 "$tmp/stub:$tools" "$want"
expect "an untracked, not ignored pyshtables.py: the run fails closed" test "$rc" -ne 0
expect "an untracked, not ignored pyshtables.py: it is preserved" test "$(cat "$py")" = mine

rm -rf "$tmp/d"
mkdir -p "$tmp/d/sources/bitbake/lib/bb/pysh"
printf 'mine\n' >"$py"
run2 "$tmp/stub:$tools" "$want"
expect "a pyshtables.py in no git checkout: the run fails closed" test "$rc" -ne 0
expect "a pyshtables.py in no git checkout: it is preserved" test "$(cat "$py")" = mine

# Python byte-code caches in the fetched layer checkouts: a file under a __pycache__
# directory is removed before the fetch only when git reports it as ignored and
# untracked; a tracked or not-ignored one fails closed and nothing is removed.
cat >"$tmp/fetch-st" <<'EOF'
#!/bin/sh
# Records what platform-image-fetch.sh would see, then lays out the stub layers.
for l in bitbake openembedded-core; do
	git -C "$2/sources/$l" status --porcelain --untracked-files=all --ignored
done >"$FETCH_ST_LOG" 2>&1
exec "${0%-st}" "$@"
EOF
chmod +x "$tmp/fetch-st"
pyc_bb=$tmp/d/sources/bitbake/lib/bb/__pycache__/a.cpython-312.pyc
pyc_oe=$tmp/d/sources/openembedded-core/meta/lib/oe/__pycache__/b.cpython-312.pyc
mklayers() { # bitbake and openembedded-core checkouts whose __pycache__ files are git-ignored
	rm -rf "$tmp/d"
	for l in bitbake openembedded-core; do
		git init -q "$tmp/d/sources/$l"
		printf '__pycache__/\n*.pyc\n' >"$tmp/d/sources/$l/.git/info/exclude"
	done
	mkdir -p "${pyc_bb%/*}" "${pyc_oe%/*}"
	printf 'bb\n' >"$pyc_bb"
	printf 'oe\n' >"$pyc_oe"
}
runst() { # runs the script with the recording fetcher
	rm -f "$tmp/st.log"
	FETCH=$tmp/fetch-st run2 "$tmp/stub:$tools" "$want"
}
mklayers
runst
expect "ignored __pycache__ files: the run passes" test "$rc" -eq 0
expect "ignored __pycache__ files: bitbake's is removed" test ! -e "$pyc_bb"
expect "ignored __pycache__ files: openembedded-core's is removed" test ! -e "$pyc_oe"
expect "ignored __pycache__ files: the emptied __pycache__ directories are removed" test ! -e "${pyc_bb%/*}" -a ! -e "${pyc_oe%/*}"
expect "ignored __pycache__ files: they are gone before the fetcher is called" test -e "$tmp/st.log" -a ! -s "$tmp/st.log"

mklayers
printf 'stray\n' >"$tmp/d/sources/bitbake/lib/bb/stray.pyc"
runst
expect "an ignored file outside __pycache__: the run passes" test "$rc" -eq 0
expect "an ignored file outside __pycache__: it is kept" test "$(cat "$tmp/d/sources/bitbake/lib/bb/stray.pyc")" = stray
expect "an ignored file outside __pycache__: the __pycache__ file beside it is removed" test ! -e "$pyc_bb"

mklayers
git -C "$tmp/d/sources/openembedded-core" add -f meta/lib/oe/__pycache__/b.cpython-312.pyc
runst
expect "a tracked __pycache__ file: the run fails closed" test "$rc" -ne 0
expect "a tracked __pycache__ file: it is kept" test "$(cat "$pyc_oe")" = oe
expect "a tracked __pycache__ file: the message names it" test "${out##*meta/lib/oe/__pycache__/b.cpython-312.pyc*}" != "$out"
expect "a tracked __pycache__ file: nothing is removed" test "$(cat "$pyc_bb")" = bb
expect "a tracked __pycache__ file: the fetcher is not called" test ! -e "$tmp/st.log"

mklayers
printf '*.pyc\n!b.cpython-312.pyc\n' >"$tmp/d/sources/openembedded-core/.git/info/exclude"
runst
expect "an untracked, not ignored __pycache__ file: the run fails closed" test "$rc" -ne 0
expect "an untracked, not ignored __pycache__ file: it is kept" test "$(cat "$pyc_oe")" = oe
expect "an untracked, not ignored __pycache__ file: the message names it" test "${out##*meta/lib/oe/__pycache__/b.cpython-312.pyc*}" != "$out"
expect "an untracked, not ignored __pycache__ file: nothing is removed" test "$(cat "$pyc_bb")" = bb

# One implementation: the build and parse scripts source the layer clean-up
# helper and define neither function themselves.
defines_no_clean() { ! grep -Eq '^[[:space:]]*(pycache_clean|pyshtables_clean)[[:space:]]*\(\)' "$1"; }
for f in platform-image-build.sh platform-image-parse.sh; do
	expect "$f: defines no pycache_clean or pyshtables_clean of its own" defines_no_clean "$ROOT/scripts/$f"
	expect "$f: sources platform-image-layers.sh" grep -q 'scripts/platform-image-layers\.sh"$' "$ROOT/scripts/$f"
done
expect "platform-image-layers.sh: defines pycache_clean" grep -q '^pycache_clean() {' "$ROOT/scripts/platform-image-layers.sh"
expect "platform-image-layers.sh: defines pyshtables_clean" grep -q '^pyshtables_clean() {' "$ROOT/scripts/platform-image-layers.sh"

# A directory inside this clone is rejected before anything is deleted or created.
inside=$ROOT/.parse-test-inside-$$
rc=0
out=$(PATH="$tmp/stub:$tools" PLATFORM_IMAGE_FETCH=$tmp/fetch BB_LOG=$tmp/log BB_KILL_LOG=$tmp/kill BB_INIT_LOG=$tmp/init.log \
	BB_MACHINE=$want "$real_bash" "$script" "$inside" 2>&1) || rc=$?
expect "a directory inside the clone: the script fails" test "$rc" -ne 0
expect "a directory inside the clone: it says so" test "${out##*is inside this clone*}" != "$out"
expect "a directory inside the clone: nothing is created" test ! -e "$inside"
before=$(git -C "$ROOT" status --porcelain --ignored)
rc=0
out=$(PATH="$tmp/stub:$tools" PLATFORM_IMAGE_FETCH=$tmp/fetch BB_LOG=$tmp/log BB_KILL_LOG=$tmp/kill BB_INIT_LOG=$tmp/init.log \
	BB_MACHINE=$want "$real_bash" "$script" "$ROOT/test/../test" 2>&1) || rc=$?
expect "an existing directory inside the clone: the script fails" test "$rc" -ne 0
expect "an existing directory inside the clone: the clone is untouched" test "$(git -C "$ROOT" status --porcelain --ignored)" = "$before"

# The BitBake server is stopped on every exit, errors included; a stale one is stopped first.
run "$tmp/stub:$tools" "$want"
expect "a good run stops its BitBake server once" test "$(cat "$tmp/kill")" = kill
run "$tmp/stub:$tools" "$want" 1
expect "a failing bitbake -p still stops the server" test "$(cat "$tmp/kill")" = kill
BB_DISTRO=other run "$tmp/stub:$tools" "$want"
expect "a failing value check still stops the server" test "$(cat "$tmp/kill")" = kill
run "$tmp/stub:$tools" "$want"
: >"$tmp/d/build/bitbake.sock"
run2 "$tmp/stub:$tools" "$want"
expect "a stale server socket: the script passes" test "$rc" -eq 0
expect "a stale server socket: it says so" test "${out##*holds*bitbake.sock; stopping it*}" != "$out"
expect "a stale server socket: the stale server and the run's own are both stopped" test "$(cat "$tmp/kill")" = "kill
kill"
expect "with no nproc, BitBake gets 6 threads and make -j 6" test "$(cat "$tmp/kill.env")" = "6|-j 6"

finish
