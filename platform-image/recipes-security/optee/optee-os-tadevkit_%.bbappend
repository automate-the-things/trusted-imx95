# The TA dev kit the fTPM TA builds against: the same flags as optee-os
# (SPEC row ftpm, issue #378; the design is docs/ftpm/README.md). The recipe
# optee-os-tadevkit is meta-imx's; a bitbake parse applied this file
# (docs/ftpm/build.md).
require recipes-security/optee/optee-ftpm-flags.inc
