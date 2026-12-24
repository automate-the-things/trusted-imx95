#!/usr/bin/env python3
"""okp-policy-check.py <trace.jsonl>

The oem-key-provisioning row of docs/SPEC.md as a fail-closed check of the
trace of one provisioning run, one JSON object per line, in the order the
steps ran. It does not talk to an enclave and closes nothing; it decides
whether a recorded run kept the row
(docs/oem-key-provisioning/architecture.md).

Each record has a "step":

- key_exchange (AN14861 sections 2, 5.2; RM00284 section 3.20): the enclave
  and the provisioning side agree the key that wraps the OEM key. It counts
  only with "status": "ok".
- key_import (AN14861 section 5.3; RM00284 section 3.2.6.3): the OEM key,
  "wrapped": true, imported into the enclave's key store. It must follow a
  key_exchange that succeeded earlier in the same run (the vendor's order).
  It is committed only with the outcome "status": "ok" (absent, null,
  "error" or any other value is not committed), when the request sent, and
  the enclave acknowledged, both the strict-operation flag and the monotonic-counter flag, the enclave
  returned no warning and the counter split is configured (RM00284 section
  2.4.2; owner decision 241). The "warnings" field must be present and a
  list of strings (empty means none); absent, null or any other type is not
  committed.
- counter_fuse_config (RM00284 section 3.24): the monotonic counter fuses are
  configured once. A fuse write is irreversible: it needs the owner's
  explicit approval ("owner_approval", a non-empty reference), the outcome
  "status": "ok" (as for key_exchange; absent, null, "error", any other
  string or a non-string fails and completes nothing) and runs at
  most once, and the prior state must be proven: "already_configured" must
  be present and the JSON boolean false (true means the fuses are already
  configured and are not written again; anything else fails).
- counter_fuse_evidence (RM00284 section 3.24): a read-only record that the
  fuses were configured before this run, {"configured": true, "evidence":
  "<non-empty reference>"}. It stands in for counter_fuse_config at the end
  of the trace; it is refused after a fuse write in the same run, and a
  fuse write after it is refused.
- lifecycle_close (RM00284 section 3.23): the life cycle moves from OEM open
  to OEM closed through the enclave ("from": "oem_open", "to": "oem_closed",
  "via": "enclave"). Irreversible: it needs "owner_approval" and the outcome
  "status": "ok" (anything else fails), and runs at most once. It must carry
  "boot", the boot it ran in, and the record right before it must be a
  passing pre_close_gate with the same "boot": the close runs only in the
  same boot as a passing gate, with nothing in between. It must carry the
  "device_uid" and "boot_image_digest" of that gate record too: a gate
  record from another device or another boot image does not admit it.
- pre_close_gate (docs/oem-key-provisioning/architecture.md, "Pre-close gate
  and the close"): a read-only station record of the gate. It passes only
  with "status": "ok", a non-empty string "boot" (the boot it ran on), a
  non-empty string "device_uid" (the device it ran on, record-format.md),
  "boot_image_digest", the digest value of the boot image that boot loaded
  (lowercase hex, 64 or 128 characters, record-format.md), and
  "items", an object with exactly the seven keys of GATE_ITEMS, one per item
  of that list in order, each the string "pass":
    1. lifecycle_oem_open   the life cycle reads OEM open;
    2. srk_hash_range       the whole SRK hash range matches the expected hash;
    3. zero_enclave_events  the boot reports zero enclave events;
    4. keys_persist         each imported key persists with its attributes;
    5. counter_agrees       the counter state agrees with the key store;
    6. fuse_decisions       the one-time fuse decisions are made, and every
                            fuse already written agrees with them;
    7. boot_image_digest    the digest of the loaded boot image is recorded and
                            equals the release's expected digest.
  A missing, extra or non-"pass" item is a fault that names it. The gate needs
  no owner_approval and changes no fuse. Any failure stops the close and the
  gate runs again from a fresh boot: a failed gate is not a run fault by
  itself when a later gate on a boot that failed no gate passes; one that no
  passing gate follows stays a fault.

The run must be complete: at the end of the trace the check requires a
committed key_import, the counter fuses configured (counter_fuse_config or
counter_fuse_evidence) and the lifecycle_close; a trace that stops short, a
key_exchange alone included, fails.

Any record may carry the SRK table hash the run fuses or signs with
("srk_hash", hex). A hash on the deny-list of public test SRKs
(scripts/ahab/srk-denylist.txt: the keys scripts/ahab/okp-fixed-keys.py derives
from a public label) is refused, with no override, and so is an "srk_hash" that
is not a string or not exactly 128 hex digits (an optional 0x prefix aside; a
':'-split fuse-word form is refused). A step of SRK_FUSE_STEPS (a step that
fuses the SRK table hash) must carry "srk_hash". A deny-list tool or list that
cannot be loaded, for any reason, stops the check (exit 2).

No record carries a key in the clear ("plaintext_key"). Any other step fails:
the check knows no other step, so it fails closed. The relative order of the
fuse write, the import and the close is not given by the row's citations, so
it is not checked. By the owner's decision the life cycle closes, and
provisioning runs, only at the provisioning station (docs/SPEC.md,
oem-key-provisioning row); this tool only
reads a trace and runs no step.

Prints one line per record and a summary. Exit status: 0 when every record
holds (a failed pre_close_gate that a passing gate on a fresh boot followed
aside), 1 when one does not, 2 when the trace cannot be read.
"""

