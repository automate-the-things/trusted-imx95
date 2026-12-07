# System Manager fault posture: the patched PRO configuration, fault by fault

Row: `system-manager-config` ([SPEC](../SPEC.md)). Issue #358.

Status: measured, report only. This page reads the System Manager (SM)
board configuration this repository builds and sets each fault reaction,
watchdog owner and safety type beside the closing values
that `scripts/sm-fault-posture-check.py` holds as the
secure setting. It changes no reaction and no patch, and it decides none of
the owner questions: questions 241 to 247 in [owner-questions.md](../owner-questions.md) stay open. Nothing was
built, flashed or run on a board.

The checker is `scripts/sm-fault-posture-check.py` (python3, stdlib only,
offline); its tests are `test/sm_fault_posture_check_test.sh`.

## 1. What was read

- **imx-sm** (`sm_repo` of `system-manager/sm.lock`) at `sm_commit`
  `eec232878ab7dd460f5a8f3767d39dc7e9412efa` (`sm_tag` `lf-6.18.37-2.1.0`).
- **Digests.** `configs/other/mx95frdm-pro.cfg` as fetched has SHA-256
  `37d8f4c2…1d63`, equal to `sm_config_sha256`. After
  `system-manager/patches/0001` to `0004` applied in name order with
  `git apply`, it has `02a86405…38a2`, equal to `sm_patched_config_sha256`.
  Both matched, so the reading below is of the pinned file.
- **Syntax**, `sm/doc/config.md` at that commit:
  - lines 711-757, the configtool commands; `LMn` (727-736) opens an LM
    section and takes `name=` and `safe=`; line 733 gives the safety type as
    `LMM_SAFE_TYPE_<VAL>` with NSEENV the default when `safe=` is absent;
    `DOMn` (725-726) opens a domain section;
  - line 789 (`FAULT_a` resources) and lines 809-810 (`reaction=` is
    `LMM_REACT_<VAL>`; `lm=` names the LM the reaction affects, by default
    the LM the fault is listed under);
  - lines 690-708, `NAME:` lines define a macro (for example `OWNER:`), not
    a resource;
  - lines 412-428, the reactions: system reset and shutdown, LM-group reset
    and shutdown, LM reset and shutdown, board, `fusa` and none;
  - lines 959-1004, FCCU configuration through `eMcem_Cfg.c`, outside the
    configtool.
- **Reaction names.** The lowercase `<VAL>` names the checker accepts
  (`sys_reset`, `sys_shutdown`, `grp_reset`, `grp_shutdown`, `lm_reset`,
  `lm_shutdown`, `board`, `fusa`, `none`) are taken from config.md 412-428
  and 809. `sm/lmm/lmm_sys.h` was **not** read (section 6).
- **Fault names.** `sm/doc/debug.md` lines 109-160 give the i.MX 95
  exception table (M7 lockup 38, M7 reset request 39) and the FCCU fault
  table: DDR multi-bit ECC (3), WDOG2 to WDOG5 timeouts (18-21), software
  faults 0-11 (22-33), the Main, Mega and Central NoC mission faults
  (58-60) and the parity faults; line 157 says these are the faults the
  non-FuSa SM enables by default. The configtool's own list of accepted
  `FAULT_` names (the device headers) was **not** read (section 6).
- **Board files.** `configs/other/mx95frdm-pro.cfg` (fetched and patched),
  which includes only `devices/MIMX95/configtool/device.cfg` (line 38), and,
  to compare, the 15x15 reference `configs/mx95frdm.cfg`. The PRO file's
  `MAKE` line (35) names `soc=MIMX95, board=mcimx95evk`.
