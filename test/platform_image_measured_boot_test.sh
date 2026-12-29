#!/usr/bin/env bash
# test/platform_image_measured_boot_test.sh: the U-Boot append that makes SPL write the
# event log and gives U-Boot proper the driver of the firmware TPM. The patches are those of the pinned commit and have the pinned SHA-256, the
# digest selection and the fragments agree with the patch, the log's place agrees with
# OP-TEE's flags and lies in the secure window, the events agree with the list of stages,
# and the log writer, built for the host, writes logs measured-boot-check.py reads. The
# driver and its device tree node are in the rpmb selection of the TPM's NV only, and the RPMB relay,
# built for the host, passes on three request types. Each
# rule also runs on a copy that breaks it. No bitbake, no network, no board.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECKS="$TMP_ROOT/checks.py"
cat >"${CHECKS:?}" <<'EOF'
"""checks.py TREE CASE [ARG...]: one rule on the files of TREE."""
import importlib.util
import itertools
import os
import re
import subprocess
import sys
from pathlib import Path

TREE = Path(sys.argv[1])
FILES = TREE / "platform-image/recipes-bsp/u-boot/files"
APPEND = (TREE / "platform-image/recipes-bsp/u-boot/u-boot-imx_%.bbappend").read_text()
FLAGS = (TREE / "platform-image/recipes-security/optee/optee-ftpm-flags.inc").read_text()
DIGESTS = ("sha256", "sha384", "sha512")
PREFIX = "CONFIG_SPL_IMX_EVENT_LOG"


def need(ok, text):
    if not ok:
        sys.exit("error: " + text)


def one(pattern, text, what):
    found = re.findall(pattern, text, re.M)
    need(len(found) == 1, f"{what}: found {len(found)} times")
    return found[0]


def lock(name, key):
    return one(rf"^{key}=(\S+)$", (TREE / name).read_text(), key)


def commit():
    return lock("boot-container/inputs.lock", "uboot_commit")


def patch_text():
    return "".join(p.read_text() for p in sorted((FILES / commit()).glob("*.patch")))


def new_files():
    """{path: text} of the files the patch creates."""
    files = {}
    pattern = r"^--- /dev/null\n\+\+\+ b/(\S+)\n@@ -0,0 \+1,(\d+) @@.*\n"
    text = patch_text()
    for m in re.finditer(pattern, text, re.M):
        lines = text[m.end():].split("\n")[:int(m.group(2))]
        need(all(line.startswith("+") for line in lines), f"{m.group(1)}: a line is not an added line")
        files[m.group(1)] = "".join(line[1:] + "\n" for line in lines)
    return files


def configs(name="measured-boot.cfg"):
    """{option: value} of a fragment, None for an option that is off."""
    values = {}
    for line in (FILES / name).read_text().splitlines():
        m = re.fullmatch(r'(CONFIG_\w+)=("(?:[^"\\]|\\.)*"|\S+)|# (CONFIG_\w+) is not set', line)
        if m:
            option = m.group(1) or m.group(3)
            need(option not in values, f"{name} sets {option} twice")
            values[option] = m.group(2)
    return values


def recipe_function(name, values):
    """Runs a shell function of the append by sh, as the recipe does, and exits with its status."""
    body = one(rf"^({name}\(\) \{{\n(?:.*\n)*?\}}\n)", APPEND, name)
    for key, value in values.items():
        body = body.replace("${" + key + "}", value)
    script = 'bbfatal() { echo "bbfatal: $*"; exit 1; }\n' + body + name + "\n"
    sys.exit(subprocess.run(["sh", "-c", script], check=False).returncode)


def case_directory():
    have = sorted(p.name for p in FILES.iterdir() if p.is_dir())
    need(have == [commit()], f"patch directories {have}, the pinned commit is {commit()}")


def case_pin(rev=None):
    """The append's check, run by sh as the recipe's function is."""
    name = "trusted_imx95_uboot_patch_check"
    need(f'do_fetch[prefuncs] += "{name}"\n' in APPEND, "do_fetch does not run the check")
    recipe_function(name, {
        "SRCREV": commit() if rev is None else rev,
        "TRUSTED_IMX95_UBOOT_FILES": str(FILES),
        "TRUSTED_IMX95_UBOOT_PATCH_SHA256": one(
            r'^TRUSTED_IMX95_UBOOT_PATCH_SHA256 = "([0-9a-f]{64})"$', APPEND, "the pin"),
    })


def case_sources():
    base = re.findall(r'^SRC_URI \+= "file://(\S+)"$', APPEND, re.M)
    patches = [commit() + "/" + p.name for p in sorted((FILES / commit()).iterdir())]
    need(base == patches + ["measured-boot.cfg", "measured-boot-${TRUSTED_IMX95_MEASURED_BOOT_ALGS}.cfg",
                            "ftpm-${TRUSTED_IMX95_FTPM_NV}.cfg"],
         f"SRC_URI += has {base}")
    need(len(re.findall(r"^SRC_URI", APPEND, re.M)) == len(base), "another SRC_URI line")