import importlib.util
import json
import os
import re
import sys

DENYLIST_TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ahab", "srk-denylist.py")


def load_denylist():
    """The public test SRK deny-list (scripts/ahab/srk-denylist.py reads it)."""
    spec = importlib.util.spec_from_file_location("srk_denylist", DENYLIST_TOOL)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module, module.load()

STEPS = {
    "key_exchange": "AN14861 §2, §5.2; RM00284 §3.20",
    "key_import": "AN14861 §5.3; RM00284 §3.2.6.3",
    "counter_fuse_config": "RM00284 §3.24",
    "lifecycle_close": "RM00284 §3.23",
    "counter_fuse_evidence": "RM00284 §3.24",
    "pre_close_gate": "architecture.md, Pre-close gate and the close",
}

# The steps of STEPS that write the SRK table hash to fuses. A record of such a
# step must carry "srk_hash" (a missing one is a fault), so the deny-list check
# can never be skipped by leaving the field out. None of the vendor's steps
# above writes the SRK hash today; a step that does is added to both STEPS and
# this set. main() refuses to run (exit 2) when a step of STEPS whose name
# mentions "srk" is not in this set.
SRK_FUSE_STEPS = set()


def step_table_faults():
    """Faults of the STEPS / SRK_FUSE_STEPS tables themselves."""
    faults = [f"SRK_FUSE_STEPS names {s!r}, which is not in STEPS" for s in sorted(SRK_FUSE_STEPS - set(STEPS))]
    faults += [f"step {s!r} looks like an SRK step but is not in SRK_FUSE_STEPS" for s in sorted(STEPS)
               if "srk" in s.lower() and s not in SRK_FUSE_STEPS]
    return faults
IRREVERSIBLE = ("counter_fuse_config", "lifecycle_close")
ROLLBACK_FLAGS = ("strict", "monotonic")
# The seven items of the pre-close gate, in the order of the list in
# docs/oem-key-provisioning/architecture.md, "Pre-close gate and the close".
GATE_ITEMS = (
    "lifecycle_oem_open",      # 1. the life cycle reads OEM open
    "srk_hash_range",          # 2. the whole SRK hash range matches the expected hash
    "zero_enclave_events",     # 3. the boot reports zero enclave events
    "keys_persist",            # 4. each imported key persists with its expected attributes
    "counter_agrees",          # 5. the counter state agrees with the key store
    "fuse_decisions",          # 6. the one-time fuse decisions are made and written fuses agree
    "boot_image_digest",       # 7. the loaded boot image digest is recorded and equals the release's
)
NO_GATE = ("no passing pre-close gate in the same boot, with nothing in between "
           "(architecture.md, Pre-close gate and the close)")
# The fields that bind a gate record and its close to one device and one boot
# image (record-format.md, Fields and Boot image digest): the gate carries them,
# and the close must carry the same values.
BINDING = ("device_uid", "boot_image_digest")
# A boot image digest: SHA-256 or SHA-512, lowercase hex (record-format.md).
HEX_DIGEST = re.compile(r"[0-9a-f]{64}(?:[0-9a-f]{64})?")


