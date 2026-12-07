# hsm-self-defence

The Cortex-A55 tamper detector and the IMA log are built in this repository (owner, 2026-11-30): the detector is #283 and the IMA log is #284. The NPU model is a later row. The parts that need trusted-firmware's or go-xkms's `hsm-self-defence` row or `system-manager-config` stay blocked until those rows land (owner decision, #26). The SPEC sentence that `make hsm-self-defence-check` refuses any build of the feature while it is blocked is owner approved (2026-11-30); it now covers the blocked parts.

`make hsm-self-defence-check` lets the A55 detector (`hsm-self-defence/a55/detector*` and `reader*`) and the measurement-only IMA log be built, and refuses the M7-facing parts that stay blocked: a build file (the Makefile and its includes, `scripts/`, or a `.bb`, `.bbappend`, `.bbclass`, `.conf`, `.inc`, `.mk`, `.service` or `.sh` file under `platform-image/`) naming `tamper_event`, `quarantine` or any other path under `hsm-self-defence/`; a new file under `hsm-self-defence/` other than the detector's; and an IMA appraisal or EVM option or a rule other than `measure` and `dont_measure`.

The case-open switch of tamper stage 1 (#307): its pin, wiring, polarity and device-tree overlay source are in [case-switch.md](case-switch.md).

Where each A55 detector input lives on the image: [a55-input-paths.md](a55-input-paths.md).

## Security constraints

These are this project's design constraints for the folder, not vendor statements.

- No permanent hardware change without the owner's explicit approval: no fuse write (including the sensor-disable
  fuses, which can be set only while OEM open; IMX95RM Rev. 7 §13.5, §16.6), no life-cycle move (OEM closed is
  irreversible; AN14579 Rev. 1.0 §3), no board rework and no arming of active tamper, which zeroises secrets and can
  lose keys. A tamper response never uses a life-cycle or fuse action.
- The J6 header does not reach the tamper pads as the board ships. The rework that connects it must remove the I2C
  links before fitting the tamper links; fitting both would tie a 3.3 V bus to the 1.8 V tamper pads. The rework waits
  on the i.MX 95 Security Reference Manual and on the owner's explicit approval.
- The Cortex-A55 is the side under attack, so it is a witness only: it never decides or issues a key deletion
  ([a55-tamper-response-design.md](a55-tamper-response-design.md)), and the production image disables debugfs
  ([a55-self-defence-design.md](a55-self-defence-design.md)).
- A key deletion counts only when the enclave acknowledges both the strict flag and the monotonic-counter flag, and it
  is not counted as irreversible until hardware shows a restored pre-deletion blob is rejected after a reset.
- The board's long-term keys stay in the enclave; the fTPM's identity keys in OP-TEE are not board keys. Software cryptography on the A55 makes no claim against power, electromagnetic
  or fault attacks.
