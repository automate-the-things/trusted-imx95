#!/usr/bin/env python3
"""The stand-in control plane of the device-lifecycle row (a test double).

It stands in for go-xkms's endorse-01, enroll-01 and device-attest-01, as
go-trusted-platform's hsm-device-lifecycle drives them, so that the tests of
this repository can run the device side's order with no control plane. It is
not an interface of this repository and no evidence that go-xkms accepts a
bundle. It verifies no signature and holds no root: it checks the structure of
the proposed bundle (docs/device-lifecycle/evidence-bundle.md) only, with no
key. The root, the EK binding and the wire format stay open items for go-xkms
and go-trusted-platform.

Usage, with the state file named by the environment variable CP_STATE:

    control_plane.py nonce               a fresh 16-byte challenge (hex); resets the order
    control_plane.py endorse BUNDLE      endorse-01: checks the bundle against the challenge
    control_plane.py enroll              enroll-01, only after endorse-01
    control_plane.py device-attest FMT   device-attest-01, only after enroll-01; FMT tpm only

Every verb out of order, and every bundle that fails a check, is refused:
"refused: ..." on standard output and exit status 1.
"""
import base64
import json
import os
import re
import sys

state_path = os.environ["CP_STATE"]
st = json.load(open(state_path)) if os.path.exists(state_path) else {"steps": []}


def save():
    json.dump(st, open(state_path, "w"))


def refuse(msg):
    print(f"refused: {msg}")
    sys.exit(1)


def b64(s):
    if not isinstance(s, str) or not re.fullmatch(r"[A-Za-z0-9_-]*", s):
        refuse("not unpadded base64url")
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


verb = sys.argv[1]
if verb == "nonce":
    st = {"steps": [], "nonce": os.urandom(16).hex()}
    save()
    print(st["nonce"])
elif verb == "endorse":
    if "nonce" not in st:
        refuse("endorse-01 without a challenge")
    try:
        b = json.load(open(sys.argv[2]))
    except (OSError, ValueError):
        refuse("endorse-01 without an enclave attestation")
    if set(b) != {"format", "version", "ele_attestation", "ftpm_ek", "binding"}:
        refuse("endorse-01: unexpected keys")
    if b["format"] != "trusted-imx95/endorse-evidence" or b["version"] != 1:
        refuse("endorse-01: unknown format")
    ele = b["ele_attestation"]
    if set(ele) != {"response_version", "signed", "signature", "verifier_nonce"}:
        refuse("endorse-01: no enclave attestation")
    if ele["response_version"] not in (2, 3):
        refuse("endorse-01: enclave response version")
    n = b64(ele["verifier_nonce"])
    if n.hex() != st["nonce"]:
        refuse("endorse-01: the enclave attestation is not for this challenge")
    if b64(ele["signed"]).count(n) != 1:
        refuse("endorse-01: the nonce is not in the signed region once")
    if len(b64(ele["signature"])) != 96:
        refuse("endorse-01: signature length")
    ek = b64(b["ftpm_ek"]["public"])
    if len(ek) < 4 or int.from_bytes(ek[:2], "big") != len(ek) - 2 or ek[2:4] not in (b"\x00\x01", b"\x00\x23"):
        refuse("endorse-01: not a TPM2B_PUBLIC EK")
    st["steps"].append("endorse-01")
    st["ek"] = ek.hex()
    save()
    print("endorse-01: EK certified")
elif verb == "enroll":
    if st["steps"] != ["endorse-01"]:
        refuse("enroll-01 before endorse-01")
    st["steps"].append("enroll-01")
    save()
    print("enroll-01: enrolled")
elif verb == "device-attest":
    if sys.argv[2] != "tpm":
        refuse(f"device-attest-01 format {sys.argv[2]}: only tpm (docs/device-lifecycle/README.md)")
    if st["steps"] != ["endorse-01", "enroll-01"]:
        refuse("device-attest-01 before enroll-01")
    st["steps"].append("device-attest-01")
    save()
    print("device-attest-01: tpm attested")
else:
    refuse(f"unknown verb {verb}")
