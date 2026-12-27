#!/usr/bin/env python3
"""skh-policy-check.py <trace.jsonl>

The secure-key-handling row of docs/SPEC.md as a fail-closed check of a trace
of enclave operations, one JSON object per line. The trace is what a caller of
the EdgeLock secure enclave's HSM API records: the operation, the API it went
through, the flags it sent, the flags the enclave acknowledged, the warnings
the enclave returned and whether the key store's counter split is configured.
It does not talk to an enclave; it decides whether a recorded run kept the row.

Each record is checked against the row (docs/secure-key-handling/architecture.md):

- api must be "hsm": the Generic Crypto APIs are not available on the
  i.MX 95 (RM00284 section 3.45).
- op must be one of the HSM API services the row uses: key_generate,
  key_update, key_delete (key store and key management, RM00284 section 3.2),
  sign (section 3.4), data_storage (section 3.8), attest (section 3.12),
  pub_key_recovery (section 3.21). Any other op fails: the check knows no
  other service, so it fails closed.
- No record carries a key in the clear ("plaintext_key"), and key_generate
  has "generated_in": "enclave": keys are generated and held in the enclave's
  key store and never leave it in the clear (RM00284 sections 2.4, 3.2).
- key_update and key_delete are rollback-protected only when the request sent
  both the strict-operation flag ("strict") and the monotonic-counter flag
  ("monotonic"), the enclave acknowledged both for that operation, it returned
  no warning, and the counter split is configured (the owner's
  decision; RM00284 section 2.4.2 describes the flags). One flag alone is not rollback-protected.
- A record with "claimed" (written by ele_client --trace-fd) is judged on
  the commit state the caller reported: a key_generate, key_update or
  key_delete claiming "rollback-protected" must keep the rule above in full;
  "committed-not-rollback-protected", "not-committed" and "outcome-unknown"
  are reported ("not rollback-protected (reported)"), not refused; any other
  value, or a claim on an op that commits nothing, fails. The other rules
  still apply. A record without "claimed" is judged as above.
- A data_storage record with a "direction" names "store" or "retrieve"; any
  other direction fails. A store must carry "claimed" (ele_client --trace-fd
  writes one on every store), and a store without a claim fails; a retrieve
  commits nothing and needs none. Stored data is never rollback-protected, so
  a data_storage claim of "rollback-protected" fails (RM00284 section 3.8).
  A data_storage record without a direction names the service only and is
  judged by the rules above.
- "key_params", the key parameters a generate asked for (ele_client
  --trace-fd), may appear on a key_generate record only; on any other op it
  fails, as ele_client never writes it there.

A record that names one member twice cannot be read: the default JSON
decoder keeps the last value, so another reader could see the first. It
stops the check like a line that is not JSON.

Prints one line per record and a summary. Exit status: 0 when every record
holds, 1 when one does not, 2 when the trace cannot be read.
"""

import json
import sys

SERVICES = {
    "key_generate": "RM00284 §3.2",
    "key_update": "RM00284 §3.2",
    "key_delete": "RM00284 §3.2",
    "sign": "RM00284 §3.4",
    "data_storage": "RM00284 §3.8",
    "attest": "RM00284 §3.12",
    "pub_key_recovery": "RM00284 §3.21",
}
ROLLBACK_OPS = ("key_update", "key_delete")
ROLLBACK_FLAGS = ("strict", "monotonic")
# The commit states a caller may claim (ele_client's ele_commit_name), and the
# operations that can commit one.
CLAIMS = ("rollback-protected", "committed-not-rollback-protected", "not-committed", "outcome-unknown")
CLAIM_OPS = ("key_generate", "key_update", "key_delete", "data_storage")


def unique_members(pairs):
    """The object of one JSON member list, refusing a member name given twice."""
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError(f"member {key!r} appears more than once in one object")
        obj[key] = value
    return obj


def flag_list(rec, field):
    """The named flag list of a record; a missing field is no flags."""
    value = rec.get(field, [])
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise ValueError(f"{field} must be a list of strings")
    return value


def rollback_faults(rec):
    """Why a key_update or key_delete is not rollback-protected; empty if it is."""
    faults = []
    sent = flag_list(rec, "request_flags")
    acked = flag_list(rec, "ack_flags")
    for flag in ROLLBACK_FLAGS:
        if flag not in sent:
            faults.append(f"{flag} flag not sent")
        elif flag not in acked:
            faults.append(f"{flag} flag not acknowledged")
    for warning in flag_list(rec, "warnings"):
        faults.append(f"enclave warning {warning}")
    if rec.get("counter_split") is not True:
        faults.append("counter split not configured")
    return faults


