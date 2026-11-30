# hsm-self-defence: public survey of tamper detection and zeroisation on the i.MX 95

Status: survey for the owner's decision (issue #44). Documentation only: nothing here
was run on a board, and no fuse, life-cycle or provisioning step is described as a
procedure.

Scope: what public NXP sources say about how the FRDM-IMX95-PRO can detect tampering
and respond to it. The response covers powering down domains, stopping the other
logical machines, zeroising keys in the EdgeLock secure enclave (ELE) and shutting
down. This is the device side of the `hsm-self-defence` row in [SPEC.md](../SPEC.md).

All text below is a summary in my own words. Vendor text is not quoted.

## Sources

| Id | Source | Version surveyed | URL | Reached |
|----|--------|------------------|-----|---------|
| S1 | NXP System Manager (`imx-sm`): source, configs and Doxygen docs (`sm/doc/arch.md`, `sm/doc/imp.md`, `sm/doc/config.md`) | tag `rel_imx_sm_2026q3`, commit dated 2026-09-03 | https://github.com/nxp-imx/imx-sm/tree/rel_imx_sm_2026q3 | yes (git clone) |
| S2 | NXP System Manager board config for the FRDM-IMX95-PRO, `configs/other/mx95frdm-pro.cfg` | same tag as S1 | https://github.com/nxp-imx/imx-sm/blob/rel_imx_sm_2026q3/configs/other/mx95frdm-pro.cfg | yes |
| S3 | NXP System Manager i.MX 95 fault list, `devices/MIMX95/sm/dev_sm_fault.h`, and ELE driver, `drivers/ele/fsl_ele.h` | same tag as S1 | https://github.com/nxp-imx/imx-sm/tree/rel_imx_sm_2026q3/devices/MIMX95/sm | yes |
| S4 | NXP EdgeLock secure enclave user library (`imx-secure-enclave`), HSM API headers (`include/hsm/internal/hsm_delete_key.h`, `hsm_key_store.h`) | tag `lf-6.18.37-2.1.0`, commit dated 2026-09-08; library version 1.1 (`se_version.txt`) | https://github.com/nxp-imx/imx-secure-enclave/tree/lf-6.18.37-2.1.0 | yes (git clone) |
| S5 | NXP i.MX 95 Applications Processor Reference Manual (IMX95RM) | Rev. 7 (9 Nov 2026) | https://www.nxp.com/products/IMX95 (NXP account) | yes: the owner's copy, obtained 2026-11-30 (the public URL first tried gave HTTP 404) |
| S6 | NXP i.MX 95 Security Reference Manual | n/a | no public URL found | **no**: not public; the owner requested it under NDA on 2026-11-30 |
| S10 | NXP FRDM-IMX95-PRO design files: schematic (pages 7 and 9), netlist, BOM | board 95794 rev B1 | NXP FRDM-IMX95-PRO board page (NXP account) | yes: the owner's copy, obtained 2026-11-30 |
| S11 | NXP UM12527, FRDM-IMX95-PRO board user manual | Rev. 1.0 (22 Jun 2026) | NXP FRDM-IMX95-PRO board page (NXP account) | yes |
| S12 | NXP RM00284, ELE HSM API | Rev. 4.5 (24 Sep 2026) | private reference set | yes |
| S13 | NXP UG10210, i.MX 95 Hardware Design Guide, and NXP AN14579, Secure Debug on ELE-AP based i.MX SoCs | Rev. 2.0 (30 Mar 2026); Rev. 1.0 (24 Feb 2025) | NXP i.MX 95 product page (NXP account) | yes: the owner's copies, obtained 2026-11-30 |
| S7 | NXP i.MX Linux User's Guide | n/a | https://www.nxp.com/docs/en/user-manual/IMX_LINUX_USERS_GUIDE.pdf | **no**: HTTP 404 at this URL |
| S8 | NXP Linux kernel fork (`linux-imx`) | tag `lf-6.18.37-2.1.0` exists | https://github.com/nxp-imx/linux-imx/tree/lf-6.18.37-2.1.0 | tag seen, source **not surveyed** |
| S9 | Issue #44 text on the forge | n/a | (forge issue #44) | **no**: the survey has no forge credentials; I worked from the brief and SPEC.md |

I could not reach the GitHub REST API (HTTP 403, rate limit), so I got tags and
sources with `git ls-remote` and `git clone --depth 1`.

