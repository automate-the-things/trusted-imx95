#!/usr/bin/env bash
# test/platform_image_recipe_check_test.sh: scripts/platform-image-recipe-check.py
# (docs/platform-image/recipe-check.md) on the real layer and on mutated copies
# of it in a temp dir. Offline; never runs bitbake. Each FAIL case checks the
# FAIL line's text, not only the exit code.
set -u
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"

CHECK=$ROOT/scripts/platform-image-recipe-check.py
SUM=platform-image-recipe-check

# fresh <name>: a copy of the layer (and of scripts/device-lifecycle, which the
# collector recipe takes its script from, and of secure-key-handling/client,
# which the ele_client recipe takes its sources from, and of hsm-self-defence/a55,
# which the hsd-a55 recipe takes its sources from) under $TMP_ROOT/<name>;
# prints the layer's path.
fresh() {
	local d=$TMP_ROOT/$1
	mkdir -p "$d/scripts" "$d/secure-key-handling" "$d/hsm-self-defence"
	cp -R "$ROOT/platform-image" "$d/"
	cp -R "$ROOT/scripts/device-lifecycle" "$d/scripts/"
	cp -R "$ROOT/secure-key-handling/client" "$d/secure-key-handling/"
	cp -R "$ROOT/hsm-self-defence/a55" "$d/hsm-self-defence/"
	printf '%s\n' "$d/platform-image"
}

# edit <file> <from> <to>: replaces every <from> in <file>; fails the suite
# when <from> is not there, so a mutation never silently does nothing.
edit() {
	local c
	c=$(<"$1")
	if [[ $c != *"$2"* ]]; then
		fail "fixture: '$2' not in $1"
		return 1
	fi
	printf '%s\n' "${c//"$2"/"$3"}" >"$1"
}

# drop_line <file> <prefix>: removes the lines that start with <prefix>.
drop_line() {
	local line out=() hit=0
	while IFS= read -r line || [ -n "$line" ]; do
		if [[ $line == "$2"* ]]; then hit=1; continue; fi
		out+=("$line")
	done <"$1"
	if [ "$hit" -eq 0 ]; then
		fail "fixture: no line starting '$2' in $1"
		return 1
	fi
	printf '%s\n' "${out[@]}" >"$1"
}

# line_of <file> <prefix>: the number of the first line starting with <prefix>.
line_of() {
	local line n=0
	while IFS= read -r line || [ -n "$line" ]; do
		n=$((n + 1))
		if [[ $line == "$2"* ]]; then echo "$n"; return 0; fi
	done <"$1"
	return 1
}

# count <substring>: how many lines of the last run's output hold it.
count() {
	local line n=0
	while IFS= read -r line; do
		[[ $line == *"$1"* ]] && n=$((n + 1))
	done <<<"$OUT"
	echo "$n"
}

checker() { run python3 "$CHECK" --layer "$1"; }

# --- the real layer -----------------------------------------------------------

run python3 "$CHECK"
check "real layer passes (default --layer)" 0 "SUMMARY $SUM: PASS"
if [ "$(count "FAIL ")" -eq 0 ]; then pass "real layer: no FAIL line"; else fail "real layer: FAIL lines" "$OUT"; fi
case $OUT in *"SUMMARY $SUM: PASS") pass "real layer: SUMMARY is the last line" ;; *) fail "real layer: SUMMARY is not last" "$OUT" ;; esac

# One PASS line per recipe and check that applies.
want_pass=(
	"local-file recipes-bsp/imx-oei/imx-oei_%.bbappend"
	"licence recipes-bsp/imx-oei/imx-oei_%.bbappend"
	"local-file recipes-bsp/imx-system-manager/imx-system-manager_%.bbappend"
	"licence recipes-bsp/imx-system-manager/imx-system-manager_%.bbappend"
	"local-file recipes-core/device-lifecycle/trusted-imx95-collect-evidence_1.0.bb"
	"licence recipes-core/device-lifecycle/trusted-imx95-collect-evidence_1.0.bb"
	"require recipes-core/images/trusted-imx95-image-debug.bb"
	"require recipes-core/images/trusted-imx95-image.bb"
	"licence recipes-core/systemd/systemd_%.bbappend"
	"local-file recipes-core/systemd-watchdog/systemd-watchdog.bb"
	"licence recipes-core/systemd-watchdog/systemd-watchdog.bb"
	"local-file recipes-kernel/linux/linux-imx_%.bbappend"
	"licence recipes-kernel/linux/linux-imx_%.bbappend"
	"local-file recipes-security/enclave-access/enclave-access.bb"
	"licence recipes-security/enclave-access/enclave-access.bb"
	"local-file recipes-security/ima/trusted-imx95-ima-policy_1.0.bb"
	"licence recipes-security/ima/trusted-imx95-ima-policy_1.0.bb"
	"local-file recipes-security/secure-key-handling/trusted-imx95-ele-client_1.0.bb"
	"licence recipes-security/secure-key-handling/trusted-imx95-ele-client_1.0.bb"
	"git-pin recipes-security/optee/optee-ftpm_4.10.0.bb"
	"licence recipes-security/optee/optee-ftpm_4.10.0.bb"
	"require recipes-security/optee/optee-os-tadevkit_%.bbappend"
	"licence recipes-security/optee/optee-os-tadevkit_%.bbappend"
	"require recipes-security/optee/optee-os_%.bbappend"
	"licence recipes-security/optee/optee-os_%.bbappend"
	"local-file recipes-security/optee/trusted-imx95-tee-nv_1.0.bb"
	"licence recipes-security/optee/trusted-imx95-tee-nv_1.0.bb"
	"local-file recipes-security/xkmsd/xkmsd_git.bb"
	"git-pin recipes-security/xkmsd/xkmsd_git.bb"
	"archive-checksum recipes-security/xkmsd/xkmsd_git.bb"
	"licence recipes-security/xkmsd/xkmsd_git.bb"
	"unused-file recipes-security/optee/trusted-imx95-tee-nv"
)
bad=0
for w in "${want_pass[@]}"; do
	n=$(count "PASS $w: ")
	if [ "$n" -ne 1 ]; then
		fail "real layer: PASS $w" "found $n times, want once"
		bad=1
	fi
