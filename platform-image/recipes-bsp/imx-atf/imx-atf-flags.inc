# TF-A (BL31) release settings, one set for both builds (#377, slice 1 of
# docs/plans/377.md): the imx-atf bbappend requires this file and
# scripts/secure-world-build.sh reads the same line for its BL31 make call, so
# the bl31.bin the boot container ships and the image's are built alike. A
# setting lives nowhere else (docs/secure-world/build.md, "The flags";
# docs/secure-world/tfa-posture.md).
#
#   DEBUG=0                    a release build; bl31.bin is under <PLAT>/release/
#   LOG_LEVEL=20               notices and errors on the console, no verbose log
#   ENABLE_ASSERTIONS=1        assertions stay in the release image
#   HARDEN_SLS=1               straight-line speculation hardening of the code
#   SEPARATE_CODE_AND_RODATA=1 code and read-only data in separate pages
#   SDEI_SUPPORT=0             no SDEI dispatcher
#
# The build script refuses a set that is not NAME=value words, repeats a name,
# lacks DEBUG=0 or names a variable the lock or the script sets itself
# (PLAT, SPD, BL32_BASE, BL32_SIZE, CROSS_COMPILE, BUILD_BASE).
TRUSTED_IMX95_TFA_RELEASE = "DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0"
