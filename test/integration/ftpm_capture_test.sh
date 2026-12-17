#!/usr/bin/env bash
# test/integration/ftpm_capture_test.sh: make ftpm-capture-check end to end, on
# this tree and on a copy of it, against the synthetic capture sets of
# test/fixtures/ftpm-capture/: the good set passes, a bad set fails, a copy
# whose optee-ftpm recipe moves to another version fails the good set, and
# nv-protection takes the NV level FTPM_NV selects (reefs by default). Host-side
# only: no board, no TPM.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

FIX="$ROOT/test/fixtures/ftpm-capture"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
check "make ftpm-capture-check: the good capture passes every check" 0 \
	"PASS tpm-identity:" "PASS firmware-version:" "PASS sha256-bank:" "PASS ek-stable:" \
	"PASS device-node:" "PASS tpm-target:" "PASS pcr-unextended:" "PASS fuses-unchanged:" "PASS nv-protection:"

# A capture directory outside the tree, holding only the ten captured files.
cap="$TMP_ROOT/capture"
mkdir -p "$cap"
cp "$FIX/good/properties-fixed.txt" "$FIX/good/pcrs.txt" "$FIX/good/ek-before.pub" "$FIX/good/ek-after.pub" \
	"$FIX/good/device.txt" "$FIX/good/units.txt" "$FIX/good/pcr-values.txt" \
	"$FIX/good/fuses-before.txt" "$FIX/good/fuses-after.txt" "$FIX/good/nv-level.txt" "$cap/"
run env FTPM_CAPTURE="$cap" make -s -C "$ROOT" ftpm-capture-check
check "make ftpm-capture-check: FTPM_CAPTURE from the environment, outside the tree" 0 "PASS ek-stable:" "PASS nv-protection:"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/ek-differs"
check "make ftpm-capture-check: an EK that changed across the reboot fails" nonzero "FAIL ek-stable:"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/pcr-extended"
check "make ftpm-capture-check: a PCR of 0 to 16 extended fails" nonzero \
	"PASS tpm-target:" "FAIL pcr-unextended: PCR 0, 7 extended"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/fuses-differ"
check "make ftpm-capture-check: a fuse word that changed during the run fails" nonzero \
	"PASS pcr-unextended:" "FAIL fuses-unchanged:"

# The NV level: reefs by default, FTPM_NV=rpmb (on the command line or from the
# environment) for an image built with rpmb; the other level fails, a garbled
# level line is UNKNOWN, and a level outside the two is a usage error.
reefs_line='ftpm-nv-level: REE FS, no rollback protection'
rpmb_line='ftpm-nv-level: RPMB'
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/nv-level-rpmb"
check "make ftpm-capture-check: an RPMB image without FTPM_NV fails nv-protection" nonzero \
	"PASS fuses-unchanged:" "FAIL nv-protection: nv-level.txt states the rpmb level ('$rpmb_line'), expected the reefs level"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/nv-level-rpmb" FTPM_NV=rpmb
check "make ftpm-capture-check FTPM_NV=rpmb: an RPMB image passes" 0 \
	"PASS fuses-unchanged:" "PASS nv-protection: nv-level.txt states '$rpmb_line', the rpmb level"
run env FTPM_NV=rpmb FTPM_CAPTURE="$FIX/nv-level-rpmb" make -s -C "$ROOT" ftpm-capture-check
check "make ftpm-capture-check: FTPM_NV=rpmb from the environment" 0 "PASS nv-protection:"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good" FTPM_NV=rpmb
check "make ftpm-capture-check FTPM_NV=rpmb: a REE FS image fails nv-protection" nonzero \
	"FAIL nv-protection: nv-level.txt states the reefs level ('$reefs_line'), expected the rpmb level"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good" FTPM_NV=reefs
check "make ftpm-capture-check FTPM_NV=reefs: the good capture passes" 0 "PASS nv-protection:"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/nv-level-garbled" FTPM_NV=rpmb
check "make ftpm-capture-check: a garbled level line is UNKNOWN" nonzero "UNKNOWN nv-protection:"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good" FTPM_NV=emmc
check "make ftpm-capture-check FTPM_NV=emmc: a usage error" nonzero "--nv needs reefs or rpmb"

# The level file is what the image carries: the tree's generator, run for rpmb
# into the capture outside the tree, passes under FTPM_NV=rpmb.
sh "$ROOT/platform-image/recipes-security/optee/optee-ftpm/ftpm-nv-level" rpmb >"$cap/nv-level.txt"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$cap" FTPM_NV=rpmb
check "make ftpm-capture-check FTPM_NV=rpmb: the generator's rpmb line passes" 0 "PASS nv-protection:"
run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$cap"
check "make ftpm-capture-check: the generator's rpmb line fails without FTPM_NV" nonzero "FAIL nv-protection:"

# The pin is the tree's recipe: a copy of the tree whose recipe moves to another
# version fails the good capture.
repo="$TMP_ROOT/repo"
fixture_repo "$repo"
run make -s -C "$repo" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
check "make ftpm-capture-check: a copy of the tree passes the good capture" 0 "PASS firmware-version:"
git -C "$repo" mv platform-image/recipes-security/optee/optee-ftpm_4.10.0.bb \
	platform-image/recipes-security/optee/optee-ftpm_4.11.0.bb
run make -s -C "$repo" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
check "make ftpm-capture-check: a recipe moved to another version fails the good capture" nonzero \
	"FAIL tpm-identity:" "FAIL firmware-version:"

finish