done
[ "$bad" -eq 0 ] && pass "real layer: one PASS line per recipe and check (${#want_pass[@]} named)"

# Image recipes that require OE-core's image recipe: INFO, inherited licence.
check "real layer: image licence is INFO (inherited)" 0 \
	"INFO licence recipes-core/images/trusted-imx95-image.bb: sets no SRC_URI and no LICENSE; inherited from recipes-core/images/core-image-minimal.bb" \
	"INFO licence recipes-core/images/trusted-imx95-image-debug.bb: sets no SRC_URI and no LICENSE; inherited from recipes-core/images/core-image-minimal.bb" \
	"INFO require recipes-core/images/trusted-imx95-image.bb: require recipes-core/images/core-image-minimal.bb (" \
	"INFO expand recipes-security/ima/trusted-imx95-ima-policy_1.0.bb: \${COMMON_LICENSE_DIR} in LIC_FILES_CHKSUM"

# linux/files also holds the case-open switch overlay source
# (docs/hsm-self-defence/case-switch.md). The kernel append names it in a plain
# SRC_URI line (only its task is opt-in), so every file there is named: one
# PASS line for the directory and no INFO line for any file in it.
check "real layer: linux/files, the case-switch overlay included, is all named" 0 \
	"PASS unused-file recipes-kernel/linux/files: "
if [ "$(count "PASS unused-file recipes-kernel/linux/files: ")" -eq 1 ]; then
	pass "real layer: one PASS unused-file line for linux/files"
else
	fail "real layer: PASS unused-file line for linux/files, want once" "$OUT"
fi
if [ "$(count "INFO unused-file recipes-kernel/linux/files/")" -eq 0 ]; then
	pass "real layer: no INFO unused-file line in linux/files"
else
	fail "real layer: INFO unused-file line in linux/files" "$OUT"
fi

# --- FAIL cases ------------------------------------------------------------

L=$(fresh no-ima-cfg)
rm "$L/recipes-kernel/linux/files/ima.cfg"
checker "$L"
check "missing files/ima.cfg fails local-file" 1 \
	"FAIL local-file recipes-kernel/linux/linux-imx_%.bbappend: file://ima.cfg (SRC_URI, recipes-kernel/linux/linux-imx_%.bbappend:" \
	") is in none of: recipes-kernel/linux/files" "SUMMARY $SUM: FAIL"

L=$(fresh renamed-bpn)
mv "$L/recipes-security/optee/trusted-imx95-tee-nv" "$L/recipes-security/optee/trusted-imx95-tee-nv-renamed"
checker "$L"
check "renamed \${BPN}/ directory fails local-file" 1 \
	"FAIL local-file recipes-security/optee/trusted-imx95-tee-nv_1.0.bb: file://tee-data-mount (SRC_URI, " \
	"FAIL local-file recipes-security/optee/trusted-imx95-tee-nv_1.0.bb: file://trusted-imx95-tpm.target (SRC_URI, " \
	"is in none of: recipes-security/optee/trusted-imx95-tee-nv-1.0, recipes-security/optee/trusted-imx95-tee-nv, recipes-security/optee/files" \
	"SUMMARY $SUM: FAIL"

L=$(fresh missing-inc)
edit "$L/recipes-security/optee/optee-os_%.bbappend" \
	"require recipes-security/optee/optee-ftpm-flags.inc" "require recipes-security/optee/optee-ftpm-missing.inc"
checker "$L"
check "require of a missing .inc fails" 1 \
	"FAIL require recipes-security/optee/optee-os_%.bbappend: require recipes-security/optee/optee-ftpm-missing.inc (recipes-security/optee/optee-os_%.bbappend:" \
	"resolves neither next to the recipe nor from the layer root" "SUMMARY $SUM: FAIL"

L=$(fresh no-protocol)
edit "$L/recipes-security/optee/optee-ftpm_4.10.0.bb" "optee_ftpm.git;protocol=https;" "optee_ftpm.git;"
checker "$L"
check "git entry without protocol=https fails git-pin" 1 \
	"FAIL git-pin recipes-security/optee/optee-ftpm_4.10.0.bb: git://github.com/OP-TEE/optee_ftpm.git (recipes-security/optee/optee-ftpm_4.10.0.bb:" \
	") has no protocol=, want protocol=https" "SUMMARY $SUM: FAIL"

