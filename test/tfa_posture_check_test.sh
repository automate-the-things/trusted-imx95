#!/usr/bin/env bash
# Tests for scripts/tfa-posture-check.py (#352): a synthetic TF-A tree in the
# shape of imx-atf's makefiles (top-level Makefile, make_helpers/defaults.mk,
# the platform makefile found through plat_helpers.mk, the SPD makefile,
# stack_protector.mk and bl31.mk), built at run time. No TF-A source is
# committed; no network.
# The makefile and script text below is literal: ${...} in single quotes is meant.
# shellcheck disable=SC2016
set -euo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/scripts/tfa-posture-check.py"
PLATMK=plat/imx/imx9/imx95/platform.mk

# mk_tree <dir>: the synthetic tree; every item closed or at its release value.
mk_tree() {
	local t=$1
	mkdir -p "$t/make_helpers" "$t/plat/imx/imx9/imx95" "$t/services/spd/opteed" \
		"$t/lib/stack_protector" "$t/bl31"
	cat >"$t/Makefile" <<'EOF'
# synthetic top-level Makefile
include make_helpers/build_macros.mk
include make_helpers/defaults.mk
PLAT := ${DEFAULT_PLAT}
include make_helpers/plat_helpers.mk
ENABLE_ASSERTIONS := ${DEBUG}
ENABLE_PMF := ${ENABLE_RUNTIME_INSTRUMENTATION}
ifeq (${DEBUG},0)
	LOG_LEVEL := 20
else
	LOG_LEVEL := 40
endif
ifneq (${SPD},none)
	SPD_MAKE := $(wildcard services/spd/${SPD}/${SPD}.mk)
	include ${SPD_MAKE}
endif
include ${PLAT_MAKEFILE_FULL}
include lib/stack_protector/stack_protector.mk
include bl31/bl31.mk

all: bl31
tool: FORCE
	$(q)${MAKE} DEBUG=${DEBUG} SDEI_SUPPORT=1 -C tools all
EOF
	cat >"$t/make_helpers/build_macros.mk" <<'EOF'
define add_define
    DEFINES += -D$(1)$(if $(value $(1)),=$(value $(1)),)
endef
define assert_booleans
    $(foreach bool,$(1),$(if $(filter-out 0 1,$($(bool))),$(error $(bool) not boolean)))
endef
define set_one
    $(1) := 1
endef
EOF
	cat >"$t/make_helpers/defaults.mk" <<'EOF'
BRANCH_PROTECTION := 0
DEBUG := 0
DEFAULT_PLAT := fvp
ENABLE_RUNTIME_INSTRUMENTATION := 0
ENABLE_STACK_PROTECTOR := 0
SDEI_SUPPORT := 0
EOF
	printf '# mirrored by the checker\n' >"$t/make_helpers/plat_helpers.mk"
	printf 'NEED_BL32 := yes\n' >"$t/services/spd/opteed/opteed.mk"
	cat >"$t/$PLATMK" <<'EOF'
RESET_TO_BL31 := 1
BL32_BASE ?= 0x8C000000
BL32_SIZE ?= 0x02000000
$(eval $(call add_define,BL32_BASE))
EOF
	cat >"$t/lib/stack_protector/stack_protector.mk" <<'EOF'
ifeq (${ENABLE_STACK_PROTECTOR},0)
  ENABLE_STACK_PROTECTOR := none
endif
EOF
	cat >"$t/bl31/bl31.mk" <<'EOF'
ifndef CRASH_REPORTING
CRASH_REPORTING := $(DEBUG)
endif
$(eval $(call assert_booleans, CRASH_REPORTING SDEI_SUPPORT))
EOF
}

# mk_lock <file> <base>: a lock with the three keys the checker reads.
mk_lock() {
	printf 'TFA_PLAT=imx95\nBL32_BASE=%s\nBL32_SIZE=0x02000000\n' "$2" >"$1"
}

LOCK="$TMP_ROOT/bsp.lock"
mk_lock "$LOCK" 0x8C000000
n=0
# fresh: a new tree; its path in T.
fresh() {
	n=$((n + 1))
	T="$TMP_ROOT/t$n"
	mk_tree "$T"
}
# The release settings architecture.md asks for that the synthetic tree, like
# the pinned one, does not set: chk passes them on the command line, so a
# case's own change is what moves a verdict; chk_pinned runs the pinned
# command line alone.
REL=(--set ENABLE_ASSERTIONS=1 --set HARDEN_SLS=1 --set SEPARATE_CODE_AND_RODATA=1
	--set ENABLE_STACK_PROTECTOR=strong)
chk() { run python3 "$CHECK" --tree "$T" --lock "$LOCK" "${REL[@]}" "$@"; }
chk_pinned() { run python3 "$CHECK" --tree "$T" --lock "$LOCK" "$@"; }
RELDOC="architecture.md TF-A release settings"

# 1. The pinned command line: what the tree defaults to. DEBUG, LOG_LEVEL and
# SDEI meet their closing values; ENABLE_ASSERTIONS (:= ${DEBUG}, so 0),
# HARDEN_SLS and SEPARATE_CODE_AND_RODATA (unset) and the stack protector
# (none) do not, so --strict fails.
fresh
chk_pinned
check "pinned command line: report" 0 \
	"CLOSED DEBUG got=0 want=0 (make_helpers/defaults.mk:2; build.md bl31.bin row)" \
	"CLOSED LOG_LEVEL got=20 want=<=20 (Makefile:9; $RELDOC)" \
	"OPEN ENABLE_ASSERTIONS got=0 want=1 (Makefile:6; $RELDOC)" \
	"OPEN HARDEN_SLS got= want=1 (undefined; $RELDOC)" \
	"OPEN SEPARATE_CODE_AND_RODATA got= want=1 (undefined; $RELDOC)" \
	"INFO CRASH_REPORTING got=0 want=- (bl31/bl31.mk:2)" \
	"CLOSED SDEI_SUPPORT got=0 want=0 (make_helpers/defaults.mk:6; tfa-posture.md §4)" \
	"INFO ENABLE_RUNTIME_INSTRUMENTATION got=0 want=- (make_helpers/defaults.mk:4)" \
	"INFO ENABLE_PMF got=0 want=- (Makefile:7)" \
	"OPEN ENABLE_STACK_PROTECTOR got=none want=strong (lib/stack_protector/stack_protector.mk:2; $RELDOC)" \
	"INFO BRANCH_PROTECTION got=0 want=- (make_helpers/defaults.mk:1)" \
	"INFO SPD got=opteed want=- (command line)" \
	"SUMMARY tfa-posture: 3 closed, 4 open, 0 unknown, 5 info"
