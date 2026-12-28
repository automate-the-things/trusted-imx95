#!/usr/bin/env bash
# Unit test of scripts/hsm-self-defence-check.py: its exit codes (0 when the
# row holds, 1 when a check fails, 2 on a usage error) and its row parsing.
# The make target and the broken trees are test/integration/hsm_self_defence_test.sh's.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CHECK="$ROOT/scripts/hsm-self-defence-check.py"

run python3 "$CHECK" "$ROOT"
check "hsm-self-defence-check: this tree passes" 0 "hsm-self-defence-check: OK"

run python3 "$CHECK"
check "hsm-self-defence-check: no root is a usage error" 2 "usage: hsm-self-defence-check.py <root>"

# A minimal tree: the row, its ROADMAP line and its missing documents.
t="$TMP_ROOT/min"
mkdir -p "$t/docs/references"
# spec_row <status> <requirements> <detail>: a docs/SPEC.md table with the row.
spec_row() {
	printf '%s\n' "| Feature | Status | Requirements | Detail |" "|---|---|---|---|" "| hsm-self-defence | $1 | $2 | $3 |"
}
# road <section> <status>: a ROADMAP.md with the row's line under the section.
road() {
	printf '%s\n' "## $1" "" "- **hsm-self-defence** — the HSM side of the tamper response — issue #26 — $2"
}
said="The A55 tamper detector and the IMA log are built here; the Cortex-M7 parts are trusted-firmware's and are not built here."
detail="[hsm-self-defence/](hsm-self-defence/README.md)"
spec_row "in progress" "$said" "$detail" >"$t/docs/SPEC.md"
road Now open >"$t/ROADMAP.md"
printf '%s\n' "| IMX95RM, i.MX 95 Applications Processor Reference Manual | hsm-self-defence | x | x |" \
	"| i.MX 95 Security Reference Manual | secure-world, hsm-self-defence | x | x |" >"$t/docs/references/README.md"
printf 'build:\n\t@true\n' >"$t/Makefile"
# The A55 service files #183 and #283 put in hsm-self-defence/: the checker wants exactly these.
mkdir -p "$t/hsm-self-defence/a55"
for f in detector.c detector.h detector_test.c detector_main.c detector-collect.sh quarantine.c quarantine.h quarantine_test.c reader.c reader.h reader_test.c tamper_event.c tamper_event.h tamper_event_test.c; do
	: >"$t/hsm-self-defence/a55/$f"
done
# The IMA log (#284): a measurement-only fragment and policy.
mkdir -p "$t/platform-image/recipes-kernel/linux/files" "$t/platform-image/recipes-security/ima/files"
printf '%s\n' "CONFIG_IMA=y" "# CONFIG_IMA_APPRAISE is not set" "# CONFIG_EVM is not set" \
	>"$t/platform-image/recipes-kernel/linux/files/ima.cfg"
printf '%s\n' "# measure only" "measure func=BPRM_CHECK mask=MAY_EXEC" \
	>"$t/platform-image/recipes-security/ima/files/ima-policy"

run python3 "$CHECK" "$t"
check "hsm-self-defence-check: a minimal tree that keeps the row passes" 0 "hsm-self-defence-check: OK"
cp "$t/docs/references/README.md" "$t/refs.keep"
printf '%s\n' "| IMX95RM, i.MX 95 Applications Processor Reference Manual | hsm-self-defence | x |" \
	"| i.MX 95 Security Reference Manual, Rev. 1 | secure-world, hsm-self-defence | x | x |" >"$t/docs/references/README.md"
run python3 "$CHECK" "$t"
check "hsm-self-defence-check: a references cell of the document name and its revision passes" 0 "hsm-self-defence-check: OK"
printf '%s\n' "| IMX95RM, i.MX 95 Applications Processor Reference Manual, draft | hsm-self-defence | x |" \
	"| i.MX 95 Security Reference Manual | secure-world, hsm-self-defence | x | x |" >"$t/docs/references/README.md"
run python3 "$CHECK" "$t"
check "hsm-self-defence-check: a references cell with other trailing text fails" 1 "IMX95RM, i.MX 95 Applications Processor Reference Manual"
mv "$t/refs.keep" "$t/docs/references/README.md"