def selection(variable, value):
    """The value, or the append's default, after the append's check of it."""
    if value is None:
        value = one(rf'^{variable} \?= "(.*)"$', APPEND, "the default of " + variable)
    expression = one(rf"^OVERRIDES \.= \"\$\{{@(.*'{variable}'.*)\}}\"$", APPEND, "the check of " + variable)

    class Data:
        @staticmethod
        def getVar(name):
            need(name == variable, f"reads {name}")
            return value

    class Bb:
        @staticmethod
        def fatal(text):
            sys.exit("fatal: " + text)

    need(eval(expression, {"d": Data, "bb": Bb}) == "", "the check adds an override")
    return value


def case_digests(value=None):
    """The append's check of a digest selection; prints the options of its fragment."""
    value = selection("TRUSTED_IMX95_MEASURED_BOOT_ALGS", value)
    print("digests " + " ".join((FILES / f"measured-boot-{value}.cfg").read_text().split()) + ";")


def case_options():
    symbols = {"CONFIG_" + name for name in re.findall(r"^\+config (\w+)$", patch_text(), re.M)}
    base = configs()
    need(set(base) == symbols, f"options of one side only: {sorted(set(base) ^ symbols)}")
    need(base[PREFIX] == "y", "the event log is not on")
    for digest in DIGESTS:
        option = f"{PREFIX}_{digest.upper()}"
        need(base[option] is None, f"measured-boot.cfg sets {option}")
    want = {"measured-boot-" + "-".join(chosen) + ".cfg": "".join(f"{PREFIX}_{d.upper()}=y\n" for d in chosen)
            for count in (1, 2, 3) for chosen in itertools.combinations(DIGESTS, count)}
    have = {p.name: p.read_text() for p in FILES.glob("measured-boot-*.cfg")}
    need(have == want, f"the digest fragments are {have}")
    for name in want:
        selection("TRUSTED_IMX95_MEASURED_BOOT_ALGS", name[len("measured-boot-"):-len(".cfg")])


NV = "TRUSTED_IMX95_FTPM_NV"
NODE = "imx95-19x19-frdm-pro-ftpm.dtsi"
DRIVER = ("TEE", "OPTEE", "TPM", "TPM_V2", "TPM2_FTPM_TEE", "SUPPORT_EMMC_RPMB")
OFF = ("CMD_MMC_RPMB", "CMD_OPTEE_RPMB", "CMD_OPTEE", "CMD_TPM", "SCP03", "TPM_V1", "OPTEE_TA_AVB",
       "OPTEE_TA_SCP03", "OPTEE_SERVICE_DISCOVERY", "CHIMP_OPTEE", "SCMI_AGENT_OPTEE", "EFI_TCG2_PROTOCOL")


def case_ftpm_nv(value=None):
    """The append's check of an NV selection, whose default is that of OP-TEE's flags."""
    default = one(rf'^{NV} \?= "(.*)"$', FLAGS, "OP-TEE's default")
    need(default == "reefs", f"OP-TEE's default is {default}")
    need(selection(NV, None) == default, "the append has another default than OP-TEE's flags")
    fragment = FILES / f"ftpm-{selection(NV, value)}.cfg"
    need(fragment.is_file(), f"the append takes a selection without {fragment.name}")
    print(f"fragment {fragment.name};")


def case_ftpm_match(work, value, record=None):
    """The append's comparison of U-Boot's selection with the record the TA deployed."""
    name = "trusted_imx95_ftpm_nv_match"
    need('do_compile[depends] += "optee-ftpm:do_deploy"\n' in APPEND, "do_compile does not wait for the TA's record")
    need(f'do_compile[prefuncs] += "{name}"\n' in APPEND, "do_compile does not compare the selections")
    if record is not None:
        Path(work, "optee-ftpm").mkdir()
        Path(work, "optee-ftpm/ftpm-nv").write_text(record)
    recipe_function(name, {"DEPLOY_DIR_IMAGE": work, NV: value})


def case_ftpm_options():
    have = sorted(p.name for p in FILES.glob("ftpm-*.cfg"))
    need(have == ["ftpm-reefs.cfg", "ftpm-rpmb.cfg"], f"the NV fragments are {have}")
    lines = (FILES / "ftpm-reefs.cfg").read_text().splitlines()
    need(all(line.startswith("# ") for line in lines) and not configs("ftpm-reefs.cfg"), "reefs changes an option")
    rpmb = configs("ftpm-rpmb.cfg")
    on = {key: value for key, value in rpmb.items() if value is not None}
    want = {"CONFIG_" + name: "y" for name in DRIVER} | {"CONFIG_DEVICE_TREE_INCLUDES": f'"{NODE}"'}
    need(on == want, f"rpmb turns on {sorted(on)}")
    left = sorted("CONFIG_" + name for name in OFF if rpmb.get("CONFIG_" + name, "") is not None)
    need(not left, f"rpmb does not turn off {left}")


