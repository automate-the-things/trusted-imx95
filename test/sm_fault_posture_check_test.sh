#!/usr/bin/env bash
# Tests for scripts/sm-fault-posture-check.py: synthetic System Manager
# configurations written at run time (no imx-sm file or excerpt is kept here),
# in the LMn / FAULT_<name> OWNER, reaction=<r>[, lm=<n>] / WDOGn OWNER shape
# of the patched configs/other/mx95frdm-pro.cfg. Offline, read-only.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHK="$ROOT/scripts/sm-fault-posture-check.py"
LOCK="$TMP_ROOT/sm.lock"
printf '%s\n' '# test lock' 'sm_commit=0123abcd' 'sm_config=test-board' >"$LOCK"

# cfg <name> <m7-reaction> <extra-lm1-lines> <noc: yes|no> <lm2-faults>
# writes $TMP_ROOT/<name>.cfg with three LMs and the items at the values given.
cfg() {
	local f="$TMP_ROOT/$1.cfg" m7=$2 extra=$3 noc=$4 lm2=$5
	{
		echo '# synthetic configuration'
		echo 'OWNER:              perm=sec_rw, api=all'
		echo 'LM0                 name="SM", rpc=none, did=2, safe=feenv'
		echo 'WDOG1               OWNER'
		echo 'WDOG2               OWNER'
		echo 'FAULT_SW3           OWNER, reaction=grp_reset'
		echo 'FAULT_SW4           OWNER, reaction=sys_reset'
		echo 'FAULT_DRAM          OWNER, reaction=sys_reset'
		if [ "$noc" = yes ]; then
			echo 'FAULT_MAIN_NOC      OWNER, reaction=sys_reset'
			echo 'FAULT_MEGA_NOC      OWNER, reaction=sys_reset'
			echo 'FAULT_CENTRAL_NOC   OWNER, reaction=sys_reset'
		fi
		echo 'LM1                 name="M7", rpc=scmi, boot=2, did=4, safe=seenv'
		echo 'WDOG5               OWNER'
		echo "FAULT_M7_LOCKUP     OWNER, reaction=$m7"
		echo 'FAULT_M7_RESET      OWNER, reaction=sys_reset'
		echo 'FAULT_SW0           OWNER, reaction=fusa'
		echo 'FAULT_SW1           OWNER, reaction=sys_reset'
		echo 'FAULT_WDOG5         OWNER, reaction=sys_reset'
		[ -z "$extra" ] || printf '%s\n' "$extra"
		echo 'LM2                 name="AP", rpc=scmi, boot=3, did=3, default'
		echo 'WDOG3               OWNER'
		echo 'WDOG4               OWNER'
		echo 'FAULT_SW2           OWNER, reaction=lm_reset'
		printf '%s\n' "$lm2"
	} >"$f"
}
AP_WDOGS='FAULT_WDOG3         OWNER, reaction=lm_reset
FAULT_WDOG4         OWNER, reaction=lm_reset'

# 1. every item at its closing value.
cfg good sys_reset '' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/good.cfg"
check "all items closed" 0 \
	"sm-fault-posture: $TMP_ROOT/good.cfg (sm_commit 0123abcd, config test-board)" \
	"CLOSED FAULT_M7_LOCKUP got=sys_reset want=sys_reset|sys_shutdown ($TMP_ROOT/good.cfg:14; architecture.md Fault reactions, owner question 241)" \
	"CLOSED FAULT_DRAM got=sys_reset want=sys_reset ($TMP_ROOT/good.cfg:8; architecture.md Fault reactions, owner question 272)" \
	"CLOSED FAULT_CENTRAL_NOC got=sys_reset" \
	"CLOSED S-EENV got=LM1:M7 want=one-LM:M7 ($TMP_ROOT/good.cfg:12;" \
	"INFO LM2:AP.safe got=nseenv(default)" \
	"CLOSED FAULT_WDOG3 got=lm_reset->LM2:AP(from section)" \
	"INFO WDOG5.owner got=LM1:M7 want=- ($TMP_ROOT/good.cfg:13; architecture.md Fault reactions)" \
	"INFO FAULT_SW0 got=fusa@LM1:M7" \
	"INFO FAULT_SW3 got=grp_reset->LM0:SM(from section)@LM0:SM" \
	"SUMMARY sm-fault-posture: 11 closed, 0 open, 0 unknown, 12 info"
run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/good.cfg"
check "all closed --strict exits 0" 0 "11 closed, 0 open, 0 unknown"