chk_pinned --strict
check "pinned command line: ENABLE_ASSERTIONS=0 fails --strict" 1 "OPEN ENABLE_ASSERTIONS got=0 want=1"
# Each release setting on its own: the other three met, this one not.
rel_case() {
	local item=$1 got=$2
	shift 2
	chk_pinned "$@" --strict
	check "release setting $item=$got: OPEN, --strict exits 1" 1 "OPEN $item got=$got want=" \
		"SUMMARY tfa-posture: 6 closed, 1 open, 0 unknown, 5 info"
}
rel_case ENABLE_ASSERTIONS 0 --set HARDEN_SLS=1 --set SEPARATE_CODE_AND_RODATA=1 --set ENABLE_STACK_PROTECTOR=strong
rel_case HARDEN_SLS 0 --set HARDEN_SLS=0 --set ENABLE_ASSERTIONS=1 --set SEPARATE_CODE_AND_RODATA=1 --set ENABLE_STACK_PROTECTOR=strong
rel_case SEPARATE_CODE_AND_RODATA 0 --set SEPARATE_CODE_AND_RODATA=0 --set ENABLE_ASSERTIONS=1 --set HARDEN_SLS=1 --set ENABLE_STACK_PROTECTOR=strong
rel_case ENABLE_STACK_PROTECTOR none --set ENABLE_ASSERTIONS=1 --set HARDEN_SLS=1 --set SEPARATE_CODE_AND_RODATA=1
rel_case LOG_LEVEL 30 --set LOG_LEVEL=30 "${REL[@]}"
rel_case LOG_LEVEL 020x --set LOG_LEVEL=020x "${REL[@]}"
chk_pinned --set LOG_LEVEL=10 "${REL[@]}" --strict
check "release setting LOG_LEVEL=10: CLOSED" 0 "CLOSED LOG_LEVEL got=10 want=<=20 (command line; $RELDOC)"

# 1b. With the release settings on the command line: every item with a
# closing value CLOSED, the rest INFO.
fresh
chk
check "release defaults: report" 0 \
	"CLOSED DEBUG got=0 want=0 (make_helpers/defaults.mk:2; build.md bl31.bin row)" \
	"CLOSED LOG_LEVEL got=20 want=<=20 (Makefile:9; $RELDOC)" \
	"CLOSED ENABLE_ASSERTIONS got=1 want=1 (command line; $RELDOC)" \
	"CLOSED HARDEN_SLS got=1 want=1 (command line; $RELDOC)" \
	"CLOSED SEPARATE_CODE_AND_RODATA got=1 want=1 (command line; $RELDOC)" \
	"CLOSED ENABLE_STACK_PROTECTOR got=strong want=strong (command line; $RELDOC)" \
	"SUMMARY tfa-posture: 7 closed, 0 open, 0 unknown, 5 info"
chk --strict
check "release defaults: --strict exits 0" 0 "SUMMARY tfa-posture: 7 closed, 0 open, 0 unknown, 5 info"
# The recipe line passes SDEI_SUPPORT=1 to a sub-make; it is not an assignment.
chk
check "recipe lines are not read as assignments" 0 "CLOSED SDEI_SUPPORT got=0"

# 2. DEBUG := 1 by default: OPEN; ifeq (${DEBUG},0) picks LOG_LEVEL 40.
fresh
printf 'DEBUG := 1\n' >>"$T/make_helpers/defaults.mk"
chk
check "DEBUG := 1: OPEN" 0 "OPEN DEBUG got=1 want=0 (make_helpers/defaults.mk:7; build.md bl31.bin row)" \
	"OPEN LOG_LEVEL got=40 want=<=20 (Makefile:11; $RELDOC)" "CLOSED ENABLE_ASSERTIONS got=1" \
	"INFO CRASH_REPORTING got=1" "SUMMARY tfa-posture: 5 closed, 2 open, 0 unknown, 5 info"
chk --strict
check "DEBUG := 1: --strict exits 1" 1 "OPEN DEBUG got=1"

# 3. A ?= default, then the command line (--set) wins over it.
fresh
printf 'CRASH_REPORTING ?= 1\n' >>"$T/make_helpers/defaults.mk"
chk
check "?= default applies" 0 "INFO CRASH_REPORTING got=1 want=- (make_helpers/defaults.mk:7)"
chk --set CRASH_REPORTING=0
check "--set beats ?=" 0 "INFO CRASH_REPORTING got=0 want=- (command line)"
chk_pinned --set ENABLE_STACK_PROTECTOR=strong
check "--set beats := and the later :=" 0 "CLOSED ENABLE_STACK_PROTECTOR got=strong want=strong (command line; $RELDOC)"

# 4. override beats the command line.
fresh
printf 'override SDEI_SUPPORT := 1\n' >>"$T/$PLATMK"
chk --set SDEI_SUPPORT=0
check "override beats --set" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:5; tfa-posture.md §4)"

# 5. += appends.
fresh
printf 'LOG_LEVEL += 50\n' >>"$T/$PLATMK"
chk
check "+= appends" 0 "OPEN LOG_LEVEL got=20 50 want=<=20 ($PLATMK:5; $RELDOC)"
chk --strict
check "+= appends: a list is not a log level, --strict exits 1" 1 "OPEN LOG_LEVEL got=20 50"

# 6. ifeq (${PLAT},imx95) taken and not taken.
fresh
printf 'ifeq (${PLAT},imx95)\nBRANCH_PROTECTION := 1\nendif\nifeq (${PLAT},imx93)\nENABLE_RUNTIME_INSTRUMENTATION := 1\nendif\n' >>"$T/$PLATMK"
chk
check "ifeq PLAT taken" 0 "INFO BRANCH_PROTECTION got=1 want=- ($PLATMK:6)"
check "ifeq PLAT not taken" 0 "INFO ENABLE_RUNTIME_INSTRUMENTATION got=0 want=- (make_helpers/defaults.mk:4)"

# 7. Nested conditionals, with else ifeq.
fresh
printf 'ifneq (${SPD},none)\n  ifeq (${DEBUG},0)\n    BRANCH_PROTECTION := 4\n  else ifeq (${DEBUG},1)\n    BRANCH_PROTECTION := 5\n  else\n    BRANCH_PROTECTION := 3\n  endif\nendif\n' >>"$T/$PLATMK"
chk
check "nested: inner ifeq taken" 0 "INFO BRANCH_PROTECTION got=4 want=- ($PLATMK:7)"
chk --set DEBUG=1
check "nested: else ifeq taken" 0 "INFO BRANCH_PROTECTION got=5 want=- ($PLATMK:9)" \
	"OPEN DEBUG got=1 want=0 (command line; build.md bl31.bin row)" "OPEN LOG_LEVEL got=40"
