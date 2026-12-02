#!/usr/bin/env python3
"""Offline check that the IMA policy parses under the pinned kernel's rule grammar.

Issue #346, part of the hsm-self-defence row (#26), on the IMA log of #284.
It reads the policy file and the kernel config fragment only; it changes
neither and loads nothing into a kernel. docs/hsm-self-defence/ima-policy-check.md
gives the sources, the checks and the grammar entries left unsettled.

The grammar below comes from linux-imx tag lf-6.18.37-2.1.0, commit
6e694eda40aabd6671fca82b5416dbd76beeebb9. Cites are file:line at that commit:
  P = security/integrity/ima/ima_policy.c
  A = Documentation/ABI/testing/ima_policy
  K = security/integrity/ima/Kconfig
  H = security/integrity/ima/ima.h
Only keyword, value and config symbol names are taken from those files.

Output lines are "PASS|FAIL|INFO <check> <line>: <detail>"; the last line is
"SUMMARY ima-policy-check: PASS|FAIL". Exit 0 on pass, 1 on any FAIL, 2 on a
usage error or a file it cannot read.
"""

import argparse
import os
import re
import sys

POLICY = "platform-image/recipes-security/ima/files/ima-policy"
KCONFIG = "platform-image/recipes-kernel/linux/files/ima.cfg"

# Actions: A:22-23; the Opt_measure..Opt_dont_hash cases of ima_parse_rule
# (P:1409-1915), enum policy_opt (P:1064-1081). A second action in one rule is
# refused (each action case, P:1409-1915); a rule with none is refused by
# ima_validate_rule (P:1244-1379, action UNKNOWN).
ACTIONS = ("measure", "dont_measure", "appraise", "dont_appraise", "audit", "hash", "dont_hash")

# func= values the parser takes (Opt_func case of ima_parse_rule, P:1409-1915;
# A:34-38). PATH_CHECK is an alias of FILE_CHECK and FILE_MMAP of MMAP_CHECK
# (same case). KEY_CHECK only when CONFIG_IMA_MEASURE_ASYMMETRIC_KEYS is on
# (same case; K:300-303).
FUNCS = {
    "FILE_CHECK": "FILE_CHECK", "PATH_CHECK": "FILE_CHECK",
    "MODULE_CHECK": "MODULE_CHECK", "FIRMWARE_CHECK": "FIRMWARE_CHECK",
    "FILE_MMAP": "MMAP_CHECK", "MMAP_CHECK": "MMAP_CHECK",
    "MMAP_CHECK_REQPROT": "MMAP_CHECK_REQPROT", "BPRM_CHECK": "BPRM_CHECK",
    "CREDS_CHECK": "CREDS_CHECK", "KEXEC_KERNEL_CHECK": "KEXEC_KERNEL_CHECK",
    "KEXEC_INITRAMFS_CHECK": "KEXEC_INITRAMFS_CHECK", "POLICY_CHECK": "POLICY_CHECK",
    "KEXEC_CMDLINE": "KEXEC_CMDLINE", "KEY_CHECK": "KEY_CHECK",
    "CRITICAL_DATA": "CRITICAL_DATA", "SETXATTR_CHECK": "SETXATTR_CHECK",
}

# mask= values, each with an optional "^" prefix (Opt_mask case, P:1409-1915; A:39-40).
MASKS = ("MAY_EXEC", "MAY_WRITE", "MAY_READ", "MAY_APPEND")

# appraise_type= values and the rule flags each sets (Opt_appraise_type case,
# P:1409-1915; A:51-58). "imasig|modsig" needs CONFIG_IMA_APPRAISE_MODSIG
# (same case; K:233-244).
APPRAISE_TYPES = {
    "imasig": {"DIGSIG", "BLACKLIST"},
    "sigv3": {"DIGSIG", "BLACKLIST"},
    "imasig|modsig": {"DIGSIG", "MODSIG", "BLACKLIST"},
}

