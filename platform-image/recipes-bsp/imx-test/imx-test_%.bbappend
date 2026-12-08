# imx-test (the debug image's /unit_tests) compiles with -g and sets CFLAGS to
# TOOLCHAIN_OPTIONS alone, so OE's DEBUG_PREFIX_MAP never reaches the compiler:
# the build directory lands in the debug info, the GNU build-id hashes it, and
# the makefile's strip keeps the build-id. Two builds in different directories
# then ship binaries that differ in the build-id alone (#204). The recipe passes
# LDFLAGS in CC on every compile and link, so the prefix map goes there.
LDFLAGS:append = " ${DEBUG_PREFIX_MAP}"