spec_row "in progress" "$said" "$detail" >>"$t/docs/SPEC.md"
run python3 "$CHECK" "$t"
check "hsm-self-defence-check: two rows fail" 1 "FAIL 1 SPEC.md: one hsm-self-defence row: found 2"

printf '%s\n' "| hsm-self-defence | in progress | x |" >"$t/docs/SPEC.md"
run python3 "$CHECK" "$t"
check "hsm-self-defence-check: a row without four cells fails" 1 "the row has four cells: found 3"

# The no-build guard reads the build integration, not target names: a minimal
# tree that passes, then a copy per way of compiling an A55 source.
spec_row "in progress" "$said" "$detail" >"$t/docs/SPEC.md"
MSG="build files: nothing compiles the hsm-self-defence A55 sources but the detector"
fixture() { rm -rf "${TMP_ROOT:?}/$1"; cp -R "$t" "$TMP_ROOT/$1"; echo "$TMP_ROOT/$1"; }

# The row and its ROADMAP line agree, whatever the status and the words.
while IFS='|' read -r status section words; do
	b=$(fixture agree)
	spec_row "$status" "$said" "$detail" >"$b/docs/SPEC.md"
	road "$section" "$words" >"$b/ROADMAP.md"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: $status under $section ($words) passes" 0 "hsm-self-defence-check: OK"
done <<'EOF'
in progress|Now|in progress: the detector
in progress|Next|open
planned|Later|blocked: vendor documents
shipped|Complete|done
future|Future|open
EOF
while IFS='|' read -r status section words want; do
	b=$(fixture disagree)
	spec_row "$status" "$said" "$detail" >"$b/docs/SPEC.md"
	road "$section" "$words" >"$b/ROADMAP.md"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: $status under $section ($words) fails" 1 "$want"
done <<'EOF'
shipped|Now|open|it is under 'Now', the status is 'shipped'
in progress|Later|open|it is under 'Later', the status is 'in progress'
in progress|Now|planned: later|it says 'planned', the status is 'in progress'
blocked|Now|open|status is 'blocked'
EOF

b=$(fixture noline)
printf '## Now\n' >"$b/ROADMAP.md"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a ROADMAP without the row's line fails" 1 "ROADMAP.md: one hsm-self-defence line: found 0"

b=$(fixture nolink)
spec_row "in progress" "$said" "[other/](other/README.md)" >"$b/docs/SPEC.md"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a row that does not link the feature folder fails" 1 "SPEC.md: the row links hsm-self-defence/"

# The Cortex-M7 parts are not built here: any wording that says so passes; a
# row that says nothing, or the opposite, fails.
while IFS= read -r words; do
	b=$(fixture m7said)
	spec_row "in progress" "$words" "$detail" >"$b/docs/SPEC.md"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: passes on: $words" 0 "hsm-self-defence-check: OK"
done <<'EOF'
The A55 detector is built here, the M7-facing parts are not built.
The A55 detector is built here; the Cortex-M7 parts are not.
Nothing here builds the Cortex-M7 parts.
The parts that need trusted-firmware's `hsm-self-defence` row stay blocked.
The Cortex-M7 side is built by trusted-firmware and is not built here.
EOF
while IFS= read -r words; do
	b=$(fixture m7lost)
	spec_row "in progress" "$words" "$detail" >"$b/docs/SPEC.md"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: fails on: $words" 1 "SPEC.md: the row says the Cortex-M7 parts are not built here"
done <<'EOF'
The A55 tamper detector and the IMA log are built here.
The Cortex-M7 enforces the tamper response.
The Cortex-M7 parts are built here.
The Cortex-M7 parts are no longer blocked.
The parts that need trusted-firmware's row are built, and the check refuses any build of them.
The Cortex-M7 parts are not built here. The Cortex-M7 parts are built here.
EOF

# The detector (#283) may be in the tree and named by a build file; the blocked
# A55 sources may not.

b=$(fixture detector)
: >"$b/hsm-self-defence/a55/detector.c"
: >"$b/hsm-self-defence/a55/detector_test.c"
printf 'build:\n\tcc -o /tmp/d hsm-self-defence/a55/detector.c\n' >"$b/Makefile"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: detector files, and a build file naming them, pass" 0 "hsm-self-defence-check: OK"