def binding_faults(rec, step):
    """The faults of the device_uid and boot_image_digest fields of a gate or close."""
    faults = []
    uid = rec.get("device_uid")
    if not isinstance(uid, str) or uid.strip() == "":
        faults.append(f"{step} needs \"device_uid\", a non-empty identifier of the device")
    digest = rec.get("boot_image_digest")
    if digest is None:
        faults.append(f"{step} needs \"boot_image_digest\", the digest value of the loaded boot image")
    elif not isinstance(digest, str) or not HEX_DIGEST.fullmatch(digest):
        faults.append("boot_image_digest is not lowercase hex of 64 or 128 characters (record-format.md)")
    return faults


def gate_faults(rec, failed_boots):
    """The reasons a pre_close_gate record did not pass; empty when it passed."""
    faults = []
    if rec.get("status") != "ok":
        faults.append(f"pre-close gate status {rec.get('status')!r}, not ok")
    boot = rec.get("boot")
    if not isinstance(boot, str) or boot.strip() == "":
        faults.append("pre_close_gate needs \"boot\", a non-empty identifier of the boot it ran on")
    elif boot in failed_boots:
        faults.append(f"boot {boot!r} already failed a gate: the gate runs again from a fresh boot")
    faults.extend(binding_faults(rec, "pre_close_gate"))
    items = rec.get("items")
    if not isinstance(items, dict):
        faults.append("pre_close_gate needs \"items\", an object of the seven checklist items")
        return faults
    for item in GATE_ITEMS:
        if item not in items:
            faults.append(f"item {item} missing")
        elif items[item] != "pass":
            faults.append(f"item {item} {items[item]!r}, not 'pass'")
    for item in items:
        if item not in GATE_ITEMS:
            faults.append(f"item {item!r} is not an item of the pre-close checklist")
    return faults


def flag_list(rec, field):
    """The named flag list of a record; a missing field is no flags."""
    value = rec.get(field, [])
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise ValueError(f"{field} must be a list of strings")
    return value


def warning_faults(rec):
    """The faults of a device step's enclave warnings; empty if it carries an empty list.

    Every device step (key_exchange, key_import, counter_fuse_config,
    lifecycle_close) records the warnings the enclave returned with it. A
    missing, null or non-list value, or a list holding a non-string, gives no
    proof the enclave returned none; each listed warning is a fault of its own.
    """
    faults = []
    warnings = rec.get("warnings")
    if not isinstance(warnings, list) or not all(isinstance(w, str) for w in warnings):
        faults.append("warnings absent or not a list of strings: no proof the enclave returned none")
    else:
        for warning in warnings:
            faults.append(f"enclave warning {warning}")
    return faults


def commit_faults(rec):
    """Why a key_import is not committed; empty if it is."""
    faults = []
    if rec.get("status") != "ok":
        faults.append(f"import outcome: status {rec.get('status')!r}, not the string 'ok': "
                      "an import that did not succeed is not committed")
    sent = flag_list(rec, "request_flags")
    acked = flag_list(rec, "ack_flags")
    for flag in ROLLBACK_FLAGS:
        if flag not in sent:
            faults.append(f"{flag} flag not sent")
        elif flag not in acked:
            faults.append(f"{flag} flag not acknowledged")
    faults.extend(warning_faults(rec))
    if rec.get("counter_split") is not True:
        faults.append("counter split not configured")
    return faults


def approved(rec):
    value = rec.get("owner_approval")
    return isinstance(value, str) and value.strip() != ""