- **How the file is read.** The checker reads the file as
  `configs/configtool.pl` at that commit does (`load_file`,
  `do_substitutions`, `param` and the fault list of `generate_lmm`): it
  follows `include` lines, cuts each line at the first `#` (inside quotes
  too), expands `NAME:` macros in line order over repeated passes, takes
  the first `FAULT_` word of any line (also one a macro supplies) as a
  fault of the current LM, and reads `reaction=`, `lm=`, `name=` and
  `safe=` the way `param` does. A setting it cannot pin down (a key given
  twice or inside another word, a second fault on one line, an LM line
  that is unreadable or whose index is defined twice, an `LM` with no
  index) is UNKNOWN; a missing include, a macro name that is not a plain
  word or that would rewrite the configtool's `filename=`/`line=` tag, and
  macros still expanding after ten passes stop the run (exit 2).
- **Included device files.** The PRO file's include,
  `devices/MIMX95/configtool/device.cfg`, and the files it includes are
  read with it: none holds a `FAULT_` or `WDOG` resource line (their
  `WDOGn:` lines are macro definitions), and the table below is the same
  with or without them.

## 2. The patched PRO file

`sm-fault-posture-check.py configs/other/mx95frdm-pro.cfg` on the patched
file, in table form. "Closing value" is the value the checker holds as the
secure setting; INFO rows have none. "Cited" names the owner question in
[owner-questions.md](../owner-questions.md), or the Fault reactions section of
[architecture.md](architecture.md). Line numbers are of the patched file.

| Verdict | Item | Got | Closing value | Source | Cited |
|---------|------|-----|---------------|--------|--------|
| CLOSED | `FAULT_M7_LOCKUP` | `sys_reset` | `sys_reset` or `sys_shutdown` | mx95frdm-pro.cfg:433 | owner question 241 |
| CLOSED | `FAULT_M7_RESET` | `sys_reset` | `sys_reset` or `sys_shutdown` | mx95frdm-pro.cfg:434 | owner question 241 |
| CLOSED | `FAULT_WDOG5` | `sys_reset` | `sys_reset` or `sys_shutdown` | mx95frdm-pro.cfg:437 | owner question 241 |
| CLOSED | `FAULT_SW1` | `sys_reset` | `sys_reset` or `sys_shutdown` | mx95frdm-pro.cfg:436 | owner question 241 |
| CLOSED | `FAULT_DRAM` | `sys_reset` | `sys_reset` | mx95frdm-pro.cfg:334 | owner question 272 |
| CLOSED | `FAULT_MAIN_NOC` | `sys_reset` | `sys_reset` | mx95frdm-pro.cfg:335 | owner question 272 |
| CLOSED | `FAULT_MEGA_NOC` | `sys_reset` | `sys_reset` | mx95frdm-pro.cfg:336 | owner question 272 |
| CLOSED | `FAULT_CENTRAL_NOC` | `sys_reset` | `sys_reset` | mx95frdm-pro.cfg:337 | owner question 272 |
| CLOSED | S-EENV | LM1 "M7" only | exactly one S-EENV, the LM named `M7` | mx95frdm-pro.cfg:343 | Fault reactions |
| INFO | LM0 "SM" safety type | `feenv` | none | mx95frdm-pro.cfg:115 | Fault reactions |
| INFO | LM1 "M7" safety type | `seenv` | none | mx95frdm-pro.cfg:343 | Fault reactions |
| INFO | LM2 "AP" safety type | `nseenv` (no `safe=`, the default) | none | mx95frdm-pro.cfg:443 | Fault reactions |
| CLOSED | `FAULT_WDOG3` | `lm_reset` of LM2 "AP" (from its section) | `lm_reset` of the AP LM, or a system reaction | mx95frdm-pro.cfg:545 | owner question 242 |
| CLOSED | `FAULT_WDOG4` | `lm_reset` of LM2 "AP" (from its section) | `lm_reset` of the AP LM, or a system reaction | mx95frdm-pro.cfg:546 | owner question 242 |
| INFO | WDOG1 owner | LM0 "SM" | none | mx95frdm-pro.cfg:281 | Fault reactions |
| INFO | WDOG2 owner | LM0 "SM" | none | mx95frdm-pro.cfg:282 | Fault reactions |
| INFO | WDOG3 owner | LM2 "AP" | none | mx95frdm-pro.cfg:890 | Fault reactions |
| INFO | WDOG4 owner | LM2 "AP" | none | mx95frdm-pro.cfg:891 | Fault reactions |
| INFO | WDOG5 owner | LM1 "M7" | none | mx95frdm-pro.cfg:416 | Fault reactions |
| INFO | `FAULT_SW3` | `grp_reset`, listed under LM0 "SM" | none | mx95frdm-pro.cfg:332 | Fault reactions |
| INFO | `FAULT_SW4` | `sys_reset`, listed under LM0 "SM" | none | mx95frdm-pro.cfg:333 | Fault reactions |
| INFO | `FAULT_SW0` | `fusa`, listed under LM1 "M7" | none | mx95frdm-pro.cfg:435 | Fault reactions |
| INFO | `FAULT_SW2` | `lm_reset` of LM2 "AP", listed under it | none | mx95frdm-pro.cfg:544 | Fault reactions |

