# trusted-imx95: the five CI stages of the handbook CI standard
# (software/conventions/ci-standard.md §1) and the targets the canonical
# .github/workflows/ci.yml and the devcontainer image need
# (software/conventions/devcontainer.md §6).
#
# There is no firmware code yet, so each stage checks what the tree holds:
# the scripts, the workflows, the Markdown links, the secrets and the Code
# Signing Tool guard. Each target checks something or fails naming what is
# missing; none passes by doing nothing.
#
# Run every target in the devcontainer image: make docker-run CMD='make test'.

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

include scripts/tool-pins.sh

REPO_NAME          ?= trusted-imx95
DOCKERFILE         := build/docker/devcontainer/Dockerfile
COVERAGE_THRESHOLD ?= 100
# Variables the canonical ci.yml passes (devcontainer.md §6). This repository
# has no Go code: GO_BUILD_TAGS stays empty and MODULE_ENV_FILE is unused.
GO_BUILD_TAGS      ?=
MODULE_ENV_FILE    ?=
APK_INDEX_SUM      ?= none
IT_PROJECT         ?= $(REPO_NAME)-local
IT_IMAGE           ?= $(shell scripts/image-tag.sh integration $(REPO_NAME))
TOOLCHAIN_IMAGE    ?= $(shell scripts/image-tag.sh toolchain $(REPO_NAME))
SW_IMAGE           ?= $(shell scripts/image-tag.sh secure-world $(REPO_NAME))
export APK_INDEX_SUM

# The pinned tools outside the devcontainer image: `make tools` installs the
# same digest-checked releases the image's fetch stage does (scripts/
# fetch-tools.sh) into this gitignored directory, which every recipe sees
# first on PATH. A gate whose tool is in neither place fails naming it.
TOOLS_DIR := $(CURDIR)/.tools/bin
export PATH := $(TOOLS_DIR):$(PATH)
NEED_TOOL = command -v $(1) >/dev/null 2>&1 || { echo "$@: $(1) is not on PATH or in .tools/bin; run make tools (or make docker-run CMD='make $@')"; exit 1; }

# Every shell and Python script git tracks, from git ls-files: a .sh or .py
# file, or a file whose #! line names sh, bash or dash (shell) or python
# (Python), directly or through env. .github/ is left out: it holds no script,
# and make lint-workflows checks the workflows' run steps. A script is linted
# the day it is tracked, with no list to update; test/lint_coverage_test.sh
# checks these lists against its own classifier (make lint-files prints them).
# LINT_SCRIPTS holds SH:<path> and PY:<path> words, or LINT_NO_GIT when git
# cannot list the tree (an exported tree): the targets that use it then fail,
# never lint nothing. A tracked path git quotes (a leading '"': a tab,
# newline, '"' or backslash in the name) or that holds @SP@ (the space
# encoding) adds LINT_BAD_PATH: those targets then fail and name it, never
# drop it from lint. It runs once, and only in a target that uses it.
LINT_CLASSIFY = files=$$(git -c core.quotepath=off ls-files 2>/dev/null) && [ -n "$$files" ] \
	|| { echo LINT_NO_GIT; exit 0; }; \
	while IFS= read -r f; do \
		case $$f in .github/*) continue ;; '"'* | *@SP@*) echo LINT_BAD_PATH; continue ;; esac; \
		[ -f "$$f" ] || continue; e=$${f// /@SP@}; \
		case $$f in *.sh) echo "SH:$$e"; continue ;; *.py) echo "PY:$$e"; continue ;; esac; \
		l=; IFS= read -r l <"$$f" || [ -n "$$l" ] || continue; \
		[[ $$l == $$'\x23!'* ]] || continue; w=(); read -r -a w <<<"$${l:2}" || true; i=$${w[0]-}; i=$${i\#\#*/}; \
		if [ "$$i" = env ]; then i=; for x in "$${w[@]:1}"; do \
			case $$x in -* | *=*) continue ;; esac; i=$${x\#\#*/}; break; done; fi; \
		case $$i in sh | bash | dash) echo "SH:$$e" ;; python | python[0-9] | python[0-9].*) echo "PY:$$e" ;; esac; \
	done <<<"$$files"