class Run:
    """The state of one provisioning run, record by record."""

    def __init__(self, denylist_tool=None, denylist=None):
        self.denylist_tool = denylist_tool
        self.denylist = denylist
        self.exchanged = False
        self.done = set()
        # Outcomes that completed without a fault; finish() needs them.
        self.committed = False
        self.fuses_configured = False
        self.fuses_evidenced = False
        self.closed = False
        # The passing pre_close_gate record when it was the previous record,
        # else None: the close must follow it with nothing between.
        self.gate = None
        self.failed_boots = set()
        # Failed gates not yet followed by a passing gate on a fresh boot, and
        # failed gates that one did follow (main does not count those).
        self.pending_gates = 0
        self.superseded = 0

    def finish(self):
        """The faults of a trace that ends here: the run must have completed."""
        faults = []
        if not self.committed:
            faults.append("no key import committed (RM00284 §2.4.2, owner decision 241)")
        if not (self.fuses_configured or self.fuses_evidenced):
            faults.append("the counter fuses are not shown configured: no counter_fuse_config, "
                          "no counter_fuse_evidence (RM00284 §3.24)")
        if not self.closed:
            faults.append("no life-cycle close from OEM open to OEM closed (RM00284 §3.23)")
        return faults

    def check(self, rec):
        """The faults of one record, and the verdict line for it."""
        if not isinstance(rec, dict):
            raise ValueError("a record must be a JSON object")
        step = rec.get("step")
        faults = []
        # Only the record right after a passing gate sees it.
        prev_gate, self.gate = self.gate, None
        if step not in STEPS:
            return [f"step {step!r} is not a step of the vendor's flow"], f"{step}: refused"
        if "plaintext_key" in rec:
            faults.append("key material in the clear (RM00284 §2.4, §3.2)")
        if step in SRK_FUSE_STEPS and "srk_hash" not in rec:
            faults.append(f"{step} fuses the SRK table hash: the record must carry \"srk_hash\" "
                          "so the deny-list check runs (scripts/ahab/srk-denylist.txt)")
        if "srk_hash" in rec:
            srk_hash = rec["srk_hash"]
            if not isinstance(srk_hash, str):
                faults.append("srk_hash must be a hex string")
            elif self.denylist is None:
                faults.append("srk_hash cannot be checked: no SRK deny-list loaded")
            else:
                try:
                    note = self.denylist_tool.denied_hash(srk_hash, self.denylist)
                except ValueError as err:
                    note = None
                    faults.append(f"srk_hash {srk_hash!r} is malformed: {err}")
                if note is not None:
                    faults.append(f"srk_hash is a deny-listed public test SRK table ({note}): "
                                  "its private keys are public; never fuse it (scripts/ahab/srk-denylist.txt)")
        verdict = "ok"
        if step == "key_exchange":
            if rec.get("status") != "ok":
                faults.append(f"key exchange status {rec.get('status')!r}, not ok")
            faults.extend(warning_faults(rec))
            # Only an exchange with no fault at all admits the import.
            if not faults:
                self.exchanged = True
        elif step == "key_import":
            if not self.exchanged:
                faults.append("no successful key exchange before the import (AN14861 §2, §5.2, §5.3)")
            if rec.get("wrapped") is not True:
                faults.append("the imported key is not wrapped (AN14861 §5.3)")
            cf = commit_faults(rec)
            if cf:
                faults.append("not committed: " + "; ".join(cf) + " (RM00284 §2.4.2, owner decision 241)")
                verdict = "not committed"
            else:
                verdict = "committed"
        elif step == "counter_fuse_evidence":
            # A read-only record that the fuses were configured before this run.
            evidence = rec.get("evidence")
            if rec.get("configured") is not True:
                faults.append("counter_fuse_evidence needs \"configured\": true")
            if not isinstance(evidence, str) or evidence.strip() == "":
                faults.append("counter_fuse_evidence needs a non-empty \"evidence\" reference")
            if "counter_fuse_config" in self.done:
                faults.append("the counter fuses were written in this run; there is no prior state to evidence")
        elif step == "pre_close_gate":
            # A read-only station record: no owner_approval, no fuse, no warnings.
            hard = bool(faults)
            gf = gate_faults(rec, self.failed_boots)
            if gf:
                faults.extend(gf)
                verdict = "not passed"
                boot = rec.get("boot")
                if isinstance(boot, str) and boot.strip() != "":
                    self.failed_boots.add(boot)
                if not hard:
                    # Not a run fault by itself if a later gate on a fresh boot passes.
                    self.pending_gates += 1
            elif not hard:
                self.gate = rec
                verdict = "passed"
                if self.pending_gates:
                    verdict += f" on a fresh boot after {self.pending_gates} failed gate(s)"
                self.superseded += self.pending_gates
                self.pending_gates = 0
        else:
            if rec.get("status") != "ok":
                faults.append(f"{step} outcome: status {rec.get('status')!r}, not the string 'ok': "
                              "a step that did not succeed does not complete the run")
            faults.extend(warning_faults(rec))
            if not approved(rec):
                faults.append(f"irreversible ({STEPS[step]}): no owner_approval recorded")
            if step in self.done:
                faults.append(f"runs at most once ({STEPS[step]}); this is a second run")
            if step == "counter_fuse_config":
                prior = rec.get("already_configured")
                if prior is True:
                    faults.append("the monotonic counter fuses are already configured; configured once (RM00284 §3.24)")
                elif prior is not False:
                    faults.append("already_configured must be present and the JSON boolean false "
                                  f"(got {prior!r}): the prior fuse state is not proven (RM00284 §3.24)")
                if self.fuses_evidenced:
                    faults.append("counter_fuse_evidence says the fuses are already configured; configured once")
            if step == "lifecycle_close":
                for field, want in (("from", "oem_open"), ("to", "oem_closed"), ("via", "enclave")):
                    if rec.get(field) != want:
                        faults.append(f"{field} {rec.get(field)!r}, want {want!r} (RM00284 §3.23)")
                boot = rec.get("boot")
                if not isinstance(boot, str) or boot.strip() == "":
                    faults.append("lifecycle_close needs \"boot\", the boot it ran in")
                bf = binding_faults(rec, "lifecycle_close")
                faults.extend(bf)
                if prev_gate is None or boot != prev_gate.get("boot"):
                    faults.append(NO_GATE)
                elif not bf:
                    # A gate record from another board or another image does not
                    # admit this close.
                    for field in BINDING:
                        if rec[field] != prev_gate[field]:
                            faults.append(f"{field} differs from the pre-close gate's: "
                                          "the gate ran on another "
                                          + ("device" if field == "device_uid" else "boot image"))
            self.done.add(step)
        if faults and verdict == "ok":
            verdict = "refused"
        if not faults:
            if step == "key_import":
                self.committed = True
            elif step == "counter_fuse_config":
                self.fuses_configured = True
            elif step == "counter_fuse_evidence":
                self.fuses_evidenced = True
            elif step == "lifecycle_close":
                self.closed = True
        return faults, f"{step}: {verdict}"


