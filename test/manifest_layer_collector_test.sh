#!/usr/bin/env bash
# manifest_layer_collector_test.sh: scripts/manifest-board-layers/collect-layers.sh
# with the real scripts/device-lifecycle/collect-evidence.sh, against doubles of the
# enclave command and of every tpm2_* tool. The result is judged by
# scripts/manifest-evidence-capture-check.py. No board, no TPM, no enclave.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=test/lib.sh
source "$here/lib.sh"

before=$(cd "$ROOT" && git status --porcelain --ignored)
COLLECT="$ROOT/scripts/manifest-board-layers/collect-layers.sh"
CHECK="$ROOT/scripts/manifest-evidence-capture-check.py"
FIXTURE="$ROOT/test/manifest_board_layers/capture_fixture.py"
GOOD="$ROOT/test/fixtures/manifest-evidence/good"
export FIXTURE
export W="$TMP_ROOT/w"
export LOG="$W/calls.log"
BIN="$W/bin"
mkdir -p "$BIN" "$W/out"
NONCE=$(<"$GOOD/nonce.hex")
OTHER=f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff
HANDLE=0x81010001

# What the doubles return: per nonce the signed region and its signature, the EK, the
# entry the quote double appends to each list, and the event log without its last event.
python3 -I - "$W" "$FIXTURE" "$NONCE" "$OTHER" <<'EOF'
import base64, importlib.util, json, os, sys

w, helper, *nonces = sys.argv[1:]
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("capture_fixture", helper)
fx = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fx)


def put(name, data):
    with open(os.path.join(w, name), "wb") as f:
        f.write(data)


def unb64(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


for nonce in nonces:
    ele = json.loads(fx.bundle(bytes.fromhex(nonce)))["ele_attestation"]
    put(f"signed.{nonce}", unb64(ele["signed"]))
    put("signature", unb64(ele["signature"]))
put("ek.tss", fx.EK_PUBLIC)
put("ima.entry", fx.ima_entry(b"ima-ng", b"sha256:\0" + b"\x77" * 32, b"/usr/bin/after-the-quote\0"))
log = fx.event_log()
last = 12 + 22 + 34 + 4 + 4  # the header, two digests, the size and the data of the separator event
put("event.start", log[:-last])
put("event.entry", log[-last:])
EOF

cat >"$BIN/ele-attest" <<'EOF'
#!/usr/bin/env bash
echo "ele-attest $1" >>"$LOG"
[ "${FAIL:-}" != ele ] || exit 1
cp "$W/signed.$1" "$2" && cp "$W/signature" "$3"
EOF
cat >"$BIN/tpm2_readpublic" <<'EOF'
#!/usr/bin/env bash
echo "tpm2_readpublic $*" >>"$LOG"
key='' out='' format=''
while [ $# -gt 0 ]; do
	case "$1" in
	-c) key=$2 ;;
	-f) format=$2 ;;
	-o) out=$2 ;;
	*) exit 9 ;;
	esac
	shift 2
done
[ "$format" = tss ] || exit 9
case "$key" in
0x81010001) cp "$W/ek.tss" "$out" ;;
"$W/quote key.ctx" | 0x81010002)
	[ "${FAIL:-}" != readpublic ] || exit 1
	cp "$AK" "$out"
	;;
*) exit 9 ;;
esac
EOF
# The quote double: the helper's quote over the qualifying data it was given, then one
# entry more in each list, as a board that keeps running adds them.
cat >"$BIN/tpm2_quote" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
echo "tpm2_quote $*" >>"$LOG"
declare -A opt=()
while [ $# -gt 0 ]; do
	case "$1" in
	-c | -l | -q | -m | -s | -f | -o | -F) opt[$1]=$2 ;;
	*) exit 9 ;;
	esac
	shift 2
done
[ "${opt[-f]}" = tss ] && [ "${opt[-F]}" = serialized ] || exit 9
[ "${opt[-l]}" = sha256:0,1,2,3,4,5,6,7,8,9,10 ] || exit 9
dir=$(mktemp -d "$W/quote.XXXXXX")
cd "$dir"
python3 -I "$FIXTURE" quote "${opt[-q]}"
cp quote.msg "${opt[-m]}"
[ "${FAIL:-}" != quote ] || exit 1
[ "${FAIL:-}" != term ] || kill -TERM "$PPID"
cp quote.sig "${opt[-s]}"
[ "${FAIL:-}" = no-pcrs ] || cp quote.pcrs "${opt[-o]}"
cat "$W/ima.entry" >>"$W/ima"
cat "$W/event.entry" >>"$W/events"
[ "${FAIL:-}" != log-gone ] || rm "$W/events"
[ "${FAIL:-}" != list-gone ] || rm "$W/ima"
[ "${FAIL:-}" != cert-empty ] || : >"$W/cert.der"
[ "${FAIL:-}" != out-appears ] || mkdir "$W/out/cap"
EOF
# Every other TPM tool: the names this machine has, and a list for one that has none.
{
	compgen -c tpm2 || true
	compgen -c tss2 || true
	printf 'tpm2_%s\n' createek createak createprimary create load loadexternal evictcontrol flushcontext \
		nvdefine nvwrite nvread nvextend nvundefine pcrextend pcrevent pcrreset pcrread clear changeauth \
		startauthsession getekcertificate activatecredential sign certify checkquote getcap
} >"$W/names"
while IFS= read -r name; do
	case "$name" in tpm2_quote | tpm2_readpublic) continue ;; esac
	# shellcheck disable=SC2016 # the double expands $* and $LOG
	printf '#!/usr/bin/env bash\necho "FORBIDDEN %s $*" >>"$LOG"\nexit 1\n' "$name" >"$BIN/$name"