LINT_SCRIPTS = $(eval LINT_SCRIPTS := $$(shell $$(LINT_CLASSIFY)))$(LINT_SCRIPTS)
SH_SCRIPTS = $(sort $(patsubst SH:%,%,$(filter SH:%,$(LINT_SCRIPTS))))
PY_SCRIPTS = $(sort $(patsubst PY:%,%,$(filter PY:%,$(LINT_SCRIPTS))))
LINT_NEED_GIT = $(if $(filter LINT_NO_GIT,$(LINT_SCRIPTS)),{ echo "$@: git cannot list the tracked files here (not a git work tree?); the script lists come from git ls-files" >&2; exit 1; },$(if $(filter LINT_BAD_PATH,$(LINT_SCRIPTS)),$(LINT_BAD_PATHS),:))
LINT_BAD_PATHS = { echo "$@: tracked paths the lint lists cannot carry (git quotes a name with a tab or newline or '\"' or a backslash; @SP@ is reserved); rename them:" >&2; \
	git -c core.quotepath=off ls-files | while IFS= read -r f; do \
		case $$f in .github/*) ;; '"'* | *@SP@*) printf '  %s\n' "$$f" >&2 ;; esac; done; exit 1; }
UNIT_TESTS := $(sort $(wildcard test/*_test.sh))
IT_TESTS   := $(sort $(wildcard test/integration/*_test.sh))
PI_TESTS   := $(sort $(wildcard test/platform_image*_test.sh))

.PHONY: public-surface-check help build test coverage coverage-shard coverage-fan-in integration-test integration-test-local security gosec \
	deps-check pins-check pin-licences-check licence-inventory licence-check pins-report lint lint-shell lint-python lint-files lint-workflows lint-docs docs-check references-check check-tracked-cst cst-check \
	secret-scan-tree secret-scan-history docker-build docker-build-toolchain docker-build-it \
	docker-run toolchain-image it-image toolchain-ref it-ref tools system-manager sm-console-capture sm-console-check integration-test-system-manager-config secure-world ahab-sign-test \
	sw-image sw-ref docker-build-sw secure-world-check-lock integration-test-secure-world integration-test-ftpm \
	ahab-m7-test ahab-policy-test ahab-tamper-test ahab-accept-test ahab-wic-place-test boot-image-place boot-image-cyclonedx ahab-hsm-test integration-test-boot-container ele-event-codes-check srk-hash-check okp-keyexchange-test okp-import-tlv-test \
	boot-image-inputs boot-image-test skh-policy-check skh-capture-check integration-test-secure-key-handling integration-test-device-lifecycle device-lifecycle-capture-check manifest-evidence-capture-check \
	hdp-boundary-check integration-test-hsm-device-protocol \
	okp-policy-check okp-record-check integration-test-oem-key-provisioning integration-test-xkms-board xkms-board-record-check ftpm-capture-check \
	measured-boot-check integration-test-measured-boot \
	hsm-self-defence-check integration-test-hsm-self-defence \
	platform-image platform-image-fetch platform-image-parse platform-image-kernel-config platform-image-dt-check platform-image-kernel-resolve platform-image-layer-check platform-image-hosttools platform-image-verify platform-image-audit platform-image-cyclonedx \
	platform-image-xkmsd-smoke platform-image-xkmsd-netface platform-image-xkmsd-target-check integration-test-platform-image \
	ele-lib ele-lib-check ele-client-test platform-image-repro-check platform-image-bootlog-check platform-image-ram-bundle

help: ## List the targets
	@echo "Targets:"
	@while IFS= read -r line; do \
		if [[ "$$line" =~ ^([a-z0-9-]+):.*\#\#\ (.*)$$ ]]; then \
			printf '  %-24s %s\n' "$${BASH_REMATCH[1]}" "$${BASH_REMATCH[2]}"; \
		fi; \
	done < $(firstword $(MAKEFILE_LIST))

## --- Developer targets ---

.PHONY: clean
clean: ## Remove the build output a target can make again, in its default place, with the cached toolchain and System Manager sources and .tools/bin, so the next build needs the network (scripts/make-clean.sh prints each path removed or kept)
	@scripts/make-clean.sh

# Each stage is its own recipe line, so make -j keeps the order.
.PHONY: ci
ci: ## The pull request stages of ci.yml that need no runner, registry or secret, in the order the file lists them; leaves out the image builds, the sm-toolchain-check and secure-world builds, the coverage shards (one run here), the integration image (its tests run in this environment) and the pull request checks
	@python3 -I scripts/spec-roadmap-check.py
	@$(MAKE) --no-print-directory lint
	@$(MAKE) --no-print-directory security
	@$(MAKE) --no-print-directory build
	@$(MAKE) --no-print-directory coverage
	@$(MAKE) --no-print-directory integration-test-local

.PHONY: all
all: ## Build, lint and test, in this order
	@$(MAKE) --no-print-directory build
	@$(MAKE) --no-print-directory lint
	@$(MAKE) --no-print-directory test

## --- The five CI stages (ci-standard.md §1) ---

build: ## Build stage: every script parses, the Dockerfile base matches the pin file
	@$(LINT_NEED_GIT)
	@[ -n "$(SH_SCRIPTS)" ] || { echo "build: no shell script found"; exit 1; }
	@for f in $(SH_SCRIPTS); do f=$${f//@SP@/ }; bash -n "$$f" || { echo "build: $$f does not parse"; exit 1; }; done
	@for f in $(PY_SCRIPTS); do f=$${f//@SP@/ }; \
		python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$$f" \
		|| { echo "build: $$f does not parse"; exit 1; }; done
	@want='ARG ALPINE_IMAGE=alpine:$(ALPINE_VERSION)@$(ALPINE_DIGEST)'; found=0; \
	while IFS= read -r line; do [ "$$line" != "$$want" ] || found=1; done < $(DOCKERFILE); \
	[ "$$found" = 1 ] || { echo "build: $(DOCKERFILE) lacks '$$want' (scripts/tool-pins.sh)"; exit 1; }
	@for want in 'ARG SW_IMAGE=python:$(SW_PYTHON_VERSION)-slim-bookworm@$(SW_PYTHON_DIGEST)' \
		'ARG SW_DEBIAN_SNAPSHOT=$(SW_DEBIAN_SNAPSHOT)' 'ARG SW_UV_VERSION=$(SW_UV_VERSION)' 'ARG SW_UV_SHA256=$(SW_UV_SHA256)' \
		'ARG GO_IMAGE=golang:$(GO_VERSION)-alpine$(basename $(ALPINE_VERSION))@$(GO_DIGEST)' \
		'ARG GOSEC_VERSION=$(GOSEC_VERSION)' 'ARG GOSEC_SUM=$(GOSEC_SUM)' \
		'ARG GOSEC_XNET_VERSION=$(GOSEC_XNET_VERSION)' 'ARG GOSEC_XNET_SUM=$(GOSEC_XNET_SUM)'; do \
		found=0; while IFS= read -r line; do [ "$$line" != "$$want" ] || found=1; done < $(DOCKERFILE); \
		[ "$$found" = 1 ] || { echo "build: $(DOCKERFILE) lacks '$$want' (scripts/tool-pins.sh)"; exit 1; }; done
	@scripts/pins-check.sh scripts/tool-pins.sh scripts/ahab/requirements.txt
	@scripts/pins-drift-check.sh scripts/tool-pins.sh .
	@echo "build: OK ($(words $(SH_SCRIPTS)) shell and $(words $(PY_SCRIPTS)) Python scripts parse)"

test: check-tracked-cst ## Unit tests: the CST guard first, then every test/*_test.sh
	@[ -n "$(UNIT_TESTS)" ] || { echo "test: no test/*_test.sh found"; exit 1; }
	@fail=0; for t in $(UNIT_TESTS); do \
		echo "--- $$t"; bash "$$t" || { echo "FAIL $$t"; fail=1; }; \
	done; exit $$fail

# coverage runs the suite once: check-script-tests.sh runs every test, prints
# its output as `make test` does, and fails when one fails. A `test`
# prerequisite would run the suite a second time.
coverage: check-tracked-cst ## Unit tests, once, and the share of project scripts a test runs (COVERAGE_THRESHOLD)
	@scripts/check-script-tests.sh $(COVERAGE_THRESHOLD)

.PHONY: coverage-report
coverage-report: check-tracked-cst ## Unit tests, once, then each project script as tested or untested; no threshold
	@scripts/check-script-tests.sh --report

# CI runs make coverage as shards (ci.yml's Unit tests matrix): each shard runs
# its share of the suite, planned longest first over test/shard-weights.txt,
# and prints its trace block last; the fan-in reads every shard's log, fails
# unless each test ran in exactly one shard, and applies COVERAGE_THRESHOLD.
coverage-shard: check-tracked-cst ## One shard of make coverage's suite (SHARD=<i>/<N>), its trace block printed last
	@scripts/check-script-tests.sh --shard "$(SHARD)"

coverage-fan-in: ## make coverage's threshold over the shard logs (SHARD_COUNT=<N> SHARD_LOGS="<log>..."), every test run once
	@scripts/check-script-tests.sh --fan-in "$(COVERAGE_THRESHOLD)" "$(SHARD_COUNT)" $(SHARD_LOGS)

integration-test: ## Integration tests in the integration image (IT_IMAGE_ID if set, else IT_IMAGE), hardened, no network
	@if command -v docker >/dev/null 2>&1; then \
		ref="$(IT_IMAGE_ID)"; \
		if [ -z "$$ref" ]; then \
			$(MAKE) --no-print-directory docker-build IT_IMAGE=$(IT_IMAGE); \
			ref=$$($(MAKE) -s --no-print-directory it-ref IT_IMAGE=$(IT_IMAGE)); \
		elif ! [[ "$$ref" =~ ^sha256:[0-9a-f]{64}$$ ]]; then \
			echo "integration-test: IT_IMAGE_ID must be an image ID (sha256:...), not $$ref"; exit 1; \
		fi; \
		docker run --rm --name $(IT_PROJECT) --network none --read-only \
			--tmpfs /tmp:exec --cap-drop ALL --security-opt no-new-privileges \
			--ulimit core=0 --user 10001 "$$ref" make -C /src integration-test-local; \
	else \
		$(MAKE) --no-print-directory integration-test-local; \
	fi

integration-test-local: ## Integration tests in the current environment (in the image)
	@[ -n "$(IT_TESTS)" ] || { echo "integration-test: no test/integration/*_test.sh found"; exit 1; }
	@fail=0; for t in $(IT_TESTS); do \
		echo "--- $$t"; bash "$$t" || { echo "FAIL $$t"; fail=1; }; \
	done; exit $$fail

security: check-tracked-cst secret-scan-tree secret-scan-history ## Security stage: CST guard and secret scans of the tree and the history

pins-check: ## Offline: scripts/tool-pins.sh and scripts/ahab/requirements.txt are well formed and self-consistent, and no doc or script restates a moved python/alpine version
	@scripts/pins-check.sh scripts/tool-pins.sh scripts/ahab/requirements.txt
	@scripts/pins-drift-check.sh scripts/tool-pins.sh .

pin-licences-check: ## Offline: every pinned dependency has one licence row in sbom/pin-licences.txt, read at the pinned value
	@python3 scripts/pin-licences.py --check

licence-inventory: ## Offline: print every resolved dependency with its version, licence, scope, source and the artifact it is linked into, sorted, one per line
	@python3 scripts/licence-inventory.py

licence-check: ## Offline: compare the licence of every resolved dependency with docs/licence-allowlist and print each one that is not allowed (no other target runs it)
	@python3 scripts/licence-check.py

pins-report: ## Offline: print the pins of the tools, the Alpine and Python images, uv, the Debian snapshot and the workflow actions, and the number of requirements in each requirements file, from the files in the tree (not the Go and gosec pins, nor the dependency pins of a source tool)
	@scripts/pins-report.sh scripts/tool-pins.sh scripts/ahab/requirements.txt scripts/ahab/build-requirements.txt .github/workflows

deps-check: ## Latest-version check: scripts/tool-pins.sh, Alpine, scripts/ahab/requirements.txt (PyPI) and the workflow action pins (needs the network)
	@DEPS_REQUIREMENTS=scripts/ahab/requirements.txt DEPS_WORKFLOWS=.github/workflows scripts/deps-check.sh scripts/tool-pins.sh

## --- The lint-class gates the canonical ci.yml runs on the PR tier ---

lint: lint-shell lint-python lint-workflows lint-docs docs-check ## shellcheck, the Python parse check, actionlint, the Markdown link check and docs-check

lint-shell: ## shellcheck every shell script git tracks
	@$(LINT_NEED_GIT)
	@$(call NEED_TOOL,shellcheck)
	@set --; for f in $(SH_SCRIPTS); do set -- "$$@" "$${f//@SP@/ }"; done; shellcheck -x "$$@"
	@echo "lint-shell: OK ($(words $(SH_SCRIPTS)) scripts)"

# PY_SCRIPTS includes the test-only helpers under test/. ast.parse writes
# no __pycache__ into the clone.
lint-python: ## Every Python script and test helper parses (python3 only)
	@$(LINT_NEED_GIT)
	@[ -n "$(PY_SCRIPTS)" ] || { echo "lint-python: no Python script found"; exit 1; }
	@for f in $(PY_SCRIPTS); do f=$${f//@SP@/ }; \
		python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$$f" \
		|| { echo "lint-python: $$f does not parse"; exit 1; }; done
	@echo "lint-python: OK ($(words $(PY_SCRIPTS)) scripts: $(subst @SP@, ,$(PY_SCRIPTS)))"

lint-files: ## Print the files lint-shell and lint-python check, one SH <path> or PY <path> per line
	@$(LINT_NEED_GIT)
	@for f in $(SH_SCRIPTS); do echo "SH $${f//@SP@/ }"; done
	@for f in $(PY_SCRIPTS); do echo "PY $${f//@SP@/ }"; done

lint-workflows: ## actionlint every workflow (with shellcheck of their run steps)
	@$(call NEED_TOOL,actionlint)
	@actionlint -config-file .github/actionlint.yaml
	@echo "lint-workflows: OK"

lint-docs: ## Every relative link and anchor in the tracked Markdown resolves
	@python3 scripts/check-doc-links.py .

# docs-check is in lint, which ci.yml's image job runs (`make lint`). It is
# offline and needs no tool beyond python3.
docs-check: references-check ## README.md, ROADMAP.md, AGENTS.md, CLAUDE.md and docs/: links, anchors, no internal host, IP or /home path, no process wording (docs/SPEC.md and docs/plans/ excepted); docs/: no survey note; README.md and docs/: references-check
	@python3 scripts/docs-check.py .
	@python3 scripts/doc-hygiene-check.py .

references-check: ## Every NXP document ID cited under docs/ and in README.md is in docs/references/README.md, at the revision it gives
	@python3 -I scripts/references-check.py .

gosec: check-tracked-cst secret-scan-tree ## CST guard and tree secret scan (developers' quick gate; CI runs both in make security)

check-tracked-cst: ## Fails when a tracked path is cst-*.tgz or inside cst-*/
	@scripts/check-tracked-cst.sh .

secret-scan-tree:
	@$(call NEED_TOOL,gitleaks)
	@scripts/secret-scan.sh tree .

secret-scan-history:
	@$(call NEED_TOOL,gitleaks)
	@scripts/secret-scan.sh history .

## --- The pinned tools without the devcontainer image ---

tools: ## Install the pinned, digest-checked tools of scripts/tool-pins.sh into .tools/bin
	@[ "$$(uname -s)-$$(uname -m)" = Linux-x86_64 ] || \
		{ echo "tools: the pins are Linux x86_64 releases, this is $$(uname -s)-$$(uname -m)"; exit 1; }
	@command -v go >/dev/null 2>&1 || \
		{ echo "tools: $(SOURCE_TOOLS) are built from source and need Go $(GO_VERSION) on PATH (go not found)"; exit 1; }
	@sh scripts/fetch-tools.sh scripts/tool-pins.sh $(TOOLS_DIR)
	@sh scripts/go-tools-build.sh scripts/tool-pins.sh $(TOOLS_DIR)
	@echo "tools: OK ($(PINNED_TOOLS),$(SOURCE_TOOLS) in .tools/bin)"

## --- NXP's System Manager (docs/system-manager-config/build.md) ---

system-manager: ## Build m33_image.bin from system-manager/sm.lock twice, in clean trees; fail unless identical
	@scripts/sm-build.sh system-manager/sm.lock

integration-test-system-manager-config: ## The system-manager-config row end to end: make system-manager on a fake imx-sm, the M7 grants, the row's documents (offline)
	@bash test/integration/system_manager_config_test.sh

sm-toolchain-check: ## In the devcontainer image: build the System Manager with the pinned Arm toolchain, then run its real arm-none-eabi-gcc --version (needs Docker and network)
	@$(MAKE) docker-run CMD='scripts/sm-toolchain-check.sh'

# A command-line value of these targets that holds a dollar sign is refused (as HDP_TREE below): Make expands it when it
# exports it. A value from the environment is passed on as it is.
SM_CONSOLE_VALUES := SM_CONSOLE_DEV SM_AP_CONSOLE_DEV SM_CONSOLE_BAUD SM_AP_CONSOLE_BAUD SM_CONSOLE_SECONDS SM_CONSOLE_STEP SM_CONSOLE_ROUTE SM_CONSOLE_CAPTURE SM_CONSOLE_IMAGE_OUT SM_CONSOLE_PROOF SM_CONSOLE_TRANSCRIPT SM_CONSOLE_CONFIG
SM_CONSOLE_REFUSED := $(strip $(foreach v,$(SM_CONSOLE_VALUES),$(if $(filter command,$(firstword $(origin $v))),$(if $(findstring $$,$(value $v)),$v))))
ifneq ($(SM_CONSOLE_REFUSED),)
$(error sm-console targets: a command-line $(firstword $(SM_CONSOLE_REFUSED)) holding a dollar sign is refused, Make would expand it; set it in the environment instead: $(firstword $(SM_CONSOLE_REFUSED))='<value>' make <target>)
endif
# The SM_CONSOLE_* and SM_AP_CONSOLE_* variables reach the script through the environment, never expanded into its
# shell source.
export SM_CONSOLE_DEV SM_AP_CONSOLE_DEV SM_CONSOLE_BAUD SM_AP_CONSOLE_BAUD SM_CONSOLE_SECONDS SM_CONSOLE_STEP SM_CONSOLE_ROUTE SM_CONSOLE_CAPTURE SM_CONSOLE_IMAGE_OUT SM_CONSOLE_PROOF SM_CONSOLE_TRANSCRIPT SM_CONSOLE_CONFIG

sm-console-capture: ## Record the board's System Manager and Cortex-A55 serial consoles for a bounded time (SM_CONSOLE_DEV=, SM_AP_CONSOLE_DEV=, SM_CONSOLE_SECONDS=1..3600, SM_CONSOLE_STEP=b1|b2|b4-wdog|b4-lockup|b6, SM_CONSOLE_ROUTE=ram|media, SM_CONSOLE_CAPTURE=<new dir>; SM_CONSOLE_BAUD=, SM_AP_CONSOLE_BAUD= optional; a value holding a dollar sign only through the environment, never on the command line); only receives, sends no byte to a console; an operator command, not in CI
	@[ -n "$$SM_CONSOLE_DEV" ] && [ -n "$$SM_AP_CONSOLE_DEV" ] && [ -n "$$SM_CONSOLE_SECONDS" ] && [ -n "$$SM_CONSOLE_STEP" ] && [ -n "$$SM_CONSOLE_ROUTE" ] && [ -n "$$SM_CONSOLE_CAPTURE" ] || { echo "sm-console-capture: set SM_CONSOLE_DEV=<device>, SM_AP_CONSOLE_DEV=<device>, SM_CONSOLE_SECONDS=<1..3600>, SM_CONSOLE_STEP=b1|b2|b4-wdog|b4-lockup|b6, SM_CONSOLE_ROUTE=ram|media and SM_CONSOLE_CAPTURE=<new dir>"; exit 2; }
	@scripts/sm-console-capture.sh

sm-console-check: ## Judge a capture of sm-console-capture for board step B1, B2, B4 or B6, PASS, FAIL or UNKNOWN per check (SM_CONSOLE_STEP=b1|b2|b4-wdog|b4-lockup|b6, SM_CONSOLE_CAPTURE=<dir>; SM_CONSOLE_IMAGE_OUT=<image output dir> for b1, SM_CONSOLE_TRANSCRIPT=<terminal log> and SM_CONSOLE_CONFIG=<patched board file> for b2, SM_CONSOLE_PROOF=<b2 capture dir> for b6; a value holding a dollar sign only through the environment, never on the command line); host-side, opens no device
	@[ -n "$$SM_CONSOLE_STEP" ] && [ -n "$$SM_CONSOLE_CAPTURE" ] || { echo "sm-console-check: set SM_CONSOLE_STEP=b1|b2|b4-wdog|b4-lockup|b6 and SM_CONSOLE_CAPTURE=<dir>"; exit 2; }
	@set --; [ -z "$$SM_CONSOLE_IMAGE_OUT" ] || set -- "$$@" --image-out "$$SM_CONSOLE_IMAGE_OUT"; [ -z "$$SM_CONSOLE_PROOF" ] || set -- "$$@" --proof "$$SM_CONSOLE_PROOF"; [ -z "$$SM_CONSOLE_TRANSCRIPT" ] || set -- "$$@" --transcript "$$SM_CONSOLE_TRANSCRIPT"; [ -z "$$SM_CONSOLE_CONFIG" ] || set -- "$$@" --config "$$SM_CONSOLE_CONFIG"; python3 -I scripts/sm-console-check.py --step "$$SM_CONSOLE_STEP" --capture "$$SM_CONSOLE_CAPTURE" "$$@"

## --- The Cortex-A secure world (docs/secure-world/build.md) ---

# Its own CI job (secure-world-build, in the Dockerfile's secure-world stage:
# make docker-build-sw), not in `make test`: it fetches the pinned sources, the
# toolchain (about 150 MB) and the Python wheels, and builds for about two
# minutes. SW_WORK is recreated on each run; SW_OUT receives the artefacts.
# The work and cache directories stay outside the checkout: the tree secret
# scan reads every file under it, and the fetched sources carry test keys.
SW_BASE  ?= $(or $(XDG_CACHE_HOME),$(HOME)/.cache)/trusted-imx95/secure-world
SW_WORK  ?= $(SW_BASE)/work
SW_OUT   ?= $(CURDIR)/.secure-world/out
SW_CACHE ?= $(SW_BASE)/cache
SW_LOCK  ?= $(CURDIR)/secure-world/bsp.lock

secure-world: ## Build bl31.bin and tee.bin (fTPM and PKCS#11 early TAs) from secure-world/bsp.lock into SW_OUT, with SHA256SUMS
	@scripts/secure-world-build.sh --lock "$(SW_LOCK)" --work "$(SW_WORK)" --out "$(SW_OUT)" --cache "$(SW_CACHE)"

secure-world-check-lock: ## Check secure-world/bsp.lock offline (SW_LOCK=<file>): its pins and the BL31 source (NXP's imx-atf only, TFA_TAG equal to LF_RELEASE, hosts on the allow-list); no fetch, no build
	@scripts/secure-world-build.sh --lock "$(SW_LOCK)" --check-lock

integration-test-secure-world: ## The secure-world integration test (test/integration/secure_world_test.sh), offline
	@bash test/integration/secure_world_test.sh

integration-test-ftpm: ## The ftpm row end to end: make ftpm-capture-check on the capture fixtures, then the first-boot EK in the evidence bundle (TPM double, offline)
	@fail=0; for t in test/integration/ftpm_capture_test.sh test/integration/ftpm_ek_test.sh; do \
		echo "--- $$t"; bash "$$t" || { echo "FAIL $$t"; fail=1; }; \
	done; exit $$fail

# SW_CAPTURE reaches the recipe through the environment, never expanded into its shell source.
export SW_CAPTURE

secure-world-board-check: ## Check one unpacked secure-world board capture (SW_CAPTURE=<dir>; docs/secure-world/board-check.md): boot log, runtime reads, live secure window, DMA posture, board fit; host-side, no board
	@[ -n "$$SW_CAPTURE" ] || { echo "secure-world-board-check: set SW_CAPTURE=<dir>"; exit 2; }
	@scripts/secure-world-board-check.sh "$$SW_CAPTURE"

## --- The enclave HSM API client (docs/secure-key-handling/client.md; provisional) ---

ELE_BASE ?= $(or $(XDG_CACHE_HOME),$(HOME)/.cache)/trusted-imx95/ele-lib
ELE_OUT  ?= $(CURDIR)/.ele-lib/out

ele-lib-check: ## Check secure-key-handling/ele-lib.lock, the toolchain pin it reads, and that it agrees with the layer pins (offline)
	@scripts/ele-lib-build.sh --check-lock
	@python3 scripts/ele-lib-pins-check.py --tree-only

ele-lib: ## Fetch NXP's secure-enclave library at the pinned commit and SHA-256, cross-build it for aarch64 into ELE_OUT (needs network; not in CI)
	@scripts/ele-lib-build.sh --work "$(ELE_BASE)/work" --out "$(ELE_OUT)" --cache "$(ELE_BASE)/cache"

ele-client-test: ## Fetch the pinned secure-enclave source outside the checkout (commit and SHA-256 checked), then run test/ele_client_test.sh against it (needs network; not in CI)
	@scripts/ele-lib-build.sh --work "$(ELE_BASE)/src-work" --src-only
	@ELE_SRC="$(ELE_BASE)/src-work/src" REQUIRE_ELE_SRC=1 bash test/ele_client_test.sh

## --- The platform image (docs/platform-image/build.md) ---

integration-test-platform-image: ## The platform-image row's checks: every test/platform_image*_test.sh (no bitbake), then the xkmsd build-and-start smoke test (needs network, Go and a C toolchain; fails, never skips)
	@[ -n "$(PI_TESTS)" ] || { echo "integration-test-platform-image: no test/platform_image*_test.sh found"; exit 1; }
	@fail=0; for t in $(PI_TESTS); do \
		echo "--- $$t"; bash "$$t" || { echo "FAIL $$t"; fail=1; }; \
	done; \
	echo "--- make platform-image-xkmsd-smoke"; \
	$(MAKE) --no-print-directory platform-image-xkmsd-smoke || { echo "FAIL platform-image-xkmsd-smoke"; fail=1; }; \
	exit $$fail

platform-image-xkmsd-smoke: ## Fetch the go-xkms commit the xkmsd recipe pins, build it with the recipe's build script, start it on the development config dev/xkmsd-dev.yaml (temp dir), check ready and a clean stop, and check it fails closed on a read-only state dir (needs network, Go, gcc, libusb headers; XKMSD_SMOKE_CACHE keeps the checkout and Go caches)
	@scripts/platform-image-xkmsd-smoke.sh

platform-image-xkmsd-netface: ## Build the pinned xkmsd as the smoke test does (XKMSD_SMOKE_CACHE), start it on dev/xkmsd-dev.yaml with REST and gRPC on 127.0.0.1 (temp dir), run scripts/xkms/burnin/netface.sh and tlsposture.sh against it through ssh/systemctl stand-ins, and check it still answers; the node is initialised and unsealed first, every netface.sh phase runs, and a step that fails fails the run (needs network, Go, gcc, libusb headers, openssl, ss, ip, setpriv, python3 and user namespaces; not in integration-test-platform-image)
	@scripts/platform-image-xkmsd-netface.sh

platform-image-xkmsd-target-check: ## On a booted image over ssh (XKMSD_TARGET_HOST=<ssh destination>, required, root): xkmsd.service active as xkmsd under its sandbox, state on the xkms-state mount, no start on a read-only state mount (stops the unit and remounts for a moment; not in CI, no default host)
	@[ -n "$${XKMSD_TARGET_HOST:-}" ] || { echo "platform-image-xkmsd-target-check: set XKMSD_TARGET_HOST to the ssh destination of a booted image"; exit 2; }
	@scripts/platform-image-xkmsd-target-check.sh

.PHONY: platform-image-target-check
platform-image-target-check: ## On a booted image over ssh (PI_TARGET_HOST=<ssh destination>, required, root): / is the root partition read-only, the only writable block mounts are xkms-state and tee-data, xkmsd.service as SYSTEMD_AUTO_ENABLE in xkmsd_git.bb says (enable runs platform-image-xkmsd-target-check); ARGS=--bounded-restart (a start ends at the start limit), ARGS="--persist write" then reboot then ARGS="--persist verify" (state survives, /tmp does not); not in CI, no default host
	@[ -n "$${PI_TARGET_HOST:-}" ] || { echo "platform-image-target-check: set PI_TARGET_HOST to the ssh destination of a booted image"; exit 2; }
	@scripts/platform-image-target-check.sh $(ARGS)

platform-image: ## Build trusted-imx95-image (PI_DEBUG=1 adds the debug image) from the pinned layers; artefacts, SHA256SUMS, build-info.txt in .platform-image/out (needs bitbake, network, hours; not in CI; ARGS=--check builds nothing; ARGS=--repro builds twice in separate directories and publishes only if the two outputs are identical)
	@scripts/platform-image-build.sh $(ARGS)

platform-image-fetch: ## Check out the layers platform-image/manifest.lock pins, outside the clone (needs network; no build)
	@scripts/platform-image-fetch.sh platform-image/manifest.lock

platform-image-hosttools: ## Set up a non-root build host: Yocto buildtools-extended (sha256-checked) and apt-fetched tools in a cache dir (HOSTTOOLS_DIR); then source its env.sh (needs network; not in CI)
	@scripts/platform-image-hosttools.sh $(HOSTTOOLS_DIR)

platform-image-parse: ## Metadata check on a build host: fetch the pins, bitbake -p, the fTPM NV backend (TRUSTED_IMX95_FTPM_NV, reefs or rpmb) checked, bitbake -e for trusted-imx95-image and trusted-imx95-image-debug (the debug image skipped under rpmb) (needs bitbake and network; not in CI)
	@scripts/platform-image-parse.sh

platform-image-kernel-config: ## Kernel config check on a build host: bitbake linux-imx -c configure, then the generated .config against platform-image/kernel-required.txt (run platform-image-parse first; needs bitbake; not in CI)
	@scripts/platform-image-kernel-config.sh

platform-image-dt-check: ## Image gate on a deploy directory: secure-window (--require-coverage) and DMA posture checks on every *.dtb, DMA posture on the kernel .config (DEPLOY=<dir>, optional KCONFIG=<file>; offline, no bitbake)
	@[ -n "$(DEPLOY)" ] || { echo "platform-image-dt-check: set DEPLOY=<deploy directory> (optional KCONFIG=<kernel .config>)" >&2; exit 2; }
	@scripts/platform-image-dt-check.sh $(if $(KCONFIG),--kconfig "$(KCONFIG)") "$(DEPLOY)"

platform-image-kernel-resolve: ## Resolve the kernel fragments with Kconfig at the manifest.lock kernel pin and the bsp.lock toolchain, no bitbake; one kept/dropped line per symbol, fails on any drop (needs network, host gcc, flex, bison; not in CI)
	@scripts/platform-image-kernel-resolve.sh

platform-image-layer-check: ## Layer check on a fetched tree: every BBLAYERS layer has a conf/layer.conf, its LAYERDEPENDS are provided and its LAYERSERIES_COMPAT has the oe-core series (needs a fetched tree, no bitbake; not in CI)
	@scripts/platform-image-layer-check.sh

# The five operator targets below take their paths through the environment, as the
# boot-log check does (the guard block after them says why).
platform-image-verify: export OUT := $(value OUT)
platform-image-verify: ## Check an output directory (OUT=dir, ALLOW_DIRTY=1 accepts a dirty build) against platform-image/manifest.lock: SHA256SUMS, machine, manifest and layer commits, an SBOM per target (offline, needs no bitbake; not in CI)
	@[ -n "$$OUT" ] || { echo "platform-image-verify: set OUT=<output directory>"; exit 2; }
	@case "$(ALLOW_DIRTY)" in ""|0|1) ;; *) echo "platform-image-verify: ALLOW_DIRTY must be 0, 1 or empty (empty or 0 = off, 1 = on), got '$(ALLOW_DIRTY)'" >&2; exit 2 ;; esac
	@scripts/platform-image-verify.sh $(if $(filter 1,$(ALLOW_DIRTY)),--allow-dirty) "$$OUT"