# Option keywords: keyword -> (operators, value kind, rule flag, duplicate slot).
# Keyword spellings: A:24-79 and the audit keys ima_parse_rule logs
# (P:1409-1915); the "<" and ">" forms: the Opt_*_gt and Opt_*_lt members of
# enum policy_opt (P:1064-1081) and ima_log_string_op (P:1164-1191); a value is
# required after the operator (match_one "%s", lib/parser.c:34-99).
# Duplicate slots: the parser refuses a second option that fills the same slot
# (each case's "already set" test, P:1409-1915; ima_lsm_rule_init,
# P:1132-1162). uid and euid share one slot, gid and egid another. Slot None:
# the parser takes the option again. "fsmagic" and "fsuuid" are refused again
# only when the first value was not zero or the null UUID (their cases).
OPTIONS = {
    "func": ("=", "func", "FUNC", "func"),
    "mask": ("=", "mask", "MASK", "mask"),
    "fsmagic": ("=", "hex", "FSMAGIC", "fsmagic"),
    "fsname": ("=", "str", "FSNAME", None),
    "fsuuid": ("=", "uuid", "FSUUID", "fsuuid"),
    "uid": ("=<>", "id", "UID", "uid"),
    "euid": ("=<>", "id", "EUID", "uid"),
    "gid": ("=<>", "id", "GID", "gid"),
    "egid": ("=<>", "id", "EGID", "gid"),
    "fowner": ("=<>", "id", "FOWNER", "fowner"),
    "fgroup": ("=<>", "id", "FGROUP", "fgroup"),
    "obj_user": ("=", "lsm", None, "obj_user"),
    "obj_role": ("=", "lsm", None, "obj_role"),
    "obj_type": ("=", "lsm", None, "obj_type"),
    "subj_user": ("=", "lsm", None, "subj_user"),
    "subj_role": ("=", "lsm", None, "subj_role"),
    "subj_type": ("=", "lsm", None, "subj_type"),
    "digest_type": ("=", "digest", "VERITY", None),
    "appraise_type": ("=", "appraise_type", None, None),
    "appraise_flag": ("=", "any", None, None),
    "appraise_algos": ("=", "unsettled", "ALGOS", "appraise_algos"),
    "pcr": ("=", "pcr", "PCR", None),
    "template": ("=", "unsettled", None, "template"),
    "keyrings": ("=", "str", "KEYRINGS", "keyrings"),
    "label": ("=", "str", "LABEL", "label"),
}
# permit_directio takes no value (Opt_permit_directio, P:1409-1915; A:30).
FLAG_WORDS = {"permit_directio": "DIRECTIO"}

# Rule flags each func= group takes (ima_validate_rule, P:1244-1379). A func
# outside every group (none here) and a flag outside its group's set refuse the rule.
_FILE = {"FUNC", "MASK", "FSMAGIC", "UID", "FOWNER", "FSUUID", "INMASK", "EUID", "PCR",
         "FSNAME", "GID", "EGID", "FGROUP", "DIGSIG", "DIRECTIO", "ALGOS", "BLACKLIST",
         "VERITY"}
_KEXEC = (_FILE - {"VERITY"}) | {"MODSIG"}
GROUPS = {
    None: _FILE, "FILE_CHECK": _FILE, "MMAP_CHECK": _FILE, "MMAP_CHECK_REQPROT": _FILE,
    "BPRM_CHECK": _FILE, "CREDS_CHECK": _FILE, "FIRMWARE_CHECK": _FILE, "POLICY_CHECK": _FILE,
    "MODULE_CHECK": _KEXEC, "KEXEC_KERNEL_CHECK": _KEXEC, "KEXEC_INITRAMFS_CHECK": _KEXEC,
    "KEXEC_CMDLINE": {"FUNC", "FSMAGIC", "UID", "FOWNER", "FSUUID", "EUID", "PCR", "FSNAME",
                      "GID", "EGID", "FGROUP"},
    "KEY_CHECK": {"FUNC", "UID", "GID", "PCR", "KEYRINGS"},
    "CRITICAL_DATA": {"FUNC", "UID", "GID", "PCR", "LABEL"},
    "SETXATTR_CHECK": {"FUNC", "ALGOS"},
}
# func= values whose rule is measure or dont_measure only, and which take no
# LSM condition (ima_validate_rule, P:1244-1379).
MEASURE_ONLY_FUNCS = ("KEXEC_CMDLINE", "KEY_CHECK", "CRITICAL_DATA")
NO_LSM_FUNCS = ("KEY_CHECK", "CRITICAL_DATA")