done <"$W/names"
chmod +x "$BIN"/*
export PATH="$BIN:$PATH"
export AK="$GOOD/ak.pub"
export ELE_ATTEST_CMD="$BIN/ele-attest"
export COLLECT_EVIDENCE_CMD="$ROOT/scripts/device-lifecycle/collect-evidence.sh"

# fresh: the board's files as they are before a run, an empty record and no capture.
fresh() {
	cat "$LOG" >>"$W/all.log" 2>/dev/null || true
	: >"$LOG"
	rm -rf "$W/out"
	mkdir "$W/out"
	cp "$GOOD/ima-list.raw" "$W/ima"
	cp "$W/event.start" "$W/events"
	cp "$GOOD/ek-cert.der" "$W/cert.der"
	echo context >"$W/quote key.ctx"
}
args=(--response-version 3 --ek-handle "$HANDLE" --ek-template test-template --quote-key "$W/quote key.ctx"
	--pcrs "sha256:0,1,2,3,4,5,6,7,8,9,10" --ek-cert "$W/cert.der" --event-log "$W/events" --ima-list "$W/ima")
fuses() { cp "$GOOD/fuses-before.txt" "$GOOD/fuses-after.txt" "$1/"; }

# A good run, judged by the check.
expect "the collector is executable" test -x "$COLLECT"
fresh
run "$COLLECT" --nonce "$NONCE" "${args[@]}" -o "$W/out/cap"
check "good run" 0 "collect-layers: wrote $W/out/cap"
expect "good run: the capture directory only" test "$(ls -A "$W/out")" = cap
run ls -A "$W/out/cap"
check "good run: ten files" 0
expect "good run: the ten files by name" test "$(tr '\n' ' ' <<<"$OUT")" = \
	"ak.pub args.txt bundle.json ek-cert.der event-log.raw ima-list.raw nonce.hex quote.msg quote.pcrs quote.sig "
for f in ak.pub bundle.json ek-cert.der event-log.raw nonce.hex quote.msg quote.pcrs quote.sig; do
	expect "good run: $f is the stored one" cmp "$W/out/cap/$f" "$GOOD/$f"
done
cat "$GOOD/ima-list.raw" "$W/ima.entry" >"$W/ima.want"
expect "good run: the list holds the entry added after the quote" cmp "$W/out/cap/ima-list.raw" "$W/ima.want"
expect "good run: args.txt" test "$(<"$W/out/cap/args.txt")" = "response_version=3
ek_handle=$HANDLE
ek_template=test-template
quote_key=$W/quote key.ctx
pcrs=sha256:0,1,2,3,4,5,6,7,8,9,10
ek_cert=$W/cert.der
event_log=$W/events
ima_list=$W/ima"
mapfile -t calls <"$LOG"
if [ "${#calls[@]}" -eq 4 ] && [ "${calls[0]}" = "ele-attest $NONCE" ] &&
	[[ "${calls[1]}" == "tpm2_readpublic -c $HANDLE "* ]] &&
	[[ "${calls[2]}" == "tpm2_quote -c $W/quote key.ctx "*" -q $NONCE "* ]] &&
	[[ "${calls[3]}" == "tpm2_readpublic -c $W/quote key.ctx "* ]]; then
	pass "good run: attestation, EK, quote, quoting key, and no other call"
else
	fail "good run: attestation, EK, quote, quoting key, and no other call" "${calls[*]}"
fi
run python3 -I "$CHECK" "$W/out/cap"
check "without the fuse readings the check fails" 1 "FAIL files:" "FAIL fuses-unchanged:"
fuses "$W/out/cap"
run python3 -I "$CHECK" "$W/out/cap"
check "with the fuse readings every check passes" 0 "PASS files:" "PASS fuses-unchanged:"

# A second run under another nonce; its quote in the first capture is refused.
mv "$W/out/cap" "$W/first"
fresh
run "$COLLECT" --nonce "$OTHER" "${args[@]}" --quote-key 0x81010002 -o "$W/out/cap/"
check "a second nonce, a handle as the quoting key" 0 "wrote"
fuses "$W/out/cap"
run python3 -I "$CHECK" "$W/out/cap"
check "the second capture passes every check" 0
cp "$W/out/cap"/quote.* "$W/first/"
run python3 -I "$CHECK" "$W/first"
check "the first capture with the second quote fails" 1 "FAIL quote-nonce:"
mapfile -t failing < <(grep '^FAIL' <<<"$OUT")
expect "the second quote fails no other check" test "${#failing[@]}" -eq 1

# A failed step names itself, exits 1 and leaves no directory.
breaks() { # FAIL value, text
	fresh
	run env FAIL="$1" "$COLLECT" --nonce "$NONCE" "${args[@]}" -o "$W/out/cap"
	check "$1: names the step" 1 "collect-layers: step failed: $2"
	expect "$1: no directory is left" test -z "$(ls -A "$W/out")"
}
breaks ele "the evidence bundle"
expect "ele: no quote is taken" test "$(<"$LOG")" = "ele-attest $NONCE"
breaks quote "tpm2_quote"
breaks no-pcrs "tpm2_quote (quote.pcrs is missing or empty)"
breaks readpublic "tpm2_readpublic of the quoting key"
breaks log-gone "the copy of the event log"
breaks list-gone "the copy of the IMA list"
breaks cert-empty "the copy of the EK certificate"
fresh
run env FAIL=out-appears "$COLLECT" --nonce "$NONCE" "${args[@]}" -o "$W/out/cap"
check "OUT_DIR appears during the run" 1 "step failed: the rename"
expect "OUT_DIR appears during the run: it stays empty and alone" \
	test "$(ls -A "$W/out")$(ls -A "$W/out/cap")" = cap
fresh
run env FAIL=term "$COLLECT" --nonce "$NONCE" "${args[@]}" -o "$W/out/cap"
check "a terminated run" 143
expect "a terminated run: no directory is left" test -z "$(ls -A "$W/out")"

# A refused argument: exit 2 before any command runs, and no directory. The option
# under test comes last, so it replaces the good value.
refused() { # name, text, then arguments or env assignments
	local name=$1 text=$2
	shift 2
	fresh
	run env "$@"
	check "refused: $name" 2 "$text"
	expect "refused: $name: no command ran" test ! -s "$LOG"
	expect "refused: $name: no directory is left" test -z "$(ls -A "$W/out")"
}
good=("$COLLECT" --nonce "$NONCE" "${args[@]}" -o "$W/out/cap")
refused "no ELE_ATTEST_CMD" "ELE_ATTEST_CMD is not set" -u ELE_ATTEST_CMD "${good[@]}"
refused "no COLLECT_EVIDENCE_CMD" "COLLECT_EVIDENCE_CMD is not set" -u COLLECT_EVIDENCE_CMD "${good[@]}"
refused "no nonce" "usage:" "$COLLECT" "${args[@]}" -o "$W/out/cap"
refused "no OUT_DIR" "usage:" "$COLLECT" --nonce "$NONCE" "${args[@]}"
for option in --quote-key --pcrs --ek-cert; do
	refused "$option is empty" "usage:" "${good[@]}" "$option" ""
done
refused "an unknown option" "usage:" "${good[@]}" --verify yes
refused "an option without a value" "--nonce needs a value" "${good[@]}" --nonce
for n in 0011 "${NONCE}00" zz112233445566778899aabbccddeeff F0F1F2F3F4F5F6F7F8F9FAFBFCFDFEFF; do
	refused "nonce $n" "--nonce must be 32 lowercase hex digits" "${good[@]}" --nonce "$n"
done
refused "a second line in the nonce" "--nonce: a control character" "${good[@]}" --nonce "$NONCE"$'\nx'
refused "response version 4" "--response-version must be" "${good[@]}" --response-version 4
refused "a transient EK handle" "--ek-handle must be" "${good[@]}" --ek-handle 0x80000001
refused "a template with a quote" "--ek-template must match" "${good[@]}" --ek-template 'a"b'
for p in sha256 sha256: sha256:24 'sha256:0,' sha256:all md5:0 "sha256:0 sha1:0" sha256:0+; do
	refused "selection '$p'" "--pcrs must name" "${good[@]}" --pcrs "$p"
done
for option in --quote-key --ek-cert --event-log --ima-list; do
	refused "$option names no file" "$option: $W/none is not a readable file" "${good[@]}" "$option" "$W/none"
	refused "$option names a directory" "$option: $W is not a readable file" "${good[@]}" "$option" "$W"
done
refused "the parent of OUT_DIR is missing" "$W/none is not a directory" "${good[@]}" -o "$W/none/cap"

# An existing OUT_DIR is refused and stays as it was.
fresh
mkdir "$W/out/cap"
echo mine >"$W/out/cap/file"
ln -s nowhere "$W/out/link"
for o in cap cap/ cap/file link; do
	run "${good[@]}" -o "$W/out/$o"
	check "existing OUT_DIR $o" 2 "exists; -o names a new directory"
done
expect "existing OUT_DIR: no command ran" test ! -s "$LOG"
expect "existing OUT_DIR: nothing is added" test "$(ls -A "$W/out" "$W/out/cap")" = "$W/out:
cap
link

$W/out/cap:
file"

fresh
expect "no other TPM tool was called in any run" test -z "$(grep -v -E '^(ele-attest|tpm2_quote|tpm2_readpublic) ' "$W/all.log")"

after=$(cd "$ROOT" && git status --porcelain --ignored)
if [ "$before" = "$after" ]; then pass "the clone is unchanged"; else fail "the clone is unchanged" "$after"; fi
finish