chk --set DEBUG=2
check "nested: else taken" 0 "INFO BRANCH_PROTECTION got=3 want=- ($PLATMK:11)"
chk --set SPD=none
check "nested: outer not taken" 0 "INFO BRANCH_PROTECTION got=0 want=- (make_helpers/defaults.mk:1)" \
	"INFO SPD got=none"

# 8. An item behind $(shell ...): UNKNOWN, naming file:line.
fresh
printf 'DEBUG := $(shell echo 0)\n' >>"$T/$PLATMK"
chk
check "\$(shell) item: UNKNOWN" 0 "UNKNOWN DEBUG got=? want=0 ($PLATMK:5: \$(shell ...); build.md bl31.bin row)" \
	"UNKNOWN CRASH_REPORTING got=? want=- (bl31/bl31.mk:2: $PLATMK:5: \$(shell ...))" \
	"SUMMARY tfa-posture: 6 closed, 0 open, 2 unknown, 4 info"
chk --strict
check "\$(shell) item: --strict exits 1" 1 "UNKNOWN DEBUG"

# 9. An item behind a condition on an unknown variable: UNKNOWN.
fresh
printf 'SOC_REV := $(shell cat rev)\nifeq (${SOC_REV},b0)\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "unknown condition: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:7: assigned under a condition not evaluated; tfa-posture.md §4)"

# 9b. An include behind a condition on an unknown variable: what the included
# file assigns is UNKNOWN, not the earlier default; --strict exits 1.
fresh
printf 'SDEI_SUPPORT := 1\n' >"$T/$(dirname "$PLATMK")/platform_defaults.mk"
printf 'SOC_REV := $(shell cat rev)\nifeq (${SOC_REV},b0)\ninclude %s/platform_defaults.mk\nendif\n' \
	"$(dirname "$PLATMK")" >>"$T/$PLATMK"
chk
check "include under an unknown condition: what it assigns is UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($(dirname "$PLATMK")/platform_defaults.mk:1: assigned under a condition not evaluated; tfa-posture.md §4)"
chk --strict
check "include under an unknown condition: --strict exits 1" 1 "UNKNOWN SDEI_SUPPORT"

# 9c. An include whose name does not expand, behind an unknown condition: every
# posture item is UNKNOWN.
fresh
printf 'SOC_REV := $(shell cat rev)\nifeq (${SOC_REV},b0)\ninclude ${SOC_REV}.mk\nendif\n' >>"$T/$PLATMK"
chk
check "unresolvable include under an unknown condition: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:7: include \${SOC_REV}.mk not resolvable"

# 10. An item assigned through $(eval $(call ...)): UNKNOWN.
fresh
printf '$(eval $(call set_one,ENABLE_RUNTIME_INSTRUMENTATION))\n' >>"$T/$PLATMK"
chk
check "\$(eval \$(call)) item: UNKNOWN" 0 "UNKNOWN ENABLE_RUNTIME_INSTRUMENTATION got=? want=- ($PLATMK:5: \$(eval/call ...))"

# 10c. An assignment held in a variable and run by $(eval $(VAR)) is read
# as makefile text: it opens SDEI.
fresh
printf 'POSTURE = SDEI_SUPPORT := 1\n$(eval $(POSTURE))\n' >>"$T/$PLATMK"
chk
check "\$(eval \$(VAR)) assignment: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:6; tfa-posture.md §4)"
chk --strict
check "\$(eval \$(VAR)) assignment: --strict exits 1" 1 "OPEN SDEI_SUPPORT"

# 10d. The same through a define'd body and a nested eval.
fresh
printf 'define POSTURE_BODY\nSDEI_SUPPORT := 1\nendef\nINNER = $$(eval $$(POSTURE_BODY))\n$(eval $(INNER))\n' >>"$T/$PLATMK"
chk
check "define'd body through a nested \$(eval): OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:9; tfa-posture.md §4)"

# 10e. An eval of a variable that cannot be resolved: UNKNOWN, not CLOSED.
fresh
printf 'POSTURE := $(shell cat posture.mk)\n$(eval $(POSTURE))\n' >>"$T/$PLATMK"
chk
check "\$(eval) of an unresolvable variable: UNKNOWN" 0 "UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:6: \$(eval \$(POSTURE)) not resolvable"
chk --strict
check "\$(eval) of an unresolvable variable: --strict exits 1" 1 "UNKNOWN SDEI_SUPPORT"

# 10f. An eval inside another function with a computed name: UNKNOWN.
fresh
printf '$(foreach v,SDEI_SUPPORT,$(eval $(v) := 1))\n' >>"$T/$PLATMK"
chk
check "\$(eval) with a computed name inside \$(foreach): UNKNOWN" 0 "UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:5: \$(eval \$(v) := 1) sets a name not knowable"

# 10g. A macro whose body is one variable reference sets what it expands to.
fresh
printf 'define run_posture\n$(POSTURE)\nendef\nPOSTURE = SDEI_SUPPORT := 1\n$(eval $(call run_posture))\n' >>"$T/$PLATMK"
chk
check "macro body \$(VAR) under \$(eval \$(call)): UNKNOWN" 0 "UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:9: \$(eval/call ...)"