def case_ftpm_node():
    trees = {name: text for name, text in new_files().items() if "microsoft,ftpm" in text}
    need(list(trees) == ["arch/arm/dts/" + NODE], f"the node is in {sorted(trees)}")
    body = re.sub(r"/\*.*?\*/|//[^\n]*", "", trees["arch/arm/dts/" + NODE], flags=re.S)
    need(" ".join(body.split()) == '/ { ftpm { compatible = "microsoft,ftpm"; }; };', "the node has other content")
    need(not re.search(r'^\+#include .*ftpm', patch_text(), re.M), "a patch includes the node")
    users = sorted(p.name for p in FILES.glob("*.cfg") if NODE in p.read_text())
    need(users == ["ftpm-rpmb.cfg"], f"the node is included by {users}")


RELAY = "drivers/tee/optee/rpmb.c"
RELAY_C = """
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef unsigned long ulong;
#define debug(...) do { } while (0)
#define TEE_SUCCESS 0
#define TEE_ERROR_BAD_PARAMETERS 0xffff0006
#define TEE_ERROR_NOT_SUPPORTED 0xffff000a
struct s_rpmb { u8 other[510]; u16 request; };
static inline u16 get_unaligned_be16(const void *p)
{
	const u8 *b = p;
	return b[0] << 8 | b[1];
}
@CODE@
static u8 mem[3 * 512 + 1];
static u32 send(ulong size, int a, int b, int c)
{
	int types[] = { a, b, c }, i;

	memset(mem, 0, sizeof(mem));
	for (i = 0; i < 3; i++) {
		mem[1 + i * 512 + 510] = types[i] >> 8;
		mem[1 + i * 512 + 511] = types[i];
	}
	return rpmb_check_frames(mem + 1, size);
}
int main(void)
{
	int type;

	for (type = 0; type < 0x10000; type++)
		if (!send(512, type, 0, 0))
			printf("%d ", type);
	printf("alone, ");
	for (type = 0; type < 0x10000; type++)
		if (!send(1536, 3, 3, type))
			printf("%d ", type);
	printf("last, ");
	for (type = 0; type < 0x10000; type++)
		if (!send(1536, type, 3, 3))
			printf("%d ", type);
	printf("first, ");
	for (type = 0; type < 1536; type++)
		if (!send(type, 3, 3, 3))
			printf("%d ", type);
	printf("bytes\\n");
	return 0;
}
"""


def case_relay(work):
    """Patch 0003's check of the RPMB frames, built for the host, and its place before the eMMC."""
    parts = re.findall(rf"^diff --git a/{RELAY} b/{RELAY}\n(.*?)(?=^diff --git |\Z)", patch_text(), re.M | re.S)
    need(len(parts) == 1, f"{len(parts)} patches change the RPMB relay")
    call = ("\n \tcase RPMB_CMD_DATA_REQ:\n"
            "+\t\tres = rpmb_check_frames(RPMB_REQ_DATA(req),\n"
            "+\t\t\t\t\treq_size - sizeof(struct rpmb_req));\n"
            "+\t\tif (res != TEE_SUCCESS)\n"
            "+\t\t\treturn res;\n"
            " \t\tmmc = get_mmc(")
    need(call in parts[0], "the relay does not check the frames before it selects the eMMC")
    code = "\n".join(re.findall(r"^\+(#define RPMB_FRAME_.*)$", parts[0], re.M))
    body = one(r"^(\+static u32 rpmb_check_frames\((?:.*\n)*?\+\}\n)", parts[0], "rpmb_check_frames")
    need(all(line.startswith("+") for line in body.splitlines()), "rpmb_check_frames is not all added lines")
    code += "\n" + "".join(line[1:] + "\n" for line in body.splitlines())
    source, binary = Path(work) / "relay.c", Path(work) / "relay"
    source.write_text(RELAY_C.replace("@CODE@", code))
    subprocess.run(["cc", "-std=gnu11", "-Wall", "-Werror", "-o", str(binary), str(source)], check=True)
    passed = subprocess.run([str(binary)], check=True, capture_output=True, text=True).stdout.strip()
    need(passed == "2 3 4 alone, 2 3 4 last, 2 3 4 first, 512 1024 bytes", f"the relay passes on {passed}")


def case_hashes():
    """Each digest option selects its SPL hash; lib/sha512.c builds SHA-384 only with CONFIG_SHA384."""
    for digest in DIGESTS:
        name = digest.upper()
        block = one(rf"^\+config SPL_IMX_EVENT_LOG_{name}\n((?:\+\t.*\n)+)", patch_text(), name)
        have = set(re.findall(r"^\+\tselect (\w+)", block, re.M))
        want = {"SPL_" + name} | ({name} if digest == "sha384" else set())
        need(have == want, f"the option of {digest} selects {sorted(have)}, want {sorted(want)}")