L=$(fresh autorev)
f=$L/recipes-security/optee/optee-ftpm_4.10.0.bb
c=$(<"$f")
if [[ $c =~ SRCREV_ftpm\ =\ \"([0-9a-f]{40})\" ]]; then
	edit "$f" "SRCREV_ftpm = \"${BASH_REMATCH[1]}\"" "SRCREV_ftpm = \"\${AUTOREV}\""
	checker "$L"
	check "SRCREV_ftpm = \${AUTOREV} fails git-pin" 1 \
		"FAIL git-pin recipes-security/optee/optee-ftpm_4.10.0.bb: AUTOREV at recipes-security/optee/optee-ftpm_4.10.0.bb:$(line_of "$f" SRCREV_ftpm) (SRCREV_ftpm): an unpinned revision" \
		": SRCREV_ftpm = \"\${AUTOREV}\" (" "is not 40 lowercase hex digits" "SUMMARY $SUM: FAIL"
else
	fail "fixture: no 40-hex SRCREV_ftpm in optee-ftpm_4.10.0.bb"
fi

L=$(fresh short-srcrev)
f=$L/recipes-security/xkmsd/xkmsd_git.bb
c=$(<"$f")
if [[ $c =~ SRCREV\ =\ \"([0-9a-f]{40})\" ]]; then
	rev=${BASH_REMATCH[1]}
	edit "$f" "SRCREV = \"$rev\"" "SRCREV = \"${rev:0:39}\""
	checker "$L"
	check "39-digit xkmsd SRCREV fails git-pin" 1 \
		"FAIL git-pin recipes-security/xkmsd/xkmsd_git.bb: git://github.com/jeremyhahn/go-xkms (recipes-security/xkmsd/xkmsd_git.bb:" \
		"): SRCREV = \"${rev:0:39}\" (recipes-security/xkmsd/xkmsd_git.bb:$(line_of "$f" 'SRCREV =')) is not 40 lowercase hex digits" \
		"SUMMARY $SUM: FAIL"
else
	fail "fixture: no 40-hex SRCREV in xkmsd_git.bb"
fi

# The fetcher takes a rev= URL parameter in place of SRCREV: a pinned SRCREV
# beside ;rev=master would fetch a moving branch.
FT=recipes-security/optee/optee-ftpm_4.10.0.bb
L=$(fresh rev-master)
edit "$L/$FT" "optee_ftpm.git;protocol=https;" "optee_ftpm.git;protocol=https;rev=master;"
checker "$L"
check "a pinned SRCREV_ftpm with ;rev=master in the fTPM git entry fails git-pin" 1 \
	"FAIL git-pin $FT: git://github.com/OP-TEE/optee_ftpm.git ($FT:" \
	") has rev=master, which the fetcher takes in place of SRCREV_ftpm: not 40 lowercase hex digits" \
	"SUMMARY $SUM: FAIL"
[[ $OUT == *"PASS git-pin $FT"* ]] && fail "rev=master: git-pin passed" "$OUT"

c=$(<"$L/$FT")
if [[ $c =~ SRCREV_ftpm\ =\ \"([0-9a-f]{40})\" ]]; then
	ftrev=${BASH_REMATCH[1]}
	otherrev=$(printf '%040d' 0 | tr 0 b)
	L=$(fresh rev-other)
	edit "$L/$FT" "optee_ftpm.git;protocol=https;" "optee_ftpm.git;protocol=https;rev=$otherrev;"
	checker "$L"
	check "a 40-hex ;rev= that differs from SRCREV_ftpm fails git-pin" 1 \
		"FAIL git-pin $FT: git://github.com/OP-TEE/optee_ftpm.git ($FT:" \
		") has rev=$otherrev, which differs from SRCREV_ftpm = \"$ftrev\" ($FT:$(line_of "$L/$FT" SRCREV_ftpm))" \
		"SUMMARY $SUM: FAIL"

	L=$(fresh rev-same)
	edit "$L/$FT" "optee_ftpm.git;protocol=https;" "optee_ftpm.git;protocol=https;rev=$ftrev;"
	checker "$L"
	check "a ;rev= equal to the pinned SRCREV_ftpm passes git-pin" 0 "PASS git-pin $FT: " "SUMMARY $SUM: PASS"

	L=$(fresh tag-no-srcrev)
	edit "$L/$FT" "optee_ftpm.git;protocol=https;" "optee_ftpm.git;protocol=https;tag=v1;"
	edit "$L/$FT" "SRCREV_ftpm = \"$ftrev\"" "# no pin"
	checker "$L"
	check "a ;tag= with no SRCREV_ftpm fails git-pin" 1 \
		"FAIL git-pin $FT: git://github.com/OP-TEE/optee_ftpm.git ($FT:" \
		"): SRCREV_ftpm is not set in the recipe" "SUMMARY $SUM: FAIL"
else
	fail "fixture: no 40-hex SRCREV_ftpm in optee-ftpm_4.10.0.bb"
fi

L=$(fresh no-sha256)
drop_line "$L/recipes-security/xkmsd/xkmsd_git.bb" "SRC_URI[go.sha256sum]"
checker "$L"
check "go archive without sha256sum fails archive-checksum" 1 \
	"FAIL archive-checksum recipes-security/xkmsd/xkmsd_git.bb: https://go.dev/dl/go" \
	") has no SRC_URI[go.sha256sum]" "SUMMARY $SUM: FAIL"

# --- BitBake operator semantics ----------------------------------------------

IMA=recipes-security/ima/trusted-imx95-ima-policy_1.0.bb
SUM64=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef

# := expands at once: a later FETCH_URL does not change SRC_URI.
L=$(fresh immediate)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'FETCH_URL = "http://example.org/source.tar.gz"' 'SRC_URI := "${FETCH_URL}"' \
	'FETCH_URL = "https://example.org/source.tar.gz"' "SRC_URI[sha256sum] = \"$SUM64\"" >>"$L/$IMA"
checker "$L"
check "SRC_URI := keeps the value at assignment (http) and fails" 1 \
	"FAIL archive-checksum $IMA: http://example.org/source.tar.gz (" ") is http://, want https://" "SUMMARY $SUM: FAIL"
# = expands late: the same lines with = check the later https URL.
L=$(fresh deferred)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'FETCH_URL = "http://example.org/source.tar.gz"' 'SRC_URI = "${FETCH_URL}"' \
	'FETCH_URL = "https://example.org/source.tar.gz"' "SRC_URI[sha256sum] = \"$SUM64\"" >>"$L/$IMA"
checker "$L"
check "SRC_URI = expands the later value (https) and passes" 0 \
	"PASS archive-checksum $IMA: 1 https:// archive with a sha256sum" "SUMMARY $SUM: PASS"

# SRC_URI pieces are joined before they are split: no separator, one entry.
L=$(fresh no-separator)
printf '%s\n' 'SRC_URI:append = "file://ima-policy"' >>"$L/$IMA"
checker "$L"
check "SRC_URI:append with no leading space runs into the entry before it" 1 \
	"FAIL local-file $IMA: file://ima-policyfile://ima-policy (SRC_URI, $IMA:" "SUMMARY $SUM: FAIL"

# FILESEXTRAPATHS pieces likewise: a prepend with no ':' fuses two directories.
L=$(fresh fep-no-colon)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'FILESEXTRAPATHS:prepend := "${THISDIR}/extra"' >>"$L/recipes-kernel/linux/linux-imx_%.bbappend"
checker "$L"
check "FILESEXTRAPATHS:prepend with no ':' loses the files directory" 1 \
	"FAIL local-file recipes-kernel/linux/linux-imx_%.bbappend: file://ima.cfg (SRC_URI, " "SUMMARY $SUM: FAIL"

# Flag operators: ?= does not replace a flag already set, even to "".
XK=recipes-security/xkmsd/xkmsd_git.bb
L=$(fresh flag-weak)
edit "$L/$XK" 'SRC_URI[go.sha256sum] = "' 'SRC_URI[go.sha256sum] = ""
SRC_URI[go.sha256sum] ?= "'
checker "$L"
check "SRC_URI[go.sha256sum] ?= after = \"\" stays empty and fails" 1 \
	"FAIL archive-checksum $XK: SRC_URI[go.sha256sum] ($XK:" ") is not 64 lowercase hex digits" "SUMMARY $SUM: FAIL"
L=$(fresh flag-append)
printf '%s\n' 'SRC_URI[go.sha256sum] .= "0"' >>"$L/$XK"
checker "$L"
check "SRC_URI[go.sha256sum] .= joins the digest and fails" 1 \
	"FAIL archive-checksum $XK: SRC_URI[go.sha256sum] ($XK:" ") is not 64 lowercase hex digits" "SUMMARY $SUM: FAIL"
L=$(fresh flag-noop)
printf '%s\n' 'SRC_URI[go.sha256sum] ?= ""' >>"$L/$XK"
checker "$L"
check "SRC_URI[go.sha256sum] ?= after a set digest changes nothing" 0 \
	"PASS archive-checksum $XK: " "SUMMARY $SUM: PASS"

# unset is applied as BitBake applies it: a removed flag or variable is gone.
L=$(fresh flag-unset)
printf '%s\n' 'unset SRC_URI[go.sha256sum]' >>"$L/$XK"
checker "$L"
check "unset SRC_URI[go.sha256sum] removes the digest and fails" 1 \
	"FAIL archive-checksum $XK: https://go.dev/dl/go" ") has no SRC_URI[go.sha256sum]" "SUMMARY $SUM: FAIL"
L=$(fresh flag-unset-reset)
printf '%s\n' 'unset SRC_URI[go.sha256sum]' "SRC_URI[go.sha256sum] = \"$SUM64\"" >>"$L/$XK"
checker "$L"
check "a digest set again after its unset passes" 0 "PASS archive-checksum $XK: " "SUMMARY $SUM: PASS"
L=$(fresh var-unset)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' "GO_SUM = \"$SUM64\"" 'SRC_URI[go.sha256sum] = "${GO_SUM}"' 'unset GO_SUM' >>"$L/$XK"
checker "$L"
check "unset of a variable the digest expands leaves it unexpanded and fails" 1 \
	"FAIL archive-checksum $XK: SRC_URI[go.sha256sum] ($XK:" ") is not 64 lowercase hex digits" "SUMMARY $SUM: FAIL"
# The file-name defaults (PV here, through BP) go with an unset too.
L=$(fresh bp-dir)
mkdir "$L/recipes-security/ima/trusted-imx95-ima-policy-1.0"
printf 'x\n' >"$L/recipes-security/ima/trusted-imx95-ima-policy-1.0/bp-only"
printf '%s\n' 'SRC_URI += "file://bp-only"' >>"$L/$IMA"
checker "$L"
check "a file:// entry in the \${BP} directory is found" 0 "PASS local-file $IMA: 2 file:// entries" "SUMMARY $SUM: PASS"
L=$(fresh bp-unset-pv)
mkdir "$L/recipes-security/ima/trusted-imx95-ima-policy-1.0"
printf 'x\n' >"$L/recipes-security/ima/trusted-imx95-ima-policy-1.0/bp-only"
printf '%s\n' 'SRC_URI += "file://bp-only"' 'unset PV' >>"$L/$IMA"
checker "$L"
check "unset PV drops the file-name default: the \${BP} directory is not searched" 1 \
	"FAIL local-file $IMA: file://bp-only (SRC_URI, $IMA:" "SUMMARY $SUM: FAIL"

L=$(fresh http)
edit "$L/recipes-security/xkmsd/xkmsd_git.bb" "https://go.dev/dl/" "http://go.dev/dl/"
checker "$L"
check "http:// entry fails archive-checksum" 1 \
	"FAIL archive-checksum recipes-security/xkmsd/xkmsd_git.bb: http://go.dev/dl/go" \
	") is http://, want https://" "SUMMARY $SUM: FAIL"

L=$(fresh no-lic-chksum)
drop_line "$L/recipes-security/ima/trusted-imx95-ima-policy_1.0.bb" "LIC_FILES_CHKSUM"
checker "$L"
check "AGPL-3.0-only recipe without LIC_FILES_CHKSUM fails licence" 1 \
	"FAIL licence recipes-security/ima/trusted-imx95-ima-policy_1.0.bb: LICENSE = \"AGPL-3.0-only\" (recipes-security/ima/trusted-imx95-ima-policy_1.0.bb:" \
	") but no LIC_FILES_CHKSUM" "SUMMARY $SUM: FAIL"

L=$(fresh append-licence)
printf 'LICENSE = "MIT"\n' >>"$L/recipes-core/systemd/systemd_%.bbappend"
checker "$L"
check "bbappend setting LICENSE fails licence" 1 \
	"FAIL licence recipes-core/systemd/systemd_%.bbappend: the bbappend changes LICENSE (recipes-core/systemd/systemd_%.bbappend:" \
	"SUMMARY $SUM: FAIL"

# --- INFO, still PASS ------------------------------------------------------

L=$(fresh unused)
printf 'CONFIG_EXAMPLE=y\n' >"$L/recipes-kernel/linux/files/extra.cfg"
checker "$L"
check "unreferenced file in linux/files is INFO and still PASS" 0 \
	"INFO unused-file recipes-kernel/linux/files/extra.cfg: no SRC_URI in the layer names it" \
	"SUMMARY $SUM: PASS"
if [ "$(count "PASS unused-file recipes-kernel/linux/files: ")" -eq 0 ]; then
	pass "unused file: no PASS line for its directory"
else
	fail "unused file: PASS line for its directory" "$OUT"
fi

# --- input it cannot read: exit 2 ----------------------------------------------

L=$(fresh inline-python)
f=$L/recipes-security/ima/trusted-imx95-ima-policy_1.0.bb
edit "$f" 'SRC_URI = "file://ima-policy"' "SRC_URI = \"file://\${@'ima-policy'}\""
checker "$L"
check "inline python in SRC_URI exits 2 naming the line" 2 \
	"cannot read recipes-security/ima/trusted-imx95-ima-policy_1.0.bb:$(line_of "$f" 'SRC_URI =')" \
	"inline python \${@...} in SRC_URI"
if [[ $OUT != *SUMMARY* ]]; then pass "inline python: no SUMMARY line"; else fail "inline python: SUMMARY printed" "$OUT"; fi

L=$(fresh src-uri-remove)
f=$L/recipes-kernel/linux/linux-imx_%.bbappend
printf 'SRC_URI:remove = "file://ftpm.cfg"\n' >>"$f"
checker "$L"
check "SRC_URI:remove exits 2 naming the line" 2 \
	"cannot read recipes-kernel/linux/linux-imx_%.bbappend:$(line_of "$f" 'SRC_URI:remove')"

L=$(fresh unset-override)
printf '%s\n' 'unset SRCREV:pn-xkmsd' >>"$L/$XK"
checker "$L"
check "unset of an override exits 2 naming the line" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'unset SRCREV'): unset SRCREV:pn-xkmsd: the check cannot tell what it removes"
L=$(fresh unset-indirect)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'unset ${SUMVAR}' >>"$L/$XK"
checker "$L"
check "unset of a \${...} name exits 2" 2 "cannot read $XK:" "the check cannot tell what it removes"
L=$(fresh unset-strict)
printf '%s\n' 'unset SRCREV' >>"$L/$XK"
checker "$L"
check "unset of a variable a rule reads exits 2" 2 "cannot read $XK:" "unset SRCREV"
L=$(fresh flag-override)
printf '%s\n' 'SRC_URI:pn-xkmsd[go.sha256sum] = ""' >>"$L/$XK"
checker "$L"
check "a SRC_URI flag set on an override exits 2" 2 "cannot read $XK:" "the check reads no flag of an override"
L=$(fresh indirect-name)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'SUMVAR = "SRC_URI"' '${SUMVAR}[go.sha256sum] = ""' >>"$L/$XK"
checker "$L"
check "an assignment to a \${...} name exits 2" 2 "cannot read $XK:" "the check cannot tell which variable"

# An override of a variable that a checked value expands: BitBake applies it,
# so the check cannot read the value and exits 2 naming the override's line.
c=$(<"$ROOT/platform-image/$XK")
if [[ $c =~ SRCREV\ =\ \"([0-9a-f]{40})\" ]]; then
	rev=${BASH_REMATCH[1]}
	# The plain helper is read: a pin behind ${PIN} passes.
	L=$(fresh helper-plain)
	edit "$L/$XK" "SRCREV = \"$rev\"" "PIN = \"$rev\"
SRCREV = \"\${PIN}\""
	checker "$L"
	check "SRCREV through a plain helper variable passes git-pin" 0 "PASS git-pin $XK: " "SUMMARY $SUM: PASS"
	# :append without a condition is read too.
	L=$(fresh helper-append)
	edit "$L/$XK" "SRCREV = \"$rev\"" "PIN = \"${rev:0:39}\"
PIN:append = \"${rev:39}\"
SRCREV = \"\${PIN}\""
	checker "$L"
	check "a helper variable's plain :append is joined and passes git-pin" 0 "PASS git-pin $XK: " "SUMMARY $SUM: PASS"
	# The reviewed case: a conditional override moves xkmsd to the main branch.
	L=$(fresh helper-override-srcrev)
	edit "$L/$XK" "SRCREV = \"$rev\"" "PIN = \"$rev\"
PIN:pn-xkmsd = \"main\"
SRCREV = \"\${PIN}\""
	checker "$L"
	check "an override of a helper variable that SRCREV expands exits 2" 2 \
		"cannot read $XK:$(line_of "$L/$XK" 'PIN:pn-xkmsd'): PIN:pn-xkmsd: PIN reaches SRCREV (at $XK:" \
		"the check reads no override or :remove of it"
	if [[ $OUT != *"PASS git-pin"* && $OUT != *SUMMARY* ]]; then
		pass "helper override: no PASS and no SUMMARY line"
	else
		fail "helper override: PASS or SUMMARY printed" "$OUT"
	fi
	# Two helpers deep.
	L=$(fresh helper-override-nested)
	edit "$L/$XK" "SRCREV = \"$rev\"" "PIN_BASE = \"$rev\"
PIN_BASE:pn-xkmsd = \"main\"
PIN = \"\${PIN_BASE}\"
SRCREV = \"\${PIN}\""
	checker "$L"
	check "an override two helpers below SRCREV exits 2" 2 \
		"cannot read $XK:$(line_of "$L/$XK" 'PIN_BASE:pn-xkmsd'): PIN_BASE:pn-xkmsd: PIN_BASE reaches SRCREV"
	# := expands the helper at once, with its override applied.
	L=$(fresh helper-override-immediate)
	edit "$L/$XK" "SRCREV = \"$rev\"" "PIN = \"$rev\"
PIN:pn-xkmsd = \"main\"
SRCREV := \"\${PIN}\""
	checker "$L"
	check "SRCREV := of a helper with an override exits 2" 2 \
		"cannot read $XK:$(line_of "$L/$XK" 'PIN:pn-xkmsd'): PIN:pn-xkmsd: PIN reaches SRCREV"
	# An :append under a condition is a conditional override as well.
	L=$(fresh helper-conditional-append)
	edit "$L/$XK" "SRCREV = \"$rev\"" "PIN = \"$rev\"
PIN:append:pn-xkmsd = \"0\"
SRCREV = \"\${PIN}\""
	checker "$L"
	check "a conditional :append of a helper that SRCREV expands exits 2" 2 \
		"cannot read $XK:$(line_of "$L/$XK" 'PIN:append:pn-xkmsd'): PIN:append:pn-xkmsd: PIN reaches SRCREV"
	# BitBake reads SRCREV_default before SRCREV for an entry without name=.
	L=$(fresh srcrev-default)
	printf '%s\n' 'SRCREV_default = "main"' >>"$L/$XK"
	checker "$L"
	check "SRCREV_default = main beside a pinned SRCREV fails git-pin" 1 \
		"FAIL git-pin $XK: git://github.com/jeremyhahn/go-xkms ($XK:" \
		"): SRCREV_default = \"main\" ($XK:$(line_of "$L/$XK" 'SRCREV_default')) is not 40 lowercase hex digits" \
		"SUMMARY $SUM: FAIL"
	L=$(fresh srcrev-default-pinned)
	printf '%s\n' "SRCREV_default = \"$rev\"" >>"$L/$XK"
	checker "$L"
	check "SRCREV_default pinned beside a pinned SRCREV passes git-pin" 0 "PASS git-pin $XK: " "SUMMARY $SUM: PASS"
else
	fail "fixture: no 40-hex SRCREV in xkmsd_git.bb"
fi

# Each require or include is evaluated where it stands, a repeated one again.
HEXPIN=$(printf '%040d' 0 | tr 0 a)
XKD=recipes-security/xkmsd
L=$(fresh include-twice)
printf '%s\n' 'SRCREV = "main"' >"$L/$XKD/xkmsd-moving.inc"
printf '%s\n' 'require xkmsd-moving.inc' "SRCREV = \"$HEXPIN\"" 'require xkmsd-moving.inc' >>"$L/$XK"
checker "$L"
check "a require repeated after a pinned SRCREV is read again and its SRCREV = main fails git-pin" 1 \
	"FAIL git-pin $XK: git://github.com/jeremyhahn/go-xkms ($XK:" \
	"): SRCREV = \"main\" ($XKD/xkmsd-moving.inc:1) is not 40 lowercase hex digits" "SUMMARY $SUM: FAIL"
L=$(fresh include-twice-pinned)
printf '%s\n' "SRCREV = \"$HEXPIN\"" >"$L/$XKD/xkmsd-pinned.inc"
printf '%s\n' 'SRCREV = "main"' 'include xkmsd-pinned.inc' 'include xkmsd-pinned.inc' >>"$L/$XK"
checker "$L"
check "an include repeated after SRCREV = main sets the pin again and passes" 0 "PASS git-pin $XK: " "SUMMARY $SUM: PASS"
L=$(fresh include-self)
printf '%s\n' 'require xkmsd-self.inc' >"$L/$XKD/xkmsd-self.inc"
printf '%s\n' 'require xkmsd-self.inc' >>"$L/$XK"
checker "$L"
check "a file that requires itself exits 2" 2 \
	"cannot read $XKD/xkmsd-self.inc:1: $XKD/xkmsd-self.inc includes itself (an include loop)"
L=$(fresh include-cycle)
printf '%s\n' 'include xkmsd-b.inc' >"$L/$XKD/xkmsd-a.inc"
printf '%s\n' 'include xkmsd-a.inc' >"$L/$XKD/xkmsd-b.inc"
printf '%s\n' 'include xkmsd-a.inc' >>"$L/$XK"
checker "$L"
check "two files that include each other exit 2" 2 \
	"cannot read $XKD/xkmsd-b.inc:1: $XKD/xkmsd-a.inc includes itself (an include loop)"
L=$(fresh include-many)
for n in 0 1 2 3 4 5 6 7 8 9; do
	printf 'include xkmsd-n%d.inc\ninclude xkmsd-n%d.inc\n' $((n + 1)) $((n + 1)) >"$L/$XKD/xkmsd-n$n.inc"
done
: >"$L/$XKD/xkmsd-n10.inc"
printf '%s\n' 'include xkmsd-n0.inc' >>"$L/$XK"
checker "$L"
check "more require/include loads than the check reads exits 2" 2 \
	"cannot read $XKD/" "more than 512 require/include loads in all; the check reads no more"

# Python helpers: a def any python in the recipe may call gets the checks a
# python function gets; python whose effect cannot be established stops the
# check, never passes.
L=$(fresh py-def-srcrev)
printf '%s\n' "SRCREV = \"$HEXPIN\"" 'def select_revision(d):' "    d.setVar('SRCREV', 'main')" '' \
	'python () {' '    select_revision(d)' '}' >>"$L/$XK"
checker "$L"
check "a def that sets SRCREV = main, called from anonymous python after a pinned SRCREV, exits 2: git-pin never passes" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'def select_revision'): python def select_revision names SRCREV; the check cannot read what it does"
[[ $OUT == *"PASS git-pin"* ]] && fail "a def that sets SRCREV: git-pin passed" "$OUT"
L=$(fresh py-def-helper-var)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' "PIN = \"$HEXPIN\"" 'SRCREV = "${PIN}"' 'def pick(d):' "    d.setVar('PIN', 'main')" '' \
	'python () {' '    pick(d)' '}' >>"$L/$XK"
checker "$L"
check "a def that sets a helper variable SRCREV expands exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'def pick'): python def pick changes PIN, which reaches SRCREV (at $XK:" \
	"the check runs no python"
L=$(fresh py-anon-helper-var)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' "PIN = \"$HEXPIN\"" 'SRCREV = "${PIN}"' 'python () {' "    d.setVar('PIN', 'main')" '}' >>"$L/$XK"
checker "$L"
check "anonymous python that sets a helper variable SRCREV expands exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'python () {'): python function () changes PIN, which reaches SRCREV"
L=$(fresh py-def-computed-name)
printf '%s\n' 'def pick(d):' "    d.setVar('SRC' + 'REV', 'main')" '' 'python () {' '    pick(d)' '}' >>"$L/$XK"
checker "$L"
check "a def that sets a variable by a computed name exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'def pick'): python def pick calls setVar on a variable the check cannot name"
L=$(fresh py-def-getattr)
printf '%s\n' 'def pick(d):' "    getattr(d, 'set' + 'Var')('SRC' + 'REV', 'main')" '' 'python () {' '    pick(d)' '}' >>"$L/$XK"
checker "$L"
check "a def that reaches the data through getattr exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'def pick'): python def pick uses getattr; the check cannot tell what it reaches"
L=$(fresh py-layer-lib)
mkdir -p "$L/lib"
: >"$L/lib/revpick.py"
printf '%s\n' 'python () {' '    import revpick' '    revpick.pick(d)' '}' >>"$L/$XK"
checker "$L"
check "anonymous python importing a module from the layer's lib/ exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'python () {'): python function () imports revpick from the layer's lib/"
L=$(fresh py-addpylib)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'addpylib ${LAYERDIR}/lib revpick' >>"$L/conf/layer.conf"
checker "$L"
check "addpylib in layer.conf exits 2" 2 "cannot read conf/layer.conf:" "addpylib: the check reads no python library"
L=$(fresh py-inline-helper-var)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' "PIN = \"$HEXPIN\"" 'SRCREV = "${PIN}"' "EXTRA_X = \"\${@d.setVar('PIN', 'main') or ''}\"" >>"$L/$XK"
checker "$L"
check "inline python in an unread variable that sets a helper SRCREV expands exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'EXTRA_X'): inline python in EXTRA_X changes PIN, which reaches SRCREV"
L=$(fresh py-def-unrelated)
printf '%s\n' 'def add_dep(d):' "    d.appendVar('DEPENDS', ' zlib')" '' 'python () {' '    add_dep(d)' '}' >>"$L/$XK"
checker "$L"
check "a def that appends to a variable no checked value reaches still passes" 0 "PASS git-pin $XK: " "SUMMARY $SUM: PASS"

# The same through SRC_URI: an override hides an http:// URL behind a helper.
L=$(fresh helper-override-url)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'FETCH_URL = "https://example.org/source.tar.gz"' \
	'FETCH_URL:pn-trusted-imx95-ima-policy = "http://example.org/source.tar.gz"' \
	'SRC_URI = "${FETCH_URL}"' "SRC_URI[sha256sum] = \"$SUM64\"" >>"$L/$IMA"
checker "$L"
check "an override of a helper variable that SRC_URI expands exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'FETCH_URL:pn-'): FETCH_URL:pn-trusted-imx95-ima-policy: FETCH_URL reaches SRC_URI"
# ... and a protocol= parameter behind a helper.
L=$(fresh helper-override-protocol)
edit "$L/$XK" "protocol=https" "protocol=\${GIT_PROTO}"
printf '%s\n' 'GIT_PROTO = "https"' 'GIT_PROTO:pn-xkmsd = "http"' >>"$L/$XK"
checker "$L"
check "an override of a helper in a git protocol= parameter exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'GIT_PROTO:pn-xkmsd'): GIT_PROTO:pn-xkmsd: GIT_PROTO reaches SRC_URI"
# ... and an archive digest behind a helper with an :remove.
L=$(fresh helper-remove-digest)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' "GO_SUM = \"$SUM64\"" "GO_SUM:remove = \"$SUM64\"" 'SRC_URI[go.sha256sum] = "${GO_SUM}"' >>"$L/$XK"
checker "$L"
check "an :remove of a helper that a digest expands exits 2" 2 \
	"cannot read $XK:$(line_of "$L/$XK" 'GO_SUM:remove'): GO_SUM:remove: GO_SUM reaches SRC_URI[go.sha256sum]"
# ... and the file-name defaults, here PV reached through \${BP}.
L=$(fresh helper-override-pv)
mkdir "$L/recipes-security/ima/trusted-imx95-ima-policy-1.0"
printf 'x\n' >"$L/recipes-security/ima/trusted-imx95-ima-policy-1.0/bp-only"
printf '%s\n' 'SRC_URI += "file://bp-only"' 'PV:pn-trusted-imx95-ima-policy = "2.0"' >>"$L/$IMA"
checker "$L"
check "an override of PV, which the \${BP} search directory expands, exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'PV:pn-'): PV:pn-trusted-imx95-ima-policy: PV reaches the FILESPATH base \${BP}"
# ... and a require path behind a helper.
L=$(fresh helper-override-require)
f=$L/recipes-security/optee/optee-os_%.bbappend
edit "$f" "require recipes-security/optee/optee-ftpm-flags.inc" "FLAGS_INC = \"recipes-security/optee/optee-ftpm-flags.inc\"
FLAGS_INC:pn-optee-os = \"recipes-security/optee/elsewhere.inc\"
require \${FLAGS_INC}"
checker "$L"
check "an override of a helper in a require path exits 2" 2 \
	"cannot read recipes-security/optee/optee-os_%.bbappend:$(line_of "$f" 'FLAGS_INC:pn-optee-os'): FLAGS_INC:pn-optee-os: FLAGS_INC reaches the require path"

# A conditional LICENSE or LIC_FILES_CHKSUM replaces the value the licence
# rule reads: exit 2, not an INFO line.
L=$(fresh licence-override)
printf '%s\n' 'LICENSE:class-target = "CLOSED"' >>"$L/$IMA"
checker "$L"
check "a conditional override of LICENSE exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'LICENSE:class-target'): LICENSE:class-target: the check reads no override or :remove of LICENSE"
L=$(fresh licence-chksum-remove)
printf '%s\n' 'LIC_FILES_CHKSUM:remove = "x"' >>"$L/$IMA"
checker "$L"
check "an :remove of LIC_FILES_CHKSUM exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'LIC_FILES_CHKSUM:remove'): LIC_FILES_CHKSUM:remove: the check reads no override"

# A recipe's own FILESPATH: bitbake searches it, the check would not.
L=$(fresh filespath-set)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'FILESPATH = "${THISDIR}/elsewhere"' >>"$L/$IMA"
checker "$L"
check "a recipe that sets FILESPATH exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'FILESPATH'): FILESPATH: the check searches OE-core's default bases"
L=$(fresh filespath-unset)
printf '%s\n' 'unset FILESPATH' >>"$L/$IMA"
checker "$L"
check "a recipe that unsets FILESPATH exits 2" 2 "cannot read $IMA:$(line_of "$L/$IMA" 'unset FILESPATH'): unset FILESPATH"

# A class held in this layer, or one named by \${...}: the check reads no class.
L=$(fresh inherit-layer-class)
mkdir "$L/classes"
printf '%s\n' 'SRC_URI += "http://example.org/x.tar.gz"' >"$L/classes/fetch-more.bbclass"
printf '%s\n' 'inherit fetch-more' >>"$L/$IMA"
checker "$L"
check "inherit of a class held in this layer exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'inherit fetch-more'): inherit fetch-more: classes/fetch-more.bbclass is in this layer"
L=$(fresh inherit-indirect)
# shellcheck disable=SC2016 # bitbake variables, literal
printf '%s\n' 'inherit_defer ${EXTRA_CLASS}' >>"$L/$IMA"
checker "$L"
check "inherit of a \${...} class name exits 2" 2 \
	"cannot read $IMA:$(line_of "$L/$IMA" 'inherit_defer'): inherit \${EXTRA_CLASS}: the check cannot tell which class"

L=$(fresh no-layer-conf)
rm "$L/conf/layer.conf"
checker "$L"
check "layer without conf/layer.conf exits 2" 2 "no conf/layer.conf"

# --- the hardware watchdog (issue #204) ------------------------------------------

# wdog_conf <conf> <image recipe>: prints one line per fault of the systemd
# watchdog drop-in and of the image that installs it; returns 1 on any.
wdog_conf() {
	local conf=$1 image=$2 line key val rc=0 rt='' rb=''
	[ -f "$conf" ] || { echo "missing drop-in: $conf"; return 1; }
	while IFS= read -r line || [ -n "$line" ]; do
		case $line in RuntimeWatchdogSec=* | RebootWatchdogSec=*) ;; *) continue ;; esac
		key=${line%%=*} val=${line#*=}
		case $val in '' | off | 0 | 0s | 0ms | 0min) echo "$key is off: '$val'"; rc=1 ;; esac
		[ "$key" = RuntimeWatchdogSec ] && rt=$val
		[ "$key" = RebootWatchdogSec ] && rb=$val
	done <"$conf"
	[ -n "$rt" ] || { echo "no RuntimeWatchdogSec"; rc=1; }
	[ -n "$rb" ] || { echo "no RebootWatchdogSec"; rc=1; }
	line=''
	while IFS= read -r l || [ -n "$l" ]; do
		case $l in 'IMAGE_INSTALL:append = '*' systemd-watchdog'*) line=1 ;; esac
	done <"$image"
	[ -n "$line" ] || { echo "the image does not install systemd-watchdog"; rc=1; }
	return "$rc"
}
WD=$ROOT/platform-image/recipes-core/systemd-watchdog
WIMG=$ROOT/platform-image/recipes-core/images/trusted-imx95-image.bb
if [ -f "$WD/systemd-watchdog.bb" ] && [[ $(<"$WD/systemd-watchdog.bb") == *"\${systemd_unitdir}/system.conf.d/watchdog.conf"* ]]; then
	pass "watchdog: the recipe installs system.conf.d/watchdog.conf"
else
	fail "watchdog: the recipe does not install system.conf.d/watchdog.conf"
fi
run wdog_conf "$WD/files/watchdog.conf" "$WIMG"
check "watchdog: the drop-in arms both timeouts and the image installs it" 0
wd_tmp=$TMP_ROOT/wdog
mkdir -p "$wd_tmp"
for bad in 'RuntimeWatchdogSec=off' 'RuntimeWatchdogSec=0' 'RebootWatchdogSec=0'; do
	{ printf '[Manager]\n'; for l in RuntimeWatchdogSec=30s RebootWatchdogSec=10min; do
		[ "${l%%=*}" = "${bad%%=*}" ] && l=$bad
		printf '%s\n' "$l"
	done; } >"$wd_tmp/conf"
	run wdog_conf "$wd_tmp/conf" "$WIMG"
	check "watchdog: $bad fails" 1 "${bad%%=*} is off"
done
printf '[Manager]\nRuntimeWatchdogSec=30s\n' >"$wd_tmp/conf"
run wdog_conf "$wd_tmp/conf" "$WIMG"
check "watchdog: a drop-in without RebootWatchdogSec fails" 1 "no RebootWatchdogSec"
printf 'IMAGE_INSTALL = "packagegroup-core-boot"\n' >"$wd_tmp/image.bb"
run wdog_conf "$WD/files/watchdog.conf" "$wd_tmp/image.bb"
check "watchdog: an image without systemd-watchdog fails" 1 "the image does not install systemd-watchdog"

# --- usage -----------------------------------------------------------------------

run python3 "$CHECK" --help
check "--help exits 0" 0 "usage:" "--layer"
run python3 "$CHECK" --no-such-option
check "unknown option exits 2" 2 "unrecognized arguments"

finish