platform-image-audit: export OUT := $(value OUT)
platform-image-audit: ## Run every image checker on an output directory (OUT=dir): the verify, per target the rootfs audit (production or debug profile), the wic layout check (--uboot-size from OUT/imx-boot.tagged), then the SBOM check; a missing input is a FAIL (offline, needs no bitbake; not in CI)
	@[ -n "$$OUT" ] || { echo "platform-image-audit: set OUT=<output directory>"; exit 2; }
	@scripts/platform-image-audit.sh "$$OUT"

platform-image-cyclonedx: export OUT := $(value OUT)
platform-image-cyclonedx: export CYCLONEDX := $(value CYCLONEDX)
platform-image-cyclonedx: export IMAGE := $(value IMAGE)
platform-image-cyclonedx: export SOURCE_DATE_EPOCH := $(value SOURCE_DATE_EPOCH)
platform-image-cyclonedx: ## Write the CycloneDX 1.6 SBOM of an output directory's image from its Yocto SPDX file (OUT=<dir> SOURCE_DATE_EPOCH=<seconds>, CYCLONEDX=<file> outside OUT, default .platform-image/platform-image.cdx.json; IMAGE=<image>-<machine> when OUT holds two images; docs/sbom/README.md; offline)
	@[ -n "$$OUT" ] || { echo "platform-image-cyclonedx: set OUT=<output directory>" >&2; exit 2; }
	@set --; if [ -n "$$IMAGE" ]; then set -- --image "$$IMAGE"; fi; python3 -I scripts/platform-image-cyclonedx.py --out "$$OUT" --output "$${CYCLONEDX:-.platform-image/platform-image.cdx.json}" "$$@"

