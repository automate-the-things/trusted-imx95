#!/usr/bin/env python3
"""platform-image-sbom-check: offline check that an image SBOM matches its manifest.

Reads a platform-image output directory (or one manifest and SBOM pair) and
checks, per target, that the Yocto SPDX 3.0 image SBOM describes the packages
the image's package manifest lists, and that each of them carries a declared
licence. It reads build outputs only, writes nothing, and decides no licence
policy: the licence summary is INFO only (docs/platform-image/sbom-check.md).

Checks (lines "PASS|FAIL|INFO <check>: <detail>", then "SUMMARY sbom: PASS|FAIL"):
  manifest-in-sbom  every manifest package is an installed package of the SBOM
                    with the same name and version
  sbom-in-manifest  every installed package of the SBOM is in the manifest
  declared-licence  every manifest package has a declared licence expression,
                    not NOASSERTION
  licence-summary   INFO only: packages per expression, GPL-3.0/LGPL-3.0/AGPL
                    packages, CLOSED (NONE) and LicenseRef- packages
  json              an SBOM that is not JSON or has no @graph exits 2

Graph shape, OpenEmbedded-Core 5d1aa5c806c061a2994f4decb59016610f093213 (the
layer_openembedded_core_commit platform-image/manifest.lock pins):
  - meta/lib/oe/spdx30_tasks.py:807-1125 (create_spdx): each package is a
    software_Package with name and software_packageVersion, and a
    hasDeclaredLicense relationship to a simplelicensing_LicenseExpression;
    hasConcludedLicense only when SPDX_CONCLUDED_LICENSE is set.
  - meta/classes/create-spdx-3.0.bbclass:137: SPDX_PACKAGE_VERSION defaults
    to PV.
  - meta/lib/oe/spdx30_tasks.py:37-136 (add_license_expression): "&" becomes
    AND, "|" becomes OR, CLOSED becomes NONE, a non-SPDX name LicenseRef-<name>.
  - meta/lib/oe/spdx30_tasks.py:1345-1418 (create_rootfs_spdx): the rootfs is
    a software_Package of purpose archive; a build_Build hasOutput it.
  - meta/lib/oe/spdx30_tasks.py:1306-1342 (collect_build_package_inputs): that
    build hasInput (scope build) every installed package. This relationship is
    what "installed" means here.
  - meta/lib/oe/spdx30_tasks.py:1521-1570 (create_image_sbom_spdx) with
    meta/lib/oe/sbom30.py:1118-1168 (create_sbom) and 853-918
    (expand_collection): the rootfs package is a root element of the image
    SBOM and its whole document, build and relationships included, is merged in.
  - meta/lib/oe/utils.py:430-462 (format_pkg_list): a manifest line is
    "<package> <arch> <version>".
"""

import argparse
import json
import os
import re
import sys

USAGE_RC = 2
GPL3_PREFIXES = ("GPL-3.0", "LGPL-3.0")
OPERATORS = {"AND", "OR", "WITH", "&", "|", "(", ")"}
# A published image file's target stem: <image>-<machine>.rootfs[-<version>]
# before the first suffix (IMAGE_NAME and IMAGE_NAME_SUFFIX in OE-core).
ROOTFS_STEM = re.compile(r"^(.+?\.rootfs(?:-[^.]+)?)\.")
# What package_setup_pkgv appends to a PKGV holding a "+" (see
# version_matches): the AUTOINC count and "+", then 10-character revisions
# joined as SRCREV_FORMAT joins its names ("_" by OE-core convention).
SRCPV_SUFFIX = re.compile(r"[0-9]+\+([0-9a-f]{10}(?:_[0-9a-f]{10})*)")
# A git source's software_downloadLocation: "git+<url>@<commit>"
# (meta/lib/oe/spdx30_tasks.py add_download_files, line 541, through
# meta/lib/oe/spdx_common.py fetch_data_to_uri, line 246, at the manifest.lock pin).
GIT_LOCATION = re.compile(r"^git\+.+@([0-9a-f]{40}|[0-9a-f]{64})$")


class InputError(Exception):
    """An unreadable or malformed input: exit 2."""


def read_manifest(path):
    """Returns {package: (arch, version)} from an image manifest."""
    pkgs = {}
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError) as e:
        raise InputError("manifest: %s: cannot read: %s" % (path, e)) from e
    for n, line in enumerate(lines, 1):
        if not line.strip():
            continue
        fields = line.split()
        if len(fields) != 3:
            raise InputError(
                "manifest: %s:%d: not '<package> <arch> <version>'" % (path, n)
            )
        pkgs[fields[0]] = (fields[1], fields[2])
    if not pkgs:
        raise InputError("manifest: %s: no package" % path)
    return pkgs


