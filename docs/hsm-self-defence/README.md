# hsm-self-defence

The Cortex-A55 tamper detector and the IMA log are built in this repository (owner, item 372 (a), 2026-11-30): the detector is #283 and the IMA log is #284. The NPU model is a later row. The parts that need trusted-firmware's or go-xkms's `hsm-self-defence` row or `system-manager-config` stay blocked until those rows land (owner rulings 1243 and 1244, #26).

The SPEC sentence that `make hsm-self-defence-check` refuses any build of the feature while it is blocked is owner approved (item 371, 2026-11-30); it now covers the blocked parts.

The case-open switch of tamper stage 1 (#307): its pin, wiring, polarity and device-tree overlay source are in [case-switch.md](case-switch.md).

Where each A55 detector input lives on the image: [a55-input-paths.md](a55-input-paths.md).