# Config symbols an option or value needs: symbol -> (Kconfig cite, the symbols
# it depends on, all of which have to be on). Every IMA symbol is inside
# "if IMA" (K:33-335).
SYMBOLS = {
    "IMA_MEASURE_ASYMMETRIC_KEYS": ("K:300-303, default y", ("ASYMMETRIC_PUBLIC_KEY_SUBTYPE",)),
    "IMA_APPRAISE_MODSIG": ("K:233-244, default n", ("IMA_APPRAISE", "INTEGRITY_ASYMMETRIC_KEYS")),
    # Without it ima_filter_rule_init is a stub that fails (H:559-563), and the
    # first policy written refuses the rule (ima_lsm_rule_init, P:1132-1162).
    "IMA_LSM_RULES": ("K:56-61, default y", ("AUDIT",)),
}
NEEDS_FUNC = {"KEY_CHECK": "IMA_MEASURE_ASYMMETRIC_KEYS"}
NEEDS_OPTION = {"keyrings": "IMA_MEASURE_ASYMMETRIC_KEYS",
                "obj_user": "IMA_LSM_RULES", "obj_role": "IMA_LSM_RULES",
                "obj_type": "IMA_LSM_RULES", "subj_user": "IMA_LSM_RULES",
                "subj_role": "IMA_LSM_RULES", "subj_type": "IMA_LSM_RULES"}
NEEDS_VALUE = {("appraise_type", "imasig|modsig"): "IMA_APPRAISE_MODSIG"}

UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
NULL_UUID = "00000000-0000-0000-0000-000000000000"
# uid_t and gid_t are 32 bits and (uid_t)-1 is the invalid id the parser refuses
# (uid_valid / gid_valid tests in the uid, gid, fowner and fgroup cases, P:1409-1915).
ID_MAX = 0xFFFFFFFE
ULONG_MAX = 0xFFFFFFFFFFFFFFFF  # unsigned long on arm64, kstrtoul


def kstrtoul(text, base):
    """The value kstrtoul takes: an optional "+", for base 16 an optional "0x",
    then digits only (lib/kstrtox.c:25-40, 131-137). None when it refuses."""
    s = text[1:] if text.startswith("+") else text
    if base == 16 and s[:2].lower() == "0x":
        s = s[2:]
    digits = "0123456789abcdefABCDEF" if base == 16 else "0123456789"
    if not s or any(c not in digits for c in s):
        return None
    v = int(s, base)
    return v if v <= ULONG_MAX else None


def kstrtoint(text):
    """kstrtoint base 10: an optional sign, digits, within int (lib/kstrtox.c:258-271)."""
    m = re.fullmatch(r"[+-]?[0-9]+", text)
    if not m:
        return None
    v = int(text)
    return v if -2**31 <= v < 2**31 else None


def read_kconfig(lines):
    """CONFIG_X=v and "# CONFIG_X is not set" lines -> {X: value}; "n" for off."""
    cfg = {}
    for line in lines:
        line = line.strip()
        m = re.fullmatch(r"# CONFIG_(\w+) is not set", line)
        if m:
            cfg[m.group(1)] = "n"
            continue
        m = re.fullmatch(r"CONFIG_(\w+)=(.*)", line)
        if m:
            cfg[m.group(1)] = m.group(2)
    return cfg


def symbol_state(cfg, sym):
    """("on"|"off"|"unset", the symbol that makes it so)."""
    val = cfg.get(sym)
    if val == "n":
        return "off", sym
    for dep in SYMBOLS.get(sym, ("", ()))[1]:
        if cfg.get(dep) == "n":
            return "off", dep
    if val is None:
        return "unset", sym
    return "on", sym