# The detector's input reader (#291) is part of the detector: allowed in the
# tree and in a build file, and required like the detector's files.
b=$(fixture reader)
printf 'build:\n\tcc -o /tmp/d hsm-self-defence/a55/detector.c hsm-self-defence/a55/reader.c\n' >"$b/Makefile"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: reader files, and a build file naming them, pass" 0 "hsm-self-defence-check: OK"

b=$(fixture readergone)
rm "$b/hsm-self-defence/a55/reader.c"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a missing reader.c fails" 1 "missing a55/reader.c"

# The detector's program and its collector are required too.
for f in detector_main.c detector-collect.sh; do
	b=$(fixture "no-$f")
	rm "$b/hsm-self-defence/a55/$f"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: a missing $f fails" 1 "missing a55/$f"
done

b=$(fixture readerq)
printf 'build:\n\tcc -o /tmp/d hsm-self-defence/a55/reader.c hsm-self-defence/a55/quarantine.c\n' >"$b/Makefile"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a build file naming reader.c and quarantine.c fails" 1 "$MSG" "named by Makefile"

b=$(fixture other)
: >"$b/hsm-self-defence/a55/ima.c"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: any other file under hsm-self-defence/ fails" 1 "found a55/ima.c"

b=$(fixture namesq)
printf 'build:\n\tcc -o /tmp/d hsm-self-defence/a55/detector.c quarantine.c\n' >"$b/Makefile"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a build file naming quarantine.c fails" 1 "$MSG" "named by Makefile"

b=$(fixture m7)
printf 'build:\n\tcc -c hsm-self-defence/m7/response.c\n' >"$b/Makefile"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a build file naming another hsm-self-defence/ source fails" 1 "$MSG" "named by Makefile"

b=$(fixture recipe)
printf 'build:\n\tcc -o /tmp/q hsm-self-defence/a55/quarantine.c\n' >"$b/Makefile"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a non-hsd target recipe compiling an A55 source fails" 1 "$MSG" "named by Makefile"

b=$(fixture included)
mkdir -p "$b/mk"
printf 'build:\n\t@true\ninclude mk/extra.mk\n' >"$b/Makefile"
printf 'extra:\n\tcc -c hsm-self-defence/a55/tamper_event.c\n' >"$b/mk/extra.mk"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an included makefile compiling an A55 source fails" 1 "$MSG" "named by mk/extra.mk"

b=$(fixture script)
mkdir -p "$b/scripts"
printf 'build:\n\t@bash scripts/pack.sh\n' >"$b/Makefile"
printf '#!/bin/sh\ncc -o /tmp/q hsm-self-defence/a55/quarantine.c\n' >"$b/scripts/pack.sh"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an unrelated script that compiles an A55 source fails" 1 "$MSG" "named by scripts/pack.sh"

# Text under the name of a script's byte-code is searched like any other file.
b=$(fixture pycache)
cache="$b/scripts/lib/__pycache__"
mkdir -p "$cache"
printf 'build:\n\t@true\n' >"$b/Makefile"
plain="$TMP_ROOT/plain.txt"
printf '/clone/hsm-self-defence/a55/quarantine.c\n' >"$plain"
echo 'print(1)' >"$b/scripts/lib/x.py"
for f in x.cpython-312.pyc x.cpython-312.opt-1.pyc; do
	cp "$plain" "$cache/$f"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: plain text that names an A55 source fails as $f" 1 "$MSG" \
		"named by scripts/lib/__pycache__/$f"
	printf '%s\n' "$b/scripts/lib/x.py quarantine.c" >"$cache/$f"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: an A55 source after the path of the script fails as $f" 1 "$MSG" \
		"named by scripts/lib/__pycache__/$f"
	rm "${cache:?}/${f:?}"
done
cp "$plain" "$cache/x.cpython-312.pyc"
rm "$b/scripts/lib/x.py"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a byte-code file with no script beside __pycache__ fails" 1 "$MSG" \
	"scripts/lib/__pycache__/x.cpython-312.pyc"
rm "$cache/x.cpython-312.pyc"
echo 'print(1)' >"$b/scripts/lib/x.py"
for f in build.sh cc-a55.mk x.py x.sh.pyc.sh; do
	cp "$plain" "$cache/$f"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: $f in __pycache__ that names an A55 source fails" 1 "$MSG" \
		"named by scripts/lib/__pycache__/$f"
	rm "${cache:?}/${f:?}"