## Findings

### F1. No public NXP source documents an ELE tamper input on the i.MX 95

The word "tamper" does not appear anywhere in S1–S4: not in the System Manager source,
its docs or its i.MX 95 configs, and not in the ELE user library. In those sources I
found no API for configuring tamper pins, enabling tamper detection or reading tamper
status. The only zeroisation-related match is a fuse-shadow status bit in a header
for a different i.MX 9 device (`devices/MIMX937`), and it is not about tampering.

**Unconfirmed**: whether the i.MX 95 has external tamper pins at all, whether the ELE or
a battery-backed security block watches them, and what the ELE does on a tamper event.
These questions are for S5/S6, which I could not reach. This matches what SPEC.md
already says: the document with the EdgeLock tamper pins is missing.

**Update 2026-11-30** (S5, S10, S11 obtained by the owner): the i.MX 95 has two tamper
pins, configured in the battery-backed BBSM block that only the ELE reaches; a violation
zeroizes the BBSM secrets and is signalled to the ELE (IMX95RM Rev. 7 §16.5, p. 363;
§16.6, p. 364). The wiring on our board and what is still open are in
[The FRDM-IMX95-PRO tamper wiring](#the-frdm-imx95-pro-tamper-wiring) below. What the
ELE does on a tamper event still needs S6.

### F2. The System Manager has a configurable fault-reaction path

The System Manager (on the Cortex-M33) takes hardware faults from the fault collection
unit (FCCU) and maps each one to a configured reaction (S1, `sm/doc/imp.md`
"Example Fault Flow"; `sm/doc/config.md` FCCU section):

- Each fault has an immediate reaction and a delayed one. If software does not
  acknowledge the immediate reaction within a timeout (about 300 ms on the i.MX 95,
  per S1), the delayed reaction fires, and that can reset the whole system.
- The reactions in the config files include resetting a logical machine (LM), resetting a
  group, resetting the system, and handing the fault to the FuSa (functional
  safety) path, which can notify an agent (S1, S2).
- The board hook that looks up the reaction can also record the fault in persistent
  storage (S1, `imp.md`).

On the i.MX 95 the fault list (S3, `dev_sm_fault.h`) includes over-temperature,
debug-mode activation, unintended Cortex-M33 and Cortex-M7 debug activation, watchdogs,
and a set of software faults (`FAULT_SW0`…). Some of these are signs of tampering
(debug activation, temperature); none of them is labelled as tamper.

The FCCU itself is set up in a C file for the eMcem safety component, not with the
configtool (S1, `config.md`).

### F3. On the FRDM-IMX95-PRO config, the M7 has the controls a tamper responder needs

In S2 (the public SM config for this board):

- LM1 is the Cortex-M7 ("M7"), with secure-world access. LM2 is the Cortex-A55 side,
  which has a secure part (the "AP-S" agent) and a non-secure part (the "AP-NS" agent).
- The M7's SCMI agent is granted full access to the System protocol (system
  shutdown and reset), the FuSa protocol, and LM management of the A55 LM
  (`LMM_2`, so it can stop or reset the A55 side). It also owns its own ELE mailbox
  (`MU_ELE5`) and four GPIO pins (`GPIO_IO14`, `IO15`, `IO36`, `IO37`).
- The M7 owns `FAULT_SW0` (reaction: FuSa) and `FAULT_SW1` (reaction: reset the
  LM), and its own lockup, reset and watchdog faults.
- The M7 is **not** granted power-domain or PHY controls for other domains (for
  example NETC, HSIO, or the NPU). The A55 non-secure LM owns those.

So with the stock config, the M7 can stop the A55 world and shut down the system, but
it cannot power down a single domain or PHY. That would need a change to the config,
which belongs to the `system-manager-config` row.

The SCMI protocols are listed in S1 (`sm/doc/arch.md`): the standard Arm SCMI
protocols (power, system, reset, and so on) plus NXP extensions (LMM, BBM, CPU, Misc,
FuSa).

**Unconfirmed**: whether an agent can raise a software fault (`FAULT_SW*`) itself through
a FuSa SCMI message. I did not trace that path in the source.

### F4. The System Manager can force the ELE into an aborted state

The SM's ELE driver (S3, `fsl_ele.h`) has a call that forces the ELE into an
aborted state, a call that queries the abort state, and a call that reads ELE event
records.

