# shellcheck shell=bash
# test/lib.sh: shared helpers for the test/*_test.sh suites. Source it.
# A missing tool fails the test by name. Left out where they cannot run: checks that need a user other than
# root, a writable checkout, curl, PyYAML (outside CI), the vendor client source, dtc or cpio.
# REQUIRE_ELE_SRC=1, REQUIRE_DTC=1 and REQUIRE_CPIO=1 turn the last three into failures.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT
FAILS=0
OUT=
RC=0

# run <cmd...>: runs the command, keeps its combined output in OUT and its
# exit code in RC.
run() {
	RC=0
	OUT=$("$@" 2>&1) || RC=$?
}

pass() { echo "ok   $1"; }
fail() {
	echo "FAIL $1"
	[ -z "${2:-}" ] || echo "     $2"
	FAILS=$((FAILS + 1))
}

# expect_rc <name> <rc>: the last run exited <rc> ("nonzero" for any but 0).
expect_rc() {
	if [ "$2" = nonzero ] && [ "$RC" -ne 0 ]; then
		return 0
	elif [ "$2" = "$RC" ]; then
		return 0
	fi
	fail "$1" "exit $RC, want $2; output: $OUT"
	return 1
}

# expect_out <name> <substring>: the last run's output holds <substring>.
expect_out() {
	if [[ "$OUT" == *"$2"* ]]; then
		return 0
	fi
	fail "$1" "output lacks '$2'; output: $OUT"
	return 1
}

# check <name> <rc> [substring...]: expect_rc and every expect_out, then pass.
check() {
	local name=$1 rc=$2 s
	shift 2
	expect_rc "$name" "$rc" || return 0
	for s in "$@"; do expect_out "$name" "$s" || return 0; done
	pass "$name"
}

# expect <name> <command...>: passes when the command succeeds.
expect() {
	local name=$1
	shift
	if "$@"; then pass "$name"; else fail "$name"; fi
}

# fixture_repo <dir>: a git repository holding a copy of the Makefile, the
# scripts, the tests, the Dockerfile and platform-image (the fTPM NV selector in
# optee-ftpm-flags.inc and the TA recipe, which scripts/secure-world-build.sh
# reads even for --check-lock), everything staged.
fixture_repo() {
	mkdir -p "$1"
	cp -R "$ROOT/Makefile" "$ROOT/scripts" "$ROOT/test" "$ROOT/build" "$ROOT/platform-image" "$1/"
	git -C "$1" init -q
	git -C "$1" add -A
}

# joined_oei <out> <oei> <imem> <dmem> <imem_qb> <dmem_qb>: joins the five files
# into <out> as an OEI with its memory training firmware, and prints the five
# oei_part_ lines of build-info.txt.
joined_oei() {
	local out=$1 part f n v at=0 i
	local -a sizes=()
	shift
	for f in "$@"; do sizes+=($(($(wc -c <"$f")))); done
	: >"${out:?}"
	i=0
	for part in oei imem dmem imem_qb dmem_qb; do
		case $part in imem*)
			for n in "${sizes[i]}" "${sizes[i + 1]}"; do
				printf -v v '\\%03o\\%03o\\%03o\\%03o' $((n & 255)) $((n >> 8 & 255)) $((n >> 16 & 255)) $((n >> 24 & 255))
				printf '%b' "${v//\\/\\0}" >>"${out:?}"
			done
			at=$((at + 8))
			;;
		esac
		f=$1
		shift
		cat "$f" >>"${out:?}"
		v=$(sha256sum <"$f")
		echo "oei_part_$part=${f##*/} $at ${sizes[i]} ${v%% *}"
		at=$((at + sizes[i]))
		n=0
		case $part in oei) n=$((-at & 3)) ;; dmem_qb) n=$((-at & 7)) ;; esac
		head -c "$n" /dev/zero >>"${out:?}"
		at=$((at + n))
		i=$((i + 1))
	done
}

# finish: the suite's verdict.
finish() {
	if [ "$FAILS" -ne 0 ]; then
		echo "$FAILS failed"
		exit 1
	fi
	echo "all passed"
}