# 10h. Text make expands as it reads a line runs the $(eval ...) it reaches:
# an eval inside an immediate value, a condition, an include, a rule, a
# recipe, an export or $(info ...) line, or the value of a recursive
# variable any of them references, sets what it sets. Never CLOSED.
side_case() {
	fresh
	printf '%b' "$2" >>"$T/$PLATMK"
	chk
	check "$1" 0 "$3"
	chk --strict
	check "$1: --strict exits 1" 1 "$3"
}
side_case 'eval inside a := value' 'IGNORED := $(eval SDEI_SUPPORT := 1)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in a recursive variable a := value expands' 'SET_SDEI = $(eval SDEI_SUPPORT := 1)\nIGNORED := $(SET_SDEI)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in a += onto a simple variable' 'FLAGS := x\nFLAGS += $(eval SDEI_SUPPORT := 1)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in the command of !=' 'OUT != echo $(eval SDEI_SUPPORT := 1)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in a define := body' 'define IGNORED :=\n$(eval SDEI_SUPPORT := 1)\nendef\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in a := the command line overrides' 'PLAT := $(eval SDEI_SUPPORT := 1)\n' "UNKNOWN SDEI_SUPPORT"
side_case 'eval in a := under a condition not evaluated' 'ifeq ($(shell echo x),x)\nIGNORED := $(eval SDEI_SUPPORT := 1)\nendif\n' "UNKNOWN SDEI_SUPPORT"
side_case 'eval in an ifeq condition' 'ifeq ($(eval SDEI_SUPPORT := 1),)\nendif\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in an else ifeq condition' 'ifeq (a,b)\nelse ifeq ($(eval SDEI_SUPPORT := 1),)\nendif\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in an include line' '-include $(eval SDEI_SUPPORT := 1)none.mk\n' "UNKNOWN SDEI_SUPPORT"
side_case 'eval in a rule prerequisite' 'all: $(eval SDEI_SUPPORT := 1)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval in a recipe' 'all:\n\t$(eval SDEI_SUPPORT := 1)\n' "UNKNOWN SDEI_SUPPORT"
side_case 'eval in an export line' 'export $(eval SDEI_SUPPORT := 1)FOO\n' "OPEN SDEI_SUPPORT got=1"
side_case 'eval inside $(info)' '$(info $(eval SDEI_SUPPORT := 1))\n' "UNKNOWN SDEI_SUPPORT"
side_case 'a line that is one recursive variable holding an eval' 'SET_SDEI = $(eval SDEI_SUPPORT := 1)\n$(SET_SDEI)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'a line of two evals' '$(eval A := 1) $(eval SDEI_SUPPORT := 1)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'an escaped eval in an eval'\''d := value' '$(eval IGNORED := $$(eval SDEI_SUPPORT := 1))\n' "OPEN SDEI_SUPPORT got=1"
side_case 'a macro holding an eval called in a := value' 'define set_sdei\n$(eval SDEI_SUPPORT := 1)\nendef\nIGNORED := $(call set_sdei)\n' "UNKNOWN SDEI_SUPPORT"
side_case 'an eval held by a variable set under a condition not evaluated' 'ifeq ($(shell echo x),x)\nHOOK = $(eval SDEI_SUPPORT := 1)\nendif\nIGNORED := $(HOOK)\n' "UNKNOWN SDEI_SUPPORT"
side_case 'a variable a macro not read sets, expanded in a := value' '$(eval $(call not_read_macro,HOOK))\nIGNORED := $(HOOK)\n' "UNKNOWN SDEI_SUPPORT"
# Side effects run in make's expansion order: left to right, a variable's
# references again on every reference, and what an earlier eval defines is
# what a later reference expands.
HOOKS='RESET_HOOK = $(eval SDEI_SUPPORT := 0)\nENABLE_HOOK = $(eval SDEI_SUPPORT := 1)\n'
side_case 'sibling hooks run left to right' "${HOOKS}"'IGNORED := $(RESET_HOOK)$(ENABLE_HOOK)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'sibling hooks inside a recursive variable run left to right' "${HOOKS}"'BOTH = $(RESET_HOOK)$(ENABLE_HOOK)\nIGNORED := $(BOTH)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'a repeated hook runs again' 'NEXT := 0\nSTEP = $(eval SDEI_SUPPORT := $(NEXT))$(eval NEXT := 1)\nIGNORED := $(STEP)$(STEP)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'an eval after a hook runs after it' "${HOOKS}"'IGNORED := $(RESET_HOOK)$(eval SDEI_SUPPORT := 1)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'a one-letter hook after a hook runs after it' "${HOOKS}"'E = $(eval SDEI_SUPPORT := 1)\nIGNORED := $(RESET_HOOK)$E\n' "OPEN SDEI_SUPPORT got=1"
side_case 'a hook an earlier eval defines' 'IGNORED := $(eval LATE = $$(eval SDEI_SUPPORT := 1))$(LATE)\n' "OPEN SDEI_SUPPORT got=1"
side_case 'a one-letter hook inside a function argument' 'SDEI_SUPPORT := 1\nR = $(eval SDEI_SUPPORT := 0)\nIGNORED := $(if $(shell true),$R)\n' "UNKNOWN SDEI_SUPPORT"
side_case 'a computed function name in a := value' 'F := $(shell echo eval)\nIGNORED := $($(F) SDEI_SUPPORT := 1)\n' "UNKNOWN SDEI_SUPPORT"

# 10a. An include under a condition not evaluated is read with every
# assignment in it UNKNOWN: it may set SDEI_SUPPORT := 1 (#363 finding 1).
fresh
mkdir -p "$T/lib/xlat_tables_v2"
printf 'SDEI_SUPPORT := 1\n' >"$T/lib/xlat_tables_v2/xlat_tables.mk"
printf 'SOC_REV := $(shell cat rev)\nifeq (${SOC_REV},b0)\ninclude lib/xlat_tables_v2/xlat_tables.mk\nendif\n' >>"$T/$PLATMK"
chk
check "include under an unknown condition: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 (lib/xlat_tables_v2/xlat_tables.mk:1: assigned under a condition not evaluated; tfa-posture.md §4)"
chk --strict
check "include under an unknown condition: --strict exits 1" 1 "UNKNOWN SDEI_SUPPORT"

# 10b. A helper variable set through a macro's computed target, then a
# condition on it: the helper is UNKNOWN, so is what it guards (#363 finding 2).
fresh
printf '$(eval $(call set_one,FEATURE))\nifeq (${FEATURE},1)\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "macro-set helper guards SDEI: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:7: assigned under a condition not evaluated; tfa-posture.md §4)"
chk --strict
check "macro-set helper guards SDEI: --strict exits 1" 1 "UNKNOWN SDEI_SUPPORT"

# 10c. A computed macro target that cannot be known: every item is UNKNOWN
# and from then on an unset variable is too (ifndef is not taken as true).
fresh
printf '$(eval $(call set_one,$(shell echo FEATURE)))\nifndef NEVER_SET\nBRANCH_PROTECTION := 9\nendif\n' >>"$T/$PLATMK"
chk
check "macro target not knowable: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:5: \$(eval/call ...) sets a name not knowable (set_one: \$(1)); tfa-posture.md §4)" \
	"UNKNOWN BRANCH_PROTECTION got=? want=- ($PLATMK:7: assigned under a condition not evaluated)"

# 10d. A computed function name is bound to every define it can name: here
# pick_RULE, which sets FEATURE, which guards SDEI.
fresh
printf 'define pick_RULE\n    $(1) := 1\nendef\n' >>"$T/make_helpers/build_macros.mk"
printf 'FILTER := $(shell echo pick)\n$(eval $(call $(FILTER)_RULE,FEATURE))\nifeq (${FEATURE},1)\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "computed function name: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:8: assigned under a condition not evaluated; tfa-posture.md §4)"

