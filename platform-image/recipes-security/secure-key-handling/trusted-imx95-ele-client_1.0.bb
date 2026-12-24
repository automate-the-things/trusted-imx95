# The secure-key-handling client, ele_client (docs/secure-key-handling/client.md,
# "The image recipe"; docs/plans/380.md slice 5; refs #380). Not parsed or
# built yet: no bitbake run on a build host has used this file.
#
# Opt-in. No image recipe names it and CORE_IMAGE_EXTRA_INSTALL is empty by
# default, so no image installs it. A builder takes it with
#   CORE_IMAGE_EXTRA_INSTALL += "trusted-imx95-ele-client"
# Installing it by default waits on owner question Q8. The recipe installs
# the binary only: it starts nothing, adds no unit, rule or account, and
# sets no variable of the library's recipe (the BSP layers pin it;
# docs/secure-key-handling/ele-lib-pins.md).
#
# MISSING: what a build would have to confirm is marked MISSING below: the
# library's header paths in the sysroot, and the package name of the
# library's storage daemon.
SUMMARY = "ELE key-store client ele_client, linked against the image's libele_hsm (opt-in)"
LICENSE = "AGPL-3.0-only"
LIC_FILES_CHKSUM = "file://${COMMON_LICENSE_DIR}/AGPL-3.0-only;md5=73f1eb20517c55bf9493b7dd6e480788"

# The client's own sources, from this repository, not from a copy: THISDIR is
# platform-image/recipes-security/secure-key-handling, so three levels up is
# the repository root. A file:// path only; no network fetch.
FILESEXTRAPATHS:prepend := "${THISDIR}/../../../secure-key-handling/client:"

# The translation units of the client link line in scripts/ele-lib-build.sh,
# in its order. When that line changes, this list and SRC_URI change in the
# same commit (test/platform_image_ele_client_test.sh compares them).
ELE_CLIENT_SRCS = "ele_client.c ele_hsm_backend.c ele_cli_args.c ele_client_cli.c ele_trace.c"

SRC_URI = "file://ele_client.c \
           file://ele_hsm_backend.c \
           file://ele_cli_args.c \
           file://ele_client_cli.c \
           file://ele_trace.c \
           file://ele_hsm_consts_check.c \
           file://ele_client.h \
           file://ele_hsm_backend.h \
           file://ele_cli_args.h \
           file://ele_secure.h \
           file://ele_trace.h \
"

S = "${UNPACKDIR}"

# The image's own library: the recipe meta-freescale provides and meta-imx's
# bbappend pins (ele-lib-pins.md). Build time for hsm_api.h and libele_hsm,
# run time for the shared library.
DEPENDS = "imx-secure-enclave"
# MISSING: the package that carries the library's storage daemon is not
# confirmed by a build; this names the library's main package only.
RDEPENDS:${PN} = "imx-secure-enclave"

# MISSING: the header directories as the library installs them into the
# sysroot. scripts/ele-lib-build.sh compiles against the source tree
# (include, include/hsm, include/common, include/she, include/crrm,
# include/prime, src/plat/<plat>/include, src/common/include); which of
# these the library's do_install copies, and where, is not confirmed.
ELE_CLIENT_INC = "-I${STAGING_INCDIR} -I${STAGING_INCDIR}/hsm -I${STAGING_INCDIR}/common -I${S} -DPSA_COMPLIANT"

do_compile() {
    cd ${S}
    # First: a library whose flag or return-code values differ from the
    # client's fails the build here, before anything links.
    ${CC} -std=gnu11 -fsyntax-only ${ELE_CLIENT_INC} ele_hsm_consts_check.c
    ${CC} ${CFLAGS} -std=gnu11 -Wall -Wextra -Werror ${ELE_CLIENT_INC} \
        -o ${B}/ele_client ${ELE_CLIENT_SRCS} ${LDFLAGS} -lele_hsm -lpthread
}

do_install() {
    install -d ${D}${sbindir}
    install -m 0755 ${B}/ele_client ${D}${sbindir}/ele_client
}
