#!/usr/bin/env bash
# test/integration/ftpm_capture_test.sh: make ftpm-capture-check end to end, on
# this tree and on a copy of it, against the synthetic capture sets of
# test/fixtures/ftpm-capture/: the good set passes, a bad set fails, and a copy
# whose optee-ftpm recipe moves to another version fails the good set. Host-side
# only: no board, no TPM.
set -uo pipefail

# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

FIX="$ROOT/test/fixtures/ftpm-capture"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/good"
check "make ftpm-capture-check: the good capture passes every check" 0 \
	"PASS tpm-identity:" "PASS firmware-version:" "PASS sha256-bank:" "PASS ek-stable:" \
	"PASS device-node:" "PASS tpm-target:" "PASS pcr-unextended:" "PASS fuses-unchanged:"

# A capture directory outside the tree, holding only the nine captured files.
cap="$TMP_ROOT/capture"
mkdir -p "$cap"
cp "$FIX/good/properties-fixed.txt" "$FIX/good/pcrs.txt" "$FIX/good/ek-before.pub" "$FIX/good/ek-after.pub" \
	"$FIX/good/device.txt" "$FIX/good/units.txt" "$FIX/good/pcr-values.txt" \
	"$FIX/good/fuses-before.txt" "$FIX/good/fuses-after.txt" "$cap/"
run env FTPM_CAPTURE="$cap" make -s -C "$ROOT" ftpm-capture-check
check "make ftpm-capture-check: FTPM_CAPTURE from the environment, outside the tree" 0 "PASS ek-stable:"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/ek-differs"
check "make ftpm-capture-check: an EK that changed across the reboot fails" nonzero "FAIL ek-stable:"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/pcr-extended"
check "make ftpm-capture-check: a PCR of 0 to 16 extended fails" nonzero \
	"PASS tpm-target:" "FAIL pcr-unextended: PCR 0, 7 extended"

run make -s -C "$ROOT" ftpm-capture-check FTPM_CAPTURE="$FIX/fuses-differ"
check "make ftpm-capture-check: a fuse word that changed during the run fails" nonzero \
	"PASS pcr-unextended:" "FAIL fuses-unchanged:"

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