# 10h. define sets a variable as an assignment does (#377): ifdef on a
# define'd name is true, so what it guards is read (#399 finding 3).
fresh
printf 'define FEATURE\n1\nendef\nifdef FEATURE\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "ifdef on a define'd name: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:9; tfa-posture.md §4)"
chk --strict
check "ifdef on a define'd name: --strict exits 1" 1 "OPEN SDEI_SUPPORT"

# 10i. A define under a false condition sets nothing; under a condition not
# evaluated the name is UNKNOWN, and so is what it guards.
fresh
printf 'ifeq (a,b)\ndefine FEATURE\n1\nendef\nendif\nifdef FEATURE\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "define under a false condition: CLOSED" 0 "CLOSED SDEI_SUPPORT got=0"
fresh
printf 'SOC := $(shell cat rev)\nifeq (${SOC},b0)\ndefine FEATURE\n1\nendef\nendif\nifdef FEATURE\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "define under an unknown condition: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:12: assigned under a condition not evaluated; tfa-posture.md §4)"
chk --strict
check "define under an unknown condition: --strict exits 1" 1 "UNKNOWN SDEI_SUPPORT"

# 10j. Every define operator sets the name before it, as make does.
fresh
printf 'define SDEI_SUPPORT ?=\n1\nendef\n' >>"$T/$PLATMK"
chk
check "define ?= on a set name: CLOSED" 0 "CLOSED SDEI_SUPPORT got=0"
fresh
printf 'undefine SDEI_SUPPORT\ndefine SDEI_SUPPORT ?=\n1\nendef\n' >>"$T/$PLATMK"
chk
check "define ?= after undefine: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:6; tfa-posture.md §4)"
for op in = := ::= :::=; do
	fresh
	printf 'override define SDEI_SUPPORT %s\n1\nendef\n' "$op" >>"$T/$PLATMK"
	chk
	check "override define $op: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:5; tfa-posture.md §4)"
done
fresh
printf 'export define SDEI_SUPPORT+=\n1\nendef\n' >>"$T/$PLATMK"
chk
check "define += appends: not CLOSED" 0 "SDEI_SUPPORT got=0 1 want=0 ($PLATMK:5"
chk --strict
check "define += appends: --strict exits 1" 1 "SDEI_SUPPORT got=0 1"
fresh
printf 'define SDEI_SUPPORT !=\necho 1\nendef\n' >>"$T/$PLATMK"
chk
check "define != : UNKNOWN" 0 "UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:5: shell assignment"

# 10k. A later define replaces a plain assignment, and the reverse.
fresh
printf 'FEATURE :=\ndefine FEATURE\n1\nendef\nifdef FEATURE\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "define after an empty assignment: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:10; tfa-posture.md §4)"
fresh
printf 'define FEATURE\n1\nendef\nFEATURE :=\nifdef FEATURE\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "empty assignment after a define: CLOSED" 0 "CLOSED SDEI_SUPPORT got=0"

# 10l. undefine unsets a name: ifndef on it is true again.
fresh
printf 'undefine SDEI_SUPPORT\nifndef SDEI_SUPPORT\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "undefine then ifndef: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:7; tfa-posture.md §4)"
fresh
printf 'SOC := $(shell cat rev)\nifeq (${SOC},b0)\nundefine SDEI_SUPPORT\nendif\n' >>"$T/$PLATMK"
chk
check "undefine under an unknown condition: UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:7: undefined under a condition not evaluated; tfa-posture.md §4)"

# 10m. The private modifier, a define nested in a macro and a define of a
# computed name are read too.
fresh
printf 'private SDEI_SUPPORT := 1\n' >>"$T/$PLATMK"
chk
check "private assignment: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:5; tfa-posture.md §4)"
fresh
printf 'define mk_on\ndefine $(1)\n1\nendef\nendef\n$(eval $(call mk_on,SDEI_SUPPORT))\n' >>"$T/$PLATMK"
chk
check "define inside a macro: UNKNOWN" 0 "UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:10: \$(eval/call ...)"
fresh
printf 'define $(shell echo FEATURE)\n1\nendef\nifdef FEATURE\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "define of a computed name: UNKNOWN" 0 "UNKNOWN DEBUG got=? want=0 ($PLATMK:5: define of a computed name"
check "define of a computed name: what it guards UNKNOWN" 0 \
	"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:9: assigned under a condition not evaluated"
chk --strict
check "define of a computed name: --strict exits 1" 1 "UNKNOWN SDEI_SUPPORT"

# 11. SDEI enabled in the platform file: OPEN, citing the survey section.
fresh
printf 'SDEI_SUPPORT := 1\n' >>"$T/$PLATMK"
chk
check "SDEI enabled: OPEN" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:5; tfa-posture.md §4)"
chk --strict
check "SDEI enabled: --strict exits 1" 1 "OPEN SDEI_SUPPORT"