# 2. M7 faults on LM-level reactions are open; sys_shutdown closes.
for r in lm_reset lm_shutdown; do
	cfg "m7-$r" "$r" '' yes "$AP_WDOGS"
	run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/m7-$r.cfg"
	check "M7 fault on $r is open" 0 \
		"OPEN FAULT_M7_LOCKUP got=$r->LM1:M7(from section) want=sys_reset|sys_shutdown" \
		"10 closed, 1 open"
	run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/m7-$r.cfg"
	check "M7 fault on $r --strict exits 1" 1 "1 open"
done
cfg m7-shutdown sys_shutdown '' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/m7-shutdown.cfg"
check "M7 fault on sys_shutdown is closed" 0 \
	"CLOSED FAULT_M7_LOCKUP got=sys_shutdown want=sys_reset|sys_shutdown" "11 closed, 0 open"

# 3. no NoC lines: three OPEN lines saying the line is absent.
cfg no-noc sys_reset '' no "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/no-noc.cfg"
check "absent NoC faults are open" 0 \
	"OPEN FAULT_MAIN_NOC got=absent want=sys_reset ($TMP_ROOT/no-noc.cfg: line absent; architecture.md Fault reactions, owner question 272)" \
	"OPEN FAULT_MEGA_NOC got=absent want=sys_reset ($TMP_ROOT/no-noc.cfg: line absent;" \
	"OPEN FAULT_CENTRAL_NOC got=absent want=sys_reset ($TMP_ROOT/no-noc.cfg: line absent;" \
	"8 closed, 3 open, 0 unknown"

# 4. FAULT_DRAM on lm_reset is open.
cfg dram sys_reset '' yes "$AP_WDOGS"
python3 - "$TMP_ROOT/dram.cfg" <<'EOF'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read().replace(
    "FAULT_DRAM          OWNER, reaction=sys_reset", "FAULT_DRAM          OWNER, reaction=lm_reset")
open(p, "w", encoding="utf-8").write(t)
EOF
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/dram.cfg"
check "FAULT_DRAM on lm_reset is open" 0 \
	"OPEN FAULT_DRAM got=lm_reset->LM0:SM(from section) want=sys_reset ($TMP_ROOT/dram.cfg:8;"

# 5. S-EENV: two of them, and one that is not the M7.
cfg two-seenv sys_reset '' yes "$AP_WDOGS"
python3 - "$TMP_ROOT/two-seenv.cfg" <<'EOF'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read().replace("did=3, default", "did=3, default, safe=seenv")
open(p, "w", encoding="utf-8").write(t)
EOF
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/two-seenv.cfg"
check "two S-EENV LMs are open" 0 \
	"OPEN S-EENV got=LM1:M7,LM2:AP want=one-LM:M7 ($TMP_ROOT/two-seenv.cfg:12,19;" \
	"INFO LM2:AP.safe got=seenv want=-"
cfg ap-seenv sys_reset '' yes "$AP_WDOGS"
python3 - "$TMP_ROOT/ap-seenv.cfg" <<'EOF'
import sys
p = sys.argv[1]
t = open(p, encoding="utf-8").read()
t = t.replace("did=4, safe=seenv", "did=4").replace("did=3, default", "did=3, default, safe=seenv")
open(p, "w", encoding="utf-8").write(t)
EOF
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/ap-seenv.cfg"
check "S-EENV not the M7 is open" 0 \
	"OPEN S-EENV got=LM2:AP want=one-LM:M7" "INFO LM1:M7.safe got=nseenv(default)"

# 6. FAULT_WDOG3 with lm= naming the M7 LM: open, the lm= target named.
cfg wdog3-lm sys_reset '' yes 'FAULT_WDOG3         OWNER, reaction=lm_reset, lm=1
FAULT_WDOG4         OWNER, reaction=sys_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/wdog3-lm.cfg"
check "FAULT_WDOG3 lm= the M7 is open" 0 \
	"OPEN FAULT_WDOG3 got=lm_reset->LM1:M7(from lm=1) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/wdog3-lm.cfg:23; owner question 242)" \
	"CLOSED FAULT_WDOG4 got=sys_reset"

# 7. a fault listed twice: both lines reported.
cfg twice sys_reset 'FAULT_M7_RESET      OWNER, reaction=lm_reset' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/twice.cfg"
check "a fault listed twice reports both lines" 0 \
	"CLOSED FAULT_M7_RESET[1/2] got=sys_reset want=sys_reset|sys_shutdown ($TMP_ROOT/twice.cfg:15;" \
	"OPEN FAULT_M7_RESET[2/2] got=lm_reset->LM1:M7(from section) want=sys_reset|sys_shutdown ($TMP_ROOT/twice.cfg:19;"