def check(rec):
    """The faults of one record, and the verdict line for it."""
    if not isinstance(rec, dict):
        raise ValueError("a record must be a JSON object")
    op = rec.get("op")
    faults = []
    if rec.get("api") != "hsm":
        faults.append(f"api {rec.get('api')!r} is not the HSM API (Generic Crypto is unavailable, RM00284 §3.45)")
    if op not in SERVICES:
        faults.append(f"op {op!r} is not an HSM API service the row uses")
    if "plaintext_key" in rec:
        faults.append("key material in the clear (RM00284 §2.4, §3.2)")
    if op == "key_generate" and rec.get("generated_in") != "enclave":
        faults.append("key not generated in the enclave (RM00284 §2.4, §3.2)")
    if "key_params" in rec and op != "key_generate":
        faults.append(f"key_params on {op}: only a key_generate record names the key parameters it asked for")
    # Exit 4 is a key parameter no firmware lists, refused before any HSM
    # call (docs/secure-key-handling/client.md): a flag sent contradicts it.
    if rec.get("exit") == 4 and flag_list(rec, "request_flags"):
        faults.append("exit 4 (unsupported key parameter, refused before any HSM call) with request flags sent: "
                      + ", ".join(flag_list(rec, "request_flags")))
        return faults, f"{op}: refused"
    if op == "data_storage":
        direction = rec.get("direction")
        if "direction" in rec and direction not in ("store", "retrieve"):
            faults.append(f"data_storage direction {direction!r} is neither store nor retrieve")
            return faults, f"{op}: refused"
        if direction == "store" and "claimed" not in rec:
            faults.append("a data_storage store record carries no claim (ele_client --trace-fd writes one on every store)")
            return faults, f"{op}: refused"
    if "claimed" in rec:
        return judge_claim(rec, op, faults)
    if op in ROLLBACK_OPS:
        rb = rollback_faults(rec)
        if rb:
            faults.append("not rollback-protected: " + "; ".join(rb) + " (RM00284 §2.4.2)")
            return faults, f"{op}: not rollback-protected"
        return faults, f"{op}: rollback-protected"
    return faults, f"{op}: ok" if not faults else f"{op}: refused"


def judge_claim(rec, op, faults):
    """A record with "claimed": the commit state the caller reported, judged
    as a claim. A rollback-protected claim must pass rollback_faults; a lesser
    claim is reported, not refused; any other value fails."""
    claimed = rec["claimed"]
    if op not in CLAIM_OPS:
        faults.append(f"claimed on {op}: {op} commits nothing")
        return faults, f"{op}: refused"
    if not isinstance(claimed, str) or claimed not in CLAIMS:
        faults.append(f"claimed {claimed!r} is not a commit state ({', '.join(CLAIMS)})")
        return faults, f"{op}: refused"
    if claimed != "rollback-protected":
        return faults, f"{op}: not rollback-protected (reported)" if not faults else f"{op}: refused"
    if op == "data_storage":
        faults.append("claimed rollback-protected on data_storage: stored data is never rollback-protected (RM00284 §3.8)")
        return faults, f"{op}: refused"
    rb = rollback_faults(rec)
    if rb:
        faults.append("claimed rollback-protected but not: " + "; ".join(rb) + " (RM00284 §2.4.2)")
        return faults, f"{op}: not rollback-protected"
    return faults, f"{op}: rollback-protected" if not faults else f"{op}: refused"


def main(argv):
    if len(argv) != 2:
        print("usage: skh-policy-check.py <trace.jsonl>", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except OSError as err:
        print(f"skh-policy-check: {err}", file=sys.stderr)
        return 2
    except UnicodeDecodeError:
        print(f"skh-policy-check: {argv[1]}: not UTF-8 text", file=sys.stderr)
        return 2
    records = 0
    failed = 0
    for n, line in enumerate(lines, 1):
        if not line.strip():
            continue
        try:
            faults, verdict = check(json.loads(line, object_pairs_hook=unique_members))
        except (ValueError, TypeError) as err:
            print(f"skh-policy-check: {argv[1]}:{n}: {err}", file=sys.stderr)
            return 2
        records += 1
        if faults:
            failed += 1
            print(f"FAIL {n} {verdict}: " + "; ".join(faults))
        else:
            print(f"ok {n} {verdict}")
    if records == 0:
        print(f"skh-policy-check: {argv[1]}: no record", file=sys.stderr)
        return 2
    if failed:
        print(f"skh-policy-check: {failed} of {records} records break the secure-key-handling row")
        return 1
    print(f"skh-policy-check: OK ({records} records keep the secure-key-handling row)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
