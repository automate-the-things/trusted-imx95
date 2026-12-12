#!/usr/bin/env bash
# Offline test of scripts/platform-image-kernel-resolve.sh: a stub kernel tree
# (a local git repository whose Makefile and scripts/kconfig/merge_config.sh
# stand-ins write a fixture .config) and a stub toolchain; no network.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
script=${KERNEL_RESOLVE_SCRIPT:-$root/scripts/platform-image-kernel-resolve.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
fails=0
fail() {
	echo "FAIL: $*" >&2
	fails=$((fails + 1))
}

# The stub toolchain.
mkdir -p "$tmp/tc/bin"
printf '#!/bin/sh\necho 15.2.1\n' >"$tmp/tc/bin/aarch64-none-linux-gnu-gcc"
chmod +x "$tmp/tc/bin/aarch64-none-linux-gnu-gcc"
# Stub host tools: the script checks gcc, flex and bison are on PATH; the stub
# kernel never runs them.
mkdir -p "$tmp/hostbin"
for t in gcc flex bison; do
	printf '#!/bin/sh\nexit 0\n' >"$tmp/hostbin/$t"
	chmod +x "$tmp/hostbin/$t"
done
export PATH="$tmp/hostbin:$PATH"

# The stub kernel tree: each step records itself in $(O)/steps.
k=$tmp/kernel
mkdir -p "$k/scripts/kconfig"
# The stand-ins' text is written verbatim: nothing in it expands here.
# shellcheck disable=SC2016
printf '%s\n' \
	'%_defconfig:' \
	'	@test "$(ARCH)" = arm64' \
	'	@mkdir -p $(O) && : >$(O)/.config && echo "defconfig $@" >>$(O)/steps' \
	'olddefconfig:' \
	'	@cp fixture.config $(O)/.config && echo olddefconfig >>$(O)/steps' >"$k/Makefile"
# shellcheck disable=SC2016
printf '%s\n' '#!/bin/sh' \
	'[ "$1" = -m ] && [ "$2" = -O ] || { echo "merge_config: want -m -O, got $*" >&2; exit 1; }' \
	'o=$3; shift 4; s=merge; for f in "$@"; do s="$s ${f##*/}"; done; echo "$s" >>"$o/steps"' \
	>"$k/scripts/kconfig/merge_config.sh"
chmod +x "$k/scripts/kconfig/merge_config.sh"
git -C "$k" init -q
gitc() { git -C "$k" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false "$@"; }

# kernel <fixture lines...>: commits fixture.config, tags it, writes the lock.
kernel() {
	printf '%s\n' "$@" >"$k/fixture.config"
	gitc add -A
	gitc commit -q --allow-empty -m fixture
	gitc tag -f v-test >/dev/null
	printf '%s\n' '# test lock' 'kernel_repo=https://github.com/example/linux' \
		'kernel_ref=refs/tags/v-test' "kernel_commit=$(git -C "$k" rev-parse HEAD)" \
		'kernel_defconfig=test_defconfig' >"$tmp/manifest.lock"
}

printf '%s\n' '# fragment' 'CONFIG_A=y' '# CONFIG_B is not set' 'CONFIG_N=10' >"$tmp/a.cfg"
printf '%s\n' 'CONFIG_T=y' >"$tmp/b.cfg"
printf '%s\n' '# required' 'A=y' 'B=n' 'C=n' 'N=10' 'T=y' >"$tmp/required.txt"

# run <name>: the script on the stub inputs; output in $tmp/<name>.out.
run() {
	local name=$1
	shift
	bash "$script" --lock "$tmp/manifest.lock" --toolchain "$tmp/tc" --repo "$k" \
		--work "$tmp/work" "$@" >"$tmp/$name.out" 2>&1
}
has() { case $(cat "$tmp/$1.out") in *"$2"*) return 0 ;; esac; return 1; }
stub() { run "$@" --required "$tmp/required.txt" --fragment "$tmp/a.cfg" --fragment "$tmp/b.cfg"; }

# 1. All kept: a required n met by "is not set" (B) and by absence (C).
kernel 'CONFIG_A=y' '# CONFIG_B is not set' 'CONFIG_N=10' 'CONFIG_T=y'
if stub kept; then
	has kept 'kept     a.cfg B=n' || fail "kept: no kept line for B"
	has kept 'kept     required C=n' || fail "kept: required C=n not met by absence"
	has kept '9 kept, 0 dropped' || fail "kept: counts"
	[ "$(cat "$tmp/work/build/steps")" = "$(printf 'defconfig test_defconfig\nmerge a.cfg b.cfg\nolddefconfig')" ] ||
		fail "kept: steps were $(cat "$tmp/work/build/steps")"
else
	fail "kept: exit non-zero: $(tail -n 3 "$tmp/kept.out")"
fi

# 2. A fragment n met by absence; "is not set" absent from the .config.
kernel 'CONFIG_A=y' 'CONFIG_N=10' 'CONFIG_T=y'
stub absent || fail "absent: an n with no line in .config was not kept: $(tail -n 3 "$tmp/absent.out")"
has absent 'kept     required B=n' || fail "absent: required B=n not kept"