def read_graph(path):
    """Returns the SBOM's @graph list."""
    try:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
    except OSError as e:
        raise InputError("json: %s: cannot read: %s" % (path, e)) from e
    except ValueError as e:
        raise InputError("json: %s: not JSON: %s" % (path, e)) from e
    graph = doc.get("@graph") if isinstance(doc, dict) else None
    if not isinstance(graph, list):
        raise InputError("json: %s: no @graph list" % path)
    return graph


def as_list(v):
    if v is None:
        return []
    return v if isinstance(v, list) else [v]


def elem_id(o):
    return o.get("spdxId") or o.get("@id")


class Sbom:
    """The parts of an OE-core SPDX 3.0 image SBOM this check reads."""

    def __init__(self, graph):
        self.by_id = {}
        self.rels = []
        for o in graph:
            if not isinstance(o, dict):
                continue
            t = o.get("type") or o.get("@type")
            if t in ("Relationship", "LifecycleScopedRelationship"):
                self.rels.append(o)
            i = elem_id(o)
            if i:
                self.by_id[i] = o
        # Both directions of every relationship, indexed once: a full image
        # SBOM has tens of thousands of relationships, and the checks look
        # them up per installed package.
        self.fwd = {}
        self.back = {}
        for r in self.rels:
            rtype, src = r.get("relationshipType"), r.get("from")
            if not isinstance(src, str):
                continue
            for t in as_list(r.get("to")):
                if isinstance(t, str):
                    self.fwd.setdefault((rtype, src), []).append(t)
                    self.back.setdefault((rtype, t), []).append(src)

    def of_type(self, typ):
        return [o for o in self.by_id.values() if (o.get("type") or o.get("@type")) == typ]

    def targets(self, rtype, src):
        return list(self.fwd.get((rtype, src), ()))

    def sources(self, rtype, dst):
        return list(self.back.get((rtype, dst), ()))

    def rootfs_builds(self):
        """build_Build ids that hasOutput a software_Package of purpose archive
        (create_rootfs_spdx)."""
        builds = set()
        for (rtype, src), tos in self.fwd.items():
            if rtype != "hasOutput":
                continue
            o = self.by_id.get(src, {})
            if (o.get("type") or o.get("@type")) != "build_Build":
                continue
            for t in tos:
                o = self.by_id.get(t, {})
                if (o.get("type") == "software_Package"
                        and o.get("software_primaryPurpose") == "archive"):
                    builds.add(src)
        return sorted(builds)

    def installed(self):
        """software_Package elements the rootfs build hasInput
        (collect_build_package_inputs)."""
        out = {}
        for b in self.rootfs_builds():
            for t in self.targets("hasInput", b):
                o = self.by_id.get(t)
                if o is not None and o.get("type") == "software_Package":
                    out[t] = o
        return out

    def licence(self, pkg_id, rtype="hasDeclaredLicense"):
        """The licence expressions a package's relationship points to."""
        exprs = []
        for t in self.targets(rtype, pkg_id):
            o = self.by_id.get(t, {})
            e = o.get("simplelicensing_licenseExpression")
            if isinstance(e, str):
                exprs.append(e)
        return exprs

    def git_revisions(self, pkg_id):
        """Every git commit named by a software_downloadLocation of the
        package's own source, read on one directed path of depth 2:
        package <-hasOutput- its recipe build -hasInput-> source. The walk
        goes no further: an element two recipe builds share (a download, a
        patch, a dependency build) must not bring the other recipe's
        sources in, and the rootfs build, which links every installed
        package, is never a recipe build."""
        rootfs = set(self.rootfs_builds())
        revs = set()
        for build in self.sources("hasOutput", pkg_id):
            if build in rootfs:
                continue
            o = self.by_id.get(build, {})
            if (o.get("type") or o.get("@type")) != "build_Build":
                continue
            for src in self.targets("hasInput", build):
                loc = self.by_id.get(src, {}).get("software_downloadLocation")
                m = GIT_LOCATION.match(loc) if isinstance(loc, str) else None
                if m:
                    revs.add(m.group(1))
        return frozenset(revs)