# 8. a backslash-continued fault line is one line.
cfg cont sys_reset '' yes 'FAULT_WDOG3         OWNER, \
                    reaction=lm_reset  # continued
FAULT_WDOG4         OWNER, reaction=lm_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/cont.cfg"
check "a continued fault line is read as one" 0 \
	"CLOSED FAULT_WDOG3 got=lm_reset->LM2:AP(from section) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/cont.cfg:23;" \
	"CLOSED FAULT_WDOG4 got=lm_reset->LM2:AP(from section) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/cont.cfg:25;" \
	"0 unknown"

# 9. an unreadable FAULT_ line is UNKNOWN with file:line.
cfg unreadable sys_reset 'FAULT_SW5           OWNER reaction lm_reset =' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/unreadable.cfg"
check "an unreadable FAULT_ line is unknown" 0 \
	"UNKNOWN FAULT_SW5 got=unreadable(unreadable line) want=- ($TMP_ROOT/unreadable.cfg:19; architecture.md Fault reactions)" \
	"1 unknown"
run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/unreadable.cfg"
check "an unknown item --strict exits 1" 1 "1 unknown"
cfg bad-reaction 'reboot_now' '' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/bad-reaction.cfg"
check "an unknown reaction is unknown" 0 \
	"UNKNOWN FAULT_M7_LOCKUP got=unreadable(reaction=reboot_now is not a known reaction) want=sys_reset|sys_shutdown ($TMP_ROOT/bad-reaction.cfg:14;"

# 10. --lock values reach the header line; the default lock is the repository's.
printf '%s\n' 'sm_commit=feedface' 'sm_config=other-board' >"$TMP_ROOT/other.lock"
run python3 "$CHK" --lock "$TMP_ROOT/other.lock" "$TMP_ROOT/good.cfg"
check "--lock reaches the header" 0 \
	"sm-fault-posture: $TMP_ROOT/good.cfg (sm_commit feedface, config other-board)"