def split_rule(line):
    """Tokens as the kernel splits them: ima_parse_add_rule takes one line and
    skips leading spaces and tabs, a "#" line and an empty line (P:1924-1960);
    ima_parse_rule splits on space and tab, skips empty tokens and stops at a
    token that starts with "#" (P:1409-1915). Other whitespace is not a separator."""
    body = line.lstrip(" \t")
    if not body or body.startswith("#"):
        return []
    toks = []
    for t in re.split(r"[ \t]", body):
        if t.startswith("#"):
            break
        if t:
            toks.append(t)
    return toks


def match_option(tok):
    """(keyword, operator, value) for a token the table knows, else None."""
    if tok in FLAG_WORDS:
        return tok, "", ""
    m = re.match(r"([a-z_]+)([=<>])(.*)", tok, re.S)
    if not m or m.group(1) not in OPTIONS or m.group(2) not in OPTIONS[m.group(1)][0]:
        return None
    return m.group(1), m.group(2), m.group(3)


class Report:
    def __init__(self):
        self.failed = False

    def out(self, kind, check, line, detail):
        if kind == "FAIL":
            self.failed = True
        print(f"{kind} {check} {line}: {detail}")


def check_value(r, n, key, op, val, rule):
    """The option check for one keyword=value; returns the flags it sets or None."""
    tok = f"{key}{op}{val}"
    kind = OPTIONS[key][1] if key in OPTIONS else "flag"
    flag = OPTIONS[key][2] if key in OPTIONS else FLAG_WORDS[key]
    if kind == "flag":
        return {flag}
    if val == "":
        r.out("FAIL", "option", n, f"'{tok}' has no value (the kernel's token table needs one)")
        return None
    if kind == "func":
        if val not in FUNCS:
            r.out("FAIL", "option", n, f"unknown func= value '{val}'")
            return None
        rule["func"] = FUNCS[val]
        rule["func_word"] = val
    elif kind == "mask":
        if val.lstrip("^") not in MASKS or val.count("^") > 1 or ("^" in val and val[0] != "^"):
            r.out("FAIL", "option", n, f"unknown mask= value '{val}'")
            return None
        return {"INMASK" if val.startswith("^") else "MASK"}
    elif kind == "hex":
        v = kstrtoul(val, 16)
        if v is None:
            r.out("FAIL", "option", n, f"{key}= value '{val}' is not a hex number kstrtoul takes")
            return None
        rule.setdefault("values", {})[key] = v
    elif kind == "uuid":
        if not UUID_RE.match(val):
            r.out("FAIL", "option", n, f"fsuuid= value '{val}' is not a UUID uuid_parse takes "
                  "(8-4-4-4-12 hex digits; lib/uuid.c:88-121)")
            return None
        if len(val) > 36:
            r.out("INFO", "option", n, f"fsuuid= value '{val}': the kernel reads the first 36 "
                  "characters and ignores the rest (lib/uuid.c:88-102)")
        rule.setdefault("values", {})[key] = val[:36].lower()
    elif kind == "id":
        v = kstrtoul(val, 10)
        if v is None or v > ID_MAX:
            r.out("FAIL", "option", n, f"{key}{op} value '{val}' is not a decimal id from 0 to {ID_MAX}")
            return None
    elif kind == "pcr":
        v = kstrtoint(val)
        if v is None:
            r.out("FAIL", "option", n, f"pcr= value '{val}' is not a decimal int kstrtoint takes")
            return None
        rule["pcr"] = v
    elif kind == "digest":
        if val != "verity":
            r.out("FAIL", "option", n, f"unknown digest_type= value '{val}'")
            return None
        if "DIGSIG" in rule["flags"]:
            r.out("FAIL", "option", n, "digest_type= after appraise_type= is refused (Opt_digest_type)")
            return None
    elif kind == "appraise_type":
        if val not in APPRAISE_TYPES:
            r.out("FAIL", "option", n, f"unknown appraise_type= value '{val}'")
            return None
        verity = "VERITY" in rule["flags"]
        if val == "sigv3" and not verity:
            r.out("FAIL", "option", n, "appraise_type=sigv3 needs digest_type=verity before it")
            return None
        if val != "sigv3" and verity:
            r.out("FAIL", "option", n, f"appraise_type={val} after digest_type=verity is refused")
            return None
        return set(APPRAISE_TYPES[val])
    elif kind in ("unsettled", "lsm"):
        what = "LSM label" if kind == "lsm" else "value"
        r.out("INFO", "option", n, f"{tok}: the {what} is not checked offline "
              "(unsettled, docs/hsm-self-defence/ima-policy-check.md)")
    return {flag} if flag else set()