Summary: 11 closed, 0 open, 0 unknown, 12 info; `--strict` exits 0. The
three NoC mission faults are the lines patch 0004 adds. No fault is listed
twice, no `FAULT_` or `WDOG` line was unreadable, and no fault line uses
`lm=`: every LM-level reaction acts on the LM it is listed under.

## 3. Patched, upstream and 15x15 reference

| File | Closed | Open | Unknown | Info |
|------|--------|------|---------|------|
| PRO, patched (`sm_patched_config_sha256`) | 11 | 0 | 0 | 12 |
| PRO, upstream (`sm_config_sha256`) | 4 | 7 | 0 | 12 |
| 15x15 reference `configs/mx95frdm.cfg` | 7 | 4 | 0 | 12 |

- **Patched against upstream.** The only verdict changes are the four M7
  faults and the three NoC faults. Upstream lists `FAULT_M7_LOCKUP`,
  `FAULT_M7_RESET`, `FAULT_SW1` and `FAULT_WDOG5` on `lm_reset` of LM1 "M7"
  (upstream lines 433, 434, 436 and 437, OPEN); patch 0001 moves them to
  `sys_reset`. Upstream has no NoC fault line (OPEN); patch 0004 adds
  `FAULT_MAIN_NOC`, `FAULT_MEGA_NOC` and `FAULT_CENTRAL_NOC` on `sys_reset`
  after `FAULT_DRAM` in LM0's list (patched lines 335-337). Every other
  value is the same. Patch 0004 adds three lines after line 334 and patch
  0002 removes three inside LM1's section (its hunks at upstream lines 378
  and 409), so patched lines from 335 up to LM1's grants are up to three
  higher than upstream, and from the WDOG5 owner line onward they have
  upstream's numbers; LM0 and every line before 335 keep their numbers
  (patch 0003 adds one line and removes one before LM0).
- **15x15 reference against the PRO.** The 15x15 file has the three NoC
  faults on `sys_reset` (`configs/mx95frdm.cfg` 335-337, CLOSED) and the
  four M7 faults on `lm_reset` (432, 433, 435, 436, OPEN). Its LMs, safety
  types, watchdog owners, `FAULT_DRAM`, `FAULT_SW0` to `FAULT_SW4` and the
  A55 watchdog faults have the same values as the PRO file.
- The header line of each run names `sm_commit` and `sm_config` from
  `system-manager/sm.lock`, so the 15x15 run's header also says
  `config mx95frdm-pro`; the file it read is the 15x15 one.

## 4. FCCU delayed reaction (`eMcem_Cfg.c`)

Which file the PRO build uses: imx-sm at this commit has one i.MX 95
`eMcem_Cfg.c`, `components/SAF/devices/MIMX95/src/eMcem_Cfg.c`, and no copy
under `configs/` or `boards/`. config.md 962-968 says the SoC directory's
file is the default unless a configuration directory holds its own copy, so
the PRO build takes that one.

