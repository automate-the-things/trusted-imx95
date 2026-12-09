#!/usr/bin/env bash
# make ahab-wic-place-test: scripts/ahab/wic-place.sh puts a signed, accepted
# container at the u-boot extent that scripts/platform-image-wic-layout.py
# plans, in a small image file made here in a temp directory (never a device),
# and refuses an oversize or rejected container without touching the file.
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

PLACE="$ROOT/scripts/ahab/wic-place.sh"
venv=$("$ROOT/scripts/ahab/spsdk-venv.sh")
pki="$TMP_ROOT/pki"
mkdir -p "$pki"

# One throwaway OEM key set, made at run time.
for i in 0 1 2 3; do
	"$venv/bin/nxpcrypto" key generate -k secp384r1 -o "$pki/srk$i.pem" >/dev/null 2>"$pki/keygen$i.log" ||
		{ tail -n 3 "$pki/keygen$i.log"; fail "nxpcrypto key generate failed for srk$i"; finish; exit 1; }
done
head -c 4096 /dev/urandom >"$pki/one.bin"

# export_bin <name> <fuse_version>: one OEM container with one A55 data image.
export_bin() {
	mkdir "$pki/$1.d"
	cp "$pki"/*.pem "$pki"/*.pub "$pki/one.bin" "$pki/$1.d/"
	{
		echo "family: mimx9596"
		echo "revision: b0"
		echo "target_memory: standard"
		echo "output: $1.out"
		echo "containers:"
		echo "  - container:"
		echo "      srk_set: oem"
		echo "      used_srk_id: 0"
		echo "      srk_revoke_mask: '0x00'"
		echo "      fuse_version: $2"
		echo "      sw_version: 1"
		echo "      signer: type=file;file_path=srk0.pem"
		echo "      images:"
		printf '        - image_path: one.bin\n          load_address: '\''0x90000000'\''\n          entry_point: '\''0x90000000'\''\n'
		printf '          image_type: data\n          core_id: cortex-a55\n          hash_type: sha384\n'
		echo "      srk_table:"
		echo "        srk_array:"
		for i in 0 1 2 3; do echo "          - srk$i.pub"; done
	} >"$pki/$1.d/c.yaml"
	if (cd "$pki/$1.d" && "$venv/bin/nxpimage" ahab export --no-fuse-scripts -c c.yaml) >"$pki/$1.log" 2>&1 &&
		[ -s "$pki/$1.d/$1.out" ]; then
		cp "$pki/$1.d/$1.out" "$pki/$1.bin"
	else
		tail -n 5 "$pki/$1.log"
		fail "nxpimage ahab export failed for $1"
	fi
}
export_bin good 1
export_bin low 0
[ "$FAILS" = 0 ] || { finish; exit 1; }

# holds <name> <command>...: pass when the command succeeds, else fail.
holds() {
	local name=$1
	shift
	if "$@"; then pass "$name"; else fail "$name"; fi
}
sha() {
	local s
	s=$(sha256sum "$1")
	echo "${s%% *}"
}
OEM_HASH=$("$venv/bin/python" -I -c '
import sys
from spsdk.image.ahab.ahab_image import AHABImage
from spsdk.utils.family import FamilyRevision
d = open(sys.argv[1], "rb").read()
o = AHABImage.find_offset_of_ahab(d, True)
c = AHABImage.parse(d[o:], FamilyRevision("mimx9596", "b0")).ahab_containers[0]
print(c.signature_block.srk_assets.compute_srk_hash().hex().upper())
' "$pki/good.bin")
# The policy floors fuse_version at 1, so "low" is rejected at stage 2.3. No
# vendor container is in these images: the vendor keys are well-formed values
# no container is compared with.
{
	echo "# test policy, written at run time"
	echo "SRK_TABLE_HASH=$OEM_HASH"
	echo "USED_SRK_ID=0"
	echo "SRK_REVOKE_MASK=0x0"
	echo "FUSE_VERSION_MIN=1"
	echo "SW_VERSION_MIN=1"
	echo "NXP_SRK_TABLE_HASH=$OEM_HASH"
	echo "NXP_USED_SRK_ID=0"
	echo "NXP_SRK_REVOKE_MASK=0x0"
	echo "NXP_FUSE_VERSION=0"
	echo "NXP_SW_VERSION=0"
} >"$pki/p.policy"
{
	echo "containers:"
	echo "  - role: oem"
	echo "    images:"
	printf '      - core_id: cortex-a55\n        image_type: data\n        sha256: %s\n        load_address: "0x90000000"\n        entry_point: "0x90000000"\n' \
		"$(sha "$pki/one.bin")"
} >"$pki/p.yaml"

# accept.sh is the slow step (an SPSDK parse per run), so it runs only inside
# wic-place.sh: the "low" refusal below names stage 2.3, and the placement
# (exit 0 = accepted as given and on read-back) shows "good" passes.

# The extent from the layout planner, with the environment at 256 KiB so the
# image stays small (the wks on main, IMX_BOOT_SEEK 32 KiB).
export WP_WKS="$ROOT/platform-image/files/wic/trusted-imx95.wks.in" WP_BOOT_SEEK=32
export WP_ENV_OFFSET=0x40000 WP_ENV_SIZE=0x4000
start='' end=''
while read -r tag name rest; do
	[ "$tag" = REGION ] && [ "$name" = flash.bin ] || continue
	for f in $rest; do
		case "$f" in start=*) start=${f#start=} ;; end=*) end=${f#end=} ;; esac
	done
done < <(python3 -I "$ROOT/scripts/platform-image-wic-layout.py" plan --wks "$WP_WKS" --var IMX_BOOT_SEEK=32 \
	--env-offset "$WP_ENV_OFFSET" --env-size "$WP_ENV_SIZE")
if [ "$start" = 32768 ] && [ "$end" = 262144 ]; then
	pass "planner: the u-boot extent is [32768,262144)"
else
	fail "planner: the u-boot extent is [$start,$end), not [32768,262144)"
	finish
	exit 1
fi

# The image: random bytes up to 64 KiB past the environment, so that bytes on
# both sides of the extent can be compared.
img="$TMP_ROOT/disk.img"
head -c $((0x40000 + 0x4000 + 0x10000)) /dev/urandom >"$img"
cp "$img" "$TMP_ROOT/orig.img"
# parts <file>: sha256 of the bytes before the extent, of the bytes after it,
# and of the container's length at the offset.
parts() {
	python3 -I -c '
import hashlib, sys
d = open(sys.argv[1], "rb").read()
s, e, n = int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
h = lambda b: hashlib.sha256(b).hexdigest()
print(h(d[:s]), h(d[e:]), h(d[s:s + n]), "zero" if not any(d[s + n:e]) else "nonzero")
' "$1" "$start" "$end" "$(wc -c <"$pki/good.bin")"
}

# Refusals first: each leaves the file as it was.
before=$(sha "$img")
run "$PLACE" "$img" "$pki/low.bin" "$pki/p.policy" "$pki/p.yaml"
check "a container accept.sh rejects is refused" 1 "stage 2.3: REJECT policy:" "REFUSED: accept.sh rejected the container"
holds "the rejected container leaves the image untouched" [ "$(sha "$img")" = "$before" ]
size=$(wc -c <"$pki/good.bin")
size=$((size + 0))
run env WP_ENV_OFFSET=$((32768 + size - 1)) "$PLACE" "$img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a container one byte over the extent is refused" 1 "does not fit before the environment"
holds "the oversize container leaves the image untouched" [ "$(sha "$img")" = "$before" ]
run "$PLACE" /dev/null "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a character device is refused" 2 "is a device"
ln -s "$img" "$TMP_ROOT/link.img"
run "$PLACE" "$TMP_ROOT/link.img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a symlink image path is refused" 1 "REFUSED: $TMP_ROOT/link.img is a symlink"
holds "the symlink refusal prints no traceback" [ "${OUT/Traceback/}" = "$OUT" ]
holds "the symlink refusal leaves the target untouched" [ "$(sha "$img")" = "$before" ]
run "$PLACE" "$img" "$pki/good.bin"
check "too few arguments is a usage error" 2 "usage: wic-place.sh"
head -c 200000 "$TMP_ROOT/orig.img" >"$TMP_ROOT/short.img"
run "$PLACE" "$TMP_ROOT/short.img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "an image that ends inside the extent is refused" 1 "ends inside the u-boot extent"

# A write that fails part way through the extent: the old extent is put back
# and the image is byte for byte what it was.
run env WP_TEST_SEAMS=1 WP_TEST_WRITE_FAIL_AFTER=1024 "$PLACE" "$img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a write that fails part way is refused" 1 "the write stopped after 1024 bytes" \
	"REFUSED: the write failed (exit 1); the old extent is restored"
holds "the failed write leaves the image as it was" [ "$(sha "$img")" = "$before" ]
holds "the failed write prints no restore failure" [ "${OUT/did not restore/}" = "$OUT" ]

# A failed write whose restore fails too: the changed-image exit code, never 1.
run env WP_TEST_SEAMS=1 WP_TEST_WRITE_FAIL_AFTER=1024 WP_TEST_RESTORE_FAIL=1 "$PLACE" "$img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a failed restore exits 3" 3 "the restore failed" \
	"FAILED and the old extent did not restore: $img is changed"
holds "a failed restore does not print the restored line" [ "${OUT/old extent is restored/}" = "$OUT" ]
cp "$TMP_ROOT/orig.img" "$img"

# The seams take effect only with WP_TEST_SEAMS=1. Without it a set seam is
# named on stderr and ignored: the run places the container as a run with no
# seam does. Each run places into its own copy of the original image.
# seamrun <name> <env assignment>...: wic-place.sh ($wp, default $PLACE) on a
# fresh copy $TMP_ROOT/<name>.img with its record beside it.
seamrun() {
	local name=$1
	shift
	cp "$TMP_ROOT/orig.img" "$TMP_ROOT/$name.img"
	run env WP_RECORD="$TMP_ROOT/$name.record" "$@" "${wp:-$PLACE}" "$TMP_ROOT/$name.img" \
		"$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
}
seamrun plain
check "a run with no seam places the container" 0 "wic-place: OK"
holds "a run with no seam names no ignored seam" [ "${OUT/is ignored/}" = "$OUT" ]
placed=$(sha "$TMP_ROOT/plain.img")
holds "a run with no seam changes the image" [ "$placed" != "$before" ]
# (a) the write seam without the gate.
seamrun ungated-write WP_TEST_WRITE_FAIL_AFTER=1024
check "a write seam without WP_TEST_SEAMS=1 is ignored" 0 "wic-place: OK" \
	"wic-place: WP_TEST_WRITE_FAIL_AFTER is ignored: test seams need WP_TEST_SEAMS=1"
holds "a write seam without the gate places the image a run with no seam places" \
	[ "$(sha "$TMP_ROOT/ungated-write.img")" = "$placed" ]
# (b) the write and restore seams without the gate.
seamrun ungated-pair WP_TEST_WRITE_FAIL_AFTER=1024 WP_TEST_RESTORE_FAIL=1
check "write and restore seams without WP_TEST_SEAMS=1 are ignored" 0 "wic-place: OK" \
	"wic-place: WP_TEST_WRITE_FAIL_AFTER is ignored" "wic-place: WP_TEST_RESTORE_FAIL is ignored"
holds "write and restore seams without the gate place the image a run with no seam places" \
	[ "$(sha "$TMP_ROOT/ungated-pair.img")" = "$placed" ]
# (c) the same pair with the gate: the restore-failure case above.
seamrun gated-pair WP_TEST_SEAMS=1 WP_TEST_WRITE_FAIL_AFTER=1024 WP_TEST_RESTORE_FAIL=1
check "write and restore seams with WP_TEST_SEAMS=1 take effect" 3 "the restore failed" \
	"FAILED and the old extent did not restore: $TMP_ROOT/gated-pair.img is changed"
holds "seams with the gate name no ignored seam" [ "${OUT/is ignored/}" = "$OUT" ]
# The gate is the switch: a copy of wic-place.sh (in a copy of scripts/ahab, so
# its siblings resolve) with the gate test removed lets the write seam take
# effect without WP_TEST_SEAMS=1, and case (a) fails.
mut="$TMP_ROOT/mut"
mkdir -p "$mut/scripts"
cp -R "$ROOT/scripts/ahab" "$mut/scripts/ahab"
cp "$ROOT/scripts/platform-image-wic-layout.py" "$mut/scripts/"
gate="if [ \"\${WP_TEST_SEAMS:-}\" != 1 ]; then"
src=$(<"$PLACE")
holds "wic-place.sh has the gate test" [ "${src/"$gate"/}" != "$src" ]
printf '%s\n' "${src/"$gate"/if false; then}" >"$mut/scripts/ahab/wic-place.sh"
holds "the copy without the gate test differs from wic-place.sh" \
	[ "$(sha "$mut/scripts/ahab/wic-place.sh")" != "$(sha "$PLACE")" ]
wp="$mut/scripts/ahab/wic-place.sh" seamrun mutant-write WP_TEST_WRITE_FAIL_AFTER=1024
check "without the gate test the write seam takes effect (case (a) fails)" 1 \
	"the write stopped after 1024 bytes"
holds "without the gate test the image is not the placed one" \
	[ "$(sha "$TMP_ROOT/mutant-write.img")" != "$placed" ]
rm -rf "$mut"

# Signals, made deterministic with WP_TEST_PAUSE_DIR: the write and the
# restore stop at a marker file until the test lets them go on, and the test
# signals only the PID it started. A background command of a script starts with
# SIGINT ignored, which bash cannot trap, so a python shim puts it back first.
pause="$TMP_ROOT/pause"
# bgc: the container start_place places.
bgc="$pki/good.bin"
# grp: what start_place runs the python shim under; start_group sets it to
# setsid for one run.
grp=()
# start_place <env assignment>...: wic-place.sh in the background, PID in BG.
start_place() {
	rm -rf "$pause"
	mkdir -p "$pause"
	env WP_TEST_SEAMS=1 WP_TEST_PAUSE_DIR="$pause" "$@" "${grp[@]}" python3 -I -c '
import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])
' "$PLACE" "$img" "$bgc" "$pki/p.policy" "$pki/p.yaml" >"$TMP_ROOT/bg.out" 2>&1 &
	BG=$!
}
# await <name>: the seam is paused at <name> (2 minutes at most).
await() {
	local i
	for i in $(seq 1 2400); do
		[ ! -e "$pause/$1.paused" ] || return 0
		sleep 0.05
	done
	fail "wic-place.sh never paused at $1"
	return 1
}
go() { touch "$pause/$1.go"; }

# start_group <env assignment>...: start_place with the run in a process group
# of its own (setsid, which does not fork here: a background job of this
# non-interactive shell is not a group leader), so BG is the group id and a
# kill to -BG reaches every child, as a Ctrl-C at a terminal does.
start_group() {
	grp=(setsid)
	start_place "$@"
	grp=()
}
# pgid <pid>: field 5 of /proc/<pid>/stat (the fields after the command name,
# which is in parentheses and may hold spaces).
pgid() {
	local s g
	s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
	read -r _ _ g _ <<<"${s##*) }"
	echo "$g"
}
# group_kill <signal>: the signal to the whole process group of BG, once the
# test has seen that BG is the group id.
group_kill() {
	holds "the run is in a process group of its own (SIG$1)" [ "$(pgid "$BG")" = "$BG" ]
	kill -s "$1" -- -"$BG" || fail "kill -s $1 to the process group $BG failed"
}
# end_place: wait for the background run; RC and OUT as run sets them.
end_place() {
	go write
	go restore
	RC=0
	wait "$BG" || RC=$?
	OUT=$(cat "$TMP_ROOT/bg.out")
}

for sig in TERM:143 INT:130 HUP:129; do
	start_place
	if await write; then
		kill -s "${sig%:*}" "$BG"
		go write
		await restore || true
	fi
	end_place
	check "SIG${sig%:*} during the write exits ${sig#*:} with the old extent restored" "${sig#*:}" \
		"REFUSED: the write failed (exit ${sig#*:}); the old extent is restored"
	holds "SIG${sig%:*} during the write leaves the image as it was" [ "$(sha "$img")" = "$before" ]
	cp "$TMP_ROOT/orig.img" "$img"
done

# A second signal during the restore cannot end the script before its result
# line: once with a restore that works, once with one that fails.
for want in restored changed; do
	if [ "$want" = restored ]; then start_place; else start_place WP_TEST_RESTORE_FAIL=1; fi
	if await write; then
		kill -s TERM "$BG"
		go write
		if await restore; then
			kill -s TERM "$BG"
			kill -s INT "$BG"
			kill -s HUP "$BG"
		fi
	fi
	end_place
	if [ "$want" = restored ]; then
		check "signals during the restore still print the restored line" 143 \
			"REFUSED: the write failed (exit 143); the old extent is restored"
		holds "signals during the restore leave the image as it was" [ "$(sha "$img")" = "$before" ]
	else
		check "signals during a failed restore still print that the image is changed" 3 \
			"FAILED and the old extent did not restore: $img is changed"
	fi
	cp "$TMP_ROOT/orig.img" "$img"
done

# A signal to the whole process group during the write, as a Ctrl-C at a
# terminal sends it: the python doing the write gets it too, and the script
# still restores the old extent and exits with the signal's code.
for sig in INT:130 TERM:143; do
	start_group
	if await write; then
		group_kill "${sig%:*}"
		go write
		await restore || true
	fi
	end_place
	check "SIG${sig%:*} to the process group during the write exits ${sig#*:} with the old extent restored" \
		"${sig#*:}" "REFUSED: the write failed (exit ${sig#*:}); the old extent is restored"
	holds "SIG${sig%:*} to the process group during the write leaves the image as it was" \
		[ "$(sha "$img")" = "$before" ]
	cp "$TMP_ROOT/orig.img" "$img"
done

# INT and then TERM to the whole process group while the restore runs: the
# restore's python ignores them as the script does, so the restored line is
# still printed and the image is as it was.
start_group
if await write; then
	group_kill INT
	go write
	if await restore; then
		group_kill INT
		group_kill TERM
	fi
fi
end_place
check "signals to the process group during the restore still print the restored line" 130 \
	"REFUSED: the write failed (exit 130); the old extent is restored"
holds "signals to the process group during the restore leave the image as it was" \
	[ "$(sha "$img")" = "$before" ]
cp "$TMP_ROOT/orig.img" "$img"

# A read-back that fails: the container file changes while the write is paused
# (the write has read it already), so the bytes read back are not the file.
# The old extent is put back, the image is as it was and no record is written.
cp "$pki/good.bin" "$TMP_ROOT/moving.bin"
bgc="$TMP_ROOT/moving.bin"
rm -f "$TMP_ROOT/rb.record"
for want in restored changed; do
	cp "$pki/good.bin" "$bgc"
	if [ "$want" = restored ]; then
		start_place WP_RECORD="$TMP_ROOT/rb.record"
	else
		start_place WP_RECORD="$TMP_ROOT/rb.record" WP_TEST_RESTORE_FAIL=1
	fi
	if await write; then
		printf 'X' | dd of="$bgc" bs=1 seek=100 conv=notrunc 2>/dev/null
	fi
	end_place
	if [ "$want" = restored ]; then
		check "a failed read-back is refused with the old extent restored" 1 \
			"the bytes read back at $start are not the container" \
			"REFUSED: the read-back check failed (exit 1); the old extent is restored"
		holds "a failed read-back leaves the image as it was" [ "$(sha "$img")" = "$before" ]
	else
		check "a failed read-back whose restore fails exits 3" 3 "the restore failed" \
			"FAILED and the old extent did not restore: $img is changed"
		holds "a failed read-back and restore print no restored line" [ "${OUT/old extent is restored/}" = "$OUT" ]
	fi
	holds "a failed read-back ($want) writes no record" [ ! -e "$TMP_ROOT/rb.record" ]
	cp "$TMP_ROOT/orig.img" "$img"
done
bgc="$pki/good.bin"

# After the read-back passes the new container is in place: signals are
# ignored until the record is written, and a failed hash exits 3. A sha256sum
# shim stops at the second hash of the image (the one after the placement),
# makes hash.paused and waits for hash.go, or fails there in fail mode.
shim="$TMP_ROOT/shim"
mkdir -p "$shim"
real_sha=$(command -v sha256sum)
cat >"$shim/sha256sum" <<'SHIM'
#!/usr/bin/env bash
if [ "${1:-}" = "$WP_SHIM_IMAGE" ]; then
	n=0
	[ ! -f "$WP_TEST_PAUSE_DIR/hash.count" ] || n=$(cat "$WP_TEST_PAUSE_DIR/hash.count")
	n=$((n + 1))
	echo "$n" >"$WP_TEST_PAUSE_DIR/hash.count"
	if [ "$n" = 2 ]; then
		[ "$WP_SHIM_MODE" != fail ] || { echo "sha256sum: test: the hash failed" >&2; exit 1; }
		: >"$WP_TEST_PAUSE_DIR/hash.paused"
		i=0
		while [ ! -e "$WP_TEST_PAUSE_DIR/hash.go" ] && [ "$i" -lt 1200 ]; do
			sleep 0.05
			i=$((i + 1))
		done
	fi
fi
exec "$WP_SHIM_REAL" "$@"
SHIM
chmod +x "$shim/sha256sum"
shimenv=(PATH="$shim:$PATH" WP_SHIM_IMAGE="$img" WP_SHIM_REAL="$real_sha")

rm -f "$TMP_ROOT/sig.record"
start_place "${shimenv[@]}" WP_SHIM_MODE=pause WP_RECORD="$TMP_ROOT/sig.record"
go write
if await hash; then
	kill -s TERM "$BG"
	kill -s INT "$BG"
	kill -s HUP "$BG"
fi
go hash
end_place
check "signals after the read-back passes do not stop the placement" 0 "wic-place: OK" \
	"image sha256 before: $before" "image sha256 after: $(sha "$img")"
read -r _ _ n_cont _ <<<"$(parts "$img")"
holds "signals after the read-back leave the new container in place" [ "$n_cont" = "$(sha "$pki/good.bin")" ]
holds "signals after the read-back: the record has the before hash" \
	[ "$(grep -c "^image sha256 before: $before\$" "$TMP_ROOT/sig.record" 2>/dev/null)" = 1 ]
holds "signals after the read-back: the record has the after hash" \
	[ "$(grep -c "^image sha256 after: $(sha "$img")\$" "$TMP_ROOT/sig.record" 2>/dev/null)" = 1 ]
cp "$TMP_ROOT/orig.img" "$img"

# The same with INT to the whole process group while the hash shim holds the
# run: the shim and its children ignore it as the script does, and the run
# ends with OK, the new container in place and a complete record.
rm -f "$TMP_ROOT/grp.record"
start_group "${shimenv[@]}" WP_SHIM_MODE=pause WP_RECORD="$TMP_ROOT/grp.record"
go write
if await hash; then
	group_kill INT
fi
go hash
end_place
check "INT to the process group after the read-back passes does not stop the placement" 0 "wic-place: OK" \
	"image sha256 before: $before" "image sha256 after: $(sha "$img")"
read -r _ _ n_cont _ <<<"$(parts "$img")"
holds "INT to the process group after the read-back leaves the new container in place" \
	[ "$n_cont" = "$(sha "$pki/good.bin")" ]
holds "INT to the process group after the read-back: the record has the before hash" \
	[ "$(grep -c "^image sha256 before: $before\$" "$TMP_ROOT/grp.record" 2>/dev/null)" = 1 ]
holds "INT to the process group after the read-back: the record has the after hash" \
	[ "$(grep -c "^image sha256 after: $(sha "$img")\$" "$TMP_ROOT/grp.record" 2>/dev/null)" = 1 ]
cp "$TMP_ROOT/orig.img" "$img"

start_place "${shimenv[@]}" WP_SHIM_MODE=fail WP_RECORD="$TMP_ROOT/fail.record"
end_place
check "a failed hash after the placement exits 3" 3 "the hash failed" \
	"FAILED after the container was placed (exit 1): $img is changed"
holds "a failed hash after the placement prints no OK" [ "${OUT/wic-place: OK/}" = "$OUT" ]
cp "$TMP_ROOT/orig.img" "$img"

# The record is written, then printing it fails (a cat stub that fails on the
# work copy of the record, as on a closed stdout): the message names the step.
catshim="$TMP_ROOT/catshim"
mkdir -p "$catshim"
real_cat=$(command -v cat)
cat >"$catshim/cat" <<'SHIM'
#!/usr/bin/env bash
case "${1:-}" in
*/record) echo "cat: write error: Broken pipe" >&2; exit 1 ;;
esac
exec "$WP_SHIM_REAL_CAT" "$@"
SHIM
chmod +x "$catshim/cat"
rm -f "$TMP_ROOT/print.record"
run env PATH="$catshim:$PATH" WP_SHIM_REAL_CAT="$real_cat" WP_RECORD="$TMP_ROOT/print.record" \
	"$PLACE" "$img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a failed print after the record exits 3 and names the step" 3 \
	"wic-place: FAILED after the record was written to $TMP_ROOT/print.record (exit 1): $img is changed; printing the record or OK failed"