def case_place():
    base = configs()
    start, size = (int(base[f"{PREFIX}_{key}"], 16) for key in ("ADDR", "SIZE"))
    want = tuple(int(one(rf"^TRUSTED_IMX95_OPTEE_EVENT_LOG_FLAGS\[on\] = .*\b{key}=(0x[0-9A-Fa-f]+)", FLAGS, key), 16)
                 for key in ("CFG_TPM_LOG_BASE_ADDR", "CFG_TPM_MAX_LOG_SIZE"))
    need((start, size) == want, "the log's place is not the one OP-TEE reads")
    bsp = {key: int(lock("secure-world/bsp.lock", key), 16) for key in (
        "BL31_BASE", "BL31_SIZE", "BL32_BASE", "BL32_SIZE", "SM_SECURE_BASE", "SM_SECURE_END")}
    end = start + size - 1
    need(bsp["SM_SECURE_BASE"] <= start and end <= bsp["SM_SECURE_END"], "the log is outside the secure window")
    for image in ("BL31", "BL32"):
        first = bsp[image + "_BASE"]
        need(int(base[f"{PREFIX}_{image}_ADDR"], 16) == first, f"{image} is measured at another address")
        need(end < first or start >= first + bsp[image + "_SIZE"], f"the log overlaps {image}")


def case_events():
    files = new_files()
    measure, writer = files["common/spl/spl_imx_measure.c"], files["common/spl/spl_event_log.c"]
    rows = dict(re.findall(r'^\t\{ (CONFIG_\w+), "(\w+)" \},$', measure, re.M))
    stage = {f"{PREFIX}_BL31_ADDR": "bl31", f"{PREFIX}_BL32_ADDR": "op-tee", "CONFIG_TEXT_BASE": "u-boot"}
    need(set(rows) == set(stage), f"the patch measures {sorted(rows)}")
    pcr = one(r"^#define LOG_PCR\s+(\d+)$", measure, "LOG_PCR")
    need(writer.count("put32(p, EV_POST_CODE)") == 1, "the event type is not EV_POST_CODE")
    wrote = {stage[key]: [pcr, "0x00000001", name] for key, name in rows.items()}
    listed = {}
    for line in (TREE / "measured-boot/stages.txt").read_text().splitlines():
        cells = line.split("|")
        if not line.startswith("#") and cells[1] == "event" and "unset" not in cells[2:5]:
            listed[cells[0]] = cells[2:5]
    need(wrote == listed, f"the patch writes {wrote}, the list has {listed}")


COMMON_H = """
#ifndef COMMON_H
#define COMMON_H
#include <stddef.h>
#include <stdint.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef unsigned long ulong;
#define IS_ENABLED(x) (x)
#define ARRAY_SIZE(x) ((int)(sizeof(x) / sizeof((x)[0])))
#define TPM2_SHA1_DIGEST_SIZE 20
#define EV_POST_CODE 1u
#define EV_NO_ACTION 3u
#define TPM2_ALG_SHA256 0x0b
#define TPM2_ALG_SHA384 0x0c
#define TPM2_ALG_SHA512 0x0d
#define TCG_EFI_SPEC_ID_EVENT_SIGNATURE_03 "Spec ID Event03"
#define TCG_EFI_SPEC_ID_EVENT_SPEC_VERSION_MAJOR_TPM2 2
#define TCG_EFI_SPEC_ID_EVENT_SPEC_VERSION_MINOR_TPM2 0
#define TCG_EFI_SPEC_ID_EVENT_SPEC_VERSION_ERRATA_TPM2 2
#define SHA256_SUM_LEN 32
#define SHA384_SUM_LEN 48
#define SHA512_SUM_LEN 64
#define CHUNKSZ_SHA256 1
#define CHUNKSZ_SHA384 1
#define CHUNKSZ_SHA512 1
static inline void put_unaligned_le16(u16 v, void *p)
{
	u8 *b = p;
	b[0] = v;
	b[1] = v >> 8;
}
static inline void put_unaligned_le32(u32 v, void *p)
{
	put_unaligned_le16(v, p);
	put_unaligned_le16(v >> 16, (u8 *)p + 2);
}
void sha256_csum_wd(const unsigned char *, unsigned, unsigned char *, unsigned);
void sha384_csum_wd(const unsigned char *, unsigned, unsigned char *, unsigned);
void sha512_csum_wd(const unsigned char *, unsigned, unsigned char *, unsigned);
#endif
"""

MAIN_C = """
#include <stdio.h>
#include "common.h"
#include <spl_event_log.h>
#define FILL(name, size) \\
void name(const unsigned char *in, unsigned len, unsigned char *out, unsigned chunk) \\
{ (void)len; (void)chunk; memset(out, in[0], size); }
FILL(sha256_csum_wd, 32)
FILL(sha384_csum_wd, 48)
FILL(sha512_csum_wd, 64)
static u8 mem[4096 + 64];
static int build(struct spl_event_log *log, u32 size)
{
	if (spl_event_log_start(log, mem, size) ||
	    spl_event_log_add(log, 0, "SECURE_RT_EL3", "\\x11", 1) ||
	    spl_event_log_add(log, 0, "BL_33", "\\x22", 1) ||
	    spl_event_log_add(log, 0, "SECURE_RT_EL1_OPTEE", "\\x33", 1))
		return -1;
	return spl_event_log_finish(log);
}
int main(int argc, char **argv)
{
	struct spl_event_log log;
	u32 full, size, i;
	FILE *f;

	if (argc != 2 || build(&log, 4096))
		return 2;
	full = log.used;
	f = fopen(argv[1], "wb");
	if (!f || fwrite(mem, 1, full, f) != full || fclose(f))
		return 3;
	for (size = 16; size <= 4096; size += 16) {
		memset(mem, 0xa5, sizeof(mem));
		if ((build(&log, size) == 0) != (size >= full))
			return 4;
		for (i = size; i < sizeof(mem); i++)
			if (mem[i] != 0xa5)
				return 5;
	}
	return 0;
}
"""