done
cp "$plain" "$b/scripts/lib/x.cpython-312.pyc"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a byte-code file outside __pycache__ fails" 1 "$MSG" "named by scripts/lib/x.cpython-312.pyc"
rm "$b/scripts/lib/x.cpython-312.pyc"
cp "$plain" "$b/scripts/lib/x.py"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a script with the content of that byte-code file fails" 1 "$MSG" "named by scripts/lib/x.py"

# Byte-code that Python wrote, in a tree whose path itself matches the search.
# compile_x [option]: writes the byte-code of scripts/lib/x.py.
compile_x() { env -u PYTHONPYCACHEPREFIX python3 "$@" -m py_compile "$b/scripts/lib/x.py"; }
mkdir -p "$TMP_ROOT/hsm-self-defence"
b=$(fixture hsm-self-defence/clone)
cache="$b/scripts/lib/__pycache__"
mkdir -p "$b/scripts/lib"
printf 'build:\n\t@true\n' >"$b/Makefile"
printf 'def one():\n    return 1\n' >"$b/scripts/lib/x.py"
compile_x
compile_x -O
n=0
for f in "$cache"/x.*.pyc; do
	if grep -q -a -F "$b/scripts/lib/x.py" "$f"; then n=$((n + 1)); fi
done
expect "hsm-self-defence-check: both byte-code files hold the path of the clone" test "$n" -eq 2
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: byte-code that Python wrote passes" 0 "hsm-self-defence-check: OK"
ln -s "$b" "$TMP_ROOT/link"
run python3 "$CHECK" "$TMP_ROOT/link"
check "hsm-self-defence-check: byte-code passes in a tree reached through a link" 0 "hsm-self-defence-check: OK"
run bash -c 'cd "$1" && exec python3 "$2" .' _ "$b" "$CHECK"
check "hsm-self-defence-check: byte-code passes in a tree given as a relative path" 0 "hsm-self-defence-check: OK"
printf 'SRC = "hsm-self-defence/a55/quarantine.c"\n' >"$b/scripts/lib/x.py"
for o in "" -O; do
	rm -f "${cache:?}"/x.*.pyc
	compile_x ${o:+"$o"}
	# The source no longer names it, so only the byte-code can fail the check.
	printf 'SRC = ""\n' >"$b/scripts/lib/x.py"
	run python3 "$CHECK" "$b"
	check "hsm-self-defence-check: byte-code${o:+ ($o)} of a script that names an A55 source fails" 1 "$MSG" \
		"named by scripts/lib/__pycache__/x."
	printf 'SRC = "hsm-self-defence/a55/quarantine.c"\n' >"$b/scripts/lib/x.py"
done

b=$(fixture bbappend)
mkdir -p "$b/platform-image/meta/recipes"
printf 'SRC_URI += "file://hsm-self-defence/a55/tamper_event.c"\n' >"$b/platform-image/meta/recipes/x.bbappend"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a bbappend adding an A55 source fails" 1 "$MSG" "named by platform-image/meta/recipes/x.bbappend"

# A systemd unit, a BitBake class and a BitBake configuration file are build
# files too: each one naming a refused part fails.
b=$(fixture service)
mkdir -p "$b/platform-image/meta/recipes/files"
printf 'ExecStart=/usr/bin/tamper_event\n' >"$b/platform-image/meta/recipes/files/x.service"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a .service naming tamper_event fails" 1 "$MSG" "named by platform-image/meta/recipes/files/x.service"

b=$(fixture bbclass)
mkdir -p "$b/platform-image/meta/classes"
printf 'DEPENDS += "quarantine"\n' >"$b/platform-image/meta/classes/x.bbclass"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a .bbclass naming quarantine fails" 1 "$MSG" "named by platform-image/meta/classes/x.bbclass"

b=$(fixture conf)
mkdir -p "$b/platform-image/meta/conf"
printf 'HSD_SRC = "hsm-self-defence/m7/handler.c"\n' >"$b/platform-image/meta/conf/x.conf"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a .conf naming a blocked path fails" 1 "$MSG" "named by platform-image/meta/conf/x.conf"