def main(argv):
    if len(argv) != 2:
        print("usage: okp-policy-check.py <trace.jsonl>", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError as err:
        print(f"okp-policy-check: {err}", file=sys.stderr)
        return 2
    except UnicodeDecodeError as err:  # its text does not name the file
        print(f"okp-policy-check: {argv[1]}: {err}", file=sys.stderr)
        return 2
    for fault in step_table_faults():
        print(f"okp-policy-check: {fault}", file=sys.stderr)
        return 2
    try:
        tool, denylist = load_denylist()
    except (Exception, SystemExit) as err:  # any failure of the deny-list tool stops the check with 2
        print(f"okp-policy-check: cannot read the SRK deny-list: {type(err).__name__}: {err}", file=sys.stderr)
        return 2
    run = Run(tool, denylist)
    records = 0
    failed = 0
    for n, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            faults, verdict = run.check(json.loads(line))
        except (ValueError, TypeError) as err:
            print(f"okp-policy-check: {argv[1]}:{n}: {err}", file=sys.stderr)
            return 2
        records += 1
        if faults:
            failed += 1
            print(f"FAIL {n} {verdict}: " + "; ".join(faults))
        else:
            print(f"ok {n} {verdict}")
    if records == 0:
        print(f"okp-policy-check: {argv[1]}: no record", file=sys.stderr)
        return 2
    # A failed pre-close gate that a passing gate on a fresh boot followed is
    # not a run fault by itself (architecture.md, Pre-close gate and the close).
    failed -= run.superseded
    incomplete = run.finish()
    for fault in incomplete:
        print(f"FAIL end of trace: {fault}")
    if failed or incomplete:
        print(f"okp-policy-check: {failed} of {records} records break the oem-key-provisioning row"
              + (f"; the run is incomplete ({len(incomplete)} outcomes missing)" if incomplete else ""))
        return 1
    note = (f"; {run.superseded} failed pre-close gate(s) run again on a fresh boot" if run.superseded else "")
    print(f"okp-policy-check: OK ({records} records keep the oem-key-provisioning row{note})")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