**Unconfirmed**: whether any SCMI message gives an agent such as the M7 access to the
abort call (I found none in the protocol list). I also could not confirm whether an
aborted ELE wipes its key material or just refuses service until reset. That is in S6.

### F5. The public ELE HSM API supports deleting keys and the key store, not a single "zeroise" command

From S4 (headers for the ELE user library on the Linux side):

- Deleting a key takes a strict flag. With that flag, the deletion counts only after the
  updated key store has been written to non-volatile storage. This matches the
  strict-operation rule SPEC.md cites from RM00284 §2.4.2.
- Rollback protection is a separate matter. In the library headers the counter that
  protects the store from rollback is advanced by a separate monotonic flag, used
  together with strict
  ([decommission survey §4.1](../device-lifecycle/decommission-survey.md)). With strict
  alone, an older key store blob saved before the deletion might still be restored on
  the same device. SPEC.md (row `secure-key-handling`, owner decision 241, approved)
  requires both: a deletion is counted as rollback-protected only when the enclave
  acknowledges both strict and monotonic; either alone is not enough. What the chosen
  ELE release returns for each flag on the board is **unconfirmed**, an open
  hardware-validation question.
- Closing a key-store service removes the key store from the ELE's internal memory.
  Any change not yet saved to non-volatile storage is lost.
- I found no command that erases every key or the whole enclave in one step.

**Unconfirmed**:
- Whether the M7 (bare metal or RTOS, over `MU_ELE5`) can use the same HSM services.
  S4 is the Linux user-space library.
- Where the key store blob lives in non-volatile storage on this board.
- Whether destroying that blob is enough to make the keys unrecoverable without also
  advancing the monotonic counter.
- Whether a restored pre-deletion blob is rejected after a reset, once a
  counter-advancing deletion has been acknowledged. This is an open validation item.
  Until it is shown, deletion is not counted as irreversible.

### F6. Life-cycle and fuse actions are out of scope

The irreversible responses are a forward life-cycle move or blowing fuses. SPEC.md
puts them in the `oem-key-provisioning` row (RM00284 §3.23–3.24), and this brief
excludes them. The SM has fuse read and write calls (S3), but this survey describes
no procedure that uses them.

## The FRDM-IMX95-PRO tamper wiring

Added 2026-11-30 from the documents the owner obtained that day. Sources for this
section: the design files, board 95794 rev B1 (S10: netlist, BOM, schematic pages 7
and 9); UM12527 Rev. 1.0 Table 16, p. 23, and pp. 6-7 (S11); IMX95RM Rev. 7 §16.5,
p. 363, §16.6, p. 364, §7.1.2 Table 32, p. 212, and §184.3.5 Table 1283,
pp. 11261-11262 (S5); RM00284 Rev. 4.5 pp. 142 and 145 (S12); AN14579 Rev. 1.0 §3,
p. 4, and UG10210 Rev. 2.0, the table on p. 12 (S13). Nothing here was tried on the board.

### The pins

- The SoC has two tamper pads, `TAMPER0` (ball F36) and `TAMPER1` (ball D38). They
  have a fixed function: no pin mux, not usable as GPIOs. They sit in the 1.8 V
  battery-backed BBSM domain.
- They work as two passive inputs or as one active pair, configured in the BBSM,
  which belongs to the ELE. An unused pin needs an external 100 k pull-down
  (IMX95RM Rev. 7 §16.6, p. 364; UG10210 Rev. 2.0, p. 12).
- On the Pro board each pad is held low by a fitted 100k pull-down (`R535`, `R536`) and
  goes to a test pad (`TP141`, `TP142`). The 100k pull-ups to `NVCC_BBSM_1V8`
  (`R537`, `R538`) are not fitted (S10).
- A coin-cell connector (`J23`) feeds the BBSM domain. Whether our board has a cell
  fitted is unknown.

### J6 is not a tamper header as shipped

- `J6` is a 1x4 header. As shipped it carries I2C4 (for the LCD) on pins 1-2 and
  `ADC_IN2`/`ADC_IN3` on pins 3-4 (S10, S11). Earlier text in this repository that
  calls J6 the tamper header is wrong for the board as shipped.
- It reaches the tamper pads only after a rework: remove `R625`/`R626` (the 0R links to
  I2C4) and fit `R623`/`R624` (0R links to `TAMPER1`/`TAMPER0`) (S10).