# The same kinds naming only the detector or its reader pass: the A55 detector
# is allowed in every build file.
b=$(fixture serviceok)
mkdir -p "$b/platform-image/meta/recipes/files"
printf '%s\n' "# hsm-self-defence/a55/detector.c" "ExecStart=/usr/bin/hsd-a55-detector" >"$b/platform-image/meta/recipes/files/x.service"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a .service naming only the detector passes" 0 "hsm-self-defence-check: OK"

b=$(fixture bbclassok)
mkdir -p "$b/platform-image/meta/classes"
printf 'SRC_URI += "file://hsm-self-defence/a55/detector.c"\n' >"$b/platform-image/meta/classes/x.bbclass"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a .bbclass naming only the detector passes" 0 "hsm-self-defence-check: OK"

b=$(fixture confok)
mkdir -p "$b/platform-image/meta/conf"
printf 'HSD_SRC = "hsm-self-defence/a55/reader.c"\n' >"$b/platform-image/meta/conf/x.conf"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a .conf naming only the reader passes" 0 "hsm-self-defence-check: OK"

# An include operand is expanded from the literal variables set before it; one
# still holding a Make expression fails closed.
b=$(fixture incvar)
mkdir -p "$b/mk"
printf "MKDIR := mk\nbuild:\n\t@true\ninclude \$(MKDIR)/extra.mk\n" >"$b/Makefile"
printf 'extra:\n\tcc -c hsm-self-defence/a55/quarantine.c\n' >"$b/mk/extra.mk"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an include through a plain variable is followed and fails" 1 "$MSG" "named by mk/extra.mk"

b=$(fixture incshell)
mkdir -p "$b/mk"
printf "build:\n\t@true\ninclude \$(shell echo mk)/extra.mk\n" >"$b/Makefile"
printf 'extra:\n\t@true\n' >"$b/mk/extra.mk"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an include the checker cannot resolve fails" 1 \
	"build files: an include the checker cannot resolve" "Makefile includes '\$(shell"

# A variable holding several makefiles loads each of them; a continued include
# line is one line.
b=$(fixture incparts)
mkdir -p "$b/mk"
printf "PARTS := mk/base.mk mk/extra.mk\nbuild:\n\t@true\ninclude \$(PARTS)\n" >"$b/Makefile"
printf 'base:\n\t@true\n' >"$b/mk/base.mk"
printf 'extra:\n\tcc -c hsm-self-defence/a55/quarantine.c\n' >"$b/mk/extra.mk"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a multi-word include operand is split and every word followed" 1 "$MSG" "named by mk/extra.mk"

b=$(fixture inccont)
mkdir -p "$b/mk"
printf 'build:\n\t@true\ninclude \\\n  mk/extra.mk\n' >"$b/Makefile"
printf 'extra:\n\tcc -c hsm-self-defence/a55/quarantine.c\n' >"$b/mk/extra.mk"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an include continued onto the next line is followed" 1 "$MSG" "named by mk/extra.mk"

# The IMA log (#284) stays measurement only.
cfg=platform-image/recipes-kernel/linux/files/ima.cfg
pol=platform-image/recipes-security/ima/files/ima-policy
b=$(fixture imaok)
printf '%s\n' "CONFIG_EVM=n" "# CONFIG_IMA_ARCH_POLICY is not set" >>"$b/$cfg"
printf '%s\n' "dont_measure fsmagic=0x9fa0  # procfs" "measure func=FILE_CHECK mask=MAY_READ # not appraise" >>"$b/$pol"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a measurement-only IMA fragment and policy pass" 0 "hsm-self-defence-check: OK"

b=$(fixture imaappraise)
printf '%s\n' "appraise func=BPRM_CHECK appraise_type=imasig" >>"$b/$pol"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an IMA policy with an appraise rule fails" 1 \
	"ima-policy: only measure rules, no appraise rule (measurement only): rule appraise func=BPRM_CHECK"

b=$(fixture imacfg)
printf '%s\n' "CONFIG_IMA_APPRAISE=y" "CONFIG_EVM=y" >>"$b/$cfg"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: an IMA fragment turning on appraisal or EVM fails" 1 \
	"ima.cfg: no IMA appraisal or EVM option is set (measurement only): sets CONFIG_IMA_APPRAISE, CONFIG_EVM"

b=$(fixture imagone)
rm "$b/$pol"
run python3 "$CHECK" "$b"
check "hsm-self-defence-check: a missing IMA policy fails" 1 "$pol: the IMA policy: unreadable"

finish