STUBS = ("tpm_tcg2.h asm/unaligned.h linux/kconfig.h linux/kernel.h linux/string.h linux/types.h "
         "u-boot/sha256.h u-boot/sha512.h").split()


def case_writer(work, size, *digests):
    """Builds the patch's log writer with cc, runs it and parses its log."""
    work = Path(work)
    files = {"stub/" + name: '#include "common.h"\n' for name in STUBS}
    files.update({"stub/common.h": COMMON_H, "main.c": MAIN_C})
    files.update(("new/" + name, text) for name, text in new_files().items())
    for name, text in files.items():
        (work / name).parent.mkdir(parents=True, exist_ok=True)
        (work / name).write_text(text)
    flags = [f"-D{PREFIX}_{d.upper()}={int(d in digests)}" for d in DIGESTS]
    subprocess.run(["cc", "-std=gnu11", "-Wall", "-Werror", *flags, f"-I{work}/stub", f"-I{work}/new/include",
                    "-o", str(work / "writer"), str(work / "new/common/spl/spl_event_log.c"),
                    str(work / "main.c")], check=True)
    log = work / "eventlog.bin"
    code = subprocess.run([str(work / "writer"), str(log)], check=False).returncode
    need(code == 0, f"the writer's host run exits {code}")
    need(log.stat().st_size == int(size), f"the log has {log.stat().st_size} bytes, want {size}")
    spec = importlib.util.spec_from_file_location("check", TREE / "scripts/measured-boot-check.py")
    check = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(check)
    parsed = check.parse_log(work)
    sizes = {0x0b: 32, 0x0c: 48, 0x0d: 64}
    want_algs = {alg: n for (alg, n), d in zip(sizes.items(), DIGESTS) if d in digests}
    need(dict(parsed.algorithms) == want_algs, f"the header lists {parsed.algorithms}")
    want = [(0, 1, name + b"\0", {alg: bytes([fill]) * n for alg, n in want_algs.items()}) for name, fill in (
        (b"SECURE_RT_EL3", 0x11), (b"BL_33", 0x22), (b"SECURE_RT_EL1_OPTEE", 0x33))]
    have = [tuple(event)[1:3] + (bytes(event[4]), dict(event[3])) for event in parsed.events]
    need(have == want, f"the log holds {have}")


sys.dont_write_bytecode = True
os.umask(0o022)
globals()["case_" + sys.argv[2]](*sys.argv[3:])
print("held")
EOF

U=platform-image/recipes-bsp/u-boot
INC=platform-image/recipes-security/optee/optee-ftpm-flags.inc
APPEND="$U/u-boot-imx_%.bbappend"
on() { run python3 -I "$CHECKS" "$@"; }

COMMIT=
while IFS='=' read -r key value; do
	[ "$key" != uboot_commit ] || COMMIT=$value
done <"$ROOT/boot-container/inputs.lock"
PATCH="$U/files/$COMMIT/0001-spl-imx-measure-the-container-images.patch"

# tree <name>: T is a copy of the checked files.
tree() {
	local f
	T="${TMP_ROOT:?}/tree-$1"
	for f in "$INC" boot-container/inputs.lock secure-world/bsp.lock measured-boot/stages.txt \
		scripts/measured-boot-check.py; do
		mkdir -p "$T/${f%/*}"
		cp "$ROOT/$f" "$T/$f"
	done
	mkdir -p "$T/${U%/*}"
	cp -R "$ROOT/$U" "$T/$U"
}

# broken <name> <file> <old> <new>: T is a copy of the checked files with one text replaced.
broken() {
	tree "$1"
	python3 -I -c 'import sys
path, old, new = sys.argv[1:]
text = open(path).read()
assert old in text and old != new
open(path, "w").write(text.replace(old, new, 1))' "$T/$2" "$3" "$4" || fail "$1: the copy is not altered"
}

on "$ROOT" directory
check "the patch directory has the name of the pinned U-Boot commit" 0
broken directory boot-container/inputs.lock "uboot_commit=$COMMIT" "uboot_commit=0${COMMIT#?}"
on "$T" directory
check "another pinned commit has no patch directory" 1 "patch directories"