# 11a. Whitespace in a conditional operand counts, as in GNU make
# (src/read.c conditional_line): a quoted operand keeps all of it; in (A,B)
# A keeps its leading and B its trailing blanks. Each case enables SDEI over
# the defaults.mk SDEI_SUPPORT := 0 only when make sees the operands differ.
ws_case() {
	local name=$1 text=$2 verdict=$3 rc=$4
	fresh
	printf '%b' "$text" >>"$T/$PLATMK"
	chk --strict
	check "$name: $verdict" "$rc" "$verdict SDEI_SUPPORT got="
}
# shellcheck disable=SC2016 # make $(...) references, literal
{
	ws_case 'ifneq "0" "0 " then SDEI_SUPPORT := 1' 'ifneq "0" "0 "\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case "ifneq '0 ' '0'" "ifneq '0 ' '0'\nSDEI_SUPPORT := 1\nendif\n" OPEN 1
	ws_case 'ifneq (0,0 ): the second operand keeps its trailing blank' 'ifneq (0,0 )\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'ifneq ( 0,0): the first operand keeps its leading blank' 'ifneq ( 0,0)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'ifneq (0 , 0): blanks around the comma are dropped' 'ifneq (0 , 0)\nSDEI_SUPPORT := 1\nendif\n' CLOSED 0
	ws_case 'ifeq "0" "0 " else SDEI_SUPPORT := 1' 'ifeq "0" "0 "\nelse\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'else ifneq "0" "0 "' 'ifeq (a,b)\nelse ifneq "0" "0 "\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	# A value keeps its trailing blanks, before a comment too, and through
	# $(eval); a continuation folds to one space.
	ws_case 'a value with a trailing blank' 'FEATURE := 0 \nifneq ($(FEATURE),0)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'a value with a blank before its comment' 'FEATURE := 0 # off\nifneq ($(FEATURE),0)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'a value with a trailing blank set by $(eval)' '$(eval FEATURE := 0 )\nifneq ($(FEATURE),0)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'a += value with a trailing blank' 'FEATURE := 0\nFEATURE += 1 \nifneq ($(FEATURE),0 1)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'a continuation folds to one space' 'FEATURE := 0 \\\n     1\nifneq ($(FEATURE),0      1)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'a value without a trailing blank' 'FEATURE := 0\nifneq ($(FEATURE),0)\nSDEI_SUPPORT := 1\nendif\n' CLOSED 0
	# ifdef reads its expanded name as one word; two words are UNKNOWN.
	ws_case 'ifdef on a name with a trailing blank' 'NAME := FEATURE \nFEATURE := 1\nifdef $(NAME)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'ifdef on two words' 'NAME := FEATURE OTHER\nFEATURE := 1\nifdef $(NAME)\nSDEI_SUPPORT := 1\nendif\n' UNKNOWN 1
	# A substitution reference $(VAR:A=B) is $(patsubst %A,%B,$(VAR)), not
	# a variable named VAR:A=B (which would read empty).
	ws_case 'substitution reference in ifeq' 'MODE := off\nifeq ($(MODE:off=on),on)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference in braces' 'MODE := off\nifeq (${MODE:off=on},on)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference, no match' 'MODE := off\nifeq ($(MODE:on=off),on)\nSDEI_SUPPORT := 1\nendif\n' CLOSED 0
	ws_case 'substitution reference replaces a suffix' 'MODE := soff a_off\nifeq ($(MODE:off=on),son a_on)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference with a pattern' 'MODE := off\nifeq ($(MODE:%=x%),xoff)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference, pattern without % in the replacement' 'MODE := a_off\nifeq ($(MODE:%_off=on),on)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference to an empty word keeps its blank' 'MODE := off on\nifeq ($(MODE:on=),off )\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference of a recursive variable' 'MODE = $(BASE)\nBASE := off\nifeq ($(MODE:off=on),on)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference with a computed name' 'NAME := MODE\nMODE := off\nifeq ($($(NAME):off=on),on)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference of an unset variable' 'ifeq ($(MODE:off=on),)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference of an UNKNOWN variable' 'MODE := $(shell cat rev)\nifeq ($(MODE:off=on),on)\nSDEI_SUPPORT := 1\nendif\n' UNKNOWN 1
	ws_case 'substitution reference with a backslash' 'MODE := off\nifeq ($(MODE:o\\%=on),on)\nSDEI_SUPPORT := 1\nendif\n' UNKNOWN 1
	ws_case 'a colon without = is a variable name' 'MODE := off\nifeq ($(MODE:off),)\nSDEI_SUPPORT := 1\nendif\n' OPEN 1
	ws_case 'substitution reference runs an eval its variable holds' 'HOOK = $(eval SDEI_SUPPORT := 1)\nX := $(HOOK:a=b)\n' OPEN 1
	# A delimiter make cannot find is the error it stops on.
	for bad in "ifeq \"0\" x'0'" 'ifeq (0,(0)' 'ifeq "0" "0' 'ifeq (0)'; do
		fresh
		printf '%s\nSDEI_SUPPORT := 1\nendif\n' "$bad" >>"$T/$PLATMK"
		chk
		check "malformed $bad exits 2" 2 "bad conditional: "
	done
}

# 11b. override in what a macro sets beats the command line, as make reads it:
# --set DEBUG=0 does not keep DEBUG closed. Each way a macro or a line it
# cannot read may carry override makes DEBUG UNKNOWN, and --strict exits 1.
OV_DEFINE='define pin_debug\n    override DEBUG := 1\nendef\n'
ov_case() {
	local name=$1 text=$2
	fresh
	printf '%b' "$text" >>"$T/$PLATMK"
	chk --set DEBUG=0 --strict
	check "$name: --set DEBUG=0 --strict exits 1" 1 "UNKNOWN DEBUG got=? want=0"
}
# shellcheck disable=SC2016 # make $(...) references, literal
{
	ov_case 'macro body override DEBUG := 1 via $(eval $(call))' "$OV_DEFINE"'$(eval $(call pin_debug))\n'
	ov_case 'override carried in by a macro argument' '$(eval $(call set_one,override DEBUG))\n'
	ov_case 'override undefine in a macro body' 'define pin_undef\n    override undefine DEBUG\nendef\n$(eval $(call pin_undef))\n'
	ov_case 'override in a variable a macro body expands' 'PIN_TEXT := override DEBUG := 1\ndefine pin_text\n$(PIN_TEXT)\nendef\n$(eval $(call pin_text))\n'
	ov_case 'override in a macro another macro calls' "$OV_DEFINE"'define pin_outer\n    $(eval $(call pin_debug))\nendef\n$(eval $(call pin_outer))\n'
	ov_case 'override in an $(eval) inside a function line' '$(if x,$(eval override DEBUG := 1))\n'
	ov_case 'a macro defined in a file not read' '$(eval $(call pin_unread,DEBUG))\n'
	ov_case 'a macro target not knowable' '$(eval $(call set_one,$(shell echo DEBUG)))\n'
	ov_case 'an include not resolvable' 'include $(shell echo pin.mk)\n'
	# A later plain assignment does not make it known: make ignores it after
	# an override, and after a line not knowable it may or may not apply.
	fresh
	printf '%b' "$OV_DEFINE"'$(eval $(call pin_debug))\nDEBUG := 0\n' >>"$T/$PLATMK"
	chk --strict
	check "a plain DEBUG := 0 after a macro's override: UNKNOWN" 1 "UNKNOWN DEBUG got=? want=0"
	fresh
	printf '$(eval $(call set_one,$(shell echo FEATURE)))\nSDEI_SUPPORT := 0\n' >>"$T/$PLATMK"
	chk --strict
	check "a plain SDEI_SUPPORT := 0 after a line not knowable: UNKNOWN" 1 \
		"UNKNOWN SDEI_SUPPORT got=? want=0 ($PLATMK:6: a plain assignment after $PLATMK:5, which may set SDEI_SUPPORT with override"
	# Control: a macro without override keeps the command-line value.
	fresh
	printf '$(eval $(call set_one,DEBUG))\n' >>"$T/$PLATMK"
	chk --set DEBUG=0 --strict
	check "a macro without override: --set DEBUG=0 is kept" 0 "CLOSED DEBUG got=0 want=0 (command line"
}