def check_rule(r, n, toks, cfg):
    rule = {"flags": set(), "func": None, "func_word": None, "action": None, "values": {}}
    canon = []
    slots = {}
    first = True
    for tok in toks:
        if tok in ACTIONS:
            if rule["action"]:
                r.out("FAIL", "action", n, f"second action '{tok}' after '{rule['action']}'")
            else:
                rule["action"] = tok
                if not first:
                    r.out("INFO", "action", n, f"action '{tok}' is not the first word (the kernel takes it)")
            canon.insert(0, tok)
            first = False
            continue
        opt = match_option(tok)
        if opt is None:
            if first and not re.search(r"[=<>]", tok):
                r.out("FAIL", "action", n, f"unknown action '{tok}'")
            else:
                word = re.split(r"[=<>]", tok, maxsplit=1)[0]
                r.out("FAIL", "option", n, f"unknown keyword '{word}' in '{tok}'")
            first = False
            canon.append(tok)
            continue
        first = False
        key, op, val = opt
        canon.append(tok)
        if key == "template" and rule["action"] != "measure":
            r.out("FAIL", "action-option", n, "template= is taken only after a measure action "
                  "(Opt_template)")
        slot = OPTIONS[key][3] if key in OPTIONS else None
        prev = slots.get(slot) if slot else None
        if prev is not None:
            refused = True
            if key == "fsmagic":
                refused = rule["values"].get("fsmagic", 1) != 0
            if key == "fsuuid":
                refused = rule["values"].get("fsuuid") != NULL_UUID
            if refused:
                what = "given twice" if prev == key else f"after {prev}= (one slot per rule)"
                r.out("FAIL", "duplicate", n, f"{key}{op} {what}")
        flags = check_value(r, n, key, op, val, rule)
        if flags is None:
            continue
        if slot:
            slots[slot] = key
        rule["flags"] |= flags
        rule.setdefault("tokens", {}).update({f: tok for f in flags})
        sym = NEEDS_OPTION.get(key) or NEEDS_VALUE.get((key, val))
        if key == "func":
            sym = NEEDS_FUNC.get(val)
        if sym:
            check_symbol(r, n, cfg, sym, tok)
        if key in OPTIONS and OPTIONS[key][1] == "lsm":
            rule["lsm"] = tok
    if rule["action"] is None and not any(t for t in toks if t not in ACTIONS and
                                          not match_option(t) and not re.search(r"[=<>]", t)):
        r.out("FAIL", "action", n, "no action: ima_validate_rule refuses a rule without one")
    check_action_options(r, n, rule, cfg)
    r.out("INFO", "summary", n, " ".join(canon))


def check_symbol(r, n, cfg, sym, tok):
    cite = SYMBOLS[sym][0]
    state, why = symbol_state(cfg, sym)
    if state == "off":
        dep = "" if why == sym else f" (it depends on CONFIG_{why}, which is off)"
        r.out("FAIL", "kconfig", n, f"{tok} needs CONFIG_{sym}, which the fragment turns off{dep} ({cite})")
    elif state == "unset":
        r.out("INFO", "kconfig", n, f"{tok} needs CONFIG_{sym}, which the fragment does not set ({cite})")