on "$ROOT" pin
check "the patches have the pinned SHA-256" 0
on "$ROOT" pin "0${COMMIT#?}"
check "the append refuses another U-Boot commit" 1 "bbfatal: U-Boot commit 0${COMMIT#?} has no measured-boot patches"
on "$ROOT" pin ""
check "the append refuses an empty U-Boot commit" 1 "has no measured-boot patches"
broken pin "$PATCH" "SECURE_RT_EL3" "SECURE_RT_EL4"
on "$T" pin
check "an altered patch breaks the pin" 1 "bbfatal: the U-Boot patches have the SHA-256"
tree second
SECOND="${T:?}/${U:?}/files/${COMMIT:?}/0004-x.patch"
[ ! -e "$SECOND" ] || fail "second: the copy already has the file"
echo x >"${SECOND:?}"
[ -s "$SECOND" ] || fail "second: the copy is not altered"
on "$T" pin
check "another patch file breaks the pin" 1 "bbfatal: the U-Boot patches have the SHA-256"
on "$T" sources
check "a patch file that SRC_URI does not name is refused" 1 "SRC_URI += has"

on "$ROOT" sources
check "SRC_URI has every patch, the base fragment, the digest fragment and the NV fragment" 0
broken order "$APPEND" "SRC_URI += \"file://measured-boot-" "SRC_URI =+ \"file://measured-boot-"
on "$T" sources
check "a digest fragment before the base fragment is refused" 1 "SRC_URI += has"

on "$ROOT" digests
check "the default digest is SHA-256" 0 "digests CONFIG_SPL_IMX_EVENT_LOG_SHA256=y;"
on "$ROOT" digests sha256-sha384-sha512
check "all three digests can be on" 0 "digests CONFIG_SPL_IMX_EVENT_LOG_SHA256=y CONFIG_SPL_IMX_EVENT_LOG_SHA384=y CONFIG_SPL_IMX_EVENT_LOG_SHA512=y;"
on "$ROOT" digests sha256-sha1
check "an unknown digest name stops the parse" 1 "fatal: TRUSTED_IMX95_MEASURED_BOOT_ALGS: 'sha256-sha1' is not"
for value in "" " "; do
	on "$ROOT" digests "$value"
	check "an empty list of digests ('$value') stops the parse" 1 "fatal: TRUSTED_IMX95_MEASURED_BOOT_ALGS: '$value' is not"
done
on "$ROOT" digests "sha256 sha384"
check "a list with a space stops the parse" 1 "fatal: TRUSTED_IMX95_MEASURED_BOOT_ALGS: 'sha256 sha384' is not"

on "$ROOT" options
check "the fragments set every option of the patch and no other" 0
broken option "$U/files/measured-boot.cfg" "CONFIG_SPL_IMX_EVENT_LOG_SIZE=" "CONFIG_SPL_IMX_EVENT_LOG_BYTES="
on "$T" options
check "an option the patch does not have is refused" 1 "options of one side only"
broken digest-on "$U/files/measured-boot.cfg" "# CONFIG_SPL_IMX_EVENT_LOG_SHA512 is not set" "CONFIG_SPL_IMX_EVENT_LOG_SHA512=y"
on "$T" options
check "a digest that the base fragment sets is refused" 1 "measured-boot.cfg sets"
broken fragment "$U/files/measured-boot-sha256-sha512.cfg" "_SHA512=y" "_SHA384=y"
on "$T" options
check "a fragment with another digest than its name is refused" 1 "the digest fragments are"

on "$ROOT" ftpm_nv
check "the NV of the firmware TPM is reefs by default, as in OP-TEE's flags" 0 "fragment ftpm-reefs.cfg;"
on "$ROOT" ftpm_nv rpmb
check "the NV can be rpmb" 0 "fragment ftpm-rpmb.cfg;"
for value in RPMB "" "reefs rpmb"; do
	on "$ROOT" ftpm_nv "$value"
	check "another NV selection ('$value') stops the parse" 1 "fatal: TRUSTED_IMX95_FTPM_NV must be reefs or rpmb, not $value"
done
broken nv-default "$APPEND" 'TRUSTED_IMX95_FTPM_NV ?= "reefs"' 'TRUSTED_IMX95_FTPM_NV ?= "rpmb"'
on "$T" ftpm_nv
check "an append with another default is refused" 1 "another default than OP-TEE's flags"
broken nv-flags "$INC" 'TRUSTED_IMX95_FTPM_NV ?= "reefs"' 'TRUSTED_IMX95_FTPM_NV ?= "rpmb"'
on "$T" ftpm_nv
check "OP-TEE's flags with another default are refused" 1 "OP-TEE's default is rpmb"
broken nv-check "$APPEND" "in ('reefs', 'rpmb')" "in ('reefs', 'rpmb', 'none')"
on "$T" ftpm_nv none
check "an append that takes a selection without a fragment is refused" 1 "a selection without ftpm-none.cfg"

# match <tree> <selection of U-Boot> [record of the TA]: the comparison, with a new deploy directory.
match() {
	local tree=$1
	shift
	on "$tree" ftpm_match "$(mktemp -d "$TMP_ROOT/match.XXXXXX")" "$@"
}
for value in reefs rpmb; do
	match "$ROOT" "$value" "$value
"
	check "a U-Boot and a TA of $value are built" 0
