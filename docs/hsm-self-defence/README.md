# hsm-self-defence

> **Status: NORMATIVE** · Scope: trusted-imx95 · Last verified: 2026-12-27
> Conflicts with this document are defects. Fix them here first.

This repository builds two parts of the feature: the Cortex-A55 tamper detector and the measurement-only IMA log. The
NPU model is a later row. The parts that need trusted-firmware's or go-xkms's `hsm-self-defence` row or
`system-manager-config` are blocked until those rows land, and `make hsm-self-defence-check` refuses any build of them.

## Pages

| Page | Content |
|---|---|
| [cli.md](cli.md) | every make target, script and program, with flags, defaults and exit codes |
| [a55-self-defence-design.md](a55-self-defence-design.md) | what the A55 side can and cannot do about tampering |
| [a55-detector.md](a55-detector.md) | the detector: inputs, reader, command, collector, record, unit, board capture |
| [a55-input-paths.md](a55-input-paths.md) | where each detector input lives on the image |
| [case-switch.md](case-switch.md) | the case-open switch of tamper stage 1: pin, wiring, polarity, device-tree overlay |
| [a55-tamper-response-design.md](a55-tamper-response-design.md) | the A55 HSM service's reaction to the M7's tamper event, and the message contract |
| [tamper-vectors-check.md](tamper-vectors-check.md) | the check of the contract's test vectors |
| [ima.md](ima.md) | the IMA log: options, policy, checks, board capture |
| [ima-log-layout.md](ima-log-layout.md) | the layout of the measurement list |
| [ima-policy-check.md](ima-policy-check.md) | the host check of the IMA policy |

## What the check enforces

`make hsm-self-defence-check` lets the A55 detector (`hsm-self-defence/a55/detector*` and `reader*`) and the
measurement-only IMA log be built. It fails on:

- a build file that names `tamper_event`, `quarantine` or any other path under `hsm-self-defence/`. Build files are the
  Makefile and its includes, every file under `scripts/` but the check itself, and the `.bb`, `.bbappend`,
  `.bbclass`, `.conf`, `.inc`, `.mk`, `.service` and `.sh` files under `platform-image/`. In the byte-code that Python
  keeps in `__pycache__`, the path of the script it was made from does not count;
- a Makefile include that it cannot resolve;
- a missing `.c` or `.h` file of the parser, the state machine, the detector (`detector_main.c` included) or the
  reader, a missing `detector-collect.sh`, or a new file under `hsm-self-defence/` other than `a55/detector*` and
  `a55/reader*`;
- another make target whose name contains the feature's name, or another file in `scripts/` whose name starts with it;
- an IMA appraisal, IMA architecture-policy or EVM option set in `ima.cfg`, or a rule in `ima-policy` other than
  `measure` and `dont_measure`;
- a `docs/SPEC.md` row for the feature without a status word, without a statement that the Cortex-M7 parts are not
  built or without the folder link, or a `ROADMAP.md` line whose section or status word disagrees with that status;
- `docs/references/README.md` without an entry for IMX95RM or for the i.MX 95 Security Reference Manual that names the
  feature.

## Security constraints

These are this project's design constraints for the folder, not vendor statements.

- No permanent hardware change without the owner's explicit approval: no fuse write (including the fuses that disable
  the voltage and glitch sensors, which can be set only while OEM open; IMX95RM Rev. 7 §16.6, p. 364), no life-cycle move (OEM
  closed is irreversible; AN14579 Rev. 1.0 §3.3, p. 4), no board rework and no arming of active tamper, which can lose
  keys. On a violation the BBSM security monitor erases its own secret data (IMX95RM Rev. 7 Ch. 16, p. 363); what the enclave
  erases is not in that manual. A tamper response never uses a life-cycle or fuse action.
- The J6 header does not reach the tamper pads as the board ships. The rework that connects it must take off the I2C
  links R625 and R626 before fitting the tamper links R623 and R624 (UM12527 Rev. 1.0 §2.20, Table 16, p. 23). The I2C
  side is pulled up from 3.3 V and the tamper pads from 1.8 V (design files 95794 rev B1, netlist), so fitting both
  pairs would tie a 3.3 V bus to the 1.8 V tamper pads. The rework waits on the i.MX 95 Security Reference Manual and
  on the owner's explicit approval.
- The Cortex-A55 is the side under attack, so it is a witness only: it never decides or issues a key deletion
  ([a55-tamper-response-design.md](a55-tamper-response-design.md)).
- A production image is to disable debugfs ([a55-self-defence-design.md](a55-self-defence-design.md)). The image does not
  do this yet: no kernel fragment and no required kernel option of the image turns it off.
- A key deletion counts as rollback-protected only when the enclave acknowledges both the strict flag and the
  monotonic-counter flag, and it is not counted as irreversible until hardware shows a restored pre-deletion blob is rejected after a reset.
- The board's long-term keys stay in the enclave; the fTPM's identity keys in OP-TEE are not board keys. Software
  cryptography on the A55 makes no claim against power, electromagnetic or fault attacks.

Not read on a board:

- the voltages on J6 and which links are fitted: they come from the board manual and the design files, not from a
  measurement;
- the rejection of a restored pre-deletion blob after a reset, so no key deletion counts as irreversible yet.