holds "a failed print after the record does not say no record was written" \
	[ "${OUT/no complete record was written/}" = "$OUT" ]
holds "a failed print after the record prints no OK" [ "${OUT/wic-place: OK/}" = "$OUT" ]
holds "a failed print after the record: the record has the image" \
	[ "$(grep -c "^image: $img\$" "$TMP_ROOT/print.record" 2>/dev/null)" = 1 ]
holds "a failed print after the record: the record has the before hash" \
	[ "$(grep -c "^image sha256 before: $before\$" "$TMP_ROOT/print.record" 2>/dev/null)" = 1 ]
holds "a failed print after the record: the record has the after hash" \
	[ "$(grep -c "^image sha256 after: $(sha "$img")\$" "$TMP_ROOT/print.record" 2>/dev/null)" = 1 ]
cp "$TMP_ROOT/orig.img" "$img"

# The copy into the record path fails (its directory does not exist): no
# complete record was written.
run env WP_RECORD="$TMP_ROOT/no-such-dir/x.record" \
	"$PLACE" "$img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "a failed record copy exits 3" 3 \
	"FAILED after the container was placed (exit 1): $img is changed and no complete record was written"
holds "a failed record copy prints no OK" [ "${OUT/wic-place: OK/}" = "$OUT" ]
holds "a failed record copy does not say the record was written" \
	[ "${OUT/after the record was written/}" = "$OUT" ]
cp "$TMP_ROOT/orig.img" "$img"

# Placement.
run env WP_RECORD="$TMP_ROOT/place.record" "$PLACE" "$img" "$pki/good.bin" "$pki/p.policy" "$pki/p.yaml"
check "the good container is placed" 0 "wic-place: OK" "image sha256 before: $before" \
	"image sha256 after: $(sha "$img")" "container sha256: $(sha "$pki/good.bin")"
read -r o_head o_tail _ _ <<<"$(parts "$TMP_ROOT/orig.img")"
read -r n_head n_tail n_cont n_fill <<<"$(parts "$img")"
holds "the bytes at the offset are the signed container" [ "$n_cont" = "$(sha "$pki/good.bin")" ]
holds "the rest of the extent is zero" [ "$n_fill" = zero ]
holds "every byte before the extent is unchanged" [ "$o_head" = "$n_head" ]
holds "every byte after the extent is unchanged" [ "$o_tail" = "$n_tail" ]
holds "the image size is unchanged" [ "$(wc -c <"$img")" = "$(wc -c <"$TMP_ROOT/orig.img")" ]
holds "the record file is written" [ -s "$TMP_ROOT/place.record" ]

finish