done
for pair in reefs:rpmb rpmb:reefs; do
	match "$ROOT" "${pair%:*}" "${pair#*:}
"
	check "a U-Boot of ${pair%:*} with a TA of ${pair#*:} is refused" 1 \
		"bbfatal: the fTPM TA was built with TRUSTED_IMX95_FTPM_NV=${pair#*:}, U-Boot with TRUSTED_IMX95_FTPM_NV=${pair%:*}:"
done
match "$ROOT" reefs ""
check "an empty record of the TA is refused" 1 "TRUSTED_IMX95_FTPM_NV=<empty>, U-Boot with"
match "$ROOT" reefs
check "a missing record of the TA is refused" 1 "optee-ftpm/ftpm-nv: optee-ftpm deployed no NV selection"
broken match-run "$APPEND" 'do_compile[prefuncs] += "trusted_imx95_ftpm_nv_match"' "#"
match "$T" reefs "reefs
"
check "an append that does not run the comparison is refused" 1 "do_compile does not compare the selections"
broken match-order "$APPEND" 'do_compile[depends] += "optee-ftpm:do_deploy"' "#"
match "$T" reefs "reefs
"
check "an append that does not wait for the TA is refused" 1 "do_compile does not wait for the TA's record"

on "$ROOT" ftpm_options
check "rpmb turns on the driver and no command, reefs changes no option" 0
broken nv-reefs "$U/files/ftpm-reefs.cfg" "# The" "CONFIG_TEE=y
# The"
on "$T" ftpm_options
check "a reefs fragment that turns an option on is refused" 1 "reefs changes an option"
for option in TEE OPTEE TPM TPM_V2 TPM2_FTPM_TEE SUPPORT_EMMC_RPMB; do
	broken "nv-$option" "$U/files/ftpm-rpmb.cfg" "CONFIG_$option=y" "# CONFIG_$option is not set"
	on "$T" ftpm_options
	check "an rpmb fragment without $option is refused" 1 "rpmb turns on"
done
for option in CMD_MMC_RPMB CMD_OPTEE_RPMB CMD_OPTEE CMD_TPM SCP03 EFI_TCG2_PROTOCOL; do
	broken "nv-$option" "$U/files/ftpm-rpmb.cfg" "# CONFIG_$option is not set" "CONFIG_$option=y"
	on "$T" ftpm_options
	check "an rpmb fragment with $option is refused" 1 "rpmb turns on"
	broken "nv-no-$option" "$U/files/ftpm-rpmb.cfg" "# CONFIG_$option is not set" "#"
	on "$T" ftpm_options
	check "an rpmb fragment that leaves $option at its default is refused" 1 "rpmb does not turn off ['CONFIG_$option']"
done

tree nv-twice
echo "CONFIG_CMD_TPM=y" >>"${T:?}/${U:?}/files/ftpm-rpmb.cfg"
on "$T" ftpm_options
check "a fragment that sets an option again at its end is refused" 1 "ftpm-rpmb.cfg sets CONFIG_CMD_TPM twice"
tree nv-twice-quoted
printf '%s\n' 'CONFIG_BOOTARGS="a b"' 'CONFIG_BOOTARGS="c d"' >>"${T:?}/${U:?}/files/ftpm-rpmb.cfg"
on "$T" ftpm_options
check "a fragment that sets an option with spaces in its value twice is refused" 1 "ftpm-rpmb.cfg sets CONFIG_BOOTARGS twice"

NODE_PATCH="$U/files/$COMMIT/0002-arm-dts-imx95-frdm-pro-add-a-firmware-TPM-fragment.patch"
on "$ROOT" ftpm_node
check "the node of the firmware TPM is in the patch, and only rpmb includes it" 0
broken node "$NODE_PATCH" '"microsoft,ftpm"' '"microsoft,tpm"'
on "$T" ftpm_node
check "a patch without the node is refused" 1 "the node is in []"
broken node-property "$NODE_PATCH" '"microsoft,ftpm";' '"microsoft,ftpm"; status = "okay";'
on "$T" ftpm_node
check "a node with another property is refused" 1 "the node has other content"
broken node-reefs "$U/files/ftpm-reefs.cfg" "# The" 'CONFIG_DEVICE_TREE_INCLUDES="imx95-19x19-frdm-pro-ftpm.dtsi"
# The'
on "$T" ftpm_node
check "a reefs fragment that includes the node is refused" 1 "the node is included by"
broken node-rpmb "$U/files/ftpm-rpmb.cfg" "frdm-pro-ftpm.dtsi" "frdm-pro.dtsi"
on "$T" ftpm_node
check "an rpmb fragment that does not include the node is refused" 1 "the node is included by []"

on "$ROOT" hashes
check "each digest option selects the hash code it calls" 0
broken hashes "$PATCH" "+	select SHA384 " "+	select SHA512 "
on "$T" hashes
check "a SHA-384 option without SHA384 is refused" 1 "the option of sha384 selects"

