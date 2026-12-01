# Kernel fragment resolution against the real Kconfig tree

The three kernel fragments in `platform-image/recipes-kernel/linux/files/`
(`hardening.cfg`, `ftpm.cfg`, `ima.cfg`) resolved against the kernel the lock
builds, outside BitBake, with `scripts/platform-image-kernel-resolve.sh` (#314).
The run answers one question: does Kconfig keep every value
`platform-image/kernel-required.txt` asks for, or does a dependency drop or
change one? Provisional, pending the owner's answer on #14.

- Date: 2026-12-01.
- Result: 45 kept, 0 dropped, 0 changed, 0 unknown; one DRIFT between the
  fragments and the table (`IMA_KEXEC`, below).

## What was read

| Item | Value | Where it comes from |
|---|---|---|
| Kernel | `nxp-imx/linux-imx` at `6e694eda40aabd6671fca82b5416dbd76beeebb9` (6.18.37) | `SRCREV`, `recipes-kernel/linux/linux-imx_6.18.bb` line 24 (`LINUX_VERSION` line 32) at meta-imx `2eb758f42cfb96042344815b7dd7755b06ba1e3b`, the lock's |
| Kernel source | GitHub archive tarball of that commit, SHA-256 `b4f4fefd28583bdec20f4b8b8c798bcfbdb980fc41865f7c03ad9b6eb4c065ab` | Fetched into a temporary directory, not into the repository |
| Defconfig | `arch/arm64/configs/imx_v8_defconfig`, SHA-256 `4dff454018c1d9102739eb738d33587c9feb27b118dccdcfac89e8c75d5982bd` | `KBUILD_DEFCONFIG:mx9-generic-bsp`, `linux-imx_6.18.bb` line 40 |
| Fragments | `hardening.cfg`, `ftpm.cfg`, `ima.cfg`, in that order | `SRC_URI`, `platform-image/recipes-kernel/linux/linux-imx_%.bbappend` line 9 |
| Cross toolchain | Arm GNU Toolchain 15.2.Rel1 (Build arm-15.86), `aarch64-none-linux-gnu-gcc` 15.2.1 20251203; tarball SHA-256 `9a685b335bd709d683a8c782253c37e8c36c10e6924e59e39d4769b02132eb43` | The pin in `secure-world/bsp.lock` (`TOOLCHAIN_SHA256`), checked before extraction |
| Host tools | GNU Make 4.4.1, host gcc 14.2.0 (Debian 14.2.0-19), flex 2.6.4, bison 3.8.2, m4 1.4.19 (Debian 13 packages) | The build worker |
| Resolved `.config` | SHA-256 `681d911eb66a53bf58e00971d2cab1a17233e5d6a924fb5fb1018674211da4fa` | This run, with `--cross` |
| `imx_v8_defconfig` alone | `.config` SHA-256 `cf44d75e0fada33eb22f152429645268e36267b997299fe3610148d1a7e836c8` | `make imx_v8_defconfig`, same tree and toolchain, no fragment |

The command, with the kernel tree and output directory in temporary
directories:

```sh
scripts/platform-image-kernel-resolve.sh --resolve --src <kernel tree> \
    --defconfig imx_v8_defconfig --out <output dir> \
    --cross <toolchain>/bin/aarch64-none-linux-gnu-
```

It runs `make ARCH=arm64 O=<out> CROSS_COMPILE=<prefix> imx_v8_defconfig`, then
the kernel's `scripts/kconfig/merge_config.sh -m -O <out> <out>/.config` with the
three fragments in bbappend order, then `make ... olddefconfig`, and checks the
result with `--check <out>/.config --src <kernel tree>`. It took 36 seconds.

The same run without `--cross` (the host gcc) printed the
`WARN host compiler` line and gave the same 45 kept, 0 dropped, 0 changed,
0 unknown and the same DRIFT; its `.config` differs (SHA-256
`df00ddffe78dc770fcf5922d0e8a5b215905a0004c9fffb1e5fd31a76de80d64`) in the
compiler-derived symbols.

## Per-symbol result

"Defconfig alone" is the value `imx_v8_defconfig` gives before any fragment;
"absent" means the symbol is not in that `.config` at all (its dependencies are
off, so Kconfig does not write it, which reads as `n`).

| Symbol | Wanted | Defconfig alone | Resolved | Status |
|---|---|---|---|---|
| `HARDENED_USERCOPY` | `y` | `n` | `y` | KEPT |
| `SLAB_FREELIST_RANDOM` | `y` | `n` | `y` | KEPT |
| `SLAB_FREELIST_HARDENED` | `y` | `n` | `y` | KEPT |
| `SLAB_BUCKETS` | `y` | `n` | `y` | KEPT |
| `RANDOM_KMALLOC_CACHES` | `y` | `n` | `y` | KEPT |
| `SLAB_MERGE_DEFAULT` | `n` | `y` | `n` | KEPT |
| `SHUFFLE_PAGE_ALLOCATOR` | `y` | `n` | `y` | KEPT |
| `LIST_HARDENED` | `y` | `n` | `y` | KEPT |
| `BUG_ON_DATA_CORRUPTION` | `y` | `n` | `y` | KEPT |
| `SCHED_STACK_END_CHECK` | `y` | `n` | `y` | KEPT |
| `FORTIFY_SOURCE` | `y` | `n` | `y` | KEPT |
| `SECURITY_DMESG_RESTRICT` | `y` | `n` | `y` | KEPT |
| `RANDOMIZE_KSTACK_OFFSET_DEFAULT` | `y` | `n` | `y` | KEPT |
| `INIT_ON_ALLOC_DEFAULT_ON` | `y` | `n` | `y` | KEPT |
| `SYN_COOKIES` | `y` | `n` | `y` | KEPT |
| `LDISC_AUTOLOAD` | `n` | `y` | `n` | KEPT |
| `LEGACY_PTYS` | `n` | `y` | `n` | KEPT |
| `LEGACY_TIOCSTI` | `n` | `y` | `n` | KEPT |
| `PROC_MEM_NO_FORCE` | `y` | `n` | `y` | KEPT |
| `DEBUG_WX` | `y` | `n` | `y` | KEPT |
| `DEFAULT_MMAP_MIN_ADDR` | `65536` | `4096` | `65536` | KEPT |
| `ARM64_SW_TTBR0_PAN` | `y` | `n` | `y` | KEPT |
| `ZERO_CALL_USED_REGS` | `y` | `n` | `y` | KEPT |
| `DEVMEM` | `n` | `y` | `n` | KEPT |
| `DEVPORT` | `n` | `y` | `n` | KEPT |
| `KEXEC` | `n` | `y` | `n` | KEPT |
| `KEXEC_FILE` | `n` | `y` | `n` | KEPT |
| `CRASH_DUMP` | `n` | `y` | absent | KEPT |
| `PANIC_ON_OOPS` | `y` | `n` | `y` | KEPT |
| `PANIC_TIMEOUT` | `-1` | `0` | `-1` | KEPT |
| `MAGIC_SYSRQ_DEFAULT_ENABLE` | `0xb0` | `0x1` | `0xb0` | KEPT |
| `TCG_TPM` | `y` | `y` | `y` | KEPT |
| `TCG_FTPM_TEE` | `y` | `n` | `y` | KEPT |
| `INTEGRITY` | `y` | `y` | `y` | KEPT |
| `IMA` | `y` | `n` | `y` | KEPT |
| `IMA_MEASURE_PCR_IDX` | `10` | absent | `10` | KEPT |
| `IMA_NG_TEMPLATE` | `y` | absent | `y` | KEPT |
| `CRYPTO_SHA256` | `y` | `y` | `y` | KEPT |
| `IMA_DEFAULT_HASH_SHA256` | `y` | absent | `y` | KEPT |
| `IMA_READ_POLICY` | `y` | absent | `y` | KEPT |
| `IMA_WRITE_POLICY` | `n` | absent | `n` | KEPT |
| `IMA_APPRAISE` | `n` | absent | `n` | KEPT |
| `IMA_ARCH_POLICY` | `n` | absent | absent | KEPT |
| `EVM` | `n` | `n` | `n` | KEPT |
| `IMA_KEXEC` (fragment only, see DRIFT) | `n` | absent | absent | KEPT |

No symbol was DROPPED, CHANGED or UNKNOWN: every symbol in the table has a
Kconfig entry in this tree, and every wanted value is in the resolved `.config`.

## Symbols that are off through a dependency

Three wanted-`n` symbols are absent from the resolved `.config` rather than
written as `n`. Kconfig never offers them, because a dependency is off; the
checker counts that as KEPT. The dependency, cited at the kernel commit above:

- `CRASH_DUMP`: defined at `kernel/Kconfig.kexec` line 131; depends on
  `KEXEC_CORE` (line 135). `KEXEC_CORE` (line 11) is only selected by `KEXEC`
  (line 23) and `KEXEC_FILE` (line 42), both `n` here.
- `IMA_KEXEC`: defined at `security/integrity/ima/Kconfig` line 35, inside the
  `if IMA` block at line 33; depends on `TCG_TPM && HAVE_IMA_KEXEC` (line 37).
  `HAVE_IMA_KEXEC` (`kernel/Kconfig.kexec` line 17) is selected on arm64 by
  `ARCH_SELECTS_KEXEC_FILE` (`arch/arm64/Kconfig` line 1638), which depends on
  `KEXEC_FILE` (line 1637), `n` here.
- `IMA_ARCH_POLICY`: defined at `security/integrity/ima/Kconfig` line 158,
  inside the same `if IMA` block; depends on the expression at line 160, whose
  terms `KEXEC_SIG`, `IMA_APPRAISE` and `INTEGRITY_ASYMMETRIC_KEYS` are all off
  here.

If a later fragment turns `KEXEC_FILE` back on, these three become reachable
again, and the checker's per-symbol lines show whether they still resolve off.

## DRIFT: `IMA_KEXEC`

`ima.cfg` line 18 sets `IMA_KEXEC` to `n`; `kernel-required.txt` has no line
for it. The checker reports that as DRIFT, and `--check` without
`--required-only` exits 1 on the repository's own fragments for that reason
alone. The resolved value agrees with the fragment (absent, so off). This lane
leaves both files as they are: whether the table gains the line or the fragment
loses it goes with the owner's answer on #14.
`scripts/platform-image-kernel-config.sh` calls the checker with
`--required-only`, so its result is the same as before.

## How this differs from kernel-yocto's configure step

The run reproduces the inputs (tree, defconfig, fragments, their order) and
Kconfig itself, not the BitBake task. What is not reproduced:

- The merge. `do_kernel_configme` (`meta/classes-recipe/kernel-yocto.bbclass`
  lines 472-514 at openembedded-core
  `5d1aa5c806c061a2994f4decb59016610f093213`) runs `merge_config.sh` once over
  the configuration queue that `scc` builds (line 500), with no `-m`, so the
  kernel's own `alldefconfig` pass resolves the merged input; the recipe picks
  that mode with `KCONFIG_MODE = "--alldefconfig"` (meta-freescale
  `recipes-kernel/linux/linux-imx.inc` line 34, at
  `ca31f33c5b5e433939c5f8442d2de56925d638bd`). This run instead expands the
  defconfig first, merges the fragments with `-m` and resolves with
  `olddefconfig`. For a value a fragment sets explicitly, with its dependencies
  met, both orders are expected to give the same answer; a symbol no input names can
  take its default in one order and a defconfig value in the other.
- The configuration queue. kernel-yocto's queue comes from the kernel metadata
  (`KERNEL_FEATURES`, any `.scc` file); the bbappend adds only the three `.cfg`
  files, and no `.scc` file or kernel-cache feature was read here.
- The local version. `do_kernel_configme` appends `CONFIG_LOCALVERSION` from
  `LINUX_VERSION_EXTENSION` (lines 510-513), and meta-freescale's
  `fsl-kernel-localversion.bbclass` replaces `CONFIG_LOCALVERSION_AUTO` with `y`
  (lines 43-44). This run keeps the defconfig's values for both.
- The audit. `do_kernel_configcheck` (line 581 onward) compares the requested
  and resolved values when `KMETA_AUDIT` is set; this checker does its own
  comparison against `kernel-required.txt` instead.
- The compiler. BitBake configures with the cross gcc it builds itself
  (`virtual/cross-cc`, line 468); this run used Arm's 15.2.Rel1 build. Kconfig
  reads the compiler's version and capabilities, so symbols that test the
  compiler (stack protector, `ZERO_CALL_USED_REGS`, `CC_VERSION_TEXT`) can
  differ. All the table's symbols came out the same with the host gcc as with
  the cross gcc.

The resolved `.config` hash here differs from the one in [build.md](build.md)
for these reasons; the two are not expected to match.

## Not confirmed

- That a BitBake build of the lock resolves the same 45 values: the
  `--repro` build's `.config` was not compared symbol by symbol with this one.
- That `alldefconfig` over the merged queue and `olddefconfig` after the
  defconfig agree on symbols outside the table.
- That the Yocto-built cross gcc gives the same compiler-dependent symbols as
  Arm's 15.2.Rel1.
- The running kernel's configuration on the board: no board was used.
- What the owner's answer on #14 does to the `IMA_KEXEC` line.