.PHONY: platform-image-write-sd
platform-image-write-sd: export OUT := $(value OUT)
platform-image-write-sd: export PI_SD_DEVICE := $(value PI_SD_DEVICE)
platform-image-write-sd: export PI_SD_IMAGE := $(value PI_SD_IMAGE)
platform-image-write-sd: ## Write OUT's published trusted-imx95-image*.wic to a removable medium (OUT=dir PI_SD_DEVICE=/dev/<disk>, PI_SD_IMAGE=<name>.wic picks one, e.g. the debug image; no defaults): checks the hash against SHA256SUMS, refuses a non-removable, eMMC, boot-partition, RPMB, partition, read-only, mounted or too small device, reads the write back (operator command; not in CI)
	@[ -n "$$OUT" ] || { echo "platform-image-write-sd: set OUT=<output directory>"; exit 2; }
	@[ -n "$$PI_SD_DEVICE" ] || { echo "platform-image-write-sd: set PI_SD_DEVICE=<removable whole-disk device>"; exit 2; }
	@set --; if [ -n "$$PI_SD_IMAGE" ]; then set -- --image "$$PI_SD_IMAGE"; fi; scripts/platform-image-write-sd.sh --out "$$OUT" --device "$$PI_SD_DEVICE" "$$@"

platform-image-repro-check: export REPRO_A := $(value REPRO_A)
platform-image-repro-check: export REPRO_B := $(value REPRO_B)
platform-image-repro-check: ## Reproducible-build check on a build host: REPRO_A=<dir> REPRO_B=<dir> are the deploy directories of two clean builds; compares firmware, kernel, boot and tee-data partitions and the rootfs archive (needs no network; not in CI)
	@[ -n "$$REPRO_A" ] && [ -n "$$REPRO_B" ] || { echo "usage: make platform-image-repro-check REPRO_A=<deploy dir> REPRO_B=<deploy dir>" >&2; exit 2; }
	@scripts/platform-image-repro-check.sh "$$REPRO_A" "$$REPRO_B"

platform-image-ram-bundle: export OUT := $(value OUT)
platform-image-ram-bundle: export BUNDLE := $(value BUNDLE)
platform-image-ram-bundle: export IMAGE := $(value IMAGE)
platform-image-ram-bundle: ## RAM boot bundle from an output directory (OUT=<dir> BUNDLE=<dir>, IMAGE=<image>-<machine> when OUT holds two images): checks OUT's SHA256SUMS, writes Image, the device tree, initramfs.cpio (newc, converted from the rootfs archive without extracting it, no root, same bytes for the same inputs) and SHA256SUMS (docs/platform-image/board-boot.md; offline)
	@[ -n "$$OUT" ] && [ -n "$$BUNDLE" ] || { echo "usage: make platform-image-ram-bundle OUT=<output directory> BUNDLE=<directory> [IMAGE=<image>-<machine>]" >&2; exit 2; }
	@set --; if [ -n "$$IMAGE" ]; then set -- --image "$$IMAGE"; fi; python3 -I scripts/platform-image-ram-bundle.py --out "$$OUT" --bundle "$$BUNDLE" "$$@"

ROUTE ?= media
# Paths reach the platform-image operator targets through the environment, never
# expanded into a recipe's shell source (the HSD_ROOT pattern): LOG, OUT and ROUTE
# (bootlog-check), OUT (verify, audit), OUT, PI_SD_DEVICE and PI_SD_IMAGE (write-sd),
# REPRO_A and REPRO_B (repro-check), OUT, BUNDLE and IMAGE (ram-bundle), OUT,
# CYCLONEDX, IMAGE and SOURCE_DATE_EPOCH (cyclonedx). A command-line
# value holding a dollar sign is refused before anything runs, an environment value
# is passed on as it is.
ifeq ($(origin LOG),command line)
ifneq ($(findstring $$,$(value LOG)),)
$(error platform-image-bootlog-check: a command-line LOG holding a dollar sign is refused, Make would expand it; set it in the environment instead: LOG='<file>' make platform-image-bootlog-check)
endif
endif
ifeq ($(origin OUT),command line)
ifneq ($(findstring $$,$(value OUT)),)
$(error platform-image targets: a command-line OUT holding a dollar sign is refused, Make would expand it; set it in the environment instead: OUT='<dir>' make <target>)
endif
endif
ifeq ($(origin BUNDLE),command line)
ifneq ($(findstring $$,$(value BUNDLE)),)
$(error platform-image-ram-bundle: a command-line BUNDLE holding a dollar sign is refused, Make would expand it; set it in the environment instead: BUNDLE='<dir>' make platform-image-ram-bundle)
endif
endif
ifeq ($(origin IMAGE),command line)
ifneq ($(findstring $$,$(value IMAGE)),)
$(error platform-image targets: a command-line IMAGE holding a dollar sign is refused, Make would expand it; set it in the environment instead: IMAGE='<image>-<machine>' make <target>)
endif
endif
ifeq ($(origin CYCLONEDX),command line)
ifneq ($(findstring $$,$(value CYCLONEDX)),)
$(error cyclonedx targets: a command-line CYCLONEDX holding a dollar sign is refused, Make would expand it; set it in the environment instead: CYCLONEDX='<file>' make <target>)
endif
endif
# Other targets use SOURCE_DATE_EPOCH too, so its rule is for these goals only.
ifneq ($(filter platform-image-cyclonedx boot-image-cyclonedx,$(MAKECMDGOALS)),)
ifeq ($(origin SOURCE_DATE_EPOCH),command line)
ifneq ($(findstring $$,$(value SOURCE_DATE_EPOCH)),)
$(error cyclonedx targets: a command-line SOURCE_DATE_EPOCH holding a dollar sign is refused, Make would expand it; give the number of seconds: make <target> SOURCE_DATE_EPOCH=<seconds>)
endif
endif
endif
ifneq ($(filter boot-image-cyclonedx,$(MAKECMDGOALS)),)
ifeq ($(origin BI_OUT),command line)
ifneq ($(findstring $$,$(value BI_OUT)),)
$(error boot-image-cyclonedx: a command-line BI_OUT holding a dollar sign is refused, Make would expand it; set it in the environment instead: BI_OUT='<dir>' make boot-image-cyclonedx)
endif
endif
endif
ifeq ($(origin REPRO_A),command line)
ifneq ($(findstring $$,$(value REPRO_A)),)
$(error platform-image-repro-check: a command-line REPRO_A holding a dollar sign is refused, Make would expand it; set it in the environment instead: REPRO_A='<deploy dir>' make platform-image-repro-check)
endif
endif
ifeq ($(origin REPRO_B),command line)
ifneq ($(findstring $$,$(value REPRO_B)),)
$(error platform-image-repro-check: a command-line REPRO_B holding a dollar sign is refused, Make would expand it; set it in the environment instead: REPRO_B='<deploy dir>' make platform-image-repro-check)
endif
endif
ifeq ($(origin PI_SD_DEVICE),command line)
ifneq ($(findstring $$,$(value PI_SD_DEVICE)),)
$(error platform-image-write-sd: a command-line PI_SD_DEVICE holding a dollar sign is refused, Make would expand it; set it in the environment instead: PI_SD_DEVICE='<disk>' make platform-image-write-sd)
endif
endif
ifeq ($(origin PI_SD_IMAGE),command line)
ifneq ($(findstring $$,$(value PI_SD_IMAGE)),)
$(error platform-image-write-sd: a command-line PI_SD_IMAGE holding a dollar sign is refused, Make would expand it; set it in the environment instead: PI_SD_IMAGE='<name>.wic' make platform-image-write-sd)
endif
endif
ifeq ($(origin ROUTE),command line)
ifneq ($(findstring $$,$(value ROUTE)),)
$(error platform-image-bootlog-check: a command-line ROUTE holding a dollar sign is refused, Make would expand it; set it in the environment instead)
endif
endif
# Exported to this target only: a global export would put OUT in the environment of
# every other recipe (and of the tests they run). $(value) takes each value unexpanded
# and := keeps it so.
platform-image-bootlog-check: export LOG := $(value LOG)
platform-image-bootlog-check: export OUT := $(value OUT)
platform-image-bootlog-check: export ROUTE := $(value ROUTE)

