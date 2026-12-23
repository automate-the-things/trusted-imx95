# hsm-self-defence

> **Status: NORMATIVE** · Scope: trusted-imx95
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
  Makefile and its includes, every file under `scripts/` but the check itself, and the `.bb`, `.bbappend`, `.bbclass`, `.conf`, `.inc`, `.mk`, `.service` and
  `.sh` files under `platform-image/`;
- a Makefile include that it cannot resolve;
- a missing `.c` or `.h` file of the parser, the state machine, the detector or the reader, or a new file under
  `hsm-self-defence/` other than `a55/detector*` and `a55/reader*`. A missing `detector_main.c` or
  `detector-collect.sh` is not noticed;
- another make target whose name contains the feature's name, or another file in `scripts/` whose name starts with it;
- an IMA appraisal, IMA architecture-policy or EVM option set in `ima.cfg`, or a rule in `ima-policy` other than
  `measure` and `dont_measure`;
- a changed status, folder or fixed sentence in the feature's row of `docs/SPEC.md`, or changed fixed words in its
  lines in `ROADMAP.md`;
- `docs/references/README.md` without an entry for IMX95RM or for the i.MX 95 Security Reference Manual that names the
  feature.

## Security constraints

These are this project's design constraints for the folder, not vendor statements.

- No permanent hardware change without the owner's explicit approval: no fuse write (including the sensor-disable
  fuses, which can be set only while OEM open; IMX95RM §13.5, §16.6), no life-cycle move (OEM closed is
  irreversible; AN14579 Rev. 1.0 §3), no board rework and no arming of active tamper, which zeroises secrets and can
  lose keys. A tamper response never uses a life-cycle or fuse action.
- The J6 header does not reach the tamper pads as the board ships. The rework that connects it must remove the I2C
  links before fitting the tamper links; fitting both would tie a 3.3 V bus to the 1.8 V tamper pads. The rework waits
  on the i.MX 95 Security Reference Manual and on the owner's explicit approval.
- The Cortex-A55 is the side under attack, so it is a witness only: it never decides or issues a key deletion
  ([a55-tamper-response-design.md](a55-tamper-response-design.md)).
- A production image is to disable debugfs ([a55-self-defence-design.md](a55-self-defence-design.md)). The image does not
  do this yet: no kernel fragment and no required kernel option of the image turns it off.
- A key deletion counts as rollback-protected only when the enclave acknowledges both the strict flag and the
  monotonic-counter flag, and it is not counted as irreversible until hardware shows a restored pre-deletion blob is rejected after a reset.
- The board's long-term keys stay in the enclave; the fTPM's identity keys in OP-TEE are not board keys. Software
  cryptography on the A55 makes no claim against power, electromagnetic or fault attacks.
