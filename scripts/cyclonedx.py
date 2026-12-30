#!/usr/bin/env python3
"""scripts/cyclonedx.py: writes a reproducible CycloneDX 1.6 JSON SBOM.

A module for the SBOM scripts, loaded by path; it has no command of its own.
Standard library only. docs/sbom/README.md.

The same artifact, components and SOURCE_DATE_EPOCH give the same bytes, in
whatever order the components are added.
"""

import datetime
import json
import os
import re
import sys
import tempfile
import uuid

SCHEMA = "http://cyclonedx.org/schema/bom-1.6.schema.json"
NO_LICENCE = {"NONE", "NOASSERTION"}
SHA256 = re.compile(r"[0-9a-f]{64}")
EPOCH = re.compile(r"[0-9]{1,11}")
HEX = re.compile(r"[0-9a-f]+")
# The number of hexadecimal digits of each checksum algorithm.
HASH_DIGITS = {
    "MD5": 32,
    "SHA-1": 40,
    "SHA-256": 64,
    "SHA-384": 96,
    "SHA-512": 128,
    "SHA3-256": 64,
    "SHA3-384": 96,
    "SHA3-512": 128,
    "BLAKE2b-256": 64,
    "BLAKE2b-384": 96,
    "BLAKE2b-512": 128,
    "BLAKE3": 64,
}
# A GPL or LGPL identifier. A name outside the SPDX list has the prefix LicenseRef-.
GPL = re.compile(r"(?:LicenseRef-)?L?GPL(?:-.*|v?[0-9].*)?", re.IGNORECASE)


class Error(Exception):
    """An SBOM that must not be written."""


def identifiers(expression):
    """The words of an SPDX licence expression: its identifiers and operators."""
    return [word for word in re.split(r"[\s()]+", expression) if word]


def needs_source(expression):
    """Whether a licence expression names the GPL or the LGPL, whose components get a source reference."""
    return any(GPL.fullmatch(word) for word in identifiers(expression))


def check_hashes(component):
    """Refuses a checksum of the component or of its references that its algorithm cannot give."""
    for holder in (component, *component.get("externalReferences", [])):
        for item in holder.get("hashes", []):
            algorithm, content = item["alg"], item["content"]
            digits = HASH_DIGITS.get(algorithm)
            if not digits:
                raise Error(f"{component['name']}: unknown checksum algorithm {algorithm!r}")
            if not isinstance(content, str) or len(content) != digits or not HEX.fullmatch(content):
                raise Error(
                    f"{component['name']}: not a {algorithm} of {digits} lower-case hexadecimal digits: {content!r}"
                )


def licence_choice(expression):
    """The CycloneDX licences of one declared SPDX licence expression."""
    if not isinstance(expression, str) or not expression.strip():
        raise Error("the licence is empty")
    missing = NO_LICENCE.intersection(identifiers(expression))
    if missing:
        raise Error(f"the licence is {sorted(missing)[0]}")
    return [{"expression": expression.strip(), "acknowledgement": "declared"}]


def timestamp(epoch):
    """The UTC time of a SOURCE_DATE_EPOCH value."""
    if not epoch:
        raise Error("SOURCE_DATE_EPOCH is not set")
    if not EPOCH.fullmatch(epoch):
        raise Error(f"SOURCE_DATE_EPOCH is not a number of seconds: {epoch!r}")
    time = datetime.datetime.fromtimestamp(int(epoch), datetime.timezone.utc)
    return time.strftime("%Y-%m-%dT%H:%M:%SZ")


def in_order(component):
    """The component with each of its lists sorted."""
    return {
        key: sorted(value, key=lambda item: json.dumps(item, sort_keys=True)) if isinstance(value, list) else value
        for key, value in component.items()
    }


class Bom:
    """The SBOM of one artifact, which is given as a component and by its SHA-256."""

    def __init__(self, artifact, sha256, epoch):
        if not SHA256.fullmatch(sha256):
            raise Error(f"{artifact['name']}: not a SHA-256: {sha256!r}")
        self.timestamp = timestamp(epoch)
        self.serial = uuid.uuid5(uuid.NAMESPACE_URL, f"sha256:{sha256}")
        self.artifact = {**artifact, "hashes": [{"alg": "SHA-256", "content": sha256}]}
        check_hashes(self.artifact)
        self.components = {}
        self.dependencies = {}

    def add_component(self, component, licence=None):
        """Adds a component with its declared licence. Only a component of scope excluded may have none."""
        ref = component["bom-ref"]
        if ref == self.artifact["bom-ref"] or ref in self.components:
            raise Error(f"{component['name']}: a second component with the reference {ref}")
        check_hashes(component)
        component = dict(component)
        if licence is not None or component.get("scope") != "excluded":
            try:
                component["licenses"] = licence_choice(licence)
            except Error as err:
                raise Error(f"{component['name']}: {err}") from err
        self.components[ref] = component

    def add_dependency(self, ref, needed):
        """Records that the component ref depends on the component needed."""
        self.dependencies.setdefault(ref, set()).add(needed)

    def document(self):
        """The SBOM as a JSON object."""
        known = {self.artifact["bom-ref"], *self.components}
        for ref, needed in self.dependencies.items():
            for unknown in sorted({ref, *needed} - known):
                raise Error(f"the dependency {ref} names the unknown reference {unknown}")
        return {
            "$schema": SCHEMA,
            "bomFormat": "CycloneDX",
            "specVersion": "1.6",
            "serialNumber": f"urn:uuid:{self.serial}",
            "version": 1,
            "metadata": {"timestamp": self.timestamp, "component": in_order(self.artifact)},
            "components": [in_order(self.components[ref]) for ref in sorted(self.components)],
            "dependencies": [
                {"ref": ref, "dependsOn": sorted(self.dependencies[ref])} for ref in sorted(self.dependencies)
            ],
        }

    def write(self, path):
        """Writes the SBOM to a path where nothing is. The path holds the whole file or nothing new."""
        text = json.dumps(self.document(), indent=2, sort_keys=True) + "\n"
        folder = os.path.dirname(os.path.abspath(path))
        os.makedirs(folder, exist_ok=True)
        handle, partial = tempfile.mkstemp(prefix=".cyclonedx-", dir=folder)
        try:
            with os.fdopen(handle, "w", encoding="utf-8") as out:
                out.write(text)
            os.chmod(partial, 0o644)
            os.link(partial, path)
        except FileExistsError as err:
            raise Error(f"{path}: a file or link appeared there during the conversion; it is kept") from err
        finally:
            os.unlink(partial)


if __name__ == "__main__":
    print("usage: a module for the SBOM scripts, not a command (docs/sbom/README.md)", file=sys.stderr)
    sys.exit(2)
