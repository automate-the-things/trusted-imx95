# Issue #284 (part of #26; docs/hsm-self-defence/ima.md): systemd's IMA setup,
# which makes PID 1 load /etc/ima/ima-policy (trusted-imx95-ima-policy) into
# the kernel at boot. OE-core's systemd recipe lists ima in its default
# PACKAGECONFIG; this keeps it on whatever a distro or another layer sets.
PACKAGECONFIG:append = " ima"