# 3. A dropped symbol fails closed, naming it.
kernel '# CONFIG_A is not set' '# CONFIG_B is not set' 'CONFIG_N=10' 'CONFIG_T=y'
if stub dropped; then fail "dropped: exit 0 with A dropped"; fi
has dropped 'dropped  a.cfg A=y: the resolved .config has n' || fail "dropped: no dropped line for A"
has dropped 'dropped  required A=y' || fail "dropped: no required line for A"
kernel '# CONFIG_B is not set' 'CONFIG_N=10' 'CONFIG_T=y'
if stub missing; then fail "missing: exit 0 with A missing"; fi
has missing 'the resolved .config has no A' || fail "missing: no line naming A"

# 4. A wrong value fails, naming the value the .config has.
kernel 'CONFIG_A=y' 'CONFIG_N=11' 'CONFIG_T=y'
if stub wrong; then fail "wrong: exit 0 with N=11"; fi
has wrong 'dropped  required N=10: the resolved .config has 11' || fail "wrong: no line naming 11"

# 5. A tag that does not peel to kernel_commit is refused before any build.
kernel 'CONFIG_A=y' 'CONFIG_N=10' 'CONFIG_T=y'
pinned=$(git -C "$k" rev-parse HEAD)
gitc commit -q --allow-empty -m moved
gitc tag -f v-test >/dev/null
if stub notpin; then fail "notpin: exit 0 with the tag moved"; fi
has notpin "peels to $(git -C "$k" rev-parse HEAD), pinned kernel_commit $pinned" || fail "notpin: no pin mismatch line"
[ ! -e "$tmp/work/build/.config" ] || fail "notpin: a .config was built"

# 6. The repository's own fragments (the bbappend's SRC_URI) and required
# table: a .config holding exactly the fragments keeps every symbol.
frags=$root/platform-image/recipes-kernel/linux/files
kernel "$(cat "$frags/hardening.cfg" "$frags/ftpm.cfg" "$frags/ima.cfg" "$frags/xkmsd-node.cfg" "$frags/watchdog.cfg")"
run repo || fail "repo: the repository's fragments did not all resolve kept: $(tail -n 3 "$tmp/repo.out")"
has repo ' 0 dropped' || fail "repo: a symbol dropped"
{ read -r _ && read -r l; } <"$tmp/work/build/steps"
[ "$l" = 'merge hardening.cfg ftpm.cfg ima.cfg xkmsd-node.cfg watchdog.cfg' ] || fail "repo: fragments not merged in SRC_URI order: $l"
has repo 'kept     required MOTORCOMM_PHY=y' || fail "repo: the fitted PHY driver MOTORCOMM_PHY=y not kept"
# The same .config without the fitted PHY driver fails, naming it.
nophy=$(cat "$frags/hardening.cfg" "$frags/ftpm.cfg" "$frags/ima.cfg" "$frags/xkmsd-node.cfg" "$frags/watchdog.cfg" |
	while IFS= read -r l; do [ "$l" = CONFIG_MOTORCOMM_PHY=y ] || printf '%s\n' "$l"; done)
kernel "$nophy"
if run repo-nophy; then fail "repo-nophy: exit 0 without MOTORCOMM_PHY"; fi
has repo-nophy 'dropped  required MOTORCOMM_PHY=y' || fail "repo-nophy: no dropped line for MOTORCOMM_PHY"

# 7. Lock checks: a kernel_repo off github.com and a missing key are refused.
kernel 'CONFIG_A=y'
cp "$tmp/manifest.lock" "$tmp/good.lock"
{ echo 'kernel_repo=https://example.com/linux'; while IFS= read -r l; do case $l in kernel_repo=*) ;; *) echo "$l" ;; esac; done <"$tmp/good.lock"; } >"$tmp/manifest.lock"
if stub badrepo; then fail "badrepo: exit 0"; fi
has badrepo 'kernel_repo must be an https://github.com/ URL' || fail "badrepo: no message"
while IFS= read -r l; do case $l in kernel_commit=*) ;; *) echo "$l" ;; esac; done <"$tmp/good.lock" >"$tmp/manifest.lock"
if stub nokey; then fail "nokey: exit 0"; fi
has nokey 'kernel_commit is set 0 times' || fail "nokey: no message"

# 8. A work directory this script did not make is refused.
rm -rf "$tmp/work" && mkdir -p "$tmp/work" && : >"$tmp/work/keep"
cp "$tmp/good.lock" "$tmp/manifest.lock"
if stub foreign; then fail "foreign: exit 0 on a foreign work directory"; fi
[ -e "$tmp/work/keep" ] || fail "foreign: the foreign work directory was removed"

# 9. A missing host tool (bison) is refused before any fetch.
rm -rf "$tmp/work"
mkdir -p "$tmp/nobison"
for t in bash git make tar sha256sum gcc flex dirname cat; do
	p=$(command -v "$t") && ln -s "$p" "$tmp/nobison/$t"
done
if PATH=$tmp/nobison stub nobison; then fail "nobison: exit 0 without bison"; fi
has nobison 'bison is not on PATH' || fail "nobison: no message: $(tail -n 3 "$tmp/nobison.out")"
[ ! -e "$tmp/work/linux" ] || fail "nobison: the kernel was fetched"

[ "$fails" -eq 0 ] || {
	echo "platform_image_kernel_resolve_test: $fails failure(s)" >&2
	exit 1
}
echo "platform_image_kernel_resolve_test: OK"