platform-image-bootlog-check: ## Check a captured serial console log of one boot (LOG=<file>) against the build output (OUT=<dir>), ROUTE=media (default) or ram: kernel release, read-only root from the root partition, multi-user target, failed units (docs/platform-image/board-boot.md; needs a real log, not in CI)
	@[ -n "$$LOG" ] && [ -n "$$OUT" ] || { echo "usage: make platform-image-bootlog-check LOG=<console log> OUT=<build output> [ROUTE=media|ram]; set LOG= and OUT=" >&2; exit 2; }
	@python3 -I scripts/platform-image-bootlog-check.py --log "$$LOG" --out "$$OUT" --route "$$ROUTE"

## --- AHAB container signing (docs/boot-container/signing-pipeline.md) ---

ahab-sign-test: ## Sign and verify a mimx9596 b0 AHAB container with a throwaway test PKI outside the tree (pinned SPSDK; AHAB_OUT_DIR gets the container)
	@scripts/ahab/sign-test.sh

export M7_PAYLOAD

ahab-m7-test: ## Sign and verify an AHAB container whose one image entry targets the Cortex-M7 (test PKI; M7_PAYLOAD=<file>, AHAB_OUT_DIR gets the container)
	@scripts/ahab/sign-test.sh m7 "$$M7_PAYLOAD"

ahab-policy-test: ## Check a test-PKI container against a policy file written from its own values (scripts/ahab/policy-check.sh; no board, no fuse)
	@test/ahab_policy_test.sh

ahab-tamper-test: ## Tamper a test-PKI container (truncation, entry hash, used SRK id, SRK table) and check nxpimage ahab verify rejects each (no board, no fuse)
	@test/ahab_tamper_test.sh

ahab-accept-test: ## Run scripts/ahab/accept.sh (stages 2.1 verify, 2.2 anchor and contents, 2.3 revocation and floors) on every negative fixture N1-N13 and P1, built from a test PKI (no board, no fuse)
	@test/ahab_accept_test.sh

ahab-wic-place-test: ## Run scripts/ahab/wic-place.sh on a small image file made at run time: the signed container lands at the planner's u-boot extent and passes accept.sh, bytes outside the extent are unchanged, an oversize or rejected container is refused (test PKI, no device, no board)
	@test/ahab_wic_place_test.sh

ahab-hsm-test: ## Sign the Cortex-M7 container through SPSDK's proxy signer with the key held by a test HSM, never by the build (AN14471 custody model; test PKI, no board, no fuse)
	@scripts/ahab/hsm-sign-test.sh

# The boot-container row end to end through its make targets (SPEC.md,
# `boot-container`): sign and verify, the Cortex-M7 container, HSM custody,
# the policy and anti-rollback floor, tampering, the assembled boot image.
# It needs the pinned SPSDK (SPSDK_VENV, as in the toolchain image, or the
# network to install it), so it is not in the integration image's suite.
integration-test-boot-container: ## The boot-container row end to end: ahab-sign-test, ahab-m7-test, ahab-hsm-test, ahab-policy-test, ahab-tamper-test, ahab-accept-test, ahab-wic-place-test, boot-image-test, boot-image-sign-test, ele-event-codes-check (pinned SPSDK; test PKI, no board, no fuse; the last fetches the pinned U-Boot archive outside the checkout once)
	@for t in ahab-sign-test ahab-m7-test ahab-hsm-test ahab-policy-test ahab-tamper-test ahab-accept-test ahab-wic-place-test boot-image-test boot-image-sign-test ele-event-codes-check; do \
		echo "--- make $$t"; \
		$(MAKE) --no-print-directory "$$t" || { echo "integration-test-boot-container: FAIL $$t"; exit 1; }; \
	done
	@echo "integration-test-boot-container: OK"

# ELE_UBOOT_ARCHIVE reaches the recipe through the environment.
export ELE_UBOOT_ARCHIVE