# 12. --lock values reach BL32_BASE (the platform's ?= default does not).
fresh
printf 'ifeq (${BL32_BASE},0x9C000000)\nSDEI_SUPPORT := 1\nendif\n' >>"$T/$PLATMK"
chk
check "lock BL32_BASE 0x8C000000" 0 "CLOSED SDEI_SUPPORT got=0"
mk_lock "$TMP_ROOT/other.lock" 0x9C000000
run python3 "$CHECK" --tree "$T" --lock "$TMP_ROOT/other.lock"
check "lock BL32_BASE reaches the make line" 0 "OPEN SDEI_SUPPORT got=1 want=0 ($PLATMK:6"

# 13. Exit 2: a missing include, a missing tree, an unknown option, a bad lock.
fresh
rm "$T/bl31/bl31.mk"
chk
check "missing include exits 2" 2 "included file missing: bl31/bl31.mk (Makefile:19)"
run python3 "$CHECK" --tree "$TMP_ROOT/none" --lock "$LOCK"
check "missing tree exits 2" 2 "no Makefile in tree"
run python3 "$CHECK" --tree "$T" --lock "$LOCK" --bogus
check "unknown option exits 2" 2 "unrecognized arguments: --bogus"
printf 'TFA_PLAT=imx95\n' >"$TMP_ROOT/short.lock"
fresh
run python3 "$CHECK" --tree "$T" --lock "$TMP_ROOT/short.lock"
check "lock without BL32 keys exits 2" 2 "lacks BL32_BASE BL32_SIZE"
chk --set NOEQUALS
check "bad --set exits 2" 2 "--set wants VAR=VALUE"
run python3 "$CHECK" --help
check "--help exits 0" 0 "--tree" "--strict"