want_commit=$(python3 -c 'import sys
for l in open(sys.argv[1]):
    if l.startswith("sm_commit="): print(l.split("=", 1)[1].strip())' "$ROOT/system-manager/sm.lock")
run python3 "$CHK" "$TMP_ROOT/good.cfg"
check "the default lock is system-manager/sm.lock" 0 "(sm_commit $want_commit, config mx95frdm-pro)"

# 11. usage errors exit 2.
run python3 "$CHK" "$TMP_ROOT/missing.cfg"
check "a missing file exits 2" 2 "missing.cfg"
printf '%s\n' 'FAULT_DRAM OWNER, reaction=sys_reset' >"$TMP_ROOT/no-lm.cfg"
run python3 "$CHK" "$TMP_ROOT/no-lm.cfg"
check "a file with no LMn line exits 2" 2 "no LMn line"
run python3 "$CHK" --bogus "$TMP_ROOT/good.cfg"
check "an unknown option exits 2" 2 "unrecognized arguments: --bogus"
run python3 "$CHK" --lock "$TMP_ROOT/missing.lock" "$TMP_ROOT/good.cfg"
check "a missing --lock exits 2" 2 "missing.lock"
run python3 "$CHK"
check "no configuration exits 2" 2 "usage:"
run python3 "$CHK" --help
check "--help exits 0" 0 "usage:" "--strict" "--lock"

# 12. the patch still moves the four M7 faults to sys_reset (read-only).
PATCH="$ROOT/system-manager/patches/0001-m7-faults-fail-closed.patch"
for f in FAULT_M7_LOCKUP FAULT_M7_RESET FAULT_SW1 FAULT_WDOG5; do
	expect "0001 patch adds $f on sys_reset" \
		grep -Eq "^\+${f}[[:space:]]+OWNER, reaction=sys_reset\$" "$PATCH"
done

# 13. the file is read as the configtool reads it: macros, includes,
# comments, any FAULT_ word, param() keys.
# subst <file> <old> <new>: replace the first <old> in <file> with <new>.
subst() {
	python3 - "$@" <<'EOF'
import sys
p, old, new = sys.argv[1:4]
t = open(p, encoding="utf-8").read()
if old not in t:
    sys.exit(f"subst: {old!r} not in {p}")
open(p, "w", encoding="utf-8").write(t.replace(old, new, 1))
EOF
}
# a macro supplies lm= on an AP watchdog fault: the M7 is the target.
cfg macro-lm sys_reset 'M7_TARGET:          lm=1' yes 'FAULT_WDOG3         OWNER, reaction=lm_reset, M7_TARGET
FAULT_WDOG4         OWNER, reaction=lm_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-lm.cfg"
check "a macro-supplied lm= is the target" 0 \
	"OPEN FAULT_WDOG3 got=lm_reset->LM1:M7(from lm=1) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/macro-lm.cfg:24;" \
	"CLOSED FAULT_WDOG4 got=lm_reset->LM2:AP(from section)"
run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/macro-lm.cfg"
check "a macro-supplied lm= --strict exits 1" 1 "1 open"
# a macro used before its definition is not expanded (configtool order).
cfg macro-late sys_reset '' yes 'FAULT_WDOG3         OWNER, reaction=lm_reset, M7_TARGET
FAULT_WDOG4         OWNER, reaction=lm_reset
M7_TARGET:          lm=1'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-late.cfg"
check "a macro defined after its use is not expanded" 0 \
	"CLOSED FAULT_WDOG3 got=lm_reset->LM2:AP(from section)"
# a macro defined in an included file reaches the board file.
mkdir -p "$TMP_ROOT/inc"
printf '%s\n' 'M7_TARGET:          lm=1' >"$TMP_ROOT/inc/target.cfg"
cfg include-lm sys_reset 'include inc/target.cfg' yes 'FAULT_WDOG3         OWNER, reaction=lm_reset, M7_TARGET
FAULT_WDOG4         OWNER, reaction=lm_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/include-lm.cfg"
check "an included macro is expanded" 0 \
	"OPEN FAULT_WDOG3 got=lm_reset->LM1:M7(from lm=1) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/include-lm.cfg:24;"
cfg include-missing sys_reset 'include inc/missing.cfg' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/include-missing.cfg"
check "a missing include exits 2" 2 "inc/missing.cfg"
mkfifo "$TMP_ROOT/inc/pipe.cfg"
cfg include-pipe sys_reset 'include inc/pipe.cfg' yes "$AP_WDOGS"
run timeout 20 python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/include-pipe.cfg"
check "an include that is a pipe exits 2 at once" 2 "inc/pipe.cfg: not a regular file"
# a macro whose head is a fault name hides a second FAULT_WDOG3 line.
cfg macro-head sys_reset '' yes "$AP_WDOGS
APWD:               FAULT_WDOG3
APWD                OWNER, reaction=lm_shutdown"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-head.cfg"
check "a fault behind a macro head is read" 0 \
	"CLOSED FAULT_WDOG3[1/2] got=lm_reset->LM2:AP(from section)" \
	"OPEN FAULT_WDOG3[2/2] got=lm_shutdown->LM2:AP(from section) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/macro-head.cfg:26;"
# a FAULT_ word that is not first on its line is still a fault.
cfg fault-word sys_reset 'PD_M7               FAULT_M7_RESET OWNER, reaction=lm_reset' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/fault-word.cfg"
check "a FAULT_ word anywhere on a line is a fault" 0 \
	"OPEN FAULT_M7_RESET[2/2] got=lm_reset->LM1:M7(from section) want=sys_reset|sys_shutdown ($TMP_ROOT/fault-word.cfg:19;"
# a second FAULT_ word on one line is not configured: unknown.
cfg two-faults sys_reset 'FAULT_SW9           FAULT_M7_LOCKUP OWNER, reaction=sys_reset' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/two-faults.cfg"
check "a second fault on one line is unknown" 0 \
	"UNKNOWN FAULT_M7_LOCKUP[2/2] got=unreadable(after FAULT_SW9 on one line; the configtool reads only the first)"
# a macro named after a reaction rewrites every reaction= of that value.
cfg macro-value sys_reset '' yes "$AP_WDOGS"
subst "$TMP_ROOT/macro-value.cfg" 'OWNER:              perm=sec_rw, api=all' 'OWNER:              perm=sec_rw, api=all
sys_reset:          lm_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-value.cfg"
check "a macro rewriting a reaction value is read" 0 \
	"OPEN FAULT_M7_RESET got=lm_reset->LM1:M7(from section)" \
	"OPEN FAULT_DRAM got=lm_reset->LM0:SM(from section)"
# reaction= given twice (one from a macro): unknown.
cfg reaction-twice sys_reset 'RX:                 reaction=lm_reset, lm=1' yes 'FAULT_WDOG3         OWNER, RX, reaction=sys_reset
FAULT_WDOG4         OWNER, reaction=lm_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/reaction-twice.cfg"
check "reaction= given twice is unknown" 0 \
	"UNKNOWN FAULT_WDOG3 got=unreadable(reaction= given more than once)"
# A macro after the fault's own reaction= supplies the reaction configtool
# keeps: never CLOSED on the fault's own value, and --strict fails.
cfg macro-after 'sys_reset, LOCAL_RESET' '' yes "$AP_WDOGS"
{
	echo 'LOCAL_RESET:        reaction=lm_reset'
	cat "$TMP_ROOT/macro-after.cfg"
} >"$TMP_ROOT/macro-after-def.cfg"
run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/macro-after-def.cfg"
check "a macro's reaction= after the fault's own is not CLOSED" 1 \
	"UNKNOWN FAULT_M7_LOCKUP got=unreadable(reaction= given more than once)"
# lm= inside another word, which param() reads: unknown.
cfg lm-in-word sys_reset '' yes 'FAULT_WDOG3         OWNER, reaction=lm_reset, x=lm=1
FAULT_WDOG4         OWNER, reaction=lm_reset'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/lm-in-word.cfg"
check "lm= inside another word is unknown" 0 \
	"UNKNOWN FAULT_WDOG3 got=unreadable(lm= inside another word)"
# a # inside quotes still starts a comment, so safe= after it is lost.
cfg quoted-hash sys_reset '' yes "$AP_WDOGS"
subst "$TMP_ROOT/quoted-hash.cfg" 'did=4, safe=seenv' 'did=4, note="#", safe=seenv'
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/quoted-hash.cfg"
check "a quoted # cuts the line" 0 \
	"OPEN S-EENV got=none want=one-LM:M7" "INFO LM1:M7.safe got=nseenv(default)"
# an LM index defined twice, and an LM line with no index: unknown target.
cfg lm-twice sys_reset '' yes "LM2                 name=\"AP\", did=3
$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/lm-twice.cfg"
check "an LM defined twice is unknown" 0 \
	"UNKNOWN S-EENV got=unreadable(LM2: LM2 defined twice)" \
	"UNKNOWN FAULT_WDOG3 got=lm_reset->no-LM(from section, LM2 unreadable: LM2 defined twice)"
cfg lm-no-index sys_reset '' yes "LM                  name=\"AP\"
$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/lm-no-index.cfg"
check "an LM line with no index leaves no target" 0 \
	"UNKNOWN FAULT_WDOG3 got=unreadable(not in an LM section)"
# a required fault at a closing reaction, but outside any LM section (before
# LM0, or in a DOM section): configtool gives it no LM, so it is not CLOSED.
cfg before-lm sys_reset '' yes 'FAULT_WDOG4         OWNER, reaction=lm_reset'
{
	head -n 2 "$TMP_ROOT/before-lm.cfg"
	echo 'FAULT_WDOG3         OWNER, reaction=sys_reset'
	tail -n +3 "$TMP_ROOT/before-lm.cfg"
} >"$TMP_ROOT/before-lm-moved.cfg"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/before-lm-moved.cfg"
check "a required fault before any LM section is unknown" 0 \
	"UNKNOWN FAULT_WDOG3 got=unreadable(not in an LM section)" \
	"10 closed, 0 open, 1 unknown"
run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/before-lm-moved.cfg"
check "a required fault before any LM section --strict exits 1" 1 "1 unknown"
cfg in-dom sys_reset '' yes 'FAULT_WDOG4         OWNER, reaction=lm_reset
DOM1                did=5
FAULT_WDOG3         OWNER, reaction=sys_reset'
run python3 "$CHK" --strict --lock "$LOCK" "$TMP_ROOT/in-dom.cfg"
check "a required fault in a DOM section --strict exits 1" 1 \
	"UNKNOWN FAULT_WDOG3 got=unreadable(not in an LM section)" "1 unknown"
# macros the checker cannot follow exactly stop the run.
cfg macro-tag sys_reset 'line:               lm=1' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-tag.cfg"
check "a macro rewriting the line tag exits 2" 2 "would rewrite the configtool's filename=/line= tag"
cfg macro-name sys_reset 'A.B:                lm=1' yes "$AP_WDOGS"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-name.cfg"
check "a macro name that is not a word exits 2" 2 "is not a plain word"
cfg macro-loop sys_reset 'LOOP:               LOOP x' yes "$AP_WDOGS
LOOP"
run python3 "$CHK" --lock "$LOCK" "$TMP_ROOT/macro-loop.cfg"
check "a macro that never stops expanding exits 2" 2 "still expanding after 10 passes"

finish