Whether the delayed reaction is enabled for each fault the PRO file lists
is **not read**: `eMcem_Cfg.c` is not read line by line (section 6). What
the documentation gives instead: `sm/doc/debug.md` 133-157 lists DDR ECC,
the WDOG2 to WDOG5 timeouts, the software faults and the three NoC mission
faults among the faults the non-FuSa SM enables by default, and config.md
990-994 says each enabled fault indexes a delayed reaction set that fires
when the immediate one is not handled within about 300 ms. The per-fault
delayed reaction signals stay unconfirmed (section 6).

## 5. What this answers

These are facts that were **unconfirmed** or **absent** for the PRO file
before this check.

- **Fault reactions of the PRO file:**
  - `FAULT_M7_LOCKUP`, `FAULT_M7_RESET`, `FAULT_WDOG5`: listed under LM1,
    upstream `lm_reset`, patched `sys_reset`.
  - `FAULT_SW1`: listed under LM1, upstream `lm_reset`, patched
    `sys_reset`.
  - `FAULT_WDOG3`, `FAULT_WDOG4`: listed under LM2 "AP", `lm_reset`.
  - `FAULT_SW2`: listed under LM2 "AP", `lm_reset`.
  - `FAULT_SW3`: listed under LM0 "SM", `grp_reset`.
  - `FAULT_SW4`: listed under LM0 "SM", `sys_reset`.
  - `FAULT_DRAM`: listed under LM0 "SM", `sys_reset`.
  - NoC faults: confirmed **absent** from the pinned PRO file and from
    every file it includes; patch 0004 lists `FAULT_MAIN_NOC`,
    `FAULT_MEGA_NOC` and `FAULT_CENTRAL_NOC` under LM0 "SM" on `sys_reset`
    (patched lines 335-337), so the patched file has all three.
- **Watchdog owners:** WDOG1 and WDOG2 belong to LM0 "SM", WDOG3
  and WDOG4 to LM2 "AP", WDOG5 to LM1 "M7", the same as the 15x15 file.
- **Safety types:** LM0 `safe=feenv`, LM1 `safe=seenv`, LM2 no
  `safe=` (NSEENV, config.md 733). The M7 is the only S-EENV.
- **`skip=` on LM1:** outside this checker,
  but read: the PRO file's LM1 line (340) carries `skip=1`.
- **Whether the PRO file sets `FAULT_DRAM`:**
  it does, on `sys_reset`.

## 6. Not confirmed

- **`eMcem_Cfg.c`**: the per-fault enable bits and the immediate and
  delayed reaction sets were not read (section 4).
- **`sm/lmm/lmm_sys.h`** and the configtool's accepted `FAULT_` names
  (the i.MX 95 device headers): not read. `configs/configtool.pl` was read
  only for how it loads, expands and reads fault and LM lines (section 1). Reaction names come from config.md 412-428 and 809; fault
  numbers from debug.md 109-160. The mapping of each `FAULT_` name to an
  FCCU fault number is therefore not confirmed here.
- **What the SM does with a NoC mission fault that has no `FAULT_` line**
  (owner question 272), as in the pinned file: not answered by the
  configuration file. The patched file lists all three (patch 0004), so
  the build no longer rests on that answer; that the SM resets the system
  on such a fault is not confirmed on a board.
- **Whether `lm=` can name more than one LM**: config.md
  810 describes a single LM; nothing read says otherwise.
- The checker reports no UNKNOWN item on the patched file; none is open
  for that reason.

## 7. Link to add later

This page is not linked from [architecture.md](architecture.md) or from
[build.md](build.md) section 6; build.md section 7d (the NoC fault delta)
links it. The line that belongs at the end of build.md
section 6 (the M7 fault reactions delta), in a later change:

    The patched file's reactions, watchdog owners and safety types, fault by fault against [architecture.md](architecture.md) (Fault reactions): [fault-posture.md](fault-posture.md).

## 8. Related checks

- [recipe-pins.md](recipe-pins.md): the image's System Manager recipe against `sm.lock`.
- [monitor-check.md](monitor-check.md): whether an SM build carries the debug monitor its lock names.