def version_matches(manifest_ver, sbom_ver, git_revs=frozenset()):
    """The manifest holds the package manager's [epoch:]PKGV-PKGR; the SBOM
    holds SPDX_PACKAGE_VERSION (PV by default). Equal, or equal once the epoch
    and the last -release are dropped from the manifest's version, or (a PV
    with a "+") that PKGV is PV followed by bitbake's source revision string:
    package.bbclass package_setup_pkgv appends get_pkgv_string() to a PKGV
    holding a "+" (OE-core meta/classes-global/package.bbclass lines 319-330
    at the manifest.lock pin), which is "AUTOINC+" and the SRCREV_FORMAT with
    each name replaced by the first 10 characters of its revision (bitbake
    lib/bb/fetch2/__init__.py lines 849-868), AUTOINC then becoming the PR
    server's count, or 0 without one (package.bbclass line 271). That suffix
    is accepted only when every revision in it is the start of a git commit
    that package's own source records (git_revs, from
    Sbom.git_revisions of the package), so it cannot hide a different version
    and another package's commit does not count."""
    if not isinstance(sbom_ver, str) or not sbom_ver:
        return False
    if manifest_ver == sbom_ver:
        return True
    v = re.sub(r"^[0-9]+:", "", manifest_ver)
    pkgv = v.rsplit("-", 1)[0]
    if v == sbom_ver or pkgv == sbom_ver:
        return True
    if "+" not in sbom_ver or not pkgv.startswith(sbom_ver):
        return False
    m = SRCPV_SUFFIX.fullmatch(pkgv[len(sbom_ver):])
    if not m:
        return False
    return all(any(r.startswith(rev) for r in git_revs) for rev in m.group(1).split("_"))


def identifiers(expr):
    toks = expr.replace("(", " ( ").replace(")", " ) ").split()
    return [t for t in toks if t not in OPERATORS]


def check_pair(manifest, sbom_path):
    """Prints one target's lines; returns True on pass. Raises InputError."""
    pkgs = read_manifest(manifest)
    sbom = Sbom(read_graph(sbom_path))
    lines = []
    ok = True

    def emit(level, check, detail):
        nonlocal ok
        if level == "FAIL":
            ok = False
        lines.append("%s %s: %s" % (level, check, detail))

    installed = sbom.installed()
    by_name = {}
    for i, o in installed.items():
        by_name.setdefault(o.get("name"), []).append(i)
    any_name = {o.get("name") for o in sbom.of_type("software_Package")}

    if not sbom.rootfs_builds():
        emit("FAIL", "sbom-in-manifest",
             "no build_Build hasOutput a software_Package of purpose archive "
             "(the rootfs); the SBOM records no installed package")

    matched = {}
    bad = 0
    for name in sorted(pkgs):
        ver = pkgs[name][1]
        ids = by_name.get(name, [])
        if not ids:
            bad += 1
            if name in any_name:
                emit("FAIL", "manifest-in-sbom",
                     "%s %s is in the SBOM but not an input of the rootfs build" % (name, ver))
            else:
                emit("FAIL", "manifest-in-sbom", "%s %s is not in the SBOM" % (name, ver))
            continue
        if len(ids) > 1:
            # The rootfs installs one package per name: several installed
            # records are ambiguous, and one matching record must not hide a
            # conflicting version or an unlicensed record.
            bad += 1
            got = ", ".join(sorted(str(installed[i].get("software_packageVersion")) for i in ids))
            emit("FAIL", "manifest-in-sbom",
                 "%s: %d installed SBOM records (versions %s), want one" % (name, len(ids), got))
            continue
        hit = [i for i in ids if version_matches(ver, installed[i].get("software_packageVersion"),
                                                 sbom.git_revisions(i))]
        if not hit:
            bad += 1
            got = ", ".join(sorted(str(installed[i].get("software_packageVersion")) for i in ids))
            emit("FAIL", "manifest-in-sbom",
                 "%s: manifest version %s, SBOM version %s" % (name, ver, got))
            continue
        matched[name] = hit[0]
    if not bad:
        emit("PASS", "manifest-in-sbom", "%d manifest packages in the SBOM" % len(pkgs))

    extra = sorted({o.get("name") or i for i, o in installed.items()
                    if o.get("name") not in pkgs})
    for name in extra:
        emit("FAIL", "sbom-in-manifest", "%s is installed in the SBOM but not in the manifest" % name)
    if installed and not extra:
        emit("PASS", "sbom-in-manifest", "%d installed SBOM packages in the manifest" % len(installed))

    exprs = {}
    bad = 0
    for name in sorted(pkgs):
        # Every installed record of the name is checked, not only the matched
        # one: an unlicensed duplicate fails here as well.
        for pid in by_name.get(name, []):  # none: already a manifest-in-sbom FAIL
            found = sbom.licence(pid)
            good = [e for e in found if e.strip() and "NOASSERTION" not in identifiers(e)]
            if not found:
                bad += 1
                emit("FAIL", "declared-licence", "%s has no declared licence" % name)
            elif not good:
                bad += 1
                emit("FAIL", "declared-licence", "%s declares %s" % (name, " / ".join(found) or "''"))
            elif pid == matched.get(name, pid) and name not in exprs:
                exprs[name] = good[0]
    if not bad:
        emit("PASS", "declared-licence", "%d packages declare a licence" % len(exprs))

    counts = {}
    for name, e in exprs.items():
        counts[e] = counts.get(e, 0) + 1
    for e in sorted(counts, key=lambda k: (-counts[k], k)):
        emit("INFO", "licence-summary", "%d %s" % (counts[e], e))
    for name in sorted(exprs):
        ids = identifiers(exprs[name])
        if any(t.startswith(GPL3_PREFIXES) or "AGPL" in t for t in ids):
            emit("INFO", "licence-summary", "gpl3: %s %s" % (name, exprs[name]))
        if any(t in ("CLOSED", "NONE") for t in ids):
            emit("INFO", "licence-summary", "closed: %s %s" % (name, exprs[name]))
        if any(t.startswith("LicenseRef-") for t in ids):
            emit("INFO", "licence-summary", "licenseref: %s %s" % (name, exprs[name]))
    concluded = sum(1 for n in exprs if sbom.licence(matched.get(n, ""), "hasConcludedLicense"))
    emit("INFO", "licence-summary", "%d packages carry a concluded licence" % concluded)

    for line in lines:
        print(line)
    print("SUMMARY sbom: %s" % ("PASS" if ok else "FAIL"))
    return ok


