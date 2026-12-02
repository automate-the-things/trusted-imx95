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
	"CLOSED FAULT_M7_LOCKUP got=sys_reset want=sys_reset|sys_shutdown ($TMP_ROOT/good.cfg:14; fault-recovery-survey §7, §10 Q1)" \
	"CLOSED FAULT_DRAM got=sys_reset want=sys_reset ($TMP_ROOT/good.cfg:8; fault-recovery-survey §5.3, §7)" \
	"CLOSED FAULT_CENTRAL_NOC got=sys_reset" \
	"CLOSED S-EENV got=LM1:M7 want=one-LM:M7 ($TMP_ROOT/good.cfg:12;" \
	"INFO LM2:AP.safe got=nseenv(default)" \
	"CLOSED FAULT_WDOG3 got=lm_reset->LM2:AP(from section)" \
	"INFO WDOG5.owner got=LM1:M7 want=- ($TMP_ROOT/good.cfg:13; fault-recovery-survey §4)" \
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
	"OPEN FAULT_MAIN_NOC got=absent want=sys_reset ($TMP_ROOT/no-noc.cfg: line absent; fault-recovery-survey §5.3, §7)" \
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
	"OPEN FAULT_WDOG3 got=lm_reset->LM1:M7(from lm=1) want=lm_reset->AP|sys_reset|sys_shutdown ($TMP_ROOT/wdog3-lm.cfg:23; fault-recovery-survey §7, §10 Q2)" \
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
	"UNKNOWN FAULT_SW5 got=unreadable(unreadable line) want=- ($TMP_ROOT/unreadable.cfg:19; fault-recovery-survey §5.3)" \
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

finish