- Our inference, not stated in the documents: fitting `R623`/`R624` without removing
  `R625`/`R626` would tie the 3.3 V I2C4 bus to the 1.8 V tamper pads.

### The event path

- The BBSM is reachable only by the ELE. A violation zeroizes the BBSM secrets and is
  signalled to the ELE (IMX95RM Rev. 7 §16.5, p. 363; §16.6, p. 364).
- The non-secure BBNSM block that Linux sees has no tamper interrupt (IMX95RM Rev. 7
  §184.3.5 Table 1283, pp. 11261-11262).
- RM00284 has no tamper call. A BBSM interrupt policy can make the HSM services return a
  feature-disabled error until reset (RM00284 Rev. 4.5, pp. 142, 145).
- So the A55 non-secure world cannot observe `TAMPER0`/`TAMPER1` directly. Whether the
  M33 System Manager sees or forwards violations is unknown.
- The glitch, voltage and temperature sensors are enabled by container flag bits 20-27;
  the fuses `OEM_VDET_DISABLE` and `OEM_DGDET_DISABLE` can be set only in OEM open
  (IMX95RM Rev. 7 §13.5, pp. 289-291; §16.6, p. 364).

### A cover switch Linux can read

- A case-open switch that Linux reads would use a free SoC GPIO on the `J15` expansion
  header, for example `GPIO_IO02` to `IO07` or `IO12` to `IO27`; `IO00`/`IO01` are on J15
  pins 27/28 (S10, S11).
- Avoid J15 pins 19, 21, 23 and 24: they sit behind an analog switch shared with SPI3.
- Already used: `IO28`-`IO31` (I2C3/I2C4), `IO32`/`IO35` (M.2 Key-M CLKREQ), `IO33`/`IO34`
  (interrupt lines), `IO36`/`IO37` (UART7). Note that the stock SM config grants `IO14`,
  `IO15`, `IO36` and `IO37` to the M7 (F3).
- The device-tree pin mux of J15 in our image has not been checked.
- A test of the switch is reversible: a jumper or a switch on the header, read by a
  device-tree or config change that a reboot undoes.

### Owner decision, 2026-11-30

- **Stage 1**: a case-open switch on a free J15 GPIO, read by Linux on the A55. No SoC
  change.
- **Stage 2**: the SoC `TAMPER` pins, through the J6 rework. It waits on the i.MX 95
  Security Reference Manual and on the owner's explicit approval of the rework and of
  any fuse or life-cycle step.

### Open decisions that need the owner's approval (not planned)

- The J6 rework (a permanent board change).
- Any fuse write: the sensor enables depend on BOOT_CFG fuses, and the sensor-disable
  fuses can be set only in OEM open.
- The move to OEM closed, which is irreversible (AN14579 Rev. 1.0 §3, p. 4).
- Arming active tamper, which zeroizes secrets and could lose keys.

### Needs the Security Reference Manual

The BBSM registers, the tamper polarity and glitch filter, the active-tamper setup and
the tamper response actions need the i.MX 95 Security Reference Manual (S6), which is
not yet available.

## What is still missing

- S6 (Security Reference Manual). It is needed for the BBSM tamper registers and
  response actions, and for how the ELE behaves when aborted or tampered with. S5
  (IMX95RM Rev. 7) is held since 2026-11-30.
- S8 (the Linux ELE driver and NVM manager). The driver's userspace surface and failure
  reporting are now in the [A55 signals survey](a55-signals-survey.md). Where the key
  store blob is kept is still open.