# 15. --make-db (#377 slice 2): the values of a `make -p -n bl31` database,
# judged with the same ITEMS and meets; --open NAME prints a not-met item as
# INFO open. Exit 0 met or open, 1 an item not met, 2 not a make database.
# mk_db <file> [NAME=value | 'NAME = text' | 'NAME := text' | -NAME ...]: a
# database whose Variables section holds the release values; NAME=value
# replaces one (written NAME := value), a quoted assignment is written as it
# stands, -NAME leaves NAME out; 'pattern:LINE' and 'files:LINE' write LINE in
# the Pattern-specific Variable Values or the Files section (where make prints
# a pattern-specific or target-specific value).
mk_db() {
	local f=$1 a k
	shift
	local -A v=([DEBUG]=0 [LOG_LEVEL]=20 [ENABLE_ASSERTIONS]=1 [HARDEN_SLS]=1
		[SEPARATE_CODE_AND_RODATA]=1 [SDEI_SUPPORT]=0 [ENABLE_STACK_PROTECTOR]=strong
		[CRASH_REPORTING]=0 [ENABLE_RUNTIME_INSTRUMENTATION]=0 [ENABLE_PMF]=0
		[BRANCH_PROTECTION]=0 [SPD]=opteed)
	local raw=() pat=() files=()
	for a in "$@"; do
		if [[ "$a" == pattern:* ]]; then
			pat+=("${a#pattern:}")
		elif [[ "$a" == files:* ]]; then
			files+=("${a#files:}")
		elif [[ "$a" == *" = "* || "$a" == *" := "* ]]; then
			raw+=("$a")
			unset "v[${a%% *}]"
		elif [[ "$a" == -* ]]; then
			unset "v[${a#-}]"
		else
			v[${a%%=*}]=${a#*=}
		fi
	done
	{
		printf '# GNU Make 4.3\n# Built for x86_64-pc-linux-gnu\n\n'
		printf '# Make data base, printed on Thu Jan  1 00:00:00 1970\n\n# Variables\n\n'
		printf '# automatic\n<D = $(patsubst %%/,%%,$(dir $<))\n'
		for k in "${!v[@]}"; do
			printf "# makefile (from 'make_helpers/defaults.mk', line 1)\n%s := %s\n" "$k" "${v[$k]}"
		done
		for a in "${raw[@]}"; do
			printf "# makefile (from 'Makefile', line 2)\n%s\n" "$a"
		done
		printf '# variable set hash-table stats:\n\n# Pattern-specific Variable Values\n\n'
		for a in "${pat[@]}"; do
			printf "%s\n" "$a"
		done
		printf '\n# Directories\n\n# Files\n\n'
		for a in "${files[@]}"; do
			printf "# makefile (from 'Makefile', line 3)\n%s\n" "$a"
		done
		printf 'bl31:\n#  Phony target (prerequisite of .PHONY).\n\techo ENABLE_ASSERTIONS := 0\n\n'
		printf '# finished make data base\n'
	} >"$f"
}
DB=$TMP_ROOT/db
mkdir -p "$DB"
db() { run python3 "$CHECK" --make-db "$@"; }
mk_db "$DB/met"
db "$DB/met"
check "make-db: every item met exits 0" 0 "OK ENABLE_ASSERTIONS got=1 want=1" \
	"OK LOG_LEVEL got=20 want=<=20" "INFO SPD got=opteed" \
	"SUMMARY tfa-posture make-db: 7 met, 0 open, 0 not met, 5 info"
check "make-db: one tfa-posture line with the judged values" 0 \
	"tfa-posture: DEBUG=0 LOG_LEVEL=20 ENABLE_ASSERTIONS=1 HARDEN_SLS=1 SEPARATE_CODE_AND_RODATA=1 SDEI_SUPPORT=0 ENABLE_STACK_PROTECTOR=strong"
mk_db "$DB/noassert" ENABLE_ASSERTIONS=0
db "$DB/noassert"
check "make-db: ENABLE_ASSERTIONS := 0 exits 1 and names the item" 1 \
	"FAIL ENABLE_ASSERTIONS got=0 want=1" "SUMMARY tfa-posture make-db: 6 met, 0 open, 1 not met, 5 info"
mk_db "$DB/openonly" ENABLE_STACK_PROTECTOR=none
db "$DB/openonly" --open ENABLE_STACK_PROTECTOR
check "make-db: only the open item not met exits 0" 0 \
	"INFO open ENABLE_STACK_PROTECTOR got=none want=strong" \
	"SUMMARY tfa-posture make-db: 6 met, 1 open, 0 not met, 5 info" "ENABLE_STACK_PROTECTOR=none(open)"
db "$DB/openonly"
check "make-db: the same item without --open exits 1" 1 "FAIL ENABLE_STACK_PROTECTOR got=none want=strong"
db "$DB/met" --open ENABLE_STACK_PROTECTOR
check "make-db: --open on a met item keeps it met" 0 "OK ENABLE_STACK_PROTECTOR got=strong"
mk_db "$DB/openplus" ENABLE_STACK_PROTECTOR=none ENABLE_ASSERTIONS=0
db "$DB/openplus" --open ENABLE_STACK_PROTECTOR
check "make-db: --open hides no other item" 1 "INFO open ENABLE_STACK_PROTECTOR" "FAIL ENABLE_ASSERTIONS got=0"
mk_db "$DB/noitem" -ENABLE_ASSERTIONS
db "$DB/noitem"
check "make-db: an item the database lacks is not met" 1 "FAIL ENABLE_ASSERTIONS got=undefined want=1"
mk_db "$DB/recursive" 'LOG_LEVEL = ${TFA_LOG}' 'TFA_LOG := 20' 'SDEI_SUPPORT = $(TFA_SDEI)' 'TFA_SDEI = 0'
db "$DB/recursive"
check "make-db: a recursive value is expanded from the database" 0 "OK LOG_LEVEL got=20" "OK SDEI_SUPPORT got=0"
mk_db "$DB/shell" 'LOG_LEVEL = $(shell echo 20)'
db "$DB/shell"
check "make-db: a value with a function call is not met" 1 "FAIL LOG_LEVEL got=?"
# A target-specific or pattern-specific value of an item is one the global
# section does not show: the item is not met, whatever the global value says.
mk_db "$DB/target" 'files:bl31: ENABLE_ASSERTIONS := 0'
db "$DB/target"
check "make-db: a target-specific value of an item is not met" 1 \
	"FAIL ENABLE_ASSERTIONS got=1 want=1" "target-specific value not judged" \
	"SUMMARY tfa-posture make-db: 6 met, 0 open, 1 not met, 5 info"
mk_db "$DB/pattern" 'pattern:%.o :' "pattern:# makefile (from 'Makefile', line 3)" \
	'pattern:# ENABLE_ASSERTIONS := 0'
db "$DB/pattern"
check "make-db: a pattern-specific value of an item is not met" 1 \
	"FAIL ENABLE_ASSERTIONS got=1 want=1" "target-specific value not judged"
mk_db "$DB/append" 'files:bl31: LOG_LEVEL += 50'
db "$DB/append"
check "make-db: a target-specific append to an item is not met" 1 "FAIL LOG_LEVEL got=20"
mk_db "$DB/scopedopen" 'files:bl31: ENABLE_STACK_PROTECTOR := none'
db "$DB/scopedopen" --open ENABLE_STACK_PROTECTOR
check "make-db: --open does not cover a target-specific value" 1 "FAIL ENABLE_STACK_PROTECTOR got=strong"
mk_db "$DB/otherscoped" 'files:bl31: CFLAGS += -O2' 'pattern:%.o :' 'pattern:# ASFLAGS := -g'
db "$DB/otherscoped"
check "make-db: a target-specific value of a name that is no item is not judged" 0 \
	"SUMMARY tfa-posture make-db: 7 met, 0 open, 0 not met, 5 info"
mk_db "$DB/list" 'LOG_LEVEL := 20 50'
db "$DB/list"
check "make-db: a list is not a log level" 1 "FAIL LOG_LEVEL got=20 50"
printf 'DEBUG := 0\nENABLE_ASSERTIONS := 1\n' >"$DB/makefile"
db "$DB/makefile"
check "make-db: a makefile is not a make database, exit 2" 2 "not a make database"
: >"$DB/empty"
db "$DB/empty"
check "make-db: an empty file exits 2" 2 "not a make database"
db "$DB/none"
check "make-db: a missing file exits 2" 2 "cannot read"
db "$DB/met" --open NO_SUCH_ITEM
check "make-db: --open of a name that is not an item exits 2" 2 "--open NO_SUCH_ITEM: not an item"
fresh
run python3 "$CHECK" --tree "$T" --lock "$LOCK" --make-db "$DB/met"
check "--tree and --make-db together exit 2" 2 "not both"
run python3 "$CHECK" --tree "$T" --lock "$LOCK" --open ENABLE_STACK_PROTECTOR
check "--open without --make-db exits 2" 2 "--open needs --make-db"
run python3 "$CHECK"
check "neither --tree nor --make-db exits 2" 2 "--tree or --make-db"

# 14. The build line the checker mirrors: scripts/secure-world-build.sh passes
# exactly PLAT=, SPD=opteed, BL32_BASE= and BL32_SIZE= (plus BUILD_BASE and
# CROSS_COMPILE, which set no posture) and no DEBUG=, in the one bl31_args
# list that both the bl31 step and its make database use. Read only.
build="$ROOT/scripts/secure-world-build.sh"
line=
joined=0
steps=0
while IFS= read -r l; do
	if [ "$joined" = 1 ]; then
		line+=" $l"
		[[ "$l" == *")" ]] && joined=2
	elif [ "$joined" = 0 ] && [[ "$l" == "bl31_args=("* ]]; then
		line=$l
		joined=1
		[[ "$l" == *")" ]] && joined=2
	fi
	[[ "$l" != 'step bl31 vmake -C "$src/tfa" -j"$jobs" "${bl31_args[@]}"' ]] || steps=$((steps + 1))
	[[ "$l" != *'vmake -C "$src/tfa" -p -n "${bl31_args[@]}"' ]] || steps=$((steps + 1))
done <"$build"
[ "$steps" = 2 ] || line="(the bl31 step and its database do not both use bl31_args) $line"
vars=$(printf '%s\n' "$line" | grep -oE '(^|[[:space:](])[A-Z_0-9]+=' | tr -d ' \t(' | sort | tr '\n' ' ')
if [ "$steps" = 2 ] && [ "$vars" = "BL32_BASE= BL32_SIZE= BUILD_BASE= CROSS_COMPILE= PLAT= SPD= " ] &&
	[[ "$line" == *'PLAT="${pin[TFA_PLAT]}"'* ]] && [[ "$line" == *" SPD=opteed "* ]] &&
	[[ "$line" == *'BL32_BASE="${pin[BL32_BASE]}"'* ]] &&
	[[ "$line" == *'BL32_SIZE="${pin[BL32_SIZE]}"'* ]] && [[ "$line" != *DEBUG=* ]]; then
	pass "secure-world-build.sh bl31 line matches the mirrored command line"
else
	fail "secure-world-build.sh bl31 line drifted from the checker" "vars: $vars line: $line"
fi
expect "checker names the mirrored script step" grep -q 'The bl31 step of scripts/secure-world-build.sh (its bl31_args)' "$CHECK"

finish