def check_action_options(r, n, rule, cfg):
    """ima_validate_rule (P:1244-1379): the rule's flags against its action and func."""
    action, flags, func = rule["action"], rule["flags"], rule["func"]
    toks = rule.get("tokens", {})
    if action is None:
        return
    if action != "measure" and "PCR" in flags:
        r.out("FAIL", "action-option", n, f"{toks['PCR']} is refused on a {action} rule (measure only)")
    for f in ("DIGSIG", "MODSIG", "BLACKLIST", "ALGOS"):
        if action != "appraise" and f in flags:
            r.out("FAIL", "action-option", n, f"{toks[f]} is refused on a {action} rule (appraise only)")
            break
    allowed = GROUPS[func]
    for f in sorted(flags - allowed):
        r.out("FAIL", "action-option", n, f"{toks[f]} is refused with func={rule['func_word'] or 'none'}")
    if func in MEASURE_ONLY_FUNCS and action not in ("measure", "dont_measure"):
        r.out("FAIL", "action-option", n, f"func={rule['func_word']} is refused on a {action} rule")
    if func in NO_LSM_FUNCS and rule.get("lsm"):
        r.out("FAIL", "action-option", n, f"{rule['lsm']} is refused with func={rule['func_word']}")
    if func == "SETXATTR_CHECK":
        if action != "appraise":
            r.out("FAIL", "action-option", n, f"func=SETXATTR_CHECK is refused on a {action} rule")
        if "ALGOS" not in flags:
            r.out("FAIL", "action-option", n, "func=SETXATTR_CHECK needs appraise_algos=")
    if action == "appraise" and "VERITY" in flags and "DIGSIG" not in flags:
        r.out("FAIL", "action-option", n, "an appraise rule with digest_type=verity needs appraise_type=sigv3")
    if "PCR" in flags and "pcr" in rule:
        idx = cfg.get("IMA_MEASURE_PCR_IDX")
        tail = f"; CONFIG_IMA_MEASURE_PCR_IDX is {idx}" if idx else ""
        r.out("INFO", "action-option", n, f"pcr={rule['pcr']}: the upper bound (INVALID_PCR, ima.h) "
              f"is not checked offline{tail}")


def main(argv):
    ap = argparse.ArgumentParser(
        description="Check offline that the IMA policy parses under the pinned kernel's rule "
                    "grammar (linux-imx lf-6.18.37-2.1.0) and that the config symbols each "
                    "option needs are on in the kernel fragment. Reads both files, changes neither.")
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    help="repository root (default: this script's repository)")
    ap.add_argument("--policy", help=f"policy file (default: <root>/{POLICY})")
    ap.add_argument("--kconfig", help=f"kernel config fragment (default: <root>/{KCONFIG})")
    args = ap.parse_args(argv)
    policy = args.policy or os.path.join(args.root, POLICY)
    kconfig = args.kconfig or os.path.join(args.root, KCONFIG)
    try:
        with open(policy, "rb") as f:
            text = f.read().decode("utf-8", "surrogateescape")
        with open(kconfig, encoding="utf-8", errors="surrogateescape") as f:
            cfg = read_kconfig(f.read().splitlines())
    except OSError as e:
        print(f"ima-policy-check: cannot read {e.filename}: {e.strerror}", file=sys.stderr)
        return 2
    r = Report()
    ima = cfg.get("IMA")
    if ima == "n":
        r.out("FAIL", "kconfig", 0, "the fragment turns CONFIG_IMA off: the kernel has no policy file (K:4-31)")
    elif ima is None:
        r.out("INFO", "kconfig", 0, "the fragment does not set CONFIG_IMA (K:4-31)")
    rules = 0
    # One rule per "\n"-ended line (ima_read_policy, ima_fs.c:292-330; P:1924-1960).
    for n, line in enumerate(text.split("\n"), 1):
        toks = split_rule(line)
        if toks:
            rules += 1
            check_rule(r, n, toks, cfg)
    if rules == 0:
        r.out("FAIL", "rules", 0, "no rules: the kernel refuses an empty policy when the file is "
              "closed (ima_check_policy, P:1021-1026) and keeps its boot policy")
    print(f"SUMMARY ima-policy-check: {'FAIL' if r.failed else 'PASS'}")
    return 1 if r.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