- S9 (the text of issue #44). This survey follows the survey brief and may not
  cover every point the issue lists.

## Questions for the owner

1. **Where does the tamper signal come from?**
   - (a) An on-chip EdgeLock or SoC tamper input. Its existence is unconfirmed (F1) and
     needs S6.
   - (b) A board-level tamper loop (case switch or mesh) wired to a GPIO the M7 already
     owns in the stock config (F3).
   - (c) Only the SM's existing FCCU faults: debug activation and over-temperature (F2).

   *Recommendation*: (b) together with (c) now. Add (a) if S6 shows the input exists.
   The public sources support (b) and (c); nothing public supports (a).

   *Owner decision, 2026-11-30*: stage 1 is a case-open switch on a free J15 GPIO read
   by Linux on the A55; stage 2, (a) through the J6 rework, waits on S6 and on the
   owner's explicit approval (see
   [The FRDM-IMX95-PRO tamper wiring](#the-frdm-imx95-pro-tamper-wiring)). The input in
   (a) exists (S5), but the A55 non-secure world cannot see it.

2. **Which core runs the tamper response?**
   - (a) The Cortex-M7, through SCMI to the SM and `MU_ELE5` to the ELE.
   - (b) The A55 secure world.
   - (c) The SM alone, using its fault reactions.

   *Recommendation*: (a), with (c) as the backstop. In the stock config the M7 is
   granted the rights to stop the A55 LM and shut down the system (F3). The M7 is
   assumed to stay trustworthy when the A55 side is the part under attack; that rests
   on the isolation the SM config gives, which is **unverified**. The source says the
   delayed FCCU reaction resets the system even if the M7 does not respond (F2). All of
   this was read from the config and source only and is **to be validated** on the
   board.

3. **What does the response do, and in what order?**
   - (a) Reset only, using an SM fault reaction.
   - (b) Stop the A55 LM, zeroise keys in the ELE, then shut down the system.
   - (c) Option (b), but with an ELE abort instead of zeroisation.

   *Recommendation*: none of the zeroising options is fully supported yet; (a) is the
   only one the public sources cover end to end (F2, F3), and it is still **to be
   validated** on the board. (b) as ordered does not
   give a durable deletion. A strict delete counts only once the updated key store is
   written to non-volatile storage (F5). The writer named in the public sources is the
   Linux user-space `nvm_daemon` on the A55 side
   ([decommission survey §4.1](../device-lifecycle/decommission-survey.md)). Once the
   A55 LM is stopped, that daemon is stopped too, so a delete issued after it cannot
   be acknowledged as durable. The key store blob left in storage would still hold the
   keys. Running the strict deletes before stopping the A55 LM does not solve this,
   because the daemon then sits on the side that may be under attack. A persistence
   or irreversible-invalidation path that stays available during containment (for
   example one the M7 or the SM drives) is **unresolved**: no public source read here
   names one (F5, F4). Until one is confirmed, (b) and (c) are both unconfirmed, and
   (a) is the backstop. (c) also depends on unconfirmed abort semantics (F4).

4. **How should keys be zeroised?**
   - (a) Delete each key with the strict flag.
   - (b) Close the key store and destroy its blob in non-volatile storage.
   - (c) An irreversible life-cycle or fuse action.

   *Recommendation*: (a), then (b). Approved (SPEC row `secure-key-handling`, owner decision 241): use the strict
   delete together with the monotonic flag, and count it only when both are acknowledged. Strict on its own waits only for
   persistence, and in the library headers the counter that gives rollback protection
   is advanced by the monotonic flag (F5). Irreversibility stays unresolved until a
   restored pre-deletion blob is shown to be rejected (F5). Both need the key store's
   persistence path to be running when they are issued (question 3); during a tamper
   response that path is unresolved. (c) belongs to `oem-key-provisioning` and is out of
   scope here (F6).

5. **Should the M7 get per-domain power and PHY control?** (This is a change to the
   `system-manager-config` row.)
   - (a) Yes: grant the M7 the power domains and PHYs to cut (for example NETC and
     HSIO).
   - (b) No: the M7 only stops the A55 LM and shuts down the system.

   *Recommendation*: (b) to start with, because the stock config already grants it
   (F3; read from the config, **to be validated** on the board). Choose (a) only if the threat model needs the board to stay up and partly
   working after a tamper event.

6. **Which SM config is the starting point?**
   - (a) `configs/other/mx95frdm-pro.cfg` at `rel_imx_sm_2026q3`, pinned.
   - (b) A config written from scratch.

   *Recommendation*: (a), pinned to that tag (S2).

7. **Are the A55 tamper detector, the NPU model and the IMA log built in this
   repository?** (This is the open question in SPEC.md.)
   - (a) Here.
   - (b) In another repository.
   - (c) Deferred.

   No public source bears on this, so I make no recommendation.

8. **Should the non-public documents be obtained?**
   - (a) Request IMX95RM and the i.MX 95 Security Reference Manual from NXP (NDA if
     needed) and add them to the private reference set.
   - (b) Go ahead on public sources only.

   *Recommendation*: (a). F1 and F4 cannot be settled without them.

   *Done in part, 2026-11-30*: the owner obtained IMX95RM Rev. 7 and the board design
   files and requested the Security Reference Manual under NDA; it is still missing.