on "$ROOT" place
check "the log's place is OP-TEE's, in the secure window and outside BL31 and OP-TEE" 0
broken optee "$INC" "CFG_TPM_LOG_BASE_ADDR=0x8A300000" "CFG_TPM_LOG_BASE_ADDR=0x8A301000"
on "$T" place
check "another address in OP-TEE's flags is refused" 1 "not the one OP-TEE reads"
broken size "$INC" "CFG_TPM_MAX_LOG_SIZE=0x1000" "CFG_TPM_MAX_LOG_SIZE=0x2000"
on "$T" place
check "another size in OP-TEE's flags is refused" 1 "not the one OP-TEE reads"
broken window secure-world/bsp.lock "SM_SECURE_END=0x8DFFFFFF" "SM_SECURE_END=0x8A300FFE"
on "$T" place
check "a log that ends outside the secure window is refused" 1 "outside the secure window"
broken overlap secure-world/bsp.lock "BL31_SIZE=0x00040000" "BL31_SIZE=0x00100001"
on "$T" place
check "a log that overlaps BL31 is refused" 1 "the log overlaps BL31"

on "$ROOT" events
check "the patch writes the events of the list of stages" 0
broken name measured-boot/stages.txt "|BL_33|" "|BL_32|"
on "$T" events
check "an event name that differs from the list is refused" 1 "the patch writes"
broken pcr "$PATCH" "+#define LOG_PCR		0" "+#define LOG_PCR		1"
on "$T" events
check "a PCR that differs from the list is refused" 1 "the patch writes"

if command -v cc >/dev/null 2>&1; then
	# writer <tree> <size> <digest...>: the log writer of a tree, in a new directory.
	writer() {
		local tree=$1
		shift
		on "$tree" writer "$(mktemp -d "$TMP_ROOT/writer.XXXXXX")" "$@"
	}
	writer "$ROOT" 256 sha256
	check "the log writer: SHA-256, 256 bytes" 0
	writer "$ROOT" 304 sha384
	check "the log writer: SHA-384, 304 bytes" 0
	writer "$ROOT" 624 sha256 sha384 sha512
	check "the log writer: three digests, 624 bytes" 0
	broken bound "$PATCH" "+	if (len > log->size - log->used)" "+	if (len > log->size)"
	writer "$T" 256 sha256
	check "a log writer that passes the end of its memory is refused" 1 "the writer's host run exits 4"
	broken count "$PATCH" "+	p = put32(p, name_len);" "+	p = put32(p, name_len - 1);"
	writer "$T" 256 sha256
	check "a log writer with a wrong event size is refused" 1 "in parse_log" \
		"check.Failed: event 2 has 256 digests, the header lists 1 algorithms"
else
	fail "the log writer: no C compiler (cc) on PATH"
fi

RELAY_PATCH="$U/files/$COMMIT/0003-tee-optee-pass-on-only-RPMB-reads-and-writes.patch"
# relay <tree>: the relay's check of a tree, in a new directory.
relay() { on "$1" relay "$(mktemp -d "$TMP_ROOT/relay.XXXXXX")"; }
relay "$ROOT"
check "the RPMB relay passes on counter reads, authenticated writes and reads only" 0
broken relay-source "$APPEND" "SRC_URI += \"file://$COMMIT/${RELAY_PATCH##*/}\"" "#"
on "$T" sources
check "an append without the relay's patch is refused" 1 "SRC_URI += has"
tree relay-none
rm -f "${T:?}/${RELAY_PATCH:?}"
relay "$T"
check "a tree without the relay's patch is refused" 1 "0 patches change the RPMB relay"
broken relay-key "$RELAY_PATCH" "+		case RPMB_FRAME_READ_COUNTER:" "+		case 1:
+		case RPMB_FRAME_READ_COUNTER:"
relay "$T"
check "a relay that passes on a key programming request is refused" 1 "the relay passes on 1 2 3 4 alone"
broken relay-unknown "$RELAY_PATCH" "+			return TEE_ERROR_NOT_SUPPORTED;" "+			if (get_unaligned_be16(type + pos) == 1)
+				return TEE_ERROR_NOT_SUPPORTED;"
relay "$T"
check "a relay that passes on an unknown type is refused" 1 "the relay passes on 0 2 3 4 5 6"
broken relay-first "$RELAY_PATCH" "pos < size; pos" "pos < 1; pos"
relay "$T"
check "a relay that looks at the first frame only is refused" 1 "the relay passes on 2 3 4 alone, 0 1 2 3"
broken relay-order "$RELAY_PATCH" "get_unaligned_be16(type + pos)" "*(const u8 *)(type + pos)"
relay "$T"
check "a relay that reads another byte of the type is refused" 1 "the relay passes on 512 513"
broken relay-short "$RELAY_PATCH" "if (!size || size % sizeof(struct s_rpmb))" "if (!size)"
relay "$T"
check "a relay that takes a part of a frame is refused" 1 "the relay passes on 2 3 4 alone"
broken relay-call "$RELAY_PATCH" "+		if (res != TEE_SUCCESS)" "+		if (0)"
relay "$T"
check "a relay that does not act on the check is refused" 1 "does not check the frames before"

finish