def pairs_in(out):
    """[(stem, manifest, sbom)] for every target in OUT, paired by name.

    A target is any stem that names a .manifest, a .spdx.json or an image file
    (OE-core names them <image>-<machine>.rootfs[-<version>].<suffix>); every
    target must have both a .manifest and a .spdx.json, so a published SBOM or
    image whose manifest is missing is never skipped."""
    if not os.path.isdir(out):
        raise InputError("out: %s is not a directory" % out)
    sums = os.path.join(out, "SHA256SUMS")
    if os.path.isfile(sums):
        names = []
        with open(sums, encoding="utf-8") as f:
            for line in f:
                parts = line.split(None, 1)
                if len(parts) == 2:
                    names.append(parts[1].strip().lstrip("*"))
    else:
        names = [n for n in os.listdir(out)
                 if not os.path.islink(os.path.join(out, n))]
    stems = set()
    for n in names:
        for suffix in (".manifest", ".spdx.json"):
            if n.endswith(suffix):
                stems.add(n[: -len(suffix)])
        m = ROOTFS_STEM.match(n)
        if m:
            stems.add(m.group(1))
    if not stems:
        raise InputError("out: %s holds no .manifest, .spdx.json or image" % out)
    pairs = []
    for s in sorted(stems):
        mf = os.path.join(out, s + ".manifest")
        sb = os.path.join(out, s + ".spdx.json")
        if not os.path.isfile(mf):
            raise InputError("out: target %s has no %s.manifest" % (s, s))
        if not os.path.isfile(sb):
            raise InputError("out: %s.manifest has no %s.spdx.json" % (s, s))
        pairs.append((s, mf, sb))
    return pairs


class Parser(argparse.ArgumentParser):
    def error(self, message):
        self.print_usage(sys.stderr)
        sys.stderr.write("%s: error: %s\n" % (self.prog, message))
        sys.exit(USAGE_RC)


def main(argv):
    p = Parser(
        prog="platform-image-sbom-check.py",
        description="Check offline that each target's SPDX 3.0 image SBOM agrees "
        "with its package manifest and declares a licence for every package. "
        "Exit 0 pass, 1 any FAIL, 2 usage error or unreadable input.",
    )
    p.add_argument("--out", metavar="DIR", help="a published platform-image output directory")
    p.add_argument("--manifest", metavar="FILE", help="one image package manifest")
    p.add_argument("--sbom", metavar="FILE", help="its SPDX 3.0 .spdx.json")
    a = p.parse_args(argv)
    if bool(a.out) == bool(a.manifest or a.sbom) or (not a.out and not (a.manifest and a.sbom)):
        p.error("give --out DIR, or --manifest FILE and --sbom FILE")
    try:
        if a.out:
            pairs = pairs_in(a.out)
        else:
            pairs = [(None, a.manifest, a.sbom)]
        ok = True
        for stem, m, s in pairs:
            if stem is not None:
                print("TARGET %s" % stem)
            ok = check_pair(m, s) and ok
    except InputError as e:
        sys.stdout.flush()
        print("ERROR %s" % e, file=sys.stderr)
        return USAGE_RC
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
