# hsm-self-defence

The Cortex-A55 tamper detector and the IMA log are built in this repository: the detector is #283 and the IMA log is #284. The NPU model is a later row. The parts that need trusted-firmware's or go-xkms's `hsm-self-defence` row or `system-manager-config` stay blocked until those rows land (#26).

`make hsm-self-defence-check` refuses any build of the blocked parts.