ele-event-codes-check: ## Diff the ELE code tables (scripts/ele-event-codes.txt) with ele_ahab.c at the U-Boot commit boot-container/inputs.lock pins: the pinned archive, SHA-256 checked, fetched once outside the checkout (ELE_UBOOT_ARCHIVE=<file>, default under ~/.cache/trusted-imx95); no board
	@lock=boot-container/inputs.lock; \
	commit=$$(python3 -I scripts/ele-event-decode.py --lock "$$lock" --lock-value uboot_commit) || exit 2; \
	url=$$(python3 -I scripts/ele-event-decode.py --lock "$$lock" --lock-value uboot_archive_url) || exit 2; \
	archive=$${ELE_UBOOT_ARCHIVE:-$${XDG_CACHE_HOME:-$$HOME/.cache}/trusted-imx95/uboot-imx-$$commit.tar.gz}; \
	dir=$$(dirname "$$archive"); \
	mkdir -p "$$dir" && real=$$(cd "$$dir" && pwd -P) && repo=$$(pwd -P) || exit 2; \
	case "$$real/" in "$$repo"/*) echo "ele-event-codes-check: $$archive is inside this checkout; keep the U-Boot archive outside it"; exit 2;; esac; \
	if [ ! -s "$$archive" ]; then \
		echo "ele-event-codes-check: fetching $$url"; \
		curl -fsSL --proto '=https' -o "$$archive.part" "$$url" || { rm -f "$$archive.part"; echo "ele-event-codes-check: cannot fetch $$url"; exit 2; }; \
		mv "$$archive.part" "$$archive"; \
	fi; \
	want=$$(python3 -I scripts/ele-event-decode.py --lock "$$lock" --lock-value uboot_archive_sha256) || exit 2; \
	have=$$(sha256sum "$$archive" | cut -d' ' -f1); \
	if [ "$$have" != "$$want" ]; then \
		echo "ele-event-codes-check: $$archive has SHA-256 $$have, not the pinned $$want; it is not used."; \
		echo "ele-event-codes-check: remove it and run again to fetch the pinned archive: rm -f '$$archive'"; \
		exit 2; \
	fi; \
	python3 -I scripts/ele-event-decode.py --lock "$$lock" --check-source "$$archive"

XKMS_BOARD_TESTS = $(sort $(wildcard test/xkms_*_test.sh test/xkmsd_*_test.sh test/board_rescue*_test.sh))

integration-test-xkms-board: ## The xkms-board row, host side: every test/xkms_*_test.sh, test/xkmsd_*_test.sh and test/board_rescue*_test.sh (deploy, burn-in, xkmsd build check, upgrade, rescue; stubs and plain files; no board, no network)
	@if [ -z "$(strip $(XKMS_BOARD_TESTS))" ]; then \
		echo "integration-test-xkms-board: FAIL no test matches test/xkms_*_test.sh test/xkmsd_*_test.sh test/board_rescue*_test.sh"; exit 1; \
	fi
	@for f in $(XKMS_BOARD_TESTS); do \
		t=$${f#test/}; t=$${t%.sh}; \
		echo "--- bash test/$$t.sh"; \
		bash "test/$$t.sh" || { echo "integration-test-xkms-board: FAIL $$t"; exit 1; }; \
	done
	@echo "integration-test-xkms-board: OK"

xkms-board-record-check: ## Check a burn-in suite record offline: XB_RECORD=<suite-record.txt> [XB_MANIFEST=<manifest.txt>] [XB_SOAK_HOURS=<n>] (docs/xkms-board/board-run.md; no board, no network)
	@if [ -z "$(strip $(XB_RECORD))" ]; then \
		echo "usage: make xkms-board-record-check XB_RECORD=<suite-record.txt> [XB_MANIFEST=<manifest.txt>] [XB_SOAK_HOURS=<n>]"; exit 2; \
	fi
	@scripts/xkms/burnin/record-check.sh \
		$(if $(strip $(XB_SOAK_HOURS)),--soak-hours "$(strip $(XB_SOAK_HOURS))") \
		"$(strip $(XB_RECORD))" $(if $(strip $(XB_MANIFEST)),"$(strip $(XB_MANIFEST))")

## --- The test-PKI boot image (docs/boot-container/boot-image.md; no board, no flash) ---

BI_OUT ?= $(CURDIR)/out/boot-image
export BI_M7

boot-image-inputs: ## Collect the boot image inputs into BI_OUT/inputs (stand-ins, labelled, for what is not built; the Cortex-M7 image is trusted-firmware's: BI_M7=<file>, else a stand-in; U-Boot, SPL and OEI: BI_PLATFORM_IMAGE=<platform-image build output>)
	@scripts/boot-image-inputs.sh --check
	@scripts/boot-image-inputs.sh --collect "$(BI_OUT)/inputs" $${BI_M7:+--m7 "$$BI_M7"} $${BI_PLATFORM_IMAGE:+--platform-image "$$BI_PLATFORM_IMAGE"} $${BI_ELE:+--ele "$$BI_ELE"}

boot-image-test: boot-image-inputs ## Assemble, sign (test PKI outside the tree, pinned SPSDK), verify every container and tamper-test every payload; image, inputs.txt and SHA256SUMS in BI_OUT/current/ (one rename publishes the set, as boot-image does)
	@scripts/ahab/boot-image.sh --inputs "$(BI_OUT)/inputs" --out "$(BI_OUT)"

boot-image: ## Sign the boot image with an external signer: real inputs only (boot-image-inputs.sh --check --require-real), O1 and O2 signed through BI_SIGNER (an SPSDK signature provider, never a key file) over BI_SRK_PUBKEYS, accepted by accept.sh against BI_POLICY (no default); image, SRK table hash and record in BI_OUT/current/ (one rename publishes the set)
	@BI_OUT="$(BI_OUT)" scripts/ahab/boot-image-sign.sh $${BI_M7:+--m7 "$$BI_M7"} $${BI_PLATFORM_IMAGE:+--platform-image "$$BI_PLATFORM_IMAGE"} $${BI_ELE:+--ele "$$BI_ELE"}

boot-image-sign-test: ## Sign through scripts/ahab/test-hsm.py on loopback with inputs the input check takes as real; accepted by accept.sh; a key path, a missing policy, a stand-in and a foreign SRK_TABLE_HASH refused (test keys outside the tree, no board, no fuse)
	@test/boot_image_sign_test.sh

boot-image-place: ## Put a signed boot container in a built image file in place of the wks u-boot part (BI_WIC=<image file> BI_CONTAINER=<signed container> BI_POLICY=<policy file>, BI_MANIFEST optional; no defaults): refuses a device, a container accept.sh rejects or one that does not fit before the U-Boot environment; reads back, re-runs accept.sh, prints the image digest before and after (host only, never a device)
	@[ -n "$${BI_WIC:-}" ] && [ -n "$${BI_CONTAINER:-}" ] && [ -n "$${BI_POLICY:-}" ] || { echo "boot-image-place: set BI_WIC, BI_CONTAINER and BI_POLICY"; exit 2; }
	@scripts/ahab/wic-place.sh "$$BI_WIC" "$$BI_CONTAINER" "$$BI_POLICY" $${BI_MANIFEST:+"$$BI_MANIFEST"}

ifneq ($(origin BI_OUT),file)
boot-image-cyclonedx: export BI_OUT := $(value BI_OUT)
else
boot-image-cyclonedx: export BI_OUT := $(BI_OUT)
endif
boot-image-cyclonedx: export CYCLONEDX := $(value CYCLONEDX)
boot-image-cyclonedx: export SOURCE_DATE_EPOCH := $(value SOURCE_DATE_EPOCH)
boot-image-cyclonedx: ## Write the CycloneDX 1.6 SBOM of the signed boot container in BI_OUT/current with its eight payloads (SOURCE_DATE_EPOCH=<seconds>, CYCLONEDX=<file> outside BI_OUT/current, default BI_OUT/boot-image.cdx.json; run it in the checkout that built the set; docs/sbom/README.md; offline)
	@python3 -I scripts/boot-image-cyclonedx.py --set "$$BI_OUT/current" --output "$${CYCLONEDX:-$$BI_OUT/boot-image.cdx.json}"

okp-keyexchange-test: ## Build and verify a key_exchange_req signed message on a throwaway test SRK set (pinned SPSDK; message format only, sends nothing, no board, no fuse)
	@test/key_exchange_test.sh

okp-import-tlv-test: ## Build, parse and verify a key_import TLV blob (wrapped key) on throwaway test keys (pinned SPSDK; test only, sends nothing, no board, no fuse, no production import path)
	@test/key_import_test.sh

skh-policy-check: ## Check a trace of enclave operations against the secure-key-handling row (SKH_TRACE=<file.jsonl>; HSM API only, keys never in the clear, both rollback flags acknowledged; host-side, no enclave)
	@[ -n "$(SKH_TRACE)" ] || { echo "skh-policy-check: set SKH_TRACE=<file.jsonl>"; exit 2; }
	@python3 scripts/skh-policy-check.py "$(SKH_TRACE)"

# SKH_CAPTURE reaches the recipe through the environment, never expanded into its shell source.
export SKH_CAPTURE

skh-capture-check: ## Check a capture of the secure-key-handling board steps B1 to B4, K1 and K2 (SKH_CAPTURE=<dir>; docs/secure-key-handling/board-validation.md): files (only those the procedure names), enclave-node (name, owner, group and mode of the access rule), daemon-unit, attestation (16-byte challenge once in the signed region, 96-byte signature, response version 2 or 3), trace (skh-policy-check), counter-split and signature when captured, k1-signature (96-byte P-384 signature verified with openssl dgst -sha384 against the 96-byte public key) and k2-unsupported (gen ml-dsa-65 exit 4, no flag sent) when captured; host-side, no enclave
	@[ -n "$$SKH_CAPTURE" ] || { echo "skh-capture-check: set SKH_CAPTURE=<dir>"; exit 2; }
	@python3 -I scripts/skh-capture-check.py "$$SKH_CAPTURE"

integration-test-secure-key-handling: ## Integration test of the secure-key-handling row: make skh-policy-check end to end on traces that keep and break the row, make skh-capture-check on a board capture kept and broken
	@bash test/integration/secure_key_handling_test.sh

## --- hsm-self-defence: the A55 detector and the IMA log built, the M7-facing parts refused ---

HSD_ROOT ?= $(CURDIR)
# HSD_ROOT reaches the recipe through the environment, never expanded into its shell source.
# Make expands a command-line variable (a shell function in it runs) when it builds the
# recipe environment, so a command-line value holding a dollar sign is refused before
# anything runs ($(origin) and $(value) do not expand it). An environment value is
# passed on as it is: a path with a dollar sign is given as
# HSD_ROOT='<dir>' make hsm-self-defence-check.
ifeq ($(origin HSD_ROOT),command line)
ifneq ($(findstring $$,$(value HSD_ROOT)),)
$(error hsm-self-defence-check: a command-line HSD_ROOT holding a dollar sign is refused, Make would expand it; set it in the environment instead: HSD_ROOT='<dir>' make hsm-self-defence-check)
endif
endif
export HSD_ROOT

hsm-self-defence-check: ## Check the hsm-self-defence row: its docs/SPEC.md status agrees with ROADMAP.md, its documents are listed, the A55 detector and the measurement-only IMA log are built and the M7-facing parts refused in every build file, a .service, .bbclass or .conf under platform-image/ included (HSD_ROOT=<tree>, default this one; a path holding a dollar sign only through the environment, never on the command line)
	@python3 scripts/hsm-self-defence-check.py "$$HSD_ROOT"

integration-test-hsm-self-defence: ## Integration test of the hsm-self-defence row: make hsm-self-defence-check on this tree and on trees that break the row
	@bash test/integration/hsm_self_defence_test.sh

HDP_TREE ?= $(CURDIR)
# HDP_TREE reaches the recipe through the environment, never expanded into its shell source.
# Make expands a command-line variable (a shell function in it runs) when it builds the
# recipe environment, so a command-line value holding a dollar sign is refused before
# anything runs ($(origin) and $(value) do not expand it). An environment value is
# passed on as it is: a path with a dollar sign is given as
# HDP_TREE='<dir>' make hdp-boundary-check.
ifeq ($(origin HDP_TREE),command line)
ifneq ($(findstring $$,$(value HDP_TREE)),)
$(error hdp-boundary-check: a command-line HDP_TREE holding a dollar sign is refused, Make would expand it; set it in the environment instead: HDP_TREE='<dir>' make hdp-boundary-check)
endif
endif
export HDP_TREE

hdp-boundary-check: ## Check a tree keeps the hsm-device-protocol row (HDP_TREE=<dir>, default this repository; a path holding a dollar sign only through the environment, never on the command line): the row's facts, no wire protocol or xkmsd here, go-xkms #1521 or go-xkms#1573 named, xkmsd from a tagged release only, and the surface list holds the go-xkms release and commit the recipe pins (B6)
	@python3 scripts/hdp-boundary-check.py "$$HDP_TREE"

integration-test-hsm-device-protocol: ## Integration test of the hsm-device-protocol row: make hdp-boundary-check end to end on the repository and on a tree that breaks the row
	@bash test/integration/hsm_device_protocol_test.sh

PSS_TREE ?= $(CURDIR)
# PSS_TREE reaches the recipe through the environment, never expanded into its shell source
# (as HDP_TREE above): a command-line value holding a dollar sign is refused.
ifeq ($(origin PSS_TREE),command line)
ifneq ($(findstring $$,$(value PSS_TREE)),)
$(error public-surface-check: a command-line PSS_TREE holding a dollar sign is refused, Make would expand it; set it in the environment instead: PSS_TREE='<dir>' make public-surface-check)
endif
endif
export PSS_TREE

public-surface-check: ## Check the public surface list (public-surface/surfaces.lock) of a tree (PSS_TREE=<dir>, default this repository; a path holding a dollar sign only through the environment, never on the command line): each surface listed with its version, the bundle equal to its reader, the vendor formats pinned and not versioned
	@python3 scripts/public-surface-check.py "$$PSS_TREE"

# OKP_TRACE reaches the recipe through the environment, never expanded into its shell source.
export OKP_TRACE

okp-policy-check: ## Check the trace of a provisioning run against the oem-key-provisioning row (OKP_TRACE=<file.jsonl>; key exchange then wrapped-key import with both rollback flags, fuses and the close recorded once and owner-approved; host-side, no enclave)
	@[ -n "$$OKP_TRACE" ] || { echo "okp-policy-check: set OKP_TRACE=<file.jsonl>"; exit 2; }
	@python3 scripts/okp-policy-check.py "$$OKP_TRACE"

# OKP_RECORD reaches the recipe through the environment, never expanded into its shell source.
export OKP_RECORD

okp-record-check: ## Check the fields of one provisioning record and that it holds no secret (OKP_RECORD=<file.json>; docs/oem-key-provisioning/record-format.md; the station's signature is not checked, so a pass is no proof of who wrote the record; host-side, no device)
	@[ -n "$$OKP_RECORD" ] || { echo "okp-record-check: set OKP_RECORD=<file.json>"; exit 2; }
	@python3 -I scripts/okp-record-check.py "$$OKP_RECORD"

integration-test-oem-key-provisioning: ## Integration test of the oem-key-provisioning row: make okp-policy-check end to end on provisioning runs that keep and break the row
	@bash test/integration/oem_key_provisioning_test.sh

# FTPM_CAPTURE, FTPM_NV and FTPM_MEASURED_BOOT reach the recipe through the environment, never expanded into its shell source.
export FTPM_CAPTURE FTPM_NV FTPM_MEASURED_BOOT

ftpm-capture-check: ## Check a captured set of read-only tpm2-tools outputs from the board's fTPM (FTPM_CAPTURE=<dir>; docs/ftpm/README.md): tpm-identity (the pinned fTPM TA answers), firmware-version, sha256-bank, ek-stable (the same EK after a reboot), device-node (/dev/tpm0 and /dev/tpmrm0), tpm-target (the TPM target and its units active), pcr-unextended (SHA-256 PCRs 0-16 at reset; with FTPM_MEASURED_BOOT=on pcr-measured instead: at least one of them extended), fuses-unchanged (the fuse words read after the run equal those read before), nv-protection (nv-level.txt is the image's statement of the expected fTPM NV level, FTPM_NV=reefs|rpmb, default reefs; not an appraised result), measured-boot-level (measured-boot-level.txt is the image's statement of the expected FTPM_MEASURED_BOOT=off|on, default off; no line when it is off and the file is absent); host-side, no TPM
	@[ -n "$$FTPM_CAPTURE" ] || { echo "ftpm-capture-check: set FTPM_CAPTURE=<dir>"; exit 2; }
	@set --; [ -z "$$FTPM_NV" ] || set -- --nv "$$FTPM_NV"; [ -z "$$FTPM_MEASURED_BOOT" ] || set -- "$$@" --measured-boot "$$FTPM_MEASURED_BOOT"; python3 -I scripts/ftpm-capture-check.py "$$@" "$$FTPM_CAPTURE"

# MB_CAPTURE and MB_STAGES reach the recipe through the environment, never expanded into its shell source
# (as HDP_TREE above): a command-line value holding a dollar sign is refused.
ifeq ($(origin MB_CAPTURE),command line)
ifneq ($(findstring $$,$(value MB_CAPTURE)),)
$(error measured-boot-check: a command-line MB_CAPTURE holding a dollar sign is refused, Make would expand it; set it in the environment instead: MB_CAPTURE='<dir>' make measured-boot-check)
endif
endif
ifeq ($(origin MB_STAGES),command line)
ifneq ($(findstring $$,$(value MB_STAGES)),)
$(error measured-boot-check: a command-line MB_STAGES holding a dollar sign is refused, Make would expand it; set it in the environment instead: MB_STAGES='<file>' make measured-boot-check)
endif
endif
export MB_CAPTURE MB_STAGES

measured-boot-check: ## Check a captured TCG event log and quote against the captured PCR values and the list of boot stages (MB_CAPTURE=<dir> holding eventlog.bin, pcr-values.txt, quote.msg, quote.sig, quote-key.pem and nonce.bin; MB_STAGES=<file>, default measured-boot/stages.txt; a path holding a dollar sign only through the environment, never on the command line): log-format (a crypto-agile log, one digest for each algorithm of its header in every event), log-replay (the log replays to the captured PCRs in every bank of its header, and a PCR of 0 to 16 it does not name, except 10, is at its reset value), quote-registers (the quote is over the captured PCRs), quote-selection (it selects every PCR the log extends, in at least one bank of the header), quote-nonce (it carries the nonce), quote-signature (it verifies under the captured public key; whose key is not judged), stage-events (exactly one event for each event stage of the list, and no other event that extends a PCR; UNKNOWN while an event stage is unset); host-side, no TPM
	@[ -n "$$MB_CAPTURE" ] || { echo "measured-boot-check: set MB_CAPTURE=<dir>"; exit 2; }
	@python3 -I scripts/measured-boot-check.py --stages "$${MB_STAGES:-measured-boot/stages.txt}" "$$MB_CAPTURE"

integration-test-measured-boot: ## Integration test of the measured-boot-chain row: make measured-boot-check end to end on captures written at run time
	@bash test/integration/measured_boot_test.sh

# IMA_CAPTURE and IMA_MANIFEST reach the script through the environment, never expanded into its shell source.
export IMA_CAPTURE IMA_MANIFEST

ima-capture-check: ## Check a capture of the board's IMA state (IMA_CAPTURE=<dir> IMA_MANIFEST=<manifest.txt>, the manifest from scripts/ima-log-check.py manifest; ima.md of the row's documents): kernel values, TPM-bypass, policy, both lists, PCR 10, violations, the edited run, fuse words before and after; host-side, no board
	@[ -n "$$IMA_CAPTURE" ] && [ -n "$$IMA_MANIFEST" ] || { echo "ima-capture-check: set IMA_CAPTURE=<dir> and IMA_MANIFEST=<manifest.txt>"; exit 2; }
	@python3 -I scripts/ima-capture-check.py

# IMA_TARGET_HOST and IMA_TARGET_SSH_OPTS reach the script through the environment, never expanded into its shell source.
export IMA_TARGET_HOST IMA_TARGET_SSH_OPTS

ima-capture: ## Capture a booted image's IMA state over ssh (IMA_TARGET_HOST=..., required, root; IMA_CAPTURE=<new dir>; IMA_TARGET_SSH_OPTS optional): reads only, one edited run in tmpfs; judge with ima-capture-check
	@[ -n "$${IMA_TARGET_HOST:-}" ] && [ -n "$${IMA_CAPTURE:-}" ] || { echo "ima-capture: set IMA_TARGET_HOST=<ssh destination> and IMA_CAPTURE=<dir>"; exit 2; }
	@scripts/ima-capture.sh

# HSD_A55_TARGET_HOST, HSD_A55_TARGET_SSH_OPTS and HSD_A55_CAPTURE reach the scripts through the environment, never
# expanded into their shell source.
export HSD_A55_TARGET_HOST HSD_A55_TARGET_SSH_OPTS HSD_A55_CAPTURE

hsd-a55-capture: ## Capture a booted image's A55 detector inputs over ssh, read-only (HSD_A55_TARGET_HOST=..., required, root; HSD_A55_CAPTURE=<new dir>; HSD_A55_TARGET_SSH_OPTS optional); judge with hsd-a55-capture-check
	@[ -n "$${HSD_A55_TARGET_HOST:-}" ] && [ -n "$${HSD_A55_CAPTURE:-}" ] || { echo "hsd-a55-capture: set HSD_A55_TARGET_HOST=<ssh destination> and HSD_A55_CAPTURE=<dir>"; exit 2; }
	@scripts/hsd-a55-capture.sh

hsd-a55-capture-check: ## Check a capture of the A55 detector inputs (HSD_A55_CAPTURE=<dir>): builds hsd-a55-detect on the host, runs it on the capture, one ok/FAIL/INFO line per board validation item of a55-detector.md; host-side, no board
	@[ -n "$${HSD_A55_CAPTURE:-}" ] || { echo "hsd-a55-capture-check: set HSD_A55_CAPTURE=<dir>"; exit 2; }
	@bash scripts/hsd-a55-capture-check.sh

integration-test-device-lifecycle: ## Integration test of the device-lifecycle row: the A55 collector, then endorse-01, enroll-01, device-attest-01 (tpm) against a stand-in control plane (no board, no TPM)
	@bash test/integration/device_lifecycle_test.sh

# DL_CAPTURE reaches the recipe through the environment, never expanded into its shell source.
export DL_CAPTURE

device-lifecycle-capture-check: ## Check a capture of the device-lifecycle board step D3 (DL_CAPTURE=<dir>; docs/device-lifecycle/board-validation.md): files (only d3-nonce.hex, d3-args.txt, d3-bundle.json, d3-ek.tss, fuses-before.txt, fuses-after.txt), bundle (keys, format, version, binding of evidence-bundle.md, response version 2 or 3, 96-byte signature, 1 to 512-byte signed region), nonce (16 bytes, once in the signed region), ek (the EK read again, RSA or ECC, handle and template as passed), fuses-unchanged (the two fuse readings byte-equal, not parsed); host-side, no board, verifies no signature
	@[ -n "$$DL_CAPTURE" ] || { echo "device-lifecycle-capture-check: set DL_CAPTURE=<dir>"; exit 2; }
	@python3 -I scripts/device-lifecycle-capture-check.py "$$DL_CAPTURE"

# MBL_CAPTURE reaches the recipe through the environment, never expanded into its shell source
# (as MB_CAPTURE above): Make expands a command-line value when it exports it, so one holding a
# dollar sign is refused. A value from the environment is passed on as it is.
ifeq ($(origin MBL_CAPTURE),command line)
ifneq ($(findstring $$,$(value MBL_CAPTURE)),)
$(error manifest-evidence-capture-check: a command-line MBL_CAPTURE holding a dollar sign is refused, Make would expand it; set it in the environment instead: MBL_CAPTURE='<dir>' make manifest-evidence-capture-check)
endif
endif
export MBL_CAPTURE

manifest-evidence-capture-check: ## Check a capture of the attestation-manifest layers (MBL_CAPTURE=<dir>, its files listed in scripts/manifest-evidence-capture-check.py; a path holding a dollar sign only through the environment, never on the command line): files (exactly the twelve of the capture, each regular, not empty and under its size cap), nonce (32 lowercase hex digits), hardware-nonce (bundle.json under the bundle rules of device-lifecycle-capture-check, bound to the nonce), quote-nonce (quote.msg is one TPM quote over the nonce), quote-registers (its digest is the hash of the values in quote.pcrs), quote-key (ak.pub is one public area of a signing key), event-log (a crypto-agile header, then at least one event) and ima-list (at least one entry, each for register 10), each parsed to its end, ek-certificate (its key is the EK of bundle.json), fuses-unchanged (the two fuse readings are byte-equal); host-side, no board, verifies no signature
	@[ -n "$$MBL_CAPTURE" ] || { echo "manifest-evidence-capture-check: set MBL_CAPTURE=<dir>"; exit 2; }
	@python3 -I scripts/manifest-evidence-capture-check.py "$$MBL_CAPTURE"

srk-hash-check: ## Compare the SRK table hash of four public SRK PEMs with an expected-hash file (SRK_EXPECTED=<file> SRK_FILES="<srk0> <srk1> <srk2> <srk3>"; pinned SPSDK; host-side only, no fuse)
	@[ -n "$$SRK_EXPECTED" ] && [ -n "$$SRK_FILES" ] || { echo "srk-hash-check: set SRK_EXPECTED=<file> and SRK_FILES=\"<srk0> <srk1> <srk2> <srk3>\""; exit 2; }
	@scripts/ahab/srk-hash-check.sh "$$SRK_EXPECTED" $$SRK_FILES

## --- The Code Signing Tool (docs/references/README.md) ---

cst-check: ## Prerequisite of any step that needs the CST: CST_PATH names a CST tree
	@scripts/cst-check.sh

## --- The devcontainer image (devcontainer.md §6, ci-standard.md §9) ---

toolchain-image: ## Print the toolchain image tag (by content)
	@echo $(TOOLCHAIN_IMAGE)

it-image: ## Print the integration image tag (by content)
	@echo $(IT_IMAGE)

# A trusted run (CI on any event but a pull request: a push to main, a
# schedule, a dispatch) never trusts a tag the daemon already holds. Pull
# request jobs share the runners' persistent Docker daemon and run their own
# Makefile with Docker access, so a pull request can tag any image with
# main's tag; the same daemon's build cache is just as writable (a committed
# container answers a RUN step's cache lookup). A trusted run therefore uses
# the toolchain image only by the ID scripts/ci-image-cache.sh pulled by
# digest from the registry (TOOLCHAIN_VERIFIED_ID, which that script exports
# to the job), while the daemon holds it, and
# otherwise rebuilds from source with no cache; it always rebuilds the
# integration image that way. Locally, and on a pull request, a tag the
# daemon holds is used as before.
#
# Checking the tag once is not enough: every later `docker create` or
# `docker run` would resolve the tag again, and a pull request's job can move
# it in between. So a trusted build records the image
# ID it settles on, the verified pull's or its own `docker build --iidfile`,
# in TOOLCHAIN_ID_FILE (IT_ID_FILE for the integration image), both in the
# job's RUNNER_TEMP. `make -s toolchain-ref` (`it-ref`) prints that ID on a
# trusted run and the tag otherwise; ci.yml exports it as TOOLCHAIN_IMAGE, so
# every container a trusted job starts names an image ID, never a tag. The
# integration image is built once per run (ci.yml's integration-image job):
# a job that takes it, from the run's artifact under the
# builder's ID or from the registry by digest, gets IT_VERIFIED_ID from
# scripts/ci-image-cache.sh, and `it-ref` prints that ID while the daemon
# holds it.
TRUSTED_RUN := $(if $(filter-out pull_request pull_request_target,$(GITHUB_EVENT_NAME)),1)
TOOLCHAIN_ID_FILE ?= $(if $(RUNNER_TEMP),$(RUNNER_TEMP)/toolchain-image.id)
IT_ID_FILE        ?= $(if $(RUNNER_TEMP),$(RUNNER_TEMP)/it-image.id)
IT_IMAGE_ID       ?=
# Each trusted rebuild moves the integration image's content tag to a new ID
# and leaves the old one dangling. Every integration build carries this
# label, the image's repository (<CI_STACK_PREFIX>it), so
# scripts/reap-stale-ci-stacks.sh finds those IDs and removes the ones
# no lease or stack uses.
IT_REAP_LABEL      = ci.reap.repository=$(firstword $(subst :, ,$(IT_IMAGE)))
# The same for the toolchain image: a trusted run without a
# verified pull rebuilds it with --no-cache under its content tag, and each
# rebuild leaves the previous ID dangling.
TOOLCHAIN_REAP_LABEL = ci.reap.repository=$(firstword $(subst :, ,$(TOOLCHAIN_IMAGE)))
# Each image this Makefile builds is checked before anything can push it: no
# proxy address (APT_PROXY, DEVCACHE_*, GO_BUILD_PROXY), RFC 1918 address or
# .internal/.lan host in its history or config. A proxy reaches a
# build only as a BuildKit secret; test/devcontainer_apt_proxy_test.sh keeps
# every --build-arg and Dockerfile ARG/ENV free of one.
LEAK_CHECK = scripts/image-proxy-leak-check.sh
# The Go module proxy the toolchain's gosec and go-tools stages fetch through;
# ci.yml passes it as a make variable (GO_BUILD_PROXY=<cache>|<public proxy>).
# Empty: Go's default. It reaches the build only as the BuildKit secret
# go_build_proxy, read from the environment (env=GO_BUILD_PROXY, never the
# value on a command line): BuildKit keeps a secret in no layer, history entry
# or image config, where a --build-arg or ENV would record it. Never a
# --build-arg. The integration stage fetches no Go module, so it gets none.
GO_BUILD_PROXY ?=
export GO_BUILD_PROXY
GO_PROXY_SECRET_ARG := --secret id=go_build_proxy,env=GO_BUILD_PROXY
GO_PROXY_SECRET = $(if $(GO_BUILD_PROXY),$(GO_PROXY_SECRET_ARG))
# NEED_ID_FILE <file> <variable>: a trusted run fails when it has nowhere to
# record the image ID.
NEED_ID_FILE = [ -n "$(1)" ] || { echo "$@: a trusted run ($(GITHUB_EVENT_NAME)) records its image ID; set RUNNER_TEMP or $(2)" >&2; exit 1; }
# READ_ID <file>: print the image ID the file holds, or fail naming it.
READ_ID = id=$$(cat "$(1)" 2>/dev/null || true); \
	[[ "$$id" =~ ^sha256:[0-9a-f]{64}$$ ]] || { echo "$@: $(1) holds no image ID; build the image first" >&2; exit 1; }; \
	echo "$$id"

toolchain-ref: ## Print the toolchain image a stage starts: a trusted CI run's recorded image ID, otherwise the tag
	@if [ -n "$(TRUSTED_RUN)" ]; then \
		$(call NEED_ID_FILE,$(TOOLCHAIN_ID_FILE),TOOLCHAIN_ID_FILE); \
		$(call READ_ID,$(TOOLCHAIN_ID_FILE)); \
	else \
		echo $(TOOLCHAIN_IMAGE); \
	fi

it-ref: ## Print the integration image a stage starts: a trusted CI run's verified or recorded image ID, otherwise the tag
	@if [ -n "$(TRUSTED_RUN)" ]; then \
		v=$${IT_VERIFIED_ID:-}; \
		if [[ "$$v" =~ ^sha256:[0-9a-f]{64}$$ ]] && \
			[ "$$(docker image inspect --format '{{.Id}}' "$$v" 2>/dev/null || true)" = "$$v" ]; then \
			echo "$$v"; \
		else \
			$(call NEED_ID_FILE,$(IT_ID_FILE),IT_ID_FILE); \
			$(call READ_ID,$(IT_ID_FILE)); \
		fi; \
	else \
		echo $(IT_IMAGE); \
	fi

docker-build-toolchain: ## Build the toolchain image when the daemon lacks its tag (a trusted CI run: unless verified, recording the ID)
	@if [ -n "$(TRUSTED_RUN)" ]; then \
		$(call NEED_ID_FILE,$(TOOLCHAIN_ID_FILE),TOOLCHAIN_ID_FILE); \
		rm -f "$(TOOLCHAIN_ID_FILE)"; \
		v=$${TOOLCHAIN_VERIFIED_ID:-}; \
		if [[ "$$v" =~ ^sha256:[0-9a-f]{64}$$ ]] && \
			[ "$$(docker image inspect --format '{{.Id}}' "$$v" 2>/dev/null || true)" = "$$v" ]; then \
			echo "docker-build-toolchain: a trusted run uses the image pulled by digest, by its ID ($$v)"; \
			printf '%s\n' "$$v" > "$(TOOLCHAIN_ID_FILE)"; \
		else \
			echo "docker-build-toolchain: a trusted run ($(GITHUB_EVENT_NAME)) rebuilds $(TOOLCHAIN_IMAGE) from source: no verified pull"; \
			docker build --no-cache --iidfile "$(TOOLCHAIN_ID_FILE)" --target toolchain --label "$(TOOLCHAIN_REAP_LABEL)" \
				$(GO_PROXY_SECRET) -t $(TOOLCHAIN_IMAGE) -f $(DOCKERFILE) . && \
			id=$$($(call READ_ID,$(TOOLCHAIN_ID_FILE))) && \
			$(LEAK_CHECK) "$$id"; \
		fi; \
	else \
		docker image inspect $(TOOLCHAIN_IMAGE) >/dev/null 2>&1 || { \
			docker build --target toolchain --label "$(TOOLCHAIN_REAP_LABEL)" $(GO_PROXY_SECRET) \
				-t $(TOOLCHAIN_IMAGE) -f $(DOCKERFILE) . && \
			$(LEAK_CHECK) $(TOOLCHAIN_IMAGE); }; \
	fi

docker-build: docker-build-toolchain docker-build-it ## Build both images, each only when the daemon lacks its tag (a trusted CI run: always, recording the ID)

docker-build-it: ## Build the integration image alone, only when the daemon lacks its tag (a trusted CI run: always from source, recording the ID)
	@if [ -n "$(TRUSTED_RUN)" ]; then \
		$(call NEED_ID_FILE,$(IT_ID_FILE),IT_ID_FILE); \
		rm -f "$(IT_ID_FILE)"; \
		echo "docker-build: a trusted run ($(GITHUB_EVENT_NAME)) rebuilds $(IT_IMAGE) from source"; \
		docker build --no-cache --iidfile "$(IT_ID_FILE)" --target integration --label "$(IT_REAP_LABEL)" \
			--build-arg "APK_INDEX_SUM=$(APK_INDEX_SUM)" -t $(IT_IMAGE) -f $(DOCKERFILE) . && \
		id=$$($(call READ_ID,$(IT_ID_FILE))) && \
		$(LEAK_CHECK) "$$id"; \
	else \
		docker image inspect $(IT_IMAGE) >/dev/null 2>&1 || { \
			docker build --target integration --label "$(IT_REAP_LABEL)" --build-arg "APK_INDEX_SUM=$(APK_INDEX_SUM)" \
				-t $(IT_IMAGE) -f $(DOCKERFILE) . && \
			$(LEAK_CHECK) $(IT_IMAGE); }; \
	fi

# The CST extraction lives outside the checkout (scripts/cst-check.sh), so a
# set CST_PATH is bind-mounted read-only at /cst and named there; unset, it
# stays unset in the container and cst-check fails naming it.
# The mount source is the canonical (pwd -P) path. A CST_PATH inside the
# checkout is refused here, as scripts/cst-check.sh refuses it on the host:
# once remapped to /cst, the container's cst-check can no longer tell.
CST_MOUNT = $(if $(CST_PATH),-v "$$(cd "$$CST_PATH" && pwd -P):/cst:ro" -e CST_PATH=/cst)

sw-image: ## Print the secure-world image tag (by content)
	@echo $(SW_IMAGE)

SW_REAP_LABEL = ci.reap.repository=$(firstword $(subst :, ,$(SW_IMAGE)))
SW_ID_FILE   ?= $(if $(RUNNER_TEMP),$(RUNNER_TEMP)/secure-world-image.id)
# The apt cache the secure-world stage's apt-get goes through; CI
# sets it in the environment from DEVCACHE_APT_PROXY when the cache answers.
# Empty: no proxy. It reaches the build only as the BuildKit secret apt_proxy,
# read from the environment (env=APT_PROXY, never the value on a command
# line), which no layer, history entry or config keeps; never a --build-arg.
APT_PROXY    ?=
export APT_PROXY
SW_APT_SECRET_ARG := --secret id=apt_proxy,env=APT_PROXY
SW_APT_SECRET = $(if $(APT_PROXY),$(SW_APT_SECRET_ARG))

sw-ref: ## Print the secure-world image a stage starts: a trusted CI run's recorded image ID, otherwise the tag
	@if [ -n "$(TRUSTED_RUN)" ]; then \
		$(call NEED_ID_FILE,$(SW_ID_FILE),SW_ID_FILE); \
		$(call READ_ID,$(SW_ID_FILE)); \
	else \
		echo $(SW_IMAGE); \
	fi

docker-build-sw: ## Build the secure-world image (a trusted CI run: always from source, no cache, recording the ID; otherwise only when the daemon lacks its tag)
	@if [ -n "$(TRUSTED_RUN)" ]; then \
		$(call NEED_ID_FILE,$(SW_ID_FILE),SW_ID_FILE); \
		rm -f "$(SW_ID_FILE)"; \
		echo "docker-build-sw: a trusted run ($(GITHUB_EVENT_NAME)) rebuilds $(SW_IMAGE) from source"; \
		docker build --no-cache --iidfile "$(SW_ID_FILE)" --target secure-world --label "$(SW_REAP_LABEL)" \
			$(SW_APT_SECRET) -t $(SW_IMAGE) -f $(DOCKERFILE) . && \
		id=$$($(call READ_ID,$(SW_ID_FILE))) && \
		$(LEAK_CHECK) "$$id"; \
	else \
		docker image inspect $(SW_IMAGE) >/dev/null 2>&1 || { \
			docker build --target secure-world --label "$(SW_REAP_LABEL)" $(SW_APT_SECRET) \
				-t $(SW_IMAGE) -f $(DOCKERFILE) . && \
			$(LEAK_CHECK) $(SW_IMAGE); }; \
	fi

docker-run: docker-build-toolchain ## Run CMD in the toolchain image, the source and a set CST_PATH (read-only) bind-mounted
	@[ -n "$(CMD)" ] || { echo "docker-run: set CMD, for example CMD='make test'"; exit 1; }
	@[ -z "$${CST_PATH:-}" ] || [ -d "$$CST_PATH" ] || { echo "docker-run: CST_PATH=$$CST_PATH is not a directory"; exit 1; }
	@[ -z "$${CST_PATH:-}" ] || { cst=$$(cd "$$CST_PATH" && pwd -P); repo=$$(cd "$(CURDIR)" && pwd -P); \
		case "$$cst/" in "$$repo"/*) echo "docker-run: CST_PATH=$$CST_PATH ($$cst) is inside this checkout; the CST is never read from this tree. Extract it outside the repository."; exit 1;; esac; }
	ref=$$($(MAKE) -s --no-print-directory toolchain-ref TOOLCHAIN_IMAGE=$(TOOLCHAIN_IMAGE)); \
	docker run --rm --user "$$(id -u):$$(id -g)" -e HOME=/tmp $(CST_MOUNT) \
		-v "$(CURDIR):/src" -w /src --ulimit core=0 "$$ref" bash -c '$(CMD)'

.PHONY: okp-chain-test
okp-chain-test: ## Run the key chain from key exchange to import against the host-only enclave double on throwaway keys (pinned SPSDK; sends nothing, no board, no fuse)
	@test/key_chain_test.sh
